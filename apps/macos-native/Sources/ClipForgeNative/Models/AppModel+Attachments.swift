import AppKit
import Foundation

/// 附件条目（图片 / 文件）的复制与 Finder 定位：统一经 `ExternalDispatcher` 按形态写剪贴板，
/// 写后标记自身写回，避免监听器把回贴内容再次采集。
extension AppModel {
    /// 按形态复制条目：图片写真实位图、文件写 `NSURL` + 路径文本、文本 / 富文本保持原样；
    /// 写后标记自身写回，成功即置顶并累计复制次数。`toast` 缺省按形态给出中文提示。
    @discardableResult
    func copyClip(_ clip: ClipItem, form: ClipWriteForm = .original, toast: String? = nil) -> Bool {
        let ok = dispatcher.writeClip(clip, as: form)
        clipboardWatcher?.markSelfWrite()
        if ok {
            playFeedbackSound()
            touchClipAfterCopy(clip)
        }
        let message: String
        if !ok {
            message = "写入剪贴板失败"
        } else if form == .original, !clip.filePaths.isEmpty, ClipAttachments.existingURLs(clip.filePaths).isEmpty {
            message = "文件已移动 · 仅复制了路径"
        } else {
            message = toast ?? Self.copyToast(for: clip, form: form)
        }
        showToast(message)
        return ok
    }

    /// 复制成功后的中文提示（按写入形态，与实际写入内容一致）。
    static func copyToast(for clip: ClipItem, form: ClipWriteForm) -> String {
        switch form {
        case .image: return "已复制图片"
        case .filePaths: return "已复制文件路径"
        case .plainText: return clip.filePaths.isEmpty ? "已复制纯文本" : "已复制文件路径"
        case .original:
            if !clip.filePaths.isEmpty { return "已复制文件" }
            if clip.imageFile != nil { return "已复制图片" }
            return clip.html != nil || clip.rtf != nil ? "已复制原格式" : "已复制"
        }
    }

    /// 「复制文件路径」：文件条目写入换行分隔的绝对路径；正文为本地路径的文本条目直接复制该路径。
    func copyFilePaths(_ clip: ClipItem) {
        if !clip.filePaths.isEmpty {
            copyClip(clip, form: .filePaths)
            return
        }
        guard let path = ClipAttachments.primaryPath(for: clip) else {
            showToast("当前条目没有文件路径")
            return
        }
        _ = copyToPasteboardMarked(path)
        showToast("已复制文件路径")
    }

    /// 「在 Finder 显示」：选中仍存在的文件（图片条目定位到图片文件；正文路径条目定位到该路径）；
    /// 数量过多时只定位首个文件所在文件夹；全部已移动则提示。
    func revealClipInFinder(_ clip: ClipItem) {
        var targets = ClipAttachments.existingURLs(clip.filePaths)
        if targets.isEmpty, let imageFile = clip.imageFile, FileManager.default.fileExists(atPath: imageFile) {
            targets = [URL(fileURLWithPath: imageFile)]
        }
        if targets.isEmpty, let local = ClipAttachments.localPath(in: clip.content) {
            targets = [URL(fileURLWithPath: local)]
        }
        guard let first = targets.first else {
            showToast("文件已移动或删除")
            return
        }
        if targets.count > 32 { targets = [first.deletingLastPathComponent()] }
        NSWorkspace.shared.activateFileViewerSelecting(targets)
    }
}

// MARK: - 打开方式（⌘O / 右键菜单 / 打开方式下拉）

extension AppModel {
    /// ⌘O：当前条目（详情页以展示条目为准）用系统默认打开：链接 → 默认浏览器，文件 / 文件夹 → 默认应用。
    func openCurrentClipDefault() {
        guard let clip = displayedCompanionClip ?? currentClip else {
            showToast("没有可打开的条目")
            return
        }
        openClip(clip, with: nil)
    }

    /// 打开条目：`target == nil` 走系统默认；无可打开内容时明确提示。
    func openClip(_ clip: ClipItem, with target: OpenTargetApp?) {
        guard let subject = OpenTargets.subject(for: clip) else {
            showToast("当前条目没有可打开的链接或文件")
            return
        }
        openSubject(subject, with: target)
    }

    /// 按可打开对象执行：目标未启用 / 不适用该范围时提示；失败原因（文件不存在或已移动 / 未安装）原样提示，绝不假装成功。
    func openSubject(_ subject: OpenSubject, with target: OpenTargetApp?) {
        guard let target, !target.isSystemDefault else {
            if let failure = OpenTargets.openDefault(subject) { showToast(failure) }
            return
        }
        guard target.enabled, target.supports(subject.scope) else {
            showToast("「\(target.name)」不适用于该内容或已停用")
            return
        }
        if let failure = OpenTargets.open(subject, with: target) { showToast(failure) }
    }
}
