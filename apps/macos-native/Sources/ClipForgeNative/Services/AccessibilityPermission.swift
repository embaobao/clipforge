import AppKit
import ApplicationServices
import Foundation

/// macOS 辅助功能（Accessibility）权限助手：
/// 解决「直接打开系统设置但列表里根本没有 ClipForge」的痛点——调用 `AXIsProcessTrustedWithOptions`
/// 并传入 `kAXTrustedCheckOptionPrompt: true`，让系统自动将 `/Applications/ClipForge.app` 登记进列表并弹引导窗。
enum AccessibilityPermission {
    /// 当前进程是否已获得辅助功能授权。
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 现代 macOS 系统设置辅助功能深链（macOS 13+ / 14+ / 27），含旧版兼容回退。
    private static let paneURLs = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    ]

    /// 自动向系统请求授权（将当前 `.app` 登记进「辅助功能」列表并弹出系统提示），随后直达设置页。
    @discardableResult
    static func requestAndOpenSettings() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            openSettingsPane()
        }
        return trusted
    }

    /// 打开「系统设置 → 隐私与安全性 → 辅助功能」。
    static func openSettingsPane() {
        for raw in paneURLs {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    /// 在 Finder 中选中当前运行的应用包（便于拖拽进系统设置「辅助功能」列表）。
    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// 将当前应用包路径写入剪贴板（可在系统设置点 `+` 后按 `⌘⇧G` → `⌘V` 1 秒添加）。
    static func copyAppPath() -> String {
        let path = Bundle.main.bundleURL.path
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(path, forType: .string)
        return path
    }
}
