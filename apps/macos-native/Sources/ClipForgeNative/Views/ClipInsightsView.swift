import SwiftUI

/// 洞察窗双段：习惯洞察（M5 · 纯本地）/ 进度总结（M4）。
enum InsightSegment: String, CaseIterable, Identifiable, Sendable {
    case habits, progress

    var id: String { rawValue }
    /// 分段控件展示名。
    var title: String { self == .habits ? "习惯洞察" : "进度总结" }
}

/// 进度总结载荷：引擎产出的脱敏提示词与被跳过的敏感条数。
struct ProgressPayload: Equatable, Sendable {
    var prompt: String
    var skippedSensitive: Int
}

/// 洞察视图的纯展示逻辑（无 UI 依赖，单测直接覆盖）：进度总结取数、时间窗选项、原文回溯、敏感跳过文案与占比。
enum ClipInsightsLogic {
    /// 进度总结取数：`.selected` 且多选非空时取多选（优先于全量），否则取全部已加载；标题直接写入提示词「时间窗」。
    /// ponytail: `ClipItem` 只有展示用相对时间、没有机器可读时间戳，时间窗仅作总结口径标注、不按时间过滤；模型补 timestamp 后在此接入过滤。
    static func progressSource(selected: [ClipItem], all: [ClipItem], window: InsightTimeWindow) -> (clips: [ClipItem], windowTitle: String) {
        if window == .selected, !selected.isEmpty { return (selected, "当前多选（\(selected.count) 条）") }
        let scope = window == .selected ? "全部已加载" : window.title
        return (all, "\(scope)（\(all.count) 条）")
    }

    /// 进度总结可选时间窗：没有多选时不展示「当前选中」。
    static func windows(hasSelection: Bool) -> [InsightTimeWindow] {
        InsightTimeWindow.allCases.filter { $0 != .selected || hasSelection }
    }

    /// 重复片段预览 → 原文：预览经压缩截断（≤ 120 字），直接沉淀会截断模板；按预览回溯完整正文，找不到时退回预览。
    static func originalContent(for preview: String, in clips: [ClipItem]) -> String {
        clips.first { SmartActions.inputPreview(for: $0.content) == preview }?.content ?? preview
    }

    /// 敏感跳过提示：0 条时说明未发现，避免「跳过 0 条」的生硬文案。
    static func sensitiveSkipText(_ count: Int) -> String {
        count > 0 ? "已自动跳过 \(count) 条敏感记录" : "未发现敏感记录"
    }

    /// 占比（0…1）：分母 ≤ 0 时返回 0，避免空数据 / 全敏感时除零；结果钳制到 0…1。
    static func share(_ count: Int, of total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(count) / Double(total)))
    }
}

/// 洞察与进度窗内容（M4 进度总结 + M5 纯本地习惯洞察）：双段切换；统计与载荷均在后台 `.task(id:)` 计算，主线程零阻塞。
/// 外壳复用 `GlassWindowShell`（浅色 / 深色毛玻璃 + 顶边细高光，无黑框）；视图不依赖 `AppModel`，动作全部经闭包回调。
struct ClipInsightsView: View {
    /// 全部已加载条目：习惯统计与全量总结的数据源。
    let clips: [ClipItem]
    /// 当前多选条目；非空时进度总结默认取多选。
    var selectedClips: [ClipItem]
    /// 复制进度总结载荷到剪贴板。
    let onCopyPrompt: (String) -> Void
    /// 把进度总结载荷发给默认 AI 生成总结。
    let onSendToAI: (String) -> Void
    /// 把重复片段沉淀为快捷提示词（传完整原文，而非截断预览）。
    let onCreatePromptFromSnippet: (String) -> Void
    /// 前往漏斗 / 应用规则设置。
    let onOpenRules: () -> Void
    /// 关闭窗口。
    let onClose: () -> Void

    @State private var segmentID: String = InsightSegment.habits.rawValue
    /// 进度总结时间窗：有默认取「当前选中」，否则取「最近 7 天」。
    @State private var windowID: String
    @State private var habit: ClipHabitReport?
    @State private var summary: ProgressPayload?

    init(
        clips: [ClipItem], selectedClips: [ClipItem] = [],
        onCopyPrompt: @escaping (String) -> Void, onSendToAI: @escaping (String) -> Void,
        onCreatePromptFromSnippet: @escaping (String) -> Void, onOpenRules: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        self.clips = clips
        self.selectedClips = selectedClips
        self.onCopyPrompt = onCopyPrompt
        self.onSendToAI = onSendToAI
        self.onCreatePromptFromSnippet = onCreatePromptFromSnippet
        self.onOpenRules = onOpenRules
        self.onClose = onClose
        _windowID = State(initialValue: (selectedClips.isEmpty ? InsightTimeWindow.last7Days : .selected).rawValue)
    }

    /// 进度总结后台任务键：条目 / 多选 / 时间窗任一变化才重算。
    private struct SummaryRequest: Equatable, Sendable {
        var clips: [ClipItem]
        var selected: [ClipItem]
        var window: InsightTimeWindow
    }

    private var segment: InsightSegment { InsightSegment(rawValue: segmentID) ?? .habits }
    private var selectedWindow: InsightTimeWindow { InsightTimeWindow(rawValue: windowID) ?? .today }

    var body: some View {
        GlassWindowShell {
            VStack(spacing: 0) {
                header
                segmentRow
                switch segment {
                case .habits: habitsSegment
                case .progress: progressSegment
                }
            }
        }
        .task(id: clips) {
            let source = self.clips
            self.habit = await Task.detached(priority: .utility) { ClipInsightsEngine.analyzeHabits(clips: source) }.value
        }
        .task(id: SummaryRequest(clips: self.clips, selected: self.selectedClips, window: self.selectedWindow)) {
            let request = SummaryRequest(clips: self.clips, selected: self.selectedClips, window: self.selectedWindow)
            self.summary = await Task.detached(priority: .utility) {
                let source = ClipInsightsLogic.progressSource(selected: request.selected, all: request.clips, window: request.window)
                let built = ClipInsightsEngine.buildProgressSummaryPrompt(clips: source.clips, windowTitle: source.windowTitle)
                return ProgressPayload(prompt: built.prompt, skippedSensitive: built.skippedSensitive)
            }.value
        }
    }

    // MARK: - 头部与分段

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 13, weight: .semibold)).foregroundStyle(CFColor.blue)
            Text("洞察与进度").font(.cfSans(14.5, .semibold)).foregroundStyle(CFColor.ink)
            StatusPill(text: "本地统计 · 零 Token", fg: CFColor.green, bg: CFColor.greenSoft)
            Spacer(minLength: 0)
            Text("Esc 或 ⌘W 关闭").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(CFColor.ink2)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(NoChromeButtonStyle())
            .help("关闭洞察窗")
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 20)
        .frame(height: 48)
    }

    private var segmentRow: some View {
        VStack(spacing: 10) {
            pillTrack(InsightSegment.allCases.map { SegmentItem(id: $0.id, title: $0.title, count: nil) }, selection: $segmentID)
                .frame(maxWidth: .infinity)
            Rectangle().fill(CFColor.hairline).frame(height: 0.5)
        }
        .padding(.top, 2)
    }

    /// 轻量分段条：well 胶囊槽 + 抬升激活片（同设置页视觉；原生 bordered 控件在无框玻璃窗里会带黑框，不使用）。
    private func pillTrack(_ items: [SegmentItem], selection: Binding<String>) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let active = item.id == selection.wrappedValue
                Button { selection.wrappedValue = item.id } label: {
                    HStack(spacing: 4) {
                        Text(item.title).font(.cfSans(11.5, active ? .semibold : .medium))
                            .foregroundStyle(active ? CFColor.ink : CFColor.ink2).lineLimit(1)
                        if let count = item.count {
                            Text("\(count)").monospacedDigit().font(.cfMono(9.5, .medium)).foregroundStyle(CFColor.ink3)
                        }
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 24)
                    .background { if active { Capsule(style: .continuous).fill(CFColor.elevated) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(NoChromeButtonStyle())
            }
        }
        .padding(4)
        .background(Capsule(style: .continuous).fill(CFColor.well))
    }

    // MARK: - 习惯洞察（M5）

    private var habitsSegment: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if let habit {
                    statCards(habit)
                    kindBars(habit)
                    repeatedSection(habit)
                    rulesSection(habit)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func statCards(_ report: ClipHabitReport) -> some View {
        HStack(alignment: .top, spacing: 10) {
            statCard("总条目", value: report.totalClips, tint: CFColor.ink)
            statCard("敏感已保护", value: report.sensitiveCount, tint: CFColor.green)
            statCard("报错热点", value: report.errorCount, tint: report.errorCount > 0 ? CFColor.red : CFColor.ink3)
            appsCard(report)
        }
    }

    private func statCard(_ title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(value)").monospacedDigit().font(.cfSans(22, .semibold)).foregroundStyle(tint).lineLimit(1)
            Text(title).font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(cardBackground)
    }

    private func appsCard(_ report: ClipHabitReport) -> some View {
        let apps = Array(report.topApps.prefix(5))
        return VStack(alignment: .leading, spacing: 5) {
            SectionLabel("高频应用 Top 5")
            if apps.isEmpty { emptyHint("暂无数据") }
            ForEach(apps, id: \.name) { app in
                HStack(spacing: 8) {
                    Text(app.name).font(.cfSans(11.5, .medium)).foregroundStyle(CFColor.ink).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(app.count)").monospacedDigit().font(.cfMono(10.5)).foregroundStyle(CFColor.ink3)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(width: 196, alignment: .leading)
        .background(cardBackground)
    }

    private func kindBars(_ report: ClipHabitReport) -> some View {
        let kept = report.totalClips - report.sensitiveCount
        let peak = report.topKinds.map(\.count).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("类型分布")
            if report.topKinds.isEmpty { emptyHint("暂无数据") }
            ForEach(report.topKinds, id: \.kind) { kind in
                HStack(spacing: 8) {
                    Text(kind.kind).font(.cfSans(11)).foregroundStyle(CFColor.ink2).lineLimit(1).frame(width: 60, alignment: .leading)
                    GeometryReader { proxy in
                        let width = max(3, proxy.size.width * CGFloat(ClipInsightsLogic.share(kind.count, of: peak)))
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous).fill(CFColor.wellStrong)
                            Capsule(style: .continuous).fill(CFColor.blue).frame(width: width)
                        }
                    }
                    .frame(height: 6)
                    Text("\(kind.count) · \(Int((ClipInsightsLogic.share(kind.count, of: kept) * 100).rounded()))%")
                        .monospacedDigit().font(.cfMono(10.5)).foregroundStyle(CFColor.ink3).frame(width: 76, alignment: .trailing)
                }
            }
        }
    }

    private func repeatedSection(_ report: ClipHabitReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("重复复制片段")
            if report.repeatedSnippets.isEmpty { emptyHint("暂无重复复制的片段") }
            ForEach(Array(report.repeatedSnippets.enumerated()), id: \.offset) { _, snippet in
                HStack(spacing: 8) {
                    Text("×\(snippet.count)").monospacedDigit().font(.cfMono(10.5, .semibold)).foregroundStyle(CFColor.blueInk).frame(width: 28, alignment: .leading)
                    Text(snippet.preview).font(.cfMono(11)).foregroundStyle(CFColor.ink).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    CFButton("沉淀为提示词", kind: .ghost, height: 22) {
                        self.onCreatePromptFromSnippet(ClipInsightsLogic.originalContent(for: snippet.preview, in: self.clips))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(cardBackground)
            }
        }
    }

    private func rulesSection(_ report: ClipHabitReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("规则建议")
                Spacer(minLength: 8)
                CFButton("前往漏斗规则", kind: .ghost, height: 22, action: onOpenRules)
            }
            if report.suggestedRuleHints.isEmpty { emptyHint("暂无规则建议") }
            ForEach(Array(report.suggestedRuleHints.enumerated()), id: \.offset) { _, hint in
                HStack(alignment: .top, spacing: 7) {
                    Circle().fill(CFColor.amber).frame(width: 4, height: 4).padding(.top, 6)
                    Text(hint).font(.cfSans(11.5)).foregroundStyle(CFColor.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text).font(.cfSans(11)).foregroundStyle(CFColor.ink3)
    }

    /// 统计卡底：well 浅底 + 发丝描边。
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).fill(CFColor.well)
            .overlay(RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5))
    }

    // MARK: - 进度总结（M4）

    private var progressSegment: some View {
        VStack(alignment: .leading, spacing: 10) {
            pillTrack(windowItems, selection: $windowID)
            HStack(spacing: 8) {
                Text(summaryCaption).font(.cfSans(11)).foregroundStyle(CFColor.ink2).lineLimit(1)
                Spacer(minLength: 8)
                CFButton("复制载荷", height: 28) { self.onCopyPrompt(self.summary?.prompt ?? "") }
                    .disabled(summary == nil)
                CFButton("发给默认 AI 生成总结", kind: .blue, height: 28) { self.onSendToAI(self.summary?.prompt ?? "") }
                    .disabled(summary == nil)
            }
            payloadPreview
            Text("时间窗仅标注总结口径：条目按所选范围整体汇总，未按时间过滤。")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var windowItems: [SegmentItem] {
        ClipInsightsLogic.windows(hasSelection: !selectedClips.isEmpty).map {
            SegmentItem(id: $0.id, title: $0.title, count: $0 == .selected ? selectedClips.count : clips.count)
        }
    }

    private var summaryCaption: String {
        "已脱敏聚合载荷 · " + (summary.map { ClipInsightsLogic.sensitiveSkipText($0.skippedSensitive) } ?? "正在生成…")
    }

    private var payloadPreview: some View {
        ScrollView {
            Group {
                if let prompt = summary?.prompt {
                    Text(prompt).font(.cfMono(10.5)).foregroundStyle(CFColor.ink2).lineSpacing(2).textSelection(.enabled)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(cardBackground)
    }
}
