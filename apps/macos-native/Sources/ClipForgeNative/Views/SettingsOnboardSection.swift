import SwiftUI

/// 普通用户友好区：一键开箱常用模板（开关 + 预览/编辑）、可视化快捷提示词编排器（折叠直达）与三个直白的自动衔接开关。
struct SettingsOnboardSection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void
    /// 快捷提示词编排器折叠态。
    @State private var editorExpanded = false
    /// 编排器初始选中模板（「存为快捷提示词」/ 面板「管理快捷提示词…」直达时定位；变化时以 `.id` 重建编排器）。
    @State private var editorSelectedID: String?
    /// 编排器直达请求（见 `PromptEditorLaunch`），消费后清空。
    @AppStorage(PromptEditorLaunch.key) private var editorRequest = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            templatesSection
            editorSection
            autoActionsSection
            SettingsSmartActionsSection()
        }
        .onAppear {
            if model.appConfig == nil { model.refreshAppConfig() }
            model.ensureCommonTemplates()
            consumeEditorRequest()
        }
        .onChange(of: editorRequest) { _, _ in consumeEditorRequest() }
    }

    // MARK: - 快捷提示词编排器

    /// 可视化编排快捷提示词（折叠卡片）：左栏模板列表 + 右栏三段卡片；预览取真实剪贴板，「试跑一次」按协议真实执行（结果按模板约定的去向落点）。
    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("快捷提示词")
                .padding(.horizontal, 2)
            Text("主面板输入 / 或点悬浮条 ⋯ 即可调用；每条模板自己约定结果去向：复制 / 置顶 / 详情回显 / 直接键入。")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
                .padding(.horizontal, 2)
            PreferenceGroupCard {
                DisclosureGroup(isExpanded: $editorExpanded) {
                    PromptProtocolEditorView(
                        previewContext: model.activeClipboardContext,
                        initialSelectedID: editorSelectedID,
                        onTemplatesChanged: { _ in model.bump() },
                        onTestRun: { model.executePromptTemplate($0) }
                    )
                    .id(editorSelectedID)
                    .frame(height: 420)
                    .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        Text("可视化编排快捷提示词")
                            .font(.cfSans(11.5, .medium))
                            .foregroundStyle(CFColor.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("\(model.promptTemplates.count) 条 · 点开调整说法与去向")
                            .font(.cfSans(10))
                            .foregroundStyle(CFColor.ink3)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    /// 消费直达请求：展开编排器并定位到请求的模板（`*` 只展开）。
    private func consumeEditorRequest() {
        guard !editorRequest.isEmpty else { return }
        editorExpanded = true
        editorSelectedID = editorRequest == "*" ? nil : editorRequest
        editorRequest = ""
    }

    // MARK: - 常用模板

    private var templatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("一键开箱常用模板")
                Spacer(minLength: 0)
                Text("前两位是悬浮条 ⌥1 / ⌥2 置顶模板，点「预览 / 编辑」即可改说法")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                ForEach(Array(CommonTemplates.all.enumerated()), id: \.element.id) { index, template in
                    if index == CommonTemplates.pinnedCount {
                        RowDivider()
                        sectionCaption("更多常用模板 · 打开开关后在「优化」面板可用")
                    } else if index > 0 {
                        RowDivider()
                    }
                    templateRow(template)
                }
            }
        }
    }

    /// 模板卡内的小节说明。
    private func sectionCaption(_ text: String) -> some View {
        Text(text)
            .font(.cfSans(10.5))
            .foregroundStyle(CFColor.ink3)
            .padding(.horizontal, 12)
            .padding(.top, 8)
    }

    private func templateRow(_ template: CommonTemplate) -> some View {
        let preset = model.templatePreset(template)
        let enabled = model.isTemplateEnabled(template.id)
        let shortcut = CommonTemplates.spotlightShortcut(for: template.id)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(template.title)
                        .font(.cfSans(12.5, .semibold))
                        .foregroundStyle(enabled ? CFColor.ink : CFColor.ink3)
                        .lineLimit(1)
                    if let shortcut {
                        KeyCap(shortcut)
                        StatusPill(text: "悬浮条直达", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                    }
                    if !enabled {
                        StatusPill(text: "已停用", fg: CFColor.ink2, bg: CFColor.well)
                    }
                }
                Text(preset.description.isEmpty ? template.subtitle : preset.description)
                    .font(.cfSans(11))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                Text(previewText(preset))
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            CFButton("预览 / 编辑", height: 24) {
                onPresent(.editPreset(preset))
            }
            TogglePill(isOn: Binding(
                get: { model.isTemplateEnabled(template.id) },
                set: { enabled in
                    model.ensureCommonTemplates()
                    model.setTemplateEnabled(template.id, enabled: enabled)
                }
            ))
            .help(enabled ? "已启用，点击停用" : "已停用，点击启用")
        }
        .padding(.vertical, 9)
    }

    private func previewText(_ preset: PromptPresetModel) -> String {
        let text = preset.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return "示例说明：\(text.prefix(64))…"
    }

    // MARK: - 自动衔接开关

    private var autoActionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("自动衔接开关")
                .padding(.horizontal, 2)
            PreferenceGroupCard {
                PreferenceRow(
                    title: "点模板直接执行",
                    subtitle: "点模板按钮立刻带上剪贴板内容执行；按住 Shift 只填入输入框微调。"
                ) {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.oneClickTemplate ?? true },
                        set: { _ = model.patchAppConfig(["oneClickTemplate": $0]) }
                    ))
                }
                RowDivider()
                PreferenceRow(
                    title: "结果通过检查后自动复制",
                    subtitle: "输出通过安全检查才写入剪贴板；发现问题或失败绝不覆盖。"
                ) {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.autoCopyResult ?? true },
                        set: { _ = model.patchAppConfig(["autoCopyResult": $0]) }
                    ))
                }
                RowDivider()
                PreferenceRow(
                    title: "发送前自动隐藏密码/密钥",
                    subtitle: "发送给 AI 前自动把密码、令牌等敏感信息替换成占位符。"
                ) {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.redactBeforeSend ?? true },
                        set: { _ = model.patchAppConfig(["redactBeforeSend": $0]) }
                    ))
                }
            }
        }
    }
}
