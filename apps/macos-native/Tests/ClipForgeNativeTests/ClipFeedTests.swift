import XCTest
@testable import ClipForgeNative

/// `ClipFeedState` 滚动懒加载状态机：单飞锁、id 去重追加、代际号隔离、置顶合并 offset 同步、空页收敛与上限截断。
final class ClipFeedTests: XCTestCase {
    private func makeClip(_ id: String, favorite: Bool = false) -> ClipItem {
        ClipItem(
            id: id, kind: "TEXT", groupID: nil, app: "T", time: "", isFavorite: favorite,
            title: id, content: id, sense: nil, fields: [], diffAfter: ""
        )
    }

    private func clips(_ ids: [String]) -> [ClipItem] {
        ids.map { makeClip($0) }
    }

    /// 首页已落地：每页 2 条、窗口 [a, b]、库内共 6 条。
    private func makeFeed(maxItems: Int = 10) -> (feed: ClipFeedState, generation: UInt64) {
        var feed = ClipFeedState(pageSize: 2, maxItems: maxItems)
        let generation = feed.beginReset()
        XCTAssertTrue(feed.applyFirstPage(clips(["a", "b"]), total: 6, generation: generation))
        return (feed, generation)
    }

    // MARK: - 单飞锁

    func testBeginLoadMoreIsSingleFlight() throws {
        var (feed, generation) = makeFeed()
        let request = try XCTUnwrap(feed.beginLoadMore())
        XCTAssertEqual(request.offset, 2)
        XCTAssertEqual(request.limit, 2)
        XCTAssertEqual(request.generation, generation)
        XCTAssertTrue(feed.isLoadingMore)
        XCTAssertNil(feed.beginLoadMore(), "滚动到底连发触发只放行一次")

        XCTAssertEqual(feed.appendPage(clips(["c", "d"]), total: 6, generation: generation), 2)
        XCTAssertFalse(feed.isLoadingMore)
        XCTAssertEqual(feed.items.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(feed.nextOffset, 4)

        // 失败同样解锁；加载到库内末尾后不再触发
        let retry = try XCTUnwrap(feed.beginLoadMore())
        feed.failLoadMore(generation: retry.generation)
        XCTAssertFalse(feed.isLoadingMore)
        let last = try XCTUnwrap(feed.beginLoadMore())
        feed.appendPage(clips(["e", "f"]), total: 6, generation: last.generation)
        XCTAssertFalse(feed.hasMore)
        XCTAssertNil(feed.beginLoadMore())
    }

    // MARK: - 按 id 去重追加

    func testAppendPageDedupesAndKeepsExistingRowsInOrder() throws {
        var (feed, _) = makeFeed()
        let existing = feed.items
        let request = try XCTUnwrap(feed.beginLoadMore())
        XCTAssertEqual(feed.appendPage(clips(["b", "c", "c", "d"]), total: 9, generation: request.generation), 2)
        XCTAssertEqual(feed.items, existing + clips(["c", "d"]), "已有行原样保留在前，新行只追加到底部")
        XCTAssertEqual(feed.nextOffset, 6, "offset 按页大小推进，非空页必有进展")
        XCTAssertEqual(feed.total, 9)
    }

    // MARK: - 代际号隔离

    func testStaleGenerationCallbacksAreDropped() throws {
        var (feed, stale) = makeFeed()
        let inFlight = try XCTUnwrap(feed.beginLoadMore())
        let current = feed.beginReset()
        XCTAssertEqual(feed.items.map(\.id), ["a", "b"], "新首批未回来前保留旧列表，避免白屏")
        XCTAssertNil(feed.beginLoadMore(), "新代际首批落地前不得按旧 offset 追加")

        XCTAssertFalse(feed.applyFirstPage(clips(["x"]), total: 1, generation: stale))
        XCTAssertEqual(feed.appendPage(clips(["c"]), total: 6, generation: inFlight.generation), 0)
        XCTAssertEqual(feed.items.map(\.id), ["a", "b"], "旧代际回调不得覆盖新列表")
        XCTAssertFalse(feed.isLoadingMore)

        XCTAssertTrue(feed.applyFirstPage(clips(["y", "z"]), total: 3, generation: current))
        XCTAssertEqual(feed.items.map(\.id), ["y", "z"])
        XCTAssertEqual(feed.nextOffset, 2)
        let locked = try XCTUnwrap(feed.beginLoadMore())
        feed.failLoadMore(generation: stale)
        XCTAssertTrue(feed.isLoadingMore, "旧代际失败回调不得误解锁新代际的在途请求")
        feed.failLoadMore(generation: locked.generation)
        XCTAssertFalse(feed.isLoadingMore)
    }

    // MARK: - 置顶合并

    func testMergeTopSyncsOffsetWithoutInflatingOnDuplicate() {
        var feed = ClipFeedState(pageSize: 3, maxItems: 6)
        XCTAssertTrue(feed.applyFirstPage(clips(["a", "b", "c"]), total: 5, generation: feed.generation))

        feed.mergeTop(makeClip("n"), isNewInsert: true)
        XCTAssertEqual(feed.items.map(\.id), ["n", "a", "b", "c"], "新条目置顶且不清空已加载历史")
        XCTAssertEqual(feed.total, 6)
        XCTAssertEqual(feed.nextOffset, 4, "窗口多覆盖一行，拉取起点同步后移，不再跳过 / 重复")

        feed.mergeTop(makeClip("b"), isNewInsert: false)
        XCTAssertEqual(feed.items.map(\.id), ["b", "n", "a", "c"], "重复内容仅挪到 index 0")
        XCTAssertEqual(feed.total, 6, "重复内容挪顶不虚增 total")
        XCTAssertEqual(feed.nextOffset, 4, "重复内容挪顶不虚增 offset")
        feed.mergeTop(makeClip("b"), isNewInsert: true)
        XCTAssertEqual(feed.total, 6)

        feed.mergeTop(makeClip("z"), isNewInsert: false)
        XCTAssertEqual(feed.items.map(\.id), ["z", "b", "n", "a", "c"], "窗口外的旧条目挪顶同样后移起点")
        XCTAssertEqual(feed.total, 6)
        XCTAssertEqual(feed.nextOffset, 5)

        feed.mergeTop(makeClip("m"), isNewInsert: true)
        feed.mergeTop(makeClip("k"), isNewInsert: true)
        XCTAssertEqual(feed.items.map(\.id), ["k", "m", "z", "b", "n", "a"], "保持 maxItems 上限")
        XCTAssertEqual(feed.total, 8)
        XCTAssertEqual(feed.nextOffset, 6, "窗口已满时起点不越过 maxItems")
    }

    // MARK: - 空页收敛与上限截断

    func testEmptyPageConvergesHasMore() throws {
        var (feed, _) = makeFeed()
        XCTAssertTrue(feed.hasMore, "服务端 total 虚高时仍会触发一次追加")
        let request = try XCTUnwrap(feed.beginLoadMore())
        XCTAssertEqual(feed.appendPage([], total: 100, generation: request.generation), 0)
        XCTAssertEqual(feed.total, 2, "空页把 total 收敛到 nextOffset")
        XCTAssertEqual(feed.nextOffset, 2)
        XCTAssertFalse(feed.hasMore, "到底后不再反复触发，防死循环")
        XCTAssertFalse(feed.isLoadingMore)
        XCTAssertNil(feed.beginLoadMore())
    }

    func testMaxItemsCapsWindow() throws {
        var (feed, _) = makeFeed(maxItems: 3)
        let request = try XCTUnwrap(feed.beginLoadMore())
        XCTAssertEqual(feed.appendPage(clips(["c", "d"]), total: 10, generation: request.generation), 1, "超出上限的行被截断")
        XCTAssertEqual(feed.items.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(feed.nextOffset, 4)
        XCTAssertFalse(feed.hasMore, "窗口到达 maxItems 后停止加载")
        XCTAssertNil(feed.beginLoadMore())
    }

    // MARK: - 删除与原地更新

    func testRemoveAndReplaceKeepScrollOrder() {
        var (feed, _) = makeFeed()
        feed.remove(id: "b")
        XCTAssertEqual(feed.items.map(\.id), ["a"])
        XCTAssertEqual(feed.total, 5)
        XCTAssertEqual(feed.nextOffset, 1, "删除后拉取起点同步前移，不跳过紧随其后的行")
        feed.remove(id: "zz")
        XCTAssertEqual(feed.total, 5, "不在窗口内的删除不影响状态")

        feed.replace(makeClip("a", favorite: true))
        XCTAssertEqual(feed.items.map(\.id), ["a"])
        XCTAssertTrue(feed.items[0].isFavorite)
        XCTAssertEqual(feed.nextOffset, 1)
        feed.replace(makeClip("nope"))
        XCTAssertEqual(feed.items.map(\.id), ["a"], "不在窗口内的更新不插入、不打乱顺序")
    }
}
