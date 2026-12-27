# Tasks: ux-polish-action-tags-and-menus

- [x] 通过 `clipforge-mcp` 配置本机 Sub 网关 `sub-glm-53-flash`（`http://127.0.0.1:3425/v1` / `sub2api-sensorsdata-13/glm-5.3-flash`）为默认通道并实测 SSE 流式连通（跳过 318 条 `reasoning_content`，干净吐出 28 条 `content`，`total=4.57s`）
- [x] U1：悬浮条右侧改为动态顶层「应用扩展」圆钮（`提示词管理` / `分组与规则` / `AI 网关与插件`，有几个显示几个、搜索非空丝滑收起拉满整宽）；搜索下方新增可读小 Tag 动作条（`⌥1`–`⌥4`）+ 原生 `Menu`「更多 ▾」；「收藏」收敛为克制星标按钮、`全部` 明确系统不可删、用户分组支持右键重命名/删除
- [x] U2：重做 `ShortcutOverlays` Apple HIG 双列立体键帽卡片；`DispatchPreviewHeader` 默认折叠为一行 `查看输入 ▸`、`DispatchResultCard` 突出干净输出与协议落点徽章 + 模型短名
- [x] U3 + 直觉交互：分组 CRUD 持久化（`restorePersistedGroups()` 启动回灌）、右键「移入分组…」、`FunnelRuleCache` 内存缓存、`Space` 打开详情立即切焦点 + 详情内 `Tab`/`⇧Tab` 循环切换「预览/编辑/优化」、每行 hover 类型感知快捷按钮（`safari`/`folder`/`text.viewfinder`）+ 底栏动态 `⌘O 打开`、`SpotlightTagBar.swift` 独立拆分（全文件 `≤ 500` 行）
- [x] 统一验收：`swift build && swift test`（`176/176`）&& `swift build -c release`、0 Swift warnings、全文件 `≤ 500` 行、`bundle-app.sh --install` 原地更新 `/Applications/ClipForge.app` 并推送远程
