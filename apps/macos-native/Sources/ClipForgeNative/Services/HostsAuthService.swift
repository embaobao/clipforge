import Foundation
import Darwin

// MARK: - 数据模型（与 Rust `clipforge_core_hosts_dispatch` JSON 字段 camelCase 对齐）

/// Hosts 方案：可本地编辑或从远程 URL 拉取，启用后合入托管区块。
struct HostProfile: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var enabled: Bool
    var kind: String
    var content: String
    var remoteUrl: String?
    var updatedAt: String
    var updatedBy: String
    /// 所属分组名（可选：旧 hosts.json 缺失时解码为 nil，展示为「默认」组）。
    var group: String? = nil

    /// 展示与筛选使用的有效分组名：trim 后为空统一归入「默认」。
    var effectiveGroupName: String {
        let trimmed = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "默认" : trimmed
    }
}

/// Hosts 运行时状态：目标文件属主/可写性、托管区块、方案与备份统计。
struct HostsStatus: Codable, Equatable, Sendable {
    var writable: Bool
    var owner: String
    var targetPath: String
    var managedBlockPresent: Bool
    var profileCount: Int
    var enabledCount: Int
    var backupCount: Int
    var lastAppliedAt: String?
    var activeEntriesCount: Int
}

/// 一次写入前自动生成的 hosts 快照元数据。
struct HostsBackupItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var createdAt: String
    var size: Int
    var lines: Int
    var path: String
}

/// `list` 响应：方案列表、系统 hosts 原文、托管区块预览、状态与告警。
struct HostsListResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var profiles: [HostProfile]
    var systemHosts: String
    var managedBlock: String
    var status: HostsStatus
    var warnings: [String]
    /// Rust 侧按方案汇总的分组摘要（旧结构缺失时为 nil，UI 可本地兜底汇总）。
    var groups: [HostsGroupSummary]?
}

/// `apply` / `preview` 响应：本次合并的变更行数与备份标识。
struct HostsApplyResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var applied: Bool
    var previewOnly: Bool
    var backupId: String?
    var addedLines: Int
    var removedLines: Int
    var warnings: [String]
    var composed: String

    private enum CodingKeys: String, CodingKey {
        case ok, applied, previewOnly, backupId, addedLines, removedLines, warnings, composed
    }

    /// 预览响应不含 `applied` / `previewOnly` / `backupId`，这里给出安全默认值以对齐单源 ABI。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        applied = try container.decodeIfPresent(Bool.self, forKey: .applied) ?? false
        previewOnly = try container.decodeIfPresent(Bool.self, forKey: .previewOnly) ?? false
        backupId = try container.decodeIfPresent(String.self, forKey: .backupId)
        addedLines = try container.decodeIfPresent(Int.self, forKey: .addedLines) ?? 0
        removedLines = try container.decodeIfPresent(Int.self, forKey: .removedLines) ?? 0
        warnings = try container.decodeIfPresent([String].self, forKey: .warnings) ?? []
        composed = try container.decodeIfPresent(String.self, forKey: .composed) ?? ""
    }

    init(
        ok: Bool, applied: Bool, previewOnly: Bool, backupId: String?,
        addedLines: Int, removedLines: Int, warnings: [String], composed: String
    ) {
        self.ok = ok
        self.applied = applied
        self.previewOnly = previewOnly
        self.backupId = backupId
        self.addedLines = addedLines
        self.removedLines = removedLines
        self.warnings = warnings
        self.composed = composed
    }
}

/// `validate` 响应：内容语法校验结果与子句 ERROR / WARNING。
struct HostsValidateResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var valid: Bool
    var errors: [String]
    var warnings: [String]
    var entryCount: Int
}

// MARK: - 授权错误

/// 一次授权 / 撤销流程的中文错误，供设置页直接展示。
enum HostsAuthError: Error, LocalizedError, Equatable, Sendable {
    case cancelled(String)
    case invalidPath(String)
    case commandFailed(String)
    case notWritable(String)

    var errorDescription: String? {
        switch self {
        case .cancelled(let message), .invalidPath(let message),
             .commandFailed(let message), .notWritable(let message):
            return message
        }
    }
}

// MARK: - 本地授权与纯函数辅助

/// macOS 一次授权免密写入服务 + 轻量 Hosts 文本辅助：
/// 单次 `osascript ... with administrator privileges` 将 `/etc/hosts` 改为当前用户可写，
/// 可一键恢复 `root:wheel 644`；所有写入后经 `dscacheutil -flushcache` 热刷新。
enum HostsAuthService {
    /// 0ms 无弹窗检测目标文件属主与当前用户是否可写。
    static func currentOwnerAndWritable(path: String = "/etc/hosts") -> (owner: String, writable: Bool) {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path) else {
            return ("unknown", false)
        }
        let owner = (attrs[.ownerAccountName] as? String) ?? "unknown"
        return (owner, fm.isWritableFile(atPath: path))
    }

    /// 生成「一次授权」提权命令：`chown <uid>:wheel <path> && chmod 644 <path>`；非法路径返回空串。
    static func grantCommand(uid: uid_t = getuid(), path: String = "/etc/hosts") -> String {
        guard let safe = safeHostsPath(path) else { return "" }
        return "chown \(uid):wheel \(safe) && chmod 644 \(safe)"
    }

    /// 生成「撤销授权」提权命令：恢复 `root:wheel 644`；非法路径返回空串。
    static func revokeCommand(path: String = "/etc/hosts") -> String {
        guard let safe = safeHostsPath(path) else { return "" }
        return "chown root:wheel \(safe) && chmod 644 \(safe)"
    }

    /// 弹一次系统密码框授权免密写入；用户取消返回清晰中文错误，不崩溃不静默。
    static func authorizeOnce(path: String = "/etc/hosts") -> Result<Void, HostsAuthError> {
        guard let safe = safeHostsPath(path) else {
            return .failure(.invalidPath("Hosts 目标路径非法，已拒绝授权"))
        }
        let command = "chown \(getuid()):wheel \(safe) && chmod 644 \(safe)"
        switch runPrivileged(command) {
        case .success:
            if currentOwnerAndWritable(path: safe).writable { return .success(()) }
            return .failure(.notWritable("授权命令已执行，但 \(safe) 仍不可写，请检查系统安全策略"))
        case .failure(let error):
            return .failure(error)
        }
    }

    /// 恢复 `root:wheel 644`（撤销免密写入）。
    static func revokeAuthorization(path: String = "/etc/hosts") -> Result<Void, HostsAuthError> {
        guard let safe = safeHostsPath(path) else {
            return .failure(.invalidPath("Hosts 目标路径非法，已拒绝撤销"))
        }
        return runPrivileged("chown root:wheel \(safe) && chmod 644 \(safe)")
    }

    /// 刷新本机 DNS 缓存（免 sudo，`/usr/bin/dscacheutil -flushcache`）。
    @discardableResult
    static func flushDNSCache() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
        process.arguments = ["-flushcache"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// 轻量识别剪贴板文本是否像合法 hosts 片段：至少 1 行 `<IP> <hostname>`，拒绝 URL 与散文。
    static func looksLikeHostsSnippet(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 16_384, !trimmed.contains("://") else { return false }
        var validLines = 0
        var invalidLines = 0
        for rawLine in trimmed.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.count > 300 { return false }
            let body = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? line
            let tokens = body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2, isIPAddress(tokens[0]), tokens.dropFirst().allSatisfy(isHostname) else {
                invalidLines += 1
                continue
            }
            validLines += 1
        }
        return validLines > 0 && invalidLines == 0
    }

    /// 编辑器 `⌘/` 一键注释 / 取消注释；空行原样保留，连续两次可往返。
    static func toggleCommentLines(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let meaningful = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !meaningful.isEmpty else { return text }
        let allCommented = meaningful.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        if allCommented {
            return lines.map { line in
                if line.hasPrefix("# ") { return String(line.dropFirst(2)) }
                if line.hasPrefix("#") { return String(line.dropFirst()) }
                return line
            }.joined(separator: "\n")
        }
        return lines.map { line in
            line.trimmingCharacters(in: .whitespaces).isEmpty ? line : "# " + line
        }.joined(separator: "\n")
    }

    /// 生成可直接复制的 `clipforge-mcp` Hosts 工具说明 / 配置摘要。
    static func mcpConfigSnippet() -> String {
        """
        clipforge-mcp · Hosts 管理工具（与设置页共用同一份 hosts.json 与备份）
        MCP 配置：{ "mcpServers": { "clipforge": { "command": "clipforge-mcp" } } }

        - clipforge.hosts.apply     合并启用方案写入 /etc/hosts（支持 previewOnly）
        - clipforge.hosts.backups   列出回滚快照
        - clipforge.hosts.delete    删除方案
        - clipforge.hosts.list      列出方案、托管区块与授权状态
        - clipforge.hosts.rollback  从快照一键恢复
        - clipforge.hosts.toggle    启停方案并可选立即热应用
        - clipforge.hosts.upsert    新增/编辑本地或远程方案并可选立即热应用

        仅写入 # --- ClipForge Hosts START/END --- 托管区块，写入前自动备份并刷新 DNS。
        """
    }

    // MARK: 私有辅助

    /// 严苛路径白名单：绝对路径、仅安全字符、禁止 `..` 与超长路径。
    private static func safeHostsPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.count <= 512, !path.contains("..") else { return nil }
        guard path.range(of: #"^[A-Za-z0-9_./-]+$"#, options: .regularExpression) != nil else { return nil }
        return path
    }

    /// 用 AppleScript `do shell script ... with administrator privileges` 执行一次提权命令。
    private static func runPrivileged(_ command: String) -> Result<Void, HostsAuthError> {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(.commandFailed("无法启动系统授权弹窗：\(error.localizedDescription)"))
        }
        let errorData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 { return .success(()) }
        let message = String(data: errorData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = message.lowercased()
        if lower.contains("user canceled") || lower.contains("user cancelled")
            || lower.contains("-128") || lower.contains("cancel") {
            return .failure(.cancelled("已取消系统授权，未修改目标文件权限"))
        }
        let detail = message.isEmpty ? "退出码 \(process.terminationStatus)" : message
        return .failure(.commandFailed("授权失败：\(detail)"))
    }

    private static func isIPAddress(_ token: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        let isV4 = token.withCString { inet_pton(AF_INET, $0, &v4) } == 1
        let isV6 = token.withCString { inet_pton(AF_INET6, $0, &v6) } == 1
        return isV4 || isV6
    }

    private static func isHostname(_ token: String) -> Bool {
        var host = token
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.count <= 253, !host.contains("://") else { return false }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            guard !label.isEmpty, label.count <= 63, label.first != "-", label.last != "-" else { return false }
            return label.unicodeScalars.allSatisfy { scalar in
                let v = scalar.value
                return (v >= 48 && v <= 57) || (v >= 65 && v <= 90)
                    || (v >= 97 && v <= 122) || v == 45 || v == 95
            }
        }
    }
}

