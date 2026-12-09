# 实施计划与分批任务：monolith-decommissioning-and-zero-exemption

> 每批纯结构拆分、零行为变更，独立验证提交（`cargo test --lib` + `pnpm test:unit` + `pnpm build:web` + `pnpm docs:map`）。

## Slice M1 — 解除「490–499 行悬崖」（为 Batch B/C/D/W 腾出安全余量）
- [ ] M1.1 拆分 `src-tauri/src/settings_service/schema.rs`（`mod.rs` 499 → ≤300）与 `settings_service/shortcut.rs`（`commands.rs` 499 → ≤360）
- [ ] M1.2 拆分 `src-tauri/src/clipboard/observe.rs`（`watcher.rs` 498 → ≤360）与 `src-tauri/src/window/dismiss.rs`（`position.rs` 482 → ≤280）
- [ ] M1.3 拆分 `DetailPreview.tsx`（490 → ≤300）与 `ClipDetailWorkspace.tsx`（492 → ≤360）
- [ ] M1.4 同步更新 `verify-panel-dismiss.mjs` / `verify-runtime-boundaries.mjs` 锚点并验证全门禁绿

## Slice M2 — `lib.rs` 第一刀：剥离 dev-only 探针与更新/诊断（8,559 → ~6,100）
- [ ] M2.1 将 `dev_open_*` 探针与嵌入式 JS 脚本迁入 `src-tauri/src/dev_probe/`（每文件 ≤450，仅 `#[cfg(debug_assertions)]`）
- [ ] M2.2 拆出 `src-tauri/src/updater.rs` 与 `src-tauri/src/diagnostics_commands.rs`
- [ ] M2.3 全量验证（含 `cargo test --lib`、`pnpm test:unit`、`pnpm docs:map`）并提交

## Slice M3 — `lib.rs` 第二刀：剪贴板存储与数据域（~6,100 → ~3,500）
- [ ] M3.1 拆出 `src-tauri/src/clips/{types,schema,mapper}.rs`
- [ ] M3.2 拆出 `src-tauri/src/clips/{capture,query,mutate,export_import,tests}.rs`
- [ ] M3.3 全量验证（确保 41 条 MCP 工具与收藏永久保护单测全绿）并提交

## Slice M4 — `lib.rs` 第三刀：平台原生层与窗口定位（~3,500 → ≤ 400）
- [ ] M4.1 拆出 `src-tauri/src/platform/{accessibility,paste}.rs`（明确 macOS / Windows / fallback 分支，直接衔接 Batch W）
- [ ] M4.2 拆出 `src-tauri/src/window/{layout,auxiliary}.rs`
- [ ] M4.3 `src-tauri/src/lib.rs` 收敛至 ≤ 400 行，从 `scripts/file-size-exemptions.json` 移除 `lib.rs`

## Slice M5 — 前端最后 2 个豁免清零与全仓硬门禁生效
- [ ] M5.1 `src/settings.tsx`（542 → ≤ 420）抽出剩余内联渲染块，移出豁免清单
- [ ] M5.2 `src/App.tsx`（791 → ≤ 450）抽出编排 hook 与面板壳组件，移出豁免清单
- [ ] M5.3 `scripts/file-size-exemptions.json` 清零为 `exempt: []`；`scripts/verify-file-size.mjs` 开启全仓 500 行硬失败 + 420 行预警
- [ ] M5.4 同步 `docs/BUSINESS_INDEX.md`、`docs/AGENT_MAP.md`、结项 `TASK-11` 并跑通双平台 CI 与 `pnpm test:perf-panel`
