import AppKit
import Foundation

/// 实时捕获到的剪贴板快照：已做类型归类、隐私预检与媒体落盘。
struct ClipboardCapture: Equatable, Sendable {
    let content: String
    let kind: String
    let url: String?
    let appName: String
    let isSensitive: Bool
    var imageFile: String? = nil
    var filePaths: [String] = []
    var html: String? = nil
    var rtf: String? = nil
}

/// 系统剪贴板轻轮询监听：每 0.12s 比较 `changeCount`，支持隐私拦截、指纹防自采、
/// 唤醒重同步与图片 / 文件 / 富文本采集。
final class ClipboardWatcher {
    /// 默认轮询间隔（0.12s，仅轻量比较 `changeCount`，几乎零 CPU 开销）。
    static let defaultPollInterval: TimeInterval = 0.12

    var onChange: ((ClipboardCapture) -> Void)?
    /// 设置提供者：默认读取 UserDefaults，AppModel 注入 appConfig 合并后的快照。
    var settingsProvider: () -> ClipboardWatcherSettings = { .defaults() }
    /// 前台应用提供者：默认读取 `NSWorkspace.frontmostApplication`，单测可注入。
    var frontmostAppProvider: () -> (bundleID: String?, appName: String?) = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.bundleIdentifier, app?.localizedName)
    }

    private let pasteboard: NSPasteboard
    private let interval: TimeInterval
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var lastChangeCount: Int
    /// 自身写回指纹与 2.0s 有效窗口（替代脆弱的单次布尔）。
    private var suppressedFingerprint: (fingerprint: String, expiresAt: TimeInterval)?
    /// 兼容「写前调用 markSelfWrite」的待跳过窗口。
    private var pendingSelfWriteUntil: TimeInterval?
    private static let suppressWindow: TimeInterval = 2.0

    init(pasteboard: NSPasteboard = .general, interval: TimeInterval = ClipboardWatcher.defaultPollInterval) {
        self.pasteboard = pasteboard
        self.interval = interval
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit { stop() }

    /// 启动主线程 RunLoop 定时轮询与系统唤醒监听（重复调用安全）。
    func start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.resyncAfterWake()
            }
        }
    }

    /// 停止轮询并移除唤醒监听。
    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    /// 自身写回剪贴板后调用：写后记录当前内容指纹（2s 窗口）；写前调用记录待跳过窗口。
    func markSelfWrite() {
        let current = pasteboard.changeCount
        let now = ProcessInfo.processInfo.systemUptime
        if current != lastChangeCount {
            lastChangeCount = current
            suppressedFingerprint = (ClipboardFingerprint.compute(from: pasteboard), now + Self.suppressWindow)
            pendingSelfWriteUntil = nil
        } else {
            pendingSelfWriteUntil = now + Self.suppressWindow
            suppressedFingerprint = (ClipboardFingerprint.compute(from: pasteboard), now + Self.suppressWindow)
        }
    }

    /// 唤醒后重同步 changeCount，避免睡眠期间积压的变化被误采集。
    func resyncAfterWake() {
        lastChangeCount = pasteboard.changeCount
        pendingSelfWriteUntil = nil
        suppressedFingerprint = nil
    }

    /// 轮询一次：变更即按隐私策略读取，自身写回指纹命中则跳过。
    func poll() {
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let pending = pendingSelfWriteUntil, pending > now {
            pendingSelfWriteUntil = nil
            lastChangeCount = current
            return
        }
        let fingerprint = ClipboardFingerprint.compute(from: pasteboard)
        lastChangeCount = current
        if let suppressed = suppressedFingerprint,
           suppressed.expiresAt > now, suppressed.fingerprint == fingerprint {
            suppressedFingerprint = nil
            return
        }
        let settings = settingsProvider()
        guard !settings.isPaused else { return }
        guard let capture = captureCurrent(settings: settings) else { return }
        onChange?(capture)
    }

    /// 立即同步检查一次系统剪贴板，用于主面板唤起前消除定时轮询窗口。
    func pollNow() {
        poll()
    }

    /// 读取当前剪贴板（图片 → 文件 → 富文本 / 文本）并应用隐私与容量策略。
    private func captureCurrent(settings: ClipboardWatcherSettings) -> ClipboardCapture? {
        let types = pasteboard.types ?? []
        if settings.ignoreConcealed && ClipboardPrivacy.isConcealed(types) { return nil }
        let app = frontmostAppProvider()
        if ClipboardPrivacy.isExcluded(bundleID: app.bundleID, appName: app.appName, settings: settings) {
            return nil
        }
        let appName = app.appName ?? ""
        if settings.captureImages,
           let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
           let saved = ClipMediaStore.saveImage(data: data) {
            return ClipboardCapture(
                content: "图片 \(saved.width)×\(saved.height)", kind: "image", url: nil,
                appName: appName, isSensitive: false, imageFile: saved.file
            )
        }
        if settings.captureFiles, let paths = filePathsFromPasteboard(), !paths.isEmpty {
            let content = paths.joined(separator: "\n")
            let singleURL = paths.count == 1 ? URL(fileURLWithPath: paths[0]).absoluteString : nil
            return ClipboardCapture(
                content: content, kind: "file", url: singleURL, appName: appName,
                isSensitive: false, filePaths: paths
            )
        }
        let urlString = pasteboard.string(forType: .URL)
        var raw = pasteboard.string(forType: .string)
        var html: String?
        var rtf: String?
        if settings.captureRichText {
            html = pasteboard.string(forType: .html)
            if let data = pasteboard.data(forType: .rtf) { rtf = String(data: data, encoding: .utf8) }
            if raw == nil, let htmlData = html?.data(using: .utf8),
               let attributed = try? NSAttributedString(
                   data: htmlData,
                   options: [.documentType: NSAttributedString.DocumentType.html],
                   documentAttributes: nil
               ) {
                raw = attributed.string
            }
        }
        guard var content = raw ?? urlString else { return nil }
        content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        if content.count > settings.maxTextChars {
            content = String(content.prefix(max(1, settings.maxTextChars)))
        }
        let sensitive = ClipboardPrivacy.isSensitive(content)
        if sensitive && !settings.captureSensitive { return nil }
        let url = ClipboardKind.detectURL(in: content, isURLType: urlString != nil)
        let kind = ClipboardKind.classify(content: content, isURL: url != nil)
        let cleanHTML = html?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRTF = rtf?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClipboardCapture(
            content: content, kind: kind, url: url, appName: appName, isSensitive: sensitive,
            imageFile: nil, filePaths: [],
            html: (cleanHTML?.isEmpty == false) ? cleanHTML : nil,
            rtf: (cleanRTF?.isEmpty == false) ? cleanRTF : nil
        )
    }

    private func filePathsFromPasteboard() -> [String]? {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            let paths = urls.filter(\.isFileURL).map(\.path).filter { !$0.isEmpty }
            if !paths.isEmpty { return paths }
        }
        if let raw = pasteboard.string(forType: .fileURL),
           let url = URL(string: raw), url.isFileURL, !url.path.isEmpty {
            return [url.path]
        }
        return nil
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
        ClipboardPrivacy.isSensitive(content)
    }
}
