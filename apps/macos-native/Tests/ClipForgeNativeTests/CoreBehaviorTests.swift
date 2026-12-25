import XCTest
@testable import ClipForgeNative

final class CoreBehaviorTests: XCTestCase {

    // MARK: - AnchorMath

    func testAnchorRightWhenSpaceAvailable() {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let main = CGRect(x: 100, y: 200, width: 396, height: 530)
        let anchor = computeCompanionFrame(main: main, visible: visible, width: 392, gap: 10)
        XCTAssertFalse(anchor.flipped)
        XCTAssertEqual(anchor.frame, CGRect(x: 506, y: 200, width: 392, height: 530))
    }

    func testAnchorFlipsLeftOnRightOverflow() {
        let visible = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let main = CGRect(x: 1100, y: 200, width: 396, height: 530)
        let anchor = computeCompanionFrame(main: main, visible: visible, width: 512, gap: 10)
        XCTAssertTrue(anchor.flipped)
        XCTAssertEqual(anchor.frame, CGRect(x: 578, y: 200, width: 512, height: 530))
    }

    func testAnchorClampsTopAndBottom() {
        let visible = CGRect(x: 0, y: 25, width: 1600, height: 800)
        let tooHigh = CGRect(x: 100, y: 500, width: 396, height: 530)
        let topClamped = computeCompanionFrame(main: tooHigh, visible: visible, width: 392, gap: 10)
        XCTAssertEqual(topClamped.frame.maxY, visible.maxY)
        XCTAssertEqual(topClamped.frame.minY, visible.maxY - 530)

        let tooLow = CGRect(x: 100, y: -100, width: 396, height: 530)
        let bottomClamped = computeCompanionFrame(main: tooLow, visible: visible, width: 392, gap: 10)
        XCTAssertEqual(bottomClamped.frame.minY, visible.minY)
    }

    func testAnchorFallsBackToRoomierSideAndClamps() {
        let visible = CGRect(x: 0, y: 0, width: 760, height: 900)
        let main = CGRect(x: 250, y: 200, width: 396, height: 530)
        let anchor = computeCompanionFrame(main: main, visible: visible, width: 512, gap: 10)
        XCTAssertTrue(anchor.flipped)
        XCTAssertEqual(anchor.frame.minX, visible.minX)
        XCTAssertLessThanOrEqual(anchor.frame.maxX, visible.maxX)
        XCTAssertEqual(anchor.frame.width, 512)
    }

    // MARK: - 分组闭环

    func testCreateRenameAndUpdateGroup() {
        let store = InMemoryCoreStore()
        let before = store.groups.count
        let group = store.createGroup(name: "  实验  ", rule: "手动归组")
        XCTAssertEqual(store.groups.count, before + 1)
        XCTAssertEqual(group.name, "实验")
        XCTAssertTrue(group.id.hasPrefix("g_"))

        XCTAssertTrue(store.renameGroup(id: group.id, name: "实验组"))
        XCTAssertEqual(store.groups.first(where: { $0.id == group.id })?.name, "实验组")

        XCTAssertFalse(store.renameGroup(id: group.id, name: "   "))
        XCTAssertEqual(store.groups.first(where: { $0.id == group.id })?.name, "实验组")

        XCTAssertTrue(store.updateGroup(id: group.id, name: "实验组 2", rule: "含 #实验"))
        let updated = store.groups.first(where: { $0.id == group.id })
        XCTAssertEqual(updated?.name, "实验组 2")
        XCTAssertEqual(updated?.rule, "含 #实验")
    }

    func testDissolveGroupKeepsItemsAndCanRestore() {
        let store = InMemoryCoreStore()
        let clipCountBefore = store.clips.count
        let memberIDs = store.clips.filter { $0.groupID == "work" }.map(\.id)
        XCTAssertFalse(memberIDs.isEmpty)

        let removed = store.dissolveGroup(id: "work")
        XCTAssertEqual(removed?.name, "工作")
        XCTAssertNil(store.groups.first(where: { $0.id == "work" }))
        // 解散不删除任何条目
        XCTAssertEqual(store.clips.count, clipCountBefore)
        // 原成员只清空 groupID，非成员归属不变
        XCTAssertTrue(store.clips.filter { memberIDs.contains($0.id) }.allSatisfy { $0.groupID == nil })
        XCTAssertEqual(store.clips.first(where: { $0.id == "1" })?.groupID, "prompt")

        // 撤销解散：恢复分组与成员归属
        store.restoreGroup(removed!, clipIDs: memberIDs)
        XCTAssertNotNil(store.groups.first(where: { $0.id == "work" }))
        XCTAssertTrue(store.clips.filter { memberIDs.contains($0.id) }.allSatisfy { $0.groupID == "work" })
        XCTAssertNil(store.dissolveGroup(id: "does-not-exist"))
    }

    func testAssignGroupReturnsOldAndUndoRestores() {
        let store = InMemoryCoreStore()
        let old = store.assignGroup(clipID: "1", groupID: "work")
        XCTAssertEqual(old, "prompt")
        XCTAssertEqual(store.clips.first(where: { $0.id == "1" })?.groupID, "work")
        // 同组归组视为无变化
        XCTAssertNil(store.assignGroup(clipID: "1", groupID: "work"))
        // 撤销：回到旧分组
        let reverted = store.assignGroup(clipID: "1", groupID: old)
        XCTAssertEqual(reverted, "work")
        XCTAssertEqual(store.clips.first(where: { $0.id == "1" })?.groupID, "prompt")
        XCTAssertNil(store.assignGroup(clipID: "missing", groupID: "work"))
    }

    // MARK: - 密钥脱敏

    func testRedactSecrets() {
        let store = InMemoryCoreStore()
        let fakeKey = "sk-proj-" + "unit-test-key"
        let raw = "export OPENAI_API_KEY=\(fakeKey)\nAuthorization: Bearer abc.def-123\n普通文本保留"
        let redacted = store.redactSecrets(raw)
        XCTAssertTrue(redacted.contains("OPENAI_API_KEY=[REDACTED:sk]"))
        XCTAssertFalse(redacted.contains(fakeKey))
        XCTAssertTrue(redacted.contains("Bearer [REDACTED]"))
        XCTAssertTrue(redacted.contains("普通文本保留"))
    }

    func testSeedEnvClipRedactionMatchesDiffAfter() throws {
        let store = InMemoryCoreStore()
        let clip = try XCTUnwrap(store.clips.first(where: { $0.id == "4" }))
        XCTAssertEqual(store.redactSecrets(clip.content), clip.diffAfter)
        XCTAssertEqual(store.compactSingleLine("  a\n\n b\t c  "), "a b c")
    }

    // MARK: - Todo 解析与勾销

    func testExtractTodosFromMarkdownAndNumberedList() {
        let store = InMemoryCoreStore()
        let extracted = store.extractTodos(from: """
        - [ ] 写测试
        - [x] 修 Bug
        1) 同步提醒事项
        2. 验收
        普通段落不是待办
        """)
        XCTAssertEqual(extracted, ["写测试", "修 Bug", "同步提醒事项", "验收"])

        let seedClip = InMemoryCoreStore().clips.first(where: { $0.id == "3" })
        XCTAssertEqual(store.extractTodos(from: seedClip?.diffAfter ?? "").count, 3)
    }

    func testToggleTodoAndSyncFlag() throws {
        let store = InMemoryCoreStore()
        let note = try XCTUnwrap(store.notes.first(where: { $0.id == "n1" }))
        let pending = try XCTUnwrap(note.todos.first(where: { !$0.done }))

        XCTAssertEqual(store.toggleTodo(noteID: "n1", todoID: pending.id)?.done, true)
        XCTAssertEqual(
            store.notes.first(where: { $0.id == "n1" })?.todos.first(where: { $0.id == pending.id })?.done,
            true
        )
        XCTAssertEqual(store.toggleTodo(noteID: "n1", todoID: pending.id)?.done, false)

        store.markTodoSynced(noteID: "n1", todoID: pending.id, synced: true)
        XCTAssertEqual(
            store.notes.first(where: { $0.id == "n1" })?.todos.first(where: { $0.id == pending.id })?.synced,
            true
        )
        XCTAssertNil(store.toggleTodo(noteID: "missing", todoID: pending.id))
        XCTAssertNil(store.toggleTodo(noteID: "n1", todoID: UUID()))
    }

    func testAddNoteExtractsTodosAndSyncState() {
        let store = InMemoryCoreStore()
        let added = store.addNote(title: "Release 清单", body: "- [ ] 发布构建\n正文说明", category: .prompt)
        XCTAssertEqual(store.notes.first?.id, added.id)
        XCTAssertEqual(added.todos.map(\.text), ["发布构建"])
        store.setNoteSynced(id: added.id, synced: true)
        XCTAssertEqual(store.notes.first(where: { $0.id == added.id })?.syncedNotes, true)
    }

    // MARK: - 备忘录脚本安全转义

    func testNotesHTMLAndAppleScriptEscaping() {
        let escaped = NotesSync.htmlEscape("<script>alert(\"x\")</script> & 'y'")
        XCTAssertFalse(escaped.contains("<script>"))
        XCTAssertTrue(escaped.contains("&lt;script&gt;"))
        XCTAssertTrue(escaped.contains("&amp;"))
        XCTAssertTrue(escaped.contains("&#39;"))

        let literal = NotesSync.appleScriptString("a\"b\\c\nd")
        XCTAssertEqual(literal, "\"a\\\"b\\\\c d\"")

        let html = NotesSync.htmlBody(title: "标题", markdown: "第一行\n第二行", marker: "clipforge-id:n1")
        let script = NotesSync.script(noteTitle: "标题", html: html, marker: "clipforge-id:n1")
        XCTAssertTrue(script.contains("tell application \"Notes\""))
        XCTAssertTrue(script.contains("clipforge-id:n1"))
        XCTAssertTrue(script.contains("第一行<br>第二行"))

        let injected = NotesSync.htmlBody(title: "T", markdown: "<script>alert(1)</script>", marker: "m")
        XCTAssertFalse(injected.contains("<script>"))
        XCTAssertTrue(injected.contains("&lt;script&gt;"))
    }

    // MARK: - 键盘优先语义

    func testSearchEscapeThreeStageDismissal() {
        // 有搜索词：先清空搜索词
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(focus: .searchField, searchQuery: "周报", companionOpen: true)
            ),
            .clearSearch
        )
        // 无搜索词 + Companion 开着：收起 Companion
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(focus: .searchField, searchQuery: "", companionOpen: true)
            ),
            .closeCompanion
        )
        // 无搜索词 + Companion 关着：收起主面板
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(focus: .searchField, searchQuery: "", companionOpen: false)
            ),
            .hidePanels
        )
        // 浮层 / 行内 Diff / 多行编辑优先于搜索退回
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(
                    focus: .searchField,
                    searchQuery: "x",
                    companionOpen: true,
                    shortcutHelpOpen: true
                )
            ),
            .closeShortcutHelp
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(
                    focus: .searchField,
                    searchQuery: "x",
                    companionOpen: true,
                    inlineDiffOpen: true
                )
            ),
            .closeInlineDiff
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveEscape(
                EscapeState(focus: .multiLineEditor, searchQuery: "x", companionOpen: true)
            ),
            .endNoteEditor
        )
    }

    func testTabCyclesGroupFilter() {
        let ids = ["all", "work", "prompt", "todo"]
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "all", ids: ids, step: 1), "work")
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "work", ids: ids, step: 1), "prompt")
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "todo", ids: ids, step: 1), "all")
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "all", ids: ids, step: -1), "todo")
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "missing", ids: ids, step: 1), "all")
        XCTAssertEqual(KeyboardSemantics.cycledFilter(current: "work", ids: [], step: 1), "work")
    }

    func testDispatchSelectionWraps() {
        let count = DispatchOption.all.count
        XCTAssertEqual(count, 10)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(0, delta: -1, count: count), count - 1)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(count - 1, delta: 1, count: count), 0)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(3, delta: 5, count: count), 8)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(5, delta: -4, count: count), 1)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(2, delta: 0, count: count), 2)
        XCTAssertEqual(KeyboardSemantics.cycledIndex(0, delta: 1, count: 0), 0)
    }

    func testNumberShortcutBounds() {
        XCTAssertEqual(KeyboardSemantics.clipIndex(forNumberKey: "1", count: 3), 0)
        XCTAssertEqual(KeyboardSemantics.clipIndex(forNumberKey: "3", count: 3), 2)
        XCTAssertNil(KeyboardSemantics.clipIndex(forNumberKey: "4", count: 3))
        XCTAssertNil(KeyboardSemantics.clipIndex(forNumberKey: "1", count: 0))
        XCTAssertNil(KeyboardSemantics.clipIndex(forNumberKey: "0", count: 3))
        XCTAssertNil(KeyboardSemantics.clipIndex(forNumberKey: "a", count: 3))
        XCTAssertEqual(KeyboardSemantics.groupIndex(forNumberKey: "2", count: 3), 1)
        XCTAssertNil(KeyboardSemantics.groupIndex(forNumberKey: "9", count: 3))
    }

    func testSpaceAndCommandCSemantics() {
        // 搜索框为空：Space 开关预览；有搜索文字：Space 交给输入框
        XCTAssertEqual(
            KeyboardSemantics.resolveSpace(
                isMultiLineEditor: false,
                isSearchField: true,
                searchQuery: ""
            ),
            .togglePreview
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveSpace(
                isMultiLineEditor: false,
                isSearchField: true,
                searchQuery: "周报"
            ),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveSpace(
                isMultiLineEditor: true,
                isSearchField: false,
                searchQuery: ""
            ),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveSpace(
                isMultiLineEditor: false,
                isSearchField: false,
                searchQuery: "周报"
            ),
            .togglePreview
        )

        // ⌘C：搜索框有选区 / 多行编辑器保留原生复制；其余复制当前条目
        XCTAssertEqual(
            KeyboardSemantics.resolveCommandC(
                isMultiLineEditor: false,
                isSearchField: true,
                hasSelectedText: true
            ),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveCommandC(
                isMultiLineEditor: false,
                isSearchField: true,
                hasSelectedText: false
            ),
            .copyCurrentClip
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveCommandC(
                isMultiLineEditor: false,
                isSearchField: false,
                hasSelectedText: true
            ),
            .copyCurrentClip
        )
        XCTAssertEqual(
            KeyboardSemantics.resolveCommandC(
                isMultiLineEditor: true,
                isSearchField: false,
                hasSelectedText: true
            ),
            .passThrough
        )
    }

    // MARK: - Rust Core C ABI 真链接集成

    func testRustCoreVersionAndDetectAgents() throws {
        let version = try RustCoreClient.shared.version()
        XCTAssertEqual(version.name, "clipforge-core")
        XCTAssertFalse(version.version.isEmpty)

        let agents = try RustCoreClient.shared.detectAgents()
        XCTAssertEqual(agents.count, 4)
        XCTAssertEqual(Set(agents.map(\.id)), Set(["omp", "pi", "claude", "codex"]))
        XCTAssertTrue(agents.allSatisfy { !$0.label.isEmpty && !$0.protocolName.isEmpty })
    }

    func testRustCoreInspectPromptRedactsSecret() throws {
        let fakeKey = "sk-proj-" + "integrationTestSecret0123456789"
        let report = try RustCoreClient.shared.inspectPrompt(
            "OPENAI_API_KEY=\(fakeKey)\n请保留 {{topic}} 与 $HOME"
        )
        XCTAssertTrue(report.secrets.contains { $0.kind == "sk" })
        XCTAssertFalse(report.redacted.contains(fakeKey))
        XCTAssertTrue(report.redacted.contains("[REDACTED:sk]"))
        XCTAssertFalse(report.secrets.contains { $0.maskedPreview.contains(fakeKey) })
        XCTAssertTrue(report.placeholders.contains("{{topic}}"))
        XCTAssertTrue(report.placeholders.contains("$HOME"))
    }

    func testRustCorePromptConfigRoundTrip() throws {
        let dir = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("clipforge-native-test-\(UUID().uuidString)")
        let path = dir.appendingPathComponent("prompt-config.json").path
        defer { try? FileManager.default.removeItem(at: dir) }

        // 文件不存在时核心返回默认配置，不报错。
        let initial = try RustCoreClient.shared.loadPromptConfig(path: path)
        XCTAssertNil(initial.config.warning)
        XCTAssertTrue(initial.config.customPresets.isEmpty)
        XCTAssertEqual(initial.presets.count, 9)

        let custom = PromptPresetModel(
            id: "cf_test_roundtrip",
            label: "集成测试模板",
            description: "跨 Swift → C ABI → 落盘",
            kind: .optimize,
            systemPrompt: "请优化：{{content}}",
            supportsCustomInstruction: true
        )
        let saved = try RustCoreClient.shared.savePromptPreset(custom, path: path)
        XCTAssertTrue(saved.config.customPresets.contains { $0.id == custom.id })
        XCTAssertTrue(saved.presets.contains { $0.id == custom.id && $0.label == custom.label })
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        let loaded = try RustCoreClient.shared.loadPromptConfig(path: path)
        XCTAssertEqual(loaded.presets.first(where: { $0.id == custom.id }), custom)

        let deleted = try RustCoreClient.shared.deletePromptPreset(id: custom.id, path: path)
        XCTAssertFalse(deleted.config.customPresets.contains { $0.id == custom.id })
        XCTAssertFalse(deleted.presets.contains { $0.id == custom.id })

        let after = try RustCoreClient.shared.loadPromptConfig(path: path)
        XCTAssertFalse(after.presets.contains { $0.id == custom.id })
    }

    func testRustCoreLiveAgentMissingCLIReportsSanitizedFailure() async throws {
        let acp = try await RustCoreClient.shared.runAcpPrompt(
            userPrompt: "hello",
            command: "/nonexistent/clipforge-acp-test",
            agent: "omp",
            redactBeforeSend: true,
            timeoutSecs: 5
        )
        XCTAssertFalse(acp.ok)
        XCTAssertEqual(acp.agent, "omp")
        XCTAssertEqual(acp.protocolName, "acp_stdio")
        XCTAssertNotNil(acp.error)

        let pi = try await RustCoreClient.shared.runPiPrompt(
            prompt: "hello",
            command: "/nonexistent/clipforge-pi-test",
            agent: "pi",
            redactBeforeSend: true,
            timeoutSecs: 5
        )
        XCTAssertFalse(pi.ok)
        XCTAssertEqual(pi.agent, "pi")
        XCTAssertNotNil(pi.error)
    }
}
