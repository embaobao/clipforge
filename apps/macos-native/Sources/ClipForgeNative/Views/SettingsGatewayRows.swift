import SwiftUI

/// 本机模型行（Ollama / LM Studio / Magpie）：状态灯 + 延迟 + 真实模型下拉 + 设为默认。
struct LocalGatewayRowView: View {
    let spec: LocalGatewaySpecModel
    let status: LocalGatewayStatus?
    let models: [String]
    let selectedModel: String
    let isDefault: Bool
    let onSelectModel: (String) -> Void
    let onSetDefault: () -> Void

    private var online: Bool { status?.online == true }

    var body: some View {
        HStack(spacing: 10) {
            ChannelStatusMark(state: online ? .ready : .idle)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(spec.label)
                        .font(.cfSans(12.5, .semibold))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                    if isDefault {
                        StatusPill(text: "默认", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                    }
                }
                Text(subtitle)
                    .font(.cfMono(9.5))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            modelControl
            if isDefault {
                StatusPill(text: "已默认", fg: CFColor.green, bg: CFColor.greenSoft)
            } else {
                SilentOutlineButton(title: "设为默认", help: "设为派发默认本地模型") { onSetDefault() }
                    .disabled(!online || models.isEmpty)
                    .opacity(!online || models.isEmpty ? 0.4 : 1)
            }
        }
        .padding(.vertical, 8)
    }

    private var subtitle: String {
        guard let status, status.online else {
            return "未检测到 · 装好 Ollama 或 LM Studio 后点「重新检测」"
        }
        let latency = status.latencyMs.map { " · \($0)ms" } ?? ""
        let count = models.isEmpty ? "" : " · \(models.count) 个模型"
        return "在线\(latency)\(count)"
    }

    @ViewBuilder
    private var modelControl: some View {
        if online && !models.isEmpty {
            Menu {
                ForEach(models, id: \.self) { name in
                    Button {
                        onSelectModel(name)
                    } label: {
                        Label(name, systemImage: selectedModel == name ? "checkmark" : "circle")
                    }
                }
            } label: {
                chip(text: selectedModel.isEmpty ? "选模型" : selectedModel, active: !selectedModel.isEmpty)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("从本机已拉取模型中选择")
        } else {
            chip(text: online ? "暂无模型" : "未运行", active: false)
                .opacity(0.6)
        }
    }

    private func chip(text: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.cfMono(10, .medium))
                .foregroundStyle(active ? CFColor.ink : CFColor.ink3)
                .lineLimit(1)
                .frame(maxWidth: 150, alignment: .leading)
            Image(systemName: "chevron.down")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(CFColor.ink3)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(CFColor.hairline, lineWidth: 0.6)
                .allowsHitTesting(false)
        }
    }
}

/// 在线兼容网关行：状态灯 + 行内模型下拉 + 测试并刷新 + 设为默认 + 编辑 + ⋯ 更多菜单。
struct OnlineGatewayRowView: View {
    let gateway: GatewayConfigModel
    let phase: GatewayProbePhase
    let models: [String]
    let currentModel: String?
    let isDefault: Bool
    let hasKey: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onSelectModel: (String) -> Void
    let onTest: () -> Void
    let onSetDefault: () -> Void
    let onEdit: () -> Void
    let onMove: (Int) -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    let onCopyError: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                ChannelStatusMark(state: markState)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(gateway.name)
                            .font(.cfSans(12.5, .semibold))
                            .foregroundStyle(CFColor.ink)
                            .lineLimit(1)
                        if isDefault {
                            StatusPill(text: "默认", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                        }
                        if gateway.requiresKey && !hasKey {
                            StatusPill(text: "缺 Key", fg: CFColor.red, bg: CFColor.redSoft)
                        }
                    }
                    Text(subtitle)
                        .font(.cfMono(9.5))
                        .foregroundStyle(CFColor.ink2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                modelMenu
                SilentOutlineButton(title: "测试并刷新", help: "调用 /models 拉取真实模型列表") { onTest() }
                if isDefault {
                    StatusPill(text: "已默认", fg: CFColor.green, bg: CFColor.greenSoft)
                } else {
                    SilentOutlineButton(title: "设为默认", help: "设为在线网关默认主力") { onSetDefault() }
                }
                SilentOutlineButton(title: "编辑", help: "编辑名称 / 地址 / Key") { onEdit() }
                moreMenu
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

    private var subtitle: String {
        switch phase {
        case .probing: return "\(gateway.url) · 拉取模型中…"
        case .ready(let ms, let list):
            let latency = ms > 0 ? "\(ms)ms · " : ""
            return "\(gateway.url) · \(latency)\(list.count) 个模型"
        case .failed(let short, _):
            return "\(gateway.url) · 失败 · \(short)"
        case .idle:
            if gateway.requiresKey && !hasKey { return "\(gateway.url) · 还没填 API Key" }
            if currentModel == nil { return "\(gateway.url) · 还没选模型" }
            return gateway.url
        }
    }

    @ViewBuilder
    private var modelMenu: some View {
        Menu {
            if models.isEmpty {
                Button("先点「测试并刷新」拉取模型") {}
                    .disabled(true)
            } else {
                ForEach(models, id: \.self) { name in
                    Button {
                        onSelectModel(name)
                    } label: {
                        Label(name, systemImage: currentModel == name ? "checkmark" : "circle")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(currentModel ?? "选模型")
                    .font(.cfMono(10, .medium))
                    .foregroundStyle(currentModel == nil ? CFColor.amber : CFColor.ink)
                    .lineLimit(1)
                    .frame(maxWidth: 150, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(CFColor.ink3)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(currentModel == nil ? CFColor.amber.opacity(0.5) : CFColor.hairline, lineWidth: 0.6)
                    .allowsHitTesting(false)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("直接切换该网关的模型")
    }

    private var moreMenu: some View {
        Menu {
            Button { onMove(-1) } label: { Label("上移", systemImage: "arrow.up") }
                .disabled(!canMoveUp)
            Button { onMove(1) } label: { Label("下移", systemImage: "arrow.down") }
                .disabled(!canMoveDown)
            Divider()
            Button { onToggle() } label: { Label("停用", systemImage: "pause.circle") }
            Divider()
            Button(role: .destructive) { onDelete() } label: { Label("删除网关", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(CFColor.ink2)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("上移 / 下移 / 停用 / 删除")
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
        .padding(.leading, 21)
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
