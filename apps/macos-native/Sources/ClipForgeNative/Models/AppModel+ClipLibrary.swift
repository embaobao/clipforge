import Foundation

/// ⌘G 快速选择项：标签优先，随后是分组。
struct ClipPickerOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let isTag: Bool
}

/// 剪贴板标签筛选、打标持久化与条目写操作（收藏 / 编辑 / 删除 / 回贴 / 预览）。
extension AppModel {
    // MARK: - 标签筛选与持久化

    /// 与内置筛选（收藏 / 代码 / 链接 / 文本）语义重复的标签名，筛选条不再重复展示。
    private static let builtinTagAliases: Set<String> = [
        "收藏", "fav", "favorite", "star",
        "代码", "code",
        "链接", "link", "url",
        "文本", "text"
    ]

    /// 筛选条常驻用户分组：全部 + 收藏 + 最多 4 个用户分组（总数 ≤ 6，快捷键循环轻松）。
    /// 历史默认分组「todo」已下线（用户要求单独维护）：仅从顶部 Tab 隐藏，不删除分组与任何剪贴板条目。
    var visibleGroups: [ClipGroup] {
        // 常见路径（无残留 todo 且 ≤ 4 个分组）直接复用原数组，零分配。
        let shown = groups.contains { $0.id == "todo" } ? groups.filter { $0.id != "todo" } : groups
        let limit = 4
        guard shown.count > limit else { return shown }
        let base = Array(shown.prefix(limit))
        if let active = shown.first(where: { $0.id == groupFilter }),
           !base.contains(where: { $0.id == active.id }) {
            return Array(base.prefix(limit - 1)) + [active]
        }
        return base
    }

    /// Tab 循环 / 筛选条展示的筛选 ID：全部、收藏 + 用户自定义分组；绝不自动塞入 #tag 胶囊。
    var filterIDs: [String] {
        ["all", "fav"] + visibleGroups.map(\.id)
    }

    /// 所有已知标签（自定义标签 + 当前列表出现的标签，大小写去重，过滤与内置筛选重复的名称）；单次遍历、无中间数组。
    var tagOptions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        // 去空白、滤掉与内置筛选重名、大小写去重后保序追加。
        func collect(_ raw: String) {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = clean.lowercased()
            guard !clean.isEmpty, !Self.builtinTagAliases.contains(key), seen.insert(key).inserted else { return }
            result.append(clean)
        }
        for tag in customTags { collect(tag) }
        for clip in clips {
            for tag in clip.tags { collect(tag) }
        }
        return result
    }

    /// ⌘G 浮层选项：用户分组在前（1–9 直达），标签在后。
    var pickerOptions: [ClipPickerOption] {
        groups.map { ClipPickerOption(id: $0.id, title: $0.name, isTag: false) }
            + tagOptions.map { ClipPickerOption(id: "tag:\($0)", title: $0, isTag: true) }
    }

    /// 当前筛选条（groupFilter）是否命中条目。
    func matchesFilter(_ clip: ClipItem) -> Bool {
        filterMatches(groupFilter, clip)
    }

    /// 纯筛选判断：内置语义 / `tag:xxx` / 旧分组 ID。
    func filterMatches(_ id: String, _ clip: ClipItem) -> Bool {
        switch id {
        case "all": return true
        case "fav": return clip.isFavorite
        case "code": return clip.kindBadge == "CODE" || clip.kindBadge == "JSON"
        case "link": return clip.kindBadge == "LINK" || clip.url != nil || clip.content.hasPrefix("http")
        case "text": return clip.kindBadge == "TEXT"
        default:
            if id.hasPrefix("tag:") {
                let tag = String(id.dropFirst(4)).lowercased()
                return clip.tags.contains { $0.lowercased() == tag }
            }
            return clip.groupID == id
        }
    }

    /// 筛选条计数：按 revision 缓存并单次遍历统计内置 / 标签 / 分组，视图重绘零扫描。
    func filterCount(_ id: String) -> Int {
        if cachedFilterCountsRevision != revision {
            let all = clips
            var counts: [String: Int] = [:]
            counts.reserveCapacity(8 + customTags.count + groups.count)
            for clip in all {
                counts["all", default: 0] += 1
                if clip.isFavorite { counts["fav", default: 0] += 1 }
                let badge = clip.kindBadge
                if badge == "CODE" || badge == "JSON" { counts["code", default: 0] += 1 }
                if badge == "LINK" || clip.url != nil || clip.content.hasPrefix("http") {
                    counts["link", default: 0] += 1
                }
                if badge == "TEXT" { counts["text", default: 0] += 1 }
                for tag in clip.tags { counts["tag:\(tag.lowercased())", default: 0] += 1 }
                if let gid = clip.groupID { counts[gid, default: 0] += 1 }
            }
            cachedFilterCounts = counts
            cachedFilterCountsRevision = revision
        }
        if id.hasPrefix("tag:") {
            return cachedFilterCounts[id.lowercased()] ?? 0
        }
        return cachedFilterCounts[id] ?? 0
    }

    /// 拖条到标签/分组：标签走打标，分组走 assignGroup。
    func assignClip(clipID: String, toFilter filterID: String) {
        if filterID.hasPrefix("tag:") {
            addTag(String(filterID.dropFirst(4)), to: clipID)
        } else if filterID != "all" {
            assignGroup(clipID: clipID, groupID: filterID)
        }
    }

    /// 双击标签重命名：同步写回所有命中条目的标签集合。
    func renameTagFilter(from old: String, to new: String) {
        let clean = new.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard !clean.isEmpty, old.caseInsensitiveCompare(clean) != .orderedSame else { return }
        for clip in clips where clip.tags.contains(where: { $0.caseInsensitiveCompare(old) == .orderedSame }) {
            setTags(clip.tags.map { $0.caseInsensitiveCompare(old) == .orderedSame ? clean : $0 }, clipID: clip.id)
        }
        customTags = customTags.map { $0.caseInsensitiveCompare(old) == .orderedSame ? clean : $0 }
        if groupFilter.hasPrefix("tag:") { groupFilter = "tag:\(clean)" }
        bump()
        showToast("标签已重命名为 #\(clean)")
    }

    /// 覆盖条目标签（去重去空白）并持久化。
    func setTags(_ raw: [String], clipID: String) {
        var seen = Set<String>()
        let tags = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "") }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if nativeClipsMode {
            if let index = nativeClips.firstIndex(where: { $0.id == clipID }) { nativeClips[index].tags = tags }
            let dbPath = RustCoreClient.defaultClipsDBPath
            DispatchQueue.global(qos: .utility).async {
                _ = try? RustCoreClient.shared.clipsSetTags(dbPath: dbPath, id: clipID, tags: tags)
            }
        } else if let store = core as? InMemoryCoreStore {
            store.setClipTags(clipID: clipID, tags: tags)
        }
        syncPinnedSnapshotIfNeeded(clipID: clipID, tags: tags)
        bump()
    }

    /// 给条目追加一个标签。
    func addTag(_ tag: String, to clipID: String) {
        guard let clip = clips.first(where: { $0.id == clipID }) else { return }
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard !clean.isEmpty else { return }
        guard !clip.tags.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) else {
            showToast("已打标 #\(clean)")
            return
        }
        let old = clip.tags
        setTags(old + [clean], clipID: clipID)
        showToast("已打标 #\(clean)") { [weak self] in
            self?.setTags(old, clipID: clipID)
        }
    }

    // MARK: - 收藏 / 编辑 / 删除 / 回贴

    /// 收藏状态统一持久化入口（真实模式写 Rust SQLite，内存模式写核心）。
    func setClipFavorite(clipID: String, favorite: Bool) {
        if nativeClipsMode {
            if let index = nativeClips.firstIndex(where: { $0.id == clipID }) { nativeClips[index].isFavorite = favorite }
            let dbPath = RustCoreClient.defaultClipsDBPath
            DispatchQueue.global(qos: .utility).async { [weak self] in
                _ = try? RustCoreClient.shared.clipsSetFavorite(dbPath: dbPath, id: clipID, favorite: favorite)
                DispatchQueue.main.async { self?.reloadNativeClips() }
            }
        } else {
            core.setClipFavorite(clipID: clipID, favorite: favorite)
        }
        syncPinnedSnapshotIfNeeded(clipID: clipID, favorite: favorite)
    }

    /// 正文持久化（`⌘S` 编辑保存 / 行内 Diff 共用）。
    func persistClipContent(clipID: String, content: String) {
        let title = ClipStyle.firstLine(content)
        let sensitive = ClipboardPrivacy.isSensitive(content)
        if nativeClipsMode {
            if let index = nativeClips.firstIndex(where: { $0.id == clipID }) {
                nativeClips[index].content = content
                nativeClips[index].title = title
                nativeClips[index].fields = ClipStyle.extractFields(content: content, url: nativeClips[index].url)
                nativeClips[index].isSensitive = sensitive
            }
            let dbPath = RustCoreClient.defaultClipsDBPath
            DispatchQueue.global(qos: .utility).async {
                _ = try? RustCoreClient.shared.clipsUpdateContent(dbPath: dbPath, id: clipID, content: content)
            }
        } else {
            _ = core.updateClipContent(clipID: clipID, content: content)
        }
    }

    /// 编辑态 `⌘S`：写回本地 SQLite / 核心并同步悬浮快照。
    func saveClipContent(clipID: String, content: String) {
        guard let clip = clips.first(where: { $0.id == clipID }), clip.content != content else { return }
        persistClipContent(clipID: clipID, content: content)
        syncPinnedSnapshotIfNeeded(clipID: clipID, content: content)
        bump()
    }

    /// 删除条目：收藏受保护不可删；真实模式走 Rust SQLite。
    @discardableResult
    func deleteClip(_ clipID: String) -> Bool {
        guard let clip = clips.first(where: { $0.id == clipID }) else { return false }
        guard !clip.isFavorite else {
            showToast("收藏条目受保护 · 先取消收藏再删")
            return false
        }
        if nativeClipsMode {
            nativeClips.removeAll { $0.id == clipID }
            totalClips = max(0, totalClips - 1)
            let dbPath = RustCoreClient.defaultClipsDBPath
            DispatchQueue.global(qos: .utility).async { [weak self] in
                _ = try? RustCoreClient.shared.clipsDelete(dbPath: dbPath, id: clipID)
                DispatchQueue.main.async { self?.reloadNativeClips() }
            }
        } else if let store = core as? InMemoryCoreStore {
            guard store.deleteClip(clipID: clipID) else { return false }
        } else {
            return false
        }
        if pinnedClipSnapshot?.id == clipID {
            pinnedRef = false
            pinnedClipSnapshot = nil
        }
        ensureSelectionVisible()
        bump()
        showToast("已删除")
        return true
    }

    /// 删除当前选中条目（快捷键 ⌘⌫）。
    func deleteCurrentClip() {
        if let id = currentClip?.id { _ = deleteClip(id) }
    }

    /// 写剪贴板并标记自身写回，避免监听器把回贴记录成新条目。
    @discardableResult
    func copyToPasteboardMarked(_ text: String, clipID: String? = nil) -> Bool {
        let ok = dispatcher.copyToPasteboard(text)
        clipboardWatcher?.markSelfWrite()
        if ok {
            playFeedbackSound()
            if let clipID { touchClipAfterCopy(clipID) }
        }
        return ok
    }

    /// 按条目 ID 置顶并写回；适用于当前页内可见条目。
    /// 注意：调用方必须先执行 `clipboardWatcher.markSelfWrite()`，避免自身写回被监听器重新采集。
    func touchClipAfterCopy(_ clipID: String) {
        guard let clip = clips.first(where: { $0.id == clipID }) else { return }
        touchClipAfterCopy(clip)
    }

    /// 复制 / 回贴条目后立即置顶并写回 SQLite：`clipsUpsert` 按内容哈希去重并自增 `copy_count`。
    /// 注意：调用方必须先执行 `clipboardWatcher.markSelfWrite()`，避免自身写回被监听器重新采集。
    func touchClipAfterCopy(_ clip: ClipItem) {
        if nativeClipsMode {
            if let index = nativeClips.firstIndex(where: { $0.id == clip.id }) {
                var item = nativeClips[index]
                item.time = "刚刚"
                nativeClips.remove(at: index)
                nativeClips.insert(item, at: 0)
                // 保持已加载滚动窗口不被截回 pageSize（统一由 clipFeed.maxItems 封顶）。
            }
            bump()
            let dbPath = RustCoreClient.defaultClipsDBPath
            let content = clip.content
            let appName = clip.app == "剪贴板" ? nil : clip.app
            let kind = clip.kind
            let url = clip.url
            let tags = clip.tags
            let isSensitive = clip.isSensitive
            let imageFile = clip.imageFile
            let html = clip.html
            let rtf = clip.rtf
            let filePaths = clip.filePaths
            DispatchQueue.global(qos: .utility).async {
                _ = try? RustCoreClient.shared.clipsUpsert(
                    dbPath: dbPath,
                    content: content,
                    appName: appName,
                    kind: kind,
                    url: url,
                    tags: tags,
                    isSensitive: isSensitive,
                    imageFile: imageFile,
                    html: html,
                    rtf: rtf,
                    filePaths: filePaths
                )
            }
        } else if let store = core as? InMemoryCoreStore,
                  let existing = store.clips.first(where: { $0.id == clip.id }) {
            var item = existing
            item.time = "刚刚"
            store.insertClip(item)
            bump()
        }
    }

    /// 隐藏前收起详情（悬浮参考时保留），确保下次热键唤起只开主列表。
    func collapseCompanionForNextShow() {
        if !pinnedRef { companionOpen = false }
    }

    /// 打开指定条目的预览态（列表预览按钮 / 双击共用）。
    func openPreview(clipID: String) {
        selectClip(clipID, openCompanion: false)
        companionMode = .preview
        companionOpen = true
    }

    /// 列表 hover / 右键「复制」：按原格式写剪贴板（图片 / 文件写真实附件）并轻提示。
    func copyClipAndToast(_ clip: ClipItem) {
        copyClip(clip, toast: "已复制「\(clip.title.prefix(18))」")
    }
}
