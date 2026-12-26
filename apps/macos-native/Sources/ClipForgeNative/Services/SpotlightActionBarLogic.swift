import Foundation
import CoreGraphics

// MARK: - 贴边定位

/// 计算悬浮动作条的可见 frame（AppKit 全局坐标，原点左下）：
/// - 默认紧贴 `MainPanel` 正上方 `gap` 间距，并与主面板同宽水平对齐；
/// - 若 `main.maxY + gap + height > visible.maxY - 8`（顶部放不下）自动翻转到主面板正下方 `main.minY - gap - height`；
/// - 水平与垂直最终严格 clamp 在 `visible` 的 8pt 边距内（主面板宽于可见区时按可见区收窄）。
func computeSpotlightBarFrame(
    main: CGRect,
    visible: CGRect,
    height: CGFloat = 46,
    gap: CGFloat = 8
) -> (frame: CGRect, placedBelow: Bool) {
    let margin: CGFloat = 8
    let placedBelow = main.maxY + gap + height > visible.maxY - margin
    let preferredY = placedBelow ? main.minY - gap - height : main.maxY + gap
    let width = min(main.width, max(visible.width - margin * 2, 0))
    let minX = visible.minX + margin
    let maxX = max(minX, visible.maxX - width - margin)
    let minY = visible.minY + margin
    let maxY = max(minY, visible.maxY - height - margin)
    return (
        frame: CGRect(
            x: min(max(main.minX, minX), maxX),
            y: min(max(preferredY, minY), maxY),
            width: width,
            height: height
        ),
        placedBelow: placedBelow
    )
}

// MARK: - 置顶提示词模板

/// 悬浮动作条 ⌥1 / ⌥2 的高频置顶提示词模板：纯常量 + 纯拼装，零 I/O，便于单测与设置页可视化微调。
enum SpotlightPromptTemplates {
    // MARK: 标识（与 resolveSlots / CommonTemplates 共用的单一事实源）

    /// ⌥1 总结提炼的槽位动作标识（复用既有 `SmartActionKind.summarize`）。
    static let summarizeSlotID = SmartActionKind.summarize.rawValue
    /// ⌥2 优化 Agent 提示词的槽位动作标识（本提案新增，无既有 SmartActionKind 可复用）。
    static let agentPromptSlotID = "agentPrompt"
    /// 文件类 ⌥3「默认打开」的槽位动作标识（本提案新增）。
    static let openDefaultSlotID = "openDefault"
    /// 两个置顶模板在常用模板表中的 id（设置页可视化微调入口）。
    static let summarizeTemplateID = "cf_summarize"
    static let agentPromptTemplateID = "cf_agent_prompt"

    /// ⌥1 / ⌥2 槽位的中文标题；其余动作标识返回 nil。
    static func pinnedTitle(forSlotID slotID: String) -> String? {
        switch slotID {
        case Self.summarizeSlotID: return "总结提炼"
        case Self.agentPromptSlotID: return "优化 Agent 提示词"
        default: return nil
        }
    }

    /// ⌥1 总结提炼：提取核心结论、关键要点、约束与风险、待办事项与缺失信息；简洁中文结构化输出，零寒暄。
    static let summarizeSystemPrompt = """
        你是信息整理助手。基于用户给出的内容，用简洁的简体中文按以下结构输出：
        一、核心结论：1–3 句，直接给判断；
        二、关键要点：每条一行，以「- 」开头，保留关键数字与专有名词；
        三、约束与风险：时间 / 技术 / 合规等限制与潜在的坑，没有则写「（无）」；
        四、待办事项：可执行事项，尽量带负责人与时间，没有则写「（无）」；
        五、缺失信息：要落地还缺哪些输入，没有则写「（无）」。
        只依据原文作答，不臆测；{{变量}} 占位符原样保留；零寒暄，不输出结构以外的解释。
        """

    /// ⌥2 优化为 Agent 施工提示词：把口语 / 草稿 / 报错整理为可直接贴给编码 Agent 的结构化提示词（目标 / 背景与约束 / 具体要求 / 验收标准）。
    static let agentPromptSystemPrompt = """
        你是资深技术负责人。把用户给出的口语描述、草稿或报错，整理成可直接贴给编码 Agent 施工的结构化提示词，使用简体中文，按以下四段输出：
        【目标】一句话说明要完成什么；
        【背景与约束】运行环境、技术栈、涉及文件与不可违反的限制；来源应用用于判断输出形态：终端（iTerm2 / Terminal）优先给可直接执行的命令，编辑器 / IDE（Cursor / VS Code / Antigravity）优先给文件级改动说明；
        【具体要求】按实施顺序分步列出，每条一行、可执行、无歧义；
        【验收标准】可验证的完成条件（命令、预期输出、测试）。
        严格原样保留全部文件路径、命令行、{{变量}} 与报错文本，不改写、不翻译、不省略；信息不足处写「待确认」，不编造；零寒暄，不输出四段以外的解释。
        """

    /// 拼装 ⌥2 的用户消息：来源应用（如 Antigravity / iTerm2 / Cursor / VS Code）、内容类别、用户补充词与原文（原文逐字包裹，不做任何改写）。
    static func buildAgentUserPrompt(
        content: String,
        sourceApp: String?,
        extraContext: String?,
        kindLabel: String
    ) -> String {
        var lines: [String] = []
        if let app = sourceApp?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
            lines.append("来源应用：\(app)")
        }
        if !kindLabel.isEmpty { lines.append("内容类别：\(kindLabel)") }
        if let extra = extraContext?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
            lines.append("补充要求：\(extra)")
        }
        lines.append("")
        lines.append("【原文开始】")
        lines.append(content)
        lines.append("【原文结束】")
        return lines.joined(separator: "\n")
    }
}

// MARK: - 动作槽位

/// 悬浮动作条的一颗圆形动作钮：固定 ⌥1–⌥4 四颗；`id` 与 `actionID` 一致，便于 ForEach 与运行态匹配。
struct SpotlightActionSlot: Identifiable, Equatable, Sendable {
    let id: String
    /// 键盘快捷键展示文本（⌥1…⌥4）。
    let shortcut: String
    /// tooltip 与无障碍标签使用的中文动作名。
    let title: String
    /// SF Symbol 名称。
    let systemImage: String
    /// 是否主打高亮位（仅 ⌥2 优化 Agent 提示词为 true）。
    let isPrimary: Bool
    /// 动作标识：⌥3 / ⌥4 全部复用 `SmartActionKind.rawValue`，新增动作固定为 `agentPrompt`（⌥2）与 `openDefault`（文件默认打开）。
    let actionID: String

    init(shortcut: String, title: String, systemImage: String, isPrimary: Bool = false, actionID: String) {
        self.id = actionID
        self.shortcut = shortcut
        self.title = title
        self.systemImage = systemImage
        self.isPrimary = isPrimary
        self.actionID = actionID
    }
}

/// 悬浮动作条内容族：决定 ⌥3 / ⌥4 两颗智能钮的语义（⌥1 / ⌥2 固定）。
private enum SpotlightContentFamily {
    case token, errorLog, link, file, image, code, text

    /// `kindRaw` 同时兼容 `SmartContentKind.rawValue`（如 `secretToken`）与列表微章（如 `LINK` / `IMG`）；敏感内容强制按 Token 处理。
    init(kindRaw: String, isSensitive: Bool) {
        if isSensitive { self = .token; return }
        switch kindRaw.lowercased() {
        case "secrettoken", "token", "secret", "key", "env": self = .token
        case "errorlog", "error", "err", "exception": self = .errorLog
        case "link", "url": self = .link
        case "file", "filepath", "filepaths", "path": self = .file
        case "image", "img": self = .image
        case "code", "json", "md", "snippet": self = .code
        default: self = .text
        }
    }
}

/// 便捷构造：动作标识直接取既有 `SmartActionKind`，编译期保证零拼写误差。
private func slot(_ shortcut: String, _ title: String, _ systemImage: String, _ action: SmartActionKind) -> SpotlightActionSlot {
    SpotlightActionSlot(shortcut: shortcut, title: title, systemImage: systemImage, actionID: action.rawValue)
}

/// 便捷构造：本提案新增的动作（无既有 `SmartActionKind` 可复用）。
private func slot(_ shortcut: String, _ title: String, _ systemImage: String, _ actionID: String) -> SpotlightActionSlot {
    SpotlightActionSlot(shortcut: shortcut, title: title, systemImage: systemImage, actionID: actionID)
}

/// 按内容类型解析固定 4 颗槽位：⌥1 总结提炼、⌥2 优化 Agent 提示词（主打蓝）固定置顶，⌥3 / ⌥4 随内容类型智能匹配。
func resolveSlots(for kindRaw: String, isSensitive: Bool) -> [SpotlightActionSlot] {
    let fixed = [
        slot("⌥1", "总结提炼", "text.alignleft", .summarize),
        SpotlightActionSlot(shortcut: "⌥2", title: "优化 Agent 提示词", systemImage: "wand.and.stars", isPrimary: true, actionID: SpotlightPromptTemplates.agentPromptSlotID),
    ]
    let smart: [SpotlightActionSlot]
    switch SpotlightContentFamily(kindRaw: kindRaw, isSensitive: isSensitive) {
    case .token:
        smart = [slot("⌥3", "前后脱敏复制", "lock.shield", .redactCopy), slot("⌥4", "打标 #敏感", "tag", .tagSensitive)]
    case .errorLog:
        smart = [slot("⌥3", "诊断根因", "stethoscope", .diagnose), slot("⌥4", "压缩关键行", "line.3.horizontal.decrease", .compressKeyLines)]
    case .link:
        smart = [slot("⌥3", "浏览器打开", "safari", .openLink), slot("⌥4", "去跟踪参数", "link", .stripTracking)]
    case .file:
        smart = [slot("⌥3", "默认打开", "folder", SpotlightPromptTemplates.openDefaultSlotID), slot("⌥4", "复制路径", "doc.on.doc", .copyFilePaths)]
    case .image:
        smart = [slot("⌥3", "OCR 识别", "text.viewfinder", .ocr), slot("⌥4", "翻译", "globe", .translate)]
    case .code:
        smart = [slot("⌥3", "解释", "chevron.left.forwardslash.chevron.right", .explainCode), slot("⌥4", "格式化", "curlybraces", .formatJSON)]
    case .text:
        smart = [slot("⌥3", "翻译", "globe", .translate), slot("⌥4", "提炼待办", "checklist", .extractTodos)]
    }
    return fixed + smart
}
