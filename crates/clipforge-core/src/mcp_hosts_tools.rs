//! MCP Hosts 工具实现：7 个 `clipforge.hosts.*` 工具与 C ABI 共用 `hosts::dispatch` 单源逻辑，
//! 默认 `actor: "mcp"`，写入同一份 `hosts.json`、校验器、快照目录与审计日志。

use std::path::Path;

use serde_json::{json, Value};

/// 分发一个 `clipforge.hosts.*` 工具调用，返回 `{ok, ...}` JSON 或错误信息。
pub fn dispatch_hosts_tool(_config_path: &Path, name: &str, args: &Value) -> Result<Value, String> {
    let action = match name {
        "clipforge.hosts.apply" => "apply",
        "clipforge.hosts.backups" => "backups",
        "clipforge.hosts.delete" => "delete",
        "clipforge.hosts.list" => "list",
        "clipforge.hosts.rollback" => "rollback",
        "clipforge.hosts.toggle" => "toggle",
        "clipforge.hosts.upsert" => "upsert",
        other => return Err(format!("unknown tool: {other}")),
    };
    let mut request = match args {
        Value::Object(map) => Value::Object(map.clone()),
        _ => json!({}),
    };
    if let Some(object) = request.as_object_mut() {
        object.insert("action".to_string(), json!(action));
        if !object.contains_key("actor") {
            object.insert("actor".to_string(), json!("mcp"));
        }
    }
    crate::hosts::dispatch(&request, "mcp")
}
