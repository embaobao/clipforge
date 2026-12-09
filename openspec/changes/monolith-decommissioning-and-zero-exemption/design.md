# 设计说明：monolith-decommissioning-and-zero-exemption

## 1. 拆分原则（零行为变更 + 跨平台自然隔离）

1. **按业务域切，不按语法类型切**：不搞 `utils.rs`/`helpers.rs` 垃圾桶；每个子模块有单一业务职责与中文文件头文档注释（保证 `pnpm locate` 精准命中）。
2. **平台分支自然隔离**：拆出 `src-tauri/src/platform/{accessibility,paste}.rs` 与 `src-tauri/src/window/dismiss.rs` 时，直接按 `#[cfg(target_os = "macos")]` / `#[cfg(target_os = "windows")]` / `#[cfg(not(...))]` 分片，直接服务后续 Batch W（Windows 兼容性专项）。
3. **命令名与序列化结构零变动**：所有 `#[tauri::command]` 函数名、入参/出参字段名（`serde(rename_all = "camelCase")`）、41 条 MCP 工具 golden 保持逐字节一致。
4. **门禁先行，逐片合入**：每切走一个模块前，先核对 `scripts/verify-*.mjs` 中的文件级断言并同步更新锚点；每次提交单独跑通 `cargo test --lib` + `pnpm test:unit` + `pnpm build:web`。

## 2. `src-tauri/src/lib.rs`（8,559 行 → ≤ 400 行）目标模块拓扑

| 目标模块 | 来源行段（参考） | 预计行数 | 职责 |
| --- | --- | --- | --- |
| `src-tauri/src/dev_probe/` | L5550–L7364 | ~1,814（拆 4–5 文件，每文件 ≤450） | 仅 `#[cfg(debug_assertions)]` 编译的 dev-open 探针与嵌入式检查脚本 |
| `src-tauri/src/clips/types.rs` | L210–L732 | ~420 | 剪贴板 DTO、查询/更新/导入导出请求与响应结构 |
| `src-tauri/src/clips/schema.rs` | L4310–L4659 | ~330 | `init_schema`、表 DDL、启动收藏自愈与版本迁移调用 |
| `src-tauri/src/clips/mapper.rs` | L4660–L5050 | ~360 | `clip_item_from_row`、内容分析、默认标签与精确指纹写回抑制 |
| `src-tauri/src/clips/capture.rs` | L1280–L1705 | ~400 | 剪贴板采集入库、设置过滤、promote 复用与延迟上下文调度 |
| `src-tauri/src/clips/query.rs` | L1725–L2010 | ~280 | `query_clip_records`、`get_clip_detail`、`search_clip_records`（含 `summary_only`） |
| `src-tauri/src/clips/mutate.rs` | L2010–L2302 | ~290 | `soft_delete`、`restore`、`hard_delete`、`update_clip_record`、`cleanup_clip_records`（含收藏永久保护） |
| `src-tauri/src/clips/export_import.rs` | L2303–L2620 | ~310 | JSON/文本/CSV/拆分文件导出与导入合并 |
| `src-tauri/src/platform/accessibility.rs` | L3239–L4030 | ~450（按平台拆 `macos.rs`/`stub.rs`） | 辅助功能权限检查、首启引导、TCC 诊断与焦点框快照 |
| `src-tauri/src/platform/paste.rs` | L733–L955, L3307–L3530 | ~380 | 目标前台应用快照/激活、`write_clipboard_item`、`paste_clipboard_item` 与模拟粘贴 |
| `src-tauri/src/window/layout.rs` | L7535–L8160 | ~420 | 多屏 DPI 换算、面板定位策略与 `save_panel_position` |
| `src-tauri/src/window/auxiliary.rs` | L2620–L2890 | ~260 | 按需创建/复用/销毁 `settings` / `onboarding`（以及后续 `preview` / `detail`）窗口 |
| `src-tauri/src/updater.rs` | L1070–L1279 | ~210 | 自动更新检查、下载、安装与忽略版本 |
| `src-tauri/src/diagnostics_commands.rs` | L2900–L3238 | ~320 | 路径/数据统计、日志查询与诊断包导出命令 |
| `src-tauri/src/lib.rs` | 入口胶水 | **≤ 380** | `mod` 声明、`setup_app`、`run()`、`generate_handler![]` |

## 3. 490–499 行高危悬崖文件减压方案

- `src-tauri/src/settings_service/mod.rs`（499 → ~280）：JSON Schema 独立到 `settings_service/schema.rs`；
- `src-tauri/src/settings_service/commands.rs`（499 → ~340）：全局快捷键注册与同步独立到 `settings_service/shortcut.rs`；
- `src-tauri/src/clipboard/watcher.rs`（498 → ~360）：`ObserveState` 与日志维护线程独立到 `clipboard/observe.rs`；
- `src-tauri/src/window/position.rs`（482 → ~260）：全局外部点击/切应用监听与 `is_phantom_blur` 独立到 `window/dismiss.rs`；
- `src/workspace/components/DetailPreview.tsx`（490 → ≤300）& `ClipDetailWorkspace.tsx`（492 → ≤350）：按渲染器与交互区拆分；
- `src/settings.tsx`（542 → ≤420）& `src/App.tsx`（791 → ≤450）：抽出剩余壳层与编排 hook 后彻底移出豁免清单。
