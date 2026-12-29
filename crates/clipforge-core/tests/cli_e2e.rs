//! `clipforge` CLI 端到端测试：全部在临时目录隔离，绝不触碰真实 `/etc/hosts`、用户配置或剪贴板库。
use std::fs;
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Output, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

fn temp_dir(name: &str) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("cf-cli-{name}-{}-{nanos}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    dir
}

/// 临时目录沙箱：通过全局选项把 hosts / 配置 / 剪贴板库全部隔离到独立路径。
struct Sandbox {
    dir: PathBuf,
    store: PathBuf,
    target: PathBuf,
    backups: PathBuf,
    logs: PathBuf,
    config: PathBuf,
    db: PathBuf,
}

impl Sandbox {
    fn new(name: &str) -> Self {
        let dir = temp_dir(name);
        let sb = Self {
            store: dir.join("hosts.json"),
            target: dir.join("etc-hosts"),
            backups: dir.join("hosts-backups"),
            logs: dir.join("logs"),
            config: dir.join("app-config.json"),
            db: dir.join("clips.db"),
            dir,
        };
        fs::write(&sb.target, "127.0.0.1 localhost\n").unwrap();
        sb
    }
    fn global_args(&self) -> Vec<String> {
        let pairs = [
            ("--store", &self.store),
            ("--target", &self.target),
            ("--backup-dir", &self.backups),
            ("--log-dir", &self.logs),
            ("--config", &self.config),
            ("--db", &self.db),
        ];
        let mut args = Vec::new();
        for (flag, path) in pairs {
            args.push(flag.to_string());
            args.push(path.to_string_lossy().into_owned());
        }
        args
    }
    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_clipforge"))
            .args(self.global_args())
            .args(args)
            .output()
            .unwrap()
    }
    fn run_stdin(&self, args: &[&str], input: &str) -> Output {
        let mut child = Command::new(env!("CARGO_BIN_EXE_clipforge"))
            .args(self.global_args())
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        child.stdin.as_mut().unwrap().write_all(input.as_bytes()).unwrap();
        child.wait_with_output().unwrap()
    }
    fn target_text(&self) -> String {
        fs::read_to_string(&self.target).unwrap_or_default()
    }
    fn store_profiles(&self) -> Vec<Value> {
        let text = fs::read_to_string(&self.store).unwrap();
        let value: Value = serde_json::from_str(&text).unwrap();
        value["profiles"].as_array().cloned().unwrap_or_default()
    }
}

fn code(output: &Output) -> i32 {
    output.status.code().unwrap_or(-1)
}
fn stdout(output: &Output) -> String {
    String::from_utf8_lossy(&output.stdout).into_owned()
}
fn json_out(output: &Output) -> Value {
    let text = stdout(output);
    serde_json::from_str(text.trim()).unwrap_or_else(|e| panic!("stdout 不是合法 JSON: {e}\n{text}"))
}
fn assert_fail_json(output: &Output, expected_code: i32, needle: &str) {
    assert_eq!(code(output), expected_code, "stdout={}", stdout(output));
    let value = json_out(output);
    assert_eq!(value["ok"], false, "{value}");
    let error = value["error"].as_str().unwrap_or("");
    assert!(error.contains(needle), "错误信息缺少 `{needle}`: {error}");
}

#[test]
fn version_help_and_exit_codes() {
    let sb = Sandbox::new("version");
    let out = sb.run(&["version", "--json"]);
    assert_eq!(code(&out), 0);
    let value = json_out(&out);
    assert_eq!(value["ok"], true);
    assert_eq!(value["name"], "clipforge");
    assert_eq!(value["version"], env!("CARGO_PKG_VERSION"));
    assert_eq!(value["abiSymbols"], 48);
    assert_eq!(value["mcpTools"], 38);

    let human = sb.run(&["version"]);
    assert_eq!(code(&human), 0);
    assert!(stdout(&human).contains("clipforge"));

    let help = sb.run(&["--help"]);
    assert_eq!(code(&help), 0);
    assert!(stdout(&help).contains("hosts sync"));

    let human_error = sb.run(&["nope"]);
    assert_eq!(code(&human_error), 2);
    assert!(stdout(&human_error).is_empty());
    assert!(String::from_utf8_lossy(&human_error.stderr).contains("未知子命令"));

    assert_fail_json(&sb.run(&["nope", "--json"]), 2, "未知子命令");
    assert_fail_json(&sb.run(&["hosts", "list", "--bogus", "--json"]), 2, "未知选项");
    assert_fail_json(&sb.run(&["hosts", "upsert", "--id", "x", "--json"]), 2, "--title");
    assert_fail_json(&sb.run(&["hosts", "upsert", "--id", "x", "--title", "X", "--enabled", "maybe", "--json"]), 2, "true 或 false");
    assert_fail_json(&sb.run(&["hosts", "toggle", "--id", "a", "--group", "g", "--json"]), 2, "二选一");
    assert_fail_json(&sb.run(&["hosts", "rollback", "--json"]), 2, "--id");
}

#[test]
fn init_project_and_sync_json_flow() {
    let sb = Sandbox::new("sync-json");
    let decl_dir = sb.dir.join("project").join(".clipforge");
    let init = sb.run(&["hosts", "init-project", "--dir", decl_dir.to_str().unwrap(), "--group", "dev", "--json"]);
    assert_eq!(code(&init), 0, "stderr={}", String::from_utf8_lossy(&init.stderr));
    let init_value = json_out(&init);
    assert_eq!(init_value["ok"], true);
    assert_eq!(init_value["group"], "dev");
    let decl_path = decl_dir.join("hosts.json");
    assert_eq!(init_value["path"], decl_path.to_string_lossy().as_ref());
    let template: Value = serde_json::from_str(&fs::read_to_string(&decl_path).unwrap()).unwrap();
    assert_eq!(template["group"], "dev");
    assert_eq!(template["profiles"][0]["enabled"], false);
    assert!(template["profiles"][0]["content"].as_str().unwrap().contains("127.0.0.1 api.local"));

    assert_fail_json(&sb.run(&["hosts", "init-project", "--dir", decl_dir.to_str().unwrap(), "--json"]), 1, "已存在");
    let forced = sb.run(&["hosts", "init-project", "--dir", decl_dir.to_str().unwrap(), "--group", "dev", "--force", "--json"]);
    assert_eq!(code(&forced), 0);

    let sync_dir = sb.dir.join("proj2").join(".clipforge");
    fs::create_dir_all(&sync_dir).unwrap();
    let sync_file = sync_dir.join("hosts.json");
    let sync_doc = json!({
        "group": "project",
        "profiles": [
            { "id": "api", "title": "API", "enabled": true, "content": "127.0.0.1 api.local\n", "remoteUrl": "https://example.com/api.hosts" },
            { "title": "Docs Site", "group": "docs", "enabled": false, "content": "127.0.0.1 docs.local\n" }
        ]
    });
    fs::write(&sync_file, serde_json::to_string_pretty(&sync_doc).unwrap()).unwrap();
    let path_arg = sync_file.to_str().unwrap();

    let first = sb.run(&["hosts", "sync", "--file", path_arg, "--json"]);
    assert_eq!(code(&first), 0, "stderr={}", String::from_utf8_lossy(&first.stderr));
    let first_value = json_out(&first);
    assert_eq!(first_value["ok"], true);
    assert_eq!(first_value["syncedCount"], 2);
    assert_eq!(first_value["group"], "project");
    assert_eq!(first_value["applied"], false);
    assert_eq!(first_value["previewOnly"], false);
    assert_eq!(first_value["profiles"].as_array().unwrap().len(), 2);
    assert_eq!(first_value["profiles"][1]["id"], "docs-site");
    let stored = sb.store_profiles();
    assert_eq!(stored.len(), 2);
    assert_eq!(stored[0]["enabled"], true);
    assert_eq!(stored[0]["remoteUrl"], "https://example.com/api.hosts");
    assert_eq!(stored[0]["updatedBy"], "cli");
    assert_eq!(stored[1]["enabled"], false);
    assert!(!sb.target_text().contains("ClipForge Hosts START"));

    let second = sb.run(&["hosts", "sync", "--file", path_arg, "--json"]);
    assert_eq!(code(&second), 0);
    assert_eq!(sb.store_profiles().len(), 2, "重复 sync 必须幂等");

    let list_all = json_out(&sb.run(&["hosts", "list", "--json"]));
    assert_eq!(list_all["profiles"].as_array().unwrap().len(), 2);
    let list_docs = json_out(&sb.run(&["hosts", "list", "--group", "docs", "--json"]));
    assert_eq!(list_docs["profiles"].as_array().unwrap().len(), 1);
    assert_eq!(list_docs["profiles"][0]["id"], "docs-site");

    let human_list = sb.run(&["hosts", "list"]);
    assert_eq!(code(&human_list), 0);
    let human_text = stdout(&human_list);
    assert!(human_text.contains("分组:"), "{human_text}");
    assert!(human_text.contains("[x] api  API"), "{human_text}");
    assert!(human_text.contains("[ ] docs-site  Docs Site"), "{human_text}");
    assert!(human_text.contains("https://example.com/api.hosts"), "{human_text}");

    let applied = sb.run(&["hosts", "sync", "--file", path_arg, "--apply", "--json"]);
    assert_eq!(code(&applied), 0, "stderr={}", String::from_utf8_lossy(&applied.stderr));
    let applied_value = json_out(&applied);
    assert_eq!(applied_value["applied"], true);
    assert_eq!(applied_value["previewOnly"], false);
    let target = sb.target_text();
    assert!(target.contains("127.0.0.1 localhost"));
    assert!(target.contains("# --- ClipForge Hosts START ---"));
    assert!(target.contains("127.0.0.1 api.local"));
    assert!(!target.contains("docs.local"));

    let status_value = json_out(&sb.run(&["hosts", "status", "--json"]));
    assert_eq!(status_value["ok"], true);
    assert_eq!(status_value["writable"], true);
    assert_eq!(status_value["profileCount"], 2);
    assert_eq!(status_value["enabledCount"], 1);
    assert_eq!(status_value["managedBlockPresent"], true);
    assert_eq!(status_value["activeEntriesCount"], 1);

    let human_status = stdout(&sb.run(&["hosts", "status"]));
    assert!(human_status.contains("可写:"), "{human_status}");
    assert!(human_status.contains("属主:"), "{human_status}");
    assert!(human_status.contains("活跃条目: 1"), "{human_status}");

    let dry = sb.run(&["hosts", "sync", "--file", path_arg, "--group", "override", "--dry-run", "--json"]);
    assert_eq!(code(&dry), 0);
    let dry_value = json_out(&dry);
    assert_eq!(dry_value["previewOnly"], true);
    assert_eq!(dry_value["applied"], false);
    assert_eq!(dry_value["group"], "override");
    assert_eq!(sb.target_text(), target, "--dry-run 不得写目标 hosts");
}

#[test]
fn upsert_toggle_validate_apply_backup_rollback() {
    let sb = Sandbox::new("hosts");
    let out = sb.run(&["hosts", "upsert", "--id", "a", "--title", "Alpha", "--group", "work", "--content", "127.0.0.1 a.local\n", "--enabled", "false", "--json"]);
    assert_eq!(code(&out), 0, "stderr={}", String::from_utf8_lossy(&out.stderr));
    let value = json_out(&out);
    assert_eq!(value["profile"]["id"], "a");
    assert_eq!(value["profile"]["group"], "work");
    assert_eq!(value["profile"]["enabled"], false);
    assert_eq!(value["profile"]["updatedBy"], "cli");

    let b_file = sb.dir.join("b.hosts");
    fs::write(&b_file, "127.0.0.1 b.local\n").unwrap();
    let b_out = sb.run(&["hosts", "upsert", "--id", "b", "--title", "Beta", "--group", "work", "--file", b_file.to_str().unwrap(), "--enabled", "false", "--remote-url", "https://b.example/hosts", "--json"]);
    assert_eq!(code(&b_out), 0);
    let b_value = json_out(&b_out);
    assert_eq!(b_value["profile"]["remoteUrl"], "https://b.example/hosts");
    assert_eq!(b_value["profile"]["content"], "127.0.0.1 b.local\n");

    let c_out = sb.run(&["hosts", "upsert", "--id", "c", "--title", "Gamma", "--group", "other", "--content", "127.0.0.1 c.local\n", "--enabled", "false", "--json"]);
    assert_eq!(code(&c_out), 0);

    let valid = sb.run(&["hosts", "validate", "--content", "127.0.0.1 ok.local\n", "--json"]);
    assert_eq!(code(&valid), 0);
    let valid_value = json_out(&valid);
    assert_eq!(valid_value["valid"], true);
    assert_eq!(valid_value["entryCount"], 1);
    assert!(stdout(&sb.run(&["hosts", "validate", "--content", "127.0.0.1 ok.local\n"])).contains("校验通过"));

    assert_fail_json(&sb.run(&["hosts", "validate", "--content", "not-an-ip bad.local\n", "--json"]), 1, "校验失败");
    let stdin_valid = sb.run_stdin(&["hosts", "validate", "--stdin", "--json"], "127.0.0.1 stdin.local\n");
    assert_eq!(code(&stdin_valid), 0);
    assert_eq!(json_out(&stdin_valid)["valid"], true);

    let base_target = sb.target_text();
    let dry = sb.run(&["hosts", "apply", "--dry-run", "--json"]);
    assert_eq!(code(&dry), 0);
    let dry_value = json_out(&dry);
    assert_eq!(dry_value["previewOnly"], true);
    assert_eq!(dry_value["applied"], false);
    assert_eq!(sb.target_text(), base_target, "dry-run 不得写目标");

    let toggle = sb.run(&["hosts", "toggle", "--group", "work", "--enabled", "true", "--apply", "--json"]);
    assert_eq!(code(&toggle), 0, "stderr={}", String::from_utf8_lossy(&toggle.stderr));
    let toggle_value = json_out(&toggle);
    assert_eq!(toggle_value["enabled"], true);
    assert_eq!(toggle_value["applied"], true);
    assert_eq!(toggle_value["affectedIds"].as_array().unwrap().len(), 2);
    let target = sb.target_text();
    assert!(target.contains("127.0.0.1 a.local"));
    assert!(target.contains("127.0.0.1 b.local"));
    assert!(!target.contains("c.local"));

    let preview_value = json_out(&sb.run(&["hosts", "preview", "--json"]));
    assert!(preview_value["composed"].as_str().unwrap().contains("a.local"));
    let backups = json_out(&sb.run(&["hosts", "backups", "--json"]));
    assert_eq!(backups["backups"].as_array().unwrap().len(), 1);

    let toggle_off = sb.run(&["hosts", "toggle", "--group", "work", "--enabled", "false", "--apply", "--json"]);
    assert_eq!(code(&toggle_off), 0);
    assert!(!sb.target_text().contains("a.local"));
    let backups_after = json_out(&sb.run(&["hosts", "backups", "--json"]));
    let backup_list = backups_after["backups"].as_array().unwrap();
    assert_eq!(backup_list.len(), 2);
    let restore_id = backup_list[0]["id"].as_str().unwrap().to_string();

    let rollback = sb.run(&["hosts", "rollback", "--id", &restore_id, "--json"]);
    assert_eq!(code(&rollback), 0, "stderr={}", String::from_utf8_lossy(&rollback.stderr));
    let rollback_value = json_out(&rollback);
    assert_eq!(rollback_value["restoredBackupId"].as_str(), Some(restore_id.as_str()));
    assert!(rollback_value["safetyBackupId"].as_str().is_some());
    assert!(sb.target_text().contains("127.0.0.1 a.local"));

    let single = sb.run(&["hosts", "toggle", "--id", "c", "--enabled", "true", "--json"]);
    assert_eq!(code(&single), 0);
    let single_value = json_out(&single);
    assert_eq!(single_value["profile"]["enabled"], true);
    assert_eq!(single_value["applied"].as_bool().unwrap_or(false), false);

    let delete = sb.run(&["hosts", "delete", "--id", "b", "--json"]);
    assert_eq!(code(&delete), 0);
    let delete_value = json_out(&delete);
    assert_eq!(delete_value["deleted"], true);
    let ids: Vec<String> = delete_value["profiles"].as_array().unwrap().iter().filter_map(|p| p["id"].as_str().map(str::to_string)).collect();
    assert!(!ids.contains(&"b".to_string()));

    assert_fail_json(&sb.run(&["hosts", "delete", "--id", "missing", "--json"]), 1, "not found");
    assert_fail_json(&sb.run(&["hosts", "rollback", "--id", "missing", "--json"]), 1, "backup not found");
}

#[test]
fn raw_hosts_sync_tool_clips_plugins_config() {
    let sb = Sandbox::new("misc");
    let raw_dir = sb.dir.join("rawproj");
    fs::create_dir_all(&raw_dir).unwrap();
    let raw_file = raw_dir.join("team.hosts");
    fs::write(&raw_file, "127.0.0.1 raw.local\n").unwrap();
    let raw_path = raw_file.to_str().unwrap();

    let synced = sb.run(&["hosts", "sync", "--file", raw_path, "--json"]);
    assert_eq!(code(&synced), 0, "stderr={}", String::from_utf8_lossy(&synced.stderr));
    let synced_value = json_out(&synced);
    assert_eq!(synced_value["syncedCount"], 1);
    assert_eq!(synced_value["group"], "rawproj");
    assert_eq!(synced_value["profiles"][0]["id"], "team");
    assert_eq!(synced_value["profiles"][0]["title"], "team");
    assert_eq!(synced_value["profiles"][0]["enabled"], true);

    let applied = sb.run(&["hosts", "sync", "--file", raw_path, "--group", "override", "--apply", "--json"]);
    assert_eq!(code(&applied), 0);
    let applied_value = json_out(&applied);
    assert_eq!(applied_value["group"], "override");
    assert_eq!(applied_value["applied"], true);
    assert!(sb.target_text().contains("127.0.0.1 raw.local"));
    assert!(sb.target_text().contains("# Profile: team (team)"));

    let tool_hosts = sb.run(&["tool", "clipforge.hosts.list", "--args", r#"{"group":"override"}"#, "--json"]);
    assert_eq!(code(&tool_hosts), 0, "stderr={}", String::from_utf8_lossy(&tool_hosts.stderr));
    let tool_hosts_value = json_out(&tool_hosts);
    assert_eq!(tool_hosts_value["ok"], true);
    assert_eq!(tool_hosts_value["profiles"].as_array().unwrap().len(), 1);

    let doctor = sb.run(&["tool", "clipforge.plugins.doctor", "--json"]);
    assert_eq!(code(&doctor), 0);
    let doctor_value = json_out(&doctor);
    assert_eq!(doctor_value["ok"], true);
    assert_eq!(doctor_value["total"], 6);
    let doctor_cli = sb.run(&["plugins", "doctor", "--json"]);
    assert_eq!(code(&doctor_cli), 0);
    assert_eq!(json_out(&doctor_cli)["ok"], true);

    assert_fail_json(&sb.run(&["tool", "does.not.exist", "--json"]), 1, "unknown tool");
    assert_fail_json(&sb.run(&["tool", "clipforge.hosts.list", "--args", "{bad", "--json"]), 2, "--args JSON");
    assert_fail_json(&sb.run(&["tool", "clipforge.hosts.list", "--args", "[1]", "--json"]), 2, "JSON 对象");

    let capture = sb.run(&["clips", "capture", "--content", "hello cli world", "--tags", "alpha,beta", "--json"]);
    assert_eq!(code(&capture), 0, "stderr={}", String::from_utf8_lossy(&capture.stderr));
    let capture_value = json_out(&capture);
    assert_eq!(capture_value["ok"], true);
    assert_eq!(capture_value["inserted"], true);
    assert!(capture_value["clip"]["id"].as_str().is_some());
    assert!(sb.db.exists(), "capture 必须只写入隔离 --db");

    let stdin_capture = sb.run_stdin(&["clips", "capture", "--stdin", "--tags", "gamma", "--json"], "from stdin body");
    assert_eq!(code(&stdin_capture), 0, "stderr={}", String::from_utf8_lossy(&stdin_capture.stderr));
    assert_eq!(json_out(&stdin_capture)["inserted"], true);

    let list = json_out(&sb.run(&["clips", "list", "--limit", "10", "--json"]));
    assert_eq!(list["total"], 2);
    assert_eq!(list["clips"].as_array().unwrap().len(), 2);
    let search = json_out(&sb.run(&["clips", "search", "hello", "--json"]));
    assert_eq!(search["clips"].as_array().unwrap().len(), 1);
    assert!(search["clips"][0]["content"].as_str().unwrap().contains("hello cli world"));
    assert!(stdout(&sb.run(&["clips", "list"])).contains("hello cli world"));

    assert_fail_json(&sb.run(&["clips", "capture", "--json"]), 2, "缺少内容来源");
    assert_fail_json(&sb.run(&["clips", "list", "--limit", "0", "--json"]), 2, "--limit");

    let patch = sb.run(&["config", "patch", "--data", r#"{"defaultChannel":"agent:cli-test"}"#, "--json"]);
    assert_eq!(code(&patch), 0, "stderr={}", String::from_utf8_lossy(&patch.stderr));
    let patch_value = json_out(&patch);
    assert_eq!(patch_value["ok"], true);
    assert_eq!(patch_value["config"]["defaultChannel"], "agent:cli-test");
    assert!(sb.config.exists(), "配置必须只写入隔离 --config");
    let got = json_out(&sb.run(&["config", "get", "--json"]));
    assert_eq!(got["config"]["defaultChannel"], "agent:cli-test");
    assert_fail_json(&sb.run(&["config", "patch", "--data", "{oops", "--json"]), 2, "--data JSON");
    assert_fail_json(&sb.run(&["config", "patch", "--data", "[1]", "--json"]), 2, "JSON 对象");
    assert_fail_json(&sb.run(&["config", "patch", "--json"]), 2, "--data");
}
