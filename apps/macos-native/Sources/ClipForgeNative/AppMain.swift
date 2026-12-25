import SwiftUI
import AppKit
import Combine
import ApplicationServices

/// 应用入口：仅菜单栏常驻（LSUIElement），启动即预热 Main + Companion 双 NSPanel 并立即显示主面板。
@main
struct ClipForgeNativeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            Button("唤起主面板") { appDelegate.showMain() }
            Button(appDelegate.menuBarPaused ? "恢复监听" : "暂停监听") {
                appDelegate.toggleListenPaused()
            }
            Button("区域截图") { appDelegate.captureScreenRegion() }
            Divider()
            Text("当前快捷键：\(appDelegate.hotKeyTitle)")
            Button("权限与入门引导…") { appDelegate.showOnboarding() }
            Button("快捷键速查…") { appDelegate.showShortcuts() }
            Divider()
            Button("随记与 Todo") { appDelegate.showNotes() }
            Button("偏好与网关") { appDelegate.showSettings() }
            Divider()
            Button("退出 ClipForge") { appDelegate.quit() }
        } label: {
            MenuBarStatusLabel(delegate: appDelegate)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// 菜单栏状态图标：正常态用自定义模板图标；暂停监听时切换系统 `pause.circle` 静音指示。
private struct MenuBarStatusLabel: View {
    @ObservedObject var delegate: AppDelegate

    var body: some View {
        if delegate.menuBarPaused {
            Image(systemName: "pause.circle")
                .accessibilityLabel("ClipForge 已暂停监听")
        } else {
            Image(nsImage: AppAssets.menuBarImage())
                .accessibilityLabel("ClipForge")
        }
    }
}

/// AppKit 委托：创建 AppModel / PanelManager，设置新品牌图标、菜单栏暂停态与入门引导。
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private(set) var model: AppModel?
    private(set) var panelManager: PanelManager?
    private var onboardingController: OnboardingWindowController?
    private var cancellables = Set<AnyCancellable>()

    /// 菜单栏图标与菜单项使用的监听暂停态。
    @Published private(set) var menuBarPaused = false
    /// 菜单栏动态展示的全局快捷键短名。
    @Published private(set) var hotKeyTitle = HotKeyPreset.defaultPreset.shortTitle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let icon = AppAssets.appIcon() { NSApp.applicationIconImage = icon }
        installMainMenu()

        let model = AppModel()
        let manager = PanelManager(model: model)
        self.model = model
        self.panelManager = manager
        model.onListenPausedChanged = { [weak self] paused in
            self?.menuBarPaused = paused
        }
        model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let model = self.model else { return }
                self.syncMenuState(from: model)
            }
        }.store(in: &cancellables)
        syncMenuState(from: model)
        manager.start()

        // 首次启动未授权时温和弹出一次引导，并记录 cf.onboardingShown。
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "cf.onboardingShown") {
            defaults.set(true, forKey: "cf.onboardingShown")
            let needsAuth = !AXIsProcessTrusted() || !model.reminders.isAuthorized
            if needsAuth {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.showOnboarding()
                }
            }
        }

        ClipForgeSignposts.logger.info("ClipForge Native v2 launched · hotkey \(model.hotKeyPreset.title, privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        onboardingController?.close()
        panelManager?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func showMain() {
        panelManager?.showMain()
    }

    func showNotes() {
        panelManager?.showNotes()
    }

    func showSettings() {
        panelManager?.showSettings()
    }

    func showShortcuts() {
        panelManager?.toggleShortcutHelpOverlay()
    }

    /// 打开统一权限与入门引导窗（菜单栏随时可重开）。
    func showOnboarding() {
        guard let model else { return }
        if onboardingController == nil {
            onboardingController = OnboardingWindowController()
        }
        onboardingController?.show(model: model)
    }

    /// 菜单栏切换剪贴板监听暂停态。
    func toggleListenPaused() {
        guard let model else { return }
        model.toggleListenPaused()
        menuBarPaused = model.isListenPaused
    }

    /// 菜单栏触发非阻塞区域截图并自动收录到剪贴板库。
    func captureScreenRegion() {
        model?.captureScreenRegion(ocr: false)
    }

    func quit() {
        NSApp.terminate(nil)
    }

    private func syncMenuState(from model: AppModel) {
        let paused = model.isListenPaused
        if menuBarPaused != paused { menuBarPaused = paused }
        let title = model.hotKeyPreset.shortTitle
        if hotKeyTitle != title { hotKeyTitle = title }
    }

    @objc private func openSettingsFromMenu() {
        showSettings()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        let about = NSMenuItem(
            title: "关于 ClipForge",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        about.target = NSApp
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "偏好与网关…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 ClipForge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: NSSelectorFromString("cut:"), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "复制", action: NSSelectorFromString("copy:"), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: NSSelectorFromString("paste:"), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: NSSelectorFromString("selectAll:"), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }
}
