//! 标准 MCP stdio 服务端：逐行读 stdin JSON-RPC 2.0，调用 `mcp_registry::handle_mcp_request`，
//! 有响应则单行写 stdout 并 flush。支持 `--config <path>` 或 `CLIPFORGE_NATIVE_CONFIG`。

use std::io::{self, BufRead, Write};
use std::path::PathBuf;

use clipforge_core::app_config::default_app_config_path;
use clipforge_core::mcp_registry::handle_mcp_request;
use serde_json::{json, Value};

/// 解析命令行参数：仅支持 `--config <path>` / `--config=<path>`，缺省走统一默认路径。
fn parse_config_path() -> PathBuf {
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == "--config" {
            if let Some(path) = args.next() {
                return PathBuf::from(path);
            }
        } else if let Some(path) = arg.strip_prefix("--config=") {
            if !path.is_empty() {
                return PathBuf::from(path);
            }
        }
    }
    default_app_config_path()
}

fn write_line(stdout: &mut impl Write, value: &Value) {
    if let Ok(text) = serde_json::to_string(value) {
        let _ = writeln!(stdout, "{text}");
        let _ = stdout.flush();
    }
}

fn main() {
    let config_path = parse_config_path();
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut stdout = stdout.lock();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let request: Value = match serde_json::from_str(trimmed) {
            Ok(value) => value,
            Err(error) => {
                write_line(
                    &mut stdout,
                    &json!({
                        "jsonrpc": "2.0",
                        "id": null,
                        "error": { "code": -32700, "message": format!("parse error: {error}") }
                    }),
                );
                continue;
            }
        };
        if let Some(response) = handle_mcp_request(&config_path, &request) {
            write_line(&mut stdout, &response);
        }
    }
}
