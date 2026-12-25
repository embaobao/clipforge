import SwiftUI

/// 生成结果三段预览头部：模板标签 + 可折叠提示词（可微调）+ 输入脱敏预览。
struct DispatchPreviewHeader: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let templateLabel: String
    let promptPreview: String
    let inputPreview: String
    var allowsTune: Bool = true
    @State private var promptExpanded = false

    private var label: String { templateLabel.isEmpty ? "AI 生成" : templateLabel }
    private var isSensitive: Bool { inputPreview.contains("•") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("[\(label)]")
                    .font(.cfMono(10, .semibold))
                    .foregroundStyle(CFColor.blueInk)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(CFColor.blueSoft))
                Spacer(minLength: 4)
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.easeFast) { promptExpanded.toggle() }
                } label: {
                    Text(promptExpanded ? "收起提示词" : "提示词")
                        .font(.cfSans(10, .semibold))
                        .foregroundStyle(CFColor.ink2)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(Capsule(style: .continuous).fill(CFColor.well))
                }
                .buttonStyle(NoChromeButtonStyle())
                .help("查看本次发送的脱敏提示词")
                if allowsTune {
                    Button {
                        model.tuneLastDispatchPrompt()
                    } label: {
                        Text("微调")
                            .font(.cfSans(10, .semibold))
                            .foregroundStyle(CFColor.ink2)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(Capsule(style: .continuous).fill(CFColor.well))
                    }
                    .buttonStyle(NoChromeButtonStyle())
                    .help("把本次指令填回输入框微调后重新生成")
                }
            }

            if promptExpanded {
                Text(promptPreview.isEmpty ? "（本次未记录提示词）" : promptPreview)
                    .font(.cfMono(10, .regular))
                    .foregroundStyle(CFColor.ink2)
                    .lineSpacing(2)
                    .lineLimit(8)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(CFColor.elevated.opacity(0.65))
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack(spacing: 5) {
                Image(systemName: isSensitive ? "lock.shield.fill" : "text.alignleft")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isSensitive ? CFColor.amber : CFColor.ink3)
                Text("输入")
                    .font(.cfMono(8.5, .semibold))
                    .foregroundStyle(CFColor.ink3)
                Text(inputPreview.isEmpty ? "（无输入）" : inputPreview)
                    .font(isSensitive ? .cfMono(10, .semibold) : .cfSans(10.5, .medium))
                    .foregroundStyle(isSensitive ? CFColor.amber : CFColor.ink2)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSensitive ? CFColor.amberSoft.opacity(0.75) : CFColor.well.opacity(0.72))
            }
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
