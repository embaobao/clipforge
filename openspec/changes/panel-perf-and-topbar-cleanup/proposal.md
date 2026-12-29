# Proposal: 面板极致性能、动效收紧与顶栏按钮隐藏（`panel-perf-and-topbar-cleanup`）

## 背景与基线证据（2026-12-29）

用户反馈：
1. 「右上角那几个按钮先隐藏」；
2. 「面板性能和动效太长，还很卡，显示隐藏都很慢」；
3. 「在具体数据和功能不变的情况下，期望性能大幅提升（极致快感）」。

实机采集基线（运行中的 `/Applications/ClipForge.app`，PID `43732`，驻留约 46 小时）：
- **CPU**：空闲累计 **`5:53.07`**（`ClipboardWatcher` 0.12s 无 `tolerance` 定时唤醒，8.3 次/秒阻止系统定时器合并）。
- **内存与 CoreAnimation**：`Physical footprint` 从冷启 **`56.6M`** 涨至 **`135.7M`（peak `185.4M`）**；`CoreAnimation` 区域从 **`110`** 涨至 **`341`**（3.1× 增长）。
- **显隐与合成热点（源码实锤）**：
  1. `PanelManager+ActionBar.swift:83` 渲染了 `FloatingExtensionSlot.defaults` 右侧 4 颗圆形扩展按钮；其中 3 颗各自持有独立的 `NSVisualEffectView(behindWindow)` 与 `.blur(radius: 8)` 软件高斯阴影，叠加搜索胶囊和主面板共 **5 个实时 WindowServer Backdrop Blur 图层**。
  2. `FloatingActionBarView.swift:117-122` 用 `.blur(radius: 8)` 画阴影，触发每帧离屏高斯模糊栅格化。
  3. `PanelManager+Presentation.swift` 与 `FloatingActionBarController.swift` 对半透明 `NSPanel` 执行 **`setFrame` 窗口动画**（主面板 `0.15s`、动作条 **`0.18s`**、Companion **`0.20s`**、隐藏 `0.12s`/`0.14s`），迫使 AppKit + WindowServer 每帧重算毛玻璃、圆角遮罩和阴影；且 `PanelManager.swift:262,312` 在每次 `showMain()` 及 `relayoutCompanion()`（即使隐藏！）无条件调用 `invalidateShadow()`。
  4. `DesignTokens.swift` 全局动效偏拖沓：`ease=0.24s`、`easeFast=0.14s`、`easeSnappy=0.18s`、`spring=0.28s`。
  5. `MainPanelView.swift` / `ClipRowView.swift` / `SpotlightTagBar.swift` 存在每次重绘重复计算 `OpenTargets.subject(for:)`、逐行悬停动画事务、以及无脏检查的菜单分组重算。

## 设计方案（数据与功能零损失）

### 1. 隐藏顶栏右上角 4 颗扩展圆钮（保留全部代码与入口）
- `PanelManager+ActionBar.swift` 向 `FloatingActionBarView` 传入 `extensions: []`（可用配置开关 `showTopBarExtensions = false` 控制，随时可恢复）。
- 保留 `FloatingExtensionSlot` 与 `openExtension` 逻辑不删；提示词管理 / 分组规则 / 网关仍可经 `⌘,` 设置中心及 `⌥1–⌥4` /「更多 ▾」访问。
- 收益：立即砍掉 **3 个实时 `NSVisualEffectView` + 3 层离屏 `.blur(radius: 8)`** 与搜索收放时的弹簧布局抖动，搜索胶囊常驻满宽且更清爽。

### 2. 极致显隐与动效收敛（Zero-Lag Show/Hide）
- **去掉半透明 `NSPanel` 的 `setFrame` 位移动画**：唤起时直接 `setFrame(target, display: false)` 到最终位置，使用纯 GPU `alpha` 短瞬切入（`0.05s`）或零延迟直出；隐藏时立即 `orderOut(nil)`（**0ms 无拖影、无幻影 blur 竞态**），彻底消除主面板/动作条双窗口时长不一致（`0.15/0.18` 与 `0.12/0.14`）。
- **阴影按需失效**：仅在窗口由隐藏变为可见或尺寸实际变化时调用 `invalidateShadow()`；隐藏或同尺寸重复显示绝不调用。
- **消除离屏 `.blur(radius: 8)`**：`FloatingActionBarView` 改用轻量 `.shadow(color:radius:x:y:)` 或无模糊阴影层，避免每帧 CoreImage 栅格化。
- **收紧 `DesignTokens`**：`ease = 0.12s`、`easeFast = 0.07s`、`easeSnappy = 0.09s`、`spring = .spring(duration: 0.14, bounce: 0)`。
- **Companion**：展开仅做 `0.09s` 纯 alpha 淡入（直接落最终 `anchor.frame`），收起即时或 `0.06s` 淡出。

### 3. 列表与空闲渲染降噪（热路径 O(1) 化）
- `MainPanelView.swift`：缓存/收敛 `openSubject`（避免整个 `body` 重算时重复跑 `OpenTargets.subject` 正则/路径解析）；`actionBarTags` 仅在模板或选中条目类型变更时重算；减少外层多重 `.animation(...)` 对整列表的扩散。
- `ClipRowView.swift`：去掉空闲/常见路径的冗余悬停动画与重复 `OpenTargets.subject(for:)` 计算；保证键盘 `↑/↓` 零事务直切。
- `SpotlightTagBar.swift`：为 `MoreTemplatesMenu` 加轻量缓存键（`contentKind` + `templates.count` + 最近更新时间/哈希），避免每次 hover 重复筛选排序。
- `ClipboardWatcher.swift`：默认轮询间隔 `0.12s` → **`0.30s`** 并设置 **`timer.tolerance = 0.10`** 允许系统定时器合并省电；由于 `PanelManager.showMain()` 在唤起前已主动调用 `pollNow()`，**唤起剪贴板新鲜度仍为 0ms**！
- **CoreAnimation/状态泄漏审计**：检查 `PanelToastHost`、`VisualEffectView`、`FloatingActionBarController` 避免重复建层或未释放观察者。

### 4. 可复现性能基准与验收
- 新增纯性能单测 `Tests/ClipForgeNativeTests/PanelPerfBenchmarkTests.swift`（`measure` / 纳秒级计时）：验证 `OpenTargets.subject`、`filteredClips`、`SpotlightTagBar.menuSections`、`computeSpotlightBarFrame`、`computeMainPanelOrigin`、以及 `show/hide` 状态机路径耗时。
- 协调者实机验收：对比冷启及运行后 `vmmap`（`Physical footprint`、`CoreAnimation` 区域数）、`swift build -c release`、`swift test` 全绿、0 Swift 警告、所有改动文件 ≤ 500 行、真实安装 `/Applications/ClipForge.app`、旧库 `clipforge.sqlite` 字节与 mtime 零变化。

## 非目标
- 不删除任何剪贴板数据、分组、标签、提示词模板或设置页功能。
- 不修改 `AppModel.swift`（已达 500 行上限）。
- 不修改 `crates/clipforge-core` 与 `src-tauri/`。
