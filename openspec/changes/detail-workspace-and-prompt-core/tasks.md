# 实施任务清单：detail-workspace-and-prompt-core

> 关联任务：`TASK-15`（已提权为第一优先）。阶段 1 可直接派工 `omp` 先行落地，每切片独立验证：`pnpm build:web`、`cd src-tauri && cargo check`、`cargo test --lib`、`pnpm test:unit`、`pnpm test:boundaries`。

## 阶段 1 — 详情页体验、性能、三方库与独立宽窗（优先派工 `omp`）

### S1：缓存与去重渲染
- [x] S1.1 新增 `src/workspace/components/detail/detail-cache.ts`（LRU 容量 32，键含 `clipId + updatedAt`，含 `get/set/invalidate/clear` 单测）
- [x] S1.2 新增 `src/workspace/components/detail/use-detail-clip.ts`（局部水合 + 加载骨架/重试 + 空闲预取 `prev/next` 各 1 条）
- [x] S1.3 改造 `src/clipboard/components/clip-detail-route.tsx`，停止在 `get_clip_detail` 水合后 `setClips` 回写主列表

### S2：巨石拆壳与去强制卸载（联动 `monolith-decommissioning-and-zero-exemption` M1.3）
- [x] S2.1 拆分 `src/workspace/components/ClipDetailWorkspace.tsx`（492 → ≤ 300 行），抽出 `detail-content-body.tsx` 与 `detail-layout-shell.tsx`
- [x] S2.2 拆分 `src/workspace/components/DetailPreview.tsx`（490 → ≤ 300 行）为按类型子模块
- [x] S2.3 移除 `key={clip.id:mode}` 强制卸载与 render 期 ref 突变；修复 `useMemo` 依赖并对 `buildSuggestedTags` 做 memo

### S3：轻量化三方库分包引入与阅读/编辑升级（仅进 `detail` 分包）
- [x] S3.1 引入 CodeMirror 6（`view`/`state`/`language`/`commands`/`lang-markdown`/`lang-json`），升级 `md-editor.tsx` 并兼容 `detail-leave-guard`
- [x] S3.2 引入 `streamdown`（或静态降级 `react-markdown` + `remark-gfm`）替换正则 `splitMarkdownBlocks`
- [x] S3.3 引入 `shiki/core` 细粒度按需加载高频语言（严禁 `shiki/bundle/full`），随亮暗主题切换
- [x] S3.4 引入 `@git-diff-view/react` 替换手写 LCS `diffLines`，实现宽窗 `Side-by-Side` / 窄窗 `Unified` 自适应
- [x] S3.5 解除 `max-h-64`/`h-72` 双重滚动条；构建验证以上库零进入 `main` 入口 chunk

### S4：独立按需 `detail` 宽窗
- [x] S4.1 `vite.config.ts` 新增 `detail: detail.html` 入口，新建 `detail.html` 与 `src/detail-main.tsx`
- [x] S4.2 新增 `src-tauri/src/window/detail.rs`：按需创建 `820×620`（最小 `680×520`）宽窗、关闭销毁、代际号显隐与上下文同步事件
- [x] S4.3 实现可收起左栏（`⌘\`）展示当前筛选上下文前 20 条，顶栏常驻快捷操作与翻条
- [ ] S4.4 跑通 `pnpm build:web`、`cargo check`、`cargo test --lib`、`pnpm test:unit`、`pnpm test:perf-panel`（`show/hide ≤ 180ms`）

## 阶段 2 — Rust 共享提示词优化内核与克制 Agent 赋能
- [x] P2.1 引入轻量 Rust 依赖 `similar`、`tokio-util`（`CancellationToken`）、`eventsource-stream`（复用 `reqwest 0.13` 开启 `stream`）
- [x] P2.2 新建 `src-tauri/src/prompt_optimizer/{mod,presets,guard,diff,stream,runner,commands}.rs`，实现 4+1 预设与单次剪贴板变换动作（摘要待办、报错解释、JSON/SQL/命令说明、中⇄英翻译）
- [x] P2.3 实现本地零 Token 占位符提取/丢失校验与疑似敏感凭据检测/脱敏提醒（含 Rust 单测）
- [x] P2.4 接入 `prompt_optimize_start` / `prompt_optimize_cancel` / `prompt_optimize_inspect` / `prompt_optimize_list_presets`（脱敏错误码、SSE 分片与取消竞态单测）
- [x] P2.5 详情页顶栏常驻「优化提示词」按钮 + 主面板 `⌘⇧O` 直达；Diff 视图落地三出口（直接复制 / 另存永久收藏带 provenance / 替换草稿）
- [x] P2.6 编写 `docs/PROMPT_OPTIMIZER_CONTRACT.md` 跨端契约文档，同步 `docs/BUSINESS_INDEX.md` 与 `docs/AGENT_MAP.md`

## 阶段 3 — macOS 原生 App 迁移准备（按需启动）
- [ ] P3.1 将 `prompt_optimizer` 抽离为无 Tauri 依赖的 `crates/clipforge-core`
- [ ] P3.2 接入 `uniffi` 生成 Swift bindings + `.xcframework` 构建脚本
- [ ] P3.3 构建 SwiftUI/AppKit 原生 `NSPanel` 提示词优化浮窗与 Quick Look 详情预览薄壳验证
