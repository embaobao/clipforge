---
id: TASK-14
title: 'Batch C: 剪贴板分组与 Tag 快捷整理体系'
status: To Do
assignee: []
created_date: '2026-12-09 03:43'
labels:
  - next-major
  - ui
  - clipboard
dependencies: []
priority: high
ordinal: 14000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
收敛剪贴板分组（Group）、标签（Tag）与永久收藏（Favorite）体验：搜索框下提供单行轻量胶囊筛选条，多选按 G 顶部内联建组（Enter 确认 / Esc 取消 / 5s ⌘Z 撤销），行内展示最多 2 个轻量 Tag 胶囊点击即滤，收藏区支持按分组与 Tag 筛选且永久受保护。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 多选按 G 展开内联命名条，直接写入 metadata.groupId 建组并支持 5 秒内撤销，不改原正文与选中顺序
- [ ] #2 主面板与收藏视图支持单行可横滑分组/Tag 胶囊筛选与组头折叠
- [ ] #3 列表行内 Tag 胶囊点击即滤，单条支持快捷内联编辑已有标签与自动补全
- [ ] #4 新增建组/撤销/筛选纯函数单测，cargo test 与 pnpm test:unit 全绿
<!-- AC:END -->
