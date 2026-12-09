# 提案：巨石文件清零与全仓 500 行硬门禁（monolith-decommissioning-and-zero-exemption）

> 状态：**提案已立项，待放行按批次执行**（2026-12-09）。
> 关联：[codebase-modularity-refactor](../codebase-modularity-refactor/proposal.md)（前期已将豁免从 7 个降到 3 个，但 `lib.rs` 仍高达 8,559 行，且 9 个活跃文件逼近 490–499 行悬崖）。

## Why

1. **巨石文件严重拖慢阅读、定位、评审与跨平台适配**：
   - `src-tauri/src/lib.rs` 目前高达 **8,559 行**（占整个 48,054 行代码库的 **17.8%**），内部混杂了 dev-only JS 探针脚本（~1,814 行）、macOS 辅助功能/粘贴模拟（~1,070 行）、剪贴板 CRUD/搜索/导入导出（~1,340 行）、SQLite Schema 与映射（~740 行）、多屏窗口定位（~1,024 行）、自动更新（~210 行）等 8 个不相关域；
   - `src/App.tsx`（791 行）与 `src/settings.tsx`（542 行）仍躺在 `file-size-exemptions.json` 豁免名单里。
2. **「490–499 行悬崖」阻塞即将开展的大版本与 Windows 兼容开发**：
   - 当前已有 9 个高频改动文件卡在 482–499 行（`settings_service/mod.rs` 499、`settings_service/commands.rs` 499、`clipboard/watcher.rs` 498、`mcp/specs.rs` 496、`ClipDetailWorkspace.tsx` 492、`DetailPreview.tsx` 490、`settings_service/write.rs` 487、`clip-model.ts` 486、`window/position.rs` 482）；
   - Batch B/C/D 与 Batch W（Windows 兼容）随便新增 5 行代码就会撞 500 行门禁，迫使开发者临时压注释、挤代码，反而劣化可读性。
3. **把豁免从 3 → 0，真正落地 AGENTS.md「单文件不超过 500 行」**：
   - 只有把豁免清单彻底清零、并将门禁升级为**全仓 500 行硬失败 + 420 行预警**，后续每次功能迭代才能保持清爽边界。

## What Changes

1. **Rust `lib.rs` 8 域彻底拆解（8,559 行 → ≤ 400 行）**：
   - `src-tauri/src/dev_probe/`：剥离 ~1,814 行 dev-only 探针与嵌入式 JS 脚本（`#[cfg(debug_assertions)]`）；
   - `src-tauri/src/clips/`：拆分为 `types.rs` / `schema.rs` / `mapper.rs` / `capture.rs` / `query.rs` / `mutate.rs` / `export_import.rs` / `tests.rs`；
   - `src-tauri/src/platform/`：拆分跨平台原生能力为 `accessibility.rs` / `paste.rs`（同步为 Batch W 的 Windows Win32 实现留好清晰隔离层）；
   - `src-tauri/src/window/`：新增 `layout.rs`（多屏 DPI 定位纯函数）、`auxiliary.rs`（按需 settings/onboarding/preview/detail 窗）、`dismiss.rs`（外部点击/失焦/幻影 blur）；
   - `src-tauri/src/updater.rs` 与 `src-tauri/src/diagnostics_commands.rs`：独立更新与诊断命令壳；
   - `src-tauri/src/lib.rs` 收敛为纯入口胶水（`mod` 声明 + `setup_app` + `run()` + `generate_handler![]`，≤ 400 行）。
2. **前端剩余 2 个豁免文件清零（≤ 450 行）**：
   - `src/settings.tsx`（542 → ≤ 420 行）：拆出剩余内联子视图/弹窗渲染器至 `src/settings/components/`；
   - `src/App.tsx`（791 → ≤ 450 行）：拆出主面板控制器编排 hook 与外壳布局组件至 `src/clipboard/`。
3. **490–499 行高危悬崖文件提前减压（全部压至 ≤ 380 行）**：
   - `settings_service/mod.rs`（499 → ~280）：抽 `settings_service/schema.rs`；
   - `settings_service/commands.rs`（499 → ~340）：抽 `settings_service/shortcut.rs`；
   - `clipboard/watcher.rs`（498 → ~360）：抽 `clipboard/observe.rs`；
   - `window/position.rs`（482 → ~260）：抽 `window/dismiss.rs`；
   - `DetailPreview.tsx`（490 → ≤ 300）& `ClipDetailWorkspace.tsx`（492 → ≤ 350）：按媒体/代码/结构化渲染器拆分。
4. **门禁升级（零豁免 + 420 行预警）**：
   - `scripts/file-size-exemptions.json` 清零为 `exempt: []`；
   - `scripts/verify-file-size.mjs` 对全仓所有 `.rs/.ts/.tsx` 生效 500 行硬失败，并在 > 420 行时输出提前预警；
   - 同步迁移 `verify-runtime-boundaries.mjs` 等脚本的源码定位锚点，保持 41 条 MCP 工具、全部 Tauri command 签名与 99+ 条 Rust 单测零行为变更。

## 明确不做

- 本提案为**纯结构解耦重构**，不改变任何功能行为、IPC 命令名、MCP 41 工具契约、数据库 schema 或 UI 视觉；
- 不引入重型新依赖或过度抽象的 trait/DI 框架，只按现有业务域做清晰模块拆分；
- 不阻塞紧急 bugfix；每个切片独立提交、独立通过全量门禁，可随时中断或并行推进 Batch B/C/D/W。

## 验收判据

1. `scripts/file-size-exemptions.json` 中 `exempt` 数组为空（`0` 个豁免文件）；
2. 全仓所有 `.rs` / `.ts` / `.tsx` 单文件 ≤ 500 行，`src-tauri/src/lib.rs` ≤ 400 行，`src/App.tsx` ≤ 450 行，`src/settings.tsx` ≤ 450 行；
3. 9 个 490+ 行高危悬崖文件全部压至 ≤ 380 行；
4. `cargo test --lib`、`pnpm test:unit`、`pnpm build:web`、`pnpm verify:motion`、`node scripts/check-i18n-keys.mjs`、`openspec validate --all --strict`、`pnpm test:perf-panel` 与 `macos-latest` / `windows-latest` CI 全绿；
5. `docs/BUSINESS_INDEX.md` 与 `docs/AGENT_MAP.md` 同步完成。
