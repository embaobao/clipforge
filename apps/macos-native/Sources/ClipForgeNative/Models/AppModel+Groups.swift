import Foundation

/// 用户自定义分组的创建、重命名、归组、解散与撤销；真实模式同步写 Rust SQLite `group_id`。
/// 每次增删改后立即把分组列表落盘 `cf.userGroups`，与 `restorePersistedGroups()` 启动回灌构成持久化闭环。
extension AppModel {
    /// 系统内置筛选（全部 / 收藏及历史形态筛选）：不可重命名、不可解散、不可改规则，触发时给出明确提示。
    private static let builtInFilters: [String: String] = ["all": "全部", "fav": "收藏", "code": "代码", "link": "链接", "text": "文本"]

    func groupName(_ id: String?) -> String {
        guard let id else { return "未分组" }
        return groups.first(where: { $0.id == id })?.name ?? "未分组"
    }

    func groupCount(_ id: String) -> Int {
        clips.filter { $0.groupID == id }.count
    }

    /// 启动回灌已落盘的用户分组：仅当用户显式保存过（`cf.userGroups` 已存在）才替换内存核心的种子分组，
    /// 保证主面板快速新建 / 重命名 / 解散的结果重启不丢；需在 `AppModel.init` 赋值 `core` 后调用一次。
    func restorePersistedGroups() {
        guard UserDefaults.standard.object(forKey: TagGroupMetaStore.groupsKey) != nil,
              let store = core as? InMemoryCoreStore else { return }
        store.replaceGroups(TagGroupMetaStore.loadGroups())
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

    /// 静默应用归组（含撤销恢复）：真实模式走统一的成员归属改写；内存模式写核心并保持选中行可见。
    private func applyClipGroup(clipID: String, groupID: String?) {
        if nativeClipsMode {
            writeNativeGroupMembership([clipID], to: groupID)
            bump()
        } else {
            _ = core.assignGroup(clipID: clipID, groupID: groupID)
            bump()
            ensureSelectionVisible()
        }
    }

    /// 真实模式批量改写成员归属（归组 / 解散 / 撤销共用）：先同步本地列表与锚定快照让 UI 即时反馈，再后台逐条写
    /// Rust SQLite，写完整窗重拉——保证重拉读到的一定是落盘后的归属（不与写入竞争），且滚动位置不跳。
    /// 内存模式由核心 `assignGroup` / `dissolveGroup` / `restoreGroup` 自行维护成员归属，此处直接返回。
    private func writeNativeGroupMembership(_ ids: [String], to groupID: String?) {
        guard nativeClipsMode, !ids.isEmpty else { return }
        let members = Set(ids)
        for index in nativeClips.indices where members.contains(nativeClips[index].id) {
            nativeClips[index].groupID = groupID
        }
        if var snapshot = pinnedClipSnapshot, members.contains(snapshot.id) {
            snapshot.groupID = groupID
            pinnedClipSnapshot = snapshot
        }
        let dbPath = RustCoreClient.defaultClipsDBPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for id in ids {
                _ = try? RustCoreClient.shared.clipsSetGroup(dbPath: dbPath, id: id, groupID: groupID)
            }
            DispatchQueue.main.async { self?.reloadNativeClips() }
        }
    }

    func cycleGroupForCurrentClip() {
        guard let clip = currentClip, !groups.isEmpty else { return }
        let index = groups.firstIndex(where: { $0.id == clip.groupID }) ?? -1
        let next = groups[(index + 1) % groups.count]
        assignGroup(clipID: clip.id, groupID: next.id)
    }

    /// 新建用户分组并立即切换过去；不自动创建标签分组。分组列表随即落盘，重启不丢。
    @discardableResult
    func createGroup(named name: String) -> ClipGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = core.createGroup(name: trimmed, rule: "手动归组")
        TagGroupMetaStore.saveGroups(groups)
        bump()
        setGroupFilter(group.id)
        showToast("已新建「\(group.name)」")
        return group
    }

    func beginRenameGroup(_ id: String) {
        if let builtIn = Self.builtInFilters[id] {
            showToast("「\(builtIn)」是系统内置分组，不可重命名")
            return
        }
        guard id.hasPrefix("tag:") || groups.contains(where: { $0.id == id }) else { return }
        renamingGroupID = id
    }

    func commitRenameGroup(name: String) {
        guard let id = renamingGroupID else { return }
        renamingGroupID = nil
        if id.hasPrefix("tag:") {
            renameTagFilter(from: String(id.dropFirst(4)), to: name)
        } else if core.renameGroup(id: id, name: name) {
            TagGroupMetaStore.saveGroups(groups)
            bump()
        }
    }

    func cancelRenameGroup() {
        renamingGroupID = nil
    }

    func updateGroup(id: String, name: String, rule: String) {
        guard Self.builtInFilters[id] == nil else {
            showToast("系统内置分组不可修改")
            return
        }
        if core.updateGroup(id: id, name: name, rule: rule) {
            TagGroupMetaStore.saveGroups(groups)
            bump()
            showToast("已更新「\(name)」规则")
        }
    }

    /// 解散分组：只把成员 `groupID` 置 nil 回到「未分组」，绝不删除任何剪贴板条目；分组列表随即落盘，可撤销恢复。
    func dissolveGroup(_ id: String) {
        if let builtIn = Self.builtInFilters[id] {
            showToast("「\(builtIn)」是系统内置分组，不可解散")
            return
        }
        guard let group = groups.first(where: { $0.id == id }) else { return }
        // ponytail: 只处理已加载窗口内的成员；分组条目超过一页时窗口外的 group_id 残留为孤儿（显示回退「未分组」，无害），
        // 需要彻底清理时由 Rust 提供按分组批量置空的接口。
        let memberIDs = clips.filter { $0.groupID == id }.map(\.id)
        _ = core.dissolveGroup(id: id)
        TagGroupMetaStore.saveGroups(groups)
        if groupFilter == id { setGroupFilter("all") }
        if renamingGroupID == id { renamingGroupID = nil }
        writeNativeGroupMembership(memberIDs, to: nil)
        bump()
        showToast("已解散「\(group.name)」· 条目已保留并回到未分组") { [weak self] in
            guard let self else { return }
            self.core.restoreGroup(group, clipIDs: memberIDs)
            TagGroupMetaStore.saveGroups(self.groups)
            self.writeNativeGroupMembership(memberIDs, to: group.id)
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
