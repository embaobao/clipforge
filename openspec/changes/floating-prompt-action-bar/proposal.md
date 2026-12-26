# Proposal: floating-prompt-action-bar

## 背景与痛点

用户当前最高频的工作流是：
> 在 Agent / 终端 / 文档输入框里 **`Cmd+A` → `Cmd+C`** → **`⌃V` 唤起 ClipForge** → **立刻对最新第 1 项执行「总结提炼关键信息」或「优化成给 Agent 施工的结构化提示词」→ 直接回贴回原输入框**。

现状存在 3 个明显阻碍：
1. **内部 `SmartActionStrip` 挤占 MainPanel 高度**，视觉拥挤、列表可视行数减少，且不够醒目。
2. **触发「优化提示词」链条过长**（需先打开详情 → 切到优化 tab → 选模板 → 点发送），日常高频使用心智负担重。
3. **默认提示词模板不够聚焦**，缺少专门针对「把口语/杂乱上下文整理成 Agent 可直接施工提示词」的上下文感知（未利用来源应用与补充指令），也缺少与「总结提炼关键信息」并列的一键主入口。

## 方案设计（对齐 macOS 27 聚焦搜索 Spotlight 交互范式）

### 1. 悬浮胶囊搜索栏 + 独立圆形玻璃动作钮（参考用户截图）
- 参考 macOS 原生 **聚焦搜索（Spotlight）** 的极简悬浮几何：
  - **左侧**：圆润玻璃 **胶囊搜索栏**（`Capsule`，高 `46pt`，左放大镜 + 搜索输入 + 右侧轻键帽 `⌃V`）。
  - **右侧（默认常显，独立间距 `8pt`）**：**4 颗圆形玻璃图标按钮**（`46×46pt` 圆形，`Circle()`，常态浅毛玻璃 + 极细高光边；选中/执行态亮起纯苹果蓝 `#0071E3` + 白色 SF Symbol；hover 轻显短标签与快捷键 **`⌥1`–`⌥4`**！）。
  - **不占 MainPanel 列表内部高度**：整组悬浮胶囊 + 圆形动作条紧贴 `MainPanel` 正上方 `gap = 8pt`（顶部空间不足时自动翻至 `MainPanel` 正下方），无黑框、跟随移动与显隐、不抢搜索框焦点。
  - 从 `MainPanelView` 内部 **移除** 原 `SmartActionStrip` 与冗余高度占用，列表空间 100% 舒展！

### 2. 4 颗圆形动作钮（2 固定高频 + 2 智能判断）
1. **`⌥1` 总结提炼**（`text.alignleft` / `sparkles`）：把当前选中/刚复制的内容提炼为关键结论、要点、风险与待办。
2. **`⌥2` 优化 Agent 提示词**（`wand.and.stars`，**主打蓝色高亮建议位**）：结合 **`previousApp`（如 Antigravity / iTerm2 / Cursor / VS Code）+ 内容类型 + 已有输入上下文**，将口语/草稿/报错整理为可直接贴给 Agent 施工的结构化提示词（目标 / 背景与约束 / 具体要求 / 验收标准，严格保留路径、命令与 `{{变量}}`）。
3. **`⌥3` / `⌥4` 智能判断钮**（按当前项内容类型自动切换 SF Symbol 与 tooltip）：
   - 敏感 Token：`lock.shield` 前后脱敏复制（`sk-p••••cdef`）· `tag` 打标 `#敏感`
   - 报错 / 日志：`stethoscope` 诊断根因 · `line.3.horizontal.decrease` 压缩关键行
   - 链接：`safari` 浏览器打开 `⌘O` · `link` 去跟踪参数
   - 文件 / 文件夹：`folder` 默认打开 `⌘O` · `doc.on.doc` 复制路径
   - 图片：`text.viewfinder` OCR 识别 · `globe` 翻译
   - 代码 / JSON：`chevron.left.forwardslash.chevron.right` 解释 · `curlybraces` 格式化
   - 普通文本：`globe` 翻译 · `checklist` 提炼待办

### 3. 极速闭环：**不走回填确认步骤，直接新增置顶条目 + 自动可键入**
- 按 `⌥1` / `⌥2` 或点圆形按钮 → **立即生成（无需打开详情切 tab 再点发送！）**：
  - 生成中：对应圆形按钮切为苹果蓝呼吸/细环进度，Companion 可选轻柔预览吐字；
  - 完成后（校验通过）：**直接作为一条新记录插入剪贴板列表第 1 条（保留原内容在第 2 条，绝不丢失！）**，同时写入系统剪贴板并**可直接键入原应用**（不再卡在「回填 / 确认覆盖 / 选出口」冗长链路里！）。
  - 想对比或重来时，原稿就在列表第 2 条，按 **`⌘R`** 即可再生成一版。

### 4. 可维护性与配置对齐
- 「总结提炼」与「优化 Agent 提示词」作为置顶内置高频模板，直接在 **Settings → AI 助手与模板** 可视化编辑微调，无脚本术语。
- 复用现有 `SmartActions` / `TranslateGateway` / `GatewayStreamRunner` / `output_guard` / `dispatchHistory`，零新增 Rust 重依赖。

## 关联文档

- [tasks.md](tasks.md)
- [../native-v2-quick-flow/tasks.md](../native-v2-quick-flow/tasks.md)
- [../../../docs/CONTRACT_SPEC.md](../../../docs/CONTRACT_SPEC.md)
