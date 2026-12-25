import SwiftUI

/// 实时流式生成卡：呼吸点 + Agent 式逐字输出 + 末尾柔和闪动光标 + 首字 / 耗时微标。
struct DispatchLiveProgressView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false
    @State private var cursorOn = true

    private var liveStatusText: String {
        if let phase = model.dispatchPhaseText, !phase.isEmpty { return phase }
        return "生成中 \(model.formattedDispatchDuration(model.dispatchElapsedMs))"
    }

    private var cursorOpacity: Double {
        reduceMotion ? 1 : (cursorOn ? 0.9 : 0.15)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DispatchPreviewHeader(
                templateLabel: model.lastTemplateLabel,
                promptPreview: model.lastPromptPreview,
                inputPreview: model.lastInputPreview
            )
            VStack(alignment: .leading, spacing: 7) {
                headerRow
                if model.dispatchStreamingText.isEmpty {
                    waitingLine
                } else {
                    streamingText
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(CFColor.well)
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            breathing = true
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                cursorOn = false
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            breathingDots
            Text(liveStatusText)
                .font(.cfMono(10.5, .semibold))
                .foregroundStyle(CFColor.blueInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            liveBadge
            Button { model.cancelActiveDispatch() } label: {
                Text("停止 Esc")
                    .font(.cfSans(10.5, .semibold))
                    .foregroundStyle(CFColor.red)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(CFColor.redSoft))
            }
            .buttonStyle(NoChromeButtonStyle())
        }
    }

    private var breathingDots: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(CFColor.blue)
                    .frame(width: 4.5, height: 4.5)
                    .opacity(reduceMotion ? 0.8 : (breathing ? 1 : 0.25))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.14),
                        value: breathing
                    )
            }
        }
    }

    @ViewBuilder
    private var liveBadge: some View {
        if let ttft = model.dispatchTTFTMs {
            Text("首字 \(ttft)ms · \(model.formattedDispatchDuration(model.dispatchElapsedMs))")
                .font(.cfMono(9.5, .semibold))
                .foregroundStyle(CFColor.blueInk)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(CFColor.blueSoft))
        } else if model.dispatchElapsedMs > 0 {
            Text("等待首字 · \(model.formattedDispatchDuration(model.dispatchElapsedMs))")
                .font(.cfMono(9.5, .medium))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
        }
    }

    private var waitingLine: some View {
        Text("正在等待首个 token…")
            .font(.cfMono(10.5, .regular))
            .foregroundStyle(CFColor.ink3)
    }

    private var streamingText: some View {
        (Text(model.dispatchStreamingText).foregroundColor(CFColor.ink)
            + Text("▍").foregroundColor(CFColor.blue.opacity(cursorOpacity)))
            .font(.cfMono(11.5, .regular))
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
