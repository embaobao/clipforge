import SwiftUI

/// 派发结果卡：顶部「剪贴板协议落点徽章 + 模型短名 + 耗时」→ 默认折叠的一行输入小条 → 干净直出的输出正文 → 克制操作栏；
/// 校验问题按状态展开，支持就地编辑实时重校验与按状态分流的动作按钮。
struct DispatchResultCard: View {
    let result: DispatchResult
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showOriginalComparison = false

    private enum ResultStatus { case ok, warn, blocked, neutral }

    private var failed: Bool {
        result.fallbackPayload != nil || result.head.contains("失败") || result.head.contains("未返回")
    }

    private var statusKind: ResultStatus {
        if model.editingResult {
            switch model.outputValidation?.status {
            case "ok": return .ok
            case "warn": return .warn
            default: return .blocked
            }
        }
        if failed { return .blocked }
        if let validation = model.outputValidation {
            switch validation.status {
            case "ok": return .ok
            case "warn": return .warn
            default: return .blocked
            }
        }
        return result.head.contains("已停止") ? .warn : .neutral
    }

    private var statusColor: Color {
        switch statusKind {
        case .ok: return CFColor.green
        case .warn: return CFColor.amber
        case .blocked: return CFColor.red
        case .neutral: return CFColor.blue
        }
    }

    /// 卡面保持中性、颜色只留给徽章；告警 / 拦截仅轻微染色提醒。
    private var cardFill: Color {
        switch statusKind {
        case .warn: return CFColor.amberSoft.opacity(0.55)
        case .blocked: return CFColor.redSoft.opacity(0.55)
        case .ok, .neutral: return CFColor.well
        }
    }

    /// 收尾逻辑写入剪贴板后的统一状态文案：自动复制、手动复制（跳过校验）都算「已写入」。
    private var clipboardWritten: Bool {
        guard let status = model.autoCopyStatus, !status.isEmpty else { return false }
        return status.contains("写入剪贴板") || status.contains("已手动复制")
    }

    /// 剪贴板协议落点徽章：这条结果现在在哪、剪贴板有没有被写；编辑态按草稿校验结果实时反映。
    private var badge: (icon: String, text: String, color: Color, soft: Color) {
        if model.editingResult {
            switch model.outputValidation?.status {
            case "ok": return (icon: "checkmark.circle", text: "校验通过 · ⌘↵ 保存", color: CFColor.green, soft: CFColor.greenSoft)
            case "warn": return (icon: "exclamationmark.triangle", text: "草稿待校验 · 未写剪贴板", color: CFColor.amber, soft: CFColor.amberSoft)
            default: return (icon: "nosign", text: "草稿已拦截 · 未写剪贴板", color: CFColor.red, soft: CFColor.redSoft)
            }
        }
        if clipboardWritten {
            return (icon: "checkmark.circle", text: "已复制 · ⌘V 可贴", color: CFColor.green, soft: CFColor.greenSoft)
        }
        let suffix = (model.autoCopyStatus ?? "").isEmpty ? "" : " · 未写剪贴板"
        switch statusKind {
        case .warn: return (icon: "exclamationmark.triangle", text: "待校验\(suffix)", color: CFColor.amber, soft: CFColor.amberSoft)
        case .blocked: return (icon: "nosign", text: "已拦截\(suffix)", color: CFColor.red, soft: CFColor.redSoft)
        case .ok, .neutral: return (icon: "circle.lefthalf.filled", text: "详情预览\(suffix)", color: CFColor.blue, soft: CFColor.blueSoft)
        }
    }

    /// 本次生成的引擎短名：取结果头里的运行时通道名；若仍是当前网关则改显示其模型短名（去掉厂商前缀，如 `glm-5.3-flash`）。
    private var engineLabel: String {
        let headName = (result.head.components(separatedBy: " · ").first ?? "")
            .replacingOccurrences(of: " 执行失败", with: "")
        let channel = model.effectiveDispatchChannel()
        guard case .gateway(let id) = channel,
              model.availableGateways.first(where: { $0.id == id })?.name == headName,
              let modelName = model.currentModelName(for: channel),
              !GatewayModelResolver.isUnselected(modelName)
        else { return headName }
        let short = modelName.split(separator: "/").last
        return short.map { String($0) } ?? modelName
    }

    /// 引擎 · 耗时（· 已停止 / 已脱敏）的次要元信息。
    private var metaLabel: String {
        var parts = [engineLabel, model.formattedDispatchDuration(model.dispatchElapsedMs)]
        for marker in ["已停止", "已脱敏"] where result.head.contains(marker) { parts.append(marker) }
        return parts.joined(separator: " · ")
    }

    private var issues: [ValidationIssueModel] { model.outputValidation?.issues ?? [] }
    private var missingPlaceholders: [String] { model.outputValidation?.missingPlaceholders ?? [] }
    private var canReplaceOriginal: Bool {
        guard let key = model.activeKey else { return false }
        return key == "redact" || key.hasPrefix("local-")
    }
    private var originalComparisonText: String {
        let original = model.lastExecutedOriginal.isEmpty
            ? (model.displayedCompanionClip ?? model.currentClip)?.content ?? ""
            : model.lastExecutedOriginal
        guard !original.isEmpty else { return "（无原始内容）" }
        let safe = (SmartActions.detectKind(original) == .secretToken || ClipboardPrivacy.isSensitive(original))
            ? SmartActions.maskEdges(original)
            : original
        return safe.count > 1600 ? String(safe.prefix(1600)) + "…" : safe
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            DispatchPreviewHeader(
                templateLabel: model.lastTemplateLabel,
                promptPreview: model.lastPromptPreview,
                inputPreview: model.lastInputPreview,
                allowsTune: !model.isDispatchRunning
            )
            if model.editingResult {
                editor
            } else {
                bodyText
                if showOriginalComparison {
                    originalComparisonPanel
                }
            }
            if statusKind != .ok && (!issues.isEmpty || !missingPlaceholders.isEmpty) {
                issueList
            }
            if let status = model.autoCopyStatus, !status.isEmpty, !model.editingResult,
               statusKind == .warn || statusKind == .blocked {
                statusDetail(status)
            }
            actions
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous).fill(cardFill))
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.editingResult)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.outputValidation)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: showOriginalComparison)
    }

    /// 协议落点头部：徽章（图标 + 文案）+ 引擎短名 · 耗时；完整状态文案挂在悬停提示上，不再单独占行。
    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: badge.icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(badge.text)
                    .font(.cfSans(10.5, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(badge.color)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule(style: .continuous).fill(badge.soft))
            .layoutPriority(1)
            .help(model.autoCopyStatus ?? result.head)
            .accessibilityLabel("剪贴板落点：\(badge.text)")

            Text(metaLabel)
                .font(.cfMono(9.5, .medium))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    /// 对比原文：展示脱敏后的原始输入，避免敏感凭据明文暴露。
    private var originalComparisonPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("原文（脱敏对比）")
                .font(.cfMono(8.5, .semibold))
                .foregroundStyle(CFColor.ink3)
            Text(originalComparisonText)
                .font(.cfMono(10.5, .regular))
                .lineSpacing(2)
                .foregroundStyle(CFColor.ink2)
                .lineLimit(12)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CFColor.elevated.opacity(0.65))
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// 输出正文：舒适行高、无装饰噪音，直接突出模型结果。
    private var bodyText: some View {
        Text(result.body)
            .font(.cfSans(12.5, .regular))
            .lineSpacing(4.5)
            .foregroundStyle(CFColor.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editor: some View {
        TextEditor(text: Binding(
            get: { model.editingResultDraft },
            set: { model.updateEditingResultDraft($0) }
        ))
        .font(.cfSans(12, .regular))
        .foregroundStyle(CFColor.ink)
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(minHeight: 120, maxHeight: 220)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(CFColor.elevated.opacity(0.78))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(statusColor.opacity(0.35), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }

    /// 告警 / 拦截时补一行原因（成功态由徽章直接表达，不重复）。
    private func statusDetail(_ status: String) -> some View {
        Text(status)
            .font(.cfSans(10.5))
            .foregroundStyle(statusColor)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var issueList: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !missingPlaceholders.isEmpty {
                Text("丢失占位符：\(missingPlaceholders.joined(separator: "、"))")
                    .font(.cfMono(10, .semibold))
                    .foregroundStyle(statusColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
                if !(issue.code == "missing_placeholder" && !missingPlaceholders.isEmpty) {
                    Text("· \(issue.message)")
                        .font(.cfSans(10.5, .medium))
                        .foregroundStyle(statusColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CFColor.elevated.opacity(0.62))
        }
    }

    /// 动作栏：首行按状态分流的主动作，次行统一的克制次要动作（对比原文 · 编辑 · 版本栈 · ⋯）。
    @ViewBuilder
    private var actions: some View {
        if model.editingResult {
            HStack(spacing: 6) {
                CFButton("保存编辑 ⌘↵", kind: .primary, action: model.commitEditingResult)
                CFButton("取消 Esc", kind: .ghost, action: model.cancelEditingResult)
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                switch statusKind {
                case .ok, .neutral:
                    HStack(spacing: 6) {
                        CFButton("回贴 ⌘↵", kind: .primary, action: model.pasteDispatchResult)
                        CFButton("复制 ⌘C", action: model.copyDispatchResult)
                        CFButton("重来 ⌘R", action: model.regenerateDispatch)
                        Spacer(minLength: 0)
                    }
                    utilityActions(edit: true, more: true)
                case .warn:
                    HStack(spacing: 6) {
                        CFButton("带约束重试", kind: .primary) { model.retryDispatch(withConstraint: true) }
                        CFButton("仍要复制", action: model.forceCopyResult)
                        CFButton("重来 ⌘R", action: model.regenerateDispatch)
                        Spacer(minLength: 0)
                    }
                    utilityActions(edit: true, more: true)
                case .blocked:
                    HStack(spacing: 6) {
                        CFButton("重试", kind: .primary) { model.retryDispatch(withConstraint: false) }
                        CFButton("切备用通道", action: model.retryWithAlternateChannel)
                        CFButton("重来 ⌘R", action: model.regenerateDispatch)
                        CFButton("复制载荷回退", action: model.copyDispatchFallback)
                        Spacer(minLength: 0)
                    }
                    utilityActions(edit: false, more: false)
                }
            }
        }
    }

    /// 次要动作行：对比原文（按需展开）· 编辑 · 版本栈 · 「⋯」更多（替换原文 / 存随记 / 调起会话）。
    @ViewBuilder
    private func utilityActions(edit: Bool, more: Bool) -> some View {
        HStack(spacing: 6) {
            CFButton(showOriginalComparison ? "收起原文" : "对比原文", kind: .ghost, action: toggleComparison)
            if edit {
                CFButton("编辑", kind: .ghost, action: model.beginEditingResult)
            }
            DispatchVersionPager()
            Spacer(minLength: 0)
            if more {
                moreMenu
            }
        }
    }

    /// 低频动作收进原生「⋯」菜单，操作栏只保留高频五键。
    private var moreMenu: some View {
        Menu {
            if canReplaceOriginal {
                Button("替换原文") { model.replaceClipWithDispatchResult() }
            }
            Button("存随记 ⌘S") { model.saveDispatchResultAsNote() }
            Button("调起会话") { model.openExternalAgentSession() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(CFColor.ink2)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多：替换原文 / 存随记 / 调起会话")
    }

    private func toggleComparison() {
        withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
            showOriginalComparison.toggle()
        }
    }
}
