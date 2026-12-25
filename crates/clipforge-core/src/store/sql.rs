//! 存储层 SQL 辅助：schema 初始化、`split_cjk_chars` 汉字逐字切分，以及 `groups` / `notes`
//! 表的持久化方法（作为 `Store` 的固有方法实现，供 `store.rs` 统一暴露）。

use rusqlite::{params, OptionalExtension};

use super::{Store, StoreResult};
use crate::groups::ClipGroup;
use crate::notes_todo::Note;

/// 需要逐字切分的字符：假名、汉字（扩展 A/基本区/兼容区/扩展 B+）、韩文音节。
fn is_split_char(ch: char) -> bool {
    matches!(
        ch as u32,
        0x3040..=0x30FF | 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xAC00..=0xD7AF
            | 0xF900..=0xFAFF | 0x20000..=0x2FA1F
    )
}

/// 给汉字逐字补空格，供 SQLite 检索做部分词命中（与 ClipForge 既有搜索索引算法一致）。
/// 汉字紧跟字母/数字时前面也补空格，避免 `1补` 被当成同一个词元。
pub fn split_cjk_chars(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + text.len() / 2 + 8);
    let mut previous: Option<char> = None;
    for ch in text.chars() {
        if is_split_char(ch) {
            if previous.is_some_and(|last| last.is_alphanumeric()) {
                out.push(' ');
            }
            out.push(ch);
            out.push(' ');
            previous = Some(' ');
        } else {
            out.push(ch);
            previous = Some(ch);
        }
    }
    out
}

/// 检索索引归一化文本：逐字切分 + 小写（英文/数字大小写不敏感）。
pub(super) fn normalized_search_text(text: &str) -> String {
    split_cjk_chars(text).to_lowercase()
}

/// 独立初始化 schema：只建缺失表/索引，绝不 DROP 任何表。
const SCHEMA_SQL: &str = "
CREATE TABLE IF NOT EXISTS clips (
    id TEXT PRIMARY KEY,
    content TEXT NOT NULL,
    favorite INTEGER NOT NULL DEFAULT 0,
    deleted_at INTEGER,
    created_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL DEFAULT 0,
    last_seen_at INTEGER NOT NULL DEFAULT 0,
    source_app_name TEXT NOT NULL DEFAULT '',
    group_id TEXT
);
CREATE INDEX IF NOT EXISTS idx_native_clips_recent ON clips(deleted_at, last_seen_at DESC);
CREATE TABLE IF NOT EXISTS groups (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    rule_json TEXT NOT NULL DEFAULT 'null',
    created_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS notes (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL DEFAULT '',
    content TEXT NOT NULL DEFAULT '',
    version INTEGER NOT NULL DEFAULT 1,
    created_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS clip_search (
    id TEXT PRIMARY KEY,
    search_text TEXT NOT NULL DEFAULT ''
);";

impl Store {
    /// 检查 `clips` 表是否包含指定列（用于兼容旧版 schema 与补列）。
    pub(super) fn column_exists(&self, column: &str) -> StoreResult<bool> {
        let mut stmt = self.conn.prepare("PRAGMA table_info(clips)").map_err(|e| e.to_string())?;
        let mut rows = stmt.query([]).map_err(|e| e.to_string())?;
        while let Some(row) = rows.next().map_err(|e| e.to_string())? {
            let name: String = row.get(1).map_err(|e| e.to_string())?;
            if name == column {
                return Ok(true);
            }
        }
        Ok(false)
    }

    /// 幂等初始化 schema；若打开的是旧版 `clips` 表则补加 `group_id` 列，不删除任何数据。
    pub fn init_schema(&self) -> StoreResult<()> {
        self.conn.execute_batch(SCHEMA_SQL).map_err(|e| e.to_string())?;
        if !self.column_exists("group_id")? {
            self.conn
                .execute("ALTER TABLE clips ADD COLUMN group_id TEXT", [])
                .map_err(|e| e.to_string())?;
        }
        self.conn
            .execute("CREATE INDEX IF NOT EXISTS idx_native_clips_group ON clips(group_id)", [])
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    /// 写入/更新单条检索索引（先归一化）。
    pub(super) fn upsert_search(&self, id: &str, content: &str) -> StoreResult<()> {
        self.conn
            .execute(
                "INSERT INTO clip_search (id, search_text) VALUES (?1, ?2)
                 ON CONFLICT(id) DO UPDATE SET search_text = excluded.search_text",
                params![id, normalized_search_text(content)],
            )
            .map(|_| ())
            .map_err(|e| e.to_string())
    }

    /// 从检索索引移除条目（软删/硬删后调用）。
    pub(super) fn remove_search(&self, id: &str) -> StoreResult<()> {
        self.conn
            .execute("DELETE FROM clip_search WHERE id = ?1", params![id])
            .map(|_| ())
            .map_err(|e| e.to_string())
    }

    /// 写入/更新分组定义（规则序列化为 JSON 存 `groups.rule_json`）。
    pub fn upsert_group(&self, group: &ClipGroup, now: i64) -> StoreResult<()> {
        let rule_json = serde_json::to_string(&group.rule).map_err(|e| e.to_string())?;
        self.conn
            .execute(
                "INSERT INTO groups (id, name, rule_json, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?4)
                 ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name, rule_json = excluded.rule_json, updated_at = excluded.updated_at",
                params![group.id, group.name, rule_json, now],
            )
            .map(|_| ())
            .map_err(|e| e.to_string())
    }

    /// 列出全部持久化分组（按 id 升序）。
    pub fn list_groups(&self) -> StoreResult<Vec<ClipGroup>> {
        let mut stmt = self
            .conn
            .prepare("SELECT id, name, rule_json FROM groups ORDER BY id ASC")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, String>(2)?))
            })
            .map_err(|e| e.to_string())?;
        let mut groups = Vec::new();
        for row in rows {
            let (id, name, rule_json) = row.map_err(|e| e.to_string())?;
            let rule = serde_json::from_str(&rule_json).map_err(|e| e.to_string())?;
            groups.push(ClipGroup { id, name, rule });
        }
        Ok(groups)
    }

    /// 写入/更新随记（`version` 用于版本快照）。
    pub fn upsert_note(&self, note: &Note) -> StoreResult<()> {
        self.conn
            .execute(
                "INSERT INTO notes (id, title, content, version, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title, content = excluded.content, version = excluded.version,
                    created_at = excluded.created_at, updated_at = excluded.updated_at",
                params![
                    note.id,
                    note.title,
                    note.content,
                    note.version as i64,
                    note.created_at,
                    note.updated_at
                ],
            )
            .map(|_| ())
            .map_err(|e| e.to_string())
    }

    /// 按 id 读取随记。
    pub fn get_note(&self, id: &str) -> StoreResult<Option<Note>> {
        self.conn
            .query_row(
                "SELECT id, title, content, version, created_at, updated_at FROM notes WHERE id = ?1",
                params![id],
                |row| {
                    Ok(Note {
                        id: row.get(0)?,
                        title: row.get(1)?,
                        content: row.get(2)?,
                        version: row.get::<_, i64>(3)? as u64,
                        created_at: row.get(4)?,
                        updated_at: row.get(5)?,
                    })
                },
            )
            .optional()
            .map_err(|e| e.to_string())
    }
}
