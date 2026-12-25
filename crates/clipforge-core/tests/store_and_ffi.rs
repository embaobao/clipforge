//! SQLite 存储兼容/收藏保护测试 + `extern "C"` FFI 冒烟测试。

use std::ffi::{CStr, CString};
use std::os::raw::c_char;

use clipforge_core::ffi::*;
use clipforge_core::groups::{create_group, GroupRule};
use clipforge_core::notes_todo::new_note;
use clipforge_core::store::{split_cjk_chars, ClipRecord, Store};
use rusqlite::Connection;
use serde_json::Value;

fn record(id: &str, content: &str, favorite: bool, group: Option<&str>, now: i64) -> ClipRecord {
    let mut clip = ClipRecord::new(id, content, now);
    clip.favorite = favorite;
    clip.group_id = group.map(str::to_string);
    clip
}

#[test]
fn split_cjk_chars_matches_existing_search_index() {
    assert_eq!(split_cjk_chars("平台react"), "平 台 react");
    assert_eq!(split_cjk_chars("\u{20000}\u{3042}a🎉"), "\u{20000} \u{3042} a🎉");
    assert_eq!(split_cjk_chars("1补流程a台"), "1 补 流 程 a 台 ");
    assert_eq!(split_cjk_chars(""), "");
}

#[test]
fn store_favorite_permanent_protection_and_dissolve_keeps_clips() {
    let store = Store::open_in_memory().unwrap();
    let now = 1_000_000_000_000;

    store.insert_clip(&record("fav", "永久收藏 {{TOKEN}}", true, Some("g1"), now)).unwrap();
    store.insert_clip(&record("gone", "普通待删除条目", false, None, now)).unwrap();
    store.insert_clip(&record("plugins", "插件化平台启动 react", false, None, now)).unwrap();
    store.insert_clip(&record("todo", "TODO: 修复平台", false, Some("g1"), now)).unwrap();
    // 历史遗留：收藏条目即便带 deleted_at 也必须被回收站过期清理豁免。
    let mut fav_trash = record("fav_trash", "回收站里的收藏", true, Some("g1"), now);
    fav_trash.deleted_at = Some(now - 100 * 86_400_000);
    store.insert_clip(&fav_trash).unwrap();
    let mut trash = record("trash", "过期普通垃圾", false, None, now);
    trash.deleted_at = Some(now - 100 * 86_400_000);
    store.insert_clip(&trash).unwrap();

    let hits = store.search_clips("平台").unwrap();
    assert_eq!(hits.len(), 2);
    let scoped = store.search_clips("平台 react").unwrap();
    assert_eq!(scoped.len(), 1);
    assert_eq!(scoped[0].id, "plugins");
    assert!(store.search_clips("   ").unwrap().is_empty());

    let soft = store.soft_delete_clips(&["fav".into(), "gone".into()], now + 1).unwrap();
    assert_eq!(soft, vec!["gone"]);
    assert!(store.get_clip("fav").unwrap().unwrap().deleted_at.is_none());
    assert!(store.get_clip("gone").unwrap().unwrap().deleted_at.is_some());

    let hard = store.hard_delete_clips(&["fav".into(), "gone".into()]).unwrap();
    assert_eq!(hard, vec!["gone"]);
    assert!(store.get_clip("fav").unwrap().is_some(), "硬删必须跳过收藏");
    assert!(store.get_clip("gone").unwrap().is_none());

    let purged = store.purge_expired_trash(now, 7).unwrap();
    assert_eq!(purged, vec!["trash"]);
    let fav_trash_after = store.get_clip("fav_trash").unwrap().unwrap();
    assert!(fav_trash_after.favorite, "过期清理必须跳过收藏");
    assert!(fav_trash_after.deleted_at.is_some());

    let mut groups = Vec::new();
    let group = create_group(
        &mut groups,
        "g1",
        "工作",
        Some(GroupRule { todo_keywords: vec!["TODO".into()], ..Default::default() }),
    )
    .unwrap();
    store.upsert_group(&group, now).unwrap();
    assert_eq!(store.list_groups().unwrap(), vec![group]);

    let before = store.list_clips().unwrap().len();
    let affected = store.dissolve_group("g1", now + 2).unwrap();
    assert_eq!(affected, 3);
    assert_eq!(store.list_clips().unwrap().len(), before, "解散分组绝不能删条目");
    let fav = store.get_clip("fav").unwrap().unwrap();
    assert!(fav.favorite && fav.group_id.is_none());
    let fav_trash_after_dissolve = store.get_clip("fav_trash").unwrap().unwrap();
    assert!(fav_trash_after_dissolve.favorite && fav_trash_after_dissolve.group_id.is_none());
    let todo = store.get_clip("todo").unwrap().unwrap();
    assert!(todo.group_id.is_none());
    assert!(store.list_groups().unwrap().is_empty());
}

#[test]
fn store_compatible_with_legacy_clips_schema_and_persists_notes() {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE clips (
            id TEXT PRIMARY KEY,
            content TEXT NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            primary_format TEXT NOT NULL,
            available_formats TEXT NOT NULL,
            representations_json TEXT NOT NULL,
            plain_text TEXT NOT NULL,
            kind TEXT NOT NULL,
            bucket TEXT NOT NULL,
            source TEXT NOT NULL,
            source_label TEXT NOT NULL,
            favorite INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            last_seen_at INTEGER NOT NULL,
            source_app_name TEXT NOT NULL,
            deleted_at INTEGER
        );",
    )
    .unwrap();
    let store = Store::from_connection(conn).unwrap();
    store.insert_clip(&record("legacy", "旧库兼容中文", false, None, 1)).unwrap();
    assert!(store.get_clip("legacy").unwrap().is_some());
    assert_eq!(store.search_clips("兼容").unwrap().len(), 1);

    let note = new_note("n1", "随记", "第一版", 10);
    store.upsert_note(&note).unwrap();
    assert_eq!(store.get_note("n1").unwrap().unwrap(), note);
    assert!(store.get_note("missing").unwrap().is_none());
}

fn call(ptr: *mut c_char) -> Value {
    assert!(!ptr.is_null(), "FFI 返回空指针");
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}

fn send_json(input: Value) -> Value {
    let text = CString::new(input.to_string()).unwrap();
    call(clipforge_core_inspect_prompt(text.as_ptr()))
}

#[test]
fn ffi_smoke_all_endpoints_and_safety() {
    let version = call(clipforge_core_version());
    assert_eq!(version["ok"], true);
    assert_eq!(version["name"], "clipforge-core");

    let anchor_json = CString::new(
        r#"{"mainFrame":{"x":1000,"y":50,"width":396,"height":530},"visibleFrame":{"x":0,"y":0,"width":1440,"height":900},"companionWidth":392,"gap":10}"#,
    )
    .unwrap();
    let anchor = call(clipforge_core_compute_anchor(anchor_json.as_ptr()));
    assert_eq!(anchor["ok"], true);
    assert_eq!(anchor["flipped"], true);
    assert_eq!(anchor["frame"]["x"], 598.0);

    let secret = format!("sk-{}", "1234567890abcdef");
    let inspected = send_json(serde_json::json!({ "content": format!("hi {{{{name}}}} {secret}") }));
    assert_eq!(inspected["ok"], true);
    assert_eq!(inspected["totalChars"], ("hi {{name}} ".len() + secret.len()) as u64);
    assert_eq!(inspected["placeholders"][0], "{{name}}");
    let redacted = inspected["redacted"].as_str().unwrap();
    assert!(!redacted.contains(secret.as_str()));
    assert!(redacted.contains("[REDACTED:sk]"));

    let diff_json = CString::new(r#"{"baseline":"a\nb","next":"a\nB"}"#).unwrap();
    let diff = call(clipforge_core_diff(diff_json.as_ptr()));
    assert_eq!(diff["ok"], true);
    assert_eq!(diff["lines"].as_array().unwrap().len(), 3);
    assert_eq!(diff["hunks"].as_array().unwrap().len(), 1);

    let presets = call(clipforge_core_list_presets());
    assert_eq!(presets["ok"], true);
    assert_eq!(presets["presets"].as_array().unwrap().len(), 9);

    let todos_json = CString::new(r#"{"markdown":"- [ ] 一\n- [x] 二"}"#).unwrap();
    let todos = call(clipforge_core_parse_todos(todos_json.as_ptr()));
    assert_eq!(todos["ok"], true);
    assert_eq!(todos["todos"].as_array().unwrap().len(), 2);
    assert_eq!(todos["todos"][1]["checked"], true);

    let dispatch_json = CString::new(
        serde_json::json!({
            "target": "codex",
            "content": format!("key {secret}"),
            "redactBeforeSend": true
        })
        .to_string(),
    )
    .unwrap();
    let dispatched = call(clipforge_core_build_dispatch(dispatch_json.as_ptr()));
    assert_eq!(dispatched["ok"], true);
    assert_eq!(dispatched["payloadKind"], "stdin_prompt");
    assert_eq!(dispatched["redacted"], true);
    assert!(!dispatched["payload"].as_str().unwrap().contains(secret.as_str()));
    assert!(dispatched["payload"].as_str().unwrap().contains("[REDACTED:sk]"));

    let input_fns: [extern "C" fn(*const c_char) -> *mut c_char; 5] = [
        clipforge_core_compute_anchor,
        clipforge_core_inspect_prompt,
        clipforge_core_diff,
        clipforge_core_parse_todos,
        clipforge_core_build_dispatch,
    ];
    for func in input_fns {
        let null_result = call(func(std::ptr::null()));
        assert_eq!(null_result["ok"], false);
        assert!(null_result["error"].as_str().is_some_and(|e| !e.is_empty()));
    }
    clipforge_core_string_free(std::ptr::null_mut());

    let bad_json = CString::new("{not json").unwrap();
    let bad = call(clipforge_core_diff(bad_json.as_ptr()));
    assert_eq!(bad["ok"], false);
    assert!(bad["error"].as_str().unwrap().contains("invalid json"));

    let bad_utf8 = CString::from_vec_with_nul(vec![0xff, 0x00]).unwrap();
    let bad_utf8_result = call(clipforge_core_inspect_prompt(bad_utf8.as_ptr()));
    assert_eq!(bad_utf8_result["ok"], false);
    assert_eq!(bad_utf8_result["error"], "invalid utf-8 input");
}
