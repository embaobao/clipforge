//! 可取消的提示词优化流式运行器（跨端事件契约单源）。
//! 通过 `CancellationToken` 支持秒级取消，并保证所有错误消息均经过脱敏处理。

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use eventsource_stream::Eventsource;
use futures::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::json;
use tokio_util::sync::CancellationToken;

use super::guard::{find_missing_placeholders, redact_secrets};
use super::presets::{build_messages, effective_max_chars, find_preset};
use super::stream::{map_http_status_error, normalize_chat_completions_url, parse_sse_chunk, SseChunkOutcome};

/// 请求超时时间（单次提示词优化总连接 + 等待响应头上限）。
const REQUEST_TIMEOUT_SECS: u64 = 60;

/// 运行时解析出的最小 OpenAI 兼容网关配置（从 `agent::pi::agent_resolve_pi_provider` 转换而来）。
#[derive(Clone, Debug)]
pub(crate) struct OptimizerProvider {
    pub(crate) model_id: String,
    pub(crate) base_url: Option<String>,
    pub(crate) api_key: Option<String>,
}

/// 提示词优化启动请求载荷（camelCase，与前端 `PromptOptimizeRequest` 对齐）。
#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PromptOptimizeRequest {
    pub(crate) request_id: Option<String>,
    #[allow(dead_code)]
    pub(crate) clip_id: Option<String>,
    pub(crate) content: String,
    pub(crate) preset_id: String,
    pub(crate) custom_instruction: Option<String>,
    #[allow(dead_code)]
    pub(crate) provider_id: Option<String>,
    pub(crate) redact_before_send: Option<bool>,
    pub(crate) max_chars: Option<usize>,
}

/// 流式事件载荷（标签联合 `type`，Tauri Channel 与未来 UniFFI / IPC 同构）。
#[derive(Clone, Debug, Serialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub(crate) enum PromptOptimizeEvent {
    #[serde(rename_all = "camelCase")]
    Started {
        request_id: String,
        model: String,
        preset_id: String,
        sent_chars: usize,
        total_chars: usize,
        truncated: bool,
    },
    #[serde(rename_all = "camelCase")]
    Delta { request_id: String, text: String },
    #[serde(rename_all = "camelCase")]
    Done {
        request_id: String,
        optimized_content: String,
        duration_ms: u64,
        missing_placeholders: Vec<String>,
    },
    #[serde(rename_all = "camelCase")]
    Error {
        request_id: String,
        code: String,
        safe_message: String,
    },
    #[serde(rename_all = "camelCase")]
    Cancelled { request_id: String },
}

fn active_requests() -> &'static Mutex<HashMap<String, (u64, CancellationToken)>> {
    static ACTIVE: OnceLock<Mutex<HashMap<String, (u64, CancellationToken)>>> = OnceLock::new();
    ACTIVE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 注册在途请求并返回 `(seq, token)`；重复 id 会先取消旧令牌防止竞态。
pub(crate) fn register_request(request_id: &str) -> (u64, CancellationToken) {
    use std::sync::atomic::{AtomicU64, Ordering};
    static SEQ: AtomicU64 = AtomicU64::new(1);
    let seq = SEQ.fetch_add(1, Ordering::Relaxed);
    let token = CancellationToken::new();
    if let Ok(mut map) = active_requests().lock() {
        if let Some((_, prev)) = map.insert(request_id.to_string(), (seq, token.clone())) {
            prev.cancel();
        }
    }
    (seq, token)
}

/// 取消指定在途请求；命中并触发返回 true。
pub(crate) fn cancel_request(request_id: &str) -> bool {
    if let Ok(mut map) = active_requests().lock() {
        if let Some((_, token)) = map.remove(request_id) {
            token.cancel();
            return true;
        }
    }
    false
}

/// 请求结束后从活跃表清理令牌（按注册序列号比对，不误删同 id 新请求）。
pub(crate) fn finish_request(request_id: &str, seq: u64) {
    if let Ok(mut map) = active_requests().lock() {
        if map.get(request_id).is_some_and(|(cur_seq, _)| *cur_seq == seq) {
            map.remove(request_id);
        }
    }
}

/// 执行一次流式提示词优化，通过 `emit` 回调吐出事件；调用方负责结束时清理令牌。
pub(crate) async fn run_optimize_stream<F>(
    request_id: String,
    req: PromptOptimizeRequest,
    provider: OptimizerProvider,
    token: CancellationToken,
    mut emit: F,
) where
    F: FnMut(PromptOptimizeEvent),
{
    let started_at = Instant::now();
    let Some(preset) = find_preset(&req.preset_id) else {
        emit(PromptOptimizeEvent::Error {
            request_id,
            code: "unknown_preset".to_string(),
            safe_message: "未找到指定的优化预设。".to_string(),
        });
        return;
    };
    let source_for_send = if req.redact_before_send.unwrap_or(false) {
        redact_secrets(&req.content)
    } else {
        req.content.clone()
    };
    if source_for_send.trim().is_empty() {
        emit(PromptOptimizeEvent::Error {
            request_id,
            code: "empty_content".to_string(),
            safe_message: "内容为空，无法执行优化。".to_string(),
        });
        return;
    }
    let max_chars = effective_max_chars(req.max_chars);
    let built = build_messages(&preset, &source_for_send, req.custom_instruction.as_deref(), max_chars);
    emit(PromptOptimizeEvent::Started {
        request_id: request_id.clone(),
        model: provider.model_id.clone(),
        preset_id: preset.id.clone(),
        sent_chars: built.sent_chars,
        total_chars: built.total_chars,
        truncated: built.truncated,
    });

    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(REQUEST_TIMEOUT_SECS))
        .build()
    {
        Ok(client) => client,
        Err(_) => {
            emit(PromptOptimizeEvent::Error {
                request_id,
                code: "http_client_init".to_string(),
                safe_message: "初始化网络客户端失败。".to_string(),
            });
            return;
        }
    };
    let url = normalize_chat_completions_url(provider.base_url.as_deref());
    let mut builder = client.post(url).json(&json!({
        "model": provider.model_id,
        "stream": true,
        "messages": [
            { "role": "system", "content": built.system },
            { "role": "user", "content": built.user_prompt }
        ]
    }));
    if let Some(key) = provider.api_key.as_deref().filter(|value| !value.trim().is_empty()) {
        builder = builder.bearer_auth(key);
    }

    let response = tokio::select! {
        _ = token.cancelled() => {
            emit(PromptOptimizeEvent::Cancelled { request_id });
            return;
        }
        res = builder.send() => match res {
            Ok(resp) => resp,
            Err(err) => {
                let code = if err.is_timeout() { "timeout" } else { "network_error" };
                let msg = if err.is_timeout() { "请求超时，请稍后重试。" } else { "网络请求失败，请检查网关与连接。" };
                emit(PromptOptimizeEvent::Error { request_id, code: code.to_string(), safe_message: msg.to_string() });
                return;
            }
        }
    };

    if !response.status().is_success() {
        let (code, msg) = map_http_status_error(response.status().as_u16());
        emit(PromptOptimizeEvent::Error {
            request_id,
            code: code.to_string(),
            safe_message: msg.to_string(),
        });
        return;
    }

    let mut events = response.bytes_stream().eventsource();
    let mut accumulated = String::new();
    let mut saw_done = false;
    loop {
        let next = tokio::select! {
            _ = token.cancelled() => {
                emit(PromptOptimizeEvent::Cancelled { request_id });
                return;
            }
            item = events.next() => item,
        };
        let Some(item) = next else { break };
        match item {
            Ok(event) => match parse_sse_chunk(&event.data) {
                SseChunkOutcome::Delta(text) => {
                    accumulated.push_str(&text);
                    emit(PromptOptimizeEvent::Delta { request_id: request_id.clone(), text });
                }
                SseChunkOutcome::Done => {
                    saw_done = true;
                    break;
                }
                SseChunkOutcome::Ignore | SseChunkOutcome::Malformed(_) => {}
            },
            Err(_) => {
                emit(PromptOptimizeEvent::Error {
                    request_id,
                    code: "stream_error".to_string(),
                    safe_message: "流式读取中断，请重试。".to_string(),
                });
                return;
            }
        }
    }

    let optimized = accumulated.trim().to_string();
    if optimized.is_empty() && !saw_done {
        emit(PromptOptimizeEvent::Error {
            request_id,
            code: "empty_response".to_string(),
            safe_message: "模型未返回有效内容。".to_string(),
        });
        return;
    }
    let missing_placeholders = find_missing_placeholders(&req.content, &optimized);
    emit(PromptOptimizeEvent::Done {
        request_id,
        optimized_content: optimized,
        duration_ms: started_at.elapsed().as_millis() as u64,
        missing_placeholders,
    });
}

/// 生成递增请求 id（前端未传时兜底）。
pub(crate) fn next_request_id() -> String {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(1);
    format!("po_{}", COUNTER.fetch_add(1, Ordering::Relaxed))
}
