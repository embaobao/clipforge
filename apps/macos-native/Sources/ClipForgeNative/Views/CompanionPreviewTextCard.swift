import SwiftUI
import AppKit

/// 详情正文卡片：HTML / 富文本条目默认「渲染」态（`HTMLPreviewRenderer` 纯离线安全渲染，零 WebKit，链接可点直开系统浏览器），
/// 右上角极轻「渲染 / 原文」分段胶囊；普通文本保持语法高亮原文。复制 / 回贴（⌘C / ↵）始终保留原始 HTML / RTF / 文本格式，⇧↵ 走纯文本。
/// 底部离线工具胶囊行：按内容推荐的格式化动作（`ContentFormatter`，最多 4 个）与检测到 `{{变量}}` 时的「填变量」；
/// 格式化结果只在卡片内显示、不自动写剪贴板，「存为新条」走采集写入路径置顶，原条目绝不覆盖。
struct CompanionPreviewTextCard: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    /// 为 true 时显示原始 HTML 源码；切条后复位为渲染态。
    @State private var showsSource = false
    /// 渲染缓存：仅在源码 / 深浅外观变化时重算，避免 body 每次重渲染都重新解析 HTML。
    @State private var rendered: AttributedString?
    /// 最近一次离线格式化结果；非 nil 时在卡片顶部显示结果状态条，切条即清除。
    @State private var formatOutcome: CardFormatOutcome?
    /// 「填变量」popover 开关（承载 `TemplateVarFillView`）。
    @State private var fillsVariables = false

    private var isCodeKind: Bool { clip.kind == "CODE" || clip.kind == "JSON" }

    /// 需要按 HTML 渲染的源码：优先核心保存的 `html`；非代码 / JSON 类条目的正文本身像 HTML 时才回退用正文。
    private var htmlSource: String? {
        if let html = clip.html, !html.isEmpty { return html }
        guard !isCodeKind, HTMLPreviewRenderer.looksLikeHTML(clip.content) else { return nil }
        return clip.content
    }

    private var showsRenderedHTML: Bool { htmlSource != nil && !showsSource }

    /// 文本即链接的条目：卡片顶部提供「在浏览器打开 ⌘O」。
    private var linkSubject: OpenSubject? {
        guard let subject = OpenTargets.subject(for: clip), case .url = subject else { return nil }
        return subject
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if linkSubject != nil || htmlSource != nil {
                HStack(spacing: 6) {
                    if let linkSubject {
                        OpenWithControl(subject: linkSubject, primaryKind: .blue, height: 24)
                    }
                    Spacer(minLength: 0)
                    if htmlSource != nil { modeSwitch }
                }
            }
            if let formatOutcome { outcomeBar(formatOutcome) }
            bodyText
            toolRow
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
        .onChange(of: clip.id) { _, _ in
            showsSource = false
            formatOutcome = nil
        }
        .task(id: "\(colorScheme == .dark)|\(htmlSource ?? "")") {
            guard let htmlSource else {
                rendered = nil
                return
            }
            rendered = HTMLPreviewRenderer.renderSafe(html: htmlSource, isDark: colorScheme == .dark)
        }
        .popover(isPresented: $fillsVariables) {
            TemplateVarFillView(
                templateText: workingText,
                onConfirm: { filled in
                    fillsVariables = false
                    _ = model.copyToPasteboardMarked(filled)
                    model.showToast("已填充并复制")
                },
                onCancel: { fillsVariables = false }
            )
            .id(workingText)
        }
    }

    @ViewBuilder
    private var bodyText: some View {
        if showsRenderedHTML, let rendered, !rendered.characters.isEmpty {
            Text(rendered)
                .font(.cfSans(12.8, .regular))
                .lineSpacing(4.8)
                .foregroundStyle(CFColor.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // 非渲染态，或渲染后无可读正文（如只有脚本）：回退原文，不让卡片空白
            sourceText
        }
    }

    private var sourceText: some View {
        Text(RichText.highlight(htmlSource ?? clip.content))
            .font(isCodeKind || htmlSource != nil ? .cfMono(12, .regular) : .cfSans(12.8, .regular))
            .lineSpacing(isCodeKind ? 3.5 : 4.8)
            .foregroundStyle(CFColor.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 极轻「渲染 / 原文」分段胶囊：仅 HTML / 富文本条目出现。
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            modeChip("渲染", active: !showsSource) { showsSource = false }
            modeChip("原文", active: showsSource) { showsSource = true }
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(CFColor.wellStrong))
        .help("切换 HTML 渲染 / 原始源码（复制与回贴始终保留原格式）")
    }

    /// 分段 / 工具胶囊共用：激活为抬升态；`inactiveFill` 为未激活底色（分段胶囊在容器内透明，独立工具胶囊用 `wellStrong`）。
    private func modeChip(
        _ title: String, active: Bool, inactiveFill: Color = Color.clear, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.cfSans(10.5, active ? .semibold : .medium))
                .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 20)
                .background(Capsule(style: .continuous).fill(active ? CFColor.elevated : inactiveFill))
                .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
        }
        .buttonStyle(NoChromeButtonStyle())
    }

    // MARK: - 离线工具（格式化 / 填变量）

    /// 参与离线工具的文本：与「原文」态一致（HTML 条目取 HTML 源码，其余取正文）。
    private var workingText: String { htmlSource ?? clip.content }

    /// 离线工具胶囊行：最多 4 个推荐格式化动作 + 检测到 `{{变量}}` 时的「填变量」；点击动作立即离线执行并显示结果状态条。
    private var toolRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(ContentFormatter.suggestedActions(for: workingText).prefix(4))) { action in
                modeChip(action.shortTitle, active: formatOutcome?.action == action, inactiveFill: CFColor.wellStrong) {
                    formatOutcome = CardFormatOutcome(action: action, result: ContentFormatter.run(action, on: workingText))
                }
            }
            if !TemplateVariables.extract(from: workingText).isEmpty {
                modeChip("填变量", active: false, inactiveFill: CFColor.wellStrong) { fillsVariables = true }
                    .help("检测到 {{变量}} 占位符：填写后复制")
            }
            Spacer(minLength: 0)
        }
    }

    /// 结果状态条：绿 = 成功；红 = JSON 语法错误（精确到第 X 行第 Y 列）；琥珀 = 其它失败。
    /// 仅合法且有变更时提供「复制结果」（写剪贴板并标记自写）/「存为新条」（原条目绝不覆盖）；✕ 收起回到原预览。
    private func outcomeBar(_ outcome: CardFormatOutcome) -> some View {
        let result = outcome.result
        let changed = result.isValid && result.output != workingText
        let syntaxError = !result.isValid && result.errorLine != nil
        let tint: Color = result.isValid ? CFColor.green : (syntaxError ? CFColor.red : CFColor.amber)
        let soft: Color = result.isValid ? CFColor.greenSoft : (syntaxError ? CFColor.redSoft : CFColor.amberSoft)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(result.summary)
                    .font(.cfMono(10.5))
                    .foregroundStyle(result.isValid ? CFColor.ink2 : tint)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { formatOutcome = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(CFColor.ink3)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NoChromeButtonStyle())
                .help("收起结果，回到原预览")
            }
            if changed {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    CFButton("复制结果", kind: .ghost, height: 22) {
                        _ = model.copyToPasteboardMarked(result.output)
                        model.showToast("已复制结果")
                    }
                    CFButton("存为新条", kind: .ghost, height: 22) {
                        model.saveAsNewClip(result.output, source: clip)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(soft))
    }
}

/// 卡片内一次离线格式化的执行结果（动作 + 结果），用于状态条展示与胶囊激活态。
private struct CardFormatOutcome: Equatable {
    let action: FormatAction
    let result: FormatResult
}

/// 胶囊短文案（完整名称见 `FormatAction.title`），保证一行最多 5 枚胶囊不换行。
private extension FormatAction {
    var shortTitle: String {
        switch self {
        case .jsonPretty: return "格式化 JSON"
        case .jsonMinify: return "压缩"
        case .jsonValidate: return "校验"
        case .xmlPretty: return "缩进"
        case .urlEncode: return "URL 编码"
        case .urlDecode: return "URL 解码"
        case .unicodeUnescape: return "反转义"
        }
    }
}

/// 正文为本地路径（`~/…` / 绝对路径）时的文件卡片：真实文件图标 + 友好类型名 + 存在性状态灯 + 「打开 ⌘O」与打开方式下拉。
struct CompanionLocalPathCard: View {
    let path: String
    @State private var icon: NSImage?
    @State private var exists: Bool?
    @State private var typeDescription = "文件"

    private var isMissing: Bool { exists == false }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Color.clear
                }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text((path as NSString).lastPathComponent)
                    .font(.cfSans(12.5, .medium))
                    .foregroundStyle(isMissing ? CFColor.ink3 : CFColor.ink)
                    .lineLimit(1)
                Text("\(typeDescription) · \(ClipAttachments.abbreviatedPath(path))")
                    .font(.cfMono(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Circle()
                .fill(exists == nil ? CFColor.ink3 : (isMissing ? CFColor.amber : CFColor.green))
                .frame(width: 6, height: 6)
                .help(isMissing ? "文件不存在或已移动" : "本地文件")
            OpenWithControl(subject: .path(path), primaryKind: .blue, height: 24)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
        .task(id: path) {
            let cache = ClipThumbnailCache.shared
            let loaded = await cache.fileIcon(path: path, pointSize: 28)
            let existing = await cache.existingCount([path]) == 1
            guard !Task.isCancelled else { return }
            icon = loaded
            exists = existing
            typeDescription = ClipAttachments.typeDescription(forPath: path)
        }
    }
}
