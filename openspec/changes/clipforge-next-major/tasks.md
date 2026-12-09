# 任务：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 五阶段、[design.md](./design.md) D1-D16 与 [interaction-and-motion-design.md](./interaction-and-motion-design.md)（2026-12-09 Review 补齐 7 项急需诉求 + Windows 兼容性专项）。surface 固定 5 个 label，原型 16 个场景；Phase N 与任务 P N 同义。P5 插件管理依赖 `agent-plugin-runtime` Phase 2/3，本提案不重写运行时。
> 当前落地进度（2026-12-09）：
> - [x] **M0 性能底座 + Batch A 急需修复已全部落地部署**：常驻内存 `712.7MB → 166.5MB`、主 WebContent `579MB → 58MB`、`show 7ms / hide 2ms / 外部点击 17ms`、`#7` 收藏永久保护（移除 `DROP TABLE clips` 与删/清全链路豁免）、`#2` 删除低质行内 Hover 浮卡、`#4` 监听守护重连与精确指纹抑制、`builtinTagRules` schema 对齐与 99 条 Rust 单测 + 23 项门禁全绿。
> - [ ] **执行排期（已建 Backlog 任务）**：**Batch B（`#3` 悬浮预览小窗）** → **Batch C（`#1` 分组 & Tag）** → **Batch D（`#6` 大侧拉编辑器 + `#5` 提示词优化器）** → **Batch W（Windows 兼容性专项，CI 已先行启用 `windows-latest`）** → **Batch E（键盘环 / 独立截图 / 插件管理收敛）**。
> 分工铁律：**pot = 截图/截图翻译；Clipen = 交互/体验/预览小窗/详情页；Cross-platform = ClipForge 自身（macOS + Windows 一等公民）**。

## Phase 1 — 交互骨架：键盘优先环形（D1）

- [ ] P1.1 设置项 `ringPasteEnabled`（默认关）+ 首次启用一次性提示 + i18n 中英文案
- [ ] P1.2 `src/clipboard/ring-navigation.ts` 纯函数：循环索引/上限回绕/松开判定（150ms）
- [ ] P1.3 `use-ring-navigation.ts`：macOS ⌘+V / 其他平台 Ctrl+V 连点 + 松开粘贴；与 `usePanelSearch` 共用 query 源
- [ ] P1.4 一套键位接线：F 搜索 / X 变换 / Space 预览 / D 详情 / P 置顶 / G 成组
- [ ] P1.5 与 `use-panel-keyboard.ts` 共存/互斥；冲突 warning 降级，不崩
- [ ] P1.6 置顶上限 5（复用 favorite）+ 成组折叠（metadata.groupId，不改 schema）
- [ ] P1.7 变换纯函数 4 模块 + X/⇧X 轮换；失败原样粘贴 + warning
- [ ] P1.8 单测：循环/回绕/松开/变换边界；perf 探针扩展循环延迟 ≤180ms
- [ ] P1.9 验收：全门禁绿；沙箱实机连点 10 次无丢键
- [ ] P1.10 多选后 `G` 展开内联命名条，回车建组、Esc 取消；不弹窗、不移动列表焦点
- [ ] P1.11 组头显示名称/数量，可折叠；复用 metadata.groupId，不改正文与选中顺序
- [ ] P1.12 建组后短时撤销（⌘/Ctrl+Z），恢复原选中顺序；单测取消/空名称/重复名称/撤销边界

## Phase 2 — 预览小窗（D2/D3）

- [ ] P2.1 `Space` 弹窗预览当前项；再按关闭；不粘贴（复用 QuickPreviewCard）
- [ ] P2.2 双击 Space → Reference 窗：主面板关闭、预览保留；最小化为角落/独立窗
- [ ] P2.3 `Auto-preview for` 内容类型开关 + `Dismiss after` 空闲计时
- [ ] P2.4 sourceKey 归一化：macOS bundle id / Windows 窗口标题 / Linux WM_CLASS → Rust 层统一
- [ ] P2.5 按 sourceKey 切回浮出预览（跨平台工作区规则，不依赖 AX）
- [ ] P2.6 label `preview` 路由 + 定位/失焦规则；共享定位与失焦内核随本阶段交付，Phase 5 只做全 surface 收敛
- [ ] P2.7 单测：sourceKey 归一化/空闲计时状态机；验收：Space 预览不粘贴、双击保留

## Phase 3 — 详情页交互（D4）

- [ ] P3.1 `D` 键逐项展开字段；复用现有 `ClipDetailWorkspace`，不改路由结构
- [ ] P3.2 PROPERTIES 只读字段区（名称/地址/邮箱/电话/URL/颜色/字体/页数/来源 App）
- [ ] P3.3 NOTES 可编辑备注 + 离开保护（复用 detail-leave-guard）
- [ ] P3.4 Table 可编辑 + 存回剪贴板项（复用元数据写回通道，不重写原始正文 content）
- [ ] P3.5 AI 结构化默认关；用户显式触发；消费已有 AIStructuring 能力
- [ ] P3.6 单测：字段展开状态机/表格编辑变更判定；验收：离开保护与标签写回不回归
- [ ] P3.7 `S` 键与详情按钮触发当前条目快速总结；复用 `fast-summary` 用途路由，不打开 Agent 页
- [ ] P3.8 输入范围告知、可取消/超时/错误状态；无 provider 时显示配置入口，不阻塞基础功能
- [ ] P3.9 `preview` 摘要结果卡：模型来源、重试、复制、保存为新片段（AI provenance）
- [ ] P3.10 建议标签预览与合并去重写回；所有保存动作 preview/confirm
- [ ] P3.11 单测：输入范围、取消竞态、空结果、provider 失败、保存 provenance；实机验证不后台扫描历史
- [ ] P3.12 设置层总结提示词：内置模板 + 用户覆盖层 + 恢复默认；变量白名单与长度校验
- [ ] P3.13 总结结果卡快速编辑：保留原结果、切换编辑态、取消恢复；编辑后复制/保存仍走用户确认
- [ ] P3.14 单测：模板变量注入、覆盖层优先级、编辑态切换、取消恢复、保存不覆盖原条目
- [ ] P3.15 实机：S 总结 → 改提示词 → 编辑结果 → 保存新片段，全流程不离开当前上下文

## Phase 4 — 独立截图 + OCR 双栏 + Pin（D5/D6/D10/D11/D12）

- [ ] P4.1 触发统一：全局热键 + 托盘 + 结果内重截；与 `snipaste-parity` 划界登记
- [ ] P4.2 macOS `screencapture -i -r` 分支；其他平台遮罩框选 + DPI 换算（pot 设计重写）
- [ ] P4.3 确认即裁剪、右键取消；裁剪图可选入剪贴板历史
- [ ] P4.4 **独立截图工作区**：确认后直接显示原图预览；底部操作区包含 OCR、标注、复制图片、保存、重新截图；不自动触发 OCR、不打开第二个结果窗
- [ ] P4.5 **截图标注层**：独立注释层支持添加/隐藏/清除；复制与保存可输出含标注图片，原图数据保持不变
- [ ] P4.6 **OCR 双栏**：点击 OCR 后左原图、右内容；支持 hover 高亮、逐行/全部复制、链接跳转、返回纯图片；复用 `apple-vision-v2`，Windows 新增 `Windows.Media.Ocr`，Linux 回落本地端点
- [ ] P4.7 **Pin 与全部翻阅**：Pin 当前截图；上一条/下一条/Pin 列表遍历全部 Pin；每张截图独立保留标注、OCR、翻译状态，单测切换不串结果
- [ ] P4.8 **双栏内翻译**：原文与译文并列，支持取消/重试；翻译服务契约 `info + invoke`、`name@id` 多实例；失败不影响原图与 OCR
- [ ] P4.9 **网关/国内镜像/小 B 模型端点**：复用现有 provider/baseUrl/apiKey，脱敏一致；国内镜像预设可选；小模型走 Ollama/llama-server OpenAI-compatible，不内置权重不自动下载
- [ ] P4.10 **MCP 完整性**：41 条工具 golden 断言保持；若需暴露 OCR 结果给 agent，先登记 `agent-extension-seams` 同源计数
- [ ] P4.11 静态注册，禁止 eval / new Function / 任意命令执行；macOS `screencapture` 仅允许 Rust 层固定参数白名单调用；单测静态断言
- [ ] P4.12 端到端：截图直出原图 → 标注 → 复制/保存 → OCR 双栏 → 复制/链接/翻译 → Pin 翻阅；平台矩阵逐项验证；密钥不进前端

## Phase 5 — 架构梳理与收敛（D7/D8/D9）

- [ ] P5.1 核对 surface 矩阵：`main`/`preview`/`detail`/`screenshot`/`settings` 共 5 个 label；15 个窗口 view + 1 个托盘场景全部有归属；截图、OCR 双栏、翻译与 Pin 翻阅不新增窗口，新增 label 必登记
- [ ] P5.2 收敛 Phase 2 已交付的窗口定位纯函数：显示器定位 + DPI 换算 + 边缘翻转；回归 `Y=978` 越界
- [ ] P5.3 收敛 Phase 2 已交付的失焦 80ms + focus/move 取消；图钉态不自动关（沿用 pinned-floating-panel）
- [ ] P5.4 收敛 Phase 4 已交付的配置跨窗同步：debounce 写盘 + 事件广播（复用 SQLite，不引入 plugin-store）
- [ ] P5.5 功能取舍闸门：四问（surface/快捷键/默认开关/可删）写入贡献指南
- [ ] P5.6 多屏/DPI 单测；`test:perf-panel` 全绿；surface 矩阵评审通过
- [ ] P5.7 设置层「插件」列表：已安装/启用/失败/版本/来源；数据来自 runtime 注册表，不直改文件
- [ ] P5.8 本地 tar.gz 安装：blake3 校验、manifest 校验、权限预览、显式确认；失败原子回滚
- [ ] P5.9 启用/停用/卸载：确定性 dispose、动态工具注销、升级回滚；坏插件只降级自身
- [ ] P5.10 manifest 能力分级授权与权限扩大再次确认；内容写/删除/粘贴不得静默执行
- [ ] P5.11 JSON Schema 驱动配置表单；非法配置拒绝并给 JSON Pointer，变更按 runtime 语义重启生效
- [ ] P5.12 按 pluginId 查日志、doctor 自检、错误码与栈展示；复用 `powerpack.*`，不另建执行通道
- [ ] P5.13 动态工具 `plugin.<包名>.*` 聚合验证；宿主 41 条 golden 不变；插件全部门禁与故障隔离测试

## Phase W — Windows 跨平台兼容性专项（新增里程碑）

- [x] PW.1 静态隔离审查与 CI 补齐：修复 `window/position.rs` / `window/mod.rs` 非 macOS 平台条件编译缺口，`.github/workflows/ci.yml` 增加 `windows-latest` 矩阵（`build:web` + `cargo check` + `cargo test --lib` + `test:unit`）
- [ ] PW.2 Windows 原生焦点记录与模拟粘贴：使用 Win32 `GetForegroundWindow` / `SetForegroundWindow` + `SendInput`（`Ctrl+V`）替代空桩，确保主面板粘贴后准确回写至原目标窗口
- [ ] PW.3 Windows 无边框面板与失焦即时收起：处理 `WS_EX_NOACTIVATE` / `WindowEvent::Focused(false)` + 任务栏隐藏（`skip_taskbar`）+ 多屏混合 DPI 逻辑/物理坐标换算与边缘翻转
- [ ] PW.4 Windows 剪贴板监听与多格式写回验证：`clipboard-rs` 事件驱动模式（`AddClipboardFormatListener`）断线自愈、HTML/CF_HDROP/DIB 图片读写入库与精确指纹写回抑制实机回归
- [ ] PW.5 Windows 全局热键与前端快捷键显示自适应：默认热键 `Alt+V` / `Ctrl+Shift+V`（避免冲突系统 `Ctrl+V`），前端快捷键角标按平台显示 `Ctrl` / `⌘`
- [ ] PW.6 Windows 系统内置 OCR 接入：Rust 层接入 `Windows.Media.Ocr`（参照 Phase 4 契约），无中文语言包时给出明确安装引导并支持回落本地端点
- [ ] PW.7 Windows 安装包与自启/托盘验收：NSIS / MSI 构建、`tauri-plugin-autostart` 注册表开机自启、系统托盘左/右键菜单与单实例互斥验证

## 明确不在本提案实施

- Clipen：Swift 实现、端侧 LLM、Pro 订阅、macOS 专属材质。
- pot：GPL 源码复制、eval 插件、任意用户可控外部命令、划词翻译、Tauri v1 API、魔法字符串事件；`screencapture` 固定参数白名单调用除外。
- ClipForge：云同步/账号/团队共享、AI 对话面板、语义检索控制台、后台自动总结历史、插件市场、静默安装/启用插件。
- 截屏/贴图底层与标注引擎（属 `snipaste-parity`，本提案只做独立截图工作区并消费其产物）。
