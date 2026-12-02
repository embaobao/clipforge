# 设计说明：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 五阶段。盟哥定调：**pot 只吸收截图/截图翻译，Clipen 只吸收交互体验/功能取舍/预览小窗/详情页，跨平台架构保持清晰简单**。所有决策标注来源与边界。

## D1 一套键位贯穿所有层（Clipen 核心）
**决策**：`⌘+V` 环形循环；循环态内 `F` 搜索、`X` 变换、`Space` 预览、`D` 详情、`P` 置顶、`G` 成组。
**来源**：Clipen `QuickClipPanel.swift` 与本地化原文（"Tap F while the popup is open…"、"Tap X to open the tools…"、"Tap D to open the extracted fields…"）。
**为什么**：Clipen 原文 "isn't a list you scroll — it's a keyboard-first ring"。一套键位降低记忆成本，符合「好用和简单」。
**边界**：环形模式默认关；与现有 `use-panel-keyboard` 共存，冲突 warning 降级；不新增第二套快捷键体系。

## D2 三层递进的信息结构（Clipen 体验层）
**决策**：列表项 → `Space` 弹窗预览 → 双击 `Space` 保留预览小窗 → `D` 结构化详情。三层各自独立，不互相嵌套。
**来源**：Clipen `PreviewOverlayWindow.swift`、`ContentPreviewView.swift`、`ItemDetailView.swift`、`DetailsPanelView.swift`；原文 "Sends it to the Reference panel — the popup closes, the preview stays."
**为什么**：解决「看一眼 vs 细看 vs 编辑」三种需求，避免把所有信息塞进列表。
**边界**：复用现有 QuickPreviewCard 与 ClipDetailWorkspace；新增 label 只在 `window-placement` 登记，不扩散 surface。

## D3 预览小窗的跨平台化
**决策**：双击 `Space` → 主面板关闭 + 预览窗保留；可最小化到角落或独立窗；`Dismiss after` 空闲自动关；按来源 App 浮出改为**工作区规则**。
**来源**：Clipen Smart Reference + `ref.auto_surface` + `CollapsedReferenceBadge`、`AnchoredPopoverPanel`。
**为什么**：按 App 浮出依赖 macOS AX/NSWorkspace，跨平台须归一化到 Rust 层（macOS bundle id / Windows 窗口标题 / Linux WM_CLASS → 统一 sourceKey）。
**边界**：不引入 QuickLookUI / FoundationModels；前端只消费归一化 sourceKey。

## D4 详情字段与编辑
**决策**：详情 = PROPERTIES（只读）+ NOTES（可编辑）+ Table（可编辑，存回 clip）；`D` 逐字段展开。
**来源**：Clipen `PROPERTIES`/`NOTES`/`Edit Table`/`Save table edits back to the clipboard item`/`Tap D to open the extracted fields`。
**为什么**：结构化信息比纯文本更适合「看+改+存」，复用 ClipForge 已有 detail 域。
**边界**：AI 结构化默认关、用户显式触发；复用 `detail-page-information-architecture` 的离开保护与 `tag-only-save` 写回通道；不改 schema。

## D5 截图翻译闭环（pot）
**决策**：macOS 走 `screencapture -i -r`；其他平台全屏遮罩框选 + DPI 换算；确认即裁剪、右键取消；裁剪 → OCR → 翻译 → 结果卡。
**来源**：pot `src-tauri/src/window.rs:368-399`、`src/window/Screenshot/index.jsx`、`cmd.rs:24-50`。
**为什么**：pot 的闭环成熟、交互极简（无工具栏/无确认按钮），符合「好用和简单」。
**边界**：不复制 GPL 源码；Tauri v1 API 全部重写为 v2；只借鉴交互流程与契约设计。

## D6 服务契约与多实例（pot 的可用部分）
**决策**：`info + invoke` 契约、`name@id` 实例键、统一 top-level 聚合；服务静态 import 注册。
**来源**：pot `src/services/<type>/<name>/{info.ts,index.jsx,Config.jsx}`、`src/utils/service_instance.ts`。
**为什么**：OCR 与翻译有共性（配置、切换、错误），一次抽象避免两套面板。
**边界**：**不用 eval**（pot `invoke_plugin.js:35` 有任意代码执行）；插件走 `agent-plugin-runtime` 的 rquickjs；不用 `dangerouslySetInnerHTML`。

## D7 surface 收敛与闸门
**决策**：全部窗口按 label 路由：`main` / `preview` / `detail` / `screenshot` / `translate-{id}`；新增 label 必须更新 surface 矩阵。
**来源**：pot `src/App.jsx` label 映射 + ClipForge 现有设置/引导窗约定。
**为什么**：盟哥要求「整体架构要梳理清楚」；surface 可枚举是前提。
**边界**：v2 用 `WebviewWindow`；定位算法（显示器/DPI/边缘翻转）为纯函数 + 单测；修 `Y=978` 越界。

## D8 视觉语言
**决策**：跨平台中性工具风格，Tailwind 语义 token；预览/详情/结果卡共用同一套 token 与控件尺寸。
**来源**：AGENTS.md + Clipen 的信息结构（非视觉）。
**为什么**：Clipen 的 Swift 原生材质、SF Symbol、macOS 特有视觉不可跨平台复用；只取其「信息层级」而非「皮肤」。

## D9 功能取舍原则（Clipen 的产品判断）
**决策**：新增功能必须回答四问——属于哪个 surface、快捷键是什么、默认开关、是否可删；答不全不进主线。
**来源**：Clipen 把主流程收敛为键盘环、把 17 类设置收进二级、把 AI/Pro 显式隔离的产品判断。
**为什么**：防止 30+ active 提案继续扩散，落实「好用和简单」。
