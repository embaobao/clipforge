//! Agent Onboard 统一配置、Skills 扫描、输出校验、MCP 注册表/stdio 与新增 FFI 的集成测试。

use std::ffi::{CStr, CString};
use std::fs;
use std::io::Write;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{SystemTime, UNIX_EPOCH};
use clipforge_core::app_config::{
    apply_onboard, default_app_config_path, delete_app_preset, delete_group, load_app_config,
    merged_app_presets, patch_app_config, save_app_config_atomic, set_default_gateway,
    toggle_plugin, upsert_app_preset, upsert_gateway, upsert_group, GatewayConfig, GroupConfig,
};
use clipforge_core::ffi::{clipforge_core_string_free, clipforge_core_version};
use clipforge_core::ffi_onboard::{
    clipforge_core_install_skills, clipforge_core_load_app_config, clipforge_core_mcp_handle,
    clipforge_core_mcp_list_tools, clipforge_core_patch_app_config, clipforge_core_scan_skills,
    clipforge_core_validate_output,
};
use clipforge_core::mcp_registry::{handle_mcp_request, tool_specs};
use clipforge_core::output_guard::validate_output;
use clipforge_core::presets::{PresetKind, PromptPreset};
use clipforge_core::skills_scan::{
    build_preset_from_skill, install_skills_as_templates, scan_skills, SkillInfo,
};
use serde_json::{json, Value};

type JsonFfi = unsafe extern "C" fn(*const c_char) -> *mut c_char;
const JSON_FFI: [JsonFfi; 6] = [
    clipforge_core_load_app_config, clipforge_core_patch_app_config, clipforge_core_scan_skills,
    clipforge_core_install_skills, clipforge_core_validate_output, clipforge_core_mcp_handle,
];

fn temp_dir(name: &str) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("cf-onboard-{name}-{}-{nanos}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn write_file(path: &Path, contents: &str) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, contents).unwrap();
}

fn ffi_call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}

fn ffi_text(func: JsonFfi, input: &Value) -> Value {
    let data = CString::new(input.to_string()).unwrap();
    ffi_call(unsafe { func(data.as_ptr()) })
}

#[test]
fn app_config_atomic_revision_migration_and_no_plaintext_gateway_key() {
    let dir = temp_dir("config");
    let path = dir.join("app-config.json");
    write_file(&dir.join("prompt-config.json"), &json!({
        "version": 1,
        "customPresets": [{"id": "legacy", "label": "旧预设", "description": "迁移",
            "kind": "optimize", "systemPrompt": "优化 {{content}}", "supportsCustomInstruction": true}],
        "disabledPresetIds": ["concise"]
    }).to_string());
    let migrated = load_app_config(&path);
    assert_eq!(migrated.version, 1);
    assert_eq!(migrated.revision, 0);
    assert_eq!(migrated.default_channel, "agent:omp");
    assert!(migrated.one_click_template && migrated.auto_copy_result && migrated.redact_before_send);
    assert_eq!(migrated.auto_scenes.len(), 3);
    assert!(migrated.auto_scenes.iter().all(|rule| !rule.auto_run));
    assert_eq!(migrated.custom_presets.len(), 1);
    assert_eq!(migrated.custom_presets[0].id, "legacy");
    assert_eq!(migrated.disabled_preset_ids, vec!["concise".to_string()]);

    let mut cfg = migrated;
    save_app_config_atomic(&path, &mut cfg).unwrap();
    assert_eq!(cfg.revision, 1);
    save_app_config_atomic(&path, &mut cfg).unwrap();
    assert_eq!(cfg.revision, 2);
    let reloaded = load_app_config(&path);
    assert_eq!(reloaded.revision, 2);
    assert!(reloaded.warning.is_none());

    let gateway: GatewayConfig = serde_json::from_value(json!({
        "id": "gw1", "name": "主网关", "model": "gpt-x", "url": "https://api.example.com/v1",
        "isDefault": true, "requiresKey": true, "apiKey": "sk-test-not-a-real-key"
    })).unwrap();
    let cfg = upsert_gateway(&path, gateway).unwrap();
    assert_eq!(cfg.gateways.len(), 1);
    assert!(cfg.gateways[0].is_default);
    let raw = fs::read_to_string(&path).unwrap();
    assert!(!raw.contains("sk-test-not-a-real-key"));
    assert!(!raw.contains("apiKey") && !raw.contains("api_key"));
    assert_eq!(cfg.revision, 3);

    let second = GatewayConfig {
        id: "gw2".into(), name: "备用".into(), model: "m2".into(),
        url: "https://b.example.com".into(), is_default: false, requires_key: false,
    };
    upsert_gateway(&path, second).unwrap();
    let cfg = set_default_gateway(&path, "gw2").unwrap();
    assert!(cfg.gateways.iter().find(|g| g.id == "gw2").unwrap().is_default);
    assert!(!cfg.gateways.iter().find(|g| g.id == "gw1").unwrap().is_default);
    assert!(set_default_gateway(&path, "missing").is_err());

    write_file(&path, "{broken");
    let broken = load_app_config(&path);
    assert_eq!(broken.revision, 0);
    assert!(broken.warning.is_some());
    assert_eq!(broken.default_channel, "agent:omp");
    assert!(default_app_config_path().file_name().unwrap() == "app-config.json");
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn skills_scan_parses_frontmatter_dedups_and_installs_idempotently() {
    let dir = temp_dir("skills");
    let root = dir.join("skills");
    write_file(&root.join("alpha/SKILL.md"),
        "---\nname: \"Alpha Skill\"\ndescription: >\n  First line\n  second line\n---\n\n# body");
    write_file(&root.join("beta/nested/SKILL.md"),
        "---\nname: Beta\ndescription: |\n  Line one\n  Line two\n---\nbody");
    write_file(&root.join("alpha-copy/SKILL.md"),
        "---\nname: Alpha Skill\ndescription: duplicate\n---\n");
    write_file(&root.join("deep/one/two/SKILL.md"),
        "---\nname: Too Deep\ndescription: ignored\n---\n");

    let skills = scan_skills(&[root.clone()]);
    let ids: Vec<&str> = skills.iter().map(|s| s.id.as_str()).collect();
    let mut sorted = ids.clone();
    sorted.sort();
    assert_eq!(ids, sorted, "scan_skills 必须按 id 排序");
    let alpha: Vec<&SkillInfo> = skills.iter().filter(|s| s.id == "alpha-skill").collect();
    assert_eq!(alpha.len(), 1, "同名 skill 应按 id 去重");
    assert_eq!(alpha[0].name, "Alpha Skill");
    assert_eq!(alpha[0].description, "First line second line");
    assert!(alpha[0].source_path.ends_with("SKILL.md"));
    let beta = skills.iter().find(|s| s.id == "beta").expect("beta 技能");
    assert_eq!(beta.description, "Line one\nLine two");
    assert!(skills.iter().all(|s| s.name != "Too Deep"), "深度 >2 不应扫描");
    assert!(skills.iter().all(|s| !s.description.starts_with("duplicate")));

    let preset = build_preset_from_skill(alpha[0]);
    assert_eq!(preset.id, "skill:alpha-skill");
    assert_eq!(preset.kind, PresetKind::Optimize);
    assert!(preset.supports_custom_instruction);
    assert!(preset.system_prompt.contains("{{变量}}") && preset.system_prompt.contains("占位符"));

    let cfg_path = dir.join("app-config.json");
    let (cfg, installed) =
        install_skills_as_templates(&cfg_path, &["alpha-skill".into()], &[root.clone()]).unwrap();
    assert_eq!(installed.len(), 1);
    assert_eq!(installed[0].id, "skill:alpha-skill");
    assert_eq!(cfg.plugins.len(), 1);
    assert_eq!(cfg.plugins[0].id, "alpha-skill");
    assert!(cfg.plugins[0].enabled);
    assert!(cfg.plugins[0].linked_preset_ids.contains(&"skill:alpha-skill".to_string()));
    assert!(merged_app_presets(&cfg).iter().any(|p| p.id == "skill:alpha-skill"));
    let rev = cfg.revision;

    let (cfg_again, _) =
        install_skills_as_templates(&cfg_path, &["alpha-skill".into()], &[root.clone()]).unwrap();
    assert_eq!(cfg_again.revision, rev + 1);
    assert_eq!(cfg_again.plugins.len(), 1, "重复安装插件不应重复");
    assert_eq!(cfg_again.custom_presets.iter().filter(|p| p.id == "skill:alpha-skill").count(), 1);
    assert!(install_skills_as_templates(&cfg_path, &["nope".into()], &[root]).is_err());
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn output_guard_blocks_and_warns_expected_cases() {
    let ok = validate_output("hi {{name}}", "hello {{name}}", true);
    assert_eq!(ok.status, "ok");
    assert!(ok.safe_to_auto_copy && ok.issues.is_empty());
    let empty = validate_output("x", "   \n\t", true);
    assert_eq!((empty.status.as_str(), empty.safe_to_auto_copy), ("block", false));
    assert_eq!(empty.issues[0].code, "empty");

    for payload in ["{\"error\":\"rate limit\"}", "Error: upstream failed", "HTTP 429 Too Many Requests",
        "HTTP 500 Internal Server Error", "request timed out after 30s"] {
        let result = validate_output("x", payload, true);
        assert_eq!(result.status, "block", "{payload}");
        assert!(result.issues.iter().any(|i| i.code == "error_payload"));
    }

    let secret = format!("token is sk-{}", "A".repeat(32));
    let leaked = validate_output("x", &secret, true);
    assert_eq!(leaked.status, "block");
    assert_eq!(leaked.leaked_secret_count, 1);
    assert!(leaked.issues.iter().any(|i| i.code == "leaked_secret"));
    let serialized = serde_json::to_string(&leaked).unwrap();
    assert!(!serialized.contains(&"A".repeat(32)), "校验结果不得回显完整密钥");
    assert!(!validate_output("x", &secret, false).issues.iter().any(|i| i.code == "leaked_secret"));

    let missing = validate_output("Hello {{name}} and <USER>", "Hello", true);
    assert_eq!((missing.status.as_str(), missing.safe_to_auto_copy), ("warn", false));
    assert!(missing.missing_placeholders.contains(&"{{name}}".to_string()));
    assert!(missing.missing_placeholders.contains(&"<USER>".to_string()));
    assert!(missing.issues.iter().any(|i| i.code == "missing_placeholder"));
    let retry = missing.suggested_retry_constraint.unwrap();
    assert!(retry.starts_with("请严格原样保留以下占位符：") && retry.contains("{{name}}"));
    assert!(retry.ends_with("只输出最终可用结果。"));

    let truncated = validate_output("x", "```rust\nfn main() {", true);
    assert_eq!((truncated.status.as_str(), truncated.safe_to_auto_copy), ("warn", false));
    assert!(truncated.issues.iter().any(|i| i.code == "truncated"));
    assert_eq!(validate_output("x", "```\ncode\n```", true).status, "ok");
}

#[test]
fn mcp_registry_lists_sorted_tools_and_runs_full_flow() {
    let specs = tool_specs();
    assert_eq!(specs.len(), 31);
    let names: Vec<&str> = specs.iter().map(|s| s.name.as_str()).collect();
    let mut unique = names.clone();
    unique.sort();
    unique.dedup();
    assert_eq!(names, unique, "tool_specs 必须按 name 字典序稳定排序且唯一");
    assert!(specs.iter().all(|s| !s.version.is_empty() && !s.description.is_empty()));
    assert!(names.contains(&"clipforge.onboard.apply") && names.contains(&"clipforge.output.validate"));

    let dir = temp_dir("mcp");
    let path = dir.join("app-config.json");
    let init = handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "id": 1, "method": "initialize"})).unwrap();
    assert_eq!(init["result"]["protocolVersion"], "2024-11-05");
    assert_eq!(init["result"]["capabilities"]["tools"], json!({}));
    assert_eq!(init["result"]["serverInfo"]["name"], "clipforge-mcp");
    assert!(init["result"]["serverInfo"]["version"].is_string());
    assert!(handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "method": "notifications/initialized"})).is_none());
    let ping = handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "id": 2, "method": "ping"})).unwrap();
    assert_eq!(ping["result"], json!({}));

    let list = handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "id": 3, "method": "tools/list"})).unwrap();
    let listed = list["result"]["tools"].as_array().unwrap();
    assert_eq!(listed.len(), 31);
    let listed_names: Vec<&str> = listed.iter().map(|t| t["name"].as_str().unwrap()).collect();
    assert_eq!(listed_names, names);
    let unknown = handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "id": 4, "method": "nope/nope"})).unwrap();
    assert_eq!(unknown["error"]["code"], -32601);
    let bad = handle_mcp_request(&path, &json!({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {}})).unwrap();
    assert_eq!(bad["error"]["code"], -32602);

    let call = |id: i64, name: &str, args: Value| -> Value {
        let response = handle_mcp_request(&path, &json!({
            "jsonrpc": "2.0", "id": id, "method": "tools/call",
            "params": {"name": name, "arguments": args}
        })).unwrap();
        let result = &response["result"];
        assert_eq!(result["isError"], false, "{name}: {result}");
        serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
    };
    let onboard = call(6, "clipforge.onboard.apply", json!({
        "defaultChannel": "agent:claude", "oneClickTemplate": false,
        "groups": [{"id": "g1", "name": "研发", "rule": "code"}],
        "gateways": [{"id": "gw1", "name": "Main", "model": "model-x", "url": "https://api.example.com",
            "isDefault": true, "requiresKey": true, "apiKey": "sk-onboard-secret"}],
        "plugins": [{"id": "p1", "name": "Plugin", "description": "d", "sourcePath": "/tmp/p1",
            "enabled": true, "linkedPresetIds": []}]
    }));
    assert_eq!(onboard["config"]["onboarded"], true);
    assert!(onboard["config"]["onboardedAt"].as_str().unwrap().ends_with('Z'));
    assert_eq!(onboard["config"]["defaultChannel"], "agent:claude");
    assert_eq!(onboard["config"]["groups"][0]["name"], "研发");
    assert_eq!(onboard["config"]["gateways"][0]["isDefault"], true);
    assert!(onboard["presets"].as_array().unwrap().iter().any(|p| p["id"] == "structured"));
    assert!(!fs::read_to_string(&path).unwrap().contains("sk-onboard-secret"));

    let got = call(7, "clipforge.config.get", json!({}));
    assert_eq!(got["config"]["defaultChannel"], "agent:claude");
    assert_eq!(got["config"]["onboarded"], true);
    let toggled = call(8, "clipforge.plugins.toggle", json!({"id": "p1", "enabled": false}));
    assert_eq!(toggled["config"]["plugins"][0]["enabled"], false);
    let validated = call(9, "clipforge.output.validate", json!({
        "original": "Hello {{name}}", "output": "```\nhi\n", "expectRedacted": true
    }));
    assert_eq!(validated["validation"]["status"], "warn");
    assert_eq!(validated["validation"]["safeToAutoCopy"], false);
    assert!(validated["validation"]["issues"].as_array().unwrap().iter().any(|i| i["code"] == "truncated"));

    let unknown_tool = handle_mcp_request(&path, &json!({
        "jsonrpc": "2.0", "id": 10, "method": "tools/call",
        "params": {"name": "no.such.tool", "arguments": {}}
    })).unwrap();
    assert_eq!(unknown_tool["result"]["isError"], true);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn clipforge_mcp_binary_roundtrip_stdio() {
    let dir = temp_dir("bin");
    let path = dir.join("app-config.json");
    let mut child = Command::new(env!("CARGO_BIN_EXE_clipforge-mcp"))
        .arg("--config").arg(&path)
        .stdin(Stdio::piped()).stdout(Stdio::piped())
        .spawn().expect("启动 clipforge-mcp");
    let mut stdin = child.stdin.take().unwrap();
    let requests = [
        json!({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}),
        json!({"jsonrpc": "2.0", "method": "notifications/initialized"}),
        json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}),
        json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": {"name": "clipforge.config.patch", "arguments": {"defaultChannel": "agent:codex"}}}),
    ];
    for request in requests { writeln!(stdin, "{request}").unwrap(); }
    drop(stdin);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<Value> = stdout.lines().map(|line| serde_json::from_str(line).unwrap()).collect();
    assert_eq!(lines.len(), 3, "通知不应产生响应行");
    assert_eq!(lines[0]["result"]["protocolVersion"], "2024-11-05");
    assert_eq!(lines[1]["result"]["tools"].as_array().unwrap().len(), 31);
    assert_eq!(lines[2]["result"]["isError"], false);
    let cfg = load_app_config(&path);
    assert_eq!((cfg.default_channel.as_str(), cfg.revision), ("agent:codex", 1));
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn ffi_onboard_handles_null_and_invalid_input_safely() {
    let null: *const c_char = std::ptr::null();
    for func in JSON_FFI {
        assert_eq!(ffi_call(unsafe { func(null) })["ok"], false, "空指针必须安全返回 ok:false");
    }
    let bad = CString::new("not-json").unwrap();
    for func in JSON_FFI { assert_eq!(ffi_call(unsafe { func(bad.as_ptr()) })["ok"], false); }
    assert_eq!(ffi_text(clipforge_core_validate_output, &json!({}))["ok"], false);
    assert_eq!(ffi_text(clipforge_core_mcp_handle, &json!({}))["ok"], false);

    let tools = ffi_call(clipforge_core_mcp_list_tools());
    assert_eq!((tools["ok"].as_bool(), tools["tools"].as_array().unwrap().len()), (Some(true), 31));
    assert_eq!(ffi_call(clipforge_core_version())["ok"], true);

    let dir = temp_dir("ffi");
    let path = dir.join("app-config.json");
    let path_str = path.to_string_lossy().to_string();
    let loaded = ffi_text(clipforge_core_load_app_config, &json!({"path": path_str}));
    assert_eq!(loaded["ok"], true);
    assert_eq!(loaded["config"]["defaultChannel"], "agent:omp");
    assert!(loaded["presets"].as_array().unwrap().len() >= 9);

    let patched = ffi_text(clipforge_core_patch_app_config, &json!({
        "path": path_str,
        "patch": {"defaultChannel": "agent:pi", "groups": [{"id": "g1", "name": "分组", "rule": "r"}]}
    }));
    assert_eq!(patched["config"]["defaultChannel"], "agent:pi");
    assert_eq!(patched["config"]["revision"], 1);

    let validated = ffi_text(clipforge_core_validate_output,
        &json!({"original": "hi {{x}}", "output": "hi {{x}}", "expectRedacted": true}));
    assert_eq!(validated["validation"]["status"], "ok");
    assert_eq!(validated["validation"]["safeToAutoCopy"], true);

    let handled = ffi_text(clipforge_core_mcp_handle, &json!({
        "path": path_str, "request": {"jsonrpc": "2.0", "id": 1, "method": "ping"}
    }));
    assert_eq!(handled["ok"], true);
    assert_eq!(handled["response"]["result"], json!({}));
    assert_eq!(ffi_text(clipforge_core_scan_skills, &json!({}))["ok"], true);

    let root = dir.join("skills");
    write_file(&root.join("ffi-skill/SKILL.md"), "---\nname: FFI Skill\ndescription: \"quoted desc\"\n---\n");
    let installed = ffi_text(clipforge_core_install_skills, &json!({
        "path": path_str, "skillIds": ["ffi-skill"], "extraRoots": [root.to_string_lossy()]
    }));
    assert_eq!(installed["ok"], true, "{installed}");
    assert_eq!(installed["config"]["plugins"][0]["id"], "ffi-skill");
    assert_eq!(installed["installed"][0]["id"], "skill:ffi-skill");
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn app_config_mutations_cover_presets_groups_plugins_and_onboard() {
    let dir = temp_dir("mutations");
    let path = dir.join("app-config.json");
    let preset = PromptPreset {
        id: "my-preset".into(), label: "我的预设".into(), description: "d".into(),
        kind: PresetKind::Optimize, system_prompt: "优化 {{content}}".into(),
        supports_custom_instruction: true,
    };
    let cfg = upsert_app_preset(&path, preset).unwrap();
    assert_eq!(cfg.custom_presets.len(), 1);
    let cfg = delete_app_preset(&path, "my-preset").unwrap();
    assert!(cfg.custom_presets.is_empty());
    let cfg = delete_app_preset(&path, "concise").unwrap();
    assert!(cfg.disabled_preset_ids.contains(&"concise".to_string()));
    assert!(!merged_app_presets(&cfg).iter().any(|p| p.id == "concise"));

    let cfg = upsert_group(&path, GroupConfig { id: "g1".into(), name: "组".into(), rule: "r".into() }).unwrap();
    assert_eq!(cfg.groups.len(), 1);
    let cfg = patch_app_config(&path, &json!({"redactBeforeSend": false})).unwrap();
    assert!(!cfg.redact_before_send);
    assert!(delete_group(&path, "g1").unwrap().groups.is_empty());
    assert!(delete_group(&path, "g1").is_err());

    let cfg = patch_app_config(&path, &json!({
        "plugins": [{"id": "p1", "name": "P", "description": "", "sourcePath": "/tmp",
            "enabled": true, "linkedPresetIds": []}]
    })).unwrap();
    assert!(cfg.plugins[0].enabled);
    assert!(!toggle_plugin(&path, "p1", None).unwrap().plugins[0].enabled);
    assert!(toggle_plugin(&path, "p1", Some(true)).unwrap().plugins[0].enabled);
    assert!(toggle_plugin(&path, "missing", None).is_err());

    let cfg = apply_onboard(&path, &json!({
        "autoScenes": [{"id": "p", "label": "提示词", "matchKind": "prompt",
            "presetId": "structured", "enabled": true, "autoRun": true}]
    })).unwrap();
    assert!(cfg.onboarded && cfg.onboarded_at.is_some() && cfg.auto_scenes[0].auto_run);
    let _ = fs::remove_dir_all(&dir);
}
