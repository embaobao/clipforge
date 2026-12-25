//! 精简原生存储 + 老版只读迁移集成测试：覆盖只读迁移、幂等、搜索、CRUD、收藏保护与 7 个 FFI。
use std::ffi::{CStr, CString};
use std::collections::HashSet;
use std::fs;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use clipforge_core::ffi::clipforge_core_string_free;
use clipforge_core::ffi_clips::*;
use clipforge_core::native_store::*;
use rusqlite::{params, Connection};
use serde_json::{json, Value};

struct TempDir(PathBuf);
impl TempDir {
    fn new(tag: &str) -> Self {
        let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let path = std::env::temp_dir().join(format!("clipforge-native-{tag}-{}-{nanos}", std::process::id()));
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }
    fn path(&self) -> &Path { &self.0 }
}
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

const LEGACY_SCHEMA: &str = "
CREATE TABLE clips (
    id TEXT PRIMARY KEY,
    content TEXT NOT NULL,
    content_hash TEXT NOT NULL,
    primary_format TEXT NOT NULL,
    available_formats TEXT NOT NULL DEFAULT '[]',
    representations_json TEXT NOT NULL DEFAULT '[]',
    plain_text TEXT NOT NULL DEFAULT '',
    search_text TEXT,
    sub_kind TEXT,
    width INTEGER,
    height INTEGER,
    size INTEGER,
    file_types TEXT,
    thumbnail_path TEXT,
    image_file TEXT,
    is_sensitive INTEGER NOT NULL DEFAULT 0,
    capture_context_json TEXT NOT NULL DEFAULT '{}',
    metadata_json TEXT NOT NULL DEFAULT '{}',
    agent_context_json TEXT NOT NULL DEFAULT '{}',
    kind TEXT NOT NULL,
    bucket TEXT NOT NULL,
    source TEXT NOT NULL,
    source_label TEXT NOT NULL,
    favorite INTEGER NOT NULL DEFAULT 0,
    tags TEXT NOT NULL DEFAULT '',
    copy_count INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    last_seen_at INTEGER NOT NULL,
    last_copied_at INTEGER,
    deleted_at INTEGER,
    title TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    url TEXT,
    host TEXT,
    note TEXT NOT NULL DEFAULT '',
    pinned INTEGER NOT NULL DEFAULT 0,
    payload_kind TEXT NOT NULL DEFAULT 'text',
    use_count INTEGER NOT NULL DEFAULT 1,
    source_app_name TEXT NOT NULL DEFAULT '',
    source_app_bundle TEXT NOT NULL DEFAULT '',
    source_app_executable TEXT NOT NULL DEFAULT '',
    source_app_icon TEXT
);";

struct LegacyRow<'a> {
    id: &'a str, content: &'a str, kind: &'a str, favorite: i64, tags: &'a str,
    copy_count: i64, created_at: i64, last_seen_at: i64, deleted_at: Option<i64>,
    title: &'a str, url: Option<&'a str>, note: &'a str, is_sensitive: i64,
    image_file: Option<&'a str>, app_name: &'a str,
}

fn insert_legacy(conn: &Connection, row: &LegacyRow<'_>) {
    let hash = compute_hash(row.content);
    conn.execute(
        "INSERT INTO clips (id, content, content_hash, primary_format, kind, bucket, source, source_label, favorite, tags, copy_count, created_at, updated_at, last_seen_at, deleted_at, title, url, note, is_sensitive, image_file, source_app_name) VALUES (?1,?2,?3,'plain',?4,'inbox','clipboard','Clipboard',?5,?6,?7,?8,?8,?9,?10,?11,?12,?13,?14,?15,?16)",
        params![row.id, row.content, hash, row.kind, row.favorite, row.tags, row.copy_count, row.created_at,
            row.last_seen_at, row.deleted_at, row.title, row.url, row.note, row.is_sensitive, row.image_file, row.app_name],
    ).unwrap();
}

fn create_legacy(path: &Path) -> usize {
    let conn = Connection::open(path).unwrap();
    conn.execute_batch(LEGACY_SCHEMA).unwrap();
    let rows = [
        LegacyRow { id: "legacy-cn", content: "收藏的中文剪贴板内容", kind: "text", favorite: 1, tags: "", copy_count: 3, created_at: 100, last_seen_at: 900, deleted_at: None, title: "", url: None, note: "备注", is_sensitive: 0, image_file: None, app_name: "Safari" },
        LegacyRow { id: "legacy-code", content: "fn fetch() {\n    let v = 1;\n}", kind: "text", favorite: 0, tags: "work,#代码,work", copy_count: 1, created_at: 110, last_seen_at: 800, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Terminal" },
        LegacyRow { id: "legacy-json", content: "{\"name\":\"clip\",\"v\":1}", kind: "json", favorite: 0, tags: "", copy_count: 1, created_at: 120, last_seen_at: 700, deleted_at: None, title: "配置", url: None, note: "", is_sensitive: 1, image_file: None, app_name: "Editor" },
        LegacyRow { id: "legacy-md", content: "# 标题\nMarkdown 正文", kind: "markdown", favorite: 0, tags: "#文档", copy_count: 1, created_at: 130, last_seen_at: 600, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Notes" },
        LegacyRow { id: "legacy-table", content: "name,age\nfoo,1", kind: "table", favorite: 0, tags: "", copy_count: 1, created_at: 140, last_seen_at: 500, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Sheets" },
        LegacyRow { id: "legacy-link", content: "https://rust-lang.org/learn", kind: "text", favorite: 0, tags: "", copy_count: 2, created_at: 150, last_seen_at: 400, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Browser" },
        LegacyRow { id: "legacy-image", content: "", kind: "attachment", favorite: 0, tags: "", copy_count: 1, created_at: 160, last_seen_at: 300, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: Some("images/abc.png"), app_name: "Preview" },
        LegacyRow { id: "legacy-file", content: "", kind: "attachment", favorite: 0, tags: "", copy_count: 1, created_at: 170, last_seen_at: 200, deleted_at: None, title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Finder" },
        LegacyRow { id: "legacy-deleted", content: "应当跳过的已删内容", kind: "text", favorite: 0, tags: "", copy_count: 1, created_at: 180, last_seen_at: 1000, deleted_at: Some(123), title: "", url: None, note: "", is_sensitive: 0, image_file: None, app_name: "Ghost" },
    ];
    for row in &rows { insert_legacy(&conn, row); }
    rows.len() - 1
}

#[test]
fn native_import_is_readonly_and_idempotent() {
    let dir = TempDir::new("import");
    let legacy = dir.path().join("clipforge.sqlite");
    let native = dir.path().join("native/clips.db");
    assert_eq!(create_legacy(&legacy), 8);
    let before_bytes = fs::read(&legacy).unwrap();
    let before_mtime = fs::metadata(&legacy).unwrap().modified().unwrap();

    let report = init_and_import(&native, Some(&legacy)).unwrap();
    assert_eq!((report.imported, report.total, report.favorites), (8, 8, 1));
    assert!(!report.already_imported);
    assert_eq!(fs::read(&legacy).unwrap(), before_bytes, "老库字节不得被修改");
    assert_eq!(fs::metadata(&legacy).unwrap().modified().unwrap(), before_mtime, "老库 mtime 不得被修改");

    let again = init_and_import(&native, Some(&legacy)).unwrap();
    assert_eq!((again.imported, again.total, again.favorites), (0, 8, 1));
    assert!(again.already_imported);

    let (total, clips) = list_clips(&native, "", None, false, 50, 0).unwrap();
    assert_eq!(total, 8);
    let ids: Vec<&str> = clips.iter().map(|c| c.id.as_str()).collect();
    assert_eq!(ids[0], "legacy-cn");
    assert!(ids.contains(&"legacy-code") && !ids.contains(&"legacy-deleted"));
    let by_id = |id: &str| clips.iter().find(|c| c.id == id).unwrap();
    assert_eq!(by_id("legacy-cn").kind, "TEXT");
    assert!(by_id("legacy-cn").favorite);
    assert_eq!(by_id("legacy-cn").tags, vec!["收藏"]);
    assert_eq!(by_id("legacy-cn").note, "备注");
    assert_eq!(by_id("legacy-code").kind, "CODE");
    assert_eq!(by_id("legacy-code").tags, vec!["work", "代码"]);
    assert_eq!(by_id("legacy-json").kind, "JSON");
    assert!(by_id("legacy-json").is_sensitive);
    assert_eq!(by_id("legacy-json").title, "配置");
    assert_eq!(by_id("legacy-md").kind, "MD");
    assert_eq!(by_id("legacy-table").kind, "TABLE");
    assert_eq!(by_id("legacy-link").kind, "LINK");
    assert_eq!(by_id("legacy-link").url.as_deref(), Some("https://rust-lang.org/learn"));
    assert_eq!(by_id("legacy-image").kind, "IMAGE");
    assert_eq!(by_id("legacy-image").title, "abc.png");
    assert_eq!(by_id("legacy-file").kind, "FILE");
    assert_eq!(by_id("legacy-file").title, "附件");

    let (_, tagged) = list_clips(&native, "#代码 fetch", None, false, 20, 0).unwrap();
    assert_eq!(tagged.len(), 1);
    assert_eq!(tagged[0].id, "legacy-code");
    let (_, cjk) = list_clips(&native, "贴", None, false, 20, 0).unwrap();
    assert_eq!(cjk.len(), 1);
    assert_eq!(cjk[0].id, "legacy-cn");
    let (_, sub) = list_clips(&native, "lang", None, false, 20, 0).unwrap();
    assert!(sub.iter().any(|c| c.id == "legacy-link"));
    let (_, app) = list_clips(&native, "Safari", None, false, 20, 0).unwrap();
    assert_eq!(app[0].id, "legacy-cn");
    let (_, fav) = list_clips(&native, "", None, true, 20, 0).unwrap();
    assert_eq!(fav.len(), 1);
    let (paged_total, paged) = list_clips(&native, "", None, false, 2, 1).unwrap();
    assert_eq!((paged_total, paged.len()), (8, 2));
}

#[test]
fn native_upsert_tags_content_delete() {
    let dir = TempDir::new("crud");
    let legacy = dir.path().join("legacy.sqlite");
    let native = dir.path().join("native.db");
    create_legacy(&legacy);
    init_and_import(&native, Some(&legacy)).unwrap();

    let req = UpsertClip { content: "新的待办 https://example.org/a".into(), app_name: Some("Notes".into()), ..Default::default() };
    let (clip, inserted) = upsert_clip(&native, req.clone()).unwrap();
    assert!(inserted);
    assert_eq!(clip.kind, "LINK");
    assert_eq!(clip.copy_count, 1);
    assert_eq!(clip.app_name, "Notes");
    assert_eq!(clip.title, "新的待办 https://example.org/a");
    assert!(clip.tags.contains(&"链接".to_string()));
    std::thread::sleep(Duration::from_millis(5));
    let (again, inserted2) = upsert_clip(&native, req).unwrap();
    assert!(!inserted2);
    assert_eq!(again.id, clip.id);
    assert_eq!(again.copy_count, 2);
    assert!(again.last_seen_at > clip.last_seen_at);
    assert_eq!(list_clips(&native, "", None, false, 100, 0).unwrap().0, 9);

    set_tags(&native, &clip.id, &["#重要".into(), "重要".into(), "工作".into()]).unwrap();
    let (_, tagged) = list_clips(&native, "", Some("重要"), false, 20, 0).unwrap();
    assert_eq!(tagged.len(), 1);
    assert_eq!(tagged[0].tags, vec!["重要", "工作"]);
    let (_, fts_tag) = list_clips(&native, "重要", None, false, 20, 0).unwrap();
    assert!(fts_tag.iter().any(|c| c.id == clip.id));

    let updated = update_content(&native, &clip.id, "更新后的正文 unique-token-xyz").unwrap();
    assert_eq!(updated.title, "更新后的正文 unique-token-xyz");
    let (_, hits) = list_clips(&native, "unique-token-xyz", None, false, 20, 0).unwrap();
    assert!(hits.iter().any(|c| c.id == clip.id));
    let (_, old) = list_clips(&native, "新的待办", None, false, 20, 0).unwrap();
    assert!(!old.iter().any(|c| c.id == clip.id));

    set_favorite(&native, &clip.id, true).unwrap();
    let protected = delete_clip(&native, &clip.id).unwrap();
    assert!(!protected.deleted);
    assert_eq!(protected.reason, "收藏条目受保护");
    let favorite_protected = delete_clip(&native, "legacy-cn").unwrap();
    assert!(!favorite_protected.deleted);
    assert_eq!(favorite_protected.reason, "收藏条目受保护");
    set_favorite(&native, &clip.id, false).unwrap();
    let deleted = delete_clip(&native, &clip.id).unwrap();
    assert!(deleted.deleted);
    assert!(deleted.reason.is_empty());
    assert_eq!(list_clips(&native, "", None, false, 100, 0).unwrap().0, 8);
    assert!(!delete_clip(&native, "missing").unwrap().deleted);
}

#[test]
fn normalization_helpers_cover_edges() {
    assert_ne!(compute_hash("abc"), compute_hash("abd"));
    assert!(compute_hash("abc").contains(':'));
    assert_eq!(extract_url("看 (https://example.com/a), 好"), Some("https://example.com/a".into()));
    assert_eq!(extract_url("没有链接"), None);
    assert_eq!(normalize_kind("markdown", "x", None), "MD");
    assert_eq!(normalize_kind("attachment", "", None), "FILE");
    assert_eq!(normalize_kind("text", "https://a.com", None), "LINK");
    assert_eq!(normalize_kind("text", "fn run() {\n  return 1;\n}", None), "CODE");
    assert_eq!(normalize_kind("text", "普通中文段落", None), "TEXT");
    let long = "x".repeat(120);
    assert_eq!(derive_title("", &long, "TEXT", None).chars().count(), 80);
    assert_eq!(derive_title("", "", "IMAGE", Some("/tmp/pic.jpg")), "pic.jpg");
    assert_eq!(derive_title("", "", "IMAGE", None), "图片");
    assert_eq!(derive_title("", "", "FILE", None), "附件");
    assert_eq!(auto_tags("CODE", true, "work,#code,work"), vec!["work", "code", "代码", "收藏"]);
}

#[test]
fn native_list_paging_returns_exact_total_without_overlap() {
    let dir = TempDir::new("paging");
    let legacy = dir.path().join("legacy.sqlite");
    let native = dir.path().join("native.db");
    create_legacy(&legacy);
    init_and_import(&native, Some(&legacy)).unwrap();

    let (all_total, all) = list_clips(&native, "", None, false, 100, 0).unwrap();
    assert_eq!(all_total, 8);
    let expected: Vec<String> = all.iter().take(6).map(|clip| clip.id.clone()).collect();
    let mut seen = HashSet::new();
    let mut ordered = Vec::new();
    for offset in [0, 2, 4] {
        let (total, page) = list_clips(&native, "", None, false, 2, offset).unwrap();
        assert_eq!(total, 8, "每页 total 都必须精确返回全库命中数");
        assert_eq!(page.len(), 2);
        for clip in page {
            assert!(seen.insert(clip.id.clone()), "分页结果不得重叠");
            ordered.push(clip.id);
        }
    }
    assert_eq!(ordered, expected);
}

#[test]
fn native_search_prioritizes_favorite_and_ranks_title_prefix_before_content() {
    let dir = TempDir::new("ranking");
    let native = dir.path().join("native.db");
    let make = |title: &str, content: &str, app: &str| {
        let (clip, _) = upsert_clip(&native, UpsertClip {
            content: content.into(),
            title: Some(title.into()),
            app_name: Some(app.into()),
            ..Default::default()
        }).unwrap();
        clip.id
    };
    let fav = make("普通收藏标题", "正文包含 needle 的收藏", "Notes");
    let title_prefix = make("needle 前缀标题", "普通正文一", "Notes");
    let title_contains = make("包含 needle 的标题", "普通正文二", "Notes");
    let app_match = make("普通应用标题", "普通正文三", "needleApp");
    let content_match = make("普通正文标题", "正文包含 needle 的普通条目", "Notes");
    set_favorite(&native, &fav, true).unwrap();

    let (total, clips) = list_clips_with_options(&native, ListOptions {
        query: "needle".into(), priority_favorite: true, limit: 20, ..Default::default()
    }).unwrap();
    assert_eq!(total, 5, "全局搜索不得丢失非收藏匹配");
    let ids: Vec<&str> = clips.iter().map(|clip| clip.id.as_str()).collect();
    assert_eq!(ids, vec![
        fav.as_str(), title_prefix.as_str(), title_contains.as_str(), app_match.as_str(), content_match.as_str()
    ]);
    assert!(clips[0].in_priority_group);
    assert!(!clips[1].in_priority_group);

    let (_, by_id) = list_clips_with_options(&native, ListOptions {
        query: "needle".into(), priority_ids: vec![content_match.clone()], limit: 20, ..Default::default()
    }).unwrap();
    assert_eq!(by_id.len(), 5);
    assert_eq!(by_id[0].id, content_match);
    assert!(by_id[0].in_priority_group);

    set_group(&native, &content_match, Some("work")).unwrap();
    let (group_total, group_clips) = list_clips_with_options(&native, ListOptions {
        group_id: Some("work".into()), limit: 20, ..Default::default()
    }).unwrap();
    assert_eq!((group_total, group_clips.len()), (1, 1));
    assert_eq!(group_clips[0].id, content_match);
    assert_eq!(group_clips[0].group_id.as_deref(), Some("work"));

    let (_, prioritized) = list_clips_with_options(&native, ListOptions {
        query: "needle".into(), priority_group_id: Some("work".into()), limit: 20, ..Default::default()
    }).unwrap();
    assert_eq!(prioritized.len(), 5);
    assert_eq!(prioritized[0].id, content_match);
    assert!(prioritized[0].in_priority_group);
}

fn take_c(ptr: *mut c_char) -> Value {
    unsafe {
        let text = CStr::from_ptr(ptr).to_str().unwrap().to_string();
        clipforge_core_string_free(ptr);
        serde_json::from_str(&text).unwrap()
    }
}
fn c_call(func: extern "C" fn(*const c_char) -> *mut c_char, input: &str) -> Value {
    let text = CString::new(input).unwrap();
    take_c(func(text.as_ptr()))
}
fn c_json(func: extern "C" fn(*const c_char) -> *mut c_char, value: Value) -> Value {
    c_call(func, &value.to_string())
}

#[test]
fn clips_ffi_endpoints_and_bad_input_safety() {
    let funcs: [extern "C" fn(*const c_char) -> *mut c_char; 8] = [
        clipforge_core_clips_init, clipforge_core_clips_list, clipforge_core_clips_upsert,
        clipforge_core_clips_set_favorite, clipforge_core_clips_set_tags,
        clipforge_core_clips_update_content, clipforge_core_clips_delete, clipforge_core_clips_set_group,
    ];
    for func in funcs {
        assert_eq!(take_c(func(std::ptr::null()))["ok"], false);
        assert_eq!(c_call(func, "{not json")["ok"], false);
        assert_eq!(c_call(func, "null")["ok"], false);
    }

    let dir = TempDir::new("ffi");
    let legacy = dir.path().join("legacy.sqlite");
    let native = dir.path().join("native.db");
    create_legacy(&legacy);
    let db = native.to_string_lossy().to_string();
    let legacy_path = legacy.to_string_lossy().to_string();
    let init = c_json(clipforge_core_clips_init, json!({"dbPath": db, "legacyPath": legacy_path}));
    assert_eq!(init["ok"], true);
    assert_eq!((init["imported"].as_u64(), init["total"].as_u64(), init["favorites"].as_u64()), (Some(8), Some(8), Some(1)));
    assert_eq!(init["alreadyImported"], false);

    let list = c_json(clipforge_core_clips_list, json!({"dbPath": db, "query": "#代码 fetch"}));
    assert_eq!(list["ok"], true);
    assert_eq!(list["total"], 1);
    assert_eq!(list["clips"][0]["id"], "legacy-code");

    let upsert = c_json(clipforge_core_clips_upsert, json!({"dbPath": db, "content": "FFI 新条目 hello world", "tags": "ffi, 测试"}));
    assert_eq!(upsert["ok"], true);
    assert_eq!(upsert["inserted"], true);
    let id = upsert["clip"]["id"].as_str().unwrap().to_string();
    let upsert2 = c_json(clipforge_core_clips_upsert, json!({"dbPath": db, "content": "FFI 新条目 hello world"}));
    assert_eq!(upsert2["inserted"], false);
    assert_eq!(upsert2["clip"]["copyCount"], 2);

    assert_eq!(c_json(clipforge_core_clips_set_favorite, json!({"dbPath": db, "id": id, "favorite": true}))["ok"], true);
    let blocked = c_json(clipforge_core_clips_delete, json!({"dbPath": db, "id": id}));
    assert_eq!(blocked["deleted"], false);
    assert_eq!(blocked["reason"], "收藏条目受保护");
    assert_eq!(c_json(clipforge_core_clips_set_favorite, json!({"dbPath": db, "id": id, "favorite": false}))["ok"], true);
    assert_eq!(c_json(clipforge_core_clips_set_tags, json!({"dbPath": db, "id": id, "tags": ["ffi", "测试", "ffi"]}))["ok"], true);
    assert_eq!(c_json(clipforge_core_clips_update_content, json!({"dbPath": db, "id": id, "content": "FFI 更新后的正文"}))["ok"], true);
    let after = c_json(clipforge_core_clips_list, json!({"dbPath": db, "query": "更新后的正文"}));
    assert!(after["clips"].as_array().unwrap().iter().any(|clip| clip["id"].as_str() == Some(id.as_str())));
    let prioritized = c_json(clipforge_core_clips_list, json!({"dbPath": db, "query": "FFI", "priorityFavorite": true}));
    assert_eq!(prioritized["ok"], true);
    assert_eq!(c_json(clipforge_core_clips_set_group, json!({"dbPath": db, "id": id, "groupId": "work"}))["ok"], true);
    let grouped = c_json(clipforge_core_clips_list, json!({"dbPath": db, "groupId": "work"}));
    assert_eq!(grouped["total"], 1);
    assert_eq!(grouped["clips"][0]["groupId"], "work");
    let deleted = c_json(clipforge_core_clips_delete, json!({"dbPath": db, "id": id}));
    assert_eq!(deleted["deleted"], true);
    assert_eq!(deleted["reason"], "");
}
