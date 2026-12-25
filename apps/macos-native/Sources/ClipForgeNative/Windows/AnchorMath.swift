import Foundation
import CoreGraphics

/// Companion 贴边结果：frame 为最终窗口几何，flipped 表示是否向右溢出而左翻。
struct CompanionAnchor: Equatable {
    let frame: CGRect
    let flipped: Bool
}

/// 零遮挡贴边纯函数（镜像 Rust anchor.rs）：
/// - 优先停靠主面板右侧 `+gap`；右溢出自动左翻 `-gap`；
/// - 顶部与主面板顶对齐，并夹逼在 visible 范围内；
/// - 两侧都放不下时选空间更大的一侧并夹逼 x，保证不越出屏幕可见区。
func computeCompanionFrame(
    main: CGRect,
    visible: CGRect,
    width: CGFloat,
    gap: CGFloat = 10
) -> CompanionAnchor {
    let height = main.height
    let minY = visible.minY
    let maxAllowedY = max(visible.minY, visible.maxY - height)
    let y = min(max(main.maxY - height, minY), maxAllowedY)

    let rightX = main.maxX + gap
    if rightX + width <= visible.maxX {
        let clampedX = min(max(rightX, visible.minX), max(visible.minX, visible.maxX - width))
        return CompanionAnchor(
            frame: CGRect(x: clampedX, y: y, width: width, height: height),
            flipped: false
        )
    }

    let leftX = main.minX - gap - width
    if leftX >= visible.minX {
        return CompanionAnchor(
            frame: CGRect(x: leftX, y: y, width: width, height: height),
            flipped: true
        )
    }

    // 两侧均溢出：选剩余空间更大的一侧，再夹逼进可见区（极端窄屏保底）
    let rightRoom = visible.maxX - rightX
    let leftRoom = main.minX - gap - visible.minX
    let useRight = rightRoom >= leftRoom
    let rawX = useRight ? rightX : leftX
    let clampedX = min(max(rawX, visible.minX), max(visible.minX, visible.maxX - width))
    return CompanionAnchor(
        frame: CGRect(x: clampedX, y: y, width: width, height: height),
        flipped: !useRight
    )
}

/// 计算主面板左下原点（AppKit 全局坐标）：
/// - `.followMouse`：鼠标落点偏右下自然视线（`x = mouse.x - w*0.45`，`y = mouse.y - h + 28`），按 12pt 边距严格夹逼；
/// - `.center`：屏幕水平居中、略偏上黄金位置；
/// - `.remember`：优先恢复 `lastOrigin` 并夹逼在可见区，缺失时回退居中。
func computeMainPanelOrigin(
    placement: PanelPlacement,
    mouseLocation: CGPoint,
    visibleFrame: CGRect,
    panelSize: CGSize,
    lastOrigin: CGPoint?
) -> CGPoint {
    let margin: CGFloat = 12
    let minX = visibleFrame.minX + margin
    let maxX = max(minX, visibleFrame.maxX - panelSize.width - margin)
    let minY = visibleFrame.minY + margin
    let maxY = max(minY, visibleFrame.maxY - panelSize.height - margin)

    func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, minX), maxX), y: min(max(point.y, minY), maxY))
    }

    switch placement {
    case .followMouse:
        return clamp(CGPoint(
            x: mouseLocation.x - panelSize.width * 0.45,
            y: mouseLocation.y - panelSize.height + 28
        ))
    case .center:
        let goldenY = visibleFrame.midY - panelSize.height / 2 + visibleFrame.height * 0.06
        return clamp(CGPoint(
            x: visibleFrame.midX - panelSize.width / 2,
            y: goldenY
        ))
    case .remember:
        if let lastOrigin { return clamp(lastOrigin) }
        return clamp(CGPoint(
            x: visibleFrame.midX - panelSize.width / 2,
            y: visibleFrame.midY - panelSize.height / 2
        ))
    }
}
