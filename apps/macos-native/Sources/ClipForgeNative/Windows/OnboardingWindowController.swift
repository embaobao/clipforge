import AppKit
import SwiftUI

/// 入门引导窗控制器：无框玻璃窗单例复用，支持 Esc / ⌘W 关闭。
final class OnboardingWindowController: NSObject {
    private var window: OverlayWindow?
    private var keyMonitor: Any?

    /// 显示引导窗（首次启动或菜单栏「权限与入门引导…」触发）。
    func show(model: AppModel) {
        if window == nil {
            let size = CGSize(width: 560, height: 640)
            let window = OverlayWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.title = "权限与入门引导"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.animationBehavior = .none
            window.collectionBehavior = [.fullScreenAuxiliary]
            let hosting = NSHostingView(
                rootView: OnboardingView(onClose: { [weak self] in self?.close() }).environmentObject(model)
            )
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.autoresizingMask = [.width, .height]
            window.contentView = hosting
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            hosting.layer?.cornerRadius = DesignTokens.rWindow
            hosting.layer?.cornerCurve = .continuous
            hosting.layer?.masksToBounds = true
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
            self.window = window
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 53 || (mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "w") {
                    self.close()
                    return nil
                }
                return event
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    /// 关闭引导窗并移除键盘监听。
    func close() {
        window?.orderOut(nil)
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit { close() }
}
