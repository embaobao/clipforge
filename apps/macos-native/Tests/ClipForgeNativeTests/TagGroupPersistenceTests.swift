import Foundation
import XCTest
@testable import ClipForgeNative

/// 分组 / 标签持久化闭环：用户分组落盘与默认回退、已摘除自动标签的记录与上限收敛、全库标签同步纯函数（重命名 / 合并 / 摘除 / 统计 / 零引用）。
final class TagGroupPersistenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "cf.tagGroupTests.\(UUID().uuidString)"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    private func clip(_ id: String, _ tags: [String], content: String = "hello") -> ClipItem {
        ClipItem(id: id, kind: "TEXT", groupID: nil, app: "Safari", time: "", isFavorite: false, title: id, content: content, sense: nil, fields: [], diffAfter: "", tags: tags)
    }

    // MARK: - 用户分组持久化

    func testGroupsRoundTripAndFallbackToDefaultsWhenCleared() {
        XCTAssertEqual(TagGroupMetaStore.loadGroups(from: defaults), TagGroupMetaStore.defaultGroups, "从未落盘时返回 工作 / 提示词")
        XCTAssertFalse(TagGroupMetaStore.defaultGroups.contains { $0.id == "todo" }, "默认分组不含内置 todo")

        let custom = [ClipGroup(id: "g_a", name: "灵感", rule: "手动归组"), ClipGroup(id: "g_work", name: "工作", rule: "r")]
        TagGroupMetaStore.saveGroups(custom, to: defaults)
        XCTAssertEqual(TagGroupMetaStore.loadGroups(from: defaults), custom, "落盘保留顺序、名称与规则")
        XCTAssertEqual(TagGroupMetaStore.moveGroup(custom[0].id, by: 1, in: custom), Array(custom.reversed()), "下移即与相邻分组交换")
        XCTAssertEqual(TagGroupMetaStore.moveGroup(custom[0].id, by: -1, in: custom), custom, "已在顶部再上移原样返回")

        TagGroupMetaStore.saveGroups([], to: defaults)
        XCTAssertEqual(TagGroupMetaStore.loadGroups(from: defaults), [], "显式保存的空数组被尊重，不复活默认分组")

        defaults.removeObject(forKey: TagGroupMetaStore.groupsKey)
        XCTAssertEqual(TagGroupMetaStore.loadGroups(from: defaults), TagGroupMetaStore.defaultGroups, "清理后回到默认分组")
    }

    // MARK: - 已摘除的自动标签

    func testRemovedAutoTagsRecordDedupeAndPerClipCap() {
        TagGroupMetaStore.recordRemovedAutoTag("#文本", for: "c1", in: defaults)
        TagGroupMetaStore.recordRemovedAutoTag("#文本 ", for: "c1", in: defaults)
        TagGroupMetaStore.recordRemovedAutoTag("#LINK", for: "c1", in: defaults)
        TagGroupMetaStore.recordRemovedAutoTag("#link", for: "c1", in: defaults)
        TagGroupMetaStore.recordRemovedAutoTag("#文本", for: "c2", in: defaults)
        XCTAssertEqual(TagGroupMetaStore.loadRemovedAutoTags(for: "c1", from: defaults), ["#文本", "#LINK"], "大小写不敏感去重、去首尾空白，按条目隔离")
        XCTAssertTrue(TagGroupMetaStore.loadRemovedAutoTags(for: "missing", from: defaults).isEmpty)

        let cap = TagGroupMetaStore.maxRemovedTagsPerClip
        for index in 0..<(cap + 5) { TagGroupMetaStore.recordRemovedAutoTag("t\(index)", for: "cap", in: defaults) }
        let capped = TagGroupMetaStore.loadRemovedAutoTags(for: "cap", from: defaults)
        XCTAssertEqual(capped.count, cap, "单条上限收敛")
        XCTAssertFalse(capped.contains("t0"), "超出上限时丢弃最早记下的标签")
        XCTAssertTrue(capped.contains("t\(cap + 4)"))
    }

    func testRemovedAutoTagsTotalEntryCapEvictsOldest() {
        let total = TagGroupMetaStore.maxRemovedTagEntries
        defaults.set((0..<total).map { ["c\($0)", "#x"] }, forKey: TagGroupMetaStore.removedAutoTagsKey)
        TagGroupMetaStore.recordRemovedAutoTag("#y", for: "newest", in: defaults)
        XCTAssertTrue(TagGroupMetaStore.loadRemovedAutoTags(for: "c0", from: defaults).isEmpty, "总条目超上限时淘汰最早写入的条目")
        XCTAssertEqual(TagGroupMetaStore.loadRemovedAutoTags(for: "c1", from: defaults), ["#x"])
        XCTAssertEqual(TagGroupMetaStore.loadRemovedAutoTags(for: "newest", from: defaults), ["#y"])
        XCTAssertEqual((defaults.array(forKey: TagGroupMetaStore.removedAutoTagsKey) as? [[String]])?.count, total)
    }

    // MARK: - 全库标签同步（纯函数）

    func testRenameTagIsCaseInsensitiveDedupesAndKeepsEveryClip() {
        let clips = [clip("a", ["#GitHub", "链接", "工作"]), clip("b", ["github", "GitHub"]), clip("c", ["文本"]), clip("d", [])]
        let renamed = TagGroupMetaStore.renameTag("#github", to: "GitLab", in: clips)
        XCTAssertEqual(renamed.map(\.id), ["a", "b", "c", "d"], "不删条目、不改顺序")
        XCTAssertEqual(renamed[0].tags, ["GitLab", "链接", "工作"], "原位替换，其余标签顺序不变")
        XCTAssertEqual(renamed[1].tags, ["GitLab"], "替换后大小写不敏感去重，保留首次位置")
        XCTAssertEqual(renamed[2].tags, ["文本"], "不含该标签的条目原样返回")
        XCTAssertEqual(renamed[3], clips[3])
        XCTAssertEqual(TagGroupMetaStore.renameTag("#文本", to: "文本", in: clips), clips, "仅大小写 / # 差异视为同名，原样返回")
    }

    func testMergeAndRemoveTagOnlyTouchTags() {
        let clips = [clip("a", ["A", "Src", "B"]), clip("b", ["Tgt", "src"]), clip("c", ["Src"]), clip("d", ["Tgt"])]
        let merged = TagGroupMetaStore.mergeTags(from: "src", into: "Tgt", in: clips)
        XCTAssertEqual(merged.map(\.tags), [["A", "Tgt", "B"], ["Tgt"], ["Tgt"], ["Tgt"]], "source 并入 target 去重；target 落在两者中较早的位置")
        XCTAssertEqual(merged.map(\.id), clips.map(\.id), "合并不删条目")
        XCTAssertEqual(TagGroupMetaStore.removeTag("#tgt", in: merged).map(\.tags), [["A", "B"], [], [], []], "只摘标签，不删剪贴板条目")
        XCTAssertEqual(TagGroupMetaStore.removeTag("Tgt", in: clips).count, clips.count)
    }

    func testCollectTagStatsOrderAndUnusedTags() {
        let clips = [clip("a", ["#链接", "工作", "github"]), clip("b", ["#GitHub", "#链接"]), clip("c", ["工作", " ", ""])]
        let stats = TagGroupMetaStore.collectTagStats(from: clips)
        XCTAssertEqual(stats.map { $0.tag }, ["github", "工作", "#链接"], "同计数按名称升序；不同写法合并并保留首次写法；空白标签丢弃")
        XCTAssertEqual(stats.map { $0.count }, [2, 2, 2])
        XCTAssertEqual(TagGroupMetaStore.collectTagStats(from: [clip("x", ["工作", "#链接"])]).map { $0.tag }, ["工作", "#链接"], "同计数按去 # 的名称升序")
        XCTAssertEqual(TagGroupMetaStore.collectTagStats(from: [clip("y", ["#链接", "工作"]), clip("z", ["#链接"])]).map { $0.tag }, ["#链接", "工作"], "计数降序优先于名称")
        XCTAssertEqual(TagGroupMetaStore.unusedTags(customTags: ["工作", "GitHub", "无用", "无用", ""], clips: clips), ["无用"], "零引用按传入顺序去重；#GitHub / github 视为已引用")
        XCTAssertTrue(TagGroupMetaStore.unusedTags(customTags: [], clips: clips).isEmpty)
    }

    // MARK: - 漏斗规则辅助

    func testTrialHitCountsIgnoreEnablementAndMoveRuleStaysInLayer() {
        let rules = [
            FunnelRule(id: "t.link", name: "链接", layer: .format, condition: FunnelCondition(contentKinds: [.link]), addTags: ["#链接"]),
            FunnelRule(id: "t.kw", name: "发票", layer: .custom, enabled: false, condition: FunnelCondition(keywords: ["发票"]), addTags: ["#发票"]),
        ]
        let clips = [clip("a", [], content: "https://github.com"), clip("b", [], content: "报销发票 PDF"), clip("c", [])]
        XCTAssertEqual(TagGroupMetaStore.trialHitCounts(rules, clips: clips), ["t.link": 1, "t.kw": 1], "按条件试匹配；禁用规则也计入潜在命中")
        XCTAssertTrue(TagGroupMetaStore.trialHitCounts([], clips: clips).isEmpty)

        let builtIn = TagGroupFunnelEngine.builtInRules
        let moved = TagGroupMetaStore.moveRule("builtin.text", by: -1, in: builtIn)
        let ids = TagGroupFunnelEngine.ordered(moved).map(\.id)
        XCTAssertEqual(ids.count, builtIn.count, "移动不增删规则")
        XCTAssertEqual(moved.map(\.layer), builtIn.map(\.layer), "移动不改层级与数组位置，只改优先级")
        XCTAssertLessThan(ids.firstIndex(of: "builtin.text")!, ids.firstIndex(of: "builtin.code")!, "上移后普通文本排在代码之前")
        XCTAssertEqual(TagGroupMetaStore.moveRule("builtin.security", by: -1, in: builtIn), builtIn, "已在层首再上移原样返回")
        XCTAssertEqual(TagGroupMetaStore.moveRule("missing", by: 1, in: builtIn), builtIn, "不存在的 id 原样返回")
    }
}
