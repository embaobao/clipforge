import SwiftUI

/// 「外部 Agent」设置页：真实探测本机 CLI 状态 + 独立目录提示词模板管理。
struct SettingsAgentsSection: View {
    @EnvironmentObject private var model: AppModel
    let onPresent: (SettingsModal) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsOnboardSection()
            HStack(alignment: .top, spacing: 12) {
                SettingsTitleBlock(
                    title: "外部 Agent 直连",
                    subtitle: "实时探测本机 omp / pi / Claude Code / Codex CLI；模板与策略统一由 app-config.json 单源托管，与 MCP 同源。"
                )
                Spacer(minLength: 0)
                CFButton("重新探测", height: 25) {
                    model.refreshDetectedAgents()
                }
            }

            PreferenceGroupCard {
                if model.detectedAgents.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.76)
                        Text("正在探测本机 Agent…")
                            .font(.cfSans(12))
                            .foregroundStyle(CFColor.ink2)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 14)
                } else {
                    ForEach(Array(model.detectedAgents.enumerated()), id: \.element.id) { index, agent in
                        if index > 0 { RowDivider() }
                        PreferenceRow(
                            title: agent.label,
                            subtitle: agent.binaryPath ?? "未在 PATH 中找到可执行文件",
                            showsDot: true,
                            dotOk: agent.available,
                            subtitleTruncates: true
                        ) {
                            HStack(spacing: 5) {
                                StatusPill(
                                    text: agent.protocolBadge,
                                    fg: CFColor.blueInk,
                                    bg: CFColor.blueSoft
                                )
                                StatusPill(
                                    text: agent.available ? "已就绪" : "未安装",
                                    fg: agent.available ? CFColor.green : CFColor.ink2,
                                    bg: agent.available ? CFColor.greenSoft : CFColor.well
                                )
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                SectionLabel("提示词模板")
                Spacer(minLength: 0)
                if let warning = model.promptConfigWarning {
                    Text(warning)
                        .font(.cfSans(10.5))
                        .foregroundStyle(CFColor.amber)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                CFButton("+ 新建模板", height: 25) {
                    onPresent(.addPreset)
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 2)

            PreferenceGroupCard {
                if model.promptPresets.isEmpty {
                    Text("暂无提示词模板")
                        .font(.cfSans(12))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 14)
                } else {
                    ForEach(Array(model.promptPresets.enumerated()), id: \.element.id) { index, preset in
                        if index > 0 { RowDivider() }
                        let isCustom = model.customPresetIDs.contains(preset.id)
                        PreferenceRow(
                            title: preset.label,
                            subtitle: "\(preset.description) · \(preset.kind.title)",
                            showsDot: false
                        ) {
                            HStack(spacing: 4) {
                                if isCustom {
                                    StatusPill(
                                        text: "自定义",
                                        fg: CFColor.blueInk,
                                        bg: CFColor.blueSoft
                                    )
                                }
                                CFButton("编辑", height: 25) {
                                    onPresent(.editPreset(preset))
                                }
                                if isCustom {
                                    CFButton("删除", kind: .ghost, height: 25) {
                                        model.deletePromptPreset(id: preset.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Text("配置文件：\(RustCoreClient.defaultAppConfigPath)")
                .font(.cfMono(9.5))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 2)
        }
        .onAppear {
            if model.detectedAgents.isEmpty {
                model.refreshDetectedAgents()
            }
        }
    }
}
