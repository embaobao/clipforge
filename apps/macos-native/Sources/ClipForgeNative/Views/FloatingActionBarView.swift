import Foundation
import SwiftUI

/// 悬浮动作条几何常量（pt）：胶囊搜索栏高 = 圆形按钮直径 = 46，与 MainPanel 贴边间距 12。
enum FloatingBarStyle {
    static let height: CGFloat = 46
    static let circleSize: CGFloat = 46
    /// 可见内容与主面板顶边的间距：清晰的呼吸间距，不与主面板投影压叠。
    static let gap: CGFloat = 12
    /// 胶囊搜索栏与按钮组、按钮彼此之间的水平间距。
    static let spacing: CGFloat = 8
    /// 透明外扩边距：承载窗口比可见内容四周各大 10pt，给胶囊与每颗圆钮各自的柔和投影（radius 8 / y 3）与 hover 缩放留足绘制空间，绝不裁切。
    static let outset: CGFloat = 10
    /// 「更多快捷提示词」小圆钮直径：比 46pt 动作钮低一档，不抢主打位；胶囊自适应让出这段宽度，整条可见宽度仍与主面板 1:1 齐平。
    static let moreSize: CGFloat = 32
}

/// macOS 聚焦搜索（Spotlight）风格的悬浮动作条：左侧 46pt 液态毛玻璃搜索胶囊，右侧 4 颗 46×46 圆形玻璃动作钮 +
/// 1 枚 32pt「更多快捷提示词」小圆钮（单一轻下钻入口，不新增全局热键）。
/// 不依赖 `AppModel`：仅通过 `query` 绑定与三个回调与宿主通信，数据与动作由宿主接线。
struct FloatingActionBarView: View {
    /// 搜索 / 补充指令文本，由宿主持有。
    @Binding var query: String
    /// 固定 4 颗槽位（`resolveSlots` 的结果）。
    let slots: [SpotlightActionSlot]
    /// 正在执行的动作标识；等于某槽位 `actionID` 时该钮保持苹果蓝运行态。
    let runningActionID: String?
    /// 点击圆形按钮时回调对应槽位（宿主按 `actionID` 路由到 `performSmartAction`，`agentPrompt` 走 ⌥2 直达生成）。
    let onTriggerSlot: (SpotlightActionSlot) -> Void
    /// 胶囊输入框获得 / 失去键盘焦点时回调；宿主据此让位 ⌥ 快捷键路由。
    let onFocusChanged: (Bool) -> Void
    /// 胶囊输入框回车提交时回调。
    let onSubmit: () -> Void
    /// 点击「更多快捷提示词」小圆钮（宿主打开 `/` 下钻面板）；nil 时不显示该按钮。
    var onOpenPromptPalette: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    /// 初始化动作条；`runningActionID` 默认为空（无运行中动作）。
    init(
        query: Binding<String>,
        slots: [SpotlightActionSlot],
        runningActionID: String? = nil,
        onOpenPromptPalette: (() -> Void)? = nil,
        onTriggerSlot: @escaping (SpotlightActionSlot) -> Void,
        onFocusChanged: @escaping (Bool) -> Void,
        onSubmit: @escaping () -> Void
    ) {
        _query = query
        self.slots = slots
        self.runningActionID = runningActionID
        self.onOpenPromptPalette = onOpenPromptPalette
        self.onTriggerSlot = onTriggerSlot
        self.onFocusChanged = onFocusChanged
        self.onSubmit = onSubmit
    }

    var body: some View {
        HStack(spacing: FloatingBarStyle.spacing) {
            searchCapsule
            HStack(spacing: FloatingBarStyle.spacing) {
                ForEach(slots) { slot in
                    SpotlightCircleButton(
                        slot: slot,
                        isRunning: runningActionID == slot.actionID,
                        action: { onTriggerSlot(slot) }
                    )
                }
                if let onOpenPromptPalette {
                    MoreTemplatesButton(action: onOpenPromptPalette)
                }
            }
        }
        .padding(FloatingBarStyle.outset)
        .onChange(of: isFocused) { _, focused in onFocusChanged(focused) }
        .onReceive(NotificationCenter.default.publisher(for: .cfFocusSearchRequest)) { _ in
            // 宿主请求聚焦（唤起 / ⌘F / 点击列表行）：沿用主面板搜索框的「先失焦再聚焦」两拍，保证键入即筛选。
            isFocused = false
            DispatchQueue.main.async { isFocused = true }
        }
    }

    // MARK: - 搜索胶囊

    /// 46pt 液态毛玻璃胶囊：放大镜 + 输入框（回车即 `onSubmit`）+ 右侧 ⌃V 键帽提示；连续圆角 + 顶边渐隐高光，无黑框。
    private var searchCapsule: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(CFColor.ink2)
            TextField("搜索，或输入补充指令…", text: $query)
                .textFieldStyle(.plain)
                .font(.cfSans(14))
                .foregroundStyle(CFColor.ink)
                .focused($isFocused)
                .onSubmit { onSubmit() }
            KeyCap("⌃V")
        }
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity)
        .frame(height: FloatingBarStyle.height)
        .background {
            ZStack {
                VisualEffectView(
                    material: .sidebar,
                    blendingMode: .behindWindow,
                    intensity: 42,
                    cornerRadius: FloatingBarStyle.height / 2
                )
                Capsule(style: .continuous).fill(CFColor.glassTint(blur: 42))
            }
        }
        .clipShape(Capsule(style: .continuous))
        // 轻盈投影画在裁切之外、玻璃之后：窗口不带系统阴影，由胶囊自己投射（深色模式自适应）。
        .background {
            Capsule(style: .continuous)
                .fill(CFColor.shadowFloating)
                .blur(radius: 8)
                .offset(y: 3)
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
    }
}

/// 「更多快捷提示词」轻入口：32×32 小玻璃圆钮（与 46pt 圆钮同一套玻璃材质，低一档不抢主打位），`⋯` 图标，hover 轻提亮。
private struct MoreTemplatesButton: View {
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isHovered ? CFColor.ink : CFColor.ink2)
                .frame(width: FloatingBarStyle.moreSize, height: FloatingBarStyle.moreSize)
                .background {
                    ZStack {
                        VisualEffectView(material: .sidebar, blendingMode: .behindWindow, intensity: 42, cornerRadius: FloatingBarStyle.moreSize / 2)
                        Circle().fill(CFColor.glassTint(blur: 42))
                    }
                }
                .clipShape(Circle())
                .overlay {
                    Circle().strokeBorder(
                        LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle(scale: 0.94))
        .onHover { isHovered = $0 }
        .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isHovered)
        .help("更多快捷提示词 · /")
        .accessibilityLabel("更多快捷提示词")
    }
}

/// 单颗 46×46 圆形玻璃动作钮：常态浅毛玻璃 + 细高光描边；主打位或运行态填充苹果蓝 + 白色 SF Symbol；hover 1.06 缩放。
private struct SpotlightCircleButton: View {
    let slot: SpotlightActionSlot
    let isRunning: Bool
    let action: () -> Void

    @State private var isHovered = false
    @State private var breathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLit: Bool { slot.isPrimary || isRunning }

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(PressScaleStyle(scale: 0.94))
            .onHover { isHovered = $0 }
            .help("\(slot.title) · \(slot.shortcut)")
            .accessibilityLabel("\(slot.title)，快捷键 \(slot.shortcut)")
            .onChange(of: isRunning) { _, running in breathing = running }
    }

    private var label: some View {
        ZStack {
            Image(systemName: slot.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isLit ? CFColor.onAccent : CFColor.ink)
            // 运行态细环：苹果蓝呼吸（reduceMotion 时静态显示）。
            Circle().strokeBorder(CFColor.blue.opacity(0.6), lineWidth: 2)
                .padding(2)
                .opacity(isRunning ? (reduceMotion || !breathing ? 0.85 : 0.25) : 0)
                .animation(reduceMotion || !isRunning ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: breathing)
                .allowsHitTesting(false)
        }
        .frame(width: FloatingBarStyle.circleSize, height: FloatingBarStyle.circleSize)
        .background {
            if isLit {
                Circle().fill(CFColor.blue)
            } else {
                ZStack {
                    VisualEffectView(
                        material: .sidebar,
                        blendingMode: .behindWindow,
                        intensity: 42,
                        cornerRadius: FloatingBarStyle.circleSize / 2
                    )
                    Circle().fill(CFColor.glassTint(blur: 42))
                }
            }
        }
        .clipShape(Circle())
        // 每颗圆钮各自投射轻盈投影：5 个玻璃物彼此透气、独立悬浮。
        .background {
            Circle()
                .fill(CFColor.shadowFloating)
                .blur(radius: 8)
                .offset(y: 3)
        }
        .overlay {
            Circle().strokeBorder(
                LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.5
            )
            .allowsHitTesting(false)
        }
        .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isHovered)
        .contentShape(Circle())
    }
}
