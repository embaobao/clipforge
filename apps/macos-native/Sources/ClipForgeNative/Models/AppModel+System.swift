import Foundation
import SwiftUI
import AppKit

// MARK: - Apple 备忘录 / 提醒事项 / 外观 / Toast

extension AppModel {
    // MARK: Apple 备忘录

    func syncNoteToAppleNotes(noteID: String) {
        guard let note = notes.first(where: { $0.id == noteID }) else { return }
        runNotesSync(note, successMessage: "已写入 Apple 备忘录「ClipForge」文件夹") {
            self.core.setNoteSynced(id: noteID, synced: true)
        }
    }

    func syncCurrentClipToAppleNotes() {
        guard let clip = currentClip else { return }
        let archived = NotesSync.archiveNote(for: clip)
        runNotesSync(archived, successMessage: "已同步至 Apple 备忘录「ClipForge」文件夹", onSuccess: {})
    }

    private func runNotesSync(_ note: NoteItem, successMessage: String, onSuccess: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = self.notesSync.sync(note: note)
            DispatchQueue.main.async {
                switch outcome {
                case .success:
                    onSuccess()
                    self.bump()
                    self.showToast(successMessage)
                case .failure(let error):
                    self.showToast("备忘录同步失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func dispatchNoteToClaudeCode(noteID: String) {
        guard let note = notes.first(where: { $0.id == noteID }) else { return }
        let synthetic = ClipItem(
            id: "note-\(note.id)", kind: "NOTE", groupID: nil, app: "Notes", time: note.updated,
            isFavorite: false, title: note.title, content: note.body, sense: nil, fields: [], diffAfter: ""
        )
        _ = dispatcher.dispatch(synthetic, to: .claudeCode)
        showToast("已派发至 Claude Code（MCP）")
    }

    // MARK: 提醒事项（EventKit）

    func toggleTodo(noteID: String, todoID: UUID) {
        guard let toggled = core.toggleTodo(noteID: noteID, todoID: todoID) else { return }
        bump()
        guard reminders.isAuthorized else {
            showToast(toggled.done ? "已勾选（授权提醒事项后可同步 iCloud）" : "已恢复未完成（仅本地）")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.reminders.sync(todo: toggled)
            if ok {
                self.core.markTodoSynced(noteID: noteID, todoID: todoID, synced: true)
                self.bump()
            }
            self.showToast(ok ? (toggled.done ? "已勾销并同步至 Apple 提醒事项" : "已恢复未完成并同步") : "已更新本地 Todo（提醒事项同步失败）")
        }
    }

    func requestRemindersAccess() {
        reminders.refreshStatus()
        if reminders.isDeniedOrRestricted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                NSWorkspace.shared.open(url)
            }
            showToast("请在系统设置中允许 ClipForge 访问提醒事项")
            return
        }
        if reminders.isAuthorized {
            showToast("EventKit 已授权 · \(reminders.statusText)")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.reminders.requestAccess()
            self.showToast(granted ? "已获得提醒事项访问权限" : "未获得提醒事项访问权限")
        }
    }

    func refreshRemindersStatus() {
        reminders.refreshStatus()
        showToast("提醒事项授权：\(reminders.statusText)")
    }

    // MARK: 外观 / 模糊

    func setTheme(_ mode: ThemeMode) {
        themeMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "cf.theme")
        onThemeChanged?(mode)
    }

    func setBlur(_ value: Double) {
        let clamped = min(max(value, 16), 64)
        blurPx = clamped
        UserDefaults.standard.set(clamped, forKey: "cf.blurPx")
    }

    // MARK: 自定义热键 / 列表密度 / 轻量音效 / OCR 引擎

    /// 菜单栏展示用的当前唤起快捷键短名（自定义时显示录制符号串）。
    var hotKeyShortTitle: String {
        if hotKeyPreset == .custom, let customHotKey { return customHotKey.display }
        return hotKeyPreset.shortTitle
    }

    /// 录制并热注册自定义全局快捷键：先校验裸键与常见系统冲突，再持久化并触发 Carbon 重注册。
    func recordCustomHotKey(_ hotKey: CustomHotKey) {
        guard CustomHotKey.isValid(keyCode: hotKey.keyCode, modifiers: hotKey.carbonModifiers) else {
            hotKeyError = "快捷键无效：至少需要一个修饰键（⌘ / ⌃ / ⌥ / ⇧），且主键需为普通按键"
            return
        }
        if let hint = CustomHotKey.conflictHint(keyCode: hotKey.keyCode, modifiers: hotKey.carbonModifiers) {
            hotKeyError = hint
            return
        }
        customHotKey = hotKey
        hotKey.save()
        hotKeyPreset = .custom
        HotKeyPreset.custom.save()
        hotKeyError = nil
        onHotKeyChanged?(.custom)
        showToast("自定义快捷键已生效：\(hotKey.display)")
    }

    /// 切换列表密度并持久化到 `cf.density`，主面板列表实时生效。
    func setListDensity(_ density: ListDensity) {
        guard listDensity != density else { return }
        listDensity = density
        density.save()
    }

    /// 开关轻量系统音效（`cf.soundEffects` 持久化），默认关闭。
    func setSoundEffectsEnabled(_ enabled: Bool) {
        soundEffectsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "cf.soundEffects")
    }

    /// 复制 / 回贴时按开关轻响一声（Pop / Tink）；关闭状态与单测环境静默。
    func playFeedbackSound() {
        guard soundEffectsEnabled, !Self.isRunningUnitTests else { return }
        let sound = NSSound(named: NSSound.Name("Pop")) ?? NSSound(named: NSSound.Name("Tink"))
        sound?.play()
    }

    /// 切换图片 OCR 引擎（离线 Vision / 兼容多模态网关）并持久化到 `cf.ocr.mode`。
    func setOCRMode(_ mode: OCRMode) {
        guard ocrMode != mode else { return }
        ocrMode = mode
        mode.save()
        showToast("OCR 引擎已切换为 \(mode.shortTitle)")
    }

    // MARK: Toast

    /// 显示吐司；`undo` 为右侧动作（默认标题「撤销」，权限引导等场景用 `actionTitle` 自定义标题）。
    func showToast(_ message: String, undo: (() -> Void)? = nil, actionTitle: String? = nil, duration: TimeInterval? = nil) {
        let state = ToastState(message: message, undo: undo, actionTitle: actionTitle, duration: duration ?? (undo != nil ? 4.0 : 1.7))
        withAnimation(DesignTokens.ease) { toast = state }
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.toast?.id == state.id else { return }
            self.dismissToast()
        }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + state.duration, execute: item)
    }

    func dismissToast() {
        toastWorkItem?.cancel()
        withAnimation(DesignTokens.ease) { toast = nil }
    }

    func performUndo() {
        let action = toast?.undo
        dismissToast()
        action?()
    }
}
