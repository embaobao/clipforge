import SwiftUI
import AppKit

/// 详情正文卡片：HTML / 富文本条目默认「渲染」态（`HTMLPreviewRenderer` 纯离线安全渲染，零 WebKit，链接可点直开系统浏览器），
/// 右上角极轻「渲染 / 原文」分段胶囊；普通文本保持语法高亮原文。复制 / 回贴（⌘C / ↵）始终保留原始 HTML / RTF / 文本格式，⇧↵ 走纯文本。
struct CompanionPreviewTextCard: View {
    let clip: ClipItem
    @Environment(\.colorScheme) private var colorScheme
    /// 为 true 时显示原始 HTML 源码；切条后复位为渲染态。
    @State private var showsSource = false
    /// 渲染缓存：仅在源码 / 深浅外观变化时重算，避免 body 每次重渲染都重新解析 HTML。
    @State private var rendered: AttributedString?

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
            bodyText
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well))
        .onChange(of: clip.id) { _, _ in showsSource = false }
        .task(id: "\(colorScheme == .dark)|\(htmlSource ?? "")") {
            guard let htmlSource else {
                rendered = nil
                return
            }
            rendered = HTMLPreviewRenderer.renderSafe(html: htmlSource, isDark: colorScheme == .dark)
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

    private func modeChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.cfSans(10.5, active ? .semibold : .medium))
                .foregroundStyle(active ? CFColor.ink : CFColor.ink2)
                .padding(.horizontal, 9)
                .frame(height: 20)
                .background(Capsule(style: .continuous).fill(active ? CFColor.elevated : Color.clear))
                .shadow(color: active ? CFColor.shadowSoft : .clear, radius: 3, x: 0, y: 1)
        }
        .buttonStyle(NoChromeButtonStyle())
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
