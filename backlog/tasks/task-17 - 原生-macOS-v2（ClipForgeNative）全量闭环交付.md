---
id: TASK-17
title: 原生 macOS v2（ClipForgeNative）全量闭环交付
status: Done
assignee: []
created_date: '2026-12-25 12:10'
updated_date: '2026-12-25 12:11'
labels:
  - native-v2
  - macos
dependencies: []
priority: high
ordinal: 17000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
分支 feat/macos-native-v2 完成纯 Rust 核心（47 C ABI / 31 MCP）+ 原生 SwiftUI/AppKit 正式版 .app（15MB, dev.clipforge.native, 49.8MB footprint）闭环交付与验证。
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 cargo test 57/57 通过且无新增重依赖
- [x] #2 swift test 71/71 通过、0 Swift warnings、全文件 <=500 行
- [x] #3 dist/ClipForgeNative.app 打包与 codesign --verify 通过
- [x] #4 老版 SQLite 529 条历史与 50 条收藏只读迁移且老库零修改
<!-- AC:END -->

## Final Summary

<!-- SECTION:FINAL_SUMMARY:BEGIN -->
已在 feat/macos-native-v2 交付并推送远程；docs/CONTRACT_SPEC.md 与 openspec/changes/macos-native-v2-parity/tasks.md 已同步。后续仅剩发版前 Developer ID 签名/公证/Sparkle 2 与 Windows 跨平台对齐。
<!-- SECTION:FINAL_SUMMARY:END -->
