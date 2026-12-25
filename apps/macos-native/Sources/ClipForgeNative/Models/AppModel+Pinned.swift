import Foundation

/// 锚定详情快照、顶栏固定条目与复制回退：让「切条不影响当前详情」成为可感知的稳定行为。
extension AppModel {
    // MARK: - 派生内容

    /// 顶栏「已固定」条数据源：按核心顺序过滤收藏条目。
    var pinnedClips: [ClipItem] {
        clips.filter { $0.isFavorite }
    }

    /// Companion 实际渲染的条目：锚定时使用快照，否则跟随主列表当前条。
    var displayedCompanionClip: ClipItem? {
        pinnedRef ? (pinnedClipSnapshot ?? currentClip) : currentClip
    }

    // MARK: - 锚定快照

    /// ⌘⇧P：锚定 / 取消锚定当前详情快照；开启时缓存当前条并确保 Companion 可见。
    func togglePinnedRef() {
        if pinnedRef {
            pinnedRef = false
            pinnedClipSnapshot = nil
            showToast("已取消悬浮参考 · 跟随当前条")
        } else if let clip = currentClip {
            pinnedRef = true
            pinnedClipSnapshot = clip
            companionOpen = true
            showToast("已开启悬浮参考 · ⌘⇧P 取消")
        } else {
            pinnedRef = false
            showToast("没有可悬浮参考的内容")
        }
        onCompanionLayout?()
    }

    /// 点击「已固定」芯片：切到该条并直接锚定 / 打开详情预览。
    func openPinnedClip(_ clip: ClipItem) {
        selectClip(clip.id, openCompanion: true, anchor: true)
        companionMode = .preview
    }

    /// 主列表内容变更时同步锚定快照，保证仍在展示的详情不会落后于数据源。
    func syncPinnedSnapshotIfNeeded(
        clipID: String,
        content: String? = nil,
        favorite: Bool? = nil,
        tags: [String]? = nil
    ) {
        guard var snapshot = pinnedClipSnapshot, snapshot.id == clipID else { return }
        if let content {
            snapshot.content = content
            snapshot.title = ClipStyle.firstLine(content)
            snapshot.fields = ClipStyle.extractFields(content: content, url: snapshot.url)
            snapshot.isSensitive = ClipboardPrivacy.isSensitive(content)
        }
        if let favorite { snapshot.isFavorite = favorite }
        if let tags { snapshot.tags = tags }
        pinnedClipSnapshot = snapshot
    }

    // MARK: - 固定条目

    /// 切换指定条目的固定状态并同步锚定快照中的 `isFavorite`。
    func toggleFavorite(clipID: String) {
        guard let clip = clips.first(where: { $0.id == clipID }) else { return }
        let next = !clip.isFavorite
        setClipFavorite(clipID: clipID, favorite: next)
        syncPinnedSnapshotIfNeeded(clipID: clipID, favorite: next)
        bump()
        showToast(next ? "已收藏" : "已取消收藏")
    }

    /// ⌘⇧F：收藏 / 取消收藏当前条目（更符合剪贴板心智）。
    func toggleFavoriteCurrentClip() {
        guard let clip = currentClip else {
            showToast("没有可收藏的条目")
            return
        }
        toggleFavorite(clipID: clip.id)
    }

    // MARK: - 复制

    /// 复制 Companion 当前展示内容（锚定时复制快照，否则复制当前条）。
    func copyDisplayedClip() {
        guard let clip = displayedCompanionClip ?? currentClip else {
            showToast("没有可复制的条目")
            return
        }
        if copyToPasteboardMarked(clip.content) {
            touchClipAfterCopy(clip)
        }
        showToast("已复制 ⌘C")
    }

    /// 复制最近一次派发结果；无结果时回退为复制当前展示内容。
    func copyDispatchResult() {
        guard let result = dispatchResult else {
            copyDisplayedClip()
            return
        }
        _ = copyToPasteboardMarked(result.body)
        showToast("已复制结果 ⌘C")
    }
}
