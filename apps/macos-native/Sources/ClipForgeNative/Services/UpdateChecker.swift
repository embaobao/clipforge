import Foundation

/// 单个可下载的更新资产描述（来源于静态 `update-manifest.json` 或 GitHub Releases API）。
struct UpdateAsset: Equatable, Codable, Sendable {
    /// 资产文件名（如 `ClipForge-2.0.1-arm64.zip`）。
    let name: String
    /// 目标架构（`arm64` / `x86_64` / `universal` / 空串表示未标注）。
    let arch: String
    /// 资产类型（`zip` / `dmg` / `other`）。
    let kind: String
    /// 资产直链 URL（仅允许 `http` / `https`）。
    let url: URL
    /// 预期文件体积（字节，可选）。
    let size: Int64?
    /// 预期 SHA-256 十六进制摘要（64 位小写，可选）。
    let sha256: String?
}

/// 远端 Release 的完整元数据（版本、说明、发布页与可选更新资产列表）。
struct UpdateRelease: Equatable, Sendable {
    /// 远端版本号（如 `v2.0.1` 或 `2.0.1`）。
    let version: String
    /// 可选构建号（`CFBundleVersion`）。
    let build: String?
    /// ISO8601 发布时间（可选）。
    let publishedAt: String?
    /// 更新说明摘要（可选）。
    let notes: String?
    /// Release 详情页地址（用于兜底打开浏览器）。
    let releaseURL: URL
    /// 可识别的安装/更新资产列表。
    let assets: [UpdateAsset]
    /// 可选 `SHA256SUMS.txt` 下载地址（资产本身缺 `sha256` 时用于 fail-closed 校验）。
    let checksumsURL: URL?

    /// 选择最匹配当前架构的 `.zip` 更新包；仅允许 `http` / `https` 链接。
    func preferredZipAsset(for arch: String = UpdateChecker.currentArch) -> UpdateAsset? {
        let lowerArch = arch.lowercased()
        let zips = assets.filter { asset in
            guard asset.kind.lowercased() == "zip" else { return false }
            let scheme = asset.url.scheme?.lowercased()
            return scheme == "http" || scheme == "https"
        }
        if let exact = zips.first(where: { $0.arch.lowercased() == lowerArch }) {
            return exact
        }
        if let universal = zips.first(where: { $0.arch.lowercased() == "universal" }) {
            return universal
        }
        if let untagged = zips.first(where: { $0.arch.isEmpty }) {
            return untagged
        }
        return nil
    }
}

/// 轻量版本检查结果（保留既有枚举签名，兼容旧调用方与单元测试）。
enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(version: String, url: URL)
    case unavailable(reason: String)
}

/// 完整 Release 检查结果（携带资产列表与 SHA-256 信息，供自动更新器消费）。
enum UpdateReleaseCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(UpdateRelease)
    case unavailable(reason: String)
}

/// 轻量版本更新检查：优先读取静态 `update-manifest.json`（免 GitHub REST API 限流），
/// 失败时回退 GitHub Releases API；零第三方依赖，解析函数全部为纯函数以便单测。
enum UpdateChecker {
    /// 静态更新清单地址（直接走 Releases 资产下载，不消耗 REST API 配额）。
    static let defaultManifestEndpoint = "https://github.com/embaobao/clipforge/releases/latest/download/update-manifest.json"
    /// 默认 API 兜底端点：GitHub Releases API。
    static let defaultEndpoint = "https://api.github.com/repos/embaobao/clipforge/releases/latest"
    /// 用户可配检查端点（`UserDefaults("cf.update.endpoint")`），留空按默认顺序检查。
    static let endpointDefaultsKey = "cf.update.endpoint"
    /// 仓库 Release 页面兜底地址。
    static let releasePageURL: URL? = URL(string: "https://github.com/embaobao/clipforge/releases/latest")

    /// 当前运行二进制的目标架构名。
    static var currentArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    /// 当前 App 版本（`CFBundleShortVersionString`；裸二进制单测回退 `2.0`）。
    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.0"
    }

    /// 语义版本比较：忽略前缀 `v`，按 `.` 分段数值比较，缺位补 0（`2.0 == 2.0.0`，`v2.0.1 > 2.0.0`）。
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = versionComponents(lhs)
        let right = versionComponents(rhs)
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    /// 解析版本号为整数数组：剥离 `v` 前缀与 `-beta` / `+build` 后缀，非数字段按 0 处理。
    private static func versionComponents(_ raw: String) -> [Int] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let core = text.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? text
        return core.split(separator: ".").map { part in
            let digits = part.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
    }

    /// 解析默认单端点（兼容旧调用方）。
    static func configuredEndpoint(_ defaults: UserDefaults = .standard) -> String {
        configuredEndpoints(defaults).first ?? defaultManifestEndpoint
    }

    /// 解析检查端点列表：若用户显式配置 `cf.update.endpoint` 则仅用该地址（便于本地回环测试），
    /// 否则优先静态 `update-manifest.json`，失败回退 GitHub Releases API。
    static func configuredEndpoints(_ defaults: UserDefaults = .standard) -> [String] {
        let custom = defaults.string(forKey: endpointDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !custom.isEmpty { return [custom] }
        return [defaultManifestEndpoint, defaultEndpoint]
    }

    /// 规范化 SHA-256 摘要：剥离可选 `sha256:` 前缀、去空白转小写，并校验恰好 64 位十六进制字符。
    static func normalizeSHA256(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        if value.hasPrefix("sha256:") {
            value.removeFirst("sha256:".count)
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard value.count == 64,
              value.unicodeScalars.allSatisfy({
                  (48...57).contains($0.value) || (97...102).contains($0.value)
              }) else {
            return nil
        }
        return value
    }

    /// 从 `SHA256SUMS.txt` 文本中按精确 basename 查找对应资产的 64 位 SHA-256 摘要。
    static func parseSHA256SUMS(text: String, assetName: String) -> String? {
        let target = URL(fileURLWithPath: assetName).lastPathComponent
        guard !target.isEmpty else { return nil }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2,
                  let digest = normalizeSHA256(String(parts[0])) else { continue }
            var fileField = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if fileField.hasPrefix("*") {
                fileField.removeFirst()
                fileField = fileField.trimmingCharacters(in: .whitespaces)
            }
            let baseName = URL(fileURLWithPath: fileField).lastPathComponent
            if baseName == target {
                return digest
            }
        }
        return nil
    }

    /// 解析静态 `update-manifest.json` 数据为 `UpdateRelease`；缺少版本号或合法 URL 返回 nil。
    static func parseManifest(data: Data) -> UpdateRelease? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawVersion = object["version"] as? String else { return nil }
        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return nil }
        let releaseURL = (object["releaseURL"] as? String)
            .flatMap { validatedHTTPURL($0) }
            ?? releasePageURL
        guard let releaseURL else { return nil }
        let rawAssets = object["assets"] as? [[String: Any]] ?? []
        var assets: [UpdateAsset] = []
        var checksumsURL = (object["checksumsURL"] as? String).flatMap { validatedHTTPURL($0) }
        for item in rawAssets {
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  let urlString = item["url"] as? String,
                  let url = validatedHTTPURL(urlString) else { continue }
            if name.uppercased() == "SHA256SUMS.TXT", checksumsURL == nil {
                checksumsURL = url
                continue
            }
            let kind = (item["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                ?? inferKind(from: name)
            let arch = (item["arch"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                ?? inferArch(from: name)
            let size = (item["size"] as? NSNumber)?.int64Value
            let sha256 = normalizeSHA256(item["sha256"] as? String)
            assets.append(UpdateAsset(name: name, arch: arch, kind: kind, url: url, size: size, sha256: sha256))
        }
        return UpdateRelease(
            version: version,
            build: (object["build"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: (object["publishedAt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: (object["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            releaseURL: releaseURL,
            assets: assets,
            checksumsURL: checksumsURL
        )
    }

    /// 解析 GitHub Releases API JSON；支持新版 `digest: "sha256:<hex>"` 并自动识别 `SHA256SUMS.txt`。
    static func parseGitHubRelease(data: Data) -> UpdateRelease? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTag = object["tag_name"] as? String else { return nil }
        let version = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return nil }
        let releaseURL = (object["html_url"] as? String)
            .flatMap { validatedHTTPURL($0) }
            ?? releasePageURL
        guard let releaseURL else { return nil }
        let rawAssets = object["assets"] as? [[String: Any]] ?? []
        var assets: [UpdateAsset] = []
        var checksumsURL: URL?
        for item in rawAssets {
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  let urlString = item["browser_download_url"] as? String,
                  let url = validatedHTTPURL(urlString) else { continue }
            if name.uppercased() == "SHA256SUMS.TXT" {
                checksumsURL = url
                continue
            }
            let kind = inferKind(from: name)
            guard kind == "zip" || kind == "dmg" else { continue }
            let arch = inferArch(from: name)
            let size = (item["size"] as? NSNumber)?.int64Value
            let sha256 = normalizeSHA256(item["digest"] as? String)
            assets.append(UpdateAsset(name: name, arch: arch, kind: kind, url: url, size: size, sha256: sha256))
        }
        return UpdateRelease(
            version: version,
            build: nil,
            publishedAt: (object["published_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: (object["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            releaseURL: releaseURL,
            assets: assets,
            checksumsURL: checksumsURL
        )
    }

    /// 完整检查最新 Release：优先静态清单，失败自动回退下一个端点；仅返回可用更新或明确中文错误。
    static func checkRelease(
        currentVersion: String = UpdateChecker.currentVersion,
        endpoint: String? = nil,
        proxyURL: String? = nil,
        timeout: TimeInterval = 10
    ) async -> UpdateReleaseCheckResult {
        let candidates: [String]
        if let endpoint, !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates = [endpoint.trimmingCharacters(in: .whitespacesAndNewlines)]
        } else {
            candidates = configuredEndpoints()
        }
        var lastError = "暂不可用"
        for rawURL in candidates {
            switch await fetchRelease(from: rawURL, proxyURL: proxyURL, timeout: timeout) {
            case .success(let release):
                if compareVersions(release.version, currentVersion) == .orderedDescending {
                    return .updateAvailable(release)
                }
                return .upToDate(current: currentVersion)
            case .failure(let reason):
                lastError = reason.message
            }
        }
        return .unavailable(reason: lastError)
    }

    /// 兼容旧版轻量检查接口：转发至 `checkRelease` 并映射为 `UpdateCheckResult`。
    static func check(
        currentVersion: String = UpdateChecker.currentVersion,
        endpoint: String? = nil,
        proxyURL: String? = nil,
        timeout: TimeInterval = 10
    ) async -> UpdateCheckResult {
        let result = await checkRelease(
            currentVersion: currentVersion,
            endpoint: endpoint,
            proxyURL: proxyURL,
            timeout: timeout
        )
        switch result {
        case .upToDate(let current):
            return .upToDate(current: current)
        case .updateAvailable(let release):
            return .updateAvailable(version: release.version, url: release.releaseURL)
        case .unavailable(let reason):
            return .unavailable(reason: reason)
        }
    }

    private struct FetchReason: Error {
        let message: String
    }

    private static func fetchRelease(
        from rawURL: String,
        proxyURL: String?,
        timeout: TimeInterval
    ) async -> Result<UpdateRelease, FetchReason> {
        guard let url = validatedHTTPURL(rawURL) else {
            return .failure(FetchReason(message: "检查地址无效"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        let isGitHubAPI = url.host?.lowercased() == "api.github.com"
        request.setValue(isGitHubAPI ? "application/vnd.github+json" : "application/json", forHTTPHeaderField: "Accept")
        request.setValue("ClipForgeNative", forHTTPHeaderField: "User-Agent")
        let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: timeout)
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                if http.statusCode == 404 {
                    return .failure(FetchReason(message: "未找到 Release（HTTP 404）"))
                }
                if http.statusCode == 403 {
                    let bodyText = String(data: data, encoding: .utf8)?.lowercased() ?? ""
                    if bodyText.contains("rate limit") || isGitHubAPI {
                        return .failure(FetchReason(message: "GitHub API 限流（HTTP 403）"))
                    }
                }
                return .failure(FetchReason(message: "服务返回 HTTP \(http.statusCode)"))
            }
            if let release = parseManifest(data: data) ?? parseGitHubRelease(data: data) {
                return .success(release)
            }
            return .failure(FetchReason(message: "返回数据缺少版本号"))
        } catch let error as URLError where error.code == .timedOut {
            return .failure(FetchReason(message: "检查超时"))
        } catch {
            return .failure(FetchReason(message: "网络不可用"))
        }
    }

    private static func validatedHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private static func inferKind(from name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".zip") { return "zip" }
        if lower.hasSuffix(".dmg") { return "dmg" }
        return "other"
    }

    private static func inferArch(from name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("universal") { return "universal" }
        if lower.contains("arm64") || lower.contains("aarch64") { return "arm64" }
        if lower.contains("x86_64") || lower.contains("x64") || lower.contains("amd64") { return "x86_64" }
        return ""
    }
}
