---
id: TASK-15
title: 'Batch D: 大侧拉编辑器宽窗（detail）与提示词优化器升级'
status: In Progress
assignee:
  - '@omp'
created_date: '2026-12-09 03:43'
updated_date: '2026-12-25 06:10'
labels:
  - next-major
  - editor
  - prompt-optimizer
dependencies: []
references:
  - openspec/changes/detail-workspace-and-prompt-core/proposal.md
priority: high
ordinal: 15000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
将详情编辑从 420px 窄面板升级为独立按需宽屏大侧拉工作区（detail label，820x620，关闭销毁），并将隐藏在二级菜单里的 PromptOptimizerBar 升级为主面板快捷入口（⌘⇧O）+ 编辑器常驻工具条（4 场景预设 + 自定义模板 + 可取消 + Side-by-Side Diff 一键复制/另存永久收藏）。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 支持 ⌘E/D/行内入口平滑拉出 820x620 独立 detail 宽窗，左栏可切换上下文条目，右栏支持 Markdown 分屏/代码/JSON/Table/Notes 编辑与离开保护
- [ ] #2 提示词优化器升级为常驻工具条与主面板快捷入口，内置结构化/精简/英文改写/自定义模板 4 预设，可取消并展示发送范围
- [ ] #3 优化结果进入 Diff 对比视图，提供直接复制、另存为新条目并永久收藏（AI provenance）、替换草稿三个明确出口，绝不静默覆盖原历史
- [ ] #4 补齐模板注入、取消竞态、Diff 写回与离开保护单测，全量门禁与构建通过
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Wave 1 (omp auto/deepseek-v4.1-flash --thinking max): 详情页 S1 独立 LRU 缓存与去 setClips 污染、S2 拆解 ClipDetailWorkspace/DetailPreview（均 ≤300 行）并去强制卸载、S3 按需引入 CodeMirror 6 + streamdown(或 react-markdown+remark-gfm) + shiki/core + @git-diff-view/react 且隔离出 main 主包。
2. Wave 1 验收：build:web（检查 main chunk 零污染）、cargo check、test:unit、test:boundaries、verify:motion、verify-detail-cache.mjs、文件行数与 git diff 审查。
3. Wave 2（Wave 1 通过后派工）：S4 独立按需 detail 宽窗（820×620，关闭销毁）+ P2 Rust prompt_optimizer 共享内核（流式/取消/4+1 预设/变量体检/敏感提醒/三出口）+ 契约文档。
4. 终验：双平台编译门禁 + perf-panel 实机探针 + 更新 BUSINESS_INDEX/AGENT_MAP 与 task 结项。
<!-- SECTION:PLAN:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
2026-12-24：已独立立项并提权为第一优先，见 openspec/changes/detail-workspace-and-prompt-core/（proposal/design/specs/tasks）。阶段 1 聚焦详情页 LRU 缓存、巨石拆壳、独立 detail 分包轻量三方库（CodeMirror 6 / streamdown / shiki/core / @git-diff-view/react）与独立宽窗，待放行后优先派工 omp；阶段 2 下沉纯 Rust prompt_optimizer 共享内核（similar / tokio-util / eventsource-stream + reqwest 0.13），阶段 3 通过 uniffi 迁移 macOS 原生 SwiftUI 薄壳。

2026-12-25 Wave 1 验收通过：omp（auto/deepseek-v4.1-flash max）完成 S1–S3（20m1s 到时退出前已全部落盘，仅余临时文件 scripts/tmp-detail-smoke.tsx 已移入废纸篓）。ClipDetailWorkspace.tsx 492→229 行，DetailPreview.tsx 490→6 行（纯 re-export），main chunk 维持 637.66kB 零泄漏；build:web、test:unit（含新增 verify-detail-cache.mjs）、test:boundaries、verify:motion、agent-map、check-index 全绿。备注：异步 chunk draft-diff-view(1.1MB) 内含 highlight.js、WorkspaceCrumb(987kB/gzip 79kB) 含 mermaid 引用，可在后续 Wave 2 视需要做进一步瘦身。

2026-12-25 Wave 2 集成完成：并行派发 3 路 omp glm-5.4 max（Worker C 一次完成通过 tsc+单测；Worker A 完成 S4 独立 detail 宽窗全部 6 文件；Worker B 完成 Cargo.toml/Cargo.lock 及 presets/guard/diff/mod），协调者补齐 stream/runner/commands/tests/PROMPT_OPTIMIZER_CONTRACT.md、修复 3 处语法笔误与 guard 占位符重复包裹、接线 lib.rs 与 DetailWindowApp.tsx 提示词抽屉（⌘⇧O + 三出口）、同步 BUSINESS_INDEX 与 AGENT_MAP。main chunk 由 637.66kB 降至 506.52kB（gzip 203.34kB），build:web/test:unit/test:boundaries/verify:motion/openspec strict 全部 exit 0；S4.4 尚余实机 pnpm test:perf-panel 与 GUI 走查未跑。
<!-- SECTION:NOTES:END -->
