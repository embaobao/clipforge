import Foundation

// MARK: - 网关与 Keychain

extension AppModel {
    func keychainHasKey(_ gatewayID: String) -> Bool {
        keychain.hasAPIKey(for: gatewayID)
    }

    @discardableResult
    func saveGatewayAPIKey(_ key: String, for gatewayID: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ok = keychain.setAPIKey(trimmed, for: gatewayID)
        bump()
        showToast(ok ? "API Key 已写入 macOS Keychain" : "Keychain 写入失败")
        return ok
    }

    @discardableResult
    func clearGatewayAPIKey(for gatewayID: String) -> Bool {
        let ok = keychain.deleteAPIKey(for: gatewayID)
        bump()
        showToast(ok ? "已从 Keychain 移除 API Key" : "Keychain 移除失败")
        return ok
    }

    func pingGateway(_ id: String) {
        guard let gateway = availableGateways.first(where: { $0.id == id }) else { return }
        core.setGatewayLatency(id: id, latency: "测速中…")
        bump()
        let item = GatewayHealthItem(
            rowID: GatewayPreferences.configuredRowID(id), kind: .configured,
            name: gateway.name, baseURL: gateway.url, model: gateway.model,
            requiresKey: gateway.requiresKey, gatewayID: gateway.id
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await GatewayHealthProbe.probe(
                item, keychain: self.keychain, proxyURL: self.appConfig?.proxyUrl
            )
            switch result.phase {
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

    /// 新增兼容网关：Key 仅写 macOS Keychain，元数据同步写入 `app-config.json` 单源。
    @discardableResult
    func addGateway(name: String, model: String, url: String, apiKey: String) -> GatewayItem? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let gateway = core.addGateway(
            name: trimmedName,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "custom" : model,
            url: url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "https://" : url,
            requiresKey: true
        )
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty { _ = keychain.setAPIKey(trimmedKey, for: gateway.id) }
        // 同步写入 app-config.json 单源，供派发、翻译与 MCP 共同读取。
        var list = appConfig?.gateways ?? []
        if !list.contains(where: { $0.id == gateway.id }) {
            list.append(GatewayConfigModel(
                id: gateway.id, name: gateway.name, model: gateway.model,
                url: gateway.url, isDefault: false, requiresKey: true
            ))
            if let encoded = jsonObject(list) { _ = patchAppConfig(["gateways": encoded]) }
        }
        bump()
        showToast("已添加网关「\(gateway.name)」")
        return gateway
    }
}
