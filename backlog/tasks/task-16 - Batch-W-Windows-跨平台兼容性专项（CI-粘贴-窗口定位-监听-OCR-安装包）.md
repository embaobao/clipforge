---
id: TASK-16
title: 'Batch W: Windows 跨平台兼容性专项（CI/粘贴/窗口定位/监听/OCR/安装包）'
status: To Do
assignee: []
created_date: '2026-12-09 03:43'
labels:
  - windows
  - cross-platform
  - ci
dependencies: []
priority: high
ordinal: 16000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
将 Windows 兼容性作为一等公民纳入持续交付：在已补齐 window/position.rs 条件编译与 windows-latest CI 矩阵基础上，依次补齐 Win32 前台窗口焦点恢复与 SendInput 模拟粘贴、无边框面板失焦与混合 DPI 定位、clipboard-rs Windows 事件监听自愈、Windows.Media.Ocr 与 NSIS 安装包验收。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 GitHub Actions windows-latest 矩阵通过 pnpm build:web + cargo check + cargo test --lib + pnpm test:unit
- [ ] #2 Windows 原生 GetForegroundWindow/SetForegroundWindow + SendInput(Ctrl+V) 模拟粘贴可用且不丢焦点
- [ ] #3 Windows 无边框主面板与悬浮预览窗支持混合 DPI 精准定位、失焦即时收起与任务栏隐藏
- [ ] #4 Windows 剪贴板监听（AddClipboardFormatListener）断线自愈、热键默认 Alt+V/Ctrl+Shift+V 与 Windows.Media.Ocr 验收通过
<!-- AC:END -->
