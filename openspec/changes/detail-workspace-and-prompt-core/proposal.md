# 提案：详情工作区体验性能优化与跨端提示词优化内核（detail-workspace-and-prompt-core）

> 状态：**已立项提权，待放行按阶段派工实施**（2026-12-24）。
> 关联任务：`TASK-15`（原 Batch D 提权至第一优先）；关联提案：[clipforge-next-major](../clipforge-next-major/proposal.md)、[detail-page-information-architecture](../detail-page-information-architecture/proposal.md)、[monolith-decommissioning-and-zero-exemption](../monolith-decommissioning-and-zero-exemption/proposal.md)、[agent-extension-seams](../agent-extension-seams/proposal.md)。

## Why

1. **详情页空间窒息，体验与性能拖累主流程**：
   - 主面板 `main` 默认仅 `420×400`（`src-tauri/tauri.conf.json`），详情页作为内部路由 `/clip/$clipId` 挤在 `420px` 窄条内，代码/Markdown/JSON/HTML/Diff 均被压缩且嵌套 `max-h-64` / `h-72` 造成双重滚动条。
   - `ClipDetailWorkspace.tsx`（492 行）使用 `key={`${clip.id}:${mode}`}` 强制卸载重建 DOM、在 render 期直接突变 ref、`contentBody` 的 `useMemo` 依赖非稳定回调与整对象 `clip`；`DraftDiff` 的 `diffLines`（O(n·m) LCS）、`MarkdownPreview` 的 `splitMarkdownBlocks` 与 `buildSuggestedTags` 均无 memo。
   - `clip-detail-route.tsx` 水合 `get_clip_detail` 后直接 `setClips` 写回主列表数组，触发主面板整表重渲染，缺少独立 LRU 缓存与邻近条目预取。
   - `ClipDetailWorkspace.tsx`（492 行）和 `DetailPreview.tsx`（490 行）贴近 500 行硬门禁，继续迭代前必须先拆解减压。
2. **提示词优化入口深、体验弱、且无法迁移到 macOS 原生 App**：
   - 现有 `PromptOptimizerBar` 藏在 `DetailMetaRow` 最右端放大镜图标二级下拉内，仅内置 1 套硬编码 5-slot 模板，非流式、不可取消、无发送范围/模型提示、无占位符保留校验，结果切进窄列 diff 后只能替换原历史。
   - 元提示、预设、请求编排和错误语义全耦合在前端 TS 与 `@earendil-works/pi-ai` 中；未来构建 macOS 原生 App（SwiftUI / AppKit `NSPanel`）时无法直接复用，必须把核心下沉到 Rust 共享域。
3. **复用成熟轻量三方库，且严格隔离主包体积**：
   - `vite.config.ts` 已是多入口架构；新增 `detail` 入口可把编辑器/Markdown/高亮/Diff 库 100% 隔离在按需分包内，确保常驻 `main` 面板 `637kB` 主包与 `< 60MB` 内存零膨胀。

## What Changes

1. **阶段 1（最高优先 · 可直接派工 `omp` 先行交付）：详情页体验、性能与独立 `detail` 宽窗**
   - **独立 LRU 缓存与去重渲染**：新增 `detail-cache.ts`（上限 32）+ `use-detail-clip.ts` + 邻近 `prev`/`next` 预取，水合不再 `setClips` 污染主列表。
   - **拆壳与减压（联动 `monolith-decommissioning-and-zero-exemption` Slice M1.3）**：将 `ClipDetailWorkspace.tsx`（492 → ≤ 300 行）与 `DetailPreview.tsx`（490 → ≤ 300 行）按职责拆分；移除 `key={`${clip.id}:${mode}`}` 强制卸载与 render 期 ref 突变，修复 `useMemo` 依赖。
   - **阅读与编辑体验升级（仅进 `detail` 独立分包）**：解除 `max-h-64` 双重滚动条，外层唯一滚动容器；按需引入成熟轻量化三方库：
     - 编辑器：`@codemirror/view` + `state` + `language` + `lang-markdown` + `lang-json` + `commands`（或 `@uiw/react-codemirror`），替换裸 `<textarea>`；
     - Markdown 预览：`streamdown`（或静态降级 `react-markdown` + `remark-gfm`），替换手写正则 `splitMarkdownBlocks`；
     - 代码高亮：`shiki/core` 细粒度按需加载高频语言（严禁 `shiki/bundle/full`）；
     - Diff 对比：`@git-diff-view/react`（宽窗 `Side-by-Side`、窄窗 `Unified`），替换手写 LCS。
   - **独立按需 `detail` 宽窗**：新增 `detail.html`、`src/detail-main.tsx`、`src-tauri/src/window/detail.rs`，按需创建 `820×620`（最小 `680×520`）独立宽窗，关闭即销毁；顶栏常驻快捷操作，左栏可收起展示当前筛选上下文条目。
2. **阶段 2：跨端共享 `prompt_optimizer` Rust 内核与克制 Agent 赋能**
   - **Rust 内核下沉**：新增 `src-tauri/src/prompt_optimizer/`（`presets.rs`、`runner.rs`、`stream.rs`、`commands.rs`），复用现有 `reqwest 0.13`（开 `stream`）+ `eventsource-stream` + `similar` + `tokio-util`（`CancellationToken`），暂不引入重型 `rig-core`。
   - **流式契约与可取消**：统一输出 `started` / `delta` / `done` / `error`（脱敏）事件契约（Tauri `Channel` / 原生回调 / IPC 同构），支持 `cancel_prompt_optimize(requestId)` 秒级取消，防止切条目竞态覆写。
   - **场景预设、本地变量体检与三出口**：
     - 4+1 预设：结构化（5-slot）、精简去冗余、英文专业改写、代码/排障 Prompt 化、用户自定义模板（`{{content}}`）；
     - 纯本地零 Token 体检：识别 `{{var}}` / `<tag>` / `$ENV` / `{key}` 并在改写后校验是否丢失；发送前检测疑似 `sk-...` / `Bearer` / 私钥并提醒或先脱敏再发送；
     - 三出口绝不静默覆盖原历史：`直接复制` / `另存为新条目并永久收藏`（携带 `ai.prompt_optimizer` provenance 与父条目 ID、`favorite = 1`）/ `替换草稿`（进 Diff 确认）；
     - 复用同一内核支持克制的单次剪贴板变换动作（摘要/待办、日志报错解释、JSON/SQL/命令说明、中⇄英翻译），主面板 `⌘⇧O` 或 `detail` 顶栏直达。
   - **契约文档**：产出 `docs/PROMPT_OPTIMIZER_CONTRACT.md` 作为未来原生端对接依据。
3. **阶段 3（独立演进，按需启动）：macOS 原生 App 迁移路径**
   - 将 `prompt_optimizer`（及后续剪贴板/设置核心）抽离为无 Tauri 依赖的 `crates/clipforge-core`，配 `uniffi` 生成 Swift bindings + `.xcframework`，由 SwiftUI/AppKit 实现原生 `NSPanel` 提示词优化浮窗与 Quick Look 式详情预览，核心逻辑零重写复用。

## 明确不做

- 不把 ClipForge 改造成对话式 AI 工作台，AI 能力仍仅服务剪贴板高频单次变换（严守 `AGENTS.md` 产品红线）；
- 不引入 Monaco Editor（`2–3MB+`）、`@mdxeditor/editor`（`~564kB` gzip）、`shiki/bundle/full`（`~1.2MB` gzip）或重型 `rig-core`；
- 不把上述编辑/预览/Diff/高亮依赖打进 `main` 常驻主包；
- 当前提案阶段不新增重复 MCP 工具实现；若后续暴露 `clipboard.prompt.optimize`，必须在 [agent-extension-seams/tasks.md](../agent-extension-seams/tasks.md) 登记同源计数；
- 不破坏现有三态语义、`detail-leave-guard` 离开保护、`tag-only-save` 标签独立写回、四源 `tags_provenance` 与收藏永久保护。

## 验收判据

1. **性能与包体积**：`main` 主包体积不劣化（保持 `~637kB` 级别）；`detail` 独立窗口关闭即销毁、无常驻 WebContent 内存开销；`detail-cache` 命中时切条目无主列表 `setClips` 重渲染；`pnpm test:perf-panel` 维持 `show/hide ≤ 180ms`；
2. **文件行数与架构门禁**：`ClipDetailWorkspace.tsx` ≤ 300 行，`DetailPreview.tsx` ≤ 300 行，所有新增/触碰文件 ≤ 500 行；
3. **功能与交互闭环**：宽窗无双重滚动条，支持 CodeMirror 编辑、流式 Markdown 渲染、按需 Shiki 高亮与双栏/统一 Diff；提示词优化器支持流式/取消/4+1 预设/变量丢失告警/敏感脱敏提醒/三出口，不静默覆盖原历史；
4. **跨端可迁移性**：`prompt_optimizer` 无前端 TS / `@earendil-works/pi-ai` 强依赖，产出 `docs/PROMPT_OPTIMIZER_CONTRACT.md` 与稳定 JSON 事件契约；
5. **全量验证**：`pnpm build:web`、`cd src-tauri && cargo check`、`cargo test --lib`、`pnpm test:unit`、`pnpm test:boundaries`、`openspec validate detail-workspace-and-prompt-core --strict` 全部通过。
