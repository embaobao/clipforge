import Foundation
import AppKit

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
