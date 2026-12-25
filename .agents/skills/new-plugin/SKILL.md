---
name: new-plugin
description: 在 ClipForge 原生架构中新增可插拔能力（剪贴板/翻译/模型网关/截图/OCR 或新插件域）时使用，保证同时注册能力元数据、配置段、MCP 工具、审计日志与 UI 卡片。
---

# 新增可插拔能力脚手架（new-plugin）

## 标准 5 步（缺一不可）

1. **能力注册（Rust 单源）**
   - 在 `crates/clipforge-core/src/plugin_hub.rs` 追加 `CapabilityPluginSpec`（`id`、`kind`、`title`、`version`、`description`、`default_enabled`、`requires_permission`、`mcp_tools`）。
   - 若插件需要持久化配置，在 `crates/clipforge-core/src/app_config.rs` 新增带 `#[serde(default)]` 的配置段并加入 `PATCHABLE_KEYS`（**禁止存明文 API Key**，仅存 `keychain_account`）。
2. **MCP 工具注册（单源字典序）**
   - 在 `crates/clipforge-core/src/mcp_registry.rs` 的 `tool_specs()` 追加工具规格（保持字典序与唯一性），并在 `dispatch_tool` 路由到对应纯逻辑或宿主桥接错误说明。
   - 涉及桌面宿主专有能力（截图、Vision OCR、UI 弹窗）时，headless `clipforge-mcp` 返回清晰提示而非静默降级。
3. **原生宿主执行（Swift Services）**
   - 网络、Keychain、系统权限、Vision、ScreenCaptureKit 全部放在 `apps/macos-native/Sources/ClipForgeNative/Services/`。
   - 关键调用结束时通过 `clipforge_core_log_append` 记录元数据审计事件（不记录完整正文或密钥）。
4. **设置页与图标**
   - 在 `apps/macos-native/Sources/ClipForgeNative/Views/` 按域拆分组件（单文件 `≤ 500` 行），使用统一 `SquircleIconBadge` 与 `AppModel` 绑定。
5. **测试与文档门禁**
   - 补充 Rust 单测（`crates/clipforge-core/tests/`）与 Swift 单测（`apps/macos-native/Tests/ClipForgeNativeTests/`）。
   - 执行 `arch-doc-sync` 同步 `docs/CONTRACT_SPEC.md`。
