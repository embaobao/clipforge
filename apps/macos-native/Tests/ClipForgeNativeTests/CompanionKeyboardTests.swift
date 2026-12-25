import XCTest
import AppKit
@testable import ClipForgeNative

/// 详情窗（Companion）键盘语义与吐司单面板路由：纯函数 + 模型层 + 离屏面板走真实 keyDown 路由（不显示窗口、不写系统剪贴板）。
final class CompanionKeyboardTests: XCTestCase {
    private func resolve(
        keyCode: UInt16, key: String = "", command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false,
        mode: CompanionMode = .preview, isTextInput: Bool = false
    ) -> CompanionKeyAction? {
        KeyboardSemantics.resolveCompanionKey(
            keyCode: keyCode, key: key, command: command, shift: shift, option: option, control: control,
            mode: mode, isTextInput: isTextInput
        )
    }

    /// 单条目模型并打开其预览态；剪贴板走独立命名面板，测试不污染系统剪贴板。
    private func makePreviewModel(fields: [ClipField], presets: Bool = false) -> AppModel {
        let clip = ClipItem(
            id: "c1", kind: "TEXT", groupID: nil, app: "Test", time: "刚刚", isFavorite: false, title: "标题",
            content: "正文", sense: nil, fields: fields, diffAfter: ""
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("cf.companion.tests.\(UUID().uuidString)"))
        let model = AppModel(
            core: InMemoryCoreStore(clips: [clip], groups: []),
            dispatcher: ExternalDispatcher(pasteboard: pasteboard)
        )
        model.appConfig = AppConfigModel(oneClickTemplate: false, autoCopyResult: false)
        if presets {
            model.promptPresets = (1...5).map {
                PromptPresetModel(
                    id: "p\($0)", label: "模板\($0)", description: "指令\($0)", kind: .optimize, systemPrompt: "", supportsCustomInstruction: true
                )
            }
        }
        model.openPreview(clipID: "c1")
        return model
    }

    /// 发往离屏 Companion 面板的真实 keyDown 事件（面板不显示；firstResponder 非文本框 = 非输入态）。
    private func key(_ keyCode: UInt16, _ characters: String = "\r", flags: NSEvent.ModifierFlags = [], in panel: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    // MARK: - 吐司单面板路由

    func testToastHostsOnCompanionOnlyWhenCompanionIsKey() {
        XCTAssertTrue(KeyboardSemantics.toastHostsOnCompanion(companionOpen: true, companionIsKey: true))
        XCTAssertFalse(KeyboardSemantics.toastHostsOnCompanion(companionOpen: true, companionIsKey: false))
        XCTAssertFalse(KeyboardSemantics.toastHostsOnCompanion(companionOpen: false, companionIsKey: true))
        XCTAssertFalse(KeyboardSemantics.toastHostsOnCompanion(companionOpen: false, companionIsKey: false))
        let model = AppModel(core: InMemoryCoreStore())
        let manager = PanelManager(model: model)
        XCTAssertTrue(manager.responds(to: #selector(NSWindowDelegate.windowDidBecomeKey(_:))), "成为 key 窗口须能回调同步")
        XCTAssertFalse(model.toastOnCompanion, "默认落主面板")
        model.companionOpen = true
        manager.syncToastHost()
        XCTAssertFalse(model.toastOnCompanion, "Companion 非 key 窗口时仍落主面板")
        model.companionOpen = false
        manager.syncToastHost()
        XCTAssertFalse(model.toastOnCompanion, "详情关闭时落主面板")
    }

    // MARK: - 1 / 2 / 3 三态切换

    func testNumberKeysSwitchModeUnlessTyping() {
        XCTAssertEqual(resolve(keyCode: 18, key: "1", mode: .edit), .mode(.preview))
        XCTAssertEqual(resolve(keyCode: 19, key: "2"), .mode(.edit))
        XCTAssertEqual(resolve(keyCode: 20, key: "3", mode: .edit), .mode(.dispatch))
        XCTAssertEqual(resolve(keyCode: 83, key: "1"), .mode(.preview), "小键盘 1 同样切换")
        XCTAssertNil(resolve(keyCode: 19, key: "2", isTextInput: true), "文本输入态不抢走数字")
        XCTAssertNil(resolve(keyCode: 18, key: "1", command: true), "⌘1 仍是粘贴第 1 条")
    }

    // MARK: - ↑↓ 焦点循环边界（字段 + 快捷动作）

    func testPreviewFocusCyclesAcrossFieldsAndQuickActions() {
        let model = makePreviewModel(fields: [ClipField(k: "A", v: "1"), ClipField(k: "B", v: "2")])
        XCTAssertEqual(model.companionFocusTarget, .none)
        XCTAssertEqual(model.companionFocusCount, 2 + ClipQuickAction.allCases.count)
        model.moveCompanionFocus(1)
        XCTAssertEqual(model.companionFocusTarget, .field(0))
        XCTAssertEqual(model.fieldIndex, 0, "落在字段上时同步 D / ⇧↵ 使用的 fieldIndex")
        model.moveCompanionFocus(1)
        XCTAssertEqual(model.companionFocusTarget, .field(1))
        model.moveCompanionFocus(1)
        XCTAssertEqual(model.companionFocusTarget, .action(.compact), "字段之后进入底部快捷动作")
        model.moveCompanionFocus(ClipQuickAction.allCases.count - 1)
        XCTAssertEqual(model.companionFocusTarget, .action(.favorite), "末项为最后一个快捷动作")
        model.moveCompanionFocus(1)
        XCTAssertEqual(model.companionFocusTarget, .field(0), "末项继续向下回到首项")
        model.moveCompanionFocus(-1)
        XCTAssertEqual(model.companionFocusTarget, .action(.favorite), "首项向上回到末项")

        let bare = makePreviewModel(fields: [])
        bare.moveCompanionFocus(-1)
        XCTAssertEqual(bare.companionFocusTarget, .action(.favorite), "无字段时直接在快捷动作间循环，未导航向上从末项进入")
        XCTAssertEqual(resolve(keyCode: 125), .focusDelta(1))
        XCTAssertEqual(resolve(keyCode: 126), .focusDelta(-1))
        XCTAssertEqual(resolve(keyCode: 38, key: "j"), .focusDelta(1))
        XCTAssertEqual(resolve(keyCode: 40, key: "k"), .focusDelta(-1))
        model.selectClip("c1", openCompanion: false)
        XCTAssertEqual(model.companionFocusIndex, -1, "切条后高亮复位，不残留到新条目")
    }

    // MARK: - 单键直达分发

    func testPreviewSingleKeysDispatchActions() {
        XCTAssertEqual(resolve(keyCode: 17, key: "t"), .quickAction(.translate))
        XCTAssertEqual(resolve(keyCode: 3, key: "f"), .quickAction(.favorite))
        XCTAssertEqual(resolve(keyCode: 31, key: "o"), .ocr)
        XCTAssertEqual(resolve(keyCode: 5, key: "g"), .group)
        XCTAssertEqual(resolve(keyCode: 14, key: "e"), .mode(.edit))
        XCTAssertEqual(resolve(keyCode: 0, key: "a"), .mode(.dispatch))
        XCTAssertEqual(resolve(keyCode: 8, key: "c", command: true), .copy)
        XCTAssertEqual(resolve(keyCode: 36, key: "\r"), .activate)
        XCTAssertEqual(resolve(keyCode: 36, key: "\r", shift: true), .pastePlainText)
        XCTAssertEqual(resolve(keyCode: 53, key: "\u{1b}", mode: .edit, isTextInput: true), .escape, "编辑器内 Esc 同样逐级退回")
        XCTAssertNil(resolve(keyCode: 16, key: "x"), "未绑定按键交还通用路由")
        XCTAssertNil(resolve(keyCode: 17, key: "t", isTextInput: true), "文本输入态照常打字")
        XCTAssertNil(resolve(keyCode: 17, key: "t", mode: .dispatch), "优化态字母进入输入框")
    }

    // MARK: - 优化态 ⌥1–4 模板与 ⌃←⌃→ 草稿版本：纯语义 + 离屏面板走真实 keyDown 路由

    func testDispatchTemplateAndDraftVersionKeys() {
        XCTAssertEqual(resolve(keyCode: 18, option: true, mode: .dispatch), .template(1))
        XCTAssertEqual(resolve(keyCode: 21, option: true, mode: .dispatch), .template(4))
        XCTAssertNil(resolve(keyCode: 23, option: true, mode: .dispatch), "⌥5 不触发模板")
        XCTAssertEqual(resolve(keyCode: 18, option: true, mode: .dispatch, isTextInput: true), .template(1), "输入框聚焦时仍可直跑")
        XCTAssertEqual(resolve(keyCode: 123, control: true, mode: .dispatch), .draftDelta(-1))
        XCTAssertEqual(resolve(keyCode: 124, control: true, mode: .dispatch), .draftDelta(1))
        XCTAssertNil(resolve(keyCode: 123, control: true), "预览态 ⌃← 仍是翻页")
        let model = makePreviewModel(fields: [ClipField(k: "A", v: "1")], presets: true)
        XCTAssertFalse(model.runTemplateShortcut(6), "越界模板安全忽略")
        let manager = PanelManager(model: model)
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 392, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        manager.companionPanel = panel

        XCTAssertNil(manager.handleKeyDown(key(125, in: panel)), "↓ 被详情页路由消费")
        XCTAssertEqual(model.companionFocusTarget, .field(0))
        XCTAssertNil(manager.handleKeyDown(key(20, "3", in: panel)), "3 切到优化态")
        XCTAssertEqual(model.companionMode, .dispatch)
        model.finalizeDispatchOutput(text: "v1", original: "原始", head: "第一版")
        model.finalizeDispatchOutput(text: "v2", original: "原始", head: "第二版")
        XCTAssertNil(manager.handleKeyDown(key(123, "\u{F702}", flags: .control, in: panel)))
        XCTAssertEqual(model.dispatchHistoryIndex, 0, "⌃← 撤回上一版")
        XCTAssertNil(manager.handleKeyDown(key(124, "\u{F703}", flags: .control, in: panel)))
        XCTAssertEqual(model.dispatchHistoryIndex, 1, "⌃→ 前进到下一版")
        XCTAssertNil(manager.handleKeyDown(key(18, "¡", flags: .option, in: panel)))
        XCTAssertEqual(model.selectedPresetID, "p1")
        XCTAssertEqual(model.dispatchPrompt, "指令1", "未开一键执行时填入输入框待微调，不发起真实请求")
        XCTAssertNil(manager.handleKeyDown(key(53, "\u{1b}", in: panel)))
        XCTAssertEqual(model.dispatchPrompt, "", "Esc 逐级：未运行 → 先清空输入")
        XCTAssertNil(manager.handleKeyDown(key(18, "1", in: panel)))
        XCTAssertEqual(model.companionMode, .preview, "优化态未聚焦时 1 回预览")
        XCTAssertFalse(panel.isVisible, "离屏面板全程不显示")
    }
}
