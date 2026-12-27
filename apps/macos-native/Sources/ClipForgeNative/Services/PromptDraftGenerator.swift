import Foundation

/// 「生成新快捷提示词」草稿生成器（提案 stable-signing-and-agent-last-mile M2）。两级能力，全部是无副作用纯函数：
/// 1. 本地启发式 `buildHeuristicDraft`：0ms、零 Token，作为开箱兜底与预处理——按内容类别推断 `delivery` / `outputFormat` / `icon`，
///    敏感条目先经 `SmartActions.maskEdges` 脱敏；原文已有的 `{{变量}}` 原样保留，否则把链接 / 路径 / 数字等明显可变段抽成
///    `{{名称:默认值}}`，都没有时以 `{{clipboard}}` 作为核心变量。
/// 2. AI 协议增强：`generatorSystemPrompt` 约束默认网关只输出 `PromptTemplateSpec` 核心字段的 JSON，
///    `parseGeneratedSpec` 安全解析并逐字段回退，任何 malformed 输入都不崩溃。
enum PromptDraftGenerator {
    // MARK: - 本地启发式草稿

    /// 由条目生成开箱草稿；`kind` 为空时按正文与链接 / 图片 / 文件元数据自动识别内容类别。
    static func buildHeuristicDraft(from clip: ClipItem, kind: SmartContentKind? = nil) -> PromptTemplateSpec {
        let detected = kind ?? SmartActions.detectKind(
            clip.content, kind: clip.kind, url: clip.url, hasImage: clip.imageFile != nil, hasFile: !clip.filePaths.isEmpty
        )
        let sensitive = clip.isSensitive || detected == .secretToken
        let body = maskedBody(clip.content, kind: detected, isSensitive: clip.isSensitive)
        // 敏感条目整条模板只用脱敏变量，运行时也不会把明文密钥注入模型。
        let variable = sensitive ? "{{clipboard:masked}}" : "{{clipboard}}"
        let plan = Plan(detected)
        var subtitle = "来自剪贴板 · \(detected.title)"
        let prompt: String
        switch detected {
        case .errorLog, .code, .json, .link:
            prompt = plan.instruction + "\n\n" + Self.block(variable)
        case .secretToken:
            subtitle += " · 已脱敏"
            prompt = body + "\n\n" + Self.block(variable)
        case .prompt where Self.hasPlaceholders(body):
            prompt = body
        case .prompt:
            let extracted = Self.extractVariables(in: body)
            prompt = extracted.variables.isEmpty ? body + "\n\n" + Self.block(variable) : extracted.template
            if !extracted.variables.isEmpty { subtitle += " · 已抽取 \(extracted.variables.count) 个变量" }
        case .text, .image, .file:
            prompt = variable
        }
        let title = maskedBody(clip.title, kind: detected, isSensitive: clip.isSensitive)
        return PromptTemplateSpec(
            id: "custom.\(UUID().uuidString.prefix(8))",
            name: title.isEmpty ? plan.defaultName : String(title.prefix(18)),
            subtitle: subtitle,
            icon: plan.icon,
            group: "自定义",
            acceptedKinds: [detected],
            promptTemplate: prompt,
            systemPrompt: plan.systemPrompt,
            outputFormat: plan.outputFormat,
            guards: PromptOutputGuards(preservePlaceholders: detected == .prompt),
            delivery: plan.delivery
        )
    }

    /// 内容类别的默认协议：诊断 / 解释类结果在详情区回显（Markdown），可直接取用的指令与摘要置顶并复制，
    /// 密钥类材料只允许复制、绝不自动键入；`instruction` / `systemPrompt` 只有「内容本身不是指令」的类别才需要。
    private struct Plan {
        let instruction: String
        let systemPrompt: String
        let outputFormat: PromptOutputFormat
        let delivery: PromptDeliveryPolicy
        let icon: String
        let defaultName: String

        init(_ kind: SmartContentKind) {
            switch kind {
            case .errorLog:
                instruction = "请诊断以下报错的根因："
                systemPrompt = "你是资深排障工程师。只依据日志作答，用简体中文按「根因判断 · 依据 · 修复步骤 · 预防措施」输出；零寒暄。"
                outputFormat = .markdown; delivery = .showInDetail; icon = "stethoscope"; defaultName = "报错诊断"
            case .code:
                instruction = "请解释以下代码："
                systemPrompt = "你是资深工程师。用简体中文先用一句话说明整体用途，再分点讲解关键逻辑与易错点；只依据代码作答；零寒暄。"
                outputFormat = .markdown; delivery = .showInDetail; icon = "chevron.left.forwardslash.chevron.right"; defaultName = "代码解释"
            case .json:
                instruction = "请解读以下 JSON："
                systemPrompt = "你是数据工程师。用简体中文说明这段 JSON 的结构、关键字段含义与可疑之处；只依据内容作答；零寒暄。"
                outputFormat = .markdown; delivery = .showInDetail; icon = "curlybraces.square"; defaultName = "JSON 解读"
            case .link:
                instruction = "请总结这个链接的内容，用中文分点列出要点："
                systemPrompt = "你是内容助理。用简体中文分点总结；只依据给定内容作答，无法访问链接时如实说明；零寒暄。"
                outputFormat = .plainText; delivery = .insertTopAndCopy; icon = "link"; defaultName = "链接总结"
            case .secretToken:
                instruction = ""; systemPrompt = ""
                outputFormat = .plainText; delivery = .copyOnly; icon = "key.fill"; defaultName = "新快捷提示词"
            case .prompt, .text, .image, .file:
                instruction = ""; systemPrompt = ""
                outputFormat = kind == .prompt ? .promptBlock : .plainText
                delivery = .insertTopAndCopy; icon = "sparkles"; defaultName = "新快捷提示词"
            }
        }
    }

    /// 写进模板正文 / 发给模型的文本：敏感条目整体经 `SmartActions.maskEdges` 脱敏，绝不把真实密钥写进模板；
    /// 非敏感条目只打码「形似密钥的独立行」，整段无空白的短句 / 单词保留原文（`maskEdges` 会把无空白文本当成单个密钥串整体打码）。
    static func maskedBody(_ text: String, kind: SmartContentKind, isSensitive: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !(isSensitive || kind == .secretToken), !trimmed.contains(where: \.isWhitespace) { return trimmed }
        return SmartActions.maskEdges(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 「【原文开始】…【原文结束】」正文块，与内置模板一致。
    private static func block(_ variable: String) -> String {
        "【原文开始】\n\(variable)\n【原文结束】"
    }

    /// 原文是否已含合法 `{{变量}}` 占位符（含 `{{clipboard:masked}}` 等内置变量）。
    private static func hasPlaceholders(_ text: String) -> Bool {
        !TemplateVariables.extract(from: text).isEmpty
    }

    // MARK: - 可变段抽取

    /// 明显可变段：链接、`~/` `/` `./` 起头的路径、独立的 ≥2 位数字（排除 `GPT-4` / `3.14` / `10:30` 这类型号、小数与时间）。
    /// 链接只收 URL 字符，中文标点紧跟链接时不会被吞进变量。
    private static let variablePattern = try! NSRegularExpression(
        pattern: #"(https?://[A-Za-z0-9\-._~:/?#@!$&*+=%]+)|((?<![\w~.:/-])(?:~/|/|\./)[A-Za-z0-9_./\-]+)|((?<![A-Za-z0-9:-])(?<!\d\.)\d{2,}(?![A-Za-z0-9:-]|\.\d))"#
    )
    private static let trailingPunctuation = #"[.,:;，。：；）)】\]》]+$"#

    /// 把文本里的明显可变段替换为 `{{名称:默认值}}`：默认值即原文（不填变量时原样还原），相同字面量共用一个变量，
    /// 同类多个依次编号（`链接` / `链接2`）。返回替换后的模板与变量清单。
    static func extractVariables(in text: String) -> (template: String, variables: [TemplateVarSpec]) {
        var output = "", cursor = text.startIndex
        var names: [String: String] = [:], counters: [String: Int] = [:], variables: [TemplateVarSpec] = []
        for match in variablePattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text) else { continue }
            // 只去尾随标点（`./src/a.ts` 起头的 `.` 属于路径）
            let literal = String(text[whole]).replacingOccurrences(of: trailingPunctuation, with: "", options: .regularExpression)
            // 含大括号或紧贴 `{` 的命中（如 `/users/{id}`）无法写进占位符，原样保留
            let braces = literal.contains("{") || literal.contains("}") || (whole.upperBound < text.endIndex && text[whole.upperBound] == "{")
            guard !literal.isEmpty, !braces else { continue }
            guard let kept = Range(NSRange(location: match.range.location, length: literal.utf16.count), in: text) else { continue }
            output += text[cursor..<kept.lowerBound]
            cursor = kept.upperBound
            let name: String
            if let existing = names[literal] {
                name = existing
            } else {
                let label = match.range(at: 1).location != NSNotFound ? "链接" : (match.range(at: 2).location != NSNotFound ? "路径" : "数字")
                let index = (counters[label] ?? 0) + 1
                counters[label] = index
                name = index == 1 ? label : "\(label)\(index)"
                names[literal] = name
                variables.append(TemplateVarSpec(name: name, defaultValue: literal))
            }
            output += "{{\(name):\(literal)}}"
        }
        return (output + text[cursor...], variables)
    }

    // MARK: - AI 协议增强

    /// AI 生成草稿的失败原因；`errorDescription` 为可直接提示的中文。
    enum DraftError: LocalizedError {
        /// 网关请求失败（HTTP / 网络 / 取消）；`message` 为运行结果里的原因原文。
        case requestFailed(String)

        var errorDescription: String? {
            switch self {
            case .requestFailed(let message): "AI 生成失败：\(message)"
            }
        }
    }

    /// 生成器系统提示词：只输出 `PromptTemplateSpec` 核心字段的 JSON 对象，零寒暄；枚举取值与 `PromptOutputFormat` /
    /// `PromptDeliveryPolicy` / `SmartContentKind` 的 rawValue 严格一致，绝不泄露敏感明文。
    static let generatorSystemPrompt = """
    你是 ClipForge 的快捷提示词生成器。用户会给出一段剪贴板内容（口语指令、示例、报错、代码或链接），请把它归纳成一条可复用的提示词模板。
    只输出一个 JSON 对象，不要代码围栏、不要解释、零寒暄。字段要求：
    name：≤12 字的中文名称；subtitle：≤20 字，一句话说明用途；icon：SF Symbol 名称；group：分组名（如「自定义」）；
    promptTemplate：用户消息模板，明显可变的段（链接、路径、数量等）写成 {{变量名:默认值}}，需要作用于当前剪贴板时用 {{clipboard}}，密钥材料用 {{clipboard:masked}}；
    systemPrompt：系统提示词，要求只输出结果、零寒暄；
    outputFormat：plainText / markdown / json / promptBlock 之一；delivery：insertTopAndCopy / showInDetail / autoPaste / copyOnly 之一；
    acceptedKinds：数组，元素取 secretToken / errorLog / code / json / link / image / file / prompt / text，空数组表示全部适用。
    绝不输出任何密钥、Token 或敏感明文；输入里已脱敏的内容保持脱敏形态原样引用。
    """

    /// AI 生成的用户消息：只有内容类别与脱敏正文（截断 2000 字），绝不携带明文密钥。
    static func generatorUserPrompt(for clip: ClipItem, kind: SmartContentKind) -> String {
        let body = String(maskedBody(clip.content, kind: kind, isSensitive: clip.isSensitive).prefix(2000))
        return "内容类别：\(kind.title)\n\n【内容开始】\n\(body)\n【内容结束】"
    }

    /// 从模型回复安全解析 `PromptTemplateSpec` 核心字段：支持 ```json 围栏与外层 `{...}`；缺失 / 空 / 非法枚举值逐字段回退 `fallback`，
    /// `id` / `enabled` / `pinnedSlot` / `execution` 恒沿用 `fallback`，任何输入都不崩溃。
    static func parseGeneratedSpec(raw: String, fallback: PromptTemplateSpec) -> PromptTemplateSpec {
        guard let object = jsonObject(from: raw) else { return fallback }
        var spec = fallback
        func field(_ key: String) -> String? {
            guard let value = object[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let name = field("name") { spec.name = String(name.prefix(24)) }
        if let subtitle = field("subtitle") { spec.subtitle = String(subtitle.prefix(40)) }
        if let icon = field("icon") { spec.icon = String(icon.prefix(40)) }
        if let group = field("group") { spec.group = String(group.prefix(12)) }
        if let template = field("promptTemplate") { spec.promptTemplate = template }
        // systemPrompt 允许显式置空（纯本地模板）
        if let system = object["systemPrompt"] as? String { spec.systemPrompt = system }
        if let raw = object["outputFormat"] as? String, let format = PromptOutputFormat(rawValue: raw) { spec.outputFormat = format }
        if let raw = object["delivery"] as? String, let delivery = PromptDeliveryPolicy(rawValue: raw) { spec.delivery = delivery }
        if let raws = object["acceptedKinds"] as? [String] {
            let kinds = raws.compactMap(SmartContentKind.init(rawValue:))
            // 空数组 = 全部适用（合法）；非空却无一合法时回退
            if raws.isEmpty || !kinds.isEmpty { spec.acceptedKinds = kinds }
        }
        spec.guards.preservePlaceholders = spec.outputFormat == .promptBlock || !PromptTemplateEngine.runtimeVariables(in: spec).isEmpty
        return spec
    }

    /// 候选片段依次尝试解析：``` 围栏内 → 整段 → 首个 `{` 到末个 `}`。
    private static func jsonObject(from raw: String) -> [String: Any]? {
        var candidates: [String] = []
        if let open = raw.range(of: "```") {
            let body = raw[open.upperBound...].drop(while: { $0 != "\n" })
            if let close = body.range(of: "```") { candidates.append(String(body[..<close.lowerBound])) }
        }
        candidates.append(raw)
        if let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end { candidates.append(String(raw[start...end])) }
        for candidate in candidates {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            return object
        }
        return nil
    }
}
