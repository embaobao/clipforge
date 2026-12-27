import XCTest
@testable import ClipForgeNative

/// 洞察视图纯展示逻辑单测：进度总结来源选取（多选优先于全量 / 空列表安全）、时间窗选项、重复片段原文回溯、敏感跳过文案与占比防除零。
final class ClipInsightsViewLogicTests: XCTestCase {
    private func clip(_ id: String, _ content: String, app: String = "Cursor") -> ClipItem {
        ClipItem(id: id, kind: "TEXT", groupID: nil, app: app, time: "", isFavorite: false, title: "", content: content, sense: nil, fields: [], diffAfter: "")
    }

    // MARK: - 进度总结来源

    func testProgressSourcePrefersSelectionAndFallsBackToAll() {
        let all = [clip("1", "a"), clip("2", "b"), clip("3", "c")]
        let picked = [clip("2", "b")]
        let selected = ClipInsightsLogic.progressSource(selected: picked, all: all, window: .selected)
        XCTAssertEqual(selected.clips.map(\.id), ["2"], "多选非空时优先于全量")
        XCTAssertEqual(selected.windowTitle, "当前多选（1 条）")
        for window in [InsightTimeWindow.last2Hours, .today, .last3Days, .last7Days] {
            let source = ClipInsightsLogic.progressSource(selected: picked, all: all, window: window)
            XCTAssertEqual(source.clips.map(\.id), ["1", "2", "3"], "时间窗一律取全部已加载")
            XCTAssertEqual(source.windowTitle, "\(window.title)（3 条）")
        }
        let fallback = ClipInsightsLogic.progressSource(selected: [], all: all, window: .selected)
        XCTAssertEqual(fallback.clips.map(\.id), ["1", "2", "3"], "多选为空时回退全量")
        XCTAssertEqual(fallback.windowTitle, "全部已加载（3 条）")
    }

    func testProgressSourceHandlesEmptyClipsSafely() {
        let source = ClipInsightsLogic.progressSource(selected: [], all: [], window: .today)
        XCTAssertTrue(source.clips.isEmpty)
        XCTAssertEqual(source.windowTitle, "今天（0 条）")
        let built = ClipInsightsEngine.buildProgressSummaryPrompt(clips: source.clips, windowTitle: source.windowTitle)
        XCTAssertEqual(built.skippedSensitive, 0)
        XCTAssertTrue(built.prompt.contains("【时间窗】今天（0 条）") && built.prompt.contains("没有可用的剪贴板片段"), "空列表仍产出安全提示词")
    }

    func testWindowsHideCurrentSelectionWhenNothingSelected() {
        XCTAssertEqual(ClipInsightsLogic.windows(hasSelection: false), [.last2Hours, .today, .last3Days, .last7Days])
        XCTAssertEqual(ClipInsightsLogic.windows(hasSelection: true), InsightTimeWindow.allCases)
    }

    // MARK: - 重复片段沉淀

    func testOriginalContentRecoversFullSnippetBehindTruncatedPreview() {
        let long = String(repeating: "请把下面的需求整理成任务清单。", count: 20)
        let clips = [clip("1", "git status"), clip("2", long)]
        let preview = SmartActions.inputPreview(for: long)
        XCTAssertTrue(preview.hasSuffix("…"), "长文预览应被截断")
        XCTAssertEqual(ClipInsightsLogic.originalContent(for: preview, in: clips), long, "沉淀提示词必须拿到完整原文")
        XCTAssertEqual(ClipInsightsLogic.originalContent(for: "git status", in: clips), "git status")
        XCTAssertEqual(ClipInsightsLogic.originalContent(for: "不存在的片段", in: clips), "不存在的片段", "回溯不到时退回预览")
    }

    // MARK: - 文案与占比

    func testSensitiveSkipTextAndShareGuardZeroDivision() {
        XCTAssertEqual(ClipInsightsLogic.sensitiveSkipText(3), "已自动跳过 3 条敏感记录")
        XCTAssertEqual(ClipInsightsLogic.sensitiveSkipText(0), "未发现敏感记录")
        XCTAssertEqual(ClipInsightsLogic.share(7, of: 0), 0, "分母为 0 不得除零")
        XCTAssertEqual(ClipInsightsLogic.share(0, of: 0), 0)
        XCTAssertEqual(ClipInsightsLogic.share(1, of: 4), 0.25)
        XCTAssertEqual(ClipInsightsLogic.share(12, of: 10), 1, "超过分母时钳制到 1")
    }
}
