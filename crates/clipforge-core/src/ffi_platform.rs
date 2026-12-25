//! 平台能力 `extern "C"` JSON ABI：本地网关清单、回环 URL 校验、翻译准备/收尾、
//! 审计日志追加/最近记录、能力插件体检/清单；全部复用 `ffi::guard` 包装。

use std::ffi::c_char;

use serde_json::json;

use crate::ffi::{guard, read_json_input};
use crate::platform_ops::{
    doctor_value, finish_translation, load_config_from_value, log_append_value, log_recent_value,
    prepare_translation, url_field,
};
use crate::plugin_hub::default_capability_plugins;
use crate::translate_pipeline::{default_local_gateways, is_loopback_url};

/// 列出内置本地 OpenAI 兼容网关（Ollama / LM Studio / Magpie）。
/// 输出：`{ok, gateways:[LocalGatewaySpec...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_local_gateways() -> *mut c_char {
    guard(|| Ok(json!({ "ok": true, "gateways": default_local_gateways() })))
}

/// 判断 URL 是否仅指向本机回环地址（防 SSRF）。
/// 输入：`"http://127.0.0.1:11434/v1"` 或 `{"url":"..."}`；输出：`{ok, loopback, url}`。
#[no_mangle]
pub extern "C" fn clipforge_core_is_loopback_url(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let url = url_field(&value)?;
        Ok(json!({ "ok": true, "loopback": is_loopback_url(&url), "url": url }))
    })
}

/// 翻译准备：执行策略判定、遮罩、防注入包裹、缓存键计算与缓存查询。
/// 输入：`{text|content, policy?, targetLang?, model?, translateCodeComments?, cacheTtlDays?,
/// cacheDbPath?, useCache?}`；输出：`{ok, skip, skipReason?, masked?, placeholders?, wrapped?,
/// cacheKey?, cacheHit?, cachedResult?, cacheError?, model, targetLang}`。
#[no_mangle]
pub extern "C" fn clipforge_core_translate_prepare(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        prepare_translation(&value, 30)
    })
}

/// 翻译收尾：执行译文守卫（去拒答、占位符完整度校验）、恢复占位符并写缓存。
/// 输入：`{translated, original|originalMasked, placeholders?, model?, targetLang?,
/// translateCodeComments?, cacheKey?, cacheTtlDays?, cacheDbPath?, writeCache?}`；
/// 输出：`{ok, text, valid, strippedRefusal, refusal, missingPlaceholders, cacheKey, cached, cacheError?, model, targetLang}`。
#[no_mangle]
pub extern "C" fn clipforge_core_translate_finish(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        finish_translation(&value)
    })
}

/// 追加一条 JSONL 审计日志（`detail` 自动脱敏并截断 ≤120 字符）。
/// 输入：`{logDir?, entry:{...}}` 或扁平字段；输出：`{ok, path}`。
#[no_mangle]
pub extern "C" fn clipforge_core_log_append(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        log_append_value(&value)
    })
}

/// 倒序读取最近审计日志并返回 p50/p95 统计。
/// 输入：`{logDir?, limit?, plugin?}`；输出：`{ok, entries, stats, count}`。
#[no_mangle]
pub extern "C" fn clipforge_core_log_recent(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        log_recent_value(&value)
    })
}

/// 能力插件体检：返回各能力启用态、已配置网关数、权限提示与关联 MCP 工具数。
/// 输入：`{path?}`（缺省走默认配置路径）；输出：`{ok, total, enabledCount, needsPermission,
/// configuredGateways, localGateways, mcpToolTotal, plugins}`。
#[no_mangle]
pub extern "C" fn clipforge_core_plugins_doctor(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let cfg = load_config_from_value(&value);
        Ok(doctor_value(&cfg))
    })
}

/// 列出默认能力插件清单（clipboard / translate / llm / capture / ocr）。
/// 输出：`{ok, plugins:[CapabilityPluginSpec...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_plugins_list() -> *mut c_char {
    guard(|| Ok(json!({ "ok": true, "plugins": default_capability_plugins() })))
}
