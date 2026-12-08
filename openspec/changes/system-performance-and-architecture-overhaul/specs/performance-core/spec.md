# Capability: performance-core

全链路性能底线、读写分离、热路径零子进程阻塞与按需窗口生命周期。

## ADDED Requirements

### Requirement: 常驻数据库连接与单次初始化
系统 SHALL 在进程生命周期内复用已初始化的 SQLite 连接并开启 WAL 与内存映射缓存，不得在每次 Tauri command 执行时重复执行全量表结构 DDL 与磁盘配置解析。

#### Scenario: 连续命令执行
- GIVEN 数据库已在进程内初始化完成
- WHEN 连续调用搜索、采集或粘贴更新命令
- THEN 后续命令不重复执行 `CREATE TABLE IF NOT EXISTS` 与重复读取 `settings.json5`

### Requirement: 热路径禁止同步子进程阻塞
剪贴板自动采集与快捷粘贴热路径 SHALL 使用平台原生 API 完成身份识别与窗口聚焦，不得在主面板唤起、自动采集或常规粘贴中同步 fork `osascript` 或 `open -b` 子进程。

#### Scenario: 后台复制与快速粘贴
- GIVEN 系统发生常规剪贴板复制或用户按下回车粘贴
- WHEN 执行自动采集或粘贴恢复焦点
- THEN 不产生 `osascript` 超时等待与 `open -b` 子进程调用

### Requirement: 列表摘要与详情按需分离
快速面板列表与搜索接口 SHALL 支持仅返回轻量摘要载荷（截断预览文本，不包含完整富文本表示列表与重复应用图标数据），完整正文与多格式表示 SHALL 在详情、编辑或写回时按条目 id 按需读取。

#### Scenario: 主列表加载大富文本条目
- GIVEN 数据库中存在多兆字节的 `text/html` 剪贴板记录
- WHEN 主面板查询最近 200 条列表
- THEN 列表响应仅携带摘要预览与元数据，不把整条多兆字节 `representations_json` 传入前端列表状态

### Requirement: 辅助窗口按需创建与前端分包懒加载
`settings` 与 `onboarding` 等辅助窗口 SHALL 按需创建并在关闭后释放；主面板首包 SHALL 通过动态懒加载与详情/LLM SDK 隔离，不得将全量大模型 SDK 静态打入快速面板初始脚本。

#### Scenario: 后台常驻启动
- GIVEN 应用随系统启动并在后台待命
- WHEN 用户尚未打开设置或引导窗口
- THEN 进程群中不存在常驻闲置的 `settings` 或 `onboarding` WebView 进程
