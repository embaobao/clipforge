import SwiftUI

/// 系统状态与日志摘要：`plugins_doctor` 5 大能力状态 + `audit_log` 统计 +
/// 最近 5 条脱敏事件（点击行 `DisclosureGroup` 就地展开完整脱敏详情并支持复制）。
struct SettingsSystemStatusCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var expandedAudit: Set<String> = []

    private var recentEntries: [AuditEntryModel] { Array(model.auditEntries.prefix(5)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("系统状态与日志摘要")
                Spacer(minLength: 0)
                CFButton("刷新", height: 24) { model.refreshSystemStatus() }
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                if let doctor = model.pluginDoctor {
                    HStack(spacing: 6) {
                        StatusPill(text: "能力 \(doctor.enabledCount)/\(doctor.total)", fg: CFColor.green, bg: CFColor.greenSoft)
                        StatusPill(text: "MCP \(doctor.mcpToolTotal)", fg: CFColor.blueInk, bg: CFColor.blueSoft)
                        StatusPill(text: "本地网关 \(doctor.localGateways)", fg: CFColor.ink2, bg: CFColor.well)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 10)
                    ForEach(doctor.plugins) { plugin in
                        RowDivider()
                        pluginRow(plugin)
                    }
                } else {
                    Text("正在读取插件体检…")
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 12)
                }
            }

            if let stats = model.auditStats {
                PreferenceGroupCard {
                    HStack(spacing: 10) {
                        metric("总数", "\(stats.total)")
                        metric("错误", "\(stats.errors)")
                        metric("缓存命中", "\(stats.cacheHits)")
                        metric("P50", "\(stats.p50Ms)ms")
                        metric("P95", "\(stats.p95Ms)ms")
                    }
                    .padding(.vertical, 10)
                    if !recentEntries.isEmpty {
                        RowDivider()
                        ForEach(Array(recentEntries.enumerated()), id: \.offset) { index, entry in
                            if index > 0 { RowDivider() }
                            auditRow(entry, index: index)
                        }
                    }
                }
            }
        }
        .onAppear { model.refreshSystemStatus() }
    }

    // MARK: - 插件行（右侧 › 跳转对应设置分区）

    private func pluginRow(_ plugin: PluginDoctorItemModel) -> some View {
        HStack(spacing: 8) {
            ChannelStatusMark(state: plugin.enabled ? .ready : .idle)
            Text(plugin.title)
                .font(.cfSans(12, .medium))
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
            Text(statusText(plugin))
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text("MCP \(plugin.mcpToolCount)")
                .font(.cfMono(9.5, .medium))
                .monospacedDigit()
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
            if let tab = destinationTab(for: plugin) {
                Button {
                    model.prefsTab = tab
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(CFColor.ink3)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NoChromeButtonStyle())
                .help("前往「\(tab.title)」")
            }
        }
        .padding(.vertical, 7)
        .help(plugin.permissionHint)
    }

    private func destinationTab(for plugin: PluginDoctorItemModel) -> PrefsTab? {
        switch plugin.kind.lowercased() {
        case "llm", "translate": return .gateway
        case "capture", "ocr", "clipboard": return .capture
        default: return nil
        }
    }

    // MARK: - 审计行（点击展开完整脱敏详情 + 复制）

    private func auditRow(_ entry: AuditEntryModel, index: Int) -> some View {
        let key = "\(index)-\(entry.tsMs)-\(entry.plugin)-\(entry.action)"
        let cancelled = isCancelled(entry)
        return DisclosureGroup(
            isExpanded: Binding(
                get: { expandedAudit.contains(key) },
                set: { open in
                    if open { expandedAudit.insert(key) } else { expandedAudit.remove(key) }
                }
            )
        ) {
            auditDetail(entry)
        } label: {
            HStack(spacing: 6) {
                ChannelStatusMark(state: markState(for: entry))
                Text("\(entry.plugin) · \(entry.action)")
                    .font(.cfMono(9.5, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                if cancelled {
                    Text("已取消")
                        .font(.cfMono(8.5, .medium))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(CFColor.well))
                }
                Text(entry.detail ?? entry.engine)
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(entry.durationMs)ms")
                    .font(.cfMono(9.5))
                    .monospacedDigit()
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
        }
        .tint(CFColor.ink3)
        .padding(.vertical, 5)
        .help("点击展开完整脱敏日志")
    }

    private func auditDetail(_ entry: AuditEntryModel) -> some View {
        let text = detailText(entry)
        return VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.cfMono(9.5))
                .foregroundStyle(CFColor.ink2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                CFButton("复制详情", height: 22) {
                    _ = model.copyToPasteboardMarked(text)
                    model.showToast("已复制脱敏日志详情")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well)
        }
        .padding(.top, 3)
    }

    private func detailText(_ entry: AuditEntryModel) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let time = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(entry.tsMs) / 1000))
        var lines = [
            "时间：\(time)",
            "插件：\(entry.plugin) · 动作：\(entry.action)",
            "引擎：\(entry.engine.isEmpty ? "—" : entry.engine)",
            "状态：\(entry.status)\(entry.cacheHit ? " · 缓存命中" : "")",
            "耗时：\(entry.durationMs)ms",
            "错误码：\(entry.errorCode ?? "—")"
        ]
        if let detail = entry.detail, !detail.isEmpty { lines.append("详情：\(detail)") }
        return lines.joined(separator: "\n")
    }

    /// 状态灯映射：取消 / 跳过为灰态，错误为红 xmark，其余为绿点。
    private func markState(for entry: AuditEntryModel) -> ChannelMarkState {
        if isCancelled(entry) { return .idle }
        let status = entry.status.lowercased()
        if status == "error" || status == "failed" || !(entry.errorCode ?? "").isEmpty {
            return .failed
        }
        if status == "skipped" { return .idle }
        return .ready
    }

    private func isCancelled(_ entry: AuditEntryModel) -> Bool {
        let status = entry.status.lowercased()
        return status == "cancelled" || status == "canceled"
    }

    private func statusText(_ plugin: PluginDoctorItemModel) -> String {
        if !plugin.enabled { return "未启用" }
        return plugin.requiresPermission ? "需权限" : "就绪"
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.cfMono(11.5, .semibold))
                .monospacedDigit()
                .foregroundStyle(CFColor.ink)
                .lineLimit(1)
            Text(label)
                .font(.cfSans(9.5))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
