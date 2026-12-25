//! Agent Onboard 统一配置单源：原生端 `app-config.json` 的模型、默认值、原子读写与按域更新。
//! 网关配置不含明文密钥字段；加载时兼容旧 `prompt-config.json` 预设并保留告警信息。

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::presets::{find_preset, PromptPreset};
use crate::prompt_config::{merged_presets, PromptProfileConfig};

pub use crate::app_config_ext::{CaptureConfig, OcrConfig, TranslateConfig};

/// 统一配置版本号。
pub const APP_CONFIG_VERSION: u32 = 1;
/// 默认通道：omp Agent。
pub const DEFAULT_CHANNEL: &str = "agent:omp";

/// 自动场景规则：描述某类剪贴板内容命中后建议使用哪个预设、是否自动执行。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoSceneRule {
    pub id: String,
    pub label: String,
    /// 场景匹配类别（如 prompt / secret / todo）。
    #[serde(default)] pub match_kind: String,
    #[serde(default)] pub preset_id: String,
    #[serde(default = "default_true")] pub enabled: bool,
    #[serde(default)] pub auto_run: bool,
}

impl AutoSceneRule {
    /// 构造一条默认行为（启用但不自动执行）的场景规则。
    fn new(id: &str, label: &str, match_kind: &str, preset_id: &str) -> Self {
        Self {
            id: id.into(), label: label.into(), match_kind: match_kind.into(),
            preset_id: preset_id.into(), enabled: true, auto_run: false,
        }
    }
}

/// 内容分组配置：用于按规则归组剪贴板条目。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GroupConfig {
    #[serde(default)] pub id: String,
    #[serde(default)] pub name: String,
    #[serde(default)] pub rule: String,
}

/// 网关元数据：**结构中不存在 api_key 字段**，明文密钥由系统钥匙串托管。
/// 反序列化时未知字段（如 `apiKey`）会被忽略，绝不落盘。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GatewayConfig {
    #[serde(default)] pub id: String,
    #[serde(default)] pub name: String,
    #[serde(default)] pub model: String,
    #[serde(default)] pub url: String,
    #[serde(default)] pub is_default: bool,
    #[serde(default)] pub requires_key: bool,
}

/// 已安装的本地 Skill 插件记录：指向源目录并关联生成的提示词预设。
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SkillPlugin {
    #[serde(default)] pub id: String,
    #[serde(default)] pub name: String,
    #[serde(default)] pub description: String,
    #[serde(default)] pub source_path: String,
    #[serde(default = "default_true")] pub enabled: bool,
    #[serde(default)] pub linked_preset_ids: Vec<String>,
}

/// 原生端统一应用配置（camelCase 序列化）；`warning` 只用于进程内读取告警，不落盘。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AppConfig {
    pub version: u32,
    pub revision: u64,
    pub default_channel: String,
    pub one_click_template: bool,
    pub auto_copy_result: bool,
    pub redact_before_send: bool,
    pub auto_scenes: Vec<AutoSceneRule>,
    pub groups: Vec<GroupConfig>,
    pub gateways: Vec<GatewayConfig>,
    pub custom_presets: Vec<PromptPreset>,
    pub disabled_preset_ids: Vec<String>,
    pub plugins: Vec<SkillPlugin>,
    pub onboarded: bool,
    pub onboarded_at: Option<String>,
    /// 是否允许采集敏感内容（默认 false：敏感内容不入库）。
    pub capture_sensitive_enabled: bool,
    /// 是否采集图片。
    pub capture_images_enabled: bool,
    /// 是否采集文件路径。
    pub capture_files_enabled: bool,
    /// 是否采集 HTML/RTF 富文本。
    pub capture_rich_text_enabled: bool,
    /// 排除采集的 App bundle id 列表（密码管理器等）。
    pub excluded_bundle_ids: Vec<String>,
    /// 普通条目保留上限（超出后最旧非收藏条进回收站）。
    pub max_stored_items: usize,
    /// 回收站保留天数（超出后非收藏条硬删）。
    pub trash_retention_days: u64,
    /// 是否启用每日自动备份。
    pub auto_backup_enabled: bool,
    /// 是否开机自启动。
    pub launch_at_login: bool,
    /// 是否对敏感内容做隐私遮罩。
    pub privacy_mask_sensitive: bool,
    /// 是否暂停监听剪贴板。
    pub listen_paused: bool,
    /// 翻译管线配置（目标语言、网关 id、缓存 TTL；不存明文 Key）。
    #[serde(default)] pub translate: TranslateConfig,
    /// 截图插件配置（快捷键、保存目录、截图后动作）。
    #[serde(default)] pub capture: CaptureConfig,
    /// OCR 插件配置（识别提供方、语言、自动复制）。
    #[serde(default)] pub ocr: OcrConfig,
    /// 外部请求代理地址；本地回环地址始终免代理。
    #[serde(default, alias = "proxy_url")] pub proxy_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")] pub warning: Option<String>,
}

fn default_true() -> bool { true }

impl Default for AppConfig {
    fn default() -> Self {
        Self {
            version: APP_CONFIG_VERSION,
            revision: 0,
            default_channel: DEFAULT_CHANNEL.to_string(),
            one_click_template: true,
            auto_copy_result: true,
            redact_before_send: true,
            auto_scenes: vec![
                AutoSceneRule::new("prompt", "提示词优化", "prompt", "structured"),
                AutoSceneRule::new("secret", "敏感信息检查", "secret", ""),
                AutoSceneRule::new("todo", "待办提取", "todo", "summarize_todos"),
            ],
            groups: Vec::new(),
            gateways: Vec::new(),
            custom_presets: Vec::new(),
            disabled_preset_ids: Vec::new(),
            plugins: Vec::new(),
            onboarded: false,
            onboarded_at: None,
            capture_sensitive_enabled: false,
            capture_images_enabled: true,
            capture_files_enabled: true,
            capture_rich_text_enabled: true,
            excluded_bundle_ids: vec![
                "com.1password.1password".to_string(),
                "com.agilebits.onepassword7".to_string(),
                "com.apple.keychainaccess".to_string(),
                "com.bitwarden.desktop".to_string(),
                "org.keepassxc.keepassxc".to_string(),
            ],
            max_stored_items: 5000,
            trash_retention_days: 30,
            auto_backup_enabled: true,
            launch_at_login: false,
            privacy_mask_sensitive: true,
            listen_paused: false,
            translate: TranslateConfig::default(),
            capture: CaptureConfig::default(),
            ocr: OcrConfig::default(),
            proxy_url: None,
            warning: None,
        }
    }
}

/// 默认原生配置路径：尊重 `CLIPFORGE_NATIVE_CONFIG`，否则 `~/Library/Application Support/ClipForgeNative/app-config.json`。
pub fn default_app_config_path() -> PathBuf {
    if let Some(path) = std::env::var_os("CLIPFORGE_NATIVE_CONFIG") {
        if !path.is_empty() { return PathBuf::from(path); }
    }
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("."));
    home.join("Library").join("Application Support").join("ClipForgeNative").join("app-config.json")
}

fn default_with_warning(message: String) -> AppConfig {
    AppConfig { warning: Some(message), ..AppConfig::default() }
}

/// 读取统一配置：文件不存在时尝试从同目录 `prompt-config.json` 迁移自定义/禁用预设；
/// JSON 损坏或读取失败安全回退默认值，并在 `warning` 中记录原因。
pub fn load_app_config(path: &Path) -> AppConfig {
    match fs::read_to_string(path) {
        Ok(text) => match serde_json::from_str::<AppConfig>(&text) {
            Ok(mut cfg) => {
                if cfg.version == 0 { cfg.version = APP_CONFIG_VERSION; }
                if cfg.default_channel.trim().is_empty() { cfg.default_channel = DEFAULT_CHANNEL.to_string(); }
                cfg.warning = None;
                cfg
            }
            Err(err) => default_with_warning(format!("invalid app config json: {err}")),
        },
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => migrate_from_prompt_config(path),
        Err(err) => default_with_warning(format!("failed to read app config: {err}")),
    }
}

/// 同目录旧版 `prompt-config.json` 迁移：只读取预设与禁用列表，不改写原文件。
fn migrate_from_prompt_config(path: &Path) -> AppConfig {
    let legacy_path = path.with_file_name("prompt-config.json");
    if !legacy_path.is_file() { return AppConfig::default(); }
    let legacy = crate::prompt_config::load_config(&legacy_path);
    let mut cfg = AppConfig::default();
    cfg.custom_presets = legacy.custom_presets;
    cfg.disabled_preset_ids = legacy.disabled_preset_ids;
    if let Some(warning) = legacy.warning {
        cfg.warning = Some(format!("legacy prompt-config.json: {warning}"));
    }
    cfg
}

fn temp_path_for(path: &Path) -> PathBuf {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("app-config.json");
    path.with_file_name(format!(".{name}.{}.{nanos}.tmp", std::process::id()))
}

/// 原子保存统一配置（tmp + rename）：成功后 `revision` 单调 +1；失败不改动入参。
pub fn save_app_config_atomic(path: &Path, cfg: &mut AppConfig) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("failed to create config dir: {e}"))?;
        }
    }
    let mut persisted = cfg.clone();
    persisted.warning = None;
    persisted.version = persisted.version.max(APP_CONFIG_VERSION);
    persisted.revision = persisted.revision.saturating_add(1);
    let text = serde_json::to_string_pretty(&persisted)
        .map_err(|e| format!("serialize app config: {e}"))?;
    let tmp = temp_path_for(path);
    fs::write(&tmp, text.as_bytes()).map_err(|e| format!("write temp app config: {e}"))?;
    if let Err(err) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("replace app config failed: {err}"));
    }
    *cfg = persisted;
    Ok(())
}

/// 合并后的预设列表：内置预设为基底，自定义覆盖/追加，最后过滤禁用 id。
pub fn merged_app_presets(cfg: &AppConfig) -> Vec<PromptPreset> {
    let profile = PromptProfileConfig {
        custom_presets: cfg.custom_presets.clone(),
        disabled_preset_ids: cfg.disabled_preset_ids.clone(),
        ..PromptProfileConfig::default()
    };
    merged_presets(&profile)
}

/// 统一配置响应：`{"ok":true,"config":cfg,"presets":merged_app_presets(cfg)}`。
pub fn config_response_value(cfg: &AppConfig) -> Value {
    serde_json::json!({ "ok": true, "config": cfg, "presets": merged_app_presets(cfg) })
}

/// 允许通过 patch / onboard 写入的顶层字段；version、revision、warning 不可被外部改写。
const PATCHABLE_KEYS: &[&str] = &[
    "defaultChannel", "oneClickTemplate", "autoCopyResult", "redactBeforeSend",
    "autoScenes", "groups", "gateways", "customPresets", "disabledPresetIds",
    "plugins", "onboarded", "onboardedAt",
    "captureSensitiveEnabled", "captureImagesEnabled", "captureFilesEnabled",
    "captureRichTextEnabled", "excludedBundleIds", "maxStoredItems",
    "trashRetentionDays", "autoBackupEnabled", "launchAtLogin",
    "privacyMaskSensitive", "listenPaused",
    "translate", "capture", "ocr", "proxyUrl",
];

fn apply_patch_fields(cfg: &AppConfig, patch: &Value) -> Result<AppConfig, String> {
    let patch = patch.as_object().ok_or_else(|| "patch must be a JSON object".to_string())?;
    let mut base = serde_json::to_value(cfg).map_err(|e| format!("serialize config: {e}"))?;
    let object = base.as_object_mut().ok_or_else(|| "config is not an object".to_string())?;
    for key in PATCHABLE_KEYS {
        if let Some(value) = patch.get(*key) { object.insert((*key).to_string(), value.clone()); }
    }
    let mut next: AppConfig = serde_json::from_value(base)
        .map_err(|e| format!("invalid app config patch: {e}"))?;
    next.version = cfg.version.max(APP_CONFIG_VERSION);
    next.revision = cfg.revision;
    next.warning = None;
    Ok(next)
}

/// 按顶层字段补丁更新配置并原子落盘。
pub fn patch_app_config(path: &Path, patch_json: &Value) -> Result<AppConfig, String> {
    let cfg = load_app_config(path);
    let mut next = apply_patch_fields(&cfg, patch_json)?;
    save_app_config_atomic(path, &mut next)?;
    Ok(next)
}

fn validate_preset(preset: &PromptPreset) -> Result<(), String> {
    if preset.id.trim().is_empty() { return Err("preset id must not be empty".to_string()); }
    if preset.label.trim().is_empty() { return Err("preset label must not be empty".to_string()); }
    if preset.system_prompt.trim().is_empty() {
        return Err("preset systemPrompt must not be empty".to_string());
    }
    Ok(())
}

/// 新增或覆盖自定义预设并原子落盘（同 id 覆盖，内置 id 也可覆盖，并从禁用列表移除）。
pub fn upsert_app_preset(path: &Path, preset: PromptPreset) -> Result<AppConfig, String> {
    validate_preset(&preset)?;
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    if let Some(existing) = cfg.custom_presets.iter_mut().find(|p| p.id == preset.id) {
        *existing = preset.clone();
    } else {
        cfg.custom_presets.push(preset.clone());
    }
    cfg.disabled_preset_ids.retain(|id| id != &preset.id);
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 删除预设：自定义预设直接移除，内置预设加入禁用列表，均不存在时报错。
pub fn delete_app_preset(path: &Path, preset_id: &str) -> Result<AppConfig, String> {
    let id = preset_id.trim();
    if id.is_empty() { return Err("preset id must not be empty".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    let before = cfg.custom_presets.len();
    cfg.custom_presets.retain(|p| p.id != id);
    if cfg.custom_presets.len() == before {
        if find_preset(id).is_none() { return Err(format!("preset not found: {id}")); }
        if !cfg.disabled_preset_ids.iter().any(|x| x == id) {
            cfg.disabled_preset_ids.push(id.to_string());
        }
    }
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 新增或覆盖网关元数据（同 id 覆盖）；`is_default=true` 时自动取消其他默认网关。
pub fn upsert_gateway(path: &Path, gateway: GatewayConfig) -> Result<AppConfig, String> {
    if gateway.id.trim().is_empty() { return Err("gateway id must not be empty".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    if gateway.is_default {
        for existing in &mut cfg.gateways { existing.is_default = false; }
    }
    if let Some(slot) = cfg.gateways.iter_mut().find(|g| g.id == gateway.id) {
        *slot = gateway;
    } else {
        cfg.gateways.push(gateway);
    }
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 设置默认网关：仅允许已存在的网关 id，原子落盘。
pub fn set_default_gateway(path: &Path, gateway_id: &str) -> Result<AppConfig, String> {
    let id = gateway_id.trim();
    if id.is_empty() { return Err("gateway id must not be empty".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    if !cfg.gateways.iter().any(|g| g.id == id) {
        return Err(format!("gateway not found: {id}"));
    }
    for gateway in &mut cfg.gateways { gateway.is_default = gateway.id == id; }
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 新增或覆盖内容分组（同 id 覆盖），原子落盘。
pub fn upsert_group(path: &Path, group: GroupConfig) -> Result<AppConfig, String> {
    if group.id.trim().is_empty() { return Err("group id must not be empty".to_string()); }
    if group.name.trim().is_empty() { return Err("group name must not be empty".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    if let Some(slot) = cfg.groups.iter_mut().find(|g| g.id == group.id) {
        *slot = group;
    } else {
        cfg.groups.push(group);
    }
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 删除内容分组；不存在时报错。
pub fn delete_group(path: &Path, group_id: &str) -> Result<AppConfig, String> {
    let id = group_id.trim();
    if id.is_empty() { return Err("group id must not be empty".to_string()); }
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    let before = cfg.groups.len();
    cfg.groups.retain(|g| g.id != id);
    if cfg.groups.len() == before { return Err(format!("group not found: {id}")); }
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 开关 Skill 插件：`enabled` 为 None 时取反；找不到插件时报错。
pub fn toggle_plugin(path: &Path, skill_id: &str, enabled: Option<bool>) -> Result<AppConfig, String> {
    let id = skill_id.trim();
    let mut cfg = load_app_config(path);
    cfg.warning = None;
    let plugin = cfg.plugins.iter_mut().find(|p| p.id == id)
        .ok_or_else(|| format!("plugin not found: {id}"))?;
    plugin.enabled = enabled.unwrap_or(!plugin.enabled);
    save_app_config_atomic(path, &mut cfg)?;
    Ok(cfg)
}

/// 当前 UTC 时间的 ISO 8601 字符串（如 `2026-12-25T08:00:00Z`），零外部依赖。
fn now_iso8601() -> String {
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
        rem / 3600, (rem % 3600) / 60, rem % 60
    )
}

/// 一次性应用 Onboard 配置：模板、分组、网关元数据、默认通道与自动策略合并为单次原子写入，
/// 并设置 `onboarded=true` 与时间戳。
pub fn apply_onboard(path: &Path, payload: &Value) -> Result<AppConfig, String> {
    let cfg = load_app_config(path);
    let mut next = apply_patch_fields(&cfg, payload)?;
    if next.gateways.iter().any(|g| g.is_default && g.id.trim().is_empty()) {
        return Err("default gateway id must not be empty".to_string());
    }
    next.onboarded = true;
    next.onboarded_at = Some(now_iso8601());
    save_app_config_atomic(path, &mut next)?;
    Ok(next)
}
