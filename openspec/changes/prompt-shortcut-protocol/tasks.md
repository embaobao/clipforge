# Tasks: prompt-shortcut-protocol

> 执行前提：等待当前并发批次（`task-1044` `content-formatter-and-vars` 与 `task-1048` `floating-prompt-action-bar` 接线）完成并统一验收推送后，再派发 `omp --model auto/glm-5.4 --thinking max` 实施。

## 实施清单（按可并发包拆分）

### P1 · 协议模型、变量注入与输出校验引擎
- [x] 新增 `Services/PromptProtocol.swift`：`PromptTemplateSpec`（身份 / 输入契约 / 输出格式与校验 / `delivery` 落点策略）、内置高频默认模板（`⌥1` 总结提炼 → `showInDetail`、`⌥2` 优化 Agent 提示词 → `insertTopAndCopy`、报错诊断 → `showInDetail`、润色/翻译 → `insertTopAndCopy`、纯本地常用片段 → `autoPaste`）
- [x] 实现剪贴板上下文变量注入器（复用 `TemplateVariables`）：`{{clipboard}}` / `{{clipboard:masked}}` / `{{clip.app}}` / `{{clip.kind}}` / `{{clip.url}}` / `{{date}}` / `{{time}}` / `{{activeApp}}` + 运行时变量识别
- [x] 实现按 `output.format` + `guards` 的输出校验适配器（非空、去寒暄、路径与 `{{变量}}` 保留校验、JSON 校验复用 `ContentFormatter`）
- [x] 新增单测 `Tests/ClipForgeNativeTests/PromptProtocolTests.swift`（6/6 通过，全量 `150/150`；覆盖变量注入、脱敏、默认值、格式校验、`delivery` 分流、JSON 导入导出）

### P2 · Apple 快捷指令式模板维护界面
- [x] 新增 `Views/PromptProtocolEditorView.swift`（446 行）：左栏分组列表 + 右栏三段编排卡片（输出格式与默认行为单选、适用类型勾选、悬浮条槽位固定、变量胶囊点击插入、真实剪贴板实时预览、`试跑`）
- [x] 新增 `Views/PromptDrilldownPaletteView.swift`（217 行）：单一入口轻下钻模板选择面板（由主面板「更多」或 `/` 前缀触发）
- [x] 挂载到设置页「AI 助手与模板」（`SettingsOnboardSection` 折叠卡片嵌入 `PromptProtocolEditorView`，支持从主面板下钻直达）

### P3 · 单一入口下钻触发 & 协议驱动执行接线
- [x] 在 `FloatingActionBarView` / `PanelManager+ActionBar` / `PromptPaletteOverlay` 增加单一「更多快捷提示词」轻钮与 `/` 前缀触发，不新增多余全局热键
- [x] 在 `AppModel+PromptProtocol.swift` 按 `spec.delivery` 自动分流执行：`showInDetail` / `insertTopAndCopy` / `autoPaste` / `copyOnly`；含运行时变量时先弹 `TemplateVarFillView` 填值后执行
- [x] 支持剪贴板任意条目右键「存为快捷提示词」（预填正文与内容类型，直达编排器）
- [x] 清理主面板顶部 `Todo` 分组 Tab（仅隐藏不删历史数据，数字键同步改用 `filterIDs`）

### P4 · 验收与文档同步
- [x] 跑通 `swift build && swift test`（176/176）&& `swift build -c release`、`bundle-app.sh --install`、0 Swift warnings、全文件 `≤ 500` 行
- [x] 重启 `/Applications/ClipForge.app`（PID `58327`），实测 `vmmap` `56.0 MB` 与老库零改动，同步更新本清单并推送 `origin/feat/macos-native-v2`
