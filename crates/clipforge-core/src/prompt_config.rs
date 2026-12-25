//! 提示词配置持久化：在 `presets.rs` 内置 9 预设基础上支持用户自定义覆盖/追加、
//! 禁用列表、原子写入，以及坏 JSON 安全回退默认值。

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::presets::{find_preset, list_presets, PromptPreset};

/// 当前配置版本号。
pub const CONFIG_VERSION: u32 = 1;
/// 默认 Agent：优先 omp（支持 ACP stdio）。
pub const DEFAULT_AGENT: &str = "omp";

fn default_version() -> u32 {
    CONFIG_VERSION
}

fn default_agent() -> String {
    DEFAULT_AGENT.to_string()
}

/// 可持久化提示词配置（camelCase 序列化）。
/// `warning` 仅用于进程内提示最近一次读取异常，不写入磁盘。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PromptProfileConfig {
    #[serde(default = "default_version")]
    pub version: u32,
    #[serde(default = "default_agent", alias = "default_agent")]
    pub default_agent: String,
    #[serde(default, alias = "default_model")]
    pub default_model: Option<String>,
    #[serde(default, alias = "custom_presets")]
    pub custom_presets: Vec<PromptPreset>,
    #[serde(default, alias = "disabled_preset_ids")]
    pub disabled_preset_ids: Vec<String>,
    /// 读取异常告警（如 JSON 损坏已回退默认值）；正常读取为 None。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub warning: Option<String>,
}

impl Default for PromptProfileConfig {
    fn default() -> Self {
        Self {
            version: CONFIG_VERSION,
            default_agent: default_agent(),
            default_model: None,
            custom_presets: Vec::new(),
            disabled_preset_ids: Vec::new(),
            warning: None,
        }
    }
}

fn default_with_warning(message: String) -> PromptProfileConfig {
    PromptProfileConfig {
        warning: Some(message),
        ..PromptProfileConfig::default()
    }
}

/// 读取配置：文件不存在返回默认值；JSON 损坏或读取失败返回默认值并在 `warning` 记录原因。
pub fn load_config(path: &Path) -> PromptProfileConfig {
    match fs::read_to_string(path) {
        Ok(text) => match serde_json::from_str::<PromptProfileConfig>(&text) {
            Ok(mut cfg) => {
                if cfg.version == 0 {
                    cfg.version = CONFIG_VERSION;
                }
                cfg.warning = None;
                cfg
            }
            Err(err) => default_with_warning(format!("invalid prompt config json: {err}")),
        },
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => PromptProfileConfig::default(),
        Err(err) => default_with_warning(format!("failed to read prompt config: {err}")),
    }
}

/// 同目录临时文件路径（pid + 纳秒避免并发碰撞）。
fn temp_path_for(path: &Path) -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("prompt-config.json");
    path.with_file_name(format!(".{name}.{}.{nanos}.tmp", std::process::id()))
}

/// 原子写入配置：先写同目录临时文件，再 rename 覆盖目标；自动建父目录。
pub fn save_config(path: &Path, cfg: &PromptProfileConfig) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent)
                .map_err(|e| format!("failed to create config dir: {e}"))?;
        }
    }
    let mut persisted = cfg.clone();
    persisted.warning = None;
    let text =
        serde_json::to_string_pretty(&persisted).map_err(|e| format!("serialize config: {e}"))?;
    let tmp = temp_path_for(path);
    fs::write(&tmp, text.as_bytes()).map_err(|e| format!("write temp config: {e}"))?;
    if let Err(err) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("replace config failed: {err}"));
    }
    Ok(())
}

/// 校验预设必填字段：id / label / system_prompt 去空白后非空。
fn validate_preset(preset: &PromptPreset) -> Result<(), String> {
    if preset.id.trim().is_empty() {
        return Err("preset id must not be empty".to_string());
    }
    if preset.label.trim().is_empty() {
        return Err("preset label must not be empty".to_string());
    }
    if preset.system_prompt.trim().is_empty() {
        return Err("preset systemPrompt must not be empty".to_string());
    }
    Ok(())
}

/// 新增或覆盖预设：写入 `custom_presets`（同 id 覆盖，内置 id 也可被自定义覆盖），
/// 并从禁用列表移除该 id；校验失败返回 Err 且不落盘。
pub fn upsert_preset(path: &Path, preset: PromptPreset) -> Result<PromptProfileConfig, String> {
    validate_preset(&preset)?;
    let mut cfg = load_config(path);
    cfg.warning = None;
    if let Some(existing) = cfg.custom_presets.iter_mut().find(|p| p.id == preset.id) {
        *existing = preset.clone();
    } else {
        cfg.custom_presets.push(preset.clone());
    }
    cfg.disabled_preset_ids.retain(|id| id != &preset.id);
    save_config(path, &cfg)?;
    Ok(cfg)
}

/// 删除预设：自定义预设直接移除；内置预设加入禁用列表；不存在的 id 返回 Err。
pub fn delete_preset(path: &Path, preset_id: &str) -> Result<PromptProfileConfig, String> {
    let id = preset_id.trim();
    if id.is_empty() {
        return Err("preset id must not be empty".to_string());
    }
    let mut cfg = load_config(path);
    cfg.warning = None;
    let before = cfg.custom_presets.len();
    cfg.custom_presets.retain(|p| p.id != id);
    let removed_custom = cfg.custom_presets.len() != before;
    let is_builtin = find_preset(id).is_some();
    if !removed_custom {
        if !is_builtin {
            return Err(format!("preset not found: {id}"));
        }
        if !cfg.disabled_preset_ids.iter().any(|x| x == id) {
            cfg.disabled_preset_ids.push(id.to_string());
        }
    }
    save_config(path, &cfg)?;
    Ok(cfg)
}

/// 合并预设：内置预设为基底，自定义预设同 id 覆盖或追加，最后过滤禁用 id。
pub fn merged_presets(cfg: &PromptProfileConfig) -> Vec<PromptPreset> {
    let mut merged = list_presets();
    for custom in &cfg.custom_presets {
        if custom.id.trim().is_empty() {
            continue;
        }
        if let Some(slot) = merged.iter_mut().find(|p| p.id == custom.id) {
            *slot = custom.clone();
        } else {
            merged.push(custom.clone());
        }
    }
    merged.retain(|p| !cfg.disabled_preset_ids.iter().any(|id| id == &p.id));
    merged
}

/// 恢复默认配置并落盘（清空自定义预设与禁用列表）。
pub fn reset_config(path: &Path) -> Result<PromptProfileConfig, String> {
    let cfg = PromptProfileConfig::default();
    save_config(path, &cfg)?;
    Ok(cfg)
}
