//! 流式事件回调与即时取消集成测试：真实 mock ACP/pi 子进程 + 新旧 FFI 安全边界。

use std::env;
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::{c_char, c_void};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use clipforge_core::agent_detect::find_binary;
use clipforge_core::ffi::*;

fn temp_dir(tag: &str) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = env::temp_dir().join(format!(
        "clipforge-core-stream-{tag}-{}-{nanos}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn shell_quote(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

fn call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null(), "FFI 返回空指针");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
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
    panic!("子进程 {pid} 在取消后仍然存活");
}

fn write_executable(path: &Path, content: &str) {
    fs::write(path, content).unwrap();
    let mut perms = fs::metadata(path).unwrap().permissions();
    perms.set_mode(0o755);
    fs::set_permissions(path, perms).unwrap();
}

struct Collected {
    start: Instant,
    events: Vec<(u128, Value)>,
}

impl Collected {
    fn new() -> Self {
        Self { start: Instant::now(), events: Vec::new() }
    }
}

unsafe extern "C" fn collect_events(ctx: *mut c_void, payload: *const c_char) {
    let Ok(text) = (unsafe { CStr::from_ptr(payload) }).to_str() else { return };
    let Ok(value) = serde_json::from_str::<Value>(text) else { return };
    // SAFETY: ctx 指向当前线程栈上的 Collected，回调在本次 FFI 调用期间同步触发。
    let collected = unsafe { &mut *(ctx as *mut Collected) };
    collected.events.push((collected.start.elapsed().as_millis(), value));
}

fn stream_acp(input: Value) -> (Value, Vec<(u128, Value)>) {
    let mut collected = Collected::new();
    let input = CString::new(input.to_string()).unwrap();
    let result = call(clipforge_core_run_acp_stream(
        input.as_ptr(),
        Some(collect_events),
        &mut collected as *mut _ as *mut c_void,
    ));
    (result, collected.events)
}

fn stream_pi(input: Value) -> (Value, Vec<(u128, Value)>) {
    let mut collected = Collected::new();
    let input = CString::new(input.to_string()).unwrap();
    let result = call(clipforge_core_run_pi_stream(
        input.as_ptr(),
        Some(collect_events),
        &mut collected as *mut _ as *mut c_void,
    ));
    (result, collected.events)
}

fn phases(events: &[(u128, Value)]) -> Vec<String> {
    events
        .iter()
        .filter(|(_, value)| value["event"] == "phase")
        .filter_map(|(_, value)| value["phase"].as_str().map(str::to_string))
        .collect()
}

fn deltas(events: &[(u128, Value)]) -> Vec<String> {
    events
        .iter()
        .filter(|(_, value)| value["event"] == "delta")
        .filter_map(|(_, value)| value["text"].as_str().map(str::to_string))
        .collect()
}

fn done_event(events: &[(u128, Value)]) -> &Value {
    let (_, value) = events.last().expect("至少应收到 done 事件");
    assert_eq!(value["event"], "done", "最后一个事件必须是 done");
    value
}

fn write_mock_acp(dir: &Path) -> PathBuf {
    let script = dir.join("mock_acp_stream.py");
    let content = r#"import json, os, sys, time

mode = sys.argv[1] if len(sys.argv) > 1 else "stream"
log_path = sys.argv[2] if len(sys.argv) > 2 else ""
pid_path = sys.argv[3] if len(sys.argv) > 3 else ""

def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()

def log(line):
    if log_path:
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(line + "\n")
            f.flush()

if mode == "block" and pid_path:
    with open(pid_path, "w", encoding="utf-8") as f:
        f.write(str(os.getpid()))

for raw in sys.stdin:
    raw = raw.rstrip("\n")
    if not raw.strip():
        continue
    log(raw)
    msg = json.loads(raw)
    method = msg.get("method")
    mid = msg.get("id")
    if mode == "block":
        time.sleep(30)
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentInfo": {"name": "mock-acp", "version": "0.1.0"}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-stream-1"}})
    elif method == "session/prompt":
        for text, delay in [("alpha ", 0.05), ("beta ", 0.08), ("gamma", 0.08)]:
            time.sleep(delay)
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-stream-1",
                "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}},
            }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        break
"#;
    write_executable(&script, content);
    script
}

fn acp_shell_command(python: &str, script: &Path, mode: &str, log: &Path, pid: Option<&Path>) -> String {
    let mut line = format!(
        "exec {} {} {} {}",
        shell_quote(python),
        shell_quote(script.to_str().unwrap()),
        shell_quote(mode),
        shell_quote(log.to_str().unwrap()),
    );
    if let Some(pid) = pid {
        line.push(' ');
        line.push_str(&shell_quote(pid.to_str().unwrap()));
    }
    line
}

#[test]
fn acp_stream_emits_ordered_phases_deltas_and_redacts_system_prompt() {
    let dir = temp_dir("acp-stream");
    let script = write_mock_acp(&dir);
    let log_path = dir.join("stdin.log");
    let python = find_binary("python3").expect("需要 python3 运行 mock ACP server");
    let command_line = acp_shell_command(&python, &script, "stream", &log_path, None);
    let sys_secret = format!("sk-{}", "syssecret0123456789");
    let user_secret = format!("sk-{}", "usersecret0123456789");

    let (result, events) = stream_acp(json!({
        "command": "sh",
        "args": ["-c", command_line],
        "cwd": dir.to_string_lossy(),
        "userPrompt": format!("请处理 {{{{kept}}}} 密钥 {user_secret}"),
        "systemPrompt": format!("system prompt 密钥 {sys_secret}"),
        "runId": "acp-stream-1",
        "redactBeforeSend": true,
        "timeoutSecs": 10,
    }));

    assert_eq!(result["ok"], true, "ACP 流式运行失败: {result}");
    assert_eq!(result["protocol"], "acp_stdio");
    assert_eq!(result["text"], "alpha beta gamma");
    assert_eq!(result["cancelled"], false);
    assert_eq!(result["redactedCount"], 2);
    assert!(result["ttftMs"].as_u64().is_some(), "结果应记录 ttftMs");
    assert_eq!(result["missingPlaceholders"], json!(["{{kept}}"]));

    assert_eq!(
        phases(&events),
        vec!["spawning", "initializing", "session_ready", "waiting_first_token", "streaming"]
    );
    assert_eq!(deltas(&events), vec!["alpha ", "beta ", "gamma"]);
    for (_, event) in events.iter().filter(|(_, v)| v["event"] == "delta") {
        assert_eq!(event["runId"], "acp-stream-1");
        assert!(event["elapsedMs"].as_u64().is_some());
        assert!(event["ttftMs"].as_u64().is_some());
    }
    for (_, event) in events.iter().filter(|(_, v)| v["event"] == "phase") {
        assert_eq!(event["runId"], "acp-stream-1");
        assert!(event["elapsedMs"].as_u64().is_some());
    }
    let done = done_event(&events);
    assert_eq!(done["runId"], "acp-stream-1");
    assert_eq!(done["result"]["ok"], true);
    assert_eq!(done["result"]["text"], "alpha beta gamma");

    let received = fs::read_to_string(&log_path).unwrap();
    assert!(!received.contains(&sys_secret), "系统提示词秘钥发生泄漏");
    assert!(!received.contains(&user_secret), "用户提示词秘钥发生泄漏");
    let messages: Vec<Value> = received.lines().map(|l| serde_json::from_str(l).unwrap()).collect();
    let prompt_msg = messages.iter().find(|m| m["method"] == "session/prompt").unwrap();
    let sent = prompt_msg["params"]["prompt"][0]["text"].as_str().unwrap();
    assert!(sent.starts_with("<system>\n"));
    assert!(sent.contains("</system>\n\n"));
    assert!(sent.contains("[REDACTED:sk]"));
    assert!(sent.contains("{{kept}}"));

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn acp_stream_cancel_returns_fast_and_reaps_child() {
    let dir = temp_dir("acp-cancel");
    let script = write_mock_acp(&dir);
    let log_path = dir.join("stdin.log");
    let pid_path = dir.join("server.pid");
    let python = find_binary("python3").expect("需要 python3 运行 mock ACP server");
    let command_line = acp_shell_command(&python, &script, "block", &log_path, Some(&pid_path));

    let input = json!({
        "command": "sh",
        "args": ["-c", command_line],
        "cwd": dir.to_string_lossy(),
        "userPrompt": "hello",
        "runId": "acp-cancel-1",
        "timeoutSecs": 5,
    });
    let handle = thread::spawn(move || {
        let started = Instant::now();
        let (result, events) = stream_acp(input);
        (result, started.elapsed(), events)
    });
    thread::sleep(Duration::from_millis(150));
    let cancel_id = CString::new("acp-cancel-1").unwrap();
    let cancelled = call(clipforge_core_cancel_run(cancel_id.as_ptr()));
    assert_eq!(cancelled["ok"], true);
    assert_eq!(cancelled["cancelled"], true);

    let (result, elapsed, events) = handle.join().unwrap();
    assert!(elapsed < Duration::from_secs(1), "取消响应过慢: {elapsed:?}");
    assert_eq!(result["ok"], false);
    assert_eq!(result["cancelled"], true);
    assert_eq!(result["error"], "cancelled");
    assert_eq!(done_event(&events)["result"]["cancelled"], true);

    let pid = fs::read_to_string(&pid_path).expect("mock ACP 应已写入 pid").trim().to_string();
    wait_pid_dead(&pid);
    let _ = fs::remove_dir_all(&dir);
}

fn write_mock_pi(dir: &Path, python: &str, stream_body: bool, pid_path: Option<&Path>) -> (PathBuf, PathBuf) {
    let args_log = dir.join("pi-args.log");
    let script = dir.join("mock_pi_stream.py");
    if stream_body {
        let body = r#"import json, sys, time
log_path = sys.argv[1]
with open(log_path, "w", encoding="utf-8") as f:
    for arg in sys.argv[2:]:
        f.write(arg + "\n")
def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()
time.sleep(0.02)
send({"type": "message_update", "delta": "hello "})
time.sleep(0.25)
send({"type": "message_update", "delta": "world"})
time.sleep(0.25)
send({"type": "message_end", "message": {"content": [{"type": "text", "text": "hello world"}]}})
"#;
        fs::write(&script, body).unwrap();
        let wrapper = dir.join("mock-pi");
        let content = format!(
            "#!/bin/sh\nexec {} {} {} \"$@\"\n",
            shell_quote(python),
            shell_quote(script.to_str().unwrap()),
            shell_quote(args_log.to_str().unwrap()),
        );
        write_executable(&wrapper, &content);
        return (wrapper, args_log);
    }
    let pid = pid_path.expect("block mock 需要 pid 路径");
    let wrapper = dir.join("mock-pi-block");
    let content = format!(
        "#!/bin/sh\necho $$ > {}\nexec sleep 30\n",
        shell_quote(pid.to_str().unwrap())
    );
    write_executable(&wrapper, &content);
    (wrapper, args_log)
}

#[test]
fn pi_stream_deltas_arrive_realtime_without_final_duplication() {
    let dir = temp_dir("pi-stream");
    let python = find_binary("python3").expect("需要 python3 运行 mock pi");
    let (script, args_log) = write_mock_pi(&dir, &python, true, None);

    let (result, events) = stream_pi(json!({
        "prompt": "hi {{kept}}",
        "command": script.to_string_lossy(),
        "cwd": dir.to_string_lossy(),
        "runId": "pi-stream-1",
        "timeoutSecs": 10,
    }));

    assert_eq!(result["ok"], true, "pi 流式运行失败: {result}");
    assert_eq!(result["protocol"], "pi_json");
    assert_eq!(result["text"], "hello world");
    assert_eq!(result["cancelled"], false);
    assert!(result["ttftMs"].as_u64().is_some());

    assert_eq!(phases(&events), vec!["spawning", "waiting_first_token", "streaming"]);
    assert_eq!(deltas(&events), vec!["hello ", "world"], "final_message 不应重复推送已发 delta");
    let done = done_event(&events);
    assert_eq!(done["result"]["text"], "hello world");

    let delta_ts: Vec<u128> = events
        .iter()
        .filter(|(_, v)| v["event"] == "delta")
        .map(|(ts, _)| *ts)
        .collect();
    let done_ts = events.last().unwrap().0;
    assert!(
        done_ts >= delta_ts[0] + 200,
        "首个 delta 未实时到达: first={}, done={done_ts}",
        delta_ts[0]
    );

    let logged = fs::read_to_string(&args_log).unwrap();
    let args: Vec<&str> = logged.lines().collect();
    let mode_pos = args.iter().position(|a| *a == "--mode").expect("流式模式应默认传 --mode");
    assert_eq!(args[mode_pos + 1], "json");

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn pi_stream_cancel_returns_fast_and_reaps_child() {
    let dir = temp_dir("pi-cancel");
    let python = find_binary("python3").expect("需要 python3 运行 mock pi");
    let pid_path = dir.join("pi.pid");
    let (script, _) = write_mock_pi(&dir, &python, false, Some(&pid_path));

    let input = json!({
        "prompt": "hi",
        "command": script.to_string_lossy(),
        "cwd": dir.to_string_lossy(),
        "runId": "pi-cancel-1",
        "timeoutSecs": 5,
    });
    let handle = thread::spawn(move || {
        let started = Instant::now();
        let (result, events) = stream_pi(input);
        (result, started.elapsed(), events)
    });
    thread::sleep(Duration::from_millis(150));
    let cancel_json = CString::new(r#"{"runId":"pi-cancel-1"}"#).unwrap();
    let cancelled = call(clipforge_core_cancel_run(cancel_json.as_ptr()));
    assert_eq!(cancelled["ok"], true);
    assert_eq!(cancelled["cancelled"], true);

    let (result, elapsed, events) = handle.join().unwrap();
    assert!(elapsed < Duration::from_secs(1), "取消响应过慢: {elapsed:?}");
    assert_eq!(result["ok"], false);
    assert_eq!(result["cancelled"], true);
    assert_eq!(result["error"], "cancelled");
    assert_eq!(done_event(&events)["result"]["cancelled"], true);

    let pid = fs::read_to_string(&pid_path).expect("mock pi 应已写入 pid").trim().to_string();
    wait_pid_dead(&pid);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn ffi_stream_and_cancel_invalid_inputs_are_safe() {
    let null_stream = call(clipforge_core_run_acp_stream(std::ptr::null(), None, std::ptr::null_mut()));
    assert_eq!(null_stream["ok"], false);
    let null_pi_stream = call(clipforge_core_run_pi_stream(std::ptr::null(), None, std::ptr::null_mut()));
    assert_eq!(null_pi_stream["ok"], false);

    let bad_json = CString::new("{not json").unwrap();
    let bad_acp = call(clipforge_core_run_acp_stream(bad_json.as_ptr(), None, std::ptr::null_mut()));
    assert_eq!(bad_acp["ok"], false);
    assert!(bad_acp["error"].as_str().unwrap().contains("invalid json"));
    let bad_pi = call(clipforge_core_run_pi_stream(bad_json.as_ptr(), None, std::ptr::null_mut()));
    assert_eq!(bad_pi["ok"], false);
    assert!(bad_pi["error"].as_str().unwrap().contains("invalid json"));

    let bad_utf8 = CString::from_vec_with_nul(vec![0xff, 0x00]).unwrap();
    let bad_utf8_result = call(clipforge_core_run_acp_stream(bad_utf8.as_ptr(), None, std::ptr::null_mut()));
    assert_eq!(bad_utf8_result["ok"], false);
    assert_eq!(bad_utf8_result["error"], "invalid utf-8 input");

    let null_cancel = call(clipforge_core_cancel_run(std::ptr::null()));
    assert_eq!(null_cancel["ok"], false);
    let empty_cancel = CString::new("   ").unwrap();
    let empty_result = call(clipforge_core_cancel_run(empty_cancel.as_ptr()));
    assert_eq!(empty_result["ok"], false);
    let bad_cancel_json = CString::new("{not json").unwrap();
    let bad_cancel = call(clipforge_core_cancel_run(bad_cancel_json.as_ptr()));
    assert_eq!(bad_cancel["ok"], false);
    assert!(bad_cancel["error"].as_str().unwrap().contains("invalid json"));
    let missing_id = CString::new("{}").unwrap();
    let missing_result = call(clipforge_core_cancel_run(missing_id.as_ptr()));
    assert_eq!(missing_result["ok"], false);

    let unknown_bare = CString::new("no-such-run").unwrap();
    let unknown = call(clipforge_core_cancel_run(unknown_bare.as_ptr()));
    assert_eq!(unknown, json!({ "ok": true, "cancelled": false }));
    let unknown_json = CString::new(r#"{"runId":"no-such-run"}"#).unwrap();
    let unknown2 = call(clipforge_core_cancel_run(unknown_json.as_ptr()));
    assert_eq!(unknown2, json!({ "ok": true, "cancelled": false }));

    // 新旧所有单参 JSON FFI：空指针与非法 JSON 都安全返回 ok:false。
    let input_fns: [extern "C" fn(*const c_char) -> *mut c_char; 11] = [
        clipforge_core_compute_anchor,
        clipforge_core_inspect_prompt,
        clipforge_core_diff,
        clipforge_core_parse_todos,
        clipforge_core_build_dispatch,
        clipforge_core_load_prompt_config,
        clipforge_core_save_prompt_preset,
        clipforge_core_delete_prompt_preset,
        clipforge_core_run_acp_prompt,
        clipforge_core_run_pi_prompt,
        clipforge_core_cancel_run,
    ];
    for func in input_fns {
        let null_result = call(func(std::ptr::null()));
        assert_eq!(null_result["ok"], false);
        let bad = call(func(bad_json.as_ptr()));
        assert_eq!(bad["ok"], false);
        assert!(bad["error"].as_str().unwrap().contains("invalid json"), "{bad}");
    }
    clipforge_core_string_free(std::ptr::null_mut());
}
