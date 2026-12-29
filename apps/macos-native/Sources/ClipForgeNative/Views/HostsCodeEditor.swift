import SwiftUI
import AppKit
import Darwin

/// 原生 AppKit 流畅 Hosts 代码编辑器（NSScrollView + NSTextView）：
/// 120Hz 惯性滚动、实时轻量语法着色、选区级 `⌘/` 注释切换、`⌘S` 落盘热应用、`⌘F` 查找；
/// 只读查看系统 `/etc/hosts` 时以 `isEditable = false` 无缝复用同一套流畅视图。
struct HostsCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var isEditable: Bool = true
    var onSaveShortcut: (() -> Void)? = nil

    /// 等宽基础字体：空一行说明其 12.5pt 与 textContainerInset 共同决定舒适的代码密度。
    static let font: NSFont = .monospacedSystemFont(ofSize: 12.5, weight: .regular)

    /// 默认文本属性：域名与普通代码统一使用系统主色（深浅色自适应）。
    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.labelColor]
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = HostsTextView(frame: scrollView.contentView.bounds)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textContainer?.lineFragmentPadding = 0
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        // 快捷键回调挂在 NSTextView 子类上，不依赖全局菜单或 SwiftUI 包裹监听。
        textView.onToggleComment = { [weak coordinator = context.coordinator] in
            coordinator?.toggleCommentInSelection()
        }
        textView.onSave = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSaveShortcut?()
        }
        textView.onFind = { [weak textView] in textView?.showFindBar() }
        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.applyExternal(text: text, force: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? HostsTextView else { return }
        if textView.isEditable != isEditable { textView.isEditable = isEditable }
        // 仅在外部文本真正变化时写回，避免每次 SwiftUI 重绘打断光标与滚动位置。
        if textView.string != text { context.coordinator.applyExternal(text: text, force: false) }
    }

    /// 选区级注释切换纯函数（无 UI 可直接单测）：只改动选区覆盖（或光标所在）的整行，
    /// 全为注释则去前缀，否则只给未注释的非空行加 `# `；空行与选区外文本一律不动。
    nonisolated static func toggleComment(
        in text: String, selectedRange: NSRange
    ) -> (text: String, selectedRange: NSRange) {
        let ns = text as NSString
        let total = ns.length
        let location = min(max(selectedRange.location, 0), total)
        let length = min(max(selectedRange.length, 0), total - location)
        var effective = NSRange(location: location, length: length)
        // 选区恰好包含行尾换行时退一格，避免把下一行也卷进注释范围。
        if effective.length > 0 {
            let last = effective.location + effective.length - 1
            if ns.character(at: last) == 10 { effective.length -= 1 }
        }
        let lineRange = ns.lineRange(for: effective)
        guard lineRange.length > 0 else { return (text, selectedRange) }
        let block = ns.substring(with: lineRange)
        var lines = block.components(separatedBy: "\n")
        let meaningful = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !meaningful.isEmpty else { return (text, selectedRange) }
        let allCommented = meaningful.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        var deltas = [Int](repeating: 0, count: lines.count)
        for index in lines.indices {
            let line = lines[index]
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty,
                  let first = line.firstIndex(where: { $0 != " " && $0 != "\t" }) else { continue }
            let indent = String(line[..<first])
            let body = line[first...]
            if allCommented {
                if body.hasPrefix("# ") {
                    let cut = line.index(first, offsetBy: 2)
                    lines[index] = indent + String(line[cut...])
                    deltas[index] = -2
                } else if body.hasPrefix("#") {
                    let cut = line.index(after: first)
                    lines[index] = indent + String(line[cut...])
                    deltas[index] = -1
                }
            } else if !body.hasPrefix("#") {
                lines[index] = "# " + line
                deltas[index] = 2
            }
        }
        let oldLines = block.components(separatedBy: "\n")
        let newText = ns.replacingCharacters(in: lineRange, with: lines.joined(separator: "\n"))
        let blockStart = lineRange.location
        let blockEnd = NSMaxRange(lineRange)
        func map(_ position: Int) -> Int {
            let relative = min(max(position - blockStart, 0), lineRange.length)
            var cursor = 0
            var delta = 0
            for (index, oldLine) in oldLines.enumerated() {
                let lineLen = (oldLine as NSString).length
                let lineEnd = cursor + lineLen
                if relative <= lineEnd {
                    let rawOffset = relative - cursor
                    let shift = deltas[index]
                    var mapped = rawOffset
                    if shift > 0 { mapped = rawOffset == 0 ? 0 : rawOffset + shift }
                    if shift < 0 { mapped = rawOffset == 0 ? 0 : max(0, rawOffset + shift) }
                    return min(blockStart + cursor + delta + mapped, (newText as NSString).length)
                }
                delta += deltas[index]
                cursor = lineEnd + 1
            }
            return min(blockStart + (blockEnd - blockStart) + delta, (newText as NSString).length)
        }
        let start = map(location)
        let end = max(start, map(location + length))
        return (newText, NSRange(location: start, length: end - start))
    }

    /// 逐行批量语法着色（一次 begin/endEditing）：注释绿、首词合法 IP 蓝、域名主色、非法行红。
    static func applyHighlighting(to storage: NSTextStorage, text: String) {
        let ns = text as NSString
        storage.beginEditing()
        if ns.length > 0 {
            storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: ns.length))
        }
        var cursor = 0
        while cursor < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let lineEnd = NSMaxRange(lineRange)
            guard lineEnd > cursor else { break }
            highlightLine(ns.substring(with: lineRange), at: lineRange.location, in: storage)
            cursor = lineEnd
        }
        storage.endEditing()
    }

    /// 单行着色：先判首词是否合法 IP（即使有行内 `#` 注释也只校验注释前代码）。
    private static func highlightLine(_ raw: String, at base: Int, in storage: NSTextStorage) {
        let ns = raw as NSString
        var contentLen = ns.length
        while contentLen > 0 {
            let ch = ns.character(at: contentLen - 1)
            if ch == 10 || ch == 13 { contentLen -= 1 } else { break }
        }
        guard contentLen > 0 else { return }
        let line = ns.substring(to: contentLen) as NSString
        let hashRange = line.range(of: "#")
        let commentStart = hashRange.location == NSNotFound ? contentLen : hashRange.location
        if commentStart < contentLen {
            storage.addAttribute(
                .foregroundColor, value: NSColor.systemGreen,
                range: NSRange(location: base + commentStart, length: contentLen - commentStart)
            )
        }
        var tokenStart = 0
        while tokenStart < commentStart {
            let ch = line.character(at: tokenStart)
            if ch == 32 || ch == 9 { tokenStart += 1 } else { break }
        }
        guard tokenStart < commentStart else { return }
        var tokenEnd = tokenStart
        while tokenEnd < commentStart {
            let ch = line.character(at: tokenEnd)
            if ch == 32 || ch == 9 { break }
            tokenEnd += 1
        }
        let token = line.substring(with: NSRange(location: tokenStart, length: tokenEnd - tokenStart))
        if isIPAddress(token) {
            storage.addAttribute(
                .foregroundColor, value: NSColor.systemBlue,
                range: NSRange(location: base + tokenStart, length: tokenEnd - tokenStart)
            )
        } else {
            storage.addAttribute(
                .foregroundColor, value: NSColor.systemRed,
                range: NSRange(location: base + tokenStart, length: commentStart - tokenStart)
            )
        }
    }

    /// 复用 `inet_pton` 精确识别 IPv4 / IPv6（拒绝 `999.1.1.1` 等伪 IP）。
    static func isIPAddress(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        let isV4 = token.withCString { inet_pton(AF_INET, $0, &v4) } == 1
        let isV6 = token.withCString { inet_pton(AF_INET6, $0, &v6) } == 1
        return isV4 || isV6
    }

    /// 协调器：双向绑定文本、合并着色调度、保留选区并处理 `⌘/` 替换。
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: HostsCodeEditor
        weak var textView: HostsTextView?
        private var lastHighlightedText: String?
        private var highlightScheduled = false
        private var applyingExternal = false

        init(parent: HostsCodeEditor) { self.parent = parent }

        /// 外部文本更新：仅在内容不同（或首次挂载）时写入，并尽量保留光标位置。
        func applyExternal(text: String, force: Bool) {
            guard let textView else { return }
            if !force, textView.string == text { return }
            applyingExternal = true
            let old = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            let start = min(old.location, length)
            textView.setSelectedRange(NSRange(location: start, length: min(old.length, length - start)))
            highlightNow()
            lastHighlightedText = text
            applyingExternal = false
        }

        func textDidChange(_ notification: Notification) {
            guard !applyingExternal, let textView else { return }
            let latest = textView.string
            if parent.text != latest { parent.text = latest }
            scheduleHighlight()
        }

        private func scheduleHighlight() {
            guard !highlightScheduled else { return }
            highlightScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.highlightScheduled = false
                self.highlightIfNeeded()
            }
        }

        private func highlightIfNeeded() {
            guard let textView else { return }
            let current = textView.string
            if current == lastHighlightedText { return }
            // 输入法组合中暂不重写着色，避免打断候选词；下一轮再处理。
            if textView.hasMarkedText() { scheduleHighlight(); return }
            highlightNow()
            lastHighlightedText = current
        }

        private func highlightNow() {
            guard let textView, let storage = textView.textStorage else { return }
            let selected = textView.selectedRanges
            HostsCodeEditor.applyHighlighting(to: storage, text: textView.string)
            textView.typingAttributes = HostsCodeEditor.baseAttributes
            if textView.selectedRanges != selected { textView.selectedRanges = selected }
        }

        /// 选区级 `⌘/`：整段替换以保留撤销栈与重新着色，随后恢复映射后的选区。
        func toggleCommentInSelection() {
            guard let textView, textView.isEditable else { return }
            let current = textView.string
            let result = HostsCodeEditor.toggleComment(in: current, selectedRange: textView.selectedRange())
            guard result.text != current else { return }
            let full = NSRange(location: 0, length: (current as NSString).length)
            if textView.shouldChangeText(in: full, replacementString: result.text) {
                textView.textStorage?.replaceCharacters(in: full, with: result.text)
                textView.didChangeText()
                textView.setSelectedRange(result.selectedRange)
            }
        }
    }
}

/// 自定义 NSTextView：拦截 `⌘/`、`⌘S`、`⌘F`，不污染全局菜单键位。
final class HostsTextView: NSTextView {
    var onToggleComment: (@MainActor () -> Void)?
    var onSave: (@MainActor () -> Void)?
    var onFind: (@MainActor () -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == [.command] {
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if event.keyCode == 44 || key == "/" {
                if isEditable, let onToggleComment { onToggleComment(); return true }
            } else if event.keyCode == 1 || key == "s" {
                if let onSave { onSave(); return true }
            } else if event.keyCode == 3 || key == "f" {
                if let onFind { onFind(); return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 触发系统查找栏（配合 usesFindBar + 增量搜索）。
    func showFindBar() {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        performFindPanelAction(item)
    }
}
