import Foundation

/// 翻译通道执行器：四类通道的真实请求与解析（由 `TranslateGateway.execute` 按启用顺序调用）。
extension TranslateGateway {
    /// `.localLLM`：回环免代理直连在线小模型网关（Ollama / LM Studio / Magpie）。
    func attemptLocalLLM(prompt: String, targetLang: String) async -> ChannelAttempt {
        let online = await LocalGatewayProbe.probeAll(proxyURL: nil).filter {
            $0.online && GatewayPreferences.isEnabled(GatewayPreferences.localRowID($0.id))
        }
        guard !online.isEmpty else { return .failure("无在线本机网关") }
        var lastError = "请求失败"
        for status in online {
            let gateway = GatewayConfigModel(
                id: status.id, name: status.label,
                model: status.model.isEmpty ? "local-model" : status.model,
                url: status.baseURL, isDefault: false, requiresKey: false
            )
            let result = await GatewayStreamRunner.shared.run(
                gateway: gateway,
                messages: [
                    GatewayChatMessage(role: "system", content: Self.systemPrompt(targetLang)),
                    GatewayChatMessage(role: "user", content: prompt)
                ],
                proxyURL: nil
            )
            if result.ok, let text = Self.clean(result.text) {
                return .success(text: text, channel: "\(status.label) \(gateway.model)")
            }
            lastError = result.error ?? "返回为空"
        }
        return .failure(lastError)
    }

    /// `.configuredGateway`：主网关（isDefault）→ 备份网关，Keychain 取 Key，支持代理 URL。
    func attemptConfiguredGateway(
        prompt: String, targetLang: String, runtime: Runtime
    ) async -> ChannelAttempt {
        let enabled = runtime.gateways.filter {
            GatewayPreferences.isEnabled(GatewayPreferences.configuredRowID($0.id))
        }
        let ordered = enabled.enumerated().sorted { lhs, rhs in
            let rankLeft = Self.gatewayRank(lhs.element, runtime: runtime)
            let rankRight = Self.gatewayRank(rhs.element, runtime: runtime)
            return (rankLeft, lhs.offset) < (rankRight, rhs.offset)
        }.map(\.element)
        guard !ordered.isEmpty else { return .failure("未配置兼容网关") }
        let keychain = KeychainStore()
        var lastError = "请求失败"
        for gateway in ordered {
            if gateway.requiresKey && !keychain.hasAPIKey(for: gateway.id) {
                lastError = "\(gateway.name) 缺 Keychain Key"
                continue
            }
            let result = await GatewayStreamRunner.shared.run(
                gateway: gateway,
                messages: [
                    GatewayChatMessage(role: "system", content: Self.systemPrompt(targetLang)),
                    GatewayChatMessage(role: "user", content: prompt)
                ],
                keychain: keychain,
                proxyURL: runtime.proxyURL
            )
            if result.ok, let text = Self.clean(result.text) {
                return .success(text: text, channel: gateway.name)
            }
            lastError = result.error ?? "返回为空"
        }
        return .failure(lastError)
    }

    /// `.freeOnline`：Edge + Google GTX 联合通道；成功通道 10 分钟粘性，非末位 4.5s 短超时。
    func attemptFreeOnline(
        masked: String, targetLang: String, runtime: Runtime
    ) async -> ChannelAttempt {
        let providers = orderedFreeProviders()
        var lastError = "免登录通道请求失败"
        for (index, provider) in providers.enumerated() {
            let timeout = index < providers.count - 1 ? Self.shortTimeout : 12.0
            do {
                let text = try await requestFree(
                    provider, text: masked, targetLang: targetLang,
                    timeout: timeout, proxyURL: runtime.proxyURL
                )
                if let clean = Self.clean(text) {
                    stickyProvider = provider
                    stickyAt = Date()
                    return .success(
                        text: clean,
                        channel: provider == .edge ? "Edge 在线翻译" : "Google GTX"
                    )
                }
                lastError = "\(provider.rawValue) 返回为空"
            } catch {
                lastError = "\(provider.rawValue): \(Self.shortMessage(error))"
            }
        }
        return .failure(lastError)
    }

    /// `.systemTranslation`：Translation 框架检测；缺少图形 TranslationSession 时返回失败以触发降级。
    func attemptSystemTranslation() -> ChannelAttempt {
        guard AppleCapabilities.isTranslationFrameworkAvailable else {
            return .failure("当前系统不支持 Translation 框架")
        }
        return .failure("无图形翻译会话，已降级到下一通道")
    }

    // MARK: - 在线通道 HTTP 与解析

    /// 兼容网关降级序：app-config 指定主网关 → 指定备网关 → isDefault → 配置顺序。
    private static func gatewayRank(_ gateway: GatewayConfigModel, runtime: Runtime) -> Int {
        if !runtime.primaryGatewayId.isEmpty, gateway.id == runtime.primaryGatewayId { return 0 }
        if !runtime.fallbackGatewayId.isEmpty, gateway.id == runtime.fallbackGatewayId { return 1 }
        return gateway.isDefault ? 2 : 3
    }

    private func orderedFreeProviders() -> [FreeProvider] {
        var list: [FreeProvider] = [.edge, .google]
        if let sticky = stickyProvider, let at = stickyAt,
           Date().timeIntervalSince(at) < Self.stickyTTL {
            list.removeAll { $0 == sticky }
            list.insert(sticky, at: 0)
        }
        return list
    }

    private func requestFree(
        _ provider: FreeProvider, text: String, targetLang: String,
        timeout: TimeInterval, proxyURL: String?
    ) async throws -> String {
        let url: URL
        var request: URLRequest
        switch provider {
        case .edge:
            var comps = URLComponents(string: Self.edgeEndpoint)!
            comps.queryItems = [
                URLQueryItem(name: "from", value: ""),
                URLQueryItem(name: "to", value: TranslateResponseParser.edgeLanguageCode(targetLang)),
                URLQueryItem(name: "isEnterpriseClient", value: "false")
            ]
            guard let target = comps.url else { throw URLError(.badURL) }
            url = target
            request = URLRequest(url: target)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: [text])
        case .google:
            var comps = URLComponents(string: Self.googleEndpoint)!
            comps.queryItems = [
                URLQueryItem(name: "client", value: "gtx"),
                URLQueryItem(name: "sl", value: "auto"),
                URLQueryItem(name: "tl", value: targetLang),
                URLQueryItem(name: "dt", value: "t"),
                URLQueryItem(name: "q", value: text)
            ]
            guard let target = comps.url else { throw URLError(.badURL) }
            url = target
            request = URLRequest(url: target)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        request.timeoutInterval = timeout
        let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: timeout)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(
                domain: "TranslateGateway", code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
            )
        }
        let parsed = provider == .edge
            ? TranslateResponseParser.parseEdge(data)
            : TranslateResponseParser.parseGoogleGTX(data)
        return parsed ?? ""
    }

    private static func systemPrompt(_ targetLang: String) -> String {
        "你是专业翻译。把 <source_text> 内文本翻译为 \(targetLang)，只输出译文，完整保留 {{__CF…__}} 占位符，不要解释。"
    }

    private static func clean(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func shortMessage(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut: return "超时"
        case .notConnectedToInternet: return "无网络"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "连接失败"
        default: return "网络错误"
        }
    }
}
