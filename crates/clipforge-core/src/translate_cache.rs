//! 翻译缓存：独立 SQLite 表 `translate_cache`（默认 `~/Library/Application Support/ClipForgeNative/translate_cache.db`，
//! 尊重 `CLIPFORGE_NATIVE_TRANSLATE_DB`），只保存缓存键、模型、目标语言、译文与创建时间，不保存任何密钥。

use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{params, Connection, OptionalExtension};

const SCHEMA_SQL: &str = "CREATE TABLE IF NOT EXISTS translate_cache (
    key TEXT PRIMARY KEY,
    model TEXT NOT NULL,
    target_lang TEXT NOT NULL,
    result TEXT NOT NULL,
    created_at INTEGER NOT NULL
);";

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

/// 默认翻译缓存库路径：尊重 `CLIPFORGE_NATIVE_TRANSLATE_DB`，否则落在 ClipForgeNative 数据目录。
pub fn default_translate_cache_path() -> PathBuf {
    if let Some(path) = env::var_os("CLIPFORGE_NATIVE_TRANSLATE_DB").filter(|value| !value.is_empty()) {
        return PathBuf::from(path);
    }
    let home = env::var_os("HOME").filter(|value| !value.is_empty()).map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));
    home.join("Library/Application Support/ClipForgeNative/translate_cache.db")
}

fn open_cache(db_path: &Path) -> Result<Connection, String> {
    if let Some(parent) = db_path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("failed to create translate cache dir: {e}"))?;
        }
    }
    let conn = Connection::open(db_path).map_err(|e| format!("open translate cache failed: {e}"))?;
    conn.busy_timeout(std::time::Duration::from_millis(2000)).map_err(|e| e.to_string())?;
    conn.execute_batch(SCHEMA_SQL).map_err(|e| format!("init translate cache failed: {e}"))?;
    Ok(conn)
}

/// 读取缓存：命中且未超过 `ttl_days` 返回 `Some(译文)`，过期或不存在返回 `None`。
/// `ttl_days=0` 表示立即过期；库文件不存在时直接返回 `None`，不创建空文件。
pub fn cache_get(db_path: &Path, key: &str, ttl_days: u64) -> Result<Option<String>, String> {
    if !db_path.is_file() {
        return Ok(None);
    }
    let conn = open_cache(db_path)?;
    let cutoff = now_ms().saturating_sub(ttl_days.saturating_mul(86_400_000) as i64);
    let found = conn
        .query_row(
            "SELECT result FROM translate_cache WHERE key = ?1 AND created_at > ?2",
            params![key, cutoff],
            |row| row.get::<_, String>(0),
        )
        .optional()
        .map_err(|e| format!("translate cache get failed: {e}"))?;
    Ok(found)
}

/// 写入或覆盖缓存条目（`created_at` 使用当前毫秒时间戳）。
pub fn cache_put(db_path: &Path, key: &str, model: &str, target_lang: &str, result: &str) -> Result<(), String> {
    let conn = open_cache(db_path)?;
    conn.execute(
        "INSERT OR REPLACE INTO translate_cache (key, model, target_lang, result, created_at) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![key, model, target_lang, result, now_ms()],
    )
    .map_err(|e| format!("translate cache put failed: {e}"))?;
    Ok(())
}

/// 清理过期缓存条目，返回删除条数；库文件不存在时返回 0。
pub fn cache_prune(db_path: &Path, ttl_days: u64) -> Result<usize, String> {
    if !db_path.is_file() {
        return Ok(0);
    }
    let conn = open_cache(db_path)?;
    let cutoff = now_ms().saturating_sub(ttl_days.saturating_mul(86_400_000) as i64);
    conn.execute("DELETE FROM translate_cache WHERE created_at <= ?1", params![cutoff])
        .map_err(|e| format!("translate cache prune failed: {e}"))
}
