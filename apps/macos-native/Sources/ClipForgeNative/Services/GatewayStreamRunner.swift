import Foundation

/// 单条 SSE `data:` 行的解析结果（纯值，便于单测覆盖）。
enum SSELineResult: Equatable, Sendable {
    case delta(String)
    case done
    case ignore
    case malformed
}

/// OpenAI 兼容聊天消息。
struct GatewayChatMessage: Codable, Equatable, Sendable {
    var role: String
    var content: String
}

/// 内置网关 OpenAI-compatible SSE 真流式运行器（URLSession.AsyncBytes 逐行读取）。
final class GatewayStreamRunner {
    static let shared = GatewayStreamRunner()
    private init() {}

    /// 解析单条 SSE 行：支持 `data: {...}`、`[DONE]`、空行/注释/事件字段与非法 JSON。
    static func parseSSELine(_ line: String) -> SSELineResult {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix(":") { return .ignore }
        if trimmed.hasPrefix("event:") || trimmed.hasPrefix("id:") || trimmed.hasPrefix("retry:") {
            return .ignore
        }
        let payload: String
        if trimmed.hasPrefix("data:") {
            payload = String(trimmed.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
        } else {
            payload = trimmed
        }
        if payload.isEmpty { return .ignore }
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8) else { return .malformed }
        do {
            let object = try JSONSerialization.jsonObject(with: data)
            guard let dict = object as? [String: Any],
                  let choices = dict["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else {
                return .ignore
            }
            if let text = delta["content"] as? String {
                return text.isEmpty ? .ignore : .delta(text)
            }
            if let parts = delta["content"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined()
                return joined.isEmpty ? .ignore : .delta(joined)
            }
            return .ignore
        } catch {
            return .malformed
        }
    }

    /// 归一化聊天补全地址：只到 host 时补 `/v1/chat/completions`，已有完整路径不重复拼接。
    static func chatCompletionsURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") {
            components.path = path
        } else if path.isEmpty {
            components.path = "/v1/chat/completions"
        } else {
            components.path = path + "/chat/completions"
        }
        return components.url
    }

    /// 执行一次真 SSE 流式请求：逐条回调 phase / delta，最终返回统一运行结果。
    /// 缺少必需 API Key 或地址无效时直接返回中文错误，不发出网络请求；绝不记录密钥。
    @MainActor
    func run(
        gateway: GatewayConfigModel,
        messages: [GatewayChatMessage],
        keychain: KeychainStore = KeychainStore(),
        redactedCount: Int = 0,
        proxyURL: String? = nil,
        fallbackModels: [String] = [],
        onEvent: @escaping (AgentStreamEvent) -> Void = { _ in }
    ) async -> AgentRunResultModel {
        let displayName = gateway.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "内置网关" : gateway.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = Date()
        // 模型为空/占位时先用缓存第 1 个可用模型；仍无模型则拦截，绝不发出必然 HTTP 400 的请求。
        guard let model = GatewayModelResolver.resolve(configured: gateway.model, cached: fallbackModels) else {
            return Self.failure(
                agent: displayName,
                message: GatewayModelResolver.missingModelGuidance,
                redactedCount: redactedCount
            )
        }
        let storedKey = keychain.apiKey(for: gateway.id)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if gateway.requiresKey && (storedKey?.isEmpty ?? true) {
            return Self.failure(
                agent: displayName,
                message: "未在 Keychain 中找到网关「\(displayName)」的 API Key，请在设置 → 网关中配置后重试。",
                redactedCount: redactedCount
            )
        }
        guard let url = Self.chatCompletionsURL(from: gateway.url) else {
            return Self.failure(agent: displayName, message: "网关地址无效，请检查 Base URL（需以 http:// 或 https:// 开头）。", redactedCount: redactedCount)
        }

        struct ChatRequest: Encodable {
            let model: String
            let messages: [GatewayChatMessage]
            let stream: Bool
        }
        guard let body = try? JSONEncoder().encode(ChatRequest(model: model, messages: messages, stream: true)) else {
            return Self.failure(agent: displayName, message: "请求参数编码失败，请检查指令内容。", redactedCount: redactedCount)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let key = storedKey, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        onEvent(.phase(name: "waiting_first_token", elapsedMs: 0))
        var fullText = ""
        var ttftMs: UInt64?
        do {
            // 本地回环始终直连（空代理字典）；远端网关可按配置走 proxyURL。
            let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: 120)
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var detailBytes: [UInt8] = []
                detailBytes.reserveCapacity(1024)
                for try await byte in bytes {
                    detailBytes.append(byte)
                    if detailBytes.count >= 1024 { break }
                }
                let detail = Self.extractErrorDetail(data: Data(detailBytes), secret: storedKey)
                return Self.failure(
                    agent: displayName,
                    message: Self.httpMessage(status: http.statusCode, detail: detail),
                    durationMs: Self.elapsedMs(since: start),
                    redactedCount: redactedCount
                )
            }
            streamLoop: for try await line in bytes.lines {
                if Task.isCancelled { throw CancellationError() }
                let elapsed = Self.elapsedMs(since: start)
                switch Self.parseSSELine(line) {
                case .delta(let text):
                    if ttftMs == nil {
                        ttftMs = elapsed
                        onEvent(.phase(name: "streaming", elapsedMs: elapsed))
                    }
                    fullText += text
                    onEvent(.delta(text: text, elapsedMs: elapsed, ttftMs: ttftMs))
                case .done:
                    break streamLoop
                case .ignore, .malformed:
                    continue
                }
            }
            return AgentRunResultModel(
                ok: true,
                agent: displayName,
                protocolName: "gateway_sse",
                sessionId: nil,
                text: fullText,
                durationMs: Self.elapsedMs(since: start),
                missingPlaceholders: [],
                redactedCount: redactedCount,
                error: nil,
                cancelled: false,
                ttftMs: ttftMs
            )
        } catch is CancellationError {
            return Self.cancelledResult(agent: displayName, start: start, text: fullText, ttftMs: ttftMs, redactedCount: redactedCount)
        } catch let error as URLError where error.code == .cancelled {
            return Self.cancelledResult(agent: displayName, start: start, text: fullText, ttftMs: ttftMs, redactedCount: redactedCount)
        } catch {
            return Self.failure(
                agent: displayName,
                message: Self.networkMessage(error),
                durationMs: Self.elapsedMs(since: start),
                text: fullText,
                ttftMs: ttftMs,
                redactedCount: redactedCount
            )
        }
    }

    // MARK: - 私有错误与时间工具
    private static func elapsedMs(since start: Date) -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince(start) * 1000))
    }

    private static func failure(
        agent: String,
        message: String,
        durationMs: UInt64 = 0,
        cancelled: Bool = false,
        text: String = "",
        ttftMs: UInt64? = nil,
        redactedCount: Int = 0
    ) -> AgentRunResultModel {
        AgentRunResultModel(
            ok: false,
            agent: agent,
            protocolName: "gateway_sse",
            sessionId: nil,
            text: text,
            durationMs: durationMs,
            missingPlaceholders: [],
            redactedCount: redactedCount,
            error: message.isEmpty ? nil : message,
            cancelled: cancelled,
            ttftMs: ttftMs
        )
    }

    private static func cancelledResult(
        agent: String, start: Date, text: String, ttftMs: UInt64?, redactedCount: Int
    ) -> AgentRunResultModel {
        failure(
            agent: agent, message: "", durationMs: elapsedMs(since: start),
            cancelled: true, text: text, ttftMs: ttftMs, redactedCount: redactedCount
        )
    }

    private static func extractErrorDetail(data: Data, secret: String?) -> String? {
        guard !data.isEmpty else { return nil }
        let raw: String
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errObj = dict["error"] as? [String: Any], let msg = errObj["message"] as? String {
                raw = msg
            } else if let msg = dict["error"] as? String {
                raw = msg
            } else if let msg = dict["message"] as? String {
                raw = msg
            } else {
                raw = String(data: data, encoding: .utf8) ?? ""
            }
        } else {
            raw = String(data: data, encoding: .utf8) ?? ""
        }
        var cleaned = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if let secret, !secret.isEmpty { cleaned = cleaned.replacingOccurrences(of: secret, with: "***") }
        guard !cleaned.isEmpty else { return nil }
        return cleaned.count > 160 ? String(cleaned.prefix(160)) + "…" : cleaned
    }

    private static func httpMessage(status: Int, detail: String? = nil) -> String {
        let base: String
        switch status {
        case 401, 403: base = "模型服务鉴权失败，请检查设置中的 API Key。"
        case 404: base = "模型接口地址不存在，请检查 Base URL。"
        case 429: base = "请求过于频繁或额度不足，请稍后重试。"
        case 500...599: base = "模型服务暂时不可用，请稍后重试。"
        default: base = "模型请求失败（HTTP \(status)），请检查配置后重试。"
        }
        guard let detail, !detail.isEmpty else { return base }
        return "\(base)\n详情：\(detail)"
    }

    private static func networkMessage(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "网络请求失败，请检查网关配置后重试。"
        }
        switch urlError.code {
        case .timedOut: return "请求超时，请检查网络或稍后重试。"
        case .notConnectedToInternet, .networkConnectionLost: return "网络不可用，请检查网络连接。"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "无法连接模型服务，请检查 Base URL。"
        default: return "网络请求失败，请检查网关配置后重试。"
        }
    }
}
