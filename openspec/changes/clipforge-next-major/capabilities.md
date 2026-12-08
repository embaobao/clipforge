# 完整能力梳理：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 与 [architecture.md](./architecture.md)。本文回答「全部功能有哪些、属于哪个 surface、快捷键是什么、默认开关、何时交付」。
> 视觉原型：[docs/prototypes/clipforge-next-major.html](../../../docs/prototypes/clipforge-next-major.html)（5 个窗口 label / 16 个视觉场景）。
>
> **统一口径**：surface = 窗口 label；view = 窗口内的视觉状态。全案共 85 项能力（C 24 + P 22 + F 14 + Q 11 + G 9 + A 5），不把原型场景数当窗口数。Phase N 与任务 P N 同义；`P1–P22` 是 pot 来源能力编号，不是阶段编号，阅读时以「阶段」列为准。

## 1 能力全景（按来源分组）

### 1.1 Clipen 借鉴 — 交互与体验（Phase 1-3）

| # | 能力 | 说明 | Surface | 快捷键 | 默认 | 阶段 | 状态 |
|---|---|---|---|---|---|---|---|
| C1 | 环形循环 | 按住 ⌘ 连点 V 在最近 20 条循环，松开粘贴 | main | ⌘+V 连点 | 关 | P1 | 待实施 |
| C2 | 循环上限回绕 | 21 次回到首项 | main | — | 随 C1 | P1 | 待实施 |
| C3 | 循环内搜索 | 循环态输入实时过滤，共用 query 防抖 | main | F | 随 C1 | P1 | 待实施 |
| C4 | 一套键位 | F 搜索 / X 变换 / S 总结 / Space 预览 / D 详情 / P 置顶 / G 成组 | 全局 | 见左 | 开 | P1/P3 | 待实施 |
| C5 | 置顶上限 5 | 复用 favorite，循环中优先跳置顶 | main | P | 开 | P1 | 待实施 |
| C6 | 成组折叠 | 标记多项折叠为一条，按标记顺序批量粘贴 | main | G + Space | 开 | P1 | 待实施 |
| C7 | 文本变换 | 大小写 / Base64 / JSON Pretty-Minify / camel-snake 轮换 | main | X / ⇧X | 开 | P1 | 待实施 |
| C8 | 变换失败降级 | 原样粘贴 + warning，不阻塞 | main | — | 开 | P1 | 待实施 |
| C9 | 全尺寸预览 | Space 预览不粘贴，再按关闭 | preview | Space | 开 | P2 | 待实施 |
| C10 | Reference 面板 | 双击 Space 主面板关、预览留 | preview | 双击 Space | 开 | P2 | 待实施 |
| C11 | 角落最小化 | Reference 缩到角落 | preview | 按钮 | 开 | P2 | 待实施 |
| C12 | 独立预览窗 | Reference 移入独立窗 | preview | 按钮 | 开 | P2 | 待实施 |
| C13 | 自动预览 | 按内容类型（图片/链接/代码/表格/PDF）浮出 | preview | — | 关 | P2 | 待实施 |
| C14 | 空闲自动关闭 | `Dismiss after` 计时 | preview | — | 开（5s） | P2 | 待实施 |
| C15 | 按来源浮出 | sourceKey（bundle id/窗口标题/WM_CLASS）匹配切回浮出 | preview | — | 开 | P2 | 待实施 |
| C16 | D 键逐字段 | 详情页逐项展开结构化字段 | detail | D | 开 | P3 | 待实施 |
| C17 | PROPERTIES | 只读字段区（名称/地址/邮箱/电话/URL/颜色/字体/页数/来源） | detail | — | 开 | P3 | 待实施 |
| C18 | NOTES | 可编辑备注 + 离开保护 | detail | — | 开 | P3 | 待实施 |
| C19 | Table 编辑 | 表格编辑存回 clip，不重建正文/content | detail | — | 开 | P3 | 待实施 |
| C20 | AI 结构化 | 基于现有 AIStructuring，用户显式触发 | detail | 按钮 | 关 | P3 | 待实施 |
| C21 | 功能取舍四问 | 新增功能必答 surface/快捷键/默认开关/可删 | 治理 | — | 开 | P5 | 待实施 |
| C22 | 快速建组 | 多选后按 G，内联命名并直接成组 | main | G | 开 | P1 | 待实施 |
| C23 | 建组即时反馈 | 选中项收拢为组头，显示名称/数量，可折叠 | main | — | 开 | P1 | 待实施 |
| C24 | 撤销建组 | 建组后短时撤销，恢复原选中顺序 | main | ⌘/Ctrl+Z | 开 | P1 | 待实施 |

### 1.2 pot-desktop 借鉴 — 独立截图与 OCR（Phase 4）

| # | 能力 | 说明 | Surface | 快捷键 | 默认 | 阶段 | 状态 |
|---|---|---|---|---|---|---|---|
| P1 | 截图热键 | 全局热键触发独立截图 | screenshot | 用户配置 | 开 | P4 | 待实施 |
| P2 | 托盘截图 | 托盘菜单入口 | screenshot | 托盘 | 开 | P4 | 待实施 |
| P3 | macOS 系统截图 | `screencapture -i -r`，不加载遮罩窗 | — | 随 P1 | 开 | P4 | 待实施 |
| P4 | 跨平台遮罩框选 | 非 macOS 全屏遮罩 + DPI 换算 | screenshot | 随 P1 | 开 | P4 | 待实施 |
| P5 | 确认即裁剪 | 左键松开确认，无额外确认按钮 | screenshot | — | 开 | P4 | 待实施 |
| P6 | 右键取消 | 取消截图，不写剪贴板 | screenshot | — | 开 | P4 | 待实施 |
| P7 | 裁剪图入历史 | 可选写入剪贴板历史 | main | 设置 | 关 | P4 | 待实施 |
| P8 | 截图直出原图 | 确认后直接显示截图预览，不自动 OCR | screenshot | 随 P5 | 开 | P4 | 待实施 |
| P9 | Apple Vision OCR | `apple-vision-v2`，已实现 | — | — | 开 | P4 | 复用 |
| P10 | Windows OCR | `Windows.Media.Ocr`，Rust 层新增 | — | — | 开 | P4 | 待实施 |
| P11 | Linux 端点回落 | 本地回环视觉端点（既有约束） | — | — | 开 | P4 | 复用 |
| P12 | 原图底部操作区 | OCR / 标注 / 复制图片 / 保存 / 重截 | screenshot | 按钮 | 开 | P4 | 待实施 |
| P13 | 截图标注层 | 箭头、文字、形状等；独立层可隐藏/清除 | screenshot | 工具栏 | 开 | P4 | 待实施 |
| P14 | 复制与保存截图 | 输出原图或含当前标注的图片 | screenshot | 按钮 | 开 | P4 | 待实施 |
| P15 | OCR 双栏视图 | 左原图、右 OCR 内容；可返回纯图片 | screenshot | OCR 按钮 | 开 | P4 | 待实施 |
| P16 | 截图 Pin | Pin 当前截图并加入可翻阅集合 | screenshot | 按钮 | 开 | P4 | 待实施 |
| P17 | 翻阅全部 Pin | 上一条/下一条/Pin 列表，显示位置与总数 | screenshot | ↑↓ / 按钮 | 开 | P4 | 待实施 |
| P18 | hover 复制与链接跳转 | 文本行 hover 复制；网址可默认浏览器打开 | screenshot | 鼠标 | 开 | P4 | 待实施 |
| P19 | 双栏内翻译 | OCR 原文与译文并列，服务可取消/重试 | screenshot | 按钮 | 开 | P4 | 待实施 |
| P20 | 服务契约与多实例 | `info + invoke`、`name@id` 多实例 | — | — | 开 | P4 | 待实施 |
| P21 | 独立结果状态 | 每张截图独立保留标注、OCR、翻译，不串图 | screenshot | — | 开 | P4 | 待实施 |
| P22 | 错误提示 | OCR/端点失败显示可关闭提示，不写空结果 | screenshot | — | 开 | P4 | 待实施 |

### 1.3 ClipForge 自有 — 必须保持（不可削弱）

| # | 能力 | 说明 | Surface | 默认 | 约束 |
|---|---|---|---|---|---|
| F1 | 剪贴板采集/回写抑制 | 低延迟、可恢复、writeback guard | main | 开 | 热路径不动 |
| F2 | 历史/片段/文件夹 | Clipy 核心等价能力 | main | 开 | 保持 |
| F3 | 搜索（@/#/中文部分词） | 现有查询语法与关键词联想 | main | 开 | 复用 query 源 |
| F4 | 收藏/回收站/批量删除 | 现有视图 | main | 开 | 保持 |
| F5 | 多选聚合/CSV 导出 | 现有 aggregate 引擎 | main | 开 | P1 C6 复用 |
| F6 | 56px 面板显隐性能 | show/hide ≤180ms，perf 探针 | main | 开 | 不回归 |
| F7 | 用户配置网关 | provider/baseUrl/apiKey，脱敏 | settings | 关 | P4 复用 |
| F8 | 国内镜像预设 | 可选下拉，遵循脱敏 | settings | 关 | P4 新增 |
| F9 | 小 B 模型端点 | Ollama/llama-server OpenAI-compatible | settings | 关 | P4 新增；不内置权重 |
| F10 | MCP 41 工具 | specs + dispatch + golden 冻结 | — | 开 | 不削弱 |
| F11 | 跨平台 Tauri v2 | 平台分支只在 Rust | 全部 | 开 | 架构不变量 |
| F12 | Tailwind 语义 token | 纯灰阶，无新色板 | 全部 | 开 | 设计不变量 |
| F13 | 平台 OCR 端点约束 | 本地回环、禁重定向、8MB/60s | — | 开 | 保持 |
| F14 | 视图快照 SWR | 按 searchRequestKey 隔离 | main | 开 | 复用 |

### 1.4 快速总结（Phase 3）

| # | 能力 | 说明 | Surface | 快捷键 | 默认 | 阶段 | 状态 |
|---|---|---|---|---|---|---|---|
| Q1 | 当前条目总结 | 对当前 clip 显式触发，不遍历历史 | preview | S / 按钮 | 开 | P3 | 待实施 |
| Q2 | 输入范围告知 | 网络模型读取全文前展示本次发送范围 | preview | — | 开 | P3 | 待实施 |
| Q3 | 可取消请求 | 支持取消、超时与错误提示，不阻塞主路径 | preview | Esc | 开 | P3 | 待实施 |
| Q4 | 摘要结果卡 | 显示摘要、模型来源与重试 | preview | — | 开 | P3 | 待实施 |
| Q5 | 复制总结 | 一键复制到系统剪贴板 | preview | 按钮 | 开 | P3 | 待实施 |
| Q6 | 保存为新片段 | preview/confirm 后入库，带 AI provenance | preview | 按钮 | 开 | P3 | 待实施 |
| Q7 | 应用建议标签 | 建议标签可预览、合并去重后写回 | detail | 按钮 | 关 | P3 | 待实施 |
| Q8 | 模型路由与降级 | 复用 fast-summary/profile、网关/镜像/小模型端点 | settings | — | 开 | P3 | 待实施 |
| Q9 | 总结提示词配置 | 用途模板 + 用户覆盖层，可恢复默认 | settings | — | 开 | P3 | 待实施 |
| Q10 | 总结快速编辑 | 结果卡内直接编辑，保留原结果与编辑态 | preview | 按钮 | 开 | P3 | 待实施 |
| Q11 | 编辑后保存 | 编辑结果可复制或保存为新片段，仍走确认 | preview | 按钮 | 开 | P3 | 待实施 |

### 1.5 插件管理（Phase 5）

| # | 能力 | 说明 | Surface | 默认 | 阶段 | 状态 |
|---|---|---|---|---|---|---|
| G1 | 插件列表与状态 | 展示已安装、启用、失败、版本与来源 | settings | 开 | P5 | 待实施 |
| G2 | 本地包安装 | tar.gz + blake3 校验，安装前预览权限 | settings | 开 | P5 | 待实施 |
| G3 | 启用 / 停用 | 停用确定性 dispose，启用重新校验 | settings | 开 | P5 | 待实施 |
| G4 | 卸载 / 回滚 | 卸载注销动态工具，失败可恢复上一版 | settings | 开 | P5 | 待实施 |
| G5 | 权限确认 | 按 manifest 能力分级授权，扩大权限再次确认 | settings | 开 | P5 | 待实施 |
| G6 | 配置表单 | manifest JSON Schema 驱动，非法配置拒绝 | settings | 开 | P5 | 待实施 |
| G7 | 日志与自检 | 按 pluginId 查日志，doctor 修复注册表漂移 | settings | 开 | P5 | 待实施 |
| G8 | 动态工具聚合 | `plugin.<包名>.*` 进入 MCP/Agent，带来源标记 | — | 开 | P5 | 待实施 |
| G9 | 隔离与降级 | 坏插件只降级自身，不改宿主 41 条 golden | 全部 | 开 | P5 | 待实施 |

### 1.6 架构治理（Phase 5）

| # | 能力 | 说明 | 阶段 |
|---|---|---|---|
| A1 | surface 矩阵 | label 路由登记，新增必登记 | P5 |
| A2 | 显示器定位 + DPI + 边缘翻转 | 修 `Y=978` 越界 | P5 |
| A3 | 失焦 80ms + focus/move 取消 | 图钉态禁用自动关 | P5 |
| A4 | 配置跨窗同步 | debounce + 事件广播，复用 SQLite | P5 |
| A5 | 静态安全门禁 | 无 eval / new Function / 任意命令执行；`screencapture` 固定参数白名单除外 | P4/P5 |

## 2 快捷键总表（一套键位）

| 键 | 上下文 | 动作 | 来源 |
|---|---|---|---|
| ⌘ / Ctrl + V 连点 | main | 环形循环，松开粘贴（macOS 用 ⌘，其他平台用 Ctrl） | Clipen |
| F | 循环态/main | 搜索 | Clipen |
| X / ⇧X | main | 变换轮换 / 逆序 | Clipen |
| S | main / detail | 快速总结当前条目 | ClipForge |
| Space | main | 预览（不粘贴） | Clipen |
| 双击 Space | preview | 送入 Reference | Clipen |
| D | detail | 逐字段展开 | Clipen |
| P | main | 置顶（上限 5） | Clipen |
| G | main | 多选快速建组 / 成组折叠 | Clipen + ClipForge |
| ⌘ / Ctrl + Z | main | 撤销刚完成的建组 | ClipForge |
| ↑↓ / ↵ | main | 导航 / 粘贴 | ClipForge 既有 |
| / | main | 聚焦搜索 | 既有 |
| Esc | 全部 surface | 逐级退出 | 既有 |
| 用户配置 | 全局 | 独立截图（OCR 为截图内动作） | pot |
| ↑↓ | screenshot Pin 态 | 翻阅全部 Pin 截图 | ClipForge |

## 3 默认开关策略

- **默认开**：剪贴板核心闭环、F 搜索、S 快速总结入口（无模型时显示配置引导）、Space 预览、D 详情、独立截图与原图预览、截图底部操作区、Pin 翻阅、插件管理入口、MCP 41 工具。OCR 引擎默认可用，但必须由用户点击触发。
- **默认关（显式启用）**：环形循环 C1（避免改变现有 ⌘V 习惯）、自动预览 C13、AI 结构化 C20、裁剪图入历史 P7、网关/镜像/小模型端点 F7-F9、国内镜像预设。
- **不适用开关**：架构不变量（平台分层、token、MCP 冻结、安全门禁）。

## 4 明确不做（能力边界）

- Clipen：Swift 实现、QuickLookUI 私有视图、端侧模型自动下载、Pro 订阅、macOS 专属材质。
- pot：GPL 代码复制、eval 插件、任意用户可控外部命令、划词翻译、Tauri v1 API、`dangerouslySetInnerHTML`、魔法字符串事件协议；macOS `screencapture` 仅作固定参数白名单调用。
- ClipForge：云同步/账号/团队共享、AI 对话面板、语义检索控制台、内置模型权重与推理托管、削弱 MCP 41 工具、后台自动总结历史、插件市场、静默安装或自动启用插件。

## 5 验收矩阵

| 阶段 | 关键验收 |
|---|---|
| P1 | 环形 10 次无丢键、松开粘贴 100%、变换 8 类边界单测、快速建组/撤销顺序正确、`test:perf-panel` 全绿 |
| P2 | Space 预览不粘贴、双击 Space 保留、空闲关闭、sourceKey 跨平台浮出 |
| P3 | D 键逐字段、表格存回正确、离开保护与标签写回不回归；S 总结可取消/复制/编辑/保存，提示词可配置并恢复默认，无模型不阻塞 |
| P4 | 截图直接显示原图与底部操作区；标注/复制/保存可用；OCR 双栏左原图右内容、hover 复制/链接跳转/翻译可用；全部 Pin 翻阅不串状态；三平台矩阵；网关/镜像/小模型可配且脱敏；MCP golden 保持；无 eval |
| P5 | 5 个 label / 16 个场景映射完整、多屏不越界、四问闸门生效；插件安装/启停/卸载/权限/配置/日志/自检闭环可用，坏插件不伤主路径 |
| 全程 | `pnpm build:web` / `pnpm test:unit` / `cargo check` / `openspec validate --all --strict` 绿；中文注释；单文件 ≤500 行 |

## 6 交付顺序建议

P1（交互骨架）→ P2（预览）→ P3（详情）→ P4（截图/OCR/网关）→ P5（架构收敛）。每阶段独立放行、独立验收；P4 可与 `snipaste-parity` 并行但不得互相阻塞。
