//! 平台能力扩展配置段：翻译管线、截图插件与 OCR 插件的默认值。
//! 与 `app_config.rs` 同属统一配置单源；全部字段向后兼容（旧配置缺失时取默认值）。

use serde::{Deserialize, Serialize};

/// 翻译管线配置：主/备网关 id、免费降级开关、目标语言、代码注释翻译与缓存 TTL。
/// 网关只存 id，明文 API Key 由系统钥匙串托管。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct TranslateConfig {
    #[serde(alias = "primary_gateway_id")] pub primary_gateway_id: String,
    #[serde(alias = "fallback_gateway_id")] pub fallback_gateway_id: String,
    #[serde(alias = "free_fallback_enabled")] pub free_fallback_enabled: bool,
    #[serde(alias = "target_lang")] pub target_lang: String,
    #[serde(alias = "translate_code_comments")] pub translate_code_comments: bool,
    #[serde(alias = "timeout_ms")] pub timeout_ms: u64,
    #[serde(alias = "cache_ttl_days")] pub cache_ttl_days: u64,
}

impl Default for TranslateConfig {
    fn default() -> Self {
        Self {
            primary_gateway_id: "ollama".to_string(),
            fallback_gateway_id: "lmstudio".to_string(),
            free_fallback_enabled: true,
            target_lang: "zh-CN".to_string(),
            translate_code_comments: false,
            timeout_ms: 8000,
            cache_ttl_days: 30,
        }
    }
}

/// 截图插件配置：全局快捷键、保存目录与截图后动作（copy / save / pin）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct CaptureConfig {
    pub shortcut: String,
    #[serde(alias = "save_dir")] pub save_dir: String,
    #[serde(alias = "after_capture_action")] pub after_capture_action: String,
}

impl Default for CaptureConfig {
    fn default() -> Self {
        Self {
            shortcut: "Cmd+Shift+4".to_string(),
            save_dir: "~/Pictures/ClipForge".to_string(),
            after_capture_action: "copy".to_string(),
        }
    }
}

/// OCR 插件配置：识别提供方（vision / 多模态网关）、语言列表与自动复制开关。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct OcrConfig {
    pub provider: String,
    pub languages: Vec<String>,
    #[serde(alias = "auto_copy")] pub auto_copy: bool,
}

impl Default for OcrConfig {
    fn default() -> Self {
        Self {
            provider: "vision".to_string(),
            languages: vec!["zh-Hans".to_string(), "en-US".to_string()],
            auto_copy: true,
        }
    }
}
