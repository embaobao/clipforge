import SwiftUI

/// 「AI 助手与模板」设置页：常用模板、自动衔接开关、本机助手人话状态；
/// 开发者高级选项（MCP / Skills / 运行日志）默认折叠，不打扰普通用户。
struct SettingsAgentsSection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void
    @State private var advancedExpanded = false

    private let assistantOrder = ["claude", "codex", "omp", "pi"]

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "AI 助手与模板",
                subtitle: "开箱即用的常用模板、自动衔接开关和本机已装助手；不懂脚本也能直接用。"
            )
            SettingsOnboardSection(onPresent: onPresent)
            assistantsSection
            advancedSection
        }
        .onAppear {
            if model.detectedAgents.isEmpty { model.refreshDetectedAgents() }
        }
    }

    // MARK: - 已检测到的本机助手

    private var sortedAgents: [DetectedAgentInfo] {
        model.detectedAgents.sorted { lhs, rhs in
            let l = assistantOrder.firstIndex(of: lhs.id) ?? assistantOrder.count
            let r = assistantOrder.firstIndex(of: rhs.id) ?? assistantOrder.count
            return l < r
        }
    }

    private var assistantsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("已检测到的本机助手")
                Spacer(minLength: 0)
                CFButton("重新探测", height: 24) {
                    model.refreshDetectedAgents()
                }
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                if sortedAgents.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).scaleEffect(0.76)
                        Text("正在探测本机助手…")
                            .font(.cfSans(12))
                            .foregroundStyle(CFColor.ink2)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 14)
                } else {
                    ForEach(Array(sortedAgents.enumerated()), id: \.element.id) { index, info in
                        if index > 0 { RowDivider() }
                        assistantRow(info)
                    }
                }
            }
        }
    }

    private func assistantRow(_ info: DetectedAgentInfo) -> some View {
        let agent = externalAgent(for: info.id)
        let selected = agent.map { model.selectedChannel == .agent($0) } ?? false
        return HStack(spacing: 10) {
            ChannelStatusMark(state: info.available ? .ready : .idle)
            VStack(alignment: .leading, spacing: 2) {
                Text(friendlyName(info))
                    .font(.cfSans(12.5, .semibold))
                    .foregroundStyle(info.available ? CFColor.ink : CFColor.ink2)
                    .lineLimit(1)
                Text(info.available ? "已就绪 · 可一键打开" : "未安装")
                    .font(.cfSans(11))
                    .foregroundStyle(info.available ? CFColor.green : CFColor.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if selected {
                StatusPill(text: "当前默认", fg: CFColor.blueInk, bg: CFColor.blueSoft)
            }
            TogglePill(isOn: Binding(
                get: { selected },
                set: { on in
                    if on, let agent {
                        model.setDefaultChannel(.agent(agent))
                    } else if !on, selected {
                        model.setDispatchRouteMode(.auto)
                    }
                }
            ))
            .disabled(!info.available)
            .opacity(info.available ? 1 : 0.35)
            .help(info.available ? "设为默认助手（AI 网关不可用时自动使用）" : "未安装，无法启用")
        }
        .padding(.vertical, 9)
    }

    private func friendlyName(_ info: DetectedAgentInfo) -> String {
        switch info.id {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        default: return info.label
        }
    }

    private func externalAgent(for id: String) -> ExternalAgent? {
        switch id {
        case "claude": return .claudeCode
        case "codex": return .codexCLI
        case "omp": return .ompACP
        case "pi": return .piCLI
        default: return nil
        }
    }

    // MARK: - 开发者高级选项（默认折叠）

    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $advancedExpanded) {
            SettingsDeveloperAdvancedView()
                .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Text("开发者高级选项（MCP 服务 · Skills 导入 · 运行日志）")
                    .font(.cfSans(11.5, .medium))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("默认收起")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
    }
}
