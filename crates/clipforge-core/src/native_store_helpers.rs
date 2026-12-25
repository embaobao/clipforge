//! 原生剪贴板存储的检索辅助：标签归一化、查询拆分、FTS/语义标签过滤、排序表达式、
//! 分组列迁移与优先级命中判断；供 `native_store` 复用，保持主存储文件精简。
use rusqlite::types::Value as SqlValue;
use rusqlite::{params, Connection};
use crate::native_store::{ListOptions, NativeClip};
use crate::store::split_cjk_chars;

pub(crate) fn truncate_chars(text: &str, max_chars: usize) -> String {
    if text.chars().count() <= max_chars { text.to_string() } else { text.chars().take(max_chars).collect() }
}

fn push_unique(tags: &mut Vec<String>, tag: &str) {
    let cleaned = tag.trim().trim_start_matches('#').trim();
    if !cleaned.is_empty() && !tags.iter().any(|existing| existing.eq_ignore_ascii_case(cleaned)) {
        tags.push(cleaned.to_string());
    }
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
    let kind_tag = match kind {
        "CODE" => Some("代码"), "LINK" => Some("链接"), "JSON" => Some("JSON"), "IMAGE" => Some("图片"),
        "FILE" => Some("文件"), "MD" => Some("MD"), "TABLE" => Some("表格"), _ => None,
    };
    if let Some(tag) = kind_tag { push_unique(&mut tags, tag); }
    if favorite { push_unique(&mut tags, "收藏"); }
    tags
}

pub(crate) fn normalize_tags(tags: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for tag in tags { push_unique(&mut out, tag); }
    out
}

pub(crate) fn encode_tags(tags: &[String]) -> String {
    serde_json::to_string(tags).unwrap_or_else(|_| "[]".to_string())
}

pub(crate) fn decode_tags(raw: &str) -> Vec<String> {
    let trimmed = raw.trim();
    if trimmed.starts_with('[') {
        if let Ok(tags) = serde_json::from_str::<Vec<String>>(trimmed) { return tags; }
    }
    trimmed.split(|ch: char| ch == ',' || ch == '，' || ch.is_whitespace())
        .map(|tag| tag.trim().trim_start_matches('#').trim().to_string())
        .filter(|tag| !tag.is_empty())
        .collect()
}

pub(crate) fn escape_like(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 2);
    for ch in input.chars() { if matches!(ch, '\\' | '%' | '_') { out.push('\\'); } out.push(ch); }
    out
}

fn fts_term_query(term: &str) -> String {
    format!("\"{}\"*", split_cjk_chars(term).replace('"', "\"\""))
}

pub(crate) fn fts_ids(conn: &Connection, term: &str) -> Vec<String> {
    let Ok(mut stmt) = conn.prepare("SELECT id FROM clips_fts WHERE clips_fts MATCH ?1 LIMIT 2000") else { return Vec::new(); };
    let Ok(rows) = stmt.query_map(params![fts_term_query(term)], |row| row.get::<_, String>(0)) else { return Vec::new(); };
    rows.filter_map(Result::ok).collect()
}

pub(crate) fn split_query(query: &str, explicit_tag: Option<&str>) -> (Option<String>, Vec<String>) {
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

/// 标签过滤条件：既匹配 `tags` JSON 数组，也兼容内置语义标签（代码/链接/图片/JSON/MD/文本）。
pub(crate) fn tag_filter_sql(tag: &str, values: &mut Vec<SqlValue>) -> String {
    let cleaned = tag.trim().trim_start_matches('#').trim();
    values.push(SqlValue::Text(cleaned.to_string()));
    let base = "EXISTS (SELECT 1 FROM json_each(clips.tags) WHERE json_each.value = ?)";
    match cleaned.to_lowercase().as_str() {
        "代码" | "code" => format!("({base} OR kind IN ('CODE','JSON'))"),
        "链接" | "link" | "url" => format!("({base} OR kind = 'LINK' OR (url IS NOT NULL AND url <> '') OR lower(content) LIKE 'http%')"),
        "文本" | "text" => format!("({base} OR kind = 'TEXT')"),
        "图片" | "image" | "img" => format!("({base} OR kind = 'IMAGE')"),
        "json" => format!("({base} OR kind = 'JSON')"),
        "md" | "markdown" => format!("({base} OR kind = 'MD')"),
        _ => base.to_string(),
    }
}

/// 生成排序表达式：优先级命中（0/1）→ 标题前缀/包含/元数据/正文 → 最近使用。
/// 返回 `(priority_sql, match_sql)`，并把占位符参数按 SQL 出现顺序追加到 `values`。
pub(crate) fn ranking_sql(
    terms: &[String],
    options: &ListOptions,
    values: &mut Vec<SqlValue>,
) -> (Option<String>, Option<String>) {
    let mut priority_parts: Vec<String> = Vec::new();
    if options.priority_favorite { priority_parts.push("favorite = 1".into()); }
    if let Some(group_id) = options.priority_group_id.as_deref().map(str::trim).filter(|value| !value.is_empty()) {
        values.push(SqlValue::Text(group_id.to_string()));
        priority_parts.push("group_id = ?".into());
    }
    if let Some(tag) = options.priority_group_tag.as_deref().map(str::trim).filter(|value| !value.is_empty()) {
        values.push(SqlValue::Text(tag.trim_start_matches('#').to_string()));
        priority_parts.push("EXISTS (SELECT 1 FROM json_each(clips.tags) WHERE json_each.value = ?)".into());
    }
    if !options.priority_ids.is_empty() {
        let placeholders = vec!["?"; options.priority_ids.len()].join(",");
        priority_parts.push(format!("id IN ({placeholders})"));
        values.extend(options.priority_ids.iter().cloned().map(SqlValue::Text));
    }
    let priority = if priority_parts.is_empty() {
        None
    } else {
        Some(format!("CASE WHEN ({}) THEN 0 ELSE 1 END", priority_parts.join(" OR ")))
    };
    if terms.is_empty() { return (priority, None); }

    let mut title_prefix = Vec::new();
    for term in terms {
        let prefix = format!("{}%", escape_like(&term.to_lowercase()));
        title_prefix.push("lower(title) LIKE ? ESCAPE '\\'".to_string());
        values.push(SqlValue::Text(prefix));
    }
    let mut title_contains = Vec::new();
    for term in terms {
        let contains = format!("%{}%", escape_like(&term.to_lowercase()));
        title_contains.push("lower(title) LIKE ? ESCAPE '\\'".to_string());
        values.push(SqlValue::Text(contains));
    }
    let mut meta_contains = Vec::new();
    for term in terms {
        let contains = format!("%{}%", escape_like(&term.to_lowercase()));
        meta_contains.push("(lower(app_name) LIKE ? ESCAPE '\\' OR lower(tags) LIKE ? ESCAPE '\\')".to_string());
        values.push(SqlValue::Text(contains.clone()));
        values.push(SqlValue::Text(contains));
    }
    let mut content_contains = Vec::new();
    for term in terms {
        let contains = format!("%{}%", escape_like(&term.to_lowercase()));
        content_contains.push("lower(content) LIKE ? ESCAPE '\\'".to_string());
        values.push(SqlValue::Text(contains));
    }
    let match_sql = format!(
        "CASE WHEN ({}) THEN 1 WHEN ({}) THEN 2 WHEN ({}) THEN 3 WHEN ({}) THEN 4 ELSE 5 END",
        title_prefix.join(" OR "),
        title_contains.join(" OR "),
        meta_contains.join(" OR "),
        content_contains.join(" OR "),
    );
    (priority, Some(match_sql))
}

/// 判断单条记录是否命中优先级条件（收藏 / 当前分组 / 指定 ID / 分组标签）。
pub(crate) fn priority_hit(clip: &NativeClip, options: &ListOptions) -> bool {
    (options.priority_favorite && clip.favorite)
        || options.priority_group_id.as_deref().is_some_and(|gid| clip.group_id.as_deref() == Some(gid))
        || options.priority_group_tag.as_deref().is_some_and(|tag| {
            clip.tags.iter().any(|item| item.eq_ignore_ascii_case(tag.trim_start_matches('#')))
        })
        || (!options.priority_ids.is_empty() && options.priority_ids.iter().any(|id| id == &clip.id))
}

/// 兼容已有原生库：缺失 `group_id` 列时原地补列并建索引，不删除任何数据。
pub(crate) fn ensure_group_column(conn: &Connection) -> Result<(), String> {
    let mut stmt = conn.prepare("PRAGMA table_info(clips)").map_err(|error| error.to_string())?;
    let names = stmt.query_map([], |row| row.get::<_, String>(1)).map_err(|error| error.to_string())?
        .collect::<rusqlite::Result<Vec<_>>>().map_err(|error| error.to_string())?;
    if !names.iter().any(|name| name.eq_ignore_ascii_case("group_id")) {
        conn.execute_batch("ALTER TABLE clips ADD COLUMN group_id TEXT;").map_err(|error| error.to_string())?;
    }
    conn.execute_batch("CREATE INDEX IF NOT EXISTS idx_nclips_group ON clips(group_id, last_seen_at DESC);")
        .map_err(|error| error.to_string())?;
    Ok(())
}
