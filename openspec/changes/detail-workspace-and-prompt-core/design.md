# 设计说明：detail-workspace-and-prompt-core

## 1. 架构总览（当下提速 + 未来迁 macOS 原生）

```text
┌───────────────────────────┐   ┌──────────────────────────────────────┐
│ Tauri WebView 薄壳 (当前) │   │ macOS 原生薄壳 (未来 P3: SwiftUI)    │
│ - main (420×400 常驻)     │   │ - NSPanel 快速面板                   │
│ - detail (820×620 按需)   │   │ - 原生 Prompt 浮窗 / Quick Look      │
└─────────────┬─────────────┘   └──────────────────┬───────────────────┘
              │ Tauri Command / Channel            │ UniFFI (.xcframework) 或 IPC
              ▼                                    ▼
┌──────────────────────────────────────────────────────────────────────┐
│ Rust 共享内核 (src-tauri/src/prompt_optimizer/ → crates/clipforge-core)│
│ - presets.rs: 4+1 预设模板 Schema（JSON5/serde）                     │
│ - guard.rs: 占位符提取/丢失校验 + 敏感凭据检测与脱敏（纯函数）        │
│ - stream.rs: reqwest 0.13 + eventsource-stream SSE 流式适配器        │
│ - diff.rs: similar 行级/词级结构化 Diff hunks                        │
│ - runner.rs: CancellationToken 取消、代际防竞态、脱敏错误码           │
└──────────────────────────────────────────────────────────────────────┘
```

关键边界：
- **前端分包隔离**：`vite.config.ts` 新增 `detail: detail.html` 入口；CodeMirror 6、`streamdown`、`shiki/core`、`@git-diff-view/react` 仅允许被 `detail` 入口引用，由静态检查确认不进入 `main` bundle。
- **跨端单源**：提示词优化的预设、变量校验、脱敏检测、流式状态机与 Diff 计算全部放在 Rust 层；React UI 与未来 SwiftUI 均只消费同一套事件与数据结构。

## 2. 详情工作区性能与交互设计

### 2.1 缓存与去耦合（S1）
- `src/workspace/components/detail/detail-cache.ts`：纯内存 LRU（容量 `32`），键为 `${clipId}:${updatedAt ?? ""}`，提供 `get` / `set` / `invalidate` / `clear`。
- `src/workspace/components/detail/use-detail-clip.ts`：
  - 入参：当前 `summaryClip`、`prevClip`、`nextClip`；
  - 优先读 LRU 缓存，未命中再调用 `get_clip_detail(id)`，**不写回主列表 `clips` 状态**（仅维护详情局部态）；
  - 切换稳定后空闲预取 `prev` / `next` 各 1 条（不抢前台渲染帧）；
  - 保存正文/标签后显式 `invalidate(clipId)` 并通知列表刷新对应摘要项。

### 2.2 模块拆分与零强制卸载（S2）
- 拆分目标（遵守 500 行硬门禁，压至 ≤ 300 行）：
  - `ClipDetailWorkspace.tsx`：顶层编排与离开保护（复用 `detail-leave-guard`）；
  - `detail/detail-content-body.tsx`：浏览/编辑/Diff 内容主体与渲染注册表分发；
  - `detail/detail-layout-shell.tsx`：顶栏（36px）+ 可收起左栏（当前筛选上下文前 20 条，`⌘\` 切换）+ 主区唯一滚动容器 + 底栏（40px）；
  - `detail/preview-*.tsx`：从 `DetailPreview.tsx` 拆出 Markdown/Code、JSON/SmartFormat、Image/File、Html/Link 预览模块。
- 移除 `key={`${clip.id}:${mode}`}` 强制卸载与 render 期 ref 突变；切态/切条用 CSS `data-detail-mode` + GPU-only `transform`/`opacity`（`140ms` `cubic-bezier(0.23, 1, 0.32, 1)`，兼容 `prefers-reduced-motion`）。

### 2.3 三方库选型与约束（S3）
- **CodeMirror 6**：仅加载 `view` / `state` / `language` / `commands` / `lang-markdown` / `lang-json`，按需扩展 JS/TS/Python/Rust/SQL；保留 `⌘S` 保存、`Esc` 退出与 `detail-leave-guard` 联动。
- **Markdown 渲染**：优先 `streamdown`（内置流式未闭合块补全与已完成块 memo）；如遇兼容或体积超标，回退 `react-markdown` + `remark-gfm`。
- **代码高亮**：严格使用 `shiki/core` + 按需动态导入 6–8 种高频语言 + 亮暗双主题跟随 `src/index.css` token；**禁止**全量 bundle。
- **Diff 视图**：`@git-diff-view/react`（宽窗 ≥ 760px 默认 `Side-by-Side`，窄窗自动切换 `Unified`）。

### 2.4 独立按需 `detail` 宽窗（S4）
- 窗体规格：`label = "detail"`，默认 `820×620`（最小 `680×520`），按需通过 `WebviewWindowBuilder` 创建，关闭即销毁，零常驻 WebContent 内存。
- 复用 `src-tauri/src/window/` 既有代际号抢占与外部显隐规范；与 `main` 面板通过 Tauri event（`detail:open-clip`、`detail:clip-updated`）与 SQLite 单源通信，不共享 React 上下文。

## 3. 提示词优化 Rust 内核设计（阶段 2）

### 3.1 事件与命令契约
- Tauri Commands：
  - `prompt_optimize_list_presets() -> Vec<PromptPreset>`
  - `prompt_optimize_inspect(content: String) -> PromptInspectReport`（本地零成本：占位符列表 + 疑似敏感凭据命中）
  - `prompt_optimize_start(req: PromptOptimizeRequest, on_event: Channel<PromptOptimizeEvent>) -> Result<String, String>`（返回 `requestId`）
  - `prompt_optimize_cancel(request_id: String) -> Result<bool, String>`
- `PromptOptimizeEvent`（标签联合 `#[serde(tag = "type")]`）：
  - `started { requestId, model, presetId, sentChars, totalChars, truncated }`
  - `delta { requestId, text }`
  - `done { requestId, optimizedContent, durationMs, missingPlaceholders }`
  - `error { requestId, code, safeMessage }`（脱敏，绝不含 API Key、完整 URL 凭据或堆栈）

### 3.2 内置预设与单次变换动作
- 提示词优化 4+1 预设：`structured`（5-slot）、`concise`、`en_rewrite`、`code_debug`、`custom`（支持 `{{content}}` 变量）。
- 同核剪贴板原子变换（按 `payloadKind` 智能排序推荐）：`summarize_todos`（摘要/待办）、`explain_error`（报错定位）、`explain_structured`（JSON/SQL/命令说明）、`translate_zh_en`（中⇄英翻译）。

### 3.3 安全三出口与 Provenance
- **直接复制**：写剪贴板（走既有写回抑制通道），原条目不变；
- **另存为新条目并永久收藏**：新增记录并设 `favorite = 1`，写入 `metadata.provenance = { source: "ai.prompt_optimizer", presetId, parentClipId }`；
- **替换草稿 / 原条目**：进 `Side-by-Side` Diff，展示 `missingPlaceholders` 警告，确认后才走既有更新通道。

### 3.4 第三方 Rust 依赖边界
- 复用已有 `reqwest = "0.13"`（开启 `stream` feature）+ `futures = "0.3"` + `serde_json = "1"`；
- 新增轻量依赖：`eventsource-stream`（SSE 解析）、`similar`（行/词级 diff）、`tokio-util`（`CancellationToken`）；
- `genai` 列为可选评估项：仅在需原生兼容非 OpenAI 协议端点且无依赖冲突时启用，否则直接维护 ~150 行 OpenAI 兼容 SSE 适配器；
- 暂不引入 `rig-core` 与 `uniffi`（`uniffi` 留待阶段 3 启动时接入）。

## 4. 风险与回滚

- **风险 1：三方库误打进 `main` 包** → 构建后检查 `dist/assets/` 下 `main` 入口 chunk 体积与引用图，必要时加静态验证断言。
- **风险 2：CodeMirror 与全局键盘快捷键冲突** → 编辑器聚焦时确保 `E`/`J`/`K`/`Space`/`Esc`/`⌘S` 正确分级拦截，复用 `isEditableTarget` 与 `detail-leave-guard`。
- **风险 3：`reqwest` `stream` / `eventsource-stream` 兼容性** → 阶段 2 先在隔离单测里跑通 SSE 分片与取消测试再接 UI。
- **回滚策略**：阶段 1（S1–S4）与阶段 2 独立提交；出现性能或稳定性回归时可按切片回退，或通过路由开关临时切回原视图。
