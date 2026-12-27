import AppKit
import SwiftUI

/// 洞察与进度窗控制器：720×520 无框玻璃窗（同入门引导窗），Esc / ⌘W 关闭；每次 `show` 按传入数据重建内容。
/// 宿主持有一个实例，在顶部圆钮 / 设置侧栏调用 `show(...)`，闭包接到 `AppModel` 的复制 / 派发 / 存模板 / 打开规则。
final class InsightsWindowController: NSObject {
    /// 窗口尺寸：容纳四张统计卡、类型分布条与载荷预览。
    static let size = CGSize(width: 720, height: 520)
    private var window: OverlayWindow?
    private var keyMonitor: Any?

    /// 显示洞察窗：`clips` 为全部已加载条目；`selectedClips` 非空时进度总结默认取多选。
    func show(
        clips: [ClipItem],
        selectedClips: [ClipItem] = [],
        onCopyPrompt: @escaping (String) -> Void,
        onSendToAI: @escaping (String) -> Void,
        onCreatePromptFromSnippet: @escaping (String) -> Void,
        onOpenRules: @escaping () -> Void
    ) {
        if window == nil { window = makeWindow() }
        let hosting = NSHostingView(
            rootView: ClipInsightsView(
                clips: clips, selectedClips: selectedClips, onCopyPrompt: onCopyPrompt, onSendToAI: onSendToAI,
                onCreatePromptFromSnippet: onCreatePromptFromSnippet, onOpenRules: onOpenRules, onClose: { [weak self] in self?.close() }
            )
        )
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = DesignTokens.rWindow
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        window?.contentView = hosting
        if keyMonitor == nil {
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

    /// 关闭洞察窗并移除键盘监听。
    func close() {
        window?.orderOut(nil)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    deinit { close() }

    /// 无框透明窗：系统阴影按真实 Alpha 绘制，可按背景拖动，不随 App 失焦隐藏。
    private func makeWindow() -> OverlayWindow {
        let window = OverlayWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.title = "洞察与进度"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary]
        return window
    }
}
