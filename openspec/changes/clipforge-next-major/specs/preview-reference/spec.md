# Capability: preview-reference

预览小窗（Clipen Smart Reference 的跨平台化）：Space 预览、双击 Space 保留引用、空闲自动关闭、按来源浮出。

## ADDED Requirements

### Requirement: Space 预览
系统 SHALL 在列表项高亮时响应 `Space` 显示全尺寸预览，再次按 `Space` 关闭；预览动作 SHALL NOT 触发粘贴。

#### Scenario: 预览后关闭
- GIVEN 面板打开，第 3 项高亮
- WHEN 按 Space，再按 Space
- THEN 预览出现并关闭，剪贴板内容与粘贴动作均未发生

### Requirement: 双击进入引用态
系统 SHALL 把双击 `Space` 解释为「送入 Reference 面板」：主面板关闭，预览窗保留。

#### Scenario: 引用保留
- GIVEN 预览窗由 Space 打开
- WHEN 用户双击 Space
- THEN 主面板关闭，预览窗继续显示该项

#### Scenario: 引用窗形态
- GIVEN Reference 面板已打开
- WHEN 用户选择最小化到角落或移入独立窗
- THEN 预览窗按选择切换形态，内容不丢失

### Requirement: 自动预览与空闲关闭
系统 SHALL 支持按内容类型（图片/链接/代码/表格/PDF）开启自动预览，并在 `Dismiss after` 配置的空闲时长后自动关闭。

#### Scenario: 自动预览
- GIVEN 用户为「链接」开启自动预览
- WHEN 高亮一条链接
- THEN 预览自动浮出，无需按 Space

#### Scenario: 空闲关闭
- GIVEN 空闲时长设为 5 秒，预览窗已打开
- WHEN 5 秒内无任何交互
- THEN 预览窗自动关闭

### Requirement: 按来源浮出（跨平台）
系统 SHALL 把 clip 的来源归一化为 `sourceKey`（macOS bundle id / Windows 窗口标题 / Linux WM_CLASS），并在切回该来源时浮出对应预览。

#### Scenario: 跨平台来源匹配
- GIVEN 一条 clip 在某个工作区复制并进入引用态
- WHEN 用户切回同一工作区
- THEN 对应预览浮出，不依赖 macOS AX 权限

#### Scenario: 来源未知
- GIVEN clip 的 sourceKey 为空
- WHEN 用户切换工作区
- THEN 不浮出预览，不报错
