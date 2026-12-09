---
id: TASK-13
title: 'Batch B: 独立悬浮预览小窗体（preview label + 多屏贴边定位 + Reference 钉住态）'
status: To Do
assignee: []
created_date: '2026-12-09 03:43'
labels:
  - next-major
  - ui
  - preview
dependencies: []
priority: high
ordinal: 13000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
替代已删除的行内 hover 浮卡，建立按需创建/销毁的独立 preview 悬浮预览小窗：紧贴主面板右侧 +8px（溢出自动翻转左侧），支持 Space 即时开关与可选 180ms 选中跟随，切条目走 get_clip_detail 增量水合与 90ms 内容淡切、不抢主面板焦点，双击 Space 钉住为桌面 Reference 窗。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Rust 新增多屏贴边定位纯函数（含 DPI 与左右翻转单测）与按需 preview 窗口命令（关闭/空闲 60s 回收）
- [ ] #2 Space 即时切换预览窗、主面板上下键切条目时内容平滑刷新且不抢键盘焦点
- [ ] #3 双击 Space 或点钉住按钮进入 Reference 态：关闭主面板后预览窗保留在桌面
- [ ] #4 cargo test、pnpm test:unit、pnpm verify:motion、pnpm test:perf-panel 全绿
<!-- AC:END -->
