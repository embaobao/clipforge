import Foundation

/// 多选聚合拼接分隔符：换行 / 双换行 / 空格 / 逗号 / Tab。
enum MergeSeparator: String, CaseIterable, Identifiable, Sendable {
    case newline
    case doubleNewline
    case space
    case comma
    case tab

    var id: String { rawValue }

    /// 菜单展示名称。
    var title: String {
        switch self {
        case .newline: return "换行"
        case .doubleNewline: return "双换行"
        case .space: return "空格"
        case .comma: return "逗号"
        case .tab: return "Tab"
        }
    }

    /// 实际写入剪贴板的拼接符。
    var value: String {
        switch self {
        case .newline: return "\n"
        case .doubleNewline: return "\n\n"
        case .space: return " "
        case .comma: return ", "
        case .tab: return "\t"
        }
    }
}

/// 多选批量操作：⌘Click / ⇧Click / ⇧↑↓ 选择、全选当前页、聚合拼接复制、批量收藏与受保护删除。
extension AppModel {
    /// 是否处于多选态（选中至少 2 条）。
    var isMultiSelecting: Bool { selectedClipIDs.count > 1 }

    /// 当前选中条目（按当前列表顺序；跨页残留时回退全库顺序，确保清理场景不丢项）。
    var selectedClipsOrdered: [ClipItem] {
        let visible = filteredClips.filter { selectedClipIDs.contains($0.id) }
        if visible.count == selectedClipIDs.count { return visible }
        return clips.filter { selectedClipIDs.contains($0.id) }
    }

    /// ⌘Click：切换单条选中并更新区间锚点。
    func toggleSelection(id: String) {
        guard clips.contains(where: { $0.id == id }) || filteredClips.contains(where: { $0.id == id }) else { return }
        if selectedClipIDs.contains(id) {
            selectedClipIDs.remove(id)
        } else {
            selectedClipIDs.insert(id)
        }
        lastSelectionAnchorID = id
        if selectedClipIDs.contains(id) {
            selectedClipID = id
        } else if selectedClipID == id {
            selectedClipID = filteredClips.first(where: { !selectedClipIDs.contains($0.id) })?.id
        }
    }

    /// ⇧Click：从锚点到目标条目按当前列表顺序扩展区间选择。
    func extendSelection(to id: String) {
        let list = filteredClips
        guard !list.isEmpty else { return }
        let targetIndex = list.firstIndex(where: { $0.id == id }) ?? (list.count - 1)
        let anchorID = lastSelectionAnchorID ?? selectedClipID ?? id
        let anchorIndex = list.firstIndex(where: { $0.id == anchorID }) ?? targetIndex
        let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        for index in range { selectedClipIDs.insert(list[index].id) }
        if lastSelectionAnchorID == nil { lastSelectionAnchorID = anchorID }
        selectedClipID = list[targetIndex].id
    }

    /// ⇧↑ / ⇧↓：在当前选中行基础上向相邻行扩展选择。
    func extendSelectionByDelta(_ delta: Int) {
        let list = filteredClips
        guard !list.isEmpty else { return }
        let currentID = selectedClipID ?? list[0].id
        let currentIndex = list.firstIndex(where: { $0.id == currentID }) ?? 0
        let next = min(max(currentIndex + delta, 0), list.count - 1)
        guard next != currentIndex else { return }
        if lastSelectionAnchorID == nil { lastSelectionAnchorID = currentID }
        extendSelection(to: list[next].id)
    }

    /// ⌘A（搜索框无焦点 / 列表态）：选中当前页全部条目。
    func selectAllOnPage() {
        let list = filteredClips
        guard !list.isEmpty else { return }
        selectedClipIDs = Set(list.map(\.id))
        lastSelectionAnchorID = list.first?.id
        if let selectedClipID, selectedClipIDs.contains(selectedClipID) { return }
        selectedClipID = list[0].id
    }

    /// Esc：清空多选并重置锚点。
    func clearSelection() {
        if !selectedClipIDs.isEmpty { selectedClipIDs.removeAll() }
        lastSelectionAnchorID = nil
    }

    /// 列表变化后把选中集合裁剪到当前可见页，避免隐式操作不可见条目。
    func pruneSelectionToVisible() {
        guard !selectedClipIDs.isEmpty else { return }
        let visible = Set(filteredClips.map(\.id))
        let kept = selectedClipIDs.intersection(visible)
        if kept != selectedClipIDs { selectedClipIDs = kept }
        if let anchor = lastSelectionAnchorID, !visible.contains(anchor) {
            lastSelectionAnchorID = nil
        }
    }

    /// 按当前列表顺序用指定分隔符拼接选中条目正文。
    func mergedSelectedText(separator: MergeSeparator) -> String {
        selectedClipsOrdered.map(\.content).joined(separator: separator.value)
    }

    /// 拼接选中条目并写入剪贴板（标记自身写回），保持多选状态便于继续批量操作。
    @discardableResult
    func mergeSelectedAndCopy(separator: MergeSeparator) -> Int {
        let ordered = selectedClipsOrdered
        guard !ordered.isEmpty else {
            showToast("请先选择要拼接的条目")
            return 0
        }
        let merged = ordered.map(\.content).joined(separator: separator.value)
        guard !merged.isEmpty else {
            showToast("选中条目内容为空")
            return 0
        }
        _ = copyToPasteboardMarked(merged)
        showToast("已拼接复制 \(ordered.count) 条（\(separator.title)）")
        return ordered.count
    }

    /// 批量收藏选中条目；返回本次新增收藏数量。
    @discardableResult
    func batchFavoriteSelected() -> Int {
        let ordered = selectedClipsOrdered
        guard !ordered.isEmpty else {
            showToast("请先选择条目")
            return 0
        }
        var changed = 0
        for clip in ordered where !clip.isFavorite {
            setClipFavorite(clipID: clip.id, favorite: true)
            changed += 1
        }
        bump()
        showToast(changed > 0 ? "已收藏 \(changed) 条" : "所选条目均已收藏")
        return changed
    }

    /// 批量删除选中条目：收藏严格受保护，跳过并提示受保护条数；返回实际删除数。
    @discardableResult
    func batchDeleteSelected() -> Int {
        let ordered = selectedClipsOrdered
        guard !ordered.isEmpty else {
            showToast("请先选择条目")
            return 0
        }
        var deleted = 0
        var protected = 0
        for clip in ordered {
            if clip.isFavorite {
                protected += 1
                continue
            }
            if deleteClip(clip.id) { deleted += 1 }
        }
        clearSelection()
        var message = "已删除 \(deleted) 条"
        if protected > 0 { message += " · 跳过 \(protected) 条收藏（收藏受保护）" }
        showToast(message)
        return deleted
    }
}
