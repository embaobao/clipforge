import XCTest
import AppKit
@testable import ClipForgeNative

/// 智能内容识别、前后脱敏、链接清洗、生成版本栈与剪贴板即时轮询单测。
final class SmartActionsAndDraftTests: XCTestCase {
    private let longToken = "sk-" + "p1234567890" + "cdef"
    private let labeledSecret = "abcd" + "1234" + "efgh"

    // MARK: - 内容细分类别

    func testSmartActionsDetectKindCoversAllCategories() {
        XCTAssertEqual(SmartActions.detectKind(longToken), .secretToken)
        XCTAssertEqual(SmartActions.detectKind("Authorization: Bearer " + String(repeating: "b", count: 12)), .secretToken)
        XCTAssertEqual(SmartActions.detectKind("token: " + labeledSecret), .secretToken)
        XCTAssertEqual(
            SmartActions.detectKind("Exception Type: EXC_BREAKPOINT (SIGTRAP)\n  at main.swift:12"),
            .errorLog
        )
        XCTAssertEqual(SmartActions.detectKind("HTTP 500 Internal Server Error"), .errorLog)
        XCTAssertEqual(SmartActions.detectKind(#"{"name":"clipforge","count":2}"#), .json)
        XCTAssertEqual(SmartActions.detectKind("func main() {\n  let x = 1\n}\n"), .code)
        XCTAssertEqual(SmartActions.detectKind("https://example.com/a?utm_source=x"), .link)
        XCTAssertEqual(SmartActions.detectKind("请帮我写一个简洁专业的周报，突出量化成果"), .prompt)
        XCTAssertEqual(SmartActions.detectKind("今天天气不错，适合散步。"), .text)
        XCTAssertEqual(SmartActions.detectKind("图片 1200×800", hasImage: true), .image)
    }

    // MARK: - 前后脱敏预览

    func testMaskEdgesMasksLongShortAndMultilineSecrets() {
        XCTAssertEqual(SmartActions.maskEdges(longToken), "sk-p••••cdef")
        XCTAssertEqual(SmartActions.maskEdges("sk-1234"), "sk••••34")

        let multiline = "OPENAI_API_KEY=" + longToken + "\nNEXT=line"
        let masked = SmartActions.maskEdges(multiline)
        XCTAssertEqual(masked, "OPENAI_API_KEY=sk-p••••cdef\nNEXT=line")
        XCTAssertFalse(masked.contains("1234567890"))
        XCTAssertTrue(masked.contains("NEXT=line"), "非敏感行必须保留")

        let labeled = SmartActions.maskEdges("token: " + labeledSecret)
        XCTAssertEqual(labeled, "token: abcd••••efgh")
        XCTAssertEqual(SmartActions.maskEdges("abcdefgh"), "ab••••gh")
    }

    // MARK: - 链接去跟踪参数

    func testStripTrackingParamsRemovesUtmSpmFbclid() {
        let raw = "https://example.com/page?utm_source=x&id=1&spm=abc&fbclid=zzz#top"
        XCTAssertEqual(SmartActions.stripTrackingParams(raw), "https://example.com/page?id=1#top")
        XCTAssertEqual(
            SmartActions.stripTrackingParams("https://example.com/page?utm_medium=social&utm_campaign=a"),
            "https://example.com/page"
        )
        XCTAssertEqual(
            SmartActions.stripTrackingParams("https://example.com/page?id=1"),
            "https://example.com/page?id=1"
        )
    }

    // MARK: - 生成版本栈

    func testDispatchVersionStackSupportsRegeneratePreviousNext() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("cf.versions.\(UUID().uuidString)"))
        let model = AppModel(core: InMemoryCoreStore(), dispatcher: ExternalDispatcher(pasteboard: pasteboard))
        model.appConfig = AppConfigModel(autoCopyResult: true, redactBeforeSend: true)
        model.selectClip("1", openCompanion: false)
        model.lastTemplateLabel = "润色改写"
        model.lastPromptPreview = "指令：润色改写\n\n内容：原始输入"
        model.lastInputPreview = "原始输入"

        // 首次生成
        model.finalizeDispatchOutput(text: "第一版结果", original: "原始输入", head: "生成 v1")
        XCTAssertEqual(model.dispatchHistory.count, 1)
        XCTAssertEqual(model.dispatchHistoryIndex, 0)
        XCTAssertEqual(model.dispatchHistory.first?.templateLabel, "润色改写")
        XCTAssertEqual(model.dispatchHistory.first?.promptUsed, model.lastPromptPreview)

        // 重来产生第二版
        model.finalizeDispatchOutput(text: "第二版结果", original: "原始输入", head: "重来 v2")
        XCTAssertEqual(model.dispatchHistory.count, 2)
        XCTAssertEqual(model.dispatchHistoryIndex, 1)

        // 退回上一版 / 前进下一版
        model.previousDraft()
        XCTAssertEqual(model.dispatchHistoryIndex, 0)
        XCTAssertEqual(model.dispatchResult?.body, "第一版结果")
        XCTAssertEqual(model.dispatchResult?.head, "生成 v1")
        XCTAssertTrue(model.canGoNextDraft)

        model.nextDraft()
        XCTAssertEqual(model.dispatchHistoryIndex, 1)
        XCTAssertEqual(model.dispatchResult?.body, "第二版结果")
        XCTAssertEqual(model.dispatchResult?.head, "重来 v2")
        XCTAssertFalse(model.canGoNextDraft)
        XCTAssertEqual(model.dispatchHistory.map(\.output), ["第一版结果", "第二版结果"])
    }

    // MARK: - 剪贴板即时轮询

    func testClipboardWatcherPollNowCapturesImmediately() {
        XCTAssertEqual(ClipboardWatcher.defaultPollInterval, 0.12, accuracy: 0.0001)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("cf.poll.tests.\(UUID().uuidString)"))
        var captured: [String] = []
        let watcher = ClipboardWatcher(pasteboard: pasteboard, interval: 3600)
        watcher.settingsProvider = { ClipboardWatcherSettings() }
        watcher.frontmostAppProvider = { ("com.test.ok", "TestApp") }
        watcher.onChange = { captured.append($0.content) }

        pasteboard.clearContents()
        pasteboard.setString("immediate-capture", forType: .string)
        XCTAssertTrue(captured.isEmpty)
        watcher.pollNow()
        XCTAssertEqual(captured, ["immediate-capture"])
        watcher.pollNow()
        XCTAssertEqual(captured, ["immediate-capture"], "changeCount 未变化时不得重复捕获")
    }
}
