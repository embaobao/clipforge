import Foundation

/// 剪贴板内容的细分类别：驱动顶部智能快捷动作组与脱敏预览策略。
enum SmartContentKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case secretToken
    case errorLog
    case code
    case json
    case link
    case image
    case file
    case prompt
    case text

    var id: String { rawValue }

    /// 设置页与智能条展示用中文类别名。
    var title: String {
        switch self {
        case .secretToken: return "密钥 / Token"
        case .errorLog: return "报错日志"
        case .code: return "代码"
        case .json: return "JSON"
        case .link: return "链接"
        case .image: return "图片"
        case .file: return "文件"
        case .prompt: return "提示词"
        case .text: return "普通文本"
        }
    }
}

/// 智能内容识别、前后脱敏预览与链接清洗（纯函数，零 I/O，便于单测）。
enum SmartActions {
    static let tokenRegexes: [NSRegularExpression] = [
        #"sk-[A-Za-z0-9_-]{4,}"#,
        #"ghp_[A-Za-z0-9]{4,}"#,
        #"github_pat_[A-Za-z0-9_]{4,}"#,
        #"xox[baprs]-[A-Za-z0-9-]{4,}"#,
        #"AKIA[0-9A-Z]{8,}"#,
        #"eyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    static let bearerRegex = try? NSRegularExpression(pattern: #"(?i)(Bearer\s+)([A-Za-z0-9._~+/=-]{4,})"#)
    static let keyValueRegex = try? NSRegularExpression(
        pattern: #"(?i)((?:api[_-]?key|access[_-]?token|token|secret|password|authorization)\s*[:=]\s*["']?)([^\s"',;]{4,})"#
    )
    static let httpErrorRegex = try? NSRegularExpression(pattern: #"(?i)(?:http[/ ]?|status(?:\s*code)?[:\s]+)[45]\d\d"#)
    static let urlOnlyRegex = try? NSRegularExpression(pattern: #"^https?://\S+$"#, options: [.caseInsensitive])

    /// 识别内容细分类别；`kind` / `url` / `hasImage` / `hasFile` / `hasLocalPath` 可传入剪贴板元数据提高准确度。
    static func detectKind(
        _ content: String,
        kind: String? = nil,
        url: String? = nil,
        hasImage: Bool = false,
        hasFile: Bool = false,
        hasLocalPath: Bool = false
    ) -> SmartContentKind {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = kind?.uppercased() ?? ""
        if hasImage || upper == "IMAGE" || upper == "IMG" || trimmed.hasPrefix("图片 ") { return .image }
        if hasFile || hasLocalPath { return .file }
        if isSecretLike(trimmed, upper: upper) { return .secretToken }
        if upper == "LINK" || (url?.lowercased().hasPrefix("http") == true)
            || urlOnlyRegex?.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil {
            return .link
        }
        if isErrorLog(trimmed) { return .errorLog }
        if isJSON(trimmed, upper: upper) { return .json }
        if isCode(trimmed, upper: upper) { return .code }
        if isPrompt(trimmed, upper: upper) { return .prompt }
        return .text
    }

    /// 前后脱敏预览：长串保留首 4 尾 4，短串保留首 2 尾 2；多行仅替换密钥片段，不泄露原文。
    static func maskEdges(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        var result = text
        for regex in tokenRegexes {
            result = replace(regex: regex, in: result, group: 0) { maskToken($0) }
        }
        if let bearerRegex { result = replaceTwoGroups(regex: bearerRegex, in: result) }
        if let keyValueRegex { result = replaceTwoGroups(regex: keyValueRegex, in: result) }
        if result != text { return result }
        if !trimmed.contains(where: { $0.isWhitespace }), trimmed.count >= 4 { return maskToken(trimmed) }
        let maskedLines = text.components(separatedBy: "\n").map { line -> String in
            let token = line.trimmingCharacters(in: .whitespaces)
            guard token.count >= 10, !token.contains(where: { $0.isWhitespace }),
                  token.rangeOfCharacter(from: .decimalDigits) != nil,
                  token.rangeOfCharacter(from: .letters) != nil else { return line }
            return line.replacingOccurrences(of: token, with: maskToken(token))
        }
        let joined = maskedLines.joined(separator: "\n")
        return joined == text ? text : joined
    }

    /// 去掉 URL 查询串中的 `utm_*` / `spm` / `fbclid` 等跟踪参数，保留路径、业务参数与锚点。
    static func stripTrackingParams(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let items = components.queryItems, !items.isEmpty else { return trimmed }
        let trackers: Set<String> = [
            "spm", "fbclid", "gclid", "yclid", "mc_eid", "igshid",
            "_hsenc", "_hsmi", "msclkid", "ref", "ref_src", "source"
        ]
        let kept = items.filter { item in
            let name = item.name.lowercased()
            return !name.hasPrefix("utm_") && !trackers.contains(name)
        }
        guard kept.count != items.count else { return trimmed }
        components.queryItems = kept.isEmpty ? nil : kept
        return components.string ?? trimmed
    }

    /// 生成 1–2 行紧凑输入预览；密钥类内容自动经过前后脱敏。
    static func inputPreview(for content: String, isSensitive: Bool = false) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let masked = (isSensitive || detectKind(trimmed) == .secretToken) ? maskEdges(trimmed) : trimmed
        let compact = masked.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return compact.count > 120 ? String(compact.prefix(118)) + "…" : compact
    }

    /// 提示词预览：脱敏后截断到 2000 字符，避免敏感原文进入界面或日志。
    static func promptPreview(_ prompt: String) -> String {
        let masked = maskEdges(prompt)
        return masked.count > 2000 ? String(masked.prefix(2000)) + "…" : masked
    }

    /// 压缩报错日志：优先保留报错、堆栈、HTTP 状态与根因关键行。
    static func compressKeyLines(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return text }
        let keys = ["error", "exception", "fatal", "panic", "caused by", "at ", "http", "status", "warn", "traceback", "sig", "报错", "失败"]
        let picked = lines.filter { line in
            let lower = line.lowercased()
            return keys.contains(where: { lower.contains($0) })
        }
        let selected = picked.isEmpty ? Array(lines.prefix(6)) : Array(picked.prefix(12))
        return selected.joined(separator: "\n")
    }

    /// 对单个密钥串做前后脱敏；长串 4+4，短串 2+2，已脱敏内容保持幂等。
    static func maskToken(_ token: String) -> String {
        if token.contains("•") { return token }
        let count = token.count
        if count >= 10 { return String(token.prefix(4)) + "••••" + String(token.suffix(4)) }
        if count >= 4 { return String(token.prefix(2)) + "••••" + String(token.suffix(2)) }
        return String(repeating: "•", count: max(2, count))
    }
}
