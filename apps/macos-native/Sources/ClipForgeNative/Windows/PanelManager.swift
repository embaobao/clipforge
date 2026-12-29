import AppKit
import SwiftUI

/// 窗口管理器：预热双 NSPanel、零遮挡贴边、三态形变、失焦自动收起、全局热键与本地键盘路由。
final class PanelManager: NSObject, NSWindowDelegate {
    let model: AppModel

    var mainPanel: FloatingPanel?
    var companionPanel: FloatingPanel?
    var notesWindow: OverlayWindow?
    var settingsWindow: OverlayWindow?
    var previousApp: NSRunningApplication?

    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var settingsAgentsObserver: NSObjectProtocol?
    private var openSettingsObserver: NSObjectProtocol?
    private var closeAuxObserver: NSObjectProtocol?
    private var hotKeyCenter: GlobalHotKeyCenter?
    private var isStarted = false
    /// Companion 焦点通知监听令牌（见 PanelFocus.swift）。
    var focusObservers: [NSObjectProtocol] = []
    /// 主面板 / Companion 显隐动效代际号：新动画开始即打断旧动画，避免闪烁。
    var mainHideGeneration = 0
    var companionHideGeneration = 0
    /// 最近一次主面板位置（供「记忆位置」模式恢复）。
    var lastMainOrigin: CGPoint?
    /// 悬浮动作条控制器（贴边 / 焦点 / 键盘接线见 PanelManager+ActionBar.swift）。
    var actionBar: FloatingActionBarController?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    deinit {
        stop()
    }

    // MARK: - 生命周期

    func start() {
        guard !isStarted else { return }
        isStarted = true
        setupPanels()
        setupActionBar()
        wireModel()
        applyTheme(model.themeMode)
        installKeyMonitor()
        installFocusObservers()
        let center = GlobalHotKeyCenter(preset: model.hotKeyPreset) { [weak self] in
            self?.toggleMain()
        }
        center.onError = { [weak self] message in
            guard let self, self.model.hotKeyError != message else { return }
            self.model.hotKeyError = message
        }
        hotKeyCenter = center
        center.start()
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleAppResignActive()
        }
        settingsAgentsObserver = NotificationCenter.default.addObserver(
            forName: .cfOpenSettingsAgents,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.openSettingsAgents()
        }
        openSettingsObserver = NotificationCenter.default.addObserver(
            forName: .cfOpenSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showSettings()
        }
        closeAuxObserver = NotificationCenter.default.addObserver(
            forName: .cfCloseAuxiliaryWindow,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.closeAuxiliaryWindow(note.object as? NSWindow)
        }
        showMain()
    }

    func stop() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        hotKeyCenter?.stop()
        hotKeyCenter = nil
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        if let settingsAgentsObserver {
            NotificationCenter.default.removeObserver(settingsAgentsObserver)
            self.settingsAgentsObserver = nil
        }
        if let openSettingsObserver {
            NotificationCenter.default.removeObserver(openSettingsObserver)
            self.openSettingsObserver = nil
        }
        if let closeAuxObserver {
            NotificationCenter.default.removeObserver(closeAuxObserver)
            self.closeAuxObserver = nil
        }
        removeFocusObservers()
        model.stopClipboardWatcher()
        mainPanel?.orderOut(nil)
        actionBar?.panel.orderOut(nil)
        companionPanel?.orderOut(nil)
        notesWindow?.orderOut(nil)
        settingsWindow?.orderOut(nil)
    }

    private func wireModel() {
        model.onCompanionLayout = { [weak self] in
            self?.relayoutCompanion(animated: true)
        }
        model.onClipSwitch = { id in
            ClipForgeSignposts.logger.debug("switchClip \(id, privacy: .public)")
            ClipForgeSignposts.signposter.emitEvent("switchClip")
        }
        model.onThemeChanged = { [weak self] mode in
            self?.applyTheme(mode)
        }
        model.onHotKeyChanged = { [weak self] preset in
            self?.hotKeyCenter?.updatePreset(preset)
        }
        model.onPasteClip = { [weak self] clip, plainText in
            self?.pasteClipAndHide(clip, plainText: plainText)
        }
    }

    // MARK: - 面板预热与配置

    private func setupPanels() {
        let main = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: DesignTokens.mainSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configure(panel: main)
        main.isMovableByWindowBackground = true
        main.delegate = self
        let mainHosting = NSHostingView(rootView: MainPanelView().environmentObject(model))
        mainHosting.frame = NSRect(origin: .zero, size: DesignTokens.mainSize)
        mainHosting.autoresizingMask = [.width, .height]
        main.contentView = mainHosting
        configureContentViewLayer(main)
        main.setFrame(targetMainFrame(), display: false)
        mainPanel = main

        let companionSize = CGSize(width: CompanionMode.preview.width, height: DesignTokens.companionHeight)
        let companion = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: companionSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configure(panel: companion)
        companion.isMovableByWindowBackground = false
        companion.delegate = self
        let companionHosting = NSHostingView(rootView: CompanionView().environmentObject(model))
        companionHosting.frame = NSRect(origin: .zero, size: companionSize)
        companionHosting.autoresizingMask = [.width, .height]
        companion.contentView = companionHosting
        configureContentViewLayer(companion)
        companionPanel = companion

        relayoutCompanion(animated: false)
        companion.orderOut(nil)
    }

    private func configure(panel: NSPanel) {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovable = false
        panel.worksWhenModal = true
        configureContentViewLayer(panel)
    }

    /// 统一配置透明圆角窗壳，确保 WindowServer 按真实 Alpha 绘制系统阴影且不出现矩形黑角。
    private func configureContentViewLayer(_ window: NSWindow) {
        guard let contentView = window.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.layer?.borderWidth = 0
        contentView.layer?.borderColor = NSColor.clear.cgColor
        contentView.layer?.cornerRadius = DesignTokens.rWindow
        contentView.layer?.cornerCurve = .continuous
        contentView.layer?.masksToBounds = true
    }

    func visibleFrame() -> NSRect {
        if let frame = NSScreen.main?.visibleFrame { return frame }
        if let frame = NSScreen.screens.first?.visibleFrame { return frame }
        return NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func companionAnchor(width: CGFloat, mainFrame: NSRect) -> CompanionAnchor {
        let screen = mainPanel?.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(mainFrame) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? visibleFrame()
        return computeCompanionFrame(
            main: mainFrame,
            visible: visible,
            width: width,
            gap: DesignTokens.companionGap
        )
    }

    // MARK: - 显示 / 隐藏主面板与 Companion

    /// 显示主面板、记录唤起前前台应用、预热 Companion 与悬浮动作条，并异步聚焦悬浮搜索胶囊。
    func showMain() {
        if mainPanel == nil { setupPanels() }
        guard let main = mainPanel, let companion = companionPanel else { return }
        let state = ClipForgeSignposts.signposter.beginInterval("showMain")
        recordPreviousAppIfNeeded()
        // 唤起前立即同步检查系统剪贴板，避免最长一个轮询周期的新内容延迟。
        model.clipboardWatcher?.pollNow()
        if notesWindow?.isVisible == true { notesWindow?.orderOut(nil) }
        if settingsWindow?.isVisible == true { settingsWindow?.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        model.collapseCompanionForNextShow()
        model.resetForMainShow()
        let mainWasVisible = main.isVisible
        let mainSizeChanged = main.frame.size != DesignTokens.mainSize
        let target = targetMainFrame()
        presentMainPanel(main, target: target)
        syncActionBarAfterEntrance(anchorFrame: target)
        if !mainWasVisible || mainSizeChanged { main.invalidateShadow() }
        let previousVisible = companion.isVisible
        relayoutCompanion(animated: true)
        main.makeKey()
        postFocusSearch(selectAll: false)
        ClipForgeSignposts.signposter.endInterval("showMain", state)
        ClipForgeSignposts.logger.info("showMain visible=\(main.isVisible, privacy: .public) companion=\(companion.isVisible, privacy: .public) prev=\(previousVisible, privacy: .public)")
    }

    /// 全局热键（按设置预设：⌃V / ⌥Space / 双击 Right ⌥）切换主面板。
    func toggleMain() {
        if let main = mainPanel, main.isVisible, NSApp.isActive {
            hideQuickPanels()
        } else {
            showMain()
        }
    }

    func hideQuickPanels() {
        let state = ClipForgeSignposts.signposter.beginInterval("toggleCompanion")
        model.collapseCompanionForNextShow()
        hideMainPanel(animated: true)
        actionBar?.hide()
        relayoutCompanion(animated: true)
        ClipForgeSignposts.signposter.endInterval("toggleCompanion", state)
    }

    /// 失焦自动收起：置顶参考时仅收起主面板，Companion 继续悬浮在桌面上。
    private func handleAppResignActive() {
        orderOutMainPanelNow()
        model.collapseCompanionForNextShow()
        relayoutCompanion(animated: true)
    }

    /// 按当前 CompanionMode 宽度与 AnchorMath 结果重排 / 显隐 Companion（右 +10pt，溢出左翻 -10pt）。
    func relayoutCompanion(animated: Bool) {
        guard let main = mainPanel, let companion = companionPanel else { return }
        let width = model.companionMode.width
        let anchor = companionAnchor(width: width, mainFrame: main.frame)
        if model.anchorFlipped != anchor.flipped {
            model.anchorFlipped = anchor.flipped
        }

        let wasVisible = companion.isVisible
        let previousWidth = companion.frame.width
        let shouldShow = model.companionOpen && (main.isVisible || model.pinnedRef)

        if shouldShow {
            presentCompanion(companion, anchor: anchor, animated: animated)
            if !wasVisible || previousWidth != width { companion.invalidateShadow() }
        } else {
            dismissCompanion(companion, anchor: anchor, animated: animated)
        }
        syncToastHost()

        let changed = (wasVisible != shouldShow) || (wasVisible && previousWidth != width)
        if changed {
            ClipForgeSignposts.logger.info("toggleCompanion visible=\(companion.isVisible, privacy: .public) mode=\(self.model.companionMode.rawValue, privacy: .public) flipped=\(anchor.flipped, privacy: .public)")
            ClipForgeSignposts.signposter.emitEvent("toggleCompanion")
        }
    }

    // MARK: - 独立按需窗口：随记中心 / 设置中心

    private func makeAuxiliaryWindow<Content: View>(
        title: String,
        size: CGSize,
        rootView: Content
    ) -> OverlayWindow {
        let window = OverlayWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .none
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.fullScreenAuxiliary]
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        configureContentViewLayer(window)
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        return window
    }

    func showNotes() {
        if notesWindow == nil {
            let window = makeAuxiliaryWindow(
                title: "随记与 Todo",
                size: DesignTokens.notesSize,
                rootView: NotesCenterView().environmentObject(model)
            )
            window.center()
            notesWindow = window
        }
        recordPreviousAppIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        orderOutMainPanelNow()
        model.collapseCompanionForNextShow()
        relayoutCompanion(animated: true)
        notesWindow?.makeKeyAndOrderFront(nil)
        notesWindow?.invalidateShadow()
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = makeAuxiliaryWindow(
                title: "偏好与网关",
                size: DesignTokens.settingsSize,
                rootView: SettingsCenterView().environmentObject(model)
            )
            window.center()
            settingsWindow = window
        }
        recordPreviousAppIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        orderOutMainPanelNow()
        model.collapseCompanionForNextShow()
        relayoutCompanion(animated: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        settingsWindow?.invalidateShadow()
    }

    /// 打开设置中心并定位到「外部 Agent」分组；Companion 模板按钮通过通知转发到这里。
    func openSettingsAgents() {
        model.prefsTab = .agents
        showSettings()
    }

    func toggleNotes() {
        if let notes = notesWindow, notes.isVisible {
            notes.orderOut(nil)
            showMain()
        } else {
            showNotes()
        }
    }

    /// 关闭辅助窗口（Settings / Notes）：优先关闭显式目标或 keyWindow，其次关闭可见辅助窗口，并恢复主面板。
    func closeAuxiliaryWindow(_ target: NSWindow? = nil) {
        let candidate = target ?? NSApp.keyWindow
        let resolved: NSWindow?
        if candidate === notesWindow {
            resolved = notesWindow
        } else if candidate === settingsWindow {
            resolved = settingsWindow
        } else if settingsWindow?.isVisible == true {
            resolved = settingsWindow
        } else if notesWindow?.isVisible == true {
            resolved = notesWindow
        } else {
            resolved = nil
        }
        guard let window = resolved else { return }
        if window === settingsWindow {
            // 关闭窗口前同步收起设置弹层，避免下次打开残留模态状态。
            NotificationCenter.default.post(
                name: .cfAuxiliaryEscape,
                object: window,
                userInfo: ["reply": AuxiliaryEscapeReply()]
            )
        }
        window.orderOut(nil)
        showMain()
    }

    func applyTheme(_ mode: ThemeMode) {
        let appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        for window in [mainPanel, companionPanel, notesWindow, settingsWindow, actionBar?.panel].compactMap({ $0 }) {
            window.appearance = appearance
        }
        syncActionBar(animated: false)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainPanel else { return }
        persistMainOrigin(window.frame.origin)
        relayoutCompanion(animated: false)
        syncActionBar(animated: false)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        syncToastHost()
        // 悬浮动作条（胶囊输入 / 圆钮）成为 key 属于主面板交互的延伸：绝不触发主面板自动收起。
        guard window !== actionBar?.panel else { return }
        guard window === mainPanel else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let main = self.mainPanel, main.isVisible, !main.isKeyWindow else { return }
            if self.companionPanel?.isKeyWindow == true { return }
            if self.notesWindow?.isKeyWindow == true || self.settingsWindow?.isKeyWindow == true { return }
            if self.actionBar?.panel.isKeyWindow == true { return }
            guard let key = NSApp.keyWindow else {
                if !NSApp.isActive { self.handleAppResignActive() }
                return
            }
            if key === self.companionPanel || key === self.notesWindow || key === self.settingsWindow { return }
            self.mainHideGeneration += 1
            main.orderOut(nil)
            main.alphaValue = 1
            self.model.collapseCompanionForNextShow()
            self.relayoutCompanion(animated: false)
        }
    }

    // MARK: - 本地键盘监听

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }
}

/// 辅助窗口通知：关闭 / 侧栏切换 / Esc 询问（Views 与键盘路由共用）。
extension Notification.Name {
    /// 关闭当前 Settings / Notes 辅助窗口（object 可传目标 NSWindow）。
    static let cfCloseAuxiliaryWindow = Notification.Name("dev.clipforge.closeAuxiliaryWindow")
    /// 切换设置中心侧栏折叠状态。
    static let cfToggleSettingsSidebar = Notification.Name("dev.clipforge.toggleSettingsSidebar")
    /// 切换随记中心侧栏折叠状态。
    static let cfToggleNotesSidebar = Notification.Name("dev.clipforge.toggleNotesSidebar")
    /// Esc 到达辅助窗口：弹窗可消费并写回 reply。
    static let cfAuxiliaryEscape = Notification.Name("dev.clipforge.auxiliaryEscape")
}

/// Esc 同步回执：弹窗关闭后置 handled，键盘路由据此决定是否关闭辅助窗口。
final class AuxiliaryEscapeReply {
    var handled = false
}
