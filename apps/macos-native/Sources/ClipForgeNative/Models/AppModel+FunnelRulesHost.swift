import Foundation

/// 分组 / 标签 / 漏斗规则设置页的宿主接线：
/// 负责把 `SettingsFunnelRulesSection` 的增删改、合并、摘标与一键回填历史同步到内存 `core` 与 Rust SQLite，
/// 并遵守「删分组不删剪贴板条目（回到未分组）」与「不复活手动删掉的自动标签」两条铁律。
extension AppModel {
    /// 同步设置页提交的新分组列表：持久化 `cf.userGroups` 并把被删除分组的条目移回「未分组」。
    func applyFunnelGroups(_ next: [ClipGroup]) {
        let validIDs = Set(next.map(\.id))
        let removedIDs = Set(groups.map(\.id)).subtracting(validIDs)
        TagGroupMetaStore.saveGroups(next)
        if let store = core as? InMemoryCoreStore {
            store.replaceGroups(next)
        }
        if !removedIDs.isEmpty {
            let dbPath = RustCoreClient.defaultClipsDBPath
            let affected = clips.filter { clip in clip.groupID.map { removedIDs.contains($0) } == true }
            if nativeClipsMode {
                for clip in affected {
                    if let idx = nativeClips.firstIndex(where: { $0.id == clip.id }) {
                        nativeClips[idx].groupID = nil
                    }
                    let id = clip.id
                    DispatchQueue.global(qos: .utility).async {
                        _ = try? RustCoreClient.shared.clipsSetGroup(dbPath: dbPath, id: id, groupID: nil)
                    }
                }
            } else if let store = core as? InMemoryCoreStore {
                for id in removedIDs { _ = store.dissolveGroup(id: id) }
            }
            if removedIDs.contains(groupFilter) { groupFilter = "all" }
        }
        bump()
    }

    /// 全库合并标签（`source` 并入 `target`，大小写去重，不删条目）。
    func mergeTagAcrossClips(from source: String, into target: String) {
        let updated = TagGroupMetaStore.mergeTags(from: source, into: target, in: clips)
        persistTagChanges(original: clips, updated: updated)
        showToast("已将 #\(source) 合并至 #\(target)")
    }

    /// 全库摘除标签（只删标签标记，不删剪贴板条目，并记录 `removedAutoTags` 防止下次自动复活）。
    func deleteTagAcrossClips(_ tag: String) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        let updated = TagGroupMetaStore.removeTag(clean, in: clips)
        persistTagChanges(original: clips, updated: updated, removedTag: clean)
        customTags.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        showToast("已移除标签 #\(clean)")
    }

    /// 显式「一键回填历史」：对当前已加载条目按漏斗规则做并集追加（尊重 `removedAutoTags` 且不覆盖手动分组）。
    @discardableResult
    func backfillFunnelRules(_ rules: [FunnelRule]) -> Int {
        var changedCount = 0
        let updated = clips.map { clip -> ClipItem in
            let input = FunnelEvalInput(
                content: clip.content,
                sourceApp: clip.app,
                url: clip.url,
                kindHint: clip.kindBadge,
                filePaths: clip.filePaths,
                imageFile: clip.imageFile,
                isSensitive: clip.isSensitive
            )
            let eval = TagGroupFunnelEngine.evaluate(input, rules: rules)
            let removed = TagGroupMetaStore.loadRemovedAutoTags(for: clip.id)
            let merged = TagGroupFunnelEngine.mergeTags(
                existing: clip.tags,
                auto: eval.tags,
                removedAutoTags: removed
            )
            var next = clip
            if merged != clip.tags {
                next.tags = merged
                changedCount += 1
            }
            if next.groupID == nil, let suggested = eval.suggestedGroupID {
                next.groupID = suggested
                if nativeClipsMode {
                    let id = clip.id
                    let dbPath = RustCoreClient.defaultClipsDBPath
                    DispatchQueue.global(qos: .utility).async {
                        _ = try? RustCoreClient.shared.clipsSetGroup(dbPath: dbPath, id: id, groupID: suggested)
                    }
                }
            }
            return next
        }
        persistTagChanges(original: clips, updated: updated)
        showToast(changedCount > 0 ? "已为 \(changedCount) 条历史记录补全标签" : "当前历史记录无需补标")
        return changedCount
    }

    private func persistTagChanges(original: [ClipItem], updated: [ClipItem], removedTag: String? = nil) {
        let oldByID = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        for item in updated {
            guard let old = oldByID[item.id], old.tags != item.tags else { continue }
            if let removedTag {
                TagGroupMetaStore.recordRemovedAutoTag(removedTag, for: item.id)
            }
            setTags(item.tags, clipID: item.id)
        }
        bump()
    }
}
