import Foundation

// MARK: - 动作与结果

/// 离线格式化动作：JSON 美化 / 压缩 / 校验，HTML·XML 缩进，URL 编码 / 解码，Unicode 反转义。
enum FormatAction: String, CaseIterable, Identifiable, Sendable {
    case jsonPretty
    case jsonMinify
    case jsonValidate
    case xmlPretty
    case urlEncode
    case urlDecode
    case unicodeUnescape

    var id: String { rawValue }

    /// 界面展示名称（Companion 操作按钮文案）。
    var title: String {
        switch self {
        case .jsonPretty: return "JSON 美化"
        case .jsonMinify: return "JSON 压缩"
        case .jsonValidate: return "JSON 校验"
        case .xmlPretty: return "HTML/XML 缩进"
        case .urlEncode: return "URL 编码"
        case .urlDecode: return "URL 解码"
        case .unicodeUnescape: return "Unicode 反转义"
        }
    }
}

/// 单次格式化结果：`output` 为可直接复制 / 回贴的文本；JSON 语法错误时 `isValid == false`，
/// `output` 原样返回输入并附 1-based `errorLine` / `errorColumn` 与中文摘要。
struct FormatResult: Equatable, Sendable {
    var output: String
    var isValid: Bool
    var summary: String
    var errorLine: Int? = nil
    var errorColumn: Int? = nil
}

// MARK: - 格式化引擎

/// 纯离线格式化引擎（零第三方库、零 WebKit、零网络）：所有入口均为无副作用纯函数。
enum ContentFormatter {
    /// 执行动作；JSON 类动作在语法错误时 `isValid == false` 且 `output` 原样返回输入。
    static func run(_ action: FormatAction, on text: String) -> FormatResult {
        switch action {
        case .jsonPretty: return json(text, writing: [.prettyPrinted])
        case .jsonMinify: return json(text, writing: [])
        case .jsonValidate: return json(text, writing: nil)
        case .xmlPretty: return indentMarkup(text)
        case .urlEncode: return urlEncode(text)
        case .urlDecode: return urlDecode(text)
        case .unicodeUnescape: return unicodeUnescape(text)
        }
    }

    /// 按内容推荐动作：形如 JSON（以 `{`/`[` 开头、以 `}`/`]` 结尾，且不是 `{{` 模板占位符）给美化 / 压缩 / 校验；
    /// 含 `<` 与 `>` 给缩进；含 `%XX` 给 URL 解码；含 `\u` 给反转义；URL 编码始终可用。
    static func suggestedActions(for text: String) -> [FormatAction] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikeJSON = (trimmed.hasPrefix("{") && !trimmed.hasPrefix("{{")) || trimmed.hasPrefix("[")
        var actions: [FormatAction] = []
        if looksLikeJSON, trimmed.hasSuffix("}") || trimmed.hasSuffix("]") {
            actions += [.jsonPretty, .jsonMinify, .jsonValidate]
        }
        if text.contains("<"), text.contains(">") { actions.append(.xmlPretty) }
        if text.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil { actions.append(.urlDecode) }
        if text.contains("\\u") { actions.append(.unicodeUnescape) }
        actions.append(.urlEncode)
        return actions
    }

    // MARK: JSON

    /// ponytail: 依赖 JSONSerialization 往返，数字会被规整（1.0→1、1e3→1000、超长小数按 Double 截断）；需无损保真时再换自写 JSON 解析器。
    /// `writing == nil` 表示仅校验（`output` 原样返回）。
    private static func json(_ text: String, writing options: JSONSerialization.WritingOptions?) -> FormatResult {
        do {
            let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
            guard let options else { return FormatResult(output: text, isValid: true, summary: describe(object)) }
            // 顶层标量（片段）写出必须带 fragmentsAllowed，否则 Foundation 抛 ObjC 异常
            let writing = options.union([.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
            let output = String(decoding: try JSONSerialization.data(withJSONObject: object, options: writing), as: UTF8.self)
            let summary = options.contains(.prettyPrinted) ? "JSON 美化完成 · \(lineCount(output)) 行" : "JSON 压缩完成 · \(output.count) 字符"
            return FormatResult(output: output, isValid: true, summary: summary)
        } catch {
            let nsError = error as NSError
            let description = nsError.userInfo[NSDebugDescriptionErrorKey] as? String ?? ""
            // NSJSONSerializationErrorIndex 为 0-based UTF-8 字节偏移；对象内「意外结束」类错误可能回报 0，统一指向文本末尾
            let reported = nsError.userInfo["NSJSONSerializationErrorIndex"] as? Int
            let byteOffset = reported.flatMap { description.localizedCaseInsensitiveContains("end of file") ? nil : $0 } ?? text.utf8.count
            let (line, column) = position(in: text, utf8Offset: byteOffset)
            return FormatResult(output: text, isValid: false, summary: "JSON 语法错误 · 第 \(line) 行第 \(column) 列 · \(chineseReason(description))",
                                errorLine: line, errorColumn: column)
        }
    }

    /// 合法 JSON 的结构摘要。
    private static func describe(_ object: Any) -> String {
        switch object {
        case let dictionary as [String: Any]: return "JSON 合法 · 对象（\(dictionary.count) 个键）"
        case let array as [Any]: return "JSON 合法 · 数组（\(array.count) 项）"
        default: return "JSON 合法 · 标量"
        }
    }

    /// 把 0-based UTF-8 字节偏移换算为 1-based「行:列」；列按字符簇计数，偏移落在多字节字符内部时回退到该字符起点。
    private static func position(in text: String, utf8Offset offset: Int) -> (line: Int, column: Int) {
        let bytes = Array(text.utf8)
        var end = min(max(offset, 0), bytes.count)
        while end > 0 && end < bytes.count && bytes[end] & 0xC0 == 0x80 { end -= 1 }
        let prefix = String(decoding: bytes[..<end], as: UTF8.self)
        let lastLine = prefix.lastIndex(of: "\n").map { prefix.distance(from: $0, to: prefix.endIndex) - 1 } ?? prefix.count
        return (lineCount(prefix), lastLine + 1)
    }

    /// 文本行数（空文本计 1 行）。
    private static func lineCount(_ text: String) -> Int {
        text.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) }
    }

    /// 把 Foundation 的英文错误描述归并为中文摘要。
    private static func chineseReason(_ description: String) -> String {
        let lowercased = description.lowercased()
        if lowercased.contains("end of file") || lowercased.contains("empty") || lowercased.contains("any content") { return "内容不完整或为空" }
        if lowercased.contains("garbage") { return "顶层值之后存在多余内容" }
        if lowercased.contains("number") { return "数字格式非法（如前导 0）" }
        if lowercased.contains("key") { return "对象键必须为字符串且键后需冒号" }
        if lowercased.contains("string") || lowercased.contains("escape") { return "字符串未闭合或含非法转义 / 控制字符" }
        return "存在无效值"
    }

    // MARK: URL 编解码

    /// RFC 3986 未保留字符：字母 / 数字 / `-._~`；其余（含空格）全部百分号编码。
    private static let urlUnreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func urlEncode(_ text: String) -> FormatResult {
        guard let encoded = text.addingPercentEncoding(withAllowedCharacters: urlUnreserved) else {
            return FormatResult(output: text, isValid: false, summary: "URL 编码失败：文本无法转换为 UTF-8")
        }
        return FormatResult(output: encoded, isValid: true, summary: encoded == text ? "无需编码：内容未变" : "URL 编码完成 · \(encoded.count) 字符")
    }

    private static func urlDecode(_ text: String) -> FormatResult {
        guard let decoded = text.removingPercentEncoding else {
            return FormatResult(output: text, isValid: false, summary: "URL 解码失败：存在非法的 % 转义序列或非 UTF-8 字节")
        }
        return FormatResult(output: decoded, isValid: true, summary: decoded == text ? "未发现 % 转义：内容未变" : "URL 解码完成 · \(decoded.count) 字符")
    }

    // MARK: Unicode 反转义

    /// 反转义 `\uXXXX`：正确合并 UTF-16 代理对（`\uD83D\uDE00` → 😀）；孤立代理项或位数不足的序列原样保留并计入非法数。
    private static func unicodeUnescape(_ text: String) -> FormatResult {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView(), index = 0, replaced = 0, invalid = 0
        while index < scalars.count {
            guard scalars[index] == "\\", index + 1 < scalars.count, scalars[index + 1] == "u",
                  let first = hex4(scalars, at: index + 2) else {
                output.append(scalars[index])
                index += 1
                continue
            }
            var end = first.end
            let scalar: Unicode.Scalar?
            if (0xD800...0xDBFF).contains(first.value) {
                // 高代理项必须紧跟 `\uDC00-\uDFFF` 低代理项才能组成合法标量
                if end + 1 < scalars.count, scalars[end] == "\\", scalars[end + 1] == "u",
                   let low = hex4(scalars, at: end + 2), (0xDC00...0xDFFF).contains(low.value) {
                    end = low.end
                    scalar = Unicode.Scalar(0x10000 + ((first.value - 0xD800) << 10) + (low.value - 0xDC00))
                } else {
                    scalar = nil
                }
            } else {
                scalar = Unicode.Scalar(first.value)   // 孤立低代理项在此返回 nil
            }
            if let scalar { output.append(scalar); replaced += 1 } else { output.append(contentsOf: scalars[index..<end]); invalid += 1 }
            index = end
        }
        let summary = invalid == 0 ? "Unicode 反转义完成 · \(replaced) 处" : "反转义 \(replaced) 处 · \(invalid) 处非法序列已原样保留"
        return FormatResult(output: String(output), isValid: invalid == 0, summary: summary)
    }

    /// 从 `at` 起读取恰好 4 位十六进制，返回数值与结束下标。
    private static func hex4(_ scalars: [Unicode.Scalar], at start: Int) -> (value: UInt32, end: Int)? {
        var value: UInt32 = 0
        for offset in 0..<4 {
            guard start + offset < scalars.count, let digit = Character(scalars[start + offset]).hexDigitValue else { return nil }
            value = value << 4 | UInt32(digit)
        }
        return (value, start + 4)
    }

    // MARK: HTML / XML 缩进

    /// HTML 空元素（无闭合标签、不参与层级）；`script` / `style` / `textarea` 为原始文本元素，内容整体保留、不切分其中的 `<` `>`。
    private static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    private static let rawTextElements: Set<String> = ["script", "style", "textarea"]

    /// HTML/XML 轻量缩进：扫描切分标签与文本，按开闭层级缩进 2 空格；只切分不校验、不解析实体、不依赖 WebKit。
    private static func indentMarkup(_ text: String) -> FormatResult {
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        var lines: [String] = [], depth = 0, maxDepth = 0, tagCount = 0, index = 0, textStart = 0
        func flushText(_ end: Int) {
            let content = String(chars[textStart..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty { lines.append(indent(depth) + content) }
        }
        while index < chars.count {
            // 非标签字符或未闭合的 `<` 当作普通文本跳过
            guard chars[index] == "<", let end = tagEnd(chars, from: index) else { index += 1; continue }
            flushText(index)
            let raw = String(chars[index...end])
            index = end + 1
            textStart = index
            tagCount += 1
            let tag = normalizeTag(raw)
            if raw.hasPrefix("</") { depth = max(depth - 1, 0) }   // 闭合标签：先退层再输出
            lines.append(indent(depth) + tag)
            guard !raw.hasPrefix("<!"), !raw.hasPrefix("<?"), !raw.hasPrefix("</") else { continue }
            let name = tagName(raw)
            if raw.hasSuffix("/>") || voidElements.contains(name) { continue }   // 自闭合 / 空元素：不进层
            if rawTextElements.contains(name), let close = rawTextEnd(chars, name: name, from: index) {
                let body = String(chars[index..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(contentsOf: body.split(separator: "\n", omittingEmptySubsequences: false).map { indent(depth + 1) + $0 })
                index = close
                textStart = close
                continue
            }
            depth += 1
            maxDepth = max(maxDepth, depth)
        }
        flushText(chars.count)
        let summary = tagCount == 0 ? "未发现标签，内容未变" : "HTML/XML 缩进完成 · \(lines.count) 行 · 最深 \(maxDepth) 层"
        return FormatResult(output: lines.joined(separator: "\n"), isValid: true, summary: summary)
    }

    /// 每层 2 个空格的缩进串。
    private static func indent(_ depth: Int) -> String { String(repeating: "  ", count: depth) }

    /// 从 `start`（指向 `<`）查找标签结束 `>` 的下标：引号内的 `>` 不算结束；注释、CDATA、处理指令按各自终止符。
    private static func tagEnd(_ chars: [Character], from start: Int) -> Int? {
        let head = String(chars[start..<min(start + 9, chars.count)])
        let terminator: [Character] = head.hasPrefix("<!--") ? Array("-->") : head.hasPrefix("<![CDATA[") ? Array("]]>") : head.hasPrefix("<?") ? Array("?>") : [">"]
        var quote: Character?, index = start + 1
        while index < chars.count {
            let char = chars[index]
            if char == quote { quote = nil }
            else if quote == nil, char == "\"" || char == "'" { quote = char }
            else if quote == nil, char == terminator.last, index + 1 >= start + terminator.count,
                    Array(chars[index + 1 - terminator.count...index]) == terminator {
                return index
            }
            index += 1
        }
        return nil
    }

    /// 在 `from` 之后查找原始文本元素的闭合标签 `</name`（忽略大小写），返回其起始下标。
    private static func rawTextEnd(_ chars: [Character], name: String, from start: Int) -> Int? {
        let rest = String(chars[start...])
        guard let found = rest.range(of: "</\(name)", options: .caseInsensitive) else { return nil }
        return start + rest.distance(from: rest.startIndex, to: found.lowerBound)
    }

    /// 折叠标签内多余空白（含换行）为单空格；引号内的属性值保持原样。
    private static func normalizeTag(_ tag: String) -> String {
        var output = "", quote: Character?, pendingSpace = false
        for char in tag {
            if char.isWhitespace, quote == nil { pendingSpace = true; continue }
            if pendingSpace { output.append(" "); pendingSpace = false }
            output.append(char)
            if quote == char { quote = nil } else if quote == nil, char == "\"" || char == "'" { quote = char }
        }
        return output
    }

    /// 取标签名（小写）：`<div class>` → div，`</Div>` → div。
    private static func tagName(_ tag: String) -> String {
        tag.drop(while: { $0 == "<" || $0 == "/" })
            .prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" })
            .lowercased()
    }
}

// MARK: - 模板变量

/// 模板变量占位符：`{{name}}` 或 `{{name:default}}`；变量名可含中文 / 字母 / 数字 / `_` `-` `.`，首尾空白忽略。
struct TemplateVarSpec: Identifiable, Equatable, Sendable {
    let name: String
    let defaultValue: String
    var id: String { name }
}

/// 模板变量引擎（纯函数）：提取 / 渲染 / 未决检查；`{{}}`、`{{ }}` 与含换行或大括号的写法不视为占位符。
enum TemplateVariables {
    /// 占位符：`{{` + 不含大括号 / 换行的内容 + `}}`。
    private static let placeholderPattern = try! NSRegularExpression(pattern: #"\{\{([^{}\r\n]+)\}\}"#)
    /// 变量名允许的字符：字母（含中文）、数字、`_` `-` `.`。
    private static let nameCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))

    /// 按首次出现顺序提取占位符，按变量名去重并保留首次出现的默认值。
    static func extract(from text: String) -> [TemplateVarSpec] {
        var seen: Set<String> = []
        return matches(in: text).compactMap { spec($0, in: text) }.filter { seen.insert($0.name).inserted }
    }

    /// 渲染：值非空用值 → 否则用默认值 → 两者皆空原样保留占位符，绝不误删。
    static func render(_ text: String, values: [String: String]) -> String {
        var output = "", cursor = text.startIndex
        for match in matches(in: text) {
            guard let whole = Range(match.range, in: text), let spec = spec(match, in: text) else { continue }
            output += text[cursor..<whole.lowerBound]
            output += values[spec.name].flatMap { $0.isEmpty ? nil : $0 } ?? (spec.defaultValue.isEmpty ? nil : spec.defaultValue) ?? String(text[whole])
            cursor = whole.upperBound
        }
        return output + text[cursor...]
    }

    /// 当前文本中仍未替换的占位符变量名（去重保序），供输出前守卫检查。
    static func unresolved(in text: String) -> [String] { extract(from: text).map(\.name) }

    private static func matches(in text: String) -> [NSTextCheckingResult] {
        placeholderPattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// 解析单个匹配：首个 `:` 之前为变量名、之后为默认值（均去首尾空白）；变量名为空或含非法字符时返回 nil。
    private static func spec(_ match: NSTextCheckingResult, in text: String) -> TemplateVarSpec? {
        guard let inner = Range(match.range(at: 1), in: text) else { return nil }
        let parts = text[inner].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = parts.first, !name.isEmpty, name.unicodeScalars.allSatisfy({ nameCharacters.contains($0) }) else { return nil }
        return TemplateVarSpec(name: name, defaultValue: parts.count > 1 ? parts[1] : "")
    }
}
