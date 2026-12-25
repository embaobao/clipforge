import SwiftUI
import AppKit

/// 应用入口：仅菜单栏常驻（LSUIElement），启动即预热 Main + Companion 双 NSPanel 并立即显示主面板。
@main
struct ClipForgeNativeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("ClipForge", systemImage: "doc.on.clipboard") {
            Button("唤起主面板") { appDelegate.showMain() }
            Button("快捷键速查…") { appDelegate.showShortcuts() }
            Divider()
            Button("随记与 Todo") { appDelegate.showNotes() }
            Button("偏好与网关") { appDelegate.showSettings() }
            Divider()
            Button("退出 ClipForge") { appDelegate.quit() }
        }
        .menuBarExtraStyle(.menu)
    }
}

/// AppKit 委托：创建 AppModel / PanelManager，安装精简主菜单（保证编辑菜单的复制粘贴可用）。
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private(set) var panelManager: PanelManager?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()

        let model = AppModel()
        let manager = PanelManager(model: model)
        self.model = model
        self.panelManager = manager
        manager.start()

        ClipForgeSignposts.logger.info("ClipForge Native v2 launched · hotkey \(model.hotKeyPreset.title, privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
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

    func quit() {
        NSApp.terminate(nil)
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
