import AppKit
import Foundation

/// 实时捕获到的剪贴板快照：已做类型归类与敏感信息预检。
struct ClipboardCapture: Equatable, Sendable {
    let content: String
    let kind: String
    let url: String?
    let appName: String
    let isSensitive: Bool
}

/// 系统剪贴板轻轮询监听：每 0.25s 比较 `changeCount`，忽略自身写回，自动识别类型与敏感标记。
final class ClipboardWatcher {
    var onChange: ((ClipboardCapture) -> Void)?
    private let pasteboard: NSPasteboard
    private let interval: TimeInterval
    private var timer: Timer?
    private var lastChangeCount: Int
    private var suppressOneNextChange = false

    init(pasteboard: NSPasteboard = .general, interval: TimeInterval = 0.25) {
        self.pasteboard = pasteboard
        self.interval = interval
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit { stop() }

    /// 启动主线程 RunLoop 定时轮询（重复调用安全）。
    func start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 停止轮询。
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 自身写回剪贴板后调用：写后调用直接吃掉当前变更；写前调用则吞掉紧随其后的一次变化。
    func markSelfWrite() {
        let current = pasteboard.changeCount
        if current != lastChangeCount {
            lastChangeCount = current
        } else {
            suppressOneNextChange = true
        }
    }

    /// 轮询一次：变更即读取，自身写回则跳过。
    func poll() {
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        if suppressOneNextChange {
            suppressOneNextChange = false
            return
        }
        guard let capture = captureCurrent() else { return }
        onChange?(capture)
    }

    /// 读取当前剪贴板文本/URL 并归类；空白或超长内容返回 nil。
    private func captureCurrent() -> ClipboardCapture? {
        let urlString = pasteboard.string(forType: .URL)
        guard let raw = pasteboard.string(forType: .string) ?? urlString else { return nil }
        let content = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content.count <= 200_000 else { return nil }
        let url = ClipboardKind.detectURL(in: content, isURLType: urlString != nil)
        let kind = ClipboardKind.classify(content: content, isURL: url != nil)
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        return ClipboardCapture(content: content, kind: kind, url: url, appName: app,
                                isSensitive: ClipboardKind.isSensitive(content))
    }
}

/// 剪贴板内容分类与敏感预检（纯函数，便于单测）。
enum ClipboardKind {
    /// 识别链接：整段为 http(s) URL，或系统剪贴板标记为 URL 类型。
    static func detectURL(in content: String, isURLType: Bool) -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil { return trimmed }
        if isURLType, let url = URL(string: trimmed), url.scheme != nil { return trimmed }
        return nil
    }

    /// 归类为 link / json / md / code / text（写入核心的小写类型）。
    static func classify(content: String, isURL: Bool) -> String {
        if isURL { return "link" }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return "json"
        }
        if trimmed.hasPrefix("# ") || trimmed.hasPrefix("## ") || trimmed.contains("```") || trimmed.contains("- [ ] ") {
            return "md"
        }
        let codeSignals = ["func ", "pub fn ", "let ", "import ", "def ", "class ", "=>", ";\n", "{\n", "}\n"]
        if trimmed.contains("\n") && codeSignals.contains(where: { trimmed.contains($0) }) { return "code" }
        if trimmed.hasPrefix("$ ") || trimmed.hasPrefix("#!") { return "code" }
        return "text"
    }

    /// 常见凭据前缀预检：命中即标记 sensitive。
    static func isSensitive(_ content: String) -> Bool {
        let signals = ["sk-", "Bearer ", "AKIA", "ghp_", "-----BEGIN", "password=", "api_key=", "secret="]
        return signals.contains { content.contains($0) }
    }
}
