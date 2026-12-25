//! SQLite 兼容存储层：独立初始化 `clips` / `groups` / `notes` / `clip_search` 表，
//! 兼容既有 ClipForge `clips` 表结构；`favorite = 1` 永久保护——软删、硬删、过期清理
//! 均跳过收藏，解散分组只置空 `group_id` 绝不删条目。检索使用 `split_cjk_chars` 汉字逐字切分。

use std::path::Path;

use rusqlite::{params, params_from_iter, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};

mod sql;
pub use sql::split_cjk_chars;
use sql::normalized_search_text;

/// 存储层统一错误类型：底层 SQLite/序列化错误直接转字符串向上抛。
pub type StoreResult<T> = Result<T, String>;

/// 剪贴板条目记录（与 ClipForge `clips` 表核心列对齐）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipRecord {
    pub id: String,
    pub content: String,
    pub favorite: bool,
    pub deleted_at: Option<i64>,
    pub created_at: i64,
    pub updated_at: i64,
    pub last_seen_at: i64,
    pub source_app_name: String,
    pub group_id: Option<String>,
}

impl ClipRecord {
    /// 构造一条未删除、未收藏的新剪贴板记录。
    pub fn new(id: &str, content: &str, now: i64) -> Self {
        Self {
            id: id.to_string(),
            content: content.to_string(),
            favorite: false,
            deleted_at: None,
            created_at: now,
            updated_at: now,
            last_seen_at: now,
            source_app_name: String::new(),
            group_id: None,
        }
    }
}

fn map_clip(row: &rusqlite::Row<'_>) -> rusqlite::Result<ClipRecord> {
    Ok(ClipRecord {
        id: row.get(0)?,
        content: row.get(1)?,
        favorite: row.get::<_, i64>(2)? != 0,
        deleted_at: row.get(3)?,
        created_at: row.get(4)?,
        updated_at: row.get(5)?,
        last_seen_at: row.get(6)?,
        source_app_name: row.get(7)?,
        group_id: row.get(8)?,
    })
}

/// 独立 SQLite 存储句柄；可通过 `from_connection` 注入已有连接。
pub struct Store {
    conn: Connection,
}

impl Store {
    /// 打开（或创建）指定路径数据库并初始化 schema。
    pub fn open(path: impl AsRef<Path>) -> StoreResult<Self> {
        Self::from_connection(Connection::open(path).map_err(|e| e.to_string())?)
    }

    /// 打开内存数据库并初始化 schema（用于测试与临时工作集）。
    pub fn open_in_memory() -> StoreResult<Self> {
        Self::from_connection(Connection::open_in_memory().map_err(|e| e.to_string())?)
    }

    /// 包装已有 `Connection` 并执行幂等 schema 初始化。
    pub fn from_connection(conn: Connection) -> StoreResult<Self> {
        let store = Self { conn };
        store.init_schema()?;
        Ok(store)
    }

    /// 暴露底层连接，供高级兼容查询使用。
    pub fn conn(&self) -> &Connection {
        &self.conn
    }

    /// 插入一条剪贴板记录；同时写入逐字切分检索索引。
    /// 兼容旧版含 `content_hash` 等非空列的 `clips` 表，自动补齐必要默认值。
    pub fn insert_clip(&self, clip: &ClipRecord) -> StoreResult<()> {
        let favorite = i64::from(clip.favorite);
        if self.column_exists("content_hash")? {
            let hash = format!("native-{}", clip.id);
            self.conn
                .execute(
                    "INSERT INTO clips (id, content, content_hash, primary_format, available_formats,
                        representations_json, plain_text, kind, bucket, source, source_label, favorite,
                        created_at, updated_at, last_seen_at, source_app_name, group_id, deleted_at)
                     VALUES (?1, ?2, ?3, 'text', '[]', '[]', ?2, 'text', 'history', 'native', 'ClipForge',
                        ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                    params![
                        clip.id, clip.content, hash, favorite, clip.created_at, clip.updated_at,
                        clip.last_seen_at, clip.source_app_name, clip.group_id, clip.deleted_at
                    ],
                )
                .map_err(|e| e.to_string())?;
        } else {
            self.conn
                .execute(
                    "INSERT INTO clips (id, content, favorite, deleted_at, created_at, updated_at,
                        last_seen_at, source_app_name, group_id)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                    params![
                        clip.id, clip.content, favorite, clip.deleted_at, clip.created_at,
                        clip.updated_at, clip.last_seen_at, clip.source_app_name, clip.group_id
                    ],
                )
                .map_err(|e| e.to_string())?;
        }
        if clip.deleted_at.is_none() {
            self.upsert_search(&clip.id, &clip.content)?;
        }
        Ok(())
    }

    /// 按 id 读取记录（含已软删条目）。
    pub fn get_clip(&self, id: &str) -> StoreResult<Option<ClipRecord>> {
        self.conn
            .query_row(
                "SELECT id, content, favorite, deleted_at, created_at, updated_at, last_seen_at,
                    source_app_name, group_id FROM clips WHERE id = ?1",
                params![id],
                map_clip,
            )
            .optional()
            .map_err(|e| e.to_string())
    }

    /// 列出全部记录（按创建时间升序，供测试与界面快照使用）。
    pub fn list_clips(&self) -> StoreResult<Vec<ClipRecord>> {
        let mut stmt = self
            .conn
            .prepare(
                "SELECT id, content, favorite, deleted_at, created_at, updated_at, last_seen_at,
                    source_app_name, group_id FROM clips ORDER BY created_at ASC, id ASC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt.query_map([], map_clip).map_err(|e| e.to_string())?;
        rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())
    }

    /// 设置/取消收藏（仅未删除条目可操作）。
    pub fn set_favorite(&self, id: &str, favorite: bool, now: i64) -> StoreResult<bool> {
        let affected = self
            .conn
            .execute(
                "UPDATE clips SET favorite = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL",
                params![i64::from(favorite), now, id],
            )
            .map_err(|e| e.to_string())?;
        Ok(affected > 0)
    }

    /// 软删条目：**跳过 `favorite = 1`**（收藏必须显式取消收藏后才能删）；返回实际删除的 id。
    pub fn soft_delete_clips(&self, ids: &[String], now: i64) -> StoreResult<Vec<String>> {
        let mut deleted = Vec::new();
        for id in ids {
            let affected = self
                .conn
                .execute(
                    "UPDATE clips SET deleted_at = ?1, updated_at = ?1
                     WHERE id = ?2 AND favorite = 0 AND deleted_at IS NULL",
                    params![now, id],
                )
                .map_err(|e| e.to_string())?;
            if affected > 0 {
                self.remove_search(id)?;
                deleted.push(id.clone());
            }
        }
        Ok(deleted)
    }

    /// 硬删条目：**跳过 `favorite = 1`**，同时清理检索索引；返回实际删除的 id。
    pub fn hard_delete_clips(&self, ids: &[String]) -> StoreResult<Vec<String>> {
        let mut deleted = Vec::new();
        for id in ids {
            let affected = self
                .conn
                .execute("DELETE FROM clips WHERE id = ?1 AND favorite = 0", params![id])
                .map_err(|e| e.to_string())?;
            if affected > 0 {
                self.remove_search(id)?;
                deleted.push(id.clone());
            }
        }
        Ok(deleted)
    }

    /// 清理回收站中超过保留期的条目：**跳过 `favorite = 1`**，返回被清理的 id。
    pub fn purge_expired_trash(&self, now: i64, retention_days: i64) -> StoreResult<Vec<String>> {
        let cutoff = now - retention_days.max(1) * 86_400_000;
        let ids: Vec<String> = {
            let mut stmt = self
                .conn
                .prepare(
                    "SELECT id FROM clips
                     WHERE deleted_at IS NOT NULL AND deleted_at < ?1 AND favorite = 0",
                )
                .map_err(|e| e.to_string())?;
            let rows = stmt
                .query_map(params![cutoff], |row| row.get::<_, String>(0))
                .map_err(|e| e.to_string())?;
            rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())?
        };
        for id in &ids {
            self.conn
                .execute("DELETE FROM clips WHERE id = ?1 AND favorite = 0", params![id])
                .map_err(|e| e.to_string())?;
            self.remove_search(id)?;
        }
        Ok(ids)
    }

    /// 解散分组：删除分组定义并把相关条目的 `group_id` 置空；**不删除任何条目**，
    /// 收藏条目（`favorite = 1`）原样保留、归属清空。返回被解除分组的条目数。
    pub fn dissolve_group(&self, group_id: &str, now: i64) -> StoreResult<usize> {
        self.conn
            .execute("DELETE FROM groups WHERE id = ?1", params![group_id])
            .map_err(|e| e.to_string())?;
        self.conn
            .execute(
                "UPDATE clips SET group_id = NULL, updated_at = ?1 WHERE group_id = ?2",
                params![now, group_id],
            )
            .map_err(|e| e.to_string())
    }

    /// 使用 `split_cjk_chars` 逐字切分索引检索未删除条目；空白分隔的多个词为「且」关系，
    /// 英文/数字大小写不敏感，中文支持任意相邻子串（如「平台」命中「插件化平台」）。
    pub fn search_clips(&self, query: &str) -> StoreResult<Vec<ClipRecord>> {
        let terms: Vec<String> = query
            .split_whitespace()
            .map(normalized_search_text)
            .filter(|term| !term.is_empty())
            .collect();
        if terms.is_empty() {
            return Ok(Vec::new());
        }
        let mut sql = String::from(
            "SELECT c.id, c.content, c.favorite, c.deleted_at, c.created_at, c.updated_at,
                c.last_seen_at, c.source_app_name, c.group_id
             FROM clips c JOIN clip_search s ON s.id = c.id
             WHERE c.deleted_at IS NULL",
        );
        for index in 0..terms.len() {
            sql.push_str(&format!(" AND instr(s.search_text, ?{}) > 0", index + 1));
        }
        sql.push_str(" ORDER BY c.last_seen_at DESC, c.id ASC");
        let mut stmt = self.conn.prepare(&sql).map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params_from_iter(terms.iter()), map_clip)
            .map_err(|e| e.to_string())?;
        rows.collect::<Result<Vec<_>, _>>().map_err(|e| e.to_string())
    }
}
