//! 核心行为集成测试：覆盖锚定翻转、预设、守卫脱敏、diff、SSE、分组、Todo、派发、网关。

use clipforge_core::anchor::{compute_companion_frame, Rect};
use clipforge_core::diff::{compute_line_diff, to_hunks, DiffLineKind};
use clipforge_core::groups::{
    auto_assign_groups, create_group, dissolve_group, rename_group, ClipGroup, ClipItem, GroupRule,
};
use clipforge_core::guard::{
    detect_secrets, extract_placeholders, find_missing_placeholders, inspect_prompt, redact_secrets,
};
use clipforge_core::notes_todo::{new_note, parse_todos, save_note_version, snapshot_note, toggle_todo};
use clipforge_core::presets::{
    build_messages, effective_max_chars, find_preset, list_presets, PresetKind, DEFAULT_MAX_CHARS,
};
use clipforge_core::stream::{
    map_http_status_error, normalize_chat_completions_url, parse_sse_chunk, SseChunkOutcome,
};

fn rect(x: f64, y: f64, width: f64, height: f64) -> Rect {
    Rect { x, y, width, height }
}

#[test]
fn anchor_prefers_right_then_flips_left_and_clamps_vertical() {
    let visible = rect(0.0, 0.0, 1440.0, 900.0);
    let right = compute_companion_frame(rect(100.0, 50.0, 396.0, 530.0), visible, 392.0, 10.0);
    assert_eq!(right.frame, rect(506.0, 50.0, 392.0, 530.0));
    assert!(!right.flipped);

    let flipped = compute_companion_frame(rect(1000.0, 50.0, 396.0, 530.0), visible, 392.0, 10.0);
    assert_eq!(flipped.frame.x, 598.0);
    assert!(flipped.flipped);

    let clamped = compute_companion_frame(rect(100.0, 500.0, 396.0, 530.0), visible, 392.0, 10.0);
    assert_eq!(clamped.frame.y, 370.0);

    let narrow = compute_companion_frame(
        rect(0.0, 0.0, 300.0, 530.0),
        rect(20.0, 10.0, 300.0, 400.0),
        392.0,
        10.0,
    );
    assert_eq!(narrow.frame, rect(20.0, 10.0, 300.0, 400.0));
    assert!(narrow.flipped);
    assert!(narrow.frame.right() <= 320.0 && narrow.frame.bottom() <= 410.0);
}

#[test]
fn presets_keep_four_plus_one_optimize_and_four_transforms() {
    let all = list_presets();
    assert_eq!(all.len(), 9);
    assert_eq!(all.iter().filter(|p| p.kind == PresetKind::Optimize).count(), 5);
    assert_eq!(all.iter().filter(|p| p.kind == PresetKind::Transform).count(), 4);
    assert!(find_preset("structured").is_some());
    assert!(find_preset("missing").is_none());
    let value = serde_json::to_value(&all[0]).unwrap();
    assert!(value.get("systemPrompt").is_some());
    assert_eq!(effective_max_chars(None), DEFAULT_MAX_CHARS);
    assert_eq!(effective_max_chars(Some(0)), DEFAULT_MAX_CHARS);
    assert_eq!(effective_max_chars(Some(200_000)), 100_000);
    assert_eq!(effective_max_chars(Some(1)), 1);
}

#[test]
fn presets_build_messages_custom_truncation_and_extra_instruction() {
    let structured = find_preset("structured").unwrap();
    let built = build_messages(&structured, "hello {{x}}", Some("keep concise"), 100);
    assert_eq!(built.sent_chars, 11);
    assert!(!built.truncated);
    assert!(built.user_prompt.contains("补充要求：\nkeep concise"));

    let custom = find_preset("custom").unwrap();
    let templated = build_messages(&custom, "abc", Some("T: {{content}} / tail"), 100);
    assert_eq!(templated.user_prompt, "T: abc / tail");
    let appended = build_messages(&custom, "abc", Some("Template"), 100);
    assert_eq!(appended.user_prompt, "Template\n\nabc");

    let truncated = build_messages(&structured, "你好世界", None, 2);
    assert_eq!(truncated.sent_chars, 2);
    assert_eq!(truncated.total_chars, 4);
    assert!(truncated.truncated);
    assert!(truncated.user_prompt.contains("已截断"));
    assert!(truncated.user_prompt.contains("前 2 字符"));
}

#[test]
fn guard_placeholders_detection_and_missing_check() {
    let text = "Hi {{ name }} <tag_name> $API_KEY {key} <br> List<String> {\"a\":1}";
    assert_eq!(
        extract_placeholders(text),
        vec!["{{name}}", "<tag_name>", "$API_KEY", "{key}"]
    );
    assert_eq!(
        find_missing_placeholders("Hi {{name}} and $TOKEN and <tag_name>", "Hi {{name}} <tag_name>"),
        vec!["$TOKEN"]
    );
}

#[test]
fn guard_secret_redaction_never_leaks_plaintext() {
    let sk = format!("sk-{}", "1234567890abcdef");
    let sk_ant = format!("sk-ant-{}", "b".repeat(20));
    let gh = format!("ghp_{}", "a".repeat(30));
    let aws = format!("AKIA{}", "B".repeat(16));
    let bearer = "Bearer abcdefghijklmnopqrst";
    let api = "api_key=\"abcdefghijklmnop\"";
    let pem = format!(
        "-----BEGIN RSA PRIVATE KEY-----\n{}\n-----END RSA PRIVATE KEY-----",
        "MIIBOgIBAAJBAK".repeat(2)
    );
    let text = format!(
        "task-manager ok Bearer token short\n{sk}\n{sk_ant}\n{gh}\n{aws}\n{bearer}\n{api}\n{pem}"
    );
    let report = inspect_prompt(&text);
    assert_eq!(report.total_chars, text.chars().count());
    let kinds: Vec<_> = report.secrets.iter().map(|s| s.kind).collect();
    assert_eq!(kinds.len(), 7, "命中类别: {kinds:?}");
    assert!(kinds.contains(&clipforge_core::guard::SecretKind::SkAnt));
    assert!(kinds.contains(&clipforge_core::guard::SecretKind::PrivateKey));
    let leaks = [
        sk.as_str(),
        sk_ant.as_str(),
        gh.as_str(),
        aws.as_str(),
        "abcdefghijklmnopqrst",
        "abcdefghijklmnop",
        "MIIBOgIBAAJBAK",
    ];
    for secret in leaks {
        assert!(!report.secrets.iter().any(|s| s.masked_preview.contains(secret)));
    }
    assert!(detect_secrets("Bearer token").is_empty());
    assert!(detect_secrets("task-manager").is_empty());

    let redacted = redact_secrets(&text);
    for leak in leaks {
        assert!(!redacted.contains(leak), "脱敏结果泄漏明文: {leak}");
    }
    for marker in [
        "[REDACTED:sk_ant]",
        "[REDACTED:github_token]",
        "[REDACTED:aws_access_key]",
        "[REDACTED:bearer]",
        "[REDACTED:api_key]",
        "[REDACTED:private_key]",
    ] {
        assert!(redacted.contains(marker), "缺少脱敏标记 {marker}: {redacted}");
    }
    assert!(redacted.contains("task-manager ok"));
}

#[test]
fn diff_builds_line_entries_and_contiguous_hunks() {
    let lines = compute_line_diff("a\nb\nc\n", "a\nB\nc\n");
    assert_eq!(lines[0].kind, DiffLineKind::Same);
    assert_eq!(lines.iter().filter(|l| l.kind == DiffLineKind::Del).count(), 1);
    assert_eq!(lines.iter().filter(|l| l.kind == DiffLineKind::Add).count(), 1);
    let hunks = to_hunks(&lines);
    assert_eq!(hunks.len(), 1);
    assert_eq!(hunks[0].old_start, 2);
    assert_eq!(hunks[0].new_start, 2);
    assert_eq!(hunks[0].old_lines, 1);
    assert_eq!(hunks[0].new_lines, 1);
    assert_eq!(hunks[0].lines.len(), 2);

    let spread = compute_line_diff("a\nb\nc\nd\ne", "A\nb\nc\nd\nE");
    let spread_hunks = to_hunks(&spread);
    assert_eq!(spread_hunks.len(), 2);
    assert_eq!(spread_hunks[1].old_start, 5);
    assert_eq!(spread_hunks[1].new_start, 5);
}

#[test]
fn stream_normalizes_urls_parses_sse_and_maps_errors() {
    assert_eq!(
        normalize_chat_completions_url(None),
        "https://api.openai.com/v1/chat/completions"
    );
    assert_eq!(
        normalize_chat_completions_url(Some("https://gw.example/v1/")),
        "https://gw.example/v1/chat/completions"
    );
    assert_eq!(
        normalize_chat_completions_url(Some("https://gw.example/v1/chat/completions/")),
        "https://gw.example/v1/chat/completions"
    );
    assert_eq!(
        parse_sse_chunk(r#"{"choices":[{"delta":{"content":"你好"}}]}"#),
        SseChunkOutcome::Delta { text: "你好".into() }
    );
    assert_eq!(
        parse_sse_chunk(r#"{"choices":[{"delta":{"content":[{"text":"a"},{"text":"b"}]}}]}"#),
        SseChunkOutcome::Delta { text: "ab".into() }
    );
    assert_eq!(
        parse_sse_chunk(r#"{"choices":[{"delta":{"reasoning_content":"思考"}}]}"#),
        SseChunkOutcome::Ignore
    );
    assert_eq!(parse_sse_chunk(""), SseChunkOutcome::Ignore);
    assert_eq!(parse_sse_chunk("[DONE]"), SseChunkOutcome::Done);
    assert!(matches!(parse_sse_chunk("{bad"), SseChunkOutcome::Malformed { .. }));
    assert_eq!(map_http_status_error(401).0, "auth_failed");
    assert_eq!(map_http_status_error(404).0, "endpoint_not_found");
    assert_eq!(map_http_status_error(429).0, "rate_limited");
    assert_eq!(map_http_status_error(503).0, "upstream_error");
    assert_eq!(map_http_status_error(418).0, "request_failed");
}

fn clip(id: &str, content: &str, source: Option<&str>, favorite: bool) -> ClipItem {
    ClipItem {
        id: id.to_string(),
        content: content.to_string(),
        source_app: source.map(str::to_string),
        group_id: None,
        favorite,
    }
}

#[test]
fn groups_create_rename_dissolve_keeps_every_clip_and_favorites() {
    let mut groups: Vec<ClipGroup> = Vec::new();
    let rule = GroupRule { source_app: Some("Safari".into()), ..Default::default() };
    let g1 = create_group(&mut groups, "g1", "浏览器", Some(rule)).unwrap();
    assert_eq!(g1.id, "g1");
    assert_eq!(create_group(&mut groups, "g1", "另一个", None).unwrap_err().code, "duplicate_id");
    assert_eq!(create_group(&mut groups, "g2", " 浏览器 ", None).unwrap_err().code, "duplicate_name");
    assert_eq!(create_group(&mut groups, "g3", "  ", None).unwrap_err().code, "empty_name");

    create_group(&mut groups, "g2", "占位符", None).unwrap();
    create_group(&mut groups, "g3", "待办", None).unwrap();
    rename_group(&mut groups, "g1", "Web").unwrap();
    assert_eq!(groups[0].name, "Web");
    assert_eq!(rename_group(&mut groups, "g1", "占位符").unwrap_err().code, "duplicate_name");
    assert_eq!(rename_group(&mut groups, "missing", "X").unwrap_err().code, "not_found");

    groups[0].rule = Some(GroupRule { source_app: Some("Safari".into()), ..Default::default() });
    groups[1].rule = Some(GroupRule { placeholders: vec!["{{token}}".into()], ..Default::default() });
    groups[2].rule = Some(GroupRule { todo_keywords: vec!["TODO".into(), "待办".into()], ..Default::default() });

    let mut clips = vec![
        clip("c1", "普通内容", Some("Safari"), true),
        clip("c2", "use {{token}} here", Some("Notes"), false),
        clip("c3", "TODO: 修一下", None, false),
        clip("c4", "不匹配", Some("Xcode"), false),
    ];
    assert_eq!(auto_assign_groups(&mut clips, &groups), 3);
    assert_eq!(clips[0].group_id.as_deref(), Some("g1"));
    assert_eq!(clips[1].group_id.as_deref(), Some("g2"));
    assert_eq!(clips[2].group_id.as_deref(), Some("g3"));
    assert!(clips[3].group_id.is_none());

    let before_len = clips.len();
    let outcome = dissolve_group(&mut groups, &mut clips, "g1").unwrap();
    assert_eq!(outcome.removed_group.id, "g1");
    assert_eq!(outcome.ungrouped_clip_ids, vec!["c1"]);
    assert_eq!(clips.len(), before_len, "解散分组绝不能删除条目");
    assert_eq!(clips[0].group_id, None);
    assert!(clips[0].favorite, "收藏条目必须保留且收藏位不变");
    assert_eq!(clips[1].group_id.as_deref(), Some("g2"));
    assert!(groups.iter().all(|g| g.id != "g1"));
    assert_eq!(dissolve_group(&mut groups, &mut clips, "g1").unwrap_err().code, "not_found");
}

#[test]
fn todo_parse_toggle_preserves_every_other_byte_and_versions_notes() {
    let md = "# 标题\n- [ ] 买牛奶\n正文 {{keep}}\n  - [x] 已做\n- [X] 也已完成\r\n结尾";
    let todos = parse_todos(md);
    assert_eq!(todos.len(), 3);
    assert_eq!(todos[0].text, "买牛奶");
    assert!(!todos[0].checked);
    assert_eq!((todos[1].line, todos[1].checked), (4, true));
    assert_eq!(todos[2].text, "也已完成");
    assert!(parse_todos("- [] 不是待办\n- [y] 也不是").is_empty());

    let first = toggle_todo(md, 0).unwrap();
    assert!(first.todo.checked);
    assert_eq!(first.markdown, md.replacen("- [ ] 买牛奶", "- [x] 买牛奶", 1));
    assert_eq!(first.markdown.len(), md.len());

    let second = toggle_todo(md, 1).unwrap();
    assert!(!second.todo.checked);
    assert_eq!(second.markdown, md.replacen("- [x] 已做", "- [ ] 已做", 1));
    assert!(second.markdown.contains("- [X] 也已完成\r\n结尾"));

    assert_eq!(toggle_todo(md, 99).unwrap_err().code, "index_out_of_range");

    let mut note = new_note("n1", "标题", "正文", 100);
    assert_eq!(note.version, 1);
    assert_eq!(snapshot_note(&note, 110).content, "正文");
    assert!(save_note_version(&mut note, "标题", "正文", 120).is_none());
    assert_eq!(note.version, 1);
    let snap = save_note_version(&mut note, "标题2", "正文2", 130).unwrap();
    assert_eq!(snap.version, 2);
    assert_eq!(snap.content, "正文2");
    assert_eq!(note.version, 2);
    assert_eq!(note.updated_at, 130);
}

