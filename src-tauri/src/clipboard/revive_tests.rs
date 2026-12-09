//! 回归：被软删的条目（手动删除，或超出「历史数量上限」被移入回收站）再次复制后会复活，
//! 复活行必须重新进入全文索引，否则列表里看得到、文本搜索永远搜不到。

use super::payload::StandardClipboardPayload;

/// 进程级 `CLIPFORGE_DATA_DIR` 是全局状态：持锁串行，并把数据目录指到临时目录。
pub(super) fn isolated_data_dir(tag: &str) -> std::sync::MutexGuard<'static, ()> {
    let guard = crate::hard_delete_image_cleanup_tests::TEST_DATA_DIR_LOCK
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    let root = std::env::temp_dir().join(format!(
        "clipforge-revive-test-{tag}-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).expect("create data dir");
    std::env::set_var("CLIPFORGE_DATA_DIR", &root);
    crate::init_clip_database().expect("init db");
    guard
}

pub(super) fn capture(text: &str, observed_at: i64) -> crate::CaptureClipPayload {
    let payload = StandardClipboardPayload::Text(super::TextPayload {
        text: text.to_string(),
        html: None,
        rtf: None,
    });
    // 不采集应用上下文：那一步要跑 osascript，与本测试无关。
    crate::capture_clip_payload_with_options(payload, None, observed_at, false).expect("capture")
}

/// 带关键字的搜索只走全文索引（`FROM clip_fts JOIN clips`），索引缺失时结果里不会有这一行。
pub(super) fn search_ids(text: &str) -> Vec<String> {
    crate::search_clip_records(crate::SearchClipsRequest {
        text: Some(text.to_string()),
        bucket: None,
        kinds: None,
        types: None,
        tags: None,
        file_extensions: None,
        favorite: None,
        limit: Some(20),
        cursor: None,
        summary_only: None,
    })
    .expect("search")
    .items
    .into_iter()
    .map(|item| item.id)
    .collect()
}

/// 回收站里的同一条内容再次复制：状态是 promoted，且能重新被搜到。
#[test]
fn revived_clip_is_searchable_again() {
    let _guard = isolated_data_dir("promote");
    let content = "revive-regression-绝密口令";
    let id = capture(content, 1_000).item.id;
    assert_eq!(search_ids("绝密口令"), vec![id.clone()]);

    crate::soft_delete_clip_records(vec![id.clone()]).expect("soft delete");
    assert!(
        search_ids("绝密口令").is_empty(),
        "trash must stay out of search"
    );

    let revived = capture(content, 2_000);
    assert_eq!(revived.status, "promoted");
    assert_eq!(
        search_ids("绝密口令"),
        vec![id],
        "revived clip must be back in the search index"
    );
}

/// 收藏条目永久受保护：软删与硬删均必须跳过 favorite=1，必须先显式取消收藏才能删除。
#[test]
fn favorite_clip_is_permanently_protected_from_soft_and_hard_delete() {
    let _guard = isolated_data_dir("fav-permanent");
    let id = capture("permanent-favorite-核心提示词", 3_000).item.id;
    crate::update_clip_record(crate::UpdateClipInput {
        id: id.clone(),
        content: None,
        tags: None,
        bucket: None,
        favorite: Some(true),
        pinned: None,
        note: None,
        metadata: None,
        agent_context: None,
        copied: None,
    })
    .expect("mark favorite");

    let soft = crate::soft_delete_clip_records(vec![id.clone()]).expect("soft delete");
    assert!(soft.deleted_ids.is_empty(), "favorite must not be soft-deleted");

    let hard = crate::hard_delete_clip_records(vec![id.clone()]).expect("hard delete");
    assert!(hard.hard_deleted_ids.is_empty(), "favorite must not be hard-deleted");
    assert_eq!(search_ids("核心提示词"), vec![id.clone()]);

    // 取消收藏后才允许删除。
    crate::update_clip_record(crate::UpdateClipInput {
        id: id.clone(),
        content: None,
        tags: None,
        bucket: None,
        favorite: Some(false),
        pinned: None,
        note: None,
        metadata: None,
        agent_context: None,
        copied: None,
    })
    .expect("unfavorite");
    let soft2 = crate::soft_delete_clip_records(vec![id.clone()]).expect("soft delete after unfavorite");
    assert_eq!(soft2.deleted_ids, vec![id]);
}

/// 写回抑制按精确指纹生效：仅跳过刚写回的内容，用户在抑制窗内新复制的其他内容立即放行。
#[test]
fn writeback_suppression_allows_different_new_copy_immediately() {
    crate::suppress_writeback_for_hash(std::time::Duration::from_millis(500), Some("hash-written-by-app"));
    assert!(crate::should_skip_writeback_for("hash-written-by-app"));
    assert!(
        !crate::should_skip_writeback_for("hash-new-user-copy"),
        "new user copy during paste window must not be dropped"
    );
    crate::suppress_writeback_for_hash(std::time::Duration::from_millis(0), None);
}
