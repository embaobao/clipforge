import SwiftUI

/// 本机能力状态条：Ollama / LM Studio / Magpie / Vision OCR / Translation 真实状态点 + 探测按钮。
struct LocalCapabilityStatusView: View {
    @EnvironmentObject private var model: AppModel
    /// 窄面板（Companion）使用短标签，设置页使用完整标签。
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            ForEach(LocalGatewayProbe.fallbackSpecs, id: \.id) { spec in
                let status = model.localGatewayStatuses.first(where: { $0.id == spec.id })
                dot(text: spec.label, ok: status?.online == true, help: helpText(spec, status))
            }
            dot(
                text: compact ? "OCR" : "Vision OCR",
                ok: AppleCapabilities.isVisionOCRAvailable,
                help: "Vision 离线 OCR（中英文，带 64 条 LRU 缓存）"
            )
            dot(
                text: compact ? "翻译" : "Translation",
                ok: AppleCapabilities.isTranslationFrameworkAvailable,
                help: "macOS Translation 框架：\(AppleCapabilities.translationFrameworkLabel)"
            )
            Spacer(minLength: 0)
            if model.isProbingLocalCapabilities {
                ProgressView().controlSize(.mini).scaleEffect(0.62)
            } else {
                Button("探测本机模型") { model.refreshLocalCapabilities(force: true) }
                    .buttonStyle(NoChromeButtonStyle())
                    .font(.cfSans(9.5, .medium))
                    .foregroundStyle(CFColor.blueInk)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(CFColor.blueSoft))
                    .help("探测 Ollama / LM Studio / Magpie / Vision OCR / Translation")
            }
        }
        .onAppear { if model.localGatewayStatuses.isEmpty { model.refreshLocalCapabilities() } }
    }

    private func dot(text: String, ok: Bool, help: String) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(ok ? CFColor.green : CFColor.ink3.opacity(0.45))
                .frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.cfSans(compact ? 9 : 10, .medium))
                .foregroundStyle(ok ? CFColor.ink2 : CFColor.ink3)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(help)
    }

    private func helpText(_ spec: LocalGatewaySpecModel, _ status: LocalGatewayStatus?) -> String {
        guard let status, status.online else { return "\(spec.label)：未检测到（\(spec.baseUrl)）" }
        let latency = status.latencyMs.map { " · \($0)ms" } ?? ""
        return "\(spec.label)：在线 · \(status.model)\(latency)"
    }
}
