import XCTest
@testable import ClipForgeNative

/// 悬浮动作条单测：贴边定位翻转与 clamp、Agent 提示词拼装与原文保护、4 颗槽位固定置顶与智能匹配。
final class SpotlightActionBarTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)

    // MARK: - 贴边定位

    func testBarDocksEightPointsAboveMainPanelWithSameWidth() {
        let main = CGRect(x: 100, y: 100, width: 468, height: 560)
        let result = computeSpotlightBarFrame(main: main, visible: visible)
        XCTAssertFalse(result.placedBelow)
        XCTAssertEqual(result.frame, CGRect(x: 100, y: 668, width: 468, height: 46))
    }

    func testBarFlipsBelowWhenTopOverflows() {
        let main = CGRect(x: 100, y: 300, width: 468, height: 560)
        let result = computeSpotlightBarFrame(main: main, visible: visible)
        XCTAssertTrue(result.placedBelow)
        XCTAssertEqual(result.frame, CGRect(x: 100, y: 246, width: 468, height: 46)) // 300 - 8 - 46
    }

    func testBarStaysAboveAtExactFlipThreshold() {
        // main.maxY + 8 + 46 == visible.maxY - 8：恰好放得下，不翻转。
        let main = CGRect(x: 0, y: 278, width: 468, height: 560)
        let result = computeSpotlightBarFrame(main: main, visible: visible)
        XCTAssertFalse(result.placedBelow)
        XCTAssertEqual(result.frame.maxY, visible.maxY - 8)
    }

    func testBarClampsHorizontallyInsideVisibleMargins() {
        let left = computeSpotlightBarFrame(main: CGRect(x: -40, y: 100, width: 468, height: 560), visible: visible)
        XCTAssertEqual(left.frame.minX, visible.minX + 8)
        let right = computeSpotlightBarFrame(main: CGRect(x: 1200, y: 100, width: 468, height: 560), visible: visible)
        XCTAssertEqual(right.frame.maxX, visible.maxX - 8)
    }

    func testBarClampsVerticallyAndShrinksWhenVisibleAreaTooSmall() {
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 100)
        let main = CGRect(x: 0, y: 20, width: 300, height: 60)
        let result = computeSpotlightBarFrame(main: main, visible: tiny)
        XCTAssertTrue(result.placedBelow)                    // 上方放不下 → 翻到下方
        XCTAssertEqual(result.frame.minY, tiny.minY + 8)     // 下方也放不下 → clamp 到边距
        XCTAssertEqual(result.frame.width, tiny.width - 16)  // 宽度收窄到可见区
        XCTAssertEqual(result.frame.maxX, tiny.maxX - 8)
    }

    // MARK: - Agent 提示词拼装

    func testAgentUserPromptAssemblesContextAndKeepsContentVerbatim() {
        let content = """
        在 {{project}} 里执行 cargo build --release，然后改 /Users/embaobao/workspace/idea/clipforge/apps/macos-native/Package.swift
        error: linker command failed with exit code 1
        """
        let prompt = SpotlightPromptTemplates.buildAgentUserPrompt(
            content: content,
            sourceApp: "Cursor",
            extraContext: "  只改 Swift 侧，不动 Rust  ",
            kindLabel: "报错日志"
        )
        XCTAssertTrue(prompt.contains("来源应用：Cursor"))
        XCTAssertTrue(prompt.contains("内容类别：报错日志"))
        XCTAssertTrue(prompt.contains("补充要求：只改 Swift 侧，不动 Rust"))
        XCTAssertTrue(prompt.contains(content), "原文必须逐字保留")
        for token in ["{{project}}", "cargo build --release", "/Users/embaobao/workspace/idea/clipforge/apps/macos-native/Package.swift", "error: linker command failed with exit code 1"] {
            XCTAssertTrue(prompt.contains(token), "缺少原样片段: \(token)")
        }
    }

    func testAgentUserPromptOmitsMissingContextLines() {
        let prompt = SpotlightPromptTemplates.buildAgentUserPrompt(
            content: "hello", sourceApp: nil, extraContext: "   ", kindLabel: "普通文本"
        )
        XCTAssertFalse(prompt.contains("来源应用"))
        XCTAssertFalse(prompt.contains("补充要求"))
        XCTAssertTrue(prompt.hasSuffix("【原文开始】\nhello\n【原文结束】"))
    }

    func testSystemPromptsDeclareSectionsAndPreservationRules() {
        let agent = SpotlightPromptTemplates.agentPromptSystemPrompt
        for section in ["目标", "背景与约束", "具体要求", "验收标准", "{{变量}}", "文件路径", "命令行", "报错文本"] {
            XCTAssertTrue(agent.contains(section), "⌥2 模板缺少: \(section)")
        }
        let summarize = SpotlightPromptTemplates.summarizeSystemPrompt
        for section in ["核心结论", "关键要点", "约束与风险", "待办事项", "缺失信息"] {
            XCTAssertTrue(summarize.contains(section), "⌥1 模板缺少: \(section)")
        }
    }

    // MARK: - 槽位解析

    func testResolveSlotsAlwaysReturnsFourUniqueSlotsWithFixedHead() {
        let kinds = ["secretToken", "errorLog", "link", "file", "image", "code", "json", "text", "prompt",
                     "TEXT", "LINK", "IMG", "FILE", "CODE", "JSON", "MD", "", "unknown"]
        for kind in kinds {
            let slots = resolveSlots(for: kind, isSensitive: false)
            XCTAssertEqual(slots.count, 4, kind)
            XCTAssertEqual(slots.map(\.shortcut), ["⌥1", "⌥2", "⌥3", "⌥4"], kind)
            XCTAssertEqual(Set(slots.map(\.id)).count, 4, "ID 重复: \(kind)")
            XCTAssertEqual(slots[0].actionID, "summarize", kind)
            XCTAssertEqual(slots[1].actionID, "agentPrompt", kind)
            XCTAssertTrue(slots[1].isPrimary, kind)
            XCTAssertEqual(slots.filter(\.isPrimary).count, 1, kind)
            for slot in slots {
                XCTAssertFalse(slot.title.isEmpty, kind)
                XCTAssertFalse(slot.systemImage.isEmpty, kind)
            }
        }
    }

    func testResolveSlotsSmartPairFollowsContentKind() {
        let expectations: [(kind: String, pair: [String])] = [
            ("secretToken", ["redactCopy", "tagSensitive"]),
            ("errorLog", ["diagnose", "compressKeyLines"]),
            ("link", ["openLink", "stripTracking"]),
            ("file", ["openDefault", "copyFilePaths"]),
            ("image", ["ocr", "translate"]),
            ("code", ["explainCode", "formatJSON"]),
            ("json", ["explainCode", "formatJSON"]),
            ("text", ["translate", "extractTodos"]),
            ("prompt", ["translate", "extractTodos"]),
        ]
        for entry in expectations {
            let slots = resolveSlots(for: entry.kind, isSensitive: false)
            XCTAssertEqual(slots[2...3].map(\.actionID), entry.pair, entry.kind)
        }
    }

    func testSensitiveFlagForcesTokenSlots() {
        let slots = resolveSlots(for: "text", isSensitive: true)
        XCTAssertEqual(slots[2...3].map(\.actionID), ["redactCopy", "tagSensitive"])
    }

    func testActionIDsRouteThroughExistingSmartActionKind() {
        var ids = Set<String>()
        for kind in ["secretToken", "errorLog", "link", "file", "image", "code", "json", "text"] {
            ids.formUnion(resolveSlots(for: kind, isSensitive: false).map(\.actionID))
        }
        // 仅 agentPrompt（⌥2）与 openDefault（文件默认打开）为本提案新增，其余全部复用 SmartActionKind。
        let unknown = ids.subtracting(["agentPrompt", "openDefault"]).filter { SmartActionKind(rawValue: $0) == nil }
        XCTAssertEqual(unknown, [])
        XCTAssertTrue(ids.isSuperset(of: ["agentPrompt", "openDefault"]))
    }
}
