# Tasks: content-formatter-and-vars

- [x] 新增离线格式化与变量引擎 `apps/macos-native/Sources/ClipForgeNative/Services/ContentFormatter.swift`（JSON 美化/压缩/校验定位行列、HTML/XML 缩进、URL 编解码、Unicode 反转义、`TemplateVariables` 提取/默认值/渲染/未决检查）
- [x] 新增轻量变量填充视图 `apps/macos-native/Sources/ClipForgeNative/Views/TemplateVarFillView.swift`（原生毛玻璃表单、首项聚焦、Tab 顺移、实时预览、`↵` 提交、`Esc` 取消）
- [x] 新增单元测试 `apps/macos-native/Tests/ClipForgeNativeTests/ContentFormatterTests.swift`（覆盖 JSON 合法/非法行列定位、HTML/XML 缩进、URL 编解码、变量去重与默认值渲染）
- [x] 接线到 `CompanionPreviewTextCard` 与 `AppModel+ClipActions.saveAsNewClip`（保留原条、格式化结果可一键复制或新增置顶、`{{变量}}` popover 填值）
- [x] 运行 `swift build && swift test`（151/151）&& `swift build -c release`、打包与签验，确保全文件 `≤ 500` 行且 0 Swift warnings
- [x] 同步勾选本清单并推送 `origin/feat/macos-native-v2`
