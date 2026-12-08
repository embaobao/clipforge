# 完整架构：clipforge-next-major

> 对应 [proposal.md](./proposal.md) 五阶段。本文是「整体架构梳理清楚」的权威文档：surface 矩阵、模块边界、数据流、平台分层、外部能力边界、配置与密钥、与既有提案的关系。
> 视觉原型：[docs/prototypes/clipforge-next-major.html](../../../docs/prototypes/clipforge-next-major.html)（5 个窗口 label / 16 个视觉场景）。
>
> **统一术语**：surface 指窗口 label，共 5 个；view 指窗口内的视觉/交互状态，共 15 个；另有 1 个托盘场景。Phase N 与任务 P N 同义。窗口数量不随视图数量增长。

## 1 架构总览

```
┌───────────────────────────── 前端（React 19 + TS + Tailwind v3） ─────────────────────────────┐
│  label 路由（WebviewWindow.label）                                                          │
│  ├─ main      主面板：列表 / 环形 / 搜索 / 多选 / 状态栏                                    │
│  ├─ preview   预览小窗：Space 预览 / Reference / 角落最小化 / 独立窗                        │
│  ├─ detail    详情页：PROPERTIES / NOTES / Table / D 键字段                                  │
│  ├─ screenshot 独立截图工作区：框选 / 原图预览 / 标注 / OCR 双栏 / 翻译 / 全部 Pin 翻阅         │
│  └─ settings  设置：网关 / 模型 / 快捷键 / 插件管理 / 偏好（P5 增量插件分区）                 │
│                                                                                              │
│  共用：语义 token · 一套键位层（含 S 总结）· useDebouncedValue · QuickPreviewCard · ClipDetailWorkspace │
└──────────────────────────────────────┬───────────────────────────────────────────────────────┘
                                       │ Tauri command / event（结构化 payload，无魔法字符串）
┌──────────────────────────────────────▼───────────────────────────────────────────────────────┐
│  Rust 原生层（平台分支只在这里）                                                              │
│  ├─ clipboard/    采集 / 写回抑制 / 搜索 / 索引 / 标签                                        │
│  ├─ ocr/          builtin(macos Vision) / endpoint(本地回环) / 三平台归一化                   │
│  ├─ screenshot/   screencapture(macOS) / 遮罩框选(其他) / DPI 换算                            │
│  ├─ window/       label 窗口池 / 显示器定位 / 边缘翻转 / 失焦关闭                             │
│  ├─ settings_service/  provider / baseUrl / apiKey 脱敏 / 网关配置                            │
│  ├─ mcp/          41 工具 specs + dispatch + golden 断言（冻结）                              │
│  └─ plugin_runtime/ rquickjs 沙箱 / manifest / 生命周期 / powerpack.*（复用既有提案）          │
└──────────────────────────────────────┬───────────────────────────────────────────────────────┘
                                       │
                     SQLite（clip 数据 / 视图快照 / 设置）+ 本地索引
```

**铁律**：平台差异只在 Rust 层归一化；前端只消费 `{type, text, source, meta}` 这类结构化 payload，不出现 `cfg(target_os)` 或平台字符串判断。

## 2 Surface 矩阵（新增必须登记）

| label | 用途 | 触发 | 默认开关 | 生命周期 | 所在阶段 |
|---|---|---|---|---|---|
| `main` | 列表 / 环形 / 搜索 / 多选 | 全局热键、托盘 | 常开 | 失焦 80ms 关闭（focus/move 取消、图钉态禁用） | P1 |
| `preview` | Space 预览 / Reference | Space / 双击 Space | 开 | 空闲 `Dismiss after` 关闭；可钉住/角落/独立 | P2 |
| `detail` | 详情字段 / NOTES / Table | D / 行内详情按钮 | 开 | 关闭走 detail-leave-guard | P3 |
| `screenshot` | 独立截图工作区：框选、原图预览、标注、OCR 双栏、翻译、全部 Pin 翻阅 | 截图热键 / 托盘 | 开 | 确认即看原图；OCR 显式触发；Pin 后可连续翻阅 | P4 |
| `settings` | 网关 / 模型 / 快捷键 / 插件管理 / 偏好 | 托盘 / 面板 | 常开 | 独立窗口 | P5 增量插件分区 |

**视图映射**：16 个原型场景 = 15 个窗口内视图 + 1 个系统托盘入口。窗口视图归属为 `main` 6 个（列表/环形/搜索/多选/快速建组/空态与错误态）、`preview` 3 个（预览与 Reference / 快速总结 / 总结编辑与提示词）、`detail` 1 个、`screenshot` 3 个（框选 / 原图预览与底部操作 / OCR 双栏与 Pin 翻阅）、`settings` 2 个（网关与模型 / 插件管理）。托盘不是第 6 个窗口 label。

**闸门**：任何新增 label 必须先改本表 + `specs/surface-architecture/spec.md`，否则静态门禁不通过。新增 view 只需登记所属 label，不得借此新增窗口。

## 3 模块边界与依赖方向

```
src/clipboard/         剪贴板域
  ring-navigation.ts       纯函数：循环 / 回绕 / 松开判定     ← P1
  transforms/*.ts          纯函数：4 类文本变换               ← P1
  use-panel-search.ts      查询状态（不重复实现）             既有
  use-panel-keyboard.ts    一套键位分发（F/X/Space/D/P/G）   ← P1 扩展
  QuickPreviewCard.tsx     预览内容渲染（preview 复用）       既有 → P2 扩展
  use-clipboard-list.ts    列表数据（不重复实现）             既有

src/screenshot/             独立截图工作区（P4）
  ScreenshotWorkspace.tsx   原图预览 / 底部操作 / 双栏状态机
  annotation-layer.ts       独立注释层，原图不可变
  pinned-screenshot-nav.ts  全部 Pin 导航与结果恢复
  OcrResultPane.tsx         hover 复制 / 链接跳转 / 翻译

src/services/providers/    服务契约（P4 新增适配层）
  contracts.ts             info / invoke / name@id
  registry.ts              静态 import 注册，禁止 eval
  gateway.ts               复用 settings provider/baseUrl，脱敏一致

src/agent/pi/              Agent 与快速总结（P3 增量）
  analysis.ts              既有摘要解析；复用不重写
  fast-summary.ts          S 键动作 / 取消 / 输入范围 / 结果状态机
  use-fast-summary.ts      当前 clip → provider → preview 结果
  summary-prompts.ts       内置总结模板 + 用户覆盖层（复用模板注册表）

src/settings/              设置用户面（P5 增量）
  plugin-manager.tsx       插件列表 / 状态 / 安装 / 权限 / 配置 / 日志
  powerpack-client.ts      仅调用既有 powerpack.*，不直接操作沙箱

src-tauri/src/ocr/         OCR 平台归一（P4 扩展）
  builtin/macos.rs         apple-vision-v2（已实现，保持）
  windows.rs               Windows.Media.Ocr（P4 新增）
  endpoint.rs              本地回环端点（已实现，保持）
  normalize.rs             三平台输出 → 统一文本 + meta

src-tauri/src/window/      窗口与定位（P5）
  placement.rs             显示器 / DPI / 边缘翻转（纯函数）
  blur_guard.rs            失焦 80ms + focus/move 取消

src-tauri/src/mcp/         冻结域：specs.rs 41 条 + dispatch + golden
```

**依赖方向**：`前端 → Tauri command → Rust 域 → SQLite`。禁止反向（Rust 不 import 前端状态）；域之间不互相调用，统一经 command 层。

**阶段依赖**：Phase 5 是收敛阶段，不是 Phase 2/4 的前置阻塞。窗口定位、失焦保护、配置同步等共享内核随首个消费者交付（定位/失焦随 Phase 2，配置同步随 Phase 4），Phase 5 负责全 surface 对齐、补门禁与回归。

## 4 关键数据流

### 4.1 独立截图 → 原图 → 可选 OCR 双栏（P4 核心）
```
热键/托盘
  → Rust screenshot：macOS screencapture -i -r / 其他平台遮罩框选 + DPI
  → 裁剪图（cache 文件 + 可选入剪贴板历史）
  → screenshot 工作区直接显示原图 + 底部操作区（OCR / 标注 / 复制图片 / 保存 / 重截）
  → 用户点击 OCR
  → Rust ocr：按平台选 builtin(Vision) / Windows.Media.Ocr / endpoint
  → normalize：统一 { text, boxes?, engine, platform }
  → 当前工作区切换为左原图 / 右 OCR 内容
  → 右侧：hover 复制 / 选中复制 / 链接跳转 / 原文与译文
  → Pin 当前截图 → 全部 Pin 上一条/下一条/列表翻阅，按截图实例恢复结果
```
**关键约束**：OCR 不自动触发、不打开第二个结果窗、不替换原图；标注是独立注释层；翻译失败只影响译文，不影响截图与 OCR。
**为什么不让前端直接调 OCR 服务**：平台差异、密钥、本地端点约束都在 Rust 层，前端只拿结果。

### 4.2 环形导航（P1）
```
⌘ 按下 → V 连点计数 → ring-navigation.next(index, n) 纯函数
  → 高亮当前项 + 序号角标（不粘贴）
  → 循环态内 F/X/Space/D/P/G 由同一键位分发层处理
  → ⌘ 或 V 松开 → 150ms 阈值判定 → 粘贴当前项（writeback guard）
```
与 `useDebouncedValue` 共用 query 源：循环态输入直接写 query，搜索防抖不重复实现。

### 4.3 快速总结（P3）
```
S / 详情按钮 → 读取当前 clip 的授权输入范围
  → fast-summary 用途路由选择已配置 provider（网关 / 国内镜像 / Ollama）
  → 可取消请求 → preview 显示摘要 / 错误 / 模型来源
  → 复制 / 快速编辑 / 保存为新片段（AI provenance）/ 应用建议标签（preview/confirm）
  → 总结提示词从设置模板覆盖层解析，变量仅允许当前 clip 的安全字段
```
不遍历历史、不自动执行、不打开 Agent 页；无 provider 时显示配置入口，基础剪贴板功能保持可用。

### 4.4 预览 → Reference（P2）
```
Space → preview 窗（不粘贴）→ 再 Space 关闭
双击 Space → preview 保留 + main 关闭 + sourceKey 记录
切工作区 → sourceKey 匹配 → 浮出 preview（平台无关）
```

## 5 平台分层

| 能力 | macOS | Windows | Linux | 归一化位置 |
|---|---|---|---|---|
| 截图 | `screencapture -i -r` | 全屏遮罩 + DPI | 全屏遮罩 + DPI | Rust `screenshot/` |
| OCR | `apple-vision-v2`（已实现） | `Windows.Media.Ocr`（P4） | 本地端点（既有） | Rust `ocr/normalize.rs` |
| 来源 key | bundle id | 窗口标题 | WM_CLASS | Rust `sourceKey` |
| 窗口定位 | NSPanel 通道 | WebviewWindow | WebviewWindow | Rust `window/placement.rs` |
| 模型端点 | OpenAI-compatible 网关 / Ollama | 同 | 同 | settings provider（跨平台统一） |
| MCP | 41 工具（全平台一致） | 同 | 同 | `mcp/`（不因 UI 分化） |

## 6 外部能力边界

### 6.1 端侧小模型与网关
- **支持**：用户配置 `provider + modelId + baseUrl + apiKey/apiKeyEnv`；OpenAI-compatible 网关；国内镜像（可选预设）；Ollama/llama-server 小 B 模型端点。
- **不支持**：内置模型权重、自动下载、本地推理托管（属 `pi-sdk-agent-foundation` 明确不做）。
- **密钥**：统一 `[redacted]` 脱敏，不进前端明文、不进日志。

### 6.2 MCP 完整能力与插件工具
- `src-tauri/src/mcp/specs.rs` 41 条工具为冻结契约；`verify-mcp-dispatch.mjs` 保证声明与 dispatch 一一对应。
- 本提案不新增、不削弱宿主 MCP 工具；如 OCR 结果需暴露给 agent，先按 AGENTS.md 在 `agent-extension-seams/tasks.md` 登记同源计数，达第 3 处触发工具注册表提案。
- 插件工具使用 `agent-plugin-runtime` 的动态命名空间 `plugin.<包名>.*`，聚合时带来源标记；安装/卸载只改动态注册表，不改宿主 41 条 golden。插件管理 UI 只调用 `powerpack.*`，不得直接访问 rquickjs 或改写 registry 文件。

### 6.3 pot/Clipen 借鉴的安全边界
- 不复制 pot 的 GPL 源码、`eval` 插件、任意用户可控外部命令、`dangerouslySetInnerHTML`、Tauri v1 API。macOS 仅允许 Rust 层以固定参数调用白名单 `screencapture`，不得暴露命令模板或 shell 拼接。
- 不复制 Clipen 的 Swift/QuickLookUI 私有视图、AX 依赖、端侧模型下载、Pro 订阅。
- Live Text 原生手柄不可得 → 原生识别 + 自有结果层交互等价（见 design D10）。

## 7 配置与持久化

- 单一来源：SQLite（clip 数据 / 视图快照）+ settings（provider / 快捷键 / 开关 / 镜像预设）。
- 跨窗同步：debounce 写盘 + 事件广播；不引入 plugin-store、不引入第二套配置面。
- 视图快照按 `searchRequestKey` 隔离（既有机制），新增 surface 沿用，不另造缓存。

## 8 与既有提案的关系（避免撞车）

| 提案 | 边界 |
|---|---|
| `snipaste-parity` | 截屏/贴图/标注归它；本提案 P4 只消费其产物 |
| `pinned-floating-panel` | 图钉语义沿用；本提案不重新设计 |
| `ocr-image-text-extraction` | macOS Vision 已实现，P4 复用不重写 |
| `pi-sdk-agent-foundation` | 不做本地模型推理托管；本提案只做端点配置 |
| `detail-page-information-architecture` | P3 在其上扩展，不另起详情页 |
| `agent-extension-seams` | MCP 同源计数登记处 |
| `agent-plugin-runtime` | 插件运行时与 `powerpack.*`；本提案 P5 只做设置层管理 UI |
| `ai-model-plugin-productization` | `fast-summary` 用途路由、`AIOutput` 与隐私默认值；本提案 P3 复用 |
| `local-model-quick-integration` | 已 superseded；端点配置统一走 provider/baseUrl |
| `product-iteration-master-plan` | W1 收口后的体验升级，不改五波次主线 |
| `system-performance-and-architecture-overhaul` | **前置底座（M0）**：提供常驻 WAL+mmap 连接、内存设置缓存、零 `osascript`/`open -b` 热路径、`ClipSummary`/`ClipDetail` 读写分离、辅助窗按需创建与 LLM SDK 懒加载分包；本提案 `preview`/`detail`/`screenshot`/`settings` 统一沿用按需生命周期与瘦载荷契约 |

## 9 架构不变量（验收时逐条核）

1. 前端无平台判断分支；平台差异全在 Rust。
2. 41 条 MCP 工具 golden 断言通过。
3. 新增 label 已登记 surface 矩阵与 spec。
4. 密钥全链路 `[redacted]`，前端无明文。
5. 无 eval / new Function / 任意命令执行路径；系统截图仅允许白名单 `screencapture` 固定参数调用。
6. 每个新纯函数有单测；每个新 command 有中文文档注释。
7. 所有新 surface 复用语义 token，无新色板、无彩色主题色。
8. 快速总结只处理用户显式选择的当前条目；无后台历史扫描，模型失败不阻塞主路径；提示词与编辑结果不绕过 preview/confirm。
9. 插件管理不另建运行时；动态工具不改宿主 41 条 golden，坏插件只降级自身。
10. 截图确认后直接显示原图；OCR/翻译不得自动替换或遮挡原图，双栏与 Pin 翻阅均归属同一个 `screenshot` 工作区。
11. Pin 截图、标注、OCR 与翻译状态按截图实例绑定，翻阅时不串图、不串结果。
12. **性能与按需生命周期底线**：仅 `main` 窗口后台常驻，`preview`/`detail`/`screenshot`/`settings` 均按需创建、关闭释放；主面板列表只消费 `ClipSummary`（<1KB/条），禁止将 LLM SDK 静态打入 `main` 首包。
