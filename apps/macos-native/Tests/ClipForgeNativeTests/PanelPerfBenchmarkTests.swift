import XCTest
import AppKit
@testable import ClipForgeNative

/// 面板性能与顶栏隐藏回归基准单测：覆盖扩展槽保留、定位几何、OpenTargets 快筛、列表过滤与轮询节拍。
final class PanelPerfBenchmarkTests: XCTestCase {
    private func makeClip(
        _ id: String,
        content: String,
        kind: String = "TEXT",
        url: String? = nil,
        filePaths: [String] = []
    ) -> ClipItem {
        ClipItem(
            id: id,
            kind: kind,
            groupID: nil,
            app: "Notes",
            time: "刚刚",
            isFavorite: false,
            title: "条目 \(id)",
            content: content,
            sense: nil,
            fields: [],
            diffAfter: "",
            url: url,
            filePaths: filePaths
        )
    }

    /// 隐藏右上角扩展按钮只是 UI 传空数组，全部 4 个槽位定义必须完整保留。
    func testFloatingExtensionSlotsRetainedWhenHidden() {
        XCTAssertEqual(FloatingExtensionSlot.defaults.count, 4)
        XCTAssertEqual(FloatingBarFlags.showsTopBarExtensions, false)
        _ = FloatingActionBarView(query: .constant(""), extensions: [], onSubmit: {})
    }

    /// 验证剪贴板轮询间隔处于低唤醒省电区间（0.25...0.5s），且 `pollNow()` 可安全幂等调用。
    func testClipboardWatcherTimerIntervalAndImmediatePoll() {
        XCTAssertGreaterThanOrEqual(ClipboardWatcher.defaultPollInterval, 0.25)
        XCTAssertLessThanOrEqual(ClipboardWatcher.defaultPollInterval, 0.50)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        var captured: [String] = []
        let watcher = ClipboardWatcher(pasteboard: pb, interval: 3600)
        watcher.settingsProvider = { ClipboardWatcherSettings() }
        watcher.frontmostAppProvider = { ("com.test.bench", "BenchApp") }
        watcher.onChange = { captured.append($0.content) }

        pb.clearContents()
        pb.setString("perf-check", forType: .string)
        watcher.pollNow()
        watcher.pollNow()
        XCTAssertEqual(captured, ["perf-check"])
    }

    /// 10,000 次主面板与悬浮条几何定位必须在 250ms 内完成（零重分配风暴）。
    func testHotPathComputeSpotlightBarFramePerformance() {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mouse = CGPoint(x: 720, y: 450)
        let start = CFAbsoluteTimeGetCurrent()
        var checksum: CGFloat = 0
        for i in 0..<10_000 {
            let shifted = CGPoint(x: mouse.x + CGFloat(i % 20), y: mouse.y)
            let origin = computeMainPanelOrigin(
                placement: .followMouse,
                mouseLocation: shifted,
                visibleFrame: visible,
                panelSize: DesignTokens.mainSize,
                lastOrigin: nil
            )
            let placement = computeSpotlightBarFrame(
                main: NSRect(origin: origin, size: DesignTokens.mainSize),
                visible: visible,
                height: FloatingBarStyle.height,
                gap: FloatingBarStyle.gap
            )
            checksum += placement.frame.minY
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertGreaterThan(checksum, 0)
        XCTAssertLessThan(elapsedMs, 250, "几何定位 10k 次耗时过长：\(elapsedMs)ms")
    }

    /// 300 条混合内容 `OpenTargets.subject(for:)` 正确性与耗时断言（< 200ms）。
    func testOpenTargetsSubjectFastPathPerformance() {
        let plain = (0..<200).map { makeClip("t\($0)", content: "普通剪贴板文本内容 第\($0)条 无任何链接") }
        let urls = (0..<50).map { makeClip("u\($0)", content: "https://example.com/item/\($0)", kind: "LINK") }
        let paths = (0..<50).map { makeClip("p\($0)", content: "/tmp/file-\($0).txt", kind: "FILE", filePaths: ["/tmp/file-\($0).txt"]) }
        let all = plain + urls + paths

        let start = CFAbsoluteTimeGetCurrent()
        var urlHits = 0
        var pathHits = 0
        var nilHits = 0
        for clip in all {
            switch OpenTargets.subject(for: clip) {
            case .url: urlHits += 1
            case .path: pathHits += 1
            case nil: nilHits += 1
            }
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertEqual(nilHits, 200)
        XCTAssertEqual(urlHits, 50)
        XCTAssertEqual(pathHits, 50)
        XCTAssertLessThan(elapsedMs, 200, "OpenTargets 300 条耗时过长：\(elapsedMs)ms")
    }

    /// 300 条列表搜索缓存命中、关键词过滤与 `SpotlightTagBar.menuSections` 性能断言（均 < 250ms）。
    func testFilteredClipsSearchAndTagMenuPerformance() {
        let clips = (0..<300).map {
            makeClip("c\($0)", content: "第\($0)条 SwiftUI 性能调优内容 token=\($0)")
        }
        let model = AppModel(core: InMemoryCoreStore(clips: clips, groups: [], notes: [], gateways: []))

        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<50 {
            XCTAssertFalse(model.filteredClips.isEmpty)
        }
        model.query = "token=299"
        let matched = model.filteredClips
        XCTAssertEqual(matched.count, 1)
        model.query = ""
        _ = model.filteredClips
        for _ in 0..<100 {
            _ = SpotlightTagBar.menuSections(templates: model.promptTemplates, contentKind: .text)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertLessThan(elapsedMs, 250, "搜索与菜单分组计算耗时过长：\(elapsedMs)ms")
    }
}
