---
id: TASK-12
title: 全链路性能优化重构与大版本底座整合
status: In Progress
assignee: []
created_date: '2026-12-08 03:39'
updated_date: '2026-12-08 03:39'
labels:
  - performance
  - architecture
dependencies: []
references:
  - openspec/changes/system-performance-and-architecture-overhaul/proposal.md
  - openspec/changes/clipforge-next-major/proposal.md
priority: high
ordinal: 12000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
实测稳定版常驻内存 712.7MB（WebContent 579MB + 闲置设置/引导窗 53MB）、245 条库 94MB、列表查询 257.9ms/42.82MB、osascript 500ms 超时 118 次、粘贴中位 609ms、main 首包 1.7MB。按第一性原理分 5 批重构：热路径去子进程、常驻 SQLite WAL+mmap+内存配置、列表读写分离与 FTS5 瘦身、按需窗口与前端懒加载分包，并与 clipforge-next-major 对齐。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Batch 1: 优化提案与大版本整合落地，openspec validate 与 pnpm test:unit 全绿
- [ ] #2 Batch 2: 热路径去除 osascript 与 open -b、常驻连接池与内存设置缓存，cargo test 与 test:unit 全绿
- [ ] #3 Batch 3: ClipSummary/ClipDetail 读写分离与 FTS5 去冗余，200 条列表载荷 <0.5MB、cargo test 全绿
- [ ] #4 Batch 4: 辅助窗口按需创建与详情/LLM SDK/pinyin 懒加载分包，main 首包大幅瘦身、build:web 与 test:unit 全绿
- [ ] #5 Batch 5: 显隐状态收敛、全量构建与实机 mem:report/perf 验证完成，文档与索引同步
<!-- AC:END -->

## Implementation Plan

<!-- SECTION:PLAN:BEGIN -->
1. Batch 1: 立项 system-performance-and-architecture-overhaul 提案并与 clipforge-next-major 整合，修复 agent-map 门禁并提交。
2. Batch 2: Rust 常驻 SQLite WAL+mmap 连接池、内存 settings 缓存、采集去 osascript、粘贴去 open -b 与多余 sleep、唤起 changeCount 零阻塞。
3. Batch 3: 列表 ClipSummary 与详情 ClipDetail 读写分离、FTS5 单列归并去冗余与 VACUUM。
4. Batch 4: 辅助窗口按需创建销毁、前端动态分包懒加载（剥离 LLM SDK 与 pinyin-pro）、清理重复查询与全量过滤。
5. Batch 5: 收敛显隐竞态、同步 BUSINESS_INDEX/AGENT_MAP 与全量实机验证。
<!-- SECTION:PLAN:END -->
