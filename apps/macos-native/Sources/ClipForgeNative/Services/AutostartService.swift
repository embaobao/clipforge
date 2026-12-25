import Foundation
import ServiceManagement

/// 开机自启操作结果：调试构建 / 非 .app 包安全拒绝，不污染登录项。
enum AutostartResult: Equatable, Sendable {
    case enabled
    case disabled
    case debugBuildUnsupported(String)
    case failed(String)
}

/// macOS 14+ `SMAppService.mainApp` 封装：严格防护 `.build/` 调试构建与非 `.app` 包。
enum AutostartService {
    /// 调试构建拒绝文案。
    static let debugBuildMessage = "调试构建不可注册开机自启（请使用 .app 安装包）"

    /// 判断给定 bundle 路径是否不可注册（含 `/.build/` 或非 `.app` 包）。
    static func isUnsupportedBundlePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.contains("/.build/") || !trimmed.hasSuffix(".app")
    }

    /// 当前运行 Bundle 是否处于不可注册环境。
    static var isUnsupportedBundle: Bool { isUnsupportedBundlePath(Bundle.main.bundlePath) }

    /// 当前是否已注册开机自启（调试构建恒为 false）。
    static var isEnabled: Bool {
        guard !isUnsupportedBundle else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// 开启 / 关闭开机自启；调试构建直接返回提示，不调用注册 API。
    @discardableResult
    static func setEnabled(_ enabled: Bool) -> AutostartResult {
        guard !isUnsupportedBundle else {
            return .debugBuildUnsupported(debugBuildMessage)
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                return .enabled
            } else {
                try SMAppService.mainApp.unregister()
                return .disabled
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
