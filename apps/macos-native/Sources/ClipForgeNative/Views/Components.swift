import SwiftUI
import AppKit

// MARK: - 实时玻璃模糊

/// NSVisualEffectView 包装：实时切换材质 / 混合模式 / 强度。
/// 说明：公开 API 不暴露高斯半径，`intensity`（16…64）映射到材质 alpha，配合 `CFColor.glassTint(blur:)` 改变通透度。
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var intensity: Double = 42
    var cornerRadius: CGFloat = DesignTokens.rWindow

    /// 按圆角半径缓存的连续圆角遮罩：透明外角、不透明内圆角矩形，避免系统材质在四角画黑边。
    private static let maskCache: NSCache<NSNumber, NSImage> = {
        let cache = NSCache<NSNumber, NSImage>()
        cache.countLimit = 8
        return cache
    }()

    private static func maskImage(for cornerRadius: CGFloat) -> NSImage? {
        let radius = max(cornerRadius, 0)
        guard radius > 0.5 else { return nil }
        let key = NSNumber(value: Double(radius))
        if let cached = maskCache.object(forKey: key) { return cached }
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.isTemplate = true
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        maskCache.setObject(image, forKey: key)
        return image
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.state = .active
        view.isEmphasized = false
        view.blendingMode = blendingMode
        view.material = material
        view.wantsLayer = true
        view.maskImage = Self.maskImage(for: cornerRadius)
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0
        view.layer?.backgroundColor = NSColor.clear.cgColor
        applyIntensity(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        // 每次 SwiftUI 重绘（哪怕只是 hover 了一行）都会走到这里：只在值真正变化时才写入，
        // 无条件重设 maskImage / 图层属性会迫使 CoreAnimation 重算整窗毛玻璃。
        if nsView.state != .active { nsView.state = .active }
        if nsView.isEmphasized { nsView.isEmphasized = false }
        // 圆角与遮罩成对更新（遮罩按圆角缓存），圆角未变则完全不触碰。
        if nsView.layer?.cornerRadius != cornerRadius {
            nsView.layer?.cornerRadius = cornerRadius
            nsView.maskImage = Self.maskImage(for: cornerRadius)
        }
        if nsView.layer?.cornerCurve != .continuous { nsView.layer?.cornerCurve = .continuous }
        if nsView.layer?.masksToBounds != true { nsView.layer?.masksToBounds = true }
        if nsView.layer?.borderWidth != 0 { nsView.layer?.borderWidth = 0 }
        if nsView.layer?.backgroundColor != NSColor.clear.cgColor {
            nsView.layer?.backgroundColor = NSColor.clear.cgColor
        }
        applyIntensity(to: nsView)
    }

    private func applyIntensity(to view: NSVisualEffectView) {
        let t = min(max((intensity - 16) / 48, 0), 1)
        let alpha = CGFloat(0.60 + 0.40 * t)
        if view.alphaValue != alpha { view.alphaValue = alpha }
    }
}

/// 无硬边框玻璃窗口壳：连续圆角 + 顶边 0.5pt 渐隐高光；系统阴影由 NSPanel.hasShadow 按真实 Alpha 绘制。
struct GlassWindowShell<Content: View>: View {
    var cornerRadius: CGFloat = DesignTokens.rWindow
    var blurRadius: Double = 42
    private let content: () -> Content

    init(
        cornerRadius: CGFloat = DesignTokens.rWindow,
        blurRadius: Double = 42,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.blurRadius = blurRadius
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    VisualEffectView(
                        material: .sidebar,
                        blendingMode: .behindWindow,
                        intensity: blurRadius,
                        cornerRadius: cornerRadius
                    )
                    CFColor.glassTint(blur: blurRadius)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - 按钮样式与基础控件

struct PressScaleStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

struct NoChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

enum CFButtonKind {
    case standard
    case primary
    case blue
    case ghost
}

/// 原型 `.btn` 的统一封装：standard / primary / blue / ghost。
struct CFButton: View {
    let title: String
    var kind: CFButtonKind = .standard
    var height: CGFloat = 29
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, kind: CFButtonKind = .standard, height: CGFloat = 29, action: @escaping () -> Void) {
        self.title = title
        self.kind = kind
        self.height = height
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.cfSans(11.5, .medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, kind == .ghost ? 7 : 11)
                .frame(height: height)
                .background(backgroundView)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(PressScaleStyle(scale: 0.96))
        .onHover { hovering = $0 }
        // hover 提亮 / 按压过渡尊重「减弱动态效果」：reduceMotion 直切，不隐式启动动画事务。
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: hovering)
    }

    private var foreground: Color {
        switch kind {
        case .standard: return CFColor.ink
        case .primary: return CFColor.elevated
        case .blue: return CFColor.onAccent
        case .ghost: return hovering ? CFColor.ink : CFColor.ink2
        }
    }

    @ViewBuilder
    private var backgroundView: some View {
        switch kind {
        case .standard:
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? CFColor.wellStrong : CFColor.well)
        case .primary:
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(CFColor.ink)
                .opacity(hovering ? 0.88 : 1)
        case .blue:
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(CFColor.blue)
                .opacity(hovering ? 0.88 : 1)
        case .ghost:
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? CFColor.hover : Color.clear)
        }
    }
}

/// 实体小键帽（序号 / 键位提示）。
struct KeyCap: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.cfMono(10, .medium))
            .foregroundStyle(CFColor.ink2)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(minWidth: 19, minHeight: 19)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CFColor.elevated)
                    .shadow(color: CFColor.shadowKey, radius: 0, x: 0, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [CFColor.keyHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
    }
}

/// 原型 `.toggle`：34×20 绿色胶囊开关。
struct TogglePill: View {
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : DesignTokens.ease) { isOn.toggle() }
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? CFColor.green : CFColor.wellStrong)
                    .frame(width: 34, height: 20)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, x: 0, y: 1)
                    .offset(x: isOn ? 16 : 2)
            }
            .frame(width: 34, height: 20)
        }
        .buttonStyle(NoChromeButtonStyle())
    }
}

struct SectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.cfMono(9.5, .semibold))
            .tracking(1.0)
            .foregroundStyle(CFColor.ink3)
            .textCase(.uppercase)
            .lineLimit(1)
    }
}

struct DotIndicator: View {
    var ok: Bool = true

    var body: some View {
        Circle()
            .fill(ok ? CFColor.green : CFColor.ink3)
            .frame(width: 6, height: 6)
    }
}

/// 通道状态灯状态：空闲 / 就绪 / 探测中 / 失败。
enum ChannelMarkState: Equatable, Sendable {
    case idle
    case ready
    case probing
    case failed
}

/// 双编码 3 态状态灯（色盲友好）：就绪=绿圆点、探测中=琥珀点、失败=红色 xmark、空闲=灰圈。
struct ChannelStatusMark: View {
    let state: ChannelMarkState
    var size: CGFloat = 12

    var body: some View {
        Group {
            switch state {
            case .ready:
                Circle().fill(CFColor.green).frame(width: 6.5, height: 6.5)
            case .probing:
                Circle().fill(CFColor.amber).frame(width: 6.5, height: 6.5)
            case .failed:
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(CFColor.red)
            case .idle:
                Circle()
                    .strokeBorder(CFColor.ink3.opacity(0.75), lineWidth: 1)
                    .frame(width: 6.5, height: 6.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        switch state {
        case .idle: return "空闲"
        case .ready: return "就绪"
        case .probing: return "探测中"
        case .failed: return "失败"
        }
    }
}

/// 同步状态胶囊（已同步 iCloud / 仅本地 / READY / 待授权）。
struct StatusPill: View {
    let text: String
    var fg: Color = CFColor.green
    var bg: Color = CFColor.greenSoft

    var body: some View {
        Text(text)
            .font(.cfMono(9.5, .medium))
            .foregroundStyle(fg)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(bg))
    }
}

/// 侧栏条目（随记中心 / 设置中心共用）：32pt 高，激活为抬升玻璃 + 柔阴影。
struct SidebarItemButton: View {
    let title: String
    var trailing: String?
    let isActive: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.cfSans(12.5, .medium))
                    .foregroundStyle(isActive ? CFColor.ink : CFColor.ink2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing)
                        .font(.cfMono(10.5, .medium))
                        .foregroundStyle(CFColor.ink3)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isActive ? CFColor.elevated : (hovering ? CFColor.hover : Color.clear))
                    .shadow(color: isActive ? CFColor.shadowSoft : Color.clear, radius: 4, x: 0, y: 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
    }
}

// MARK: - 轻盈撤销吐司（主面板置于底栏上方 10pt）

/// 同一时刻只在一个面板渲染：宿主由 `AppModel.toastOnCompanion` 路由（见 PanelToastHost.swift），
/// MainPanelView 与 CompanionView 按该标记互斥门控。
struct UndoToastBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 8) {
                Text(toast.message)
                    .font(.cfSans(11.5, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                if toast.undo != nil {
                    Button {
                        model.performUndo()
                    } label: {
                        Text(toast.actionTitle ?? "撤销")
                            .font(.cfSans(11.5, .semibold))
                            .foregroundStyle(CFColor.blue)
                    }
                    .buttonStyle(NoChromeButtonStyle())
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background {
                ZStack {
                    Capsule(style: .continuous).fill(.ultraThinMaterial)
                    Capsule(style: .continuous).fill(CFColor.elevated.opacity(0.86))
                }
                .shadow(color: CFColor.shadowWinAmbient, radius: 10, x: 0, y: 4)
                .shadow(color: CFColor.shadowWinNear, radius: 2, x: 0, y: 1)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .transition(.opacity.combined(with: .offset(y: 8)))
            .zIndex(20)
        }
    }
}

/// 无框窗口顶部拖拽条：12pt 透明区域，按下即调用 NSWindow.performDrag，避免拖动与控件抢事件。
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
