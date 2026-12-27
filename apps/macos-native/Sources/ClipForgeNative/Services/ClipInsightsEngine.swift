import Foundation

/// M4 · 进度总结时间窗：聚合最近剪贴板生成周报 / 项目决策摘要时的取数范围（分段控件 / 菜单项）。
enum InsightTimeWindow: String, CaseIterable, Identifiable, Sendable {
    case last2Hours, today, last3Days, last7Days, selected

    var id: String { rawValue }
    /// 分段控件 / 菜单展示名。
    var title: String { [.last2Hours: "最近 2 小时", .today: "今天", .last3Days: "最近 3 天", .last7Days: "最近 7 天", .selected: "当前选中"][self] ?? "" }
}

/// M5 · 纯本地复制习惯报告（零网络、零 Token）；所有预览已脱敏，可直接展示。
struct ClipHabitReport: Equatable, Sendable {
    /// 参与统计的非空条目数（含敏感条目）。
    var totalClips: Int
    /// 命中敏感预检的条目数（已从各项统计中剔除）。
    var sensitiveCount: Int
    var topApps: [(name: String, count: Int)]
    var topKinds: [(kind: String, count: Int)]
    /// 重复复制 ≥ 2 次的片段（脱敏预览），按次数降序。
    var repeatedSnippets: [(preview: String, count: Int)]
    var errorCount: Int
    /// 「建议沉淀为快捷提示词」清单。
    var suggestedPrompts: [String]
    /// 「建议新增漏斗规则 / 应用规则」清单。
    var suggestedRuleHints: [String]

    /// 元组数组不满足 `Equatable`（无法自动合成），逐字段手写比较。
    static func == (lhs: ClipHabitReport, rhs: ClipHabitReport) -> Bool {
        guard lhs.totalClips == rhs.totalClips, lhs.sensitiveCount == rhs.sensitiveCount, lhs.errorCount == rhs.errorCount,
              lhs.suggestedPrompts == rhs.suggestedPrompts, lhs.suggestedRuleHints == rhs.suggestedRuleHints else { return false }
        return lhs.topApps.count == rhs.topApps.count && lhs.topKinds.count == rhs.topKinds.count && lhs.repeatedSnippets.count == rhs.repeatedSnippets.count
            && zip(lhs.topApps, rhs.topApps).allSatisfy { $0.name == $1.name && $0.count == $1.count }
            && zip(lhs.topKinds, rhs.topKinds).allSatisfy { $0.kind == $1.kind && $0.count == $1.count }
            && zip(lhs.repeatedSnippets, rhs.repeatedSnippets).allSatisfy { $0.preview == $1.preview && $0.count == $1.count }
    }
}

/// M4 / M5 离线洞察引擎（纯函数、零 I/O、零网络）：把时间窗内剪贴板整理成结构化总结提示词；统计复制习惯并给出快捷提示词 / 规则建议。敏感条目一律不进入任何输出。
enum ClipInsightsEngine {
    /// 单次总结最多列出的片段数（超出仅计数），避免提示词随历史无限膨胀。
    static let maxSummaryItems = 200
    private static let topLimit = 5
    /// 可沉淀为快捷提示词的内容类型（链接 / 文件 / 图片不适合作为提示词模板）。
    private static let promptKinds: Set<SmartContentKind> = [.prompt, .code, .text, .errorLog, .json]

    /// 同一（来源应用 · 内容类型）下的片段组：`total` 为条目数，`items` 为去重后的预览及重复次数。
    private struct SummaryGroup {
        var heading: String
        var total = 0
        var items: [(preview: String, count: Int)] = []
    }

    /// 剔除空串，并按「预检标记或内容形态命中密钥特征」拆出敏感条目（后者仅计数，不进入任何输出）。
    private static func partition(_ clips: [ClipItem]) -> (kept: [ClipItem], sensitive: [ClipItem]) {
        let usable = clips.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let isSecret = { (clip: ClipItem) in clip.isSensitive || SmartActions.detectKind(clip.content, kind: clip.kind, url: clip.url) == .secretToken }
        return (usable.filter { !isSecret($0) }, usable.filter(isSecret))
    }

    /// M4 · 生成「本周进展 / 关键决策 / 遗留风险 / 下一步计划」结构化总结提示词：按来源应用 + 内容类型分组、同文去重并标注重复次数；敏感条目跳过并计数，其余正文经 `inputPreview` 脱敏压缩。
    static func buildProgressSummaryPrompt(clips: [ClipItem], windowTitle: String) -> (prompt: String, skippedSensitive: Int) {
        let (kept, sensitive) = partition(clips)
        let listed = Array(kept.prefix(maxSummaryItems))
        var groups: [SummaryGroup] = []
        for clip in listed {
            let heading = "\(clip.app) · \(SmartActions.detectKind(clip.content, kind: clip.kind, url: clip.url).title)"
            let preview = SmartActions.inputPreview(for: clip.content)
            guard let index = groups.firstIndex(where: { $0.heading == heading }) else {
                groups.append(SummaryGroup(heading: heading, total: 1, items: [(preview: preview, count: 1)]))
                continue
            }
            groups[index].total += 1
            if let item = groups[index].items.firstIndex(where: { $0.preview == preview }) { groups[index].items[item].count += 1 } else { groups[index].items.append((preview: preview, count: 1)) }
        }
        var lines = [
            "你是一名项目助理。请仅依据下方「剪贴板片段汇总」生成结构化的项目进度总结，输出中文 Markdown；不要编造未出现的信息。",
            "【时间窗】\(windowTitle)",
            "【片段数】\(kept.count) 条，来自 \(Set(kept.map(\.app)).count) 个应用；已自动跳过 \(sensitive.count) 条敏感内容。",
            ""
        ]
        if groups.isEmpty { lines.append("（该时间窗内没有可用的剪贴板片段）") }
        for group in groups {
            lines.append("### \(group.heading)（\(group.total) 条）")
            for (index, item) in group.items.enumerated() {
                lines.append("\(index + 1). \(item.preview)\(item.count > 1 ? "（×\(item.count)）" : "")")
            }
        }
        if kept.count > listed.count { lines.append("（另有 \(kept.count - listed.count) 条未列出）") }
        lines += ["", "## 请按以下结构输出", "### 本周进展", "### 关键决策", "### 遗留风险", "### 下一步计划", "要求：每条给出可执行、可验证的描述并引用对应片段序号；素材不足的章节写「信息不足」，不要臆测。"]
        return (lines.joined(separator: "\n"), sensitive.count)
    }

    /// M5 · 纯本地复制习惯统计：忽略空串，敏感条目仅计数；高频重复片段 → 建议沉淀为快捷提示词；高频报错 / 来源应用 → 建议新增漏斗规则 / 应用规则。
    static func analyzeHabits(clips: [ClipItem]) -> ClipHabitReport {
        let (kept, sensitive) = partition(clips)
        let kinds = kept.map { SmartActions.detectKind($0.content, kind: $0.kind, url: $0.url) }
        let repeated = rank(kept.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }, minimum: 2)
        let topApps = rank(kept.map(\.app))
        let errorCount = kinds.filter { $0 == .errorLog }.count
        var hints: [String] = []
        if errorCount >= 3 { hints.append("报错日志出现 \(errorCount) 次：建议新增「报错漏斗规则」，自动打 #报错 标签并优先推荐 Codex / Claude Code 排障") }
        if let hot = topApps.first, hot.count >= 5 { hints.append("「\(hot.item)」来源复制 \(hot.count) 次：建议新增该应用规则（固定标签 / 自动分组 / 免打扰采集）") }
        if !sensitive.isEmpty { hints.append("检测到 \(sensitive.count) 条敏感内容：建议开启敏感内容自动脱敏或跳过采集规则") }
        let prompts = repeated.filter { promptKinds.contains(SmartActions.detectKind($0.item)) }.prefix(3)
            .map { "把「\(SmartActions.inputPreview(for: $0.item))」沉淀为快捷提示词（已复制 \($0.count) 次）" }
        return ClipHabitReport(
            totalClips: kept.count + sensitive.count, sensitiveCount: sensitive.count, topApps: topApps.map { (name: $0.item, count: $0.count) },
            topKinds: rank(kinds.map(\.title)).map { (kind: $0.item, count: $0.count) },
            repeatedSnippets: repeated.prefix(topLimit).map { (preview: SmartActions.inputPreview(for: $0.item), count: $0.count) },
            errorCount: errorCount, suggestedPrompts: prompts, suggestedRuleHints: hints
        )
    }

    /// 按键计数并排序：次数降序，同次保持首次出现顺序；`minimum` 过滤低频项。
    private static func rank(_ items: [String], minimum: Int = 1) -> [(item: String, count: Int)] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for item in items {
            if counts[item] == nil { order.append(item) }
            counts[item, default: 0] += 1
        }
        return order.enumerated().compactMap { entry -> (offset: Int, item: String, count: Int)? in
            let count = counts[entry.element] ?? 0
            return count >= minimum ? (offset: entry.offset, item: entry.element, count: count) : nil
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.offset < $1.offset }.map { (item: $0.item, count: $0.count) }
    }
}
