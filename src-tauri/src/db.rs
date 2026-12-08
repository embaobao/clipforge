//! SQLite 进程级连接池与单次初始化管理（system-performance-and-architecture-overhaul B2.1）。
//!
//! 做什么：为 `open_clip_db()` 提供带路径键的 RAII 连接借还（`DbConn`），并在首次打开某个
//!   库路径时一次性设置 WAL / mmap / 32MB 页缓存 / 内存临时表；同时记录已完成 `init_schema`
//!   的库路径集合，避免每次 Tauri/MCP 命令重复开连接、重复执行 8 条建表 DDL。
//! 为什么：原实现每次命令均执行 `Connection::open` + 4 条 `PRAGMA` + 8 条 `CREATE IF NOT EXISTS`，
//!   且同一调用链可能嵌套开库（如 `write_clipboard_item` 内部调用 `update_clip_record`），
//!   单锁连接会死锁，而短连接池既零死锁又消除每命令建表开销。
//! 边界：以真实 `PathBuf` 为键区分连接与初始化标记，适配测试切换 `CLIPFORGE_DATA_DIR`；
//!   `:memory:` 连接无路径，不入池也不跳过 `init_schema`。

use std::collections::HashSet;
use std::ops::{Deref, DerefMut};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

use rusqlite::Connection;

const MAX_POOLED_CONNS: usize = 4;

static DB_POOL: OnceLock<Mutex<Vec<(PathBuf, Connection)>>> = OnceLock::new();
static INITIALIZED_PATHS: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();

fn pool() -> &'static Mutex<Vec<(PathBuf, Connection)>> {
    DB_POOL.get_or_init(|| Mutex::new(Vec::new()))
}

fn initialized_paths() -> &'static Mutex<HashSet<PathBuf>> {
    INITIALIZED_PATHS.get_or_init(|| Mutex::new(HashSet::new()))
}

/// 进程级 SQLite 连接借用句柄：实现 `Deref<Target = Connection>`，释放时自动归还连接池。
pub(crate) struct DbConn {
    path: Option<PathBuf>,
    conn: Option<Connection>,
}

impl DbConn {
    fn from_path(path: PathBuf, conn: Connection) -> Self {
        Self {
            path: Some(path),
            conn: Some(conn),
        }
    }
}

impl Deref for DbConn {
    type Target = Connection;

    fn deref(&self) -> &Self::Target {
        self.conn.as_ref().expect("DbConn must hold Connection")
    }
}

impl DerefMut for DbConn {
    fn deref_mut(&mut self) -> &mut Self::Target {
        self.conn.as_mut().expect("DbConn must hold Connection")
    }
}

impl Drop for DbConn {
    fn drop(&mut self) {
        let Some(conn) = self.conn.take() else {
            return;
        };
        let Some(path) = self.path.take() else {
            return;
        };
        if !path.exists() {
            return;
        }
        if let Ok(mut guard) = pool().lock() {
            let same_path_count = guard.iter().filter(|(p, _)| p == &path).count();
            if same_path_count < MAX_POOLED_CONNS {
                guard.push((path, conn));
            }
        }
    }
}

/// 为新建连接一次性配置高吞吐 PRAGMA（WAL + 256MB mmap + 32MB 页缓存 + 内存临时表）。
fn configure_connection(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA busy_timeout = 2000;
        PRAGMA foreign_keys = ON;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -32000;
        PRAGMA mmap_size = 268435456;
        ",
    )
    .map_err(|error| error.to_string())
}

/// 从进程级连接池获取剪贴板数据库句柄；若目标文件尚未存在则清除同路径的过期缓存。
pub(crate) fn open_pooled_clip_db(path: PathBuf) -> Result<DbConn, String> {
    if !path.exists() {
        invalidate_path(&path);
    } else if let Ok(mut guard) = pool().lock() {
        if let Some(index) = guard.iter().rposition(|(cached_path, _)| cached_path == &path) {
            let (cached_path, conn) = guard.swap_remove(index);
            return Ok(DbConn::from_path(cached_path, conn));
        }
    }

    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|error| error.to_string())?;
    }
    let conn = Connection::open(&path).map_err(|error| error.to_string())?;
    configure_connection(&conn)?;
    Ok(DbConn::from_path(path, conn))
}

/// 判断给定数据库连接对应的磁盘文件是否已在本进程完成表结构初始化（且版本已是最新）。
pub(crate) fn is_conn_schema_initialized(conn: &Connection) -> bool {
    let Some(path_str) = conn.path() else {
        return false;
    };
    if path_str.is_empty() {
        return false;
    }
    let path = PathBuf::from(path_str);
    if !path.exists() {
        return false;
    }
    let path_cached = initialized_paths()
        .lock()
        .map(|guard| guard.contains(&path))
        .unwrap_or(false);
    if !path_cached {
        return false;
    }
    let version: i64 = conn
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap_or(0);
    version >= crate::clipboard::search_index::SCHEMA_VERSION
}

/// 标记连接对应的磁盘库路径已完成 `init_schema`。
pub(crate) fn mark_conn_schema_initialized(conn: &Connection) {
    let Some(path_str) = conn.path() else {
        return;
    };
    if path_str.is_empty() {
        return;
    }
    if let Ok(mut guard) = initialized_paths().lock() {
        guard.insert(PathBuf::from(path_str));
    }
}

/// 清除指定路径的连接池与 schema 初始化缓存（文件被外部删除或重建时调用）。
pub(crate) fn invalidate_path(path: &Path) {
    if let Ok(mut guard) = pool().lock() {
        guard.retain(|(cached_path, _)| cached_path != path);
    }
    if let Ok(mut guard) = initialized_paths().lock() {
        guard.remove(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pooled_db_reuses_connection_and_tracks_schema_flag() {
        let dir = std::env::temp_dir().join(format!(
            "clipforge-db-pool-test-{}-{}",
            std::process::id(),
            crate::now_millis().unwrap_or(0)
        ));
        let db_path = dir.join("clipforge.sqlite");
        let _ = std::fs::remove_dir_all(&dir);

        {
            let conn = open_pooled_clip_db(db_path.clone()).expect("open db");
            assert!(!is_conn_schema_initialized(&conn));
            conn.execute_batch(&format!(
                "CREATE TABLE t (x INTEGER); PRAGMA user_version = {};",
                crate::clipboard::search_index::SCHEMA_VERSION
            ))
            .expect("create table");
            mark_conn_schema_initialized(&conn);
            assert!(is_conn_schema_initialized(&conn));
        }

        // 第二次借用命中池内连接，schema 标记仍生效，且此前建的表可直接查询。
        let conn2 = open_pooled_clip_db(db_path.clone()).expect("reopen pooled db");
        assert!(is_conn_schema_initialized(&conn2));
        let count: i64 = conn2
            .query_row("SELECT COUNT(*) FROM t", [], |row| row.get(0))
            .expect("query table");
        assert_eq!(count, 0);

        drop(conn2);
        invalidate_path(&db_path);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
