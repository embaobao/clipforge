import SwiftUI
import AppKit

/// 「网关与模型」设置页：顶部当前可用状态 + 本地模型（免 Key）+ 在线网关（3 步搞定）+ 折叠高级设置。
struct SettingsGatewaySection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void

    @State private var phases: [String: GatewayProbePhase] = [:]
    @State private var disabledExpanded = false
    @State private var installExpanded = false
    @State private var advancedExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            statusCard
            localSection
            onlineSection
            disabledSection
            advancedSection
        }
        .onAppear {
            seedPhases()
            model.refreshLocalCapabilities()
            model.refreshSystemStatus()
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SettingsTitleBlock(
                title: "网关与模型",
                subtitle: "选一个可用的 AI 通道：本机模型免费私密，在线网关填一次 Key 就能用。"
            )
            Spacer(minLength: 0)
            CFButton(model.isProbingLocalCapabilities ? "检测中…" : "重新检测", height: 27) {
                model.refreshLocalCapabilities(force: true)
            }
            .disabled(model.isProbingLocalCapabilities)
            CFButton("+ 添加网关", kind: .primary, height: 27) {
                onPresent(.addGateway)
            }
        }
    }

    // MARK: - 当前可用状态卡

    private var statusCard: some View {
        let summary = defaultSummary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(summary.ready ? CFColor.green : CFColor.amber)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.text)
                        .font(.cfSans(13, .semibold))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                    Text("派发默认路由：\(model.dispatchRouteMode.title)")
                        .font(.cfSans(10.5))
                        .foregroundStyle(CFColor.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                routeMenu
            }
            if !summary.ready {
                HStack(spacing: 8) {
                    CFButton("探测本地模型", height: 26) {
                        model.refreshLocalCapabilities(force: true)
                    }
                    CFButton("添加在线网关", kind: .primary, height: 26) {
                        onPresent(.addGateway)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowSoft, radius: 5, x: 0, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
                .strokeBorder((summary.ready ? CFColor.green : CFColor.amber).opacity(0.22), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
    }

    private var routeMenu: some View {
        Menu {
            ForEach(DispatchRouteMode.allCases) { mode in
                Button { model.setDispatchRouteMode(mode) } label: {
                    Label(mode.title, systemImage: model.dispatchRouteMode == mode ? "checkmark" : "circle")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(model.dispatchRouteMode.shortTitle)
                    .font(.cfSans(11, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(CFColor.ink3)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("选择派发默认路由：本地模型 / 在线网关 / 自动（本地优先，失败回退在线）")
    }

    private var defaultSummary: (ready: Bool, text: String) {
        let channel = model.effectiveDispatchChannel()
        if case .gateway(let id) = channel,
           let gateway = model.availableGateways.first(where: { $0.id == id }) {
            let isLocal = model.localGatewayStatuses.contains(where: { $0.id == id })
            if let name = model.currentModelName(for: channel),
               !GatewayModelResolver.isUnselected(name) {
                let suffix = isLocal ? "（本地免费）" : ""
                return (true, "当前默认：\(gateway.name) · \(name)\(suffix)")
            }
            return (false, "已选 \(gateway.name)，但还没选模型")
        }
        if case .agent(let agent) = channel, model.isChannelAvailable(.agent(agent)) {
            return (true, "当前默认：\(model.friendlyChannelName(.agent(agent)))")
        }
        return (false, "还没有可用的 AI 通道")
    }

    // MARK: - 本地模型

    private var localSpecs: [LocalGatewaySpecModel] { LocalGatewayProbe.specs() }
    private var allLocalOffline: Bool { !model.localGatewayStatuses.contains(where: \.online) }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("本地模型（私密 · 免费 · 无需 API Key）")
                Spacer(minLength: 0)
                Text(allLocalOffline ? "未检测到本机服务" : "数据不出本机")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                ForEach(Array(localSpecs.enumerated()), id: \.element.id) { index, spec in
                    if index > 0 { RowDivider() }
                    let status = model.localGatewayStatuses.first(where: { $0.id == spec.id })
                    let models = status.map { model.localModels(for: $0) } ?? []
                    let selected = status.map { model.resolvedLocalModel(for: $0) } ?? ""
                    LocalGatewayRowView(
                        spec: spec, status: status, models: models,
                        selectedModel: GatewayModelResolver.isUnselected(selected) ? "" : selected,
                        isDefault: model.localModelEndpointID == spec.id,
                        onSelectModel: { model.selectLocalModel(endpointID: spec.id, model: $0) },
                        onSetDefault: { model.setDefaultLocalModel(endpointID: spec.id, model: selected) }
                    )
                }
            }

            if allLocalOffline {
                Text("装好 Ollama 或 LM Studio 后点「重新检测」即可，也可用下方「在线网关」。")
                    .font(.cfSans(11))
                    .foregroundStyle(CFColor.ink2)
                    .padding(.horizontal, 2)
            }

            DisclosureGroup(isExpanded: $installExpanded) {
                installCommandsCard
                    .padding(.top, 6)
            } label: {
                HStack(spacing: 5) {
                    SectionLabel("复制安装命令（本地模型）")
                    Spacer(minLength: 0)
                    Text("权重不随 App 打包，按需拉取")
                        .font(.cfSans(10))
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(1)
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var installCommandsCard: some View {
        let proxy = model.appConfig?.proxyUrl
        let script = LocalModelCatalog.pullScript(proxy: proxy)
        return PreferenceGroupCard {
            ForEach(Array(LocalModelCatalog.recommended.enumerated()), id: \.element.id) { index, item in
                if index > 0 { RowDivider() }
                let command = item.pullCommand(proxy: proxy)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(item.title) · \(item.sizeHint)")
                            .font(.cfSans(12, .medium))
                            .foregroundStyle(CFColor.ink)
                            .lineLimit(1)
                        Text("\(item.id) · \(item.note)")
                            .font(.cfMono(9.5))
                            .foregroundStyle(CFColor.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    SilentOutlineButton(title: "复制 pull 命令", help: command) {
                        copy(command, toast: "已复制：\(command)")
                    }
                }
                .padding(.vertical, 8)
            }
            RowDivider()
            HStack(spacing: 10) {
                Text("一键拉取脚本（含 ollama 检查与 ollama list 校验）")
                    .font(.cfSans(11.5))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                SilentOutlineButton(title: "复制拉取脚本", help: script) {
                    copy(script, toast: "已复制拉取脚本")
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - 在线网关

    private var onlineSection: some View {
        let enabled = enabledGateways
        let hasDefault = enabled.contains(where: \.isDefault)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("在线网关（选厂商 → 填 Key → 选模型）")
                Spacer(minLength: 0)
                CFButton("+ 添加网关", height: 24) {
                    onPresent(.addGateway)
                }
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                if enabled.isEmpty {
                    Text("还没有在线网关。点「+ 添加网关」，选厂商、填 Key、选模型，3 步就能用。")
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(enabled.enumerated()), id: \.element.id) { index, gateway in
                        if index > 0 { RowDivider() }
                        let phase = phaseFor(gateway)
                        let isDefault = gateway.isDefault || (!hasDefault && index == 0)
                        OnlineGatewayRowView(
                            gateway: gateway, phase: phase,
                            models: candidateModels(for: gateway),
                            currentModel: model.resolvedModel(for: gateway),
                            isDefault: isDefault,
                            hasKey: model.keychainHasKey(gateway.id),
                            canMoveUp: index > 0,
                            canMoveDown: index < enabled.count - 1,
                            onSelectModel: { model.selectGatewayModel(gatewayID: gateway.id, model: $0) },
                            onTest: { testGateway(gateway) },
                            onSetDefault: { model.setDefaultOnlineGateway(gateway.id) },
                            onEdit: { onPresent(.editGateway(gateway)) },
                            onMove: { moveGateway(gateway, delta: $0) },
                            onToggle: { model.setGatewayRowEnabled(GatewayPreferences.configuredRowID(gateway.id), enabled: false) },
                            onDelete: { model.deleteGateway(id: gateway.id) },
                            onCopyError: { copy($0, toast: "已复制完整错误") }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var disabledSection: some View {
        let rows = disabledGateways
        if !rows.isEmpty {
            DisclosureGroup(isExpanded: $disabledExpanded) {
                PreferenceGroupCard {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, gateway in
                        if index > 0 { RowDivider() }
                        HStack(spacing: 9) {
                            ChannelStatusMark(state: .idle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(gateway.name)
                                    .font(.cfSans(12.5, .medium))
                                    .foregroundStyle(CFColor.ink2)
                                    .lineLimit(1)
                                Text("\(gateway.url) · \(gateway.model)")
                                    .font(.cfMono(9.5))
                                    .foregroundStyle(CFColor.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            SilentOutlineButton(title: "启用", help: "移回在线网关列表") {
                                model.setGatewayRowEnabled(GatewayPreferences.configuredRowID(gateway.id), enabled: true)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 5) {
                    SectionLabel("已停用 (\(rows.count))")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)
            }
        }
    }

    // MARK: - 高级设置（折叠）

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $advancedExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                statsRow
                SettingsTranslateCard()
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                SectionLabel("高级设置（翻译 / 代理 / 统计）")
                Spacer(minLength: 0)
                Text("可选")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
    }

    private var statsRow: some View {
        let stats = model.auditStats
        let total = stats?.total ?? 0
        let hits = stats?.cacheHits ?? 0
        let rate = total > 0 ? String(format: "%.0f%%", Double(hits) / Double(total) * 100) : "—"
        return VStack(alignment: .leading, spacing: 6) {
            SectionLabel("调用统计")
                .padding(.horizontal, 2)
            HStack(spacing: 8) {
                GatewayStatTile(label: "总调用", value: "\(total)")
                GatewayStatTile(label: "缓存命中率", value: rate)
                GatewayStatTile(label: "错误数", value: "\(stats?.errors ?? 0)")
                GatewayStatTile(label: "P50", value: stats.map { "\($0.p50Ms)ms" } ?? "—")
                GatewayStatTile(label: "P95", value: stats.map { "\($0.p95Ms)ms" } ?? "—")
            }
            .help("来自真实 audit_log 统计（最近 1000 条脱敏元数据）")
        }
    }

    // MARK: - 数据与动作

    private var allConfiguredGateways: [GatewayConfigModel] {
        var list = model.appConfig?.gateways ?? []
        for item in model.gateways where !list.contains(where: { $0.id == item.id }) {
            list.append(GatewayConfigModel(
                id: item.id, name: item.name, model: item.model, url: item.url,
                isDefault: item.isDefault, requiresKey: item.requiresKey
            ))
        }
        let order = GatewayPreferences.order()
        var positions: [String: Int] = [:]
        for (index, id) in order.enumerated() where positions[id] == nil { positions[id] = index }
        return list.enumerated().sorted { lhs, rhs in
            let lp = positions[GatewayPreferences.configuredRowID(lhs.element.id)] ?? (order.count + lhs.offset)
            let rp = positions[GatewayPreferences.configuredRowID(rhs.element.id)] ?? (order.count + rhs.offset)
            return lp < rp
        }.map(\.element)
    }

    private var enabledGateways: [GatewayConfigModel] {
        allConfiguredGateways.filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
    }

    private var disabledGateways: [GatewayConfigModel] {
        allConfiguredGateways.filter {
            !GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
    }

    private func seedPhases() {
        for gateway in allConfiguredGateways where phases[gateway.id] == nil {
            let cached = model.availableModelsByGateway[gateway.id] ?? []
            if !cached.isEmpty {
                phases[gateway.id] = .ready(latencyMs: 0, models: cached)
            }
        }
    }

    private func phaseFor(_ gateway: GatewayConfigModel) -> GatewayProbePhase {
        if let phase = phases[gateway.id] { return phase }
        let cached = model.availableModelsByGateway[gateway.id] ?? []
        return cached.isEmpty ? .idle : .ready(latencyMs: 0, models: cached)
    }

    private func matchedPreset(for url: String) -> GatewayPreset? {
        let normalized = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = GatewayPresets.all.first(where: {
            !$0.isCustom && normalized.hasPrefix($0.baseURL.lowercased())
        }) {
            return exact
        }
        return normalized.contains("://") ? GatewayPresets.custom : nil
    }

    private func candidateModels(for gateway: GatewayConfigModel) -> [String] {
        var list = GatewayPresets.candidateModels(
            fetched: model.availableModelsByGateway[gateway.id] ?? [],
            preset: matchedPreset(for: gateway.url)
        )
        if let current = model.resolvedModel(for: gateway), !list.contains(current) {
            list.insert(current, at: 0)
        }
        return list
    }

    private func testGateway(_ gateway: GatewayConfigModel) {
        phases[gateway.id] = .probing
        Task { @MainActor in
            let phase = await model.fetchModels(for: gateway)
            phases[gateway.id] = phase
            switch phase {
            case .ready(let ms, let models):
                model.showToast("\(gateway.name) 已拉取 \(models.count) 个模型 · \(ms)ms")
            case .failed(let short, _):
                model.showToast("\(gateway.name) 失败：\(short)")
            default:
                break
            }
        }
    }

    private func moveGateway(_ gateway: GatewayConfigModel, delta: Int) {
        var ids = allConfiguredGateways.map { GatewayPreferences.configuredRowID($0.id) }
        guard let index = ids.firstIndex(of: GatewayPreferences.configuredRowID(gateway.id)) else { return }
        var target = index + delta
        while ids.indices.contains(target) {
            if GatewayPreferences.isEnabled(ids[target]) { break }
            target += delta
        }
        guard ids.indices.contains(target) else { return }
        ids.swapAt(index, target)
        model.saveGatewayOrder(ids)
    }

    private func copy(_ text: String, toast: String) {
        _ = model.copyToPasteboardMarked(text)
        model.showToast(toast)
    }
}
