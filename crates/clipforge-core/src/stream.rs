//! OpenAI 兼容 SSE 流式解析与网关 URL 归一化（纯函数 + 脱敏错误码映射）。
//! 供流式输出驱动使用，也为无网络单测覆盖分片/空 delta/reasoning 字段/DONE 提供切口。

use serde::Serialize;
use serde_json::Value;

/// 单条 SSE `data:` 负载的解析结果。
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum SseChunkOutcome {
    /// 正文增量文本。
    Delta { text: String },
    /// 收到 `[DONE]` 结束哨兵。
    Done,
    /// 非正文增量（空 delta、仅 reasoning、role 声明等），忽略即可。
    Ignore,
    /// 无法解析的 JSON 片段（仅保留脱敏摘要）。
    Malformed { reason: String },
}

/// 归一化 OpenAI 兼容聊天补全地址：去尾斜杠，已有 `/chat/completions` 不重复拼接。
pub fn normalize_chat_completions_url(base_url: Option<&str>) -> String {
    let raw = base_url
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .unwrap_or("https://api.openai.com/v1");
    let trimmed = raw.trim_end_matches('/');
    if trimmed.ends_with("/chat/completions") {
        trimmed.to_string()
    } else {
        format!("{trimmed}/chat/completions")
    }
}

/// 解析单条 OpenAI 兼容 SSE `data:` 文本。
/// 边界：跳过 `reasoning_content` 等非正文增量，避免思考过程混入最终提示词。
pub fn parse_sse_chunk(data: &str) -> SseChunkOutcome {
    let trimmed = data.trim();
    if trimmed.is_empty() {
        return SseChunkOutcome::Ignore;
    }
    if trimmed == "[DONE]" {
        return SseChunkOutcome::Done;
    }
    let parsed: Value = match serde_json::from_str(trimmed) {
        Ok(value) => value,
        Err(_) => return SseChunkOutcome::Malformed { reason: "invalid_sse_json".to_string() },
    };
    let Some(delta_content) = parsed
        .get("choices")
        .and_then(Value::as_array)
        .and_then(|choices| choices.first())
        .and_then(|choice| choice.get("delta"))
        .and_then(|delta| delta.get("content"))
    else {
        return SseChunkOutcome::Ignore;
    };
    if let Some(text) = delta_content.as_str() {
        return if text.is_empty() {
            SseChunkOutcome::Ignore
        } else {
            SseChunkOutcome::Delta { text: text.to_string() }
        };
    }
    if let Some(parts) = delta_content.as_array() {
        let joined: String = parts
            .iter()
            .filter_map(|part| part.get("text").and_then(Value::as_str))
            .collect();
        return if joined.is_empty() {
            SseChunkOutcome::Ignore
        } else {
            SseChunkOutcome::Delta { text: joined }
        };
    }
    SseChunkOutcome::Ignore
}

/// 把 HTTP 状态码映射为脱敏错误码与可读中文提示，绝不透传响应体、URL 凭据或 API Key。
pub fn map_http_status_error(status: u16) -> (&'static str, &'static str) {
    match status {
        401 | 403 => ("auth_failed", "模型服务鉴权失败，请检查设置中的 API Key。"),
        404 => ("endpoint_not_found", "模型接口地址不存在，请检查 Base URL。"),
        429 => ("rate_limited", "请求过于频繁或额度不足，请稍后重试。"),
        500..=599 => ("upstream_error", "模型服务暂时不可用，请稍后重试。"),
        _ => ("request_failed", "模型请求失败，请检查配置后重试。"),
    }
}
