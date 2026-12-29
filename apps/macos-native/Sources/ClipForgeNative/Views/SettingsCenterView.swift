import SwiftUI
import AppKit

/// 设置中心（940×540）：Apple System Settings 风 4 组 9 项可收起侧栏 + 右侧内容；
/// 侧栏折叠状态持久化到 `cf.settings.sidebarCollapsed`，授权状态实时来自真实服务。
struct SettingsCenterView: View {
    @EnvironmentObject private var model: AppModel
    @State private var modal: SettingsModal?
    @AppStorage("cf.settings.sidebarCollapsed") private var sidebarCollapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                AuxiliaryWindowHeader(
                    title: model.prefsTab.title,
                    sidebarCollapsed: sidebarCollapsed,
                    onToggleSidebar: toggleSidebar
                )
                HStack(spacing: 0) {
                    sidebar
                    ScrollView(.vertical, showsIndicators: false) {
                        sectionContent
                            .padding(.horizontal, 26)
                            .padding(.vertical, 22)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .animation(reduceMotion ? nil : DesignTokens.ease, value: sidebarCollapsed)
            }
        }
        .overlay(alignment: .top) {
            UndoToastBanner().padding(.top, 48)
        }
        .overlay {
            SettingsModalLayer(modal: $modal)
        }
        .environment(\.cfCopyToPasteboard) { text in
            model.copyToPasteboardMarked(text)
            model.showToast("已复制到剪贴板")
            return true
        }
        .onAppear {
            model.reminders.refreshStatus()
            model.refreshDetectedAgents()
            model.refreshPromptConfig()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfOpenSettingsAgents)) { _ in
            model.prefsTab = .agents
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfToggleSettingsSidebar)) { _ in
            toggleSidebar()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfAuxiliaryEscape)) { note in
            guard let reply = note.userInfo?["reply"] as? AuxiliaryEscapeReply, modal != nil else { return }
            modal = nil
            reply.handled = true
        }
    }

    /// 右侧内容：4 组 9 项各自独立分区；网关 / 分组 / 模板通过弹层编辑。
    @ViewBuilder
    private var sectionContent: some View {
        switch model.prefsTab {
        case .general:
            SettingsGeneralSection()
        case .capture:
            SettingsCaptureSection()
        case .groups:
            VStack(spacing: 18) {
                SettingsGroupsSection { modal = $0 }
                SettingsFunnelRulesSection(
                    clips: model.clips,
                    groups: model.groups,
                    customTags: model.customTags,
                    onGroupsChanged: { model.applyFunnelGroups($0) },
                    onRenameTag: { old, new in model.renameTagFilter(from: old, to: new) },
                    onMergeTag: { src, dst in model.mergeTagAcrossClips(from: src, into: dst) },
                    onDeleteTag: { model.deleteTagAcrossClips($0) },
                    onBackfillHistory: { model.backfillFunnelRules($0) }
                )
            }
        case .permissions:
            SettingsPermissionsSection()
        case .privacy:
            // 「按应用规则」紧跟应用黑名单：不采集 / 纯文本回贴 / 禁热键按 bundleID 生效，与内置黑名单取并集。
            VStack(spacing: 15) {
                SettingsPrivacySection()
                SettingsAppRulesSection()
            }
        case .storage:
            SettingsStorageSection()
        case .appearance:
            SettingsAppearanceSection()
        case .gateway:
            SettingsGatewaySection { modal = $0 }
        case .hosts:
            SettingsHostsSection()
        case .agents:
            SettingsAgentsSection { modal = $0 }
        }
    }

    /// 切换并持久化侧栏折叠状态，尊重 reduceMotion。
    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : DesignTokens.ease) { sidebarCollapsed.toggle() }
    }

    /// 可收起侧栏：展开 220pt（分组头 + Squircle + 标题），收起 58pt（仅居中 Squircle）。
    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if sidebarCollapsed {
                VStack(spacing: 4) {
                    ForEach(PrefsGroup.allCases) { group in
                        if group != .clipboard {
                            Rectangle()
                                .fill(CFColor.hairline)
                                .frame(width: 26, height: 0.5)
                                .padding(.vertical, 2)
                        }
                        ForEach(group.tabs) { tab in
                            SettingsSidebarRow(tab: tab, isActive: model.prefsTab == tab, collapsed: true) {
                                model.prefsTab = tab
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(PrefsGroup.allCases) { group in
                        Text(group.title)
                            .font(.cfSans(10.5, .semibold))
                            .foregroundStyle(CFColor.ink3)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.top, group == .clipboard ? 8 : 14)
                            .padding(.bottom, 4)
                        ForEach(group.tabs) { tab in
                            SettingsSidebarRow(tab: tab, isActive: model.prefsTab == tab, collapsed: false) {
                                model.prefsTab = tab
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
        .frame(width: sidebarCollapsed ? 58 : 220, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(CFColor.well)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(CFColor.hairline)
                .frame(width: 0.5)
                .allowsHitTesting(false)
        }
        .clipped()
    }
}

// MARK: - 辅助窗口统一头栏（Settings / Notes 共用）

/// 辅助窗口头栏：40pt 高，含 WindowDragHandle、极简关闭按钮、侧栏折叠按钮与居中标题。
/// 关闭按钮调用 `.cfCloseAuxiliaryWindow`，由 PanelManager 安全 orderOut 并恢复主面板。
struct AuxiliaryWindowHeader: View {
    let title: String
    let sidebarCollapsed: Bool
    let onToggleSidebar: () -> Void

    @State private var hostWindow: NSWindow?
    @State private var closeHovered = false
    @State private var toggleHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Text(title)
                .font(.cfSans(13, .semibold))
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
                .padding(.horizontal, 84)
            HStack(spacing: 4) {
                closeButton
                sidebarToggleButton
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
        }
        .frame(height: 40)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                WindowDragHandle()
                WindowReader { hostWindow = $0 }
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(CFColor.hairline)
                .frame(height: 0.5)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: closeHovered)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: toggleHovered)
    }

    /// Apple 风克制关闭圆点：红灰 12pt，hover 显示 xmark。
    private var closeButton: some View {
        Button {
            NotificationCenter.default.post(name: .cfCloseAuxiliaryWindow, object: hostWindow)
        } label: {
            ZStack {
                Circle()
                    .fill(closeHovered ? Color(red: 1.0, green: 0.36, blue: 0.33) : CFColor.ink3.opacity(0.30))
                    .frame(width: 12, height: 12)
                Image(systemName: "xmark")
                    .font(.system(size: 6.5, weight: .bold))
                    .foregroundStyle(Color.white)
                    .opacity(closeHovered ? 1 : 0)
            }
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { closeHovered = $0 }
        .help("关闭 ⌘W / Esc")
    }

    /// 侧栏折叠按钮（sidebar.left），与 ⌘⇧S 共用同一状态。
    private var sidebarToggleButton: some View {
        Button(action: onToggleSidebar) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(toggleHovered ? CFColor.ink : CFColor.ink2)
                .frame(width: 26, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(toggleHovered ? CFColor.hover : Color.clear)
                }
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { toggleHovered = $0 }
        .help("收起/展开侧栏 ⌘⇧S")
    }
}

/// 读取宿主 NSWindow（供关闭按钮精确指定目标窗口），不拦截点击。
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowProbeView {
        let view = WindowProbeView()
        view.onWindowChange = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowProbeView, context: Context) {
        nsView.onWindowChange = onWindow
    }

    final class WindowProbeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        private weak var lastWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== lastWindow else { return }
            lastWindow = window
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onWindowChange?(self.window)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - 侧栏条目

/// 设置侧栏条目：展开态为彩色 Squircle + 标题；收起态仅居中 Squircle，hover 提示标题。
private struct SettingsSidebarRow: View {
    let tab: PrefsTab
    let isActive: Bool
    let collapsed: Bool
    let onSelect: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            if collapsed {
                SquircleIconBadge(symbol: tab.icon, tint: tab.tint, size: 22)
                    .frame(width: 34, height: 34)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isActive ? CFColor.elevated : (hovering ? CFColor.hover : Color.clear))
                            .shadow(color: isActive ? CFColor.shadowSoft : .clear, radius: 4, x: 0, y: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            } else {
                HStack(spacing: 8) {
                    SquircleIconBadge(symbol: tab.icon, tint: tab.tint, size: 22)
                    Text(tab.title)
                        .font(.cfSans(12.5, isActive ? .semibold : .medium))
                        .foregroundStyle(isActive ? CFColor.ink : CFColor.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? CFColor.elevated : (hovering ? CFColor.hover : Color.clear))
                        .shadow(color: isActive ? CFColor.shadowSoft : .clear, radius: 4, x: 0, y: 2)
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: hovering)
        .help(tab.title)
    }
}
