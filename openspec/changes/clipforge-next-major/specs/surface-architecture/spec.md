# Capability: surface-architecture

Surface 收敛与架构闸门：所有窗口按 label 路由，定位跨平台，配置跨窗同步，新增功能受四问约束。

## ADDED Requirements

### Requirement: label 路由
系统 SHALL 按窗口 label 路由到唯一组件：`main`、`preview`、`detail`、`screenshot`、`settings`；共 5 个窗口 label。原型中的 15 个窗口 view 必须归属其中一个 label，另 1 个托盘场景不属于窗口；view 不新增窗口。截图、OCR 双栏、翻译与 Pin 翻阅均为 `screenshot` 内的视图，不新增 `translate-{id}` 窗口。新增 label 必须先登记到 surface 矩阵。

#### Scenario: 未登记 label
- GIVEN 代码中出现未登记的窗口 label
- WHEN 运行静态门禁
- THEN 校验失败并提示登记位置

#### Scenario: 原型视图归一
- GIVEN 16 个视觉原型场景，其中 15 个为窗口视图、1 个为托盘入口
- WHEN 核对 surface 矩阵
- THEN 每个窗口视图均归属 5 个 label 之一，托盘不占 label，且不产生第 6 个窗口 label

### Requirement: 显示器定位
系统 SHALL 按鼠标所在显示器定位窗口，经 DPI 换算后 clamp 到边界；边缘时翻转，不得越界。

#### Scenario: 副屏唤起
- GIVEN 鼠标在右侧副屏
- WHEN 唤出面板
- THEN 面板出现在副屏可视区域，不跨屏不越界

#### Scenario: 右边缘翻转
- GIVEN 鼠标在显示器右边缘，面板宽 480
- WHEN 唤出面板
- THEN 面板向左翻转，右边界不超过显示器边界

### Requirement: 失焦关闭取消
系统 SHALL 在失焦后 80ms 关闭；期间收到 focus 或 move 事件 SHALL 取消关闭；图钉态 SHALL 禁用自动关闭。

#### Scenario: 拖动误关防护
- GIVEN 用户开始拖动面板并触发失焦
- WHEN 80ms 内收到 move 事件
- THEN 面板保持可见

### Requirement: 配置跨窗同步
系统 SHALL 以 debounce 写盘 + 事件广播同步配置到所有窗口；不得引入新的配置存储机制。

#### Scenario: 跨窗生效
- GIVEN 在设置窗切换主题
- WHEN 广播事件发出
- THEN 预览窗与详情窗在 100ms 内同步

### Requirement: 功能取舍闸门
每个新增功能 SHALL 在提案中回答四问：所属 surface、快捷键、默认开关、是否可删；缺失任一问不得进入主线。

#### Scenario: 闸门校验
- GIVEN 一个新增功能提案缺少「默认开关」说明
- WHEN 提案评审
- THEN 不予放行，要求补齐
