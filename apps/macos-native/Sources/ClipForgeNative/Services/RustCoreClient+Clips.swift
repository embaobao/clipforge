import Foundation
import CClipForgeCore

/// 剪贴板库路径约定：写入隔离的 ClipForgeNative 目录，老库仅作为只读迁移来源。
extension RustCoreClient {
    /// 新剪贴板库路径（与生产版 `~/Library/Application Support/ClipForge` 严格隔离）。
    static var defaultClipsDBPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForgeNative/clips.db")
            .path
    }

    /// 老版只读迁移来源（核心只读打开，绝不写回）。
    static var defaultLegacyClipsPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClipForge/clipforge.sqlite")
            .path
    }
}

private struct ClipsInitInput: Encodable {
    let dbPath: String?
    let legacyPath: String?
}

private struct ClipsListInput: Encodable {
    let dbPath: String?
    let query: String?
    let tag: String?
    let favoriteOnly: Bool?
    let groupId: String?
    let priorityFavorite: Bool?
    let priorityIds: [String]?
    let priorityGroupId: String?
    let priorityGroupTag: String?
    let limit: Int?
    let offset: Int?
}

private struct ClipsUpsertInput: Encodable {
    let dbPath: String?
    let content: String
    let appName: String?
    let kind: String?
    let url: String?
    let tags: [String]?
    let isSensitive: Bool?
    let imageFile: String?
    let html: String?
    let rtf: String?
    let filePaths: [String]
}

private struct ClipsFavoriteInput: Encodable {
    let dbPath: String?
    let id: String
    let favorite: Bool
}

private struct ClipsTagsInput: Encodable {
    let dbPath: String?
    let id: String
    let tags: [String]
}

private struct ClipsContentInput: Encodable {
    let dbPath: String?
    let id: String
    let content: String
}

private struct ClipsIDInput: Encodable {
    let dbPath: String?
    let id: String
}

private struct ClipsGroupInput: Encodable {
    let dbPath: String?
    let id: String
    let groupId: String?
}

extension RustCoreClient {
    /// 初始化剪贴板库并按需从老库只读迁移（老库仅 SELECT，绝不写回）。
    func clipsInit(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        legacyPath: String? = RustCoreClient.defaultLegacyClipsPath
    ) throws -> ClipsInitResult {
        try invokeClips(ClipsInitInput(dbPath: dbPath, legacyPath: legacyPath)) {
            clipforge_core_clips_init($0)
        }
    }

    /// 查询剪贴板列表（支持关键词 / 标签 / 仅收藏 / 分页）。
    func clipsList(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        query: String? = nil,
        tag: String? = nil,
        favoriteOnly: Bool? = nil,
        groupId: String? = nil,
        priorityFavorite: Bool? = nil,
        priorityIds: [String]? = nil,
        priorityGroupId: String? = nil,
        priorityGroupTag: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) throws -> ClipsListResult {
        let input = ClipsListInput(
            dbPath: dbPath, query: query, tag: tag,
            favoriteOnly: favoriteOnly, groupId: groupId,
            priorityFavorite: priorityFavorite, priorityIds: priorityIds,
            priorityGroupId: priorityGroupId, priorityGroupTag: priorityGroupTag,
            limit: limit, offset: offset
        )
        return try invokeClips(input) { clipforge_core_clips_list($0) }
    }

    /// 写入或刷新一条剪贴板记录（同内容自动去重累计）。
    func clipsUpsert(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        content: String,
        appName: String? = nil,
        kind: String? = nil,
        url: String? = nil,
        tags: [String]? = nil,
        isSensitive: Bool? = nil,
        imageFile: String? = nil,
        html: String? = nil,
        rtf: String? = nil,
        filePaths: [String] = []
    ) throws -> ClipsUpsertResult {
        let input = ClipsUpsertInput(
            dbPath: dbPath, content: content, appName: appName,
            kind: kind, url: url, tags: tags, isSensitive: isSensitive,
            imageFile: imageFile, html: html, rtf: rtf, filePaths: filePaths
        )
        return try invokeClips(input) { clipforge_core_clips_upsert($0) }
    }

    /// 收藏 / 取消收藏指定条目。
    func clipsSetFavorite(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        id: String,
        favorite: Bool
    ) throws {
        let input = ClipsFavoriteInput(dbPath: dbPath, id: id, favorite: favorite)
        let ptr = try Self.encode(input).withCString { clipforge_core_clips_set_favorite($0) }
        defer { clipforge_core_string_free(ptr) }
        _ = try Self.decode(ptr, as: RustCoreStatus.self)
    }

    /// 覆盖指定条目的标签集合。
    func clipsSetTags(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        id: String,
        tags: [String]
    ) throws {
        let input = ClipsTagsInput(dbPath: dbPath, id: id, tags: tags)
        let ptr = try Self.encode(input).withCString { clipforge_core_clips_set_tags($0) }
        defer { clipforge_core_string_free(ptr) }
        _ = try Self.decode(ptr, as: RustCoreStatus.self)
    }

    /// 保存编辑后的正文。
    func clipsUpdateContent(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        id: String,
        content: String
    ) throws {
        let input = ClipsContentInput(dbPath: dbPath, id: id, content: content)
        let ptr = try Self.encode(input).withCString { clipforge_core_clips_update_content($0) }
        defer { clipforge_core_string_free(ptr) }
        _ = try Self.decode(ptr, as: RustCoreStatus.self)
    }

    /// 删除指定条目（收藏保护由调用方前置拦截）。
    func clipsDelete(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        id: String
    ) throws -> ClipsDeleteResult {
        try invokeClips(ClipsIDInput(dbPath: dbPath, id: id)) {
            clipforge_core_clips_delete($0)
        }
    }

    /// 设置或清空条目的分组归属（`groupId=nil` 表示移出分组）。
    func clipsSetGroup(
        dbPath: String? = RustCoreClient.defaultClipsDBPath,
        id: String,
        groupID: String?
    ) throws {
        let input = ClipsGroupInput(dbPath: dbPath, id: id, groupId: groupID)
        let ptr = try Self.encode(input).withCString { clipforge_core_clips_set_group($0) }
        defer { clipforge_core_string_free(ptr) }
        _ = try Self.decode(ptr, as: RustCoreStatus.self)
    }

    /// 统一调用：编码 JSON → C ABI → 立即释放堆字符串 → 解码强类型响应。
    private func invokeClips<T: Encodable, R: Decodable>(
        _ input: T,
        _ call: @escaping (UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?
    ) throws -> R {
        let json = try Self.encode(input)
        let ptr = json.withCString { call($0) }
        defer { clipforge_core_string_free(ptr) }
        return try Self.decode(ptr, as: R.self)
    }
}
