import SwiftUI

/// 变量填充表单几何常量（pt）：宽 400、行高 28、表单最多 6 行可滚动、预览固定 4 行可滚动。
private enum FillLayout {
    static let width: CGFloat = 400
    static let rowHeight: CGFloat = 28
    static let rowSpacing: CGFloat = 8
    static let maxVisibleRows: Int = 6
    static let previewLineHeight: CGFloat = 14
    static let previewLines: Int = 4
    static let radius: CGFloat = 9
}

/// 模板变量填充表单：逐行列出 `{{变量}}` 输入框（预填默认值、首项自动聚焦、Tab 顺移、`↵` 提交、`Esc` 取消），
/// 底部实时渲染预览并高亮未填项数量。不依赖 `AppModel`：结果经 `onConfirm` 回传给宿主复制 / 回贴。
/// 宿主切换模板时请以 `.id(templateText)` 重建，以重置已输入内容。
struct TemplateVarFillView: View {
    /// 含 `{{name}}` / `{{name:default}}` 占位符的模板原文。
    let templateText: String
    /// 确认：回传按当前输入渲染后的完整文本（未填且无默认值的占位符原样保留）。
    let onConfirm: (String) -> Void
    /// 取消（`Esc` 或取消按钮）。
    let onCancel: () -> Void

    /// 模板中提取到的变量（按首次出现顺序去重）。
    private let specs: [TemplateVarSpec]
    /// 变量名 → 输入值；默认值在初始化时预填。
    @State private var values: [String: String]
    /// 当前聚焦的变量名。
    @FocusState private var focusedVar: String?

    /// 初始化：提取模板变量并把 `defaultValue` 预填为输入值。
    init(templateText: String, onConfirm: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.templateText = templateText
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        specs = TemplateVariables.extract(from: templateText)
        _values = State(initialValue: Dictionary(
            specs.filter { !$0.defaultValue.isEmpty }.map { ($0.name, $0.defaultValue) },
            uniquingKeysWith: { first, _ in first }
        ))
    }

    /// 实时渲染结果（预览与确认共用同一份，所见即所得）。
    private var rendered: String { TemplateVariables.render(templateText, values: values) }

    /// 仍未替换的占位符数量。
    private var unresolvedCount: Int { TemplateVariables.unresolved(in: rendered).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if specs.isEmpty {
                Text("未检测到 {{变量}} 占位符，将按原文处理。")
                    .font(.cfSans(11))
                    .foregroundStyle(CFColor.ink2)
            } else {
                form
            }
            previewCard
            footer
        }
        .padding(16)
        .frame(width: FillLayout.width)
        .background {
            ZStack {
                VisualEffectView(material: .sidebar, blendingMode: .behindWindow, intensity: 42, cornerRadius: DesignTokens.rCard)
                RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.glassTint(blur: 42))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.5
                )
                .allowsHitTesting(false)
        }
        .onExitCommand { onCancel() }
        .onAppear { focusedVar = specs.first?.name }
        .task {
            // 宿主窗口可能在 onAppear 之后才成为 key window：稍后再补一次首项聚焦
            try? await Task.sleep(for: .milliseconds(80))
            if focusedVar == nil { focusedVar = specs.first?.name }
        }
    }

    // MARK: - 区块

    /// 标题 + 变量数 + 未填项胶囊（全部填写为绿色，否则琥珀色）。
    private var header: some View {
        HStack(spacing: 8) {
            Text("填充变量").font(.cfSans(13, .semibold)).foregroundStyle(CFColor.ink)
            Text("\(specs.count) 个").font(.cfMono(10)).foregroundStyle(CFColor.ink3)
            Spacer()
            Text(unresolvedCount == 0 ? "全部已填写" : "\(unresolvedCount) 个未填写 · 原样保留")
                .font(.cfMono(10, .medium))
                .foregroundStyle(unresolvedCount == 0 ? CFColor.green : CFColor.amber)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Capsule(style: .continuous).fill(unresolvedCount == 0 ? CFColor.greenSoft : CFColor.amberSoft))
        }
    }

    /// 逐行输入表单；超过 6 个变量时在固定高度内滚动。
    private var form: some View {
        ScrollView {
            VStack(spacing: FillLayout.rowSpacing) {
                ForEach(specs) { spec in row(for: spec) }
            }
        }
        .frame(height: CGFloat(min(specs.count, FillLayout.maxVisibleRows)) * (FillLayout.rowHeight + FillLayout.rowSpacing) - FillLayout.rowSpacing)
    }

    /// 单行：等宽变量名 + 输入框；聚焦苹果蓝描边，未填且无默认值时琥珀色提示。
    private func row(for spec: TemplateVarSpec) -> some View {
        let isMissing = (values[spec.name] ?? "").isEmpty && spec.defaultValue.isEmpty
        return HStack(spacing: 10) {
            Text(spec.name)
                .font(.cfMono(11, .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(CFColor.ink2)
                .frame(width: 104, alignment: .leading)
            TextField("请输入值", text: binding(for: spec.name))
                .textFieldStyle(.plain)
                .font(.cfSans(12))
                .foregroundStyle(CFColor.ink)
                .focused($focusedVar, equals: spec.name)
                .onSubmit { onConfirm(rendered) }
                .padding(.horizontal, 9)
                .frame(height: FillLayout.rowHeight)
                .background(RoundedRectangle(cornerRadius: FillLayout.radius, style: .continuous).fill(CFColor.elevated))
                .overlay {
                    RoundedRectangle(cornerRadius: FillLayout.radius, style: .continuous)
                        .strokeBorder(strokeColor(focused: focusedVar == spec.name, missing: isMissing), lineWidth: 1)
                }
        }
    }

    /// 变量输入绑定：尚未输入时按空串处理。
    private func binding(for name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    /// 输入框描边：聚焦苹果蓝；未填且无默认值琥珀色；其余发丝线。
    private func strokeColor(focused: Bool, missing: Bool) -> Color {
        focused ? CFColor.blue : (missing ? CFColor.amber.opacity(0.55) : CFColor.hairline)
    }

    /// 等宽小字实时预览，固定 4 行高、超出滚动。
    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel("实时预览")
                Spacer()
                Text("\(rendered.count) 字符").font(.cfMono(9.5)).foregroundStyle(CFColor.ink3)
            }
            ScrollView(.vertical) {
                Text(rendered.isEmpty ? "（空）" : rendered)
                    .font(.cfMono(10.5))
                    .foregroundStyle(CFColor.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: CGFloat(FillLayout.previewLines) * FillLayout.previewLineHeight)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous).fill(CFColor.well))
    }

    /// 键位提示 + 取消 / 确认按钮。
    private var footer: some View {
        HStack(spacing: 6) {
            KeyCap("↵")
            Text("提交").font(.cfMono(9.5)).foregroundStyle(CFColor.ink3)
            KeyCap("esc")
            Text("取消").font(.cfMono(9.5)).foregroundStyle(CFColor.ink3)
            Spacer()
            CFButton("取消", kind: .ghost) { onCancel() }
            CFButton("填充并复制 / 回贴", kind: .blue) { onConfirm(rendered) }
        }
    }
}
