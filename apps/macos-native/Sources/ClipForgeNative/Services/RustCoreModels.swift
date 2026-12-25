import Foundation

/// Rust Core C ABI 调用层错误：只暴露核心返回的脱敏错误或本地编解码错误。
enum RustCoreError: Error, LocalizedError {
    case emptyResponse
    case invalidEncoding
    case coreRejected(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .emptyResponse:
            return "Rust 核心返回空指针"
        case .invalidEncoding:
            return "无法编码调用参数"
        case .coreRejected(let message):
            return message
        case .decoding(let message):
            return "Rust 核心响应解析失败：\(message)"
        }
    }
}

/// 核心名称与版本响应（`clipforge_core_version`）。
struct RustCoreVersion: Codable, Equatable, Sendable {
    let name: String
    let version: String
}

/// 本地探测到的 Agent CLI 描述（`clipforge_core_detect_agents`）。
struct DetectedAgentInfo: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let protocolName: String
    let binaryPath: String?
    let available: Bool
    let supportsAcp: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case label
        case available
        case supportsAcp
        case protocolName = "protocol"
        case binaryPath
    }

    /// 面向设置页的协议徽章文案（ACP / PI / MCP / CLI）。
    var protocolBadge: String {
        switch protocolName {
        case "acp_stdio": return "ACP"
        case "pi_json": return "PI"
        case "mcp": return "MCP"
        default: return "CLI"
        }
    }
}

/// 提示词预设类别：optimize = 优化提示词本身，transform = 对内容做原子变换。
enum PromptPresetKind: String, Codable, CaseIterable, Sendable {
    case optimize
    case transform

    var title: String {
        switch self {
        case .optimize: return "优化提示词"
        case .transform: return "原子变换"
        }
    }
}

/// 跨端单源提示词预设（camelCase 对齐 Rust `PromptPreset`）。
struct PromptPresetModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var label: String
    var description: String
    var kind: PromptPresetKind
    var systemPrompt: String
    var supportsCustomInstruction: Bool
}

/// 提示词配置落盘结构（camelCase 对齐 Rust `PromptProfileConfig`）。
struct PromptProfileConfigModel: Codable, Equatable, Sendable {
    var version: Int
    var defaultAgent: String
    var defaultModel: String?
    var customPresets: [PromptPresetModel]
    var disabledPresetIds: [String]
    var warning: String?
}

/// 加载 / 保存 / 删除预设的统一响应：配置 + 合并后的完整预设列表。
struct PromptConfigResponse: Codable, Equatable, Sendable {
    var config: PromptProfileConfigModel
    var presets: [PromptPresetModel]
}

/// 本地预检命中的敏感凭据（只含脱敏预览，不含完整秘钥）。
struct SecretHit: Codable, Equatable, Sendable {
    let kind: String
    let maskedPreview: String
    let offset: Int
}

/// 提示词本地预检报告（`clipforge_core_inspect_prompt`）。
struct PromptInspection: Codable, Equatable, Sendable {
    let placeholders: [String]
    let secrets: [SecretHit]
    let totalChars: Int
    let redacted: String
}

/// ACP / pi 一次运行的统一结果（camelCase 对齐 Rust `AgentRunResult`）。
struct AgentRunResultModel: Codable, Equatable, Sendable {
    let ok: Bool
    let agent: String
    let protocolName: String
    let sessionId: String?
    let text: String
    let durationMs: UInt64
    let missingPlaceholders: [String]
    let redactedCount: Int
    let error: String?
    /// 是否为用户主动取消（旧版 JSON 缺失该字段时按 false/nil 处理）。
    let cancelled: Bool?
    /// 首个流式 token 到达耗时（毫秒，旧版 JSON 缺失该字段时为 nil）。
    let ttftMs: UInt64?

    enum CodingKeys: String, CodingKey {
        case ok
        case agent
        case sessionId
        case text
        case durationMs
        case missingPlaceholders
        case redactedCount
        case error
        case cancelled
        case ttftMs
        case protocolName = "protocol"
    }
}

/// C ABI 流式事件：phase（阶段）/ delta（增量文本）/ done（最终结果）。
enum AgentStreamEvent: Equatable, Sendable, Decodable {
    case phase(name: String, elapsedMs: UInt64)
    case delta(text: String, elapsedMs: UInt64, ttftMs: UInt64?)
    case done(AgentRunResultModel)

    private enum CodingKeys: String, CodingKey {
        case event
        case phase
        case elapsedMs
        case text
        case ttftMs
        case result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let event = try container.decode(String.self, forKey: .event)
        switch event {
        case "phase":
            let name = try container.decode(String.self, forKey: .phase)
            let elapsed = try container.decodeIfPresent(UInt64.self, forKey: .elapsedMs) ?? 0
            self = .phase(name: name, elapsedMs: elapsed)
        case "delta":
            let text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            let elapsed = try container.decodeIfPresent(UInt64.self, forKey: .elapsedMs) ?? 0
            let ttft = try container.decodeIfPresent(UInt64.self, forKey: .ttftMs)
            self = .delta(text: text, elapsedMs: elapsed, ttftMs: ttft)
        case "done":
            let result = try container.decode(AgentRunResultModel.self, forKey: .result)
            self = .done(result)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .event,
                in: container,
                debugDescription: "未知流式事件：\(event)"
            )
        }
    }
}

/// 屏幕 / 窗口矩形（左上原点，单位 pt），对齐 Rust `Rect`。
struct CoreRect: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

/// 伴随面板贴边结果（`clipforge_core_compute_anchor`）。
struct AnchorResult: Codable, Equatable, Sendable {
    let frame: CoreRect
    let flipped: Bool
}

/// 行级 diff 单行。
struct DiffLineModel: Codable, Equatable, Sendable {
    let kind: String
    let oldLine: Int?
    let newLine: Int?
    let text: String
}

/// 行级 diff 变更块。
struct DiffHunkModel: Codable, Equatable, Sendable {
    let oldStart: Int
    let oldLines: Int
    let newStart: Int
    let newLines: Int
    let lines: [DiffLineModel]
}

/// 行级 diff 结果。
struct DiffResult: Codable, Equatable, Sendable {
    let lines: [DiffLineModel]
    let hunks: [DiffHunkModel]
}

/// Markdown Todo 项（对齐 Rust `TodoItem`）。
struct TodoEntry: Codable, Equatable, Sendable {
    let index: Int
    let line: Int
    let checkboxOffset: Int
    let checked: Bool
    let text: String
}

/// 外部 Agent 派发载荷（`clipforge_core_build_dispatch`）。
struct DispatchPayloadModel: Codable, Equatable, Sendable {
    let target: String
    let payloadKind: String
    let payload: String
    let redacted: Bool
    let redactedCount: Int
}

// MARK: - C ABI 输入 / 响应壳

struct RustCoreStatus: Decodable {
    let ok: Bool
    let error: String?
}

struct AgentsResponse: Decodable {
    let agents: [DetectedAgentInfo]
}

struct PresetsResponse: Decodable {
    let presets: [PromptPresetModel]
}

struct InspectInput: Encodable, Sendable {
    let content: String
}

struct PathInput: Encodable, Sendable {
    let path: String
}

struct SavePromptPresetInput: Encodable, Sendable {
    let path: String
    let preset: PromptPresetModel
}

struct DeletePromptPresetInput: Encodable, Sendable {
    let path: String
    let presetId: String
}

struct AcpRunInput: Encodable, Sendable {
    let command: String?
    let args: [String]?
    let cwd: String?
    let userPrompt: String
    let agent: String?
    let redactBeforeSend: Bool
    let timeoutSecs: UInt64?
    let runId: String?
    let systemPrompt: String?
}

struct PiRunInput: Encodable, Sendable {
    let prompt: String
    let command: String?
    let model: String?
    let systemPrompt: String?
    let thinking: String?
    let mode: String?
    let cwd: String?
    let agent: String?
    let redactBeforeSend: Bool
    let timeoutSecs: UInt64?
    let runId: String?
}

struct AnchorInput: Encodable, Sendable {
    let mainFrame: CoreRect
    let visibleFrame: CoreRect
    let companionWidth: Double
    let gap: Double
}

struct DiffInput: Encodable, Sendable {
    let baseline: String
    let next: String
}

struct TodoParseInput: Encodable, Sendable {
    let markdown: String
}

struct TodoParseResult: Decodable, Sendable {
    let todos: [TodoEntry]
}

struct BuildDispatchInput: Encodable, Sendable {
    let target: String
    let content: String
    let redactBeforeSend: Bool
}

// MARK: - 剪贴板存储（C ABI `clipforge_core_clips_*`）

/// Rust 剪贴板条目（camelCase 对齐 `NativeClip`）。
struct NativeClip: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let content: String
    let kind: String
    let title: String
    let appName: String
    let tags: [String]
    let favorite: Bool
    let copyCount: Int64
    let createdAt: Int64
    let lastSeenAt: Int64
    let url: String?
    let note: String
    let isSensitive: Bool
    let imageFile: String?
    let groupId: String?
    let inPriorityGroup: Bool?
    /// 富文本 HTML / RTF 原文（可选）。
    let html: String?
    let rtf: String?
    /// 文件引用路径数组（`.fileURL` 采集）。
    let filePaths: [String]

    enum CodingKeys: String, CodingKey {
        case id, content, kind, title, appName, tags, favorite, copyCount
        case createdAt, lastSeenAt, url, note, isSensitive, imageFile, groupId, inPriorityGroup
        case html, rtf, filePaths
    }

    /// 宽容解码：核心缺省字段时回退安全默认值，避免单条脏数据阻断整批列表。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "text"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        copyCount = try c.decodeIfPresent(Int64.self, forKey: .copyCount) ?? 0
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        lastSeenAt = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAt) ?? 0
        url = try c.decodeIfPresent(String.self, forKey: .url)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        isSensitive = try c.decodeIfPresent(Bool.self, forKey: .isSensitive) ?? false
        imageFile = try c.decodeIfPresent(String.self, forKey: .imageFile)
        groupId = try c.decodeIfPresent(String.self, forKey: .groupId)
        inPriorityGroup = try c.decodeIfPresent(Bool.self, forKey: .inPriorityGroup)
        html = try c.decodeIfPresent(String.self, forKey: .html)
        rtf = try c.decodeIfPresent(String.self, forKey: .rtf)
        filePaths = try c.decodeIfPresent([String].self, forKey: .filePaths) ?? []
    }
}

/// `clips_init` 响应：迁移条数 / 总数 / 收藏数 / 是否已迁移。
struct ClipsInitResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let imported: Int?
    let total: Int?
    let favorites: Int?
    let alreadyImported: Bool?
}

/// `clips_list` 响应。
struct ClipsListResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let total: Int?
    let clips: [NativeClip]
}

/// `clips_upsert` 响应。
struct ClipsUpsertResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let clip: NativeClip?
    let inserted: Bool?
}

/// `clips_delete` 响应。
struct ClipsDeleteResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let deleted: Bool?
    let reason: String?
}
