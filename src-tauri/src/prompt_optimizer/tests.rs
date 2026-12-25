//! `prompt_optimizer` 单元测试：预设模板注入、占位符提取与丢失校验、敏感凭据检测与脱敏、
//! 结构化 diff、SSE 分片解析、网关 URL 归一化与取消令牌竞态。

use super::diff::{compute_line_diff, to_hunks, DiffLineKind};
use super::guard::{extract_placeholders, find_missing_placeholders, inspect_prompt, redact_secrets};
use super::presets::{build_messages, effective_max_chars, find_preset, list_presets};
use super::runner::{cancel_request, finish_request, register_request};
use super::stream::{normalize_chat_completions_url, parse_sse_chunk, SseChunkOutcome};

#[test]
fn presets_include_optimize_and_transform_and_inject_custom_template() {
    let presets = list_presets();
    assert_eq!(presets.len(), 9);
    let custom = find_preset("custom").expect("custom preset exists");
    let built = build_messages(&custom, "你好 {{user}}", Some("请改写：\n{{content}}"), 100);
    assert!(built.user_prompt.contains("请改写：\n你好 {{user}}"));
    assert!(!built.truncated);

    let truncated = build_messages(&custom, "abcdef", None, effective_max_chars(Some(3)));
    assert!(truncated.truncated);
    assert_eq!(truncated.sent_chars, 3);
    assert_eq!(truncated.total_chars, 6);
}

#[test]
fn guard_extracts_placeholders_and_reports_missing_ones() {
    let orig = "Hello {{name}}, use <repo_path> and $API_HOST with {topic}, ignore <br>.";
    let placeholders = extract_placeholders(orig);
    assert!(placeholders.contains(&"{{name}}".to_string()));
    assert!(placeholders.contains(&"<repo_path>".to_string()));
    assert!(placeholders.contains(&"$API_HOST".to_string()));
    assert!(placeholders.contains(&"{topic}".to_string()));
    assert!(!placeholders.contains(&"<br>".to_string()));

    let missing = find_missing_placeholders(orig, "Hello {{name}}, use $API_HOST.");
    assert_eq!(missing, vec!["<repo_path>", "{topic}"]);
}

#[test]
fn guard_detects_and_redacts_secrets_without_leaking_full_value() {
    let secret = "sk-ant-api03-1234567890abcdefghijklmnop";
    let text = format!("token={secret} and Bearer abcdefghijklmnopqrstuvwx");
    let report = inspect_prompt(&text);
    assert!(!report.secrets.is_empty());
    for hit in &report.secrets {
        assert!(!hit.masked_preview.contains(secret), "preview must not leak full secret");
    }
    let redacted = redact_secrets(&text);
    assert!(!redacted.contains(secret));
    assert!(redacted.contains("[REDACTED:"));
}

#[test]
fn diff_computes_add_del_same_and_hunks() {
    let lines = compute_line_diff("a\nb\nc\n", "a\nB\nc\n");
    assert!(lines.iter().any(|l| l.kind == DiffLineKind::Same && l.text == "a"));
    assert!(lines.iter().any(|l| l.kind == DiffLineKind::Del && l.text == "b"));
    assert!(lines.iter().any(|l| l.kind == DiffLineKind::Add && l.text == "B"));
    let hunks = to_hunks(&lines);
    assert_eq!(hunks.len(), 1);
    assert_eq!(hunks[0].old_lines, 1);
    assert_eq!(hunks[0].new_lines, 1);
}

#[test]
fn stream_parser_handles_delta_done_ignore_and_url_normalization() {
    assert_eq!(
        parse_sse_chunk(r#"{"choices":[{"delta":{"content":"hello"}}]}"#),
        SseChunkOutcome::Delta("hello".to_string())
    );
    assert_eq!(parse_sse_chunk(r#"{"choices":[{"delta":{"reasoning_content":"think"}}]}"#), SseChunkOutcome::Ignore);
    assert_eq!(parse_sse_chunk("[DONE]"), SseChunkOutcome::Done);
    assert!(matches!(parse_sse_chunk("{bad"), SseChunkOutcome::Malformed(_)));
    assert_eq!(
        normalize_chat_completions_url(Some("https://api.example.com/v1/")),
        "https://api.example.com/v1/chat/completions"
    );
    assert_eq!(
        normalize_chat_completions_url(Some("https://api.example.com/v1/chat/completions")),
        "https://api.example.com/v1/chat/completions"
    );
}

#[test]
fn cancel_token_lifecycle_does_not_remove_newer_request() {
    let (_first_seq, first) = register_request("req_same");
    let (_second_seq, second) = register_request("req_same");
    assert!(first.is_cancelled());
    assert!(!second.is_cancelled());
    finish_request("req_same", _first_seq);
    assert!(cancel_request("req_same"));
    assert!(second.is_cancelled());
    assert!(!cancel_request("req_same"));
}
