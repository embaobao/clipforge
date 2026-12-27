// 标签分组漏斗规则核心模块：4 层漏斗规则模型、纯函数评估引擎、自然语言 / JSON 协议渲染器与 UserDefaults 存储（评估零 I/O、零网络）。
import Foundation

/// 漏斗层级：规则按层级从上到下执行，同层内按 `priority` 升序，数值小者先匹配。
enum FunnelLayer: Int, Codable, CaseIterable, Identifiable, Sendable {
    /// ① 安全兜底：敏感 Token / 密钥 / 密码优先标记，且不阻断后续形态记录。
    case security = 1
    /// ② 形态与媒体：文本 / 链接 / 代码 / JSON / 图片 / 文件 / 路径 / 邮箱 / 颜色等内容形态。
    case format = 2
    /// ③ 常用应用与高频域名：白名单应用与域名场景语义，可逐条启停。
    case appAndDomain = 3
    /// ④ 用户自定义规则。
    case custom = 4

    var id: Int { rawValue }
    /// 设置页与自然语言规范使用的中文层级名（与 rawValue 1–4 一一对应）。
    private static let titles = ["安全兜底", "形态与媒体", "常用应用与高频域名", "用户自定义"]
    var title: String { Self.titles[rawValue - 1] }
}

/// 规则条件：所有非空条件为「且」关系；空数组 / nil / false 的条件自动忽略。
struct FunnelCondition: Codable, Equatable, Sendable {
    /// 命中的内容形态（复用 `SmartActions.detectKind` 的识别结果）。
    var contentKinds: [SmartContentKind] = []
    /// 文件扩展名（小写无点，如 `pdf`），命中任一即可。
    var fileExtensions: [String] = []
    /// 来源应用名（不区分大小写）：应用名等于该词，或包含该词且其前后都不是 ASCII 字母（整词包含）。
    var sourceApps: [String] = []
    /// 域名：`github.com` 命中自身与任意子域；`developer.*` / `docs.*` 表示任一 `developer.` / `docs.` 子域。
    var domains: [String] = []
    /// 关键词（不区分大小写，包含任一即可）。
    var keywords: [String] = []
    /// 附加正则（ICU 语法，对去除首尾空白后的全文匹配；无法编译时视为不命中）。
    var regex: String?
    /// 要求存在本地路径：文件 / 图片附件，或正文为本地路径形态。
    var requireLocalPath: Bool = false
    /// 要求是图片：图片条目或图片文件。
    var requireImage: Bool = false
    /// 要求是敏感内容：已标记敏感，或识别为密钥 / Token。
    var requireSensitive: Bool = false

    /// 是否为「形态兜底」：只设置了 `contentKinds`，是这些形态的默认规则。
    var isKindOnly: Bool {
        !contentKinds.isEmpty && fileExtensions.isEmpty && sourceApps.isEmpty && domains.isEmpty && keywords.isEmpty && (regex ?? "").isEmpty
            && !requireLocalPath && !requireImage && !requireSensitive
    }

    /// 基于预计算事实匹配（引擎与设置页试匹配共用）；条件按开销从小到大短路。
    func matches(_ facts: FunnelFacts) -> Bool {
        if requireSensitive && !facts.isSensitive { return false }
        if requireImage && !facts.hasImage { return false }
        if requireLocalPath && !facts.hasLocalPath { return false }
        if !contentKinds.isEmpty && !contentKinds.contains(facts.kind) { return false }
        if !keywords.isEmpty {
            let lower = facts.content.lowercased()
            if !keywords.contains(where: { !$0.isEmpty && lower.contains($0.lowercased()) }) { return false }
        }
        if !sourceApps.isEmpty && !sourceApps.contains(where: { TagGroupFunnelEngine.matchesApp(facts.sourceApp, pattern: $0) }) { return false }
        if !domains.isEmpty {
            guard let host = facts.host, domains.contains(where: { TagGroupFunnelEngine.matchesDomain(host, pattern: $0) }) else { return false }
        }
        if !fileExtensions.isEmpty && !fileExtensions.contains(where: { facts.fileExtensions.contains($0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))) }) { return false }
        if let regex, !regex.isEmpty {
            // ponytail: 正则按次即时编译；历史批量回填若成瓶颈，再按 pattern 缓存 NSRegularExpression。
            guard let expression = try? NSRegularExpression(pattern: regex), expression.firstMatch(in: facts.content, range: NSRange(facts.content.startIndex..., in: facts.content)) != nil else { return false }
        }
        return true
    }
}

/// 漏斗规则：条件 + 动作；`stopOnMatch` 为 true 时命中即终止后续所有规则。
struct FunnelRule: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var layer: FunnelLayer
    /// 禁用的规则在评估中直接跳过。
    var enabled: Bool = true
    /// 命中后是否终止后续匹配（false = 继续穿透叠加多标签）。
    var stopOnMatch: Bool = false
    /// 同层内排序，越小越先。
    var priority: Int = 100
    var condition: FunnelCondition = FunnelCondition()
    /// 命中动作：叠加标签、建议分组（仅首个命中的非 nil 值生效）、标记敏感。
    var addTags: [String] = []
    var assignGroupID: String?
    var markSensitive: Bool = false
}

/// 一次漏斗评估的输入：剪贴板条目正文与采集元数据。
struct FunnelEvalInput: Equatable, Sendable {
    var content: String
    /// 来源应用显示名（如 `Cursor`）。
    var sourceApp: String = ""
    /// 条目链接（链接类条目的 URL）。
    var url: String?
    /// 核心存储的类型标记（`TEXT` / `LINK` / `FILE` / `IMAGE` / `MD` / `CODE` 等），提高识别准确度。
    var kindHint: String?
    /// 文件条目的绝对路径、图片条目的媒体文件路径。
    var filePaths: [String] = []
    var imageFile: String?
    /// 采集侧已判定的敏感标记。
    var isSensitive: Bool = false
}

/// 漏斗评估结果：标签去重保序，分组建议只取首个命中规则。
struct FunnelEvalOutput: Equatable, Sendable {
    var tags: [String]
    var suggestedGroupID: String?
    var markSensitive: Bool
    var matchedRuleIDs: [String]
}

/// 单次评估预计算的事实：形态识别与路径解析只跑一次，所有规则共享。
struct FunnelFacts {
    /// 去除首尾空白的正文（关键词 / 正则匹配用）。
    let content: String
    let sourceApp: String
    let kind: SmartContentKind
    let isSensitive: Bool
    let hasImage: Bool
    let hasLocalPath: Bool
    /// 链接条目的主机名（小写）；非链接为 nil。
    let host: String?
    /// 附件涉及的文件扩展名（小写）。
    let fileExtensions: Set<String>

    init(_ input: FunnelEvalInput) {
        let trimmed = input.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFileEntry = !input.filePaths.isEmpty || input.kindHint?.uppercased() == "FILE"
        // 老库迁移的文件条目没有 filePaths：正文每行即文件路径。
        let fileLines = input.filePaths.isEmpty && isFileEntry
            ? trimmed.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } : input.filePaths
        kind = SmartActions.detectKind(trimmed, kind: input.kindHint, url: input.url, hasImage: input.imageFile != nil, hasFile: isFileEntry)
        isSensitive = input.isSensitive || kind == .secretToken
        hasImage = input.imageFile != nil || kind == .image || input.filePaths.contains(where: ClipAttachments.isImagePath)
        hasLocalPath = !fileLines.isEmpty || input.imageFile != nil || ClipAttachments.localPath(in: trimmed, mustExist: false) != nil
        fileExtensions = Set((fileLines + [input.imageFile].compactMap { $0 }).map { ($0 as NSString).pathExtension.lowercased() }.filter { !$0.isEmpty })
        host = (input.url ?? (kind == .link ? trimmed : nil)).flatMap { URL(string: $0)?.host?.lowercased() }
        sourceApp = input.sourceApp
        content = trimmed
    }
}

/// 标签分组漏斗引擎：纯函数、零 I/O、零网络，供采集热路径与设置页试匹配共用。
enum TagGroupFunnelEngine {
    /// 内置通用标准规则（参考 Raycast / Paste / Alfred / EcoPaste）：安全 → 形态与媒体 → 常用应用与高频域名。
    static let builtInRules: [FunnelRule] = [securityRule] + formatRules + appRules + domainRules

    /// 按 `(layer, priority)` 升序稳定排序（同序保持传入顺序）。
    static func ordered(_ rules: [FunnelRule]) -> [FunnelRule] {
        rules.enumerated().sorted { ($0.element.layer.rawValue, $0.element.priority, $0.offset) < ($1.element.layer.rawValue, $1.element.priority, $1.offset) }.map(\.element)
    }

    /// 逐条评估：仅执行启用规则，命中后叠加标签 / 分组建议 / 敏感标记，`stopOnMatch` 命中即终止。
    /// 形态兜底让位：仅设 `contentKinds` 的规则是该形态的默认值，同层更靠前的规则已针对同一形态命中时跳过（如 Markdown 不再叠加 #文本）。
    static func evaluate(_ input: FunnelEvalInput, rules: [FunnelRule]) -> FunnelEvalOutput {
        let facts = FunnelFacts(input)
        var tags: [String] = [], matched: [String] = [], group: String?, sensitive = false
        var claimed: [FunnelLayer: Set<SmartContentKind>] = [:]
        for rule in ordered(rules) {
            guard rule.enabled, rule.condition.matches(facts) else { continue }
            let kinds = Set(rule.condition.contentKinds)
            if rule.condition.isKindOnly, let earlier = claimed[rule.layer], !earlier.isDisjoint(with: kinds) { continue }
            if !kinds.isEmpty { claimed[rule.layer, default: []].formUnion(kinds) }
            matched.append(rule.id)
            tags += rule.addTags
            if group == nil { group = rule.assignGroupID }
            sensitive = sensitive || rule.markSensitive
            if rule.stopOnMatch { break }
        }
        return FunnelEvalOutput(tags: dedupe(tags), suggestedGroupID: group, markSensitive: sensitive, matchedRuleIDs: matched)
    }

    /// 并集追加自动标签：保留用户已有标签与顺序，**不复活 `removedAutoTags` 中用户手动删掉的自动标签**，大小写不敏感去重。
    static func mergeTags(existing: [String], auto: [String], removedAutoTags: Set<String>) -> [String] {
        let removed = Set(removedAutoTags.map { $0.lowercased() })
        return dedupe(existing + auto.filter { !removed.contains($0.lowercased()) })
    }

    /// 大小写不敏感去重并保序（保留首次出现的写法，丢弃空标签）。
    static func dedupe(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        return tags.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// 来源应用匹配（不区分大小写）：应用名等于该词，或包含该词且其前后都不是 ASCII 字母（故 `Code` 不会误命中 Xcode / Codex）。
    static func matchesApp(_ app: String, pattern: String) -> Bool {
        let name = app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let word = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !word.isEmpty, let range = name.range(of: word) else { return false }
        let before = range.lowerBound == name.startIndex ? nil : name[name.index(before: range.lowerBound)]
        let after = range.upperBound == name.endIndex ? nil : name[range.upperBound]
        return !(before?.isASCII == true && before?.isLetter == true) && !(after?.isASCII == true && after?.isLetter == true)
    }

    /// 域名匹配（主机名须已小写）：`github.com` 命中自身与任意子域；`developer.*` 命中任一 `developer.` 子域。
    static func matchesDomain(_ host: String, pattern: String) -> Bool {
        let domain = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if domain.hasSuffix(".*") { return host.hasPrefix(String(domain.dropLast())) }
        return host == domain || host.hasSuffix("." + domain)
    }
    private static let textKinds: [SmartContentKind] = [.text, .prompt, .code]
    private static let markdownPattern = #"(?m)^\s{0,3}(?:#{1,6}\s+\S|```|[-*+]\s+\S[^\n]*\n\s{0,3}[-*+]\s+\S|\d+[.)]\s+\S[^\n]*\n\s{0,3}\d+[.)]\s+\S)|\[[^\]\n]+\]\(https?://[^)\s]+\)"#
    private static let sqlPattern = #"(?i)^\s*(?:select\s+[\w\s,.*`"\[\]]+?\s+from\s|insert\s+into\s|update\s+[\w.`"\[\]]+\s+set\s|delete\s+from\s|create\s+(?:or\s+replace\s+)?(?:table|index|view|database)\b|alter\s+table\b|drop\s+(?:table|index|view|database)\b)"#
    private static let commandPattern = #"(?i)^\s*(?:\$\s*\S|(?:git|npm|npx|pnpm|yarn|bun|cargo|rustup|brew|docker|docker-compose|kubectl|pip3?|conda|curl|wget|ssh|scp|sudo|xcodebuild|xcrun|tsc|gh|aws|gcloud|terraform|launchctl|osascript|screencapture|pbcopy|pbpaste|lsof|codesign|dotnet|cd|ls|mkdir|rm|cp|mv|chmod|vim|nvim|python3|gradle)\s+\S|swift\s+(?:build|test|run|package)\b)"#
    private static let emailPattern = #"(?i)^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$"#
    private static let colorPattern = #"(?i)^(?:#[0-9a-f]{3,8}|rgba?\([\d\s%,.]+\)|hsla?\([\d\s%,.]+\))$"#

    /// L1 安全：不短路，敏感条目仍可继续记录形态 / 来源等标签。
    private static let securityRule = FunnelRule(id: "builtin.security", name: "敏感信息兜底", layer: .security, priority: 10, condition: FunnelCondition(requireSensitive: true), addTags: ["#敏感"], markSensitive: true)

    private static func fileSubtype(_ id: String, _ name: String, _ priority: Int, _ tag: String, _ extensions: [String]) -> FunnelRule { FunnelRule(id: "builtin.file.\(id)", name: name, layer: .format, priority: priority, condition: FunnelCondition(fileExtensions: extensions), addTags: [tag]) }

    /// L2 形态与媒体：主形态 + 文件扩展名子标签；末尾两条为形态兜底。
    private static let formatRules: [FunnelRule] = [
        FunnelRule(id: "builtin.image", name: "图片", layer: .format, priority: 10, condition: FunnelCondition(requireImage: true), addTags: ["#图片"]),
        FunnelRule(id: "builtin.file", name: "文件", layer: .format, priority: 20, condition: FunnelCondition(contentKinds: [.file], requireLocalPath: true), addTags: ["#文件"]),
        fileSubtype("doc", "文档文件", 25, "#文档", ["pdf", "doc", "docx", "md", "txt", "rtf", "pages"]),
        fileSubtype("sheet", "表格文件", 26, "#表格", ["xls", "xlsx", "csv", "numbers"]),
        fileSubtype("slides", "演示文件", 27, "#演示", ["ppt", "pptx", "key"]),
        fileSubtype("archive", "压缩包", 28, "#压缩包", ["zip", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz"]),
        fileSubtype("av", "音视频", 29, "#音视频", ["mp4", "mov", "m4v", "mp3", "wav", "m4a", "aac", "flac"]),
        fileSubtype("code", "代码文件", 31, "#代码", ["swift", "m", "mm", "h", "js", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "java", "kt", "c", "cpp", "sh", "html", "css", "sql", "json", "yml", "yaml", "toml"]),
        FunnelRule(id: "builtin.path", name: "本地路径", layer: .format, priority: 40, condition: FunnelCondition(contentKinds: [.text, .prompt], requireLocalPath: true), addTags: ["#路径"]),
        FunnelRule(id: "builtin.link", name: "链接", layer: .format, priority: 50, condition: FunnelCondition(contentKinds: [.link]), addTags: ["#链接"]),
        FunnelRule(id: "builtin.json", name: "JSON", layer: .format, priority: 60, condition: FunnelCondition(contentKinds: [.json]), addTags: ["#JSON", "#代码"]),
        FunnelRule(id: "builtin.error", name: "报错日志", layer: .format, priority: 70, condition: FunnelCondition(contentKinds: [.errorLog]), addTags: ["#报错"]),
        FunnelRule(id: "builtin.markdown", name: "Markdown", layer: .format, priority: 80, condition: FunnelCondition(contentKinds: textKinds, regex: markdownPattern), addTags: ["#Markdown"]),
        FunnelRule(id: "builtin.sql", name: "SQL", layer: .format, priority: 90, condition: FunnelCondition(contentKinds: textKinds, regex: sqlPattern), addTags: ["#SQL", "#代码"]),
        FunnelRule(id: "builtin.command", name: "终端命令", layer: .format, priority: 100, condition: FunnelCondition(contentKinds: textKinds, regex: commandPattern), addTags: ["#命令"]),
        FunnelRule(id: "builtin.email", name: "邮箱", layer: .format, priority: 110, condition: FunnelCondition(contentKinds: textKinds, regex: emailPattern), addTags: ["#邮箱"]),
        FunnelRule(id: "builtin.color", name: "颜色值", layer: .format, priority: 120, condition: FunnelCondition(contentKinds: textKinds, regex: colorPattern), addTags: ["#颜色"]),
        FunnelRule(id: "builtin.code", name: "代码", layer: .format, priority: 200, condition: FunnelCondition(contentKinds: [.code]), addTags: ["#代码"]),
        FunnelRule(id: "builtin.text", name: "普通文本", layer: .format, priority: 210, condition: FunnelCondition(contentKinds: [.text, .prompt]), addTags: ["#文本"]),
    ]

    /// L3 常用应用白名单（每条可单独启停）：`(id, 标签, 应用显示名别名，| 分隔)`，应用名按整词匹配，兼容 `Code` / `Visual Studio Code` 等。
    private static let appRules: [FunnelRule] = [
        ("cursor", "#Cursor", "Cursor"), ("vscode", "#VSCode", "Visual Studio Code|VS Code|VSCode|Code"), ("iterm2", "#iTerm2", "iTerm2|iTerm"),
        ("terminal", "#Terminal", "Terminal"), ("safari", "#Safari", "Safari"), ("chrome", "#Chrome", "Chrome"), ("antigravity", "#Antigravity", "Antigravity"),
        ("finder", "#Finder", "Finder"), ("wechat", "#微信", "微信|WeChat"), ("notion", "#Notion", "Notion"), ("figma", "#Figma", "Figma"),
    ].enumerated().map { appRule($0.element.0, $0.element.1, 10 + $0.offset, $0.element.2.split(separator: "|").map(String.init)) }
    private static func appRule(_ id: String, _ tag: String, _ priority: Int, _ apps: [String]) -> FunnelRule {
        FunnelRule(id: "builtin.app.\(id)", name: "来源 \(tag.dropFirst())", layer: .appAndDomain, priority: priority, condition: FunnelCondition(sourceApps: apps), addTags: [tag])
    }

    /// L3 高频域名 / 场景语义：GitHub、设计、协作、文档。
    private static let domainRules: [FunnelRule] = [
        domainRule("github", "GitHub 域名", "#GitHub", ["github.com"]),
        domainRule("design", "Figma 设计站点", "#设计", ["figma.com"]),
        domainRule("collab", "协作平台（Linear / Notion / Slack）", "#协作", ["linear.app", "notion.so", "notion.site", "slack.com"]),
        domainRule("docs", "文档站点（developer.* / docs.*）", "#文档", ["developer.*", "docs.*"]),
    ]
    private static func domainRule(_ id: String, _ name: String, _ tag: String, _ domains: [String]) -> FunnelRule { FunnelRule(id: "builtin.domain.\(id)", name: name, layer: .appAndDomain, priority: 30, condition: FunnelCondition(domains: domains), addTags: [tag]) }
}

/// 漏斗规则协议载荷：`schemaVersion` + `description` + `rules`，供 MCP / Agent 校验、导入导出。
struct FunnelProtocolPayload: Codable {
    static let currentVersion = "1.0"
    static let summary = "ClipForge 标签分组漏斗规则协议 v1.0：rules 按 layer（1 安全兜底 / 2 形态与媒体 / 3 常用应用与高频域名 / 4 用户自定义）与 priority 升序逐条匹配，仅 enabled 为 true 的规则生效；condition 内字段为「且」关系、空值忽略；命中后叠加 addTags / assignGroupID / markSensitive，stopOnMatch 为 true 时终止后续规则。regex 与 assignGroupID 可省略，其余字段必填，id 须非空且唯一。"
    var schemaVersion = currentVersion
    var description = summary
    var rules: [FunnelRule] = []
}

/// 规则导入错误：协议版本不支持，或规则 id 为空 / 重复。
enum FunnelImportError: Error { case unsupportedSchema(String), invalidRuleIDs }

private extension JSONEncoder {
    /// 协议导出格式：缩进、键排序、不转义斜杠，便于人眼审阅与 diff。
    static var funnel: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; return encoder }
}

/// 漏斗规则规范渲染器：纯函数，把规则输出为人类与 AI Agent 都易读的分层自然语言规范或 JSON 协议载荷。
enum FunnelRuleSpecRenderer {
    /// 分层自然语言规范：每层序号 + 逐条「名称 / id / 优先级 / 是否继续穿透 / 条件 / 动作」，禁用规则标注「已禁用」。
    static func renderNaturalLanguage(rules: [FunnelRule]) -> String {
        let ordered = TagGroupFunnelEngine.ordered(rules)
        let numerals = ["①", "②", "③", "④"]
        var lines = [
            "ClipForge 标签分组漏斗规则规范（共 \(rules.count) 条规则）",
            "执行方式：按「层级 → 优先级」升序逐条执行，仅执行启用中的规则；规则内多个条件为「且」关系，空条件自动忽略。",
            "命中动作：叠加标签 / 建议分组 / 标记敏感；标注「命中即停止」的规则命中后不再执行任何后续规则。",
            "形态兜底：仅设置「形态」条件的规则是该形态的默认规则；同层更靠前的规则已针对同一形态命中时让位，不再叠加。",
        ]
        for (index, layer) in FunnelLayer.allCases.enumerated() {
            lines += ["", "\(numerals[index]) \(layer.title)（第 \(layer.rawValue) 层）"]
            let layerRules = ordered.filter { $0.layer == layer }
            if layerRules.isEmpty { lines.append("（暂无规则）") }
            for (order, rule) in layerRules.enumerated() { lines += describe(rule, order: order + 1) }
        }
        return lines.joined(separator: "\n")
    }

    /// JSON 协议载荷（带 `schemaVersion` / `description`），可与 `TagGroupFunnelStore.importJSON` 无损往返。
    static func renderJSONProtocol(rules: [FunnelRule]) throws -> String {
        String(decoding: try JSONEncoder.funnel.encode(FunnelProtocolPayload(rules: TagGroupFunnelEngine.ordered(rules))), as: UTF8.self)
    }

    /// 单条规则的三行描述：标题行（禁用态 / 穿透态）、条件、动作。
    private static func describe(_ rule: FunnelRule, order: Int) -> [String] {
        var actions: [String] = rule.addTags.isEmpty ? [] : ["加标签 " + rule.addTags.joined(separator: "、")]
        if let group = rule.assignGroupID { actions.append("建议分组 \(group)") }
        if rule.markSensitive { actions.append("标记为敏感") }
        let state = rule.enabled ? "" : "[已禁用] "
        let flow = rule.stopOnMatch ? "命中即停止" : "命中后继续穿透"
        return ["\(order). \(state)\(rule.name) ｜ id \(rule.id) ｜ 优先级 \(rule.priority) ｜ \(flow)", "   条件：\(describe(rule.condition))", "   动作：\(actions.isEmpty ? "无" : actions.joined(separator: "；"))"]
    }

    /// 条件的自然语言说明：各非空条件以「且」连接；全空为「任何内容」。
    static func describe(_ condition: FunnelCondition) -> String {
        var parts: [String] = []
        if !condition.contentKinds.isEmpty { parts.append("形态为 " + condition.contentKinds.map(\.title).joined(separator: " / ")) }
        if !condition.fileExtensions.isEmpty { parts.append("文件扩展名为 " + condition.fileExtensions.joined(separator: "、")) }
        if !condition.sourceApps.isEmpty { parts.append("来源应用为 " + condition.sourceApps.joined(separator: "、") + "（不区分大小写，整词包含或精确）") }
        if !condition.domains.isEmpty { parts.append("域名匹配 " + condition.domains.joined(separator: "、") + "（含子域；`.*` 表示任一子域）") }
        if !condition.keywords.isEmpty { parts.append("包含关键词 " + condition.keywords.joined(separator: "、") + "（不区分大小写）") }
        if let regex = condition.regex, !regex.isEmpty { parts.append("匹配正则 /\(regex)/") }
        if condition.requireLocalPath { parts.append("含本地路径") }
        if condition.requireImage { parts.append("是图片") }
        if condition.requireSensitive { parts.append("是敏感内容（已标记敏感或识别为密钥 / Token）") }
        return parts.isEmpty ? "任何内容" : parts.joined(separator: "，且 ")
    }
}

/// `.standard` 规则的进程内缓存：剪贴板每次采集都在后台队列 `load`，缓存免去重复的 `UserDefaults` JSON 反序列化。
/// 锁保护读写；`save` / `resetToDefaults` 落盘后同步刷新，保证与磁盘值一致。自定义测试 suite 不经过缓存，直读直写。
private final class FunnelRuleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var rules: [FunnelRule]?

    func load() -> [FunnelRule]? { lock.withLock { rules } }
    func store(_ next: [FunnelRule]) { lock.withLock { rules = next } }
}

/// 漏斗规则存储：`UserDefaults` key `cf.funnelRules`，支持注入自定义 suite；增删改与导入导出为纯函数，落盘显式调用 `save`。
/// 仅 `.standard` 走进程内缓存（`FunnelRuleCache`）；注入的自定义 suite 直读直写，保证单测完全隔离。
enum TagGroupFunnelStore {
    static let key = "cf.funnelRules"
    private static let standardCache = FunnelRuleCache()

    /// 读取规则：无值 / 空数组 / 解析失败时返回内置规则。`.standard` 命中缓存零反序列化，首次解码后常驻。
    static func load(from defaults: UserDefaults = .standard) -> [FunnelRule] {
        if defaults === UserDefaults.standard, let cached = standardCache.load() { return cached }
        let stored = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([FunnelRule].self, from: $0) }
        let rules = stored.flatMap { $0.isEmpty ? nil : $0 } ?? TagGroupFunnelEngine.builtInRules
        if defaults === UserDefaults.standard { standardCache.store(rules) }
        return rules
    }

    /// 落盘规则数组（与 `exportJSON` 同一 JSON 形态）；`.standard` 同步刷新缓存。
    static func save(_ rules: [FunnelRule], to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        defaults.set(data, forKey: key)
        if defaults === UserDefaults.standard { standardCache.store(rules) }
    }

    /// 恢复内置规则：清空自定义存储，下次 `load` 回到 `builtInRules`；`.standard` 缓存同步刷新。
    static func resetToDefaults(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        if defaults === UserDefaults.standard { standardCache.store(TagGroupFunnelEngine.builtInRules) }
    }

    /// 按 id 原位替换；不存在则追加到末尾。
    static func upsert(_ rule: FunnelRule, into rules: [FunnelRule]) -> [FunnelRule] {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return rules + [rule] }
        return rules.indices.map { $0 == index ? rule : rules[$0] }
    }

    /// 按 id 移除规则。
    static func remove(id: String, from rules: [FunnelRule]) -> [FunnelRule] { rules.filter { $0.id != id } }

    /// 按 id 切换启用 / 禁用。
    static func toggleEnabled(id: String, in rules: [FunnelRule]) -> [FunnelRule] {
        rules.map { item in var rule = item; if rule.id == id { rule.enabled.toggle() }; return rule }
    }

    /// 导入规则：接受带 `schemaVersion` 的协议载荷或裸数组；校验协议版本与 id 非空且唯一。
    static func importJSON(_ json: String) throws -> [FunnelRule] {
        let data = Data(json.utf8)
        let rules: [FunnelRule]
        if let payload = try? JSONDecoder().decode(FunnelProtocolPayload.self, from: data) {
            guard payload.schemaVersion == FunnelProtocolPayload.currentVersion else { throw FunnelImportError.unsupportedSchema(payload.schemaVersion) }
            rules = payload.rules
        } else {
            rules = try JSONDecoder().decode([FunnelRule].self, from: data)
        }
        let ids = rules.map(\.id)
        guard ids.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }), Set(ids).count == ids.count else { throw FunnelImportError.invalidRuleIDs }
        return rules
    }

    /// 导出规则为 JSON 数组（键有序），可与 `importJSON` 无损往返。
    static func exportJSON(_ rules: [FunnelRule]) throws -> String {
        String(decoding: try JSONEncoder.funnel.encode(rules), as: UTF8.self)
    }
}
