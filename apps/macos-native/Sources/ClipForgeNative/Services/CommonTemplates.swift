import Foundation

/// 面向普通用户的常用模板定义：无需理解提示词工程术语，打开开关即可在「优化」面板使用。
struct CommonTemplate: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let presetKind: PromptPresetKind
    let systemPrompt: String
    let supportsCustomInstruction: Bool
    /// 旧版内置提示词原文：配置里仍是这段原文时由 `ensureCommonTemplates` 自动升级为新版（用户改过则保留）。
    var legacySystemPrompt: String? = nil

    /// 转成统一预设模型，写入 `app-config.json` 的自定义模板并同步到派发条。
    var preset: PromptPresetModel {
        PromptPresetModel(
            id: id, label: title, description: subtitle, kind: presetKind,
            systemPrompt: systemPrompt, supportsCustomInstruction: supportsCustomInstruction
        )
    }
}

/// 开箱即用的常用模板：前两位是悬浮条 ⌥1 / ⌥2 置顶高频模板（总结提炼 / 优化 Agent 提示词，提示词与
/// `SpotlightPromptTemplates` 同一事实源），其后为润色改写 / 翻译成中文 / 提炼待办 / 代码解释。
enum CommonTemplates {
    /// 置顶模板数量：`all` 前两位固定对应悬浮条 ⌥1 / ⌥2。
    static let pinnedCount = 2

    static let all: [CommonTemplate] = [
        CommonTemplate(
            id: SpotlightPromptTemplates.summarizeTemplateID, title: "总结提炼",
            subtitle: "提炼核心结论、关键要点、约束风险、待办与缺失信息",
            presetKind: .transform,
            systemPrompt: SpotlightPromptTemplates.summarizeSystemPrompt,
            supportsCustomInstruction: true,
            legacySystemPrompt: "你是信息整理助手。把用户给出的内容精简为要点，保留关键事实、数字与结论，去掉重复和空话。只输出精简后的结果，不要解释。"
        ),
        CommonTemplate(
            id: SpotlightPromptTemplates.agentPromptTemplateID, title: "优化 Agent 提示词",
            subtitle: "把口语描述、草稿或报错整理成可直接贴给编码 Agent 施工的结构化提示词",
            presetKind: .optimize,
            systemPrompt: SpotlightPromptTemplates.agentPromptSystemPrompt,
            supportsCustomInstruction: true
        ),
        CommonTemplate(
            id: "cf_polish", title: "润色改写",
            subtitle: "让表达更自然、专业，保留原意与关键信息",
            presetKind: .transform,
            systemPrompt: "你是中文写作编辑。在不改变原意的前提下润色用户给出的内容：修正语病、让表达更自然简洁，保留全部事实、数字、专有名词与 {{变量}} 占位符。只输出改写后的完整内容，不要解释。",
            supportsCustomInstruction: true
        ),
        CommonTemplate(
            id: "cf_translate_zh", title: "翻译成中文",
            subtitle: "翻译为自然流畅的简体中文，保留格式",
            presetKind: .transform,
            systemPrompt: "你是专业译者。把用户给出的内容翻译成自然流畅的简体中文，保持原有格式、换行与代码或占位符不变。只输出译文，不要解释。",
            supportsCustomInstruction: true
        ),
        CommonTemplate(
            id: "cf_todo", title: "提炼待办",
            subtitle: "从内容中提取可执行事项，自动生成清单",
            presetKind: .transform,
            systemPrompt: "你是任务整理助手。从用户给出的内容中提炼可执行的待办事项，每条一行，以「- 」开头，尽量保留负责人与时间；没有待办时输出「（无待办事项）」。只输出结果，不要解释。",
            supportsCustomInstruction: true
        ),
        CommonTemplate(
            id: "cf_code_explain", title: "代码解释",
            subtitle: "逐段解释代码用途、关键步骤与注意事项",
            presetKind: .transform,
            systemPrompt: "你是资深工程师。逐段解释用户给出的代码：先说明整体用途，再解释关键步骤、参数与可能的坑。保留原代码块格式，只依据代码可见内容作答，不臆测。",
            supportsCustomInstruction: true
        )
    ]

    /// 按 id 查找常用模板。
    static func template(id: String) -> CommonTemplate? {
        all.first(where: { $0.id == id })
    }

    /// 悬浮条直达快捷键：⌥1 总结提炼 / ⌥2 优化 Agent 提示词；其余模板返回 nil。
    static func spotlightShortcut(for id: String) -> String? {
        switch id {
        case SpotlightPromptTemplates.summarizeTemplateID: return "⌥1"
        case SpotlightPromptTemplates.agentPromptTemplateID: return "⌥2"
        default: return nil
        }
    }
}
