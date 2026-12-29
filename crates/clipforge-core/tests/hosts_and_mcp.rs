//! Hosts 管理内核、C ABI、Plugin Hub 与 MCP 共管全流程测试；全部在临时目录隔离，绝不触碰真实 /etc/hosts。
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use clipforge_core::audit_log::recent_events;
use clipforge_core::ffi::clipforge_core_string_free;
use clipforge_core::ffi_hosts::clipforge_core_hosts_dispatch;
use clipforge_core::hosts::{
    compose_etc_hosts, dispatch, managed_block, validate_hosts_content, validate_profiles, HostProfile,
    HOSTS_END_MARKER, HOSTS_START_MARKER, MAX_HOSTS_BACKUPS,
};
use clipforge_core::mcp_registry::{handle_mcp_request, tool_specs};
use clipforge_core::plugin_hub::{default_capability_plugins, plugin_doctor};
use clipforge_core::app_config::AppConfig;
use serde_json::{json, Value};

fn temp_dir(name: &str) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("cf-hosts-{name}-{}-{nanos}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    dir
}
fn profile(id: &str, title: &str, enabled: bool, content: &str) -> HostProfile {
    HostProfile {
        id: id.into(), title: title.into(), enabled, kind: "local".into(), content: content.into(),
        remote_url: None, updated_at: "2026-01-01T00:00:00Z".into(), updated_by: "human".into(),
    }
}
fn paths(dir: &Path, target: &str) -> Value {
    let target_path = dir.join("etc-hosts");
    if !target_path.exists() { fs::write(&target_path, target).unwrap(); }
    json!({
        "storePath": dir.join("hosts.json"), "targetPath": target_path,
        "backupDir": dir.join("backups"), "logDir": dir.join("logs"),
    })
}
fn with_paths(base: &Value, extra: Value) -> Value {
    let mut obj = extra.as_object().cloned().unwrap_or_default();
    for (k, v) in base.as_object().unwrap() { obj.insert(k.clone(), v.clone()); }
    Value::Object(obj)
}
fn ffi_call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}
fn ffi_hosts(input: &Value) -> Value {
    let data = CString::new(input.to_string()).unwrap();
    ffi_call(unsafe { clipforge_core_hosts_dispatch(data.as_ptr()) })
}
fn mcp_call(config_path: &Path, id: i64, name: &str, args: Value) -> Value {
    let response = handle_mcp_request(config_path, &json!({
        "jsonrpc": "2.0", "id": id, "method": "tools/call",
        "params": { "name": name, "arguments": args }
    })).unwrap();
    let result = &response["result"];
    assert_eq!(result["isError"], false, "{name}: {result}");
    serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
}

#[test]
fn validate_and_compose_contract() {
    let ok = validate_hosts_content("127.0.0.1 api.local # inline\n\n# note\n::1 ipv6.local\n127.0.0.1 localhost\n");
    assert!(ok.valid());
    assert_eq!(ok.entry_count, 3);
    assert!(ok.warnings.iter().any(|w| w.contains("localhost")));
    for bad in ["not-an-ip bad.local\n", "1.2.3.4 bad domain!\n", "1.2.3.4\n", "1.2.3.4 a.local\n\u{7}\n", "1.2.3.4 a.local\0\n"] {
        assert!(!validate_hosts_content(bad).valid(), "必须拒绝: {bad:?}");
    }
    let long = format!("1.2.3.4 {}\n", "a".repeat(254));
    assert!(!validate_hosts_content(&long).valid());
    let dup = validate_profiles(&[profile("a", "A", true, "1.1.1.1 same.test\n"), profile("b", "B", true, "1.1.1.1 same.test\n")]);
    assert!(dup.valid() && dup.warnings.iter().any(|w| w.contains("same.test")));

    let base = "127.0.0.1 localhost\n# system keep\n";
    assert_eq!(compose_etc_hosts(base, &[]).unwrap(), base);
    let profiles = vec![
        profile("p1", "Dev", true, "127.0.0.1 api.local\n"),
        profile("p2", "Off", false, "127.0.0.1 off.local\n"),
    ];
    let composed = compose_etc_hosts(base, &profiles).unwrap();
    assert!(composed.starts_with(base));
    assert!(composed.contains(HOSTS_START_MARKER) && composed.contains(HOSTS_END_MARKER));
    assert!(composed.contains("# Profile: Dev (p1)") && composed.contains("127.0.0.1 api.local"));
    assert!(!composed.contains("off.local"));
    assert_eq!(compose_etc_hosts(&composed, &[]).unwrap(), base, "无启用方案时移除托管区块并保留系统内容");
    assert_eq!(managed_block(&profiles[1..]), "");

    let wrapped = format!("before\n{HOSTS_START_MARKER}\nold\n{HOSTS_END_MARKER}\nafter\n");
    let merged = compose_etc_hosts(&wrapped, &profiles).unwrap();
    assert!(merged.starts_with("before\n") && merged.ends_with("after\n") && !merged.contains("old"));
    for corrupt in [
        format!("{HOSTS_START_MARKER}\n"), format!("{HOSTS_END_MARKER}\n"),
        format!("{HOSTS_START_MARKER}\n{HOSTS_START_MARKER}\n{HOSTS_END_MARKER}\n"),
        format!("{HOSTS_END_MARKER}\n{HOSTS_START_MARKER}\n"),
    ] {
        assert!(compose_etc_hosts(&corrupt, &profiles).is_err(), "损坏标记必须 fail-closed");
    }
}

#[test]
fn hosts_dispatch_full_lifecycle_isolated() {
    let dir = temp_dir("lifecycle");
    let base = "127.0.0.1 localhost\n# system keep\n";
    let p = paths(&dir, base);
    let target = dir.join("etc-hosts");

    let status = dispatch(&with_paths(&p, json!({"action": "status"})), "human").unwrap();
    assert_eq!((status["ok"].as_bool(), status["writable"].as_bool(), status["profileCount"].as_u64()), (Some(true), Some(true), Some(0)));
    assert_eq!(status["managedBlockPresent"], false);
    assert!(status["owner"].as_str().is_some_and(|o| o.contains(':')));

    let up1 = dispatch(&with_paths(&p, json!({"action": "upsert", "id": "p1", "title": "Dev", "content": "127.0.0.1 api.local # inline\n"})), "human").unwrap();
    assert_eq!((up1["profile"]["id"].as_str(), up1["profile"]["enabled"].as_bool()), (Some("p1"), Some(true)));
    assert_eq!(up1["profile"]["updatedBy"], "human");
    let up2 = dispatch(&with_paths(&p, json!({"action": "upsert", "id": "p2", "title": "Local", "enabled": false, "kind": "remote", "remoteUrl": "https://example.com/hosts", "content": "127.0.0.1 localhost\n"})), "human").unwrap();
    assert_eq!((up2["profile"]["enabled"].as_bool(), up2["profile"]["remoteUrl"].as_str()), (Some(false), Some("https://example.com/hosts")));

    let toggled = dispatch(&with_paths(&p, json!({"action": "toggle", "id": "p2", "enabled": true})), "human").unwrap();
    assert_eq!(toggled["profile"]["enabled"], true);
    let list = dispatch(&with_paths(&p, json!({"action": "list"})), "human").unwrap();
    assert_eq!(list["profiles"].as_array().unwrap().len(), 2);
    assert_eq!(list["systemHosts"], base);
    assert!(list["managedBlock"].as_str().unwrap().contains("# Profile: Dev (p1)"));
    assert!(list["warnings"].as_array().unwrap().iter().any(|w| w.as_str().unwrap().contains("localhost")));

    let preview = dispatch(&with_paths(&p, json!({"action": "preview"})), "human").unwrap();
    assert!(preview["composed"].as_str().unwrap().contains("127.0.0.1 api.local"));
    assert!(preview["addedLines"].as_u64().unwrap() > 0 && preview["removedLines"].as_u64().unwrap() == 0);

    let dry = dispatch(&with_paths(&p, json!({"action": "apply", "previewOnly": true})), "human").unwrap();
    assert_eq!((dry["applied"].as_bool(), dry["previewOnly"].as_bool(), dry["backupId"].is_null()), (Some(false), Some(true), true));
    assert_eq!(fs::read_to_string(&target).unwrap(), base, "previewOnly 绝不写目标");

    let applied = dispatch(&with_paths(&p, json!({"action": "apply"})), "human").unwrap();
    let backup1 = applied["backupId"].as_str().unwrap().to_string();
    assert_eq!((applied["applied"].as_bool(), applied["previewOnly"].as_bool()), (Some(true), Some(false)));
    let written = fs::read_to_string(&target).unwrap();
    assert_eq!(written, applied["composed"].as_str().unwrap());
    assert!(written.starts_with(base) && written.contains("api.local") && written.contains("localhost") == true);
    assert!(dir.join("backups").join(format!("{backup1}.hosts")).is_file());
    let events = recent_events(&dir.join("logs"), 10, Some("hosts")).unwrap();
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].action, "apply");

    let again = dispatch(&with_paths(&p, json!({"action": "apply"})), "human").unwrap();
    assert_eq!((again["applied"].as_bool(), again["backupId"].is_null()), (Some(true), true), "内容未变不重复备份");
    let backups = dispatch(&with_paths(&p, json!({"action": "backups"})), "human").unwrap();
    assert_eq!(backups["backups"].as_array().unwrap().len(), 1);
    let b = &backups["backups"][0];
    assert!(b["id"].is_string() && b["createdAt"].is_string() && b["size"].as_u64().unwrap() > 0 && b["lines"].as_u64().unwrap() > 0 && b["path"].is_string());

    let status = dispatch(&with_paths(&p, json!({"action": "status"})), "human").unwrap();
    assert_eq!((status["managedBlockPresent"].as_bool(), status["enabledCount"].as_u64(), status["backupCount"].as_u64()), (Some(true), Some(2), Some(1)));
    assert_eq!(status["activeEntriesCount"], 2);
    assert!(status["lastAppliedAt"].is_string());

    let off = dispatch(&with_paths(&p, json!({"action": "toggle", "id": "p1", "apply": true})), "human").unwrap();
    assert_eq!((off["profile"]["enabled"].as_bool(), off["applied"].as_bool()), (Some(false), Some(true)));
    assert!(!fs::read_to_string(&target).unwrap().contains("api.local"));
    let on = dispatch(&with_paths(&p, json!({"action": "toggle", "id": "p1", "apply": true})), "human").unwrap();
    assert_eq!((on["profile"]["enabled"].as_bool(), on["applied"].as_bool()), (Some(true), Some(true)));

    let rolled = dispatch(&with_paths(&p, json!({"action": "rollback", "id": backup1})), "human").unwrap();
    assert_eq!(rolled["restoredBackupId"], backup1.as_str());
    assert!(rolled["safetyBackupId"].is_string());
    assert_eq!(fs::read_to_string(&target).unwrap(), base, "回滚应恢复初始 hosts");

    let deleted = dispatch(&with_paths(&p, json!({"action": "delete", "id": "p2", "apply": true})), "human").unwrap();
    assert_eq!((deleted["deleted"].as_bool(), deleted["applied"].as_bool()), (Some(true), Some(true)));
    assert_eq!(deleted["profiles"].as_array().unwrap().len(), 1);

    assert!(dispatch(&with_paths(&p, json!({"action": "upsert", "title": "Bad", "content": "bad-ip bad.local\n"})), "human").is_err());
    let valid = dispatch(&with_paths(&p, json!({"action": "validate", "content": "127.0.0.1 a.test\n"})), "human").unwrap();
    assert_eq!((valid["valid"].as_bool(), valid["entryCount"].as_u64()), (Some(true), Some(1)));
    let invalid = dispatch(&with_paths(&p, json!({"action": "validate", "content": "bad\n"})), "human").unwrap();
    assert_eq!(invalid["valid"], false);
    assert!(dispatch(&with_paths(&p, json!({"action": "rollback", "id": "../escape"})), "human").is_err());
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn backup_retention_keeps_latest_50() {
    let dir = temp_dir("retention");
    let p = paths(&dir, "127.0.0.1 localhost\n");
    let backup_dir = dir.join("backups");
    fs::create_dir_all(&backup_dir).unwrap();
    for i in 1..=55 {
        fs::write(backup_dir.join(format!("20200101-000000-{i:02}.hosts")), "1.1.1.1 old.test\n").unwrap();
    }
    dispatch(&with_paths(&p, json!({"action": "upsert", "id": "p1", "title": "T", "content": "127.0.0.1 a.test\n"})), "human").unwrap();
    let applied = dispatch(&with_paths(&p, json!({"action": "apply"})), "human").unwrap();
    let new_id = applied["backupId"].as_str().unwrap();
    let backups = dispatch(&with_paths(&p, json!({"action": "backups"})), "human").unwrap();
    let items = backups["backups"].as_array().unwrap();
    assert_eq!(items.len(), MAX_HOSTS_BACKUPS);
    assert_eq!(items[0]["id"], new_id);
    assert!(!backup_dir.join("20200101-000000-06.hosts").exists(), "最旧备份应被清理");
    assert!(backup_dir.join("20200101-000000-07.hosts").exists());
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn mcp_and_ffi_hosts_share_single_source() {
    let specs = tool_specs();
    assert_eq!(specs.len(), 38);
    let names: Vec<&str> = specs.iter().map(|s| s.name.as_str()).collect();
    let mut sorted = names.clone();
    sorted.sort();
    sorted.dedup();
    assert_eq!(names, sorted);
    for name in ["clipforge.hosts.apply", "clipforge.hosts.backups", "clipforge.hosts.delete", "clipforge.hosts.list", "clipforge.hosts.rollback", "clipforge.hosts.toggle", "clipforge.hosts.upsert"] {
        assert!(names.contains(&name), "缺少 MCP 工具 {name}");
    }
    assert_eq!(default_capability_plugins().len(), 6);
    let report = plugin_doctor(&AppConfig::default());
    assert_eq!((report.total, report.enabled_count, report.needs_permission, report.mcp_tool_total), (6, 6, 2, 20));
    let hosts_plugin = report.plugins.iter().find(|p| p.kind == "hosts").unwrap();
    assert_eq!((hosts_plugin.id.as_str(), hosts_plugin.mcp_tool_count, hosts_plugin.status.as_str()), ("hosts-plugin", 7, "needs_permission"));
    assert!(hosts_plugin.requires_permission && hosts_plugin.permission_hint.contains("/etc/hosts"));

    let dir = temp_dir("mcp");
    let base = "127.0.0.1 localhost\n";
    let p = paths(&dir, base);
    let cfg = dir.join("app-config.json");
    let target = dir.join("etc-hosts");
    let args = |extra: Value| with_paths(&p, extra);

    let up = mcp_call(&cfg, 1, "clipforge.hosts.upsert", args(json!({"id": "m1", "title": "MCP", "content": "127.0.0.1 mcp.local\n"})));
    assert_eq!(up["profile"]["updatedBy"], "mcp");
    let listed = mcp_call(&cfg, 2, "clipforge.hosts.list", args(json!({})));
    assert_eq!(listed["profiles"].as_array().unwrap().len(), 1);
    let dry = mcp_call(&cfg, 3, "clipforge.hosts.apply", args(json!({"previewOnly": true})));
    assert_eq!((dry["applied"].as_bool(), dry["previewOnly"].as_bool()), (Some(false), Some(true)));
    let applied = mcp_call(&cfg, 4, "clipforge.hosts.apply", args(json!({})));
    assert_eq!(applied["applied"], true);
    assert!(fs::read_to_string(&target).unwrap().contains("mcp.local"));
    let toggled = mcp_call(&cfg, 5, "clipforge.hosts.toggle", args(json!({"id": "m1", "apply": true})));
    assert_eq!((toggled["profile"]["enabled"].as_bool(), toggled["profile"]["updatedBy"].as_str()), (Some(false), Some("mcp")));
    let backups = mcp_call(&cfg, 6, "clipforge.hosts.backups", args(json!({})));
    assert!(backups["backups"].as_array().unwrap().len() >= 2);
    let rolled = mcp_call(&cfg, 7, "clipforge.hosts.rollback", args(json!({})));
    assert!(rolled["restoredBackupId"].is_string() && rolled["safetyBackupId"].is_string());
    let deleted = mcp_call(&cfg, 8, "clipforge.hosts.delete", args(json!({"id": "m1"})));
    assert_eq!(deleted["deleted"], true);

    let status = ffi_hosts(&with_paths(&p, json!({"action": "status"})));
    assert_eq!((status["ok"].as_bool(), status["writable"].as_bool(), status["profileCount"].as_u64()), (Some(true), Some(true), Some(0)));
    let ffi_up = ffi_hosts(&with_paths(&p, json!({"action": "upsert", "id": "h1", "title": "Human", "content": "127.0.0.1 human.local\n"})));
    assert_eq!(ffi_up["profile"]["updatedBy"], "human");
    let bad_markers = dir.join("bad-hosts");
    fs::write(&bad_markers, format!("{HOSTS_START_MARKER}\n")).unwrap();
    let failed = ffi_hosts(&json!({"action": "apply", "storePath": p["storePath"], "targetPath": bad_markers, "backupDir": p["backupDir"], "logDir": p["logDir"]}));
    assert_eq!(failed["ok"], false);
    assert!(failed["error"].as_str().unwrap().contains("标记"));

    let null_res = ffi_call(unsafe { clipforge_core_hosts_dispatch(std::ptr::null()) });
    assert_eq!(null_res["ok"], false);
    let bad = CString::new("{bad").unwrap();
    let invalid = ffi_call(unsafe { clipforge_core_hosts_dispatch(bad.as_ptr()) });
    assert_eq!(invalid["ok"], false);
    assert!(invalid["error"].as_str().unwrap().contains("invalid json"));
    let _ = fs::remove_dir_all(&dir);
}
