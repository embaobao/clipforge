import Foundation

/// 预览态底部 `<1ms` 剪贴板快捷操作胶囊（点击秒拷 / 收藏，不消耗 Token）。
enum ClipQuickAction: String, CaseIterable, Identifiable, Sendable {
    case compact
    case stripBlankLines
    case formatJSON
    case redact
    case extractURL
    case favorite

    var id: String { rawValue }

    /// 胶囊文案。
    var title: String {
        switch self {
        case .compact: return "压缩单行"
        case .stripBlankLines: return "去空行"
        case .formatJSON: return "格式化 JSON"
        case .redact: return "脱敏"
        case .extractURL: return "提取链接"
        case .favorite: return "收藏"
        }
    }

    /// 悬浮说明。
    var help: String {
        switch self {
        case .compact: return "压缩为单行并复制"
        case .stripBlankLines: return "移除空行并复制"
        case .formatJSON: return "美化 JSON 并复制"
        case .redact: return "拦截 sk- / Bearer / AKIA / ghp_ 并复制"
        case .extractURL: return "提取第一条链接并复制"
        case .favorite: return "收藏 / 取消收藏 ⌘⇧F"
        }
    }
}

/// 预览态快捷操作实现：确定性变换后秒写剪贴板，并标记自身写回避免重复采集。
extension AppModel {
    /// 执行预览态快捷操作；失败时给出克制提示，不静默覆盖剪贴板。
    func performQuickAction(_ action: ClipQuickAction, clip: ClipItem) {
        switch action {
        case .favorite:
            toggleFavorite(clipID: clip.id)
        case .compact:
            copyAndToast(core.compactSingleLine(clip.content), message: "已复制单行")
        case .stripBlankLines:
            let stripped = clip.content
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
            copyAndToast(stripped, message: "已复制去空行文本")
        case .formatJSON:
            guard let formatted = Self.prettyJSON(clip.content) else {
                showToast("当前内容不是有效 JSON")
                return
            }
            copyAndToast(formatted, message: "已复制格式化 JSON")
        case .redact:
            copyAndToast(core.redactSecrets(clip.content), message: "已复制脱敏文本")
        case .extractURL:
            guard let link = Self.firstURL(in: clip.content) else {
                showToast("未找到链接")
                return
            }
            copyAndToast(link, message: "已复制链接")
        }
    }

    /// 统一复制并 Toast；写回剪贴板时标记自身写回。
    private func copyAndToast(_ text: String, message: String) {
        _ = copyToPasteboardMarked(text)
        showToast(message)
    }

    /// 美化 JSON：仅对象 / 数组视为有效，保持键排序与斜杠可读。
    static func prettyJSON(_ source: String) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] || object is [Any],
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else { return nil }
        return String(data: pretty, encoding: .utf8)
    }

    /// 提取文本中第一条 http(s) 链接。
    static func firstURL(in text: String) -> String? {
        let pattern = #"https?://[^\s<>"'）)\]]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }
}
