import Foundation

/// 在线免登录翻译响应解析（纯函数，便于单测）：Edge JSON 数组 + Google GTX 嵌套数组。
enum TranslateResponseParser {
    /// 解析 Edge `translatetext` 响应：JSON 字符串数组（兼容对象键），并做 HTML 实体反转义。
    static func parseEdge(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let raw = extractEdgeText(object) else { return nil }
        let clean = htmlUnescape(raw)
        return clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : clean
    }

    /// 解析 Google GTX 嵌套数组：`[[[translated, original, ...], ...], ...]`。
    static func parseGoogleGTX(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else { return nil }
        var parts: [String] = []
        for segment in segments {
            if let row = segment as? [Any], let text = row.first as? String {
                parts.append(text)
            } else if let text = segment as? String {
                parts.append(text)
            }
        }
        let joined = parts.joined()
        return joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : joined
    }

    /// Edge 响应提取：数组拼接；对象兼容 translatedText / text / translation。
    private static func extractEdgeText(_ object: Any) -> String? {
        if let text = object as? String { return text }
        if let array = object as? [Any] {
            let parts = array.compactMap(extractEdgeText)
            return parts.isEmpty ? nil : parts.joined()
        }
        if let dict = object as? [String: Any] {
            for key in ["translatedText", "translated_text", "text", "translation"] {
                if let value = dict[key], let text = extractEdgeText(value) { return text }
            }
        }
        return nil
    }

    /// Edge 目标语言映射：`zh-CN` → `zh-Hans`，`zh-TW` → `zh-Hant`，其余原样。
    static func edgeLanguageCode(_ lang: String) -> String {
        switch lang.lowercased() {
        case "zh-cn", "zh-hans", "zh": return "zh-Hans"
        case "zh-tw", "zh-hant", "zh-hk": return "zh-Hant"
        default: return lang
        }
    }

    /// 反转义常见 HTML 实体（先文本符号后 `&amp;`，并支持十进制 / 十六进制数字实体）。
    static func htmlUnescape(_ input: String) -> String {
        var text = input
        let named: [(String, String)] = [
            ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")
        ]
        for (entity, replacement) in named {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        text = decodeNumericEntities(text)
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func decodeNumericEntities(_ input: String) -> String {
        let pattern = #"&#(x?[0-9A-Fa-f]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        var result = input
        for match in matches.reversed() {
            let body = ns.substring(with: match.range(at: 1))
            let value: UInt32? = body.hasPrefix("x") || body.hasPrefix("X")
                ? UInt32(body.dropFirst(), radix: 16)
                : UInt32(body, radix: 10)
            guard let value, let scalar = Unicode.Scalar(value),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: String(Character(scalar)))
        }
        return result
    }
}
