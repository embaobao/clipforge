import Foundation

/// 云端兼容网关厂商预设：点一下即自动填好 Base URL 与默认模型，避免手输模型 ID 拼错。
struct GatewayPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let baseURL: String
    let defaultModel: String
    let suggestedModels: [String]
    let keyHint: String
    let requiresKey: Bool

    /// 是否为「自定义兼容地址」兜底预设。
    var isCustom: Bool { id == "custom" }
}

/// 内置开箱即用厂商预设库：DeepSeek / OpenAI / 通义千问 / 智谱 GLM / SiliconFlow。
enum GatewayPresets {
    /// 全部预设（顺序即模态框胶囊展示顺序）。
    static let all: [GatewayPreset] = [
        GatewayPreset(
            id: "deepseek", name: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat",
            suggestedModels: ["deepseek-chat", "deepseek-reasoner"],
            keyHint: "前往 DeepSeek 开放平台控制台复制 API Key", requiresKey: true
        ),
        GatewayPreset(
            id: "openai", name: "OpenAI",
            baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4.1-mini",
            suggestedModels: ["gpt-4.1-mini", "gpt-4.1", "gpt-4o-mini"],
            keyHint: "前往 OpenAI 平台控制台复制 API Key", requiresKey: true
        ),
        GatewayPreset(
            id: "qwen", name: "通义千问 Qwen",
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus",
            suggestedModels: ["qwen-plus", "qwen-turbo", "qwen-max"],
            keyHint: "前往阿里云百炼控制台复制 API Key", requiresKey: true
        ),
        GatewayPreset(
            id: "glm", name: "智谱 GLM",
            baseURL: "https://open.bigmodel.cn/api/paas/v4", defaultModel: "glm-4-flash",
            suggestedModels: ["glm-4-flash", "glm-4-plus"],
            keyHint: "前往智谱开放平台控制台复制 API Key", requiresKey: true
        ),
        GatewayPreset(
            id: "siliconflow", name: "SiliconFlow 硅基流动",
            baseURL: "https://api.siliconflow.cn/v1", defaultModel: "Qwen/Qwen2.5-7B-Instruct",
            suggestedModels: ["Qwen/Qwen2.5-7B-Instruct", "deepseek-ai/DeepSeek-V3"],
            keyHint: "前往 SiliconFlow 控制台复制 API Key", requiresKey: true
        ),
        GatewayPreset(
            id: "custom", name: "自定义兼容地址",
            baseURL: "https://", defaultModel: "",
            suggestedModels: [],
            keyHint: "本地或无需鉴权的兼容服务可留空 API Key", requiresKey: false
        )
    ]

    /// 按 id 查找预设。
    static func preset(id: String) -> GatewayPreset? {
        all.first(where: { $0.id == id })
    }

    /// 自定义兼容地址预设。
    static var custom: GatewayPreset {
        all.first(where: \.isCustom) ?? GatewayPreset(
            id: "custom", name: "自定义兼容地址", baseURL: "https://", defaultModel: "",
            suggestedModels: [], keyHint: "本地或无需鉴权的兼容服务可留空 API Key", requiresKey: false
        )
    }

    /// 下拉候选模型：优先使用 `/models` 真实拉取结果，其次预设建议，最终合并去重保序。
    static func candidateModels(fetched: [String], preset: GatewayPreset?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in fetched + (preset?.suggestedModels ?? []) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}
