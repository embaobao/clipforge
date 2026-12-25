import Foundation

/// 翻译网关设置：4 通道启停/排序、目标语言、代码注释、并发与缓存维护。
/// 通道顺序与启停持久化到 `cf.translate.channels`，其余与 `app-config.json` 单源同步。
extension AppModel {
    /// 当前翻译配置（缺省回退安全默认值）。
    var translateConfig: TranslateConfigModel { appConfig?.translate ?? TranslateConfigModel() }

    /// 保存通道顺序与启停：写 UserDefaults 并同步 `app-config.json`。
    func saveTranslateChannels(_ channels: [TranslateChannelConfig]) {
        let normalized = TranslateChannelStore.normalized(channels)
        TranslateChannelStore.save(normalized)
        translateChannels = normalized
        syncTranslateConfig()
    }

    /// 切换单通道启停。
    func setTranslateChannelEnabled(_ kind: TranslateChannelKind, enabled: Bool) {
        var list = translateChannels
        guard let index = list.firstIndex(where: { $0.kind == kind }) else { return }
        list[index].enabled = enabled
        saveTranslateChannels(list)
    }

    /// 上移 / 下移通道（delta = -1 / +1）。
    func moveTranslateChannel(_ kind: TranslateChannelKind, delta: Int) {
        var list = translateChannels
        guard let index = list.firstIndex(where: { $0.kind == kind }) else { return }
        let target = index + delta
        guard list.indices.contains(target) else { return }
        list.swapAt(index, target)
        saveTranslateChannels(list)
    }

    /// 更新目标语言并同步 pipeline 配置。
    func setTranslateTargetLang(_ lang: String) {
        let trimmed = lang.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var cfg = translateConfig
        cfg.targetLang = trimmed
        patchTranslateConfig(cfg)
    }

    /// 更新代码注释翻译开关。
    func setTranslateCodeComments(_ enabled: Bool) {
        var cfg = translateConfig
        cfg.translateCodeComments = enabled
        patchTranslateConfig(cfg)
    }

    /// 更新并发上限（1...16，持久化 `cf.translate.maxConcurrency` 并热更新调度器）。
    func setTranslateMaxConcurrency(_ value: Int) {
        let clamped = TranslateScheduler.clamp(value)
        translateMaxConcurrency = clamped
        UserDefaults.standard.set(clamped, forKey: TranslateScheduler.concurrencyKey)
        Task { await TranslateScheduler.shared.updateMaxConcurrency(clamped) }
    }

    /// 清理过期翻译缓存并提示结果。
    func pruneExpiredTranslateCache() {
        let ttl = UInt64(max(1, Int(translateConfig.cacheTtlDays)))
        let removed = TranslateGateway.pruneExpiredCache(ttlDays: ttl)
        showToast(removed > 0 ? "已清理 \(removed) 条过期翻译缓存" : "没有过期翻译缓存")
    }

    /// 把通道状态映射到 `app-config.json` 的翻译配置（免费回退 / 主备网关 id）。
    private func syncTranslateConfig() {
        var cfg = translateConfig
        let kinds = Set(translateChannels.filter(\.enabled).map(\.kind))
        cfg.freeFallbackEnabled = kinds.contains(.freeOnline)
        let gateways = (appConfig?.gateways ?? []).filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
        if let primary = gateways.first(where: { $0.isDefault }) ?? gateways.first {
            cfg.primaryGatewayId = primary.id
        }
        if let fallback = gateways.dropFirst().first {
            cfg.fallbackGatewayId = fallback.id
        }
        patchTranslateConfig(cfg)
    }

    private func patchTranslateConfig(_ config: TranslateConfigModel) {
        guard let encoded = jsonObject(config) else { return }
        _ = patchAppConfig(["translate": encoded])
    }
}
