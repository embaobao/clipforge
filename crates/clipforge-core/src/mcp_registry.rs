//! 标准 MCP 工具注册表与 JSON-RPC 2.0 分发：全部工具来自同一份按名排序的 `tool_specs()`，
//! stdio 服务与 FFI 复用同一套注册表，禁止手写第二份定义。

use std::path::Path;
use std::sync::LazyLock;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::app_config::{
    apply_onboard, config_response_value, delete_app_preset, delete_group, load_app_config,
    merged_app_presets, patch_app_config, set_default_gateway, toggle_plugin, upsert_app_preset,
    upsert_gateway, upsert_group, GroupConfig, GatewayConfig,
};
use crate::output_guard::validate_output;
use crate::platform_ops::{cache_lookup, doctor_value, log_recent_value, prepare_translation};
use crate::presets::{
    build_messages, effective_max_chars, PromptPreset,
};
use crate::skills_scan::{install_skills_as_templates, scan_skills};
use crate::translate_pipeline::default_local_gateways;

/// MCP 工具规格（camelCase 序列化）；`version` 随 crate 版本号。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpToolSpec {
    pub name: String,
    pub version: String,
    pub description: String,
    pub input_schema: Value,
}

fn object_schema(properties: Value, required: &[&str]) -> Value {
    json!({
        "type": "object",
        "properties": properties,
        "required": required,
        "additionalProperties": true,
    })
}

fn spec(name: &str, description: &str, input_schema: Value) -> McpToolSpec {
    McpToolSpec {
        name: name.to_string(),
        version: env!("CARGO_PKG_VERSION").to_string(),
        description: description.to_string(),
        input_schema,
    }
}

/// 构建未排序的工具表（仅供 [`tool_specs`] 内部使用）。
fn build_tool_specs() -> Vec<McpToolSpec> {
    let empty = || object_schema(json!({}), &[]);
    let strings = || json!({ "type": "array", "items": { "type": "string" } });
    let hosts = |mut props: Value, required: &[&str]| {
        if let Some(obj) = props.as_object_mut() { obj.insert("actor".into(), json!({"type": "string"})); }
        object_schema(props, required)
    };
    vec![
        spec("clipf.list", "列出最近剪贴板条目（支持 limit/offset/favoriteOnly/tag）",
            object_schema(json!({
                "limit": { "type": "integer" },
                "offset": { "type": "integer" },
                "favoriteOnly": { "type": "boolean" },
                "tag": { "type": "string" }
            }), &[])),
        spec("clipf.search", "全局优先检索剪贴板（支持 query/tag/priorityFavorite/limit）",
            object_schema(json!({
                "query": { "type": "string" },
                "tag": { "type": "string" },
                "priorityFavorite": { "type": "boolean" },
                "limit": { "type": "integer" },
                "offset": { "type": "integer" }
            }), &["query"])),
        spec("clipf.get", "按 id 读取完整剪贴板条目",
            object_schema(json!({ "id": { "type": "string" } }), &["id"])),
        spec("clipf.capture", "写入新剪贴板条目（按内容哈希去重，支持 html/rtf/filePaths）",
            object_schema(json!({
                "content": { "type": "string" },
                "kind": { "type": "string" },
                "title": { "type": "string" },
                "appName": { "type": "string" },
                "tags": strings(),
                "url": { "type": "string" },
                "note": { "type": "string" },
                "html": { "type": "string" },
                "rtf": { "type": "string" },
                "filePaths": strings(),
                "imageFile": { "type": "string" }
            }), &["content"])),
        spec("clipf.update", "更新剪贴板条目正文/收藏/标签/备注",
            object_schema(json!({
                "id": { "type": "string" },
                "content": { "type": "string" },
                "favorite": { "type": "boolean" },
                "tags": strings(),
                "note": { "type": "string" }
            }), &["id"])),
        spec("clipf.delete", "软删剪贴板条目至回收站（收藏受保护）",
            object_schema(json!({ "id": { "type": "string" } }), &["id"])),
        spec("clipf.copy", "读取条目纯文本/富文本供写回并递增 copy_count",
            object_schema(json!({ "id": { "type": "string" } }), &["id"])),
        spec("clipf.merge", "按 id 列表合并拼接成新条目",
            object_schema(json!({
                "ids": strings(),
                "separator": { "type": "string" }
            }), &["ids"])),
        spec("clipforge.config.get", "读取统一配置与合并后的提示词预设", empty()),
        spec("clipforge.config.patch", "按顶层字段补丁更新统一配置并原子落盘",
            object_schema(json!({ "patch": { "type": "object" } }), &[])),
        spec("clipforge.gateways.list", "列出已配置网关元数据（不含明文密钥）", empty()),
        spec("clipforge.gateways.set_default", "把指定网关设为默认",
            object_schema(json!({ "id": { "type": "string" } }), &["id"])),
        spec("clipforge.gateways.upsert", "新增或覆盖网关元数据（拒绝保存明文 API Key）",
            object_schema(json!({ "gateway": { "type": "object" } }), &["gateway"])),
        spec("clipforge.groups.delete", "删除内容分组",
            object_schema(json!({ "id": { "type": "string" } }), &["id"])),
        spec("clipforge.groups.list", "列出内容分组", empty()),
        spec("clipforge.groups.upsert", "新增或覆盖内容分组",
            object_schema(json!({ "group": { "type": "object" } }), &["group"])),
        spec("clipforge.onboard.apply", "一次性应用 Onboard 配置（模板/分组/网关/通道/策略）",
            object_schema(json!({
                "defaultChannel": { "type": "string" },
                "oneClickTemplate": { "type": "boolean" },
                "autoCopyResult": { "type": "boolean" },
                "redactBeforeSend": { "type": "boolean" },
                "groups": { "type": "array" },
                "gateways": { "type": "array" },
                "plugins": { "type": "array" }
            }), &[])),
        spec("clipforge.optimize.preview", "用指定预设组装一次提示词预览",
            object_schema(json!({
                "content": { "type": "string" },
                "presetId": { "type": "string" },
                "customInstruction": { "type": "string" },
                "maxChars": { "type": "integer" }
            }), &["content"])),
        spec("clipforge.output.validate", "校验模型输出是否可安全回写（空/报错/密钥/占位符/截断）",
            object_schema(json!({
                "original": { "type": "string" },
                "output": { "type": "string" },
                "expectRedacted": { "type": "boolean" }
            }), &["output"])),
        spec("clipforge.plugins.list", "列出已安装的 Skill 插件", empty()),
        spec("clipforge.plugins.toggle", "启用/停用某个 Skill 插件",
            object_schema(json!({
                "id": { "type": "string" },
                "enabled": { "type": "boolean" }
            }), &["id"])),
        spec("clipforge.presets.delete", "删除自定义预设或禁用内置预设",
            object_schema(json!({ "presetId": { "type": "string" } }), &["presetId"])),
        spec("clipforge.presets.list", "列出合并后的提示词预设", empty()),
        spec("clipforge.presets.upsert", "新增或覆盖自定义提示词预设",
            object_schema(json!({ "preset": { "type": "object" } }), &["preset"])),
        spec("clipforge.skills.install_as_templates", "把本地 Skill 安装为提示词模板与插件记录",
            object_schema(json!({
                "skillIds": strings(),
                "extraRoots": strings()
            }), &[])),
        spec("clipforge.skills.scan", "扫描本地 Skills 目录（深度 ≤2）",
            object_schema(json!({ "extraRoots": strings() }), &[])),
        spec("clipforge.llm.local_gateways", "列出内置本地 OpenAI 兼容网关（Ollama / LM Studio / Magpie）",
            empty()),
        spec("clipforge.logs.recent", "倒序读取最近审计日志并返回 p50/p95 统计",
            object_schema(json!({
                "limit": { "type": "integer" },
                "plugin": { "type": "string" },
                "logDir": { "type": "string" }
            }), &[])),
        spec("clipforge.plugins.doctor", "能力插件体检：启用态、已配置网关数、权限提示与关联 MCP 工具数",
            empty()),
        spec("clipforge.translate.cache_lookup", "查询翻译缓存（按 key 或 text+model+targetLang 计算键）",
            object_schema(json!({
                "key": { "type": "string" },
                "text": { "type": "string" },
                "model": { "type": "string" },
                "targetLang": { "type": "string" },
                "translateCodeComments": { "type": "boolean" },
                "ttlDays": { "type": "integer" },
                "dbPath": { "type": "string" }
            }), &[])),
        spec("clipforge.translate.prepare", "翻译准备：策略判定 + 遮罩 + 防注入包裹 + 缓存键 + 查缓存",
            object_schema(json!({
                "text": { "type": "string" },
                "policy": { "type": "object" },
                "targetLang": { "type": "string" },
                "model": { "type": "string" },
                "translateCodeComments": { "type": "boolean" },
                "cacheTtlDays": { "type": "integer" },
                "dbPath": { "type": "string" },
                "useCache": { "type": "boolean" }
            }), &["text"])),
        spec("clipforge.hosts.apply", "合并启用方案写入目标 hosts（支持 previewOnly）", hosts(json!({"previewOnly":{"type":"boolean"}}), &[])),
        spec("clipforge.hosts.backups", "按时间倒序列出 hosts 回滚快照", hosts(json!({}), &[])),
        spec("clipforge.hosts.delete", "删除指定 Hosts 方案", hosts(json!({"id":{"type":"string"}}), &["id"])),
        spec("clipforge.hosts.list", "列出 Hosts 方案、分组汇总、托管区块预览与授权状态（支持 group 过滤）",
            hosts(json!({"group":{"type":"string","description":"可选：按有效分组名过滤"}}), &[])),
        spec("clipforge.hosts.rollback", "从快照恢复 hosts（缺省取最新，回滚前自动安全备份）", hosts(json!({"id":{"type":"string"}}), &[])),
        spec("clipforge.hosts.toggle", "启停 Hosts 方案（按 id 单方案或按 group 一键开关整组）并可选立即热应用",
            hosts(json!({"id":{"type":"string","description":"单方案模式：方案 id"},
                "group":{"type":"string","description":"整组模式（不传 id 时）：有效分组名"},
                "enabled":{"type":"boolean"},"apply":{"type":"boolean"}}), &[])),
        spec("clipforge.hosts.upsert", "新增/编辑本地或远程 Hosts 方案（支持 profile.group 分组）并可选立即热应用", hosts(json!({
            "id":{"type":"string"},"title":{"type":"string"},"content":{"type":"string"},"kind":{"type":"string"},
            "remoteUrl":{"type":"string"},"group":{"type":"string"},"enabled":{"type":"boolean"},"apply":{"type":"boolean"},"profile":{"type":"object"}
        }), &[])),
    ]
}

/// 唯一工具注册表：按 `name` 字典序稳定排序并去重，MCP 列表与分发共用。
pub fn tool_specs() -> Vec<McpToolSpec> {
    static SPECS: LazyLock<Vec<McpToolSpec>> = LazyLock::new(|| {
        let mut specs = build_tool_specs();
        specs.sort_by(|a, b| a.name.cmp(&b.name));
        specs.dedup_by(|a, b| a.name == b.name);
        specs
    });
    SPECS.clone()
}

fn str_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing string field `{key}`"))
}

fn string_list(args: &Value, key: &str) -> Vec<String> {
    args.get(key)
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

fn nested_or_flat(args: &Value, key: &str) -> Value {
    args.get(key).cloned().unwrap_or_else(|| args.clone())
}

/// 分发一次 MCP 工具调用：全部工具都落盘到统一配置单源或走纯函数校验。
pub fn dispatch_tool(config_path: &Path, name: &str, args: &Value) -> Result<Value, String> {
    match name {
        "clipforge.config.get" => Ok(config_response_value(&load_app_config(config_path))),
        "clipforge.config.patch" => {
            let patch = nested_or_flat(args, "patch");
            let cfg = patch_app_config(config_path, &patch)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.gateways.list" => {
            let cfg = load_app_config(config_path);
            Ok(json!({ "ok": true, "gateways": cfg.gateways }))
        }
        "clipforge.gateways.set_default" => {
            let cfg = set_default_gateway(config_path, str_arg(args, "id")?)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.gateways.upsert" => {
            let gateway: GatewayConfig = serde_json::from_value(nested_or_flat(args, "gateway"))
                .map_err(|e| format!("invalid gateway: {e}"))?;
            let cfg = upsert_gateway(config_path, gateway)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.groups.list" => {
            let cfg = load_app_config(config_path);
            Ok(json!({ "ok": true, "groups": cfg.groups }))
        }
        "clipforge.groups.upsert" => {
            let group: GroupConfig = serde_json::from_value(nested_or_flat(args, "group"))
                .map_err(|e| format!("invalid group: {e}"))?;
            let cfg = upsert_group(config_path, group)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.groups.delete" => {
            let cfg = delete_group(config_path, str_arg(args, "id")?)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.onboard.apply" => {
            let payload = args.get("payload").cloned().unwrap_or_else(|| args.clone());
            let cfg = apply_onboard(config_path, &payload)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.optimize.preview" => optimize_preview(config_path, args),
        "clipforge.output.validate" => validate_tool(config_path, args),
        "clipforge.plugins.list" => {
            let cfg = load_app_config(config_path);
            Ok(json!({ "ok": true, "plugins": cfg.plugins }))
        }
        "clipforge.plugins.toggle" => {
            let enabled = args.get("enabled").and_then(Value::as_bool);
            let cfg = toggle_plugin(config_path, str_arg(args, "id")?, enabled)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.presets.list" => {
            let cfg = load_app_config(config_path);
            Ok(json!({ "ok": true, "presets": merged_app_presets(&cfg) }))
        }
        "clipforge.presets.upsert" => {
            let preset: PromptPreset = serde_json::from_value(nested_or_flat(args, "preset"))
                .map_err(|e| format!("invalid preset: {e}"))?;
            let cfg = upsert_app_preset(config_path, preset)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.presets.delete" => {
            let id = args
                .get("presetId")
                .or_else(|| args.get("preset_id"))
                .or_else(|| args.get("id"))
                .and_then(Value::as_str)
                .ok_or_else(|| "missing string field `presetId`".to_string())?;
            let cfg = delete_app_preset(config_path, id)?;
            Ok(config_response_value(&cfg))
        }
        "clipforge.skills.scan" => {
            let roots: Vec<std::path::PathBuf> =
                string_list(args, "extraRoots").into_iter().map(Into::into).collect();
            Ok(json!({ "ok": true, "skills": scan_skills(&roots) }))
        }
        "clipforge.skills.install_as_templates" => {
            let ids = string_list(args, "skillIds");
            let roots: Vec<std::path::PathBuf> =
                string_list(args, "extraRoots").into_iter().map(Into::into).collect();
            let (cfg, installed) = install_skills_as_templates(config_path, &ids, &roots)?;
            let mut value = config_response_value(&cfg);
            if let Some(object) = value.as_object_mut() {
                object.insert("installed".to_string(), json!(installed));
            }
            Ok(value)
        }
        "clipforge.llm.local_gateways" => {
            Ok(json!({ "ok": true, "gateways": default_local_gateways() }))
        }
        "clipforge.logs.recent" => log_recent_value(args),
        "clipforge.plugins.doctor" => {
            let cfg = load_app_config(config_path);
            Ok(doctor_value(&cfg))
        }
        "clipforge.translate.cache_lookup" => {
            let ttl = load_app_config(config_path).translate.cache_ttl_days;
            cache_lookup(args, ttl)
        }
        "clipforge.translate.prepare" => {
            let ttl = load_app_config(config_path).translate.cache_ttl_days;
            prepare_translation(args, ttl)
        }
        name if name.starts_with("clipf.") => {
            crate::mcp_clip_tools::dispatch_clip_tool(config_path, name, args)
        }
        name if name.starts_with("clipforge.hosts.") => {
            crate::mcp_hosts_tools::dispatch_hosts_tool(config_path, name, args)
        }
        other => Err(format!("unknown tool: {other}")),
    }
}

fn optimize_preview(config_path: &Path, args: &Value) -> Result<Value, String> {
    let cfg = load_app_config(config_path);
    let presets = merged_app_presets(&cfg);
    let preset_id = args.get("presetId").and_then(Value::as_str).unwrap_or("structured");
    let preset = presets
        .iter()
        .find(|preset| preset.id == preset_id)
        .ok_or_else(|| format!("preset not found: {preset_id}"))?;
    let content = str_arg(args, "content")?;
    let instruction = args.get("customInstruction").and_then(Value::as_str);
    let max_chars = effective_max_chars(
        args.get("maxChars").and_then(Value::as_u64).map(|n| n as usize),
    );
    let built = build_messages(preset, content, instruction, max_chars);
    Ok(json!({
        "ok": true,
        "presetId": preset.id,
        "system": built.system,
        "userPrompt": built.user_prompt,
        "sentChars": built.sent_chars,
        "totalChars": built.total_chars,
        "truncated": built.truncated,
    }))
}

fn validate_tool(config_path: &Path, args: &Value) -> Result<Value, String> {
    let output = str_arg(args, "output")?;
    let original = args.get("original").and_then(Value::as_str).unwrap_or("");
    let expect_redacted = args
        .get("expectRedacted")
        .and_then(Value::as_bool)
        .unwrap_or_else(|| load_app_config(config_path).redact_before_send);
    let validation = validate_output(original, output, expect_redacted);
    Ok(json!({ "ok": true, "validation": validation }))
}

fn error_response(id: Value, code: i64, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

fn result_response(id: Value, result: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

/// 处理一条 JSON-RPC 2.0 MCP 请求；通知（无 id 或 `notifications/*`）返回 None。
/// 支持 initialize / notifications/initialized / ping / tools/list / tools/call。
pub fn handle_mcp_request(config_path: &Path, request: &Value) -> Option<Value> {
    let Some(object) = request.as_object() else {
        return Some(error_response(Value::Null, -32600, "invalid request"));
    };
    let id = object.get("id").cloned();
    let method = object.get("method").and_then(Value::as_str);
    if id.is_none() {
        return None;
    }
    let id = id.unwrap_or(Value::Null);
    let Some(method) = method else {
        return Some(error_response(id, -32600, "invalid request: missing method"));
    };
    let result = match method {
        "initialize" => Some(json!({
            "protocolVersion": "2024-11-05",
            "capabilities": { "tools": {} },
            "serverInfo": { "name": "clipforge-mcp", "version": env!("CARGO_PKG_VERSION") },
        })),
        "notifications/initialized" => None,
        "ping" => Some(json!({})),
        "tools/list" => Some(json!({ "tools": tool_specs() })),
        "tools/call" => {
            let params = object.get("params").cloned().unwrap_or_else(|| json!({}));
            let Some(tool_name) = params.get("name").and_then(Value::as_str) else {
                return Some(error_response(id, -32602, "invalid params: missing tool name"));
            };
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            if !args.is_object() {
                return Some(error_response(id, -32602, "invalid params: arguments must be object"));
            }
            let (text, is_error) = match dispatch_tool(config_path, tool_name, &args) {
                Ok(value) => (value.to_string(), false),
                Err(message) => (json!({ "ok": false, "error": message }).to_string(), true),
            };
            Some(json!({
                "content": [ { "type": "text", "text": text } ],
                "isError": is_error,
            }))
        }
        other => return Some(error_response(id, -32601, &format!("method not found: {other}"))),
    };
    result.map(|value| result_response(id, value))
}
