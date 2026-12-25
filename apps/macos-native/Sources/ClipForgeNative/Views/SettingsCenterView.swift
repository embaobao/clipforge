import SwiftUI
import Combine

/// 设置中心按需弹层：添加兼容网关 / 配置 Keychain API Key / 编辑分组规则。
enum SettingsModal: Identifiable {
    case addGateway
    case editKey(GatewayItem)
    case editGroup(ClipGroup)
    case addPreset
    case editPreset(PromptPresetModel)

    var id: String {
        switch self {
        case .addGateway: return "add-gateway"
        case .editKey(let gateway): return "key-\(gateway.id)"
        case .editGroup(let group): return "group-\(group.id)"
        case .addPreset: return "add-preset"
        case .editPreset(let preset): return "preset-\(preset.id)"
        }
    }
}

/// 设置与网关中心（940×540）：左栏 6 分组 + 右侧内容；事件与授权状态均实时来自真实服务。
struct SettingsCenterView: View {
    @EnvironmentObject private var model: AppModel
    @State private var modal: SettingsModal?

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            HStack(spacing: 0) {
                sidebar
                ScrollView(.vertical, showsIndicators: false) {
                    Group {
                        switch model.prefsTab {
                        case .gateway:
                            SettingsGatewaySection { modal = $0 }
                        case .agents:
                            SettingsAgentsSection { modal = $0 }
                        case .sync:
                            SettingsSyncSection()
                        case .groups:
                            SettingsGroupsSection { modal = $0 }
                        case .general:
                            SettingsGeneralSection()
                        case .appearance:
                            SettingsAppearanceSection()
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .overlay(alignment: .top) {
            UndoToastBanner().padding(.top, 10)
        }
        .overlay {
            SettingsModalLayer(modal: $modal)
        }
        .onAppear {
            model.reminders.refreshStatus()
            model.refreshDetectedAgents()
            model.refreshPromptConfig()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfOpenSettingsAgents)) { _ in
            model.prefsTab = .agents
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            SectionLabel("偏好设置")
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ForEach(PrefsTab.allCases) { tab in
                SidebarItemButton(title: tab.title, isActive: model.prefsTab == tab) {
                    model.prefsTab = tab
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .frame(width: 196, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CFColor.well)
    }
}

// MARK: - 自定义弹层（避免系统 Sheet 浮在无框玻璃窗口上的视觉割裂）

private struct SettingsModalLayer: View {
    @Binding var modal: SettingsModal?
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var name = ""
    @State private var modelName = ""
    @State private var url = ""
    @State private var apiKey = ""
    @State private var rule = ""
    @State private var presetId = ""
    @State private var presetLabel = ""
    @State private var presetDescription = ""
    @State private var presetKind: PromptPresetKind = .optimize
    @State private var presetSystemPrompt = ""
    @State private var presetSupportsCustom = true

    private var canSavePreset: Bool {
        !presetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !presetLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !presetSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        if let current = modal {
            ZStack {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()
                    .onTapGesture { modal = nil }
                card(current)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
            .animation(reduceMotion ? nil : DesignTokens.ease, value: modal?.id)
            .onAppear { populate(current) }
            .onChange(of: modal?.id) { _, _ in
                if let modal { populate(modal) }
            }
        }
    }

    private func card(_ current: SettingsModal) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title(for: current))
                .font(.cfSans(14, .semibold))
                .tracking(-0.28)
                .foregroundStyle(CFColor.ink)

            switch current {
            case .addGateway:
                ModalField(label: "网关名称", text: $name, placeholder: "例如：DeepSeek · 生产")
                ModalField(label: "模型 ID", text: $modelName, placeholder: "custom")
                ModalField(label: "Base URL", text: $url, placeholder: "https://")
                ModalField(label: "API Key（写入 Keychain，可留空）", text: $apiKey, secure: true)
                actions {
                    CFButton("取消", kind: .ghost) { modal = nil }
                    CFButton("添加网关", kind: .primary) {
                        _ = model.addGateway(name: name, model: modelName, url: url, apiKey: apiKey)
                        modal = nil
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
            case .editKey(let gateway):
                Text("当前状态：\(model.keychainHasKey(gateway.id) ? "Keychain 已托管" : "未配置（磁盘零明文）")")
                    .font(.cfSans(11.5))
                    .foregroundStyle(CFColor.ink2)
                ModalField(label: "API Key", text: $apiKey, secure: true, placeholder: "粘贴后将仅写入 macOS Keychain")
                actions {
                    CFButton("取消", kind: .ghost) { modal = nil }
                    if model.keychainHasKey(gateway.id) {
                        CFButton("清除 Key", kind: .ghost) {
                            _ = model.clearGatewayAPIKey(for: gateway.id)
                            modal = nil
                        }
                    }
                    CFButton("保存到 Keychain", kind: .primary) {
                        _ = model.saveGatewayAPIKey(apiKey, for: gateway.id)
                        modal = nil
                    }
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
            case .editGroup(let group):
                ModalField(label: "分组名称", text: $name, placeholder: "分组名")
                ModalField(label: "自动规则", text: $rule, placeholder: "例如：来源 Cursor / Slack / Mail")
                actions {
                    CFButton("取消", kind: .ghost) { modal = nil }
                    CFButton("保存", kind: .primary) {
                        model.updateGroup(id: group.id, name: name, rule: rule)
                        modal = nil
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                }
            case .addPreset, .editPreset:
                ModalField(
                    label: "预设 ID（创建后不可修改）",
                    text: $presetId,
                    placeholder: "小写英文 / 数字 / 下划线",
                    disabled: !isNewPreset(current)
                )
                ModalField(label: "显示名称", text: $presetLabel, placeholder: "例如：周报润色")
                ModalField(label: "一句话说明", text: $presetDescription, placeholder: "列表里展示的用途说明")
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        SectionLabel("类别")
                        Picker("", selection: $presetKind) {
                            ForEach(PromptPresetKind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 206)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 5) {
                        SectionLabel("接受补充要求")
                        TogglePill(isOn: $presetSupportsCustom)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel("SYSTEM PROMPT")
                    TextEditor(text: $presetSystemPrompt)
                        .font(.cfSans(12))
                        .foregroundStyle(CFColor.ink)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(height: 126)
                        .background {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(CFColor.well)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                }
                actions {
                    CFButton("取消", kind: .ghost) { modal = nil }
                    CFButton("保存模板", kind: .primary) {
                        let preset = PromptPresetModel(
                            id: presetId.trimmingCharacters(in: .whitespacesAndNewlines),
                            label: presetLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                            description: presetDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                            kind: presetKind,
                            systemPrompt: presetSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                            supportsCustomInstruction: presetSupportsCustom
                        )
                        if model.savePromptPreset(preset) {
                            modal = nil
                        }
                    }
                    .disabled(!canSavePreset)
                    .opacity(canSavePreset ? 1 : 0.5)
                }
            }
        }
        .padding(18)
        .frame(width: modalWidth(current), alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowWinAmbient, radius: 20, x: 0, y: 12)
                .shadow(color: CFColor.shadowWinNear, radius: 4, x: 0, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    private func title(for modal: SettingsModal) -> String {
        switch modal {
        case .addGateway: return "添加兼容网关"
        case .editKey(let gateway): return "配置 \(gateway.name) 的 API Key"
        case .editGroup: return "编辑分组与规则"
        case .addPreset: return "新建提示词模板"
        case .editPreset(let preset): return "编辑模板「\(preset.label)」"
        }
    }

    private func isNewPreset(_ modal: SettingsModal) -> Bool {
        if case .addPreset = modal { return true }
        return false
    }

    private func modalWidth(_ modal: SettingsModal) -> CGFloat {
        switch modal {
        case .addPreset, .editPreset: return 390
        default: return 340
        }
    }

    private func actions<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            content()
        }
        .padding(.top, 2)
    }

    private func populate(_ modal: SettingsModal) {
        switch modal {
        case .addGateway:
            name = ""
            modelName = ""
            url = "https://"
            apiKey = ""
            rule = ""
        case .editKey:
            apiKey = ""
        case .editGroup(let group):
            name = group.name
            rule = group.rule
        case .addPreset:
            presetId = "custom_\(UUID().uuidString.prefix(8).lowercased())"
            presetLabel = ""
            presetDescription = ""
            presetKind = .optimize
            presetSystemPrompt = ""
            presetSupportsCustom = true
        case .editPreset(let preset):
            presetId = preset.id
            presetLabel = preset.label
            presetDescription = preset.description
            presetKind = preset.kind
            presetSystemPrompt = preset.systemPrompt
            presetSupportsCustom = preset.supportsCustomInstruction
        }
    }
}

private struct ModalField: View {
    let label: String
    @Binding var text: String
    var secure: Bool = false
    var placeholder: String = ""
    var disabled: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SectionLabel(label)
            Group {
                if secure {
                    SecureField("", text: $text)
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundColor(CFColor.ink3))
                }
            }
            .textFieldStyle(.plain)
            .font(.cfSans(12.5))
            .foregroundStyle(CFColor.ink)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(CFColor.well)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .disabled(disabled)
            .opacity(disabled ? 0.65 : 1)
        }
    }
}
