//! 原生存储对齐与 MCP 剪贴板工具集成测试：可选列迁移、回收站/保留上限、导入导出、
//! 每日备份轮转、8 个 `clipf.*` MCP 工具闭环与 7 个新 FFI 的空指针/非法输入安全。
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use clipforge_core::ffi::clipforge_core_string_free;
use clipforge_core::ffi_clips_extra::*;
use clipforge_core::mcp_registry::{handle_mcp_request, tool_specs};
use clipforge_core::native_store::*;
use clipforge_core::native_store_extra::*;
use rusqlite::Connection;
use serde_json::{json, Value};

struct TempDir(PathBuf);
impl TempDir {
    fn new(tag: &str) -> Self {
        let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let path = std::env::temp_dir().join(format!("clipforge-parity-{tag}-{}-{nanos}", std::process::id()));
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }
    fn path(&self) -> &Path { &self.0 }
}
impl Drop for TempDir {
    fn drop(&mut self) { let _ = fs::remove_dir_all(&self.0); }
}

fn insert(db: &Path, content: &str) -> String {
    upsert_clip(db, UpsertClip { content: content.into(), ..Default::default() }).unwrap().0.id
}

#[test]
fn extra_columns_migrate_and_roundtrip() {
    let dir = TempDir::new("migrate");
    let db = dir.path().join("clips.db");
    {
        let conn = Connection::open(&db).unwrap();
        conn.execute_batch(
            "CREATE TABLE clips (id TEXT PRIMARY KEY, content TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, title TEXT NOT NULL, app_name TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '[]', favorite INTEGER NOT NULL DEFAULT 0, copy_count INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL, url TEXT, note TEXT NOT NULL DEFAULT '', is_sensitive INTEGER NOT NULL DEFAULT 0, image_file TEXT, group_id TEXT, deleted_at INTEGER);
             INSERT INTO clips (id, content, content_hash, kind, title, app_name, created_at, last_seen_at) VALUES ('old-1','老数据','hash-old','TEXT','老数据','App',1,1);",
        ).unwrap();
    }
    let req = UpsertClip {
        content: "富文本正文".into(),
        html: Some("<b>富文本</b>".into()),
        rtf: Some("{\\rtf1 富文本}".into()),
        file_paths: vec!["/tmp/a.txt".into(), "/tmp/b.txt".into(), "/tmp/a.txt".into()],
        note: Some("备注".into()),
        source_bundle_id: Some("com.example.app".into()),
        ..Default::default()
    };
    let (clip, inserted) = upsert_clip(&db, req).unwrap();
    assert!(inserted);
    assert_eq!(clip.html.as_deref(), Some("<b>富文本</b>"));
    assert_eq!(clip.rtf.as_deref(), Some("{\\rtf1 富文本}"));
    assert_eq!(clip.file_paths, vec!["/tmp/a.txt".to_string(), "/tmp/b.txt".to_string()]);

    let conn = Connection::open(&db).unwrap();
    let cols: Vec<String> = conn.prepare("PRAGMA table_info(clips)").unwrap()
        .query_map([], |row| row.get::<_, String>(1)).unwrap()
        .map(Result::unwrap).collect();
    for col in ["html", "rtf", "file_paths", "mime_types"] {
        assert!(cols.iter().any(|name| name == col), "缺少迁移列 {col}");
    }
    drop(conn);

    let (total, clips) = list_clips(&db, "", None, false, 10, 0).unwrap();
    assert_eq!(total, 2);
    let found = clips.iter().find(|item| item.id == clip.id).unwrap();
    assert_eq!(found.html, clip.html);
    assert_eq!(found.rtf, clip.rtf);
    assert_eq!(found.file_paths, clip.file_paths);
    let old = clips.iter().find(|item| item.id == "old-1").unwrap();
    assert_eq!((old.html.as_deref(), old.file_paths.len()), (None, 0));

    let (updated, again) = upsert_clip(&db, UpsertClip {
        content: "富文本正文".into(), html: Some("<i>更新</i>".into()), ..Default::default()
    }).unwrap();
    assert!(!again);
    assert_eq!(updated.html.as_deref(), Some("<i>更新</i>"));
    assert_eq!(updated.rtf.as_deref(), Some("{\\rtf1 富文本}"));
}

#[test]
fn trash_overflow_restore_empty_and_retention() {
    let dir = TempDir::new("trash");
    let db = dir.path().join("clips.db");
    let ids: Vec<String> = (1..=5).map(|n| insert(&db, &format!("内容 {n}"))).collect();
    set_favorite(&db, &ids[0], true).unwrap();
    {
        let conn = Connection::open(&db).unwrap();
        for (index, id) in ids.iter().enumerate() {
            conn.execute("UPDATE clips SET last_seen_at = ?1 WHERE id = ?2", rusqlite::params![(index as i64 + 1) * 10, id]).unwrap();
        }
    }
    let report = cleanup_overflow_and_expired(&db, 3, 30).unwrap();
    assert_eq!((report.soft_deleted, report.hard_deleted), (2, 0), "超额只软删最旧非收藏条");
    let (trash_total, trash) = list_trash(&db, 10, 0).unwrap();
    assert_eq!(trash_total, 2);
    let trashed: Vec<&str> = trash.iter().map(|clip| clip.id.as_str()).collect();
    assert!(trashed.contains(&ids[1].as_str()) && trashed.contains(&ids[2].as_str()));
    let (active_total, active) = list_clips(&db, "", None, false, 10, 0).unwrap();
    assert_eq!(active_total, 3);
    assert!(active.iter().any(|clip| clip.id == ids[0] && clip.favorite), "收藏条永久豁免");

    assert!(restore_clip(&db, &ids[1]).unwrap());
    assert!(!restore_clip(&db, &ids[1]).unwrap(), "重复恢复应返回 false");
    assert_eq!(list_clips(&db, "", None, false, 10, 0).unwrap().0, 4);
    assert_eq!(list_trash(&db, 10, 0).unwrap().0, 1);

    let now = now_ms();
    {
        let conn = Connection::open(&db).unwrap();
        conn.execute("UPDATE clips SET deleted_at = ?1 WHERE id = ?2", rusqlite::params![now - 31 * 86_400_000, ids[2]]).unwrap();
    }
    let favorite_in_trash = insert(&db, "收藏但已删");
    {
        let conn = Connection::open(&db).unwrap();
        conn.execute("UPDATE clips SET favorite = 1, deleted_at = ?1 WHERE id = ?2", rusqlite::params![now - 40 * 86_400_000, favorite_in_trash]).unwrap();
    }
    let report = cleanup_overflow_and_expired(&db, 100, 30).unwrap();
    assert_eq!((report.soft_deleted, report.hard_deleted), (0, 1), "仅过期非收藏条硬删");
    let (trash_total, trash) = list_trash(&db, 10, 0).unwrap();
    assert_eq!(trash_total, 1);
    assert_eq!(trash[0].id, favorite_in_trash, "回收站中的收藏条也豁免");
    assert_eq!(empty_trash(&db).unwrap(), 0, "收藏条不被清空");
    Connection::open(&db).unwrap()
        .execute("UPDATE clips SET favorite = 0 WHERE id = ?1", rusqlite::params![favorite_in_trash]).unwrap();
    assert_eq!(empty_trash(&db).unwrap(), 1);
    assert_eq!(list_trash(&db, 10, 0).unwrap().0, 0);
}

#[test]
fn export_import_idempotent_and_backup_rotation() {
    let dir = TempDir::new("backup");
    let db = dir.path().join("clips.db");
    let fav = insert(&db, "收藏条目");
    set_favorite(&db, &fav, true).unwrap();
    let rich = upsert_clip(&db, UpsertClip {
        content: "富文本条目".into(), html: Some("<p>富</p>".into()),
        rtf: Some("{\\rtf1 富}".into()), file_paths: vec!["/tmp/x".into()], note: Some("n".into()),
        ..Default::default()
    }).unwrap().0.id;
    insert(&db, "普通条目");
    let deleted = insert(&db, "回收站条目");
    assert!(delete_clip(&db, &deleted).unwrap().deleted);

    let exported = export_clips_json(&db, None).unwrap();
    let parsed: Value = serde_json::from_str(&exported).unwrap();
    assert_eq!(parsed.as_array().unwrap().len(), 3, "导出只含未删除条目");
    let export_path = dir.path().join("out/export.json");
    let exported_file = export_clips_json(&db, Some(&export_path)).unwrap();
    assert_eq!(fs::read_to_string(&export_path).unwrap(), exported_file);

    let db2 = dir.path().join("imported/clips.db");
    let first = import_clips_json(&db2, &exported).unwrap();
    assert_eq!((first.imported, first.skipped), (3, 0));
    let second = import_clips_json(&db2, &exported).unwrap();
    assert_eq!((second.imported, second.skipped), (0, 3), "重复导入幂等跳过");
    let (total, clips) = list_clips(&db2, "", None, false, 10, 0).unwrap();
    assert_eq!(total, 3);
    let imported_rich = clips.iter().find(|clip| clip.id == rich).unwrap();
    assert_eq!(imported_rich.html.as_deref(), Some("<p>富</p>"));
    assert_eq!(imported_rich.rtf.as_deref(), Some("{\\rtf1 富}"));
    assert_eq!(imported_rich.file_paths, vec!["/tmp/x".to_string()]);
    assert!(clips.iter().any(|clip| clip.id == fav && clip.favorite));

    let backup_dir = dir.path().join("backups");
    fs::create_dir_all(&backup_dir).unwrap();
    for day in 1..=9 {
        fs::write(backup_dir.join(format!("clips-2026-01-{day:02}.db")), b"old").unwrap();
    }
    let report = backup_native_db(&db, &backup_dir, 7).unwrap();
    assert_eq!((report.kept, report.pruned), (7, 3), "只保留最新 7 份");
    assert!(Path::new(&report.path).is_file());
    assert!(!backup_dir.join("clips-2026-01-01.db").exists());
    assert!(!backup_dir.join("clips-2026-01-02.db").exists());
    assert!(!backup_dir.join("clips-2026-01-03.db").exists());
    assert!(backup_dir.join("clips-2026-01-09.db").exists());
    let count = fs::read_dir(&backup_dir).unwrap().filter_map(Result::ok).filter(|e| {
        let name = e.file_name().to_string_lossy().to_string();
        name.starts_with("clips-") && name.ends_with(".db")
    }).count();
    assert_eq!(count, 7);
    let conn = Connection::open(&report.path).unwrap();
    let active: i64 = conn.query_row("SELECT COUNT(*) FROM clips WHERE deleted_at IS NULL", [], |row| row.get(0)).unwrap();
    assert_eq!(active, 3);
    drop(conn);
    let again = backup_native_db(&db, &backup_dir, 7).unwrap();
    assert_eq!((again.kept, again.pruned), (7, 0), "同日重复备份覆盖且不再清理");
}

fn mcp_call(config: &Path, id: i64, name: &str, args: Value) -> Value {
    let response = handle_mcp_request(config, &json!({
        "jsonrpc": "2.0", "id": id, "method": "tools/call",
        "params": {"name": name, "arguments": args}
    })).expect("MCP 响应");
    let result = &response["result"];
    assert_eq!(result["isError"], false, "{name}: {result}");
    serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
}

fn mcp_error(config: &Path, id: i64, name: &str, args: Value) -> Value {
    let response = handle_mcp_request(config, &json!({
        "jsonrpc": "2.0", "id": id, "method": "tools/call",
        "params": {"name": name, "arguments": args}
    })).expect("MCP 响应");
    let result = &response["result"];
    assert_eq!(result["isError"], true, "{name} 应返回错误: {result}");
    serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
}

#[test]
fn mcp_clipf_tools_full_loop_and_tool_count() {
    std::env::remove_var("CLIPFORGE_NATIVE_DB");
    let dir = TempDir::new("mcp");
    let config = dir.path().join("app-config.json");
    let specs = tool_specs();
    assert_eq!(specs.len(), 38, "18 个原有工具 + 8 个 clipf 工具 + 5 个平台工具 + 7 个 hosts 工具");
    let names: Vec<&str> = specs.iter().map(|spec| spec.name.as_str()).collect();
    let mut unique = names.clone();
    unique.sort();
    unique.dedup();
    assert_eq!(names, unique, "tool_specs 必须字典序排序且无重复");
    for tool in ["clipf.list", "clipf.search", "clipf.get", "clipf.capture",
                 "clipf.update", "clipf.delete", "clipf.copy", "clipf.merge"] {
        assert!(names.contains(&tool), "缺少工具 {tool}");
    }
    let listed = handle_mcp_request(&config, &json!({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})).unwrap();
    let listed_names: Vec<&str> = listed["result"]["tools"].as_array().unwrap()
        .iter().map(|tool| tool["name"].as_str().unwrap()).collect();
    assert_eq!(listed_names, names);

    let captured = mcp_call(&config, 2, "clipf.capture", json!({
        "content": "https://example.com/alpha", "appName": "Safari", "tags": ["work"],
        "note": "first", "html": "<a>alpha</a>", "rtf": "{\\rtf1 alpha}", "filePaths": ["/tmp/a.txt"]
    }));
    assert_eq!(captured["inserted"], true);
    let id_a = captured["clip"]["id"].as_str().unwrap().to_string();
    assert_eq!(captured["clip"]["html"], "<a>alpha</a>");
    assert_eq!(captured["clip"]["rtf"], "{\\rtf1 alpha}");
    assert_eq!(captured["clip"]["filePaths"], json!(["/tmp/a.txt"]));
    assert!(dir.path().join("clips.db").is_file(), "默认与 app_config 同目录 clips.db 同源");

    let dup = mcp_call(&config, 3, "clipf.capture", json!({"content": "https://example.com/alpha"}));
    assert_eq!(dup["inserted"], false);
    assert_eq!(dup["clip"]["copyCount"], 2);
    let id_b = mcp_call(&config, 4, "clipf.capture", json!({"content": "第二条正文", "tags": ["doc"]}))["clip"]["id"]
        .as_str().unwrap().to_string();

    let all = mcp_call(&config, 5, "clipf.list", json!({}));
    assert_eq!(all["total"], 2);
    let tagged = mcp_call(&config, 6, "clipf.list", json!({"tag": "work", "limit": 10}));
    assert_eq!(tagged["total"], 1);
    assert_eq!(tagged["clips"][0]["id"], id_a.as_str());
    let searched = mcp_call(&config, 7, "clipf.search", json!({"query": "example", "priorityFavorite": true}));
    assert_eq!(searched["total"], 1);
    assert_eq!(searched["clips"][0]["id"], id_a.as_str());
    let fetched = mcp_call(&config, 8, "clipf.get", json!({"id": id_a}));
    assert_eq!(fetched["clip"]["content"], "https://example.com/alpha");

    let updated = mcp_call(&config, 9, "clipf.update", json!({
        "id": id_a, "content": "更新后的正文 https://example.com/alpha",
        "favorite": true, "tags": ["fav", "work"], "note": "updated"
    }));
    assert_eq!(updated["clip"]["favorite"], true);
    assert_eq!(updated["clip"]["note"], "updated");
    assert_eq!(updated["clip"]["content"], "更新后的正文 https://example.com/alpha");
    let tags: Vec<&str> = updated["clip"]["tags"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
    assert!(tags.contains(&"fav") && tags.contains(&"work"));

    let copied = mcp_call(&config, 10, "clipf.copy", json!({"id": id_a}));
    assert_eq!(copied["copyCount"], 3);
    assert_eq!(copied["content"], "更新后的正文 https://example.com/alpha");
    assert_eq!(copied["html"], "<a>alpha</a>");
    assert_eq!(copied["rtf"], "{\\rtf1 alpha}");

    let merged = mcp_call(&config, 11, "clipf.merge", json!({"ids": [id_a, id_b], "separator": "\n---\n"}));
    assert_eq!(merged["clip"]["content"], "更新后的正文 https://example.com/alpha\n---\n第二条正文");
    assert_eq!(mcp_call(&config, 12, "clipf.list", json!({}))["total"], 3);

    let protected = mcp_call(&config, 13, "clipf.delete", json!({"id": id_a}));
    assert_eq!(protected["deleted"], false);
    assert!(protected["reason"].as_str().unwrap().contains("收藏"));
    mcp_call(&config, 14, "clipf.update", json!({"id": id_a, "favorite": false}));
    assert_eq!(mcp_call(&config, 15, "clipf.delete", json!({"id": id_a}))["deleted"], true);
    assert_eq!(mcp_call(&config, 16, "clipf.list", json!({}))["total"], 2);
    let missing = mcp_error(&config, 17, "clipf.get", json!({"id": id_a}));
    assert_eq!(missing["ok"], false);
    assert!(missing["error"].as_str().unwrap().contains("not found"));

    let override_db = dir.path().join("override.db");
    std::env::set_var("CLIPFORGE_NATIVE_DB", &override_db);
    assert_eq!(mcp_call(&config, 18, "clipf.list", json!({}))["total"], 0, "CLIPFORGE_NATIVE_DB 覆盖库路径");
    assert!(override_db.is_file());
    std::env::remove_var("CLIPFORGE_NATIVE_DB");
}

fn ffi_json(ptr: *mut c_char) -> Value {
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    clipforge_core_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}

#[test]
fn extra_ffi_handles_null_and_invalid_json() {
    type Ffi = extern "C" fn(*const c_char) -> *mut c_char;
    let funcs: [Ffi; 7] = [
        clipforge_core_clips_trash_list, clipforge_core_clips_restore,
        clipforge_core_clips_empty_trash, clipforge_core_clips_cleanup,
        clipforge_core_clips_export_json, clipforge_core_clips_import_json,
        clipforge_core_clips_backup,
    ];
    let null: *const c_char = std::ptr::null();
    let bad = CString::new("not-json").unwrap();
    for func in funcs {
        assert_eq!(ffi_json(func(null))["ok"], false, "空指针必须安全返回 ok:false");
        assert_eq!(ffi_json(func(bad.as_ptr()))["ok"], false, "非法 JSON 必须安全返回 ok:false");
    }
    let empty_obj = CString::new("{}").unwrap();
    assert_eq!(ffi_json(clipforge_core_clips_restore(empty_obj.as_ptr()))["ok"], false);
    assert_eq!(ffi_json(clipforge_core_clips_import_json(empty_obj.as_ptr()))["ok"], false);

    let dir = TempDir::new("ffi");
    let db = dir.path().join("clips.db");
    insert(&db, "FFI 条目");
    let db_str = db.to_string_lossy().to_string();
    let call = |func: Ffi, payload: Value| -> Value {
        let text = CString::new(payload.to_string()).unwrap();
        ffi_json(func(text.as_ptr()))
    };
    let listed = call(clipforge_core_clips_trash_list, json!({"dbPath": db_str}));
    assert_eq!((listed["ok"].as_bool(), listed["total"].as_u64()), (Some(true), Some(0)));
    let exported = call(clipforge_core_clips_export_json, json!({"dbPath": db_str}));
    assert_eq!((exported["ok"].as_bool(), exported["count"].as_u64()), (Some(true), Some(1)));
    let imported = call(clipforge_core_clips_import_json, json!({"dbPath": db_str, "json": exported["json"]}));
    assert_eq!((imported["imported"].as_u64(), imported["skipped"].as_u64()), (Some(0), Some(1)));
    let backup_dir = dir.path().join("bk");
    let backup = call(clipforge_core_clips_backup, json!({"dbPath": db_str, "backupDir": backup_dir}));
    assert_eq!((backup["ok"].as_bool(), backup["kept"].as_u64()), (Some(true), Some(1)));
}
