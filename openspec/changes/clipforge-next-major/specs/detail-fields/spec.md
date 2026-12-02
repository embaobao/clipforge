# Capability: detail-fields

详情页交互（Clipen ItemDetailView / DetailsPanelView）：结构化字段逐项展开、备注编辑、表格编辑存回。

## ADDED Requirements

### Requirement: D 键逐字段展开
系统 SHALL 在详情态响应 `D` 逐项展开结构化字段；字段集合包含描述、名称、地址、邮箱、电话、URL、颜色、字体、页数、来源 App、关键词。

#### Scenario: 逐字段展开
- GIVEN 详情页打开，某条目有 4 个结构化字段
- WHEN 用户按 D 四次
- THEN 四个字段依次展开，不跳项

### Requirement: PROPERTIES 只读
系统 SHALL 以只读形式展示 PROPERTIES 区，字段值不得在浏览态被意外修改。

#### Scenario: 浏览态字段保护
- GIVEN 详情页处于浏览态
- WHEN 用户点击 PROPERTIES 字段
- THEN 字段内容不变，不进入编辑态

### Requirement: NOTES 可编辑
系统 SHALL 提供 NOTES 区，允许编辑备注；离开未保存时 SHALL 触发 detail-leave-guard 确认。

#### Scenario: 备注未保存离开
- GIVEN 用户在 NOTES 输入未保存文本
- WHEN 用户尝试离开详情
- THEN 出现确认，取消则保留草稿

### Requirement: 表格编辑存回
系统 SHALL 允许编辑 Table 区并把结果写回剪贴板项，写回不得重建正文表示或 content。

#### Scenario: 表格编辑
- GIVEN 详情展示一个 CSV 表格
- WHEN 用户修改某单元格并保存
- THEN 表格内容写回该 clip，正文表示与 content 字段未被重建

### Requirement: AI 结构化默认关
系统 SHALL 默认关闭 AI 结构化；用户显式触发后才展示结构化结果。

#### Scenario: 默认浏览
- GIVEN 新条目进入详情
- WHEN 用户未触发 AI 结构化
- THEN 只展示已有字段，不发起任何 AI 调用
