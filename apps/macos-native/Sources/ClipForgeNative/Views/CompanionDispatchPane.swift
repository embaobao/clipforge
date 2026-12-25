import SwiftUI
import Combine
import AppKit

/// 「优化」面板：模板按钮 → 补充指令 → 结果编辑 / 校验 / 复制 / 回贴；通道默认已选好，不暴露内部术语。
struct CompanionDispatchPane: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var inputFocused: Bool

    private var isRunning: Bool { model.isDispatchRunning }

    private var firstLineTitle: String {
        let title = ClipStyle.firstLine(clip.content)
        return title.isEmpty ? clip.title : title
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                contextLine
                templateStrip
                promptComposer
                channelBar
                channelGuidanceCard
                LocalCapabilityStatusView(compact: true)
                liveFeedbackAndResult
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { if model.dispatchInputFocused { focusInput() } }
        .onReceive(NotificationCenter.default.publisher(for: .cfFocusDispatchInput)) { _ in focusInput() }
        .onChange(of: inputFocused) { _, focused in
            if focused { model.dispatchInputFocused = false }
        }
    }

    // MARK: - 1. 顶部上下文摘要

    private var contextLine: some View {
        HStack(spacing: 6) {
            ClipTypeGlyph(kind: clip.kindBadge)
            Text("\(clip.content.count) 字符")
                .font(.cfMono(10, .medium))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
            Text(firstLineTitle)
                .font(.cfSans(11, .medium))
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if clip.isSensitive || clip.sense?.warn == true {
                Text("含敏感信息")
                    .font(.cfMono(9, .semibold))
                    .foregroundStyle(CFColor.amber)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(CFColor.amberSoft))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CFColor.well))
    }

    // MARK: - 2. 模板快捷按钮（默认选中即用）

    private var templateStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if model.promptPresets.isEmpty {
                    Text("暂无模板").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3)
                } else {
                    ForEach(model.promptPresets) { preset in
                        let active = model.selectedPresetID == preset.id
                        Button {
                            let shift = NSEvent.modifierFlags.contains(.shift)
                            model.handlePresetClick(preset, shiftHeld: shift)
                        } label: {
                            HStack(spacing: 3) {
                                if active {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 8.5, weight: .semibold))
                                }
                                Text(preset.label)
                                    .font(.cfSans(10.5, active ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(active ? CFColor.blueInk : CFColor.ink2)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule(style: .continuous).fill(active ? CFColor.blueSoft : CFColor.well))
                        }
                        .buttonStyle(PressScaleStyle(scale: 0.96))
                        .help(templateHelp(preset))
                    }
                }
            }
        }
    }

    private func templateHelp(_ preset: PromptPresetModel) -> String {
        let oneClick = model.appConfig?.oneClickTemplate ?? true
        return oneClick
            ? "\(preset.description) · 点击立即执行，按住 Shift 仅填入微调"
            : "\(preset.description) · 点击填入输入框微调"
    }

    // MARK: - 3. 补充指令 + 发送

    private var promptComposer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(
                "",
                text: $model.dispatchPrompt,
                prompt: Text("补充指令，例如：更正式、只输出三条…（可留空）").foregroundColor(CFColor.ink3)
            )
            .textFieldStyle(.plain)
            .font(.cfSans(12.5, .regular))
            .foregroundStyle(CFColor.ink)
            .lineLimit(1)
            .frame(height: 20)
            .focused($inputFocused)
            .onSubmit { model.submitDispatchPrompt() }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(inputFocused ? CFColor.elevated : CFColor.well)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(inputFocused ? CFColor.blue.opacity(0.32) : CFColor.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            )

            if isRunning {
                Button { model.cancelActiveDispatch() } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "stop.fill").font(.system(size: 9, weight: .semibold))
                        Text("停止").font(.cfSans(11.5, .semibold))
                    }
                    .foregroundStyle(CFColor.red)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Capsule(style: .continuous).fill(CFColor.redSoft))
                }
                .buttonStyle(PressScaleStyle(scale: 0.96))
                .help("停止生成（Esc）")
            } else {
                Button { model.submitDispatchPrompt() } label: {
                    HStack(spacing: 3) {
                        Text("优化").font(.cfSans(11.5, .semibold))
                        Text("↵").font(.cfMono(10, .semibold)).opacity(0.8)
                    }
                    .foregroundStyle(CFColor.onAccent)
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                    .background(Capsule(style: .continuous).fill(CFColor.blue))
                }
                .buttonStyle(PressScaleStyle(scale: 0.96))
                .help("按当前模板优化剪贴板内容（↵）")
            }
        }
    }

    // MARK: - 4. 通道与策略（默认已选好，仅按需微调）

    private var channelBar: some View {
        HStack(spacing: 6) {
            Menu { channelMenuContent } label: {
                let effective = model.effectiveDispatchChannel()
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isChannelAvailable(effective) ? CFColor.green : CFColor.ink3)
                        .frame(width: 6, height: 6)
                    Text(channelLabel(effective))
                        .font(.cfSans(10.5, .semibold))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(CFColor.ink3)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(CFColor.well))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择本次优化使用的模型或助手")

            Button { model.toggleRedactBeforeSend() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield").font(.system(size: 9.5, weight: .semibold))
                    Text("脱敏").font(.cfSans(10.5, .semibold))
                }
                .foregroundStyle(model.dispatchRedactEnabled ? CFColor.blueInk : CFColor.ink2)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(model.dispatchRedactEnabled ? CFColor.blueSoft : CFColor.well))
            }
            .buttonStyle(NoChromeButtonStyle())
            .help("发送前自动脱敏敏感凭据")

            Button { model.toggleAutoCopyResult() } label: {
                let autoOn = model.appConfig?.autoCopyResult ?? true
                HStack(spacing: 4) {
                    Image(systemName: autoOn ? "doc.on.doc.fill" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("自动复制").font(.cfSans(10.5, .semibold))
                }
                .foregroundStyle(autoOn ? CFColor.blueInk : CFColor.ink2)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(autoOn ? CFColor.blueSoft : CFColor.well))
            }
            .buttonStyle(NoChromeButtonStyle())
            .help("校验通过后自动写入剪贴板；告警 / 阻断绝不覆盖")
            Spacer(minLength: 0)
        }
    }

    // MARK: - 分组通道菜单（本地模型 / 在线网关 / 其他助手）

    @ViewBuilder
    private var channelMenuContent: some View {
        Section("本地模型") {
            let locals = model.localGatewayStatuses.filter {
                $0.online && GatewayPreferences.isEnabled(GatewayPreferences.localRowID($0.id))
            }
            if locals.isEmpty {
                Button("未检测到本地模型，去设置探测") { openGatewaySettings() }
            } else {
                ForEach(locals) { status in
                    localMenuItem(status)
                }
            }
        }
        Section("在线网关") {
            let gateways = model.configuredOnlineGateways
            if gateways.isEmpty {
                Button("还没有在线网关，去设置添加") { openGatewaySettings() }
            } else {
                ForEach(gateways) { gateway in
                    onlineGatewayMenuItem(gateway)
                }
            }
        }
        Section("其他助手") {
            ForEach([ExternalAgent.claudeCode, .codexCLI, .cursor, .appleNotes], id: \.self) { agent in
                let channel = DispatchChannel.agent(agent)
                Button {
                    model.selectChannel(channel)
                } label: {
                    Label(
                        model.friendlyChannelName(channel),
                        systemImage: model.selectedChannel == channel
                            ? "checkmark"
                            : (model.isChannelAvailable(channel) ? "circle.fill" : "circle")
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func localMenuItem(_ status: LocalGatewayStatus) -> some View {
        let channel = DispatchChannel.gateway(id: status.id)
        let current = model.resolvedLocalModel(for: status)
        let models = model.localModels(for: status)
        let title = "\(status.label) · \(current.isEmpty ? "未选模型" : current)"
        if models.count > 1 {
            Menu {
                ForEach(models, id: \.self) { name in
                    Button {
                        model.selectLocalModel(endpointID: status.id, model: name)
                        model.selectChannel(channel)
                    } label: {
                        Label(name, systemImage: current == name ? "checkmark" : "circle")
                    }
                }
            } label: {
                Label(title, systemImage: model.selectedChannel == channel ? "checkmark" : "circle")
            }
        } else {
            Button {
                model.selectChannel(channel)
            } label: {
                Label(title, systemImage: model.selectedChannel == channel ? "checkmark" : "circle")
            }
        }
    }

    @ViewBuilder
    private func onlineGatewayMenuItem(_ gateway: GatewayConfigModel) -> some View {
        let channel = DispatchChannel.gateway(id: gateway.id)
        let current = model.resolvedModel(for: gateway)
        let models = model.availableModelsByGateway[gateway.id] ?? []
        let hasKey = !gateway.requiresKey || model.keychainHasKey(gateway.id)
        let title = "\(gateway.name) · \(current ?? (hasKey ? "未选模型" : "缺 Key"))"
        let symbol = model.selectedChannel == channel
            ? "checkmark" : (hasKey ? "circle" : "exclamationmark.triangle")
        if models.count > 1 && hasKey {
            Menu {
                ForEach(models, id: \.self) { name in
                    Button {
                        model.selectGatewayModel(gatewayID: gateway.id, model: name)
                        model.selectChannel(channel)
                    } label: {
                        Label(name, systemImage: current == name ? "checkmark" : "circle")
                    }
                }
            } label: {
                Label(title, systemImage: symbol)
            }
        } else {
            Button {
                model.selectChannel(channel)
            } label: {
                Label(title, systemImage: symbol)
            }
        }
    }

    // MARK: - 未就绪引导卡（不发无效请求）

    @ViewBuilder
    private var channelGuidanceCard: some View {
        let effective = model.effectiveDispatchChannel()
        if case .gateway(let id) = effective {
            let gateway = model.availableGateways.first(where: { $0.id == id })
            let isLocal = model.localGatewayStatuses.contains(where: { $0.id == id })
            if let gateway {
                let needsKey = gateway.requiresKey && !model.keychainHasKey(id)
                let current = model.currentModelName(for: effective) ?? ""
                let needsModel = GatewayModelResolver.isUnselected(current)
                if needsKey || needsModel {
                    guidanceBox(
                        title: needsKey ? "「\(gateway.name)」还没填 API Key" : "「\(gateway.name)」还没选模型",
                        detail: needsKey ? "填一次 Key 就能直接用，密钥只存在 macOS 钥匙串。" : GatewayModelResolver.missingModelGuidance,
                        gateway: gateway, isLocal: isLocal
                    )
                }
            } else {
                guidanceBox(
                    title: "当前通道还没就绪",
                    detail: "可能是本地服务未运行或网关已停用，去设置里重新检测即可。",
                    gateway: nil, isLocal: isLocal
                )
            }
        }
    }

    private func guidanceBox(
        title: String, detail: String, gateway: GatewayConfigModel?, isLocal: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.cfSans(11.5, .semibold))
                .foregroundStyle(CFColor.amber)
                .lineLimit(1)
            Text(detail)
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                CFButton("去设置配好", height: 24) { openGatewaySettings() }
                CFButton(isLocal ? "重新检测" : "重试拉取模型", height: 24) {
                    if isLocal {
                        model.refreshLocalCapabilities(force: true)
                        model.showToast("正在重新检测本地模型…")
                    } else if let gateway {
                        Task { @MainActor in
                            let phase = await model.fetchModels(for: gateway)
                            switch phase {
                            case .ready(_, let list): model.showToast("已拉取 \(list.count) 个模型")
                            case .failed(let short, _): model.showToast("拉取失败：\(short)")
                            default: break
                            }
                        }
                    } else {
                        openGatewaySettings()
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CFColor.amberSoft.opacity(0.55))
        }
    }

    private func channelLabel(_ channel: DispatchChannel) -> String {
        let name = model.friendlyChannelName(channel)
        if let modelName = model.currentModelName(for: channel), !GatewayModelResolver.isUnselected(modelName) {
            return "\(name) · \(modelName)"
        }
        return name
    }

    private func openGatewaySettings() {
        model.prefsTab = .gateway
        NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
    }

    // MARK: - 5. 实时流式反馈与结果卡（编辑 / 校验 / 复制 / 回贴）

    @ViewBuilder
    private var liveFeedbackAndResult: some View {
        if isRunning { liveProgressCard }
        if let result = model.dispatchResult {
            DispatchResultCard(result: result)
                .transition(.opacity.combined(with: .offset(y: 6)))
        }
    }

    private var liveStatusText: String {
        if let phase = model.dispatchPhaseText, !phase.isEmpty { return phase }
        return "生成中 \(model.formattedDispatchDuration(model.dispatchElapsedMs))"
    }

    private var liveProgressCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle()
                    .fill(CFColor.blue)
                    .frame(width: 6, height: 6)
                    .opacity(reduceMotion ? 1 : 0.65)
                Text(liveStatusText)
                    .font(.cfMono(10.5, .semibold))
                    .foregroundStyle(CFColor.blueInk)
                    .lineLimit(1)
                if model.dispatchElapsedMs > 0 && !liveStatusText.contains("生成中") {
                    Text(model.formattedDispatchDuration(model.dispatchElapsedMs))
                        .font(.cfMono(10, .medium))
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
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
            if !model.dispatchStreamingText.isEmpty {
                Text(model.dispatchStreamingText)
                    .font(.cfMono(11.5, .regular))
                    .lineSpacing(3)
                    .foregroundStyle(CFColor.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(CFColor.well))
        .transition(.opacity.combined(with: .offset(y: 4)))
    }

    private func focusInput() {
        inputFocused = false
        DispatchQueue.main.async { inputFocused = true }
    }
}
