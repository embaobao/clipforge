import AppKit

// MARK: - 唤起前应用记忆、回贴与搜索框聚焦

/// 回贴计划：按权限与目标状态区分真实结果，绝不把「仅复制」伪装成「已回贴」。
enum PasteBackPlan: Equatable, Sendable {
    /// 自动回贴到原应用（已获辅助功能权限且原应用可用）。
    case autoPaste
    /// 缺少辅助功能权限：内容已暂存剪贴板，需引导授权。
    case needsAccessibility
    /// 没有可回贴的原应用（未记录 / 已退出 / 为自身）：内容已暂存剪贴板。
    case noTarget

    /// 纯判定：权限优先于目标存在性。
    static func resolve(trusted: Bool, hasTarget: Bool) -> PasteBackPlan {
        if !trusted { return .needsAccessibility }
        return hasTarget ? .autoPaste : .noTarget
    }
}

extension PanelManager {
    /// 在激活自身前记录外部前台应用，用于粘贴后回贴与 ⌥2「来源应用」上下文；自身进程绝不覆盖 `previousApp`。
    func recordPreviousAppIfNeeded() {
        guard let front = NSWorkspace.shared.frontmostApplication, !Self.isOwnProcess(front) else { return }
        previousApp = front
        model.spotlightSourceApp = front.localizedName
    }

    /// 是否为 ClipForge 自身：PID 相同，或 bundle id 相同（自身无 bundle id 时仅比较 PID，避免误判无 bundle id 的外部应用）。
    static func isOwnProcess(
        pid: pid_t,
        bundleID: String?,
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        if pid == selfPID { return true }
        guard let selfBundleID else { return false }
        return bundleID == selfBundleID
    }

    /// 是否为 ClipForge 自身（便捷重载）。
    static func isOwnProcess(_ app: NSRunningApplication) -> Bool {
        isOwnProcess(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    /// 当前可回贴的原应用：已记录、未退出且不是自身。
    var pasteBackTarget: NSRunningApplication? {
        guard let previousApp, !previousApp.isTerminated, !Self.isOwnProcess(previousApp) else { return nil }
        return previousApp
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

    /// 把文本写入剪贴板并尝试回贴；无法自动回贴时按 `PasteBackPlan` 给出明确提示。
    func pasteTextBack(_ text: String, copiedToast: String) {
        _ = model.copyToPasteboardMarked(text)
        pasteBackOrPrompt(copiedToast: copiedToast)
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
    /// `plainText=true` 仅写纯文本（文件条目即换行分隔的绝对路径）；回贴目标应用命中「纯文本」规则时同样只写纯文本。
    /// 写入后立即 `markSelfWrite`，防止自身回贴被再次采集。
    func pasteClipBack(_ clip: ClipItem, plainText: Bool) {
        // 显式 ⇧↵ 纯文本优先；否则按回贴目标应用规则判定（仅在回贴时读一次规则，不轮询）。
        let forcePlain = plainText
            || AppRuleMatcher.shouldForcePlainTextPaste(bundleID: pasteBackTarget?.bundleIdentifier, rules: AppRulesStore.shared.load())
        let form: ClipWriteForm = forcePlain ? .plainText : .original
        let wrote = model.dispatcher.writeClip(clip, as: form)
        clipboardWatcherMarkSelfWrite()
        guard wrote else {
            model.showToast("写入剪贴板失败")
            return
        }
        // 先标记自写防自采，再置顶并让 Rust SQLite 递增 copy_count / lastSeenAt。
        model.touchClipAfterCopy(clip)
        model.playFeedbackSound()
        pasteBackOrPrompt(copiedToast: AppModel.copyToast(for: clip, form: form))
    }

    /// 回贴总入口：有权限且原应用可用 → 隐去面板、激活原应用、等待焦点交接后派发 ⌘V（成功不弹「已复制」吐司，仅音效）；
    /// 否则按 `PasteBackPlan` 给出与真实结果一致的明确提示，并提供直达系统设置的入口。
    func pasteBackOrPrompt(copiedToast: String) {
        let target = pasteBackTarget
        switch PasteBackPlan.resolve(trusted: AXIsProcessTrusted(), hasTarget: target != nil) {
        case .autoPaste:
            guard let target else { return }
            hideQuickPanels()
            Self.activateThenPaste(
                into: target,
                isFrontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier },
                onTimeout: { [weak self] in self?.model.showToast("\(copiedToast) · 原应用未能成为前台，可 ⌘V 粘贴") }
            )
        case .needsAccessibility:
            model.showToast(
                "需开启辅助功能权限才能自动回贴（已暂存剪贴板，可 ⌘V 粘贴）",
                undo: openAccessibilitySettings, actionTitle: "打开设置", duration: 6
            )
        case .noTarget:
            model.showToast("\(copiedToast) · 未找到可回贴的原应用，可 ⌘V 粘贴")
        }
    }

    /// 直达「系统设置 → 隐私与安全性 → 辅助功能」。
    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// 激活原应用并等待焦点交接后派发 ⌘V：每 16ms 检查其是否成为 frontmost，成为后至少稳定 60ms 再发送；
    /// 最长等待 400ms，仍未成为 frontmost 则放弃（避免把内容贴进错误的应用）并回调 `onTimeout`。
    static func activateThenPaste(
        into target: NSRunningApplication,
        isFrontmost: @escaping () -> Bool,
        sendPaste: @escaping () -> Void = PanelManager.postCommandV,
        onTimeout: @escaping () -> Void = {}
    ) {
        _ = target.activate(options: [])
        let start = DispatchTime.now()
        var frontmostSince: DispatchTime?
        func tick() {
            let now = DispatchTime.now()
            let elapsed = Double(now.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
            if isFrontmost() {
                if frontmostSince == nil { frontmostSince = now }
                let stable = Double(now.uptimeNanoseconds - (frontmostSince ?? now).uptimeNanoseconds) / 1_000_000_000
                if stable >= 0.06 { sendPaste(); return }
            } else {
                frontmostSince = nil
                if elapsed >= 0.4 { onTimeout(); return }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: tick)
        }
        tick()
    }

    private func clipboardWatcherMarkSelfWrite() {
        model.clipboardWatcher?.markSelfWrite()
    }

    /// ⇧↵：单独粘贴预览中高亮的字段。
    func pasteActiveFieldAndHide() {
        guard let value = model.activeFieldValue else { return }
        pasteTextBack(value, copiedToast: "已复制字段")
    }

    /// ⌘↵：回贴派发结果卡。
    func pasteDispatchResultAndHide() {
        guard let result = model.dispatchResult else { return }
        pasteTextBack(result.body, copiedToast: "已复制结果")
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
