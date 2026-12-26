import Foundation
import CoreGraphics

/// 「问 AI / 派发」的实时流式执行：网关 SSE、本机 CLI 流式、统一校验收尾与取消保留。
extension AppModel {
    /// 消费 C ABI `AsyncStream<AgentStreamEvent>`：phase / delta / done 全部在主线程落盘到 UI 状态。
    @MainActor
    func runLiveAgentStream(
        agent: ExternalAgent,
        runId: String,
        clip: ClipItem,
        userPrompt: String,
        systemPrompt: String,
        redactBeforeSend: Bool
    ) async {
        let stream: AsyncStream<AgentStreamEvent>
        switch agent {
        case .ompACP:
            stream = RustCoreClient.shared.runAcpStream(
                userPrompt: userPrompt, runId: runId, systemPrompt: systemPrompt,
                agent: "omp", redactBeforeSend: redactBeforeSend
            )
        case .piCLI:
            stream = RustCoreClient.shared.runPiStream(
                prompt: userPrompt, runId: runId, systemPrompt: systemPrompt,
                agent: "pi", redactBeforeSend: redactBeforeSend
            )
        default:
            return
        }

        for await event in stream {
            guard activeRunID == runId else { return }
            switch event {
            case .phase(let name, let elapsedMs):
                applyStreamPhase(name: name, elapsedMs: elapsedMs, agent: agent)
            case .delta(let text, let elapsedMs, let ttftMs):
                applyStreamDelta(text: text, elapsedMs: elapsedMs, ttftMs: ttftMs)
            case .done(let result):
                finishDispatchRun(runId: runId, displayName: agent.displayName, result: result, original: clip.content)
                return
            }
        }
        if activeRunID == runId {
            finishDispatchRun(runId: runId, displayName: agent.displayName, result: nil, original: clip.content)
        }
    }

    /// 内置网关 OpenAI-compatible SSE 真流式：先按需脱敏，再逐行消费并统一收尾。
    @MainActor
    func runGatewayStream(
        runId: String,
        gateway: GatewayConfigModel,
        clip: ClipItem,
        userPrompt: String,
        systemPrompt: String,
        original: String,
        redactBeforeSend: Bool,
        proxyURL: String? = nil,
        allowAutoFallback: Bool = true
    ) async {
        var systemText = systemPrompt
        var userText = userPrompt
        var redactedCount = 0
        if redactBeforeSend {
            guard let systemInspection = try? RustCoreClient.shared.inspectPrompt(systemPrompt),
                  let userInspection = try? RustCoreClient.shared.inspectPrompt(userPrompt) else {
                guard activeRunID == runId else { return }
                gatewayStreamTask = nil
                let failure = AgentRunResultModel(
                    ok: false, agent: gateway.name, protocolName: "gateway_sse", sessionId: nil,
                    text: "", durationMs: 0, missingPlaceholders: [], redactedCount: 0,
                    error: "发送前脱敏失败，已中止请求", cancelled: false, ttftMs: nil
                )
                finishDispatchRun(runId: runId, displayName: gateway.name, result: failure, original: original)
                return
            }
            systemText = systemInspection.redacted
            userText = userInspection.redacted
            redactedCount = systemInspection.secrets.count + userInspection.secrets.count
        }
        let messages = [
            GatewayChatMessage(role: "system", content: systemText),
            GatewayChatMessage(role: "user", content: userText)
        ]
        let result = await GatewayStreamRunner.shared.run(
            gateway: gateway,
            messages: messages,
            keychain: keychain,
            redactedCount: redactedCount,
            proxyURL: proxyURL,
            fallbackModels: availableModelsByGateway[gateway.id] ?? []
        ) { [weak self] event in
            guard let self, self.activeRunID == runId else { return }
            switch event {
            case .phase(let name, let elapsedMs):
                self.dispatchElapsedMs = max(self.dispatchElapsedMs, elapsedMs)
                if name == "waiting_first_token" { self.dispatchPhaseText = "等待首字…" }
            case .delta(let text, let elapsedMs, let ttftMs):
                self.applyStreamDelta(text: text, elapsedMs: elapsedMs, ttftMs: ttftMs)
            case .done:
                break
            }
        }
        guard activeRunID == runId else { return }
        // 自动路由：本地模型失败且配置了「自动」时，回退到默认在线网关重跑一次。
        let isLocal = LocalGatewayProbe.fallbackSpecs.contains(where: { $0.id == gateway.id })
            || localGatewayStatuses.contains(where: { $0.id == gateway.id })
        if !result.ok, allowAutoFallback, dispatchRouteMode == .auto, isLocal,
           let online = preferredOnlineGateway() {
            dispatchPhaseText = "本地模型不可用，自动切换到 \(online.name)…"
            dispatchStreamingText = ""
            bump()
            await runGatewayStream(
                runId: runId, gateway: online, clip: clip,
                userPrompt: userPrompt, systemPrompt: systemPrompt, original: original,
                redactBeforeSend: redactBeforeSend, proxyURL: proxyURL, allowAutoFallback: false
            )
            return
        }
        gatewayStreamTask = nil
        finishDispatchRun(runId: runId, displayName: gateway.name, result: result, original: original)
    }

    /// 把核心阶段事件映射成用户可读状态文案。
    private func applyStreamPhase(name: String, elapsedMs: UInt64, agent: ExternalAgent) {
        dispatchElapsedMs = max(dispatchElapsedMs, elapsedMs)
        switch name {
        case "spawning":
            dispatchPhaseText = "正在启动 \(shortDispatchAgentName(agent))…"
        case "initializing":
            dispatchPhaseText = "正在初始化会话…"
        case "session_ready":
            dispatchPhaseText = "已建立会话"
        case "waiting_first_token":
            dispatchPhaseText = "等待首字…"
        case "streaming":
            if let ttft = dispatchTTFTMs {
                dispatchPhaseText = "首字 \(ttft)ms · 生成中 \(formattedDispatchDuration(dispatchElapsedMs))"
            } else {
                dispatchPhaseText = "生成中 \(formattedDispatchDuration(dispatchElapsedMs))"
            }
        default:
            dispatchPhaseText = name
        }
    }

    /// 收到增量文本立刻追加并记录 TTFT，保证首字反馈足够快。
    func applyStreamDelta(text: String, elapsedMs: UInt64, ttftMs: UInt64?) {
        if !text.isEmpty { dispatchStreamingText += text }
        dispatchElapsedMs = max(dispatchElapsedMs, elapsedMs)
        if let ttftMs { dispatchTTFTMs = ttftMs }
        if let ttft = dispatchTTFTMs {
            dispatchPhaseText = "首字 \(ttft)ms · 生成中 \(formattedDispatchDuration(dispatchElapsedMs))"
        } else {
            dispatchPhaseText = "生成中 \(formattedDispatchDuration(dispatchElapsedMs))"
        }
    }

    /// 收尾一次流式运行：成功/取消保留内容统一走 `finalizeDispatchOutput` 防污染校验与安全自动复制。
    @MainActor
    private func finishDispatchRun(
        runId: String,
        displayName: String,
        result: AgentRunResultModel?,
        original: String
    ) {
        guard activeRunID == runId else { return }
        let elapsed = result?.durationMs ?? elapsedDispatchMs()
        stopDispatchTimer()
        activeRunID = nil
        runningAgent = nil
        gatewayStreamTask = nil
        dispatchPhaseText = nil
        dispatchElapsedMs = elapsed
        let auditStatus = result?.cancelled == true ? "cancelled" : (result?.ok == true ? "ok" : "error")
        logAudit(
            plugin: "llm", action: "dispatch", engine: displayName, status: auditStatus,
            durationMs: elapsed, detail: "ttft=\(result?.ttftMs ?? dispatchTTFTMs ?? 0)ms"
        )

        guard let result else {
            applyDispatchFailure(
                displayName: displayName,
                message: "未返回结果",
                original: original,
                durationMs: elapsed
            )
            return
        }
        if result.cancelled == true {
            let displayAgent = result.agent.isEmpty ? displayName : result.agent
            var head = "\(displayAgent) · 已停止 · 保留部分输出 · \(formattedDispatchDuration(elapsed))"
            if result.redactedCount > 0 { head += " · 已脱敏 \(result.redactedCount) 处" }
            var partial = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if partial.isEmpty {
                partial = dispatchStreamingText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if partial.isEmpty {
                editingResult = false
                dispatchResult = DispatchResult(
                    head: "\(displayAgent) · 已停止 · \(formattedDispatchDuration(elapsed))",
                    body: "（已停止，未收到输出）"
                )
                outputValidation = nil
                autoCopyStatus = "已拦截自动复制：已取消，未收到输出"
                bump()
                spotlightRunningActionID = nil
                showToast("已停止 · 未收到输出")
                return
            }
            finalizeDispatchOutput(text: partial, original: original, head: head)
            showToast(autoCopyStatus ?? "已停止 · 保留部分输出")
            return
        }
        guard result.ok else {
            applyDispatchFailure(
                displayName: displayName,
                message: result.error ?? "未知错误",
                original: original,
                durationMs: elapsed
            )
            return
        }

        let displayAgent = result.agent.isEmpty ? displayName : result.agent
        var parts: [String] = [displayAgent]
        if let ttft = result.ttftMs ?? dispatchTTFTMs { parts.append("首字 \(ttft)ms") }
        parts.append("共 \(formattedDispatchDuration(elapsed))")
        if result.redactedCount > 0 { parts.append("已脱敏 \(result.redactedCount) 处") }
        let head = parts.joined(separator: " · ")
        var body = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty {
            body = dispatchStreamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        finalizeDispatchOutput(text: body, original: original, head: head)
        showToast(autoCopyStatus ?? "\(displayAgent) 已返回 · \(formattedDispatchDuration(elapsed))")
    }

    /// Esc / 停止按钮：立即取消网关 Task 与本机 CLI 核心运行，并统一走防污染校验保留部分输出。
    func cancelActiveDispatch() {
        guard let runId = activeRunID else { return }
        let partial = dispatchStreamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let elapsed = elapsedDispatchMs()
        let displayName = runningAgent.map { shortDispatchAgentName($0) }
            ?? shortDispatchChannelName(selectedChannel)
        _ = RustCoreClient.shared.cancelRun(runId: runId)
        gatewayStreamTask?.cancel()
        gatewayStreamTask = nil
        stopDispatchTimer()
        activeRunID = nil
        runningAgent = nil
        dispatchPhaseText = nil
        dispatchElapsedMs = elapsed
        // 悬浮条直达生成被停止：不写入任何部分结果，仅复位运行态并提示。
        if spotlightRunningActionID != nil {
            spotlightRunningActionID = nil
            showToast("已停止生成 · 未写入剪贴板")
            return
        }
        if partial.isEmpty {
            editingResult = false
            dispatchResult = DispatchResult(
                head: "\(displayName) · 已停止 · \(formattedDispatchDuration(elapsed))",
                body: "（已停止，未收到输出）"
            )
            outputValidation = nil
            autoCopyStatus = "已拦截自动复制：已取消，未收到输出"
            bump()
            showToast("已停止生成")
            return
        }
        let head = "\(displayName) · 已停止 · 保留部分输出 · \(formattedDispatchDuration(elapsed))"
        finalizeDispatchOutput(text: partial, original: lastExecutedOriginal, head: head)
        showToast(autoCopyStatus ?? "已停止生成 · 保留已输出内容")
    }
}
