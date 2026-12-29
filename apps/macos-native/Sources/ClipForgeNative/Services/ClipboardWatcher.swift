import AppKit
import Foundation
import UniformTypeIdentifiers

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

/// 系统剪贴板轻轮询监听：每 0.30s（容忍 ±0.10s 合并唤醒）比较 `changeCount`，支持隐私拦截、指纹防自采、
/// 按应用规则不采集、唤醒重同步与图片 / 文件 / 富文本采集。
final class ClipboardWatcher {
    /// 默认轮询间隔：0.30s 仅比较 `changeCount`。主面板唤起前 `PanelManager.showMain()` 已同步调用 `pollNow()`，
    /// 唤起时剪贴板新鲜度仍为 0ms；后台 0.30s 的采集延迟对用户不可感知，却把空闲定时唤醒从 8.3 次/秒降到 3.3 次/秒。
    static let defaultPollInterval: TimeInterval = 0.30

    var onChange: ((ClipboardCapture) -> Void)?
    /// 设置提供者：默认读取 UserDefaults，AppModel 注入 appConfig 合并后的快照。
    var settingsProvider: () -> ClipboardWatcherSettings = { .defaults() }
    /// 前台应用提供者：默认读取 `NSWorkspace.frontmostApplication`，单测可注入。
    var frontmostAppProvider: () -> (bundleID: String?, appName: String?) = {
        let app = NSWorkspace.shared.frontmostApplication
        return (app?.bundleIdentifier, app?.localizedName)
    }
    /// 应用规则提供者：默认读 `AppRulesStore.shared`；只在 `changeCount` 变化真正采集时读一次，不做高频轮询。单测可注入。
    var appRulesProvider: () -> [AppRule] = { AppRulesStore.shared.load() }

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
        // 允许系统把本定时器与其它唤醒合并到同一时间窗（最多少触发 1/3 间隔），空闲 CPU 与耗电显著下降；
        // 轮询本身只比较 `changeCount`，晚 0.10s 发现变更对用户不可感知（唤起路径另有同步 `pollNow()` 兜底）。
        timer.tolerance = interval / 3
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

    /// 读取当前剪贴板（文件 URL → 位图图片 → 富文本 / 文本）并应用隐私与容量策略。
    private func captureCurrent(settings: ClipboardWatcherSettings) -> ClipboardCapture? {
        let types = pasteboard.types ?? []
        if settings.ignoreConcealed && ClipboardPrivacy.isConcealed(types) { return nil }
        let app = frontmostAppProvider()
        if ClipboardPrivacy.isExcluded(bundleID: app.bundleID, appName: app.appName, settings: settings) {
            return nil
        }
        // 按应用规则「不采集」：与内置密码管理器黑名单取并集，命中即跳过不入库。
        if AppRuleMatcher.shouldIgnoreCapture(bundleID: app.bundleID, rules: appRulesProvider()) { return nil }
        let appName = app.appName ?? ""
        // 文件 URL 必须最先判定：Finder 复制会同时带 fileURL 与短文件名文本，否则会被误存成普通文本。
        let fileURLs = settings.captureFiles ? Self.fileURLs(from: pasteboard) : []
        if !fileURLs.isEmpty {
            let paths = fileURLs.map(\.path)
            // 预览 / 照片「拷贝图片」会在单张图片文件 URL 之外附带位图：按图片采集，保证回贴是真图片。
            if settings.captureImages, paths.count == 1, ClipAttachments.isImagePath(paths[0]),
               let saved = Self.imageData(from: pasteboard).flatMap(ClipMediaStore.saveImage(data:)) {
                return Self.imageCapture(saved, appName: appName)
            }
            return ClipboardCapture(
                content: paths.joined(separator: "\n"), kind: "file", url: nil, appName: appName,
                isSensitive: false, filePaths: paths
            )
        }
        // 位图图片：截图 / Chrome / 微信 / 预览复制（public.png → public.tiff → NSImage 兼容读取）。
        if settings.captureImages,
           let saved = Self.imageData(from: pasteboard).flatMap(ClipMediaStore.saveImage(data:)) {
            return Self.imageCapture(saved, appName: appName)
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

    /// 读取剪贴板文件 URL（仅 file URL，文件夹同样适用），多文件按源应用给定顺序返回。
    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            let files = urls.filter { $0.isFileURL && !$0.path.isEmpty }
            if !files.isEmpty { return files }
        }
        if let raw = pasteboard.string(forType: .fileURL),
           let url = URL(string: raw), url.isFileURL, !url.path.isEmpty {
            return [url]
        }
        return []
    }

    /// 读取位图数据：优先原生 PNG，其次 TIFF，最后对其它图片类型（JPEG / GIF / HEIC…）经 `NSImage` 统一转 TIFF。
    static func imageData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty { return png }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty { return tiff }
        let isImage = (pasteboard.types ?? []).contains { UTType($0.rawValue)?.conforms(to: .image) == true }
        return isImage ? NSImage(pasteboard: pasteboard)?.tiffRepresentation : nil
    }

    /// 组装图片采集结果：正文含内容哈希前缀，保证非空且逐图唯一。
    private static func imageCapture(_ saved: ClipMediaStore.Saved, appName: String) -> ClipboardCapture {
        ClipboardCapture(
            content: saved.content, kind: "image", url: nil,
            appName: appName, isSensitive: false, imageFile: saved.file
        )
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
