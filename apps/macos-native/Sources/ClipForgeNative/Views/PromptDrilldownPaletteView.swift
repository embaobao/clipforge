import SwiftUI
import AppKit

/// 面板几何常量（pt）：宽 340、行高 38、行距 4、最多 6 行可见。
private enum PaletteLayout {
    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 38
    static let rowSpacing: CGFloat = 4
    static let maxRows = 6

    /// 列表高度：不足 6 行按实际行数；空列表留一行高度给空态文案。
    static func listHeight(rows: Int) -> CGFloat {
        let shown = max(min(rows, maxRows), 1)
        return CGFloat(shown) * rowHeight + CGFloat(shown - 1) * rowSpacing
    }
}

/// 轻下钻模板紧凑列表（键盘入口：悬浮搜索胶囊键入 `/` 前缀，不新增全局热键；鼠标用户走 Tag 动作条的原生「更多 ▾」菜单）：
/// 按内容类型推荐排序 + 按名称 / 副标题 / 分组实时过滤；`↑↓` 选择、`↵` 立即按协议执行、`Esc` 收起；
/// 底部一行「管理快捷提示词…」下钻到编排器。进退场由宿主 `PromptPaletteOverlay` 以 easeSnappy 驱动。
/// 不依赖 `AppModel`：结果经回调回传宿主；遮罩 / 锚点 / 窗口由宿主决定，键盘由本面板自带的本地监听接管（见 `installKeyMonitor`）。
struct PromptDrilldownPaletteView: View {
    let templates: [PromptTemplateSpec]
    /// 当前剪贴板内容类型：只展示启用且适用该类型的模板，并据此推荐排序。
    let activeKind: SmartContentKind
    /// 选中某条模板：宿主按该模板的 `delivery` 协议分流执行。
    let onSelect: (PromptTemplateSpec) -> Void
    /// 点击「管理快捷提示词…」：宿主打开 `PromptProtocolEditorView`。
    let onOpenManager: () -> Void
    /// 收起面板（`Esc`）。
    let onDismiss: () -> Void
    /// 宿主实时下传的过滤词（如悬浮胶囊 `/` 之后的文本）；变化时同步进搜索框，用户仍在胶囊里打字也能实时过滤。
    let externalQuery: String

    @State private var query: String
    /// 高亮行下标（随 `↑↓` 与鼠标悬停移动）。
    @State private var cursor = 0
    /// 显示期间安装的本地 keyDown 监听句柄。
    @State private var keyMonitor: Any?
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 初始化：`initialQuery` 为触发时已输入的关键词（如 `/` 之后的部分），首行默认高亮。
    init(templates: [PromptTemplateSpec], activeKind: SmartContentKind, initialQuery: String = "", externalQuery: String? = nil,
         onSelect: @escaping (PromptTemplateSpec) -> Void, onOpenManager: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.templates = templates
        self.activeKind = activeKind
        self.onSelect = onSelect
        self.onOpenManager = onOpenManager
        self.onDismiss = onDismiss
        self.externalQuery = externalQuery ?? initialQuery
        _query = State(initialValue: initialQuery)
    }

    /// 推荐排序后按关键词过滤：空格分隔的每个关键词都要命中名称 / 副标题 / 分组之一（不区分大小写）。
    private var visible: [PromptTemplateSpec] {
        let keywords = query.split(separator: " ").map(String.init)
        return PromptTemplateEngine.recommendedTemplates(for: activeKind, from: templates).filter { spec in
            keywords.allSatisfy {
                spec.name.localizedCaseInsensitiveContains($0) || spec.subtitle.localizedCaseInsensitiveContains($0) || spec.group.localizedCaseInsensitiveContains($0)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("快捷提示词").font(.cfSans(12.5, .semibold)).foregroundStyle(CFColor.ink)
                Spacer(minLength: 8)
                StatusPill(text: activeKind.title, fg: CFColor.ink2, bg: CFColor.wellStrong)
            }
            searchField
            list
            footer
        }
        .padding(14)
        .frame(width: PaletteLayout.width)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial)
                .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CFColor.elevated.opacity(0.72)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(CFColor.topHighlight.opacity(0.7), lineWidth: 0.75).allowsHitTesting(false) }
        .shadow(color: CFColor.shadowWinAmbient, radius: 18, x: 0, y: 10)
        .shadow(color: CFColor.shadowWinNear, radius: 4, x: 0, y: 2)
        .onAppear { installKeyMonitor() }
        // 宿主窗口可能在 onAppear 之后才成为 key window：先聚焦，稍后再补一次
        .task { searchFocused = true; try? await Task.sleep(for: .milliseconds(80)); searchFocused = true }
        .onDisappear { removeKeyMonitor() }
        .onChange(of: query) { _, _ in cursor = 0 }
        .onChange(of: externalQuery) { _, text in if text != query { query = text } }
    }

    /// 搜索胶囊：放大镜 + 输入框（实时过滤）+ 清除钮 + `Esc` 键帽。
    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(CFColor.ink2)
            TextField("搜索快捷提示词…", text: $query).textFieldStyle(.plain).font(.cfSans(13)).foregroundStyle(CFColor.ink).focused($searchFocused)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(CFColor.ink3) }.buttonStyle(NoChromeButtonStyle()).help("清空")
            }
            KeyCap("esc")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background { Capsule(style: .continuous).fill(CFColor.well) }
    }

    /// 紧凑行列表：最多 6 行可见，超出滚动；高亮行自动滚入视口。
    private var list: some View {
        let items = visible
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: PaletteLayout.rowSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, spec in row(spec, index: index).id(spec.id) }
                    if items.isEmpty { Text(query.isEmpty ? "当前内容类型暂无可用模板" : "没有匹配的快捷提示词").font(.cfSans(11.5)).foregroundStyle(CFColor.ink3).padding(.vertical, 10) }
                }
            }
            .frame(height: PaletteLayout.listHeight(rows: items.count))
            .onChange(of: cursor) { _, newValue in
                guard items.indices.contains(newValue) else { return }
                withAnimation(reduceMotion ? nil : DesignTokens.easeFast) { proxy.scrollTo(items[newValue].id, anchor: .center) }
            }
        }
    }

    /// 单行：图标 + 名称 + 简短用途 + 输出去向微标 + `⌥N` 槽位 + 「需填空」标记；点击立即执行，悬停即高亮。
    private func row(_ spec: PromptTemplateSpec, index: Int) -> some View {
        let isSelected = index == cursor
        return Button { onSelect(spec) } label: {
            HStack(spacing: 8) {
                SquircleIconBadge(symbol: spec.icon, tint: .promptGroupTint(spec.group), size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(spec.name).font(.cfSans(12, isSelected ? .semibold : .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
                    Text(spec.subtitle).font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).lineLimit(1)
                }
                Spacer(minLength: 6)
                if !PromptTemplateEngine.runtimeVariables(in: spec).isEmpty { needsInputMark }
                if let slot = spec.pinnedSlot { KeyCap("⌥\(slot)") }
                StatusPill(text: spec.delivery.badge, fg: CFColor.ink2, bg: CFColor.wellStrong)
            }
            .padding(.horizontal, 9).frame(height: PaletteLayout.rowHeight).contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .background { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isSelected ? CFColor.blueSoft : CFColor.well.opacity(0.65)) }
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { if $0 { cursor = index } }
        .accessibilityLabel("\(spec.name)，\(spec.subtitle.isEmpty ? spec.delivery.badge : spec.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 「需填空」小点：模板含运行时变量，执行前要先填写。
    private var needsInputMark: some View {
        HStack(spacing: 3) { Circle().fill(CFColor.amber).frame(width: 5, height: 5); Text("需填空").font(.cfSans(9.5, .medium)).foregroundStyle(CFColor.amber) }
    }

    /// 底部一行：「管理快捷提示词…」下钻入口 + 键位提示。
    private var footer: some View {
        HStack(spacing: 6) {
            Button(action: onOpenManager) {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 9.5, weight: .semibold))
                    Text("管理快捷提示词…").font(.cfSans(11, .medium))
                }
                .foregroundStyle(CFColor.blueInk)
            }
            .buttonStyle(NoChromeButtonStyle())
            Spacer(minLength: 8)
            keyHint("↑↓", "选择")
            keyHint("↵", "执行")
            keyHint("esc", "收起")
        }
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) { KeyCap(key); Text(label).font(.cfMono(9.5)).foregroundStyle(CFColor.ink3) }
    }

    // MARK: 键盘

    /// 安装本地 keyDown 监听（仅显示期间）：本地监听后注册者先调用，因此先于宿主的面板路由拿到按键——
    /// `↑↓` 移动高亮、`↵` 执行、`Esc` 收起；带 ⌘ / ⌥ / ⌃ 的组合键与输入法组词中的按键一律放行。
    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            switch event.keyCode {
            case 53: onDismiss()
            case 125, 126: move(event.keyCode == 125 ? 1 : -1)
            case 36, 76: commit()
            default: return event
            }
            return nil
        }
    }

    /// 移除本地 keyDown 监听（重复调用安全）。
    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// 循环移动高亮：到底后回到第 1 行，到顶后回到末行。
    private func move(_ delta: Int) {
        let count = visible.count
        guard count > 0 else { return }
        cursor = ((cursor + delta) % count + count) % count
    }

    /// 执行当前高亮项；列表为空时忽略。
    private func commit() {
        let items = visible
        let index = min(max(cursor, 0), items.count - 1)
        guard items.indices.contains(index) else { return }
        onSelect(items[index])
    }
}
