# 设计说明：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 五阶段。盟哥定调：**pot 只吸收截图/截图翻译，Clipen 只吸收交互体验/功能取舍/预览小窗/详情页，跨平台架构保持清晰简单**。所有决策标注来源与边界。
> 统一口径：surface = 窗口 label（5 个），view = 窗口内视觉状态（15 个，另有 1 个托盘场景）；Phase N 与任务 P N 同义。

## D1 一套键位贯穿所有层（Clipen 核心）
**决策**：`⌘+V`（Windows/Linux 为 `Ctrl+V`）环形循环；循环态内 `F` 搜索、`X` 变换、`Space` 预览、`D` 详情、`P` 置顶、`G` 成组。
**来源**：Clipen `QuickClipPanel.swift` 与本地化原文（"Tap F while the popup is open…"、"Tap X to open the tools…"、"Tap D to open the extracted fields…"）。
**为什么**：Clipen 原文 "isn't a list you scroll — it's a keyboard-first ring"。一套键位降低记忆成本，符合「好用和简单」。
**边界**：环形模式默认关；与现有 `use-panel-keyboard` 共存，冲突 warning 降级；不新增第二套快捷键体系。

## D2 三层递进的信息结构（Clipen 体验层）
**决策**：列表项 → `Space` 弹窗预览 → 双击 `Space` 保留预览小窗 → `D` 结构化详情。三层各自独立，不互相嵌套。
**来源**：Clipen `PreviewOverlayWindow.swift`、`ContentPreviewView.swift`、`ItemDetailView.swift`、`DetailsPanelView.swift`；原文 "Sends it to the Reference panel — the popup closes, the preview stays."
**为什么**：解决「看一眼 vs 细看 vs 编辑」三种需求，避免把所有信息塞进列表。
**边界**：复用现有 QuickPreviewCard 与 ClipDetailWorkspace；窗口只使用 `preview` / `detail` 两个已登记 label，不扩散 surface。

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

## D5 独立截图工作区（pot 功能，ClipForge 交互）
**决策**：macOS 走 `screencapture -i -r`；其他平台全屏遮罩框选 + DPI 换算；确认即裁剪、右键取消。裁剪后**直接显示截图图片预览**，底部固定操作区提供 OCR、标注、复制图片、保存、重新截图。截图是一等功能，OCR/翻译是附加能力。
**来源**：pot 截图能力与 ClipForge 现有截图/标注边界；盟哥 2026-12-02 交互纠正。
**为什么**：截图高频价值是“立刻看见并复制”，不能被 OCR 流程打断；底部动作区把高级能力收纳在同一个上下文。
**边界**：不复制 GPL 源码；Tauri v1 API 全部重写为 v2；标注生成独立注释层，不破坏原图；OCR 与翻译不改变现有截图。

## D6 服务契约与多实例（pot 的可用部分）
**决策**：`info + invoke` 契约、`name@id` 实例键、统一 top-level 聚合；服务静态 import 注册。
**来源**：pot `src/services/<type>/<name>/{info.ts,index.jsx,Config.jsx}`、`src/utils/service_instance.ts`。
**为什么**：OCR 与翻译有共性（配置、切换、错误），一次抽象避免两套面板。
**边界**：**不用 eval**（pot `invoke_plugin.js:35` 有任意代码执行）；插件走 `agent-plugin-runtime` 的 rquickjs；不用 `dangerouslySetInnerHTML`。

## D7 surface 收敛与闸门
**决策**：全部窗口按 label 路由：`main` / `preview` / `detail` / `screenshot` / `settings`；新增 label 必须更新 surface 矩阵。截图框选、图片预览、OCR/翻译双栏与 Pin 翻阅全部归属 `screenshot`，不再创建 `translate-{id}`。15 个窗口视图映射到该矩阵，另 1 个托盘场景不算窗口 label。
**来源**：pot `src/App.jsx` label 映射 + ClipForge 现有设置/引导窗约定。
**为什么**：盟哥要求「整体架构要梳理清楚」；surface 可枚举是前提。
**边界**：v2 用 `WebviewWindow`；定位算法（显示器/DPI/边缘翻转）为纯函数 + 单测；修 `Y=978` 越界。

## D8 视觉语言
**决策**：跨平台中性工具风格，Tailwind 语义 token；预览/详情/结果卡共用同一套 token 与控件尺寸。
**来源**：AGENTS.md + Clipen 的信息结构（非视觉）。
**为什么**：Clipen 的 Swift 原生材质、SF Symbol、macOS 特有视觉不可跨平台复用；只取其「信息层级」而非「皮肤」。

## D10 OCR 双栏与 Pin 翻阅（盟哥交互纠正）
**决策**：OCR 由用户点击底部操作触发，在当前截图工作区切换为“左原图 / 右内容”双栏；右侧支持 hover 复制、选中复制、链接跳转与翻译。截图可 Pin，并在当前工作区翻阅全部 Pin，每张图独立保留标注、OCR 与翻译状态。
**为什么**：macOS Live Text 的选择手柄来自私有视图，Tauri WebView 无法直接复用；用原生识别 + 自有结果层达到交互等价。双栏让文字与图像保持对照，Pin 翻阅让多次截图形成连续工作流。
**平台矩阵**：macOS `apple-vision-v2`（`VNRecognizeTextRequest`，已实现）/ Windows `Windows.Media.Ocr`（参照 pot `system_ocr.rs:5-61`，Tauri v2 重写）/ Linux 回落用户本地端点（沿用现有 `ocr/endpoint.rs` 本地回环约束）。
**边界**：不改变现有 `ocr_extract` 等命令签名，新增适配层包装；OCR 不默认触发，失败时显示可关闭提示而非空结果；Pin 语义复用现有置顶/收藏数据，不另建收藏系统。

## D11 网关 / 国内镜像 / 小 B 模型端点
**决策**：复用 ClipForge 现有 provider 配置（`provider + modelId + baseUrl + apiKey/apiKeyEnv`），不新建第二套配置面；国内镜像预设作为设置项**可选**加入，遵循现有 `[redacted]` 脱敏；小模型端点走 Ollama/llama-server 风格 OpenAI-compatible 契约。
**为什么**：ClipForge 已有 `AgentProviderManager.tsx` 与 `settings-code-snippets.ts` 的本地网关模板；`pi-sdk-agent-foundation` 明确不做本地模型推理托管，因此只做端点配置，不内置权重、不自动下载。
**边界**：不削弱 MCP 41 条工具；端点不可达走现有错误通道，不阻塞截图 OCR。

## D12 MCP 完整能力保持
**决策**：`src-tauri/src/mcp/specs.rs` 的 41 条工具与 golden 断言保持；Phase 4 若需把 OCR 结果暴露给 agent，先按 AGENTS.md 在 `agent-extension-seams/tasks.md` 登记 L2/L3 同源计数，达第 3 处即触发工具同源注册表提案。
**为什么**：盟哥明确「保持 MCP 完整能力」；41 条是冻结契约，不能因 UI 整合而稀释。

## D9 功能取舍原则（Clipen 的产品判断）
**决策**：新增功能必须回答四问——属于哪个 surface、快捷键是什么、默认开关、是否可删；答不全不进主线。
**来源**：Clipen 把主流程收敛为键盘环、把 17 类设置收进二级、把 AI/Pro 显式隔离的产品判断。
**为什么**：防止 30+ active 提案继续扩散，落实「好用和简单」。

## D13 快速总结是当前条目的轻动作
**决策**：主面板/详情按 `S` 总结当前条目，复用 `fast-summary` 模型用途路由与现有 provider；结果显示在 `preview`，只提供复制、保存为新片段、应用建议标签三个后续动作。
**来源**：`ai-model-plugin-productization` 的 `fast-summary`、`AIOutput` 与隐私默认值；ClipForge 已有 `src/agent/pi/analysis.ts` 摘要能力。
**为什么**：总结高频但不值得打开 Agent 页；留在当前上下文可保持剪贴板热路径。
**边界**：显式触发、可取消；网络模型读取全文前展示输入范围；默认不后台处理历史；无模型、超时、策略拒绝均不影响基础剪贴板；保存走 preview/confirm 并带 `AI` provenance。

## D14 插件管理是运行时的用户面，不是新运行时
**决策**：设置层「插件」分区管理本地包、状态、权限、配置、日志与自检；执行面全部委托 `agent-plugin-runtime` 的 `powerpack.*`、manifest 与 rquickjs 生命周期。
**来源**：`agent-plugin-runtime` Phase 2 的安装/卸载/回滚、能力分级授权、schema 配置、日志与 doctor；Phase 3 的动态工具注册口。
**为什么**：运行时已有桥接 spike 与契约，不能为大版本 UI 再写第二套执行引擎。
**边界**：不做市场、不自动启用、不静默安装；`plugin.<包名>.*` 工具不并入宿主 41 条 golden；插件坏掉只降级自身；安装、权限扩大、内容写入与删除必须显式确认。

## D15 提示词配置与总结结果快速编辑
**决策**：设置中的总结提示词采用「内置用途模板 + 用户覆盖层」，可恢复默认；总结结果卡内直接切换编辑，保留原结果，编辑后复制或保存仍需用户动作。
**来源**：`agent-plugin-runtime` Phase 4 提示词注册表与 `ai-model-plugin-productization` 的 `fast-summary` / `AIOutput`。
**为什么**：用户需要控制总结风格，但不应维护插件或进入 Agent 页；原地编辑避免复制到外部编辑器再粘回。
**边界**：模板变量白名单化，只允许当前 clip 的安全字段；保存不覆盖原历史条目，默认新建带 provenance 的片段。

## D16 快速建组的内联交互
**决策**：多选后按 `G`，在当前列表上方展开内联命名条；输入名称后回车直接建组，Esc 取消，建组后提供短时撤销。组头显示名称与条目数，可折叠/展开。
**来源**：Clipen 键盘优先与 ClipForge 现有 selectedIds / aggregate / metadata.groupId。
**为什么**：建组是高频整理动作，独立对话框会打断选择上下文；内联完成保持焦点与列表稳定。
**边界**：不弹新窗口、不修改原正文、不改变选中顺序；撤销只作用于刚完成的建组，不撤销其他编辑。
