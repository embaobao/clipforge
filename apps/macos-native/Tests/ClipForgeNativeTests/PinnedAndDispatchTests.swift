import XCTest
@testable import ClipForgeNative

final class PinnedAndDispatchTests: XCTestCase {
    // MARK: - 锚定详情快照

    func testPinnedSnapshotSurvivesClipSwitchAndClearsOnUnpin() {
        let model = AppModel(core: InMemoryCoreStore())
        model.selectClip("1")
        model.togglePinnedRef()
        XCTAssertTrue(model.pinnedRef)
        XCTAssertEqual(model.pinnedClipSnapshot?.id, "1")
        XCTAssertEqual(model.displayedCompanionClip?.id, "1")

        model.selectClip("2")
        XCTAssertEqual(model.currentClip?.id, "2")
        XCTAssertEqual(model.displayedCompanionClip?.id, "1")

        model.togglePinnedRef()
        XCTAssertFalse(model.pinnedRef)
        XCTAssertNil(model.pinnedClipSnapshot)
        XCTAssertEqual(model.displayedCompanionClip?.id, "2")
    }

    func testPinnedChipAnchorSelectsClipAndAnchorsSnapshot() {
        let model = AppModel(core: InMemoryCoreStore())
        let clip = model.clips.first(where: { $0.id == "3" })!
        model.openPinnedClip(clip)
        XCTAssertEqual(model.selectedClipID, "3")
        XCTAssertTrue(model.pinnedRef)
        XCTAssertEqual(model.pinnedClipSnapshot?.id, "3")
    }

    // MARK: - 固定到顶栏

    func testToggleFavoriteUpdatesPinnedClipsAndSnapshot() {
        let model = AppModel(core: InMemoryCoreStore())
        model.selectClip("2")
        model.togglePinnedRef()
        XCTAssertFalse(model.pinnedClips.contains { $0.id == "2" })

        model.toggleFavorite(clipID: "2")
        XCTAssertTrue(model.pinnedClips.contains { $0.id == "1" })
        XCTAssertTrue(model.pinnedClips.contains { $0.id == "2" })
        XCTAssertEqual(model.pinnedClipSnapshot?.isFavorite, true)

        model.toggleFavoriteCurrentClip()
        XCTAssertFalse(model.pinnedClips.contains { $0.id == "2" })
        XCTAssertEqual(model.pinnedClipSnapshot?.isFavorite, false)
    }

    // MARK: - 派发提示词与结果解码

    func testComposeDispatchUserPromptUsesInstructionOrFallback() {
        let model = AppModel(core: InMemoryCoreStore())
        let clip = model.clips.first(where: { $0.id == "1" })!
        model.selectedPresetID = nil

        let fallback = model.composeDispatchUserPrompt(clip: clip, instruction: "   ")
        XCTAssertTrue(fallback.contains("请优化并给出简洁可用结果"))
        XCTAssertTrue(fallback.contains(clip.content))

        let explicit = model.composeDispatchUserPrompt(clip: clip, instruction: "只输出三条")
        XCTAssertTrue(explicit.contains("指令：只输出三条"))
        XCTAssertTrue(explicit.contains("内容："))
        XCTAssertTrue(model.resolvedDispatchSystemPrompt().contains("不要寒暄"))
    }

    func testAgentRunResultDecodesWithoutCancelledAndTTFT() throws {
        let json = """
        {"ok":true,"agent":"omp","protocol":"acp_stdio","sessionId":"s1","text":"hi",
         "durationMs":120,"missingPlaceholders":[],"redactedCount":0}
        """
        let result = try JSONDecoder().decode(AgentRunResultModel.self, from: Data(json.utf8))
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.protocolName, "acp_stdio")
        XCTAssertEqual(result.text, "hi")
        XCTAssertNil(result.cancelled)
        XCTAssertNil(result.ttftMs)
    }

    func testAgentStreamEventDecoding() throws {
        let decoder = JSONDecoder()
        let phase = try decoder.decode(
            AgentStreamEvent.self,
            from: Data(#"{"event":"phase","runId":"r1","phase":"waiting_first_token","elapsedMs":42}"#.utf8)
        )
        XCTAssertEqual(phase, .phase(name: "waiting_first_token", elapsedMs: 42))

        let delta = try decoder.decode(
            AgentStreamEvent.self,
            from: Data(#"{"event":"delta","runId":"r1","text":"你好","elapsedMs":420,"ttftMs":380}"#.utf8)
        )
        XCTAssertEqual(delta, .delta(text: "你好", elapsedMs: 420, ttftMs: 380))

        let done = try decoder.decode(
            AgentStreamEvent.self,
            from: Data("""
            {"event":"done","runId":"r1","result":{"ok":true,"agent":"omp","protocol":"acp_stdio",
             "text":"完成","durationMs":900,"missingPlaceholders":[],"redactedCount":1,
             "cancelled":false,"ttftMs":380}}
            """.utf8)
        )
        guard case .done(let result) = done else {
            return XCTFail("expected done")
        }
        XCTAssertEqual(result.protocolName, "acp_stdio")
        XCTAssertEqual(result.text, "完成")
        XCTAssertEqual(result.redactedCount, 1)
        XCTAssertEqual(result.ttftMs, 380)
        XCTAssertEqual(result.cancelled, false)
    }

    // MARK: - 派发输入框键盘语义

    func testDispatchInputFocusClassificationAndKeyRouting() {
        let focus = KeyboardSemantics.resolveFocus(
            windowIsMain: false,
            windowIsCompanion: true,
            responderIsTextView: true,
            responderIsEditable: true,
            isInlineGroupEditing: false,
            isNoteEditing: false,
            companionMode: .dispatch
        )
        XCTAssertEqual(focus, .dispatchInput)
        XCTAssertTrue(focus.reservesTextKeys)
        XCTAssertEqual(
            KeyboardSemantics.resolveSpace(
                isMultiLineEditor: focus.reservesTextKeys,
                isSearchField: false,
                searchQuery: ""
            ),
            .passThrough
        )

        // Space / F / D 交给文本框，不触发全局快捷键
        XCTAssertEqual(route(keyCode: 49, key: " "), .passThrough)
        XCTAssertEqual(route(keyCode: 3, key: "f"), .passThrough)
        XCTAssertEqual(route(keyCode: 2, key: "d"), .passThrough)
        // Esc：运行中停止 → 有输入清空 → 否则关闭 Companion
        XCTAssertEqual(route(keyCode: 53, isRunning: true, hasPrompt: true), .cancelRun)
        XCTAssertEqual(route(keyCode: 53, hasPrompt: true), .clearPrompt)
        XCTAssertEqual(route(keyCode: 53), .closeCompanion)
        // ↵ 发送；⌘↵ 回贴结果；⌘S 存随记；⌘C 复制结果或当前条
        XCTAssertEqual(route(keyCode: 36, key: "\r"), .submit)
        XCTAssertEqual(route(keyCode: 36, key: "\r", command: true, hasResult: true), .pasteResult)
        XCTAssertEqual(route(keyCode: 1, key: "s", command: true, hasResult: true), .saveResult)
        XCTAssertEqual(route(keyCode: 8, key: "c", command: true, hasResult: true), .copyResult)
        XCTAssertEqual(route(keyCode: 8, key: "c", command: true), .copyClip)
        XCTAssertEqual(
            route(keyCode: 8, key: "c", command: true, hasSelectedText: true, hasResult: true),
            .passThrough
        )
    }

    private func route(
        keyCode: UInt16,
        key: String = "",
        command: Bool = false,
        shift: Bool = false,
        hasSelectedText: Bool = false,
        isRunning: Bool = false,
        hasPrompt: Bool = false,
        hasResult: Bool = false
    ) -> DispatchInputRoute {
        KeyboardSemantics.resolveDispatchInputKey(
            keyCode: keyCode,
            key: key,
            command: command,
            shift: shift,
            hasSelectedText: hasSelectedText,
            isRunning: isRunning,
            hasPrompt: hasPrompt,
            hasResult: hasResult
        )
    }
}
