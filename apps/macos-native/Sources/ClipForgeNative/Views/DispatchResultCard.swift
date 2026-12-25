import SwiftUI

/// 派发结果卡：状态徽章 + 校验问题展开 + 就地编辑实时重算 + 按状态克制的动作按钮。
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

    private var statusTitle: String {
        switch statusKind {
        case .ok:
            return (model.autoCopyStatus?.contains("写入剪贴板") ?? false) ? "已进剪贴板" : "校验通过"
        case .warn: return "校验告警"
        case .blocked: return "已拦截 / 失败"
        case .neutral: return result.head.contains("已停止") ? "已停止" : "已返回"
        }
    }

    private var statusColor: Color {
        switch statusKind {
        case .ok: return CFColor.green
        case .warn: return CFColor.amber
        case .blocked: return CFColor.red
        case .neutral: return CFColor.blue
        }
    }

    private var cardFill: Color {
        switch statusKind {
        case .ok: return CFColor.greenSoft
        case .warn: return CFColor.amberSoft
        case .blocked: return CFColor.redSoft
        case .neutral: return CFColor.blueSoft
        }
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
        VStack(alignment: .leading, spacing: 7) {
            DispatchPreviewHeader(
                templateLabel: model.lastTemplateLabel,
                promptPreview: model.lastPromptPreview,
                inputPreview: model.lastInputPreview,
                allowsTune: !model.isDispatchRunning
            )
            header
            Text(result.head)
                .font(.cfMono(9.5, .medium))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(2)
            if model.editingResult {
                editor
            } else {
                bodyText
                if showOriginalComparison {
                    originalComparisonPanel
                }
                if let status = model.autoCopyStatus, !status.isEmpty {
                    autoCopyLine(status)
                }
            }
            if statusKind != .ok && (!issues.isEmpty || !missingPlaceholders.isEmpty) {
                issueList
            }
            actions
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(cardFill))
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.editingResult)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.outputValidation)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: showOriginalComparison)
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

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
            Text(statusTitle)
                .font(.cfMono(10, .semibold))
                .foregroundStyle(statusColor)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !model.editingResult && (statusKind == .ok || statusKind == .neutral) {
                Button { model.beginEditingResult() } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(CFColor.ink2)
                        .frame(width: 22, height: 20)
                        .background(Capsule(style: .continuous).fill(CFColor.elevated.opacity(0.7)))
                }
                .buttonStyle(NoChromeButtonStyle())
                .help("就地编辑结果并实时重校验")
            }
        }
    }

    private var bodyText: some View {
        Text(result.body)
            .font(.cfSans(12, .regular))
            .lineSpacing(3)
            .foregroundStyle(CFColor.ink)
            .textSelection(.enabled)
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

    private func autoCopyLine(_ status: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: statusKind == .ok ? "checkmark.circle" : "exclamationmark.shield")
                .font(.system(size: 10, weight: .semibold))
            Text(status)
                .font(.cfMono(10, .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(statusColor)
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

    @ViewBuilder
    private var actions: some View {
        if model.editingResult {
            HStack(spacing: 6) {
                CFButton("保存编辑 ⌘↵", kind: .primary, action: model.commitEditingResult)
                CFButton("取消 Esc", kind: .ghost, action: model.cancelEditingResult)
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                switch statusKind {
                case .ok:
                    standardResultActions(includeReplace: canReplaceOriginal)
                case .warn:
                    HStack(spacing: 6) {
                        CFButton("带约束重试", kind: .primary) { model.retryDispatch(withConstraint: true) }
                        CFButton("重来 ⌘R", action: model.regenerateDispatch)
                        CFButton("编辑", action: model.beginEditingResult)
                        CFButton("仍要复制", action: model.forceCopyResult)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        CFButton(showOriginalComparison ? "收起原文" : "对比原文", kind: .ghost, action: toggleComparison)
                        DispatchVersionPager()
                        Spacer(minLength: 0)
                    }
                case .blocked:
                    HStack(spacing: 6) {
                        CFButton("重试", kind: .primary) { model.retryDispatch(withConstraint: false) }
                        CFButton("重来 ⌘R", action: model.regenerateDispatch)
                        CFButton("切备用通道", action: model.retryWithAlternateChannel)
                        CFButton("复制载荷回退", action: model.copyDispatchFallback)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        CFButton(showOriginalComparison ? "收起原文" : "对比原文", kind: .ghost, action: toggleComparison)
                        DispatchVersionPager()
                        Spacer(minLength: 0)
                    }
                case .neutral:
                    standardResultActions(includeReplace: canReplaceOriginal)
                }
            }
            .padding(.top, 2)
        }
    }

    /// 成功 / 中性结果卡的快捷闭环栏：回贴 · 复制 · 重来 · 版本栈 · 编辑 · 对比原文。
    private func standardResultActions(includeReplace: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                CFButton("回贴 ⌘↵", kind: .primary, action: model.pasteDispatchResult)
                CFButton("复制 ⌘C", action: model.copyDispatchResult)
                CFButton("重来 ⌘R", action: model.regenerateDispatch)
                DispatchVersionPager()
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                CFButton("编辑", kind: .ghost, action: model.beginEditingResult)
                CFButton(showOriginalComparison ? "收起原文" : "对比原文", kind: .ghost, action: toggleComparison)
                if includeReplace {
                    CFButton("替换原文", kind: .ghost, action: model.replaceClipWithDispatchResult)
                }
                CFButton("存随记 ⌘S", kind: .ghost, action: model.saveDispatchResultAsNote)
                CFButton("调起会话", kind: .ghost, action: model.openExternalAgentSession)
                Spacer(minLength: 0)
            }
        }
    }

    private func toggleComparison() {
        withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
            showOriginalComparison.toggle()
        }
    }
}
