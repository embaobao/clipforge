import Foundation

/// 派发通道解析与默认路由：本机模型与在线网关独立配置，支持本地优先 / 在线 / 自动三种默认路由。
extension AppModel {
    /// 已配置在线网关（`app-config.json` 优先 + 兼容核心旧网关），按启停过滤。
    var configuredOnlineGateways: [GatewayConfigModel] {
        var list = (appConfig?.gateways ?? []).filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
        for item in gateways where !list.contains(where: { $0.id == item.id }) {
            guard GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID(item.id)) else { continue }
            list.append(GatewayConfigModel(
                id: item.id, name: item.name, model: item.model, url: item.url,
                isDefault: item.isDefault, requiresKey: item.requiresKey
            ))
        }
        return list
    }

    /// 当前可用网关列表：已配置在线网关 + 在线本机网关（Ollama / LM Studio / Magpie）。
    var availableGateways: [GatewayConfigModel] {
        var list = configuredOnlineGateways.map { gateway -> GatewayConfigModel in
            var copy = gateway
            if let resolved = resolvedModel(for: gateway) { copy.model = resolved }
            return copy
        }
        for local in localGatewayStatuses where local.online {
            guard GatewayPreferences.isEnabled(GatewayPreferences.localRowID(local.id)) else { continue }
            if !list.contains(where: { $0.id == local.id || $0.url == local.baseURL }) {
                list.append(GatewayConfigModel(
                    id: local.id, name: local.label, model: resolvedLocalModel(for: local),
                    url: local.baseURL, isDefault: local.id == localModelEndpointID, requiresKey: false
                ))
            }
        }
        return list
    }

    /// 默认通道可选列表：网关列表在前，随后是外部 Agent（omp / pi / ...）。
    var availableChannels: [DispatchChannel] {
        availableGateways.map { .gateway(id: $0.id) } + ExternalAgent.allCases.map { .agent($0) }
    }

    /// 在线网关最终可用模型：已选有效模型优先，其次缓存列表第 1 个可用模型。
    func resolvedModel(for gateway: GatewayConfigModel) -> String? {
        GatewayModelResolver.resolve(
            configured: gateway.model, cached: availableModelsByGateway[gateway.id] ?? []
        )
    }

    /// 优先本地网关：默认端点在线时优先，否则取首个在线本地网关。
    func preferredLocalGateway() -> GatewayConfigModel? {
        let online = localGatewayStatuses.filter {
            $0.online && GatewayPreferences.isEnabled(GatewayPreferences.localRowID($0.id))
        }
        guard let status = online.first(where: { $0.id == localModelEndpointID }) ?? online.first else {
            return nil
        }
        let model = resolvedLocalModel(for: status)
        guard !GatewayModelResolver.isUnselected(model) else { return nil }
        return GatewayConfigModel(
            id: status.id, name: status.label, model: model, url: status.baseURL,
            isDefault: true, requiresKey: false
        )
    }

    /// 优先在线网关：默认主力优先，缺 Key 的网关跳过；无模型时仍返回以触发人话拦截。
    func preferredOnlineGateway() -> GatewayConfigModel? {
        let usable = configuredOnlineGateways.filter { gateway in
            !gateway.requiresKey || keychainHasKey(gateway.id)
        }
        guard let gateway = usable.first(where: \.isDefault) ?? usable.first else { return nil }
        var copy = gateway
        if let resolved = resolvedModel(for: gateway) { copy.model = resolved }
        return copy
    }

    /// 通道展示名称（网关取配置名，Agent 取显示名）。
    func channelDisplayName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? id
        case .agent(let agent):
            return agent.displayName
        }
    }

    /// 通道短名（用于状态文案）。
    func shortDispatchChannelName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? "内置网关"
        case .agent(let agent):
            return shortDispatchAgentName(agent)
        }
    }

    /// 面向「优化」面板的友好通道名：不暴露 ACP / MCP / Onboard 等术语。
    func friendlyChannelName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? "内置模型"
        case .agent(let agent):
            switch agent {
            case .ompACP: return "本机 omp"
            case .piCLI: return "本机 pi"
            case .claudeCode: return "Claude Code"
            case .cursor: return "Cursor"
            case .codexCLI: return "Codex CLI"
            case .appleNotes: return "Apple 备忘录"
            }
        }
    }

    /// 通道当前模型名：网关取已选/缓存模型，外部 Agent 返回 nil。
    func currentModelName(for channel: DispatchChannel) -> String? {
        guard case .gateway(let id) = channel else { return nil }
        if let local = localGatewayStatuses.first(where: { $0.id == id }) {
            return resolvedLocalModel(for: local)
        }
        if let gateway = configuredOnlineGateways.first(where: { $0.id == id }) {
            return resolvedModel(for: gateway) ?? (GatewayModelResolver.isUnselected(gateway.model) ? nil : gateway.model)
        }
        return availableGateways.first(where: { $0.id == id })?.model
    }

    /// 通道当前是否可用：网关看 Keychain，本机 Agent 看真实探测结果。
    func isChannelAvailable(_ channel: DispatchChannel) -> Bool {
        switch channel {
        case .gateway(let id):
            guard let gateway = availableGateways.first(where: { $0.id == id }) else { return false }
            return !gateway.requiresKey || keychainHasKey(id)
        case .agent(let agent):
            return isAgentAvailable(agent)
        }
    }

    /// 默认派发路由：显式通道优先；否则按 `本地模型 / 在线网关 / 自动（本地优先，失败回退在线）`。
    func effectiveDispatchChannel() -> DispatchChannel {
        if selectedChannel != .agent(.ompACP) { return selectedChannel }
        switch dispatchRouteMode {
        case .local:
            if let local = preferredLocalGateway() { return .gateway(id: local.id) }
            return .agent(.ompACP)
        case .online:
            if let online = preferredOnlineGateway() { return .gateway(id: online.id) }
            return .agent(.ompACP)
        case .auto:
            if let local = preferredLocalGateway() { return .gateway(id: local.id) }
            if let online = preferredOnlineGateway() { return .gateway(id: online.id) }
            if isAgentAvailable(.ompACP) { return .agent(.ompACP) }
            if isAgentAvailable(.piCLI) { return .agent(.piCLI) }
            return selectedChannel
        }
    }

    /// 行内切换本次派发通道（不强制改写默认配置，保持外部配置同步可控）。
    func selectChannel(_ channel: DispatchChannel) {
        selectedChannel = channel
        if let agent = channel.agent { selectedDispatchAgent = agent }
    }

    /// 设置页切换默认通道并写入 `app-config.json`。
    func setDefaultChannel(_ channel: DispatchChannel) {
        selectedChannel = channel
        if let agent = channel.agent { selectedDispatchAgent = agent }
        if patchAppConfig(["defaultChannel": channel.rawValue]) {
            showToast("默认通道：\(channelDisplayName(channel))")
        }
    }

    /// 行内「脱敏」胶囊：直接写回配置单源。
    func toggleRedactBeforeSend() {
        _ = patchAppConfig(["redactBeforeSend": !dispatchRedactEnabled])
    }

    /// 行内「自动复制」胶囊：直接写回配置单源。
    func toggleAutoCopyResult() {
        _ = patchAppConfig(["autoCopyResult": !(appConfig?.autoCopyResult ?? true)])
    }
}
