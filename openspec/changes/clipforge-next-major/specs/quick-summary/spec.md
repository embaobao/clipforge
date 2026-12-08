# Capability: quick-summary

当前剪贴板条目的快速总结、提示词配置与结果原地编辑。复用现有 Agent provider 和 `fast-summary` 用途路由，不新建 Agent 工作台。

## ADDED Requirements

### Requirement: 显式触发与输入范围
系统 SHALL 支持 `S` 键与详情按钮对当前条目发起总结，SHALL NOT 后台扫描或自动总结历史。调用网络模型前，系统 SHALL 展示本次输入范围与内容长度。

#### Scenario: 总结当前条目
- GIVEN 当前列表选中一条文本
- WHEN 用户按 `S`
- THEN 仅该条目进入总结请求，列表与其他条目不被遍历

#### Scenario: 未配置模型
- GIVEN 用户未配置可用 provider
- WHEN 用户按 `S`
- THEN 显示模型配置引导，剪贴板复制、搜索与删除保持可用

### Requirement: 可取消与失败隔离
系统 SHALL 允许取消总结请求，并展示超时、端点不可达与策略拒绝错误；任何失败 SHALL NOT 阻塞剪贴板主路径。

#### Scenario: 取消后返回旧结果
- GIVEN 一次总结请求正在进行
- WHEN 用户取消并重新触发
- THEN 旧请求结果不得覆盖新请求或已有结果

### Requirement: 总结提示词配置
系统 SHALL 提供内置总结模板与用户覆盖层，支持编辑、恢复默认与变量白名单校验；模板变量 SHALL 仅解析当前条目的安全字段。

#### Scenario: 用户覆盖模板
- GIVEN 用户修改总结提示词
- WHEN 发起下一次总结
- THEN 使用用户覆盖层，其他用途模板不受影响

#### Scenario: 恢复默认
- GIVEN 用户存在自定义总结提示词
- WHEN 用户选择恢复默认
- THEN 删除该用途覆盖并回到内置模板

### Requirement: 结果快速编辑
系统 SHALL 在总结结果卡内支持直接编辑、取消编辑与保留原结果；编辑后的复制或保存 SHALL 使用编辑态内容。

#### Scenario: 编辑后取消
- GIVEN 用户正在编辑总结结果
- WHEN 用户取消编辑
- THEN 结果恢复为编辑前内容，不产生新片段

#### Scenario: 编辑后保存
- GIVEN 用户已编辑总结结果
- WHEN 用户确认保存
- THEN 创建带 AI provenance 的新片段，不覆盖原剪贴板条目

### Requirement: 结果动作
系统 SHALL 提供复制、保存为新片段与建议标签预览；标签写回 SHALL 合并去重并经过 preview/confirm。

#### Scenario: 保存新片段
- GIVEN 总结结果已生成
- WHEN 用户确认保存
- THEN 新片段包含总结文本、来源引用与 AI 标记，原条目保持不变
