import SwiftUI

// MARK: - 设置页共享构件

struct SettingsTitleBlock: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.cfSans(18, .semibold))
                .tracking(-0.4)
                .foregroundStyle(CFColor.ink)
            Text(subtitle)
                .font(.cfSans(12.5, .regular))
                .foregroundStyle(CFColor.ink2)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 原型 `.group-card`：抬升玻璃卡片 + 0.5pt 行分隔。
struct PreferenceGroupCard<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowSoft, radius: 5, x: 0, y: 2)
        }
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(CFColor.hairline)
            .frame(height: 0.5)
    }
}

/// 原型 `.group-row`：48pt 最小行高，左标题/描述 + 右控件。
struct PreferenceRow<Accessory: View>: View {
    let title: String
    let subtitle: String
    var showsDot: Bool
    var dotOk: Bool
    var subtitleTruncates: Bool
    private let accessory: () -> Accessory

    init(
        title: String,
        subtitle: String,
        showsDot: Bool = false,
        dotOk: Bool = true,
        subtitleTruncates: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.showsDot = showsDot
        self.dotOk = dotOk
        self.subtitleTruncates = subtitleTruncates
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if showsDot { DotIndicator(ok: dotOk) }
                    Text(title)
                        .font(.cfSans(13, .medium))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.cfSans(11.2, .regular))
                    .foregroundStyle(CFColor.ink2)
                    .lineSpacing(1.5)
                    .lineLimit(subtitleTruncates ? 1 : nil)
                    .truncationMode(subtitleTruncates ? .middle : .tail)
                    .fixedSize(horizontal: false, vertical: !subtitleTruncates)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.vertical, 10)
        .frame(minHeight: 48)
    }
}

// MARK: - 3. 兼容旧 sync 引用（已迁移至权限中心）

/// 兼容旧 `SettingsSyncSection` 引用：提醒事项 / 备忘录 / 辅助功能 / 开机自启统一由权限中心承载。
struct SettingsSyncSection: View {
    var body: some View {
        SettingsPermissionsSection()
    }
}

// MARK: - 4. 分组与规则

struct SettingsGroupsSection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "分组与自动规则",
                subtitle: "主面板支持拖拽归组与双击改名；解散分组不会删除条目。"
            )
            PreferenceGroupCard {
                if model.groups.isEmpty {
                    Text("暂无分组")
                        .font(.cfSans(12))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 14)
                }
                ForEach(Array(model.groups.enumerated()), id: \.element.id) { index, group in
                    if index > 0 { RowDivider() }
                    PreferenceRow(title: group.name, subtitle: group.rule) {
                        HStack(spacing: 4) {
                            CFButton("编辑", height: 25) {
                                onPresent(.editGroup(group))
                            }
                            CFButton("解散", kind: .ghost, height: 25) {
                                model.dissolveGroup(group.id)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 5. 通用与热键

struct SettingsGeneralSection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.general.redact") private var autoRedact = true
    @AppStorage("cf.general.favProtect") private var favProtect = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "通用与热键",
                subtitle: "全局唤起快捷键、主面板唤起位置与本地每日自动备份。"
            )
            PreferenceGroupCard {
                PreferenceRow(title: "唤起位置", subtitle: "跟随鼠标在指针所在屏幕弹出，或固定居中 / 记住上次拖动位置") {
                    HStack(spacing: 4) {
                        ForEach(PanelPlacement.allCases, id: \.self) { placement in
                            let active = model.panelPlacement == placement
                            Button {
                                model.setPanelPlacement(placement)
                            } label: {
                                Text(placement.title)
                                    .font(.cfSans(11.5, active ? .semibold : .medium))
                                    .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? CFColor.elevated : CFColor.well)
                                            .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
                                    }
                            }
                            .buttonStyle(NoChromeButtonStyle())
                            .help("主面板在\(placement.title)位置弹出")
                        }
                    }
                }
                RowDivider()
                PreferenceRow(title: "唤起快捷键", subtitle: hotKeySubtitle) {
                    HStack(spacing: 5) {
                        ForEach(HotKeyPreset.allCases.filter { $0 != .custom }) { preset in
                            let active = model.hotKeyPreset == preset
                            Button {
                                model.setHotKeyPreset(preset)
                            } label: {
                                Text(preset.title)
                                    .font(.cfSans(11.5, active ? .semibold : .medium))
                                    .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? CFColor.elevated : CFColor.well)
                                            .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
                                    }
                            }
                            .buttonStyle(NoChromeButtonStyle())
                            .help(preset.detail)
                        }
                        HotKeyRecorderButton()
                    }
                }
                if let error = model.hotKeyError {
                    RowDivider()
                    hotKeyErrorRow(error)
                }
                RowDivider()
                PreferenceRow(title: "敏感 Key 自动拦截", subtitle: "派发外部 Agent 前提示脱敏") {
                    TogglePill(isOn: $autoRedact)
                }
                RowDivider()
                PreferenceRow(title: "永久收藏保护", subtitle: "过期清理与解散分组永不删收藏") {
                    TogglePill(isOn: $favProtect)
                }
            }
            SettingsUpdateRow()
        }
    }

    /// 快捷键录制 / 注册失败的就地红色提示（例如裸单键、系统冲突、Carbon OSStatus）。
    private func hotKeyErrorRow(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(CFColor.red)
            Text(message)
                .font(.cfSans(11, .medium))
                .foregroundStyle(CFColor.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    /// 当前预设说明：默认 ⌃V 时提醒终端翻页冲突；自定义时展示录制符号串。
    private var hotKeySubtitle: String {
        if model.hotKeyPreset == .custom {
            return "自定义组合键：\(model.customHotKey?.display ?? "未录制")；点击录制可随时更换"
        }
        if model.hotKeyPreset == .controlV {
            return "默认 ⌃V；若终端里 ⌃V 用于翻页，可切回 ⌥Space"
        }
        return model.hotKeyPreset.detail
    }
}

// MARK: - 6. 外观与材质（实时模糊滑块 + 深浅切换）

struct SettingsAppearanceSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "外观与材质",
                subtitle: "柔和雾白玻璃与无硬边框层次。"
            )
            PreferenceGroupCard {
                PreferenceRow(title: "深浅外观", subtitle: "默认浅色，可即时切换深色") {
                    CFButton(model.themeMode == .dark ? "切回浅色" : "切到深色") {
                        model.setTheme(model.themeMode == .dark ? .light : .dark)
                    }
                }
                RowDivider()
                PreferenceRow(title: "玻璃模糊强度", subtitle: "\(Int(model.blurPx))px") {
                    Slider(
                        value: Binding(get: { model.blurPx }, set: { model.setBlur($0) }),
                        in: 16...64,
                        step: 1
                    )
                    .frame(width: 180)
                    .tint(CFColor.blue)
                }
                RowDivider()
                PreferenceRow(title: "列表密度", subtitle: "舒适 54pt / 紧凑 42pt，切换后列表实时生效") {
                    HStack(spacing: 4) {
                        ForEach(ListDensity.allCases) { density in
                            let active = model.listDensity == density
                            Button {
                                model.setListDensity(density)
                            } label: {
                                Text(density.title)
                                    .font(.cfSans(11.5, active ? .semibold : .medium))
                                    .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? CFColor.elevated : CFColor.well)
                                            .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
                                    }
                            }
                            .buttonStyle(NoChromeButtonStyle())
                            .help("\(density.title)行高 \(Int(density.rowHeight))pt")
                        }
                    }
                }
                RowDivider()
                PreferenceRow(title: "轻量音效", subtitle: "复制 / 回贴时轻响一声（Pop / Tink），默认关闭") {
                    TogglePill(isOn: Binding(
                        get: { model.soundEffectsEnabled },
                        set: { model.setSoundEffectsEnabled($0) }
                    ))
                }
            }
        }
    }
}
