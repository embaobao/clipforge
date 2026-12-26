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

/// 一次 AI 生成草稿版本：记录模板、脱敏提示词、输入预览、输出与校验结果，供撤回重来。
struct DispatchDraftVersion: Identifiable, Equatable, Sendable {
    /// 版本唯一标识。
    let id: UUID
    /// 使用的模板名称（如「润色改写」）。
    let templateLabel: String
    /// 本次发送的提示词（已脱敏）。
    let promptUsed: String
    /// 输入内容紧凑预览（敏感 Token 已前后脱敏）。
    let inputPreview: String
    /// 生成的完整输出。
    let output: String
    /// 结果卡状态标题。
    let head: String
    /// 创建时间。
    let createdAt: Date
    /// 本次输出校验结果。
    let validation: OutputValidationModel?

    init(
        id: UUID = UUID(),
        templateLabel: String,
        promptUsed: String,
        inputPreview: String,
        output: String,
        head: String,
        createdAt: Date = Date(),
        validation: OutputValidationModel? = nil
    ) {
        self.id = id
        self.templateLabel = templateLabel
        self.promptUsed = promptUsed
        self.inputPreview = inputPreview
        self.output = output
        self.head = head
        self.createdAt = createdAt
        self.validation = validation
    }
}

/// 「问 AI / 派发」面板的本地动作：通道选择、提示词组合、预设切换、流式启动与零延迟工具。
extension AppModel {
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
        if selectedChannel == .agent(.ompACP) {
            if dispatchRouteMode == .local, preferredLocalGateway() == nil {
                showToast("还没有可用的本地模型：请到设置 → 网关与模型 点「探测本地模型」")
                return
            }
            if dispatchRouteMode == .online, preferredOnlineGateway() == nil {
                showToast("还没有可用的在线网关：请到设置 → 网关与模型 添加网关并填入 API Key")
                return
            }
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

    /// 默认通道启动前的可用性检查：本地 / 在线路由缺网关时返回可操作的中文引导，可用时返回 nil。
    func dispatchReadinessError() -> String? {
        guard selectedChannel == .agent(.ompACP) else { return nil }
        if dispatchRouteMode == .local, preferredLocalGateway() == nil {
            return "还没有可用的本地模型：请到设置 → 网关与模型 点「探测本地模型」"
        }
        if dispatchRouteMode == .online, preferredOnlineGateway() == nil {
            return "还没有可用的在线网关：请到设置 → 网关与模型 添加网关并填入 API Key"
        }
        return nil
    }

    /// 统一派发入口：保存上下文与三段预览元数据，初始化状态并按通道分发到网关 / CLI / 直连；
    /// `userPrompt` 非空时直接作为用户消息（悬浮条 ⌥1 / ⌥2 自带拼装），否则按「指令 + 内容」组合。
    func startDispatch(
        clip: ClipItem,
        original: String,
        instruction: String,
        systemPrompt: String,
        templateLabel: String? = nil,
        userPrompt overridePrompt: String? = nil
    ) {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        let channel = effectiveDispatchChannel()
        let userPrompt = overridePrompt ?? composeDispatchUserPrompt(clip: clip, instruction: instruction)
        let presetLabel = promptPresets.first(where: { $0.id == selectedPresetID })?.label ?? ""
        let explicitLabel = templateLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lastTemplateLabel = explicitLabel.isEmpty ? (presetLabel.isEmpty ? "AI 生成" : presetLabel) : explicitLabel
        let kind = SmartActions.detectKind(
            original, kind: clip.kind, url: clip.url, hasImage: clip.imageFile != nil
        )
        lastInputPreview = SmartActions.inputPreview(
            for: original, isSensitive: clip.isSensitive || kind == .secretToken
        )
        lastPromptPreview = SmartActions.promptPreview(userPrompt)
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
            // 空模型 / 占位模型先尝试用已拉取缓存兜底，仍无可用模型则拦截，绝不发出必然 HTTP 400 的请求。
            let cached = availableModelsByGateway[gateway.id] ?? []
            guard let resolved = GatewayModelResolver.resolve(configured: gateway.model, cached: cached) else {
                interceptMissingModel()
                return
            }
            var resolvedGateway = gateway
            resolvedGateway.model = resolved
            if resolved != gateway.model { _ = updateGatewayModel(id: gateway.id, model: resolved) }
            gatewayStreamTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.runGatewayStream(
                    runId: runID, gateway: resolvedGateway, clip: clip,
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

    /// 未选模型拦截：停止计时、不发起网络请求，并给出可点击路径的中文引导。
    private func interceptMissingModel() {
        stopDispatchTimer()
        activeRunID = nil
        runningAgent = nil
        dispatchPhaseText = nil
        outputValidation = nil
        autoCopyStatus = "请先选择模型后再试"
        dispatchResult = DispatchResult(head: "还没选模型", body: GatewayModelResolver.missingModelGuidance)
        bump()
        showToast("还没选模型，请先选择模型")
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
        lastTemplateLabel = tool.title
        lastInputPreview = SmartActions.inputPreview(for: clip.content, isSensitive: clip.isSensitive)
        lastPromptPreview = "本地零延迟工具 · \(tool.title)"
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

    // MARK: - 生成版本栈 / 撤回重来

    /// 压入一条生成版本并定位到最新；供统一收尾与测试模拟生成使用。
    func pushDispatchVersion(output: String, head: String, validation: OutputValidationModel? = nil) {
        let clip = displayedCompanionClip ?? currentClip
        let fallbackInput = clip.map {
            SmartActions.inputPreview(for: $0.content, isSensitive: $0.isSensitive)
        } ?? ""
        let version = DispatchDraftVersion(
            templateLabel: lastTemplateLabel.isEmpty ? "AI 生成" : lastTemplateLabel,
            promptUsed: lastPromptPreview,
            inputPreview: lastInputPreview.isEmpty ? fallbackInput : lastInputPreview,
            output: output,
            head: head,
            validation: validation
        )
        dispatchHistory.append(version)
        dispatchHistoryIndex = dispatchHistory.count - 1
    }

    /// 是否能退回上一版。
    var canGoPreviousDraft: Bool { dispatchHistoryIndex > 0 }

    /// 是否能前进到下一版。
    var canGoNextDraft: Bool {
        dispatchHistoryIndex >= 0 && dispatchHistoryIndex + 1 < dispatchHistory.count
    }

    /// 一键退回上一个好版本，绝不丢失已生成草稿。
    func previousDraft() {
        guard !isDispatchRunning else {
            showToast("正在生成中，可先停止或等待完成")
            return
        }
        guard canGoPreviousDraft else { return }
        applyDispatchVersion(dispatchHistoryIndex - 1)
    }

    /// 前进到下一版（撤回后重做）。
    func nextDraft() {
        guard !isDispatchRunning else {
            showToast("正在生成中，可先停止或等待完成")
            return
        }
        guard canGoNextDraft else { return }
        applyDispatchVersion(dispatchHistoryIndex + 1)
    }

    /// ⌘R：保留当前草稿并重新生成一版，完成后自动压入版本栈。
    func regenerateDispatch() {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        ensureCurrentDraftRecorded()
        let original = lastExecutedOriginal.isEmpty
            ? (displayedCompanionClip ?? currentClip)?.content ?? ""
            : lastExecutedOriginal
        guard !original.isEmpty else {
            showToast("没有可重来的内容")
            return
        }
        let instruction = lastExecutedInstruction
        let systemPrompt = lastExecutedSystemPrompt ?? resolvedDispatchSystemPrompt()
        dispatchPrompt = instruction
        var clip = displayedCompanionClip ?? currentClip ?? makeClip(original, title: "重来内容")
        clip.content = original
        startDispatch(
            clip: clip, original: original, instruction: instruction,
            systemPrompt: systemPrompt, templateLabel: lastTemplateLabel
        )
    }

    /// 把上次补充指令填回输入框并聚焦，供用户微调提示词后再次生成。
    func tuneLastDispatchPrompt() {
        companionOpen = true
        companionMode = .dispatch
        dispatchPrompt = lastExecutedInstruction
        dispatchInputFocused = true
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .cfFocusDispatchInput, object: nil)
        }
    }

    /// 切换到指定版本并恢复结果、校验与三段元数据。
    private func applyDispatchVersion(_ index: Int) {
        guard dispatchHistory.indices.contains(index) else { return }
        dispatchHistoryIndex = index
        let version = dispatchHistory[index]
        dispatchResult = DispatchResult(head: version.head, body: version.output)
        dispatchStreamingText = version.output
        editingResult = false
        editingResultDraft = version.output
        outputValidation = version.validation
        autoCopyStatus = nil
        lastTemplateLabel = version.templateLabel
        lastPromptPreview = version.promptUsed
        lastInputPreview = version.inputPreview
        bump()
        showToast("已切换到版本 \(index + 1)/\(dispatchHistory.count)")
    }

    /// 重来前确保当前结果已记录，避免切换或重来时丢失草稿。
    private func ensureCurrentDraftRecorded() {
        guard let result = dispatchResult else { return }
        if dispatchHistory.indices.contains(dispatchHistoryIndex) {
            let current = dispatchHistory[dispatchHistoryIndex]
            if current.output == result.body && current.head == result.head { return }
        }
        if dispatchHistory.contains(where: { $0.output == result.body && $0.head == result.head }) { return }
        pushDispatchVersion(output: result.body, head: result.head, validation: outputValidation)
    }
}
