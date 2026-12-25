import Foundation

/// 单个本机模型网关探测结果（Ollama / LM Studio / Magpie）。
struct LocalGatewayStatus: Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    let baseURL: String
    var online: Bool
    var model: String
    var models: [String]
    var latencyMs: Int?
}

/// 本机 OpenAI 兼容网关探测：GET `{base}/models`，回环请求强制直连（清空代理字典防劫持），
/// 远端网关可显式走 `proxyURL`；回环 URL 校验防 SSRF。
enum LocalGatewayProbe {
    /// 核心不可用时的兜底清单（与 Rust `default_local_gateways` 一致）。
    static let fallbackSpecs: [LocalGatewaySpecModel] = [
        LocalGatewaySpecModel(id: "ollama", label: "Ollama", baseUrl: "http://127.0.0.1:11434/v1", defaultKeyHint: ""),
        LocalGatewaySpecModel(id: "lmstudio", label: "LM Studio", baseUrl: "http://127.0.0.1:1234/v1", defaultKeyHint: ""),
        LocalGatewaySpecModel(id: "magpie", label: "Magpie", baseUrl: "http://127.0.0.1:3425/v1", defaultKeyHint: "magpie")
    ]

    /// 共享直连会话：显式空代理字典，2.5s 超时，避免系统代理劫持 127.0.0.1。
    private static let directSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 2.5
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// 严格判断 URL 是否仅指向本机回环（仅 http/https、字面 localhost / 127.0.0.1 / [::1]、禁止 userinfo）。
    static func isLoopbackURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              comps.user == nil, comps.password == nil, let host = comps.host else { return false }
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return lower == "localhost" || lower == "127.0.0.1" || lower == "::1"
    }

    /// 为目标 URL 构建会话：回环永远直连；远端且配置了合法 proxyURL 时走代理。
    static func makeSession(targetURL: URL, proxyURL: String?, timeout: TimeInterval = 2.5) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let isLoopback = isLoopbackURL(targetURL.absoluteString)
        if isLoopback || proxyURL == nil {
            config.connectionProxyDictionary = [:]
        } else if let proxy = parseProxy(proxyURL) {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": proxy.host, "HTTPPort": proxy.port,
                "HTTPSEnable": 1, "HTTPSProxy": proxy.host, "HTTPSPort": proxy.port
            ]
        } else {
            config.connectionProxyDictionary = [:]
        }
        return URLSession(configuration: config)
    }

    /// 读取核心内置本地网关清单，核心异常时回退静态清单。
    static func specs() -> [LocalGatewaySpecModel] {
        if let list = try? RustCoreClient.shared.localGateways(), !list.isEmpty { return list }
        return fallbackSpecs
    }

    /// 并行探测全部本机网关；始终对回环地址免代理直连。
    static func probeAll(proxyURL: String? = nil) async -> [LocalGatewayStatus] {
        let list = specs()
        return await withTaskGroup(of: LocalGatewayStatus.self) { group in
            for spec in list {
                group.addTask { await probe(spec: spec, proxyURL: proxyURL) }
            }
            var results: [LocalGatewayStatus] = []
            for await item in group { results.append(item) }
            let order = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, $0) })
            return results.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        }
    }

    /// 探测单个本地网关：GET `{base}/models`，返回在线态、首个模型与耗时。
    static func probe(spec: LocalGatewaySpecModel, proxyURL: String? = nil) async -> LocalGatewayStatus {
        var status = LocalGatewayStatus(
            id: spec.id, label: spec.label, baseURL: spec.baseUrl,
            online: false, model: "", models: [], latencyMs: nil
        )
        guard let base = URL(string: spec.baseUrl) else { return status }
        let modelsURL = base.appendingPathComponent("models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 2.5
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = isLoopbackURL(base.absoluteString) ? directSession : makeSession(targetURL: base, proxyURL: proxyURL)
        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return status }
            let ids = parseModelIDs(data)
            status.online = true
            status.models = ids
            status.model = ids.first ?? defaultModel(for: spec.id)
            status.latencyMs = Int(max(0, Date().timeIntervalSince(started) * 1000))
        } catch {
            return status
        }
        return status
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

    private static func defaultModel(for id: String) -> String {
        switch id {
        case "ollama": return "qwen3:8b"
        case "lmstudio": return "local-model"
        case "magpie": return "magpie"
        default: return "local-model"
        }
    }

    private static func parseProxy(_ raw: String?) -> (host: String, port: Int)? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let comps = URLComponents(string: raw), let host = comps.host, !host.isEmpty else { return nil }
        let port = comps.port ?? (comps.scheme?.lowercased() == "https" ? 443 : 80)
        return (host, port)
    }
}

/// 推荐的本机小模型（仅模型名与拉取命令，绝不把 GB 级权重打包进 App）。
struct RecommendedLocalModel: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let sizeHint: String
    let note: String

    /// 生成 `ollama pull` 命令；配置了代理时前置 `HTTPS_PROXY=...` 前缀。
    func pullCommand(proxy: String? = nil) -> String {
        let trimmed = proxy?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = "ollama pull \(id)"
        return trimmed.isEmpty ? base : "HTTPS_PROXY=\(trimmed) \(base)"
    }
}

/// 推荐小模型目录：覆盖轻量翻译 / 日常改写，全部由用户在本机按需拉取。
enum LocalModelCatalog {
    /// 推荐列表（只含模型名与体积提示，权重由 `ollama pull` 自行下载）。
    static let recommended: [RecommendedLocalModel] = [
        RecommendedLocalModel(id: "qwen3:1.7b", title: "Qwen3 1.7B", sizeHint: "≈1.4 GB", note: "最快，适合短句翻译与润色"),
        RecommendedLocalModel(id: "qwen3:4b", title: "Qwen3 4B", sizeHint: "≈2.6 GB", note: "速度与质量均衡，推荐默认"),
        RecommendedLocalModel(id: "gemma3:4b", title: "Gemma 3 4B", sizeHint: "≈3.3 GB", note: "多语种与长句表达更自然")
    ]

    /// 生成一键拉取诊断脚本：先检查 ollama 是否可用，逐条执行带可选 `HTTPS_PROXY=` 前缀的 pull，
    /// 最后用 `ollama list` 校验已安装模型；仅输出命令文本，绝不自动执行或打包权重。
    static func pullScript(proxy: String? = nil) -> String {
        var lines = [
            "#!/usr/bin/env bash",
            "set -e",
            "",
            "# 1. 检查 ollama 是否可用",
            "command -v ollama >/dev/null 2>&1 || { echo \"未找到 ollama，请先安装：https://ollama.com\"; exit 1; }",
            "",
            "# 2. 按需拉取推荐小模型（权重不随 App 打包）"
        ]
        for item in recommended {
            lines.append(item.pullCommand(proxy: proxy))
        }
        lines += [
            "",
            "# 3. 校验已安装模型列表",
            "ollama list"
        ]
        return lines.joined(separator: "\n")
    }
}
