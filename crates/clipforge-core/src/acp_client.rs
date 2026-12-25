//! 真实 ACP（Agent Client Protocol）over stdio 客户端：换行分隔 JSON-RPC 2.0，
//! 完成 initialize → session/new → session/prompt，收集 session/update 增量文本。
//! 支持发送前凭据脱敏、超时强杀子进程回收（不僵尸泄漏），错误信息不回显秘钥或原文。

use std::env;
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::agent_detect::find_binary;
use crate::guard::{detect_secrets, find_missing_placeholders, redact_secrets};
use crate::stream_run::{
    delta_event, done_event, phase_event, register_run, resolve_run_id, CANCELLED_ERROR,
};

/// ACP 客户端名称（initialize.clientInfo.name）。
pub const CLIENT_NAME: &str = "clipforge";
/// ACP 客户端版本（initialize.clientInfo.version）。
pub const CLIENT_VERSION: &str = "0.2.0";
/// 默认超时秒数。
pub const DEFAULT_TIMEOUT_SECS: u64 = 60;

/// ACP 调用请求：默认 `omp acp`，也可指定任意 ACP stdio 命令。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AcpRunRequest {
    /// 可执行文件名或路径；缺省 "omp"。
    #[serde(default)]
    pub command: Option<String>,
    /// 参数列表；缺省时 omp 使用 ["acp"]，其它命令使用空列表。
    #[serde(default)]
    pub args: Option<Vec<String>>,
    /// 子进程工作目录，同时作为 session/new 的 cwd。
    #[serde(default)]
    pub cwd: Option<String>,
    /// 用户提示词（兼容 prompt / content 别名）。
    #[serde(default, alias = "prompt", alias = "content", alias = "user_prompt")]
    pub user_prompt: String,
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
    /// 可选系统提示词；非空时与用户提示词分别脱敏后拼装发送。
    #[serde(default, alias = "system_prompt")]
    pub system_prompt: Option<String>,
}

/// 一次 Agent 运行的统一结果（ACP / pi 共用），camelCase 序列化。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentRunResult {
    pub ok: bool,
    pub agent: String,
    pub protocol: String,
    pub session_id: Option<String>,
    pub text: String,
    pub duration_ms: u64,
    pub missing_placeholders: Vec<String>,
    pub redacted_count: usize,
    pub error: Option<String>,
    /// 是否由取消操作中止。
    #[serde(default)]
    pub cancelled: bool,
    /// 首个增量文本到达耗时（毫秒）。
    #[serde(default)]
    pub ttft_ms: Option<u64>,
}

/// 准备发送文本：`redact_before_send` 为真时先脱敏并返回命中数量。
pub(crate) fn prepare_prompt(original: &str, redact_before_send: bool) -> (String, usize) {
    if redact_before_send {
        let count = detect_secrets(original).len();
        (redact_secrets(original), count)
    } else {
        (original.to_string(), 0)
    }
}

/// 将已脱敏的系统提示词与用户提示词拼装为发送文本。
fn compose_prompt(system_prompt: Option<String>, user_prompt: String) -> String {
    match system_prompt {
        Some(system) => format!("<system>\n{system}\n</system>\n\n{user_prompt}"),
        None => user_prompt,
    }
}

/// 计算从 start 到现在的毫秒数。
pub(crate) fn elapsed_ms(start: Instant) -> u64 {
    start.elapsed().as_millis().min(u64::MAX as u128) as u64
}

/// 错误信息脱敏与截断：绝不回显完整秘钥或超长原文。
pub(crate) fn sanitize_error(message: &str) -> String {
    let redacted = redact_secrets(message);
    let flat = redacted.replace(['\r', '\n'], " ");
    let trimmed = flat.trim();
    const MAX_CHARS: usize = 400;
    if trimmed.chars().count() <= MAX_CHARS {
        trimmed.to_string()
    } else {
        let mut out: String = trimmed.chars().take(MAX_CHARS).collect();
        out.push('…');
        out
    }
}

/// 解析可执行文件：含路径分隔符直接检查，否则走 PATH/常见目录探测。
pub(crate) fn resolve_program(command: &str) -> Result<String, String> {
    let command = command.trim();
    if command.is_empty() {
        return Err("command must not be empty".to_string());
    }
    if command.contains('/') || command.contains('\\') {
        return Ok(command.to_string());
    }
    find_binary(command).ok_or_else(|| format!("agent binary not found: {command}"))
}

/// 从命令名取展示 agent 名（取路径最后一段）。
fn default_agent_name(command: &str) -> String {
    command
        .rsplit(['/', '\\'])
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or("omp")
        .to_string()
}

/// 解析 ACP 参数：缺省 omp → ["acp"]，其它 → 空列表。
fn resolve_args(command: &str, req: &AcpRunRequest) -> Vec<String> {
    if let Some(args) = &req.args {
        return args.clone();
    }
    if default_agent_name(command) == "omp" {
        vec!["acp".to_string()]
    } else {
        Vec::new()
    }
}

/// 运行一次 ACP 提示词（默认 `omp acp`），错误通过结果字段返回，不 panic。
pub fn run_acp(req: &AcpRunRequest) -> AgentRunResult {
    run_acp_stream(req, |_| {})
}

/// 流式运行 ACP 提示词：按阶段与增量实时回调事件，支持通过 runId 即时取消。
pub fn run_acp_stream(req: &AcpRunRequest, mut on_event: impl FnMut(&Value)) -> AgentRunResult {
    let started = Instant::now();
    let run_id = resolve_run_id(req.run_id.as_deref());
    let (cancel_flag, _guard) = register_run(&run_id);
    let command_name = req
        .command
        .clone()
        .filter(|c| !c.trim().is_empty())
        .unwrap_or_else(|| "omp".to_string());
    let agent = req
        .agent
        .clone()
        .filter(|a| !a.trim().is_empty())
        .unwrap_or_else(|| default_agent_name(&command_name));
    let timeout_secs = req.timeout_secs.unwrap_or(DEFAULT_TIMEOUT_SECS).max(1);
    let deadline = started + Duration::from_secs(timeout_secs);
    let original_prompt = req.user_prompt.clone();
    let (user_prompt, user_redacted) = prepare_prompt(&original_prompt, req.redact_before_send);
    let (system_prompt, system_redacted) = match req
        .system_prompt
        .as_deref()
        .filter(|text| !text.trim().is_empty())
    {
        Some(text) => {
            let (redacted, count) = prepare_prompt(text, req.redact_before_send);
            (Some(redacted), count)
        }
        None => (None, 0),
    };
    let redacted_count = user_redacted + system_redacted;
    let prompt = compose_prompt(system_prompt, user_prompt);

    on_event(&phase_event(&run_id, "spawning", elapsed_ms(started)));
    let mut ttft_ms = None;

    let inner = if prompt.trim().is_empty() {
        Err("user prompt must not be empty".to_string())
    } else {
        resolve_program(&command_name).and_then(|binary| {
            let args = resolve_args(&command_name, req);
            run_protocol(&binary, &args, req.cwd.as_deref(), &prompt, &run_id, started,
                deadline, timeout_secs, &cancel_flag, &mut on_event, &mut ttft_ms)
        })
    };

    let (ok, session_id, text, error) = match inner {
        Ok((session_id, text)) => (true, session_id, text, None),
        Err(error) => (false, None, String::new(), Some(error)),
    };
    let cancelled = error.as_deref() == Some(CANCELLED_ERROR);
    let result = AgentRunResult {
        ok,
        agent,
        protocol: "acp_stdio".to_string(),
        missing_placeholders: find_missing_placeholders(&original_prompt, &text),
        session_id,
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

/// 启动子进程并完成 ACP 握手；无论成功失败都确保子进程被回收。
#[allow(clippy::too_many_arguments)]
fn run_protocol(binary: &str, args: &[String], cwd: Option<&str>, prompt: &str, run_id: &str,
    started: Instant, deadline: Instant, timeout_secs: u64, cancel_flag: &AtomicBool,
    on_event: &mut dyn FnMut(&Value), ttft_ms: &mut Option<u64>) -> Result<(Option<String>, String), String> {
    let mut command = Command::new(binary);
    command
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    if let Some(dir) = cwd.map(str::trim).filter(|d| !d.is_empty()) {
        command.current_dir(dir);
    }
    let mut child = command
        .spawn()
        .map_err(|e| format!("failed to start {binary}: {e}"))?;
    let stdin = child.stdin.take().ok_or("failed to capture stdin")?;
    let stdout = child.stdout.take().ok_or("failed to capture stdout")?;

    let (tx, rx) = mpsc::channel::<String>();
    // 读线程独立运行；超时强杀子进程后 stdout 关闭，线程自然退出，不 join 避免被孙进程占用管道卡死。
    thread::spawn(move || {
        let reader = BufReader::new(stdout);
        for line in reader.lines() {
            match line {
                Ok(line) => {
                    if tx.send(line).is_err() {
                        break;
                    }
                }
                Err(_) => break,
            }
        }
    });

    let session_cwd = cwd
        .map(str::trim)
        .filter(|d| !d.is_empty())
        .map(str::to_string)
        .or_else(|| env::current_dir().ok().map(|p| p.to_string_lossy().into_owned()))
        .unwrap_or_else(|| ".".to_string());

    let outcome = drive_protocol(stdin, &rx, &session_cwd, prompt, run_id, started, deadline,
        timeout_secs, cancel_flag, on_event, ttft_ms);

    // 安全回收：先尝试 kill 再 wait，避免僵尸进程。
    let _ = child.try_wait();
    if matches!(child.try_wait(), Ok(None)) {
        let _ = child.kill();
    }
    let _ = child.wait();
    outcome
}

/// 驱动 JSON-RPC 2.0 三次握手与增量收集；stdin 在函数结束时关闭。
#[allow(clippy::too_many_arguments)]
fn drive_protocol(mut stdin: std::process::ChildStdin, rx: &Receiver<String>, cwd: &str,
    prompt: &str, run_id: &str, started: Instant, deadline: Instant, timeout_secs: u64,
    cancel_flag: &AtomicBool, on_event: &mut dyn FnMut(&Value),
    ttft_ms: &mut Option<u64>) -> Result<(Option<String>, String), String> {
    // 1. initialize
    on_event(&phase_event(run_id, "initializing", elapsed_ms(started)));
    send_line(
        &mut stdin,
        &json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": 1,
                "clientInfo": { "name": CLIENT_NAME, "version": CLIENT_VERSION }
            }
        }),
    )?;
    wait_for_response(rx, 1, deadline, timeout_secs, cancel_flag, &mut |_| Ok(()))?;

    // 2. session/new
    send_line(
        &mut stdin,
        &json!({
            "jsonrpc": "2.0",
            "id": 2,
            "method": "session/new",
            "params": { "cwd": cwd, "mcpServers": [] }
        }),
    )?;
    let new_result = wait_for_response(rx, 2, deadline, timeout_secs, cancel_flag, &mut |_| Ok(()))?;
    let session_id = extract_session_id(&new_result)
        .ok_or_else(|| "acp session/new missing sessionId".to_string())?;
    on_event(&phase_event(run_id, "session_ready", elapsed_ms(started)));

    // 3. session/prompt，期间收集 session/update 增量文本
    send_line(
        &mut stdin,
        &json!({
            "jsonrpc": "2.0",
            "id": 3,
            "method": "session/prompt",
            "params": {
                "sessionId": session_id,
                "prompt": [{ "type": "text", "text": prompt }]
            }
        }),
    )?;
    on_event(&phase_event(run_id, "waiting_first_token", elapsed_ms(started)));
    let mut text = String::new();
    wait_for_response(rx, 3, deadline, timeout_secs, cancel_flag, &mut |value| {
        if let Some(chunk) = extract_chunk_text(value) {
            let now_elapsed = elapsed_ms(started);
            if ttft_ms.is_none() {
                *ttft_ms = Some(now_elapsed);
                on_event(&phase_event(run_id, "streaming", now_elapsed));
            }
            let ttft = ttft_ms.unwrap_or(now_elapsed);
            on_event(&delta_event(run_id, &chunk, now_elapsed, ttft));
            text.push_str(&chunk);
        }
        Ok(())
    })?;
    // stdin 在此函数末尾 drop，向子进程发送 EOF。
    Ok((Some(session_id), text))
}

/// 写入一行 JSON-RPC 消息并立即 flush。
fn send_line(stdin: &mut impl Write, value: &Value) -> Result<(), String> {
    let mut line = serde_json::to_string(value).map_err(|e| format!("serialize rpc: {e}"))?;
    line.push('\n');
    stdin
        .write_all(line.as_bytes())
        .map_err(|e| format!("write rpc: {e}"))?;
    stdin.flush().map_err(|e| format!("flush rpc: {e}"))
}

/// 响应 id 是否匹配（兼容数字与字符串 id）。
fn response_id_matches(value: &Value, id: u64) -> bool {
    match value.get("id") {
        Some(Value::Number(n)) => n.as_u64() == Some(id),
        Some(Value::String(s)) => s.parse::<u64>().ok() == Some(id),
        _ => false,
    }
}

/// 等待指定 id 的 JSON-RPC 响应；期间分派 `session/update` 通知。
fn wait_for_response(rx: &Receiver<String>, id: u64, deadline: Instant, timeout_secs: u64,
    cancel_flag: &AtomicBool,
    on_notification: &mut dyn FnMut(&Value) -> Result<(), String>) -> Result<Value, String> {
    loop {
        if cancel_flag.load(Ordering::SeqCst) {
            return Err(CANCELLED_ERROR.to_string());
        }
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            return Err(format!("acp timeout after {timeout_secs}s"));
        };
        match rx.recv_timeout(remaining.min(Duration::from_millis(40))) {
            Ok(line) => {
                let trimmed = line.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let Ok(value) = serde_json::from_str::<Value>(trimmed) else {
                    // 非 JSON 噪声行（如 shell 告警）直接跳过，不污染协议。
                    continue;
                };
                if let Some(method) = value.get("method").and_then(Value::as_str) {
                    if method == "session/update" {
                        on_notification(&value)?;
                    }
                    // 其它通知/服务端反向请求忽略，继续等响应。
                    continue;
                }
                if !response_id_matches(&value, id) {
                    continue;
                }
                if let Some(error) = value.get("error") {
                    let message = error
                        .get("message")
                        .and_then(Value::as_str)
                        .unwrap_or("acp rpc error");
                    return Err(match error.get("code").and_then(Value::as_i64) {
                        Some(code) => format!("acp error {code}: {message}"),
                        None => format!("acp error: {message}"),
                    });
                }
                return Ok(value.get("result").cloned().unwrap_or(Value::Null));
            }
            Err(RecvTimeoutError::Timeout) => {
                if Instant::now() >= deadline {
                    return Err(format!("acp timeout after {timeout_secs}s"));
                }
            }
            Err(RecvTimeoutError::Disconnected) => {
                return Err("acp process exited before responding".to_string());
            }
        }
    }
}

/// 从 session/new result 提取 sessionId（兼容 session_id）。
fn extract_session_id(result: &Value) -> Option<String> {
    result
        .get("sessionId")
        .or_else(|| result.get("session_id"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

/// 从 session/update 通知中提取增量文本：兼容 `agent_message_chunk` 的
/// `content.text` 与 `delta`（字符串或 {text}）两种形态；其它更新类型返回 None。
fn extract_chunk_text(notification: &Value) -> Option<String> {
    let params = notification.get("params").unwrap_or(notification);
    let update = params.get("update").unwrap_or(params);
    if let Some(kind) = update.get("sessionUpdate").and_then(Value::as_str) {
        if kind != "agent_message_chunk" {
            return None;
        }
    }
    if let Some(content) = update.get("content") {
        if let Some(text) = value_text(content) {
            return Some(text);
        }
    }
    if let Some(delta) = update.get("delta") {
        if let Some(text) = value_text(delta) {
            return Some(text);
        }
    }
    None
}

/// 从字符串 / {text} / [{text}] 提取文本。
fn value_text(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Object(map) => map
            .get("text")
            .and_then(Value::as_str)
            .map(str::to_string),
        Value::Array(items) => {
            let mut out = String::new();
            for item in items {
                if let Some(text) = value_text(item) {
                    out.push_str(&text);
                }
            }
            (!out.is_empty()).then_some(out)
        }
        _ => None,
    }
}
