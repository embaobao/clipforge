# 提案：ClipForge 全链路性能极限重构与架构收敛（system-performance-and-architecture-overhaul）

> 状态：**已立项，分批实施中**（2026-12-08）
> 关联大版本提案：[clipforge-next-major](../clipforge-next-major/proposal.md)（功能整合对齐）
> 关联债务提案：[codebase-modularity-refactor](../codebase-modularity-refactor/proposal.md)、[app-state-store-refactor](../app-state-store-refactor/proposal.md)

## 背景与实测证据（为什么必须现在做）

基于 2026-12-08 对运行中稳定版实例（`pid 991`）与真实生产库（`clipforge.sqlite`）的零侵入测绘，当前系统在功能持续叠加后出现严重的结构性性能退化与维护熵增：

1. **内存膨胀（712.7 MB / 9 进程）**：`pnpm mem:report --json` 实测整套进程群物理内存高达 **712.7 MB**；主面板 `WebContent` 单进程 **579 MB**（`WebKit Malloc: 551 MB`），未使用的 `settings` / `onboarding` 两个隐藏窗口各自常驻一个 `WebContent`（30 MB + 23 MB）。
2. **存储与查询失衡（245 条记录 = 94 MB）**：`clips` 表 42.78 MB + `clip_fts_content` 23.41 MB + `clip_fts_data` 8.63 MB，含 20% 空闲页（`freelist_count=4817`）；单条富文本 HTML 达 4.85 MB 且在 `content`、`plain_text`、`representations_json` 三处重复存储，又被 `search_index.rs` 复制三份写入自带副本的 FTS5 表。200 条全列查询 + JSON 序列化耗时 **257.91 ms**、IPC 传输 **42.82 MB**（而列表所需的瘦摘要仅 **0.174 MB / 12.87 ms**，差 **246x**）。
3. **热路径子进程阻塞与轮询空等**：
   - `clipforge.jsonl` 累计 **118 次** `[application-context] application-context/osascript timed out after 500ms`，每次后台复制都阻塞工作线程 500ms+；
   - 粘贴路径因主面板唤起时 `window.set_focus()` 抢夺激活态，导致每次粘贴都要 fork `/usr/bin/open -b <bundle_id>` 并叠加 20ms 轮询与多段 `sleep`，实测端到端中位数 **~609 ms**（最慢 **1,071 ms**）；
   - `open_panel` 在显示窗口前无条件同步读剪贴板 + 开库写库，导致 `first-permission-dispatch` 阶段单独耗掉 **69–108 ms**（慢开窗最差 **900 ms**）。
4. **首包臃肿与前端二次全量过滤**：主面板 `main-DViWt9Sy.js` 达 **1,690.6 KB**（静态捆绑 OpenAI/Anthropic/Google LLM SDK、`pinyin-pro` 字典、两套 headless UI 与两套图标库）；`usePanelBootstrap` 与 `useSearchSnapshotQuery` 首启并发双发 200 条查询；前端 `filteredClips` 在 `useMemo` 里仍对 4.85 MB 原文拼装 haystack 做二次过滤与 `matchPinyin`。
5. **维护成本与 Bug 密度**：源码 47,328 行（`lib.rs` 8,468 行），33 个并行 `openspec/changes`；最近 100 次提交中 `fix`（21 次）超过 `feat`（18 次），且面板 blur/focus/hide 双脑跨进程状态机（Rust + JS）连续 6 次修复仍不断出现竞态。

## 目标（不牺牲任何功能、正确性、稳定性、MCP 41 条契约与跨平台能力）

1. **热路径 10x–200x 提速**：
   - 剪贴板采集热路径移除 `osascript`（改亚毫秒原生身份查询），单次采集 `< 15 ms`；
   - 粘贴端到端移除 `open -b` 子进程与冗余 `sleep/轮询`，从 `~609 ms` 压至 `< 60 ms`；
   - `open_panel` 以 `changeCount` 判定零阻塞显窗，唤起稳态 `< 25 ms`。
2. **读写分离与存储/IPC 瘦身（>100x 减流）**：
   - Rust 常驻 WAL 连接池 + `mmap_size` + 内存 `AppSettings` 缓存（消除每次 command 重连/重跑 8 条 DDL/读磁盘）；
   - 列表与搜索返回 `ClipSummary`（<1 KB/条，App 图标按 `bundle_id` 缓存不逐行下发 base64），详情/复制/粘贴按 `id` 懒加载完整载荷；
   - FTS5 仅索引单份截断纯文本列（不三倍冗余存 4.85 MB HTML），大载荷（>64 KB）外置存储或压缩，库体积降幅 `> 80%`。
3. **内存与首包减负**：
   - `settings` / `onboarding` 窗口改为按需创建、关闭即销毁，消除闲置 `WebContent` 进程；
   - 详情页/聚合页/LLM SDK/`pinyin-pro` 动态分包懒加载，主面板首包压至 `< 250 KB`；
   - 删除前端重复全量过滤、512 份重拷贝缓存与首启双发查询，目标 coalition 总内存 `≤ 120 MB`。
4. **删除不必要的工作 & 与下个大版本整合**：
   - 明确清理冗余工作（热路径 `osascript`、冗余双脑 blur 定时器、重复 DDL、前端二次过滤）；
   - 与 [clipforge-next-major](../clipforge-next-major/proposal.md) 五阶段（环形导航、预览小窗、详情/总结、独立截图+OCR 双栏+Pin、5-label 收敛与插件管理）直接完成架构整合，使新大版本建立在瘦列表、按需窗口、常驻 SQLite 与单一权威焦点控制之上。

## 明确不做

- 不削弱 [src-tauri/src/mcp/specs.rs](../../../src-tauri/src/mcp/specs.rs) 的 41 条 MCP 工具能力与 golden 断言；
- 不破坏多平台抽象（平台分支继续严格隔离在 Rust 原生层）；
- 不引入重型新运行时，不把剪贴板工具做成重型 AI 工作台。
