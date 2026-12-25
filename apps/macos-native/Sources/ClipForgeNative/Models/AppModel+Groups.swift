import Foundation

/// 用户自定义分组的创建、重命名、归组、解散与撤销；真实模式同步写 Rust SQLite `group_id`。
extension AppModel {
    func groupName(_ id: String?) -> String {
        guard let id else { return "未分组" }
        return groups.first(where: { $0.id == id })?.name ?? "未分组"
    }

    func groupCount(_ id: String) -> Int {
        clips.filter { $0.groupID == id }.count
    }

    /// 归组：真实模式写入 Rust `group_id` 并刷新当前分组；内存模式走核心并支持撤销。
    func assignGroup(clipID: String, groupID: String?) {
        guard let clip = clips.first(where: { $0.id == clipID }), clip.groupID != groupID else { return }
        let old = clip.groupID
        applyClipGroup(clipID: clipID, groupID: groupID)
        if let groupID { bumpGroup(groupID) }
        let message = groupID == nil ? "已移出分组" : "已归入「\(groupName(groupID))」"
        showToast(message) { [weak self] in
            self?.applyClipGroup(clipID: clipID, groupID: old)
        }
    }

    /// 静默应用归组（含撤销恢复）：同步本地列表 / 锚定快照并异步写 Rust SQLite。
    private func applyClipGroup(clipID: String, groupID: String?) {
        if nativeClipsMode {
            if let index = nativeClips.firstIndex(where: { $0.id == clipID }) {
                nativeClips[index].groupID = groupID
            }
            if var snapshot = pinnedClipSnapshot, snapshot.id == clipID {
                snapshot.groupID = groupID
                pinnedClipSnapshot = snapshot
            }
            let dbPath = RustCoreClient.defaultClipsDBPath
            DispatchQueue.global(qos: .utility).async {
                _ = try? RustCoreClient.shared.clipsSetGroup(dbPath: dbPath, id: clipID, groupID: groupID)
            }
            bump()
            if groupFilter != "all" { reloadNativeClips() }
        } else {
            _ = core.assignGroup(clipID: clipID, groupID: groupID)
            bump()
            ensureSelectionVisible()
        }
    }

    func cycleGroupForCurrentClip() {
        guard let clip = currentClip, !groups.isEmpty else { return }
        let index = groups.firstIndex(where: { $0.id == clip.groupID }) ?? -1
        let next = groups[(index + 1) % groups.count]
        assignGroup(clipID: clip.id, groupID: next.id)
    }

    /// 新建用户分组并立即切换过去；不自动创建标签分组。
    @discardableResult
    func createGroup(named name: String) -> ClipGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = core.createGroup(name: trimmed, rule: "手动归组")
        bump()
        setGroupFilter(group.id)
        showToast("已新建「\(group.name)」")
        return group
    }

    func beginRenameGroup(_ id: String) {
        guard id != "all", !["fav", "code", "link", "text"].contains(id) else { return }
        guard id.hasPrefix("tag:") || groups.contains(where: { $0.id == id }) else { return }
        renamingGroupID = id
    }

    func commitRenameGroup(name: String) {
        guard let id = renamingGroupID else { return }
        renamingGroupID = nil
        if id.hasPrefix("tag:") {
            renameTagFilter(from: String(id.dropFirst(4)), to: name)
        } else if core.renameGroup(id: id, name: name) {
            bump()
        }
    }

    func cancelRenameGroup() {
        renamingGroupID = nil
    }

    func updateGroup(id: String, name: String, rule: String) {
        if core.updateGroup(id: id, name: name, rule: rule) {
            bump()
            showToast("已更新「\(name)」规则")
        }
    }

    /// 解散分组：只移除分组并保留所有条目，可撤销恢复。
    func dissolveGroup(_ id: String) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let memberIDs = clips.filter { $0.groupID == id }.map(\.id)
        _ = core.dissolveGroup(id: id)
        if groupFilter == id { setGroupFilter("all") }
        if renamingGroupID == id { renamingGroupID = nil }
        bump()
        showToast("已解散「\(group.name)」· 条目已保留") { [weak self] in
            guard let self else { return }
            self.core.restoreGroup(group, clipIDs: memberIDs)
            self.bump()
        }
    }

    private func bumpGroup(_ gid: String) {
        bumpGroupID = gid
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, self.bumpGroupID == gid else { return }
            self.bumpGroupID = nil
        }
    }
}
