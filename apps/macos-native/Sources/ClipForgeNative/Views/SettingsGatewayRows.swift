import SwiftUI

/// 网关行视图模型（rowID 区分本机内置与已配置兼容网关）。
struct GatewayRow: Identifiable, Equatable {
    let id: String
    let gatewayID: String
    let isLocal: Bool
    let name: String
    let baseURL: String
    let model: String
    let requiresKey: Bool
}

/// 单行优先级条目：pin/主力单选 + 状态灯 + 名称/URL/planFact + 静默描边操作。
struct GatewayPriorityRow: View {
    @EnvironmentObject private var model: AppModel
    let row: GatewayRow
    let index: Int
    let isPrimary: Bool
    let phase: GatewayProbePhase
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onPromote: () -> Void
    let onMove: (Int) -> Void
    let onToggle: () -> Void
    let onTest: () -> Void
    let onEditKey: () -> Void
    let onCopyError: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                promoteButton
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        ChannelStatusMark(state: markState)
                        Text(row.name)
                            .font(.cfSans(12.5, .semibold))
                            .foregroundStyle(CFColor.ink)
                            .lineLimit(1)
                        Text(row.model)
                            .font(.cfMono(9.5, .medium))
                            .foregroundStyle(CFColor.ink3)
                            .lineLimit(1)
                    }
                    Text("\(row.baseURL) · \(planFact)")
                        .font(.cfMono(9.5))
                        .foregroundStyle(CFColor.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(planHelp)
                }
                Spacer(minLength: 8)
                actions
            }
            if case .failed(_, let detail) = phase {
                errorStrip(detail)
            }
        }
        .padding(.vertical, 8)
    }

    private var markState: ChannelMarkState {
        switch phase {
        case .idle: return .idle
        case .probing: return .probing
        case .ready: return .ready
        case .failed: return .failed
        }
    }

    private var roleLabel: String { isPrimary ? "主力" : "降级 #\(index)" }

    private var planFact: String {
        switch phase {
        case .probing: return "探测中…"
        case .ready(let ms, let models):
            let count = models.isEmpty ? "" : " · \(models.count) 模型"
            return "\(roleLabel) · \(ms)ms\(count)"
        case .failed(let short, _): return "失败 · \(short)"
        case .idle:
            if row.requiresKey {
                return "\(roleLabel) · \(model.keychainHasKey(row.gatewayID) ? "Keychain" : "缺 Key")"
            }
            return "\(roleLabel) · \(row.isLocal ? "本机直连" : "未测速")"
        }
    }

    private var planHelp: String {
        if case .failed(_, let detail) = phase { return detail }
        return "\(row.name) · \(row.baseURL)"
    }

    private var promoteButton: some View {
        Button(action: onPromote) {
            ZStack {
                Circle()
                    .strokeBorder(CFColor.ink3.opacity(0.55), lineWidth: 1)
                    .frame(width: 14, height: 14)
                if isPrimary {
                    Circle().fill(CFColor.blue).frame(width: 8, height: 8)
                }
            }
            .frame(width: 22, height: 22)
        }
        .buttonStyle(NoChromeButtonStyle())
        .help(isPrimary ? "当前主力" : "设为主力（置顶并启用）")
    }

    private var actions: some View {
        HStack(spacing: 4) {
            SilentOutlineButton(title: "测试", help: "真实探测 \(row.baseURL)/models") { onTest() }
            SilentOutlineIcon(system: "arrow.up", help: "上移", disabled: !canMoveUp) { onMove(-1) }
            SilentOutlineIcon(system: "arrow.down", help: "下移", disabled: !canMoveDown) { onMove(1) }
            if !row.isLocal && row.requiresKey {
                SilentOutlineButton(title: "编辑 Key", help: "编辑 Keychain API Key") { onEditKey() }
            }
            SilentOutlineButton(title: "停用", help: "移到已停用区") { onToggle() }
        }
    }

    private func errorStrip(_ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(detail)
                .font(.cfMono(9.5))
                .foregroundStyle(CFColor.red)
                .textSelection(.enabled)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            SilentOutlineButton(title: "复制", help: "复制完整错误") { onCopyError(detail) }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.redSoft.opacity(0.7))
        }
        .padding(.leading, 31)
    }
}

/// 静默描边文字按钮（右侧行内操作）。
struct SilentOutlineButton: View {
    let title: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.cfSans(10.5, .medium))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? CFColor.hover : Color.clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(CFColor.hairline, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// 静默描边图标按钮（上移 / 下移）。
struct SilentOutlineIcon: View {
    let system: String
    let help: String
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .frame(width: 22, height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? CFColor.hover : Color.clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(CFColor.hairline, lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        }
        .buttonStyle(NoChromeButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// 真实 audit_log 统计块（统一等宽数字）。
struct GatewayStatTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.cfMono(15, .semibold))
                .monospacedDigit()
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
            Text(label)
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CFColor.well)
        }
    }
}
