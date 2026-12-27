import AppKit

// MARK: - 本地键盘路由：搜索框 vs 多行编辑 + 全量键盘优先快捷键

extension PanelManager {
    /// 根据当前窗口与 firstResponder 判定文本焦点场景。
    func resolveFocus(for window: NSWindow) -> FocusKind {
        let textView = window.firstResponder as? NSTextView
        return KeyboardSemantics.resolveFocus(
            windowIsMain: window === mainPanel || window === actionBar?.panel,
            windowIsCompanion: window === companionPanel,
            responderIsTextView: textView != nil,
            responderIsEditable: textView?.isEditable ?? false,
            isInlineGroupEditing: model.isInlineGroupEditing,
            isNoteEditing: model.isNoteEditing,
            companionMode: model.companionMode
        )
    }

    /// 从 Companion 收起后把键盘焦点交还主面板搜索框。
    func restoreMainFocusAfterClosingCompanion(from window: NSWindow) {
        guard window === companionPanel, mainPanel?.isVisible == true else { return }
        mainPanel?.makeKey()
        postFocusSearch(selectAll: false)
    }

    /// 本地 keyDown 总路由：所有面板快捷键在此集中分发。
    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window else { return event }
        // 悬浮动作条窗口视同主面板：胶囊输入 = 搜索框，⌥1–⌥4 / ↑↓ / ↵ / Esc 与主列表共用同一路由。
        let isActionBar = window === actionBar?.panel
        let isMain = window === mainPanel || isActionBar
        let isCompanion = window === companionPanel
        let isNotes = window === notesWindow
        let isSettings = window === settingsWindow
        guard isMain || isCompanion || isNotes || isSettings else { return event }
        // 悬浮胶囊内输入法组词中：全部按键交还输入法（候选翻页 / 选词 / 回车确认不触发任何快捷键）。
        if isActionBar, (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = mods.contains(.command)
        let shift = mods.contains(.shift)
        let option = mods.contains(.option)
        let control = mods.contains(.control)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let keyCode = event.keyCode
        let isMainOrCompanion = isMain || isCompanion
        let focus = isMainOrCompanion ? resolveFocus(for: window) : .none
        let isMultiLineEditor = focus == .multiLineEditor || focus == .inlineGroupEditor
        let isSearchField = focus == .searchField
        let isInlineGroupEditor = focus == .inlineGroupEditor
        let isNoteEditor = focus == .multiLineEditor
        let isDispatchInput = focus == .dispatchInput
        let selectedText = ((window.firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0

        // ⌘, 偏好与网关中心（任意面板可用）
        if command && (key == "," || keyCode == 43) {
            if !isSettings { showSettings() }
            return nil
        }
        // ⌘/ 快捷键速查浮层（任意面板可用）
        if command && (key == "/" || keyCode == 44) {
            toggleShortcutHelpOverlay()
            return nil
        }

        // 辅助窗口：⌘W 必关、⌘⇧S 切换侧栏、⌘⇧N 切随记；Esc 弹窗优先 → 多行编辑器先失焦 → 关闭
        if isNotes || isSettings {
            if command && key == "w" {
                closeAuxiliaryWindow(window)
                return nil
            }
            if command && shift && key == "s" {
                NotificationCenter.default.post(
                    name: isSettings ? .cfToggleSettingsSidebar : .cfToggleNotesSidebar,
                    object: window
                )
                return nil
            }
            if command && shift && key == "n" {
                toggleNotes()
                return nil
            }
            if keyCode == 53 {
                if isSettings {
                    let reply = AuxiliaryEscapeReply()
                    NotificationCenter.default.post(
                        name: .cfAuxiliaryEscape,
                        object: window,
                        userInfo: ["reply": reply]
                    )
                    if reply.handled { return nil }
                }
                // 仅多行 TextEditor 第一次 Esc 失焦；普通 TextField（field editor）直接关闭。
                if let textView = window.firstResponder as? NSTextView,
                   textView.isEditable, !textView.isFieldEditor {
                    window.makeFirstResponder(nil)
                    return nil
                }
                closeAuxiliaryWindow(window)
                return nil
            }
            return event
        }

        // 速查浮层打开时拦截其余按键，Esc / ⌘W 关闭
        if model.showShortcutHelp {
            if keyCode == 53 || (command && key == "w") {
                model.showShortcutHelp = false
            }
            return nil
        }

        // 归组浮层：1–9 直达 / ↑↓ 选择 / ↵ 归组 / Esc 关闭
        if model.showGroupPicker {
            if keyCode == 53 || (command && (key == "g" || key == "w")) {
                model.showGroupPicker = false
                return nil
            }
            if !command && !option && !control {
                if let number = Int(key), (1...9).contains(number) {
                    _ = model.assignCurrentClipByShortcutKey(key)
                    return nil
                }
                if keyCode == 125 || keyCode == 126 || (control && (key == "n" || key == "p")) {
                    let down = keyCode == 125 || key == "n"
                    model.moveGroupPicker(down ? 1 : -1)
                    return nil
                }
                if keyCode == 36 {
                    _ = model.assignCurrentClipToPickerIndex(model.groupPickerIndex)
                    return nil
                }
            }
            return nil
        }

        // Companion 专有路由：三态 / 预览焦点环 / 单键直达 / 优化态模板与版本栈 / Esc 逐级退回（PanelKeyboard+Companion.swift）
        switch routeCompanionKey(event, focus: focus) {
        case .consumed: return nil
        case .passThrough: return event
        case .continueRouting: break
        }

        // ⌥1–⌥4：触发悬浮动作条第 1–4 颗槽位（文本编辑态由 helper 自动让位）。
        if handleSmartActionShortcut(
            keyCode: keyCode, command: command, shift: shift,
            option: option, control: control, focus: focus
        ) {
            return nil
        }

        // ⌘R：Companion 优化态「撤回重来」保留当前版本重新生成；主列表 / 悬浮胶囊内则对当前条目重跑上一次 ⌥1 / ⌥2。
        if command && !shift && !option && !control && key == "r", !model.editingResult {
            if model.companionOpen && model.companionMode == .dispatch {
                model.regenerateDispatch()
                return nil
            }
            if model.retryLastSpotlightSlot() { return nil }
        }

        // ⌘W：逐级收起（行内 Diff → 行内编辑 → 随记编辑 → Companion → 主面板）
        if command && key == "w" {
            if model.showInlineDiff {
                model.showInlineDiff = false
            } else if isInlineGroupEditor {
                NotificationCenter.default.post(name: .cfCommitInlineEditor, object: nil)
            } else if isNoteEditor {
                NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil)
                model.companionOpen = false
                restoreMainFocusAfterClosingCompanion(from: window)
            } else if model.companionOpen {
                model.companionOpen = false
                restoreMainFocusAfterClosingCompanion(from: window)
            } else {
                hideQuickPanels()
            }
            return nil
        }

        // 全局直达动作
        if command && shift && key == "n" {
            toggleNotes()
            return nil
        }
        // ⌘O：链接 → 系统默认浏览器；文件 / 文件夹（含正文路径）→ 系统默认应用（主面板与详情页通用）
        if command && !shift && !option && !control && key == "o" {
            model.openCurrentClipDefault()
            return nil
        }
        if command && shift && key == "o" {
            model.triggerCurrentSenseAction()
            return nil
        }
        if command && shift && key == "p" {
            model.togglePinnedRef()
            return nil
        }
        if command && shift && (key == "f" || keyCode == 3) {
            model.toggleFavoriteCurrentClip()
            return nil
        }
        if command && key == "s" {
            if isInlineGroupEditor {
                NotificationCenter.default.post(name: .cfCommitInlineEditor, object: nil)
                return nil
            }
            if model.companionOpen && model.companionMode == .dispatch && model.dispatchResult != nil {
                model.saveDispatchResultAsNote()
                return nil
            }
            if model.companionOpen && model.companionMode == .edit {
                NotificationCenter.default.post(name: .cfSaveNoteEditor, object: nil)
                return nil
            }
            return event
        }
        if command && key == "k" {
            let wasDispatchOpen = model.companionOpen && model.companionMode == .dispatch
            model.toggleDispatch()
            if wasDispatchOpen {
                restoreMainFocusAfterClosingCompanion(from: window)
            } else if model.companionOpen && model.companionMode == .dispatch {
                focusCompanionDispatchInput()
            }
            return nil
        }
        if command && keyCode == 51 {
            model.deleteCurrentClip()
            return nil
        }
        if command && key == "f" {
            focusSearch(selectAll: true)
            return nil
        }
        if handleSelectAllShortcut(command: command, shift: shift, option: option, control: control, key: key, focus: focus) { return nil }
        if command && key == "e" {
            if model.companionMode == .edit && model.isNoteEditing { return nil }
            model.openEdit()
            focusCompanionEditor()
            return nil
        }
        if command && key == "g" {
            let hostOnCompanion = window === companionPanel
            model.toggleGroupPicker()
            if model.showGroupPicker {
                model.overlayHostOnCompanion = hostOnCompanion
            }
            return nil
        }
        if command && !shift && key == "z" {
            // 仅真正的「撤销」动作响应 ⌘Z；权限引导等自定义动作不劫持撤销键
            if let toast = model.toast, toast.undo != nil, toast.actionTitle == nil, !isMultiLineEditor {
                model.performUndo()
                return nil
            }
            return event
        }
        if command && key == "y" {
            if isNoteEditor {
                NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil)
            }
            let wasOpen = model.companionOpen
            model.togglePreviewWithSpace()
            if wasOpen && !model.companionOpen {
                restoreMainFocusAfterClosingCompanion(from: window)
            }
            return nil
        }
        if command && key == "d" {
            if isNoteEditor {
                NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil)
            }
            model.cycleField()
            return nil
        }

        // ⌃1–⌃9 / ⌥5–⌥9：直接跳转分组（⌥1–⌥4 已让位给顶部智能按钮）
        if !command && !shift && (control || option), key.count == 1,
           let number = Int(key), (1...9).contains(number),
           !(option && number <= SmartActionsConfig.maxButtonsPerKind) {
            if let groupID = model.groupIDForShortcutNumber(number) {
                model.setGroupFilter(groupID)
            }
            return nil
        }

        // ⌘1–⌘9：瞬间粘贴当前页第 N 条，越界安全忽略
        if command && !shift && !option && !control, key.count == 1,
           let number = Int(key), (1...9).contains(number) {
            if let clip = model.clipForShortcutNumber(key) { pasteClipAndHide(clip) }
            return nil
        }

        // ⌘C：多行编辑 / 搜索框有选区时保留原生复制
        if command && key == "c" {
            if isDispatchInput { return event }
            if focus == .none && selectedText && window.firstResponder is NSTextView {
                return event
            }
            switch KeyboardSemantics.resolveCommandC(
                isMultiLineEditor: isMultiLineEditor,
                isSearchField: isSearchField,
                hasSelectedText: selectedText
            ) {
            case .passThrough:
                return event
            case .copyCurrentClip:
                model.copyCurrentClip()
                return nil
            }
        }

        // ⌘[ / ⌘]：Companion 三态切换
        if command && (key == "[" || keyCode == 33) {
            if isNoteEditor { NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil) }
            model.cycleCompanionMode(-1)
            return nil
        }
        if command && (key == "]" || keyCode == 30) {
            if isNoteEditor { NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil) }
            model.cycleCompanionMode(1)
            return nil
        }

        // ⌘↵：回贴派发结果卡
        if command && keyCode == 36 && model.dispatchResult != nil {
            pasteDispatchResultAndHide()
            return nil
        }

        // ⌘N / ⌘P 与 Emacs ⌃N / ⌃P：上下切条
        if (command || control) && !option && !shift && (key == "n" || key == "p") {
            if isMultiLineEditor || isDispatchInput { return event }
            model.moveSelection(key == "n" ? 1 : -1)
            return nil
        }

        // Esc：浮层 → Diff / 编辑 → 搜索词 → Companion → 主面板
        if keyCode == 53 {
            let state = EscapeState(
                focus: focus,
                searchQuery: model.query,
                companionOpen: model.companionOpen,
                inlineDiffOpen: model.showInlineDiff,
                shortcutHelpOpen: model.showShortcutHelp,
                groupPickerOpen: model.showGroupPicker,
                multiSelectionActive: !model.selectedClipIDs.isEmpty
            )
            switch KeyboardSemantics.resolveEscape(state) {
            case .closeShortcutHelp:
                model.showShortcutHelp = false
            case .closeGroupPicker:
                model.showGroupPicker = false
            case .clearSearch:
                model.query = ""
            case .clearMultiSelection:
                model.clearSelection()
            case .closeInlineDiff:
                model.showInlineDiff = false
            case .endInlineEditor:
                return event
            case .endNoteEditor:
                NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil)
            case .closeCompanion:
                model.companionOpen = false
                restoreMainFocusAfterClosingCompanion(from: window)
            case .hidePanels:
                hideQuickPanels()
            }
            return nil
        }

        // 行内 Diff 中 ↵ 替换正文
        if model.showInlineDiff && keyCode == 36 && !command && !option && !control && !shift {
            model.applyInlineDiff(keepBelow: false)
            return nil
        }

        // 多行 MD 编辑器 / 行内分组输入：其余按键交还原生文本框
        if isMultiLineEditor { return event }

        // PgUp / PgDn、⌃↑↓、⌥↑↓、⌘↑↓、⌃←→ 与无搜索词 ←→ 翻页
        if handlePagingKey(
            keyCode: keyCode, window: window,
            command: command, shift: shift, option: option, control: control
        ) { return nil }

        if handleShiftArrowMultiSelect(keyCode: keyCode, shift: shift, command: command, option: option, control: control) { return nil }

        // ↑ / ↓ 上下切条（ScrollViewReader 自动滚动到选中行；普通切条自动退出多选）
        if !command && !option && !control && (keyCode == 125 || keyCode == 126) {
            model.moveSelection(keyCode == 125 ? 1 : -1)
            return nil
        }

        // Tab / Shift+Tab：在全部、收藏与用户分组间循环
        if keyCode == 48 && !command && !option && !control {
            model.cycleGroupFilter(step: shift ? -1 : 1)
            return nil
        }

        // Space：搜索框已有文字时输入空格，空时开关预览
        if keyCode == 49 && !command && !option && !control && !shift {
            let action = KeyboardSemantics.resolveSpace(
                isMultiLineEditor: isMultiLineEditor,
                isSearchField: isSearchField,
                searchQuery: model.query
            )
            switch action {
            case .passThrough:
                return event
            case .togglePreview:
                let wasOpen = model.companionOpen
                model.togglePreviewWithSpace()
                if wasOpen {
                    restoreMainFocusAfterClosingCompanion(from: window)
                } else {
                    // 展开即把键盘焦点交给详情窗：Space 再按收起、Tab / O / Esc 等详情键位立即生效，不必再点一下详情页。
                    companionPanel?.makeKey()
                }
                return nil
            }
        }

        if !command && !option && !control && !shift {
            // F：未聚焦搜索框时聚焦并全选
            if key == "f" {
                if isSearchField { return event }
                focusSearch(selectAll: true)
                return nil
            }
            // D：非搜索输入时循环字段高亮
            if key == "d" {
                if isSearchField { return event }
                model.cycleField()
                return nil
            }
        }

        // 主面板 / 动作条为 key 却没有文本焦点（点了空白 / 筛选条 / 圆钮）时直接打字：先落字再把焦点交给悬浮胶囊。
        if forwardTypedKeyToSearch(event) { return nil }

        // ↵ / ⇧↵：Main 搜索 / 列表态回贴当前条（⇧ 为纯文本）；详情预览态见 PanelKeyboard+Companion.swift
        if keyCode == 36 && !command && !option && !control, isMain {
            pasteCurrentClipAndHide(plainText: shift)
            return nil
        }
        return event
    }
}
