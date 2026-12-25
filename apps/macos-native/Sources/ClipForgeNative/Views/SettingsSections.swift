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

private struct MetricBox: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value)
                .font(.cfMono(18, .semibold))
                .tracking(-0.36)
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
            Text(label)
                .font(.cfSans(10.5, .regular))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(CFColor.well)
        }
    }
}

// MARK: - 1. 网关与模型

struct SettingsGatewaySection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "网关与模型中心",
                subtitle: "API Key 直存 macOS Keychain，磁盘零明文；单次动作支持低延迟路由与超时降级。"
            )
            HStack(spacing: 8) {
                MetricBox(value: model.defaultGateway?.latency ?? "—", label: "主力网关 TTFT")
                MetricBox(value: "14.2k", label: "近 7 天 Tokens")
                MetricBox(value: "$0.08", label: "预估成本")
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                alignment: .leading,
                spacing: 10
            ) {
                ForEach(model.gateways) { gateway in
                    GatewayCardView(
                        gateway: gateway,
                        isDefault: gateway.isDefault,
                        hasKey: model.keychainHasKey(gateway.id),
                        onSetDefault: { model.setDefaultGateway(gateway.id) },
                        onPing: { model.pingGateway(gateway.id) },
                        onConfigureKey: { onPresent(.editKey(gateway)) }
                    )
                }
                AddGatewayCard {
                    onPresent(.addGateway)
                }
            }
        }
    }
}

private struct GatewayCardView: View {
    let gateway: GatewayItem
    let isDefault: Bool
    let hasKey: Bool
    let onSetDefault: () -> Void
    let onPing: () -> Void
    let onConfigureKey: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                DotIndicator()
                Text(gateway.name)
                    .font(.cfSans(13, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isDefault {
                    StatusPill(text: "默认", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                } else {
                    CFButton("设为默认", kind: .ghost, height: 24, action: onSetDefault)
                }
            }
            Text("\(gateway.model) · \(statusText)")
                .font(.cfSans(11.2, .regular))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
            HStack(spacing: 4) {
                Text(gateway.latency)
                    .font(.cfMono(10.5, .medium))
                    .tracking(0.42)
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if gateway.requiresKey {
                    CFButton(hasKey ? "更新 Key" : "配置 Key", kind: .ghost, height: 25, action: onConfigureKey)
                }
                CFButton("一键测速", height: 25, action: onPing)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowSoft, radius: 5, x: 0, y: 2)
        }
    }

    private var statusText: String {
        if !gateway.requiresKey { return "本地免 Key" }
        return hasKey ? "Keychain 已托管" : "Keychain 未配置"
    }
}

private struct AddGatewayCard: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("+ 添加兼容网关")
                .font(.cfSans(12.5, .medium))
                .foregroundStyle(CFColor.ink2)
                .frame(maxWidth: .infinity, minHeight: 108)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                        .fill(hovering ? CFColor.wellStrong : CFColor.well)
                }
                .contentShape(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous))
        }
        .buttonStyle(PressScaleStyle(scale: 0.98))
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
    }
}

// MARK: - 3. 提醒事项与备忘录（真实 EventKit 授权状态）

struct SettingsSyncSection: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("cf.sync.reminders") private var remindersOn = true
    @AppStorage("cf.sync.notes") private var notesOn = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "Apple 提醒事项与备忘录",
                subtitle: "Todo 走官方 EventKit 双向实时同步；长文案按需同步至备忘录专属文件夹。"
            )
            PreferenceGroupCard {
                PreferenceRow(title: "双向同步 Apple 提醒事项", subtitle: "专属列表：ClipForge · iCloud 全设备实时同步") {
                    TogglePill(isOn: $remindersOn)
                }
                RowDivider()
                PreferenceRow(title: "一键归档到 Apple 备忘录", subtitle: "专属文件夹：ClipForge · 记录 ID 幂等更新不重复") {
                    TogglePill(isOn: $notesOn)
                }
                RowDivider()
                PreferenceRow(
                    title: "自动化权限状态",
                    subtitle: "EventKit \(model.reminders.statusText) · Notes Automation 按需授权（首次同步弹窗）"
                ) {
                    HStack(spacing: 6) {
                        StatusPill(
                            text: model.reminders.isAuthorized ? "READY" : "待授权",
                            fg: model.reminders.isAuthorized ? CFColor.green : CFColor.amber,
                            bg: model.reminders.isAuthorized ? CFColor.greenSoft : CFColor.amberSoft
                        )
                        CFButton(buttonTitle) {
                            if model.reminders.isAuthorized {
                                model.refreshRemindersStatus()
                            } else {
                                model.requestRemindersAccess()
                            }
                        }
                    }
                }
            }
        }
    }

    private var buttonTitle: String {
        if model.reminders.isAuthorized { return "重新检查" }
        if model.reminders.isDeniedOrRestricted { return "打开系统设置" }
        return "申请权限"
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
                    HStack(spacing: 4) {
                        ForEach(HotKeyPreset.allCases) { preset in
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
                    }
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
        }
    }

    /// 当前预设说明：默认 ⌃V 时提醒终端翻页冲突可切回 ⌥Space。
    private var hotKeySubtitle: String {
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
            }
        }
    }
}
