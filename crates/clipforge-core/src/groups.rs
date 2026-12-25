//! 剪贴板分组模型与闭环纯函数：新建（去重校验）、重命名、解散（只置空相关条目的
//! `group_id`，绝不删条目，收藏条目同样保留），以及 `source_app` / 占位符 / Todo 关键词自动匹配。

use std::fmt;

use serde::{Deserialize, Serialize};

use crate::guard::extract_placeholders;

/// 分组操作错误：稳定的机器可读 code + 中文可读 message。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupError {
    pub code: String,
    pub message: String,
}

impl GroupError {
    fn new(code: &str, message: &str) -> Self {
        Self { code: code.to_string(), message: message.to_string() }
    }
}

impl fmt::Display for GroupError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for GroupError {}

/// 分组自动匹配规则；三个条件为「或」关系，全部留空时不匹配任何条目。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct GroupRule {
    /// 来源应用名（大小写不敏感精确匹配，如 "Safari"、"Xcode"）。
    pub source_app: Option<String>,
    /// 内容中需出现的占位符（如 `{{token}}`、`$API_KEY`、`<name>`）。
    pub placeholders: Vec<String>,
    /// 内容中需包含的 Todo 关键词（大小写不敏感，如 "TODO"、"待办"）。
    pub todo_keywords: Vec<String>,
}

impl GroupRule {
    /// 判断该规则是否命中一条剪贴板条目。
    pub fn matches(&self, clip: &ClipItem) -> bool {
        let app_hit = self
            .source_app
            .as_deref()
            .map(str::trim)
            .filter(|want| !want.is_empty())
            .is_some_and(|want| {
                clip.source_app
                    .as_deref()
                    .is_some_and(|app| app.trim().eq_ignore_ascii_case(want))
            });
        if app_hit {
            return true;
        }
        if !self.placeholders.is_empty() {
            let found = extract_placeholders(&clip.content);
            if self.placeholders.iter().any(|want| {
                let want = want.trim();
                !want.is_empty() && found.iter().any(|placeholder| placeholder == want)
            }) {
                return true;
            }
        }
        let content = clip.content.to_lowercase();
        self.todo_keywords.iter().any(|keyword| {
            let keyword = keyword.trim().to_lowercase();
            !keyword.is_empty() && content.contains(&keyword)
        })
    }
}

/// 剪贴板分组；id 与名称均唯一（名称去首尾空白后大小写不敏感去重）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipGroup {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub rule: Option<GroupRule>,
}

/// 可参与分组的最小剪贴板条目快照；`favorite` 在解散时只读，绝不影响条目留存。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipItem {
    pub id: String,
    #[serde(default)]
    pub content: String,
    #[serde(default)]
    pub source_app: Option<String>,
    #[serde(default)]
    pub group_id: Option<String>,
    #[serde(default)]
    pub favorite: bool,
}

/// 解散分组的不可变结果：被移除的分组定义 + 被置空 group_id 的条目 id。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DissolveOutcome {
    pub removed_group: ClipGroup,
    pub ungrouped_clip_ids: Vec<String>,
}

fn same_name(left: &str, right: &str) -> bool {
    left.trim().eq_ignore_ascii_case(right.trim())
}

/// 新建分组：校验 id/名称非空，拒绝重复 id 与重复名称（去首尾空白后大小写不敏感）。
pub fn create_group(
    groups: &mut Vec<ClipGroup>,
    id: &str,
    name: &str,
    rule: Option<GroupRule>,
) -> Result<ClipGroup, GroupError> {
    let id = id.trim();
    let name = name.trim();
    if id.is_empty() {
        return Err(GroupError::new("empty_id", "分组 id 不能为空"));
    }
    if name.is_empty() {
        return Err(GroupError::new("empty_name", "分组名称不能为空"));
    }
    if groups.iter().any(|group| group.id == id) {
        return Err(GroupError::new("duplicate_id", "分组 id 已存在"));
    }
    if groups.iter().any(|group| same_name(&group.name, name)) {
        return Err(GroupError::new("duplicate_name", "分组名称已存在"));
    }
    let group = ClipGroup { id: id.to_string(), name: name.to_string(), rule };
    groups.push(group.clone());
    Ok(group)
}

/// 重命名分组：校验新名称非空且不与其它分组重名；id 不存在时报 `not_found`。
pub fn rename_group(groups: &mut [ClipGroup], id: &str, new_name: &str) -> Result<(), GroupError> {
    let new_name = new_name.trim();
    if new_name.is_empty() {
        return Err(GroupError::new("empty_name", "分组名称不能为空"));
    }
    let Some(index) = groups.iter().position(|group| group.id == id) else {
        return Err(GroupError::new("not_found", "分组不存在"));
    };
    if groups
        .iter()
        .enumerate()
        .any(|(other, group)| other != index && same_name(&group.name, new_name))
    {
        return Err(GroupError::new("duplicate_name", "分组名称已存在"));
    }
    groups[index].name = new_name.to_string();
    Ok(())
}

/// 解散分组：删除分组定义，并把所有相关条目的 `group_id` 置空；**绝不删除条目**，
/// 收藏条目（`favorite = true`）同样完整保留，仅解除分组归属。
pub fn dissolve_group(
    groups: &mut Vec<ClipGroup>,
    clips: &mut [ClipItem],
    group_id: &str,
) -> Result<DissolveOutcome, GroupError> {
    let Some(index) = groups.iter().position(|group| group.id == group_id) else {
        return Err(GroupError::new("not_found", "分组不存在"));
    };
    let removed_group = groups.remove(index);
    let mut ungrouped_clip_ids = Vec::new();
    for clip in clips.iter_mut() {
        if clip.group_id.as_deref() == Some(group_id) {
            clip.group_id = None;
            ungrouped_clip_ids.push(clip.id.clone());
        }
    }
    Ok(DissolveOutcome { removed_group, ungrouped_clip_ids })
}

/// 判断分组是否命中一条剪贴板条目（无规则返回 false）。
pub fn match_group(clip: &ClipItem, group: &ClipGroup) -> bool {
    group.rule.as_ref().is_some_and(|rule| rule.matches(clip))
}

/// 返回第一个命中的分组（按 groups 数组顺序）。
pub fn auto_match_group<'a>(clip: &ClipItem, groups: &'a [ClipGroup]) -> Option<&'a ClipGroup> {
    groups.iter().find(|group| match_group(clip, group))
}

/// 对尚未归组的条目执行自动规则匹配并写入 `group_id`；返回本次自动归组的条目数。
/// 已有分组的条目不会被覆盖（用户手动归组优先）。
pub fn auto_assign_groups(clips: &mut [ClipItem], groups: &[ClipGroup]) -> usize {
    let mut assigned = 0;
    for clip in clips.iter_mut() {
        if clip.group_id.is_some() {
            continue;
        }
        if let Some(group) = auto_match_group(clip, groups) {
            clip.group_id = Some(group.id.clone());
            assigned += 1;
        }
    }
    assigned
}
