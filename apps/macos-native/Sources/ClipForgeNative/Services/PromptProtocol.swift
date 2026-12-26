import Foundation

// MARK: - 输出格式 / 执行方式 / 落点策略

/// 模板输出格式：决定 `validateOutput` 的格式校验与详情区的渲染方式。
enum PromptOutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case plainText
    case markdown
    case json
    case promptBlock

    var id: String { rawValue }
    /// 设置页单选与选择层展示用中文名。
    var title: String {
        switch self {
        case .plainText: "纯文本"
        case .markdown: "Markdown"
        case .json: "JSON"
        case .promptBlock: "提示词块"
        }
    }
}

/// 执行方式：`.localRender` 纯本地 0ms 变量替换、不经模型；`.aiStream` 走默认路由的 AI 流式生成。
enum PromptExecutionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case localRender
    case aiStream

    var id: String { rawValue }
    /// 设置页单选与选择层展示用中文名。
    var title: String {
        switch self {
        case .localRender: "本地渲染"
        case .aiStream: "AI 流式"
        }
    }
}

/// 输出落点策略：模板自身声明结果去向，UI 据此自动分流；校验未通过一律不落点，不污染剪贴板。
enum PromptDeliveryPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 置顶为新条目第 1 条并写系统剪贴板，原稿保留在第 2 条。
    case insertTopAndCopy
    /// 展开详情回显，并保留新条目。
    case showInDetail
    /// 直接 `⌘V` 键入原应用。
    case autoPaste
    /// 仅写入系统剪贴板。
    case copyOnly

    var id: String { rawValue }
    /// 设置页单选用中文名。
    var title: String {
        switch self {
        case .insertTopAndCopy: "置顶并复制"
        case .showInDetail: "详情回显"
        case .autoPaste: "直接键入"
        case .copyOnly: "仅复制"
        }
    }
    /// 选择层列表里的 2 字微标：置顶 / 预览 / 键入 / 复制。
    var badge: String {
        switch self {
        case .insertTopAndCopy: "置顶"
        case .showInDetail: "预览"
        case .autoPaste: "键入"
        case .copyOnly: "复制"
        }
    }
}

/// 输出守卫开关：默认拦空、剥寒暄；`preservePlaceholders` 与 `validateJSON` 按模板需要开启。
struct PromptOutputGuards: Codable, Equatable, Sendable {
    var requireNonEmpty: Bool = true
    /// 剥掉开头的寒暄引导语；译文 / 润色稿等必须保留原文语气的模板应关闭。
    var stripPreamble: Bool = true
    /// 输入里未替换的 `{{变量}}` 必须原样出现在输出中。
    var preservePlaceholders: Bool = false
    /// 输出必须是合法 JSON；输出格式为 `.json` 时无论此项如何都会校验。
    var validateJSON: Bool = false
}

// MARK: - 模板与上下文

/// 提示词模板协议（I/O Protocol）：一条模板 = 身份与展示 + 输入契约 + 输出契约 + 执行与落点策略；持久化、导入导出均以此为单元。
struct PromptTemplateSpec: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var subtitle: String
    /// SF Symbol 名称。
    var icon: String
    var group: String
    var enabled: Bool = true
    /// 固定到悬浮条槽位（1...4，全局互斥）；nil 表示不固定。
    var pinnedSlot: Int? = nil
    /// 适用内容类型；为空表示全部适用。
    var acceptedKinds: [SmartContentKind] = []
    /// 用户消息模板：支持内置变量与运行时变量 `{{名称:默认值}}`。
    var promptTemplate: String
    /// 系统提示词；纯本地模板可为空。
    var systemPrompt: String = ""
    var outputFormat: PromptOutputFormat
    var guards: PromptOutputGuards = PromptOutputGuards()
    var execution: PromptExecutionMode = .aiStream
    var delivery: PromptDeliveryPolicy
    /// 最近一次内容修改时间；持久化与导出均精确到秒。
    var updatedAt: Date = Date()

    /// 是否适用某内容类型（空列表 = 全部适用）。
    func accepts(_ kind: SmartContentKind) -> Bool { acceptedKinds.isEmpty || acceptedKinds.contains(kind) }
}

/// 执行模板时的剪贴板与环境上下文：内置变量的唯一数据源；未知的应用名为空串。
struct PromptClipboardContext: Equatable, Sendable {
    var text: String
    /// 脱敏文本，供 `{{clipboard:masked}}` 注入与界面预览。
    var maskedText: String
    var sourceApp: String
    var kind: SmartContentKind
    /// 去跟踪参数后的链接；非链接为空串。
    var cleanedURL: String
    var activeApp: String
    var date: Date

    /// 便捷构造：自动识别内容类别，并派生脱敏文本与清洗链接。
    static func from(text: String, sourceApp: String = "", url: String? = nil, activeApp: String = "", date: Date = Date()) -> PromptClipboardContext {
        PromptClipboardContext(text: text, maskedText: SmartActions.maskEdges(text), sourceApp: sourceApp,
                               kind: SmartActions.detectKind(text.trimmingCharacters(in: .whitespacesAndNewlines), url: url),
                               cleanedURL: url.map(SmartActions.stripTrackingParams) ?? "", activeApp: activeApp, date: date)
    }
}

// MARK: - 引擎

/// 模板引擎：变量注入、输出校验、推荐排序与 JSON 导入导出，全部是无副作用纯函数。
enum PromptTemplateEngine {
    /// 变量胶囊元数据：`token` 可直接插入模板正文，供编辑器点击插入与高亮提示。
    static let builtInVariables: [(token: String, label: String, hint: String)] = [
        (token: "{{clipboard}}", label: "剪贴板原文", hint: "完整原文，不脱敏"),
        (token: "{{clipboard:masked}}", label: "脱敏剪贴板", hint: "密钥前后打码后再注入"),
        (token: "{{clip.app}}", label: "来源应用", hint: "复制时所在的应用，空值可用 {{clip.app:未知应用}} 兜底"),
        (token: "{{clip.kind}}", label: "内容类型", hint: "代码 / 报错 / 链接等中文名"),
        (token: "{{clip.url}}", label: "清洗后链接", hint: "去掉跟踪参数的 URL，非链接为空"),
        (token: "{{date}}", label: "当前日期", hint: "yyyy-MM-dd"),
        (token: "{{time}}", label: "当前时间", hint: "HH:mm"),
        (token: "{{activeApp}}", label: "当前应用", hint: "执行时所在的前台应用")
    ]

    /// 内置变量名（去掉 `{{}}` 与 `:参数`；`{{clipboard:masked}}` 的变量名同为 `clipboard`），用于从运行时变量中剔除。
    private static let builtInNames: Set<String> = Set(builtInVariables.map { String($0.token.dropFirst(2).dropLast(2).split(separator: ":")[0]) })

    /// 与 `TemplateVariables` 相同的占位符语法与合法变量名字符集。
    private static let placeholderPattern = try! NSRegularExpression(pattern: #"\{\{([^{}\r\n]+)\}\}"#)
    private static let nameCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))

    /// 需用户在执行前填写的运行时变量：复用 `TemplateVariables.extract` 且只扫描 `promptTemplate`，剔除内置变量
    /// （`systemPrompt` 里的 `{{变量}}` 是写给模型的说明文字，不要求用户填写）。
    static func runtimeVariables(in spec: PromptTemplateSpec) -> [TemplateVarSpec] {
        TemplateVariables.extract(from: spec.promptTemplate).filter { !builtInNames.contains($0.name) }
    }

    /// 渲染用户消息：注入剪贴板 / 环境 / 时间变量与运行时变量。内置变量恒有值（空值退空串，可写 `{{clip.app:默认}}` 兜底）；
    /// 运行时变量沿用 `TemplateVariables.render` 语义：填值 → 默认值 → 原样保留占位符。单趟扫描，注入的值不会被二次解析。
    static func renderInput(_ spec: PromptTemplateSpec, context: PromptClipboardContext, runtimeValues: [String: String] = [:]) -> String {
        let template = spec.promptTemplate
        var output = "", cursor = template.startIndex
        for match in placeholderPattern.matches(in: template, range: NSRange(template.startIndex..., in: template)) {
            guard let whole = Range(match.range, in: template), let inner = Range(match.range(at: 1), in: template) else { continue }
            let parts = template[inner].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let name = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
            let argument = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            output += template[cursor..<whole.lowerBound]
            output += resolve(name: name, argument: argument, placeholder: String(template[whole]), context: context, runtimeValues: runtimeValues)
            cursor = whole.upperBound
        }
        return output + template[cursor...]
    }

    /// 解析单个占位符：`{{clipboard:masked}}` 取脱敏文本；其余先查内置变量，再按运行时语义兜底；变量名非法时原样保留（与 `TemplateVariables` 一致）。
    private static func resolve(name: String, argument: String, placeholder: String, context: PromptClipboardContext, runtimeValues: [String: String]) -> String {
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ nameCharacters.contains($0) }) else { return placeholder }
        if name == "clipboard", argument == "masked" { return context.maskedText }
        if let value = builtInValue(name, context: context) { return value.isEmpty ? argument : value }
        return runtimeValues[name].flatMap { $0.isEmpty ? nil : $0 } ?? (argument.isEmpty ? nil : argument) ?? placeholder
    }

    /// 内置变量的当前值；非内置变量返回 nil。
    private static func builtInValue(_ name: String, context: PromptClipboardContext) -> String? {
        switch name {
        case "clipboard": context.text
        case "clip.app": context.sourceApp
        case "clip.kind": context.kind.title
        case "clip.url": context.cleanedURL
        case "date": stamp(context.date, clock: false)
        case "time": stamp(context.date, clock: true)
        case "activeApp": context.activeApp
        default: nil
        }
    }

    /// 公历 + 当前时区的 `yyyy-MM-dd` / `HH:mm`；不依赖 DateFormatter，避免语言环境差异。
    private static func stamp(_ date: Date, clock: Bool) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func pad(_ value: Int?, _ width: Int = 2) -> String { String(format: "%0\(width)d", Int32(value ?? 0)) }
        return clock ? "\(pad(parts.hour)):\(pad(parts.minute))" : "\(pad(parts.year, 4))-\(pad(parts.month))-\(pad(parts.day))"
    }

    /// 校验并整理输出：按 `guards` 与 `outputFormat` 依次做「剥寒暄 → 非空 → JSON → 占位符保留」检查，`isValid == issues.isEmpty`。
    /// `inputSource` 传 `renderInput` 的结果，用来核对未替换的 `{{变量}}` 有没有被模型弄丢。
    static func validateOutput(_ raw: String, against spec: PromptTemplateSpec, inputSource: String) -> (output: String, isValid: Bool, issues: [String]) {
        var issues: [String] = []
        var output = (spec.guards.stripPreamble ? strippingPreamble(raw) : raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let needsJSON = spec.guards.validateJSON || spec.outputFormat == .json
        if output.isEmpty {
            if spec.guards.requireNonEmpty || needsJSON { issues.append("输出为空") }
            return (output, issues.isEmpty, issues)
        }
        if needsJSON {
            let direct = ContentFormatter.run(.jsonValidate, on: output)
            if direct.isValid {
                output = direct.output
            } else if let extracted = jsonCandidates(in: output).first(where: { ContentFormatter.run(.jsonValidate, on: $0).isValid }) {
                output = extracted
            } else {
                issues.append(direct.summary)
            }
        }
        if spec.guards.preservePlaceholders {
            let kept = Set(TemplateVariables.unresolved(in: output))
            let lost = TemplateVariables.unresolved(in: inputSource).filter { !builtInNames.contains($0) && !kept.contains($0) }
            if !lost.isEmpty { issues.append("丢失占位符：" + lost.map { "{{\($0)}}" }.joined(separator: "、")) }
        }
        return (output, issues.isEmpty, issues)
    }

    /// 模型把 JSON 包在围栏或寒暄里时的候选片段：优先 ```json 代码块，其次首个 `{`/`[` 到末个 `}`/`]` 的外层片段。
    private static func jsonCandidates(in text: String) -> [String] {
        var candidates: [String] = []
        let body = (text.range(of: "```").map { text[$0.upperBound...] } ?? "").drop(while: { $0 != "\n" })
        if let close = body.range(of: "```") { candidates.append(String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }), let end = text.lastIndex(where: { $0 == "}" || $0 == "]" }), start < end {
            candidates.append(String(text[start...end]))
        }
        return candidates
    }

    /// 寒暄引导语：寒暄词（好的 / 当然 / 没问题 / Sure / Certainly / Okay）起头，后接引出句（到行内第一个冒号，或含「以下 / 如下 / 我来…」的短句），
    /// 其后紧跟的「以下是…：」引导行一并剥离。必须以寒暄词起头，避免误伤以「好的」开头的正文。
    private static let preamblePattern = try! NSRegularExpression(
        pattern: #"^\s*(?:(?:好的|当然(?:可以)?|没问题)|(?:sure|certainly|okay|ok|of course)\b)[，,。.!！:： \t]+"#
            + #"(?:(?:[^\n]{0,60}?[:：])|(?:[^\n]{0,60}?(?:以下|下面是|如下|below|我来|我会|我已|帮你|帮您|乐意|i'|let me)[^\n]{0,60}?[:：。.!！]))?[ \t]*\r?\n?"#
            + #"(?:\s*(?:以下是|下面是|如下|here(?:'s| is| are)|below is)[^\n]{0,60}?[:：][ \t]*\r?\n?)?"#,
        options: [.caseInsensitive]
    )

    /// 剥掉开头的寒暄引导语，只动开头、不碰正文。
    private static func strippingPreamble(_ text: String) -> String {
        guard let match = preamblePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let stripped = Range(match.range, in: text) else { return text }
        return String(text[stripped.upperBound...])
    }

    /// 按内容类型推荐模板：仅 `enabled`；固定槽位者按槽位升序靠前，其次显式声明该类型者，最后全类型通用者，同组保持原顺序。
    static func recommendedTemplates(for kind: SmartContentKind, from specs: [PromptTemplateSpec]) -> [PromptTemplateSpec] {
        func rank(_ entry: (offset: Int, element: PromptTemplateSpec)) -> (Int, Int, Int) {
            (entry.element.pinnedSlot ?? 5, entry.element.acceptedKinds.isEmpty ? 1 : 0, entry.offset)
        }
        return specs.enumerated().filter { $0.element.enabled && $0.element.accepts(kind) }.sorted { rank($0) < rank($1) }.map(\.element)
    }

    /// 内置模板出厂时间：固定值，保证 `builtInSpecs` 可重复、导入导出可逐字段比较。
    private static let builtInDate = Date(timeIntervalSince1970: 1_767_225_600)

    /// 开箱即用的内置模板；`⌥1` / `⌥2` 复用悬浮动作条同一份系统提示词，保证与现有动作零漂移。
    static let builtInSpecs: [PromptTemplateSpec] = [
        make(id: "builtin.summarize", name: "总结提炼", subtitle: "核心结论 · 要点 · 风险 · 待办", icon: "text.alignleft", group: "整理", pinnedSlot: 1,
             promptTemplate: "请总结以下内容：\n\n【原文开始】\n{{clipboard}}\n【原文结束】", outputFormat: .markdown, delivery: .showInDetail,
             systemPrompt: SpotlightPromptTemplates.summarizeSystemPrompt),
        make(id: "builtin.agentPrompt", name: "优化 Agent 提示词", subtitle: "口语 / 草稿 / 报错 → 结构化施工提示词", icon: "wand.and.stars", group: "整理", pinnedSlot: 2,
             promptTemplate: "来源应用：{{clip.app:未知应用}}\n内容类别：{{clip.kind}}\n\n【原文开始】\n{{clipboard}}\n【原文结束】",
             outputFormat: .promptBlock, guards: PromptOutputGuards(preservePlaceholders: true), delivery: .insertTopAndCopy,
             systemPrompt: SpotlightPromptTemplates.agentPromptSystemPrompt),
        make(id: "builtin.diagnose", name: "报错根因诊断", subtitle: "定位根因 · 依据 · 修复步骤", icon: "stethoscope", group: "诊断", acceptedKinds: [.errorLog],
             promptTemplate: "请诊断以下报错的根因：\n\n【原文开始】\n{{clipboard}}\n【原文结束】", outputFormat: .markdown, delivery: .showInDetail,
             systemPrompt: "你是资深排障工程师。基于用户给出的报错日志，用简体中文按以下结构输出：\n一、根因判断：最可能的原因，可给 2–3 个候选并按可能性排序；\n二、依据：引用日志中的关键行；\n三、修复步骤：按顺序给出可执行的操作或命令；\n四、预防措施：避免复发的做法。\n只依据日志作答，不臆测缺失信息；零寒暄，不输出结构以外的解释。"),
        make(id: "builtin.polish", name: "润色改写", subtitle: "保留原意，更通顺得体", icon: "pencil.and.list.clipboard", group: "改写",
             promptTemplate: "把下面的文本润色得更通顺、更得体：保持原意、原语言与语气，只输出润色后的文本。\n\n【原文开始】\n{{clipboard}}\n【原文结束】",
             outputFormat: .plainText, guards: PromptOutputGuards(stripPreamble: false), delivery: .insertTopAndCopy,
             systemPrompt: "你是文字润色助手。只输出润色后的文本本身，不加解释、标题或引号；原文以「好的」等口语开头时必须保留；零寒暄。"),
        make(id: "builtin.translate", name: "翻译成简体中文", subtitle: "保留格式与专有名词", icon: "globe", group: "改写",
             promptTemplate: "把下面的内容翻译成简体中文：保留 Markdown 格式、代码块、命令与专有名词，只输出译文。\n\n【原文开始】\n{{clipboard}}\n【原文结束】",
             outputFormat: .plainText, guards: PromptOutputGuards(stripPreamble: false), delivery: .insertTopAndCopy,
             systemPrompt: "你是专业译者。只输出译文本身，不加解释；代码、命令、路径、URL 原样保留；已是简体中文的内容原样返回；零寒暄。"),
        make(id: "builtin.explainCode", name: "代码解释", subtitle: "整体用途 · 关键逻辑 · 易错点", icon: "chevron.left.forwardslash.chevron.right", group: "诊断",
             acceptedKinds: [.code, .json], promptTemplate: "请解释以下代码：\n\n【原文开始】\n{{clipboard}}\n【原文结束】", outputFormat: .markdown, delivery: .showInDetail,
             systemPrompt: "你是资深工程师。用简体中文解释用户给出的代码：先用一句话说明整体用途，再分点讲解关键逻辑、易错点与可改进处；引用代码用行内代码；只依据代码作答，缺失上下文时注明「待确认」；零寒暄。"),
        make(id: "builtin.agentDirective", name: "Agent 施工指令直填", subtitle: "零模型 · 本地拼装后直接键入", icon: "bolt", group: "本地",
             promptTemplate: "补充要求：{{补充要求:请先分析再改动}}\n\n【原文开始】\n{{clipboard}}\n【原文结束】", outputFormat: .plainText,
             guards: PromptOutputGuards(stripPreamble: false), execution: .localRender, delivery: .autoPaste)
    ]

    /// 内置模板构造：默认启用、全类型适用、走 AI 流式，`updatedAt` 取出厂时间。
    private static func make(id: String, name: String, subtitle: String, icon: String, group: String, pinnedSlot: Int? = nil, acceptedKinds: [SmartContentKind] = [],
                             promptTemplate: String, outputFormat: PromptOutputFormat, guards: PromptOutputGuards = PromptOutputGuards(),
                             execution: PromptExecutionMode = .aiStream, delivery: PromptDeliveryPolicy, systemPrompt: String = "") -> PromptTemplateSpec {
        PromptTemplateSpec(id: id, name: name, subtitle: subtitle, icon: icon, group: group, pinnedSlot: pinnedSlot, acceptedKinds: acceptedKinds, promptTemplate: promptTemplate,
                           systemPrompt: systemPrompt, outputFormat: outputFormat, guards: guards, execution: execution, delivery: delivery, updatedAt: builtInDate)
    }

    /// 导出为可分享的 JSON 文本：ISO 8601 日期（秒级）、键排序、不转义 `/`，保证同一份模板导出结果稳定。
    static func exportJSON(_ specs: [PromptTemplateSpec]) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(specs), as: UTF8.self)
    }

    /// 从导出的 JSON 文本导入；缺字段、类型不符或日期格式不符时抛出解码错误，不做静默兜底。
    static func importJSON(_ json: String) throws -> [PromptTemplateSpec] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([PromptTemplateSpec].self, from: Data(json.utf8))
    }
}

// MARK: - 仓库

/// 模板仓库：`UserDefaults` 持久化（key `cf.promptTemplates`，可注入自定义 suite）；变更全部走纯函数后再 `save` 整体回写。
struct PromptTemplateStore {
    /// 持久化键。
    static let storageKey = "cf.promptTemplates"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 当前模板：未持久化、为空或解码失败时回退 `builtInSpecs`（删光即恢复出厂）。
    var specs: [PromptTemplateSpec] {
        guard let json = defaults.string(forKey: Self.storageKey),
              let stored = try? PromptTemplateEngine.importJSON(json), !stored.isEmpty else { return PromptTemplateEngine.builtInSpecs }
        return stored
    }

    /// 整体回写；只覆盖列表本身，不隐式改写 `updatedAt`。
    func save(_ specs: [PromptTemplateSpec]) {
        if let json = try? PromptTemplateEngine.exportJSON(specs) { defaults.set(json, forKey: Self.storageKey) }
    }

    /// 插入新模板，或按 `id` 原位替换。
    static func upsert(_ spec: PromptTemplateSpec, in specs: [PromptTemplateSpec]) -> [PromptTemplateSpec] {
        guard let index = specs.firstIndex(where: { $0.id == spec.id }) else { return specs + [spec] }
        var updated = specs
        updated[index] = spec
        return updated
    }

    /// 按 `id` 移除；不存在时原样返回。
    static func remove(id: String, from specs: [PromptTemplateSpec]) -> [PromptTemplateSpec] { specs.filter { $0.id != id } }

    /// 切换启用状态；`id` 不存在时原样返回。
    static func toggleEnabled(id: String, in specs: [PromptTemplateSpec]) -> [PromptTemplateSpec] {
        guard let index = specs.firstIndex(where: { $0.id == id }) else { return specs }
        var updated = specs
        updated[index].enabled.toggle()
        return updated
    }

    /// 固定到悬浮条槽位（1...4，互斥：同槽位的其他模板自动取消固定）；传 nil 或越界即取消固定。
    static func pinToSlot(_ slot: Int?, for id: String, in specs: [PromptTemplateSpec]) -> [PromptTemplateSpec] {
        let target = slot.flatMap { (1...4).contains($0) ? $0 : nil }
        return specs.map { spec in
            var updated = spec
            if updated.id == id { updated.pinnedSlot = target } else if updated.pinnedSlot == target { updated.pinnedSlot = nil }
            return updated
        }
    }
}
