import AppKit
import SwiftUI

/// 悬浮动作条窗口控制器：自包含一块独立无边框玻璃 `FloatingPanel`，只负责内容托管、贴边定位与显隐动效。
/// 不持有 `AppModel`；槽位、动作与可见性全部由宿主通过 `updateContent` / `sync` / `hide` 驱动。
final class FloatingActionBarController {
    /// 独立玻璃面板：无框、非激活、透明背景、系统阴影按真实 Alpha 绘制（无黑框）。
    let panel = FloatingPanel(
        contentRect: NSRect(x: 0, y: 0, width: 468, height: FloatingBarStyle.height + FloatingBarStyle.outset * 2),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )

    /// 复用同一宿主视图：替换 rootView 时保留 hover / 焦点等视图状态。
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    /// 代际号：每次 sync / hide 递增，旧的淡出完成回调据此作废，避免闪烁或误 orderOut。
    private var generation = 0

    init() {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        // 不抢主面板搜索框焦点：仅当用户点进胶囊输入框（需要键盘）时才成为 key。
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.worksWhenModal = true
        panel.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
        hosting.autoresizingMask = [.width, .height]
        configureContentViewLayer()
        panel.orderOut(nil)
    }

    /// 动作条当前是否可见。
    var isVisible: Bool { panel.isVisible }

    /// 替换面板的 SwiftUI 根视图（通常是 `FloatingActionBarView`），并刷新系统阴影。
    func updateContent(_ view: some View) {
        hosting.rootView = AnyView(view)
        panel.invalidateShadow()
    }

    /// 同步到主面板旁：按 `computeSpotlightBarFrame` 贴边定位（顶部放不下自动翻到下方）。
    /// 首次出现为 0.14s ease 淡入 + 8pt 位移，已显示则平滑跟随移动；`animated == false` 或 reduceMotion 直出。
    func sync(with mainPanel: NSWindow, visible: Bool, animated: Bool) {
        guard visible else { hide(); return }
        let placement = computeSpotlightBarFrame(
            main: mainPanel.frame,
            visible: mainPanel.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
            height: FloatingBarStyle.height,
            gap: FloatingBarStyle.gap
        )
        generation += 1
        // 窗口比可见内容四周外扩 outset，可见内容仍与主面板保持 gap 间距。
        let target = placement.frame.insetBy(dx: -FloatingBarStyle.outset, dy: -FloatingBarStyle.outset)
        if panel.isVisible && panel.frame == target && panel.alphaValue == 1 { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = 1
            panel.setFrame(target, display: true)
            panel.orderFront(nil)
            panel.invalidateShadow()
            return
        }
        if !panel.isVisible {
            var start = target
            start.origin.y += placement.placedBelow ? FloatingBarStyle.gap : -FloatingBarStyle.gap
            panel.alphaValue = 0
            panel.setFrame(start, display: false)
        }
        panel.orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    /// 收起动作条：0.14s 淡出后 orderOut（reduceMotion 直接直出）；期间再次 `sync` 会打断收起。
    func hide() {
        guard panel.isVisible else { return }
        generation += 1
        let current = generation
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.generation == current else { return }
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
        })
    }

    /// 透明圆角内容图层：清背景、无边框、连续圆角，确保 WindowServer 按真实 Alpha 绘制阴影且不出现黑角。
    private func configureContentViewLayer() {
        guard let contentView = panel.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.layer?.borderWidth = 0
        contentView.layer?.borderColor = NSColor.clear.cgColor
        contentView.layer?.cornerRadius = FloatingBarStyle.height / 2 + FloatingBarStyle.outset
        contentView.layer?.cornerCurve = .continuous
        contentView.layer?.masksToBounds = true
    }
}
