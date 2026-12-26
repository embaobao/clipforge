import Foundation
import AppKit

/// 条目写入剪贴板的目标形态。
enum ClipWriteForm {
    /// 原格式：文件 → 图片 → HTML / RTF → 纯文本。
    case original
    /// 仅图片位图（单张图片文件条目也可另存为真图片）。
    case image
    /// 纯文本（⇧↵ 语义：文件条目即换行分隔的绝对路径）。
    case plainText
    /// 仅换行分隔的绝对文件路径字符串（「复制文件路径」）。
    case filePaths
}

/// 外部 Agent 派发：Cursor DeepLink、Claude Code / Codex CLI 安全剪贴板载荷。
/// Apple 备忘录归档由 AppModel 走 NotesSync 异步执行，避免阻塞主线程。
final class ExternalDispatcher {
    private let pasteboard: NSPasteboard

    /// 注入剪贴板便于单测隔离；默认使用系统通用剪贴板。
    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// 将文本写入系统剪贴板（回贴 / 载荷）。
    @discardableResult
    func copyToPasteboard(_ text: String) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    // MARK: - 条目复制 / 回贴

    /// 按条目附件类型写入剪贴板（调用方负责 `clipboardWatcher.markSelfWrite()` 防自采）：
    /// - 文件：`NSURL` 文件对象（Finder / 微信 / Slack 粘贴为真文件）并附带换行分隔绝对路径（终端 / 编辑器粘贴为路径）；
    /// - 图片：`public.png` + `public.tiff` 真实位图（微信 / Figma / 备忘录直接粘贴为图片，而非空文本或路径字符串）；
    /// - 文本 / 富文本：保持 HTML / RTF + 纯文本原格式。
    @discardableResult
    func writeClip(_ clip: ClipItem, as form: ClipWriteForm) -> Bool {
        switch form {
        case .plainText:
            return copyToPasteboard(clip.content)
        case .filePaths:
            guard !clip.filePaths.isEmpty else { return false }
            return copyToPasteboard(clip.filePaths.joined(separator: "\n"))
        case .image:
            guard let imageFile = clip.imageFile else { return false }
            return writeImage(file: imageFile)
        case .original:
            if !clip.filePaths.isEmpty { return writeFileURLs(clip.filePaths) }
            if let imageFile = clip.imageFile { return writeImage(file: imageFile) }
            return writeRichText(clip)
        }
    }

    /// 写入真实文件：仅仍存在的文件写 `NSURL`（已移动项不写，避免目标应用粘贴失败）；全部路径同时写入纯文本。
    private func writeFileURLs(_ paths: [String]) -> Bool {
        pasteboard.clearContents()
        let urls = ClipAttachments.existingURLs(paths).map { $0 as NSURL }
        if !urls.isEmpty && !pasteboard.writeObjects(urls) { return false }
        return pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
    }

    /// 写入真实图片位图：PNG 文件直接按字节写入（无损、零转码），同时附带 TIFF 兼容只识别 TIFF 的应用。
    private func writeImage(file: String) -> Bool {
        let png: Data?
        if (file as NSString).pathExtension.lowercased() == "png" {
            png = try? Data(contentsOf: URL(fileURLWithPath: file))
        } else {
            png = NSImage(contentsOfFile: file)?.tiffRepresentation
                .flatMap { NSBitmapImageRep(data: $0) }?
                .representation(using: .png, properties: [:])
        }
        guard let png, !png.isEmpty, let tiff = NSImage(contentsOfFile: file)?.tiffRepresentation else { return false }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        pasteboard.setData(tiff, forType: .tiff)
        return true
    }

    /// 写入富文本 / 纯文本：HTML / RTF 原文并附带纯文本回退，普通文本仅写纯文本。
    private func writeRichText(_ clip: ClipItem) -> Bool {
        pasteboard.clearContents()
        if let html = clip.html, !html.isEmpty {
            pasteboard.setString(html, forType: .html)
            if !clip.content.isEmpty { pasteboard.setString(clip.content, forType: .string) }
            return true
        }
        if let rtf = clip.rtf, !rtf.isEmpty {
            pasteboard.setData(Data(rtf.utf8), forType: .rtf)
            if !clip.content.isEmpty { pasteboard.setString(clip.content, forType: .string) }
            return true
        }
        return pasteboard.setString(clip.content, forType: .string)
    }

    func payload(for clip: ClipItem, agent: ExternalAgent) -> String {
        switch agent {
        case .ompACP, .piCLI:
            return clip.content
        case .claudeCode:
            return "[ClipForge → Claude Code MCP]\n\(clip.content)"
        case .cursor:
            return clip.content
        case .codexCLI:
            return "[ClipForge → Codex CLI · stdin 单次]\n\(clip.content)"
        case .appleNotes:
            return clip.content
        }
    }

    /// Cursor DeepLink 构造（URLComponents 自动完成 query 编码）。
    func cursorDeepLink(for text: String) -> URL? {
        var components = URLComponents()
        components.scheme = "cursor"
        components.host = "anysphere.cursor-deeplink"
        components.path = "/prompt"
        components.queryItems = [URLQueryItem(name: "text", value: text)]
        return components.url
    }

    /// 同步派发：Cursor 优先 DeepLink；Claude Code / Codex CLI 写入剪贴板安全载荷。
    func dispatch(_ clip: ClipItem, to agent: ExternalAgent) -> DispatchOutcome {
        switch agent {
        case .ompACP, .piCLI:
            let text = payload(for: clip, agent: agent)
            _ = copyToPasteboard(text)
            return DispatchOutcome(
                success: true,
                head: "已准备 → \(agent.displayName)",
                body: "已复制 \(clip.content.count) 字符载荷（CLI 回退通道）。",
                toast: "已复制载荷，可在终端执行"
            )

        case .cursor:
            let text = payload(for: clip, agent: agent)
            if let url = cursorDeepLink(for: text), NSWorkspace.shared.open(url) {
                return DispatchOutcome(
                    success: true,
                    head: "已派发 → Cursor",
                    body: "已传递 \(clip.content.count) 字符上下文（无闲聊、单次执行）。",
                    toast: "已连接并派发至 Cursor"
                )
            }
            _ = copyToPasteboard(text)
            return DispatchOutcome(
                success: false,
                head: "已派发 → Cursor",
                body: "未检测到 Cursor DeepLink，已改为剪贴板安全载荷（\(clip.content.count) 字符）。",
                toast: "已复制载荷，可在 Cursor 中粘贴"
            )

        case .claudeCode, .codexCLI:
            let text = payload(for: clip, agent: agent)
            _ = copyToPasteboard(text)
            return DispatchOutcome(
                success: true,
                head: "已派发 → \(agent.displayName)",
                body: "已传递 \(clip.content.count) 字符上下文（剪贴板安全载荷，无闲聊、单次执行）。",
                toast: "已连接并派发至 \(agent.displayName)"
            )

        case .appleNotes:
            return DispatchOutcome(
                success: true,
                head: "正在归档 → Apple 备忘录",
                body: "通过 NSAppleScript 幂等写入「ClipForge」文件夹，请稍候…",
                toast: "正在归档至 Apple 备忘录"
            )
        }
    }
}
