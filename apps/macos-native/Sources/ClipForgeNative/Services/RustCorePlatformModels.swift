import Foundation

// MARK: - 平台能力强类型响应（camelCase 对齐 Rust C ABI）

/// 回收站列表响应：`{ok, total, clips}`。
struct ClipsTrashListResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let total: Int
    let clips: [NativeClip]
}

/// 回收站恢复响应：`{ok, restored}`。
struct ClipsRestoreResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let restored: Bool
}

/// 清空回收站响应：`{ok, purged}`。
struct ClipsPurgeResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let purged: Int
}

/// 超额与过期清理响应：`{ok, softDeleted, hardDeleted}`。
struct ClipsCleanupResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let softDeleted: Int
    let hardDeleted: Int
}

/// 导出 JSON 响应：`{ok, json, path, count}`。
struct ClipsExportResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let json: String
    let path: String
    let count: Int
}

/// 导入 JSON 响应：`{ok, imported, skipped}`。
struct ClipsImportResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let imported: Int
    let skipped: Int
}

/// 备份响应：`{ok, path, kept, pruned}`。
struct ClipsBackupResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let path: String
    let kept: Int
    let pruned: Int
}

/// 内置本地网关描述（对齐 Rust `LocalGatewaySpec`）。
struct LocalGatewaySpecModel: Decodable, Equatable, Sendable {
    let id: String
    let label: String
    let baseUrl: String
    let defaultKeyHint: String
}

/// 回环 URL 校验响应：`{ok, loopback, url}`。
struct IsLoopbackResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let loopback: Bool
    let url: String
}

/// 翻译准备响应（对齐 `clipforge_core_translate_prepare`）。
struct TranslatePrepareResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let skip: Bool
    let skipReason: String?
    let masked: String?
    let placeholders: [String]?
    let wrapped: String?
    let cacheKey: String?
    let cacheHit: Bool?
    let cachedResult: String?
    let cacheError: String?
    let model: String
    let targetLang: String
}

/// 翻译收尾响应（对齐 `clipforge_core_translate_finish`）。
struct TranslateFinishResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let text: String
    let valid: Bool
    let strippedRefusal: Bool
    let refusal: Bool
    let missingPlaceholders: [String]
    let cacheKey: String
    let cached: Bool
    let cacheError: String?
    let model: String
    let targetLang: String
}

/// 单条审计日志（camelCase 对齐 Rust `AuditEntry`，只含脱敏元数据）。
struct AuditEntryModel: Decodable, Equatable, Sendable {
    let tsMs: Int64
    let plugin: String
    let action: String
    let engine: String
    let status: String
    let durationMs: UInt64
    let cacheHit: Bool
    let errorCode: String?
    let detail: String?
}

/// 审计统计（p50 / p95 仅统计非缓存命中的正耗时）。
struct AuditStatsModel: Decodable, Equatable, Sendable {
    let total: Int
    let errors: Int
    let cacheHits: Int
    let p50Ms: UInt64
    let p95Ms: UInt64
    let byPlugin: [String: Int]
    let byEngine: [String: Int]
}

/// 追加审计日志响应：`{ok, path}`。
struct LogAppendResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let path: String
}

/// 最近审计日志响应：`{ok, entries, stats, count}`。
struct LogRecentResult: Decodable, Equatable, Sendable {
    let ok: Bool
    let entries: [AuditEntryModel]
    let stats: AuditStatsModel
    let count: Int
}

/// 能力插件体检单项。
struct PluginDoctorItemModel: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: String
    let title: String
    let version: String
    let enabled: Bool
    let requiresPermission: Bool
    let permissionHint: String
    let configuredGateways: Int
    let mcpToolCount: Int
    let status: String
}

/// 能力插件体检汇总报告。
struct PluginDoctorReportModel: Decodable, Equatable, Sendable {
    let ok: Bool
    let total: Int
    let enabledCount: Int
    let needsPermission: Int
    let configuredGateways: Int
    let localGateways: Int
    let mcpToolTotal: Int
    let plugins: [PluginDoctorItemModel]
}

/// 能力插件规格（默认清单）。
struct CapabilityPluginSpecModel: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: String
    let title: String
    let version: String
    let description: String
    let defaultEnabled: Bool
    let requiresPermission: Bool
    let mcpTools: [String]
}

struct LocalGatewaysResponse: Decodable { let ok: Bool; let gateways: [LocalGatewaySpecModel] }
struct PluginsListResponse: Decodable { let ok: Bool; let plugins: [CapabilityPluginSpecModel] }
