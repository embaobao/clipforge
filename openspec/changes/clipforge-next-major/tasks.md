# 任务：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 五阶段与 [design.md](./design.md) D1-D9。每阶段独立交付、独立验收；实施排期由盟哥逐阶段放行。
> 分工铁律：**pot = 截图/截图翻译；Clipen = 交互/体验/预览小窗/详情页；Cross-platform = ClipForge 自身**。

## Phase 1 — 交互骨架：键盘优先环形（D1）

- [ ] P1.1 设置项 `ringPasteEnabled`（默认关）+ 首次启用一次性提示 + i18n 中英文案
- [ ] P1.2 `src/clipboard/ring-navigation.ts` 纯函数：循环索引/上限回绕/松开判定（150ms）
- [ ] P1.3 `use-ring-navigation.ts`：⌘+V 连点 + 松开粘贴；与 `usePanelSearch` 共用 query 源
- [ ] P1.4 一套键位接线：F 搜索 / X 变换 / Space 预览 / D 详情 / P 置顶 / G 成组
- [ ] P1.5 与 `use-panel-keyboard.ts` 共存/互斥；冲突 warning 降级，不崩
- [ ] P1.6 置顶上限 5（复用 favorite）+ 成组折叠（metadata.groupId，不改 schema）
- [ ] P1.7 变换纯函数 4 模块 + X/⇧X 轮换；失败原样粘贴 + warning
- [ ] P1.8 单测：循环/回绕/松开/变换边界；perf 探针扩展循环延迟 ≤180ms
- [ ] P1.9 验收：全门禁绿；沙箱实机连点 10 次无丢键

## Phase 2 — 预览小窗（D2/D3）

- [ ] P2.1 `Space` 弹窗预览当前项；再按关闭；不粘贴（复用 QuickPreviewCard）
- [ ] P2.2 双击 Space → Reference 窗：主面板关闭、预览保留；最小化为角落/独立窗
- [ ] P2.3 `Auto-preview for` 内容类型开关 + `Dismiss after` 空闲计时
- [ ] P2.4 sourceKey 归一化：macOS bundle id / Windows 窗口标题 / Linux WM_CLASS → Rust 层统一
- [ ] P2.5 按 sourceKey 切回浮出预览（跨平台工作区规则，不依赖 AX）
- [ ] P2.6 label `preview` 路由 + 定位/失焦规则（依赖 Phase 5 的定位算法，可先硬编码）
- [ ] P2.7 单测：sourceKey 归一化/空闲计时状态机；验收：Space 预览不粘贴、双击保留

## Phase 3 — 详情页交互（D4）

- [ ] P3.1 `D` 键逐项展开字段；复用现有 `ClipDetailWorkspace`，不改路由结构
- [ ] P3.2 PROPERTIES 只读字段区（名称/地址/邮箱/电话/URL/颜色/字体/页数/来源 App）
- [ ] P3.3 NOTES 可编辑备注 + 离开保护（复用 detail-leave-guard）
- [ ] P3.4 Table 可编辑 + 存回剪贴板项（复用 tag-only-save 通道，不写 content 以外的表示）
- [ ] P3.5 AI 结构化默认关；用户显式触发；消费已有 AIStructuring 能力
- [ ] P3.6 单测：字段展开状态机/表格编辑变更判定；验收：离开保护与标签写回不回归

## Phase 4 — 截图 + 截图翻译（D5/D6）

- [ ] P4.1 触发统一：全局热键 + 托盘 + 结果内重截；与 `snipaste-parity` 划界登记
- [ ] P4.2 macOS `screencapture -i -r` 分支；其他平台遮罩框选 + DPI 换算（pot 设计重写）
- [ ] P4.3 确认即裁剪、右键取消；裁剪图可选入剪贴板历史
- [ ] P4.4 OCR 识别服务契约 `info + invoke`、`name@id` 多实例；复用 `ocr-image-text-extraction`
- [ ] P4.5 翻译服务契约同上；顺序切换 + 并行结果卡（每卡重试/复制/折叠）
- [ ] P4.6 静态注册，禁止 eval / new Function / 外部命令；单测静态断言
- [ ] P4.7 端到端：截图 → OCR → 翻译 → 结果卡；多服务切换正确；密钥不进前端

## Phase 5 — 架构梳理与收敛（D7/D8/D9）

- [ ] P5.1 surface 矩阵文档化：`main`/`preview`/`detail`/`screenshot`/`translate-{id}`，新增必登记
- [ ] P5.2 窗口定位纯函数：显示器定位 + DPI 换算 + 边缘翻转；修 `Y=978` 越界
- [ ] P5.3 失焦 80ms + focus/move 取消；图钉态不自动关（沿用 pinned-floating-panel）
- [ ] P5.4 配置跨窗同步：debounce 写盘 + 事件广播（复用 SQLite，不引入 plugin-store）
- [ ] P5.5 功能取舍闸门：四问（surface/快捷键/默认开关/可删）写入贡献指南
- [ ] P5.6 多屏/DPI 单测；`test:perf-panel` 全绿；surface 矩阵评审通过

## 明确不在本提案实施

- Clipen：Swift 实现、端侧 LLM、Pro 订阅、macOS 专属材质。
- pot：GPL 源码复制、eval 插件、外部命令、划词翻译、Tauri v1 API、魔法字符串事件。
- ClipForge：云同步/账号/团队共享、AI 对话面板、语义检索控制台。
- 截屏/贴图/标注（属 `snipaste-parity`，本提案只消费其产物）。
