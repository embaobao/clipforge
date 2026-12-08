# Capability: plugin-management

插件运行时在设置层的用户管理界面。执行面复用 `agent-plugin-runtime` 的 manifest、rquickjs 沙箱、生命周期与 `powerpack.*`，本能力不定义第二套运行时。

## ADDED Requirements

### Requirement: 插件列表与状态
系统 SHALL 在设置层展示已安装插件的名称、版本、来源、启用状态与运行状态；状态数据 SHALL 来自运行时注册表。

#### Scenario: 失败插件可见
- GIVEN 一个插件启动失败
- WHEN 用户打开插件管理
- THEN 该插件显示失败状态与错误入口，不影响其他插件

### Requirement: 本地包安装
系统 SHALL 支持本地 tar.gz 包安装，校验 blake3 与 manifest，安装前展示权限并要求显式确认；失败 SHALL 原子回滚。

#### Scenario: 校验和不匹配
- GIVEN 安装包校验和与声明不一致
- WHEN 用户尝试安装
- THEN 拒绝安装且不修改现有注册表

### Requirement: 生命周期管理
系统 SHALL 支持启用、停用、卸载与升级回滚；停用或卸载 SHALL 确定性释放插件并注销其动态工具。

#### Scenario: 停用插件
- GIVEN 一个已启用插件注册了动态工具
- WHEN 用户停用该插件
- THEN 插件被 dispose，动态工具从聚合列表移除

### Requirement: 权限与配置
系统 SHALL 按 manifest 能力分级授权，权限扩大时再次确认；插件配置 SHALL 由 JSON Schema 驱动，非法值 SHALL 拒绝并给出 JSON Pointer。

#### Scenario: 权限扩大
- GIVEN 已安装插件申请新的内容写入能力
- WHEN 用户启用新版本
- THEN 展示新增权限并再次确认，不得静默授权

### Requirement: 诊断与自检
系统 SHALL 支持按 pluginId 查看日志、错误码与栈，并调用 doctor 自检修复注册表漂移。

#### Scenario: 注册表孤儿
- GIVEN 注册表存在插件目录已删除的孤儿条目
- WHEN 用户运行 doctor
- THEN 显示待修复项并在确认后清理孤儿条目

### Requirement: 动态工具与宿主隔离
插件工具 SHALL 使用 `plugin.<包名>.*` 命名空间并带来源标记；安装或卸载 SHALL NOT 修改宿主 41 条 MCP golden 契约。

#### Scenario: 坏插件隔离
- GIVEN 一个插件工具执行失败
- WHEN 用户调用该工具
- THEN 仅该调用失败，宿主工具与其他插件工具保持可用

### Requirement: 禁止静默分发
系统 SHALL NOT 提供插件市场、静默安装或自动启用；Agent 生成插件草稿后仍须用户校验并确认安装。

#### Scenario: Agent 生成草稿
- GIVEN Agent 生成插件草稿
- WHEN 草稿返回
- THEN 草稿保持未启用状态，直到用户完成校验与确认
