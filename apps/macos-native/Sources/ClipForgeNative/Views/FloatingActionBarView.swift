import Foundation
import SwiftUI

/// 悬浮动作条几何常量（pt）：胶囊搜索栏高 46 = 应用扩展圆钮直径 46，与 MainPanel 贴边间距 12。
enum FloatingBarStyle {
    static let height: CGFloat = 46
    static let circleSize: CGFloat = 46
    static let spacing: CGFloat = 8
    /// 可见内容与主面板顶边的间距：清晰的呼吸间距，不与主面板投影压叠。
    static let gap: CGFloat = 12
    /// 透明外扩边距：承载窗口比可见内容四周各大 10pt，给胶囊与圆钮的柔和投影（radius 8 / y 3）留足绘制空间，绝不裁切。
    static let outset: CGFloat = 10
}

/// 悬浮条右侧「顶层应用扩展」圆形入口描述：有几个显示几个，不占位；触发搜索时丝滑收起。
struct FloatingExtensionSlot: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let systemImage: String
    var isAccent: Bool = false

    /// 当前内置的 4 个顶层扩展入口（有几个显示几个，后续插件启用后可动态增减）。
    static let defaults: [FloatingExtensionSlot] = [
        FloatingExtensionSlot(id: "prompts", title: "提示词管理", systemImage: "text.badge.star", isAccent: true),
        FloatingExtensionSlot(id: "rules", title: "分组与规则", systemImage: "line.3.horizontal.decrease.circle"),
        FloatingExtensionSlot(id: "insights", title: "洞察与进度", systemImage: "chart.bar.xaxis"),
        FloatingExtensionSlot(id: "gateway", title: "AI 网关与插件", systemImage: "cpu")
    ]
}

/// macOS 聚焦搜索（Spotlight）风格的悬浮搜索胶囊 + 动态顶层应用扩展圆钮：
/// - 搜索为空时右侧按实际数量展开扩展圆钮（有几个显示几个），点击直达提示词管理 / 分组规则 / 网关等顶层面板；
/// - 触发搜索（`query` 非空）时右侧圆钮丝滑收起，搜索胶囊平滑拉满整宽（468pt）；
/// - 针对单条剪贴板的快捷操作（⌥1–⌥4 与「更多 ▾」原生菜单）落在主面板搜索下方的可读小 Tag 条（`SpotlightTagBar`）。
struct FloatingActionBarView: View {
    /// 搜索 / 补充指令文本，由宿主持有。
    @Binding var query: String
    /// 顶层应用扩展槽位（有几个显示几个；空数组时不渲染右侧圆钮）。
    let extensions: [FloatingExtensionSlot]
    /// 胶囊输入框回车提交时回调。
    let onSubmit: () -> Void
    /// 点击顶层应用扩展圆钮回调。
    let onOpenExtension: (FloatingExtensionSlot) -> Void

    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 搜索非空时收起扩展圆钮，让搜索胶囊独占整宽。
    private var showsExtensions: Bool {
        !extensions.isEmpty && query.isEmpty
    }

    init(
        query: Binding<String>,
        extensions: [FloatingExtensionSlot] = FloatingExtensionSlot.defaults,
        onSubmit: @escaping () -> Void,
        onOpenExtension: @escaping (FloatingExtensionSlot) -> Void = { _ in }
    ) {
        _query = query
        self.extensions = extensions
        self.onSubmit = onSubmit
        self.onOpenExtension = onOpenExtension
    }

    var body: some View {
        Group {
            if extensions.isEmpty {
                searchCapsule
            } else {
                HStack(spacing: showsExtensions ? FloatingBarStyle.spacing : 0) {
                    searchCapsule
                    if showsExtensions {
                        HStack(spacing: FloatingBarStyle.spacing) {
                            ForEach(extensions) { slot in
                                ExtensionCircleButton(slot: slot) { onOpenExtension(slot) }
                            }
                        }
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: 0.82, anchor: .trailing))
                        )
                    }
                }
                .animation(reduceMotion ? nil : DesignTokens.spring, value: showsExtensions)
            }
        }
        .padding(FloatingBarStyle.outset)
        .onReceive(NotificationCenter.default.publisher(for: .cfFocusSearchRequest)) { _ in
            // 宿主请求聚焦（唤起 / ⌘F / 点击列表行）：沿用主面板搜索框的「先失焦再聚焦」两拍，保证键入即筛选。
            isFocused = false
            DispatchQueue.main.async { isFocused = true }
        }
    }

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
        // 使用轻量原生投影替代离屏 `.blur(radius: 8)` 高斯模糊，消除每帧 CoreImage 栅格化开销。
        .shadow(color: CFColor.shadowFloating, radius: 6, x: 0, y: 2)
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

/// 顶层应用扩展圆形玻璃按钮：明确 hover 缩放 + tooltip 展示模块名（不塞剪贴板盲操作）。
private struct ExtensionCircleButton: View {
    let slot: FloatingExtensionSlot
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: slot.systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(slot.isAccent ? CFColor.onAccent : CFColor.ink)
                .frame(width: FloatingBarStyle.circleSize, height: FloatingBarStyle.circleSize)
                .background {
                    if slot.isAccent {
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
                .shadow(color: CFColor.shadowFloating, radius: 6, x: 0, y: 2)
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
        .buttonStyle(PressScaleStyle(scale: 0.94))
        .onHover { isHovered = $0 }
        .help(slot.title)
        .accessibilityLabel(slot.title)
    }
}
