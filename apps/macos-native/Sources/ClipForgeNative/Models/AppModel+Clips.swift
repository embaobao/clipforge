import Foundation
import AppKit

/// 搜索词解析结果：自由关键词 + `#标签` / `#收藏` / `#代码` / `#链接` / `#文本` 快速筛选。
struct ClipSearchQuery: Equatable, Sendable {
    var text: String = ""
    var tag: String?
    var favoriteOnly: Bool = false
    var kind: String?

    /// 解析输入：`#收藏` / `#fav`、`#代码`、`#链接`、`#文本` 走快捷语义，其余 `#xxx` 作为标签筛选。
    static func parse(_ raw: String) -> ClipSearchQuery {
        var words: [String] = []
        var query = ClipSearchQuery()
        for token in raw.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
            guard token.hasPrefix("#"), token.count > 1 else {
                words.append(token)
                continue
            }
            let name = String(token.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            switch name.lowercased() {
            case "收藏", "fav", "favorite", "star": query.favoriteOnly = true
            case "代码", "code": query.kind = "code"
            case "链接", "link", "url": query.kind = "link"
            case "文本", "text": query.kind = "text"
            default: query.tag = name
            }
        }
        query.text = words.joined(separator: " ")
        return query
    }

    /// 判断条目是否命中当前搜索条件（快筛优先，短字段先于正文，避免拼接大临时字符串）。
    func matches(_ clip: ClipItem) -> Bool {
        if favoriteOnly && !clip.isFavorite { return false }
        if let kind {
            let badge = clip.kindBadge
            switch kind {
            case "code": if badge != "CODE" && badge != "JSON" { return false }
            case "link": if badge != "LINK" && clip.url == nil && !clip.content.hasPrefix("http") { return false }
            case "text": if badge != "TEXT" { return false }
            default: break
            }
        }
        if let tag, !tag.isEmpty {
            let hitTag = clip.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
            if !hitTag && !clip.content.localizedCaseInsensitiveContains("#\(tag)") { return false }
        }
        let keywords = text.lowercased().split(separator: " ").map(String.init)
        guard !keywords.isEmpty else { return true }
        for keyword in keywords {
            if clip.title.localizedCaseInsensitiveContains(keyword)
                || clip.app.localizedCaseInsensitiveContains(keyword)
                || clip.kind.localizedCaseInsensitiveContains(keyword)
                || clip.tags.contains(where: { $0.localizedCaseInsensitiveContains(keyword) })
                || clip.content.localizedCaseInsensitiveContains(keyword) {
                continue
            }
            return false
        }
        return true
    }

    /// 仅保留标签时的只读名称（供 DB 查询参数复用）。
    var tagOnly: String? { tag }
}

/// 剪贴板库接入与实时系统剪贴板监听：真实模式走 Rust SQLite，无 DB / 单测回退内存种子。
extension AppModel {
    /// 主面板常驻条目上限：只加载最新 60 条，全库搜索交给 Rust FTS5。
    static let nativeClipLimit = 60

    /// 单测环境：跳过真实库迁移与剪贴板监听，保证种子数据确定性。
    static var isRunningUnitTests: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
            || Bundle.allBundles.contains { $0.bundlePath.hasSuffix(".xctest") }
            || ProcessInfo.processInfo.processName.lowercased().contains("xctest")
    }

    // MARK: - 启动接入与实时监听

    /// 启动时后台初始化 Rust 剪贴板库（老库只读迁移）并加载最新 60 条；无 DB 环境保持内存种子。
    func installClipsSync() {
        guard !Self.isRunningUnitTests else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        let legacyPath = RustCoreClient.defaultLegacyClipsPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let initResult = try? RustCoreClient.shared.clipsInit(dbPath: dbPath, legacyPath: legacyPath)
            let list = try? RustCoreClient.shared.clipsList(dbPath: dbPath, limit: Self.nativeClipLimit, offset: 0)
            DispatchQueue.main.async {
                guard let self else { return }
                if let initResult, initResult.ok {
                    self.nativeClips = (list?.clips ?? []).map { $0.toClipItem() }
                    self.nativeClipsMode = true
                    if !self.query.isEmpty { self.scheduleNativeClipsSearch() }
                }
                self.bindClipboardWatcher()
                self.ensureSelectionVisible()
                self.bump()
            }
        }
    }

    /// 绑定并启动系统剪贴板监听（幂等）。
    func bindClipboardWatcher() {
        if clipboardWatcher == nil {
            let watcher = ClipboardWatcher()
            watcher.onChange = { [weak self] capture in self?.handleClipboardCapture(capture) }
            clipboardWatcher = watcher
        }
        clipboardWatcher?.start()
    }

    /// 停止剪贴板监听（退出时调用）。
    func stopClipboardWatcher() {
        clipboardWatcher?.stop()
    }

    /// 实时捕获写入 Rust SQLite 并插入列表顶部；无 DB 环境回退内存列表。
    func handleClipboardCapture(_ capture: ClipboardCapture) {
        let content = capture.content
        guard !content.isEmpty else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let upserted = try? RustCoreClient.shared.clipsUpsert(
                dbPath: dbPath,
                content: content,
                appName: capture.appName.isEmpty ? nil : capture.appName,
                kind: capture.kind,
                url: capture.url,
                tags: nil,
                isSensitive: capture.isSensitive
            )
            DispatchQueue.main.async {
                guard let self else { return }
                if let native = upserted?.clip {
                    let item = native.toClipItem()
                    self.nativeClipsMode = true
                    self.nativeClips.removeAll { $0.id == item.id }
                    self.nativeClips.insert(item, at: 0)
                    if self.nativeClips.count > Self.nativeClipLimit {
                        self.nativeClips = Array(self.nativeClips.prefix(Self.nativeClipLimit))
                    }
                    self.ensureSelectionVisible()
                    self.bump()
                } else if !self.nativeClipsMode, let store = self.core as? InMemoryCoreStore {
                    let badge = ClipStyle.badge(kind: capture.kind, url: capture.url)
                    let item = ClipItem(
                        id: "live-\(UUID().uuidString.prefix(8))",
                        kind: badge,
                        groupID: nil,
                        app: capture.appName.isEmpty ? "剪贴板" : capture.appName,
                        time: "刚刚",
                        isFavorite: false,
                        title: ClipStyle.firstLine(content),
                        content: content,
                        sense: nil,
                        fields: ClipStyle.extractFields(content: content, url: capture.url),
                        diffAfter: "",
                        tags: [],
                        isSensitive: capture.isSensitive,
                        url: capture.url
                    )
                    store.insertClip(item)
                    self.bump()
                }
            }
        }
    }

    // MARK: - 40ms 防抖搜索

    /// query 变化后轻量防抖 40ms 同步 Rust 列表；内存模式直接靠 filteredClips 即时过滤。
    func scheduleNativeClipsSearch() {
        guard nativeClipsMode else { return }
        searchWorkItem?.cancel()
        let parsed = ClipSearchQuery.parse(query)
        let item = DispatchWorkItem { [weak self] in self?.refreshNativeClipsFromDB(parsed) }
        searchWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: item)
    }

    private func refreshNativeClipsFromDB(_ parsed: ClipSearchQuery) {
        let dbPath = RustCoreClient.defaultClipsDBPath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? RustCoreClient.shared.clipsList(
                dbPath: dbPath,
                query: parsed.text.isEmpty ? nil : parsed.text,
                tag: parsed.tagOnly,
                favoriteOnly: parsed.favoriteOnly ? true : nil,
                limit: Self.nativeClipLimit,
                offset: 0
            )
            DispatchQueue.main.async {
                guard let self, let result, ClipSearchQuery.parse(self.query) == parsed else { return }
                self.nativeClips = result.clips.map { $0.toClipItem() }
                self.ensureSelectionVisible()
                self.bump()
            }
        }
    }
}
