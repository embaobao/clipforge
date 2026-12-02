# 提案：ClipForge 下个大版本整合（clipforge-next-major）

> 状态：**待盟哥审阅放行** — 基于 Clipen.app 逆向与 pot-desktop 源码分析（2026-12-02）。
> 配套：[design.md](./design.md)、[tasks.md](./tasks.md)、[specs/](./specs/)（5 个 capability delta）。
> 前置铁律：AGENTS.md「ClipForge 首先必须是快速剪贴板工具，不是平台、不是 AI 工作台」。本提案严格按盟哥 2026-12-02 定调分工：

| 参照对象 | 吸收范围 | 不吸收 |
|---|---|---|
| **pot-desktop** | 截图功能 + 截图翻译（框选 → OCR → 翻译 → 结果） | 划词翻译、服务插件市场、Tauri v1 API、GPL 代码 |
| **Clipen** | 交互与体验、功能取舍、预览小窗、详情页交互 | Swift 实现、端侧 LLM、macOS 专属材质、Pro 订阅 |
| **ClipForge 自身** | 跨平台能力（Tauri v2 + React + Tailwind 语义 token）、现有剪贴板闭环 | 不为吸收而牺牲跨平台或热路径性能 |

## Why

1. **Clipen 证明了「不是滚动列表」的剪贴板体验上限**。它原文写着 "Clipen isn't a list you scroll — it's a keyboard-first ring"，把选择成本降到肌肉记忆；其 Preview / Smart Reference / ItemDetailView 三层递进（弹窗预览 → 保留预览小窗 → 结构化详情）是 ClipForge 当前缺失的体验层。
2. **pot-desktop 的截图翻译闭环成熟且技术栈同源**。它的 macOS 分支用 `screencapture -i -r`，其他平台用全屏遮罩框选；OCR 与翻译服务统一契约 + `name@id` 多实例；结果卡并行对比。ClipForge 已有 `snipaste-parity`（截屏/贴图）与 `ocr-image-text-extraction`、`local-model-quick-integration`，具备整合基础。
3. **ClipForge 需要一次架构梳理**。当前 30+ active 提案并行，交互入口分散。盟哥定调「好用和简单、架构梳理清楚」——本提案以「一个主面板 + 两个辅助层（预览小窗、详情） + 一个功能入口（截图翻译）」收敛，不再扩散新 surface。

## What Changes（五阶段，每阶段独立交付）

### Phase 1 — 交互骨架：键盘优先环形（Clipen 核心体验）
- `⌘ + V` 连点循环最近 N 条，松开粘贴；默认关，显式启用；与现有单击 V 共存降级。
- 循环态内 `F` 进入搜索、`X` 轮换变换、`Space` 预览、`D` 进详情、`P` 置顶、`G` 成组——**一套键位贯穿所有层**，不做多套快捷键。
- 置顶上限 5；成组折叠；变换仅确定性文本（大小写/Base64/JSON/camel-snake），不含 AI。
- 视觉沿用 Tailwind 语义 token；环形反馈 = 高亮 + 序号角标 + 状态栏，无新色板。

### Phase 2 — 预览小窗（Clipen Smart Reference 的跨平台化）
- 主面板内 `Space` 全尺寸预览当前项，`Space` 再按关闭，**不粘贴**。
- 双击 `Space` 送入 Reference 面板：主面板关闭、预览保留；可最小化到角落或移入独立小窗。
- `Auto-preview for` 按内容类型（图片/链接/代码/表格/PDF）自动浮出预览，空闲计时自动关闭（`Dismiss after`）。
- 按来源 App 自动浮出改为**平台无关的工作区规则**：记录 clip 的来源应用/工作区，切回时浮出预览（Windows/Linux 用窗口标题，macOS 用 bundle id，统一在 Rust 层归一化）。
- 复用现有 QuickPreviewCard，升级为独立 label 的 WebviewWindow，不新建前端框架。

### Phase 3 — 详情页面交互（Clipen ItemDetailView / DetailsPanelView）
- `D` 键逐项展开结构化字段：描述、字段（名称/地址/邮箱/电话/URL/颜色/字体/页数/来源 App）、关键词。
- 区块：PROPERTIES（只读字段）、NOTES（可编辑备注）、Table（可编辑表格，存回剪贴板项）。
- 结构化来源复用现有 `AIStructuring`/`clipboard-data-integrity` 能力；**AI 结构化默认关**，由用户在详情内显式触发。
- 详情页不新增独立路由之外的 surface：接入现有 `ClipDetailWorkspace`，只扩展信息结构，不改其离开保护与标签写回。

### Phase 4 — 截图 + 截图翻译（pot-desktop 的 ClipForge 化）
- 触发：全局热键 + 托盘 + 结果内「重新截图」；macOS 用 `screencapture -i -r`，跨平台用全屏遮罩框选 + DPI 换算。
- 框选确认即裁剪（无工具栏、无确认按钮），右键取消；裁剪图可选入剪贴板历史。
- 截图翻译闭环：裁剪 → OCR 识别 → 翻译 → 结果卡展示；OCR 与翻译服务统一契约 `info + invoke`，支持 `name@id` 多实例与顺序切换。
- 结果卡并列展示多服务结果，每卡独立重试/复制/折叠；**不引入翻译服务市场、不照搬 eval 插件**。
- 与 `snipaste-parity` 划界：Phase 4 只消费其截图/标注产物，不重建截图引擎；若 snipaste 未放行，Phase 4 用最小 screencapture 分支独立交付。

### Phase 5 — 架构梳理与收敛（盟哥「好用和简单」）
- 梳理 surface 矩阵：一个主面板 + Preview 小窗 + Detail 页 + Screenshot/Translate 窗口，全部按 label 路由，新增窗口必须在本提案登记。
- 统一窗口定位：按鼠标所在显示器 + DPI 换算 + 边缘翻转（修当前 `Y=978` 越界）；失焦延迟关闭 + focus/move 取消；图钉态不自动关。
- 统一配置同步：基于现有 SQLite/settings 的 debounce 写盘 + 事件广播，不引入 plugin-store。
- 统一功能取舍闸门：任何新增功能必须回答「属于哪个 surface、快捷键是什么、默认开关、是否可删」，答不全不进主线。

## 明确不做

- **Clipen**：Swift 实现、端侧 LLM（Gemma/Qwen）自动下载、Pro 订阅、macOS 专属材质/权限模型。
- **pot-desktop**：GPL 代码复制、`eval` 插件执行、外部命令执行、划词翻译、Tauri v1 API、魔法字符串事件协议、`dangerouslySetInnerHTML`。
- **ClipForge 自身**：云同步/账号/团队共享、AI 对话面板、语义检索控制台（AGENTS.md 明令后置）。
- **与既有提案重叠**：截屏/贴图/标注属 `snipaste-parity`；本提案不重复造轮子。

## 风险与对策

| 风险 | 对策 |
|---|---|
| 环形热键与现有 V 分支冲突 | 默认关；冲突 warning 降级；不改现有单击 V 行为 |
| 预览小窗与详情造成 surface 扩散 | Phase 5 设闸门；每阶段只新增一个 label，登记进 surface 矩阵 |
| 截图翻译依赖外部服务密钥 | 服务默认关闭；OCR 优先复用本地能力；密钥不进前端 |
| 与 30+ active 提案撞车 | 逐项在 design.md 划界；实施前再查 `openspec list` |
| 跨平台退化 | 所有平台分支隔离在 Rust 层；前端只消费归一化结果 |

## 与其他提案的关系

- `snipaste-parity`：Phase 4 消费其截图/标注产物，不重建；两者独立放行。
- `pinned-floating-panel`：Phase 5 图钉语义沿用其结论。
- `ocr-image-text-extraction` / `local-model-quick-integration`：Phase 4 直接消费其 OCR/本地模型能力。
- `detail-page-information-architecture`：Phase 3 在其基础上扩展，不另起详情页。
- `agent-plugin-runtime`：Phase 4 明确不建 eval 路径，插件统一走其 rquickjs 沙箱。
- `product-iteration-master-plan`：本提案是 W1 收口后的体验升级 + W4 基础设施前置，不改变五波次主线。

## 验收判据

- Phase 1：环形 10 次无丢键；松开粘贴正确率 100%；`test:perf-panel` 全绿。
- Phase 2：Space 预览不粘贴；双击 Space 预览保留；空闲自动关闭；按来源 App 浮出跨平台可用。
- Phase 3：D 键逐字段展开；表格编辑存回正确；详情页离开保护与标签写回不回归。
- Phase 4：截图→OCR→翻译端到端可用；多服务切换正确；无 eval/外部命令路径。
- Phase 5：surface 矩阵文档化；窗口多屏不越界；新增功能闸门生效。
- 全程：`pnpm build:web`、`pnpm test:unit`、`cargo check`、`openspec validate --all --strict` 绿；公共能力中文注释、单文件 ≤500 行。

## Alternatives 考察过

- **照搬 Clipen Swift 实现**：跨平台目标冲突，端侧模型不可复用，否。
- **照搬 pot-desktop 源码**：GPL-3.0 传染 + Tauri v1 API 不兼容 + eval 安全面，否。
- **先做服务层再补交互**：盟哥定调「好用和简单」，应先体验层后基础设施，否。
- **把截图翻译做成独立 App**：违反 surface 收敛原则，否。
