import Foundation
import AppKit

/// 搜索词解析结果：自由关键词 + `#标签` / `#收藏` / `#代码` / `#链接` / `#图片` / `#JSON` / `#MD` 快速筛选。
struct ClipSearchQuery: Equatable, Sendable {
    var text: String = ""
    var tag: String?
    var favoriteOnly: Bool = false
    var kind: String?

    /// 解析输入：`#收藏` / `#fav` 走收藏语义，内置类型标签走 kind，其余 `#xxx` 作为标签筛选。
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
            case "图片", "image", "img": query.kind = "image"
            case "json": query.kind = "json"
            case "md", "markdown": query.kind = "md"
            default: query.tag = name
            }
        }
        query.text = words.joined(separator: " ")
        return query
    }

    /// 判断条目是否命中当前搜索条件（快筛优先，短字段先于正文）。
    func matches(_ clip: ClipItem) -> Bool {
        if favoriteOnly && !clip.isFavorite { return false }
        if let kind {
            let badge = clip.kindBadge
            switch kind {
            case "code": if badge != "CODE" && badge != "JSON" { return false }
            case "link": if badge != "LINK" && clip.url == nil && !clip.content.hasPrefix("http") { return false }
            case "text": if badge != "TEXT" { return false }
            case "image": if badge != "IMG" { return false }
            case "json": if badge != "JSON" { return false }
            case "md": if badge != "MD" { return false }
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

/// 剪贴板库接入、分页、70ms 防抖全局搜索与实时系统剪贴板监听。
extension AppModel {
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

    /// 启动时后台初始化 Rust 剪贴板库（老库只读迁移）并加载第一页 20 条；无 DB 环境保持内存种子。
    func installClipsSync() {
        guard !Self.isRunningUnitTests else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        let legacyPath = RustCoreClient.defaultLegacyClipsPath
        let pageSize = self.pageSize
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let initResult = try? RustCoreClient.shared.clipsInit(dbPath: dbPath, legacyPath: legacyPath)
            let list = try? RustCoreClient.shared.clipsList(dbPath: dbPath, limit: pageSize, offset: 0)
            DispatchQueue.main.async {
                guard let self else { return }
                if let initResult, initResult.ok {
                    self.nativeClips = (list?.clips ?? []).map { $0.toClipItem() }
                    self.totalClips = list?.total ?? self.nativeClips.count
                    self.currentPage = 0
                    self.nativeClipsMode = true
                    if !self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.scheduleNativeClipsSearch()
                    }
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
            watcher.settingsProvider = { [weak self] in self?.currentWatcherSettings() ?? .defaults() }
            clipboardWatcher = watcher
        }
        clipboardWatcher?.start()
    }

    /// 停止剪贴板监听（退出时调用）。
    func stopClipboardWatcher() {
        clipboardWatcher?.stop()
    }

    /// 实时捕获写入 Rust SQLite 并按当前分页 / 筛选刷新；无 DB 环境回退内存列表。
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
                isSensitive: capture.isSensitive,
                imageFile: capture.imageFile,
                html: capture.html,
                rtf: capture.rtf,
                filePaths: capture.filePaths
            )
            DispatchQueue.main.async {
                guard let self else { return }
                if let native = upserted?.clip {
                    var item = native.toClipItem()
                    // 重复哈希也会刷新 lastSeenAt：统一显示「刚刚」，避免旧 createdAt 让时间显示陈旧。
                    item.time = "刚刚"
                    self.nativeClipsMode = true
                    if self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       self.groupFilter == "all", self.currentPage == 0 {
                        self.nativeClips.removeAll { $0.id == item.id }
                        self.nativeClips.insert(item, at: 0)
                        if self.nativeClips.count > self.pageSize {
                            self.nativeClips = Array(self.nativeClips.prefix(self.pageSize))
                        }
                        if upserted?.inserted == true {
                            self.totalClips += 1
                        } else if self.totalClips == 0 {
                            self.totalClips = 1
                        }
                        if self.selectedClipIDs.isEmpty {
                            self.ensureSelectionVisible()
                        } else {
                            self.pruneSelectionToVisible()
                        }
                        self.bump()
                    } else {
                        self.reloadNativeClips()
                    }
                } else if !self.nativeClipsMode, let store = self.core as? InMemoryCoreStore {
                    let badge = ClipStyle.badge(kind: capture.kind, url: capture.url)
                    let existing = store.clips.first(where: { $0.content == content })
                    let item = ClipItem(
                        id: existing?.id ?? "live-\(UUID().uuidString.prefix(8))",
                        kind: badge,
                        groupID: existing?.groupID,
                        app: capture.appName.isEmpty ? "剪贴板" : capture.appName,
                        time: "刚刚",
                        isFavorite: existing?.isFavorite ?? false,
                        title: existing?.title ?? ClipAttachments.displayTitle(
                            stored: "", content: content, filePaths: capture.filePaths, imageFile: capture.imageFile
                        ),
                        content: content,
                        sense: nil,
                        fields: ClipStyle.extractFields(content: content, url: capture.url),
                        diffAfter: "",
                        tags: existing?.tags ?? [],
                        isSensitive: capture.isSensitive,
                        url: capture.url,
                        imageFile: capture.imageFile,
                        filePaths: capture.filePaths,
                        html: capture.html,
                        rtf: capture.rtf
                    )
                    store.insertClip(item)
                    self.bump()
                }
            }
        }
    }

    // MARK: - 70ms 防抖搜索 + 单调递增代际

    /// query 变化后 70ms 防抖；每次输入递增 `searchGeneration`，过期回调直接丢弃。
    func scheduleNativeClipsSearch() {
        beginNativeReload(debounce: true)
    }

    /// 翻页 / 切分组 / 收藏变化后立即刷新 Rust 列表（不防抖）。
    func reloadNativeClips() {
        beginNativeReload(debounce: false)
    }

    private func beginNativeReload(debounce: Bool) {
        searchWorkItem?.cancel()
        searchWorkItem = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        guard nativeClipsMode else { return }
        if debounce {
            let item = DispatchWorkItem { [weak self] in self?.fetchNativeClips(generation: generation) }
            searchWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: item)
        } else {
            fetchNativeClips(generation: generation)
        }
    }

    /// 当前搜索代际是否仍有效（过期回调不得覆盖新输入）。
    func isCurrentSearchGeneration(_ generation: UInt64) -> Bool {
        generation == searchGeneration
    }

    private func fetchNativeClips(generation: UInt64) {
        guard searchGeneration == generation else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        let parsed = ClipSearchQuery.parse(query)
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let activeGroup = groupFilter
        let isFavoriteGroup = activeGroup == "fav"
        let customGroup = groups.contains(where: { $0.id == activeGroup }) ? activeGroup : nil
        let strictFavorite = parsed.favoriteOnly || (!hasQuery && isFavoriteGroup)
        let priorityFavorite = hasQuery && isFavoriteGroup
        let strictGroup = hasQuery ? nil : customGroup
        let priorityGroup = hasQuery ? customGroup : nil
        let tag = parsed.tagOnly ?? Self.semanticTag(for: parsed.kind)
        let queryText = parsed.text.isEmpty ? nil : parsed.text
        let limit = pageSize
        let offset = currentPage * pageSize
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? RustCoreClient.shared.clipsList(
                dbPath: dbPath,
                query: queryText,
                tag: tag,
                favoriteOnly: strictFavorite ? true : nil,
                groupId: strictGroup,
                priorityFavorite: priorityFavorite ? true : nil,
                priorityGroupId: priorityGroup,
                limit: limit,
                offset: offset
            )
            DispatchQueue.main.async {
                guard let self, self.searchGeneration == generation, let result else { return }
                let total = result.total ?? result.clips.count
                let pages = max(1, (total + self.pageSize - 1) / self.pageSize)
                if self.currentPage >= pages {
                    self.currentPage = pages - 1
                    self.reloadNativeClips()
                    return
                }
                self.totalClips = total
                self.nativeClips = result.clips.map { $0.toClipItem() }
                self.ensureSelectionVisible()
                self.bump()
            }
        }
    }

    // MARK: - 内存回退分页 / 全局搜索（真实模式走 Rust SQLite）

    /// 内存模式下的完整筛选结果；有关键词时全局匹配并优先当前分组 / 收藏。
    func memorySearchResult() -> [ClipItem] {
        let parsed = ClipSearchQuery.parse(query)
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let source = core.clips
        if !hasQuery {
            return source.filter { matchesFilter($0) && parsed.matches($0) }
        }
        let matched = source.filter { parsed.matches($0) }
        let text = parsed.text.lowercased()
        return Array(matched.enumerated()).sorted { lhs, rhs in
            let lp = memoryPriorityHit(lhs.element) ? 0 : 1
            let rp = memoryPriorityHit(rhs.element) ? 0 : 1
            if lp != rp { return lp < rp }
            let lr = memoryMatchRank(lhs.element, text: text)
            let rr = memoryMatchRank(rhs.element, text: text)
            if lr != rr { return lr < rr }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func memoryPriorityHit(_ clip: ClipItem) -> Bool {
        if groupFilter == "fav" { return clip.isFavorite }
        if groups.contains(where: { $0.id == groupFilter }) { return clip.groupID == groupFilter }
        return false
    }

    private func memoryMatchRank(_ clip: ClipItem, text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let title = clip.title.lowercased()
        if title.hasPrefix(text) { return 1 }
        if title.contains(text) { return 2 }
        if clip.app.lowercased().contains(text)
            || clip.tags.contains(where: { $0.lowercased().contains(text) }) { return 3 }
        if clip.content.lowercased().contains(text) { return 4 }
        return 5
    }

    /// 内存模式下刷新总数并夹紧当前页；真实模式由 Rust 返回 total。
    func refreshTotalForMemoryMode() {
        guard !nativeClipsMode else { return }
        totalClips = memorySearchResult().count
        let pages = totalPages
        if currentPage >= pages { currentPage = pages - 1 }
    }

    /// 是否处于全局搜索（有输入关键词，不改变当前分组）。
    var isGlobalSearch: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 当前分组是否具备搜索优先级（收藏或用户自定义分组）。
    var hasPriorityFilter: Bool {
        groupFilter == "fav" || groups.contains(where: { $0.id == groupFilter })
    }

    /// 单条结果是否命中当前分组 / 收藏优先级。
    func isClipInPriorityGroup(_ clip: ClipItem) -> Bool {
        if nativeClipsMode { return clip.isInPriorityGroup }
        return memoryPriorityHit(clip)
    }

    /// 把 Swift 解析出的内置类型映射为 Rust 语义标签。
    private static func semanticTag(for kind: String?) -> String? {
        switch kind {
        case "code": return "代码"
        case "link": return "链接"
        case "text": return "文本"
        case "image": return "图片"
        case "json": return "JSON"
        case "md": return "MD"
        default: return nil
        }
    }
}
