//! 可插拔能力注册表与插件体检：覆盖 clipboard / translate / llm / capture / ocr / hosts 六大核心能力域，
//! 统一声明标题、版本、权限提示与关联 MCP 工具，供设置页与 `plugins.doctor` 查询。

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use crate::app_config::AppConfig;
use crate::mcp_registry::tool_specs;
use crate::translate_pipeline::default_local_gateways;

/// 一个能力插件规格（camelCase 序列化）；`mcp_tools` 列出该能力关联的 MCP 工具名。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CapabilityPluginSpec {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub version: String,
    pub description: String,
    pub default_enabled: bool,
    pub requires_permission: bool,
    pub mcp_tools: Vec<String>,
}

fn spec(
    id: &str,
    kind: &str,
    title: &str,
    description: &str,
    default_enabled: bool,
    requires_permission: bool,
    mcp_tools: &[&str],
) -> CapabilityPluginSpec {
    CapabilityPluginSpec {
        id: id.to_string(),
        kind: kind.to_string(),
        title: title.to_string(),
        version: env!("CARGO_PKG_VERSION").to_string(),
        description: description.to_string(),
        default_enabled,
        requires_permission,
        mcp_tools: mcp_tools.iter().map(|name| (*name).to_string()).collect(),
    }
}

/// 默认能力插件清单：剪贴板网关、翻译网关、模型网关、截图插件、OCR 插件、Hosts 插件。
pub fn default_capability_plugins() -> Vec<CapabilityPluginSpec> {
    vec![
        spec(
            "clipboard-gateway", "clipboard", "剪贴板网关",
            "剪贴板采集、检索、回收站与标签管理", true, false,
            &["clipf.list", "clipf.search", "clipf.get", "clipf.capture", "clipf.update", "clipf.delete", "clipf.copy", "clipf.merge"],
        ),
        spec(
            "translate-gateway", "translate", "翻译网关",
            "遮罩 + 缓存 + 降级链的统一翻译管线", true, false,
            &["clipforge.translate.prepare", "clipforge.translate.cache_lookup"],
        ),
        spec(
            "llm-gateway", "llm", "模型网关",
            "Ollama / LM Studio / Magpie / OpenAI 兼容模型网关", true, false,
            &["clipforge.llm.local_gateways", "clipforge.gateways.list", "clipforge.optimize.preview"],
        ),
        spec(
            "capture-plugin", "capture", "截图插件",
            "macOS 原生区域选框 / 窗口截图 / 贴图", true, true, &[],
        ),
        spec(
            "ocr-plugin", "ocr", "OCR 插件",
            "macOS Vision 离线识别 / 多模态网关", true, false, &[],
        ),
        spec(
            "hosts-plugin", "hosts", "Hosts 管理",
            "SwitchHosts 式方案管理、托管区块安全合并、自动备份回滚与 MCP 共管", true, true,
            &["clipforge.hosts.apply", "clipforge.hosts.backups", "clipforge.hosts.delete", "clipforge.hosts.list", "clipforge.hosts.rollback", "clipforge.hosts.toggle", "clipforge.hosts.upsert"],
        ),
    ]
}

/// 单个能力的体检结果：启用态、权限提示、已配置网关数与关联 MCP 工具数。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginDoctorItem {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub version: String,
    pub enabled: bool,
    pub requires_permission: bool,
    pub permission_hint: String,
    pub configured_gateways: usize,
    pub mcp_tool_count: usize,
    pub status: String,
}

/// 插件体检汇总报告。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginDoctorReport {
    pub total: usize,
    pub enabled_count: usize,
    pub needs_permission: usize,
    pub configured_gateways: usize,
    pub local_gateways: usize,
    pub mcp_tool_total: usize,
    pub plugins: Vec<PluginDoctorItem>,
}

fn permission_hint(kind: &str) -> &'static str {
    match kind {
        "clipboard" => "无需额外权限（NSPasteboard 监听）",
        "translate" | "llm" => "本地网关免权限；远程 API Key 仅存系统钥匙串",
        "capture" => "需要「屏幕录制」权限（系统设置 → 隐私与安全性 → 屏幕录制）",
        "ocr" => "macOS Vision 离线识别无需额外权限；截图识别需屏幕录制权限",
        "hosts" => "需要一次管理员授权以修改 /etc/hosts（设置 → Hosts 管理）",
        _ => "无需额外权限",
    }
}

fn capability_enabled(kind: &str, cfg: &AppConfig) -> bool {
    match kind {
        "clipboard" => !cfg.listen_paused,
        "translate" => !cfg.translate.primary_gateway_id.trim().is_empty() || cfg.translate.free_fallback_enabled,
        "llm" => !cfg.gateways.is_empty() || !default_local_gateways().is_empty(),
        "capture" => !cfg.capture.shortcut.trim().is_empty(),
        "ocr" => !cfg.ocr.provider.trim().is_empty(),
        "hosts" => true,
        _ => false,
    }
}

/// 能力插件体检：返回各能力启用态、已配置网关数、所需权限提示与关联 MCP 工具数。
pub fn plugin_doctor(cfg: &AppConfig) -> PluginDoctorReport {
    let registered: HashSet<String> = tool_specs().into_iter().map(|tool| tool.name).collect();
    let local_gateways = default_local_gateways().len();
    let mut plugins = Vec::new();
    for item in default_capability_plugins() {
        let enabled = capability_enabled(&item.kind, cfg);
        let mcp_tool_count = item.mcp_tools.iter().filter(|name| registered.contains(*name)).count();
        let configured_gateways = if matches!(item.kind.as_str(), "llm" | "translate") { cfg.gateways.len() } else { 0 };
        let status = if !enabled {
            "disabled"
        } else if item.requires_permission {
            "needs_permission"
        } else {
            "ready"
        };
        plugins.push(PluginDoctorItem {
            id: item.id,
            kind: item.kind.clone(),
            title: item.title,
            version: item.version,
            enabled,
            requires_permission: item.requires_permission,
            permission_hint: permission_hint(&item.kind).to_string(),
            configured_gateways,
            mcp_tool_count,
            status: status.to_string(),
        });
    }
    let enabled_count = plugins.iter().filter(|plugin| plugin.enabled).count();
    let needs_permission = plugins.iter().filter(|plugin| plugin.enabled && plugin.requires_permission).count();
    let mcp_tool_total = plugins.iter().map(|plugin| plugin.mcp_tool_count).sum();
    PluginDoctorReport {
        total: plugins.len(),
        enabled_count,
        needs_permission,
        configured_gateways: cfg.gateways.len(),
        local_gateways,
        mcp_tool_total,
        plugins,
    }
}
