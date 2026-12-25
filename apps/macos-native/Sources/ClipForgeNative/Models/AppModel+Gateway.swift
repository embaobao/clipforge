import Foundation

// MARK: - 网关、模型选择与 Keychain

extension AppModel {
    // MARK: - Keychain

    /// 指定网关是否已在 macOS Keychain 中保存 API Key。
    func keychainHasKey(_ gatewayID: String) -> Bool {
        keychain.hasAPIKey(for: gatewayID)
    }

    /// 保存网关 API Key 到系统 Keychain（磁盘绝不写明文）。
    @discardableResult
    func saveGatewayAPIKey(_ key: String, for gatewayID: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ok = keychain.setAPIKey(trimmed, for: gatewayID)
        bump()
        showToast(ok ? "API Key 已写入 macOS Keychain" : "Keychain 写入失败")
        return ok
    }

    /// 从系统 Keychain 移除网关 API Key。
    @discardableResult
    func clearGatewayAPIKey(for gatewayID: String) -> Bool {
        let ok = keychain.deleteAPIKey(for: gatewayID)
        bump()
        showToast(ok ? "已从 Keychain 移除 API Key" : "Keychain 移除失败")
        return ok
    }

    // MARK: - 在线网关模型缓存与写回

    /// 拉取在线网关 `/models` 并缓存；若当前模型为空/占位则自动选中第 1 个并立即写回配置。
    @MainActor
    func fetchModels(for gateway: GatewayConfigModel) async -> GatewayProbePhase {
        if gateway.requiresKey && !keychainHasKey(gateway.id) {
            return .failed(short: "缺 Key", detail: "请先填入 API Key（仅写入 macOS Keychain）后再测试")
        }
        let key = keychain.apiKey(for: gateway.id)
        let result = await GatewayHealthProbe.fetchModels(
            baseURL: gateway.url, apiKey: key, proxyURL: appConfig?.proxyUrl
        )
        switch result {
        case .success(let payload):
            availableModelsByGateway[gateway.id] = payload.models
            if let first = payload.models.first, GatewayModelResolver.isUnselected(gateway.model) {
                _ = updateGatewayModel(id: gateway.id, model: first)
            }
            bump()
            return .ready(latencyMs: payload.latencyMs, models: payload.models)
        case .failure(let error):
            let short: String
            switch error {
            case .invalidURL: short = "地址无效"
            case .http(let status): short = "HTTP \(status)"
            case .network: short = "网络错误"
            }
            return .failed(short: short, detail: error.localizedDescription)
        }
    }

    /// 仅更新网关模型名：同步写回核心（兼容 `InMemoryCoreStore`）与 `app-config.json`。
    @discardableResult
    func updateGatewayModel(id: String, model: String) -> Bool {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        _ = core.updateGatewayModel(id: id, model: trimmed)
        var list = appConfig?.gateways ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            list[index].model = trimmed
        } else if let legacy = gateways.first(where: { $0.id == id }) {
            list.append(GatewayConfigModel(
                id: legacy.id, name: legacy.name, model: trimmed, url: legacy.url,
                isDefault: legacy.isDefault, requiresKey: legacy.requiresKey
            ))
        }
        if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        var models = availableModelsByGateway[id] ?? []
        if !models.contains(trimmed) { models.append(trimmed); availableModelsByGateway[id] = models }
        bump()
        return true
    }

    /// 更新网关元数据（名称 / 模型 / 地址 / 是否需要 Key），同步核心与 `app-config.json`。
    @discardableResult
    func updateGateway(id: String, name: String, model: String, url: String, requiresKey: Bool) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let coreUpdated = core.updateGateway(
            id: id, name: trimmedName, model: trimmedModel, url: trimmedURL, requiresKey: requiresKey
        )
        var list = appConfig?.gateways ?? []
        if let index = list.firstIndex(where: { $0.id == id }) {
            if !trimmedName.isEmpty { list[index].name = trimmedName }
            if !trimmedModel.isEmpty { list[index].model = trimmedModel }
            if !trimmedURL.isEmpty { list[index].url = trimmedURL }
            list[index].requiresKey = requiresKey
        } else if let legacy = gateways.first(where: { $0.id == id }) {
            list.append(GatewayConfigModel(
                id: id,
                name: trimmedName.isEmpty ? legacy.name : trimmedName,
                model: trimmedModel.isEmpty ? legacy.model : trimmedModel,
                url: trimmedURL.isEmpty ? legacy.url : trimmedURL,
                isDefault: legacy.isDefault, requiresKey: requiresKey
            ))
        }
        if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        bump()
        return coreUpdated || list.contains(where: { $0.id == id })
    }

    /// 删除网关：移除核心与 `app-config.json` 元数据，并清理 Keychain 中的 API Key。
    @discardableResult
    func deleteGateway(id: String) -> Bool {
        let name = availableGateways.first(where: { $0.id == id })?.name ?? "网关"
        _ = core.deleteGateway(id: id)
        let list = (appConfig?.gateways ?? []).filter { $0.id != id }
        if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        _ = keychain.deleteAPIKey(for: id)
        availableModelsByGateway[id] = nil
        if selectedChannel == .gateway(id: id) { selectedChannel = .agent(.ompACP) }
        bump()
        showToast("已删除网关「\(name)」")
        return true
    }

    /// 选模型后立即写回配置（供设置页行内下拉与派发条菜单共用）。
    func selectGatewayModel(gatewayID: String, model: String) {
        guard updateGatewayModel(id: gatewayID, model: model) else { return }
        showToast("已切换模型：\(model)")
    }

    // MARK: - 本地模型独立配置

    /// 本机网关可选模型列表：优先缓存，其次探测结果，去重排序。
    func localModels(for status: LocalGatewayStatus) -> [String] {
        let cached = localModelsByEndpoint[status.baseURL] ?? []
        var source = cached.isEmpty ? status.models : cached
        if !GatewayModelResolver.isUnselected(status.model) { source.append(status.model) }
        return Array(Set(source.filter { !GatewayModelResolver.isUnselected($0) })).sorted()
    }

    /// 本机网关当前生效模型：已选则沿用，否则取列表第 1 个可用模型。
    func resolvedLocalModel(for status: LocalGatewayStatus) -> String {
        let models = localModels(for: status)
        if localModelEndpointID == status.id, !localModelName.isEmpty,
           models.isEmpty || models.contains(localModelName) {
            return localModelName
        }
        if let first = models.first { return first }
        if localModelEndpointID == status.id, !localModelName.isEmpty { return localModelName }
        return GatewayModelResolver.isUnselected(status.model) ? "" : status.model
    }

    /// 选择本地模型并持久化到 `cf.localModel.endpoint` / `cf.localModel.model`。
    func selectLocalModel(endpointID: String, model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        localModelEndpointID = endpointID
        localModelName = trimmed
        UserDefaults.standard.set(endpointID, forKey: GatewayPreferences.localEndpointKey)
        UserDefaults.standard.set(trimmed, forKey: GatewayPreferences.localModelKey)
        bump()
        showToast("本地默认模型：\(localEndpointLabel(endpointID)) · \(trimmed)")
    }

    /// 将某本地网关设为派发默认：保存端点/模型并切到「本地模型」路由。
    func setDefaultLocalModel(endpointID: String, model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        localModelEndpointID = endpointID
        localModelName = trimmed
        UserDefaults.standard.set(endpointID, forKey: GatewayPreferences.localEndpointKey)
        UserDefaults.standard.set(trimmed, forKey: GatewayPreferences.localModelKey)
        applyRouteMode(.local, toast: "默认路由：本地模型 · \(localEndpointLabel(endpointID)) · \(trimmed)")
    }

    /// 本地网关 id 对应的展示名（Ollama / LM Studio / Magpie）。
    func localEndpointLabel(_ id: String) -> String {
        localGatewayStatuses.first(where: { $0.id == id })?.label
            ?? LocalGatewayProbe.specs().first(where: { $0.id == id })?.label
            ?? id
    }

    // MARK: - 默认路由与网关启停

    /// 切换派发默认路由（本地模型 / 在线网关 / 自动），并重置显式通道选择让路由生效。
    func setDispatchRouteMode(_ mode: DispatchRouteMode) {
        applyRouteMode(mode, toast: "派发默认路由：\(mode.title)")
    }

    private func applyRouteMode(_ mode: DispatchRouteMode, toast: String) {
        mode.save()
        dispatchRouteMode = mode
        _ = patchAppConfig(["defaultChannel": "agent:omp"])
        selectedChannel = .agent(.ompACP)
        bump()
        showToast(toast)
    }

    /// 将在线网关设为默认并切到「在线网关」路由。
    func setDefaultOnlineGateway(_ id: String) {
        setDefaultGateway(id)
        applyRouteMode(.online, toast: "默认路由：在线网关 · \(availableGateways.first(where: { $0.id == id })?.name ?? id)")
    }

    /// 旧测速入口：探测并缓存模型列表。
    func pingGateway(_ id: String) {
        guard let gateway = availableGateways.first(where: { $0.id == id }) else { return }
        core.setGatewayLatency(id: id, latency: "测速中…")
        bump()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let phase = await self.fetchModels(for: gateway)
            switch phase {
            case .ready(let ms, _):
                self.core.setGatewayLatency(id: id, latency: "\(ms) ms")
                self.showToast("\(gateway.name) 测速完成")
            case .failed(let short, _):
                self.core.setGatewayLatency(id: id, latency: "失败 · \(short)")
                self.showToast("\(gateway.name) 探测失败：\(short)")
            default:
                break
            }
            self.bump()
        }
    }

    /// 切换默认兼容网关，并同步 `app-config.json` 的 `isDefault` 标记。
    func setDefaultGateway(_ id: String) {
        core.setDefaultGateway(id: id)
        if var list = appConfig?.gateways, list.contains(where: { $0.id == id }) {
            for index in list.indices { list[index].isDefault = list[index].id == id }
            if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        }
        bump()
        showToast("已切换默认网关")
    }

    /// 启停单个网关行（持久化到 `cf.gateway.disabled`），派发与翻译立即生效。
    func setGatewayRowEnabled(_ rowID: String, enabled: Bool) {
        GatewayPreferences.setDisabled(rowID, !enabled)
        bump()
        showToast(enabled ? "已启用网关" : "已停用网关")
    }

    /// 保存网关优先级顺序（rowID 数组，持久化到 `cf.gateway.order`）。
    func saveGatewayOrder(_ ids: [String]) {
        GatewayPreferences.saveOrder(ids)
        bump()
    }

    // MARK: - 新增网关

    /// 新增兼容网关：Key 仅写 macOS Keychain，元数据同步写入 `app-config.json` 单源。
    @discardableResult
    func addGateway(
        name: String,
        model: String,
        url: String,
        apiKey: String,
        requiresKey: Bool = true
    ) -> GatewayItem? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let gateway = core.addGateway(
            name: trimmedName,
            model: trimmedModel.isEmpty ? "custom" : trimmedModel,
            url: trimmedURL.isEmpty ? "https://" : trimmedURL,
            requiresKey: requiresKey
        )
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty { _ = keychain.setAPIKey(trimmedKey, for: gateway.id) }
        var list = appConfig?.gateways ?? []
        if !list.contains(where: { $0.id == gateway.id }) {
            list.append(GatewayConfigModel(
                id: gateway.id, name: gateway.name, model: gateway.model,
                url: gateway.url, isDefault: false, requiresKey: requiresKey
            ))
            if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        }
        bump()
        showToast("已添加网关「\(gateway.name)」")
        return gateway
    }
}
