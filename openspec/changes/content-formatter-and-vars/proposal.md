# Proposal: content-formatter-and-vars

## 背景与目标

ClipForge 的高频用户（开发者、终端与 Agent 工作流用户）在日常剪贴板处理中有两类高频纯本地确定性需求（**零 Token、毫秒级、离线可用**）：
1. **结构化内容格式化与校验**：粘贴/查看 JSON、URL 查询串、HTML/XML 片段时，希望一键美化、压缩、转义或定位语法错误（精确到行列号），并能直接复制格式化结果或另存新条目。
2. **模板变量 `{{var}}` 即时填充**：提示词模板与常用命令行片段常含 `{{branch}}`、`{{path}}`、`{{target}}` 等占位符；复制/回贴前若能一键弹出轻量表单填入变量值（记忆默认值、高亮未填项），能大幅减少手动改字错误。

## 方案设计

1. **纯离线格式化与变量引擎（`Services/ContentFormatter.swift`）**：
   - `FormatAction`（JSON 美化 / JSON 压缩 / JSON 校验并定位行列 / URL 编解码 / Unicode 反转义 / HTML·XML 轻量缩进）。
   - `FormatResult`：`{ output: String, isValid: Bool, summary: String, errorLine: Int?, errorColumn: Int? }`。
   - **JSON 校验增强**：使用 `JSONSerialization` 检查语法；失败时解析 `NSError` 偏移量或轻量扫描给出精确的 `line:col` 与中文错误摘要。
   - **模板变量提取与渲染（`TemplateVariables`）**：
     - `extract(from text: String) -> [TemplateVarSpec]`：按首次出现顺序提取 `{{name}}` 或 `{{name:default}}`（去重，忽略代码块内空括号 `{{}}`）。
     - `render(_ text: String, values: [String: String]) -> String`：按值替换；留空时若有默认值用默认值，否则保留原占位符不误删。
     - `unresolved(in text: String) -> [String]`：输出guard检查未替换变量。
2. **轻量变量填充视图（`Views/TemplateVarFillView.swift`）**：
   - 克制的 macOS 原生表单（复用 `CFColor` 与 `VisualEffectView`）：逐项列出检测到的 `{{变量}}`（自动首项聚焦、Tab 顺移、`↵` 直接提交回贴/复制、`Esc` 取消），底部提供实时渲染预览摘要。
3. **接线边界（待独立模块完成后的统一接线步骤）**：
   - `CompanionView` / `CompanionPreviewTextCard`：遇到 JSON / HTML / XML / 含 `{{var}}` 条目时提供轻量化操作按钮。
   - `AppModel+ClipActions`：支持格式化结果直接复制或插入新条目（保留原条），以及填充变量后直接回贴。

## 约束

- 零新增第三方库、零 WebKit、零网络请求。
- 单文件 ≤ 500 行，公共类型/方法带中文文档注释。

## 关联文档

- [tasks.md](tasks.md)
- [../native-v2-quick-flow/proposal.md](../native-v2-quick-flow/proposal.md)
