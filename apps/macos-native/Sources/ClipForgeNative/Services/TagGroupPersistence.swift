// 分组 / 标签持久化闭环：用户分组顺序落盘、手动摘除的自动标签记录（防复活）、全库标签同步纯函数（重命名 / 合并 / 摘除 / 统计 / 零引用），
// 以及默认不触网的 AI 打标建议预留协议。
import Foundation

/// 用户分组与「已摘除自动标签」的 `UserDefaults` 存储：支持注入自定义 suite 便于单测。
/// 全库标签同步均为纯函数（大小写不敏感、忽略 `#` 前缀），调用方负责把返回的条目写回剪贴板库。
enum TagGroupMetaStore {
    static let groupsKey = "cf.userGroups"
    static let removedAutoTagsKey = "cf.removedAutoTags"
    /// 默认用户分组（不含内置 `todo`）：工作 / 提示词。
    static let defaultGroups = [
        ClipGroup(id: "g_work", name: "工作", rule: "手动归组"),
        ClipGroup(id: "g_prompts", name: "提示词", rule: "手动归组"),
    ]
    /// 单条条目最多记住的已摘除自动标签数（超出丢弃最早记下的）。
    static let maxRemovedTagsPerClip = 24
    /// 全局最多记住的条目数（超出淘汰最早写入的条目），防止存储无限膨胀。
    static let maxRemovedTagEntries = 2000

    // MARK: - 用户分组

    /// 读取用户分组：从未落盘 / 格式不符时返回默认分组；显式保存的空数组会被尊重（允许用户删光分组）。
    static func loadGroups(from defaults: UserDefaults = .standard) -> [ClipGroup] {
        guard let rows = defaults.array(forKey: groupsKey) as? [[String]] else { return defaultGroups }
        return rows.compactMap { $0.count == 3 ? ClipGroup(id: $0[0], name: $0[1], rule: $0[2]) : nil }
    }

    /// 落盘用户分组及顺序（`[id, name, rule]` 三元组属性列表，`ClipGroup` 无需 Codable）。
    static func saveGroups(_ groups: [ClipGroup], to defaults: UserDefaults = .standard) {
        defaults.set(groups.map { [$0.id, $0.name, $0.rule] }, forKey: groupsKey)
    }

    /// 分组上移 / 下移：与相邻分组交换位置；越界原样返回。
    static func moveGroup(_ id: String, by delta: Int, in groups: [ClipGroup]) -> [ClipGroup] {
        guard let index = groups.firstIndex(where: { $0.id == id }), groups.indices.contains(index + delta) else { return groups }
        var next = groups
        next.swapAt(index, index + delta)
        return next
    }

    // MARK: - 已摘除的自动标签（防复活）

    /// 某条条目被用户手动摘除的自动标签；评估引擎并集追加时据此不复活它们。
    static func loadRemovedAutoTags(for clipID: String, from defaults: UserDefaults = .standard) -> Set<String> {
        rows(from: defaults).first(where: { $0.first == clipID }).map { Set($0.dropFirst()) } ?? []
    }

    /// 记录一次手动摘除：同一标签大小写不敏感去重；单条超上限丢最早的，总条目超上限淘汰最早写入的条目。
    /// 被触碰的条目移到末尾（最近使用），因此淘汰顺序确定且与写入顺序一致。
    static func recordRemovedAutoTag(_ tag: String, for clipID: String, in defaults: UserDefaults = .standard) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let all = rows(from: defaults)
        var tags = all.first(where: { $0.first == clipID }).map { Array($0.dropFirst()) } ?? []
        if !tags.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) { tags.append(clean) }
        if tags.count > maxRemovedTagsPerClip { tags.removeFirst(tags.count - maxRemovedTagsPerClip) }
        var next = all.filter { $0.first != clipID } + [[clipID] + tags]
        if next.count > maxRemovedTagEntries { next.removeFirst(next.count - maxRemovedTagEntries) }
        defaults.set(next, forKey: removedAutoTagsKey)
    }

    /// 存储形态：`[[clipID, tag1, tag2, …], …]`，有序数组保证淘汰顺序确定。
    private static func rows(from defaults: UserDefaults) -> [[String]] {
        (defaults.array(forKey: removedAutoTagsKey) as? [[String]]) ?? []
    }

    // MARK: - 全库标签同步（纯函数）

    /// 比对键：去首尾空白、去 `#` 前缀、小写——`#GitHub` / `github` / `GitHub` 视为同一标签。
    private static func key(_ tag: String) -> String {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed).lowercased()
    }

    /// 大小写不敏感去重并保序（保留首次出现的写法，丢弃空白标签）。
    private static func dedupe(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        return tags.filter { !key($0).isEmpty && seen.insert(key($0)).inserted }
    }

    /// 把命中 `old` 的标签替换为 `new` 并去重；重命名与合并共用：不含该标签的条目原样返回，条目数量不变。
    private static func replacing(_ old: String, with new: String, in clips: [ClipItem]) -> [ClipItem] {
        let match = key(old)
        guard !match.isEmpty, match != key(new) else { return clips }
        return clips.map { clip in
            guard clip.tags.contains(where: { key($0) == match }) else { return clip }
            var next = clip
            next.tags = dedupe(clip.tags.map { key($0) == match ? new : $0 })
            return next
        }
    }

    /// 全库同步重命名（大小写不敏感、忽略 `#` 前缀）；`new` 原样写回，位置保持在 `old` 首次出现处。
    static func renameTag(_ old: String, to new: String, in clips: [ClipItem]) -> [ClipItem] {
        replacing(old, with: new, in: clips)
    }

    /// 全库把 `source` 并入 `target` 并去重：`target` 落在两者中较早出现的位置；只摘标签，不动条目。
    static func mergeTags(from source: String, into target: String, in clips: [ClipItem]) -> [ClipItem] {
        replacing(source, with: target, in: clips)
    }

    /// 只摘除标签（大小写不敏感、忽略 `#` 前缀），不删除任何剪贴板条目。
    static func removeTag(_ tag: String, in clips: [ClipItem]) -> [ClipItem] {
        let match = key(tag)
        guard !match.isEmpty else { return clips }
        return clips.map { clip in
            guard clip.tags.contains(where: { key($0) == match }) else { return clip }
            var next = clip
            next.tags = clip.tags.filter { key($0) != match }
            return next
        }
    }

    /// 全部条目标签的条目计数：计数降序、名称升序（按去 `#` 小写的比对键排序，与 `#` 前缀 / 大小写 / 系统语言无关）；同一标签的不同写法合并计数并返回首次出现的写法。
    static func collectTagStats(from clips: [ClipItem]) -> [(tag: String, count: Int)] {
        var stats: [String: (tag: String, count: Int)] = [:]
        for tag in clips.flatMap(\.tags) where !key(tag).isEmpty {
            stats[key(tag), default: (tag, 0)].count += 1
        }
        return stats.values.sorted { $0.count != $1.count ? $0.count > $1.count : key($0.tag) < key($1.tag) }
    }

    /// 零引用标签：`customTags` 中没有任何条目使用的标签，按传入顺序去重返回——一键清理的候选。
    static func unusedTags(customTags: [String], clips: [ClipItem]) -> [String] {
        let used = Set(clips.flatMap(\.tags).map(key))
        return dedupe(customTags).filter { !used.contains(key($0)) }
    }

    // MARK: - 漏斗规则辅助（设置页用，纯函数）

    /// 试匹配命中数：每条条目只预计算一次 `FunnelFacts`，再逐规则跑条件匹配（忽略启停与层级让位，反映「若执行会命中多少」）。
    static func trialHitCounts(_ rules: [FunnelRule], clips: [ClipItem]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for clip in clips {
            let facts = FunnelFacts(FunnelEvalInput(content: clip.content, sourceApp: clip.app, url: clip.url, kindHint: clip.kind, filePaths: clip.filePaths, imageFile: clip.imageFile, isSensitive: clip.isSensitive))
            for rule in rules where rule.condition.matches(facts) { counts[rule.id, default: 0] += 1 }
        }
        return counts
    }

    /// 同层内上移 / 下移：交换相邻顺序后整层按 10 / 20 / 30… 重编号，保证原优先级相同的规则也能换位；已在边界时原样返回。
    static func moveRule(_ id: String, by delta: Int, in rules: [FunnelRule]) -> [FunnelRule] {
        guard let layer = rules.first(where: { $0.id == id })?.layer else { return rules }
        var order = TagGroupFunnelEngine.ordered(rules.filter { $0.layer == layer }).map(\.id)
        guard let index = order.firstIndex(of: id), order.indices.contains(index + delta) else { return rules }
        order.swapAt(index, index + delta)
        return rules.map { rule in
            guard rule.layer == layer, let position = order.firstIndex(of: rule.id) else { return rule }
            var next = rule
            next.priority = (position + 1) * 10
            return next
        }
    }
}

// MARK: - AI 打标建议（预留插槽：默认不触发网络、不消耗 Token）

/// AI 打标 / 分组建议：候选标签、候选分组与一句话理由；须经人工确认或显式开关后才生效。
struct AITagSuggestion: Equatable, Sendable {
    let tags: [String]
    let groupID: String?
    let reason: String
}

/// AI 自动打标插件的预留插槽。宿主默认不注册任何实现（零网络、零 Token），仅当未来插件被用户显式安装并开启后才注入；
/// 输入 `maskedText` 必须已脱敏，输出只作为建议，由人工确认或显式开关决定是否落到条目上。
protocol AITagSuggestionProvider: Sendable {
    func suggest(maskedText: String, existingTags: [String], existingGroups: [String]) async throws -> AITagSuggestion
}
