import AppKit

// MARK: - 唤起前应用记忆、回贴与搜索框聚焦

extension PanelManager {
    /// 在激活自身前记录外部前台应用，用于粘贴后回贴。
    func recordPreviousAppIfNeeded() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        previousApp = front
    }

    /// 延迟 1 tick 发出搜索框聚焦请求，确保窗口已成为 key。
    func postFocusSearch(selectAll: Bool) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .cfFocusSearchRequest,
                object: nil,
                userInfo: [FocusSearchRequest.selectAllKey: selectAll]
            )
        }
    }

    /// ⌘F / 非搜索输入时 F：聚焦并全选搜索框。
    func focusSearch(selectAll: Bool) {
        if mainPanel?.isVisible != true {
            showMain()
        }
        NSApp.activate(ignoringOtherApps: true)
        mainPanel?.makeKeyAndOrderFront(nil)
        postFocusSearch(selectAll: selectAll)
    }

    /// 把文本写入剪贴板并尝试回贴到唤起前应用；无辅助功能权限时安全回退为复制 + Toast。
    func pasteTextBack(_ text: String, fallbackToast: String) {
        _ = model.copyToPasteboardMarked(text)
        guard AXIsProcessTrusted(),
              let target = previousApp,
              !target.isTerminated,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            model.showToast(fallbackToast)
            return
        }
        hideQuickPanels()
        _ = target.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Self.postCommandV()
        }
    }

    /// Return：粘贴当前条并收起面板。
    func pasteCurrentClipAndHide() {
        guard let clip = model.currentClip else {
            model.showToast("没有可粘贴的条目")
            return
        }
        pasteTextBack(clip.content, fallbackToast: "已复制（⌘V 粘贴）")
    }

    /// ⌘1–⌘9：瞬间粘贴第 N 条并收起面板。
    func pasteClipAndHide(_ clip: ClipItem) {
        model.selectClip(clip.id, openCompanion: false)
        pasteTextBack(clip.content, fallbackToast: "已复制（⌘V 粘贴）")
    }

    /// ⇧↵：单独粘贴预览中高亮的字段。
    func pasteActiveFieldAndHide() {
        guard let value = model.activeFieldValue else { return }
        pasteTextBack(value, fallbackToast: "已复制字段（⌘V 粘贴）")
    }

    /// ⌘↵：回贴派发结果卡。
    func pasteDispatchResultAndHide() {
        guard let result = model.dispatchResult else { return }
        pasteTextBack(result.body, fallbackToast: "已复制结果（⌘V 粘贴）")
    }

    /// ⌘/：显示 / 关闭单卡片快捷键速查浮层。
    func toggleShortcutHelpOverlay() {
        if model.showShortcutHelp {
            model.showShortcutHelp = false
            return
        }
        if mainPanel?.isVisible != true {
            showMain()
        }
        model.overlayHostOnCompanion = NSApp.keyWindow === companionPanel
        model.showGroupPicker = false
        model.showShortcutHelp = true
    }

    /// 模拟 ⌘V（仅当进程已获辅助功能权限时调用）。
    static func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode: CGKeyCode = 0x09
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
