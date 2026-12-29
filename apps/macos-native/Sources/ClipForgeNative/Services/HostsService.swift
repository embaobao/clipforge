import Foundation
import CClipForgeCore

/// Hosts 操作的路径与来源覆盖项：字段对应 Rust `HostPaths::from_request` 的 `storePath/targetPath/backupDir/logDir`
/// 与 `actor`；默认全 nil 走 Rust 标准路径，单测 / 沙箱用临时目录隔离，绝不触碰真实 `/etc/hosts`。
struct HostsOptions: Equatable, Sendable {
    var storePath: String?
    var targetPath: String?
    var backupDir: String?
    var logDir: String?
    var actor: String?

    init(
        storePath: String? = nil, targetPath: String? = nil, backupDir: String? = nil,
        logDir: String? = nil, actor: String? = nil
    ) {
        self.storePath = storePath
        self.targetPath = targetPath
        self.backupDir = backupDir
        self.logDir = logDir
        self.actor = actor
    }

    /// 仅把非 nil 字段写入请求 JSON。
    var fields: [String: Any] {
        var out: [String: Any] = [:]
        if let storePath { out["storePath"] = storePath }
        if let targetPath { out["targetPath"] = targetPath }
        if let backupDir { out["backupDir"] = backupDir }
        if let logDir { out["logDir"] = logDir }
        if let actor { out["actor"] = actor }
        return out
    }
}

/// 分组摘要：与 Rust `HostGroupSummary`（camelCase）对齐，供 UI 折叠分组与整组开关使用。
struct HostsGroupSummary: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var profileCount: Int
    var enabledCount: Int
    var allEnabled: Bool
    var id: String { name }
}

/// 写操作（upsert / toggle / delete）响应：`applied` 仅当请求 `apply: true` 时由 Rust 返回布尔值；
/// `delete` 成功时 `deleted` 恒为 `true`。
struct HostsMutationResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var applied: Bool?
    var deleted: Bool?
    var profile: HostProfile?
    var profiles: [HostProfile]?
    var warnings: [String]?
    /// 按组 toggle 时返回的分组名与受影响方案 id 列表（Rust 分组扩展字段，可缺省）。
    var group: String?
    var affectedIds: [String]?
    var groups: [HostsGroupSummary]?
}

/// `preview` 响应：不写盘，仅返回合并文本、托管区块、增删行数与告警。
struct HostsPreviewResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var composed: String
    var managedBlock: String
    var addedLines: Int
    var removedLines: Int
    var warnings: [String]
}

/// `rollback` 响应：被恢复快照标识与写回前自动生成的保护快照标识。
struct HostsRollbackResponse: Codable, Equatable, Sendable {
    var ok: Bool
    var restoredBackupId: String
    var safetyBackupId: String?
}

/// 统一封装 `clipforge_core_hosts_dispatch` 的 10 个动作（请求键 `action` 与 `hosts.rs::dispatch` 逐项对齐）；
/// apply / upsert / toggle / delete（apply 为真且 `applied == true`）与 rollback 成功后自动刷新 DNS 缓存。
enum HostsService {
    private struct StatusEnvelope: Decodable {
        let ok: Bool
        let status: HostsStatus?
        let writable: Bool?
        let owner: String?
        let targetPath: String?
        let managedBlockPresent: Bool?
        let profileCount: Int?
        let enabledCount: Int?
        let backupCount: Int?
        let lastAppliedAt: String?
        let activeEntriesCount: Int?

        var resolved: HostsStatus? {
            if let status { return status }
            guard let writable, let owner, let targetPath, let managedBlockPresent,
                  let profileCount, let enabledCount, let backupCount, let activeEntriesCount else {
                return nil
            }
            return HostsStatus(
                writable: writable, owner: owner, targetPath: targetPath,
                managedBlockPresent: managedBlockPresent, profileCount: profileCount,
                enabledCount: enabledCount, backupCount: backupCount,
                lastAppliedAt: lastAppliedAt, activeEntriesCount: activeEntriesCount
            )
        }
    }
    private struct BackupsEnvelope: Decodable { let ok: Bool; let backups: [HostsBackupItem] }

    /// 读取授权与运行时状态（Rust 返回扁平字段，非嵌套 `status`）。
    static func status(options: HostsOptions = HostsOptions()) throws -> HostsStatus {
        let envelope: StatusEnvelope = try invoke(["action": "status"], options: options, as: StatusEnvelope.self)
        guard let status = envelope.resolved else {
            throw RustCoreError.decoding("status 响应缺少字段")
        }
        return status
    }

    /// 列出方案、分组摘要、系统 hosts 原文、托管区块、状态与告警；`group` 非空时仅返回该组方案。
    static func list(group: String? = nil, options: HostsOptions = HostsOptions()) throws -> HostsListResponse {
        var payload: [String: Any] = ["action": "list"]
        if let group { payload["group"] = group }
        return try invoke(payload, options: options, as: HostsListResponse.self)
    }

    /// 新增或更新方案；`apply` 为真时立即热应用并在成功后刷新 DNS。
    @discardableResult
    static func upsert(
        _ profile: HostProfile, apply: Bool = false, options: HostsOptions = HostsOptions()
    ) throws -> HostsMutationResponse {
        let payload: [String: Any] = [
            "action": "upsert", "profile": profilePayload(profile), "apply": apply
        ]
        let response: HostsMutationResponse = try invoke(payload, options: options, as: HostsMutationResponse.self)
        if apply, response.applied == true { _ = HostsAuthService.flushDNSCache() }
        return response
    }

    /// 启停方案；默认立即热应用并在成功后刷新 DNS。
    @discardableResult
    static func toggle(
        id: String, enabled: Bool, apply: Bool = true, options: HostsOptions = HostsOptions()
    ) throws -> HostsMutationResponse {
        let payload: [String: Any] = [
            "action": "toggle", "id": id, "enabled": enabled, "apply": apply
        ]
        let response: HostsMutationResponse = try invoke(payload, options: options, as: HostsMutationResponse.self)
        if apply, response.applied == true { _ = HostsAuthService.flushDNSCache() }
        return response
    }

    /// 整组开关方案：`enabled` 为 nil 时由 Rust 按「全开则全关、否则全开」翻转；默认热应用并刷新 DNS。
    @discardableResult
    static func toggleGroup(
        name: String, enabled: Bool? = nil, apply: Bool = true, options: HostsOptions = HostsOptions()
    ) throws -> HostsMutationResponse {
        var payload: [String: Any] = ["action": "toggle", "group": name, "apply": apply]
        if let enabled { payload["enabled"] = enabled }
        let response: HostsMutationResponse = try invoke(payload, options: options, as: HostsMutationResponse.self)
        if apply, response.applied == true { _ = HostsAuthService.flushDNSCache() }
        return response
    }

    /// 删除方案；返回 Rust 明确的 `deleted == true` 确认，`apply` 为真时同步热应用并刷新 DNS。
    @discardableResult
    static func delete(
        id: String, apply: Bool = false, options: HostsOptions = HostsOptions()
    ) throws -> Bool {
        let payload: [String: Any] = ["action": "delete", "id": id, "apply": apply]
        let response: HostsMutationResponse = try invoke(payload, options: options, as: HostsMutationResponse.self)
        if apply, response.applied == true { _ = HostsAuthService.flushDNSCache() }
        return response.deleted == true
    }

    /// 仅预览当前启用方案的合并结果，不写入目标 hosts。
    static func preview(options: HostsOptions = HostsOptions()) throws -> HostsPreviewResponse {
        try invoke(["action": "preview"], options: options, as: HostsPreviewResponse.self)
    }

    /// 应用全部启用方案；`previewOnly` 为真时只计算不写盘。写入成功后自动刷新 DNS。
    static func apply(
        previewOnly: Bool = false, options: HostsOptions = HostsOptions()
    ) throws -> HostsApplyResponse {
        let response: HostsApplyResponse = try invoke(
            ["action": "apply", "previewOnly": previewOnly], options: options, as: HostsApplyResponse.self
        )
        if !previewOnly, response.applied { _ = HostsAuthService.flushDNSCache() }
        return response
    }

    /// 列出可回滚的自动快照（按 id 倒序，最新在前）。
    static func backups(options: HostsOptions = HostsOptions()) throws -> [HostsBackupItem] {
        let envelope: BackupsEnvelope = try invoke(["action": "backups"], options: options, as: BackupsEnvelope.self)
        return envelope.backups
    }

    /// 从指定快照一键恢复（`backupId` 可省略 `.hosts` 后缀）；成功后自动刷新 DNS。
    @discardableResult
    static func rollback(
        id: String, options: HostsOptions = HostsOptions()
    ) throws -> HostsRollbackResponse {
        let response: HostsRollbackResponse = try invoke(
            ["action": "rollback", "backupId": id], options: options, as: HostsRollbackResponse.self
        )
        _ = HostsAuthService.flushDNSCache()
        return response
    }

    /// 校验 hosts 片段语法并返回错误 / 告警与有效条目数。
    static func validate(
        content: String, options: HostsOptions = HostsOptions()
    ) throws -> HostsValidateResponse {
        try invoke(
            ["action": "validate", "content": content], options: options, as: HostsValidateResponse.self
        )
    }

    /// 默认方案库 `hosts.json` 路径（与 Rust `default_hosts_store_path` 对齐），供窗口监听 Agent 外部修改。
    static var defaultStorePath: String {
        if let override = ProcessInfo.processInfo.environment["CLIPFORGE_NATIVE_HOSTS_STORE"], !override.isEmpty {
            return override
        }
        return NSHomeDirectory() + "/Library/Application Support/ClipForgeNative/hosts.json"
    }

    // MARK: 私有编解码

    private static func profilePayload(_ profile: HostProfile) -> [String: Any] {
        var payload: [String: Any] = [
            "id": profile.id,
            "title": profile.title,
            "enabled": profile.enabled,
            "kind": profile.kind,
            "content": profile.content,
            "updatedAt": profile.updatedAt,
            "updatedBy": profile.updatedBy,
            // 始终携带 group（空串表示清空回「默认」组），显式编辑时才能把人机分组对齐。
            "group": profile.group ?? ""
        ]
        if let remoteUrl = profile.remoteUrl { payload["remoteUrl"] = remoteUrl }
        return payload
    }

    /// 序列化请求 JSON → 单源 C ABI → 立即释放堆字符串 → 强类型解码。
    private static func invoke<T: Decodable>(
        _ payload: [String: Any], options: HostsOptions = HostsOptions(), as type: T.Type
    ) throws -> T {
        var body = payload
        for (key, value) in options.fields { body[key] = value }
        let data = try JSONSerialization.data(withJSONObject: body, options: [])
        guard let json = String(data: data, encoding: .utf8) else {
            throw RustCoreError.invalidEncoding
        }
        let ptr = json.withCString { clipforge_core_hosts_dispatch($0) }
        defer { clipforge_core_string_free(ptr) }
        return try RustCoreClient.decode(ptr, as: type)
    }
}
