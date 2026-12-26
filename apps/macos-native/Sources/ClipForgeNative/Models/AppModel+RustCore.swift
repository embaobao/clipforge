import Foundation

/// 真实 Rust Core 能力接入：本机 Agent 探测、独立提示词配置持久化、ACP / pi 真实派发。
extension AppModel {
    // MARK: - 提示词配置

    /// 兼容入口：统一配置单源已迁移到 `app-config.json`，直接刷新 Onboard 配置。
    func refreshPromptConfig() {
        refreshAppConfig()
    }

    /// 新增或覆盖自定义预设并写回 `app-config.json`（与 MCP 同源）。
    @discardableResult
    func savePromptPreset(_ preset: PromptPresetModel) -> Bool {
        guard let current = currentAppConfig() else { return false }
        var custom = current.customPresets
        if let index = custom.firstIndex(where: { $0.id == preset.id }) {
            custom[index] = preset
        } else {
            custom.append(preset)
        }
        let disabled = current.disabledPresetIds.filter { $0 != preset.id }
        guard let encoded = jsonObject(custom) else {
            showToast("保存模板失败：模板编码错误")
            return false
        }
        let ok = patchAppConfig(["customPresets": encoded, "disabledPresetIds": disabled])
        if ok { showToast("已保存模板「\(preset.label)」") }
        return ok
    }

    /// 删除自定义预设（若覆盖了内置预设则恢复内置版本）。
    @discardableResult
    func deletePromptPreset(id: String) -> Bool {
        guard let current = currentAppConfig() else { return false }
        let label = promptPresets.first(where: { $0.id == id })?.label ?? id
        var custom = current.customPresets
        let wasCustom = custom.contains { $0.id == id }
        custom.removeAll { $0.id == id }
        var disabled = current.disabledPresetIds
        if !wasCustom {
            let isBuiltIn = (try? RustCoreClient.shared.listPresets())?.contains(where: { $0.id == id }) ?? false
            guard isBuiltIn else {
                showToast("删除模板失败：未找到「\(label)」")
                return false
            }
            if !disabled.contains(id) { disabled.append(id) }
        }
        guard let encoded = jsonObject(custom) else {
            showToast("删除模板失败：模板编码错误")
            return false
        }
        let ok = patchAppConfig(["customPresets": encoded, "disabledPresetIds": disabled])
        if ok { showToast("已删除自定义模板「\(label)」") }
        return ok
    }

    /// 读取当前配置：优先使用内存单源快照，冷启动时回退核心读取。
    private func currentAppConfig() -> AppConfigModel? {
        if let appConfig { return appConfig }
        do {
            return try RustCoreClient.shared.loadAppConfig().config
        } catch {
            showToast("读取配置失败：\(coreMessage(error))")
            return nil
        }
    }

    // MARK: - 本机 Agent 探测

    /// 异步探测本机 omp / pi / claude / codex CLI，结果写入模型供设置页与派发降级使用。
    func refreshDetectedAgents() {
        Task { @MainActor [weak self] in
            let agents = await Task.detached(priority: .utility) {
                try? RustCoreClient.shared.detectAgents()
            }.value
            guard let self, let agents else { return }
            self.detectedAgents = agents
            self.reconcileDispatchAgentSelection(with: agents)
        }
    }

    /// 当前选中的本机 CLI 未安装时，自动切到已检测到的另一个可用 CLI（优先 pi）。
    private func reconcileDispatchAgentSelection(with agents: [DetectedAgentInfo]) {
        guard let current = selectedChannel.agent, current.runsLiveCLI else { return }
        let currentID = current == .ompACP ? "omp" : "pi"
        let installed = agents.first(where: { $0.id == currentID })?.available ?? false
        guard !installed else { return }
        if current != .piCLI, agents.contains(where: { $0.id == "pi" && $0.available }) {
            selectedChannel = .agent(.piCLI)
            selectedDispatchAgent = .piCLI
        } else if current == .piCLI, agents.contains(where: { $0.id == "omp" && $0.available }) {
            selectedChannel = .agent(.ompACP)
            selectedDispatchAgent = .ompACP
        }
    }

    // MARK: - 真实 ACP / pi 派发

    /// 在后台真实调用 `omp acp` 或 `pi -p`，运行中展示轻柔状态且不锁死面板；
    /// 通过 token 忽略切条 / 重跑后的过期回调。
    func runLiveAgent(_ agent: ExternalAgent, clip: ClipItem) {
        let token = UUID()
        agentRunToken = token
        lastExecutedInstruction = ""
        lastExecutedOriginal = clip.content
        lastExecutedSystemPrompt = nil
        runningAgent = agent
        dispatchResult = nil
        outputValidation = nil
        autoCopyStatus = nil
        editingResult = false
        activeKey = "ext-\(agent.rawValue)"
        bump()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result: AgentRunResultModel
                switch agent {
                case .ompACP:
                    result = try await RustCoreClient.shared.runAcpPrompt(
                        userPrompt: clip.content,
                        agent: "omp",
                        redactBeforeSend: true
                    )
                case .piCLI:
                    result = try await RustCoreClient.shared.runPiPrompt(
                        prompt: clip.content,
                        agent: "pi",
                        redactBeforeSend: true
                    )
                default:
                    return
                }
                guard self.agentRunToken == token else { return }
                self.runningAgent = nil
                self.applyAgentRun(result, agent: agent, original: clip.content)
            } catch {
                guard self.agentRunToken == token else { return }
                self.runningAgent = nil
                self.applyAgentFailure(agent: agent, message: self.coreMessage(error), original: clip.content)
            }
        }
    }

    /// 把真实 Agent 结果（耗时 / 脱敏数量 / 丢失占位符）渲染到派发结果卡。
    private func applyAgentRun(_ result: AgentRunResultModel, agent: ExternalAgent, original: String) {
        guard result.ok else {
            applyAgentFailure(
                agent: agent,
                message: result.error ?? "未知错误",
                original: original,
                durationMs: result.durationMs
            )
            return
        }
        let displayAgent = result.agent.isEmpty ? agent.displayName : result.agent
        var head = "\(displayAgent) 返回 · \(result.durationMs)ms"
        if result.redactedCount > 0 {
            head += " · 已脱敏 \(result.redactedCount) 处"
        }
        if let ttft = result.ttftMs { head += " · 首字 \(ttft)ms" }
        let body = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        finalizeDispatchOutput(text: body, original: original, head: head)
        showToast(autoCopyStatus ?? "\(displayAgent) 已返回 · \(result.durationMs)ms")
    }

    /// 构造清晰脱敏错误卡片，并准备本地脱敏载荷回退（复制后可粘贴到终端）。
    func applyAgentFailure(
        agent: ExternalAgent,
        message: String,
        original: String,
        durationMs: UInt64? = nil
    ) {
        applyDispatchFailure(
            displayName: agent.displayName,
            message: message,
            original: original,
            durationMs: durationMs
        )
    }

    /// 统一失败收尾：准备脱敏载荷回退并走 `finalizeDispatchOutput(failed: true)`，绝不覆盖剪贴板。
    func applyDispatchFailure(
        displayName: String,
        message: String,
        original: String,
        durationMs: UInt64? = nil
    ) {
        // 悬浮条直达生成失败：不生成结果卡 / 回退载荷，仅清运行态并给出可重试提示。
        if let request = spotlightRequest, spotlightRunningActionID != nil {
            failSpotlightRun(request, message: message)
            return
        }
        let fallback = try? RustCoreClient.shared.buildDispatch(
            target: "codex_cli",
            content: original,
            redactBeforeSend: true
        ).payload
        let suffix = durationMs.map { " · \($0)ms" } ?? ""
        let body: String
        if let fallback {
            body = "错误：\(message)\n\n已准备脱敏载荷回退（\(fallback.count) 字符），点击「复制载荷回退」后可粘贴到终端或任意 Agent。"
        } else {
            body = "错误：\(message)\n\n无法生成脱敏载荷回退，请检查剪贴板内容后重试。"
        }
        finalizeDispatchOutput(
            text: body,
            original: original,
            head: "\(displayName) 执行失败\(suffix)",
            failed: true,
            fallback: fallback
        )
        showToast("\(displayName) 执行失败 · 可复制载荷回退")
    }

    /// 复制失败时的脱敏载荷回退。
    func copyDispatchFallback() {
        var payload = dispatchResult?.fallbackPayload
        if payload == nil, !lastExecutedOriginal.isEmpty {
            payload = try? RustCoreClient.shared.buildDispatch(
                target: "codex_cli",
                content: lastExecutedOriginal,
                redactBeforeSend: true
            ).payload
        }
        guard let payload else {
            showToast("没有可复制的脱敏载荷回退")
            return
        }
        _ = copyToPasteboardMarked(payload)
        showToast("已复制脱敏载荷回退")
    }

    private func coreMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
