import Foundation

/// 本地零延迟工具：不消耗 Token，直接对当前剪贴板文本做确定性变换。
enum LocalDispatchTool: String, CaseIterable, Identifiable, Sendable {
    case compact
    case redact
    case todo
    case preserve

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return "压缩单行"
        case .redact: return "脱敏"
        case .todo: return "提炼 TODO"
        case .preserve: return "保留变量"
        }
    }
}

/// 「问 AI / 派发」面板的本地动作：通道选择、提示词组合、预设切换、流式启动与零延迟工具。
extension AppModel {
    // MARK: - 通道

    /// 当前可用网关列表：`app-config.json` 为优先来源，并兼容既有核心网关。
    var availableGateways: [GatewayConfigModel] {
        var list = (appConfig?.gateways ?? []).filter { GatewayPreferences.isEnabled("cfg:\($0.id)") }
        for item in gateways where !list.contains(where: { $0.id == item.id }) {
            guard GatewayPreferences.isEnabled("cfg:\(item.id)") else { continue }
            list.append(GatewayConfigModel(
                id: item.id, name: item.name, model: item.model, url: item.url,
                isDefault: item.isDefault, requiresKey: item.requiresKey
            ))
        }
        // 本机探测在线的 Ollama / LM Studio / Magpie 作为免 Key 网关并入可选列表。
        for local in localGatewayStatuses where local.online {
            guard GatewayPreferences.isEnabled("local:\(local.id)") else { continue }
            if !list.contains(where: { $0.id == local.id || $0.url == local.baseURL }) {
                list.append(GatewayConfigModel(
                    id: local.id, name: local.label,
                    model: local.model.isEmpty ? "local-model" : local.model,
                    url: local.baseURL, isDefault: false, requiresKey: false
                ))
            }
        }
        return list
    }

    /// 默认通道可选列表：网关列表在前，随后是外部 Agent（omp / pi / ...）。
    var availableChannels: [DispatchChannel] {
        var list: [DispatchChannel] = []
        list += availableGateways.map { .gateway(id: $0.id) }
        list += ExternalAgent.allCases.map { .agent($0) }
        return list
    }

    /// 通道展示名称（网关取配置名，Agent 取显示名）。
    func channelDisplayName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? id
        case .agent(let agent):
            return agent.displayName
        }
    }

    /// 通道短名（用于状态文案）。
    func shortDispatchChannelName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? "内置网关"
        case .agent(let agent):
            return shortDispatchAgentName(agent)
        }
    }

    /// 面向「优化」面板的友好通道名：不暴露 ACP / MCP / Onboard 等术语。
    func friendlyChannelName(_ channel: DispatchChannel) -> String {
        switch channel {
        case .gateway(let id):
            return availableGateways.first(where: { $0.id == id })?.name ?? "内置模型"
        case .agent(let agent):
            switch agent {
            case .ompACP: return "本机 omp"
            case .piCLI: return "本机 pi"
            case .claudeCode: return "Claude Code"
            case .cursor: return "Cursor"
            case .codexCLI: return "Codex CLI"
            case .appleNotes: return "Apple 备忘录"
            }
        }
    }

    /// 通道当前是否可用：网关看 Keychain，本机 Agent 看真实探测结果。
    func isChannelAvailable(_ channel: DispatchChannel) -> Bool {
        switch channel {
        case .gateway(let id):
            guard let gateway = availableGateways.first(where: { $0.id == id }) else { return false }
            return !gateway.requiresKey || keychainHasKey(id)
        case .agent(let agent):
            return isAgentAvailable(agent)
        }
    }

    /// 默认派发优先级：首个在线本机小模型网关（Ollama / LM Studio / Magpie）→
    /// 用户配置的默认兼容网关 → omp / pi；用户显式选择的其他通道始终优先。
    func effectiveDispatchChannel() -> DispatchChannel {
        if selectedChannel != .agent(.ompACP) {
            return selectedChannel
        }
        if let local = localGatewayStatuses.first(where: {
            $0.online && GatewayPreferences.isEnabled(GatewayPreferences.localRowID($0.id))
        }),
           let gateway = availableGateways.first(where: { $0.id == local.id || $0.url == local.baseURL }) {
            return .gateway(id: gateway.id)
        }
        if let fallback = availableGateways.first(where: { $0.isDefault }),
           isChannelAvailable(.gateway(id: fallback.id)) {
            return .gateway(id: fallback.id)
        }
        if isAgentAvailable(.ompACP) { return .agent(.ompACP) }
        if isAgentAvailable(.piCLI) { return .agent(.piCLI) }
        return selectedChannel
    }

    /// 行内切换本次派发通道（不强制改写默认配置，保持外部配置同步可控）。
    func selectChannel(_ channel: DispatchChannel) {
        selectedChannel = channel
        if let agent = channel.agent { selectedDispatchAgent = agent }
    }

    /// 设置页切换默认通道并写入 `app-config.json`。
    func setDefaultChannel(_ channel: DispatchChannel) {
        selectedChannel = channel
        if let agent = channel.agent { selectedDispatchAgent = agent }
        if patchAppConfig(["defaultChannel": channel.rawValue]) {
            showToast("默认通道：\(channelDisplayName(channel))")
        }
    }

    /// 行内「脱敏」胶囊：直接写回配置单源。
    func toggleRedactBeforeSend() {
        _ = patchAppConfig(["redactBeforeSend": !dispatchRedactEnabled])
    }

    /// 行内「自动复制」胶囊：直接写回配置单源。
    func toggleAutoCopyResult() {
        _ = patchAppConfig(["autoCopyResult": !(appConfig?.autoCopyResult ?? true)])
    }

    // MARK: - 提示词组合

    /// 把用户输入指令（为空时回退预设说明 / 默认指令）与当前剪贴板正文结构化拼接。
    func composeDispatchUserPrompt(clip: ClipItem, instruction: String) -> String {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetDescription = promptPresets.first(where: { $0.id == selectedPresetID })?
            .description.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let intent: String
        if !trimmed.isEmpty {
            intent = trimmed
        } else if !presetDescription.isEmpty {
            intent = presetDescription
        } else {
            intent = "请优化并给出简洁可用结果"
        }
        return "指令：\(intent)\n\n内容：\n\(clip.content)"
    }

    /// 取当前预设的 systemPrompt；为空时使用克制高效的默认系统提示词。
    func resolvedDispatchSystemPrompt() -> String {
        let presetPrompt = promptPresets.first(where: { $0.id == selectedPresetID })?
            .systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return presetPrompt.isEmpty
            ? "直接给出可用结果，不要寒暄，保留原文中的 {{变量}} 占位符。"
            : presetPrompt
    }

    /// 用于状态文案的短 Agent 名称（`omp` / `pi` / 其余显示名）。
    func shortDispatchAgentName(_ agent: ExternalAgent) -> String {
        switch agent {
        case .ompACP: return "omp"
        case .piCLI: return "pi"
        default: return agent.displayName
        }
    }

    // MARK: - 预设与 Agent 选择

    /// 选中预设：当输入框为空或仍是上一个预设说明时，填入当前预设的简洁提示。
    func selectPreset(_ preset: PromptPresetModel) {
        let previous = promptPresets.first(where: { $0.id == selectedPresetID })?.description ?? ""
        let current = dispatchPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedPresetID = preset.id
        if current.isEmpty || current == previous.trimmingCharacters(in: .whitespacesAndNewlines) {
            dispatchPrompt = preset.description
        }
    }

    /// 点模板胶囊：默认直接执行模板 + 当前剪贴板；按住 Shift 或关闭一键开关时仅填入输入框。
    func handlePresetClick(_ preset: PromptPresetModel, shiftHeld: Bool) {
        selectPreset(preset)
        let oneClick = appConfig?.oneClickTemplate ?? true
        if !shiftHeld && oneClick {
            submitDispatchPrompt()
        } else {
            dispatchInputFocused = true
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .cfFocusDispatchInput, object: nil)
            }
        }
    }

    /// 映射到本机探测结果的 Agent 信息（仅本机 CLI）。
    func detectedAgent(for agent: ExternalAgent) -> DetectedAgentInfo? {
        let id: String
        switch agent {
        case .ompACP: id = "omp"
        case .piCLI: id = "pi"
        case .claudeCode: id = "claude"
        case .codexCLI: id = "codex"
        default: return nil
        }
        return detectedAgents.first(where: { $0.id == id })
    }

    /// 行内配置条的绿点状态：本机 CLI 看真实探测，桌面 / 备忘录目标视为可用。
    func isAgentAvailable(_ agent: ExternalAgent) -> Bool {
        if agent == .appleNotes || agent == .cursor { return true }
        return detectedAgent(for: agent)?.available ?? false
    }

    // MARK: - 提交 / 定时器

    /// 提交「问 AI / 派发」：按当前通道进入网关 SSE / 本机 CLI 流式 / 快速直连。
    func submitDispatchPrompt() {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        guard let clip = displayedCompanionClip ?? currentClip else {
            showToast("没有可派发的剪贴板内容")
            return
        }
        startDispatch(
            clip: clip,
            original: clip.content,
            instruction: dispatchPrompt,
            systemPrompt: resolvedDispatchSystemPrompt()
        )
    }

    /// 统一派发入口：保存上下文、初始化状态并按通道分发到网关 / CLI / 直连。
    func startDispatch(clip: ClipItem, original: String, instruction: String, systemPrompt: String) {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        let channel = effectiveDispatchChannel()
        let userPrompt = composeDispatchUserPrompt(clip: clip, instruction: instruction)
        let redact = dispatchRedactEnabled
        let runID = UUID().uuidString
        lastExecutedInstruction = instruction
        lastExecutedOriginal = original
        lastExecutedSystemPrompt = systemPrompt
        dispatchResult = nil
        outputValidation = nil
        autoCopyStatus = nil
        editingResult = false
        dispatchStreamingText = ""
        dispatchTTFTMs = nil
        dispatchElapsedMs = 0
        dispatchPhaseText = "正在启动 \(shortDispatchChannelName(channel))…"
        runningAgent = channel.agent
        activeRunID = runID
        activeKey = "channel-\(channel.rawValue)"
        startDispatchTimer()
        bump()

        switch channel {
        case .gateway(let gatewayID):
            guard let gateway = availableGateways.first(where: { $0.id == gatewayID }) else {
                stopDispatchTimer()
                activeRunID = nil
                runningAgent = nil
                dispatchPhaseText = nil
                showToast("未找到网关「\(gatewayID)」，请检查配置后重试")
                bump()
                return
            }
            gatewayStreamTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runGatewayStream(
                    runId: runID, gateway: gateway, clip: clip,
                    userPrompt: userPrompt, systemPrompt: systemPrompt,
                    original: original, redactBeforeSend: redact,
                    proxyURL: self.appConfig?.proxyUrl
                )
            }
        case .agent(let agent):
            if agent.runsLiveCLI {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.runLiveAgentStream(
                        agent: agent, runId: runID, clip: clip,
                        userPrompt: userPrompt, systemPrompt: systemPrompt,
                        redactBeforeSend: redact
                    )
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.finishDirectDispatch(agent: agent, clip: clip, runId: runID)
                }
            }
        }
    }

    /// 非 CLI 目标快速直连：停止计时器并复用现有派发实现。
    private func finishDirectDispatch(agent: ExternalAgent, clip: ClipItem, runId: String) {
        guard activeRunID == runId else { return }
        dispatchElapsedMs = elapsedDispatchMs()
        stopDispatchTimer()
        activeRunID = nil
        runningAgent = nil
        dispatchPhaseText = nil
        dispatch(to: agent, clip: clip)
    }

    /// 启动 100ms 计时刷新直到本次运行结束。
    func startDispatchTimer() {
        dispatchStartAt = Date()
        dispatchTimerTask?.cancel()
        dispatchTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, self.activeRunID != nil else { return }
                self.dispatchElapsedMs = self.elapsedDispatchMs()
            }
        }
    }

    /// 停止计时器并清空起点。
    func stopDispatchTimer() {
        dispatchTimerTask?.cancel()
        dispatchTimerTask = nil
        dispatchStartAt = nil
    }

    /// 当前运行已耗时（毫秒）。
    func elapsedDispatchMs() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince(dispatchStartAt ?? Date())) * 1000)
    }

    /// 毫秒格式化为 `420ms` / `1.2s`。
    func formattedDispatchDuration(_ ms: UInt64) -> String {
        if ms < 1000 { return "\(ms)ms" }
        return String(format: "%.1fs", Double(ms) / 1000.0)
    }

    // MARK: - 本地零延迟工具条

    /// 本地工具条 4 颗胶囊：不消耗 Token，直接对当前展示内容做确定性变换。
    func runLocalDispatchTool(_ tool: LocalDispatchTool, clip overrideClip: ClipItem? = nil) {
        guard let clip = overrideClip ?? displayedCompanionClip ?? currentClip else { return }
        let result: DispatchResult
        switch tool {
        case .compact:
            result = DispatchResult(head: "压缩单行 · 本地零延迟", body: core.compactSingleLine(clip.content))
        case .redact:
            result = DispatchResult(head: "脱敏结果 · 本地零延迟", body: core.redactSecrets(clip.content))
        case .todo:
            let source = clip.diffAfter.isEmpty ? clip.content : clip.diffAfter
            let todos = core.extractTodos(from: source)
            let body = todos.isEmpty ? "未识别到明确待办项。" : todos.map { "- [ ] \($0)" }.joined(separator: "\n")
            result = DispatchResult(head: "提炼 TODO · 本地零延迟", body: body)
        case .preserve:
            result = DispatchResult(head: "保留变量 · 本地零延迟", body: preservedVariablesBody(for: clip.content))
        }
        outputValidation = nil
        autoCopyStatus = nil
        editingResult = false
        dispatchResult = result
        activeKey = "local-\(tool.rawValue)"
        bump()
        showToast("\(tool.title) · 已完成")
    }

    /// 提取 `{{变量}}` 与 `$ENV_NAME` 占位符并给出保留提示。
    private func preservedVariablesBody(for content: String) -> String {
        let pattern = #"\{\{[^{}]+\}\}|\$[A-Z_][A-Z0-9_]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return content }
        let ns = content as NSString
        let matches = regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        let variables = Array(Set(matches.map { ns.substring(with: $0.range) })).sorted()
        guard !variables.isEmpty else { return "未检测到 {{变量}} 或 $ENV 占位符。\n\n\(content)" }
        return "已保留占位符：\(variables.joined(separator: "、"))\n\n\(content)"
    }

    // MARK: - 外部派发（由 AppModel 主文件迁入，保持单文件 ≤500 行）

    /// 派发到指定外部 Agent：本机 CLI 走真实流式进程，Apple 备忘录走 NotesSync，其余走安全载荷。
    func dispatch(to agent: ExternalAgent, clip overrideClip: ClipItem? = nil) {
        guard let clip = overrideClip ?? currentClip else { return }
        if agent.runsLiveCLI {
            runLiveAgent(agent, clip: clip)
            return
        }
        if agent == .appleNotes {
            let archived = NotesSync.archiveNote(for: clip)
            activeKey = "ext-\(agent.rawValue)"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                let outcome = self.notesSync.sync(note: archived)
                DispatchQueue.main.async {
                    switch outcome {
                    case .success:
                        self.applyDispatchResult(
                            DispatchResult(
                                head: "已派发 → Apple 备忘录",
                                body: "已传递 \(clip.content.count) 字符上下文（HTML 安全转义 · 幂等归档至「ClipForge」文件夹）。"
                            ),
                            agent: agent,
                            toast: "已连接并派发至 Apple 备忘录"
                        )
                    case .failure(let error):
                        _ = self.copyToPasteboardMarked(clip.content)
                        self.applyDispatchResult(
                            DispatchResult(
                                head: "已派发 → Apple 备忘录",
                                body: "归档失败：\(error.localizedDescription)。已改为剪贴板安全载荷（\(clip.content.count) 字符）。"
                            ),
                            agent: agent,
                            toast: "备忘录写入失败，已改为剪贴板载荷"
                        )
                    }
                }
            }
            return
        }
        let outcome = dispatcher.dispatch(clip, to: agent)
        clipboardWatcher?.markSelfWrite()
        applyDispatchResult(DispatchResult(head: outcome.head, body: outcome.body), agent: agent, toast: outcome.toast)
    }

    func applyDispatchResult(_ result: DispatchResult, agent: ExternalAgent, toast message: String) {
        outputValidation = nil; autoCopyStatus = nil; editingResult = false
        dispatchResult = result
        activeKey = "ext-\(agent.rawValue)"
        bump()
        showToast(message)
    }

    /// 复制当前优化结果并提示；写回剪贴板时跳过自身重复采集。
    func pasteDispatchResult() {
        guard let result = dispatchResult else { return }
        _ = copyToPasteboardMarked(result.body)
        showToast("已复制结果 · 可在原处粘贴")
    }

    /// 把当前优化结果存入随记并收藏对应条目。
    func saveDispatchResultAsNote() {
        guard let clip = displayedCompanionClip ?? currentClip, let result = dispatchResult else { return }
        _ = core.addNote(title: "\(clip.app) · \(result.head)", body: result.body, category: .prompt)
        setClipFavorite(clipID: clip.id, favorite: true)
        syncPinnedSnapshotIfNeeded(clipID: clip.id, favorite: true)
        bump()
        showToast("已存入随记并收藏")
    }
}
