//! ClipForge Native v2 纯 Rust 核心库（零 Tauri 依赖）。
//!
//! 模块覆盖：多屏贴边定位、提示词预设与守卫脱敏、行级 diff、SSE 流解析、分组闭环、
//! Markdown Todo 与随记快照、外部 Agent 派发载荷、多网关路由、SQLite 兼容存储，
//! 本地 Agent CLI 探测、ACP stdio / pi CLI 运行、提示词配置持久化，
//! Agent Onboard 统一配置单源、本地 Skills 扫描、输出反吐校验、标准 MCP 注册表与 stdio 服务，
//! 以及供 Swift `CoreBridge` 调用的稳定 `extern "C"` JSON ABI。

pub mod acp_client;
pub mod agent_detect;
pub mod anchor;
pub mod app_config;
pub mod app_config_ext;
pub mod audit_log;
pub mod diff;
pub mod dispatch;
pub mod ffi;
pub mod ffi_clips;
pub mod ffi_clips_extra;
pub mod ffi_hosts;
pub mod ffi_onboard;
pub mod ffi_platform;
pub mod gateway;
pub mod groups;
pub mod guard;
pub mod hosts;
pub mod hosts_groups;
pub mod mcp_clip_tools;
pub mod mcp_hosts_tools;
pub mod mcp_registry;
pub mod native_store;
pub mod native_store_extra;
mod native_store_helpers;
pub mod notes_todo;
pub mod output_guard;
pub mod pi_runner;
pub mod platform_ops;
pub mod plugin_hub;
pub mod presets;
pub mod prompt_config;
pub mod skills_scan;
pub mod store;
pub mod stream;
pub mod stream_run;
pub mod translate_cache;
pub mod translate_mask;
pub mod translate_pipeline;
