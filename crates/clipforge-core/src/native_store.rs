//! 精简原生 SQLite 存储：全新 `clips` 表 + FTS5 索引，并提供一次性只读导入老版 ClipForge 数据库
//! （老库全程 `SQLITE_OPEN_READ_ONLY`，绝不写文件或触发 WAL checkpoint）。
use std::collections::HashSet;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};
use rusqlite::types::{Value as SqlValue, ValueRef};
use rusqlite::{params, params_from_iter, Connection, OpenFlags, OptionalExtension, Row, Transaction};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value as JsonValue;
use crate::store::split_cjk_chars;
/// 写入或去重更新剪贴板条目的请求（缺省字段由 `upsert_clip` 自动归一化）。
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpsertClip {
    #[serde(default)] pub content: String,
    #[serde(default)] pub kind: Option<String>, #[serde(default)] pub title: Option<String>,
    #[serde(default)] pub app_name: Option<String>, #[serde(default)] pub url: Option<String>,
    #[serde(default)] pub note: Option<String>, #[serde(default)] pub is_sensitive: Option<bool>,
    #[serde(default)] pub image_file: Option<String>,
    #[serde(default, deserialize_with = "de_tags")] pub tags: Vec<String>,
}
/// 精简剪贴板条目（序列化统一 camelCase，供 Swift FFI 直接消费）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeClip {
    pub id: String, pub content: String, pub kind: String, pub title: String, pub app_name: String, pub tags: Vec<String>,
    pub favorite: bool, pub copy_count: i64, pub created_at: i64, pub last_seen_at: i64, pub url: Option<String>,
    pub note: String, pub is_sensitive: bool, pub image_file: Option<String>,
}
/// 初始化 + 一次性迁移的报告。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InitReport { pub imported: usize, pub total: usize, pub favorites: usize, pub already_imported: bool }
/// 删除结果：收藏条目受保护，返回 `deleted=false` 与中文原因。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeleteOutcome { pub deleted: bool, pub reason: String }
const SCHEMA_SQL: &str = "
CREATE TABLE IF NOT EXISTS clips (id TEXT PRIMARY KEY, content TEXT NOT NULL, content_hash TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, title TEXT NOT NULL, app_name TEXT NOT NULL, tags TEXT NOT NULL DEFAULT '[]', favorite INTEGER NOT NULL DEFAULT 0, copy_count INTEGER NOT NULL DEFAULT 1, created_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL, url TEXT, note TEXT NOT NULL DEFAULT '', is_sensitive INTEGER NOT NULL DEFAULT 0, image_file TEXT, deleted_at INTEGER);
CREATE INDEX IF NOT EXISTS idx_nclips_recent ON clips(deleted_at, last_seen_at DESC);
CREATE INDEX IF NOT EXISTS idx_nclips_fav ON clips(favorite DESC, last_seen_at DESC);
CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(id UNINDEXED, content, title, app_name, tags, note);
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
";
const CLIP_COLS: &str = "id, content, kind, title, app_name, tags, favorite, copy_count, created_at, last_seen_at, url, note, is_sensitive, image_file";
const MAX_FTS_CONTENT: usize = 16_384;
const MAX_FTS_META: usize = 4_096;
fn sql_err(error: rusqlite::Error) -> String { error.to_string() }
/// 解析标签输入：兼容数组、逗号/空格分隔字符串与缺省/`null`。
pub(crate) fn de_tags<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<String>, D::Error> {
    let split = |text: &str| text.split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace())
        .map(|tag| tag.trim().trim_start_matches('#').trim().to_string()).filter(|tag| !tag.is_empty()).collect();
    Ok(match Option::<JsonValue>::deserialize(deserializer)? {
        Some(JsonValue::Array(items)) => items.into_iter().filter_map(|item| item.as_str().map(|s| s.trim().to_string())).filter(|tag| !tag.is_empty()).collect(),
        Some(JsonValue::String(text)) => split(&text), _ => Vec::new(),
    })
}
fn home_dir() -> PathBuf { env::var_os("HOME").filter(|value| !value.is_empty()).map(PathBuf::from).unwrap_or_else(|| PathBuf::from(".")) }
/// 默认原生库路径：尊重 `CLIPFORGE_NATIVE_DB`，否则 `~/Library/Application Support/ClipForgeNative/clips.db`。
pub fn default_native_db_path() -> PathBuf {
    if let Some(path) = env::var_os("CLIPFORGE_NATIVE_DB").filter(|value| !value.is_empty()) { return PathBuf::from(path); }
    home_dir().join("Library/Application Support/ClipForgeNative/clips.db")
}
/// 默认老版库路径：`~/Library/Application Support/ClipForge/clipforge.sqlite`。
pub fn default_legacy_db_path() -> PathBuf {
    home_dir().join("Library/Application Support/ClipForge/clipforge.sqlite")
}
/// 当前毫秒时间戳。
pub fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}
fn fnv1a(bytes: &[u8], seed: u64) -> u64 {
    let mut hash = seed;
    for byte in bytes { hash ^= u64::from(*byte); hash = hash.wrapping_mul(0x100000001b3); }
    hash
}
/// 内容哈希：双 FNV-1a 64 位（32 位十六进制）+ 字节长度，零依赖防碰撞。
pub fn compute_hash(content: &str) -> String {
    let bytes = content.as_bytes();
    let first = fnv1a(bytes, 0xcbf29ce484222325);
    let second = fnv1a(bytes, 0x84222325cbf29ce4 ^ (bytes.len() as u64).wrapping_mul(0x9e3779b97f4a7c15));
    format!("{first:016x}{second:016x}:{}", bytes.len())
}
/// 从文本提取首个 http(s) 链接并去掉尾部标点。
pub fn extract_url(content: &str) -> Option<String> {
    content.split_whitespace().find_map(|token| {
        let start = token.find("http://").or_else(|| token.find("https://"))?;
        let candidate = token[start..].trim_end_matches(|ch: char| ").,;!?，。；：）】》'\"`".contains(ch));
        ((candidate.starts_with("http://") || candidate.starts_with("https://")) && candidate.len() > "https://".len()).then(|| candidate.to_string())
    })
}
fn looks_like_code(content: &str) -> bool {
    let text = content.trim();
    if text.is_empty() { return false; }
    if text.starts_with("#!/") { return true; }
    let signals = ["fn ", "func ", "def ", "class ", "function ", "const ", "import ", "impl ", "struct ", "enum ", "#include", "=>", "::", "pub fn", "console.", "SELECT "];
    let hits = signals.iter().filter(|signal| text.contains(**signal)).count();
    let braces = text.contains('{') || text.contains('}');
    let semicolon = text.lines().any(|line| line.trim_end().ends_with(';'));
    hits >= 2 || (hits >= 1 && (braces || semicolon || text.contains(":\n"))) || (braces && semicolon)
}
/// 内容类型归一化：`attachment`/`image`→IMAGE/FILE，`json`→JSON，`markdown`→MD，
/// `table`→TABLE，短 URL→LINK，代码启发式→CODE，否则 TEXT。
pub fn normalize_kind(raw_kind: &str, content: &str, url: Option<&str>) -> String {
    match raw_kind.trim().to_ascii_lowercase().as_str() {
        "json" => return "JSON".into(), "markdown" | "md" => return "MD".into(),
        "table" | "csv" => return "TABLE".into(), "code" => return "CODE".into(),
        "image" => return "IMAGE".into(),
        "attachment" | "file" => {
            let lower = content.trim().to_ascii_lowercase();
            let image = lower.starts_with("data:image/") || [".png", ".jpg", ".jpeg", ".gif", ".webp", ".heic", ".bmp"].iter().any(|ext| lower.ends_with(ext));
            return if image { "IMAGE".into() } else { "FILE".into() };
        } _ => {}
    }
    let trimmed = content.trim();
    let short = trimmed.chars().count() <= 2048 && trimmed.split_whitespace().count() <= 2;
    let url_short = url.is_some_and(|value| !value.trim().is_empty()) && trimmed.chars().count() <= 512;
    if (extract_url(trimmed).is_some() && short) || url_short { return "LINK".into(); }
    if looks_like_code(content) { return "CODE".into(); }
    "TEXT".into()
}
fn truncate_chars(text: &str, max_chars: usize) -> String {
    if text.chars().count() <= max_chars { text.to_string() } else { text.chars().take(max_chars).collect() }
}
/// 推导标题：优先已有非空标题；否则取首个非空行截断 80 字符；空文本附件取文件名或「图片/附件」。
pub fn derive_title(title: &str, content: &str, kind: &str, image_file: Option<&str>) -> String {
    let existing = title.trim();
    if !existing.is_empty() { return truncate_chars(existing, 80); }
    let first_line = content.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or("");
    if !first_line.is_empty() { return truncate_chars(first_line, 80); }
    if let Some(file) = image_file.map(str::trim).filter(|file| !file.is_empty()) {
        let name = Path::new(file).file_name().and_then(|name| name.to_str()).filter(|name| !name.is_empty()).unwrap_or(file);
        return truncate_chars(name, 80);
    }
    match kind { "IMAGE" => "图片".into(), "FILE" => "附件".into(), _ => "空文本".into() }
}
fn push_unique(tags: &mut Vec<String>, tag: &str) {
    let cleaned = tag.trim().trim_start_matches('#').trim();
    if !cleaned.is_empty() && !tags.iter().any(|existing| existing.eq_ignore_ascii_case(cleaned)) { tags.push(cleaned.to_string()); }
}
/// 归一化标签：拆分已有标签（JSON 数组或逗号/空格分隔），去重去 #，
/// 按 kind 补中文标签（代码/链接/JSON/图片/文件/MD/表格），收藏补「收藏」。
pub fn auto_tags(kind: &str, favorite: bool, existing: &str) -> Vec<String> {
    let mut tags = Vec::new();
    let trimmed = existing.trim();
    if trimmed.starts_with('[') && trimmed.ends_with(']') {
        for tag in serde_json::from_str::<Vec<String>>(trimmed).unwrap_or_default() { push_unique(&mut tags, &tag); }
    } else {
        for tag in trimmed.split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace()) { push_unique(&mut tags, tag); }
    }
    let kind_tag = match kind { "CODE" => Some("代码"), "LINK" => Some("链接"), "JSON" => Some("JSON"), "IMAGE" => Some("图片"), "FILE" => Some("文件"), "MD" => Some("MD"), "TABLE" => Some("表格"), _ => None };
    if let Some(tag) = kind_tag { push_unique(&mut tags, tag); }
    if favorite { push_unique(&mut tags, "收藏"); }
    tags
}
fn normalize_tags(tags: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for tag in tags { push_unique(&mut out, tag); }
    out
}
fn encode_tags(tags: &[String]) -> String { serde_json::to_string(tags).unwrap_or_else(|_| "[]".to_string()) }
fn decode_tags(raw: &str) -> Vec<String> {
    let trimmed = raw.trim();
    if trimmed.starts_with('[') { if let Ok(tags) = serde_json::from_str::<Vec<String>>(trimmed) { return tags; } }
    trimmed.split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace())
        .map(|tag| tag.trim().trim_start_matches('#').trim().to_string()).filter(|tag| !tag.is_empty()).collect()
}
fn open_db(path: &Path) -> Result<Connection, String> {
    if let Some(parent) = path.parent().filter(|parent| !parent.as_os_str().is_empty()) { fs::create_dir_all(parent).map_err(|e| format!("create db dir failed: {e}"))?; }
    let conn = Connection::open(path).map_err(|e| format!("open native db failed: {e}"))?;
    conn.busy_timeout(std::time::Duration::from_millis(3000)).ok();
    conn.execute_batch(SCHEMA_SQL).map_err(|e| format!("init native schema failed: {e}"))?;
    Ok(conn)
}
fn map_clip(row: &Row<'_>) -> rusqlite::Result<NativeClip> {
    let tags: String = row.get(5)?;
    Ok(NativeClip {
        id: row.get(0)?, content: row.get(1)?, kind: row.get(2)?, title: row.get(3)?, app_name: row.get(4)?,
        tags: decode_tags(&tags), favorite: row.get::<_, i64>(6)? != 0, copy_count: row.get(7)?,
        created_at: row.get(8)?, last_seen_at: row.get(9)?, url: row.get(10)?, note: row.get(11)?,
        is_sensitive: row.get::<_, i64>(12)? != 0, image_file: row.get(13)?,
    })
}
fn get_clip(conn: &Connection, id: &str) -> Result<Option<NativeClip>, String> {
    conn.query_row(&format!("SELECT {CLIP_COLS} FROM clips WHERE id = ?1 AND deleted_at IS NULL"), params![id], map_clip)
        .optional().map_err(sql_err)
}
fn db_counts(conn: &Connection) -> Result<(usize, usize), String> {
    let total: i64 = conn.query_row("SELECT COUNT(*) FROM clips WHERE deleted_at IS NULL", [], |row| row.get(0)).map_err(sql_err)?;
    let favorites: i64 = conn.query_row("SELECT COUNT(*) FROM clips WHERE deleted_at IS NULL AND favorite = 1", [], |row| row.get(0)).map_err(sql_err)?;
    Ok((total as usize, favorites as usize))
}
fn meta_get(conn: &Connection, key: &str) -> Result<Option<String>, String> {
    conn.query_row("SELECT value FROM meta WHERE key = ?1", params![key], |row| row.get(0)).optional().map_err(sql_err)
}
fn meta_set(conn: &Connection, key: &str, value: &str) -> Result<(), String> {
    conn.execute("INSERT INTO meta(key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value", params![key, value]).map_err(sql_err)?;
    Ok(())
}
fn fts_put(conn: &Connection, clip: &NativeClip) -> Result<(), String> {
    conn.execute("DELETE FROM clips_fts WHERE id = ?1", params![clip.id]).map_err(sql_err)?;
    let content = split_cjk_chars(&truncate_chars(&clip.content, MAX_FTS_CONTENT));
    let title = split_cjk_chars(&truncate_chars(&clip.title, MAX_FTS_META));
    let app_name = split_cjk_chars(&truncate_chars(&clip.app_name, MAX_FTS_META));
    let tags = split_cjk_chars(&encode_tags(&clip.tags));
    let note = split_cjk_chars(&truncate_chars(&clip.note, MAX_FTS_META));
    conn.execute("INSERT INTO clips_fts (id, content, title, app_name, tags, note) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![clip.id, content, title, app_name, tags, note]).map_err(sql_err)?;
    Ok(())
}
fn value_to_text(row: &Row<'_>, idx: usize) -> String {
    match row.get_ref(idx) {
        Ok(ValueRef::Integer(value)) => value.to_string(), Ok(ValueRef::Real(value)) => value.to_string(),
        Ok(ValueRef::Text(bytes)) => String::from_utf8_lossy(bytes).into_owned(), _ => String::new(),
    }
}
fn value_to_i64(row: &Row<'_>, idx: usize) -> i64 {
    match row.get_ref(idx) {
        Ok(ValueRef::Integer(value)) => value, Ok(ValueRef::Real(value)) => value as i64,
        Ok(ValueRef::Text(bytes)) => String::from_utf8_lossy(bytes).trim().parse().unwrap_or(0), _ => 0,
    }
}
fn legacy_columns(conn: &Connection) -> Result<HashSet<String>, String> {
    let mut stmt = conn.prepare("PRAGMA table_info(clips)").map_err(sql_err)?;
    let rows = stmt.query_map([], |row| row.get::<_, String>(1)).map_err(sql_err)?
        .collect::<rusqlite::Result<Vec<_>>>().map_err(sql_err)?;
    Ok(rows.into_iter().map(|name| name.to_ascii_lowercase()).collect())
}
fn legacy_select_sql(cols: &HashSet<String>) -> String {
    let has = |name: &str| cols.contains(name);
    let id = if has("id") { "id" } else { "('legacy-' || rowid)" };
    let content = if has("content") { "content" } else if has("plain_text") { "plain_text" } else { "''" };
    let pick = |name: &str, expr: &'static str, fallback: &'static str| if has(name) { expr } else { fallback };
    let (kind, title) = (pick("kind", "COALESCE(kind, 'text')", "'text'"), pick("title", "COALESCE(title, '')", "''"));
    let (plain, tags) = (pick("plain_text", "COALESCE(plain_text, '')", "''"), pick("tags", "COALESCE(tags, '')", "''"));
    let (favorite, copy_count) = (pick("favorite", "COALESCE(favorite, 0)", "0"), pick("copy_count", "COALESCE(copy_count, 1)", "1"));
    let created = pick("created_at", "COALESCE(created_at, 0)", "0");
    let last_seen = if has("last_seen_at") {
        if has("created_at") { "COALESCE(last_seen_at, created_at, 0)" } else { "COALESCE(last_seen_at, 0)" }
    } else { pick("created_at", "COALESCE(created_at, 0)", "0") };
    let (url, note) = (pick("url", "url", "NULL"), pick("note", "COALESCE(note, '')", "''"));
    let (sensitive, image) = (pick("is_sensitive", "COALESCE(is_sensitive, 0)", "0"), pick("image_file", "image_file", "NULL"));
    let app = if has("source_app_name") { "COALESCE(source_app_name, '')" } else { pick("source_label", "COALESCE(source_label, '')", "''") };
    let deleted = if has("deleted_at") { " WHERE deleted_at IS NULL" } else { "" };
    let order = if has("last_seen_at") { " ORDER BY last_seen_at DESC" } else if has("created_at") { " ORDER BY created_at DESC" } else { "" };
    format!("SELECT {id}, {content}, {kind}, {title}, {plain}, {tags}, {favorite}, {copy_count}, {created}, {last_seen}, {url}, {note}, {sensitive}, {image}, {app} FROM clips{deleted}{order}")
}
fn import_legacy(tx: &Transaction<'_>, legacy: &Connection) -> Result<usize, String> {
    let cols = legacy_columns(legacy)?;
    if cols.is_empty() { return Ok(0); }
    let mut stmt = legacy.prepare(&legacy_select_sql(&cols)).map_err(sql_err)?;
    let mut rows = stmt.query([]).map_err(sql_err)?;
    let now = now_ms();
    let mut imported = 0usize;
    while let Some(row) = rows.next().map_err(sql_err)? {
        let (legacy_id, raw_content, plain_text) = (value_to_text(row, 0), value_to_text(row, 1), value_to_text(row, 4));
        let content = if raw_content.trim().is_empty() { plain_text } else { raw_content };
        let file = value_to_text(row, 13); let image_file = (!file.trim().is_empty()).then(|| file.trim().to_string());
        let (raw_kind, legacy_title, raw_tags) = (value_to_text(row, 2), value_to_text(row, 3), value_to_text(row, 5));
        let attachment = matches!(raw_kind.trim().to_ascii_lowercase().as_str(), "attachment" | "file" | "image");
        if content.trim().is_empty() && image_file.is_none() && !attachment { continue; }
        let favorite = value_to_i64(row, 6) != 0; let copy_count = value_to_i64(row, 7).max(1);
        let created_raw = value_to_i64(row, 8);
        let created_at = if created_raw > 0 { created_raw } else { now };
        let last_seen_at = value_to_i64(row, 9).max(created_at);
        let raw_url = value_to_text(row, 10).trim().to_string();
        let (note, is_sensitive, app_name) = (value_to_text(row, 11), value_to_i64(row, 12) != 0, value_to_text(row, 14));
        let hash = if content.trim().is_empty() { compute_hash(&format!("attachment:{}", image_file.as_deref().unwrap_or(&legacy_id))) } else { compute_hash(&content) };
        let url = (!raw_url.is_empty()).then_some(raw_url).or_else(|| extract_url(&content));
        let mut kind = normalize_kind(&raw_kind, &content, url.as_deref());
        if kind == "FILE" && image_file.is_some() { kind = "IMAGE".into(); }
        let (title, tags) = (derive_title(&legacy_title, &content, &kind, image_file.as_deref()), auto_tags(&kind, favorite, &raw_tags));
        let id = if legacy_id.trim().is_empty() { format!("{}-{}", now, &hash[..12.min(hash.len())]) } else { legacy_id };
        let inserted = tx.execute(
            "INSERT OR IGNORE INTO clips (id, content, content_hash, kind, title, app_name, tags, favorite, copy_count, created_at, last_seen_at, url, note, is_sensitive, image_file) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15)",
            params![id, content, hash, kind, title, app_name, encode_tags(&tags), i64::from(favorite), copy_count, created_at, last_seen_at, url, note, i64::from(is_sensitive), image_file],
        ).map_err(sql_err)?;
        if inserted > 0 {
            imported += 1;
            let clip = NativeClip { id, content, kind, title, app_name, tags, favorite, copy_count, created_at, last_seen_at, url, note, is_sensitive, image_file };
            fts_put(tx, &clip)?;
        }
    }
    Ok(imported)
}
/// 初始化原生库并一次性只读导入老版数据库；`meta` 已有 `legacy_imported_at` 时直接返回当前统计。
pub fn init_and_import(db_path: &Path, legacy_path: Option<&Path>) -> Result<InitReport, String> {
    let mut conn = open_db(db_path)?;
    let (total, favorites) = db_counts(&conn)?;
    if meta_get(&conn, "legacy_imported_at")?.is_some() {
        return Ok(InitReport { imported: 0, total, favorites, already_imported: true });
    }
    let Some(legacy_path) = legacy_path.filter(|path| path.is_file()) else {
        return Ok(InitReport { imported: 0, total, favorites, already_imported: false });
    };
    // 只读打开老库：READ_ONLY 禁止一切写入与 WAL checkpoint，不触碰生产数据。
    let legacy = Connection::open_with_flags(legacy_path, OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX)
        .map_err(|error| format!("open legacy readonly failed: {error}"))?;
    legacy.execute_batch("PRAGMA query_only = ON").ok();
    let tx = conn.transaction().map_err(sql_err)?;
    let imported = import_legacy(&tx, &legacy)?;
    meta_set(&tx, "legacy_imported_at", &now_ms().to_string())?;
    tx.commit().map_err(sql_err)?;
    drop(legacy);
    let (total, favorites) = db_counts(&conn)?;
    Ok(InitReport { imported, total, favorites, already_imported: false })
}
/// 写入或去重更新一条剪贴板记录：按 `content_hash` 去重，已存在则递增 `copy_count` 并刷新 `last_seen_at`。
pub fn upsert_clip(db_path: &Path, req: UpsertClip) -> Result<(NativeClip, bool), String> {
    let conn = open_db(db_path)?;
    let content = req.content;
    let image_file = req.image_file.map(|file| file.trim().to_string()).filter(|file| !file.is_empty());
    if content.trim().is_empty() && image_file.is_none() { return Err("content 不能为空".into()); }
    let hash = if content.trim().is_empty() { compute_hash(&format!("attachment:{}", image_file.as_deref().unwrap_or_default())) } else { compute_hash(&content) };
    let now = now_ms();
    let existing_id: Option<String> = conn.query_row("SELECT id FROM clips WHERE content_hash = ?1", params![hash], |row| row.get(0))
        .optional().map_err(sql_err)?;
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    if let Some(id) = existing_id {
        tx.execute("UPDATE clips SET last_seen_at = ?1, copy_count = copy_count + 1, deleted_at = NULL WHERE id = ?2", params![now, id]).map_err(sql_err)?;
        let clip = get_clip(&tx, &id)?.ok_or_else(|| "clip vanished during upsert".to_string())?;
        fts_put(&tx, &clip)?; tx.commit().map_err(sql_err)?;
        return Ok((clip, false));
    }
    let url = req.url.map(|value| value.trim().to_string()).filter(|value| !value.is_empty()).or_else(|| extract_url(&content));
    let (kind, app_name) = (normalize_kind(req.kind.as_deref().unwrap_or(""), &content, url.as_deref()), req.app_name.unwrap_or_default().trim().to_string());
    let (title, tags) = (derive_title(req.title.as_deref().unwrap_or(""), &content, &kind, image_file.as_deref()), auto_tags(&kind, false, &req.tags.join(",")));
    let clip = NativeClip {
        id: format!("{}-{}", now, &hash[..12.min(hash.len())]), content, kind, title, app_name, tags,
        favorite: false, copy_count: 1, created_at: now, last_seen_at: now,
        url, note: req.note.unwrap_or_default(), is_sensitive: req.is_sensitive.unwrap_or(false), image_file,
    };
    tx.execute(
        "INSERT INTO clips (id, content, content_hash, kind, title, app_name, tags, favorite, copy_count, created_at, last_seen_at, url, note, is_sensitive, image_file) VALUES (?1,?2,?3,?4,?5,?6,?7,0,?8,?9,?10,?11,?12,?13,?14)",
        params![clip.id, clip.content, hash, clip.kind, clip.title, clip.app_name, encode_tags(&clip.tags), clip.copy_count, clip.created_at, clip.last_seen_at, clip.url, clip.note, i64::from(clip.is_sensitive), clip.image_file],
    ).map_err(sql_err)?;
    fts_put(&tx, &clip)?; tx.commit().map_err(sql_err)?;
    Ok((clip, true))
}
/// 设置收藏标记；条目不存在或已删除时报错。
pub fn set_favorite(db_path: &Path, id: &str, favorite: bool) -> Result<(), String> {
    let conn = open_db(db_path)?;
    let changed = conn.execute("UPDATE clips SET favorite = ?1 WHERE id = ?2 AND deleted_at IS NULL", params![i64::from(favorite), id]).map_err(sql_err)?;
    if changed == 0 { return Err(format!("clip not found: {id}")); }
    Ok(())
}
/// 覆盖条目标签（去重去 #）并同步刷新 FTS。
pub fn set_tags(db_path: &Path, id: &str, tags: &[String]) -> Result<(), String> {
    let conn = open_db(db_path)?;
    let mut clip = get_clip(&conn, id)?.ok_or_else(|| format!("clip not found: {id}"))?;
    clip.tags = normalize_tags(tags);
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    tx.execute("UPDATE clips SET tags = ?1 WHERE id = ?2", params![encode_tags(&clip.tags), id]).map_err(sql_err)?;
    fts_put(&tx, &clip)?;
    tx.commit().map_err(sql_err)
}
/// 更新条目正文：重算哈希与标题并同步刷新 FTS。
pub fn update_content(db_path: &Path, id: &str, content: &str) -> Result<NativeClip, String> {
    if content.trim().is_empty() { return Err("content 不能为空".into()); }
    let conn = open_db(db_path)?;
    let mut clip = get_clip(&conn, id)?.ok_or_else(|| format!("clip not found: {id}"))?;
    let hash = compute_hash(content);
    clip.content = content.to_string(); clip.url = extract_url(content).or(clip.url.take());
    clip.title = derive_title("", content, &clip.kind, clip.image_file.as_deref());
    let tx = conn.unchecked_transaction().map_err(sql_err)?;
    tx.execute("UPDATE clips SET content = ?1, content_hash = ?2, title = ?3, url = ?4 WHERE id = ?5",
        params![clip.content, hash, clip.title, clip.url, id]).map_err(|error| match error {
            rusqlite::Error::SqliteFailure(_, _) => format!("内容与已有条目重复: {error}"), other => other.to_string(),
        })?;
    fts_put(&tx, &clip)?;
    tx.commit().map_err(sql_err)?;
    Ok(clip)
}
/// 软删除条目（写 `deleted_at` 并移除 FTS）；`favorite=1` 拒绝删除并返回「收藏条目受保护」。
pub fn delete_clip(db_path: &Path, id: &str) -> Result<DeleteOutcome, String> {
    let conn = open_db(db_path)?;
    let favorite: Option<i64> = conn.query_row("SELECT favorite FROM clips WHERE id = ?1 AND deleted_at IS NULL", params![id], |row| row.get(0))
        .optional().map_err(sql_err)?;
    match favorite {
        None => Ok(DeleteOutcome { deleted: false, reason: "条目不存在".into() }),
        Some(value) if value != 0 => Ok(DeleteOutcome { deleted: false, reason: "收藏条目受保护".into() }),
        Some(_) => {
            let tx = conn.unchecked_transaction().map_err(sql_err)?;
            tx.execute("UPDATE clips SET deleted_at = ?1 WHERE id = ?2", params![now_ms(), id]).map_err(sql_err)?;
            tx.execute("DELETE FROM clips_fts WHERE id = ?1", params![id]).map_err(sql_err)?;
            tx.commit().map_err(sql_err)?; Ok(DeleteOutcome { deleted: true, reason: String::new() })
        }
    }
}
fn escape_like(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 2);
    for ch in input.chars() { if matches!(ch, '\\' | '%' | '_') { out.push('\\'); } out.push(ch); }
    out
}
fn fts_term_query(term: &str) -> String { format!("\"{}\"*", split_cjk_chars(term).replace('"', "\"\"")) }
fn fts_ids(conn: &Connection, term: &str) -> Vec<String> {
    let Ok(mut stmt) = conn.prepare("SELECT id FROM clips_fts WHERE clips_fts MATCH ?1 LIMIT 2000") else { return Vec::new(); };
    let Ok(rows) = stmt.query_map(params![fts_term_query(term)], |row| row.get::<_, String>(0)) else { return Vec::new(); };
    rows.filter_map(Result::ok).collect()
}
fn split_query(query: &str, explicit_tag: Option<&str>) -> (Option<String>, Vec<String>) {
    let mut tag = explicit_tag.map(str::trim).filter(|tag| !tag.is_empty()).map(|tag| tag.trim_start_matches('#').to_string());
    let mut terms = Vec::new();
    for token in query.split_whitespace() {
        if let Some(raw) = token.strip_prefix('#') {
            let cleaned = raw.trim();
            if !cleaned.is_empty() { if tag.is_none() { tag = Some(cleaned.to_string()); } continue; }
        }
        terms.push(token.to_string());
    }
    (tag, terms)
}
/// 列出剪贴板条目：支持搜索词内 `#标签` 语法、FTS/LIKE 混合检索（中文单字、英文子串、
/// app_name/title 均可命中）、收藏筛选与分页；返回 `(命中总数, 当前页记录)`。
pub fn list_clips(db_path: &Path, query: &str, tag: Option<&str>, favorite_only: bool, limit: i64, offset: i64) -> Result<(usize, Vec<NativeClip>), String> {
    let conn = open_db(db_path)?;
    let (tag, terms) = split_query(query, tag);
    let mut filters: Vec<String> = vec!["deleted_at IS NULL".into()];
    let mut values: Vec<SqlValue> = Vec::new();
    if favorite_only { filters.push("favorite = 1".into()); }
    if let Some(tag) = tag { filters.push("EXISTS (SELECT 1 FROM json_each(clips.tags) WHERE json_each.value = ?)".into()); values.push(SqlValue::Text(tag)); }
    for term in &terms {
        let ids = fts_ids(&conn, term);
        let pattern = format!("%{}%", escape_like(&term.to_lowercase()));
        let mut conditions: Vec<String> = Vec::new();
        if !ids.is_empty() { conditions.push(format!("id IN ({})", vec!["?"; ids.len()].join(","))); values.extend(ids.into_iter().map(SqlValue::Text)); }
        for column in ["content", "title", "app_name", "tags", "note"] { conditions.push(format!("lower({column}) LIKE ? ESCAPE '\\'")); values.push(SqlValue::Text(pattern.clone())); }
        filters.push(format!("({})", conditions.join(" OR ")));
    }
    let where_sql = filters.join(" AND ");
    let total: i64 = conn.query_row(&format!("SELECT COUNT(*) FROM clips WHERE {where_sql}"), params_from_iter(values.iter()), |row| row.get(0)).map_err(sql_err)?;
    let mut page_values = values; page_values.extend([SqlValue::Integer(limit), SqlValue::Integer(offset)]);
    let sql = format!("SELECT {CLIP_COLS} FROM clips WHERE {where_sql} ORDER BY last_seen_at DESC, id DESC LIMIT ? OFFSET ?");
    let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
    let clips = stmt.query_map(params_from_iter(page_values.iter()), map_clip).map_err(sql_err)?
        .collect::<rusqlite::Result<Vec<_>>>().map_err(sql_err)?;
    Ok((total as usize, clips))
}
