# ClipForge Native v2 — 100% 还原开发优化规格书（执行基线）

> 状态：**可执行规范（供 `omp` 或任意模型按此 100% 还原实施）**（2026-12-25）。
> 唯一视觉事实源：[clipforge-native-final.html](./prototypes/clipforge-native-final.html)。
> 本机工具链实测：macOS `27.3` · Swift `6.4.4` · Xcode `27.3` · Cargo `1.94.1` · `aarch64-apple-darwin`。

---

## 1. 工程结构（零污染现有 Tauri 分支）

```text
clipforge/
├── crates/clipforge-core/         # Worker 1：纯 Rust 核心（无 Tauri 依赖，静态库 + C/JSON ABI）
│   ├── Cargo.toml                 # 独立 package，crate-type = ["rlib", "staticlib"]
│   └── src/
│       ├── lib.rs                 # 模块导出与总门面
│       ├── anchor.rs              # 零遮挡贴边纯函数（右 +10pt / 溢出左翻 -10pt / 顶对齐夹逼）
│       ├── presets.rs             # 4+1 优化预设 + 4 原子变换预设（迁自 src-tauri）
│       ├── guard.rs               # 占位符丢失校验 + 敏感凭据检测与脱敏（迁自 src-tauri）
│       ├── diff.rs                # similar 结构化行级 diff（迁自 src-tauri）
│       ├── stream.rs              # OpenAI 兼容 SSE 解析与网关 URL 归一化
│       ├── groups.rs              # 分组 CRUD、自动规则匹配、解散保留条目
│       ├── notes_todo.rs          # Markdown `- [ ]` Todo 提取、勾选回写、版本快照
│       ├── dispatch.rs            # 外部 Agent 载荷构造（Claude Code MCP / Cursor DeepLink / Codex stdin）
│       ├── gateway.rs             # 多网关配置、TTFT 测速、超时降级路由
│       ├── store.rs               # SQLite 兼容层（favorite=1 永久保护 + FTS5 中文逐字切分）
│       └── ffi.rs                 # 稳定 `extern "C"` JSON ABI（clipforge_core_* + free）
│
└── apps/macos-native/             # Worker 2：纯 Swift 6 + SwiftUI/AppKit 原生薄壳（SPM 一键构建）
    ├── Package.swift              # macOS 14+ executableTarget（零 Xcode GUI 依赖）
    ├── Sources/ClipForgeNative/
    │   ├── AppMain.swift          # @main + NSApplicationDelegate + MenuBarExtra 托盘入口
    │   ├── Theme/
    │   │   └── DesignTokens.swift # 1:1 精确映射 clipforge-native-final.html token
    │   ├── Models/
    │   │   └── DomainModels.swift # ClipItem / ClipGroup / NoteItem / TodoItem / Gateway / DispatchTarget
    │   ├── Windows/
    │   │   ├── AnchorMath.swift   # 镜像 Rust anchor.rs，含 XCTest/Swift Testing 单测
    │   │   └── PanelManager.swift # 预热双 NSPanel（Main + Companion）、瞬时显隐、失焦收起、os_signpost
    │   ├── Views/
    │   │   ├── Components.swift   # GlassPanel / SegmentedPillTrack(滑动胶囊) / KeyCap / ToastBanner
    │   │   ├── MainPanelView.swift     # 396×530：搜索槽 + 可拖拽/双击改名/+新建分组条 + 感知条 + 列表滑块
    │   │   ├── CompanionView.swift     # 预热三态形变（392/512/416×530）：预览字段 / MD 随记行内 Diff / 派发
    │   │   ├── NotesCenterView.swift   # 三栏随记与 Todo 中心（1040×540）+ EventKit/Notes 状态
    │   │   └── SettingsCenterView.swift# 6 分组设置中心（940×540）：网关/Agent/提醒备忘/分组/常规/外观
    │   └── Services/
    │       ├── CoreBridge.swift        # ClipForgeCoreProviding 协议 + 内存/真实数据实现（含可撤销历史）
    │       ├── RemindersSync.swift     # Apple EventKit 双向同步专属列表 `ClipForge`
    │       ├── NotesSync.swift         # AppleScript 按需幂等同步至 Apple 备忘录 `ClipForge` 文件夹
    │       ├── KeychainStore.swift     # Security.framework 原生 Keychain API Key 托管
    │       └── ExternalDispatcher.swift# Cursor DeepLink / Codex stdin / Claude MCP / 剪贴板回贴
    └── Tests/ClipForgeNativeTests/
        └── CoreBehaviorTests.swift     # 贴边翻转、拖拽归组撤销、解散保留条目、Todo 解析单测
```

---

## 2. 像素级视觉 Token 契约（1:1 映射 `clipforge-native-final.html`）

| Token | 浅色（默认） | 深色（跟随系统 / 切换） |
| --- | --- | --- |
| 窗口圆角 `rWindow` | `20 pt`（`.continuous`） | `20 pt` |
| 卡片圆角 `rCard` | `14 pt`（`.continuous`） | `14 pt` |
| 列表行圆角 `rRow` | `11 pt`（`.continuous`） | `11 pt` |
| 胶囊圆角 `rPill` | `999 pt` | `999 pt` |
| 玻璃基底 `glass` | `rgba(255,255,255,0.80)` + `NSVisualEffectView(.popover)` | `rgba(30,33,40,0.80)` + `.popover` |
| 抬升面 `elevated` | `rgba(255,255,255,0.96)` | `rgba(42,45,54,0.96)` |
| 柔灰衬底 `well` | `rgba(15,23,42,0.036)`（无硬边框！） | `rgba(255,255,255,0.048)` |
| 强衬底 `wellStrong` | `rgba(15,23,42,0.065)` | `rgba(255,255,255,0.095)` |
| 主文字 `ink` | `#111318` | `#F3F5F8` |
| 次文字 `ink2` | `#5A6170` | `#9BA3B2` |
| 弱文字 `ink3` | `#8F96A6` | `#667085` |
| 强调蓝 `blue` / 柔底 | `#0071E3` / `rgba(0,113,227,0.09)` | `#4F8EF7` / `rgba(79,142,247,0.15)` |
| 成功绿 `green` / 柔底 | `#16A34A` / `rgba(22,163,74,0.09)` | `#4ADE80` / `rgba(74,222,128,0.12)` |
| 危险红 `red` / 柔底 | `#DC2626` / `rgba(220,38,38,0.08)` | `#F87171` / `rgba(248,113,113,0.12)` |
| 警示琥珀 `amber` / 柔底 | `#B45309` / `rgba(217,119,6,0.10)` | `#FBBF24` / `rgba(251,191,36,0.14)` |
| 统一动效曲线 | `timingCurve(0.22, 1.0, 0.36, 1.0)`（220–300ms，无过冲） | 同左（尊重 `accessibilityReduceMotion`） |
| 字体 | `SF Pro Text/Display` + `SF Mono`（序号/徽章/键帽/延迟） | 同左 |

---

## 3. 窗口几何与闭环交互契约

1. **Main Panel**：`396 × 530 pt`，无系统标题栏，圆角 `20pt`，内部三段：
   - 顶区：搜索槽（`38pt`，圆角 `12pt`，聚焦仅 `3pt` 蓝光环）+ 滑动胶囊分组条（`全部` + 动态分组带计数 + 右侧 `+` 新建）
   - 感知条：仅高价值条目滑入 1 行（Prompt → `派发优化` / 账单 → `看字段` / Todo → `同步 Todo` / 密钥 → `去脱敏` / 日志 → `派发诊断`）
   - 列表：每行 `50pt`，等宽微序号 `01–06` + `50pt` 类型徽章 + 双行标题/副行 + 收藏金星；连续滑动 `rowSlider` 高亮
2. **Companion Panel**：**唯一预热 `NSPanel`**（绝不使用 `.center()` 遮挡！），距 Main 严格 `10pt`（右溢出自动左翻 `-10pt`）：
   - `预览 / 字段`：`392 × 530 pt`（高亮代码/占位符 + 可单点复制的字段提取卡片）
   - `MD 随记编辑`：`512 × 530 pt`（沉浸排版 + 选区 `⌘K` 柔绿/柔红原地行内 Diff：`↵ 替换` / `保留在下方` / `放弃` + `同步至 Apple 备忘录`）
   - `动作与派发`：`416 × 530 pt`（非对话！2×2 单次原子动作 + 2×2 外部 Agent 直连 `Claude Code` / `Cursor` / `Codex CLI` / `Apple 备忘录` + 结果卡 `回贴 ⌘↵` / `存为随记`）
3. **分组闭环**：拖拽列表行到分组胶囊（松手归组 + 计数 `+1` 跳动 + 可撤销 Toast）；双击分组胶囊原地改名；点 `+` 原地新建；点击 Companion 顶栏分组胶囊循环/弹选切换；解散分组只置空 `groupId`，绝不删条目。
4. **随记与 Todo 中心（`1040 × 540 pt`）**：三栏 `NavigationSplitView`；勾销 Todo 经 `EventKit` 双向同步至 Apple 提醒事项 `ClipForge` 列表；「同步 Apple 备忘录」经 AppleScript 幂等写入 `ClipForge` 文件夹。
5. **设置与网关中心（`940 × 540 pt`）**：6 分组：`网关与模型`（Keychain 托管/一键测速/设为默认/添加兼容网关）、`外部 Agent`、`提醒事项与备忘录`、`分组与规则`、`通用与热键`（支持双击 Right ⌥）、`外观与材质`（实时模糊滑块 + 深浅切换）。

---

## 4. 验收门禁与可证伪硬指标

| 阶段 | 必过门禁 |
| --- | --- |
| **Worker 1（Rust Core）** | `cd crates/clipforge-core && cargo test && cargo build --release` 全绿（覆盖锚定翻转、分组增删改解散保条、Todo 解析勾销、占位符与密钥脱敏、SSE 分片、SQLite 永久收藏保护、`extern "C"` JSON ABI 冒烟） |
| **Worker 2（Swift Native）** | `cd apps/macos-native && swift build && swift test` 全绿；零编译错误、可启动原生 GUI 窗口；`os_signpost` 打点完备 |
| **集成终验（实机）** | 链接 `libclipforge_core.a`；实测唤起 `≤ 8ms`、常驻 `phys_footprint ≤ 45MB`、拖拽归组/撤销/双击改名/右边缘翻转/EventKit/Keychain 全链路通过 |

---

## 5. 派工铁律（零文件冲突）

- **Worker 1（Rust）** 独占：`crates/clipforge-core/**`（不碰 `src-tauri/`、`apps/`、`docs/`）
- **Worker 2（SwiftUI）** 独占：`apps/macos-native/**`（不碰 `src-tauri/`、`crates/`、`docs/`）
- 协调者负责验收、链接 `libclipforge_core.a` 并跑最终实机测试。
