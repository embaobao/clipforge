# Proposal: per-app-rules

## 背景与目标

参考 EcoPaste 与 macOS 原生剪贴板工具的常见最佳实践，用户在特定应用（如密码管理器、远程桌面、特定终端/IDE 或游戏全屏）中常有差异化需求：
1. **不采集**：在指定应用内复制的内容不进入剪贴板历史（强化现有内置黑名单，支持用户自定义添加/启停）。
2. **强制纯文本粘贴**：向特定应用（如终端、邮件客户端、表格或纯文本编辑器）回贴时默认剥离富文本/HTML 格式，避免样式污染。
3. **禁用全局热键**：在全屏演示、远程桌面或按键冲突的 IDE/游戏中临时跳过全局唤起热键，保留菜单栏手动打开。

## 方案设计

1. **独立规则模型与持久化（`Services/AppRules.swift`）**：
   - `AppRule: Identifiable, Codable, Equatable, Sendable`，包含 `id`、`bundleID`、`appName`、`ignoreCapture`、`forcePlainTextPaste`、`disableHotKey`、`enabled`、`note`、`updatedAt`。
   - `AppRuleMatcher` 纯函数集合：
     - `shouldIgnoreCapture(bundleID:rules:)`
     - `shouldForcePlainTextPaste(bundleID:rules:)`
     - `shouldDisableHotKey(bundleID:rules:)`
     - 匹配规则：大小写不敏感精确匹配 `bundleID`；支持 `*` 后缀通配前缀（如 `com.jetbrains.*`）且精确匹配优先于通配规则；仅生效 `enabled == true` 的规则。
   - `AppRulesStore`：`UserDefaults` JSON 持久化（key `cf.appRules`），提供增删改启停、按 `bundleID` 去重归一化与默认安全建议列表（常见终端/密码管理器/远程桌面示例，**不强行写入强制拦截，默认仅作为快速添加推荐**）。
2. **设置页独立卡片（`Views/SettingsAppRulesSection.swift`）**：
   - 克制的 macOS 原生行列表样式（复用 `CFColor` / `SettingsIcons` / `AppIconCache`）：展示应用图标、应用名、`bundleID` 与三枚语义开关（不采集 / 纯文本 / 禁热键）+ 删除按钮。
   - 支持从「当前运行应用 / 系统 `.app` 选择器（`NSOpenPanel`）」快速添加，以及一键填入推荐预设。
3. **接线边界（待独立模块完成后的统一接线步骤）**：
   - `ClipboardWatcher`：采集中接入 `shouldIgnoreCapture`（与现有 `ClipboardPrivacy` 取并集）。
   - `PanelPasteback` / `AppModel+ClipActions`：回贴时若 `shouldForcePlainTextPaste` 命中则自动走纯文本回贴。
   - `GlobalHotKeyCenter` / `PanelManager`：热键触发时若 `shouldDisableHotKey` 命中则放行原生按键。
   - `SettingsCenterView`：在隐私/通用分区挂载 `SettingsAppRulesSection`。

## 约束

- 不破坏现有 `ClipboardPrivacy` 内置密码管理器拦截能力。
- 单文件 ≤ 500 行，公共类型/方法带中文文档注释，无新第三方依赖。
- 严格隔离，不触碰 `/Applications/ClipForge.app` 或老库。

## 关联文档

- [tasks.md](tasks.md)
- [../native-v2-quick-flow/proposal.md](../native-v2-quick-flow/proposal.md)
