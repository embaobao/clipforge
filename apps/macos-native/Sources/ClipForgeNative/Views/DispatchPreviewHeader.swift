import SwiftUI

/// 生成结果的一行折叠小条：默认只显示模板短标题 + `查看输入 ▸`；展开后才丝滑显示脱敏输入预览与提示词（可微调），再点收起。
/// 提示词 / 系统指令默认不再铺开，避免文字墙淹没真正的输出。
struct DispatchPreviewHeader: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let templateLabel: String
    let promptPreview: String
    let inputPreview: String
    var allowsTune: Bool = true
    @State private var expanded = false

    private var label: String { templateLabel.isEmpty ? "AI 生成" : templateLabel }
    private var isSensitive: Bool { inputPreview.contains("•") }
    private var toggleTitle: String { expanded ? "收起输入 ▴" : "查看输入 ▸" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            collapsedBar
            if expanded {
                detailPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CFColor.elevated.opacity(0.72))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// 折叠态一行：整行可点，展开 / 收起共用同一入口。
    private var collapsedBar: some View {
        Button {
            withAnimation(reduceMotion ? nil : DesignTokens.easeFast) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(CFColor.blueInk)
                Text(label)
                    .font(.cfSans(11, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(toggleTitle)
                    .font(.cfSans(10, .medium))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(NoChromeButtonStyle())
        .help(expanded ? "收起输入预览与提示词" : "查看本次发送的脱敏输入与提示词")
        .accessibilityLabel("\(label)，\(toggleTitle)")
    }

    /// 展开态：脱敏输入预览 + 脱敏提示词 + 微调入口（流式运行中不可微调）。
    private var detailPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: isSensitive ? "lock.shield.fill" : "text.alignleft")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isSensitive ? CFColor.amber : CFColor.ink3)
                Text(isSensitive ? "输入 · 已脱敏" : "输入")
                    .font(.cfMono(8.5, .semibold))
                    .foregroundStyle(CFColor.ink3)
                Spacer(minLength: 4)
                if allowsTune {
                    Button { model.tuneLastDispatchPrompt() } label: {
                        Text("微调")
                            .font(.cfSans(10, .semibold))
                            .foregroundStyle(CFColor.ink2)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Capsule(style: .continuous).fill(CFColor.wellStrong))
                    }
                    .buttonStyle(NoChromeButtonStyle())
                    .help("把本次指令填回输入框微调后重新生成")
                }
            }
            Text(inputPreview.isEmpty ? "（无输入）" : inputPreview)
                .font(isSensitive ? .cfMono(10, .semibold) : .cfSans(10.5, .medium))
                .foregroundStyle(isSensitive ? CFColor.amber : CFColor.ink2)
                .lineSpacing(2)
                .lineLimit(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(promptPreview.isEmpty ? "（本次未记录提示词）" : promptPreview)
                .font(.cfMono(9.5))
                .foregroundStyle(CFColor.ink3)
                .lineSpacing(2)
                .lineLimit(6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CFColor.well.opacity(0.72))
        }
    }
}

/// 版本栈切换器：仅 ≥2 个版本时轻显 `‹ 1/2 ›`，可无损撤回 / 前进。
struct DispatchVersionPager: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.dispatchHistory.count >= 2 {
            HStack(spacing: 2) {
                Button { model.previousDraft() } label: {
                    Text("‹")
                        .font(.cfMono(11, .semibold))
                        .foregroundStyle(CFColor.ink2)
                        .frame(width: 18, height: 22)
                }
                .buttonStyle(NoChromeButtonStyle())
                .disabled(!model.canGoPreviousDraft || model.isDispatchRunning)
                .opacity(model.canGoPreviousDraft && !model.isDispatchRunning ? 1 : 0.35)
                .help("上一版 ⌃←")

                Text("\(max(0, model.dispatchHistoryIndex) + 1)/\(model.dispatchHistory.count)")
                    .font(.cfMono(9.5, .semibold))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)

                Button { model.nextDraft() } label: {
                    Text("›")
                        .font(.cfMono(11, .semibold))
                        .foregroundStyle(CFColor.ink2)
                        .frame(width: 18, height: 22)
                }
                .buttonStyle(NoChromeButtonStyle())
                .disabled(!model.canGoNextDraft || model.isDispatchRunning)
                .opacity(model.canGoNextDraft && !model.isDispatchRunning ? 1 : 0.35)
                .help("下一版 ⌃→")
            }
            .padding(.horizontal, 4)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(CFColor.wellStrong.opacity(0.75)))
        }
    }
}
