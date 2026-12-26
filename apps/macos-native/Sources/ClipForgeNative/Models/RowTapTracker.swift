import Foundation

/// 列表行点击节律判定（纯逻辑，便于单测）：单击零延迟立即生效；同一行 0.28s 内再次点击判定为双击。
/// 取代 SwiftUI `.onTapGesture(count: 2)` 与单击叠用——叠用会让系统强制延迟单击约 300ms 等待双击判定。
/// ⌘ / ⇧ 修饰键点击（多选）恒为单击并重置窗口，避免快速连按多选被误判为双击。
struct RowTapTracker: Equatable, Sendable {
    /// 双击判定窗口（秒）。
    static let doubleTapInterval: TimeInterval = 0.28

    /// 上一次单击的时间戳；nil 表示窗口已清空。
    private(set) var lastTapAt: TimeInterval?

    /// 纯判定：距上次点击不超过 0.28s 即双击。
    static func isDoubleTap(previous: TimeInterval?, now: TimeInterval) -> Bool {
        guard let previous else { return false }
        return now >= previous && now - previous <= doubleTapInterval
    }

    /// 记录一次点击并返回是否构成双击；构成双击或带修饰键时立即清空窗口，三连击的第三下重新按单击处理。
    mutating func register(now: TimeInterval, modified: Bool) -> Bool {
        let isDouble = !modified && Self.isDoubleTap(previous: lastTapAt, now: now)
        lastTapAt = (modified || isDouble) ? nil : now
        return isDouble
    }
}
