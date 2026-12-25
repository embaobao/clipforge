//! 原生剪贴板存储的扩展能力：可选列迁移、回收站、保留上限清理、JSON 导入导出、
//! SQLite 每日备份轮转、合并拼接与复制计数；与 `native_store` 共享同一套表和 FTS 索引。
use std::fs;
use std::path::{Path, PathBuf};

use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::Value as JsonValue;

use crate::native_store::{
    compute_hash, derive_title, extract_url, fts_put, get_clip, map_clip, normalize_kind, now_ms,
    open_db, sql_err, upsert_clip, NativeClip, UpsertClip, CLIP_COLS,
};
use crate::native_store_helpers::{
    auto_tags, encode_json_list, encode_tags, normalize_string_list, normalize_tags,
    utc_date_string, ImportClip,
};

const EXTRA_COLUMNS: &[(&str, &str)] = &[
    ("html", "TEXT"),
    ("rtf", "TEXT"),
    ("file_paths", "TEXT"),
    ("mime_types", "TEXT"),
];

/// 幂等补列：为已有原生库补齐 `html` / `rtf` / `file_paths` / `mime_types` 可选列，不删除任何数据。
pub(crate) fn ensure_extra_columns(conn: &rusqlite::Connection) -> Result<(), String> {
    let mut stmt = conn.prepare("PRAGMA table_info(clips)").map_err(sql_err)?;
    let names = stmt
        .query_map([], |row| row.get::<_, String>(1))
        .map_err(sql_err)?
        .collect::<rusqlite::Result<Vec<_>>>()
        .map_err(sql_err)?;
    for (name, column_type) in EXTRA_COLUMNS {
        if !names.iter().any(|existing| existing.eq_ignore_ascii_case(name)) {
            conn.execute_batch(&format!("ALTER TABLE clips ADD COLUMN {name} {column_type};"))
                .map_err(sql_err)?;
        }
    }
    Ok(())
}

/// 保留上限与过期清理报告：软删进回收站数量与硬删数量。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CleanupReport {
    pub soft_deleted: usize,
    pub hard_deleted: usize,
}

/// 导入报告：成功导入与因 `content_hash` 重复跳过的数量。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImportReport {
    pub imported: usize,
    pub skipped: usize,
}

/// 备份报告：备份文件路径、当前保留份数与本次清理份数。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupReport {
    pub path: String,
    pub kept: usize,
    pub pruned: usize,
}

/// 按 id 读取未删除条目；不存在时返回 `None`。
pub fn get_clip_by_id(db_path: &Path, id: &str) -> Result<Option<NativeClip>, String> {
    let conn = open_db(db_path)?;
    get_clip(&conn, id)
}

/// 列出回收站条目（按删除时间倒序）并返回回收站总数。
pub fn list_trash(db_path: &Path, limit: i64, offset: i64) -> Result<(usize, Vec<NativeClip>), String> {
    let conn = open_db(db_path)?;
    let total: i64 = conn
        .query_row("SELECT COUNT(*) FROM clips WHERE deleted_at IS NOT NULL", [], |row| row.get(0))
        .map_err(sql_err)?;
    let sql = format!(
        "SELECT {CLIP_COLS} FROM clips WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC, id DESC LIMIT ?1 OFFSET ?2"
    );
    let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
    let clips = stmt
        .query_map(params![limit.max(0), offset.max(0)], map_clip)
        .map_err(sql_err)?
        .collect::<rusqlite::Result<Vec<_>>>()
        .map_err(sql_err)?;
    Ok((total as usize, clips))
}

/// 从回收站恢复条目（清除 `deleted_at` 并重建 FTS）；条目不在回收站时返回 `false`。
pub fn restore_clip(db_path: &Path, id: &str) -> Result<bool, String> {
    let conn = open_db(db_path)?;
    let exists: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM clips WHERE id = ?1 AND deleted_at IS NOT NULL",
            params![id],
            |row| row.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    if exists.is_none() {
        return Ok(false);
    }
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    tx.execute("UPDATE clips SET deleted_at = NULL WHERE id = ?1", params![id])
        .map_err(sql_err)?;
    if let Some(clip) = get_clip(&tx, id)? {
        fts_put(&tx, &clip)?;
    }
    tx.commit().map_err(sql_err)?;
    Ok(true)
}

/// 清空回收站：仅硬删已删除且非收藏条目，返回硬删数量（收藏条目永久豁免）。
pub fn empty_trash(db_path: &Path) -> Result<usize, String> {
    let conn = open_db(db_path)?;
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    tx.execute(
        "DELETE FROM clips_fts WHERE id IN (SELECT id FROM clips WHERE deleted_at IS NOT NULL AND favorite = 0)",
        [],
    )
    .map_err(sql_err)?;
    let purged = tx
        .execute("DELETE FROM clips WHERE deleted_at IS NOT NULL AND favorite = 0", [])
        .map_err(sql_err)?;
    tx.commit().map_err(sql_err)?;
    Ok(purged)
}

/// 清理超额与过期条目：超额最旧非收藏条软删进回收站；回收站中超过 `retention_days` 的非收藏条硬删；
/// `favorite=1` 永久豁免；`max_items=0` 表示不限制数量。
pub fn cleanup_overflow_and_expired(
    db_path: &Path,
    max_items: usize,
    retention_days: u64,
) -> Result<CleanupReport, String> {
    let conn = open_db(db_path)?;
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    let now = now_ms();
    let mut soft_deleted = 0usize;
    let active: i64 = tx
        .query_row("SELECT COUNT(*) FROM clips WHERE deleted_at IS NULL", [], |row| row.get(0))
        .map_err(sql_err)?;
    if max_items > 0 && active as usize > max_items {
        let overflow = (active as usize - max_items) as i64;
        let ids: Vec<String> = {
            let mut stmt = tx
                .prepare(
                    "SELECT id FROM clips WHERE deleted_at IS NULL AND favorite = 0 ORDER BY last_seen_at ASC, id ASC LIMIT ?1",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![overflow], |row| row.get::<_, String>(0))
                .map_err(sql_err)?
                .collect::<rusqlite::Result<Vec<_>>>()
                .map_err(sql_err)?;
            rows
        };
        for id in ids {
            tx.execute(
                "UPDATE clips SET deleted_at = ?1 WHERE id = ?2 AND deleted_at IS NULL",
                params![now, id],
            )
            .map_err(sql_err)?;
            tx.execute("DELETE FROM clips_fts WHERE id = ?1", params![id])
                .map_err(sql_err)?;
            soft_deleted += 1;
        }
    }
    let retention_ms = (retention_days as i64).saturating_mul(86_400_000);
    let cutoff = now.saturating_sub(retention_ms);
    tx.execute(
        "DELETE FROM clips_fts WHERE id IN (SELECT id FROM clips WHERE deleted_at IS NOT NULL AND favorite = 0 AND deleted_at <= ?1)",
        params![cutoff],
    )
    .map_err(sql_err)?;
    let hard_deleted = tx
        .execute(
            "DELETE FROM clips WHERE deleted_at IS NOT NULL AND favorite = 0 AND deleted_at <= ?1",
            params![cutoff],
        )
        .map_err(sql_err)?;
    tx.commit().map_err(sql_err)?;
    Ok(CleanupReport { soft_deleted, hard_deleted })
}

/// 更新条目备注并同步刷新 FTS；条目不存在或已删除时报错。
pub fn update_note(db_path: &Path, id: &str, note: &str) -> Result<NativeClip, String> {
    let conn = open_db(db_path)?;
    let mut clip = get_clip(&conn, id)?.ok_or_else(|| format!("clip not found: {id}"))?;
    clip.note = note.to_string();
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    tx.execute("UPDATE clips SET note = ?1 WHERE id = ?2", params![clip.note, id])
        .map_err(sql_err)?;
    fts_put(&tx, &clip)?;
    tx.commit().map_err(sql_err)?;
    Ok(clip)
}

/// 记录一次复制：递增 `copy_count`、刷新 `last_seen_at` 并返回更新后的完整条目。
pub fn copy_clip(db_path: &Path, id: &str) -> Result<NativeClip, String> {
    let conn = open_db(db_path)?;
    let changed = conn
        .execute(
            "UPDATE clips SET copy_count = copy_count + 1, last_seen_at = ?1 WHERE id = ?2 AND deleted_at IS NULL",
            params![now_ms(), id],
        )
        .map_err(sql_err)?;
    if changed == 0 {
        return Err(format!("clip not found: {id}"));
    }
    get_clip(&conn, id)?.ok_or_else(|| format!("clip not found: {id}"))
}

/// 按传入顺序拼接多条非空正文生成新条目（按内容哈希 upsert）并返回结果。
pub fn merge_clips(db_path: &Path, ids: &[String], separator: &str) -> Result<NativeClip, String> {
    let conn = open_db(db_path)?;
    let mut parts: Vec<String> = Vec::new();
    for id in ids {
        if let Some(clip) = get_clip(&conn, id)? {
            if !clip.content.trim().is_empty() {
                parts.push(clip.content);
            }
        }
    }
    drop(conn);
    if parts.is_empty() {
        return Err("没有可合并的条目".into());
    }
    let content = parts.join(separator);
    let (clip, _) = upsert_clip(db_path, UpsertClip { content, ..Default::default() })?;
    Ok(clip)
}

/// 导出全部未删除条目为 JSON 字符串；传入 `output_path` 时原子写入该文件。
pub fn export_clips_json(db_path: &Path, output_path: Option<&Path>) -> Result<String, String> {
    let conn = open_db(db_path)?;
    let sql = format!(
        "SELECT {CLIP_COLS} FROM clips WHERE deleted_at IS NULL ORDER BY last_seen_at DESC, id DESC"
    );
    let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
    let clips = stmt
        .query_map([], map_clip)
        .map_err(sql_err)?
        .collect::<rusqlite::Result<Vec<_>>>()
        .map_err(sql_err)?;
    let text = serde_json::to_string_pretty(&clips)
        .map_err(|error| format!("serialize clips failed: {error}"))?;
    if let Some(path) = output_path {
        atomic_write(path, &text)?;
    }
    Ok(text)
}

/// 按 `content_hash` 去重幂等导入条目 JSON（数组或 `{clips:[...]}`），返回导入与跳过数量。
pub fn import_clips_json(db_path: &Path, json_str: &str) -> Result<ImportReport, String> {
    let value: JsonValue =
        serde_json::from_str(json_str).map_err(|error| format!("invalid clips json: {error}"))?;
    let items = match &value {
        JsonValue::Array(items) => items.clone(),
        JsonValue::Object(object) => object
            .get("clips")
            .and_then(JsonValue::as_array)
            .cloned()
            .ok_or_else(|| "missing clips array".to_string())?,
        _ => return Err("clips json must be array or {clips:[...]}".into()),
    };
    let conn = open_db(db_path)?;
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    let now = now_ms();
    let (mut imported, mut skipped) = (0usize, 0usize);
    for item in items {
        let raw: ImportClip =
            serde_json::from_value(item).map_err(|error| format!("invalid clip item: {error}"))?;
        let image_file = raw
            .image_file
            .map(|file| file.trim().to_string())
            .filter(|file| !file.is_empty());
        if raw.content.trim().is_empty() && image_file.is_none() {
            skipped += 1;
            continue;
        }
        let hash = if raw.content.trim().is_empty() {
            compute_hash(&format!("attachment:{}", image_file.as_deref().unwrap_or_default()))
        } else {
            compute_hash(&raw.content)
        };
        let duplicate: Option<i64> = tx
            .query_row("SELECT 1 FROM clips WHERE content_hash = ?1", params![hash], |row| row.get(0))
            .optional()
            .map_err(sql_err)?;
        if duplicate.is_some() {
            skipped += 1;
            continue;
        }
        let url = raw
            .url
            .map(|value| value.trim().to_string())
            .filter(|value| !value.is_empty())
            .or_else(|| extract_url(&raw.content));
        let kind = normalize_kind(&raw.kind, &raw.content, url.as_deref());
        let title = derive_title(&raw.title, &raw.content, &kind, image_file.as_deref());
        let tags = if raw.tags.is_empty() {
            auto_tags(&kind, raw.favorite, "")
        } else {
            normalize_tags(&raw.tags)
        };
        let created_at = if raw.created_at > 0 { raw.created_at } else { now };
        let last_seen_at = raw.last_seen_at.max(created_at);
        let copy_count = raw.copy_count.max(1);
        let id = if raw.id.trim().is_empty() {
            format!("{}-{}", now, &hash[..12.min(hash.len())])
        } else {
            raw.id.clone()
        };
        let file_paths = normalize_string_list(&raw.file_paths);
        let changed = tx
            .execute(
                "INSERT OR IGNORE INTO clips (id, content, content_hash, kind, title, app_name, tags, favorite, copy_count, created_at, last_seen_at, url, note, is_sensitive, image_file, group_id, html, rtf, file_paths) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19)",
                params![
                    id, raw.content, hash, kind, title, raw.app_name, encode_tags(&tags),
                    i64::from(raw.favorite), copy_count, created_at, last_seen_at, url, raw.note,
                    i64::from(raw.is_sensitive), image_file, raw.group_id, raw.html, raw.rtf,
                    encode_json_list(&file_paths)
                ],
            )
            .map_err(sql_err)?;
        if changed == 0 {
            skipped += 1;
            continue;
        }
        let clip = NativeClip {
            id, content: raw.content, kind, title, app_name: raw.app_name, tags,
            favorite: raw.favorite, copy_count, created_at, last_seen_at, url, note: raw.note,
            is_sensitive: raw.is_sensitive, image_file, group_id: raw.group_id,
            in_priority_group: false, html: raw.html, rtf: raw.rtf, file_paths,
        };
        fts_put(&tx, &clip)?;
        imported += 1;
    }
    tx.commit().map_err(sql_err)?;
    Ok(ImportReport { imported, skipped })
}

/// 用 SQLite `VACUUM INTO` 生成 `clips-YYYY-MM-DD.db` 每日备份，并只保留最新 `keep_count` 份（0 视为 7）。
pub fn backup_native_db(
    db_path: &Path,
    backup_dir: &Path,
    keep_count: usize,
) -> Result<BackupReport, String> {
    let keep = if keep_count == 0 { 7 } else { keep_count };
    fs::create_dir_all(backup_dir).map_err(|error| format!("create backup dir failed: {error}"))?;
    let conn = open_db(db_path)?;
    let target = backup_dir.join(format!("clips-{}.db", utc_date_string(now_ms())));
    let tmp = backup_dir.join(format!(
        ".clips-backup-{}-{}.db",
        std::process::id(),
        now_ms()
    ));
    if tmp.exists() {
        let _ = fs::remove_file(&tmp);
    }
    let tmp_text = tmp.to_string_lossy().to_string();
    conn.execute("VACUUM INTO ?1", params![tmp_text])
        .map_err(|error| format!("vacuum into failed: {error}"))?;
    drop(conn);
    if target.exists() {
        fs::remove_file(&target).map_err(|error| format!("replace backup failed: {error}"))?;
    }
    fs::rename(&tmp, &target).map_err(|error| format!("rename backup failed: {error}"))?;
    let mut files: Vec<PathBuf> = fs::read_dir(backup_dir)
        .map_err(|error| format!("read backup dir failed: {error}"))?
        .filter_map(|entry| entry.ok().map(|entry| entry.path()))
        .filter(|path| {
            path.file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| name.starts_with("clips-") && name.ends_with(".db"))
        })
        .collect();
    files.sort_by(|left, right| right.file_name().cmp(&left.file_name()));
    let mut pruned = 0usize;
    for old in files.iter().skip(keep) {
        if fs::remove_file(old).is_ok() {
            pruned += 1;
        }
    }
    let kept = files.len().min(keep);
    Ok(BackupReport { path: target.to_string_lossy().to_string(), kept, pruned })
}

fn atomic_write(path: &Path, text: &str) -> Result<(), String> {
    if let Some(parent) = path.parent().filter(|parent| !parent.as_os_str().is_empty()) {
        fs::create_dir_all(parent).map_err(|error| format!("create export dir failed: {error}"))?;
    }
    let tmp = path.with_file_name(format!(
        ".{}.{}.tmp",
        path.file_name().and_then(|name| name.to_str()).unwrap_or("clips.json"),
        std::process::id()
    ));
    fs::write(&tmp, text.as_bytes()).map_err(|error| format!("write export temp failed: {error}"))?;
    fs::rename(&tmp, path).map_err(|error| format!("rename export failed: {error}"))
}

