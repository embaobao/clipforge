# Capability: screenshot-translate

截图 + 截图翻译（pot-desktop 的 ClipForge 化）：框选截图 → OCR → 翻译 → 结果卡。只吸收功能与交互，不复制 GPL 源码。

## ADDED Requirements

### Requirement: 截图触发
系统 SHALL 支持全局热键与托盘触发截图；macOS 使用 `screencapture -i -r`，其他平台使用全屏遮罩框选 + DPI 换算。

#### Scenario: macOS 截图
- GIVEN 用户按下截图热键
- WHEN 运行在 macOS
- THEN 调用系统截图进入交互式框选，不加载全屏遮罩窗口

#### Scenario: 跨平台框选
- GIVEN 用户按下截图热键
- WHEN 运行在 Windows/Linux
- THEN 出现全屏遮罩，鼠标拖拽产生选区

### Requirement: 确认即裁剪
系统 SHALL 在鼠标左键松开时确认裁剪，右键取消；不得要求额外确认按钮或工具栏。

#### Scenario: 左键确认
- GIVEN 用户拖拽出选区
- WHEN 松开左键
- THEN 选区被裁剪为图片，进入后续流程

#### Scenario: 右键取消
- GIVEN 用户拖拽中或已完成选区
- WHEN 点击右键
- THEN 取消截图，不产生图片，不写剪贴板

### Requirement: 截图翻译闭环
系统 SHALL 把裁剪图依次送入 OCR 识别与翻译服务，并把结果展示在结果卡中。

#### Scenario: 完整闭环
- GIVEN 用户框选一张含英文文字的图片
- WHEN 触发截图翻译
- THEN OCR 输出文本，翻译服务输出目标语言文本，结果卡展示两者

#### Scenario: OCR 失败
- GIVEN OCR 服务不可用
- WHEN 触发截图翻译
- THEN 显示可关闭的错误提示，不崩溃，不写空结果

### Requirement: 服务契约与多实例
OCR/翻译服务 SHALL 提供 `info` 与 `invoke(input, ctx)` 两个导出；实例键格式 `name@instanceId`；注册 SHALL 为静态 import。

#### Scenario: 多实例切换
- GIVEN 同一翻译服务配置两个实例
- WHEN 用户切换实例并重试
- THEN 请求路由到新实例配置

#### Scenario: 静态安全
- GIVEN 服务注册模块源码
- WHEN 运行静态门禁
- THEN 不存在 eval / new Function / 外部命令执行路径

### Requirement: 结果卡并行
系统 SHALL 以并列结果卡展示多个服务返回；每张卡可独立重试、复制、折叠；任一卡失败不影响其他卡。

#### Scenario: 两服务并行
- GIVEN 用户启用两个 OCR 服务
- WHEN 提交一张截图
- THEN 两张结果卡并列展示，其中一张失败时另一张仍可用
