import SwiftUI
import AppKit

/// 「网关与模型」全景管理页：有序降级优先级列表（双编码状态灯 + 真实探测）、
/// 真实审计统计、推荐小模型拉取命令、已停用折叠区与紧凑翻译网关配置卡。
struct SettingsGatewaySection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void

    @State private var phases: [String: GatewayProbePhase] = [:]
    @State private var testingAll = false
    @State private var disabledExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            statsRow
            gatewayList
            disabledSection
            recommendedModels
            SettingsTranslateCard()
        }
        .onAppear {
            seedLocalPhases()
            model.refreshSystemStatus()
        }
    }

    // MARK: - 头部与真实审计统计

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            SettingsTitleBlock(
                title: "网关与模型中心",
                subtitle: "按顺序逐档降级；API Key 直存 macOS Keychain，磁盘零明文。真实探测本机 Ollama / LM Studio / Magpie 与已配网关。"
            )
            Spacer(minLength: 0)
            CFButton(testingAll ? "测试中…" : "测试全部", height: 27) {
                Task { await testAll() }
            }
            .disabled(testingAll)
            CFButton("+ 添加网关", kind: .primary, height: 27) {
                onPresent(.addGateway)
            }
        }
    }

    private var statsRow: some View {
        let stats = model.auditStats
        let total = stats?.total ?? 0
        let hits = stats?.cacheHits ?? 0
        let rate = total > 0 ? String(format: "%.0f%%", Double(hits) / Double(total) * 100) : "—"
        return HStack(spacing: 8) {
            GatewayStatTile(label: "总调用", value: "\(total)")
            GatewayStatTile(label: "缓存命中率", value: rate)
            GatewayStatTile(label: "错误数", value: "\(stats?.errors ?? 0)")
            GatewayStatTile(label: "P50", value: stats.map { "\($0.p50Ms)ms" } ?? "—")
            GatewayStatTile(label: "P95", value: stats.map { "\($0.p95Ms)ms" } ?? "—")
        }
        .help("来自真实 audit_log 统计（最近 1000 条脱敏元数据）")
    }

    // MARK: - 有序降级优先级列表

    private var enabledRows: [GatewayRow] { allRows.filter { isEnabled($0) } }
    private var disabledRows: [GatewayRow] { allRows.filter { !isEnabled($0) } }

    private var gatewayList: some View {
        let rows = enabledRows
        let primary = rows.first?.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("降级优先级")
                Spacer(minLength: 0)
                Text("● 主力单选 · 上移 / 下移调整顺序，失败自动降级到下一项")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
            PreferenceGroupCard {
                if rows.isEmpty {
                    Text("全部网关已停用；可在下方「已停用」区重新启用。")
                        .font(.cfSans(12))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 14)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { RowDivider() }
                        GatewayPriorityRow(
                            row: row,
                            index: index,
                            isPrimary: row.id == primary,
                            phase: phases[row.id] ?? .idle,
                            canMoveUp: index > 0,
                            canMoveDown: index < rows.count - 1,
                            onPromote: { promote(row) },
                            onMove: { move(row, delta: $0) },
                            onToggle: { toggle(row) },
                            onTest: { Task { await probe(row) } },
                            onEditKey: { editKey(row) },
                            onCopyError: { copy($0, toast: "已复制完整错误") }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var disabledSection: some View {
        let rows = disabledRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(DesignTokens.easeFast) { disabledExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: disabledExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(CFColor.ink3)
                        SectionLabel("已停用 (\(rows.count))")
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(NoChromeButtonStyle())
                .padding(.horizontal, 2)

                if disabledExpanded {
                    PreferenceGroupCard {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { RowDivider() }
                            disabledRowView(row)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 推荐本机小模型

    private var recommendedModels: some View {
        let proxy = model.appConfig?.proxyUrl
        let script = LocalModelCatalog.pullScript(proxy: proxy)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("推荐本机小模型")
                Spacer(minLength: 0)
                Text(proxy?.isEmpty == false ? "pull 命令已带 HTTPS_PROXY 前缀" : "权重不随 App 打包，按需本机拉取")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
            PreferenceGroupCard {
                ForEach(Array(LocalModelCatalog.recommended.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider() }
                    let command = item.pullCommand(proxy: proxy)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.title)
                                    .font(.cfSans(12, .medium))
                                    .foregroundStyle(CFColor.ink)
                                    .lineLimit(1)
                                Text(item.sizeHint)
                                    .font(.cfMono(9.5))
                                    .foregroundStyle(CFColor.ink3)
                                    .lineLimit(1)
                            }
                            Text("\(item.id) · \(item.note)")
                                .font(.cfSans(10.5))
                                .foregroundStyle(CFColor.ink2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        SilentOutlineButton(title: "复制 pull 命令", help: command) {
                            copy(command, toast: "已复制：\(command)")
                        }
                    }
                    .padding(.vertical, 8)
                    .help(command)
                }
                RowDivider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("一键拉取诊断脚本")
                            .font(.cfSans(12, .medium))
                            .foregroundStyle(CFColor.ink)
                            .lineLimit(1)
                        Text("含 ollama 可用性检查、可选 HTTPS_PROXY 前缀与 ollama list 校验")
                            .font(.cfSans(10.5))
                            .foregroundStyle(CFColor.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    SilentOutlineButton(title: "复制拉取脚本", help: script) {
                        copy(script, toast: "已复制拉取脚本（含 ollama list 校验）")
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - 数据与动作

    private var allRows: [GatewayRow] { ordered(baseRows()) }

    private func baseRows() -> [GatewayRow] {
        let localRows = LocalGatewayProbe.specs().map { spec -> GatewayRow in
            let status = model.localGatewayStatuses.first(where: { $0.id == spec.id })
            let modelName: String
            if let status, !status.model.isEmpty {
                modelName = status.model
            } else {
                modelName = "local-model"
            }
            return GatewayRow(
                id: GatewayPreferences.localRowID(spec.id), gatewayID: spec.id, isLocal: true,
                name: spec.label, baseURL: spec.baseUrl, model: modelName, requiresKey: false
            )
        }
        var configured = model.appConfig?.gateways ?? []
        for item in model.gateways where !configured.contains(where: { $0.id == item.id }) {
            configured.append(GatewayConfigModel(
                id: item.id, name: item.name, model: item.model, url: item.url,
                isDefault: item.isDefault, requiresKey: item.requiresKey
            ))
        }
        let configuredRows = configured.map { gw in
            GatewayRow(
                id: GatewayPreferences.configuredRowID(gw.id), gatewayID: gw.id, isLocal: false,
                name: gw.name, baseURL: gw.url, model: gw.model, requiresKey: gw.requiresKey
            )
        }
        return localRows + configuredRows
    }

    private func ordered(_ rows: [GatewayRow]) -> [GatewayRow] {
        let order = GatewayPreferences.order()
        var positions: [String: Int] = [:]
        for (index, id) in order.enumerated() where positions[id] == nil { positions[id] = index }
        return rows.enumerated().sorted { lhs, rhs in
            let lp = positions[lhs.element.id] ?? (order.count + lhs.offset)
            let rp = positions[rhs.element.id] ?? (order.count + rhs.offset)
            return lp < rp
        }.map(\.element)
    }

    private func isEnabled(_ row: GatewayRow) -> Bool { GatewayPreferences.isEnabled(row.id) }

    private func probeItem(_ row: GatewayRow) -> GatewayHealthItem {
        GatewayHealthItem(
            rowID: row.id, kind: row.isLocal ? .local : .configured,
            name: row.name, baseURL: row.baseURL, model: row.model,
            requiresKey: row.requiresKey, gatewayID: row.gatewayID
        )
    }

    private func seedLocalPhases() {
        for status in model.localGatewayStatuses where status.online {
            let rowID = GatewayPreferences.localRowID(status.id)
            if phases[rowID] == nil {
                phases[rowID] = .ready(latencyMs: status.latencyMs ?? 0, models: status.models)
            }
        }
    }

    @MainActor
    private func testAll() async {
        guard !testingAll else { return }
        testingAll = true
        let rows = allRows
        for row in rows { phases[row.id] = .probing }
        let results = await GatewayHealthProbe.probeAll(
            rows.map(probeItem), keychain: model.keychain, proxyURL: model.appConfig?.proxyUrl
        )
        for result in results { phases[result.rowID] = result.phase }
        testingAll = false
    }

    @MainActor
    private func probe(_ row: GatewayRow) async {
        phases[row.id] = .probing
        let result = await GatewayHealthProbe.probe(
            probeItem(row), keychain: model.keychain, proxyURL: model.appConfig?.proxyUrl
        )
        phases[result.rowID] = result.phase
    }

    private func promote(_ row: GatewayRow) {
        var ids = allRows.map(\.id)
        ids.removeAll { $0 == row.id }
        ids.insert(row.id, at: 0)
        GatewayPreferences.setDisabled(row.id, false)
        model.saveGatewayOrder(ids)
        if !row.isLocal { model.setDefaultGateway(row.gatewayID) }
    }

    private func move(_ row: GatewayRow, delta: Int) {
        var ids = allRows.map(\.id)
        guard let index = ids.firstIndex(of: row.id) else { return }
        let enabled = isEnabled(row)
        var target = index + delta
        while ids.indices.contains(target) {
            let targetEnabled = GatewayPreferences.isEnabled(ids[target])
            if targetEnabled == enabled { break }
            target += delta
        }
        guard ids.indices.contains(target) else { return }
        ids.swapAt(index, target)
        model.saveGatewayOrder(ids)
    }

    private func toggle(_ row: GatewayRow) {
        model.setGatewayRowEnabled(row.id, enabled: !isEnabled(row))
    }

    private func editKey(_ row: GatewayRow) {
        let status = model.localGatewayStatuses.first(where: { $0.id == row.gatewayID })
        let item = GatewayItem(
            id: row.gatewayID, name: row.name, model: status?.model ?? row.model,
            url: row.baseURL, isDefault: model.selectedChannel.gatewayID == row.gatewayID,
            requiresKey: row.requiresKey, latency: "—"
        )
        onPresent(.editKey(item))
    }

    private func copy(_ text: String, toast: String) {
        _ = model.copyToPasteboardMarked(text)
        model.showToast(toast)
    }

    private func disabledRowView(_ row: GatewayRow) -> some View {
        HStack(spacing: 9) {
            ChannelStatusMark(state: .idle)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.cfSans(12.5, .medium))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                Text("\(row.baseURL) · \(row.model)")
                    .font(.cfMono(9.5))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            SilentOutlineButton(title: "启用", help: "移回降级优先级列表") { toggle(row) }
        }
        .padding(.vertical, 8)
    }
}
