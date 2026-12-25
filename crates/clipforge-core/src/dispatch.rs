//! 非对话式外部 Agent 派发载荷构造：Claude Code（MCP JSON）、Cursor（安全 URL DeepLink
//! 或文本指令）、Codex CLI（非交互 stdin prompt）、Apple 备忘录（HTML 富文本安全转义）。
//! 全部目标均支持 `redact_before_send`：先做凭据脱敏，再把结果塞进载荷。

use serde::{Deserialize, Serialize};

use crate::guard::{detect_secrets, redact_secrets};

/// 外部派发目标。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum DispatchTarget {
    #[serde(rename = "claude_code", alias = "claude", alias = "Claude Code")]
    ClaudeCode,
    #[serde(rename = "cursor", alias = "Cursor")]
    Cursor,
    #[serde(rename = "codex_cli", alias = "codex", alias = "Codex CLI")]
    CodexCli,
    #[serde(rename = "apple_notes", alias = "notes", alias = "Apple Notes", alias = "Apple 备忘录")]
    AppleNotes,
}

impl DispatchTarget {
    /// 稳定的 wire 名称（与 serde 序列化值一致）。
    pub fn as_str(self) -> &'static str {
        match self {
            Self::ClaudeCode => "claude_code",
            Self::Cursor => "cursor",
            Self::CodexCli => "codex_cli",
            Self::AppleNotes => "apple_notes",
        }
    }
}

/// 派发请求：目标 + 原内容 + 是否在派发前先脱敏。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DispatchRequest {
    pub target: DispatchTarget,
    #[serde(default)]
    pub content: String,
    #[serde(default)]
    pub redact_before_send: bool,
}

/// 构造好的派发载荷；`payload_kind` 告诉壳层如何消费 `payload`：
/// `mcp_json` / `cursor_deeplink` / `cursor_text` / `stdin_prompt` / `html`。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DispatchPayload {
    pub target: DispatchTarget,
    pub payload_kind: String,
    pub payload: String,
    /// 是否实际执行了脱敏（开启了开关且命中至少一处凭据）。
    pub redacted: bool,
    /// 命中的凭据数量（未开启脱敏时为 0）。
    pub redacted_count: usize,
}

/// Cursor DeepLink 的安全长度上限；超过后改用文本指令载荷，避免系统截断超长 URL。
const MAX_CURSOR_DEEPLINK_LEN: usize = 6_000;

/// 把任意文本编码进 Cursor 官方 DeepLink 的 `text` 查询参数（RFC 3986 百分号编码，
/// 只保留 unreserved 字符，空格编码为 `%20`，杜绝注入额外 query / fragment）。
pub fn cursor_deeplink(text: &str) -> String {
    let mut out = String::from("cursor://anysphere.cursor-deeplink/prompt?text=");
    for &byte in text.as_bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

/// HTML 富文本安全转义：处理 `& < > " '` 五个危险字符，防标签/属性注入。
pub fn escape_html(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for ch in text.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            other => out.push(other),
        }
    }
    out
}

/// Apple 备忘录载荷：安全转义后的 HTML 片段，保留换行（`<br>`）。
fn notes_html(text: &str) -> String {
    let mut html = String::from(
        "<div style=\"font-family:-apple-system,sans-serif;font-size:14px;line-height:1.6\">",
    );
    for (index, line) in text.split('\n').enumerate() {
        if index > 0 {
            html.push_str("<br>");
        }
        html.push_str(&escape_html(line.trim_end_matches('\r')));
    }
    html.push_str("</div>");
    html
}

/// Claude Code MCP JSON-RPC `tools/call` 载荷（按字面字符串序列化为 JSON）。
fn claude_mcp_payload(text: &str) -> String {
    let value = serde_json::json!({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {
            "name": "clipforge_dispatch",
            "arguments": { "target": "claude_code", "content": text }
        }
    });
    serde_json::to_string(&value).unwrap_or_else(|_| "{}".to_string())
}

/// 构造派发载荷；若 `redact_before_send` 为真，先调用凭据脱敏再生成目标格式。
pub fn build_dispatch(request: &DispatchRequest) -> DispatchPayload {
    let (text, redacted_count) = if request.redact_before_send {
        let count = detect_secrets(&request.content).len();
        (redact_secrets(&request.content), count)
    } else {
        (request.content.clone(), 0)
    };
    let (payload_kind, payload) = match request.target {
        DispatchTarget::ClaudeCode => ("mcp_json".to_string(), claude_mcp_payload(&text)),
        DispatchTarget::Cursor => {
            let deep_link = cursor_deeplink(&text);
            if deep_link.len() <= MAX_CURSOR_DEEPLINK_LEN {
                ("cursor_deeplink".to_string(), deep_link)
            } else {
                let fallback = format!("请在 Cursor 中处理以下内容：\n\n{text}");
                ("cursor_text".to_string(), fallback)
            }
        }
        DispatchTarget::CodexCli => ("stdin_prompt".to_string(), text),
        DispatchTarget::AppleNotes => ("html".to_string(), notes_html(&text)),
    };
    DispatchPayload {
        target: request.target,
        payload_kind,
        payload,
        redacted: request.redact_before_send && redacted_count > 0,
        redacted_count,
    }
}
