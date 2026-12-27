# Tasks: native-v2-quick-flow

## 实施清单（优先执行 · `omp --model auto/glm-5.4 --thinking max`）

- [x] 单击列表行零延迟选中并直接展开/更新 Companion 详情预览（同时稳住搜索框焦点，不延迟双击，不干扰直接键入）
- [x] 修复 `Enter` 回贴体验：`previousApp` 防自指、焦点交接后派发 `CGEvent` `⌘V`、成功时不误提示「已复制」；仅未获辅助功能权限时明确提示并提供直达系统设置引导
- [x] HTML / 富文本默认安全离线渲染（禁用远程加载与脚本、零 WebKit）：详情预览默认显示渲染态 + 克制 `渲染 / 原文` 切换；`⌘C`/`↵` 保留原格式，`⇧↵` 纯文本
- [x] 新增通用「打开方式与应用」服务 `OpenTargets`（预置系统默认 / Finder / VS Code / Cursor / iTerm2 / Terminal + 自定义 `.app` 与 `{path}`/`{dir}`/`{url}` 参数模板，持久化 `cf.openTargets`）
- [x] 路径与链接智能直达：识别本地路径/文件夹（含 `~/...` 与绝对路径）按真实类型渲染图标与类型名；主面板与详情页支持 **`⌘O`**（链接直接系统浏览器打开、文件/文件夹直接默认应用打开）+ 快捷菜单切换其他应用
- [x] 设置页新增克制的「打开方式与应用」管理卡片（增删改自定义应用与参数、检测是否已安装）
- [x] 补充单元测试（`QuickFlowTests` 12 项）
- [x] 验收门禁：`swift build && swift test` **111/111**、`swift build -c release`、`bundle-app.sh`、`codesign --verify --deep --strict`、全文件 `≤ 500` 行、0 Swift warnings
- [x] 提交并推送 `origin/feat/macos-native-v2`，同步勾选本清单

## 待确认整体建议（用户确认后立项）

- [x] 每应用独立规则（不采集 / 强制纯文本 / 禁用热键）— 见 [per-app-rules](../per-app-rules/tasks.md)
- [x] JSON / HTML / 代码一键美化校验与变量占位符即时填充弹窗 — 见 [content-formatter-and-vars](../content-formatter-and-vars/tasks.md)
- [ ] 正式 Developer ID 签名公证 + Sparkle 2 自动更新
- [ ] Windows 跨平台壳对齐
