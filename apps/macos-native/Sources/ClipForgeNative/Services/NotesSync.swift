import Foundation
import AppKit

/// Apple 备忘录同步：真实调用 NSAppleScript，按 `clipforge-id:<id>` 幂等写入 `ClipForge` 文件夹。
/// HTML 与 AppleScript 字符串字面量均做安全转义，避免脚本注入。
final class NotesSync {
    static let folderName = "ClipForge"

    enum SyncError: LocalizedError {
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .executionFailed(let message): return message
            }
        }
    }

    /// HTML 文本安全转义（防注入）。
    static func htmlEscape(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// AppleScript 字符串字面量安全转义（反斜杠、双引号、换行）。
    static func appleScriptString(_ input: String) -> String {
        let escaped = input
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }

    /// 构建 HTML 正文（标题 + 逐行转义正文 + 可见幂等标记）。
    static func htmlBody(title: String, markdown: String, marker: String) -> String {
        let escapedTitle = htmlEscape(title.replacingOccurrences(of: "\n", with: " "))
        let lines = markdown.components(separatedBy: "\n").map { htmlEscape($0) }.joined(separator: "<br>")
        let escapedMarker = htmlEscape(marker)
        return "<html><head><meta charset=\"utf-8\"></head><body>"
            + "<h1>\(escapedTitle)</h1>"
            + "<div>\(lines)</div>"
            + "<div style=\"color:#8f96a6;font-size:10px\">\(escapedMarker)</div>"
            + "</body></html>"
    }

    /// 生成幂等 AppleScript：查找/创建 `ClipForge` 文件夹，按 marker 更新或新建备忘录。
    static func script(noteTitle: String, html: String, marker: String) -> String {
        let folder = appleScriptString(folderName)
        let title = appleScriptString(noteTitle.replacingOccurrences(of: "\n", with: " "))
        let body = appleScriptString(html)
        let markerText = appleScriptString(marker.replacingOccurrences(of: "\n", with: " "))
        return """
        tell application "Notes"
            set folderName to \(folder)
            set targetFolder to missing value
            repeat with f in folders
                if name of f is folderName then
                    set targetFolder to f
                    exit repeat
                end if
            end repeat
            if targetFolder is missing value then
                set targetFolder to make new folder with properties {name:folderName}
            end if
            set markerText to \(markerText)
            set targetNote to missing value
            repeat with n in notes of targetFolder
                if (body of n contains markerText) then
                    set targetNote to n
                    exit repeat
                end if
            end repeat
            set htmlBody to \(body)
            if targetNote is missing value then
                make new note at targetFolder with properties {name:\(title), body:htmlBody}
            else
                set body of targetNote to htmlBody
                set name of targetNote to \(title)
            end if
        end tell
        """
    }

    /// 将随记同步至 Apple 备忘录 `ClipForge` 文件夹（幂等更新）。
    func sync(note: NoteItem) -> Result<String, Error> {
        let marker = "clipforge-id:\(note.id)"
        let html = Self.htmlBody(title: note.title, markdown: note.body, marker: marker)
        let source = Self.script(noteTitle: note.title, html: html, marker: marker)
        return execute(source)
    }

    /// 将剪贴板条目归档为备忘录（ID 稳定，重复归档不产生重复笔记）。
    func archiveClip(_ clip: ClipItem) -> Result<String, Error> {
        let note = Self.archiveNote(for: clip)
        return sync(note: note)
    }

    static func archiveNote(for clip: ClipItem) -> NoteItem {
        NoteItem(
            id: "clip-\(clip.id)",
            category: .prompt,
            title: "\(clip.app) · \(String(clip.title.prefix(28)))",
            updated: "刚刚",
            syncedNotes: false,
            preview: String(clip.content.prefix(60)),
            body: clip.content,
            todos: []
        )
    }

    private func execute(_ source: String) -> Result<String, Error> {
        guard let script = NSAppleScript(source: source) else {
            return .failure(SyncError.executionFailed("无法创建 AppleScript"))
        }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "AppleScript 执行失败"
            return .failure(SyncError.executionFailed(message))
        }
        return .success(result.stringValue ?? "")
    }
}
