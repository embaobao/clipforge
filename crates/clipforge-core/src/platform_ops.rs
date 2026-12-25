//! 平台能力编排（FFI 与 MCP 共用同一实现）：翻译准备/收尾、缓存查询、审计日志读写与插件体检。
//! 纯逻辑在 `translate_pipeline` / `translate_cache` / `audit_log` / `plugin_hub`，本模块只做 JSON 适配。

use std::path::PathBuf;

use serde_json::{json, Value};

use crate::app_config::{default_app_config_path, load_app_config, AppConfig};
use crate::audit_log::{append_event, default_log_dir, recent_events, summarize_stats, AuditEntry};
use crate::plugin_hub::plugin_doctor;
use crate::translate_cache::{cache_get, cache_put, default_translate_cache_path};
use crate::translate_pipeline::{
    check_policy, guard_translation, mask_protected, translate_cache_key, wrap_source_text,
    TranslatePolicy,
};

fn string_field(value: &Value, keys: &[&str]) -> Option<String> {
    keys.iter().find_map(|key| value.get(*key).and_then(Value::as_str).map(str::to_string))
}

fn bool_field(value: &Value, keys: &[&str]) -> Option<bool> {
    keys.iter().find_map(|key| value.get(*key).and_then(Value::as_bool))
}

fn u64_field(value: &Value, keys: &[&str]) -> Option<u64> {
    keys.iter().find_map(|key| value.get(*key).and_then(Value::as_u64))
}

fn text_field(value: &Value) -> Result<String, String> {
    if let Some(text) = value.as_str() {
        return Ok(text.to_string());
    }
    string_field(value, &["text", "content", "source"]).ok_or_else(|| "missing string field `text`".to_string())
}

/// 从输入提取 URL：兼容裸 JSON 字符串或 `{"url":"..."}`。
pub fn url_field(value: &Value) -> Result<String, String> {
    if let Some(text) = value.as_str() {
        return Ok(text.to_string());
    }
    string_field(value, &["url"]).ok_or_else(|| "missing string field `url`".to_string())
}

fn cache_db_path(value: &Value) -> PathBuf {
    string_field(value, &["cacheDbPath", "dbPath", "cache_db_path", "db_path"])
        .filter(|path| !path.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(default_translate_cache_path)
}

fn log_dir_path(value: &Value) -> PathBuf {
    string_field(value, &["logDir", "dir", "log_dir"])
        .filter(|path| !path.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(default_log_dir)
}

fn translate_code_field(value: &Value) -> bool {
    bool_field(
        value,
        &["translateCodeComments", "translateCode", "translate_code_comments", "translate_code"],
    )
    .unwrap_or(false)
}

fn policy_from(value: &Value) -> Result<TranslatePolicy, String> {
    let mut policy = match value.get("policy") {
        Some(raw) if !raw.is_null() => {
            serde_json::from_value(raw.clone()).map_err(|e| format!("invalid translate policy: {e}"))?
        }
        _ => TranslatePolicy::default(),
    };
    if let Some(target) = string_field(value, &["targetLang", "target_lang"]).filter(|s| !s.trim().is_empty()) {
        policy.target_lang = target;
    }
    Ok(policy)
}

/// 翻译准备：策略判定 → 遮罩 → `<source_text>` 包裹 → 计算缓存键 → 查缓存。
pub fn prepare_translation(input: &Value, default_ttl: u64) -> Result<Value, String> {
    let text = text_field(input)?;
    let policy = policy_from(input)?;
    let translate_code = translate_code_field(input);
    let model = string_field(input, &["model"])
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| "default".to_string());
    if let Err(reason) = check_policy(&text, &policy) {
        return Ok(json!({
            "ok": true, "skip": true, "skipReason": reason.as_str(),
            "model": model, "targetLang": policy.target_lang,
        }));
    }
    let mask = mask_protected(&text, translate_code);
    let wrapped = wrap_source_text(&mask.masked);
    let cache_key = translate_cache_key(&model, &policy.target_lang, translate_code, &text);
    let ttl_days = u64_field(input, &["cacheTtlDays", "ttlDays", "cache_ttl_days"]).unwrap_or(default_ttl);
    let use_cache = bool_field(input, &["useCache", "use_cache"]).unwrap_or(true);
    let mut cache_hit = false;
    let mut cached_result: Option<String> = None;
    let mut cache_error: Option<String> = None;
    if use_cache {
        match cache_get(&cache_db_path(input), &cache_key, ttl_days) {
            Ok(Some(result)) => {
                cache_hit = true;
                cached_result = Some(result);
            }
            Ok(None) => {}
            Err(err) => cache_error = Some(err),
        }
    }
    Ok(json!({
        "ok": true,
        "skip": false,
        "skipReason": Value::Null,
        "masked": mask.masked,
        "placeholders": mask.placeholders,
        "wrapped": wrapped,
        "cacheKey": cache_key,
        "cacheHit": cache_hit,
        "cachedResult": cached_result,
        "cacheError": cache_error,
        "model": model,
        "targetLang": policy.target_lang,
        "translateCodeComments": translate_code,
    }))
}

/// 翻译收尾：译文守卫（去拒答 + 占位符校验）→ 恢复占位符 → 守卫通过时写缓存。
pub fn finish_translation(input: &Value) -> Result<Value, String> {
    let translated = string_field(input, &["translated", "translation", "output"])
        .ok_or_else(|| "missing string field `translated`".to_string())?;
    let translate_code = translate_code_field(input);
    let original_raw = string_field(input, &["original", "source", "text"]);
    let original_masked = match string_field(input, &["originalMasked", "maskedOriginal", "masked"]) {
        Some(masked) => masked,
        None => {
            let raw = original_raw
                .clone()
                .ok_or_else(|| "missing field `originalMasked` or `original`".to_string())?;
            mask_protected(&raw, translate_code).masked
        }
    };
    let placeholders: Vec<String> = match input.get("placeholders").and_then(Value::as_array) {
        Some(items) => items.iter().filter_map(Value::as_str).map(str::to_string).collect(),
        None => original_raw
            .as_deref()
            .map(|raw| mask_protected(raw, translate_code).placeholders)
            .unwrap_or_default(),
    };
    let guarded = guard_translation(&original_masked, &translated, &placeholders);
    let model = string_field(input, &["model"])
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| "default".to_string());
    let target_lang = string_field(input, &["targetLang", "target_lang"])
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| "zh-CN".to_string());
    let cache_key = string_field(input, &["cacheKey", "cache_key"])
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| {
            let key_text = original_raw.as_deref().unwrap_or(&original_masked);
            translate_cache_key(&model, &target_lang, translate_code, key_text)
        });
    let write_cache = bool_field(input, &["writeCache", "write_cache"]).unwrap_or(true);
    let mut cached = false;
    let mut cache_error: Option<String> = None;
    if guarded.ok && write_cache {
        match cache_put(&cache_db_path(input), &cache_key, &model, &target_lang, &guarded.text) {
            Ok(()) => cached = true,
            Err(err) => cache_error = Some(err),
        }
    }
    Ok(json!({
        "ok": true,
        "text": guarded.text,
        "valid": guarded.ok,
        "strippedRefusal": guarded.stripped_refusal,
        "refusal": guarded.refusal,
        "missingPlaceholders": guarded.missing_placeholders,
        "cacheKey": cache_key,
        "cached": cached,
        "cacheError": cache_error,
        "model": model,
        "targetLang": target_lang,
    }))
}

/// 翻译缓存查询：优先用 `key`，否则由 `text`/`model`/`targetLang`/`translateCodeComments` 计算键。
pub fn cache_lookup(input: &Value, default_ttl: u64) -> Result<Value, String> {
    let key = match string_field(input, &["key"]).filter(|s| !s.trim().is_empty()) {
        Some(key) => key,
        None => {
            let text = text_field(input)?;
            let model = string_field(input, &["model"])
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| "default".to_string());
            let target_lang = string_field(input, &["targetLang", "target_lang"])
                .filter(|s| !s.trim().is_empty())
                .unwrap_or_else(|| "zh-CN".to_string());
            translate_cache_key(&model, &target_lang, translate_code_field(input), &text)
        }
    };
    let ttl_days = u64_field(input, &["ttlDays", "cacheTtlDays", "cache_ttl_days"]).unwrap_or(default_ttl);
    let result = cache_get(&cache_db_path(input), &key, ttl_days)?;
    Ok(json!({ "ok": true, "key": key, "hit": result.is_some(), "result": result }))
}

/// 追加一条审计日志：支持 `{logDir?, entry:{...}}` 或扁平字段。
pub fn log_append_value(input: &Value) -> Result<Value, String> {
    let dir = log_dir_path(input);
    let entry = if let Some(entry_value) = input.get("entry") {
        serde_json::from_value::<AuditEntry>(entry_value.clone())
            .map_err(|e| format!("invalid audit entry: {e}"))?
    } else {
        let mut object = input
            .as_object()
            .cloned()
            .ok_or_else(|| "audit entry must be a JSON object".to_string())?;
        object.remove("logDir");
        object.remove("dir");
        object.remove("log_dir");
        serde_json::from_value::<AuditEntry>(Value::Object(object))
            .map_err(|e| format!("invalid audit entry: {e}"))?
    };
    let path = append_event(&dir, entry)?;
    Ok(json!({ "ok": true, "path": path.to_string_lossy() }))
}

/// 读取最近审计日志并附带 p50/p95 统计。
pub fn log_recent_value(input: &Value) -> Result<Value, String> {
    let dir = log_dir_path(input);
    let limit = u64_field(input, &["limit"]).map(|n| n as usize).unwrap_or(50).min(1000);
    let plugin = string_field(input, &["plugin", "pluginFilter"]).filter(|s| !s.trim().is_empty());
    let entries = recent_events(&dir, limit, plugin.as_deref())?;
    let stats = summarize_stats(&entries);
    let count = entries.len();
    Ok(json!({ "ok": true, "entries": entries, "stats": stats, "count": count }))
}

/// 从输入读取配置路径并加载统一配置（缺省走 `default_app_config_path`）。
pub fn load_config_from_value(input: &Value) -> AppConfig {
    let path = string_field(input, &["path"])
        .filter(|p| !p.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(default_app_config_path);
    load_app_config(&path)
}

/// 插件体检并返回带 `ok:true` 的 JSON 值。
pub fn doctor_value(cfg: &AppConfig) -> Value {
    let report = plugin_doctor(cfg);
    let mut value = serde_json::to_value(report).unwrap_or_else(|_| json!({}));
    if let Some(object) = value.as_object_mut() {
        object.insert("ok".to_string(), Value::Bool(true));
    }
    value
}
