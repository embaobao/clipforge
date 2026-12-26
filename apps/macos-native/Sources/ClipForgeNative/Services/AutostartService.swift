import Foundation
import ServiceManagement

/// 开机自启操作结果：调试构建 / 非 .app 包安全拒绝，不污染登录项。
enum AutostartResult: Equatable, Sendable {
    case enabled(method: String)
    case disabled
    case debugBuildUnsupported(String)
    case failed(String)
}

/// 开机自启服务：
/// - 正式签名包优先使用 macOS 14+ `SMAppService.mainApp`；
/// - 自签本地证书（如 `"ClipForge Dev"` 无 Developer ID TeamIdentifier）被 `SMAppService` 拒绝时，
///   改写用户级 `~/Library/LaunchAgents/dev.clipforge.native.plist`（标准 POSIX 登录项机制，零特权、可逆可查），
///   确保 `/Applications/ClipForge.app` 开机自启稳定可靠且不误报失败。
enum AutostartService {
    /// 调试构建拒绝文案。
    static let debugBuildMessage = "调试构建不可注册开机自启（请使用 /Applications/ClipForge.app）"

    /// LaunchAgent 标签（与 `CFBundleIdentifier` 保持一致）。
    static let launchAgentLabel = "dev.clipforge.native"

    /// 默认 LaunchAgent plist 路径：`~/Library/LaunchAgents/dev.clipforge.native.plist`。
    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    /// 判断给定 bundle 路径是否不可注册（含 `/.build/` 或非 `.app` 包）。
    static func isUnsupportedBundlePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.contains("/.build/") || !trimmed.hasSuffix(".app")
    }

    /// 当前运行 Bundle 是否处于不可注册环境。
    static var isUnsupportedBundle: Bool { isUnsupportedBundlePath(Bundle.main.bundlePath) }

    /// 当前是否已注册开机自启（兼容 SMAppService 与 LaunchAgent 两种生效方式）。
    static var isEnabled: Bool {
        guard !isUnsupportedBundle else { return false }
        if SMAppService.mainApp.status == .enabled { return true }
        return FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    /// 生成用户级 LaunchAgent plist 内容（`RunAtLoad = true`、`KeepAlive = false`）。
    static func buildLaunchAgentPlist(executablePath: String, label: String = launchAgentLabel) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive"
        ]
    }

    /// 写入 LaunchAgent plist 文件（测试可注入自定义目标路径）。
    static func writeLaunchAgent(executablePath: String, to url: URL = launchAgentURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dict = buildLaunchAgentPlist(executablePath: executablePath)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    /// 移除 LaunchAgent plist 文件（不存在时幂等成功）。
    static func removeLaunchAgent(at url: URL = launchAgentURL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// 开启 / 关闭开机自启；优先 `SMAppService`，遇自签限制则落盘用户级 `LaunchAgent`。
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> AutostartResult {
        guard !isUnsupportedBundle else {
            return .debugBuildUnsupported(debugBuildMessage)
        }
        if enabled {
            do {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .enabled {
                    try? removeLaunchAgent()
                    return .enabled(method: "SMAppService")
                }
            } catch {
                // 自签证书（无 TeamIdentifier）常被 BTM 拒绝，转走用户级 LaunchAgent 并明确返回方式。
            }
            guard let execPath = Bundle.main.executablePath, !execPath.isEmpty else {
                return .failed("未找到可执行文件路径")
            }
            do {
                try writeLaunchAgent(executablePath: execPath)
                return .enabled(method: "LaunchAgent")
            } catch {
                return .failed("写入 LaunchAgent 失败：\(error.localizedDescription)")
            }
        } else {
            var smError: String?
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                do {
                    try SMAppService.mainApp.unregister()
                } catch {
                    smError = error.localizedDescription
                }
            }
            do {
                try removeLaunchAgent()
                return .disabled
            } catch {
                return .failed(smError ?? error.localizedDescription)
            }
        }
    }
}
