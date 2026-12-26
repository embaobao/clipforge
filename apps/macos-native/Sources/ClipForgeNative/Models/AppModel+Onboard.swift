import Foundation

/// Agent Onboard 统一配置同步、Skills 管理、输出防污染校验/自动复制、编辑与重试闭环。
extension AppModel {
    /// 当前是否正在派发（网关流式或本机 CLI 流式）。
    var isDispatchRunning: Bool { runningAgent != nil || activeRunID != nil }

    // MARK: - 统一配置单源同步

    /// 启动时读取 `app-config.json`、刷新 MCP 工具计数并开启目录热同步。
    func installOnboard() {
        refreshAppConfig()
        refreshMcpTools()
        startAppConfigWatcher()
    }

    /// 监听配置目录而非单文件：外部 MCP 原子写 tmp+rename 也能触发。
    func startAppConfigWatcher() {
        guard appConfigWatcher == nil else { return }
        appConfigWatcher = AppConfigWatcher(directoryPath: RustCoreClient.defaultAppConfigDirectory) { [weak self] in
            self?.refreshAppConfig(silent: true)
        }
    }

    /// 从 `app-config.json` 刷新单源配置；`silent` 且 revision 变化时轻量提示外部 MCP 变更。
    func refreshAppConfig(silent: Bool = false) {
        do {
            let response = try RustCoreClient.shared.loadAppConfig()
            let previous = appConfig?.revision
            applyAppConfigResponse(response)
            if silent, let previous, previous != response.config.revision {
                showToast("已同步外部 MCP 配置变更")
            }
        } catch {
            if !silent {
                promptConfigWarning = errorMessage(error)
            }
        }
    }

    /// 把核心返回的配置响应应用到 UI 状态（预设 / 通道 / 策略同步）。
    func applyAppConfigResponse(_ response: AppConfigResponse) {
        let config = response.config
        appConfig = config
        promptPresets = response.presets
        customPresetIDs = Set(config.customPresets.map(\.id))
        promptConfigWarning = config.warning
        if let channel = DispatchChannel(rawValue: config.defaultChannel) {
            selectedChannel = channel
            if let agent = channel.agent { selectedDispatchAgent = agent }
        }
        dispatchRedactEnabled = config.redactBeforeSend
        if selectedPresetID == nil || !promptPresets.contains(where: { $0.id == selectedPresetID }) {
            selectedPresetID = promptPresets.first?.id
        }
        applyConfigSideEffects()
    }

    /// 经 Rust 原子写落盘配置补丁并立即刷新 UI，与 `clipforge-mcp` 完全同源。
    @discardableResult
    func patchAppConfig(_ patch: [String: Any]) -> Bool {
        do {
            let response = try RustCoreClient.shared.patchAppConfig(patch)
            applyAppConfigResponse(response)
            return true
        } catch {
            showToast("保存配置失败：\(errorMessage(error))")
            bump()
            return false
        }
    }

    /// 刷新标准 MCP 注册表工具数量（供设置页展示）。
    func refreshMcpTools() {
        if let tools = try? RustCoreClient.shared.mcpListTools() {
            mcpToolCount = tools.count
        }
    }

    // MARK: - 本地 Skills

    /// 后台扫描本机默认 Skills 目录（`~/.agents/skills` 等），结果写入可勾选列表。
    func scanLocalSkills() {
        guard !isScanningSkills else { return }
        isScanningSkills = true
        Task { @MainActor [weak self] in
            let outcome: Result<[SkillInfoModel], Error> = await Task.detached(priority: .userInitiated) {
                Result { try RustCoreClient.shared.scanSkills() }
            }.value
            guard let self else { return }
            self.isScanningSkills = false
            switch outcome {
            case .success(let skills):
                self.availableSkills = skills
                self.showToast(skills.isEmpty ? "未发现本地 Skills" : "已扫描到 \(skills.count) 个本地 Skill")
            case .failure(let error):
                self.showToast("扫描 Skills 失败：\(self.errorMessage(error))")
            }
        }
    }

    /// 把所选 Skill 安装为提示词模板与插件记录（幂等原子落盘）。
    @discardableResult
    func installSelectedSkills(_ ids: [String]) -> Bool {
        guard !ids.isEmpty else {
            showToast("请先勾选要安装的 Skill")
            return false
        }
        do {
            let response = try RustCoreClient.shared.installSkills(skillIds: ids)
            applyAppConfigResponse(response)
            let count = response.installed?.count ?? 0
            showToast("已安装 \(count) 个 Skill 为模板")
            return true
        } catch {
            showToast("安装 Skill 失败：\(errorMessage(error))")
            return false
        }
    }

    /// 启用 / 停用已安装的 Skill 插件，通过统一配置原子写回。
    func toggleSkillPlugin(id: String, enabled: Bool) {
        guard var plugins = appConfig?.plugins,
              let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        plugins[index].enabled = enabled
        guard let encoded = jsonObject(plugins),
              patchAppConfig(["plugins": encoded]) else {
            showToast("插件配置保存失败")
            return
        }
        showToast(enabled ? "已启用插件「\(plugins[index].name)」" : "已停用插件「\(plugins[index].name)」")
    }

    // MARK: - 输出校验 / 自动复制 / 防污染

    /// 校验当前输出并写入 `outputValidation`（编辑草稿时实时调用）。
    @discardableResult
    func validateCurrentOutput(_ text: String, original: String) -> OutputValidationModel? {
        do {
            let validation = try RustCoreClient.shared.validateOutput(
                original: original,
                output: text,
                expectRedacted: appConfig?.redactBeforeSend ?? dispatchRedactEnabled
            )
            outputValidation = validation
            return validation
        } catch {
            outputValidation = nil
            return nil
        }
    }

    /// 统一收尾一次生成：校验 → 安全才自动复制；告警/阻断/失败绝不覆盖剪贴板。
    func finalizeDispatchOutput(
        text: String,
        original: String,
        head: String,
        failed: Bool = false,
        fallback: String? = nil
    ) {
        let validation = validateCurrentOutput(text, original: original)
        // 悬浮条直达生成：不走结果卡 / 回填确认，交由 SpotlightBar 收尾（校验通过即置顶，否则仅提示可重试）。
        if let request = spotlightRequest, spotlightRunningActionID != nil {
            completeSpotlightRun(request, text: text, validation: validation, failed: failed)
            return
        }
        editingResult = false
        editingResultDraft = text
        dispatchResult = DispatchResult(head: head, body: text, fallbackPayload: fallback)
        pushDispatchVersion(output: text, head: head, validation: validation)
        if failed {
            autoCopyStatus = "已拦截自动复制：执行失败，可重试或复制载荷回退"
        } else if validation == nil {
            autoCopyStatus = "已拦截自动复制：输出校验不可用"
        } else if validation?.isBlocked == true {
            autoCopyStatus = "已拦截自动复制：输出校验未通过"
        } else if validation?.isWarn == true {
            autoCopyStatus = "已拦截自动复制：请校验后重试或手动复制"
        } else if validation?.safeToAutoCopy == true && (appConfig?.autoCopyResult ?? true) {
            _ = copyToPasteboardMarked(text)
            autoCopyStatus = "已校验并写入剪贴板 · ⌘V 粘贴"
        } else {
            autoCopyStatus = "校验通过 · 自动复制已关闭"
        }
        bump()
    }

    // MARK: - 重试 / 备用通道

    /// 保留原上下文重跑；`withConstraint` 时自动追加校验器给出的重试约束。
    func retryDispatch(withConstraint: Bool) {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        let original = lastExecutedOriginal.isEmpty
            ? (displayedCompanionClip ?? currentClip)?.content ?? ""
            : lastExecutedOriginal
        guard !original.isEmpty else {
            showToast("没有可重试的上下文")
            return
        }
        var instruction = lastExecutedInstruction
        if withConstraint,
           let constraint = outputValidation?.suggestedRetryConstraint,
           !constraint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            instruction = trimmed.isEmpty ? constraint : trimmed + "\n\n" + constraint
        }
        dispatchPrompt = instruction
        let systemPrompt = lastExecutedSystemPrompt ?? resolvedDispatchSystemPrompt()
        var clip = displayedCompanionClip ?? currentClip ?? makeClip(original, title: "重试内容")
        clip.content = original
        startDispatch(
            clip: clip, original: original, instruction: instruction,
            systemPrompt: systemPrompt, templateLabel: lastTemplateLabel.isEmpty ? nil : lastTemplateLabel
        )
    }

    /// 网关失败切到可用本地 CLI（omp / pi），反之切到默认网关并立即重跑。
    func retryWithAlternateChannel() {
        guard !isDispatchRunning else {
            showToast("正在生成中，可按 Esc 停止")
            return
        }
        switch selectedChannel {
        case .gateway:
            let local: [ExternalAgent] = [.ompACP, .piCLI]
            let target = local.first(where: { isAgentAvailable($0) }) ?? .ompACP
            selectedChannel = .agent(target)
            selectedDispatchAgent = target
            showToast("已切换备用通道：\(target.displayName)")
        case .agent:
            let configured = appConfig?.gateways ?? []
            let gateway = configured.first(where: { $0.isDefault }) ?? configured.first
                ?? availableGateways.first(where: { $0.isDefault }) ?? availableGateways.first
            guard let gateway else {
                showToast("尚未配置网关，无法切换备用通道")
                return
            }
            selectedChannel = .gateway(id: gateway.id)
            showToast("已切换备用通道：\(gateway.name)")
        }
        retryDispatch(withConstraint: false)
    }

    // MARK: - 结果编辑 / 手动复制 / 调起会话

    /// 进入就地编辑：草稿取当前结果并立即做一次校验。
    func beginEditingResult() {
        guard let result = dispatchResult else { return }
        editingResult = true
        editingResultDraft = result.body
        validateCurrentOutput(result.body, original: lastExecutedOriginal)
    }

    /// 编辑草稿实时重校验（本地 Rust 纯函数，零网络延迟）。
    func updateEditingResultDraft(_ text: String) {
        editingResultDraft = text
        if editingResult { validateCurrentOutput(text, original: lastExecutedOriginal) }
    }

    /// 提交编辑：重新走统一校验与自动复制策略。
    func commitEditingResult() {
        guard editingResult, let result = dispatchResult else { return }
        let trimmed = editingResultDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = result.fallbackPayload != nil || result.head.contains("失败")
        finalizeDispatchOutput(
            text: trimmed,
            original: lastExecutedOriginal,
            head: result.head,
            failed: failed,
            fallback: result.fallbackPayload
        )
    }

    /// 取消编辑：丢弃草稿并恢复当前结果的校验状态。
    func cancelEditingResult() {
        guard editingResult else { return }
        editingResult = false
        editingResultDraft = dispatchResult?.body ?? ""
        if let result = dispatchResult {
            validateCurrentOutput(result.body, original: lastExecutedOriginal)
        }
    }

    /// 告警时用户显式「仍要复制」：跳过自动复制拦截，只做手动写入。
    func forceCopyResult() {
        let text = editingResult ? editingResultDraft : dispatchResult?.body ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("没有可复制的结果")
            return
        }
        _ = copyToPasteboardMarked(text)
        autoCopyStatus = "已手动复制 · 已跳过自动校验"
        showToast("已复制当前结果")
    }

    /// 把当前优化结果（无结果时回退脱敏提示词载荷）复制并调起外部 Agent 会话。
    func openExternalAgentSession() {
        let target: ExternalAgent
        if let agent = selectedChannel.agent, agent != .appleNotes {
            target = agent
        } else {
            target = .claudeCode
        }
        let source: String
        if let result = dispatchResult, !result.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            source = result.body
        } else if !lastExecutedOriginal.isEmpty {
            let fake = makeClip(lastExecutedOriginal)
            source = composeDispatchUserPrompt(clip: fake, instruction: lastExecutedInstruction)
        } else if let clip = displayedCompanionClip ?? currentClip {
            source = clip.content
        } else {
            showToast("没有可调起会话的内容")
            return
        }
        let payload: String
        if dispatchRedactEnabled {
            guard let inspected = try? RustCoreClient.shared.inspectPrompt(source) else {
                showToast("脱敏载荷生成失败，未调起外部会话")
                return
            }
            payload = inspected.redacted
        } else {
            payload = source
        }
        let outcome = dispatcher.dispatch(makeClip(payload, title: "ClipForge 派发"), to: target)
        showToast(outcome.toast)
    }

    // MARK: - 内部工具

    /// 把任意可编码模型转为 JSON 对象/数组，供 `patchAppConfig` 的 `[String: Any]` 使用。
    func jsonObject<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// 构造临时剪贴板条目（重跑 / 调起会话复用当前上下文）。
    func makeClip(_ content: String, title: String = "ClipForge 内容") -> ClipItem {
        ClipItem(
            id: "onboard-\(UUID().uuidString)", kind: "TEXT", groupID: nil, app: "ClipForge",
            time: "", isFavorite: false, title: title, content: content,
            sense: nil, fields: [], diffAfter: ""
        )
    }

    private func errorMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
