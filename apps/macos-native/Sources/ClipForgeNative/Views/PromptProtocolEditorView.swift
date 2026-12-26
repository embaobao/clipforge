import SwiftUI
import AppKit

// MARK: - 环境服务与共享扩展

/// 导出 JSON 写入系统剪贴板的环境服务（返回是否成功）：宿主应注入「先标记自身写回再写入」的实现（如
/// `AppModel.copyToPasteboardMarked`），否则导出内容会被剪贴板监听采集为新条目；默认直写系统剪贴板。
private struct PromptPasteboardWriterKey: EnvironmentKey {
    static let defaultValue: (String) -> Bool = { text in NSPasteboard.general.clearContents(); return NSPasteboard.general.setString(text, forType: .string) }
}
extension EnvironmentValues {
    /// 提示词编排器导出时使用的剪贴板写入服务。
    var cfCopyToPasteboard: (String) -> Bool { get { self[PromptPasteboardWriterKey.self] } set { self[PromptPasteboardWriterKey.self] = newValue } }
}
extension PromptTemplateStore {
    /// 全局共享仓库：标准 `UserDefaults`，键 `cf.promptTemplates`。
    static let shared = PromptTemplateStore()
}
extension Color {
    /// 按分组名稳定取色（同分组同色），列表图标因此有一眼可辨的分组节奏。
    static func promptGroupTint(_ group: String) -> Color {
        [CFColor.blue, CFColor.green, CFColor.amber, CFColor.star][group.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % 4]
    }
}

/// 浅底输入控件：`height <= 32` 为单行输入框（名称 / 副标题 / 分组），否则为多行编辑器（正文 / 系统提示词 / 导入内容）。
private func protocolInput(_ placeholder: String = "", text: Binding<String>, height: CGFloat = 28) -> some View {
    Group {
        if height > 32 { TextEditor(text: text).font(.cfMono(11)).scrollContentBackground(.hidden) }
        else { TextField("", text: text, prompt: Text(placeholder).foregroundColor(CFColor.ink3)).textFieldStyle(.plain).font(.cfSans(12)) }
    }
    .foregroundStyle(CFColor.ink).padding(8).frame(height: height)
    .background { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well) }
    .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5) }
}

// MARK: - 编排器

/// 提示词协议编排器（Apple 快捷指令式模板维护工作区）：左栏筛选 + 模板列表 + 新建 / 导入 / 导出，
/// 右栏三段可视化卡片（身份与输出去向协议 / 模板与变量胶囊 / 真实剪贴板实时预览与试跑）。
/// 不依赖 `AppModel`：数据完全走 `PromptTemplateStore`，变更经 `onTemplatesChanged` 回传宿主，试跑经 `onTestRun` 回传。
struct PromptProtocolEditorView: View {
    /// 左栏筛选标签及命中规则：全部 / 固定到悬浮条 / 纯本地键入 / AI 生成。
    private static let filters: [(title: String, matches: (PromptTemplateSpec) -> Bool)] = [
        ("全部", { _ in true }), ("悬浮条", { $0.pinnedSlot != nil }), ("本地键入", { $0.execution == .localRender }), ("AI 生成", { $0.execution == .aiStream })
    ]
    let store: PromptTemplateStore
    /// 预览所用真实剪贴板上下文；密钥类内容在预览时强制脱敏。
    let previewContext: PromptClipboardContext
    let onTemplatesChanged: (([PromptTemplateSpec]) -> Void)?
    let onTestRun: ((PromptTemplateSpec) -> Void)?
    /// 全部模板（单一事实源，每次变更整体回写仓库）。
    @State private var specs: [PromptTemplateSpec]
    @State private var selectedID: String?
    @State private var filterIndex = 0
    @State private var importPresented = false
    @State private var importText = ""
    @State private var statusHint: String?
    @Environment(\.cfCopyToPasteboard) private var copyToPasteboard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 初始化：载入仓库全部模板并定位初始选中项（`initialSelectedID` 不存在时退到第 1 条）。
    init(store: PromptTemplateStore = .shared, previewContext: PromptClipboardContext, initialSelectedID: String? = nil,
         onTemplatesChanged: (([PromptTemplateSpec]) -> Void)? = nil, onTestRun: ((PromptTemplateSpec) -> Void)? = nil) {
        self.store = store
        self.previewContext = previewContext
        self.onTemplatesChanged = onTemplatesChanged
        self.onTestRun = onTestRun
        let loaded = store.specs
        _specs = State(initialValue: loaded)
        _selectedID = State(initialValue: initialSelectedID.flatMap { id in loaded.contains { $0.id == id } ? id : nil } ?? loaded.first?.id)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(CFColor.hairline).frame(width: 0.5)
            detail
        }
        .overlay { if importPresented { importOverlay } }
        .overlay(alignment: .bottom) { // 底部轻提示胶囊（导出 / 导入 / 删除结果），2.4s 后自动消失
            if let statusHint {
                Text(statusHint).font(.cfSans(11.5, .medium)).foregroundStyle(CFColor.ink).lineLimit(1).padding(.horizontal, 13).padding(.vertical, 6.5)
                    .background { Capsule(style: .continuous).fill(CFColor.elevated).shadow(color: CFColor.shadowWinAmbient, radius: 10, x: 0, y: 4) }
                    .overlay { Capsule(style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5) }
                    .transition(.opacity.combined(with: .offset(y: 8))).padding(.bottom, 12)
                    .task(id: statusHint) { try? await Task.sleep(for: .seconds(2.4)); self.statusHint = nil }
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: statusHint)
    }

    private var filtered: [PromptTemplateSpec] { specs.filter(Self.filters[filterIndex].matches) }
    private var selected: PromptTemplateSpec? { specs.first { $0.id == selectedID } }

    /// 左栏（236pt）：筛选标签 → 可滚动模板卡片 → 新建 / 导入 / 导出。
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            PromptWrappingLayout(spacing: 6, lineSpacing: 6) {
                ForEach(Self.filters.indices, id: \.self) { index in
                    PromptChip(label: Self.filters[index].title, isActive: index == filterIndex) { filterIndex = index }.help("只看\(Self.filters[index].title)模板")
                }
            }.padding(.horizontal, 12).padding(.vertical, 11)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(filtered) { spec in templateRow(spec) }
                    if filtered.isEmpty { Text("暂无模板").font(.cfSans(11.5)).foregroundStyle(CFColor.ink3).padding(.top, 18) }
                }.padding(.horizontal, 10)
            }.frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                CFButton("+ 新建", height: 24) { createTemplate() }
                Spacer(minLength: 0)
                CFButton("导入", kind: .ghost, height: 24) { importText = ""; importPresented = true }
                CFButton("导出", kind: .ghost, height: 24) { exportTemplates() }
            }.padding(.horizontal, 12).padding(.vertical, 10)
        }.frame(width: 236).background(CFColor.well)
    }

    /// 模板卡片行：图标 + 名称 + 输出去向徽章 + `⌥N` 槽位 + 启用点；选中为抬升玻璃。
    private func templateRow(_ spec: PromptTemplateSpec) -> some View {
        let isSelected = spec.id == selectedID
        return Button { selectedID = spec.id } label: {
            HStack(spacing: 7) {
                SquircleIconBadge(symbol: spec.icon, tint: .promptGroupTint(spec.group), size: 26)
                Text(spec.name).font(.cfSans(12, isSelected ? .semibold : .medium)).foregroundStyle(spec.enabled ? CFColor.ink : CFColor.ink3).lineLimit(1)
                Spacer(minLength: 2)
                StatusPill(text: spec.delivery.badge, fg: CFColor.blueInk, bg: CFColor.blueSoft)
                if let slot = spec.pinnedSlot { KeyCap("⌥\(slot)") }
                DotIndicator(ok: spec.enabled)
            }
            .padding(.horizontal, 8).frame(height: 42).contentShape(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous))
            .background { RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous).fill(isSelected ? CFColor.elevated : Color.clear)
                .shadow(color: isSelected ? CFColor.shadowSoft : Color.clear, radius: 4, x: 0, y: 2) }
        }.buttonStyle(NoChromeButtonStyle()).help(spec.subtitle.isEmpty ? spec.name : spec.subtitle)
    }

    /// 右栏：选中模板的三段卡片（可滚动）。
    private var detail: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if let spec = selected {
                PromptTemplateDetailSection(
                    spec: Binding(get: { selected ?? spec }, set: { updated in edit(spec.id) { $0 = updated } }), previewContext: previewContext,
                    onPinSlot: { slot in specs = PromptTemplateStore.pinToSlot(slot, for: spec.id, in: specs); edit(spec.id) { _ in } },
                    onTestRun: onTestRun, onDelete: { deleteTemplate(spec.id) }
                )
                .id(spec.id).padding(EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18)).frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    /// 修改一条模板：刷新修改时间后整体回写仓库并通知宿主。
    private func edit(_ id: String, _ change: (inout PromptTemplateSpec) -> Void) {
        guard let index = specs.firstIndex(where: { $0.id == id }) else { return }
        change(&specs[index])
        specs[index].updatedAt = Date()
        persist()
    }

    /// 整体回写仓库并通知宿主；删光时仓库回落出厂模板，内存与选中项同步跟随。
    private func persist() {
        store.save(specs)
        if specs.isEmpty { specs = store.specs; selectedID = specs.first?.id }
        onTemplatesChanged?(specs)
    }

    /// 新建空白模板（AI 生成 · 仅复制 · 全类型适用）并选中；切回「全部」保证在列表可见。
    private func createTemplate() {
        let spec = PromptTemplateSpec(id: "custom.\(UUID().uuidString.prefix(8))", name: "新快捷提示词", subtitle: "", icon: "sparkles", group: "自定义",
                                      promptTemplate: "{{clipboard}}", outputFormat: .plainText, delivery: .copyOnly)
        specs = PromptTemplateStore.upsert(spec, in: specs)
        selectedID = spec.id; filterIndex = 0
        persist()
    }

    /// 删除模板并选中相邻项（越界退到末项），避免右栏闪空。
    private func deleteTemplate(_ id: String) {
        let index = filtered.firstIndex { $0.id == id } ?? 0
        specs = PromptTemplateStore.remove(id: id, from: specs)
        let remaining = specs.filter(Self.filters[filterIndex].matches)
        selectedID = remaining.indices.contains(index) ? remaining[index].id : remaining.last?.id
        persist()
        statusHint = "已删除模板"
    }

    /// 导出全部模板为 JSON 写入系统剪贴板；失败时如实提示。
    private func exportTemplates() {
        guard let json = try? PromptTemplateEngine.exportJSON(specs) else { statusHint = "导出失败：内容无法编码"; return }
        statusHint = copyToPasteboard(json) ? "已复制 \(specs.count) 条模板到剪贴板" : "导出失败：剪贴板暂不可写"
    }

    /// 合并导入：按 `id` 覆盖同名片，其余保留；完成后选中最前一条。
    private func mergeImport() {
        guard let imported = imports else { return }
        for spec in imported { specs = PromptTemplateStore.upsert(spec, in: specs) }
        selectedID = imported.first?.id; filterIndex = 0; importPresented = false
        persist()
        statusHint = "已导入 \(imported.count) 条模板"
    }

    /// 粘贴内容解析结果；非法 JSON 为 nil。
    private var imports: [PromptTemplateSpec]? { try? PromptTemplateEngine.importJSON(importText) }

    /// 导入弹层（卡片内浮层，不用系统 Sheet）：粘贴导出的 JSON，校验通过后按 `id` 合并；结果行合法为绿色、非法为琥珀色。
    private var importOverlay: some View {
        let imported = imports
        let overwritten = imported?.filter { item in specs.contains { $0.id == item.id } }.count ?? 0
        let message = imported.map { "可导入 \($0.count) 条 · 其中 \(overwritten) 条覆盖现有模板" }
            ?? (importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "粘贴本编辑器「导出」得到的内容" : "无法识别：请粘贴完整的导出内容")
        return ZStack {
            Rectangle().fill(CFColor.ink.opacity(0.10)).onTapGesture { importPresented = false }
            VStack(alignment: .leading, spacing: 11) {
                Text("导入快捷提示词").font(.cfSans(13, .semibold)).foregroundStyle(CFColor.ink)
                protocolInput(text: $importText, height: 150)
                Text(message).font(.cfSans(11)).foregroundStyle(imported == nil ? CFColor.amber : CFColor.green).lineLimit(2)
                HStack(spacing: 6) {
                    CFButton("从剪贴板粘贴", kind: .ghost, height: 24) { importText = NSPasteboard.general.string(forType: .string) ?? "" }; Spacer(minLength: 0)
                    CFButton("取消", kind: .ghost, height: 24) { importPresented = false }
                    CFButton("合并导入", kind: .blue, height: 24) { mergeImport() }.disabled(imported == nil).opacity(imported == nil ? 0.5 : 1)
                }
            }
            .padding(16).frame(width: 440)
            .background { RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.elevated) }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).strokeBorder(CFColor.topHighlight.opacity(0.7), lineWidth: 0.75).allowsHitTesting(false) }
            .shadow(color: CFColor.shadowWinAmbient, radius: 18, x: 0, y: 10)
            .onExitCommand { importPresented = false }
        }
    }
}

// MARK: - 右栏三段卡片

/// 选中模板的三段可视化卡片：身份与输出去向协议 → 模板与变量胶囊 → 真实剪贴板实时预览与试跑。
/// 经 `spec` 绑定直接回写宿主仓库；槽位固定、试跑、删除经回调交宿主处理。
private struct PromptTemplateDetailSection: View {
    /// 落点文案（与 `badge` 同义，不用「回写 / 键入原应用」等术语）。
    private static let deliveryTitles: [PromptDeliveryPolicy: String] = [.insertTopAndCopy: "置顶并复制", .showInDetail: "展开详情回显", .autoPaste: "直接自动键入", .copyOnly: "仅复制"]
    @Binding var spec: PromptTemplateSpec
    /// 预览所用真实剪贴板上下文；密钥类内容在预览时强制脱敏。
    let previewContext: PromptClipboardContext
    let onPinSlot: (Int?) -> Void
    let onTestRun: ((PromptTemplateSpec) -> Void)?
    let onDelete: () -> Void
    /// 删除二次确认态；2.4s 无操作自动退出。
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            card("身份与输出去向", systemImage: "slider.horizontal.3") { identityRows }
            card("模板与变量", systemImage: "curlybraces") { templateRows }
            previewCard
        }
    }

    /// 抬升玻璃卡片（复用设置页 `PreferenceGroupCard`）：标题行 + 内容。
    private func card<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 0) { header(title, systemImage: systemImage); content() }.frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func header(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(CFColor.blue)
            Text(title).font(.cfSans(12.5, .semibold)).foregroundStyle(CFColor.ink)
        }.padding(.vertical, 11)
    }

    /// 字段块：标题 + 可选说明 + 控件；顶部发丝线与上一字段分隔（首行同时分隔标题）。
    private func field<Content: View>(_ title: String, hint: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) { Text(title).font(.cfSans(12, .medium)).foregroundStyle(CFColor.ink); if let hint { Text(hint).font(.cfSans(10.5)).foregroundStyle(CFColor.ink3) } }
            content()
        }.padding(.vertical, 10).overlay(alignment: .top) { RowDivider() }
    }

    /// 卡片一：身份与输出去向协议（名称 / 副标题 / 分组 / 启用 / 悬浮条槽位 / 执行方式 / 输出格式 / 默认落点 / 适用类型 / 输出校验）。
    private var identityRows: some View {
        Group {
            field("名称", hint: "列表与悬浮条上显示的名字") { HStack(spacing: 10) { SquircleIconBadge(symbol: spec.icon, tint: .promptGroupTint(spec.group), size: 28); protocolInput("例如：周报润色", text: $spec.name) } }
            field("副标题") { protocolInput("一句话说明用途", text: $spec.subtitle) }
            field("分组") { HStack(spacing: 10) { protocolInput("例如：整理 / 改写 / 诊断", text: $spec.group); TogglePill(isOn: $spec.enabled); Text(spec.enabled ? "已启用" : "已停用").font(.cfSans(11)).foregroundStyle(CFColor.ink3) } }
            field("固定到悬浮条槽位", hint: "同槽位自动互斥") {
                Picker("", selection: Binding(get: { spec.pinnedSlot }, set: { onPinSlot($0) })) {
                    Text("无").tag(Int?.none)
                    ForEach(1...4, id: \.self) { Text("⌥\($0)").tag(Int?.some($0)) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            field("执行方式", hint: "纯本地只替换变量、不经模型；AI 生成交给默认 AI 通道") { ProtocolChoiceStrip(options: PromptExecutionMode.allCases.map { (value: $0, title: $0 == .localRender ? "纯本地 0ms" : "AI 生成") }, selection: $spec.execution) }
            field("输出格式", hint: "决定校验方式与详情区展示") { ProtocolChoiceStrip(options: PromptOutputFormat.allCases.map { (value: $0, title: $0.title) }, selection: $spec.outputFormat) }
            field("默认落点", hint: "校验通过后结果自动去这里") { ProtocolChoiceStrip(options: PromptDeliveryPolicy.allCases.map { (value: $0, title: Self.deliveryTitles[$0] ?? $0.title) }, selection: $spec.delivery) }
            field("适用内容类型", hint: spec.acceptedKinds.isEmpty ? "全部适用 · 点按可排除" : "仅勾选的类型可用") { kindChips }
            field("输出校验", hint: "未通过校验的结果不落点") { guardToggles }
        }
    }

    /// 内容类型多选胶囊：未排除任何类型时显示为全部勾选；排除后写入 `acceptedKinds`。
    private var kindChips: some View {
        let selectedKinds = spec.acceptedKinds.isEmpty ? SmartContentKind.allCases : spec.acceptedKinds
        return PromptWrappingLayout(spacing: 6, lineSpacing: 6) {
            ForEach(SmartContentKind.allCases) { kind in
                PromptChip(label: kind.title, systemImage: selectedKinds.contains(kind) ? "checkmark.circle.fill" : "circle", isActive: selectedKinds.contains(kind)) { toggleKind(kind) }
            }
        }
    }

    /// 勾选 / 排除某类型；重新勾满即回到「全部适用」的空列表语义，保证推荐排序一致。
    private func toggleKind(_ kind: SmartContentKind) {
        var kinds = spec.acceptedKinds.isEmpty ? SmartContentKind.allCases : spec.acceptedKinds
        if kinds.contains(kind) { kinds.removeAll { $0 == kind } } else { kinds.append(kind) }
        spec.acceptedKinds = kinds.count == SmartContentKind.allCases.count ? [] : kinds
    }

    /// 四个输出校验开关：非空 / 剥离寒暄 / 保留变量 / 校验 JSON。
    private var guardToggles: some View {
        let items: [(String, String, Binding<Bool>)] = [("非空", "空结果不落点", $spec.guards.requireNonEmpty), ("剥离寒暄", "去掉「好的，以下是…」这类开头", $spec.guards.stripPreamble),
                                                        ("保留变量", "{{变量}} 必须原样出现在输出里", $spec.guards.preservePlaceholders), ("校验 JSON", "输出必须是合法 JSON", $spec.guards.validateJSON)]
        return PromptWrappingLayout(spacing: 14, lineSpacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in HStack(spacing: 6) { TogglePill(isOn: item.2); Text(item.0).font(.cfSans(11)).foregroundStyle(CFColor.ink2).lineLimit(1) }.help(item.1) }
        }
    }

    /// 卡片二：模板与变量胶囊；`systemPrompt` 仅 AI 生成时展开，纯本地折叠成一行说明。
    private var templateRows: some View {
        Group {
            field("变量", hint: "点一下插到正文末尾") { variableChips }
            field("正文", hint: "{{变量}} 执行时替换为真实内容") { protocolInput(text: $spec.promptTemplate, height: 92) }
            if spec.execution == .aiStream {
                field("系统提示词", hint: "告诉 AI 怎么处理") { protocolInput(text: $spec.systemPrompt, height: 92) }
            } else {
                Text("纯本地 0ms：只替换变量，不使用系统提示词").font(.cfSans(11)).foregroundStyle(CFColor.ink3).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10).overlay(alignment: .top) { RowDivider() }
            }
        }
    }

    /// 内置变量胶囊（取自引擎 `builtInVariables`）+「+ 运行时变量」，点击把 `{{token}}` 追加到正文末尾（非空正文先补换行）。
    private var variableChips: some View {
        PromptWrappingLayout(spacing: 6, lineSpacing: 6) {
            ForEach(PromptTemplateEngine.builtInVariables, id: \.token) { variable in
                PromptChip(label: variable.label, isActive: true) { spec.promptTemplate += (spec.promptTemplate.isEmpty || spec.promptTemplate.hasSuffix("\n") ? "" : "\n") + variable.token }
                    .help("\(variable.hint) · 插入 \(variable.token)")
            }
            PromptChip(label: "运行时变量", systemImage: "plus", isActive: true) { spec.promptTemplate += "\n{{补充要求:默认值}}" }.help("执行前弹框填写的变量 · 插入 {{补充要求:默认值}}")
        }
    }

    /// 卡片三：真实剪贴板实时预览与试跑；右上「试跑一次」与「删除」（两步确认）。
    private var previewCard: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    header("实时预览与试跑", systemImage: "eye")
                    Spacer(minLength: 8)
                    Button(action: { if confirmingDelete { onDelete() } else { confirmingDelete = true } }) { Text(confirmingDelete ? "确认删除？" : "删除").font(.cfSans(11.5, .medium)).foregroundStyle(confirmingDelete ? CFColor.red : CFColor.ink2) }
                        .buttonStyle(NoChromeButtonStyle()).help("再点一次确认删除；全部删光后恢复出厂模板")
                    if let onTestRun { CFButton("试跑一次", kind: .blue, height: 22) { onTestRun(spec) }.help("用最新一条剪贴板内容按本协议执行一次") }
                }
                RowDivider()
                field("执行时发送的内容", hint: previewHint) { previewBox }
                runtimeVariablesRow
            }.frame(maxWidth: .infinity, alignment: .topLeading)
        }.task(id: confirmingDelete) { try? await Task.sleep(for: .seconds(2.4)); confirmingDelete = false }
    }

    /// 预览来源说明；密钥类内容标注已脱敏。
    private var previewHint: String {
        (previewContext.kind == .secretToken ? "已脱敏（实际执行使用原文）· " : "") + "来源 \(previewContext.sourceApp.isEmpty ? "剪贴板" : previewContext.sourceApp) · \(previewContext.kind.title)"
    }

    /// 拼装后的输入载荷：密钥类内容用脱敏文本（`{{clipboard}}` 与 `{{clipboard:masked}}` 都打码），超长只展示开头。
    private var previewBox: some View {
        var context = previewContext
        if context.kind == .secretToken { context.text = context.maskedText }
        var rendered = PromptTemplateEngine.renderInput(spec, context: context)
        if rendered.count > 1200 { rendered = String(rendered.prefix(1200)) + "\n…（已截断，共 \(rendered.count) 字符）" }
        return ScrollView(.vertical, showsIndicators: false) {
            Text(RichText.highlight(rendered.isEmpty ? "（空）正文里还没有内容" : rendered)).font(.cfMono(10.5)).foregroundStyle(CFColor.ink)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 110).padding(10).background { RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous).fill(CFColor.well) }
    }

    /// 识别出的运行时变量及默认值（执行前需填写）；未使用时直接说明。
    private var runtimeVariablesRow: some View {
        let variables = PromptTemplateEngine.runtimeVariables(in: spec)
        let listed = variables.map { $0.defaultValue.isEmpty ? $0.name : "\($0.name)（默认：\($0.defaultValue)）" }.joined(separator: " · ")
        return field("运行时变量", hint: variables.isEmpty ? "无 · 可直接执行" : "执行前先填写") { Text(variables.isEmpty ? "未使用运行时变量" : listed).font(.cfSans(11)).foregroundStyle(variables.isEmpty ? CFColor.ink3 : CFColor.amber) }
    }
}

// MARK: - 复用小件

/// 单选胶囊条：执行方式 / 输出格式 / 默认落点共用，可换行。
private struct ProtocolChoiceStrip<Option: Hashable>: View {
    let options: [(value: Option, title: String)]
    @Binding var selection: Option

    var body: some View {
        PromptWrappingLayout(spacing: 6, lineSpacing: 6) {
            ForEach(options, id: \.value) { option in PromptChip(label: option.title, isActive: option.value == selection) { selection = option.value } }
        }
    }
}

/// 轻量胶囊按钮：筛选 / 单选 / 类型多选 / 变量插入共用；`isActive` 为苹果蓝轻底。
private struct PromptChip: View {
    let label: String
    var systemImage: String? = nil
    var isActive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) { if let systemImage { Image(systemName: systemImage).font(.system(size: 9.5, weight: .semibold)) }; Text(label).font(.cfSans(11, isActive ? .semibold : .medium)).lineLimit(1) }
            .foregroundStyle(isActive ? CFColor.blueInk : CFColor.ink2).padding(.horizontal, 9).frame(height: 24)
            .background { Capsule(style: .continuous).fill(isActive ? CFColor.blueSoft : CFColor.well) }
            .contentShape(Capsule(style: .continuous))
        }.buttonStyle(PressScaleStyle(scale: 0.95))
    }
}

/// 换行布局：子视图逐个按理想宽度排布，放不下时折到下一行；筛选 / 变量 / 类型胶囊与校验开关共用。
private struct PromptWrappingLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(width: proposal.width, subviews: subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, position) in zip(subviews, arrange(width: bounds.width, subviews: subviews).positions) { subview.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified) }
    }

    /// 逐个测量并按可用宽度折行；宽度未指定（nil / 无穷）时排成一行。
    private func arrange(width: CGFloat?, subviews: Subviews) -> (size: CGSize, positions: [CGPoint]) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + spacing + size.width > (width ?? .greatestFiniteMagnitude) { x = 0; y += rowHeight + lineSpacing; rowHeight = 0 }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxWidth = max(maxWidth, x - spacing)
        }
        return (CGSize(width: maxWidth, height: subviews.isEmpty ? 0 : y + rowHeight), positions)
    }
}
