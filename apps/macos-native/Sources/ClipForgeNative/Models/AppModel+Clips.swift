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

/// 剪贴板库接入、无限窗口分页（首页重拉 / 滚动追加 / 置顶合并）、70ms 防抖全局搜索与实时系统剪贴板监听。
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
                    self.nativeClipsMode = true
                    let page = (list?.clips ?? []).map { $0.toClipItem() }
                    self.clipFeed.applyFirstPage(page, total: list?.total ?? page.count, generation: self.clipFeed.beginReset())
                    self.publishClipFeed()
                    self.currentPage = 0
                    if !self.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.scheduleNativeClipsSearch(previous: "")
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

    /// 实时捕获写入 Rust SQLite：纯列表态置顶合并进已加载窗口，否则按当前搜索 / 分组重拉；无 DB 环境回退内存列表。
    /// 写入前先跑标签分组漏斗（纯函数、后台线程，不占主线程）：命中的自动标签 / 敏感标记随入库写入——Rust 对重复内容只刷新
    /// 时间与次数、不覆盖已有标签；建议分组只对全新条目（`inserted`）生效，绝不改动已有条目的手动分组。
    func handleClipboardCapture(_ capture: ClipboardCapture) {
        let content = capture.content
        guard !content.isEmpty else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // ponytail: 规则每次从 UserDefaults 读取并解码（几十条、微秒级）；若剖析显示开销再进程内缓存并在设置变更时失效。
            let funnel = TagGroupFunnelEngine.evaluate(
                FunnelEvalInput(
                    content: content, sourceApp: capture.appName, url: capture.url, kindHint: capture.kind,
                    filePaths: capture.filePaths, imageFile: capture.imageFile, isSensitive: capture.isSensitive
                ),
                rules: TagGroupFunnelStore.load()
            )
            let isSensitive = capture.isSensitive || funnel.markSensitive
            let upserted = try? RustCoreClient.shared.clipsUpsert(
                dbPath: dbPath,
                content: content,
                appName: capture.appName.isEmpty ? nil : capture.appName,
                kind: capture.kind,
                url: capture.url,
                tags: funnel.tags,
                isSensitive: isSensitive,
                imageFile: capture.imageFile,
                html: capture.html,
                rtf: capture.rtf,
                filePaths: capture.filePaths
            )
            // 标签进组：仅全新条目按首个命中规则的建议分组自动归组；去重命中的已有条目保留手动分组。
            let inserted = upserted?.inserted == true
            if inserted, let groupID = funnel.suggestedGroupID, let id = upserted?.clip?.id {
                _ = try? RustCoreClient.shared.clipsSetGroup(dbPath: dbPath, id: id, groupID: groupID)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let native = upserted?.clip {
                    var item = native.toClipItem()
                    if inserted, let groupID = funnel.suggestedGroupID { item.groupID = groupID }
                    // 重复哈希也会刷新 lastSeenAt：统一显示「刚刚」，避免旧 createdAt 让时间显示陈旧。
                    item.time = "刚刚"
                    self.nativeClipsMode = true
                    if self.isPureClipList {
                        // 纯列表：新条目置顶合并进已加载窗口（不再限首页），不清空历史、不重置滚动位置。
                        self.clipFeed.mergeTop(item, isNewInsert: upserted?.inserted == true)
                        self.publishClipFeed()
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
                        tags: existing?.tags ?? funnel.tags,
                        isSensitive: isSensitive,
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
    /// `previous` 为变化前的搜索词：空搜索 ↔ `/` 下钻指令之间切换时列表口径不变，整窗重拉即可（不清选中、不回顶）。
    func scheduleNativeClipsSearch(previous: String) {
        let keepsList = !Self.isSearchTerm(previous) && !Self.isSearchTerm(query)
        beginNativeReload(debounce: true, keepingWindow: keepsList)
    }

    /// 立即刷新 Rust 列表（不防抖）。`keepingWindow` 默认按已加载窗口大小整窗重拉，收藏 / 删除 / 归组后滚动位置纹丝不动；
    /// 传 false 只拉首页并回顶（切分组）。
    func reloadNativeClips(keepingWindow: Bool = true) {
        beginNativeReload(debounce: false, keepingWindow: keepingWindow)
    }

    /// 纯列表态：无搜索词且在「全部」分组，此时新采集直接置顶合并进已加载窗口。
    private var isPureClipList: Bool { !isGlobalSearch && groupFilter == "all" }

    /// 把 feed 窗口回写到列表与总数（真实模式下 `nativeClips` 恒等于 `clipFeed.items`）。
    private func publishClipFeed() {
        nativeClips = clipFeed.items
        totalClips = clipFeed.total
    }

    private func beginNativeReload(debounce: Bool, keepingWindow: Bool) {
        searchWorkItem?.cancel()
        searchWorkItem = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        guard nativeClipsMode else { return }
        // 递增 feed 代际：旧代际追加回调直接丢弃；首批落地前保留旧列表且禁止加载更多，避免按旧 offset 错位追加。
        clipFeed.beginReset()
        if debounce {
            let item = DispatchWorkItem { [weak self] in self?.fetchNativeClips(generation: generation, keepingWindow: keepingWindow) }
            searchWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: item)
        } else {
            fetchNativeClips(generation: generation, keepingWindow: keepingWindow)
        }
    }

    /// 当前搜索代际是否仍有效（过期回调不得覆盖新输入）。
    func isCurrentSearchGeneration(_ generation: UInt64) -> Bool {
        generation == searchGeneration
    }

    /// 重拉窗口首页：`keepingWindow` 时 limit 取已加载窗口大小（行集合不变、滚动位置不动），否则只取一页；
    /// 过期回调严格丢弃，旧列表保留到新首批落地，不再白屏闪。
    private func fetchNativeClips(generation: UInt64, keepingWindow: Bool) {
        guard searchGeneration == generation else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        let filter = nativeListFilter()
        let limit = keepingWindow ? max(pageSize, clipFeed.items.count) : pageSize
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? RustCoreClient.shared.clipsList(
                dbPath: dbPath,
                query: filter.query,
                tag: filter.tag,
                favoriteOnly: filter.favoriteOnly,
                groupId: filter.groupId,
                priorityFavorite: filter.priorityFavorite,
                priorityGroupId: filter.priorityGroupId,
                limit: limit,
                offset: 0
            )
            DispatchQueue.main.async {
                guard let self, self.searchGeneration == generation, let result else { return }
                self.clipFeed.applyFirstPage(
                    result.clips.map { $0.toClipItem() },
                    total: result.total ?? result.clips.count,
                    generation: self.clipFeed.generation
                )
                self.publishClipFeed()
                if !keepingWindow {
                    // 搜索 / 切分组首页：选中回落首条并回顶（等新行布局完成再滚）。
                    self.selectedClipID = nil
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .cfScrollToTop, object: nil) }
                }
                self.ensureSelectionVisible()
                self.bump()
            }
        }
    }

    /// 滚动触底 / 键盘靠近末尾时追加下一批：单飞锁 + hasMore 由 ClipFeedState 保护（连发只放行一次）；
    /// 响应按 id 去重追加到底部，绝不替换已有行、不回顶，过期代际回调由 feed 丢弃；失败解锁允许重试。
    func loadMoreNativeClips() {
        guard let request = clipFeed.beginLoadMore() else { return }
        let dbPath = RustCoreClient.defaultClipsDBPath
        let filter = nativeListFilter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? RustCoreClient.shared.clipsList(
                dbPath: dbPath,
                query: filter.query,
                tag: filter.tag,
                favoriteOnly: filter.favoriteOnly,
                groupId: filter.groupId,
                priorityFavorite: filter.priorityFavorite,
                priorityGroupId: filter.priorityGroupId,
                limit: request.limit,
                offset: request.offset
            )
            DispatchQueue.main.async {
                guard let self else { return }
                guard let result else {
                    self.clipFeed.failLoadMore(generation: request.generation)
                    return
                }
                let added = self.clipFeed.appendPage(
                    result.clips.map { $0.toClipItem() },
                    total: result.total ?? (request.offset + result.clips.count),
                    generation: request.generation
                )
                if added > 0 {
                    self.publishClipFeed()
                    self.bump()
                }
            }
        }
    }

    /// 当前搜索 / 分组条件快照；首页重拉与滚动追加共用，保证两批查询口径一致。
    private func nativeListFilter() -> (
        query: String?, tag: String?, favoriteOnly: Bool?, groupId: String?,
        priorityFavorite: Bool?, priorityGroupId: String?
    ) {
        let parsed = ClipSearchQuery.parse(query)
        let hasQuery = isGlobalSearch
        let isFavoriteGroup = groupFilter == "fav"
        let customGroup = groups.contains(where: { $0.id == groupFilter }) ? groupFilter : nil
        let strictFavorite = parsed.favoriteOnly || (!hasQuery && isFavoriteGroup)
        return (
            query: hasQuery && !parsed.text.isEmpty ? parsed.text : nil,
            tag: parsed.tagOnly ?? Self.semanticTag(for: parsed.kind),
            favoriteOnly: strictFavorite ? true : nil,
            groupId: hasQuery ? nil : customGroup,
            priorityFavorite: hasQuery && isFavoriteGroup ? true : nil,
            priorityGroupId: hasQuery ? customGroup : nil
        )
    }

    // MARK: - 内存回退分页 / 全局搜索（真实模式走 Rust SQLite）

    /// 内存模式下的完整筛选结果；有关键词时全局匹配并优先当前分组 / 收藏。
    func memorySearchResult() -> [ClipItem] {
        // `/` 下钻指令不是搜索词：按空查询解析，列表口径与无搜索时完全一致。
        let hasQuery = isGlobalSearch
        let parsed = ClipSearchQuery.parse(hasQuery ? query : "")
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

    /// 是否处于全局搜索（有输入关键词，不改变当前分组）；`/` 前缀是快捷提示词下钻指令而非搜索词，列表口径保持不变。
    var isGlobalSearch: Bool { Self.isSearchTerm(query) }

    /// 是否为真正的搜索词：非空且不是 `/` 下钻指令。
    private static func isSearchTerm(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("/")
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
