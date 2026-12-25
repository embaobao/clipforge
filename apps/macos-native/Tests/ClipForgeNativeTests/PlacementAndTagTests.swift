import XCTest
@testable import ClipForgeNative

final class PlacementAndTagTests: XCTestCase {
    private let panelSize = CGSize(width: 448, height: 560)
    private let primary = CGRect(x: 0, y: 0, width: 1600, height: 900)

    private func origin(
        _ placement: PanelPlacement,
        mouse: CGPoint = .zero,
        visible: CGRect? = nil,
        last: CGPoint? = nil
    ) -> CGPoint {
        computeMainPanelOrigin(
            placement: placement,
            mouseLocation: mouse,
            visibleFrame: visible ?? primary,
            panelSize: panelSize,
            lastOrigin: last
        )
    }

    // MARK: - 主面板唤起位置

    func testFollowMouseCentersNearCursorWithOffset() {
        let point = origin(.followMouse, mouse: CGPoint(x: 800, y: 700))
        XCTAssertEqual(point.x, 800 - 448 * 0.45, accuracy: 0.001)
        XCTAssertEqual(point.y, 700 - 560 + 28, accuracy: 0.001)
        XCTAssertTrue(primary.contains(CGRect(origin: point, size: panelSize)))
    }

    func testFollowMouseClampsToScreenMargins() {
        let topRight = origin(.followMouse, mouse: CGPoint(x: 1580, y: 890))
        XCTAssertEqual(topRight.x, primary.maxX - panelSize.width - 12, accuracy: 0.001)
        XCTAssertEqual(topRight.y, primary.maxY - panelSize.height - 12, accuracy: 0.001)
        let bottomLeft = origin(.followMouse, mouse: CGPoint(x: 10, y: 50))
        XCTAssertEqual(bottomLeft, CGPoint(x: 12, y: 12))
    }

    func testFollowMouseAndCenterUseMouseScreenOnMultiDisplay() {
        let secondary = CGRect(x: 1600, y: 0, width: 1920, height: 1080)
        let mouse = CGPoint(x: 2000, y: 600)
        let follow = origin(.followMouse, mouse: mouse, visible: secondary)
        XCTAssertEqual(follow.x, 2000 - 448 * 0.45, accuracy: 0.001)
        XCTAssertEqual(follow.y, 600 - 560 + 28, accuracy: 0.001)
        XCTAssertTrue(secondary.contains(CGRect(origin: follow, size: panelSize)))
        let centered = origin(.center, visible: secondary)
        XCTAssertEqual(centered.x, secondary.midX - panelSize.width / 2, accuracy: 0.001)
        XCTAssertTrue(secondary.contains(CGRect(origin: centered, size: panelSize)))
    }

    func testCenterIsHorizontallyCenteredAndSlightlyHigh() {
        let point = origin(.center, mouse: CGPoint(x: 10, y: 10))
        XCTAssertEqual(point.x, primary.midX - panelSize.width / 2, accuracy: 0.001)
        XCTAssertGreaterThan(point.y + panelSize.height / 2, primary.midY)
        XCTAssertLessThanOrEqual(point.y + panelSize.height, primary.maxY - 12)
    }

    func testRememberRestoresAndClampsLastOrigin() {
        XCTAssertEqual(origin(.remember, last: CGPoint(x: 120, y: 160)), CGPoint(x: 120, y: 160))
        XCTAssertEqual(
            origin(.remember, last: CGPoint(x: -500, y: 9999)),
            CGPoint(x: 12, y: primary.maxY - panelSize.height - 12)
        )
        let fallback = origin(.remember, last: nil)
        XCTAssertEqual(fallback.x, primary.midX - panelSize.width / 2, accuracy: 0.001)
    }

    // MARK: - #tag 解析与筛选

    func testSearchQueryParsesSpecialTagsAndKeywords() {
        let favoriteCode = ClipSearchQuery.parse("#收藏 #代码 周报")
        XCTAssertTrue(favoriteCode.favoriteOnly)
        XCTAssertEqual(favoriteCode.kind, "code")
        XCTAssertEqual(favoriteCode.text, "周报")
        let customTag = ClipSearchQuery.parse("#发票 报销")
        XCTAssertEqual(customTag.tag, "发票")
        XCTAssertEqual(customTag.text, "报销")
        XCTAssertFalse(customTag.favoriteOnly)
        XCTAssertEqual(ClipSearchQuery.parse("#链接").kind, "link")
    }

    func testSearchQueryMatchesClip() {
        let clip = ClipItem(
            id: "t1", kind: "CODE", groupID: nil, app: "Cursor", time: "刚刚",
            isFavorite: true, title: "格式化脚本", content: "func render() {}",
            sense: nil, fields: [], diffAfter: "", tags: ["发票"], isSensitive: false, url: nil
        )
        XCTAssertTrue(ClipSearchQuery.parse("#收藏 #代码 #发票").matches(clip))
        XCTAssertTrue(ClipSearchQuery.parse("#发票 格式化").matches(clip))
        XCTAssertFalse(ClipSearchQuery.parse("#文本").matches(clip))
        XCTAssertFalse(ClipSearchQuery.parse("#链接").matches(clip))
        XCTAssertFalse(ClipSearchQuery.parse("不存在的关键词").matches(clip))
    }

    func testModelFiltersByTagAndFavoriteQuery() {
        let model = AppModel(core: InMemoryCoreStore())
        model.setTags(["发票"], clipID: "2")
        model.query = "#发票"
        XCTAssertEqual(model.filteredClips.map(\.id), ["2"])
        model.query = "#收藏"
        let favorites = model.filteredClips
        XCTAssertFalse(favorites.isEmpty)
        XCTAssertTrue(favorites.allSatisfy(\.isFavorite))
        XCTAssertNil(favorites.first(where: { $0.id == "2" }))
        model.setGroupFilter("fav")
        XCTAssertEqual(model.filteredClips.map(\.id), favorites.map(\.id))
    }

    // MARK: - Companion 默认关闭 / 剪贴板分类

    func testCompanionStartsClosedAndCollapsesBeforeNextShow() {
        let model = AppModel(core: InMemoryCoreStore())
        XCTAssertFalse(model.companionOpen)
        model.selectClip("1", openCompanion: false)
        XCTAssertFalse(model.companionOpen)
        model.companionOpen = true
        model.collapseCompanionForNextShow()
        XCTAssertFalse(model.companionOpen)
        model.pinnedRef = true
        model.companionOpen = true
        model.collapseCompanionForNextShow()
        XCTAssertTrue(model.companionOpen)
    }

    func testClipboardKindClassifiesCommonPayloads() {
        XCTAssertEqual(ClipboardKind.classify(content: "https://clipforge.dev", isURL: true), "link")
        XCTAssertEqual(ClipboardKind.classify(content: #"{"a":1}"#, isURL: false), "json")
        XCTAssertEqual(ClipboardKind.classify(content: "# 标题\n正文", isURL: false), "md")
        XCTAssertEqual(ClipboardKind.classify(content: "func main() {\n}\n", isURL: false), "code")
        XCTAssertEqual(ClipboardKind.classify(content: "普通文本", isURL: false), "text")
        XCTAssertTrue(ClipboardKind.isSensitive("Authorization: Bearer abc.def"))
        XCTAssertFalse(ClipboardKind.isSensitive("普通文本"))
    }

    func testClipboardWatcherSkipsSelfWrites() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("cf.watcher.test.\(UUID().uuidString)"))
        var captured: [String] = []
        let watcher = ClipboardWatcher(pasteboard: pasteboard)
        watcher.onChange = { captured.append($0.content) }
        pasteboard.clearContents()
        pasteboard.setString("user-copy-1", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured, ["user-copy-1"])
        pasteboard.clearContents()
        pasteboard.setString("self-write", forType: .string)
        watcher.markSelfWrite()
        watcher.poll()
        XCTAssertEqual(captured, ["user-copy-1"])
        watcher.markSelfWrite()
        pasteboard.clearContents()
        pasteboard.setString("self-write-before", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured, ["user-copy-1"])
        pasteboard.clearContents()
        pasteboard.setString("user-copy-2", forType: .string)
        watcher.poll()
        XCTAssertEqual(captured, ["user-copy-1", "user-copy-2"])
    }
}
