import Foundation

/// 自动场景规则（camelCase 对齐 Rust `AutoSceneRule`）。
struct AutoSceneRuleModel: Codable, Equatable, Sendable {
    var id: String
    var label: String
    var matchKind: String = ""
    var presetId: String = ""
    var enabled: Bool = true
    var autoRun: Bool = false
}

/// 内容分组配置（对齐 Rust `GroupConfig`）。
struct GroupConfigModel: Codable, Equatable, Sendable {
    var id: String = ""
    var name: String = ""
    var rule: String = ""
}

/// 网关元数据：结构中不含明文 API Key，密钥由系统钥匙串托管。
struct GatewayConfigModel: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String = ""
    var model: String = ""
    var url: String = ""
    var isDefault: Bool = false
    var requiresKey: Bool = false
}

/// 翻译配置（对齐 Rust `TranslateConfig`，不含明文 Key；与 `app-config.json` 同源）。
struct TranslateConfigModel: Codable, Equatable, Sendable {
    var primaryGatewayId: String = "ollama"
    var fallbackGatewayId: String = "lmstudio"
    var freeFallbackEnabled: Bool = true
    var targetLang: String = "zh-CN"
    var translateCodeComments: Bool = false
    var timeoutMs: UInt64 = 8000
    var cacheTtlDays: UInt64 = 30
}

/// 已安装的本地 Skill 插件记录。
struct SkillPluginModel: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String = ""
    var description: String = ""
    var sourcePath: String = ""
    var enabled: Bool = true
    var linkedPresetIds: [String] = []
}

/// 统一应用配置（`app-config.json` 单源真值，对齐 Rust `AppConfig`）。
struct AppConfigModel: Codable, Equatable, Sendable {
    var version: Int = 1
    var revision: Int = 0
    var defaultChannel: String = "agent:omp"
    var oneClickTemplate: Bool = true
    var autoCopyResult: Bool = true
    var redactBeforeSend: Bool = true
    var autoScenes: [AutoSceneRuleModel] = []
    var groups: [GroupConfigModel] = []
    var gateways: [GatewayConfigModel] = []
    var customPresets: [PromptPresetModel] = []
    var disabledPresetIds: [String] = []
    var plugins: [SkillPluginModel] = []
    var onboarded: Bool = false
    var onboardedAt: String?
    var warning: String?
    /// 是否允许采集敏感内容（默认 false：命中密钥特征直接跳过不入库）。
    var captureSensitiveEnabled: Bool = false
    /// 是否采集图片并生成缩略图。
    var captureImagesEnabled: Bool = true
    /// 是否采集文件路径引用。
    var captureFilesEnabled: Bool = true
    /// 是否保留 HTML / RTF 富文本。
    var captureRichTextEnabled: Bool = true
    /// 排除采集的 App bundle id 列表（密码管理器等）。
    var excludedBundleIds: [String] = [
        "com.1password.1password", "com.agilebits.onepassword7",
        "com.apple.keychainaccess", "com.bitwarden.desktop", "org.keepassxc.keepassxc"
    ]
    /// 普通条目保留上限与回收站保留天数。
    var maxStoredItems: Int = 5000
    var trashRetentionDays: Int = 30
    /// 每日自动备份 / 开机自启 / 敏感遮罩 / 暂停监听开关。
    var autoBackupEnabled: Bool = true
    var launchAtLogin: Bool = false
    var privacyMaskSensitive: Bool = true
    var listenPaused: Bool = false
    /// 远端网关代理地址（本地回环始终直连）。
    var proxyUrl: String?
    /// 翻译配置（目标语言、代码注释开关、免费通道回退与缓存 TTL）。
    var translate: TranslateConfigModel = TranslateConfigModel()
}

/// 统一配置响应：配置 + 合并后的预设列表；安装 Skill 时附带 `installed`。
struct AppConfigResponse: Codable, Equatable, Sendable {
    var config: AppConfigModel
    var presets: [PromptPresetModel]
    var installed: [PromptPresetModel]?
}

/// 本地 Skills 扫描结果（对齐 Rust `SkillInfo`）。
struct SkillInfoModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var description: String
    var sourcePath: String
    var root: String
}

/// 输出校验问题项（`severity` 取 `warn` / `block`）。
struct ValidationIssueModel: Codable, Equatable, Sendable {
    var code: String
    var severity: String
    var message: String
    var detail: String?
}

/// 输出反吐校验结果（`status` 取 `ok` / `warn` / `block`）。
struct OutputValidationModel: Codable, Equatable, Sendable {
    var status: String
    var safeToAutoCopy: Bool
    var issues: [ValidationIssueModel]
    var missingPlaceholders: [String]
    var leakedSecretCount: Int
    var suggestedRetryConstraint: String?

    /// 是否完全通过校验。
    var isOK: Bool { status == "ok" }
    /// 是否存在需要人工确认的告警。
    var isWarn: Bool { status == "warn" }
    /// 是否命中阻断项（空输出 / 报错回吐 / 密钥回泄）。
    var isBlocked: Bool { status == "block" }
}

/// 通用 JSON 值：用于解码 MCP schema 与 JSON-RPC 响应，避免 `Any` 无法 Codable。
enum JSONValue: Decodable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的 JSON 值")
        }
    }

    var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    var objectValue: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
    var arrayValue: [JSONValue]? { if case .array(let value) = self { return value }; return nil }
    subscript(key: String) -> JSONValue? { objectValue?[key] }
    subscript(index: Int) -> JSONValue? {
        guard let values = arrayValue, values.indices.contains(index) else { return nil }
        return values[index]
    }
}

/// MCP 工具规格（对齐 Rust `McpToolSpec`）。
struct McpToolSpecModel: Decodable, Equatable, Sendable {
    var name: String
    var version: String
    var description: String
    var inputSchema: JSONValue
}

/// MCP 工具列表响应壳。
struct McpToolsResponse: Decodable, Sendable {
    var tools: [McpToolSpecModel]
}

/// MCP JSON-RPC 处理响应壳（`response` 为原始 JSON-RPC 响应对象）。
struct McpHandleResponse: Decodable, Equatable, Sendable {
    var version: Int?
    var response: JSONValue?
}

/// Skills 扫描响应壳。
struct SkillScanResponse: Decodable, Sendable {
    var skills: [SkillInfoModel]
}

/// 输出校验响应壳。
struct OutputValidationResponse: Decodable, Sendable {
    var validation: OutputValidationModel
}

/// 派发通道：持久化为 `gateway:<id>` 或 `agent:<omp|pi|claude|...>`，与 `app-config.json` 同源。
enum DispatchChannel: Equatable, Hashable, Sendable, RawRepresentable, Identifiable {
    case gateway(id: String)
    case agent(ExternalAgent)

    var id: String { rawValue }

    /// 解析持久化字符串；未知 Agent 或空网关门控返回 nil。
    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("gateway:") {
            let id = String(trimmed.dropFirst("gateway:".count))
            guard !id.isEmpty else { return nil }
            self = .gateway(id: id)
            return
        }
        let name = (trimmed.hasPrefix("agent:") ? String(trimmed.dropFirst("agent:".count)) : trimmed).lowercased()
        switch name {
        case "omp", "ompacp": self = .agent(.ompACP)
        case "pi", "picli": self = .agent(.piCLI)
        case "claude", "claudecode": self = .agent(.claudeCode)
        case "cursor": self = .agent(.cursor)
        case "codex", "codexcli": self = .agent(.codexCLI)
        case "applenotes", "notes": self = .agent(.appleNotes)
        default: return nil
        }
    }

    /// 规范化编码：网关为 `gateway:<id>`，Agent 使用短名 `agent:omp` 等。
    var rawValue: String {
        switch self {
        case .gateway(let id): return "gateway:\(id)"
        case .agent(.ompACP): return "agent:omp"
        case .agent(.piCLI): return "agent:pi"
        case .agent(.claudeCode): return "agent:claude"
        case .agent(.cursor): return "agent:cursor"
        case .agent(.codexCLI): return "agent:codex"
        case .agent(.appleNotes): return "agent:appleNotes"
        }
    }

    /// 当前通道对应的外部 Agent（网关通道为 nil）。
    var agent: ExternalAgent? {
        if case .agent(let agent) = self { return agent }
        return nil
    }

    /// 当前通道对应的网关 id（Agent 通道为 nil）。
    var gatewayID: String? {
        if case .gateway(let id) = self { return id }
        return nil
    }
}
