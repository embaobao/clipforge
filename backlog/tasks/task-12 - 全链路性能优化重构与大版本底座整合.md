---
id: TASK-12
title: 全链路性能优化重构与大版本底座整合
status: In Progress
assignee: []
created_date: '2026-12-08 03:39'
updated_date: '2026-12-08 04:15'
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
- [x] #1 Batch 1: 优化提案与大版本整合落地，openspec validate 与 pnpm test:unit 全绿
- [x] #2 Batch 2: 热路径去除 osascript 与 open -b、常驻连接池与内存设置缓存，cargo test 与 test:unit 全绿
- [x] #3 Batch 3: ClipSummary/ClipDetail 读写分离与 FTS5 去冗余，200 条列表载荷 <0.5MB、cargo test 全绿
- [x] #4 Batch 4: 辅助窗口按需创建与详情/LLM SDK/pinyin 懒加载分包，main 首包大幅瘦身、build:web 与 test:unit 全绿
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

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Batch 1 完成并提交：建立 system-performance-and-architecture-overhaul 提案，整合 clipforge-next-major，修复 agent-map 原型文档登记，openspec strict 与 pnpm test:unit 全绿。

Batch 2 完成并提交：db.rs 连接池(WAL+mmap+32MB缓存)、settings_service 内存缓存、采集去 osascript、粘贴改原生 NSRunningApplication 激活并删冗余 sleep/重复 load_clip、open_panel 接入 NSPasteboard.changeCount；90/90 cargo test 与 pnpm test:unit 与 build:web 全绿。

Batch 3 完成并提交：search_clip_records 支持 summaryOnly 瘦投影（截断<=1KB、跳过 representations/context/icon）、新增 get_clip_detail 按需补全、FTS5 升级 v4 去冗余+VACUUM；91/91 cargo test 与 pnpm test:unit 全绿。

Batch 4 完成并提交：tauri.conf.json 移除闲置 settings/onboarding 预创建窗口；App.tsx 懒加载 ClipDetailRoute/AggregateRoute，main 首包 1731kB -> 641kB (-63%)；view-clip-cache 上限 512->16；clip-search 引入 WeakMap 截断 haystack 缓存；usePanelBootstrap 去重首启 200 条查询。build:web、cargo check、test:unit 全绿。

Batch 5 完成：优化 summary_only 避免读取 representations_json 溢出页，实测 200 条载荷 42.823MB -> 0.441MB (97x)，JSON 153.95ms -> 1.01ms (152x)；同步 BUSINESS_INDEX/AGENT_MAP；91/91 cargo test、pnpm test:unit、build:web、openspec strict 全绿。未验证项：因开发构建不触碰 /Applications/ClipForge.app 稳定版，新二进制的实机 mem:report 与解锁态 test:perf-panel 待沙箱启动或显式打包部署后复测（AC #5 保留待实机复测）。
<!-- SECTION:NOTES:END -->
