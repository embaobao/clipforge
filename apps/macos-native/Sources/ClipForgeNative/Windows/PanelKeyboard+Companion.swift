import AppKit

/// Companion 按键路由结果：已消费（吞掉事件）/ 交还原生文本控件 / 继续通用路由。
enum CompanionKeyRoute {
    case consumed
    case passThrough
    case continueRouting
}

/// Companion（详情窗）专有键盘路由：Tab 循环三态、预览态焦点环与单键直达、优化态模板 / 版本栈、Esc 逐级退回。
/// 纯语义见 `KeyboardSemantics.resolveCompanionKey`（单测覆盖）；从 `PanelKeyboard.swift` 拆出，避免其膨胀。
extension PanelManager {
    /// Companion keyDown 专有路由：仅当事件窗口就是 Companion 且详情已打开时接管。
    func routeCompanionKey(_ event: NSEvent, focus: FocusKind) -> CompanionKeyRoute {
        guard let window = event.window, window === companionPanel, model.companionOpen else { return .continueRouting }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = mods.contains(.command)
        let shift = mods.contains(.shift)
        let option = mods.contains(.option)
        let control = mods.contains(.control)
        let keyCode = event.keyCode
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Tab / ⇧Tab：详情窗为 key 且不在文本输入态（多行编辑器 / 派发输入框）时循环三态「预览 → 编辑 → 优化」，
        // 就地消费、不再落回主面板路由去偷切背后的分组；文本输入态内 Tab 保持原生行为（缩进 / 焦点环）。
        if keyCode == 48 && !command && !option && !control, focus == .none {
            model.cycleCompanionMode(shift ? -1 : 1)
            return .consumed
        }
        let action = KeyboardSemantics.resolveCompanionKey(
            keyCode: keyCode, key: key, command: command, shift: shift, option: option, control: control,
            mode: model.companionMode, isTextInput: focus != .none
        )
        if model.companionMode == .dispatch {
            return routeDispatchModeKey(
                event, window: window, focus: focus, action: action,
                keyCode: keyCode, key: key, command: command, shift: shift, option: option, control: control
            )
        }
        guard let action else { return .continueRouting }
        performCompanionAction(action, window: window)
        return .consumed
    }

    /// 预览 / 编辑态动作执行：三态切换、焦点环、单键直达、⇧↵ 与 Esc 逐级退回。
    private func performCompanionAction(_ action: CompanionKeyAction, window: NSWindow) {
        switch action {
        case .mode(let mode):
            switchCompanionMode(mode)
        case .focusDelta(let delta):
            model.moveCompanionFocus(delta)
        case .activate:
            activateCompanionFocus()
        case .pastePlainText:
            // 高亮落在字段上时 ⇧↵ 单贴该字段；否则纯文本回贴当前条
            if case .field = model.companionFocusTarget {
                pasteActiveFieldAndHide()
            } else {
                pasteCurrentClipAndHide(plainText: true)
            }
        case .quickAction(let quickAction):
            if let clip = model.displayedCompanionClip {
                model.performQuickAction(quickAction, clip: clip)
            }
        case .ocr:
            if model.displayedCompanionClip?.imageFile != nil {
                NotificationCenter.default.post(name: .cfRunCompanionOCR, object: nil)
            } else {
                model.showToast("当前条目不是图片")
            }
        case .group:
            model.toggleGroupPicker()
            if model.showGroupPicker { model.overlayHostOnCompanion = true }
        case .copy:
            model.copyDisplayedClip()
        case .escape:
            // Esc 逐级退回：编辑态回预览；预览态收起详情并把焦点交还主面板搜索框（优化态见 routeDispatchModeKey）
            if model.companionMode == .edit {
                NotificationCenter.default.post(name: .cfExitNoteEditor, object: nil)
                model.companionMode = .preview
            } else {
                closeCompanionAndRestoreFocus(window)
            }
        case .template, .draftDelta:
            break
        }
    }

    /// 优化态：⌥1–4 直跑模板、⌃←⌃→ 切换草稿版本在任意焦点生效；Esc / ↵ / ⌘↵ / ⌘S / ⌘C 复用输入框语义路由；
    /// 输入框未聚焦时直接打字即落字并聚焦；结果就地编辑优先（Esc 取消，⌘↵ / ⌘S 保存）。
    private func routeDispatchModeKey(
        _ event: NSEvent,
        window: NSWindow,
        focus: FocusKind,
        action: CompanionKeyAction?,
        keyCode: UInt16,
        key: String,
        command: Bool,
        shift: Bool,
        option: Bool,
        control: Bool
    ) -> CompanionKeyRoute {
        let rest: CompanionKeyRoute = focus == .dispatchInput && !command ? .passThrough : .continueRouting
        if model.editingResult {
            if keyCode == 53 { model.cancelEditingResult(); return .consumed }
            if command && (keyCode == 36 || key == "s") { model.commitEditingResult(); return .consumed }
            return rest
        }
        switch action {
        case .template(let number):
            _ = model.runTemplateShortcut(number)
            return .consumed
        case .draftDelta(let delta):
            model.stepDispatchDraft(delta)
            return .consumed
        case .mode(let mode):
            switchCompanionMode(mode)
            return .consumed
        default:
            break
        }
        let route = KeyboardSemantics.resolveDispatchInputKey(
            keyCode: keyCode,
            key: key,
            command: command,
            shift: shift,
            hasSelectedText: ((window.firstResponder as? NSTextView)?.selectedRange().length ?? 0) > 0,
            isRunning: model.isDispatchRunning,
            hasPrompt: !model.dispatchPrompt.isEmpty,
            hasResult: model.dispatchResult != nil
        )
        if route != .passThrough {
            performDispatchInputRoute(route, window: window)
            return .consumed
        }
        if focus != .dispatchInput, !command && !option && !control, let text = event.characters, text.isTypeable {
            model.dispatchPrompt += text
            focusCompanionDispatchInput()
            return .consumed
        }
        return rest
    }

    /// 切换详情三态：编辑 / 优化态进入即自动寻焦 TextEditor / 补充指令输入框。
    private func switchCompanionMode(_ mode: CompanionMode) {
        switch mode {
        case .preview: model.companionMode = .preview
        case .edit: model.openEdit(); focusCompanionEditor()
        case .dispatch: model.openDispatch()
        }
    }

    /// ↵：执行预览态当前高亮项（字段 → 复制；快捷动作 → 执行）；无高亮时回贴当前条。
    private func activateCompanionFocus() {
        switch model.companionFocusTarget {
        case .field(let index):
            model.copyField(at: index)
        case .action(let quickAction):
            if let clip = model.displayedCompanionClip {
                model.performQuickAction(quickAction, clip: clip)
            }
        case .none:
            pasteCurrentClipAndHide()
        }
    }

    /// 执行派发输入框语义路由：Esc 逐级取消 / 清空 / 收起，↵ 发送，⌘↵ 回贴、⌘S 存随记、⌘C 复制结果。
    private func performDispatchInputRoute(_ route: DispatchInputRoute, window: NSWindow) {
        switch route {
        case .cancelRun: model.cancelActiveDispatch()
        case .clearPrompt: model.dispatchPrompt = ""
        case .closeCompanion: closeCompanionAndRestoreFocus(window)
        case .submit: model.submitDispatchPrompt()
        case .pasteResult: pasteDispatchResultAndHide()
        case .saveResult: model.saveDispatchResultAsNote()
        case .copyResult: model.copyDispatchResult()
        case .copyClip: model.copyDisplayedClip()
        case .passThrough: break
        }
    }

    /// 收起详情窗并把焦点交还主面板搜索框；主面板不可见（悬浮参考）时重新唤起主面板。
    private func closeCompanionAndRestoreFocus(_ window: NSWindow) {
        model.companionOpen = false
        if mainPanel?.isVisible == true {
            restoreMainFocusAfterClosingCompanion(from: window)
        } else {
            showMain()
        }
    }
}

private extension String {
    /// 可直接落入输入框的单个可打印字符（排除回车 / 制表 / 删除 / 功能键）。
    var isTypeable: Bool {
        count == 1 && unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && $0.value < 0xF700 }
    }
}
