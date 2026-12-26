import AppKit

// MARK: - 唤起前应用记忆、回贴与搜索框聚焦

extension PanelManager {
    /// 在激活自身前记录外部前台应用，用于粘贴后回贴。
    func recordPreviousAppIfNeeded() {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        previousApp = front
    }

    /// 延迟发出搜索框聚焦请求，并由 AppKit helper 2-tick 直接寻焦，确保窗口成为 key 后可直接打字。
    func postFocusSearch(selectAll: Bool) {
        focusSearchField(selectAll: selectAll)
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
    func pasteCurrentClipAndHide(plainText: Bool = false) {
        guard let clip = model.currentClip else {
            model.showToast("没有可粘贴的条目")
            return
        }
        pasteClipBack(clip, plainText: plainText)
    }

    /// ⌘1–⌘9：瞬间粘贴第 N 条并收起面板。
    func pasteClipAndHide(_ clip: ClipItem, plainText: Bool = false) {
        model.selectClip(clip.id, openCompanion: false)
        pasteClipBack(clip, plainText: plainText)
    }

    /// 原格式回贴：文件（真文件 + 路径文本）/ 图片（真实位图）/ HTML / RTF 按原类型写入剪贴板；
    /// `plainText=true` 仅写纯文本（文件条目即换行分隔的绝对路径）。写入后立即 `markSelfWrite`，防止自身回贴被再次采集。
    func pasteClipBack(_ clip: ClipItem, plainText: Bool) {
        let form: ClipWriteForm = plainText ? .plainText : .original
        let wrote = model.dispatcher.writeClip(clip, as: form)
        clipboardWatcherMarkSelfWrite()
        guard wrote else {
            model.showToast("写入剪贴板失败")
            return
        }
        // 先标记自写防自采，再置顶并让 Rust SQLite 递增 copy_count / lastSeenAt。
        model.touchClipAfterCopy(clip)
        model.playFeedbackSound()
        let fallback = "\(AppModel.copyToast(for: clip, form: form))（⌘V 粘贴）"
        guard AXIsProcessTrusted(),
              let target = previousApp,
              !target.isTerminated,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            model.showToast(fallback)
            return
        }
        hideQuickPanels()
        _ = target.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Self.postCommandV()
        }
    }

    private func clipboardWatcherMarkSelfWrite() {
        model.clipboardWatcher?.markSelfWrite()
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
