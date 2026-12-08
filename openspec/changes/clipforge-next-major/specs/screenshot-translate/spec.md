# Capability: screenshot-translate

独立截图工作区：框选截图 → 直接显示原图预览 → 底部操作区执行 OCR、标注、复制等；OCR 与翻译在“左原图 / 右内容”双栏中展开，不替代、不修改原图。只吸收 pot-desktop 的功能与交互，不复制 GPL 源码。

## ADDED Requirements

### Requirement: 截图是独立功能
系统 SHALL 提供独立截图工作区，截图确认后直接展示截图图片预览；底部操作区 SHALL 包含 OCR、标注、复制图片、保存、重新截图等动作。OCR SHALL 是工作区内的附加动作，不得成为打开截图的必经流程。

#### Scenario: 截图后直接看原图
- GIVEN 用户按下截图热键并完成框选
- WHEN 裁剪完成
- THEN 截图工作区直接显示原图预览与底部操作区
- AND 不自动打开 OCR 结果窗、不自动翻译、不要求选择服务

#### Scenario: OCR 不改变原图
- GIVEN 截图工作区正在显示原图
- WHEN 用户点击 OCR
- THEN 工作区切换为左原图、右 OCR 内容的双栏视图
- AND 左侧原图保持原始像素与内容，不被识别文本覆盖

### Requirement: 底部截图操作区
截图工作区 SHALL 在图片预览下方提供固定底部操作区，至少包含 OCR、标注、复制图片、保存图片与重新截图；动作 SHALL 在当前窗口内完成，不跳转到剪贴板详情页。

#### Scenario: 复制截图
- GIVEN 用户完成截图
- WHEN 点击“复制图片”
- THEN 原始截图图片写入系统剪贴板，OCR 与翻译状态不被清除

#### Scenario: 重新截图
- GIVEN 截图工作区已打开
- WHEN 点击“重新截图”
- THEN 返回框选流程；取消重截时当前截图与结果仍保留

### Requirement: 截图标注
截图工作区 SHALL 支持在原始截图上进行标注，标注 SHALL 生成独立注释层，不破坏原始截图；注释层可隐藏、清除，并随复制或保存输出。

#### Scenario: 标注后可复制
- GIVEN 用户在截图上添加箭头与文字标注
- WHEN 点击“复制图片”
- THEN 剪贴板中的图片包含当前可见标注
- AND 原始截图数据仍可单独恢复

### Requirement: OCR 双栏视图
用户触发 OCR 后，系统 SHALL 在同一截图工作区展示双栏视图：左侧为原图，右侧为可交互 OCR 内容；用户 SHALL 能随时返回纯图片预览。识别文本 SHALL 保留原文、行序与可用的位置元数据。

#### Scenario: 切换双栏
- GIVEN 截图工作区显示原图
- WHEN OCR 识别完成
- THEN 左侧继续显示原图，右侧显示识别文本与识别状态
- AND 焦点不被强制移出截图工作区

#### Scenario: 返回图片预览
- GIVEN 双栏视图已显示 OCR 内容
- WHEN 用户点击“原图”或按 Esc 退出双栏
- THEN 回到纯图片预览，OCR 结果仍在当前截图上下文中保留

### Requirement: OCR 内容交互
OCR 内容区 SHALL 支持 hover 高亮、拖拽选中、逐行或全部复制；识别出的链接 SHALL 显示打开动作，邮箱与网址 SHALL 可通过系统默认方式打开。任何复制 SHALL 经过写回抑制，不得触发意外粘贴。

#### Scenario: hover 复制与链接跳转
- GIVEN OCR 内容包含一行文字与一个网址
- WHEN 用户 hover 该行
- THEN 显示复制动作；点击网址旁的打开动作则使用默认浏览器打开链接
- AND 两项操作均不修改截图

### Requirement: 双栏内翻译
用户 SHALL 能在 OCR 双栏内触发翻译，译文 SHALL 与 OCR 原文一起展示；翻译服务失败 SHALL 不影响原图、OCR 原文与复制功能。

#### Scenario: OCR 后翻译
- GIVEN 双栏视图已显示英文 OCR 内容
- WHEN 用户选择目标语言并触发翻译
- THEN 右侧展示原文与译文，左侧原图保持不变

### Requirement: 截图 Pin 与全部翻阅
系统 SHALL 支持 Pin 当前截图；Pin 后 SHALL 可在截图工作区内翻阅全部已 Pin 的截图，而不只浏览当前截图。翻阅 SHALL 保留每个截图各自的标注、OCR 与翻译状态。

#### Scenario: 翻阅全部 Pin
- GIVEN 已有多个 Pin 截图，当前打开其中一张
- WHEN 用户点击上一条/下一条或打开 Pin 列表
- THEN 可遍历全部 Pin 截图并显示当前位置与总数
- AND 切换时按截图实例恢复对应结果，不串图、不串文本

#### Scenario: 取消 Pin
- GIVEN 当前截图已 Pin
- WHEN 用户取消 Pin
- THEN 当前截图从 Pin 集合移除，但当前编辑内容不丢失
- AND 全部 Pin 的计数与导航同步更新

### Requirement: 平台原生 OCR 适配
系统 SHALL 按平台选择 OCR 后端：macOS 使用 `apple-vision-v2`，Windows 使用 `Windows.Media.Ocr`，Linux 使用本地端点；平台分支 SHALL 隔离在 Rust 层，前端只消费归一化结果。

#### Scenario: macOS Vision
- GIVEN 运行在 macOS
- WHEN 用户对当前截图触发 OCR
- THEN 使用 `VNRecognizeTextRequest` 识别，返回归一化文本与位置元数据

#### Scenario: Windows Media.Ocr
- GIVEN 运行在 Windows
- WHEN 用户对当前截图触发 OCR
- THEN 使用 `Windows.Media.Ocr` 识别，返回归一化文本与位置元数据

### Requirement: 网关、国内镜像与小模型端点
系统 SHALL 复用现有 provider 配置（provider/modelId/baseUrl/apiKey）支持用户配置网关与国内镜像；小 B 模型 SHALL 以 OpenAI-compatible 端点接入，不得内置权重或自动下载。密钥 SHALL 遵循现有 `[redacted]` 脱敏规则。

#### Scenario: 端点不可达
- GIVEN 用户配置的翻译端点不可达
- WHEN 触发翻译
- THEN 显示可关闭错误提示，原图与 OCR 结果不受影响

### Requirement: MCP 完整能力保持
系统 SHALL NOT 削弱 `src-tauri/src/mcp/specs.rs` 的 41 条工具及 golden 断言；若 OCR 结果需暴露给 agent，SHALL 先在 `agent-extension-seams/tasks.md` 登记 L2/L3 同源计数。

#### Scenario: MCP 回归校验
- GIVEN 本阶段实施完成
- WHEN 运行 `verify-mcp-dispatch.mjs` 与 MCP golden 测试
- THEN 41 条工具声明与 dispatch 一一对应，断言通过

### Requirement: 截图触发与确认
系统 SHALL 支持全局热键与托盘触发截图；macOS 使用固定参数白名单 `screencapture -i -r`，其他平台使用全屏遮罩框选 + DPI 换算。框选确认即裁剪，右键取消。

#### Scenario: 左键确认
- GIVEN 用户拖拽出选区
- WHEN 松开左键
- THEN 选区被裁剪为图片并直接进入截图工作区

#### Scenario: 右键取消
- GIVEN 用户正在框选
- WHEN 点击右键
- THEN 取消截图，不产生图片，不写剪贴板

### Requirement: 服务契约与多实例
OCR/翻译服务 SHALL 提供 `info` 与 `invoke(input, ctx)` 两个导出；实例键格式 `name@instanceId`；注册 SHALL 为静态 import，禁止 eval 与任意命令执行。

#### Scenario: 静态安全
- GIVEN 服务注册模块源码
- WHEN 运行静态门禁
- THEN 不存在 eval / new Function / 任意用户可控命令执行路径
