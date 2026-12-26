import SwiftUI
import AppKit

/// 设计 Token：1:1 映射 docs/prototypes/clipforge-native-final.html 的浅色（默认）/深色两套视觉参数。
enum DesignTokens {
    // 圆角：全部使用 .continuous；rWindow 22 与悬浮动作条 46pt 胶囊的 23pt 圆角同心呼应
    static let rWindow: CGFloat = 22
    static let rCard: CGFloat = 14
    static let rRow: CGFloat = 11
    static let rPill: CGFloat = 999

    // 几何
    static let mainSize = CGSize(width: 468, height: 560)
    static let companionHeight: CGFloat = 560
    static let companionGap: CGFloat = 10
    static let notesSize = CGSize(width: 1040, height: 540)
    static let settingsSize = CGSize(width: 940, height: 540)
    static let searchHeight: CGFloat = 38
    static let rowHeight: CGFloat = 54
    static let footHeight: CGFloat = 34

    // 动效：统一 ease 曲线（无过冲）与弹簧；调用方必须尊重 accessibilityReduceMotion
    static let ease = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.24)
    static let easeFast = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.14)
    static let easeSnappy = Animation.timingCurve(0.25, 1.0, 0.5, 1.0, duration: 0.18)
    static let spring = Animation.spring(duration: 0.28, bounce: 0)
}

/// 主面板唤起位置：跟随鼠标（默认）/ 屏幕居中 / 记忆位置。
enum PanelPlacement: String, CaseIterable, Sendable {
    case followMouse
    case center
    case remember

    /// 设置页展示名称。
    var title: String {
        switch self {
        case .followMouse: return "跟随鼠标"
        case .center: return "屏幕居中"
        case .remember: return "记忆位置"
        }
    }
}

/// 颜色 Token：用动态 NSColor 同时支持浅色 / 深色（跟随 NSApp / 窗口 appearance）。
enum CFColor {
    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }

    private static func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        rgba(CGFloat((value >> 16) & 0xFF), CGFloat((value >> 8) & 0xFF), CGFloat(value & 0xFF), alpha)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    private static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        dynamic(light: light, dark: dark)
    }

    // 玻璃与层次
    static let glass = dyn(rgba(255, 255, 255, 0.80), rgba(30, 33, 40, 0.80))
    static let elevated = dyn(rgba(255, 255, 255, 0.96), rgba(42, 45, 54, 0.96))
    static let well = dyn(rgba(15, 23, 42, 0.036), rgba(255, 255, 255, 0.048))
    static let wellStrong = dyn(rgba(15, 23, 42, 0.065), rgba(255, 255, 255, 0.095))
    static let hover = dyn(rgba(15, 23, 42, 0.038), rgba(255, 255, 255, 0.055))
    static let hairline = dyn(rgba(15, 23, 42, 0.055), rgba(255, 255, 255, 0.07))

    // 文字
    static let ink = dyn(hex(0x111318), hex(0xF3F5F8))
    static let ink2 = dyn(hex(0x5A6170), hex(0x9BA3B2))
    static let ink3 = dyn(hex(0x8F96A6), hex(0x667085))

    // 强调色
    static let blue = dyn(hex(0x0071E3), hex(0x4F8EF7))
    static let blueSoft = dyn(rgba(0, 113, 227, 0.09), rgba(79, 142, 247, 0.15))
    static let blueInk = dyn(hex(0x005EC2), hex(0x8AB4FF))
    static let green = dyn(hex(0x16A34A), hex(0x4ADE80))
    static let greenSoft = dyn(rgba(22, 163, 74, 0.09), rgba(74, 222, 128, 0.12))
    static let red = dyn(hex(0xDC2626), hex(0xF87171))
    static let redSoft = dyn(rgba(220, 38, 38, 0.08), rgba(248, 113, 113, 0.12))
    static let amber = dyn(hex(0xB45309), hex(0xFBBF24))
    static let amberSoft = dyn(rgba(217, 119, 6, 0.10), rgba(251, 191, 36, 0.14))
    static let star = dyn(hex(0xD97706), hex(0xF59E0B))

    // 代码高亮
    static let codeKw = dyn(hex(0x9B2393), hex(0xF472B6))
    static let codePh = dyn(hex(0x9A5B00), hex(0xFBBF24))

    // 阴影与高光
    static let shadowWinAmbient = dyn(rgba(15, 23, 42, 0.10), rgba(0, 0, 0, 0.56))
    static let shadowWinNear = dyn(rgba(15, 23, 42, 0.045), rgba(0, 0, 0, 0.25))
    static let shadowSoft = dyn(rgba(15, 23, 42, 0.05), rgba(0, 0, 0, 0.30))
    static let shadowKey = dyn(rgba(15, 23, 42, 0.10), rgba(0, 0, 0, 0.40))
    /// 悬浮动作条胶囊 / 圆钮的轻盈投影：浅色 0.08、深色 0.56（配合 radius 8 / y 3；动作条窗口本身不带系统阴影）。
    static let shadowFloating = dyn(rgba(15, 23, 42, 0.08), rgba(0, 0, 0, 0.56))
    static let keyHighlight = dyn(rgba(255, 255, 255, 0.90), rgba(255, 255, 255, 0.08))
    static let topHighlight = dyn(rgba(255, 255, 255, 0.95), rgba(255, 255, 255, 0.09))

    static let onAccent = Color.white

    /// 玻璃底色：原型默认 blur=42 → 0.80 透明度；滑块 16…64 实时改变通透度（公开 API 无法直接改 NSVisualEffectView 半径）。
    static func glassTint(blur: Double) -> Color {
        let t = min(max((blur - 16) / 48, 0), 1)
        let alpha = 0.92 - 0.22 * CGFloat(t)
        return dyn(rgba(255, 255, 255, alpha), rgba(30, 33, 40, alpha))
    }
}

extension Font {
    static func cfSans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func cfMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
