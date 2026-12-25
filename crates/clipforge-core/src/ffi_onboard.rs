//! Agent Onboard 相关 `extern "C"` JSON ABI：统一配置读写、Local Skills 扫描安装、
//! 输出反吐校验与 MCP 注册表/请求处理；与 `ffi.rs` 共用 guard 包装，保持 ffi.rs 不膨胀。

use std::ffi::c_char;
use std::path::PathBuf;

use serde_json::{json, Value};

use crate::app_config::{
    config_response_value, default_app_config_path, load_app_config, patch_app_config,
    APP_CONFIG_VERSION,
};
use crate::ffi::{guard, read_json_input};
use crate::mcp_registry::{handle_mcp_request, tool_specs};
use crate::output_guard::validate_output;
use crate::skills_scan::{install_skills_as_templates, scan_skills};

fn path_or_default(value: &Value) -> PathBuf {
    value
        .get("path")
        .and_then(Value::as_str)
        .filter(|path| !path.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(default_app_config_path)
}

fn path_field(value: &Value) -> PathBuf {
    if let Some(path) = value.as_str().filter(|path| !path.trim().is_empty()) {
        return PathBuf::from(path);
    }
    path_or_default(value)
}

fn roots_from(value: &Value) -> Vec<PathBuf> {
    value
        .get("extraRoots")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(PathBuf::from)
                .collect()
        })
        .unwrap_or_default()
}

fn ids_from(value: &Value) -> Vec<String> {
    value
        .get("skillIds")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

/// 读取统一应用配置并返回合并预设。
/// 输入：`{"path":"..."}`（缺省走默认路径，也兼容直接传路径字符串）；输出：`{ok, config, presets}`。
#[no_mangle]
pub extern "C" fn clipforge_core_load_app_config(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let cfg = load_app_config(&path_field(&value));
        Ok(config_response_value(&cfg))
    })
}

/// 按顶层字段补丁更新统一配置并原子落盘。
/// 输入：`{"path":"...","patch":{...}}`（也兼容 path 与补丁字段扁平合并）；输出：`{ok, config, presets}`。
#[no_mangle]
pub extern "C" fn clipforge_core_patch_app_config(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let patch = match value.get("patch") {
            Some(patch) => patch.clone(),
            None => {
                let mut object = value
                    .as_object()
                    .cloned()
                    .ok_or_else(|| "patch must be a JSON object".to_string())?;
                object.remove("path");
                Value::Object(object)
            }
        };
        let cfg = patch_app_config(&path_or_default(&value), &patch)?;
        Ok(config_response_value(&cfg))
    })
}

/// 扫描本地 Skills 目录（默认根 + extraRoots，深度 ≤2，只读）。
/// 输入：`{}` 或 `{"extraRoots":["..."]}`；输出：`{ok, skills:[SkillInfo...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_scan_skills(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        Ok(json!({ "ok": true, "skills": scan_skills(&roots_from(&value)) }))
    })
}

/// 把指定 Skill 安装为提示词模板与插件记录（幂等原子写入）。
/// 输入：`{"path":"...","skillIds":["..."],"extraRoots":["..."]}`；
/// 输出：`{ok, config, presets, installed}`。
#[no_mangle]
pub extern "C" fn clipforge_core_install_skills(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let (cfg, installed) =
            install_skills_as_templates(&path_or_default(&value), &ids_from(&value), &roots_from(&value))?;
        let mut response = config_response_value(&cfg);
        if let Some(object) = response.as_object_mut() {
            object.insert("installed".to_string(), json!(installed));
        }
        Ok(response)
    })
}

/// 校验模型输出是否可安全自动复制。
/// 输入：`{"original":"...","output":"...","expectRedacted":true}`；
/// 输出：`{ok, validation:OutputValidation}`。
#[no_mangle]
pub extern "C" fn clipforge_core_validate_output(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let output = value
            .get("output")
            .and_then(Value::as_str)
            .ok_or_else(|| "missing string field `output`".to_string())?;
        let original = value.get("original").and_then(Value::as_str).unwrap_or("");
        let expect_redacted = value.get("expectRedacted").and_then(Value::as_bool).unwrap_or(true);
        let validation = validate_output(original, output, expect_redacted);
        Ok(json!({ "ok": true, "validation": validation }))
    })
}

/// 列出 MCP 工具注册表（同一份 `tool_specs()`，按 name 排序）。
/// 输出：`{ok, tools:[McpToolSpec...]}`。
#[no_mangle]
pub extern "C" fn clipforge_core_mcp_list_tools() -> *mut c_char {
    guard(|| Ok(json!({ "ok": true, "tools": tool_specs() })))
}

/// 处理一条 JSON-RPC 2.0 MCP 请求。
/// 输入：`{"path":"...","request":{...}}`（也兼容直接传请求对象）；输出：`{ok, response}`。
#[no_mangle]
pub extern "C" fn clipforge_core_mcp_handle(json: *const c_char) -> *mut c_char {
    guard(|| {
        let value = read_json_input(json)?;
        let (path, request) = if value.get("method").is_some() {
            (default_app_config_path(), value.clone())
        } else {
            let request = value
                .get("request")
                .cloned()
                .ok_or_else(|| "missing field `request`".to_string())?;
            (path_or_default(&value), request)
        };
        let response = handle_mcp_request(&path, &request);
        Ok(json!({ "ok": true, "version": APP_CONFIG_VERSION, "response": response }))
    })
}
