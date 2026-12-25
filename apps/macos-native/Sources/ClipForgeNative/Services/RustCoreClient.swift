import Foundation
import Darwin
import CClipForgeCore

/// ClipForge 纯 Rust 核心的强类型 Swift 封装。
/// 所有调用经 `libclipforge_core.a` 的 C ABI JSON 接口，并在返回后立即释放堆字符串；
/// 可能长时间阻塞的 ACP / pi 子进程调用固定放到 `Task.detached` 后台线程，绝不阻塞主线程。
final class RustCoreClient: @unchecked Sendable {
    static let shared = RustCoreClient()

    /// 提示词配置专属路径：与生产版 `~/Library/Application Support/ClipForge` 严格隔离。
    static var defaultPromptConfigPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForgeNative/prompt-config.json")
            .path
    }

    private init() {}

    // MARK: 基础调用

    /// 返回核心库名称与版本号。
    func version() throws -> RustCoreVersion {
        let ptr = clipforge_core_version()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: RustCoreVersion.self)
    }

    /// 探测本机 omp / pi / claude / codex 可执行文件与协议能力。
    func detectAgents() throws -> [DetectedAgentInfo] {
        let ptr = clipforge_core_detect_agents()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: AgentsResponse.self).agents
    }

    /// 本地预检占位符与疑似凭据，并返回脱敏文本。
    func inspectPrompt(_ content: String) throws -> PromptInspection {
        let json = try Self.encode(InspectInput(content: content))
        let ptr = json.withCString { clipforge_core_inspect_prompt($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PromptInspection.self)
    }

    /// 列出核心内置的提示词预设。
    func listPresets() throws -> [PromptPresetModel] {
        let ptr = clipforge_core_list_presets()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PresetsResponse.self).presets
    }

    // MARK: 提示词配置持久化

    /// 读取提示词配置并返回合并后的预设列表；配置文件不存在时核心返回默认值，不抛错。
    func loadPromptConfig(path: String = RustCoreClient.defaultPromptConfigPath) throws -> PromptConfigResponse {
        let json = try Self.encode(PathInput(path: path))
        let ptr = json.withCString { clipforge_core_load_prompt_config($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PromptConfigResponse.self)
    }

    /// 新增或覆盖自定义提示词预设并原子落盘。
    @discardableResult
    func savePromptPreset(
        _ preset: PromptPresetModel,
        path: String = RustCoreClient.defaultPromptConfigPath
    ) throws -> PromptConfigResponse {
        let json = try Self.encode(SavePromptPresetInput(path: path, preset: preset))
        let ptr = json.withCString { clipforge_core_save_prompt_preset($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PromptConfigResponse.self)
    }

    /// 删除自定义预设（内置预设则记入禁用列表）并落盘。
    @discardableResult
    func deletePromptPreset(
        id: String,
        path: String = RustCoreClient.defaultPromptConfigPath
    ) throws -> PromptConfigResponse {
        let json = try Self.encode(DeletePromptPresetInput(path: path, presetId: id))
        let ptr = json.withCString { clipforge_core_delete_prompt_preset($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PromptConfigResponse.self)
    }

    // MARK: 真实 Agent 派发（后台线程执行）

    /// 运行一次真实 ACP over stdio 提示词（默认 `omp acp`），在后台线程执行避免阻塞 UI。
    func runAcpPrompt(
        userPrompt: String,
        command: String? = nil,
        args: [String]? = nil,
        cwd: String? = nil,
        agent: String? = nil,
        redactBeforeSend: Bool = true,
        timeoutSecs: UInt64? = nil,
        runId: String? = nil,
        systemPrompt: String? = nil
    ) async throws -> AgentRunResultModel {
        let input = AcpRunInput(
            command: command,
            args: args,
            cwd: cwd,
            userPrompt: userPrompt,
            agent: agent,
            redactBeforeSend: redactBeforeSend,
            timeoutSecs: timeoutSecs,
            runId: runId,
            systemPrompt: systemPrompt
        )
        return try await Task.detached(priority: .userInitiated) {
            try Self.invokeAcp(input)
        }.value
    }

    /// 运行一次真实 pi CLI 提示词，在后台线程执行避免阻塞 UI。
    func runPiPrompt(
        prompt: String,
        command: String? = nil,
        model: String? = nil,
        systemPrompt: String? = nil,
        thinking: String? = nil,
        mode: String? = nil,
        cwd: String? = nil,
        agent: String? = nil,
        redactBeforeSend: Bool = true,
        timeoutSecs: UInt64? = nil,
        runId: String? = nil
    ) async throws -> AgentRunResultModel {
        let input = PiRunInput(
            prompt: prompt,
            command: command,
            model: model,
            systemPrompt: systemPrompt,
            thinking: thinking,
            mode: mode,
            cwd: cwd,
            agent: agent,
            redactBeforeSend: redactBeforeSend,
            timeoutSecs: timeoutSecs,
            runId: runId
        )
        return try await Task.detached(priority: .userInitiated) {
            try Self.invokePi(input)
        }.value
    }

    // MARK: 真实 Agent 流式派发（C 回调 → AsyncStream）

    /// 流式运行一次 ACP 提示词（默认 `omp acp`），实时产出 phase / delta / done 事件。
    /// C ABI 阻塞调用放到后台线程，回调上下文由 `StreamBox` 持有并在调用返回后立即释放。
    func runAcpStream(
        userPrompt: String,
        runId: String? = nil,
        systemPrompt: String? = nil,
        command: String? = nil,
        args: [String]? = nil,
        cwd: String? = nil,
        agent: String? = nil,
        redactBeforeSend: Bool = true,
        timeoutSecs: UInt64? = nil
    ) -> AsyncStream<AgentStreamEvent> {
        let input = AcpRunInput(
            command: command,
            args: args,
            cwd: cwd,
            userPrompt: userPrompt,
            agent: agent,
            redactBeforeSend: redactBeforeSend,
            timeoutSecs: timeoutSecs,
            runId: runId,
            systemPrompt: systemPrompt
        )
        do {
            let json = try Self.encode(input)
            return makeStream(json: json, agent: agent ?? "omp", protocolName: "acp_stdio") { json, callback, ctx in
                json.withCString { clipforge_core_run_acp_stream($0, callback, ctx) }
            }
        } catch {
            return Self.failureStream(agent: agent ?? "omp", protocolName: "acp_stdio", error: error)
        }
    }

    /// 流式运行一次 pi CLI 提示词，实时产出 phase / delta / done 事件。
    func runPiStream(
        prompt: String,
        runId: String? = nil,
        command: String? = nil,
        model: String? = nil,
        systemPrompt: String? = nil,
        thinking: String? = nil,
        mode: String? = nil,
        cwd: String? = nil,
        agent: String? = nil,
        redactBeforeSend: Bool = true,
        timeoutSecs: UInt64? = nil
    ) -> AsyncStream<AgentStreamEvent> {
        let input = PiRunInput(
            prompt: prompt,
            command: command,
            model: model,
            systemPrompt: systemPrompt,
            thinking: thinking,
            mode: mode,
            cwd: cwd,
            agent: agent,
            redactBeforeSend: redactBeforeSend,
            timeoutSecs: timeoutSecs,
            runId: runId
        )
        do {
            let json = try Self.encode(input)
            return makeStream(json: json, agent: agent ?? "pi", protocolName: "pi_json") { json, callback, ctx in
                json.withCString { clipforge_core_run_pi_stream($0, callback, ctx) }
            }
        } catch {
            return Self.failureStream(agent: agent ?? "pi", protocolName: "pi_json", error: error)
        }
    }

    /// 请求取消正在执行的流式 Agent；底层为原子标记，可在主线程直接调用。
    func cancelRun(runId: String) -> Bool {
        guard !runId.isEmpty else { return false }
        let ptr = runId.withCString { clipforge_core_cancel_run($0) }
        defer { clipforge_core_string_free(ptr) }
        guard let ptr else { return false }
        let data = Data(bytes: ptr, count: Int(strlen(ptr)))
        guard let response = try? JSONDecoder().decode(CancelRunResponse.self, from: data) else {
            return false
        }
        return response.ok ?? response.cancelled ?? false
    }

    // MARK: 其余核心能力

    /// 计算伴随面板贴边矩形。
    func computeAnchor(
        mainFrame: CoreRect,
        visibleFrame: CoreRect,
        companionWidth: Double,
        gap: Double = 10
    ) throws -> AnchorResult {
        let input = AnchorInput(
            mainFrame: mainFrame,
            visibleFrame: visibleFrame,
            companionWidth: companionWidth,
            gap: gap
        )
        let json = try Self.encode(input)
        let ptr = json.withCString { clipforge_core_compute_anchor($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: AnchorResult.self)
    }

    /// 构造外部 Agent 派发载荷，按 `redactBeforeSend` 决定是否先脱敏。
    func buildDispatch(
        target: String,
        content: String,
        redactBeforeSend: Bool = true
    ) throws -> DispatchPayloadModel {
        let json = try Self.encode(
            BuildDispatchInput(target: target, content: content, redactBeforeSend: redactBeforeSend)
        )
        let ptr = json.withCString { clipforge_core_build_dispatch($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: DispatchPayloadModel.self)
    }

    /// 计算行级 diff 并归并变更块。
    func diff(baseline: String, next: String) throws -> DiffResult {
        let json = try Self.encode(DiffInput(baseline: baseline, next: next))
        let ptr = json.withCString { clipforge_core_diff($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: DiffResult.self)
    }

    /// 解析 Markdown 中的 Todo 清单。
    func parseTodos(markdown: String) throws -> [TodoEntry] {
        let json = try Self.encode(TodoParseInput(markdown: markdown))
        let ptr = json.withCString { clipforge_core_parse_todos($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: TodoParseResult.self).todos
    }

    // MARK: 私有实现

    /// 流式回调上下文：由 `Unmanaged.passRetained` 持有，`clipforge_core_run_*_stream` 返回后释放。
    private final class StreamBox: @unchecked Sendable {
        let continuation: AsyncStream<AgentStreamEvent>.Continuation
        private let lock = NSLock()
        private var doneFlag = false

        init(continuation: AsyncStream<AgentStreamEvent>.Continuation) {
            self.continuation = continuation
        }

        var sawDone: Bool {
            lock.lock()
            defer { lock.unlock() }
            return doneFlag
        }

        func yield(_ event: AgentStreamEvent) {
            if case .done = event {
                lock.lock()
                doneFlag = true
                lock.unlock()
            }
            continuation.yield(event)
        }
    }

    private struct CancelRunResponse: Decodable {
        let ok: Bool?
        let cancelled: Bool?
    }

    /// 把 retained 指针包装成可跨线程传递的上下文（实际生命周期由 Unmanaged retain/release 保证）。
    private struct StreamContext: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer
    }

    /// 顶层无捕获 C 函数指针：把事件 JSON 立刻拷贝为 Swift Data，再解码并推入 AsyncStream。
    private static let streamCallback: clipforge_stream_callback = { ctx, eventJSON in
        guard let ctx, let eventJSON else { return }
        let data = Data(bytes: eventJSON, count: Int(strlen(eventJSON)))
        let box = Unmanaged<StreamBox>.fromOpaque(ctx).takeUnretainedValue()
        guard let event = try? JSONDecoder().decode(AgentStreamEvent.self, from: data) else { return }
        box.yield(event)
    }

    private func makeStream(
        json: String,
        agent: String,
        protocolName: String,
        call: @escaping @Sendable (String, clipforge_stream_callback, UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>?
    ) -> AsyncStream<AgentStreamEvent> {
        AsyncStream<AgentStreamEvent> { continuation in
            let box = StreamBox(continuation: continuation)
            let context = StreamContext(raw: Unmanaged.passRetained(box).toOpaque())
            Task.detached(priority: .userInitiated) {
                let ptr = call(json, Self.streamCallback, context.raw)
                let returnedData: Data? = ptr.map { Data(bytes: $0, count: Int(strlen($0))) }
                clipforge_core_string_free(ptr)
                let sawDone = Unmanaged<StreamBox>.fromOpaque(context.raw).takeUnretainedValue().sawDone
                Unmanaged<StreamBox>.fromOpaque(context.raw).release()
                if !sawDone, let returnedData {
                    let decoder = JSONDecoder()
                    if let result = try? decoder.decode(AgentRunResultModel.self, from: returnedData) {
                        continuation.yield(.done(result))
                    } else if let status = try? decoder.decode(RustCoreStatus.self, from: returnedData),
                              status.ok == false {
                        let result = AgentRunResultModel(
                            ok: false,
                            agent: agent,
                            protocolName: protocolName,
                            sessionId: nil,
                            text: "",
                            durationMs: 0,
                            missingPlaceholders: [],
                            redactedCount: 0,
                            error: status.error ?? "unknown core error",
                            cancelled: false,
                            ttftMs: nil
                        )
                        continuation.yield(.done(result))
                    }
                }
                continuation.finish()
            }
        }
    }

    private static func failureStream(
        agent: String,
        protocolName: String,
        error: Error
    ) -> AsyncStream<AgentStreamEvent> {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let result = AgentRunResultModel(
            ok: false,
            agent: agent,
            protocolName: protocolName,
            sessionId: nil,
            text: "",
            durationMs: 0,
            missingPlaceholders: [],
            redactedCount: 0,
            error: message,
            cancelled: false,
            ttftMs: nil
        )
        return AsyncStream<AgentStreamEvent> { continuation in
            continuation.yield(.done(result))
            continuation.finish()
        }
    }

    private static func invokeAcp(_ input: AcpRunInput) throws -> AgentRunResultModel {
        let json = try encode(input)
        let ptr = json.withCString { clipforge_core_run_acp_prompt($0) }
        defer { clipforge_core_string_free(ptr) }
        return try decodeAgentRun(ptr)
    }

    private static func invokePi(_ input: PiRunInput) throws -> AgentRunResultModel {
        let json = try encode(input)
        let ptr = json.withCString { clipforge_core_run_pi_prompt($0) }
        defer { clipforge_core_string_free(ptr) }
        return try decodeAgentRun(ptr)
    }

    static func encode<T: Encodable>(_ input: T) throws -> String {
        let data = try JSONEncoder().encode(input)
        guard let json = String(data: data, encoding: .utf8) else {
            throw RustCoreError.invalidEncoding
        }
        return json
    }

    /// 把核心返回的 UTF-8 JSON 解码为强类型结果；若 `ok:false` 优先抛出核心脱敏错误。
    static func decode<T: Decodable>(
        _ ptr: UnsafeMutablePointer<CChar>?,
        as type: T.Type = T.self
    ) throws -> T {
        guard let ptr else { throw RustCoreError.emptyResponse }
        let data = Data(bytes: ptr, count: Int(strlen(ptr)))
        let decoder = JSONDecoder()
        if let status = try? decoder.decode(RustCoreStatus.self, from: data), status.ok == false {
            throw RustCoreError.coreRejected(status.error ?? "unknown core error")
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw RustCoreError.decoding(error.localizedDescription)
        }
    }

    /// Agent 运行结果的 `ok:false` 代表子进程失败而非 C ABI 层错误，保留完整字段供 UI 展示；
    /// 仅当响应无法按 AgentRunResult 解码时再按顶层错误 JSON 提取脱敏消息。
    private static func decodeAgentRun(_ ptr: UnsafeMutablePointer<CChar>?) throws -> AgentRunResultModel {
        guard let ptr else { throw RustCoreError.emptyResponse }
        let data = Data(bytes: ptr, count: Int(strlen(ptr)))
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(AgentRunResultModel.self, from: data)
        } catch {
            if let status = try? decoder.decode(RustCoreStatus.self, from: data),
               let message = status.error {
                throw RustCoreError.coreRejected(message)
            }
            throw RustCoreError.decoding(error.localizedDescription)
        }
    }
}
