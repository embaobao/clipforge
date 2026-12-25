//! ACP over stdio / pi CLI 真实子进程运行、超时回收与脱敏测试。

use std::env;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use clipforge_core::acp_client::{run_acp, AcpRunRequest};
use clipforge_core::agent_detect::find_binary;
use clipforge_core::pi_runner::{run_pi, PiRunRequest};

fn temp_dir(tag: &str) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let dir = env::temp_dir().join(format!(
        "clipforge-core-test-{tag}-{}-{nanos}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn shell_quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

fn fake_secret() -> String {
    format!("sk-{}", "abcdef0123456789abcd")
}

fn pid_alive(pid: &str) -> bool {
    Command::new("kill")
        .args(["-0", pid])
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

fn wait_pid_dead(pid: &str) {
    for _ in 0..100 {
        if !pid_alive(pid) {
            return;
        }
        thread::sleep(Duration::from_millis(20));
    }
    panic!("子进程 {pid} 在超时回收后仍然存活");
}

// ---------- ACP over stdio ----------

fn write_mock_acp_server(dir: &Path) -> PathBuf {
    let script = dir.join("mock_acp.py");
    let content = r#"import json, os, sys, time

log_path = sys.argv[1]
mode = sys.argv[2] if len(sys.argv) > 2 else "ok"
pid_path = sys.argv[3] if len(sys.argv) > 3 else None

def log(line):
    with open(log_path, "a", encoding="utf-8") as f:
        f.write(line + "\n")
        f.flush()

def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()

for raw in sys.stdin:
    raw = raw.rstrip("\n")
    if not raw.strip():
        continue
    log(raw)
    try:
        msg = json.loads(raw)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    if mode == "timeout":
        if method == "initialize" and pid_path:
            with open(pid_path, "w", encoding="utf-8") as f:
                f.write(str(os.getpid()))
        time.sleep(30)
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "mock-acp", "version": "0.1.0"}, "authMethods": []}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-mock-1"}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-mock-1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Hello "}}}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-mock-1", "update": {"sessionUpdate": "agent_message_chunk", "delta": "{{kept}} from mock"}}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        break
"#;
    fs::write(&script, content).unwrap();
    script
}

#[test]
fn acp_real_subprocess_handshake_data_flow_and_redaction() {
    let dir = temp_dir("acp-ok");
    let script = write_mock_acp_server(&dir);
    let log_path = dir.join("stdin.log");
    let python = find_binary("python3").expect("需要 python3 运行 mock ACP server");
    let command_line = format!(
        "exec {} {} {} ok",
        shell_quote(&python),
        shell_quote(script.to_str().unwrap()),
        shell_quote(log_path.to_str().unwrap())
    );
    let secret = fake_secret();
    let prompt = format!("请优化 {{{{kept}}}} 与 {{{{lost}}}}，密钥 {secret}");

    let req = AcpRunRequest {
        command: Some("sh".to_string()),
        args: Some(vec!["-c".to_string(), command_line]),
        cwd: Some(dir.to_string_lossy().into_owned()),
        user_prompt: prompt.clone(),
        agent: Some("mock-acp".to_string()),
        redact_before_send: true,
        timeout_secs: Some(10),
        run_id: None,
        system_prompt: None,
    };
    let result = run_acp(&req);
    assert!(result.ok, "ACP 运行失败: {:?}", result.error);
    assert_eq!(result.agent, "mock-acp");
    assert_eq!(result.protocol, "acp_stdio");
    assert_eq!(result.session_id.as_deref(), Some("sess-mock-1"));
    assert_eq!(result.text, "Hello {{kept}} from mock");
    assert_eq!(result.missing_placeholders, vec!["{{lost}}".to_string()]);
    assert_eq!(result.redacted_count, 1);
    assert!(result.error.is_none());

    // 检查 mock server 收到的 stdin：绝不含原始 sk- 秘钥，且协议顺序完整。
    let received = fs::read_to_string(&log_path).unwrap();
    assert!(!received.contains(&secret), "mock stdin 泄漏了原始秘钥");
    assert!(received.contains("[REDACTED:sk]"));
    let messages: Vec<Value> = received
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    let methods: Vec<&str> = messages
        .iter()
        .filter_map(|m| m.get("method").and_then(Value::as_str))
        .collect();
    assert_eq!(methods, vec!["initialize", "session/new", "session/prompt"]);
    let prompt_msg = messages
        .iter()
        .find(|m| m["method"] == "session/prompt")
        .unwrap();
    assert_eq!(prompt_msg["params"]["sessionId"], "sess-mock-1");
    assert_eq!(prompt_msg["params"]["prompt"][0]["type"], "text");
    let sent_text = prompt_msg["params"]["prompt"][0]["text"].as_str().unwrap();
    assert!(!sent_text.contains(&secret));
    assert!(sent_text.contains("{{kept}}") && sent_text.contains("{{lost}}"));
    let init_msg = &messages[0];
    assert_eq!(init_msg["params"]["protocolVersion"], 1);
    assert_eq!(init_msg["params"]["clientInfo"]["name"], "clipforge");
    assert_eq!(messages[1]["params"]["mcpServers"], json!([]));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn acp_timeout_kills_child_and_reports_error() {
    let dir = temp_dir("acp-timeout");
    let script = write_mock_acp_server(&dir);
    let log_path = dir.join("stdin.log");
    let pid_path = dir.join("server.pid");
    let python = find_binary("python3").expect("需要 python3 运行 mock ACP server");
    let command_line = format!(
        "exec {} {} {} timeout {}",
        shell_quote(&python),
        shell_quote(script.to_str().unwrap()),
        shell_quote(log_path.to_str().unwrap()),
        shell_quote(pid_path.to_str().unwrap())
    );

    let req = AcpRunRequest {
        command: Some("sh".to_string()),
        args: Some(vec!["-c".to_string(), command_line]),
        cwd: None,
        user_prompt: "hello".to_string(),
        agent: None,
        redact_before_send: false,
        timeout_secs: Some(1),
        run_id: None,
        system_prompt: None,
    };
    let result = run_acp(&req);
    assert!(!result.ok);
    let error = result.error.as_deref().unwrap_or_default();
    assert!(error.contains("timeout"), "应报告超时: {error}");
    assert!(result.duration_ms >= 900 && result.duration_ms < 6_000);

    // 子进程必须被 kill + wait 回收，不能残留。
    let pid = fs::read_to_string(&pid_path).expect("mock server 应已写入 pid").trim().to_string();
    wait_pid_dead(&pid);

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn acp_missing_binary_and_empty_prompt_are_safe() {
    let req = AcpRunRequest {
        command: Some("definitely-missing-agent-xyz".to_string()),
        args: None,
        cwd: None,
        user_prompt: "hi".to_string(),
        agent: None,
        redact_before_send: false,
        timeout_secs: Some(1),
        run_id: None,
        system_prompt: None,
    };
    let result = run_acp(&req);
    assert!(!result.ok);
    assert!(result.error.as_deref().unwrap_or_default().contains("not found"));

    let empty = AcpRunRequest {
        user_prompt: "   ".to_string(),
        ..req
    };
    let result = run_acp(&empty);
    assert!(!result.ok);
    assert!(result.error.as_deref().unwrap_or_default().contains("must not be empty"));
}

// ---------- pi CLI ----------

fn write_mock_pi(dir: &Path) -> (PathBuf, PathBuf) {
    let args_log = dir.join("pi-args.log");
    let script = dir.join("mock-pi");
    let content = format!(
        r#"#!/bin/sh
ARGS_LOG={args_log}
: > "$ARGS_LOG"
for a in "$@"; do
  printf '%s\n' "$a" >> "$ARGS_LOG"
done
MODE=text
prev=""
for a in "$@"; do
  if [ "$prev" = "--mode" ] && [ "$a" = "json" ]; then MODE=json; fi
  prev="$a"
done
if [ "$MODE" = "json" ]; then
  printf '%s\n' '{{"type":"message_update","delta":"pi "}}'
  printf '%s\n' '{{"type":"message_update","delta":"ok {{{{kept}}}}"}}'
else
  printf '%s\n' 'plain result {{{{kept}}}}'
fi
"#,
        args_log = shell_quote(args_log.to_str().unwrap())
    );
    fs::write(&script, content).unwrap();
    let mut perms = fs::metadata(&script).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&script, perms).unwrap();
    (script, args_log)
}

#[test]
fn pi_mock_binary_passes_args_json_parses_and_redacts() {
    let dir = temp_dir("pi-json");
    let (script, args_log) = write_mock_pi(&dir);
    let secret = fake_secret();
    let prompt = format!("优化 {{{{kept}}}} {{{{lost}}}} {secret}");

    let req = PiRunRequest {
        prompt: prompt.clone(),
        command: Some(script.to_string_lossy().into_owned()),
        model: Some("test-model".to_string()),
        system_prompt: Some("sys prompt value".to_string()),
        thinking: Some("high".to_string()),
        mode: Some("json".to_string()),
        cwd: Some(dir.to_string_lossy().into_owned()),
        agent: Some("pi-mock".to_string()),
        redact_before_send: true,
        timeout_secs: Some(10),
        run_id: None,
    };
    let result = run_pi(&req);
    assert!(result.ok, "pi 运行失败: {:?}", result.error);
    assert_eq!(result.agent, "pi-mock");
    assert_eq!(result.protocol, "pi_json");
    assert_eq!(result.text, "pi ok {{kept}}");
    assert_eq!(result.missing_placeholders, vec!["{{lost}}".to_string()]);
    assert_eq!(result.redacted_count, 1);
    assert!(result.session_id.is_none());

    let logged = fs::read_to_string(&args_log).unwrap();
    assert!(!logged.contains(&secret), "pi 参数泄漏了原始秘钥");
    let args: Vec<String> = logged.lines().map(str::to_string).collect();
    assert_eq!(
        &args[..11],
        &[
            "-p",
            "--no-session",
            "--no-tools",
            "--model",
            "test-model",
            "--system-prompt",
            "sys prompt value",
            "--thinking",
            "high",
            "--mode",
            "json",
        ]
    );
    let sent_prompt = args.last().unwrap();
    assert!(sent_prompt.contains("[REDACTED:sk]"));
    assert!(sent_prompt.contains("{{kept}}") && sent_prompt.contains("{{lost}}"));
    assert_eq!(args.len(), 12);

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn pi_plain_text_and_timeout_paths() {
    let dir = temp_dir("pi-plain");
    let (script, _) = write_mock_pi(&dir);
    let req = PiRunRequest {
        prompt: "优化 {{x}}".to_string(),
        command: Some(script.to_string_lossy().into_owned()),
        ..PiRunRequest::default()
    };
    let result = run_pi(&req);
    assert!(result.ok);
    assert_eq!(result.protocol, "cli_print");
    assert_eq!(result.text, "plain result {{kept}}");
    assert_eq!(result.missing_placeholders, vec!["{{x}}".to_string()]);
    assert_eq!(result.redacted_count, 0);

    // 超时脚本：记录 pid 后 exec sleep，确保超时 kill 回收。
    let pid_path = dir.join("pi.pid");
    let slow = dir.join("slow-pi");
    fs::write(
        &slow,
        format!("#!/bin/sh\necho $$ > {}\nexec sleep 30\n", shell_quote(pid_path.to_str().unwrap())),
    )
    .unwrap();
    let mut perms = fs::metadata(&slow).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&slow, perms).unwrap();
    let slow_req = PiRunRequest {
        prompt: "hi".to_string(),
        command: Some(slow.to_string_lossy().into_owned()),
        timeout_secs: Some(1),
        ..PiRunRequest::default()
    };
    let result = run_pi(&slow_req);
    assert!(!result.ok);
    assert!(result.error.as_deref().unwrap_or_default().contains("timeout"));
    assert!(result.duration_ms >= 900 && result.duration_ms < 6_000);
    let pid = fs::read_to_string(&pid_path).expect("slow pi 应已写入 pid").trim().to_string();
    wait_pid_dead(&pid);

    let _ = fs::remove_dir_all(&dir);
}
