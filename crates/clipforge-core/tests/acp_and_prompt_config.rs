//! Agent CLI 探测、提示词配置持久化与新增 FFI 导出测试。
//! ACP/pi 真实子进程测试见 `acp_and_pi_runtime.rs`，流式与取消测试见 `stream_and_cancel.rs`。

use std::env;
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};

use clipforge_core::agent_detect::{detect_agents, find_binary};
use clipforge_core::ffi::*;
use clipforge_core::presets::{list_presets, PresetKind, PromptPreset};
use clipforge_core::prompt_config::*;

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

fn call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null(), "FFI 返回空指针");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}

// ---------- agent_detect ----------

#[test]
fn detect_agents_returns_complete_structure_without_panicking() {
    let agents = detect_agents();
    let ids: Vec<&str> = agents.iter().map(|a| a.id.as_str()).collect();
    assert_eq!(ids, vec!["omp", "pi", "claude", "codex"]);
    for agent in &agents {
        assert!(!agent.label.is_empty());
        assert!(
            ["acp_stdio", "pi_json", "cli_print", "mcp"].contains(&agent.protocol.as_str()),
            "非法协议: {}",
            agent.protocol
        );
        assert_eq!(agent.available, agent.binary_path.is_some());
        if agent.id == "omp" {
            assert_eq!(agent.protocol, "acp_stdio");
            assert_eq!(agent.supports_acp, agent.available);
        } else {
            assert!(!agent.supports_acp);
        }
        if let Some(path) = &agent.binary_path {
            assert!(Path::new(path).is_file(), "binary_path 应指向真实文件: {path}");
        }
    }
    // 直接传绝对路径探测；不存在名称返回 None。
    assert!(find_binary("").is_none());
    assert!(find_binary("/definitely/not/existing/agent-xyz").is_none());
    let agents_json = serde_json::to_value(&agents).unwrap();
    assert!(agents_json[0].get("binaryPath").is_some());
    assert!(agents_json[0].get("supportsAcp").is_some());
}

// ---------- prompt_config ----------

fn sample_preset(id: &str, label: &str, prompt: &str) -> PromptPreset {
    PromptPreset {
        id: id.to_string(),
        label: label.to_string(),
        description: "自定义预设".to_string(),
        kind: PresetKind::Optimize,
        system_prompt: prompt.to_string(),
        supports_custom_instruction: true,
    }
}

#[test]
fn prompt_config_crud_merge_filter_and_reset() {
    let dir = temp_dir("prompt-config");
    let path = dir.join("nested").join("prompt-config.json");

    // 文件不存在：默认值，不报错。
    let initial = load_config(&path);
    assert_eq!(initial, PromptProfileConfig::default());
    assert_eq!(initial.version, 1);
    assert_eq!(initial.default_agent, "omp");
    assert!(initial.warning.is_none());
    assert_eq!(merged_presets(&initial).len(), 9);

    // 新增自定义预设 + 原子写不留临时文件。
    let custom = sample_preset("my-preset", "我的预设", "请优化 {{content}}");
    let cfg = upsert_preset(&path, custom.clone()).unwrap();
    assert_eq!(cfg.custom_presets.len(), 1);
    let merged = merged_presets(&cfg);
    assert_eq!(merged.len(), 10);
    assert!(merged.iter().any(|p| p.id == "my-preset"));
    assert!(path.exists());
    let leftover_temp = fs::read_dir(path.parent().unwrap())
        .unwrap()
        .filter_map(|e| e.ok())
        .any(|e| e.file_name().to_string_lossy().ends_with(".tmp"));
    assert!(!leftover_temp, "原子写后不应残留临时文件");

    // 覆盖内置预设：同 id 替换而不是追加，总数不变。
    let builtin = list_presets().into_iter().next().unwrap();
    let mut override_preset = builtin.clone();
    override_preset.label = "覆盖后的内置预设".to_string();
    override_preset.system_prompt = "自定义覆盖 system prompt".to_string();
    let cfg = upsert_preset(&path, override_preset).unwrap();
    let merged = merged_presets(&cfg);
    assert_eq!(merged.len(), 10);
    let replaced = merged.iter().find(|p| p.id == builtin.id).unwrap();
    assert_eq!(replaced.label, "覆盖后的内置预设");
    let same_id_count = merged.iter().filter(|p| p.id == builtin.id).count();
    assert_eq!(same_id_count, 1);

    // 删除另一个内置预设 -> 进入禁用列表并从 merged 过滤。
    let other_builtin = list_presets()
        .into_iter()
        .find(|p| p.id != builtin.id)
        .unwrap();
    let cfg = delete_preset(&path, &other_builtin.id).unwrap();
    assert!(cfg.disabled_preset_ids.contains(&other_builtin.id));
    let merged = merged_presets(&cfg);
    assert!(!merged.iter().any(|p| p.id == other_builtin.id));
    // upsert 同 id 会解除禁用。
    let cfg = upsert_preset(&path, other_builtin.clone()).unwrap();
    assert!(!cfg.disabled_preset_ids.contains(&other_builtin.id));

    // 删除自定义预设。
    let cfg = delete_preset(&path, "my-preset").unwrap();
    assert!(!cfg.custom_presets.iter().any(|p| p.id == "my-preset"));
    assert!(!merged_presets(&cfg).iter().any(|p| p.id == "my-preset"));

    // 校验失败：空字段被拒且不落盘。
    for bad in [
        sample_preset("   ", "label", "prompt"),
        sample_preset("id", "  ", "prompt"),
        sample_preset("id", "label", "   "),
    ] {
        assert!(upsert_preset(&path, bad).is_err());
    }
    assert!(delete_preset(&path, "no-such-preset").is_err());
    assert!(delete_preset(&path, "  ").is_err());

    // 恢复默认。
    let reset = reset_config(&path).unwrap();
    assert_eq!(reset, PromptProfileConfig::default());
    assert_eq!(load_config(&path), PromptProfileConfig::default());
    assert_eq!(merged_presets(&load_config(&path)).len(), 9);

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn prompt_config_bad_json_falls_back_with_warning() {
    let dir = temp_dir("prompt-config-bad");
    let path = dir.join("prompt-config.json");
    fs::write(&path, "{ this is not json").unwrap();
    let cfg = load_config(&path);
    assert_eq!(cfg.version, 1);
    assert_eq!(cfg.default_agent, "omp");
    assert!(cfg.custom_presets.is_empty());
    assert!(cfg.disabled_preset_ids.is_empty());
    assert!(cfg.warning.as_deref().is_some_and(|w| w.contains("invalid")));
    // warning 不持久化。
    save_config(&path, &cfg).unwrap();
    assert!(load_config(&path).warning.is_none());

    // 部分字段 JSON：缺省字段用默认值补齐。
    fs::write(&path, r#"{"defaultAgent":"pi","defaultModel":"gpt-x"}"#).unwrap();
    let cfg = load_config(&path);
    assert_eq!(cfg.default_agent, "pi");
    assert_eq!(cfg.default_model.as_deref(), Some("gpt-x"));
    assert_eq!(cfg.version, 1);
    assert!(cfg.custom_presets.is_empty());

    let _ = fs::remove_dir_all(&dir);
}

// ---------- FFI 新增 6 个导出 ----------

#[test]
fn ffi_new_exports_safety_and_prompt_config_roundtrip() {
    // 探测：无入参，结构完整。
    let detected = call(clipforge_core_detect_agents());
    assert_eq!(detected["ok"], true);
    let agents = detected["agents"].as_array().unwrap();
    assert_eq!(agents.len(), 4);
    assert_eq!(agents[0]["id"], "omp");
    for agent in agents {
        assert!(agent.get("binaryPath").is_some());
        assert!(agent.get("supportsAcp").is_some());
        assert!(agent["protocol"].is_string());
    }

    // 空指针与非法 JSON 安全返回。
    let input_fns: [extern "C" fn(*const c_char) -> *mut c_char; 5] = [
        clipforge_core_load_prompt_config,
        clipforge_core_save_prompt_preset,
        clipforge_core_delete_prompt_preset,
        clipforge_core_run_acp_prompt,
        clipforge_core_run_pi_prompt,
    ];
    for func in input_fns {
        let null_result = call(func(std::ptr::null()));
        assert_eq!(null_result["ok"], false);
        assert!(null_result["error"].as_str().is_some_and(|e| !e.is_empty()));
        let bad_json = CString::new("{not json").unwrap();
        let bad = call(func(bad_json.as_ptr()));
        assert_eq!(bad["ok"], false);
        assert!(bad["error"].as_str().unwrap().contains("invalid json"));
    }

    // load / save / delete 往返。
    let dir = temp_dir("ffi-config");
    let path = dir.join("prompt-config.json");
    let path_str = path.to_string_lossy().into_owned();

    let load_input = CString::new(json!({ "path": path_str }).to_string()).unwrap();
    let loaded = call(clipforge_core_load_prompt_config(load_input.as_ptr()));
    assert_eq!(loaded["ok"], true);
    assert_eq!(loaded["presets"].as_array().unwrap().len(), 9);
    assert_eq!(loaded["config"]["defaultAgent"], "omp");

    let preset = sample_preset("ffi-custom", "FFI 自定义", "system {{content}}");
    let save_input = CString::new(
        json!({ "path": path_str, "preset": preset }).to_string(),
    )
    .unwrap();
    let saved = call(clipforge_core_save_prompt_preset(save_input.as_ptr()));
    assert_eq!(saved["ok"], true);
    assert_eq!(saved["presets"].as_array().unwrap().len(), 10);
    assert!(saved["presets"]
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p["id"] == "ffi-custom"));

    // 扁平字段形态同样兼容。
    let flat_input = CString::new(
        json!({
            "path": path_str,
            "id": "ffi-flat",
            "label": "扁平预设",
            "description": "",
            "kind": "transform",
            "systemPrompt": "flat prompt",
            "supportsCustomInstruction": false
        })
        .to_string(),
    )
    .unwrap();
    let flat_saved = call(clipforge_core_save_prompt_preset(flat_input.as_ptr()));
    assert_eq!(flat_saved["ok"], true);
    assert!(flat_saved["presets"]
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p["id"] == "ffi-flat"));

    let delete_input = CString::new(
        json!({ "path": path_str, "presetId": "ffi-custom" }).to_string(),
    )
    .unwrap();
    let deleted = call(clipforge_core_delete_prompt_preset(delete_input.as_ptr()));
    assert_eq!(deleted["ok"], true);
    assert!(!deleted["presets"]
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p["id"] == "ffi-custom"));

    // 非法预设校验失败。
    let bad_preset = CString::new(
        json!({ "path": path_str, "preset": sample_preset("", "", "") }).to_string(),
    )
    .unwrap();
    let rejected = call(clipforge_core_save_prompt_preset(bad_preset.as_ptr()));
    assert_eq!(rejected["ok"], false);

    // run_acp / run_pi：不存在的可执行文件安全返回 ok:false 结果。
    let acp_input = CString::new(
        json!({ "userPrompt": "hi", "command": "missing-agent-xyz", "timeoutSecs": 1 }).to_string(),
    )
    .unwrap();
    let acp_result = call(clipforge_core_run_acp_prompt(acp_input.as_ptr()));
    assert_eq!(acp_result["ok"], false);
    assert!(acp_result["error"].as_str().unwrap().contains("not found"));
    assert!(acp_result["missingPlaceholders"].is_array());

    let pi_input = CString::new(
        json!({ "prompt": "hi", "command": "missing-pi-xyz", "timeoutSecs": 1 }).to_string(),
    )
    .unwrap();
    let pi_result = call(clipforge_core_run_pi_prompt(pi_input.as_ptr()));
    assert_eq!(pi_result["ok"], false);
    assert!(pi_result["error"].as_str().unwrap().contains("not found"));

    let _ = fs::remove_dir_all(&dir);
}
