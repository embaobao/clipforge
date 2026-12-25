//! 稳定 `extern "C"` JSON ABI：供 Swift `CoreBridge` 零开销调用。
//! 约定：所有函数接收 UTF-8 JSON C 字符串、返回由 `clipforge_core_string_free` 释放的 JSON
//! C 字符串；空指针、非法 UTF-8、非法 JSON 与内部 panic 一律返回 `{"ok":false,"error":"..."}`。

use std::ffi::{c_void, CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::PathBuf;

use serde::Deserialize;
use serde_json::{json, Value};

use crate::acp_client::{run_acp, run_acp_stream, AcpRunRequest};
use crate::agent_detect::detect_agents;
use crate::anchor::{compute_companion_frame, Rect};
use crate::diff::{compute_line_diff, to_hunks};
use crate::dispatch::{build_dispatch, DispatchRequest};
use crate::guard::{inspect_prompt, redact_secrets};
use crate::notes_todo::parse_todos;
use crate::pi_runner::{run_pi, run_pi_stream, PiRunRequest};
use crate::presets::{list_presets, PromptPreset};
use crate::prompt_config::{
    delete_preset, load_config, merged_presets, upsert_preset, PromptProfileConfig,
};
use crate::stream_run::{cancel_run, CallbackSink, StreamCallback};

fn error_value(message: &str) -> Value {
    json!({ "ok": false, "error": message })
}

/// 统一包装：捕获 panic、把错误变成 `ok:false` JSON、把结果复制为 C 字符串。
pub(crate) fn guard<F: FnOnce() -> Result<Value, String>>(f: F) -> *mut c_char {
    let value = match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(value)) => value,
        Ok(Err(message)) => error_value(&message),
        Err(_) => error_value("internal_panic"),
    };
    let text = serde_json::to_string(&value)
        .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"serialize_failed\"}".to_string());
    // JSON 序列化中不会有裸 NUL；再防御性剔除，避免 CString 构造失败。
    CString::new(text.replace('\0', ""))
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

pub(crate) fn read_json_input(ptr: *const c_char) -> Result<Value, String> {
    if ptr.is_null() {
        return Err("null pointer".to_string());
    }
    // SAFETY: 调用方保证非空指针指向 NUL 结尾的 C 字符串。
    let text = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|_| "invalid utf-8 input".to_string())?;
    serde_json::from_str(text).map_err(|error| format!("invalid json: {error}"))
}

fn content_field(value: &Value, key: &str) -> Result<String, String> {
    if let Some(text) = value.as_str() {
        return Ok(text.to_string());
    }
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| format!("missing string field `{key}`"))
}

fn default_gap() -> f64 {
    10.0
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AnchorInput {
    #[serde(alias = "main_frame")]
    main_frame: Rect,
    #[serde(alias = "visible_frame")]
    visible_frame: Rect,
    #[serde(alias = "companion_width")]
    companion_width: f64,
    #[serde(default = "default_gap")]
    gap: f64,
}

#[derive(Deserialize)]
struct DiffInput {
    baseline: String,
    next: String,
}

/// 返回核心库名称与版本：`{"ok":true,"name":"clipforge-core","version":"0.1.0"}`。
#[no_mangle]
pub extern "C" fn clipforge_core_version() -> *mut c_char {
    guard(|| {
        Ok(json!({
            "ok": true,
            "name": "clipforge-core",
            "version": env!("CARGO_PKG_VERSION"),
        }))
    })
}

/// 计算伴随面板贴边矩形。
/// 输入：`{mainFrame, visibleFrame, companionWidth, gap?}`；输出：`{ok, frame, flipped}`。
#[no_mangle]
pub extern "C" fn clipforge_core_compute_anchor(json: *const c_char) -> *mut c_char {
    guard(|| {
        let input: AnchorInput =
            serde_json::from_value(read_json_input(json)?).map_err(|e| e.to_string())?;
        let result =
            compute_companion_frame(input.main_frame, input.visible_frame, input.companion_width, input.gap);
        Ok(json!({ "ok": true, "frame": result.frame, "flipped": result.flipped }))
    })
}

/// 本地预检占位符与敏感凭据并返回脱敏文本。
/// 输入：`{"content":"..."}`（也兼容直接传 JSON 字符串）；
/// 输出：`{ok, placeholders, secrets, totalChars, redacted}`。
#[no_mangle]
pub extern "C" fn clipforge_core_inspect_prompt(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let content = content_field(&value, "content")?;
        let report = inspect_prompt(&content);
        Ok(json!({
            "ok": true,
            "placeholders": report.placeholders,
            "secrets": report.secrets,
            "totalChars": report.total_chars,
            "redacted": redact_secrets(&content),
        }))
    })
}

/// 计算行级 diff 并归并变更块。
/// 输入：`{"baseline":"...","next":"..."}`；输出：`{ok, lines, hunks}`。
#[no_mangle]
pub extern "C" fn clipforge_core_diff(json: *const c_char) -> *mut c_char {
    guard(|| {
        let input: DiffInput =
            serde_json::from_value(read_json_input(json)?).map_err(|e| e.to_string())?;
        let lines = compute_line_diff(&input.baseline, &input.next);
        let hunks = to_hunks(&lines);
        Ok(json!({ "ok": true, "lines": lines, "hunks": hunks }))
    })
}

/// 列出全部内置预设（4+1 优化类在前，4 个变换类在后）。
/// 输出：`{ok, presets:[PromptPreset...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_list_presets() -> *mut c_char {
    guard(|| Ok(json!({ "ok": true, "presets": list_presets() })))
}

/// 解析 Markdown 中的 Todo 清单。
/// 输入：`{"markdown":"..."}`（或直接 JSON 字符串）；输出：`{ok, todos}`。
#[no_mangle]
pub extern "C" fn clipforge_core_parse_todos(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let markdown = content_field(&value, "markdown")?;
        Ok(json!({ "ok": true, "todos": parse_todos(&markdown) }))
    })
}

/// 构造外部 Agent 派发载荷（按 `redactBeforeSend` 决定是否先脱敏）。
/// 输入：`{target, content, redactBeforeSend?}`；输出：`{ok, target, payloadKind, payload, redacted, redactedCount}`。
#[no_mangle]
pub extern "C" fn clipforge_core_build_dispatch(json: *const c_char) -> *mut c_char {
    guard(|| {
        let request: DispatchRequest =
            serde_json::from_value(read_json_input(json)?).map_err(|e| e.to_string())?;
        let payload = build_dispatch(&request);
        let mut value = serde_json::to_value(payload).map_err(|e| e.to_string())?;
        if let Value::Object(map) = &mut value {
            map.insert("ok".to_string(), Value::Bool(true));
        }
        Ok(value)
    })
}

/// 探测本地可用 Agent CLI（omp / pi / claude / codex）及其协议。
/// 输出：`{ok, agents:[{id,label,protocol,binaryPath,available,supportsAcp}...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_detect_agents() -> *mut c_char {
    guard(|| Ok(json!({ "ok": true, "agents": detect_agents() })))
}

/// 拼装配置与合并预设的统一响应。
fn config_response(cfg: &PromptProfileConfig) -> Value {
    json!({ "ok": true, "config": cfg, "presets": merged_presets(cfg) })
}

/// 读取提示词配置并返回合并后的预设列表。
/// 输入：`{"path":"..."}`（或直接 JSON 字符串路径）；输出：`{ok, config, presets}`。
#[no_mangle]
pub extern "C" fn clipforge_core_load_prompt_config(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let path = PathBuf::from(content_field(&value, "path")?);
        let cfg = load_config(&path);
        Ok(config_response(&cfg))
    })
}

/// 从输入对象提取预设：优先 `preset` 字段，否则把除 `path` 外的扁平字段当作 PromptPreset。
fn preset_from_input(value: &Value) -> Result<PromptPreset, String> {
    if let Some(preset) = value.get("preset") {
        return serde_json::from_value(preset.clone())
            .map_err(|e| format!("invalid preset: {e}"));
    }
    let Some(mut object) = value.as_object().cloned() else {
        return Err("missing field `preset`".to_string());
    };
    object.remove("path");
    serde_json::from_value(Value::Object(object)).map_err(|e| format!("invalid preset: {e}"))
}

/// 新增或覆盖提示词预设并落盘。
/// 输入：`{"path":"...","preset":{PromptPreset}}`（也兼容 path 与预设字段扁平合并）；
/// 输出：`{ok, config, presets}`。
#[no_mangle]
pub extern "C" fn clipforge_core_save_prompt_preset(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let path = PathBuf::from(content_field(&value, "path")?);
        let preset = preset_from_input(&value)?;
        let cfg = upsert_preset(&path, preset)?;
        Ok(config_response(&cfg))
    })
}

/// 删除提示词预设（自定义移除、内置加入禁用列表）并落盘。
/// 输入：`{"path":"...","presetId":"..."}`（兼容 preset_id / id）；
/// 输出：`{ok, config, presets}`。
#[no_mangle]
pub extern "C" fn clipforge_core_delete_prompt_preset(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let path = PathBuf::from(content_field(&value, "path")?);
        let preset_id = value
            .get("presetId")
            .or_else(|| value.get("preset_id"))
            .or_else(|| value.get("id"))
            .and_then(Value::as_str)
            .ok_or_else(|| "missing string field `presetId`".to_string())?;
        let cfg = delete_preset(&path, preset_id)?;
        Ok(config_response(&cfg))
    })
}

/// 运行一次 ACP over stdio 提示词（默认 `omp acp`）。
/// 输入：`{command?, args?, cwd?, userPrompt, agent?, redactBeforeSend?, timeoutSecs?}`；
/// 输出：AgentRunResult（含 ok / text / sessionId / missingPlaceholders / redactedCount / error）。
#[no_mangle]
pub extern "C" fn clipforge_core_run_acp_prompt(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let request: AcpRunRequest = serde_json::from_value(value)
            .map_err(|e| format!("invalid acp request: {e}"))?;
        serde_json::to_value(run_acp(&request)).map_err(|e| e.to_string())
    })
}

/// 运行一次 pi CLI 提示词（`pi -p --no-session --no-tools ...`）。
/// 输入：`{prompt, command?, model?, systemPrompt?, thinking?, mode?, cwd?, redactBeforeSend?, timeoutSecs?}`；
/// 输出：AgentRunResult（含 ok / text / missingPlaceholders / redactedCount / error）。
#[no_mangle]
pub extern "C" fn clipforge_core_run_pi_prompt(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let request: PiRunRequest = serde_json::from_value(value)
            .map_err(|e| format!("invalid pi request: {e}"))?;
        serde_json::to_value(run_pi(&request)).map_err(|e| e.to_string())
    })
}

/// 流式运行 ACP over stdio 提示词，事件经 callback 实时回传。
/// 输入同 `clipforge_core_run_acp_prompt`（额外支持 runId / systemPrompt）；输出 AgentRunResult。
#[no_mangle]
pub extern "C" fn clipforge_core_run_acp_stream(
    json: *const c_char,
    callback: StreamCallback,
    ctx: *mut c_void,
) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let request: AcpRunRequest = serde_json::from_value(value)
            .map_err(|e| format!("invalid acp request: {e}"))?;
        let sink = CallbackSink::new(callback, ctx);
        let result = run_acp_stream(&request, |event| sink.emit(event));
        serde_json::to_value(result).map_err(|e| e.to_string())
    })
}

/// 流式运行 pi CLI 提示词（缺省 `--mode json`），事件经 callback 实时回传。
/// 输入同 `clipforge_core_run_pi_prompt`（额外支持 runId）；输出 AgentRunResult。
#[no_mangle]
pub extern "C" fn clipforge_core_run_pi_stream(
    json: *const c_char,
    callback: StreamCallback,
    ctx: *mut c_void,
) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let request: PiRunRequest = serde_json::from_value(value)
            .map_err(|e| format!("invalid pi request: {e}"))?;
        let sink = CallbackSink::new(callback, ctx);
        let result = run_pi_stream(&request, |event| sink.emit(event));
        serde_json::to_value(result).map_err(|e| e.to_string())
    })
}

/// 取消指定 runId 的流式运行：输入兼容裸字符串或 `{"runId":"..."}`。
/// 输出 `{"ok":true,"cancelled":true|false}`；空指针/非法输入返回 `ok:false`。
#[no_mangle]
pub extern "C" fn clipforge_core_cancel_run(run_id: *const c_char) -> *mut c_char {
    guard(|| {
        if run_id.is_null() {
            return Err("null pointer".to_string());
        }
        // SAFETY: 调用方保证非空指针指向 NUL 结尾的 C 字符串。
        let text = unsafe { CStr::from_ptr(run_id) }
            .to_str()
            .map_err(|_| "invalid utf-8 input".to_string())?
            .trim();
        if text.is_empty() {
            return Err("missing runId".to_string());
        }
        let id = if text.starts_with('{') {
            let value: Value =
                serde_json::from_str(text).map_err(|e| format!("invalid json: {e}"))?;
            value
                .get("runId")
                .or_else(|| value.get("run_id"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|id| !id.is_empty())
                .ok_or_else(|| "missing field `runId`".to_string())?
                .to_string()
        } else {
            text.to_string()
        };
        Ok(json!({ "ok": true, "cancelled": cancel_run(&id) }))
    })
}

/// 释放任意 `clipforge_core_*` 返回的堆字符串；传入空指针安全无操作。
#[no_mangle]
pub extern "C" fn clipforge_core_string_free(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: ptr 来自 CString::into_raw 且由调用方按约定只释放一次。
        unsafe {
            drop(CString::from_raw(ptr));
        }
    }));
}
