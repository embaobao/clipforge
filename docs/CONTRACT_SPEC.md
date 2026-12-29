# ClipForge Native v2 契约规范（CONTRACT_SPEC）

> 本文档为 `crates/clipforge-core` 与 `apps/macos-native` 的单源接口契约快照，改动 C ABI / MCP / `app_config` / `plugin_hub` 时须按 [.agents/skills/arch-doc-sync/SKILL.md](../.agents/skills/arch-doc-sync/SKILL.md) 同步更新。

## 1. 分层与数据隔离

- **纯 Rust 核心**：`crates/clipforge-core`（无 `AppKit` / `SwiftUI` / `Tauri` / `tokio` / `reqwest` / `rquickjs` 依赖）
- **原生宿主壳**：`apps/macos-native`（SwiftUI + AppKit `NSPanel`，静态链接 `libclipforge_core.a`）
- **独立 MCP 服务**：`crates/clipforge-core/target/release/clipforge-mcp`（stdio JSON-RPC 2.0）
- **数据目录隔离**：
  - 老版生产库（**严格只读**）：`~/Library/Application Support/ClipForge/clipforge.sqlite`
  - 原生版目录：`~/Library/Application Support/ClipForgeNative/`（`clips.db`、`app-config.json`、`translate_cache.db`、`logs/events.jsonl`、`backups/`、`media/`）
  - 密钥托管：全部 API Key 仅存 macOS Keychain（`dev.clipforge.native.gateway-keys`），配置只存 `keychainAccount` 引用。

## 2. C ABI 导出符号（实测 `48` 个）

经 `nm -gU crates/clipforge-core/target/release/libclipforge_core.a | grep " _clipforge_core_" | sort` 验证：

- **基础与文本**：`version`, `string_free`, `compute_anchor`, `inspect_prompt`, `diff`, `list_presets`, `parse_todos`, `build_dispatch`
- **Agent 探测与流式执行**：`detect_agents`, `run_acp_prompt`, `run_acp_stream`, `run_pi_prompt`, `run_pi_stream`, `cancel_run`
- **预设与统一配置**：`load_prompt_config`, `save_prompt_preset`, `delete_prompt_preset`, `load_app_config`, `patch_app_config`
- **Skills / 输出校验 / MCP**：`scan_skills`, `install_skills`, `validate_output`, `mcp_list_tools`, `mcp_handle`
- **剪贴板存储（SQLite FTS5）**：`clips_init`, `clips_list`, `clips_upsert`, `clips_set_favorite`, `clips_set_group`, `clips_set_tags`, `clips_update_content`, `clips_delete`
- **回收站 / 清理 / 导出 / 备份**：`clips_trash_list`, `clips_restore`, `clips_empty_trash`, `clips_cleanup`, `clips_export_json`, `clips_import_json`, `clips_backup`
- **平台能力（翻译管线 / 审计日志 / 插件体检 / Hosts）**：`local_gateways`, `is_loopback_url`, `translate_prepare`, `translate_finish`, `log_append`, `log_recent`, `plugins_doctor`, `plugins_list`, `hosts_dispatch`

## 3. 单源 MCP 工具清单（实测 `38` 个，字典序排序）

由 `clipforge-mcp --config <path>` 的 `tools/list` 输出确认：

1. `clipf.capture`
2. `clipf.copy`
3. `clipf.delete`
4. `clipf.get`
5. `clipf.list`
6. `clipf.merge`
7. `clipf.search`
8. `clipf.update`
9. `clipforge.config.get`
10. `clipforge.config.patch`
11. `clipforge.gateways.list`
12. `clipforge.gateways.set_default`
13. `clipforge.gateways.upsert`
14. `clipforge.groups.delete`
15. `clipforge.groups.list`
16. `clipforge.groups.upsert`
17. `clipforge.hosts.apply`
18. `clipforge.hosts.backups`
19. `clipforge.hosts.delete`
20. `clipforge.hosts.list`
21. `clipforge.hosts.rollback`
22. `clipforge.hosts.toggle`
23. `clipforge.hosts.upsert`
24. `clipforge.llm.local_gateways`
25. `clipforge.logs.recent`
26. `clipforge.onboard.apply`
27. `clipforge.optimize.preview`
28. `clipforge.output.validate`
29. `clipforge.plugins.doctor`
30. `clipforge.plugins.list`
31. `clipforge.plugins.toggle`
32. `clipforge.presets.delete`
33. `clipforge.presets.list`
34. `clipforge.presets.upsert`
35. `clipforge.skills.install_as_templates`
36. `clipforge.skills.scan`
37. `clipforge.translate.cache_lookup`
38. `clipforge.translate.prepare`

## 4. 可插拔能力域（`plugin_hub.rs`）

| ID | 领域 | 执行层 | 默认状态 | 系统权限依赖 |
| --- | --- | --- | --- | --- |
| `clipboard` | 剪贴板网关 | Rust `native_store` + Swift `ClipboardWatcher` | 启用 | 辅助功能（自动回贴） |
| `translate` | 翻译网关 | Rust 管线/缓存 + Swift `URLSession`/系统框架 | 启用 | 无（远程需网络） |
| `llm` | 模型网关 | Swift SSE 直连（Ollama/LM Studio/Magpie/兼容）+ CLI | 启用 | 无（本地免 Key） |
| `capture` | 截图插件 | Swift 原生（`screencapture` / 未来 `ScreenCaptureKit`） | 启用 | 屏幕录制（按需） |
| `ocr` | OCR 插件 | Swift 原生 `Vision.VNRecognizeTextRequest` | 启用 | 无（离线内置） |
| `hosts` | Hosts 管理 | Rust `hosts`（托管区块/校验/备份回滚）+ Swift 一次授权与 `dscacheutil` | 启用 | `/etc/hosts` 一次管理员授权（可撤销） |

## 5. 本机 Apple 原生 AI / OCR 探测结果（macOS 27.3 实测）

- **`FoundationModels`**：SDK 可导入，当前设备运行时返回 `unavailable(deviceNotEligible)` → 代码必须动态探测 `SystemLanguageModel.default.availability`，可用时优先走本机模型，不可用时自动降级到本机 `Ollama :11434` / `LM Studio :1234` / `Magpie :3425` / 用户配置网关。
- **`Vision OCR`**：可用（离线中英文识别，零下载）。
- **`Translation`**：SDK 可用（macOS 15+）。
- **`NaturalLanguage`**：可用（离线语种识别）。
