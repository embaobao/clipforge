import SwiftUI

/// MCP 配置复制目标（统一使用标准 `mcpServers` JSON 片段）。
private enum McpClientTarget: String, CaseIterable, Identifiable {
    case claude
    case omp
    case codex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .omp: return "omp"
        case .codex: return "Codex"
        }
    }
}

/// Onboard 统一配置卡片：默认通道 / 闭环策略、本地 Skills 初始化、标准 MCP 接入。
struct SettingsOnboardSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedSkillIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SettingsTitleBlock(
                    title: "Agent Onboard",
                    subtitle: "统一配置单源 `app-config.json`：设置页、派发条与 clipforge-mcp 实时同源，外部修改无需重启。"
                )
                Spacer(minLength: 0)
                if let revision = model.appConfig?.revision {
                    StatusPill(text: "rev \(revision)", fg: CFColor.ink2, bg: CFColor.well)
                }
            }

            PreferenceGroupCard {
                PreferenceRow(
                    title: "默认通道",
                    subtitle: "默认自动优先在线本机网关（Ollama / LM Studio / Magpie）→ 配置网关 → omp / pi。"
                ) {
                    channelMenu
                }
                RowDivider()
                PreferenceRow(title: "点模板即执行", subtitle: "点模板胶囊立刻带上剪贴板执行；按住 Shift 仅填入微调。") {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.oneClickTemplate ?? true },
                        set: { _ = model.patchAppConfig(["oneClickTemplate": $0]) }
                    ))
                }
                RowDivider()
                PreferenceRow(title: "校验通过自动复制", subtitle: "输出安全才写入剪贴板；告警 / 阻断 / 失败绝不覆盖。") {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.autoCopyResult ?? true },
                        set: { _ = model.patchAppConfig(["autoCopyResult": $0]) }
                    ))
                }
                RowDivider()
                PreferenceRow(title: "发送前自动脱敏", subtitle: "网关、本机 CLI 与外部会话共用同一开关。") {
                    TogglePill(isOn: Binding(
                        get: { model.appConfig?.redactBeforeSend ?? true },
                        set: { _ = model.patchAppConfig(["redactBeforeSend": $0]) }
                    ))
                }
            }

            LocalCapabilityStatusView()
                .padding(.horizontal, 2)

            skillsSection
            mcpSection
            SettingsSystemStatusCard()

            Text("配置文件：\(RustCoreClient.defaultAppConfigPath)")
                .font(.cfMono(9.5))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 2)
        }
        .onAppear {
            if model.appConfig == nil { model.refreshAppConfig() }
            model.refreshMcpTools()
        }
    }

    // MARK: - 默认通道

    private var channelMenu: some View {
        Menu {
            ForEach(model.availableChannels) { channel in
                Button { model.setDefaultChannel(channel) } label: {
                    Label(
                        model.channelDisplayName(channel),
                        systemImage: model.selectedChannel == channel
                            ? "checkmark"
                            : (model.isChannelAvailable(channel) ? "circle.fill" : "circle")
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(model.isChannelAvailable(model.selectedChannel) ? CFColor.green : CFColor.ink3)
                    .frame(width: 6, height: 6)
                Text(model.channelDisplayName(model.selectedChannel))
                    .font(.cfSans(11, .semibold))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(CFColor.ink3)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - 本地 Skills

    private var skillsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionLabel("本地 Skills 一键初始化")
                Spacer(minLength: 0)
                CFButton(model.isScanningSkills ? "扫描中…" : "扫描本机 Skills", height: 25) {
                    model.scanLocalSkills()
                }
                .disabled(model.isScanningSkills)
                CFButton("安装所选为模板", kind: .primary, height: 25) {
                    if model.installSelectedSkills(Array(selectedSkillIDs).sorted()) {
                        selectedSkillIDs.removeAll()
                    }
                }
                .disabled(selectedSkillIDs.isEmpty)
                .opacity(selectedSkillIDs.isEmpty ? 0.5 : 1)
            }
            .padding(.horizontal, 2)

            PreferenceGroupCard {
                if model.isScanningSkills && model.availableSkills.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).scaleEffect(0.76)
                        Text("正在扫描本机 Skills…").font(.cfSans(12)).foregroundStyle(CFColor.ink2)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 14)
                } else if model.availableSkills.isEmpty {
                    Text("点击「扫描本机 Skills」发现 ~/.agents/skills、~/.claude/skills 等目录下的 SKILL.md。")
                        .font(.cfSans(11.5))
                        .foregroundStyle(CFColor.ink3)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(model.availableSkills.enumerated()), id: \.element.id) { index, skill in
                        if index > 0 { RowDivider() }
                        skillRow(skill)
                    }
                }
            }

            if let plugins = model.appConfig?.plugins, !plugins.isEmpty {
                SectionLabel("已安装 Skill 插件")
                    .padding(.horizontal, 2)
                    .padding(.top, 2)
                PreferenceGroupCard {
                    ForEach(Array(plugins.enumerated()), id: \.element.id) { index, plugin in
                        if index > 0 { RowDivider() }
                        PreferenceRow(
                            title: plugin.name.isEmpty ? plugin.id : plugin.name,
                            subtitle: plugin.description.isEmpty ? plugin.sourcePath : plugin.description,
                            showsDot: true,
                            dotOk: plugin.enabled,
                            subtitleTruncates: true
                        ) {
                            TogglePill(isOn: Binding(
                                get: { plugin.enabled },
                                set: { model.toggleSkillPlugin(id: plugin.id, enabled: $0) }
                            ))
                        }
                    }
                }
            }
        }
    }

    private func skillRow(_ skill: SkillInfoModel) -> some View {
        let selected = selectedSkillIDs.contains(skill.id)
        return Button {
            if selected {
                selectedSkillIDs.remove(skill.id)
            } else {
                selectedSkillIDs.insert(skill.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? CFColor.blue : CFColor.ink3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(skill.name)
                        .font(.cfSans(12.5, .medium))
                        .foregroundStyle(CFColor.ink)
                        .lineLimit(1)
                    if !skill.description.isEmpty {
                        Text(skill.description)
                            .font(.cfSans(11, .regular))
                            .foregroundStyle(CFColor.ink2)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Text(skill.id)
                    .font(.cfMono(9.5, .medium))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoChromeButtonStyle())
    }

    // MARK: - 标准 MCP 接入

    private var mcpSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("标准 MCP 接入")
                .padding(.horizontal, 2)
            PreferenceGroupCard {
                PreferenceRow(
                    title: "clipforge-mcp",
                    subtitle: mcpCommandPath,
                    showsDot: model.mcpToolCount > 0,
                    dotOk: model.mcpToolCount > 0,
                    subtitleTruncates: true
                ) {
                    HStack(spacing: 6) {
                        StatusPill(
                            text: "\(model.mcpToolCount) 个工具",
                            fg: CFColor.blueInk,
                            bg: CFColor.blueSoft
                        )
                        mcpConfigMenu
                    }
                }
            }
        }
    }

    private var mcpConfigMenu: some View {
        Menu {
            ForEach(McpClientTarget.allCases) { target in
                Button("复制给 \(target.title)") { copyMCPConfig(for: target) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.on.doc").font(.system(size: 9.5, weight: .semibold))
                Text("复制 MCP 配置").font(.cfSans(10.5, .semibold))
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(CFColor.ink)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("复制标准 mcpServers JSON，粘贴到 Claude / omp / Codex 配置即可挂载")
    }

    private var mcpCommandPath: String {
        let fm = FileManager.default
        let cwd = fm.currentDirectoryPath
        let home = fm.homeDirectoryForCurrentUser.path
        let executableDir = Bundle.main.executableURL?.deletingLastPathComponent().path ?? ""
        let candidates = [
            "\(cwd)/../../crates/clipforge-core/target/release/clipforge-mcp",
            "\(cwd)/crates/clipforge-core/target/release/clipforge-mcp",
            "\(executableDir)/clipforge-mcp",
            "\(home)/.local/bin/clipforge-mcp",
            "/usr/local/bin/clipforge-mcp",
            "/opt/homebrew/bin/clipforge-mcp"
        ]
        for path in candidates where !path.isEmpty && fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in envPath.split(separator: ":") {
            let path = "\(dir)/clipforge-mcp"
            if fm.isExecutableFile(atPath: path) { return path }
        }
        return "clipforge-mcp"
    }

    private func copyMCPConfig(for target: McpClientTarget) {
        let server: [String: Any] = [
            "command": mcpCommandPath,
            "args": ["--config", RustCoreClient.defaultAppConfigPath]
        ]
        let root: [String: Any] = ["mcpServers": ["clipforge": server]]
        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            model.showToast("生成 MCP 配置失败")
            return
        }
        _ = model.copyToPasteboardMarked(text)
        model.showToast("已复制 \(target.title) MCP 配置 · 粘贴到 mcpServers 即可")
    }
}
