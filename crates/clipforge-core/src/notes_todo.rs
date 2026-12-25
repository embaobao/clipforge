//! Markdown Todo 闭环：解析 `- [ ]` / `- [x]` 清单、按索引切换勾选并逐字回写原 Markdown
//! 正文（除复选框字符外一个字节都不改），以及随记版本快照。

use std::fmt;

use serde::{Deserialize, Serialize};

/// Todo 清单项；`index` 为全文档 0 起顺序号，`line` 为 1 起行号。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoItem {
    pub index: usize,
    pub line: usize,
    /// 复选框中的字符在 Markdown 字符串中的绝对字节偏移（用于无损回写）。
    pub checkbox_offset: usize,
    pub checked: bool,
    /// 去掉列表前缀后的任务正文（保留原始大小写与内部空白，仅去首尾空白）。
    pub text: String,
}

/// Todo 操作错误：稳定 code + 中文 message。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoError {
    pub code: String,
    pub message: String,
}

impl TodoError {
    fn new(code: &str, message: &str) -> Self {
        Self { code: code.to_string(), message: message.to_string() }
    }
}

impl fmt::Display for TodoError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for TodoError {}

/// 勾选切换结果：新的完整 Markdown 正文 + 更新后的 Todo 项。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoToggleResult {
    pub markdown: String,
    pub todo: TodoItem,
}

/// 解析单行 Todo：支持前导空格/Tab、`-` 或 `*` 列表符、`[ ]` / `[x]` / `[X]`。
/// 返回（复选框字符相对行首的字节偏移, 是否已勾选, 任务正文），不是 Todo 行返回 None。
fn parse_todo_line(line: &str) -> Option<(usize, bool, String)> {
    let bytes = line.as_bytes();
    let mut at = bytes.iter().take_while(|byte| matches!(byte, b' ' | b'\t')).count();
    if !matches!(bytes.get(at), Some(b'-' | b'*')) {
        return None;
    }
    at += 1;
    let spaces = bytes[at..].iter().take_while(|byte| matches!(byte, b' ' | b'\t')).count();
    if spaces == 0 {
        return None;
    }
    at += spaces;
    if bytes.get(at) != Some(&b'[') {
        return None;
    }
    let mark = *bytes.get(at + 1)?;
    if !matches!(mark, b' ' | b'x' | b'X') || bytes.get(at + 2) != Some(&b']') {
        return None;
    }
    if let Some(next) = bytes.get(at + 3) {
        if !matches!(next, b' ' | b'\t') {
            return None;
        }
    }
    let text = line[at + 3..].trim().to_string();
    Some((at + 1, mark != b' ', text))
}

/// 提取 Markdown 中全部 Todo 项（保持文档顺序，兼容 LF 与 CRLF）。
pub fn parse_todos(markdown: &str) -> Vec<TodoItem> {
    let mut todos = Vec::new();
    let mut line_start = 0usize;
    for (line_index, raw_line) in markdown.split_inclusive('\n').enumerate() {
        let without_nl = raw_line.strip_suffix('\n').unwrap_or(raw_line);
        let line = without_nl.strip_suffix('\r').unwrap_or(without_nl);
        if let Some((relative_offset, checked, text)) = parse_todo_line(line) {
            todos.push(TodoItem {
                index: todos.len(),
                line: line_index + 1,
                checkbox_offset: line_start + relative_offset,
                checked,
                text,
            });
        }
        line_start += raw_line.len();
    }
    todos
}

/// 按 0 起索引切换 Todo 勾选状态并回写 Markdown。
/// 只改动目标复选框的那一个字节（`' '` ↔ `'x'`），其余正文、缩进、换行符逐字节不变。
pub fn toggle_todo(markdown: &str, index: usize) -> Result<TodoToggleResult, TodoError> {
    let include = parse_todos(markdown);
    let Some(item) = include.get(index) else {
        return Err(TodoError::new("index_out_of_range", "Todo 索引超出范围"));
    };
    let offset = item.checkbox_offset;
    let mut updated = item.clone();
    updated.checked = !item.checked;
    let mut out = String::with_capacity(markdown.len());
    out.push_str(&markdown[..offset]);
    out.push(if updated.checked { 'x' } else { ' ' });
    out.push_str(&markdown[offset + 1..]);
    Ok(TodoToggleResult { markdown: out, todo: updated })
}

/// 随记模型；`version` 每次内容/标题变化递增，`updated_at` 为毫秒时间戳。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Note {
    pub id: String,
    pub title: String,
    pub content: String,
    pub version: u64,
    pub created_at: i64,
    pub updated_at: i64,
}

/// 随记版本快照：记录某一版本的标题与完整正文，供历史回溯。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteSnapshot {
    pub note_id: String,
    pub version: u64,
    pub title: String,
    pub content: String,
    pub created_at: i64,
}

/// 创建一条初始版本（version = 1）的随记。
pub fn new_note(id: &str, title: &str, content: &str, now: i64) -> Note {
    Note {
        id: id.to_string(),
        title: title.to_string(),
        content: content.to_string(),
        version: 1,
        created_at: now,
        updated_at: now,
    }
}

/// 对当前随记内容生成只读版本快照；`created_at` 为快照时间。
pub fn snapshot_note(note: &Note, created_at: i64) -> NoteSnapshot {
    NoteSnapshot {
        note_id: note.id.clone(),
        version: note.version,
        title: note.title.clone(),
        content: note.content.clone(),
        created_at,
    }
}

/// 保存随记新版本：标题与正文均未变化返回 None（不产生噪声快照）；
/// 有变化则递增 `version`、更新 `updated_at`，并返回新版本的快照。
pub fn save_note_version(
    note: &mut Note,
    title: &str,
    content: &str,
    now: i64,
) -> Option<NoteSnapshot> {
    if note.title == title && note.content == content {
        return None;
    }
    note.title = title.to_string();
    note.content = content.to_string();
    note.version = note.version.saturating_add(1);
    note.updated_at = now;
    Some(snapshot_note(note, now))
}
