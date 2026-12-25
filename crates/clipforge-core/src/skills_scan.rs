//! 本地 Skills 只读扫描与模板安装：扫描常见 Agent 技能目录下深度 ≤2 的 `SKILL.md`，
//! 解析 YAML frontmatter 的 name / description，并转换为提示词预设与插件记录。

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::app_config::{load_app_config, save_app_config_atomic, AppConfig, SkillPlugin};
use crate::presets::{PresetKind, PromptPreset};

/// 扫描到的本地 Skill 元信息（camelCase 序列化）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillInfo {
    pub id: String,
    pub name: String,
    pub description: String,
    pub source_path: String,
    pub root: String,
}

/// 默认 Skill 根目录：仅返回真实存在的目录（只读，不创建）。
pub fn default_skill_roots() -> Vec<PathBuf> {
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else { return Vec::new(); };
    let candidates = [
        home.join(".agents").join("skills"),
        home.join(".gemini").join("config").join("skills"),
        home.join(".claude").join("skills"),
        home.join(".codex").join("skills"),
    ];
    candidates.into_iter().filter(|path| path.is_dir()).collect()
}

/// 扫描默认根目录与额外根目录：仅扫深度 ≤2 的 `SKILL.md`，按 id 去重并排序。
pub fn scan_skills(extra_roots: &[PathBuf]) -> Vec<SkillInfo> {
    let mut roots = default_skill_roots();
    roots.extend(extra_roots.iter().cloned());
    let mut found = Vec::new();
    for root in roots { walk_skill_dir(&root, &root, 0, &mut found); }
    let mut unique: BTreeMap<String, SkillInfo> = BTreeMap::new();
    for skill in found { unique.entry(skill.id.clone()).or_insert(skill); }
    unique.into_values().collect()
}

/// 递归扫描目录：检查当前目录的 `SKILL.md`，深度未达 2 时继续进入子目录。
fn walk_skill_dir(root: &Path, dir: &Path, depth: usize, out: &mut Vec<SkillInfo>) {
    if !dir.is_dir() { return; }
    let skill_file = dir.join("SKILL.md");
    if skill_file.is_file() {
        if let Some(skill) = read_skill(root, dir, &skill_file) { out.push(skill); }
    }
    if depth >= 2 { return; }
    let Ok(entries) = fs::read_dir(dir) else { return; };
    let mut children: Vec<PathBuf> = entries
        .filter_map(|entry| entry.ok())
        .filter(|entry| entry.file_type().map(|t| t.is_dir()).unwrap_or(false))
        .map(|entry| entry.path())
        .filter(|path| !path.file_name().and_then(|n| n.to_str()).is_some_and(|n| n.starts_with('.')))
        .collect();
    children.sort();
    for child in children { walk_skill_dir(root, &child, depth + 1, out); }
}

fn read_skill(root: &Path, dir: &Path, file: &Path) -> Option<SkillInfo> {
    let text = fs::read_to_string(file).ok()?;
    let (name, description) = parse_frontmatter(&text);
    let dir_name = dir.file_name()?.to_str()?.to_string();
    let name = name.filter(|s| !s.trim().is_empty()).unwrap_or_else(|| dir_name.clone());
    Some(SkillInfo {
        id: slugify(&name),
        name: name.trim().to_string(),
        description: description.unwrap_or_default().trim().to_string(),
        source_path: file.to_string_lossy().to_string(),
        root: root.to_string_lossy().to_string(),
    })
}

/// 把名称转为稳定 slug：小写字母数字保留，其余折叠为 `-`。
fn slugify(text: &str) -> String {
    let mut slug = String::new();
    let mut last_dash = false;
    for byte in text.trim().to_lowercase().bytes() {
        if byte.is_ascii_alphanumeric() {
            slug.push(byte as char);
            last_dash = false;
        } else if !last_dash && !slug.is_empty() {
            slug.push('-');
            last_dash = true;
        }
    }
    let trimmed = slug.trim_matches('-').to_string();
    if trimmed.is_empty() { "skill".to_string() } else { trimmed }
}

/// 解析 YAML frontmatter 中的 `name` 与 `description`：支持单行、引号与 `>` / `|` 折叠块。
fn parse_frontmatter(text: &str) -> (Option<String>, Option<String>) {
    let mut lines = text.lines();
    if lines.next().map(str::trim) != Some("---") { return (None, None); }
    let body: Vec<&str> = lines.take_while(|line| line.trim() != "---").collect();
    let (mut name, mut description) = (None, None);
    let mut index = 0;
    while index < body.len() {
        let line = body[index];
        index += 1;
        if line.starts_with([' ', '\t']) || line.trim().is_empty() { continue; }
        let Some((key, raw_value)) = line.split_once(':') else { continue; };
        let key = key.trim();
        if !matches!(key, "name" | "description") { continue; }
        let value = raw_value.trim();
        let parsed = if value.starts_with('>') {
            let (block, consumed) = collect_block(&body[index..], true);
            index += consumed;
            block
        } else if value.starts_with('|') {
            let (block, consumed) = collect_block(&body[index..], false);
            index += consumed;
            block
        } else {
            unquote(value)
        };
        if key == "name" { name = Some(parsed); } else { description = Some(parsed); }
    }
    (name, description)
}

/// 收集块标量后续行：折叠 `>` 用空格连接（空行变换行），字面 `|` 用换行连接。
fn collect_block(rest: &[&str], folded: bool) -> (String, usize) {
    let mut raw: Vec<&str> = Vec::new();
    let mut consumed = 0;
    for line in rest {
        if line.trim().is_empty() { raw.push(""); consumed += 1; continue; }
        if !line.starts_with([' ', '\t']) { break; }
        raw.push(line);
        consumed += 1;
    }
    while raw.last().is_some_and(|line| line.is_empty()) { raw.pop(); }
    let indent = raw.iter().filter(|line| !line.is_empty())
        .map(|line| line.len() - line.trim_start().len()).min().unwrap_or(0);
    let stripped: Vec<&str> = raw.iter()
        .map(|line| if line.len() >= indent { &line[indent..] } else { line.trim_start() })
        .collect();
    if !folded { return (stripped.join("\n"), consumed); }
    let mut out = String::new();
    for (i, line) in stripped.iter().enumerate() {
        if line.is_empty() {
            out.push('\n');
        } else {
            if i > 0 && !stripped[i - 1].is_empty() { out.push(' '); }
            out.push_str(line);
        }
    }
    (out, consumed)
}

/// 去掉成对引号并处理常见的转义；无引号时原样返回。
fn unquote(value: &str) -> String {
    let bytes = value.as_bytes();
    if bytes.len() >= 2 && bytes[0] == b'"' && bytes[bytes.len() - 1] == b'"' {
        return value[1..value.len() - 1].replace("\\\"", "\"").replace("\\\\", "\\");
    }
    if bytes.len() >= 2 && bytes[0] == b'\'' && bytes[bytes.len() - 1] == b'\'' {
        return value[1..value.len() - 1].replace("''", "'");
    }
    value.to_string()
}

/// 把 Skill 转为提示词预设：`id = "skill:<slug>"`、Optimize 类、支持补充要求。
pub fn build_preset_from_skill(skill: &SkillInfo) -> PromptPreset {
    let id = if skill.id.starts_with("skill:") {
        skill.id.clone()
    } else {
        format!("skill:{}", slugify(&skill.id))
    };
    let label = if skill.name.trim().is_empty() { skill.id.clone() } else { skill.name.trim().to_string() };
    let description = if skill.description.trim().is_empty() {
        format!("按本地技能「{label}」执行")
    } else {
        skill.description.trim().to_string()
    };
    let system_prompt = format!(
        "你是技能「{label}」的执行助手。技能说明：{description}\n\
         请严格按该技能说明完成用户任务，完整保留原文中的 {{{{变量}}}} 等占位符，不要省略关键约束；\
         只输出最终可用结果，不要解释过程，不要加 Markdown 代码围栏。"
    );
    PromptPreset {
        id, label, description, kind: PresetKind::Optimize, system_prompt,
        supports_custom_instruction: true,
    }
}

fn matches_skill(skill: &SkillInfo, requested: &str) -> bool {
    skill.id == requested || format!("skill:{}", skill.id) == requested
}

/// 安装指定 Skill 为模板与插件记录（已存在则更新，幂等），单次原子落盘。
/// `skill_ids` 为空时安装扫描到的全部 Skill。
pub fn install_skills_as_templates(
    path: &Path,
    skill_ids: &[String],
    extra_roots: &[PathBuf],
) -> Result<(AppConfig, Vec<PromptPreset>), String> {
    let scanned = scan_skills(extra_roots);
    let selected: Vec<SkillInfo> = if skill_ids.is_empty() {
        scanned
    } else {
        scanned.into_iter()
            .filter(|skill| skill_ids.iter().any(|id| matches_skill(skill, id.trim())))
            .collect()
    };
    if selected.is_empty() { return Err("no matching skills found".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    let mut installed = Vec::with_capacity(selected.len());
    for skill in selected {
        let preset = build_preset_from_skill(&skill);
        if let Some(slot) = cfg.custom_presets.iter_mut().find(|p| p.id == preset.id) {
            *slot = preset.clone();
        } else {
            cfg.custom_presets.push(preset.clone());
        }
        cfg.disabled_preset_ids.retain(|id| id != &preset.id);
        if let Some(plugin) = cfg.plugins.iter_mut().find(|p| p.id == skill.id) {
            plugin.name = skill.name.clone();
            plugin.description = skill.description.clone();
            plugin.source_path = skill.source_path.clone();
            if !plugin.linked_preset_ids.contains(&preset.id) {
                plugin.linked_preset_ids.push(preset.id.clone());
            }
        } else {
            cfg.plugins.push(SkillPlugin {
                id: skill.id.clone(), name: skill.name.clone(),
                description: skill.description.clone(), source_path: skill.source_path.clone(),
                enabled: true, linked_preset_ids: vec![preset.id.clone()],
            });
        }
        installed.push(preset);
    }
    save_app_config_atomic(path, &mut cfg)?;
    Ok((cfg, installed))
}
