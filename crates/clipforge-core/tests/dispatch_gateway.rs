//! 外部 Agent 派发载荷与多网关路由行为测试。

use clipforge_core::dispatch::{build_dispatch, DispatchRequest, DispatchTarget};
use clipforge_core::gateway::{
    default_gateway, route_for_action, route_gateways, ActionComplexity, GatewayConfig,
};

#[test]
fn dispatch_builds_all_targets_and_redacts_before_send() {
    let secret = format!("sk-{}", "1234567890abcdef");
    let content = format!("优化代码\nkey: {secret}\n<b>hi</b>");

    let claude = build_dispatch(&DispatchRequest {
        target: DispatchTarget::ClaudeCode,
        content: content.clone(),
        redact_before_send: true,
    });
    assert_eq!(claude.payload_kind, "mcp_json");
    assert!(claude.redacted);
    assert_eq!(claude.redacted_count, 1);
    assert!(!claude.payload.contains(secret.as_str()));
    let parsed: serde_json::Value = serde_json::from_str(&claude.payload).unwrap();
    let sent = parsed["params"]["arguments"]["content"].as_str().unwrap();
    assert!(sent.contains("[REDACTED:sk]"));
    assert!(!sent.contains(secret.as_str()));

    let cursor = build_dispatch(&DispatchRequest {
        target: DispatchTarget::Cursor,
        content: "a b\n<c>".into(),
        redact_before_send: false,
    });
    assert_eq!(cursor.payload_kind, "cursor_deeplink");
    assert!(cursor.payload.starts_with("cursor://anysphere.cursor-deeplink/prompt?text="));
    assert!(cursor.payload.contains("a%20b%0A%3Cc%3E"));
    assert!(!cursor.payload.contains(' '));

    let long_cursor = build_dispatch(&DispatchRequest {
        target: DispatchTarget::Cursor,
        content: "a".repeat(7000),
        redact_before_send: false,
    });
    assert_eq!(long_cursor.payload_kind, "cursor_text");
    assert!(long_cursor.payload.starts_with("请在 Cursor 中处理以下内容："));

    let codex = build_dispatch(&DispatchRequest {
        target: DispatchTarget::CodexCli,
        content: "prompt body".into(),
        redact_before_send: false,
    });
    assert_eq!(codex.payload_kind, "stdin_prompt");
    assert_eq!(codex.payload, "prompt body");
    assert!(!codex.redacted);

    let notes = build_dispatch(&DispatchRequest {
        target: DispatchTarget::AppleNotes,
        content: "<script>alert(\"x\")</script>\n第二行".into(),
        redact_before_send: false,
    });
    assert_eq!(notes.payload_kind, "html");
    assert!(notes.payload.contains("&lt;script&gt;alert(&quot;x&quot;)&lt;/script&gt;"));
    assert!(notes.payload.contains("<br>"));
    assert!(!notes.payload.contains("<script>"));

    let notes_redacted = build_dispatch(&DispatchRequest {
        target: DispatchTarget::AppleNotes,
        content: format!("token {secret}"),
        redact_before_send: true,
    });
    assert!(notes_redacted.payload.contains("[REDACTED:sk]"));
    assert!(!notes_redacted.payload.contains(secret.as_str()));
}

fn gateway(id: &str, model: &str, is_default: bool) -> GatewayConfig {
    GatewayConfig {
        id: id.to_string(),
        name: id.to_string(),
        model: model.to_string(),
        base_url: format!("https://{id}.example/v1"),
        is_default,
        keychain_account: format!("clipforge.gateway.{id}"),
    }
}

#[test]
fn gateway_has_no_plaintext_key_and_routes_with_fallback_order() {
    let config = gateway("big", "gpt-5", true);
    let value = serde_json::to_value(&config).unwrap();
    let obj = value.as_object().unwrap();
    assert_eq!(obj.len(), 6);
    assert!(!obj.contains_key("apiKey") && !obj.contains_key("api_key"));
    assert_eq!(config.chat_completions_url(), "https://big.example/v1/chat/completions");
    assert!(config.validate().is_ok());
    let mut bad = config.clone();
    bad.base_url = format!("https://user:{}@example.com/v1", "password1234567890");
    assert_eq!(bad.validate().unwrap_err().code, "invalid_base_url");
    bad.base_url = "ftp://example.com".into();
    assert_eq!(bad.validate().unwrap_err().code, "invalid_base_url");

    let gateways = vec![
        gateway("fast", "gpt-5-mini", false),
        gateway("big", "gpt-5", true),
        gateway("other", "claude-opus", false),
        GatewayConfig { base_url: "broken".into(), ..gateway("bad", "x", false) },
    ];
    let simple = route_gateways(&gateways, ActionComplexity::Simple);
    let simple_ids: Vec<_> = simple.iter().map(|g| g.id.as_str()).collect();
    assert_eq!(simple_ids, vec!["big", "fast", "other"]);
    let complex = route_gateways(&gateways, ActionComplexity::Complex);
    let complex_ids: Vec<_> = complex.iter().map(|g| g.id.as_str()).collect();
    assert_eq!(complex_ids, vec!["big", "other", "fast"]);

    let route = route_for_action(&gateways, ActionComplexity::Complex);
    assert_eq!(route.primary.unwrap().id, "big");
    assert_eq!(route.fallbacks.len(), 2);
    assert_eq!(default_gateway(&gateways).unwrap().id, "big");
}
