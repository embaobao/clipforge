import Foundation
import SwiftUI

/// HTML / 富文本的纯离线安全渲染（零 WebKit、零网络）：手工扫描标签 → `AttributedString`。
/// 绝不使用 `NSAttributedString(.html)`（底层会拉起 WebKit 并可能加载远程资源）；`<script>` / `<style>` / `<head>` /
/// 注释 / 内联框架整体丢弃，只保留标题 / 加粗 / 斜体 / 代码 / 列表 / 换行 / 段落 / 链接与实体解码后的可读正文。
enum HTMLPreviewRenderer {
    /// 标签分类：已知可渲染（白名单外按剥离处理）/ 整体丢弃内容 / 块级（补换行）/ 段落类（补空行）/ 空元素 / 命名实体（未知实体原样保留）。
    private static let knownTags: Set<String> = ["a", "abbr", "b", "blockquote", "body", "br", "cite", "code", "dd", "div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "i", "img", "kbd", "li", "mark", "ol", "p", "pre", "q", "s", "samp", "section", "small", "span", "strong", "sub", "sup", "table", "tbody", "td", "th", "thead", "tr", "u", "ul"]
    private static let dropTags: Set<String> = ["script", "style", "head", "title", "noscript", "iframe", "svg", "object", "embed", "template"]
    private static let blockTags: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "table", "tr", "hr", "blockquote", "pre", "section", "article", "header", "footer", "body", "html", "figure", "figcaption", "dl", "dt", "dd"]
    private static let paragraphTags: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "blockquote", "table", "ul", "ol", "figure", "div"]
    private static let voidTags: Set<String> = ["br", "hr", "img", "meta", "link", "input", "wbr", "area", "base", "col", "embed", "param", "source", "track"]
    private static let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "copy": "©", "reg": "®", "hellip": "…", "mdash": "—", "ndash": "–", "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”"]
    private static let whitespaceRegex = try? NSRegularExpression(pattern: #"\s+"#)
    private static let hrefRegex = try? NSRegularExpression(pattern: #"href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, options: [.caseInsensitive])
    private static let entityRegex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)
    private struct Style { var bold = false, italic = false, code = false, pre = false, heading = 0; var link: URL? }

    /// 是否像 HTML：以 `<!doctype` / `<html` / `<!--` 或已知标签起始（标签名后须紧跟 `>` / 空白 / `/`）；
    /// 泛型 `Array<String>`、比较式 `a < b && c > d`、Markdown 自动链接 `<https://…>` 均不误判。
    static func looksLikeHTML(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<") else { return false }
        let head = trimmed.prefix(2048).lowercased()
        if head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.hasPrefix("<!--") { return true }
        guard let name = tagName(head.dropFirst()), knownTags.contains(name), head.contains(">") else { return false }
        let after = head.index(head.startIndex, offsetBy: name.count + 1)
        return after < head.endIndex && "> \t\n\r/".contains(head[after])
    }
    /// 纯离线安全渲染：剥离 `<script>` / `<style>` / 注释与未知标签，解码实体，按标题 / 加粗 / 斜体 / 代码 / 列表 / 段落 / 链接输出。
    static func renderSafe(html: String, isDark: Bool) -> AttributedString {
        var out = AttributedString(), pending = "", style = Style(), stack: [Style] = [], lists: [Bool] = []
        var orderedIndex = 0, trailingNewlines = 2, atBlockStart = true, rest = Substring(html)
        /// 写入标签间文字：非 pre 压缩空白，块首 / 块尾去空白。
        func flush(trimTrailing: Bool = false) {
            guard !pending.isEmpty else { return }
            var text = pending; pending = ""
            if !style.pre {
                text = whitespaceRegex?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ") ?? text
                if atBlockStart || trimTrailing { text = text.trimmingCharacters(in: .whitespaces) }
            }
            guard !text.isEmpty else { return }
            out += styled(decode(text), style, isDark: isDark)
            trailingNewlines = text.hasSuffix("\n\n") ? 2 : (text.hasSuffix("\n") ? 1 : 0)
            atBlockStart = trailingNewlines > 0
        }
        /// 块边界：补换行，段落类补空行。
        func breakBlock(_ name: String) {
            flush(trimTrailing: true)
            if !out.characters.isEmpty {
                if trailingNewlines == 0 { out += AttributedString("\n"); trailingNewlines = 1 }
                if Self.paragraphTags.contains(name), trailingNewlines < 2 { out += AttributedString("\n"); trailingNewlines = 2 }
            }
            atBlockStart = true
        }
        while let open = rest.firstIndex(of: "<") {
            pending += rest[rest.startIndex..<open]
            rest = rest[open...]
            if rest.hasPrefix("<!--") { flush(); rest = rest.range(of: "-->").map { rest[$0.upperBound...] } ?? Substring(); continue }
            if rest.hasPrefix("<!") || rest.hasPrefix("<?") { flush(); rest = splitTag(rest).remainder; continue }
            if rest.hasPrefix("</") {
                let name = tagName(rest.dropFirst(2)) ?? ""
                rest = splitTag(rest).remainder
                if knownTags.contains(name), !voidTags.contains(name) {
                    if blockTags.contains(name) { breakBlock(name) } else { flush() }
                    if !stack.isEmpty { style = stack.removeLast() }
                    if (name == "ol" || name == "ul"), !lists.isEmpty { lists.removeLast() }
                }
                continue
            }
            guard let name = tagName(rest.dropFirst()) else { flush(); pending += "<"; rest = rest.dropFirst(); continue }
            let (tag, after) = splitTag(rest); rest = after
            let isBlock = blockTags.contains(name) || dropTags.contains(name); flush(trimTrailing: isBlock)
            if dropTags.contains(name) {
                breakBlock(name)
                if let range = rest.range(of: "</\(name)", options: .caseInsensitive) { rest = splitTag(rest[range.upperBound...]).remainder } else { rest = Substring() }
                continue
            }
            if isBlock { breakBlock(name) }
            switch name {
            case "br": out += AttributedString("\n"); trailingNewlines = 1; atBlockStart = true
            case "li":
                out += AttributedString(lists.last == true ? "\(orderedIndex + 1). " : "• "); if lists.last == true { orderedIndex += 1 }
                trailingNewlines = 0; atBlockStart = false
            case "ol": lists.append(true); orderedIndex = 0
            case "ul": lists.append(false)
            case "td", "th": if trailingNewlines == 0 { out += AttributedString("\t") }
            default: break
            }
            stack.append(style)
            if ["b", "strong"].contains(name) { style.bold = true }; if ["i", "em"].contains(name) { style.italic = true }
            if ["code", "kbd", "samp", "pre"].contains(name) { style.code = true }; if name == "pre" { style.pre = true }
            if name == "a", let href = attribute(tag), let url = URL(string: decode(href)),
               ["http", "https", "mailto", "file"].contains(url.scheme?.lowercased() ?? "") { style.link = url }
            if name.first == "h", name.count == 2, let level = Int(name.dropFirst()) { style.heading = level }
            if tag.hasSuffix("/") || voidTags.contains(name) { style = stack.removeLast() }
        }
        pending += rest; flush()
        return out
    }

    /// 读取 `<` 之后的标签名（小写）；非字母起始返回 nil。
    private static func tagName(_ text: Substring) -> String? {
        guard let first = text.first, first.isLetter else { return nil }; var index = text.index(after: text.startIndex)
        while index < text.endIndex, text[index].isLetter || text[index].isNumber { index = text.index(after: index) }
        return text[..<index].lowercased()
    }
    /// 按 `>`（跳过引号内）切出标签本体与其后剩余文本。
    private static func splitTag(_ rest: Substring) -> (tag: Substring, remainder: Substring) {
        var quote: Character?, index = rest.startIndex
        while index < rest.endIndex {
            let char = rest[index]
            if char == quote { quote = nil }
            else if char == "\"" || char == "'" { quote = char }
            else if char == ">" { return (rest[..<index], rest[rest.index(after: index)...]) }
            index = rest.index(after: index)
        }
        return (rest, Substring())
    }
    /// 读取标签的 `href` 属性值（兼容双引号 / 单引号 / 无引号）。
    private static func attribute(_ tag: Substring) -> String? {
        let text = String(tag); guard let match = hrefRegex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        for group in 1...3 { if let range = Range(match.range(at: group), in: text) { return String(text[range]) } }
        return nil
    }
    /// 解码命名实体与数字实体，未知实体原样保留。
    private static func decode(_ text: String) -> String {
        guard text.contains("&"), let regex = entityRegex else { return text }
        let ns = text as NSString; var result = "", cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let body = ns.substring(with: match.range(at: 1))
            let decoded = body.hasPrefix("#x") ? UInt32(body.dropFirst(2), radix: 16).flatMap(scalarText)
                : body.hasPrefix("#") ? UInt32(body.dropFirst()).flatMap(scalarText) : entities[body]
            guard let decoded else { continue }
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + decoded
            cursor = match.range.location + match.range.length
        }
        return cursor == 0 ? text : result + ns.substring(from: cursor)
    }
    /// Unicode 码点 → 单字符文本（非法码点返回 nil）。
    private static func scalarText(_ value: UInt32) -> String? { Unicode.Scalar(value).map { String(Character($0)) } }
    /// 文本样式化：标题字号 / 等宽代码 / 加粗斜体 / 链接蓝色与可点属性；代码按深浅外观给极淡底色。
    private static func styled(_ text: String, _ style: Style, isDark: Bool) -> AttributedString {
        var piece = AttributedString(text)
        var font: Font = .system(size: 13)
        if style.heading > 0 { font = .system(size: CGFloat(21 - style.heading), weight: .semibold) }
        if style.code { font = .system(size: 12, design: .monospaced) }
        if style.bold { font = font.bold() }
        if style.italic { font = font.italic() }
        piece.font = font; piece.foregroundColor = style.link != nil ? CFColor.blueInk : CFColor.ink
        if style.bold || style.italic { piece.inlinePresentationIntent = (style.bold ? InlinePresentationIntent.stronglyEmphasized : []).union(style.italic ? [.emphasized] : []) }
        if style.code { piece.backgroundColor = isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05) }
        if let link = style.link { piece.link = link }
        return piece
    }
}
