# Tasks: 面板极致性能、动效收紧与顶栏按钮隐藏（`panel-perf-and-topbar-cleanup`）

## 0. 基线调研与方案设计（协调者）
- [x] 采集运行态基线（PID `43732`：`CPU 5:53.07`、`Physical footprint 135.7M / peak 185.4M`、`CoreAnimation 341 regions`）
- [x] 定位 5 大性能/动效根因与顶栏右上角 4 颗扩展圆钮来源
- [x] 创建 `proposal.md` 与 `tasks.md`

## 1. 顶栏隐藏 + 显隐零延迟 + 动效收紧
- [x] `apps/macos-native/Sources/ClipForgeNative/Theme/DesignTokens.swift`（122 行）：收紧全局动效曲线（`ease=0.12s` / `easeFast=0.07s` / `easeSnappy=0.09s` / `spring=0.14s`）
- [x] `apps/macos-native/Sources/ClipForgeNative/Views/FloatingActionBarView.swift`（184 行）：用轻量 `.shadow` 替代离屏 `.blur(radius: 8)`；无扩展圆钮时零多余转场与布局间距
- [x] `apps/macos-native/Sources/ClipForgeNative/Windows/FloatingActionBarController.swift`（119 行）：去掉 `setFrame` 动画，显隐极速化（show `0.05s` 纯 GPU `alpha` / hide `0ms` 即时 `orderOut`）
- [x] `apps/macos-native/Sources/ClipForgeNative/Windows/PanelManager+ActionBar.swift`（166 行）：新增 `FloatingBarFlags.showsTopBarExtensions = false` 隐藏右上角 4 颗扩展圆钮（保留完整定义与跳转逻辑）
- [x] `apps/macos-native/Sources/ClipForgeNative/Windows/PanelManager+Presentation.swift`（131 行）：去掉主面板与 Companion 的 `setFrame` 动画，show 极短 alpha（`0.05s` / `0.09s`）/ hide `0ms` 即时 `orderOut`
- [x] `apps/macos-native/Sources/ClipForgeNative/Windows/PanelManager.swift`（495 行）：按需 `invalidateShadow()`（仅隐藏→可见或尺寸变更时），辅助窗口仅在可见时 `orderOut`

## 2. 列表热路径降噪 + 空闲 CPU 收敛（Worker B）
- [x] `apps/macos-native/Sources/ClipForgeNative/Views/MainPanelView.swift`（491 行）：收敛 `footerOpenSubject` 计算与外层泛化动画，减少整列表重算
- [x] `apps/macos-native/Sources/ClipForgeNative/Views/ClipRowView.swift`（392 行）：移除冗余 hover 动画事务，`contextMenu` 增加 `mayHaveOpenSubject` O(1) 预筛
- [x] `apps/macos-native/Sources/ClipForgeNative/Views/SpotlightTagBar.swift`（340 行）：`MoreTemplatesMenu` 1.0s 节流刷新，去掉冗余 hover 动画
- [x] `apps/macos-native/Sources/ClipForgeNative/Services/ClipboardWatcher.swift`（268 行）：默认轮询 `0.12s` → `0.30s` + `tolerance = interval / 3`（同步更新 `SmartActionsAndDraftTests.swift:102`）
- [x] `apps/macos-native/Sources/ClipForgeNative/Views/Components.swift`（461 行）：`CFButton` 尊重 `reduceMotion`；审计 `VisualEffectView` 零冗余写入

## 3. 性能基准单测
- [x] 新增 `apps/macos-native/Tests/ClipForgeNativeTests/PanelPerfBenchmarkTests.swift`（133 行）：覆盖显隐几何/动作条/标签菜单/搜索路径/OpenTargets 基准与「隐藏右上角圆钮 + 保留扩展定义」回归断言

## 4. 协调者验收与上线
- [x] 全文件 ≤ 500 行、0 Swift 警告、`swift build && swift test` 全绿（**206 passed, 0 failed**）
- [x] `swift build -c release && bash scripts/bundle-app.sh --install` 并重启 `/Applications/ClipForge.app`（`19M`，PID `31697`，`"ClipForge Dev"`）
- [x] 采集上线后指标（`Physical footprint 58.0M / peak 58.4M`、`CoreAnimation 116 regions / 3.8M`、旧库 `clipforge.sqlite` 未动）
- [x] 同步更新 `docs/PROPOSAL_ROADMAP.md` 与 `tasks.md`
- [x] 提交并推送到 `origin/feat/macos-native-v2`
