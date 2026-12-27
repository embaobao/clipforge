# Proposal: ux-polish-action-tags-and-menus

## 背景与实机痛点（2026-12-27 用户反馈）

1. **右上角盲 icon 组看不懂预期效果**：搜索胶囊旁的 4 颗 bare 圆形图标没有可读标签，用户不知道每颗按钮点完会发生什么。
2. **「更多」与「快捷键速查」浮层很丑**：「更多」应是原生 macOS 下拉菜单（`Menu` / `NSMenu`），而不是压在列表上方的浮层框；快捷键面板也需重做为 Apple HIG 风格通透精致的双列卡片。
3. **AI 输出堆满提示词垃圾、协议落点不清晰**：`DispatchResultCard` 顶着大块 `DispatchPreviewHeader`（系统提示词/载荷墙），淹没真正输出结果，且用户看不清结果是「直接键入」「置顶回填」还是「当前页卡片预览」。
4. **默认网关缺失（已现场配置并验证）**：本机 `app-config.json` 原为 `agent:pi` 且 `gateways: []`；已通过 `clipforge-mcp` 配置本机 Sub 网关 **`sub2api-sensorsdata-13/glm-5.3-flash`**（`http://127.0.0.1:3425/v1`，免 Key，实测 1s 返回 `"OK"`）。
5. **分组/收藏交互与动效性能待打磨**：`收藏` 不应占第二个大高亮 Tab 混淆视觉；分组需明确区分系统不可删视图（`全部`）与可快速增删改的用户分组；补齐丝滑高级动效并消除采集时重复读取规则 JSON 的开销。

## 方案设计（3 路并行重构）

1. **搜索胶囊 + 顶层「应用扩展」入口槽 + 搜索下方可读小 Tag 动作条 + 原生 `Menu`「更多」**（U1）
   - **顶部悬浮条右侧圆形按钮位不再放盲 AI 动作**，而是保留为 **顶层应用扩展槽位**（**有几个显示几个**，不写死占位 4 颗！默认先启用：提示词管理、分组与规则、AI 网关；未来可随插件动态增减）；
   - **对齐 Spotlight 丝滑显隐**：**触发搜索（`query` 非空）时右侧扩展圆钮丝滑收起，搜索胶囊平滑拉满整宽**；搜索为空时展开显示，支持鼠标点击与快捷键直达对应面板（尊重 `reduceMotion`）。
   - **针对当前剪贴板条目的快捷操作**全部落在 `MainPanel` 搜索下方一行紧凑小胶囊 Tag：`⌥1 总结` · `⌥2 优化提示词`（主蓝高亮）· `⌥3 智能` · `⌥4 智能` · **`更多 ▾` 原生下拉菜单**（每项清晰标注 icon + 名称 + `预览`/`置顶`/`键入` 落点徽章）。
   - 分组条左侧只固定不可删 `全部` + 用户分组（支持双击/右键增删改 + `+` 新建）；`收藏` 收敛为克制星标筛选按钮 `★`。
2. **Apple 级快捷键速查 & 干净协议化 AI 输出卡片**（U2）
   - 重做 `ShortcutOverlays` 为精致双列分组卡片（立体键帽 + 大方留白 + 丝滑弹簧进退场）。
   - `DispatchResultCard` 默认折叠提示词/载荷预览（收拢为一行 `查看输入 ▸` 开关），直出干净模型结果 + 清晰协议徽章（`已置顶` / `预览回显` / `直接键入`）+ 模型短名。
3. **分组持久化/收藏交互/采集规则缓存与性能二次打磨**（U3）
   - `AppModel+Groups` 与 `AppModel+ClipLibrary` 统一同步 `TagGroupMetaStore.saveGroups`；右键清楚区分不可删系统视图与可删用户分组；
   - `TagGroupFunnelStore` 增加进程内轻量缓存，消除每次采集重复读 `UserDefaults` JSON 解码；精简 `ClipRowView` 与 `CompanionView` 重绘层级。

## 关联文档

- [tasks.md](tasks.md)
- [../prompt-shortcut-protocol/proposal.md](../prompt-shortcut-protocol/proposal.md)
- [../tag-group-funnel-rules/proposal.md](../tag-group-funnel-rules/proposal.md)
