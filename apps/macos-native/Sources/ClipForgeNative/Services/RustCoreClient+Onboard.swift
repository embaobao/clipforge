import Foundation
import CClipForgeCore

/// Rust Core Onboard C ABI 封装：统一配置、Skills 扫描安装、输出反吐校验与 MCP 注册表/分发。
extension RustCoreClient {
    /// 默认统一配置路径：遵循 `CLIPFORGE_NATIVE_CONFIG`，否则落到 ClipForgeNative 独立目录。
    static var defaultAppConfigPath: String {
        if let override = ProcessInfo.processInfo.environment["CLIPFORGE_NATIVE_CONFIG"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForgeNative/app-config.json")
            .path
    }

    /// 默认配置目录（热同步监听目录）。
    static var defaultAppConfigDirectory: String {
        URL(fileURLWithPath: defaultAppConfigPath).deletingLastPathComponent().path
    }

    /// 读取统一配置与合并后的预设列表；文件不存在时核心安全回退默认值。
    func loadAppConfig(path: String = RustCoreClient.defaultAppConfigPath) throws -> AppConfigResponse {
        let json = try Self.encode(AppConfigPathInput(path: path))
        let ptr = json.withCString { clipforge_core_load_app_config($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: AppConfigResponse.self)
    }

    /// 按顶层字段补丁更新统一配置并原子落盘（revision 单调递增）。
    @discardableResult
    func patchAppConfig(
        _ patch: [String: Any],
        path: String = RustCoreClient.defaultAppConfigPath
    ) throws -> AppConfigResponse {
        let json = try Self.jsonString(["path": path, "patch": patch])
        let ptr = json.withCString { clipforge_core_patch_app_config($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: AppConfigResponse.self)
    }

    /// 只读扫描本机默认 Skill 目录与额外根目录（深度 ≤2）。
    func scanSkills(extraRoots: [String] = []) throws -> [SkillInfoModel] {
        let json = try Self.encode(SkillsScanInput(extraRoots: extraRoots))
        let ptr = json.withCString { clipforge_core_scan_skills($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: SkillScanResponse.self).skills
    }

    /// 把指定 Skill 安装为提示词预设与插件记录（幂等原子写盘）。
    @discardableResult
    func installSkills(
        skillIds: [String],
        extraRoots: [String] = [],
        path: String = RustCoreClient.defaultAppConfigPath
    ) throws -> AppConfigResponse {
        let input = InstallSkillsInput(path: path, skillIds: skillIds, extraRoots: extraRoots)
        let json = try Self.encode(input)
        let ptr = json.withCString { clipforge_core_install_skills($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: AppConfigResponse.self)
    }

    /// 校验模型输出是否可安全回写；`expectRedacted` 为 true 时检测密钥回泄。
    func validateOutput(
        original: String,
        output: String,
        expectRedacted: Bool = true
    ) throws -> OutputValidationModel {
        let input = ValidateOutputInput(original: original, output: output, expectRedacted: expectRedacted)
        let json = try Self.encode(input)
        let ptr = json.withCString { clipforge_core_validate_output($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: OutputValidationResponse.self).validation
    }

    /// 列出标准 MCP 注册表全部工具（与 `clipforge-mcp` 共用同一份定义）。
    func mcpListTools() throws -> [McpToolSpecModel] {
        let ptr = clipforge_core_mcp_list_tools()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: McpToolsResponse.self).tools
    }

    /// 通过 Rust 核心处理一条 JSON-RPC 2.0 MCP 请求。
    func mcpHandle(
        request: [String: Any],
        path: String = RustCoreClient.defaultAppConfigPath
    ) throws -> McpHandleResponse {
        let json = try Self.jsonString(["path": path, "request": request])
        let ptr = json.withCString { clipforge_core_mcp_handle($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: McpHandleResponse.self)
    }

    /// 把字典序列化为 C ABI 所需的 UTF-8 JSON 字符串。
    private static func jsonString(_ object: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else {
            throw RustCoreError.invalidEncoding
        }
        return json
    }
}

private struct AppConfigPathInput: Encodable, Sendable {
    let path: String
}

private struct SkillsScanInput: Encodable, Sendable {
    let extraRoots: [String]
}

private struct InstallSkillsInput: Encodable, Sendable {
    let path: String
    let skillIds: [String]
    let extraRoots: [String]
}

private struct ValidateOutputInput: Encodable, Sendable {
    let original: String
    let output: String
    let expectRedacted: Bool
}
