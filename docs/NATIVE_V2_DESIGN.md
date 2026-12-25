# ClipForge Native v2 — 原生 macOS 架构与功能设计方案

> 状态：**方案与浅色 Apple Design 高保真原型待评审**（2026-12-25）。
> 默认视觉方向：**浅色默认 · Apple Porcelain / Liquid Glass · 单色极细线性图标 · 克制留白与高对比排版**（支持系统外观自动切深色）。
> 配套可交互原型：[clipforge-native-v2.html](./prototypes/clipforge-native-v2.html)（浏览器直接打开即可体验浅/深模式、键盘操作、流式提示词优化与右边缘自动翻转）。

## 1. 为什么必须彻底转向原生 macOS 壳

基于 2026-12-25 沙箱实机反馈，现有「Tauri v2 多 WebView 窗口」路线在高频剪贴板场景触碰了三个物理天花板：

| 痛点 | 根因（Tauri WebView） | 原生 macOS（AppKit + SwiftUI）结果 |
| --- | --- | --- |
| **详情页打开卡顿** | 每次新建独立 `detail` 窗口都要冷启动一个全新 WebKit WebContent 进程，加载 React/CodeMirror/Shiki/DiffView（300ms–1.2s + 白闪） | 单进程常驻 **1 个预热 Companion `NSPanel`**，唤起仅 `orderFront` + 弹簧帧动画，**≤ 8ms（1 帧），零白闪** |
| **遮挡且位置不可预测** | `window/detail.rs` 直接 `.center()` 怼在屏幕正中央，与主面板脱离空间关系 | **严格锚定主面板右侧 `+8px`**（右空间不足自动翻转左侧 `-8px`），垂直顶对齐且不越出 `visibleFrame` 底边，**永不遮挡主面板** |
| **主面板丑、质感差、内存重** | CSS 模拟毛玻璃、自绘 chrome、WebView 字体抗锯齿与滚动阻尼逊于原生；常驻内存 `166MB+`（历史峰值 `712MB`） | 原生 `NSVisualEffectView`（`.popover` / `.hudWindow` 材质）+ `SF Symbols` + `NSTableView` 物理惯性滚动 + `NSTextView` 原生编辑；常驻内存 **`25–45MB`** |

## 2. 极致性能预算（硬红线）

| 指标 | 目标值 | 保障机制 |
| --- | --- | --- |
| 冷启动到可交互 | **< 120ms**（唤起热路径 **≤ 8ms**） | 无 WebKit 进程、无 JS bundle 解析、窗口启动即预建隐藏态 |
| 上下键切条刷新预览 | **< 2ms**（视觉 0 延迟） | SQLite 摘要常驻内存 + 按 `id` 同步查缓存/异步补全，零跨进程序列化 |
| 面板常驻总内存 | **25–45MB** | 单原生进程 + 轻量 Rust dylib，仅图片缩略图走 LRU 缓存 |
| 滚动帧率 | **120Hz ProMotion 满帧** | AppKit `NSTableView` / SwiftUI `LazyVStack` 复用单元，无 DOM 重排 |
| 主面板 ↔ 详情切换 | **零窗体销毁/重建** | 同一个 Companion `NSPanel` 内部形态切换（预览 `380px` ⇄ 详情 `660px`），Critically damped spring（`damping: 1.0, response: 0.24`） |

## 3. 核心空间架构：双面板统一模型（绝不乱弹窗）

彻底废除 `.center()` 大窗口，全应用核心高频流**只有两块空间耦合的原生 `NSPanel`**：

```text
  ┌─────────────────────────┐  8px  ┌────────────────────────────────────────┐
  │  Main Panel (400×520)   │◄─────►│  Companion Panel (同一块预热 NSPanel)   │
  │  • 搜索框 (自动聚焦)     │       │  三态无缝切换：                         │
  │  • 轻量胶囊筛选条        │       │  1. Quick Look 预览 (380×520)          │
  │  • 高密度列表 (1-9 直达) │       │  2. 详情/原生编辑/双栏 Diff (660×560)  │
  │  • 底部单行快捷键提示    │       │  3. Writing Tools 提示词浮层 (420×520) │
  └─────────────────────────┘       └────────────────────────────────────────┘
         ▲ 始终保持可见与焦点                  ▲ 靠右边缘时自动翻转到左侧 -8px
```

### 智能贴边定位算法（纯函数，单测全覆盖）
1. 输入：`mainFrame`、`screen.visibleFrame`、`companionSize`、`gap = 8`。
2. 优先：`rightX = mainFrame.maxX + gap`；若 `rightX + companionSize.width <= visibleFrame.maxX`，停靠右侧。
3. 否则：`leftX = mainFrame.minX - gap - companionSize.width`；若 `leftX >= visibleFrame.minX`，**自动翻转左侧**。
4. 兜底（极窄屏）：贴屏幕右缘并压缩 Companion 宽度，确保 `mainFrame` 关键列表区仍露出。
5. 垂直：`y` 优先与 `mainFrame` 顶边对齐（AppKit 坐标系 `maxY`），向下溢出则抬高至 `visibleFrame.minY + 8`。

### 键盘第一原则（双手不离键盘）
- 全局热键唤起 Main Panel → 搜索框立刻聚焦；
- `↑` / `↓`：切条（Companion 打开时 **0ms** 跟随刷新，绝不抢 Main 焦点）；
- `1–9`（配合 `⌘` 或裸按配置）：直接粘贴对应行；`↵`：粘贴当前选中项并自动收起；
- `Space`：即时开/关侧边 **Quick Look 预览**（双击 `Space` 钉住为桌面 Reference 窗）；
- `⌘E` / `E` / `→`：Companion 原地平滑扩宽至 **详情 / 原生编辑**（`⌘S` 保存）；
- `⌘⇧O`：在 Companion 呼出 **Writing Tools 级提示词优化**（4+1 预设 + 流式 + 三出口）；
- `Esc`：**逐级退回**（编辑草稿确认 → 提示词/详情 → 预览 → 关闭主面板）。

## 4. 功能设计（克制、原生、高密度）

### 4.1 主面板（`400×520`）
- **材质**：`NSVisualEffectView`（`.popover` + `followsWindowActiveState`）+ `14px` 连续圆角（`continuous`）+ `0.5pt` 内描边高光。
- **顶栏**：无冗余标题栏与假红绿灯！只有 `38px` 原生搜索栏（放大镜 + 输入框 + 右侧轻量 `⌘K` / 设置小图标）。
- **筛选胶囊条（`26px`，可横滑）**：`全部` · `已收藏` · `代码` · `提示词` · `图片`（后续无缝接分组与 `#tag`）。
- **高密度列表行（`48px` 单行距清爽层级）**：
  - 左侧：类型语义图标 / 小缩略图（`24×24`）
  - 中间：标题/首行（SF Pro 13pt Medium）+ 副行（来源 App · 相对时间 · 可选 1–2 个微 Tag）
  - 右侧：永久收藏锁标 + 快捷键角标（`⌘1`–`⌘9`）
- **底栏（`28px`）**：左侧 1 句实时状态/条数，右侧紧凑快捷键提示（`↵ 粘贴` · `Space 预览` · `⌘E 详情` · `⌘⇧O 优化`）。

### 4.2 Companion 侧面板（三态合一）
1. **Quick Look 预览（`380px`）**：完整文本/代码/Markdown/高清图/链接卡片/文件存在性检查；无编辑负担，按 `Space` 秒关。
2. **详情 / 原生编辑 / Diff（`660px`）**：
   - 顶栏分段控件：`浏览` / `编辑` / `Diff`，右侧一键 `复制` / `粘贴` / `钉住`。
   - **原生 `NSTextView` 编辑器**：天然 120Hz、完美支持中文输入法（IME）、原生撤销栈、拼写/查找、等宽字体（`SF Mono`）+ 轻量语法高亮（`Highlightr` 或 Rust `syntect` token，零 WebKit）。
   - **原生双栏 Diff**：直接消费 Rust `prompt_optimizer::diff`（`similar` crate）输出的结构化行级 hunks，红删绿增零卡顿。
   - **底部 Meta 条**：来源 App、字数/行数、内联 Tag 编辑、永久收藏锁。
3. **提示词优化（Apple Writing Tools 体验）**：
   - 预设胶囊：`结构化` · `精简` · `英文改写` · `代码排障` · `自定义`；同核单次变换：`摘要/待办` · `报错定位` · `结构说明` · `中⇄英翻译`。
   - **本地零 Token 体检条**：实时标出 `{{var}}` / `<tag>` / `$ENV` 占位符；命中 `sk-...` / `Bearer` / 私钥时显示温和黄色警示并提供「发送前自动脱敏」开关。
   - **流式逐字渲染 + 秒级停止**：消费 Rust `prompt_optimizer` SSE 流与 `CancellationToken`。
   - **安全三出口（绝不静默覆盖原历史）**：`直接复制` / `另存为新条目并永久收藏` / `替换草稿（进 Diff）`。

## 5. 技术架构与已有资产 100% 复用

```text
┌────────────────────────────────────────────────────────────────┐
│ macOS Native Shell (apps/macos-native/ — Swift 6 + SwiftUI)    │
│ • AppKit NSPanel 管理器（零遮挡锚定/多屏 DPI/失焦收起/瞬时显隐） │
│ • MainPanelView (NSTableView/LazyVStack) + CompanionPanelView  │
│ • NSTextView 原生编辑器 + Native Diff + Writing Tools 优化浮层  │
└───────────────────────────────┬────────────────────────────────┘
                                │ UniFFI (Swift async/await + Callback)
                                ▼
┌────────────────────────────────────────────────────────────────┐
│ Rust Core (crates/clipforge-core/ — 从 src-tauri/ 平移去 Tauri)│
│ • 100% 复用：SQLite + FTS5 v4 + 永久收藏保护                    │
│ • 100% 复用：剪贴板采集 / 精确指纹写回抑制 / 去重               │
│ • 100% 复用：prompt_optimizer (presets/guard/diff/stream/runner)│
│ • 100% 复用：Apple Vision OCR / SettingsService / MCP 41 工具   │
└────────────────────────────────────────────────────────────────┘
```

### 资产取舍（不浪费已投入工作）
- **全部保留并复用**：`src-tauri/src/prompt_optimizer/*`、`docs/PROMPT_OPTIMIZER_CONTRACT.md`、SQLite schema/FTS5 v4、`clipboard/*`、`settings_service/*`、`ocr/builtin/macos.rs`、`mcp/*`（41 工具）。
- **Native v2 不再需要（避免负资产）**：WebView 里的 CodeMirror 6、Streamdown、`@git-diff-view/react`、Shiki JS、`DetailWindowApp.tsx`、独立 `detail.html`（仅在旧 Tauri 兼容/Windows 壳留存，不进入原生 macOS 包）。

## 6. 迁移与实施路线图（小步可验、随时可用）

| 阶段 | 目标 | 验收标准 |
| --- | --- | --- |
| **N0 原型定稿（当前）** | 用 [clipforge-native-v2.html](./prototypes/clipforge-native-v2.html) 确认视觉质感、贴边规则、三态切换与提示词优化流 | 用户点头确认原型 |
| **N1 核心抽离** | 建立 `crates/clipforge-core`（无 Tauri 依赖），迁移 `prompt_optimizer` + `clips` + `guard` + `diff`；接入 `uniffi` 生成 Swift bindings | `cargo test` 全绿 + 生成 `.xcframework` 与 Swift 包可被测试调用 |
| **N2 原生双面板 MVP** | 新建 `apps/macos-native/`：AppKit `NSPanel` 主面板（全局热键、搜/筛/列表/粘贴/写回抑制）+ 预热 Companion 侧边 Quick Look 预览 | 冷启动 < 120ms，唤起 ≤ 8ms，常驻 < 45MB，靠右自动翻转零遮挡 |
| **N3 原生编辑/Diff + 提示词优化** | 接入 `NSTextView` 编辑/保存、Rust `similar` 原生双栏 Diff、Writing Tools 式流式提示词优化与三出口 | 流式零卡顿、取消零竞态、变量丢失告警与敏感脱敏实机通过 |
| **N4 全量能力收敛与切换** | 补齐分组/Tag、设置窗（SwiftUI `Form`）、托盘菜单、Apple Vision OCR、MCP 41 工具伴随入口 | 与稳定版生产库只读迁移验证通过后切换主用 |

## 7. 待拍板关键决策

1. **视觉风格**：是否确认原型里的「macOS 原生 Liquid Glass + 极简高密度单行」风格、主面板 `400×520` 尺寸与「右贴 `+8px` / 左翻 `-8px`」零遮挡法则？
2. **原生路径范围**：macOS 率先切到 `SwiftUI/AppKit + Rust Core (UniFFI)` 独立 app 目录（`apps/macos-native/`），原有 Tauri 版本保持冻结作 Windows / 回滚基线——是否同意？
3. **N1 切入点**：原型点头后，先从最小的 `crates/clipforge-core`（`prompt_optimizer` + UniFFI）打通 Swift 调用闭环，还是直接一起搭 `N2` 主面板壳？
