import XCTest
@testable import ClipForgeNative

final class PagingAndShortcutTests: XCTestCase {
    private func makeClip(_ id: String, favorite: Bool = false, groupID: String? = nil) -> ClipItem {
        ClipItem(
            id: id,
            kind: "TEXT",
            groupID: groupID,
            app: "Test",
            time: "刚刚",
            isFavorite: favorite,
            title: "标题 \(id)",
            content: "正文 \(id)",
            sense: nil,
            fields: [],
            diffAfter: ""
        )
    }

    // MARK: - 快捷键预设

    func testHotKeyPresetDefaultsAndRoundTrip() {
        XCTAssertEqual(HotKeyPreset.defaultPreset, .controlV)
        let suite = "cf.hotkey.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(HotKeyPreset.load(from: defaults), .controlV)
        for preset in HotKeyPreset.allCases {
            preset.save(to: defaults)
            XCTAssertEqual(HotKeyPreset.load(from: defaults), preset)
            XCTAssertEqual(HotKeyPreset(rawValue: preset.rawValue), preset)
        }
        defaults.set("unknown", forKey: HotKeyPreset.defaultsKey)
        XCTAssertEqual(HotKeyPreset.load(from: defaults), .controlV)
    }

    // MARK: - 应用图标缓存

    func testAppIconCacheFallsBackAndCachesUnknownApp() {
        let cache = AppIconCache()
        let unknown = "ClipForgeMissingApp-\(UUID().uuidString)"
        let first = cache.icon(for: unknown)
        XCTAssertEqual(first.size.width, 18, accuracy: 0.5)
        XCTAssertEqual(first.size.height, 18, accuracy: 0.5)
        XCTAssertNotNil(cache.cachedIcon(for: unknown))
        let second = cache.icon(for: unknown)
        XCTAssertTrue(first === second, "缓存命中应返回同一个 NSImage 实例")
    }

    // MARK: - 分组条不自动塞入 #tag

    func testFilterBarContainsOnlyAllFavoriteAndUserGroups() {
        let model = AppModel(core: InMemoryCoreStore())
        model.setTags(["发票", "代码"], clipID: "2")
        let expected = ["all", "fav"] + model.groups.map(\.id)
        XCTAssertEqual(model.filterIDs, expected)
        XCTAssertFalse(model.filterIDs.contains { $0.hasPrefix("tag:") })
        XCTAssertEqual(model.groupIDForShortcutNumber(1), "all")
        XCTAssertEqual(model.groupIDForShortcutNumber(2), "fav")
        XCTAssertEqual(model.groupIDForShortcutNumber(3), model.groups.first?.id)
        XCTAssertNil(model.groupIDForShortcutNumber(9))
    }

    // MARK: - 分页边界与当前页 ⌘1–9 映射

    func testPagingBoundariesAndCurrentPageShortcutMapping() {
        let clips = (1...45).map { makeClip(String(format: "c%02d", $0)) }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: []))
        XCTAssertEqual(model.totalClips, 45)
        XCTAssertEqual(model.totalPages, 3)
        XCTAssertEqual(model.currentPage, 0)
        XCTAssertEqual(model.filteredClips.count, 20)
        XCTAssertEqual(model.clipForShortcutNumber("1")?.id, "c01")
        XCTAssertEqual(model.clipForShortcutNumber("9")?.id, "c09")

        model.prevPage()
        XCTAssertEqual(model.currentPage, 0)
        model.nextPage()
        XCTAssertEqual(model.currentPage, 1)
        XCTAssertEqual(model.clipForShortcutNumber("1")?.id, "c21")
        XCTAssertEqual(model.clipForShortcutNumber("9")?.id, "c29")
        model.nextPage()
        XCTAssertEqual(model.currentPage, 2)
        XCTAssertEqual(model.filteredClips.count, 5)
        model.nextPage()
        XCTAssertEqual(model.currentPage, 2)
        model.goToPage(99)
        XCTAssertEqual(model.currentPage, 2)
        model.goToPage(-5)
        XCTAssertEqual(model.currentPage, 0)
    }

    // MARK: - 主面板唤起重置与边界连续翻页

    func testResetForMainShowAnchorsFirstClipAndClearsMultiSelect() {
        let clips = (1...45).map { makeClip(String(format: "c%02d", $0)) }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: []))
        model.nextPage()
        model.toggleSelection(id: "c22")
        model.selectClip("c25", openCompanion: false)
        XCTAssertEqual(model.currentPage, 1)
        XCTAssertFalse(model.selectedClipIDs.isEmpty)

        model.resetForMainShow()
        XCTAssertEqual(model.currentPage, 0)
        XCTAssertEqual(model.selectedClipID, "c01")
        XCTAssertTrue(model.selectedClipIDs.isEmpty)
        XCTAssertNil(model.lastSelectionAnchorID)

        model.selectClip("c05", openCompanion: false)
        model.resetForMainShow()
        XCTAssertEqual(model.currentPage, 0)
        XCTAssertEqual(model.selectedClipID, "c01")
    }

    func testMoveSelectionAtPageEndPagesForwardAndAnchorsFirst() {
        let clips = (1...45).map { makeClip(String(format: "c%02d", $0)) }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: []))
        model.selectClip("c20", openCompanion: false)

        model.moveSelection(1)
        XCTAssertEqual(model.currentPage, 1)
        XCTAssertEqual(model.selectedClipID, "c21")
        XCTAssertEqual(model.clipForShortcutNumber("1")?.id, "c21")
        XCTAssertEqual(model.clipForShortcutNumber("9")?.id, "c29")

        model.nextPage()
        XCTAssertEqual(model.currentPage, 2)
        XCTAssertEqual(model.selectedClipID, "c41")
        XCTAssertEqual(model.clipForShortcutNumber("1")?.id, "c41")
        XCTAssertEqual(model.clipForShortcutNumber("5")?.id, "c45")
        XCTAssertNil(model.clipForShortcutNumber("6"))
    }

    func testMoveSelectionAtPageStartPagesBackAndAnchorsFirst() {
        let clips = (1...45).map { makeClip(String(format: "c%02d", $0)) }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: []))
        model.goToPage(1)
        XCTAssertEqual(model.currentPage, 1)
        XCTAssertEqual(model.selectedClipID, "c21")

        model.moveSelection(-1)
        XCTAssertEqual(model.currentPage, 0)
        XCTAssertEqual(model.selectedClipID, "c01")
        XCTAssertEqual(model.clipForShortcutNumber("1")?.id, "c01")
    }

    /// 首条按 ↑ / 末页末条按 ↓ 稳稳停住，不再隐身回绕到另一端（中间页仍正常翻页衔接，见上方两例）。
    func testMoveSelectionStaysAtFirstAndLastRowWithoutWrapping() {
        let clips = (1...25).map { makeClip(String(format: "c%02d", $0)) }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: []))
        model.selectClip("c01", openCompanion: false)

        model.moveSelection(-1)
        XCTAssertEqual(model.currentPage, 0)
        XCTAssertEqual(model.selectedClipID, "c01")

        model.goToPage(1)
        model.selectClip("c25", openCompanion: false)
        model.moveSelection(1)
        XCTAssertEqual(model.currentPage, 1)
        XCTAssertEqual(model.selectedClipID, "c25")
    }

    // MARK: - searchGeneration 与全局搜索不清空分组

    func testSearchGenerationAndGlobalSearchKeepsGroupFilter() {
        let store = InMemoryCoreStore(
            clips: [makeClip("fav", favorite: true), makeClip("other")],
            groups: []
        )
        let model = AppModel(core: store)
        model.setGroupFilter("fav")
        let initial = model.searchGeneration
        model.query = "正文"
        XCTAssertEqual(model.groupFilter, "fav", "搜索不得清空当前分组")
        XCTAssertGreaterThan(model.searchGeneration, initial)
        let stale = model.searchGeneration
        model.query = "正文 other"
        XCTAssertGreaterThan(model.searchGeneration, stale)
        XCTAssertFalse(model.isCurrentSearchGeneration(stale))
        XCTAssertTrue(model.isCurrentSearchGeneration(model.searchGeneration))

        model.query = "正文"
        XCTAssertEqual(model.filteredClips.map(\.id), ["fav", "other"], "全局搜索保留非当前分组结果且收藏优先")
    }
}
