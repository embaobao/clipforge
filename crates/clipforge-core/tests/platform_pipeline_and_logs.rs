//! 平台管线、翻译缓存、JSONL 审计日志、能力插件注册表与新 FFI / MCP 工具的集成测试。
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use clipforge_core::app_config::{load_app_config, patch_app_config, AppConfig, GatewayConfig, TranslateConfig};
use clipforge_core::audit_log::{append_event_with_limit, recent_events, summarize_stats, AuditEntry};
use clipforge_core::ffi::clipforge_core_string_free;
use clipforge_core::ffi_platform::*;
use clipforge_core::mcp_registry::{handle_mcp_request, tool_specs};
use clipforge_core::plugin_hub::{default_capability_plugins, plugin_doctor};
use clipforge_core::translate_cache::{cache_get, cache_prune, cache_put, default_translate_cache_path};
use clipforge_core::translate_pipeline::{
    check_policy, default_local_gateways, guard_translation, is_loopback_url, mask_protected,
    translate_cache_key, unmask_protected, wrap_source_text, SkipReason, TranslatePolicy,
};
use serde_json::{json, Value};

fn temp_dir(name: &str) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("cf-platform-{name}-{}-{nanos}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    dir
}
fn ffi_call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}
fn ffi_json(func: unsafe extern "C" fn(*const c_char) -> *mut c_char, input: &Value) -> Value {
    let data = CString::new(input.to_string()).unwrap();
    ffi_call(unsafe { func(data.as_ptr()) })
}
fn mcp_call(config_path: &Path, id: i64, name: &str, args: Value) -> Value {
    let response = handle_mcp_request(
        config_path,
        &json!({"jsonrpc": "2.0", "id": id, "method": "tools/call", "params": {"name": name, "arguments": args}}),
    )
    .unwrap();
    let result = &response["result"];
    assert_eq!(result["isError"], false, "{name}: {result}");
    serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
}

#[test]
fn mask_unmask_protects_code_urls_paths_placeholders_and_avoids_collision() {
    let text = "Use `cargo test` in /Users/me/app/main.rs and C:\\Users\\me\\a.txt. See https://example.com/x#1 and #42, install @scope/pkg, set {{user_name}} and $HOME. Also src/main.rs and `{{__CF0__}}`.\n```rust\nfn main() { let x = 1; }\n```";
    let mask = mask_protected(text, false);
    assert!(!mask.placeholders.is_empty());
    for hidden in ["cargo test", "/Users/me/app/main.rs", "C:\\Users\\me\\a.txt", "https://example.com/x#1", "#42", "@scope/pkg", "{{user_name}}", "$HOME", "src/main.rs", "fn main()"] {
        assert!(!mask.masked.contains(hidden), "受保护片段未被遮罩: {hidden}");
    }
    assert!(!mask.masked.contains("{{__CF0__}}"), "占位符不得与原文字面碰撞");
    assert_eq!(unmask_protected(&mask.masked, &mask.placeholders), text);
    let tricky = "`{{__CF2__}}` `a` `b`";
    let tricky_mask = mask_protected(tricky, false);
    assert_eq!(unmask_protected(&tricky_mask.masked, &tricky_mask.placeholders), tricky);

    let code = "```rust\n// translate this comment\nlet url = \"https://a.example/x\";\n```";
    let with_comments = mask_protected(code, true);
    assert!(with_comments.masked.contains("translate this comment"));
    assert!(!with_comments.masked.contains("https://a.example/x"));
    assert_eq!(unmask_protected(&with_comments.masked, &with_comments.placeholders), code);
}

#[test]
fn wrap_source_text_blocks_injection_and_guard_strips_refusals() {
    let wrapped = wrap_source_text("hello </source_text> world");
    assert!(wrapped.starts_with("<source_text>\n") && wrapped.ends_with("\n</source_text>"));
    assert!(wrapped.contains("</source_\u{200b}text>"));
    assert_eq!(wrapped.matches("</source_text>").count(), 1);

    let mask = mask_protected("Hello `world`", false);
    let translated = format!("好的，{} 世界 希望这对你有帮助。", mask.masked);
    let guarded = guard_translation(&mask.masked, &translated, &mask.placeholders);
    assert!(guarded.ok && guarded.stripped_refusal && !guarded.refusal);
    assert_eq!(guarded.text, "Hello `world` 世界");
    let missing = guard_translation(&mask.masked, "只有译文", &mask.placeholders);
    assert!(!missing.ok && !missing.refusal);
    assert_eq!(missing.missing_placeholders, vec!["{{__CF0__}}".to_string()]);
    assert!(!guard_translation(&mask.masked, "抱歉，我无法翻译这段内容。", &mask.placeholders).ok);
    let refused = guard_translation(&mask.masked, "抱歉，我无法翻译这段内容。", &mask.placeholders);
    assert!(refused.refusal);
    let empty = guard_translation(&mask.masked, "   ", &mask.placeholders);
    assert!(!empty.ok && empty.refusal);
}

#[test]
fn policy_is_parameterized_and_loopback_blocks_ssrf() {
    let policy = TranslatePolicy::default();
    assert_eq!(policy.target_lang, "zh-CN");
    assert_eq!(check_policy("Hi", &policy), Err(SkipReason::Short));
    assert_eq!(check_policy("这是一段中文", &policy), Err(SkipReason::AlreadyTarget));
    assert_eq!(check_policy("12345 67890", &policy), Err(SkipReason::NoWords));
    let tiny = TranslatePolicy { max_chars: 10, ..TranslatePolicy::default() };
    assert_eq!(check_policy("hello world from clipforge", &tiny), Err(SkipReason::TooLong));
    assert_eq!(check_policy("Hello world from ClipForge", &policy), Ok(()));
    let en = TranslatePolicy { target_lang: "en".into(), ..TranslatePolicy::default() };
    assert_eq!(check_policy("This is already English", &en), Err(SkipReason::AlreadyTarget));

    for url in ["http://127.0.0.1:11434/v1", "http://localhost:1234/v1", "https://[::1]:8080/v1", "http://127.0.0.1"] {
        assert!(is_loopback_url(url), "应放行回环地址: {url}");
    }
    for url in ["https://api.example.com/v1", "http://127.0.0.1@evil.com/v1", "http://localhost.evil.com/v1", "http://127.0.0.2/v1", "http://0.0.0.0/v1", "ftp://127.0.0.1/v1", "http://127.0.0.1:abc/v1", "http://[::2]:8080/v1"] {
        assert!(!is_loopback_url(url), "必须拦截非回环地址: {url}");
    }
    let gateways = default_local_gateways();
    assert_eq!(gateways.iter().map(|g| g.id.as_str()).collect::<Vec<_>>(), vec!["ollama", "lmstudio", "magpie"]);
    assert_eq!(gateways[0].base_url, "http://127.0.0.1:11434/v1");
    assert_eq!(gateways[1].base_url, "http://127.0.0.1:1234/v1");
    assert_eq!(gateways[2].base_url, "http://127.0.0.1:3425/v1");
    let key = translate_cache_key("m", "zh-CN", false, "hello");
    assert!(key.starts_with("v1-"));
    assert_eq!(key, translate_cache_key("m", "zh-CN", false, " hello "));
    assert_ne!(key, translate_cache_key("m2", "zh-CN", false, "hello"));
    assert_ne!(key, translate_cache_key("m", "en", false, "hello"));
    assert_ne!(key, translate_cache_key("m", "zh-CN", true, "hello"));
}

#[test]
fn translate_cache_hit_ttl_expiry_and_prune() {
    let dir = temp_dir("cache");
    let db = dir.join("translate_cache.db");
    assert_eq!(cache_get(&db, "k1", 30).unwrap(), None);
    assert!(!db.exists(), "只读查询不应创建缓存库");
    cache_put(&db, "k1", "m", "zh-CN", "你好").unwrap();
    cache_put(&db, "k2", "m", "zh-CN", "世界").unwrap();
    assert_eq!(cache_get(&db, "k1", 30).unwrap().as_deref(), Some("你好"));
    assert_eq!(cache_get(&db, "k2", 0).unwrap(), None, "TTL=0 立即过期");
    let conn = rusqlite::Connection::open(&db).unwrap();
    conn.execute("UPDATE translate_cache SET created_at = created_at - ?1 WHERE key = ?2", rusqlite::params![40i64 * 86_400_000, "k1"]).unwrap();
    drop(conn);
    assert_eq!(cache_get(&db, "k1", 30).unwrap(), None);
    assert_eq!(cache_prune(&db, 30).unwrap(), 1);
    assert_eq!(cache_get(&db, "k2", 30).unwrap().as_deref(), Some("世界"));
    assert!(default_translate_cache_path().to_string_lossy().ends_with("translate_cache.db"));
}

#[test]
fn audit_log_redacts_rotates_and_summarizes() {
    let dir = temp_dir("log");
    let secret = format!("sk-{}", "1234567890abcdef");
    let entry = AuditEntry {
        plugin: "translate".into(), action: "translate".into(), engine: "ollama".into(), status: "ok".into(), duration_ms: 12,
        detail: Some(format!("token {secret} {}", "x".repeat(200))), ..AuditEntry::default()
    };
    append_event_with_limit(&dir, entry, 10 * 1024 * 1024).unwrap();
    let text = fs::read_to_string(dir.join("events.jsonl")).unwrap();
    assert!(!text.contains(&secret), "日志绝不能保存明文密钥");
    assert!(text.contains("[REDACTED:sk]"));
    let parsed: AuditEntry = serde_json::from_str(text.lines().next().unwrap()).unwrap();
    assert!(parsed.ts_ms > 0 && parsed.detail.as_deref().unwrap().chars().count() <= 120);

    let rot = temp_dir("rotate");
    for i in 1..=5 {
        append_event_with_limit(&rot, AuditEntry { ts_ms: i * 1000 + 1, plugin: "p".into(), ..AuditEntry::default() }, 100).unwrap();
    }
    for name in ["events.jsonl", "events.jsonl.1", "events.jsonl.2", "events.jsonl.3"] {
        assert!(rot.join(name).is_file(), "缺少轮转文件 {name}");
    }
    assert!(!rot.join("events.jsonl.4").exists());
    let recent = recent_events(&rot, 10, None).unwrap();
    assert_eq!(recent.iter().map(|e| e.ts_ms).collect::<Vec<_>>(), vec![5001, 4001, 3001, 2001]);
    assert!(recent_events(&rot, 10, Some("other")).unwrap().is_empty());

    let entries = vec![
        AuditEntry { plugin: "translate".into(), engine: "ollama".into(), status: "ok".into(), duration_ms: 10, ..AuditEntry::default() },
        AuditEntry { plugin: "translate".into(), engine: "ollama".into(), status: "ok".into(), duration_ms: 20, ..AuditEntry::default() },
        AuditEntry { plugin: "translate".into(), engine: "lmstudio".into(), status: "ok".into(), duration_ms: 30, ..AuditEntry::default() },
        AuditEntry { plugin: "llm".into(), engine: "ollama".into(), status: "error".into(), duration_ms: 40, error_code: Some("E_TIMEOUT".into()), ..AuditEntry::default() },
        AuditEntry { plugin: "translate".into(), engine: "ollama".into(), status: "ok".into(), duration_ms: 999, cache_hit: true, ..AuditEntry::default() },
    ];
    let stats = summarize_stats(&entries);
    assert_eq!((stats.total, stats.errors, stats.cache_hits), (5, 1, 1));
    assert_eq!((stats.p50_ms, stats.p95_ms), (25, 40));
    assert_eq!(stats.by_plugin["translate"], 4);
    assert_eq!(stats.by_plugin["llm"], 1);
    assert_eq!(stats.by_engine["ollama"], 4);
    assert_eq!(stats.by_engine["lmstudio"], 1);
}

#[test]
fn plugin_doctor_reports_capabilities_gateways_and_permissions() {
    assert_eq!(default_capability_plugins().len(), 6);
    let mut cfg = AppConfig::default();
    let report = plugin_doctor(&cfg);
    assert_eq!((report.total, report.enabled_count, report.needs_permission, report.configured_gateways, report.local_gateways), (6, 6, 2, 0, 3));
    assert_eq!(report.plugins.iter().map(|p| p.kind.as_str()).collect::<Vec<_>>(), vec!["clipboard", "translate", "llm", "capture", "ocr", "hosts"]);
    let capture = report.plugins.iter().find(|p| p.kind == "capture").unwrap();
    assert!(capture.requires_permission && capture.status == "needs_permission" && capture.permission_hint.contains("屏幕录制"));
    let hosts = report.plugins.iter().find(|p| p.kind == "hosts").unwrap();
    assert!(hosts.requires_permission && hosts.status == "needs_permission" && hosts.mcp_tool_count == 7);
    assert_eq!(report.plugins.iter().find(|p| p.kind == "clipboard").unwrap().mcp_tool_count, 8);
    assert_eq!(report.plugins.iter().find(|p| p.kind == "translate").unwrap().mcp_tool_count, 2);
    assert_eq!(report.plugins.iter().find(|p| p.kind == "llm").unwrap().mcp_tool_count, 3);
    cfg.gateways.push(GatewayConfig { id: "gw1".into(), name: "Main".into(), model: "m".into(), url: "https://api.example.com".into(), is_default: true, requires_key: true });
    let report = plugin_doctor(&cfg);
    assert_eq!(report.configured_gateways, 1);
    assert_eq!(report.plugins.iter().find(|p| p.kind == "llm").unwrap().configured_gateways, 1);
}

#[test]
fn ffi_platform_null_and_bad_json_are_safe() {
    let json_fns: [unsafe extern "C" fn(*const c_char) -> *mut c_char; 6] = [
        clipforge_core_is_loopback_url, clipforge_core_translate_prepare, clipforge_core_translate_finish,
        clipforge_core_log_append, clipforge_core_log_recent, clipforge_core_plugins_doctor,
    ];
    let bad = CString::new("{bad").unwrap();
    for func in json_fns {
        let null = ffi_call(unsafe { func(std::ptr::null()) });
        assert_eq!(null["ok"], false);
        assert!(null["error"].as_str().is_some_and(|e| !e.is_empty()));
        let invalid = ffi_call(unsafe { func(bad.as_ptr()) });
        assert_eq!(invalid["ok"], false);
        assert!(invalid["error"].as_str().unwrap().contains("invalid json"));
    }
    assert_eq!(ffi_call(clipforge_core_local_gateways())["gateways"].as_array().unwrap().len(), 3);
    assert_eq!(ffi_call(clipforge_core_plugins_list())["plugins"].as_array().unwrap().len(), 6);
    let cfg_dir = temp_dir("doctor-cfg");
    let doctor = ffi_json(clipforge_core_plugins_doctor, &json!({"path": cfg_dir.join("missing.json")}));
    assert_eq!(doctor["ok"], true);
    assert_eq!(doctor["plugins"].as_array().unwrap().len(), 6);
    assert_eq!(ffi_json(clipforge_core_is_loopback_url, &json!("http://127.0.0.1:11434/v1"))["loopback"], true);
    assert_eq!(ffi_json(clipforge_core_is_loopback_url, &json!({"url": "http://127.0.0.1@evil.com"}))["loopback"], false);
}

#[test]
fn ffi_translate_pipeline_cache_and_audit_log_roundtrip() {
    let dir = temp_dir("ffi");
    let db = dir.join("translate_cache.db");
    let text = "Hello `world`, check https://example.com/x and /Users/me/app.rs";
    let prep = ffi_json(clipforge_core_translate_prepare, &json!({"text": text, "model": "qwen", "targetLang": "zh-CN", "dbPath": db}));
    assert_eq!((prep["ok"].as_bool(), prep["skip"].as_bool(), prep["cacheHit"].as_bool()), (Some(true), Some(false), Some(false)));
    let masked = prep["masked"].as_str().unwrap();
    assert!(prep["wrapped"].as_str().unwrap().contains("<source_text>"));
    assert_eq!(prep["cacheKey"], translate_cache_key("qwen", "zh-CN", false, text));
    let fin = ffi_json(clipforge_core_translate_finish, &json!({
        "original": text, "placeholders": prep["placeholders"],
        "translated": format!("好的，译文 {masked} 希望这对你有帮助。"),
        "model": "qwen", "targetLang": "zh-CN", "dbPath": db
    }));
    assert_eq!((fin["ok"].as_bool(), fin["valid"].as_bool(), fin["cached"].as_bool()), (Some(true), Some(true), Some(true)));
    assert_eq!(fin["strippedRefusal"], true);
    let final_text = fin["text"].as_str().unwrap();
    assert!(final_text.contains("`world`") && final_text.contains("https://example.com/x") && final_text.contains("/Users/me/app.rs"));
    let prep_again = ffi_json(clipforge_core_translate_prepare, &json!({"text": text, "model": "qwen", "targetLang": "zh-CN", "dbPath": db}));
    assert_eq!((prep_again["cacheHit"].as_bool(), prep_again["cachedResult"].as_str()), (Some(true), Some(final_text)));
    let refused = ffi_json(clipforge_core_translate_finish, &json!({
        "original": text, "placeholders": prep["placeholders"], "translated": "抱歉，我无法翻译。",
        "model": "qwen", "targetLang": "zh-CN", "dbPath": db
    }));
    assert_eq!((refused["valid"].as_bool(), refused["refusal"].as_bool(), refused["cached"].as_bool()), (Some(false), Some(true), Some(false)));

    let log_dir = dir.join("logs");
    let secret = format!("sk-{}", "1234567890abcdef");
    let appended = ffi_json(clipforge_core_log_append, &json!({
        "logDir": log_dir,
        "entry": {"plugin": "translate", "action": "translate", "engine": "ollama", "status": "ok", "durationMs": 12, "cacheHit": false, "detail": format!("key {secret}")}
    }));
    assert_eq!(appended["ok"], true);
    let recent = ffi_json(clipforge_core_log_recent, &json!({"logDir": log_dir, "limit": 10}));
    assert_eq!((recent["ok"].as_bool(), recent["entries"].as_array().unwrap().len()), (Some(true), 1));
    assert_eq!(recent["stats"]["p50Ms"], 12);
    assert!(!recent["entries"][0]["detail"].as_str().unwrap().contains(&secret));
}

#[test]
fn mcp_has_38_sorted_tools_and_new_platform_tools_dispatch() {
    let specs = tool_specs();
    assert_eq!(specs.len(), 38);
    let names: Vec<&str> = specs.iter().map(|s| s.name.as_str()).collect();
    let mut sorted = names.clone();
    sorted.sort();
    sorted.dedup();
    assert_eq!(names, sorted, "tool_specs 必须按 name 字典序稳定排序且唯一");
    for name in ["clipforge.llm.local_gateways", "clipforge.logs.recent", "clipforge.plugins.doctor", "clipforge.translate.cache_lookup", "clipforge.translate.prepare"] {
        assert!(names.contains(&name), "缺少 MCP 工具 {name}");
    }
    let dir = temp_dir("mcp");
    let cfg_path = dir.join("app-config.json");
    let log_dir = dir.join("logs");
    let db = dir.join("translate_cache.db");
    assert_eq!(mcp_call(&cfg_path, 1, "clipforge.llm.local_gateways", json!({}))["gateways"].as_array().unwrap().len(), 3);
    let doctor = mcp_call(&cfg_path, 2, "clipforge.plugins.doctor", json!({}));
    assert_eq!((doctor["ok"].as_bool(), doctor["plugins"].as_array().unwrap().len()), (Some(true), 6));
    assert_eq!(mcp_call(&cfg_path, 3, "clipforge.logs.recent", json!({"logDir": log_dir}))["ok"], true);
    let prep = mcp_call(&cfg_path, 4, "clipforge.translate.prepare", json!({"text": "Hello world from ClipForge", "dbPath": db}));
    assert_eq!((prep["ok"].as_bool(), prep["skip"].as_bool()), (Some(true), Some(false)));
    cache_put(&db, "mcp-key", "m", "zh-CN", "缓存译文").unwrap();
    let lookup = mcp_call(&cfg_path, 5, "clipforge.translate.cache_lookup", json!({"key": "mcp-key", "dbPath": db}));
    assert_eq!((lookup["hit"].as_bool(), lookup["result"].as_str()), (Some(true), Some("缓存译文")));
}

#[test]
fn app_config_sections_are_backward_compatible_and_patchable() {
    let dir = temp_dir("cfg");
    let path = dir.join("app-config.json");
    fs::write(&path, r#"{"version":1,"revision":3,"defaultChannel":"agent:omp"}"#).unwrap();
    let cfg = load_app_config(&path);
    assert_eq!(cfg.translate, TranslateConfig::default());
    assert_eq!((cfg.translate.target_lang.as_str(), cfg.capture.after_capture_action.as_str(), cfg.ocr.provider.as_str(), cfg.proxy_url.as_deref()), ("zh-CN", "copy", "vision", None));
    let patched = patch_app_config(&path, &json!({
        "translate": {"targetLang": "en", "cacheTtlDays": 7, "freeFallbackEnabled": false},
        "capture": {"shortcut": "Cmd+Shift+5", "afterCaptureAction": "save"},
        "ocr": {"provider": "vision", "autoCopy": false},
        "proxyUrl": "http://127.0.0.1:7890"
    })).unwrap();
    assert_eq!((patched.translate.target_lang.as_str(), patched.translate.cache_ttl_days, patched.translate.primary_gateway_id.as_str()), ("en", 7, "ollama"));
    assert_eq!((patched.capture.shortcut.as_str(), patched.capture.after_capture_action.as_str(), patched.ocr.auto_copy), ("Cmd+Shift+5", "save", false));
    assert_eq!(patched.proxy_url.as_deref(), Some("http://127.0.0.1:7890"));
    let saved = fs::read_to_string(&path).unwrap();
    assert!(saved.contains("\"translate\"") && saved.contains("\"capture\"") && saved.contains("\"ocr\"") && saved.contains("\"proxyUrl\""));
    assert!(!saved.contains("apiKey"));
}
