# Proposal: prompt-shortcut-protocol

## 背景与产品决策（2026-12-27 拍板）

1. **单一主入口，零多余全局热键**：不另开独立快捷键面板，**始终以剪贴板主面板（`⌃V` + 悬浮动作条）作为唯一输入口**，高频操作一键直达、低心智成本；复杂的提示词与 Agent 模板管理下钻到一个简洁独立的「快捷提示词管理面板」，不在主面板堆砌按钮。
2. **输入/输出模板协议（I/O Protocol）驱动整个交互**：提示词不再是一段黑盒文本，而是借鉴 Apple 快捷指令的 **声明式模板卡片**——由模板自身声明输入变量、适用内容类型、输出格式校验与默认落点行为（例如「总结/诊断」默认展开详情预览回显，「优化 Agent 提示词/润色/翻译」默认置顶新条目并写剪贴板，「固定片段/命令」0ms 纯变量直接键入）。
3. **边界收敛**：本提案聚焦 **「提示词维护 + 模板协议 + 剪贴板数据双向打通」**；Todo/任务分组先从本轮主线移出、后续单独可插拔维护；Markdown 编辑器明确后置。

## 核心数据契约：`PromptTemplateSpec`

每条模板由 4 段清晰结构组成（持久化复用 `app-config.json`，与 Rust MCP 同源，零新依赖）：

1. **身份与展示（Identity）**
   - `id`, `name`, `subtitle`, `icon`（SF Symbol）, `group`（用户自定义分类：Agent / 写作 / 编码 / 翻译）, `enabled`
   - `pinnedSlot: Int?`（可选固定到悬浮条 `⌥1–⌥4` 槽位；默认 `⌥1` 总结提炼、`⌥2` 优化 Agent 提示词）
2. **输入协议（Input Contract）**
   - `acceptedKinds: [SmartContentKind]`（自动感知推荐：报错 / 代码 / JSON / 链接 / 图片 / 文本）
   - `promptTemplate: String`（支持 Apple 快捷指令式变量：`{{clipboard}}`、`{{clipboard:masked}}`、`{{clip.app}}`、`{{clip.kind}}`、`{{clip.url}}`、`{{date}}`、`{{time}}`、`{{activeApp}}`，以及运行时填写 `{{name:default}}`）
   - `systemPrompt: String`（纯本地直接键入模板可为空）
3. **输出协议（Output Contract）**
   - `format`: `plainText` | `markdown` | `json` | `promptBlock`
   - `guards`: 校验项（非空 / 剥离寒暄 / 保留原路径与 `{{变量}}` / JSON 语法校验）
4. **执行与落点策略（Action Policy — 由协议决定 UI 行为）**
   - `execution`: `localRender`（纯本地替换 0ms） | `aiStream`（走默认路由：本地/在线/自动）
   - `delivery`:
     - `insertTopAndCopy`：校验通过 → 新条目置顶第 1 条（保留原稿第 2 条）+ 写系统剪贴板（适合优化 Agent 提示词、润色、翻译）
     - `showInDetail`：自动展开/更新 Companion 预览回显 + 保留新条目（适合总结提炼、根因诊断、代码解释）
     - `autoPaste`：渲染或校验通过后自动 `⌘V` 键入原应用（适合固定话术/命令模板）
     - `copyOnly`：仅写入系统剪贴板

## 三层简洁交互（零按钮堆砌）

1. **主面板层（`⌃V` + Spotlight 悬浮条）**
   - 保持极简：左侧搜索胶囊 + 右侧 4 颗圆形动作钮（`⌥1`–`⌥4`）+ **1 个轻巧「更多 / 管理提示词」下钻图标钮**（不新增多余全局热键，不把所有模板塞进主面板）。
   - 执行任意模板时，UI **完全按该模板的 `delivery` 协议自动分流**：该开详情就开详情回显，该置顶键入就置顶写剪贴板，校验失败绝不污染剪贴板。
2. **轻下钻选择层（点击悬浮条「更多」或在搜索框输入 `/`）**
   - 简洁紧凑浮层：展示全部已启用模板（名称 + 图标 + 输出去向微标 `[预览]` / `[置顶]` / `[键入]`），选中即按协议触发；有运行时 `{{变量}}` 时只弹出对应的 1–2 个填空框（复用 `TemplateVarFillView`），`↵` 立即执行。
3. **模板维护工作区（可下钻的 Apple 快捷指令式编排页）**
   - 左栏：分组（全部 / 固定到悬浮条 / 本地键入 / AI 处理 / 自定义）+ `+ 新建` + 导入/导出 JSON。
   - 右栏（三段可视化卡片）：
     - **基本 & 输出去向**：图标/名称 + 适用类型勾选 + 输出格式（文本/MD/JSON/提示词块）+ 默认行为单选（`置顶并复制` / `展开详情回显` / `直接自动键入` / `仅复制`）+ 固定到 `⌥1–⌥4` 槽位。
     - **模板与变量胶囊栏**：一键点击插入 `[剪贴板原文]` `[脱敏剪贴板]` `[来源应用]` `[内容类型]` `[当前日期]` `[+ 运行时变量]`，正文清晰高亮变量块。
     - **真实剪贴板实时预览 & 试跑**：自动读取最新剪贴板一条（敏感自动脱敏）即时渲染输入载荷，点 `试跑` 直接验证输出格式与落点行为。

## 关联文档

- [tasks.md](tasks.md)
- [../floating-prompt-action-bar/proposal.md](../floating-prompt-action-bar/proposal.md)
- [../content-formatter-and-vars/proposal.md](../content-formatter-and-vars/proposal.md)
