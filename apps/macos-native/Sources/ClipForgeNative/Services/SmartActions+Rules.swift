import Foundation

/// `SmartActions` 的内部规则与脱敏工具：类型判定、正则替换与成对分组掩码。
extension SmartActions {
    /// 是否命中密钥 / Token / JWT / Bearer / 凭据字段特征。
    static func isSecretLike(_ text: String, upper: String) -> Bool {
        if upper == "ENV" || upper == "SECRET" { return true }
        let signals = ["sk-", "ghp_", "github_pat_", "xoxb-", "AKIA", "Bearer ", "eyJ", "password=", "api_key=", "secret=", "-----BEGIN"]
        if signals.contains(where: { text.contains($0) }) { return true }
        let range = NSRange(text.startIndex..., in: text)
        if tokenRegexes.contains(where: { $0.firstMatch(in: text, range: range) != nil }) { return true }
        return keyValueRegex?.firstMatch(in: text, range: range) != nil
    }

    /// 是否报错 / 堆栈 / Exception / HTTP 4xx / 5xx。
    static func isErrorLog(_ text: String) -> Bool {
        let lower = text.lowercased()
        let signals = [
            "exception", "traceback", "stack trace", "error:", "fatal", "panic:",
            "sigsegv", "sigtrap", "http 4", "http 5", "502 bad", "503 service",
            "500 internal", "404 not found", "报错", "崩溃", "\tat ", "\n    at "
        ]
        if signals.contains(where: { lower.contains($0) }) { return true }
        return httpErrorRegex?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 是否为合法 JSON 对象或数组。
    static func isJSON(_ text: String, upper: String) -> Bool {
        if upper == "JSON" { return true }
        guard (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")),
              let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [String: Any] || object is [Any]
    }

    /// 是否具备代码特征（语言关键字 / 符号 / 命令提示符）。
    static func isCode(_ text: String, upper: String) -> Bool {
        if upper == "CODE" { return true }
        let signals = ["func ", "pub fn ", "def ", "class ", "struct ", "import ", "const ", "function ", "=>", "#!/", "$ ", ";\n", "{\n", "}\n"]
        if signals.contains(where: { text.contains($0) }) { return true }
        return upper == "MD" && text.contains("```")
    }

    /// 是否为提示词 / 指令型文本。
    static func isPrompt(_ text: String, upper: String) -> Bool {
        if upper == "PROMPT" { return true }
        if text.contains("{{") && text.contains("}}") { return true }
        let lower = text.lowercased()
        let signals = ["you are ", "please ", "write a ", "translate ", "summarize "]
        if signals.contains(where: { lower.contains($0) }) { return true }
        let zh = ["帮我", "请帮我", "请将", "请把", "你是", "扮演", "写一个", "写一段", "总结", "翻译", "润色", "精简", "提炼"]
        return zh.contains(where: { text.contains($0) })
    }

    /// 逆序替换单分组正则命中项，避免偏移影响。
    static func replace(
        regex: NSRegularExpression,
        in text: String,
        group: Int,
        transform: (String) -> String
    ) -> String {
        var result = text
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard let range = Range(match.range(at: group), in: result) else { continue }
            result.replaceSubrange(range, with: transform(String(result[range])))
        }
        return result
    }

    /// 保留前缀分组、仅对值分组做前后脱敏（Bearer / key:value）。
    static func replaceTwoGroups(regex: NSRegularExpression, in text: String) -> String {
        var result = text
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard let full = Range(match.range, in: result),
                  let prefix = Range(match.range(at: 1), in: result),
                  let value = Range(match.range(at: 2), in: result) else { continue }
            let token = String(result[value])
            guard !token.contains("•") else { continue }
            result.replaceSubrange(full, with: String(result[prefix]) + maskToken(token))
        }
        return result
    }
}
