//! 原生剪贴板存储扩展能力的 `extern "C"` JSON ABI：回收站列表/恢复/清空、超额与过期清理、
//! JSON 导出/导入、每日备份轮转；与 `ffi.rs` 共用 guard 包装，与 `ffi_clips.rs` 共用路径解析。
use std::ffi::c_char;
use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::{json, Value};

use crate::ffi::{guard, read_json_input};
use crate::ffi_clips::{parse_req, resolve_db_path};
use crate::native_store_extra::{
    backup_native_db, cleanup_overflow_and_expired, empty_trash, export_clips_json,
    import_clips_json, list_trash, restore_clip,
};

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct TrashListRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] limit: Option<i64>,
    #[serde(default)] offset: Option<i64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct IdRequest {
    #[serde(default)] db_path: Option<String>,
    id: String,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct DbRequest {
    #[serde(default)] db_path: Option<String>,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct CleanupRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] max_items: Option<usize>,
    #[serde(default)] retention_days: Option<u64>,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct ExportRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] output_path: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ImportRequest {
    #[serde(default)] db_path: Option<String>,
    json: String,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct BackupRequest {
    #[serde(default)] db_path: Option<String>,
    #[serde(default)] backup_dir: Option<String>,
    #[serde(default)] keep_count: Option<usize>,
}

/// 列出回收站条目。输入：`{dbPath?, limit?, offset?}`；输出：`{ok, total, clips}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_trash_list(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: TrashListRequest = parse_req(read_json_input(json)?)?;
        let (total, clips) = list_trash(
            &resolve_db_path(req.db_path),
            req.limit.unwrap_or(100),
            req.offset.unwrap_or(0),
        )?;
        Ok(json!({ "ok": true, "total": total, "clips": clips }))
    })
}

/// 从回收站恢复条目。输入：`{dbPath?, id}`；输出：`{ok, restored}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_restore(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: IdRequest = parse_req(read_json_input(json)?)?;
        let restored = restore_clip(&resolve_db_path(req.db_path), &req.id)?;
        Ok(json!({ "ok": true, "restored": restored }))
    })
}

/// 清空回收站（仅硬删非收藏条目）。输入：`{dbPath?}`；输出：`{ok, purged}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_empty_trash(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: DbRequest = parse_req(read_json_input(json)?)?;
        let purged = empty_trash(&resolve_db_path(req.db_path))?;
        Ok(json!({ "ok": true, "purged": purged }))
    })
}

/// 清理超额与过期条目（收藏永久豁免）。输入：`{dbPath?, maxItems?, retentionDays?}`；
/// 输出：`{ok, softDeleted, hardDeleted}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_cleanup(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: CleanupRequest = parse_req(read_json_input(json)?)?;
        let report = cleanup_overflow_and_expired(
            &resolve_db_path(req.db_path),
            req.max_items.unwrap_or(5000),
            req.retention_days.unwrap_or(30),
        )?;
        Ok(json!({
            "ok": true,
            "softDeleted": report.soft_deleted,
            "hardDeleted": report.hard_deleted,
        }))
    })
}

/// 导出全部未删除条目 JSON。输入：`{dbPath?, outputPath?}`；
/// 输出：`{ok, json, path, count}`（`path` 为空串表示仅返回 JSON 未落盘）。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_export_json(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: ExportRequest = parse_req(read_json_input(json)?)?;
        let output_path = req
            .output_path
            .filter(|path| !path.trim().is_empty())
            .map(PathBuf::from);
        let text = export_clips_json(&resolve_db_path(req.db_path), output_path.as_deref())?;
        let count = serde_json::from_str::<Value>(&text)
            .ok()
            .and_then(|value| value.as_array().map(Vec::len))
            .unwrap_or(0);
        let path = output_path
            .map(|path| path.to_string_lossy().to_string())
            .unwrap_or_default();
        Ok(json!({ "ok": true, "json": text, "path": path, "count": count }))
    })
}

/// 导入条目 JSON（按 content_hash 去重幂等）。输入：`{dbPath?, json}`；
/// 输出：`{ok, imported, skipped}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_import_json(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: ImportRequest = parse_req(read_json_input(json)?)?;
        let report = import_clips_json(&resolve_db_path(req.db_path), &req.json)?;
        Ok(json!({ "ok": true, "imported": report.imported, "skipped": report.skipped }))
    })
}

/// 生成每日备份并轮转保留最新份数。输入：`{dbPath?, backupDir?, keepCount?}`；
/// 缺省 `backupDir` 为数据库同目录 `backups/`，`keepCount` 默认 7；
/// 输出：`{ok, path, kept, pruned}`。
#[no_mangle]
pub extern "C" fn clipforge_core_clips_backup(json: *const c_char) -> *mut c_char {
    guard(|| {
        let req: BackupRequest = parse_req(read_json_input(json)?)?;
        let db_path = resolve_db_path(req.db_path);
        let backup_dir = req
            .backup_dir
            .filter(|path| !path.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| default_backup_dir(&db_path));
        let report = backup_native_db(&db_path, &backup_dir, req.keep_count.unwrap_or(7))?;
        Ok(json!({
            "ok": true,
            "path": report.path,
            "kept": report.kept,
            "pruned": report.pruned,
        }))
    })
}

fn default_backup_dir(db_path: &Path) -> PathBuf {
    db_path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
        .join("backups")
}
