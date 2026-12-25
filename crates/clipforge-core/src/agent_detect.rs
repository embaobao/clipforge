//! 本地 Agent CLI 探测：识别 omp / pi / claude / codex 可执行文件与协议能力，
//! 供壳层选择 ACP stdio、pi CLI 或普通 CLI/MCP 派发通道。

use std::env;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// 协议常量：ACP over stdio JSON-RPC。
pub const PROTOCOL_ACP_STDIO: &str = "acp_stdio";
/// 协议常量：pi CLI JSON 输出。
pub const PROTOCOL_PI_JSON: &str = "pi_json";
/// 协议常量：普通 CLI 打印输出。
pub const PROTOCOL_CLI_PRINT: &str = "cli_print";
/// 协议常量：MCP。
pub const PROTOCOL_MCP: &str = "mcp";

/// 探测到的本地 Agent CLI 描述（camelCase 序列化，同时兼容 snake_case 读取）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DetectedAgent {
    /// 稳定标识（如 "omp" / "pi" / "claude" / "codex"）。
    pub id: String,
    /// 面向用户展示的名称。
    pub label: String,
    /// 推荐调用协议："acp_stdio" | "pi_json" | "cli_print" | "mcp"。
    pub protocol: String,
    /// 可执行文件绝对路径；未安装时为 None。
    #[serde(alias = "binary_path")]
    pub binary_path: Option<String>,
    /// 本机是否找到该可执行文件。
    pub available: bool,
    /// 是否支持 ACP stdio 协议。
    #[serde(alias = "supports_acp")]
    pub supports_acp: bool,
}

/// 除 PATH 外额外搜索的常见 macOS/Unix 安装目录。
fn extra_bin_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(home) = env::var_os("HOME") {
        let home = PathBuf::from(home);
        dirs.push(home.join(".bun/bin"));
        dirs.push(home.join(".local/bin"));
        dirs.push(home.join(".local/share/fnm/aliases/default/bin"));
    }
    dirs.push(PathBuf::from("/opt/homebrew/bin"));
    dirs
}

/// 判断路径是否为可执行文件（Unix 检查可执行位）。
fn is_executable(path: &Path) -> bool {
    let Ok(meta) = fs::metadata(path) else {
        return false;
    };
    if !meta.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

/// 在 PATH 与常见安装目录中查找可执行文件；name 含路径分隔符时直接检查该路径。
pub fn find_binary(name: &str) -> Option<String> {
    let name = name.trim();
    if name.is_empty() {
        return None;
    }
    if name.contains('/') || name.contains('\\') {
        let path = PathBuf::from(name);
        return is_executable(&path).then(|| path.to_string_lossy().into_owned());
    }
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Some(path_var) = env::var_os("PATH") {
        dirs.extend(env::split_paths(&path_var));
    }
    for extra in extra_bin_dirs() {
        if !dirs.contains(&extra) {
            dirs.push(extra);
        }
    }
    for dir in dirs {
        let candidate = dir.join(name);
        if is_executable(&candidate) {
            return Some(candidate.to_string_lossy().into_owned());
        }
        #[cfg(windows)]
        {
            for ext in ["exe", "cmd", "bat"] {
                let with_ext = dir.join(format!("{name}.{ext}"));
                if is_executable(&with_ext) {
                    return Some(with_ext.to_string_lossy().into_owned());
                }
            }
        }
    }
    None
}

/// 探测四个本地 Agent CLI；缺失任一 CLI 只标记 available=false，绝不 panic。
pub fn detect_agents() -> Vec<DetectedAgent> {
    // (id, label, protocol, 是否支持 ACP)
    let specs = [
        ("omp", "omp", PROTOCOL_ACP_STDIO, true),
        ("pi", "pi", PROTOCOL_PI_JSON, false),
        ("claude", "Claude Code", PROTOCOL_CLI_PRINT, false),
        ("codex", "Codex CLI", PROTOCOL_CLI_PRINT, false),
    ];
    specs
        .into_iter()
        .map(|(id, label, protocol, acp_capable)| {
            let binary_path = find_binary(id);
            let available = binary_path.is_some();
            DetectedAgent {
                id: id.to_string(),
                label: label.to_string(),
                protocol: protocol.to_string(),
                binary_path,
                available,
                supports_acp: acp_capable && available,
            }
        })
        .collect()
}
