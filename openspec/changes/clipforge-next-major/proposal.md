# 提案：ClipForge 下个大版本整合（clipforge-next-major）

> 状态：**审核材料已提交，实施待放行** — 基于 Clipen.app 逆向与 pot-desktop 源码分析（2026-12-02）。
> 配套：[design.md](./design.md)、[architecture.md](./architecture.md)（完整架构）、[capabilities.md](./capabilities.md)（85 项能力）、[视觉原型](../../../docs/prototypes/clipforge-next-major.html)（5 个窗口 label / 16 个视觉场景）、[tasks.md](./tasks.md)、[specs/](./specs/)（9 个 capability delta）。
> 术语统一：**surface = 窗口 label**，全案固定 5 个；**view = 窗口内的视觉/交互状态**，原型共 16 个场景（15 个窗口视图 + 1 个托盘入口）。Phase 1–5 与任务编号 P1–P5 含义相同。
> 前置铁律：AGENTS.md「ClipForge 首先必须是快速剪贴板工具，不是平台、不是 AI 工作台」。本提案严格按盟哥 2026-12-02 定调分工：

| 参照对象 | 吸收范围 | 不吸收 |
|---|---|---|
| **pot-desktop** | 截图功能 + 截图翻译；**系统 OCR 三平台适配**（macOS Vision 二进制 / Windows.Media.Ocr / Linux tesseract）、**自定义 OpenAI-compatible endpoint + 系统代理 + Ollama 本地模型**的接入方式 | GPL 代码复制、eval 插件、Tauri v1 API、魔法字符串事件协议 |
| **Clipen** | 交互与体验、功能取舍、预览小窗、详情页交互 | Swift 实现、macOS 专属材质、Pro 订阅；**模型自动下载由 ClipForge 现有 provider 机制承接，不照搬** |
| **ClipForge 自身** | 跨平台能力（Tauri v2 + React + Tailwind 语义 token）、现有剪贴板闭环、**41 条 MCP 工具完整能力**、**用户配置网关（provider/baseUrl/apiKey）**、**macOS 内置 Vision OCR** | 不为吸收而牺牲跨平台、MCP 完整性或热路径性能 |

### 盟哥 14:36 审核意见落地（硬约束）

1. **端侧小模型不排除**：支持小 B 模型；用户可配置网关与国内镜像；复用现有 `baseUrl/apiKey/provider` 与 OpenAI-compatible 契约，**不内置模型权重、不自动下载**。
2. **MCP 完整能力保持**：`src-tauri/src/mcp/specs.rs` 的 41 条工具与 golden 断言不得削弱；新增工具按 AGENTS.md 登记 `agent-extension-seams` 同源计数。
3. **Apple 内置 OCR 必须支持**：macOS 走现有 `apple-vision-v2`（`VNRecognizeTextRequest`），Windows 走 `Windows.Media.Ocr`，Linux 走本地端点；pot 的 `system_ocr.rs` 三平台分支为设计参照，**不复制 GPL 源码**。
4. **截图交互纠正**：截图本身是独立功能，确认后直接显示截图图片预览，底部操作区提供 OCR、标注、复制图片、保存与重截；OCR 不自动触发、不影响原图。OCR 在当前工作区展开为“左原图 / 右内容”双栏，支持 hover 复制、链接跳转与翻译；截图支持 Pin，并可翻阅全部 Pin。
5. **原生体验边界**：Live Text 私有选择手柄在 Tauri WebView 中不可得；采用 **Rust 原生识别 + 自有双栏结果层** 达到交互等价，不承诺系统级手柄。

## Why

1. **Clipen 证明了「不是滚动列表」的剪贴板体验上限**。它原文写着 "Clipen isn't a list you scroll — it's a keyboard-first ring"，把选择成本降到肌肉记忆；其 Preview / Smart Reference / ItemDetailView 三层递进（弹窗预览 → 保留预览小窗 → 结构化详情）是 ClipForge 当前缺失的体验层。
2. **pot-desktop 的截图能力成熟且技术栈同源**。它的 macOS 分支用 `screencapture -i -r`，其他平台用全屏遮罩框选；OCR 与翻译服务统一契约 + `name@id` 多实例。ClipForge 已有 `snipaste-parity`（截屏/贴图）与 `ocr-image-text-extraction`、`local-model-quick-integration`，具备整合基础；本提案把截图整理为独立工作区，而不是 OCR 结果窗。
3. **ClipForge 需要一次架构梳理**。当前 30+ active 提案并行，交互入口分散。盟哥定调「好用和简单、架构梳理清楚」——本提案以「一个主面板 + 两个辅助层（预览小窗、详情） + 一个独立功能工作区（截图）」收敛，不再扩散新 surface。

## What Changes（五阶段，每阶段独立交付）

### Phase 1 — 交互骨架：键盘优先环形（Clipen 核心体验）
- `⌘ + V`（Windows/Linux 为 `Ctrl + V`）连点循环最近 N 条，松开粘贴；默认关，显式启用；与现有单击 V 共存降级。
- 循环态内 `F` 进入搜索、`X` 轮换变换、`S` 快速总结、`Space` 预览、`D` 进详情、`P` 置顶、`G` 成组——**一套键位贯穿所有层**，不做多套快捷键；尚未交付的层先保留键位入口，Phase 2/3 接入后自然生效。
- 置顶上限 5；多选按 `G` 快速建组，内联命名、直接成组、可撤销；已有成组可折叠；变换仅确定性文本（大小写/Base64/JSON/camel-snake），不含 AI。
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
- **快速总结与编辑**：当前条目按 `S` 或点「快速总结」，复用现有 Agent provider 与小 B 模型端点；结果在 `preview` 层展示，可复制、直接编辑、保存为新片段或应用建议标签。总结提示词可在设置中配置（用途模板 + 用户覆盖层），不散落在插件里。仅用户显式触发，不后台扫描历史；网络模型读取全文前展示本次输入范围，失败可取消且不影响剪贴板主路径。

### Phase 4 — 独立截图工作区 + OCR 双栏 + Pin（pot 功能，ClipForge 交互）
- 触发：全局热键 + 托盘 + 工作区内「重新截图」；macOS 用 `screencapture -i -r`，跨平台用全屏遮罩框选 + DPI 换算。
- 框选确认即裁剪，右键取消；裁剪图可选入剪贴板历史。
- **截图是一等功能**：确认后直接显示截图图片预览，底部固定操作区提供 OCR、标注、复制图片、保存与重新截图；不自动 OCR、不自动翻译、不打开结果详情窗。
- **标注与复制**：标注生成独立注释层，可隐藏/清除；复制或保存时可输出含当前标注的图片，原始截图保持不变。
- **OCR 双栏**：用户点击 OCR 后，在同一工作区切换“左原图 / 右 OCR 内容”；支持 hover 高亮、逐行/全部复制、链接跳转与双栏内翻译，可返回纯图片预览。OCR 走平台原生（macOS Vision / Windows.Media.Ocr），无原生能力时回落本地端点。
- **Pin 与全部翻阅**：当前截图可 Pin；工作区内可上一条/下一条或打开 Pin 列表，遍历全部 Pin 截图；每张截图独立保留标注、OCR 与翻译状态，不串图、不串文本。
- **原生等价说明**：macOS Live Text 选择手柄属系统私有视图，Tauri WebView 无法直接复用；以「原生识别 + 自有双栏结果层」达到交互等价。
- 服务统一契约 `info + invoke`，支持 `name@id` 多实例；OCR 侧新增适配层，现有 `ocr_extract` 等命令不改动。
- 网关、国内镜像与小 B 模型端点复用现有 provider/baseUrl/apiKey；不内置权重、不自动下载，密钥全链路脱敏。
- MCP：Phase 4 不新增/不削弱 MCP 工具；41 条 golden 断言保持。
- 与 `snipaste-parity` 划界：截图工作区消费其截图/标注能力，不重复造底层引擎；若 snipaste 未放行，Phase 4 用最小截图分支独立交付。

### Phase 5 — 架构梳理与收敛（盟哥「好用和简单」）
- 梳理 surface 矩阵：固定 `main` / `preview` / `detail` / `screenshot` / `settings` 五个 label；截图框选、原图预览、OCR 双栏、翻译与 Pin 翻阅均归属 `screenshot`，不新增 `translate-{id}`。16 个原型场景中，15 个窗口视图是这些 label 内的状态，另 1 个为托盘入口。新增窗口必须先改本提案与 surface spec。
- 统一窗口定位：按鼠标所在显示器 + DPI 换算 + 边缘翻转（修当前 `Y=978` 越界）；失焦延迟关闭 + focus/move 取消；图钉态不自动关。定位与失焦内核随首个消费者（Phase 2）交付，Phase 5 只做全 surface 收敛与回归，不造成前置依赖倒置。
- 统一配置同步：基于现有 SQLite/settings 的 debounce 写盘 + 事件广播，不引入 plugin-store。
- **插件管理**：设置层新增「插件」分区，复用 `agent-plugin-runtime` 的 manifest、rquickjs 沙箱与生命周期；支持本地包安装、启用/停用、卸载、权限确认、schema 驱动配置、日志与自检。动态工具继续走 `plugin.<包名>.*` 注册口，不并入宿主 41 条 golden 契约；不做插件市场、静默安装或自动启用。
- 统一功能取舍闸门：任何新增功能必须回答「属于哪个 surface、快捷键是什么、默认开关、是否可删」，答不全不进主线。

## 明确不做

- **Clipen**：Swift 实现、macOS 专属材质/权限模型、Pro 订阅；「键盘环形」思想吸收，但不照搬其按 App 浮出的 AX 依赖（改 sourceKey）。
- **pot-desktop**：GPL 代码复制、`eval` 插件执行、任意用户可控外部命令、划词翻译、Tauri v1 API、魔法字符串事件协议、`dangerouslySetInnerHTML`；三平台 OCR 仅吸收设计，不复制源码。macOS `screencapture` 是固定参数、固定路径的白名单系统调用，不属于开放命令执行面。
- **ClipForge 自身**：云同步/账号/团队共享、AI 对话面板、语义检索控制台（AGENTS.md 明令后置）；**不削弱 MCP 41 条工具完整能力**；**不内置/不自动下载模型权重**；不建插件市场、不静默安装/启用插件、不让插件绕过 preview/confirm 写历史。
- **与既有提案重叠**：截屏/贴图底层与标注引擎属 `snipaste-parity`；本提案只做独立截图工作区与交互整合，不重复造轮子。端侧模型推理托管属 `pi-sdk-agent-foundation` 明确不做，本提案仅做端点配置。
- **原生体验边界**：不追求复刻 macOS Live Text 私有选择手柄（技术上不可得），以自有结果层达成交互等价。

## 风险与对策

| 风险 | 对策 |
|---|---|
| 环形热键与现有 V 分支冲突 | 默认关；冲突 warning 降级；不改现有单击 V 行为 |
| 预览小窗与详情造成 surface 扩散 | Phase 5 设闸门；每阶段只新增一个 label，登记进 surface 矩阵 |
| 截图翻译依赖外部服务密钥 | 用户自配网关/镜像，密钥走现有脱敏（`[redacted]`），不进前端明文 |
| 端侧小模型端点不可达 | 复用现有 provider/baseUrl 错误通道；不内置权重、不自动下载；失败不阻塞截图 OCR |
| MCP 完整性被破坏 | 41 条工具 golden 断言保持；新增工具按同源计数登记 |
| Live Text 原生手柄不可得 | 明确为原生等价：原生识别 + 自有结果层 hover/选中复制；不承诺系统级手柄 |
| 与 30+ active 提案撞车 | 逐项在 design.md 划界；实施前再查 `openspec list` |
| 跨平台退化 | 所有平台分支隔离在 Rust 层；前端只消费归一化结果 |

## 与其他提案的关系

- `snipaste-parity`：Phase 4 消费其截图/标注产物，不重建；两者独立放行。
- `pinned-floating-panel`：Phase 5 图钉语义沿用其结论。
- `ocr-image-text-extraction` / `local-model-quick-integration`：Phase 4 复用现有 OCR 命令与 `apple-vision-v2`；后者已标 superseded，端点配置统一走现有 provider/baseUrl，不在本提案重建本地推理。
- `pi-sdk-agent-foundation`：端侧小模型仅做用户配置端点（Ollama/llama-server），不承接本地模型推理托管。
- `agent-extension-seams`：MCP 41 条工具 golden 断言与 L2/L3 同源计数保持；Phase 4 不新增工具则不动计数。
- `detail-page-information-architecture`：Phase 3 在其基础上扩展，不另起详情页。
- `agent-plugin-runtime`：Phase 5 插件管理消费其 manifest、rquickjs 沙箱、`powerpack.*` 与动态工具注册口；本提案只做用户管理 surface，不重写运行时。Phase 4 明确不建 eval 路径。
- `ai-model-plugin-productization`：快速总结沿用其 `fast-summary` 用途路由、`AIOutput` 四类结果与隐私默认值；提示词模板复用 `agent-plugin-runtime` Phase 4 的注册表与用户覆盖层，不在本提案重建模型配置或标品化体系。
- `product-iteration-master-plan`：本提案是 W1 收口后的体验升级 + W4 基础设施前置，不改变五波次主线。

## 验收判据

- Phase 1：环形 10 次无丢键；松开粘贴正确率 100%；`test:perf-panel` 全绿。
- Phase 2：Space 预览不粘贴；双击 Space 预览保留；空闲自动关闭；按来源 App 浮出跨平台可用。
- Phase 3：D 键逐字段展开；表格编辑存回正确；详情页离开保护与标签写回不回归；`S` 总结当前条目可取消、可复制、可保存为新片段，未配置模型时基础功能可用。
- Phase 4：截图确认后直接显示原图与底部操作区；标注、复制图片、保存可用；OCR 双栏左原图右内容，hover/选中/复制、链接跳转、翻译可用；全部 Pin 翻阅不串状态；macOS 走 Vision、Windows 走 Media.Ocr、Linux 回落本地端点；网关/镜像/小模型端点可配且脱敏；41 条 MCP 工具 golden 断言保持；无 eval/任意命令执行路径，`screencapture` 白名单调用符合安全约束。
- Phase 5：5 个 label 与 16 个场景映射完整；窗口多屏不越界；新增功能闸门生效；插件安装/启停/卸载/权限/配置/日志/自检闭环可用，坏插件不影响宿主 41 条工具与剪贴板主路径。
- 全程：`pnpm build:web`、`pnpm test:unit`、`cargo check`、`openspec validate --all --strict` 绿；公共能力中文注释、单文件 ≤500 行。

## Alternatives 考察过

- **照搬 Clipen Swift 实现**：跨平台目标冲突，端侧模型不可复用，否。
- **照搬 pot-desktop 源码**：GPL-3.0 传染 + Tauri v1 API 不兼容 + eval 安全面，否。
- **先做服务层再补交互**：盟哥定调「好用和简单」，应先体验层后基础设施，否。
- **把截图翻译做成独立 App**：违反 surface 收敛原则，否。
