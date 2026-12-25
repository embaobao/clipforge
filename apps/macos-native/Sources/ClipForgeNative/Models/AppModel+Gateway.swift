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
        guard let gateway = gateways.first(where: { $0.id == id }) else { return }
        core.setGatewayLatency(id: id, latency: "测速中…")
        bump()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            // 原型演示值：本地 Ollama 固定低延迟，远端网关 178–297ms（不携带真实 Key 发请求）
            let ms = id == "ol" ? 31 : 178 + Int.random(in: 0..<120)
            self.core.setGatewayLatency(id: id, latency: "\(ms) ms")
            self.bump()
            self.showToast("\(gateway.name) 测速完成")
        }
    }

    func setDefaultGateway(_ id: String) {
        core.setDefaultGateway(id: id)
        bump()
        showToast("已切换默认网关")
    }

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
        bump()
        showToast("已添加网关「\(gateway.name)」")
        return gateway
    }
}
