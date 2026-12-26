# Tasks: per-app-rules

- [x] 新增独立规则引擎与存储 `apps/macos-native/Sources/ClipForgeNative/Services/AppRules.swift`（模型、通配前缀+精确优先匹配纯函数、持久化、`NSOpenPanel` 选包信息提取与推荐预设）
- [x] 新增设置页独立视图 `apps/macos-native/Sources/ClipForgeNative/Views/SettingsAppRulesSection.swift`（应用列表、三开关、从运行应用/文件添加、预设快捷加入）
- [x] 新增单元测试 `apps/macos-native/Tests/ClipForgeNativeTests/AppRulesTests.swift`（覆盖精确匹配、通配优先、禁用态忽略、大小写归一化、去重增删、JSON 持久化回读）
- [x] 接线到 `ClipboardWatcher`、`PanelPasteback`、`GlobalHotKeyCenter`（命中禁热键时自动临时注销 Carbon 热键让 `⌃V` 原生透传）、`SettingsCenterView`（与现有 `ClipboardPrivacy` 并存叠加）
- [x] 运行 `swift build && swift test`（151/151）&& `swift build -c release`、打包与签验，确保全文件 `≤ 500` 行且 0 Swift warnings
- [x] 同步勾选本清单并推送 `origin/feat/macos-native-v2`
