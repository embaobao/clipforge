import AppKit
import SwiftUI

/// 悬浮动作条窗口控制器：自包含一块独立无边框透明 `FloatingPanel`，只负责内容托管、贴边定位与显隐动效。
/// 窗口本身不带系统阴影（避免与主面板阴影互相压叠、按钮间隙被整块阴影填满），
/// 投影由 `FloatingActionBarView` 在胶囊与每颗圆钮上各自绘制。
/// 不持有 `AppModel`；槽位、动作与可见性全部由宿主通过 `updateContent` / `sync` / `hide` 驱动。
final class FloatingActionBarController {
    /// 独立透明面板：无框、非激活、清背景；比可见内容四周外扩 `FloatingBarStyle.outset` 以承载各自的柔和投影。
    let panel = FloatingPanel(
        contentRect: NSRect(
            x: 0, y: 0,
            width: DesignTokens.mainSize.width + FloatingBarStyle.outset * 2,
            height: FloatingBarStyle.height + FloatingBarStyle.outset * 2
        ),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )

    /// 复用同一宿主视图：替换 rootView 时保留 hover / 焦点等视图状态。
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    /// 代际号：每次 sync / hide 递增，旧的淡出完成回调据此作废，避免闪烁或误 orderOut。
    private var generation = 0
    /// 入场动画进行中：主面板入场期间 `frame` 是瞬态值且 `windowDidMove` 会在动画中连发，
    /// 此时的隐式同步一律忽略（目标位置已按最终 frame 定好），避免打断淡入位移。
    private var isEntering = false

    init() {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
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

    /// 替换面板的 SwiftUI 根视图（通常是 `FloatingActionBarView`）。
    func updateContent(_ view: some View) {
        hosting.rootView = AnyView(view)
    }

    /// 同步到主面板旁：按 `computeSpotlightBarFrame` 贴边定位（顶部放不下自动翻到下方），可见内容与主面板 1:1 左右齐平。
    /// `anchorFrame` 是主面板的最终 frame——主面板入场动画中必须显式传入，绝不读动画起始帧（瞬态 `frame` 会让动作条压在面板顶边）。
    /// 首次出现为 0.18s ease 淡入 + 同向轻滑 6pt（与主面板 y-8 → y 同步入场），已显示则平滑跟随；`animated == false` 或 reduceMotion 直出。
    func sync(with mainPanel: NSWindow, anchorFrame: NSRect? = nil, visible: Bool, animated: Bool) {
        guard visible else { hide(); return }
        if anchorFrame == nil, isEntering { return }
        let anchor = anchorFrame ?? mainPanel.frame
        var placement = computeSpotlightBarFrame(
            main: anchor,
            visible: mainPanel.screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900),
            height: FloatingBarStyle.height,
            gap: FloatingBarStyle.gap
        )
        // 贴边计算会把动作条 clamp 在屏幕 8pt 内；主面板被拖到屏幕边缘时为保持 1:1 齐平，以主面板为准。
        if placement.frame.width == anchor.width { placement.frame.origin.x = anchor.minX }
        generation += 1
        // 窗口比可见内容四周外扩 outset，可见内容仍与主面板保持 gap 间距。
        let target = placement.frame.insetBy(dx: -FloatingBarStyle.outset, dy: -FloatingBarStyle.outset)
        if panel.isVisible && panel.frame == target && panel.alphaValue == 1 { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            isEntering = false
            panel.alphaValue = 1
            panel.setFrame(target, display: true)
            panel.orderFront(nil)
            return
        }
        if !panel.isVisible {
            var start = target
            start.origin.y -= 6
            panel.alphaValue = 0
            panel.setFrame(start, display: false)
        }
        panel.orderFront(nil)
        isEntering = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            self?.isEntering = false
        })
    }

    /// 收起动作条：0.14s 淡出后 orderOut（reduceMotion 直接直出）；期间再次 `sync` 会打断收起。
    func hide() {
        guard panel.isVisible else { return }
        generation += 1
        isEntering = false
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

    /// 透明内容图层：清背景、无边框、不裁切（投影由 SwiftUI 在各个玻璃物上自行绘制，窗口无系统阴影）。
    private func configureContentViewLayer() {
        guard let contentView = panel.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.layer?.borderWidth = 0
    }
}
