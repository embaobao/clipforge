//! 结构化行级 diff（similar crate）：把基线与改写后的文本压成逐行的 Rust 数据结构，
//! 供前端 Diff 视图与未来 macOS SwiftUI 端直接消费（零重写）。

use serde::{Deserialize, Serialize};
use similar::{ChangeTag, TextDiff};

/// diff 行类型：same = 未变；add = 新增（newLine 有值）；del = 删除（oldLine 有值）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum DiffLineKind {
    Same,
    Add,
    Del,
}

/// diff 的一行：行号从 1 开始，对应侧不存在时为 null。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct DiffLine {
    pub(crate) kind: DiffLineKind,
    pub(crate) old_line: Option<usize>,
    pub(crate) new_line: Option<usize>,
    /// 行文本（不含行尾换行）。
    pub(crate) text: String,
}

/// 连续变更块：old/new 两侧的起始行号与行数，以及块内逐行明细。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct DiffHunk {
    pub(crate) old_start: usize,
    pub(crate) old_lines: usize,
    pub(crate) new_start: usize,
    pub(crate) new_lines: usize,
    pub(crate) lines: Vec<DiffLine>,
}

/// 计算基线到新文本的行级 diff，返回全部行（含未变行），顺序即新文本的阅读顺序。
#[allow(dead_code)] // 跨端共享内核 API：Tauri 壳当前由前端 Diff 组件渲染，SwiftUI 阶段经 uniffi 直接消费。
pub(crate) fn compute_line_diff(baseline: &str, next: &str) -> Vec<DiffLine> {
    let mut old_line = 0;
    let mut new_line = 0;
    TextDiff::configure()
        .diff_lines(baseline, next)
        .iter_all_changes()
        .map(|change| {
            let text = change.value().trim_end_matches(['\r', '\n']).to_string();
            match change.tag() {
                ChangeTag::Equal => {
                    old_line += 1;
                    new_line += 1;
                    DiffLine {
                        kind: DiffLineKind::Same,
                        old_line: Some(old_line),
                        new_line: Some(new_line),
                        text,
                    }
                }
                ChangeTag::Delete => {
                    old_line += 1;
                    DiffLine {
                        kind: DiffLineKind::Del,
                        old_line: Some(old_line),
                        new_line: None,
                        text,
                    }
                }
                ChangeTag::Insert => {
                    new_line += 1;
                    DiffLine {
                        kind: DiffLineKind::Add,
                        old_line: None,
                        new_line: Some(new_line),
                        text,
                    }
                }
            }
        })
        .collect()
}

/// 把逐行 diff 归并为连续变更块（不含未变行），供按块渲染或导航。
#[allow(dead_code)] // 同上：跨端共享内核 API。
pub(crate) fn to_hunks(lines: &[DiffLine]) -> Vec<DiffHunk> {
    let mut groups: Vec<(usize, Vec<DiffLine>)> = Vec::new();
    for (index, line) in lines.iter().enumerate() {
        if line.kind == DiffLineKind::Same {
            continue;
        }
        match groups.last_mut() {
            Some((start, group)) if *start + group.len() == index => group.push(line.clone()),
            _ => groups.push((index, vec![line.clone()])),
        }
    }
    groups
        .into_iter()
        .map(|(_, lines)| DiffHunk {
            old_start: lines.iter().find_map(|line| line.old_line).unwrap_or(0),
            new_start: lines.iter().find_map(|line| line.new_line).unwrap_or(0),
            old_lines: lines.iter().filter(|line| line.old_line.is_some()).count(),
            new_lines: lines.iter().filter(|line| line.new_line.is_some()).count(),
            lines,
        })
        .collect()
}
