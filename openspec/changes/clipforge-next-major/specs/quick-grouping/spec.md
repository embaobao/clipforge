# Capability: quick-grouping

在当前列表内快速创建剪贴板分组，保持键盘焦点、选中顺序与列表稳定，不弹独立窗口。

## ADDED Requirements

### Requirement: 内联建组
系统 SHALL 支持多选后按 `G` 展开内联命名条，回车创建分组，Esc 取消；空名称 SHALL 使用默认名称或要求输入。

#### Scenario: 三条快速建组
- GIVEN 用户按顺序选中 A/B/C 三条
- WHEN 用户按 `G`，输入名称并回车
- THEN A/B/C 创建为一个组，顺序保持 A、B、C

#### Scenario: 取消建组
- GIVEN 内联命名条已展开
- WHEN 用户按 Esc
- THEN 不创建分组，原选中状态保持不变

### Requirement: 组头反馈
系统 SHALL 在列表中显示组名与条目数量，并支持折叠和展开；建组 SHALL NOT 修改原条目正文。

#### Scenario: 折叠组
- GIVEN 一个包含三条目的分组
- WHEN 用户折叠该组
- THEN 列表仅显示组头与数量，原条目内容不变

### Requirement: 撤销建组
系统 SHALL 在建组后提供短时撤销，撤销 SHALL 恢复建组前的选中集合与顺序，且 SHALL NOT 撤销其他编辑。

#### Scenario: 撤销刚建的组
- GIVEN 用户刚把 A/B/C 建为一个组
- WHEN 用户执行撤销建组
- THEN A/B/C 恢复原顺序与选中状态，其他条目不受影响

### Requirement: 与既有聚合兼容
系统 SHALL 复用 selectedIds、metadata.groupId 与 aggregate 格式引擎，不新建第二套分组存储。

#### Scenario: 按组批量粘贴
- GIVEN 用户已创建一个分组
- WHEN 用户对该组执行批量粘贴
- THEN 输出顺序与分隔符遵循当前 aggregate 设置
