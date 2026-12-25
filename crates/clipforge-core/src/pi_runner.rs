//! pi CLI 运行器：`pi -p --no-session --no-tools [--model M] [--system-prompt S]
//! [--thinking L] <prompt>`，支持 `--mode json` 事件流与纯文本 stdout，
//! 同样支持发送前脱敏、超时强杀回收与占位符丢失校验。

use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::acp_client::{
    elapsed_ms, prepare_prompt, resolve_program, sanitize_error, AgentRunResult,
    DEFAULT_TIMEOUT_SECS,
};
use crate::guard::find_missing_placeholders;
use crate::stream_run::{
    delta_event, done_event, phase_event, register_run, resolve_run_id, CANCELLED_ERROR,
};

/// pi CLI 调用请求。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PiRunRequest {
    /// 用户提示词（兼容 content / userPrompt 别名）。
    #[serde(default, alias = "content", alias = "userPrompt", alias = "user_prompt")]
    pub prompt: String,
    /// 可执行文件名或路径；缺省 "pi"。
    #[serde(default)]
    pub command: Option<String>,
    /// 模型名，透传 `--model`。
    #[serde(default)]
    pub model: Option<String>,
    /// 系统提示词，透传 `--system-prompt`。
    #[serde(default, alias = "system_prompt")]
    pub system_prompt: Option<String>,
    /// 思考强度，透传 `--thinking`。
    #[serde(default)]
    pub thinking: Option<String>,
    /// 输出模式，透传 `--mode`（如 "json"）。
    #[serde(default)]
    pub mode: Option<String>,
    /// 子进程工作目录。
    #[serde(default)]
    pub cwd: Option<String>,
    /// 结果中展示的 agent 名称；缺省取 command 文件名。
    #[serde(default)]
    pub agent: Option<String>,
    /// 发送前是否先调用 guard::redact_secrets 脱敏。
    #[serde(default, alias = "redact_before_send")]
    pub redact_before_send: bool,
    /// 超时秒数，缺省 60；超时后 kill 子进程并回收。
    #[serde(default, alias = "timeout_secs")]
    pub timeout_secs: Option<u64>,
    /// 流式运行标识，用于事件回传与取消；缺省时自动生成。
    #[serde(default, alias = "run_id")]
    pub run_id: Option<String>,
}

/// 去掉空白后为空的字符串视为未设置。
fn non_empty(value: &Option<String>) -> Option<String> {
    value
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// 构造 pi 参数（不含可执行文件）：固定 `-p --no-session --no-tools`，按需追加选项，末尾为提示词。
fn build_pi_args(
    prompt: &str,
    model: Option<&str>,
    system_prompt: Option<&str>,
    thinking: Option<&str>,
    mode: Option<&str>,
) -> Vec<String> {
    let mut args: Vec<String> = vec![
        "-p".to_string(),
        "--no-session".to_string(),
        "--no-tools".to_string(),
    ];
    if let Some(model) = model {
        args.push("--model".to_string());
        args.push(model.to_string());
    }
    if let Some(system_prompt) = system_prompt.filter(|s| !s.is_empty()) {
        args.push("--system-prompt".to_string());
        args.push(system_prompt.to_string());
    }
    if let Some(thinking) = thinking {
        args.push("--thinking".to_string());
        args.push(thinking.to_string());
    }
    if let Some(mode) = mode {
        args.push("--mode".to_string());
        args.push(mode.to_string());
    }
    args.push(prompt.to_string());
    args
}

/// 运行一次 pi CLI 提示词（同步兼容路径），错误通过结果字段返回，不 panic。
pub fn run_pi(req: &PiRunRequest) -> AgentRunResult {
    run_pi_common(req, false, |_| {})
}

/// 流式运行 pi CLI：默认启用 `--mode json`，逐行实时回调 delta 并支持取消。
pub fn run_pi_stream(req: &PiRunRequest, on_event: impl FnMut(&Value)) -> AgentRunResult {
    run_pi_common(req, true, on_event)
}

/// pi 同步/流式共用实现：`default_json` 为真时缺省模式自动切到 json。
fn run_pi_common(
    req: &PiRunRequest,
    default_json: bool,
    mut on_event: impl FnMut(&Value),
) -> AgentRunResult {
    let started = Instant::now();
    let run_id = resolve_run_id(req.run_id.as_deref());
    let (cancel_flag, _guard) = register_run(&run_id);
    let command_name = req
        .command
        .clone()
        .filter(|c| !c.trim().is_empty())
        .unwrap_or_else(|| "pi".to_string());
    let agent = req
        .agent
        .clone()
        .filter(|a| !a.trim().is_empty())
        .unwrap_or_else(|| {
            command_name
                .rsplit(['/', '\\'])
                .next()
                .filter(|s| !s.is_empty())
                .unwrap_or("pi")
                .to_string()
        });
    let timeout_secs = req.timeout_secs.unwrap_or(DEFAULT_TIMEOUT_SECS).max(1);
    let deadline = started + Duration::from_secs(timeout_secs);
    let original_prompt = req.prompt.clone();
    let (prompt, prompt_redacted) = prepare_prompt(&original_prompt, req.redact_before_send);
    let (system_prompt, system_redacted) = match &req.system_prompt {
        Some(text) => {
            let (redacted, count) = prepare_prompt(text, req.redact_before_send);
            (Some(redacted), count)
        }
        None => (None, 0),
    };
    let redacted_count = prompt_redacted + system_redacted;
    let mode = non_empty(&req.mode).or_else(|| default_json.then(|| "json".to_string()));
    let protocol = if mode.as_deref() == Some("json") { "pi_json" } else { "cli_print" };

    on_event(&phase_event(&run_id, "spawning", elapsed_ms(started)));
    let mut ttft_ms = None;
    let inner = if prompt.trim().is_empty() {
        Err("user prompt must not be empty".to_string())
    } else {
        resolve_program(&command_name).and_then(|binary| {
            let args = build_pi_args(
                &prompt,
                non_empty(&req.model).as_deref(),
                system_prompt.as_deref(),
                non_empty(&req.thinking).as_deref(),
                mode.as_deref(),
            );
            run_pi_streaming(&binary, &args, req.cwd.as_deref(), deadline, timeout_secs,
                &cancel_flag, &run_id, started, &mut on_event, &mut ttft_ms)
        })
    };

    let (ok, text, error) = match inner {
        Ok(text) => (true, text, None),
        Err(error) => (false, String::new(), Some(error)),
    };
    let cancelled = error.as_deref() == Some(CANCELLED_ERROR);
    let result = AgentRunResult {
        ok,
        agent,
        protocol: protocol.to_string(),
        session_id: None,
        missing_placeholders: find_missing_placeholders(&original_prompt, &text),
        text,
        duration_ms: elapsed_ms(started),
        redacted_count,
        error: error.map(|message| sanitize_error(&message)),
        cancelled,
        ttft_ms,
    };
    on_event(&done_event(&run_id, &result));
    result
}

/// 回收子进程：仍在运行则 kill 再 wait，避免僵尸进程。
fn reap_child(child: &mut Child) {
    if matches!(child.try_wait(), Ok(Some(_))) {
        return;
    }
    let _ = child.kill();
    let _ = child.wait();
}

/// 在截止时间前等待子进程退出；取消或超时都 kill 并回收。
fn wait_child(
    child: &mut Child,
    deadline: Instant,
    timeout_secs: u64,
    cancel_flag: &AtomicBool,
) -> Result<std::process::ExitStatus, String> {
    loop {
        if cancel_flag.load(Ordering::SeqCst) {
            reap_child(child);
            return Err(CANCELLED_ERROR.to_string());
        }
        match child.try_wait() {
            Ok(Some(status)) => return Ok(status),
            Ok(None) => {
                if Instant::now() >= deadline {
                    reap_child(child);
                    return Err(format!("pi timeout after {timeout_secs}s"));
                }
                thread::sleep(Duration::from_millis(5));
            }
            Err(err) => {
                reap_child(child);
                return Err(format!("wait pi process: {err}"));
            }
        }
    }
}

/// 逐行读取 pi stdout 并实时推送 delta；非 JSON 行按纯文本换行拼接。
#[allow(clippy::too_many_arguments)]
fn run_pi_streaming(binary: &str, args: &[String], cwd: Option<&str>, deadline: Instant,
    timeout_secs: u64, cancel_flag: &AtomicBool, run_id: &str, started: Instant,
    on_event: &mut dyn FnMut(&Value), ttft_ms: &mut Option<u64>) -> Result<String, String> {
    let mut command = Command::new(binary);
    command.args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    if let Some(dir) = cwd.map(str::trim).filter(|d| !d.is_empty()) {
        command.current_dir(dir);
    }
    let mut child = command.spawn().map_err(|e| format!("failed to start {binary}: {e}"))?;
    let stdout = child.stdout.take().ok_or("failed to capture stdout")?;
    on_event(&phase_event(run_id, "waiting_first_token", elapsed_ms(started)));
    let (tx, rx) = mpsc::channel::<Result<String, String>>();
    thread::spawn(move || {
        let reader = BufReader::new(stdout);
        for line in reader.lines() {
            let item = line.map_err(|e| format!("read pi stdout: {e}"));
            let failed = item.is_err();
            if tx.send(item).is_err() || failed {
                break;
            }
        }
    });

    let mut plain_lines: Vec<String> = Vec::new();
    let mut plain_emitted = false;
    let mut delta_text = String::new();
    let mut final_text: Option<String> = None;
    let mut emitted = String::new();
    let mut parsed_any = false;
    let outcome: Result<(), String> = loop {
        if cancel_flag.load(Ordering::SeqCst) {
            break Err(CANCELLED_ERROR.to_string());
        }
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            break Err(format!("pi timeout after {timeout_secs}s"));
        };
        match rx.recv_timeout(remaining.min(Duration::from_millis(40))) {
            Ok(Ok(line)) => {
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    if plain_emitted { emit_pi_delta(on_event, run_id, started, ttft_ms, &mut emitted, "\n"); }
                    plain_lines.push(line);
                    continue;
                }
                match serde_json::from_str::<Value>(trimmed) {
                    Ok(value) => {
                        parsed_any = true;
                        if let Some(delta) = extract_delta(&value).filter(|text| !text.is_empty()) {
                            delta_text.push_str(&delta);
                            emit_pi_delta(on_event, run_id, started, ttft_ms, &mut emitted, &delta);
                        }
                        if let Some(text) = extract_final_message(&value).filter(|t| !t.is_empty()) {
                            if emitted.is_empty() {
                                emit_pi_delta(on_event, run_id, started, ttft_ms, &mut emitted, &text);
                            } else if text.starts_with(emitted.as_str()) && text.len() > emitted.len() {
                                let suffix = &text[emitted.len()..];
                                emit_pi_delta(on_event, run_id, started, ttft_ms, &mut emitted, suffix);
                            }
                            final_text = Some(text);
                        }
                    }
                    Err(_) => {
                        let chunk = if plain_emitted { format!("\n{line}") } else { line.clone() };
                        emit_pi_delta(on_event, run_id, started, ttft_ms, &mut emitted, &chunk);
                        plain_emitted = true;
                        plain_lines.push(line);
                    }
                }
            }
            Ok(Err(err)) => break Err(err),
            Err(RecvTimeoutError::Timeout) => continue,
            Err(RecvTimeoutError::Disconnected) => break Ok(()),
        }
    };
    if let Err(err) = outcome {
        reap_child(&mut child);
        return Err(err);
    }
    let status = wait_child(&mut child, deadline, timeout_secs, cancel_flag)?;
    if !status.success() {
        return Err(format!("pi exited with status {status}"));
    }
    Ok(if parsed_any {
        final_text.filter(|t| !t.is_empty()).unwrap_or(delta_text)
    } else {
        plain_lines.join("\n").trim().to_string()
    })
}

/// 推送一段增量文本：首个增量前先发 streaming 阶段并记录 ttftMs。
fn emit_pi_delta(
    on_event: &mut dyn FnMut(&Value),
    run_id: &str,
    started: Instant,
    ttft_ms: &mut Option<u64>,
    emitted: &mut String,
    text: &str,
) {
    if text.is_empty() {
        return;
    }
    let elapsed = elapsed_ms(started);
    if ttft_ms.is_none() {
        *ttft_ms = Some(elapsed);
        on_event(&phase_event(run_id, "streaming", elapsed));
    }
    let ttft = ttft_ms.unwrap_or(elapsed);
    on_event(&delta_event(run_id, text, elapsed, ttft));
    emitted.push_str(text);
}

/// 解析 pi 输出：JSON 事件流聚合（message_end/result 最终文本优先，其次 delta 拼接），
/// 否则按纯文本返回。
pub fn parse_pi_output(stdout: &str, json_mode: bool) -> String {
    let trimmed = stdout.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    if !json_mode && !looks_like_pi_json(stdout) {
        return trimmed.to_string();
    }
    let mut delta_text = String::new();
    let mut final_text: Option<String> = None;
    let mut parsed_any = false;
    for line in stdout.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        parsed_any = true;
        if let Some(text) = extract_final_message(&value) {
            final_text = Some(text);
            continue;
        }
        if let Some(delta) = extract_delta(&value) {
            delta_text.push_str(&delta);
        }
    }
    if !parsed_any {
        return trimmed.to_string();
    }
    final_text
        .filter(|t| !t.is_empty())
        .or_else(|| (!delta_text.is_empty()).then_some(delta_text))
        .unwrap_or_default()
}

/// 所有非空行是否都像 pi JSON 事件对象（至少含常见事件键）。
fn looks_like_pi_json(stdout: &str) -> bool {
    let mut saw_object = false;
    for line in stdout.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            return false;
        };
        let Some(map) = value.as_object() else {
            return false;
        };
        if !["type", "delta", "message", "content", "result", "text"]
            .iter()
            .any(|key| map.contains_key(*key))
        {
            return false;
        }
        saw_object = true;
    }
    saw_object
}

/// 提取最终完整文本（message_end / message / result 形态）。
fn extract_final_message(value: &Value) -> Option<String> {
    if let Some(message) = value.get("message") {
        if let Some(text) = content_text(message) {
            return Some(text);
        }
    }
    if value.get("type").and_then(Value::as_str) == Some("message_end") {
        if let Some(text) = content_text(value) {
            return Some(text);
        }
    }
    if let Some(result) = value.get("result") {
        if let Some(text) = content_text(result) {
            return Some(text);
        }
    }
    None
}

/// 提取增量文本：delta 字符串 / {text} / assistantMessageEvent.delta / message_update 的 content。
fn extract_delta(value: &Value) -> Option<String> {
    if let Some(delta) = value.get("delta") {
        if let Some(text) = content_text(delta) {
            return Some(text);
        }
    }
    if let Some(event) = value.get("assistantMessageEvent") {
        if let Some(delta) = event.get("delta") {
            if let Some(text) = content_text(delta) {
                return Some(text);
            }
        }
    }
    if let Some(kind) = value.get("type").and_then(Value::as_str) {
        if kind.contains("delta") || kind == "agent_message_chunk" || kind == "message_update" {
            if let Some(text) = content_text(value) {
                return Some(text);
            }
        }
    }
    None
}

/// 从字符串 / 对象 text / content（字符串、{text} 或数组）/ result 提取文本。
fn content_text(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Object(map) => {
            if let Some(text) = map.get("text").and_then(Value::as_str) {
                return Some(text.to_string());
            }
            if let Some(result) = map.get("result").and_then(Value::as_str) {
                return Some(result.to_string());
            }
            if let Some(content) = map.get("content") {
                if let Some(text) = content.as_str() {
                    return Some(text.to_string());
                }
                if let Some(items) = content.as_array() {
                    let mut out = String::new();
                    for item in items {
                        if let Some(text) = content_text(item) {
                            out.push_str(&text);
                        }
                    }
                    if !out.is_empty() {
                        return Some(out);
                    }
                }
                if let Some(text) = content.get("text").and_then(Value::as_str) {
                    return Some(text.to_string());
                }
            }
            None
        }
        Value::Array(items) => {
            let mut out = String::new();
            for item in items {
                if let Some(text) = content_text(item) {
                    out.push_str(&text);
                }
            }
            (!out.is_empty()).then_some(out)
        }
        _ => None,
    }
}
