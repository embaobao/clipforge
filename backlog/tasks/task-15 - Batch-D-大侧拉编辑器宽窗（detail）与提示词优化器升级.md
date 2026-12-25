---
id: TASK-15
title: 'Batch D: 大侧拉编辑器宽窗（detail）与提示词优化器升级'
status: To Do
assignee: []
created_date: '2026-12-09 03:43'
updated_date: '2026-12-24 10:49'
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

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
2026-12-24：已独立立项并提权为第一优先，见 openspec/changes/detail-workspace-and-prompt-core/（proposal/design/specs/tasks）。阶段 1 聚焦详情页 LRU 缓存、巨石拆壳、独立 detail 分包轻量三方库（CodeMirror 6 / streamdown / shiki/core / @git-diff-view/react）与独立宽窗，待放行后优先派工 omp；阶段 2 下沉纯 Rust prompt_optimizer 共享内核（similar / tokio-util / eventsource-stream + reqwest 0.13），阶段 3 通过 uniffi 迁移 macOS 原生 SwiftUI 薄壳。
<!-- SECTION:NOTES:END -->
