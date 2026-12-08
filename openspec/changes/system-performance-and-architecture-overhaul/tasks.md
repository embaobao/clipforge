# 实施计划与分批任务：system-performance-and-architecture-overhaul

> 分批次推进、每批独立提交并完成全门禁 + 真实指标验证；与 `clipforge-next-major` 协同路线见第 6 节。

## Batch 1 — 提案立项、大版本整合规划与门禁修复
- [x] B1.1 创建 `openspec/changes/system-performance-and-architecture-overhaul` 完整提案、设计、任务与 spec
- [x] B1.2 更新 `clipforge-next-major/architecture.md` 与 `tasks.md`，把按需窗口、瘦摘要读写分离、无 `osascript` 热路径与 Rust 单一焦点权威纳入大版本架构契约
- [x] B1.3 修复 `scripts/agent-map.mjs` 中未登记的 `docs/prototypes/clipforge-next-major.html` 并运行 `pnpm docs:map`，恢复 `pnpm test:unit` 全绿
- [x] B1.4 提交 Batch 1 并验证 `openspec validate --all --strict` 与 `pnpm test:unit`

## Batch 2 — Rust 热路径极致优化（DB 连接池 / 内存设置 / 采集 / 粘贴 / 唤起）
- [x] B2.1 新增 `src-tauri/src/db.rs`（≤500 行）：进程级常驻 SQLite 连接（`WAL` + `mmap_size=256MB` + `cache_size=-32MB` + `temp_store=MEMORY`），`init_schema` 进程内仅跑一次
- [x] B2.2 `src-tauri/src/settings_service/` 新增内存设置缓存（`RwLock`），写操作自动刷新，消除热路径 `read_user_settings()` 磁盘读与 JSON5 解析
- [x] B2.3 剪贴板自动采集改为 `capture(false)`（原生 `NSWorkspace` 身份，移除 500ms 超时 `osascript`）
- [x] B2.4 粘贴路径移除 `/usr/bin/open -b` 子进程 fork（改原生 `NSRunningApplication` 激活）、消除冗余 `sleep` 与 20ms 轮询，新增轻量 `record_clip_copied_in_place`（不再触发 2 次开库 + `upsert_fts` + 4 次全量 `load_clip`）
- [x] B2.5 `open_panel` 接入 `NSPasteboard.changeCount` 快速判重，剪贴板未变时零 IO 直接显窗；验证 `cargo check && cargo test`、`pnpm test:unit`、`pnpm build:web` 后提交

## Batch 3 — 存储瘦身、列表读写分离与 FTS5 重构
- [x] B3.1 新增 `get_clip_detail(id)` 命令；`search_clip_records` 支持 `summary_only` 瘦投影（截断预览文本、跳过 `representations_json`/`capture_context_json`/`source_app_icon`，IPC 体积降 >100x），MCP 与既有命令保持全量兼容
- [x] B3.2 `search_index.rs` 升级至 `SCHEMA_VERSION = 4`：FTS5 合并为单列归并截断检索（不再三倍复制 4.85 MB HTML），升级后执行一次 `VACUUM` 回收空闲页
- [x] B3.3 验证 `cargo test`（含 FTS5 与清理测试）、`pnpm test:unit` 与实测库查询基准后提交

## Batch 4 — 前端减负、按需窗口、分包懒加载与冗余清理
- [x] B4.1 `tauri.conf.json` 移除 `settings`/`onboarding` 预启动窗口，改为按需创建、关闭释放；确认相关静态门禁脚本兼容
- [x] B4.2 `src/App.tsx` 对 `ClipDetailRoute`、`AggregateRoute` 实施 `React.lazy()` 动态分包，将 1.09 MB 详情/LLM SDK 剥离出 `main` 首包（`1,731 kB → 641 kB`，降幅 63%）；`pinyin-pro` 保留同步匹配以兼容首击拼音与 `verify-keyword-suggestions` 门禁
- [x] B4.3 消除首启双发 `search_clip_records`（`usePanelBootstrap` 改 1 条存在性探测）；`normalizeClip` 去重分析；`view-clip-cache` 上限收敛为 16；`clip-search.ts` 引入 WeakMap haystack 缓存并截断（≤4000 字符）
- [x] B4.4 验证 `pnpm build:web` 首包体积降幅、`pnpm test:unit`、`cargo check` 后提交

## Batch 5 — 显隐状态机收敛、实机验证与大版本 Phase 1 对齐准备
- [x] B5.1 核对 `use-panel-show.ts` / `use-panel-blur-hide.ts` / `window/position.rs` 状态边界与全部门禁符号完整（移除 +300ms 冗余 manual 采集，保留全部既有防回归守卫）
- [x] B5.2 运行全量验证：`cargo test --lib`（91/91）、`pnpm build:web`、`pnpm test:unit`、`openspec validate --strict` 与真实库 `summary_only` 基准对比（实机沙箱/正式版 `mem:report` 与 `test:perf-panel` 待部署后复测）
- [x] B5.3 更新 `docs/BUSINESS_INDEX.md`、`docs/AGENT_MAP.md` 与 Backlog 任务状态并提交

## 整合开发路线（与 `clipforge-next-major` 衔接）
1. **M0（本次立即执行）**：完成 Batch 1–5 性能重构与减负，将常驻内存压至 `≤120MB`、热路径延迟压入 `≤45ms`、`test:unit` & `cargo test` 全绿；
2. **M1（`clipforge-next-major` Phase 1）**：基于瘦 `ClipSummary` 与零阻塞 `open_panel` 接入 `ring-navigation` + `transform-actions` + 内联分组；
3. **M2（`clipforge-next-major` Phase 2 & 3）**：按需创建 `preview` 小窗（关闭即销毁，不常驻）与懒加载详情/快速总结；
4. **M3（`clipforge-next-major` Phase 4 & 5）**：独立 `screenshot` 按需工作区 + OCR 双栏 + 插件管理 + 5-label 最终收敛。
