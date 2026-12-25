import Foundation
import CClipForgeCore

private struct URLInput: Encodable { let url: String }
private struct TrashListInput: Encodable { let dbPath: String?; let limit: Int?; let offset: Int? }
private struct DBIDInput: Encodable { let dbPath: String?; let id: String }
private struct DBOnlyInput: Encodable { let dbPath: String? }
private struct CleanupInput: Encodable { let dbPath: String?; let maxItems: Int?; let retentionDays: Int? }
private struct ExportInput: Encodable { let dbPath: String?; let outputPath: String? }
private struct ImportInput: Encodable { let dbPath: String?; let json: String }
private struct BackupInput: Encodable { let dbPath: String?; let backupDir: String?; let keepCount: Int? }
private struct TranslatePrepareInput: Encodable {
    let text: String; let targetLang: String; let model: String
    let translateCodeComments: Bool; let cacheTtlDays: Int; let cacheDbPath: String; let useCache: Bool
}
private struct TranslateFinishInput: Encodable {
    let translated: String; let original: String; let placeholders: [String]
    let model: String; let targetLang: String; let cacheKey: String?
    let cacheDbPath: String; let writeCache: Bool
}
private struct AuditEntryInput: Encodable {
    let plugin: String; let action: String; let engine: String; let status: String
    let durationMs: UInt64; let cacheHit: Bool; let errorCode: String?; let detail: String?
}
private struct LogAppendInput: Encodable { let logDir: String?; let entry: AuditEntryInput }
private struct LogRecentInput: Encodable { let logDir: String?; let limit: Int?; let plugin: String? }
private struct ConfigPathInput: Encodable { let path: String? }

/// 平台能力 C ABI 封装：回收站 / 备份 / 导入导出 / 翻译管线 / 审计日志 / 插件体检（共 15 个符号）。
extension RustCoreClient {
    // MARK: - 回收站与存储维护

    /// 列出回收站条目（按删除时间倒序）。
    func clipsTrashList(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        limit: Int = 100,
        offset: Int = 0
    ) throws -> ClipsTrashListResult {
        try invokePlatform(TrashListInput(dbPath: dbPath, limit: limit, offset: offset)) {
            clipforge_core_clips_trash_list($0)
        }
    }

    /// 从回收站恢复指定条目。
    func clipsRestore(dbPath: String? = RustCoreClient.defaultClipsDBPath, id: String) throws -> ClipsRestoreResult {
        try invokePlatform(DBIDInput(dbPath: dbPath, id: id)) { clipforge_core_clips_restore($0) }
    }

    /// 清空回收站（仅硬删非收藏条目，收藏永久豁免）。
    func clipsEmptyTrash(dbPath: String? = RustCoreClient.defaultClipsDBPath) throws -> ClipsPurgeResult {
        try invokePlatform(DBOnlyInput(dbPath: dbPath)) { clipforge_core_clips_empty_trash($0) }
    }

    /// 清理超额与过期条目。
    func clipsCleanup(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        maxItems: Int? = nil,
        retentionDays: Int? = nil
    ) throws -> ClipsCleanupResult {
        try invokePlatform(CleanupInput(dbPath: dbPath, maxItems: maxItems, retentionDays: retentionDays)) {
            clipforge_core_clips_cleanup($0)
        }
    }

    /// 导出全部未删除条目 JSON；`outputPath` 非空时同时原子落盘。
    func clipsExportJSON(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        outputPath: String? = nil
    ) throws -> ClipsExportResult {
        try invokePlatform(ExportInput(dbPath: dbPath, outputPath: outputPath)) {
            clipforge_core_clips_export_json($0)
        }
    }

    /// 按内容哈希去重幂等导入条目 JSON。
    func clipsImportJSON(dbPath: String? = RustCoreClient.defaultClipsDBPath, json: String) throws -> ClipsImportResult {
        try invokePlatform(ImportInput(dbPath: dbPath, json: json)) {
            clipforge_core_clips_import_json($0)
        }
    }

    /// 生成每日 SQLite 备份并轮转保留最新 `keepCount` 份。
    func clipsBackup(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        backupDir: String? = nil,
        keepCount: Int? = nil
    ) throws -> ClipsBackupResult {
        try invokePlatform(BackupInput(dbPath: dbPath, backupDir: backupDir, keepCount: keepCount)) {
            clipforge_core_clips_backup($0)
        }
    }

    // MARK: - 本地网关 / 回环校验 / 翻译管线

    /// 读取核心内置的本地网关清单（Ollama / LM Studio / Magpie）。
    func localGateways() throws -> [LocalGatewaySpecModel] {
        let ptr = clipforge_core_local_gateways()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: LocalGatewaysResponse.self).gateways
    }

    /// 判断 URL 是否仅指向本机回环地址（防 SSRF）。
    func isLoopbackURL(_ url: String) throws -> Bool {
        let result: IsLoopbackResult = try invokePlatform(URLInput(url: url)) {
            clipforge_core_is_loopback_url($0)
        }
        return result.loopback
    }

    /// 翻译准备：策略判定、遮罩、包裹、缓存键计算与缓存查询。
    func translatePrepare(
        text: String,
        targetLang: String = "zh-CN",
        model: String = "local",
        translateCodeComments: Bool = false,
        cacheTtlDays: Int = 30,
        cacheDbPath: String = RustCoreClient.defaultTranslateCachePath,
        useCache: Bool = true
    ) throws -> TranslatePrepareResult {
        let input = TranslatePrepareInput(
            text: text, targetLang: targetLang, model: model,
            translateCodeComments: translateCodeComments, cacheTtlDays: cacheTtlDays,
            cacheDbPath: cacheDbPath, useCache: useCache
        )
        return try invokePlatform(input) { clipforge_core_translate_prepare($0) }
    }

    /// 翻译收尾：译文守卫（去拒答 / 占位符完整度）、恢复占位符并写缓存。
    func translateFinish(
        translated: String,
        original: String,
        placeholders: [String] = [],
        model: String = "local",
        targetLang: String = "zh-CN",
        cacheKey: String? = nil,
        cacheDbPath: String = RustCoreClient.defaultTranslateCachePath,
        writeCache: Bool = true
    ) throws -> TranslateFinishResult {
        let input = TranslateFinishInput(
            translated: translated, original: original, placeholders: placeholders,
            model: model, targetLang: targetLang, cacheKey: cacheKey,
            cacheDbPath: cacheDbPath, writeCache: writeCache
        )
        return try invokePlatform(input) { clipforge_core_translate_finish($0) }
    }

    // MARK: - 审计日志 / 插件体检

    /// 追加一条脱敏审计日志（`detail` 由核心自动脱敏并截断 ≤120 字符）。
    func logAppend(
        plugin: String,
        action: String,
        engine: String = "",
        status: String = "ok",
        durationMs: UInt64 = 0,
        cacheHit: Bool = false,
        errorCode: String? = nil,
        detail: String? = nil,
        logDir: String? = nil
    ) throws -> LogAppendResult {
        let entry = AuditEntryInput(
            plugin: plugin, action: action, engine: engine, status: status,
            durationMs: durationMs, cacheHit: cacheHit, errorCode: errorCode, detail: detail
        )
        return try invokePlatform(LogAppendInput(logDir: logDir, entry: entry)) {
            clipforge_core_log_append($0)
        }
    }

    /// 倒序读取最近审计日志并返回 p50 / p95 统计。
    func logRecent(
        limit: Int = 50,
        plugin: String? = nil,
        logDir: String? = nil
    ) throws -> LogRecentResult {
        try invokePlatform(LogRecentInput(logDir: logDir, limit: limit, plugin: plugin)) {
            clipforge_core_log_recent($0)
        }
    }

    /// 能力插件体检（5 大能力启用态、网关数、权限提示与 MCP 工具数）。
    func pluginsDoctor(path: String = RustCoreClient.defaultAppConfigPath) throws -> PluginDoctorReportModel {
        try invokePlatform(ConfigPathInput(path: path)) { clipforge_core_plugins_doctor($0) }
    }

    /// 列出默认能力插件清单（clipboard / translate / llm / capture / ocr）。
    func pluginsList() throws -> [CapabilityPluginSpecModel] {
        let ptr = clipforge_core_plugins_list()
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: PluginsListResponse.self).plugins
    }

    /// 翻译缓存默认路径（与核心默认目录隔离在 ClipForgeNative 下）。
    static var defaultTranslateCachePath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForgeNative/translate-cache.db")
            .path
    }

    /// 统一平台调用：编码 JSON → C ABI → 立即释放堆字符串 → 解码强类型响应。
    private func invokePlatform<T: Encodable, R: Decodable>(
        _ input: T,
        _ call: @escaping (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    ) throws -> R {
        let json = try Self.encode(input)
        let ptr = json.withCString { call($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: R.self)
    }
}
