import Foundation

/// 网关探测阶段：空闲 / 探测中 / 就绪（延迟 + 模型列表）/ 失败（短错误 + 完整细节）。
enum GatewayProbePhase: Equatable, Sendable {
    case idle
    case probing
    case ready(latencyMs: Int, models: [String])
    case failed(short: String, detail: String)
}

/// 单个网关的一次真实探测结果。
struct GatewayProbeResult: Equatable, Sendable {
    let rowID: String
    let phase: GatewayProbePhase
}

/// 待探测网关：本机内置（Ollama / LM Studio / Magpie）或已配置兼容网关。
struct GatewayHealthItem: Equatable, Sendable {
    /// 网关来源类型。
    enum Kind: Equatable, Sendable {
        case local
        case configured
    }

    let rowID: String
    let kind: Kind
    let name: String
    let baseURL: String
    let model: String
    let requiresKey: Bool
    let gatewayID: String
}

/// 网关真实健康探测：并发池 `POOL = 3`，GET `{base}/models` 测延迟与短错误；
/// 本机回环强制直连，远端网关支持代理 URL 与 Keychain Bearer。
enum GatewayHealthProbe {
    /// 最大并发探测数。
    static let pool = 3
    /// 单次探测超时（秒）。
    static let timeout: TimeInterval = 2.5

    /// 批量探测：按输入顺序返回，并发不超过 `pool`。
    static func probeAll(
        _ items: [GatewayHealthItem],
        keychain: KeychainStore = KeychainStore(),
        proxyURL: String? = nil
    ) async -> [GatewayProbeResult] {
        guard !items.isEmpty else { return [] }
        var results = [GatewayProbeResult?](repeating: nil, count: items.count)
        for start in stride(from: 0, to: items.count, by: pool) {
            let range = Array(start..<min(start + pool, items.count))
            await withTaskGroup(of: (Int, GatewayProbeResult).self) { group in
                for index in range {
                    let item = items[index]
                    group.addTask {
                        (index, await probe(item, keychain: keychain, proxyURL: proxyURL))
                    }
                }
                for await (index, result) in group {
                    results[index] = result
                }
            }
        }
        return results.compactMap { $0 }
    }

    /// 探测单个网关：GET `{base}/models`。
    static func probe(
        _ item: GatewayHealthItem,
        keychain: KeychainStore = KeychainStore(),
        proxyURL: String? = nil
    ) async -> GatewayProbeResult {
        guard let url = modelsURL(from: item.baseURL) else {
            return GatewayProbeResult(
                rowID: item.rowID,
                phase: .failed(short: "地址无效", detail: "Base URL 无效：\(item.baseURL)")
            )
        }
        let key = keychain.apiKey(for: item.gatewayID)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if item.requiresKey && (key?.isEmpty ?? true) {
            return GatewayProbeResult(
                rowID: item.rowID,
                phase: .failed(short: "缺 Key", detail: "未在 macOS Keychain 中找到网关「\(item.name)」的 API Key")
            )
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let session = LocalGatewayProbe.makeSession(
            targetURL: url,
            proxyURL: LocalGatewayProbe.isLoopbackURL(url.absoluteString) ? nil : proxyURL,
            timeout: timeout
        )
        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = Int(max(0, Date().timeIntervalSince(started) * 1000))
            guard let http = response as? HTTPURLResponse else {
                return GatewayProbeResult(
                    rowID: item.rowID,
                    phase: .failed(short: "无响应", detail: "网关未返回 HTTP 响应：\(url.absoluteString)")
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                let hint = http.statusCode == 401 || http.statusCode == 403
                    ? "请检查 Keychain 中的 API Key"
                    : (http.statusCode == 404 ? "请检查 Base URL 路径" : "网关返回错误状态")
                return GatewayProbeResult(
                    rowID: item.rowID,
                    phase: .failed(
                        short: "HTTP \(http.statusCode)",
                        detail: "HTTP \(http.statusCode) \(reason) · \(url.absoluteString) · \(hint)"
                    )
                )
            }
            let models = parseModelIDs(data)
            return GatewayProbeResult(
                rowID: item.rowID,
                phase: .ready(latencyMs: elapsed, models: models)
            )
        } catch {
            return GatewayProbeResult(
                rowID: item.rowID,
                phase: .failed(short: Self.shortError(error), detail: "\(error.localizedDescription) · \(url.absoluteString)")
            )
        }
    }

    /// 归一化 `/models` 探测地址：裸 host 补 `/v1/models`，`/chat/completions` 自动替换。
    static func modelsURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else { return nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/models") {
            comps.path = path
        } else if path.hasSuffix("/chat/completions") {
            comps.path = String(path.dropLast("/chat/completions".count)) + "/models"
        } else if path.isEmpty {
            comps.path = "/v1/models"
        } else {
            comps.path = path + "/models"
        }
        return comps.url
    }

    private static func shortError(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return "网络错误" }
        switch urlError.code {
        case .timedOut: return "超时"
        case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed:
            return "连接失败"
        case .notConnectedToInternet: return "无网络"
        default: return "网络错误"
        }
    }

    private static func parseModelIDs(_ data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let rows = object["data"] as? [[String: Any]] {
            return rows.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
        }
        if let rows = object["models"] as? [[String: Any]] {
            return rows.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }.filter { !$0.isEmpty }
        }
        return []
    }
}

/// 网关行启停与降级顺序偏好（rowID 形如 `local:ollama` / `cfg:<gatewayID>`），持久化到 UserDefaults。
enum GatewayPreferences {
    static let orderKey = "cf.gateway.order"
    static let disabledKey = "cf.gateway.disabled"

    /// 本机内置网关行 ID。
    static func localRowID(_ id: String) -> String { "local:\(id)" }
    /// 已配置兼容网关行 ID。
    static func configuredRowID(_ id: String) -> String { "cfg:\(id)" }

    /// 读取用户持久化的网关行顺序。
    static func order(from defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: orderKey) ?? []
    }

    /// 保存网关行降级顺序。
    static func saveOrder(_ ids: [String], to defaults: UserDefaults = .standard) {
        defaults.set(ids, forKey: orderKey)
    }

    /// 读取已停用网关行集合。
    static func disabledIDs(from defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: disabledKey) ?? [])
    }

    /// 写入单网关行的启停状态。
    static func setDisabled(_ rowID: String, _ disabled: Bool, defaults: UserDefaults = .standard) {
        var ids = disabledIDs(from: defaults)
        if disabled { ids.insert(rowID) } else { ids.remove(rowID) }
        defaults.set(Array(ids).sorted(), forKey: disabledKey)
    }

    /// 判断网关行是否处于启用状态。
    static func isEnabled(_ rowID: String, defaults: UserDefaults = .standard) -> Bool {
        !disabledIDs(from: defaults).contains(rowID)
    }
}
