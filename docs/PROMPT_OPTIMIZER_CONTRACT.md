# Prompt Optimizer 跨端契约（docs/PROMPT_OPTIMIZER_CONTRACT.md）

> 单一事实源：`src-tauri/src/prompt_optimizer/`（未来抽离为无 Tauri 依赖的 `crates/clipforge-core`，经 UniFFI 暴露给 macOS 原生 SwiftUI/AppKit `NSPanel`）。

## 1. Tauri 命令清单

| 命令 | 入参 | 返回 | 说明 |
| --- | --- | --- | --- |
| `prompt_optimize_list_presets` | 无 | `PromptPreset[]` | 返回内置 4+1 优化预设与 4 个原子变换预设 |
| `prompt_optimize_inspect` | `{ content: string }` | `PromptInspectReport` | 本地零 Token 预检（占位符 + 脱敏凭据 + 总字符数） |
| `prompt_optimize_start` | `{ req: PromptOptimizeRequest, onEvent: Channel<PromptOptimizeEvent> }` | `string` (`requestId`) | 启动流式优化（沿用前端传入的 `requestId`，未传则生成 `po_<n>`） |
| `prompt_optimize_cancel` | `{ requestId: string }` | `boolean` | 秒级触发 `CancellationToken` 中断在途请求 |

## 2. 数据结构（camelCase JSON）

- `PromptPreset`: `{ id, label, description, kind: "optimize" | "transform", systemPrompt, supportsCustomInstruction }`
  - 优化预设（5）：`structured`、`concise`、`en_rewrite`、`code_debug`、`custom`（支持 `{{content}}`）
  - 变换预设（4）：`summarize_todos`、`explain_error`、`explain_structured`、`translate_zh_en`
- `PromptInspectReport`: `{ placeholders: string[], secrets: { kind, maskedPreview, offset }[], totalChars: number }`
  - `maskedPreview` 最多保留前 `len/3`（上限 6）字符，绝不回传完整秘钥。
- `PromptOptimizeRequest`: `{ requestId?, clipId?, content, presetId, customInstruction?, providerId?, redactBeforeSend?, maxChars? }`

## 3. 事件联合体（`PromptOptimizeEvent`，`#[serde(tag = "type", rename_all = "camelCase")]`）

- `started`: `{ type: "started", requestId, model, presetId, sentChars, totalChars, truncated }`
- `delta`: `{ type: "delta", requestId, text }`
- `done`: `{ type: "done", requestId, optimizedContent, durationMs, missingPlaceholders }`（`missingPlaceholders` 保留原文占位符形态，如 `{{var}}` / `<tag>` / `$ENV`）
- `error`: `{ type: "error", requestId, code, safeMessage }`（全部脱敏）
- `cancelled`: `{ type: "cancelled", requestId }`

## 4. 错误码

`unknown_preset` · `empty_content` · `http_client_init` · `auth_failed` · `endpoint_not_found` · `rate_limited` · `upstream_error` · `request_failed` · `timeout` · `network_error` · `stream_error` · `empty_response`

## 5. 三出口与原生 SwiftUI 迁移映射

- 三个明确非破坏性出口：**直接复制**、**另存为新条目并永久收藏**（`favorite = 1` + `metadata.provenance = { source: "ai.prompt_optimizer", presetId, parentClipId }`）、**替换草稿（进 Diff）**。
- 未来阶段 3（SwiftUI / `NSPanel`）映射：

| Rust Core 函数 | UniFFI / Swift 映射 |
| --- | --- |
| `list_presets()` | `PromptCore.listPresets() -> [PromptPreset]` |
| `inspect_prompt(content)` | `PromptCore.inspectPrompt(_ content: String) -> PromptInspectReport` |
| `compute_line_diff(a, b)` | `PromptCore.computeLineDiff(_ baseline: String, _ next: String) -> [DiffLine]` |
| `run_optimize_stream(...)` | `PromptCore.startOptimize(req:, listener: PromptEventListener)` |
| `cancel_request(request_id)` | `PromptCore.cancelOptimize(requestId:)` |
