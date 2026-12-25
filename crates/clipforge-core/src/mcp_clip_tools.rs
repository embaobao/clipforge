//! MCP 剪贴板工具实现：8 个 `clipf.*` 工具读写与 `app_config` 同源的原生 `clips.db`，
//! 复用 `native_store` 与 `native_store_extra`，由 `mcp_registry::dispatch_tool` 统一分发。
use std::path::{Path, PathBuf};

use serde_json::{json, Value};

use crate::native_store::{
    default_native_db_path, delete_clip, list_clips_with_options, set_favorite, set_tags,
    update_content, upsert_clip, ListOptions, UpsertClip,
};
use crate::native_store_extra::{
    copy_clip, get_clip_by_id, merge_clips, update_note,
};

/// 解析 MCP 工具使用的原生库路径：优先 `CLIPFORGE_NATIVE_DB`，否则与 `app_config` 同目录的 `clips.db`。
pub fn resolve_clips_db(config_path: &Path) -> PathBuf {
    if let Some(path) = std::env::var_os("CLIPFORGE_NATIVE_DB").filter(|value| !value.is_empty()) {
        return PathBuf::from(path);
    }
    if let Some(parent) = config_path.parent().filter(|parent| !parent.as_os_str().is_empty()) {
        return parent.join("clips.db");
    }
    default_native_db_path()
}

/// 分发一个 `clipf.*` 剪贴板 MCP 工具调用，返回 `{ok, ...}` JSON 或中文错误。
pub fn dispatch_clip_tool(config_path: &Path, name: &str, args: &Value) -> Result<Value, String> {
    let db = resolve_clips_db(config_path);
    match name {
        "clipf.list" => clipf_list(&db, args),
        "clipf.search" => clipf_search(&db, args),
        "clipf.get" => clipf_get(&db, args),
        "clipf.capture" => clipf_capture(&db, args),
        "clipf.update" => clipf_update(&db, args),
        "clipf.delete" => clipf_delete(&db, args),
        "clipf.copy" => clipf_copy(&db, args),
        "clipf.merge" => clipf_merge(&db, args),
        other => Err(format!("unknown tool: {other}")),
    }
}

fn str_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args.get(key)
        .and_then(Value::as_str)
        .filter(|value| !value.trim().is_empty())
        .ok_or_else(|| format!("missing string field `{key}`"))
}

fn opt_str(args: &Value, key: &str) -> Option<String> {
    args.get(key).and_then(Value::as_str).map(str::to_string)
}

fn opt_bool(args: &Value, key: &str, fallback: bool) -> bool {
    args.get(key).and_then(Value::as_bool).unwrap_or(fallback)
}

fn opt_i64(args: &Value, key: &str, fallback: i64) -> i64 {
    args.get(key).and_then(Value::as_i64).unwrap_or(fallback)
}

fn tags_arg(args: &Value) -> Option<Vec<String>> {
    let value = args.get("tags")?;
    let clean = |text: &str| text.trim().trim_start_matches('#').trim().to_string();
    let tags = match value {
        Value::Array(items) => items
            .iter()
            .filter_map(Value::as_str)
            .map(clean)
            .filter(|tag| !tag.is_empty())
            .collect(),
        Value::String(text) => text
            .split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace())
            .map(clean)
            .filter(|tag| !tag.is_empty())
            .collect(),
        _ => Vec::new(),
    };
    Some(tags)
}

fn clipf_list(db: &Path, args: &Value) -> Result<Value, String> {
    let options = ListOptions {
        tag: opt_str(args, "tag"),
        favorite_only: opt_bool(args, "favoriteOnly", false),
        limit: opt_i64(args, "limit", 50),
        offset: opt_i64(args, "offset", 0),
        ..Default::default()
    };
    let (total, clips) = list_clips_with_options(db, options)?;
    Ok(json!({ "ok": true, "total": total, "clips": clips }))
}

fn clipf_search(db: &Path, args: &Value) -> Result<Value, String> {
    let options = ListOptions {
        query: opt_str(args, "query").unwrap_or_default(),
        tag: opt_str(args, "tag"),
        priority_favorite: opt_bool(args, "priorityFavorite", false),
        limit: opt_i64(args, "limit", 50),
        offset: opt_i64(args, "offset", 0),
        ..Default::default()
    };
    let (total, clips) = list_clips_with_options(db, options)?;
    Ok(json!({ "ok": true, "total": total, "clips": clips }))
}

fn clipf_get(db: &Path, args: &Value) -> Result<Value, String> {
    let id = str_arg(args, "id")?;
    let clip = get_clip_by_id(db, id)?.ok_or_else(|| format!("clip not found: {id}"))?;
    Ok(json!({ "ok": true, "clip": clip }))
}

fn clipf_capture(db: &Path, args: &Value) -> Result<Value, String> {
    let req: UpsertClip =
        serde_json::from_value(args.clone()).map_err(|error| format!("invalid capture args: {error}"))?;
    let (clip, inserted) = upsert_clip(db, req)?;
    Ok(json!({ "ok": true, "clip": clip, "inserted": inserted }))
}

fn clipf_update(db: &Path, args: &Value) -> Result<Value, String> {
    let id = str_arg(args, "id")?;
    if let Some(content) = args.get("content").and_then(Value::as_str) {
        update_content(db, id, content)?;
    }
    if let Some(favorite) = args.get("favorite").and_then(Value::as_bool) {
        set_favorite(db, id, favorite)?;
    }
    if let Some(tags) = tags_arg(args) {
        set_tags(db, id, &tags)?;
    }
    if let Some(note) = args.get("note").and_then(Value::as_str) {
        update_note(db, id, note)?;
    }
    let clip = get_clip_by_id(db, id)?.ok_or_else(|| format!("clip not found: {id}"))?;
    Ok(json!({ "ok": true, "clip": clip }))
}

fn clipf_delete(db: &Path, args: &Value) -> Result<Value, String> {
    let id = str_arg(args, "id")?;
    let outcome = delete_clip(db, id)?;
    Ok(json!({ "ok": true, "deleted": outcome.deleted, "reason": outcome.reason }))
}

fn clipf_copy(db: &Path, args: &Value) -> Result<Value, String> {
    let id = str_arg(args, "id")?;
    let clip = copy_clip(db, id)?;
    Ok(json!({
        "ok": true,
        "clip": &clip,
        "content": &clip.content,
        "html": &clip.html,
        "rtf": &clip.rtf,
        "filePaths": &clip.file_paths,
        "copyCount": clip.copy_count,
    }))
}

fn clipf_merge(db: &Path, args: &Value) -> Result<Value, String> {
    let ids: Vec<String> = args
        .get("ids")
        .and_then(Value::as_array)
        .ok_or_else(|| "missing array field `ids`".to_string())?
        .iter()
        .filter_map(Value::as_str)
        .map(str::to_string)
        .collect();
    let separator = args.get("separator").and_then(Value::as_str).unwrap_or("\n");
    let clip = merge_clips(db, &ids, separator)?;
    Ok(json!({ "ok": true, "clip": clip }))
}
