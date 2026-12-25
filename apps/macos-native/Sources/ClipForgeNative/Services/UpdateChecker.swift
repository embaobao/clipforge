import Foundation

/// 版本检查结果：已是最新 / 有可用更新 / 暂不可用（仅提示，不自动下载或覆盖）。
enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(version: String, url: URL)
    case unavailable(reason: String)
}

/// 轻量版本更新检查：GitHub Releases API，零第三方依赖；纯函数 `compareVersions` 便于单测。
enum UpdateChecker {
    /// 默认检查端点：GitHub Releases API。
    static let defaultEndpoint = "https://api.github.com/repos/embaobao/clipforge/releases/latest"
    /// 用户可配检查端点（`UserDefaults("cf.update.endpoint")`），留空使用默认。
    static let endpointDefaultsKey = "cf.update.endpoint"
    /// 仓库 Release 页面兜底地址。
    static let releasePageURL: URL? = URL(string: "https://github.com/embaobao/clipforge/releases/latest")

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

    /// 解析检查端点：优先用户配置，其次默认 GitHub Releases API。
    static func configuredEndpoint(_ defaults: UserDefaults = .standard) -> String {
        let custom = defaults.string(forKey: endpointDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? defaultEndpoint : custom
    }

    /// 请求最新 Release 并与当前版本比较；网络 / 解析失败返回 `.unavailable`（中文原因），绝不抛错或自动更新。
    static func check(
        currentVersion: String = UpdateChecker.currentVersion,
        endpoint: String? = nil,
        proxyURL: String? = nil,
        timeout: TimeInterval = 10
    ) async -> UpdateCheckResult {
        let rawURL = endpoint ?? configuredEndpoint()
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return .unavailable(reason: "检查地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClipForgeNative", forHTTPHeaderField: "User-Agent")
        let session = LocalGatewayProbe.makeSession(targetURL: url, proxyURL: proxyURL, timeout: timeout)
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let reason = http.statusCode == 404 ? "未找到 Release（HTTP 404）" : "服务返回 HTTP \(http.statusCode)"
                return .unavailable(reason: reason)
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = object["tag_name"] as? String,
                  !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .unavailable(reason: "返回数据缺少版本号")
            }
            let remote = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if compareVersions(remote, currentVersion) == .orderedDescending {
                let link = (object["html_url"] as? String).flatMap { URL(string: $0) } ?? releasePageURL
                guard let link else { return .unavailable(reason: "更新地址无效") }
                return .updateAvailable(version: remote, url: link)
            }
            return .upToDate(current: currentVersion)
        } catch let error as URLError where error.code == .timedOut {
            return .unavailable(reason: "检查超时")
        } catch {
            return .unavailable(reason: "网络不可用")
        }
    }
}
