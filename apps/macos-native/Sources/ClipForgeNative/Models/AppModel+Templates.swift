import Foundation

/// 常用模板初始化与开关：把开箱模板写入统一配置单源，开关状态持久化到禁用列表。
extension AppModel {
    /// 确保全部常用模板已写入 `app-config.json`（幂等，不覆盖用户已编辑内容；内置模板仍是旧版原文时自动升级为新版）。
    func ensureCommonTemplates() {
        guard let config = appConfig else { return }
        var custom = config.customPresets
        var changed = false
        for template in CommonTemplates.all where !custom.contains(where: { $0.id == template.id }) {
            custom.append(template.preset)
            changed = true
        }
        for template in CommonTemplates.all {
            guard let index = custom.firstIndex(where: { $0.id == template.id }),
                  let legacy = template.legacySystemPrompt, custom[index].systemPrompt == legacy else { continue }
            custom[index] = template.preset
            changed = true
        }
        guard changed, let encoded = jsonObject(custom) else { return }
        _ = patchAppConfig(["customPresets": encoded])
    }

    /// 常用模板当前是否启用（未被加入禁用列表）。
    func isTemplateEnabled(_ id: String) -> Bool {
        !(appConfig?.disabledPresetIds ?? []).contains(id)
    }

    /// 切换常用模板启用状态：启用即从禁用列表移除，停用即加入禁用列表。
    func setTemplateEnabled(_ id: String, enabled: Bool) {
        guard let config = appConfig else { return }
        var disabled = config.disabledPresetIds.filter { $0 != id }
        if !enabled { disabled.append(id) }
        _ = patchAppConfig(["disabledPresetIds": disabled])
        showToast(enabled ? "已启用模板" : "已停用模板")
    }

    /// 取常用模板当前生效版本（优先用户编辑后的统一配置版本）。
    func templatePreset(_ template: CommonTemplate) -> PromptPresetModel {
        promptPresets.first(where: { $0.id == template.id }) ?? template.preset
    }
}
