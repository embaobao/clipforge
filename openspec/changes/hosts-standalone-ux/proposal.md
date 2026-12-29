# Proposal: 独立 SwitchHosts 级 Hosts 工作台、人机同组体验与菜单栏直达（`hosts-standalone-ux`）

## 背景与用户反馈

初版 Hosts 管理嵌入在 `Settings (⌘,) → 扩展与 AI → Hosts 管理` 窄栏中，存在 5 个核心体验问题：
1. 入口太深，不能像 SwitchHosts 一样快速打开与直接编辑；
2. 缺乏「分组（Group）」能力，人和 Agent 无法按项目/环境成组管理与一键开关；
3. 编辑后必须手动点「保存并热应用」，没有「改完即生效」的丝滑闭环；
4. 菜单栏没有 Hosts 入口与快捷切换；
5. Settings 外层 `ScrollView` 套内层 `TextEditor` 产生嵌套滚动抢占，且每次按键同步调 C ABI 校验导致卡顿粗糙。

## 目标架构（完整平替 SwitchHosts + 极简苹果原生手感）

### 1. Rust 内核与 MCP 分组对齐（不增加工具数，保持 48 符号 / 38 工具）
- `HostProfile` 新增可选字段 `group: Option<String>`（向后兼容旧 `hosts.json`）。
- `list` 返回新增 `groups: [{ name, profileCount, enabledCount, allEnabled }]` 并支持可选 `group` 过滤。
- `toggle` 支持按 `id` 开关单方案**或**按 `group` 一键开关整组方案（可选 `apply: true`）。
- `upsert` 支持写入 `group`；`clipforge.hosts.{list,upsert,toggle}` 与 UI 共享同一套 Rust 分组逻辑，做到**人机分组体验 100% 一致**。

### 2. 独立原生窗口 + 120Hz 流畅编辑器 + 改完即生效
- **独立窗口 `HostsWindowController`**：`860×560`（最小 `680×440`），标准可缩放原生窗口（`setFrameAutosaveName` 记忆位置尺寸），无嵌套滚动，独立于 Settings。
- **AppKit `NSScrollView` + `NSTextView` 编辑器（`HostsCodeEditor.swift`）**：
  - 原生 120Hz 惯性滚动，自带撤销/重做/查找（`⌘F`）；
  - 轻量实时语法着色（IP 蓝、注释绿灰、域名主色、非法行红提示）；
  - 光标/选区级 `⌘/` 注释切换；`⌘S` 立即落盘应用；
  - **300ms 防抖自动校验 + 自动保存并热应用**（仅校验通过时写入 `/etc/hosts` 并刷新 DNS；语法有误时仅显示红点提示，绝不覆盖 `/etc/hosts`）。
- **实时同步 Agent MCP 改动**：仅在 Hosts 窗口打开期间轻量监听 `hosts.json` `mtime` 变更（关闭窗口 0% CPU），Agent 通过 `clipforge-mcp` 修改后窗口自动刷新。

### 3. 菜单栏直达 + Settings 轻量卡片
- 菜单栏（`AppMain.swift`）新增：**「Hosts 管理…」** 与 **「Hosts 快捷切换」** 子菜单（按分组列出方案与 `✓` 勾选，不开窗也能 1 击切换）。
- `SettingsHostsSection.swift` 瘦身为清爽状态卡片（授权徽章 / 一次授权与撤销 / 活跃组与方案数 /「打开独立 Hosts 窗口」/ 刷新 DNS / 复制 MCP 说明），彻底消除设置页嵌套滚动。

## 非目标
- 不改变托管区块标记与 fail-closed 安全校验策略。
- 不修改主剪贴板面板热路径。
- 不修改真实 `/etc/hosts` 或 `clipforge.sqlite`（自动化验证全程隔离在临时目录）。
