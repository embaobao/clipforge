//! 精简剪贴板存储的 `extern "C"` JSON ABI：初始化一次性只读导入、列表/搜索、去重写入、
//! 收藏/标签/正文更新与删除保护；与 `ffi.rs` 共用 guard 包装和输入解析。
use std::ffi::c_char;
use std::path::PathBuf;
use serde::Deserialize;
use serde_json::{json, Value};
use crate::ffi::{guard, read_json_input};
use crate::native_store::{
    default_legacy_db_path, default_native_db_path, de_tags, delete_clip, init_and_import,
    list_clips_with_options, set_favorite, set_group, set_tags, update_content, upsert_clip,
    ListOptions, UpsertClip,
};

pub(crate) fn resolve_db_path(value: Option<String>) -> PathBuf {
    value.filter(|path| !path.trim().is_empty()).map(PathBuf::from).unwrap_or_else(default_native_db_path)
}
pub(crate) fn parse_req<T: for<'de> Deserialize<'de>>(value: Value) -> Result<T, String> {
    serde_json::from_value(value).map_err(|error| format!("invalid request: {error}"))
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct InitRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] legacy_path: Option<String>,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct ListRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] query: Option<String>,
    #[serde(default)] tag: Option<String>,
    #[serde(default)] favorite_only: bool,
    #[serde(default)] group_id: Option<String>,
    #[serde(default)] priority_favorite: bool,
    #[serde(default)] priority_ids: Vec<String>,
    #[serde(default)] priority_group_id: Option<String>,
    #[serde(default)] priority_group_tag: Option<String>,
    #[serde(default)] limit: Option<i64>,
    #[serde(default)] offset: Option<i64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UpsertRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(flatten)] clip: UpsertClip,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FavoriteRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
    #[serde(default)] favorite: bool,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TagsRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
    #[serde(default, deserialize_with = "de_tags")] tags: Vec<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ContentRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
    content: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct GroupRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
    #[serde(default)] group_id: Option<String>,
}

/// 初始化原生库并一次性只读导入老版剪贴板数据（已导入则幂等返回当前统计）。
/// 输入：`{dbPath?, legacyPath?}`（缺省分别走 `default_native_db_path` / `default_legacy_db_path`）；
/// 输出：`{ok, imported, total, favorites, alreadyImported}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_init(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: InitRequest = parse_req(read_json_input(json)?)?;
        let db_path = resolve_db_path(req.db_path);
        let legacy = req.legacy_path.filter(|path| !path.trim().is_empty()).map(PathBuf::from).unwrap_or_else(default_legacy_db_path);
        let report = init_and_import(&db_path, Some(legacy.as_path()))?;
        Ok(json!({
            "ok": true, "imported": report.imported, "total": report.total,
            "favorites": report.favorites, "alreadyImported": report.already_imported,
        }))
    })
}

/// 列出/搜索剪贴板条目（`query` 支持内嵌 `#标签`，`tag` 为显式标签过滤）。
/// 输入：`{dbPath?, query?, tag?, favoriteOnly?, groupId?, priorityFavorite?, priorityIds?,
/// priorityGroupId?, priorityGroupTag?, limit?, offset?}`；输出：`{ok, total, clips}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_list(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: ListRequest = parse_req(read_json_input(json)?)?;
        let options = ListOptions {
            query: req.query.unwrap_or_default(),
            tag: req.tag,
            favorite_only: req.favorite_only,
            group_id: req.group_id,
            priority_favorite: req.priority_favorite,
            priority_ids: req.priority_ids,
            priority_group_id: req.priority_group_id,
            priority_group_tag: req.priority_group_tag,
            limit: req.limit.unwrap_or(100),
            offset: req.offset.unwrap_or(0),
        };
        let (total, clips) = list_clips_with_options(&resolve_db_path(req.db_path), options)?;
        Ok(json!({ "ok": true, "total": total, "clips": clips }))
    })
}

/// 写入或按内容哈希去重更新剪贴板条目。
/// 输入：`{dbPath?, content, kind?, title?, appName?, tags?, url?, note?, isSensitive?, imageFile?}`；
/// 输出：`{ok, clip, inserted}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_upsert(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: UpsertRequest = parse_req(read_json_input(json)?)?;
        let (clip, inserted) = upsert_clip(&resolve_db_path(req.db_path), req.clip)?;
        Ok(json!({ "ok": true, "clip": clip, "inserted": inserted }))
    })
}

/// 设置收藏标记。输入：`{dbPath?, id, favorite}`；输出：`{ok}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_set_favorite(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: FavoriteRequest = parse_req(read_json_input(json)?)?;
        set_favorite(&resolve_db_path(req.db_path), &req.id, req.favorite)?;
        Ok(json!({ "ok": true }))
    })
}

/// 覆盖条目标签（去重去 #）。输入：`{dbPath?, id, tags: [String] | "a,b"}`；输出：`{ok}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_set_tags(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: TagsRequest = parse_req(read_json_input(json)?)?;
        set_tags(&resolve_db_path(req.db_path), &req.id, &req.tags)?;
        Ok(json!({ "ok": true }))
    })
}

/// 更新条目正文（重算标题/哈希并刷新 FTS）。输入：`{dbPath?, id, content}`；输出：`{ok}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_update_content(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: ContentRequest = parse_req(read_json_input(json)?)?;
        update_content(&resolve_db_path(req.db_path), &req.id, &req.content)?;
        Ok(json!({ "ok": true }))
    })
}

/// 删除条目（`favorite=1` 受保护）。输入：`{dbPath?, id}`；输出：`{ok, deleted, reason}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_delete(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: IdRequest = parse_req(read_json_input(json)?)?;
        let outcome = delete_clip(&resolve_db_path(req.db_path), &req.id)?;
        Ok(json!({ "ok": true, "deleted": outcome.deleted, "reason": outcome.reason }))
    })
}

/// 设置或清空条目的分组归属。输入：`{dbPath?, id, groupId?}`；输出：`{ok}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_set_group(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: GroupRequest = parse_req(read_json_input(json)?)?;
        set_group(&resolve_db_path(req.db_path), &req.id, req.group_id.as_deref())?;
        Ok(json!({ "ok": true }))
    })
}
