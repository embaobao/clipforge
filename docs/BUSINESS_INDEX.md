# ClipForge 业务索引

> 目标：Agent / 新人在 30 秒内定位「某个业务改哪里」。
> 符号级定位用 `pnpm locate <关键词>`（支持中文，如 `pnpm locate 写回`、`pnpm locate 快捷键`）；本表维护「业务域 → 入口文件」。
> 维护义务见 AGENTS.md「业务索引与快速定位」；索引防腐校验：`pnpm locate --check-index`（已挂入 `pnpm test:unit`）。完整机器可校验映射见 `docs/AGENT_MAP.md`：新增/删除文件、command、工具、测试脚本或文档后跑 `pnpm docs:map`。

## 1. 窗口与 Surface

| Surface | 窗口 label | HTML 入口 | 前端根 | 布局外壳 / 标题栏 | 主要目录 |
| --- | --- | --- | --- | --- | --- |
| 快速面板（主交互） | `main` | `index.html` | `src/main.tsx` → `src/App.tsx` | `src/clipboard/components/TopToolbar.tsx`（自绘 chrome + 拖拽区） | `src/clipboard/` |
| 详情工作区 | `main`（内部路由）/ `detail`（独立按需宽窗 `820×620`） | `index.html` / `detail.html` | `src/routes/workspace-router.tsx` / `src/detail-main.tsx` → `src/workspace/DetailWindowApp.tsx` | `src/workspace/components/WorkspaceCrumb.tsx`（独立宽窗用原生标题栏 + 可收起 `⌘\` 上下文左栏） | `src/workspace/` |
| 设置 | `settings` | `settings.html` | `src/settings-main.tsx` → `src/settings.tsx` | `src/settings/components/SettingsShell.tsx`（系统原生标题栏，页面内不画红绿灯） | `src/settings/` |
| 引导 | `onboarding` | `onboarding.html` | `src/onboarding-main.tsx` → `src/onboarding/OnboardingApp.tsx` | `src/onboarding/components/OnboardingWizard.tsx` | `src/onboarding/` |

- Surface 边界与样式分层（引导/设置独立窗口）:引导（onboarding）与设置（settings）是独立窗口 surface,按需由 `WebviewWindowBuilder` 创建并在关闭时释放（`src-tauri/tauri.conf.json` 仅预声明常驻 `main`）,与主面板（main）互不阻塞;样式分层遵守「全局 token 只在 `src/index.css` 的 `:root`,组件只消费 Tailwind 语义类,不重定义、不新建组件级 CSS」(契约见 docs/DESIGN_SYSTEM.md);各 surface 独立 HTML 入口 + 独立根组件,跨 surface 只经 Tauri command/事件通信,不共享 React 状态。

- 窗口属性（decorations / transparent / 尺寸 / hiddenTitle）唯一来源：`src-tauri/tauri.conf.json`。窗口 chrome 类问题（双标题栏、拖拽、圆角）先查这里，再看对应 Shell 根类名。
- Rust 入口：`src-tauri/src/main.rs` → `src-tauri/src/lib.rs`。

## 2. 前端业务域

| 业务域 | 入口 / 核心文件 | 说明 |
| --- | --- | --- |
| 图片文字识别（OCR） | `src-tauri/src/ocr/`（`mod.rs` 门面、`builtin/` 系统 Vision、`endpoint.rs`/`extract.rs`/`cache.rs`/`tests.rs`）、`openspec/changes/ocr-image-text-extraction/` | macOS 默认走系统 Vision 内置引擎（无端点/无模型下载），失败回落本地端点；`ocr::ocr_extract`/`ocr_detect_endpoints`/`ocr_builtin_available` 为 command 入口；`OCR_*` 错误码；端点设置键 `ocrEnabled`/`ocrEndpointUrl`；结果按 content_hash+引擎在进程内缓存（上限 64 条、重启失效） |
| OCR 错误提示脱敏 | `src/clipboard/ocr-error-guidance.ts`、`src/clipboard/use-ocr-extract.ts`、`src/i18n/locales/zh-CN.json`、`scripts/verify-ocr-error-guidance.mjs` | `clipboard-interaction-repair` 第 3 项纯本地部分：失败时按白名单 `OCR_*` 码映射为静态 i18n 原因 + 可复制修复方案（toast 可关闭、可复制），原始异常里的端点 URL / 图片路径 / 端口 / 凭据绝不进入展示或复制文本；展示前 `findOcrGuidanceLeaks` 二次兜底；静态门禁校验 14 个 Rust 错误码与前端白名单一致、中英文案 key 对齐、零敏感片段（含内置 OCR 3 个码）。Agent 诊断修复（涉外部模型）未做，待人工确认 |
| 面板生命周期 | `src/clipboard/use-panel-bootstrap.ts`、`src/clipboard/use-panel-environment.ts` | 启动引导、环境副作用 |
| 面板显隐 / 失焦 | `src/clipboard/use-panel-blur-hide.ts`、`src/clipboard/use-panel-keyboard.ts`、`src/clipboard/use-panel-show.ts`、`src-tauri/src/window/` | 失焦 60ms 延迟 → 查 Rust `PANEL_PINNED` → 原生 alpha 淡出（FADE_MS=110）；`showQuickPanel` 唤起重置/动画门控/聚焦兜底与 mergeTopClip 在 `use-panel-show.ts`；180ms 是 `pnpm test:perf-panel` 的 show/hide 端到端阈值，不是淡出时长。固定悬浮面板语义与状态收敛见 `openspec/changes/pinned-floating-panel/` |
| 键盘交互 | `src/clipboard/use-panel-keyboard.ts` | 全局键位、快捷键分发；effect deps 是历史 bug 高发区 |
| 列表 / 虚拟滚动 | `src/clipboard/use-clipboard-list.ts`、`src/clipboard/components/VirtualList.tsx`、`src/clipboard/view-clip-cache.ts` | 主列表数据与渲染；采用 `summaryOnly` 瘦投影 + `get_clip_detail` 按需补全，`view-clip-cache` 上限 16，`ClipDetailRoute`/`AggregateRoute` 动态分包懒加载 |
| 搜索 | `src/clipboard/clip-search.ts`、`src/search-query.ts`、`src/clipboard/keyword-suggestions.ts`、`src/clipboard/use-panel-search.ts`、`src/clipboard/use-search-snapshot-query.ts`、`src/clipboard/search-snapshot-replace-guard.ts`、`src/clipboard/components/GlassSearchBar.tsx`、`scripts/verify-keyword-suggestions.mjs`、`scripts/verify-search-clear-list.mjs` | 搜索请求构建、`@`/`#` 查询语法（`#` 按出现次数排序）、关键词联想（汉字前缀 / 英文前缀 / 拼音，无依赖纯模块，惰性建索引）、S5 搜索状态/下拉/快照查询 hook；`search-snapshot-replace-guard.ts` 按「请求归属 key + 首条 id/hash」判定是否整表替换，修复清空搜索后列表被旧结果首条误判为未变而截断的问题，同请求首条一致才跳过以保住分页态；两者门禁挂入 `pnpm test:unit` |
| 复制回写 | `src/clipboard/use-clip-writeback.ts`、`src/clipboard/use-clip-copy-paste.ts`、`src/services/clipboard.ts` | 粘贴写回抑制，避免回环采集；`use-clip-copy-paste` 承载复制/粘贴动作，`use-clip-writeback` 保留更新与抑制门面 |
| 聚合拼接格式 | `src/clipboard/clipboard-domain.ts`、`src/clipboard/use-aggregate-format.ts`、`src/clipboard/aggregate-format-storage.ts`、`src/workspace/components/AggregateFormatMenu.tsx` | 多选聚合的分隔符/编号/顺序，复制与预览共用 formatAggregate |
| 多选表格 / CSV 导出 | `src/clipboard/csv-export.ts`、`src/clipboard/csv-file-export.ts`、`src/clipboard/use-aggregate-export.ts`、`src/workspace/components/MultiAggregateWorkspace.tsx`、`src-tauri/src/lib.rs`（`export_clip_csv_file`、`export_clip_split_files`） | 纯函数：RFC 4180 单元格转义（逗号/引号/换行）、表格公式注入防护（`= + - @` 前缀）、TSV 复制表格（空白折叠，保留粘贴兼容）与 CSV 文件内容（BOM+CRLF）构建；`csv-file-export.ts` 负责条目投影、按类型分割（文本进 CSV / 图片文件按原始路径复制 / 缺失项单列）、写盘前路径复核与部分失败结构化报告；`use-aggregate-export.ts` 的 `exportTable` 走 TSV 复制路径、`exportCsvFile` 写 CSV 清单、`exportSplitFiles` 先 `check_file_paths` 复核再调 Rust 写盘（CSV 清单 + 原始文件复制落在同一时间戳独立目录，`create_new` 不覆盖、文件名过滤防路径穿越、逐项 success/missing/failed outcome）；错误码与失败原因脱敏。实机落盘与部分失败触发路径待沙箱走查 |
| 多选交互 / 收藏详情可发现性 | `scripts/verify-multi-select-interaction.mjs`、`scripts/verify-favorites-detail.mjs`、`src/clipboard/use-panel-keyboard.ts`、`src/clipboard/components/QuickPastePanel.tsx`、`src/clipboard/components/ClipboardRowActions.tsx` | 静态门禁覆盖空格多选与 Cmd+A/C/X editable 守卫、Tab/Escape/`/` 分支、右键菜单按 `contextMenu.item` 绑定、选中剪除、CSV 写盘前 `buildCheckedSources` 复核；收藏等视图统一走 QuickPastePanel，行内详情按钮 + 右键详情入口齐备，标签写回不含 `content`。两者已挂入 `pnpm test:unit` |
| 行视觉 / 动画 | `src/clipboard/row-animation.ts`、`src/clipboard/anim-freeze-guard.ts` | 行入场动画、WKWebView 动画冻结守卫 |
| 快速预览 | `src/clipboard/components/QuickPreviewCard.tsx`、`src/clipboard/components/ClipboardContentPreview.tsx` | hover 预览卡（规格见 DESIGN_SYSTEM 7.3） |
| 多选 / 回收站 | `src/clipboard/components/MultiSelectBottomBar.tsx`、`src/clipboard/components/TrashPanel.tsx` | 批量删除、回收站视图 |
| 面板根组件 | `src/clipboard/components/QuickPastePanel.tsx` | 快速面板主体 |
| 设置模型 / 字段目录 | `src/settings/settings-model.ts`、`src/settings/settings-field-catalog.ts`、`src/settings/field-runtime-spec.ts` | 设置状态、字段目录、运行时规格 |
| 设置控件 | `src/settings/controls.tsx` | Switch / Slider / ToggleGroup / Input 语义控件 |
| 设置 sections | `src/settings/sections/` | 各分类内容（ShortcutLanguage、DisplayPanel、CaptureStorage、AgentUpdateTag、AgentProviderManager：provider 增删改表单，key 只写不回显） |
| 设置状态条 | `src/settings/components/SettingsStickyStatusBar.tsx` | 底部保存状态 |
| 详情 / 聚合工作区 | `src/workspace/components/ClipDetailWorkspace.tsx`、`src/workspace/DetailWindowApp.tsx`、`src/workspace/components/detail/` | 详情页三态（浏览/编辑/diff）编排壳 + 独立宽窗根组件 + 子组件：`detail-cache.ts` 独立 LRU（容量 32，按 clipId+updatedAt 版本化）、`use-detail-clip.ts` 局部水合与 prev/next 空闲预取（不写回主列表 `setClips`）、`detail-content-body.tsx` 内容三态分发、`detail-layout-shell.tsx` 布局外壳（窄窗自动隐藏左栏、主区唯一滚动容器）、`detail-top-bar.tsx` / `detail-context-bar.tsx` 顶栏与上下文栏、`use-detail-workspace-state.ts` 状态模型、`detail-state.ts` 状态机纯函数、`md-editor.tsx` + `md-editor-codemirror.tsx` CodeMirror 6 编辑器（React.lazy 分包）、`preview-markdown.tsx` / `preview-markdown-stream.tsx` Streamdown 异步渲染、`preview-json-smart.tsx` / `preview-media-file.tsx` / `preview-html-link.tsx` 类型预览拆分、`preview-code.tsx` + `shiki-highlighter.ts` 按需 Shiki 高亮（shiki/core + JS 正则引擎）、`draft-diff.tsx` + `draft-diff-view.tsx` 宽窗 Side-by-Side / 窄窗 Unified 自适应、`prompt-optimizer-{contract.ts,logic.ts,panel.tsx}` 提示词优化 UI（流式/取消/变量体检/敏感提醒/三出口，单测 `scripts/verify-prompt-optimizer-ui.mjs`）、`renderer-registry.ts` 类型渲染注册表（含 golden 测试）、`detail-meta-row.tsx` tags 四源 provenance（浏览态可直接增删）、`detail-plugin-zone.tsx` 插件区装配（AI 分析 + 提示词优化共用插件队列）；`clip-detail-workspace-props.ts` 收敛外壳 props 契约；聚合视图/PiAnalysisBar/PromptOptimizerBar 在 `src/workspace/components/` |
| 标签独立写回（不重建正文/表示） | `src/workspace/components/detail/tag-only-save.ts`、`src/workspace/components/detail/use-browse-tag-edit.ts`、`src/workspace/components/detail/browse-tag-input.ts`、`src/clipboard/tag-only-writeback.ts`、`scripts/verify-tag-only-save.mjs`、`scripts/verify-browse-tag-input.mjs` | `clipboard-interaction-repair` 第 8 项 / 提案 §24：浏览态增删标签与编辑态仅改标签共用一条写回通道，入参只含 `id/tags/metadata`、显式不带 `content`，Rust `update_clip_record` 在 `content=None` 时跳过 `representations_json`/`plain_text`/`content_hash` 重建；`tag-only-save.ts` 纯函数负责标签规整、变更判定、provenance 增量合并（保留 heuristic/ai/plugin 来源，新增标 manual）与 forbidden 字段静态防护；`use-browse-tag-edit.ts` 管防重入、可关闭脱敏错误与添加输入框状态；`browse-tag-input.ts` 是零依赖输入状态机（失焦保留未提交文本、Escape 显式取消、切条目 reset），文本送入 `detail-leave-guard` 触发离开确认，见「详情离开保护」域；单测挂入 `pnpm test:unit`。实机写回与输入焦点行为未走查 |
| 详情离开保护（统一草稿判定） | `src/workspace/components/detail/detail-leave-guard.ts`、`src/workspace/components/detail/use-detail-keyboard.ts`、`src/workspace/components/ClipDetailWorkspace.tsx`、`scripts/verify-detail-leave-guard.mjs` | `clipboard-interaction-repair` 第 1 项 / 提案 §13：`decideLeaveGuard` 把正文保存中、浏览标签写回中、编辑/diff 草稿、Agent 草稿、未提交标签输入收敛为 `allow/confirm/block`；保存或写回中硬拒绝（不弹窗、不导航）防并发写库，view 态忽略编辑态草稿比较避免误弹确认。返回按钮、上下条、view 态 Escape 共用 `resolveLeaveGuard`；详情键盘层 capture 阶段接管 view 态 Escape，堵住 `use-panel-keyboard` 详情路由下无条件 `navigateWorkspaceList()` 的绕过，输入与 Radix 菜单保留原生 Escape。单测挂入 `pnpm test:unit`。实机 Escape 时序与焦点行为未走查 |
| 内置标签规则 / tag provenance | `src-tauri/src/lib.rs`（`builtin_tag_rules_enabled`、`default_tags`）、`src-tauri/src/clipboard/tag_cleanup.rs`、`src/workspace/components/detail/tag-provenance.ts`、设置页 tag-rules 分区 | 链接/Markdown/#话题 三开关（settings.builtinTagRules，缺省链接、Markdown 关，#话题 开且只收合法话题）；存量类型标签与垃圾标签在库升级到 v3 时一次性移除，记录在 `clips.metadata.tags_retired`；tags 四源色点存 `clips.metadata.tags_provenance` |
| Agent / pi-sdk | `src/agent/pi/` | agent、analysis、tools、provider-config、stream、prompt-optimizer（提示词单次 AI 重写，产出草稿进 diff 态写回）；默认 provider 经 `agent_resolve_pi_provider` 运行时解析（设置态无明文 key） |
| 编辑器域 | `src/editor/` | 敏感信息、建议、动作 |
| 智能格式 / 插件动作 | `src/smart-format.ts`、`src/plugin-actions.ts` | 内容智能格式化与动作解析 |
| 服务契约 | `src/services/contracts.ts`、`src/services/contracts/` | 前后端契约类型 |
| Web mock | `src/services/tauri-web-mock.ts` | 无 Tauri 环境的浏览器开发桥（各入口首行副作用导入） |
| i18n | `src/i18n/index.ts`、`src/i18n/locales/zh-CN.json`、`src/i18n/locales/en-US.json` | 文案收口；改文案跑 `pnpm check:i18n` |
| 样式 token | `src/index.css` | 全局语义 token 唯一来源；视觉契约见 `docs/DESIGN_SYSTEM.md` |
| 通用 hooks | `src/hooks/` | mobile / auto-height / controlled-state / data-state |
| 性能探针 | `src/performance-smoke.ts`、`src/frontend-diagnostics.ts` | recordNextFramePerf、诊断快照 |

## 3. Rust 侧

| 域 | 文件 | 说明 |
| --- | --- | --- |
| command 主体 | `src-tauri/src/lib.rs` | 剪贴板/采集命令 + 窗口注册/编排；设置命令下沉 `settings_service/`、Agent 命令下沉 `agent/`、MCP 命令下沉 `mcp/`、面板/窗口命令下沉 `window/`、日志命令壳调 `log_service.rs`、托盘下沉 `tray.rs`；超长豁免文件，用 `pnpm locate <命令名或中文>` 定位具体命令 |
| 日志服务 | `src-tauri/src/log_service.rs` | 应用日志域（S3 切片）：`log_to_file` 非阻塞写线程、级别过滤、行解析、清理/统计/查询 impl 与 payload 结构；命令壳（append_app_log/query_app_logs/get_app_log_path/cleanup_app_logs/get_log_stats）留在 lib.rs；`log_environment_snapshot` 在 `diagnostics.rs` |
| 托盘域 | `src-tauri/src/tray.rs` | TRAY_ID、`build_tray_menu`（open_quick/preferences/toggle_listen/quit）、`setup_tray` 注册托盘图标与菜单/图标事件、`log_runtime_identity`；lib.rs setup_app 只编排首启流程 |
| 面板/窗口域 | `src-tauri/src/window/` | 快速面板显隐/固定/触发热路径与独立详情宽窗：`mod.rs` 命令壳（open/hide/show/toggle_quick_panel、pin/聚焦/触发状态命令、detail 命令 re-export）、`detail.rs` 按需 `detail` 宽窗（`820×620`、关闭销毁、代际号与上下文同步）、`position.rs` 原生行为层（NSPanel 淡出 PANEL_FADE_*、浮窗显示、幻影 blur 自愈、粘贴前隐藏）；lib.rs 只保留 `mod window` 与 generate_handler! 注册 |
| Agent 域 | `src-tauri/src/agent/` | `agent_*` 命令与 provider 探测/健康检查/模型清单：`mod.rs` 门面（payload 结构体 + 命令薄壳）、`provider.rs` 探测/预览（redaction/keyRef）、`pi.rs` pi 运行时 provider 解析（key 只在调用时解出）、`check.rs` 健康检查、`context.rs` 上下文/prompt 组装、`events.rs` 事件/输出流、`run.rs` run 状态机、`runs.rs` run 存储 + 私有写锁 |
| 提示词优化内核 | `src-tauri/src/prompt_optimizer/`、`docs/PROMPT_OPTIMIZER_CONTRACT.md` | 跨端共享内核（未来抽离 `crates/clipforge-core` + `uniffi`）：`presets.rs`（4+1 优化 + 4 原子变换预设）、`guard.rs`（占位符丢失校验 + 敏感凭据检测/脱敏）、`diff.rs`（`similar` 结构化行级 diff）、`stream.rs`（OpenAI 兼容 SSE 解析与 URL 归一化）、`runner.rs`（`CancellationToken` 秒级取消与脱敏事件）、`commands.rs`（`prompt_optimize_*` 4 命令） |
| MCP 运行时 | `src-tauri/src/mcp/` | `--mcp` stdio JSON-RPC 与 41 工具：`mod.rs` 运行时门面（run_mcp_stdio + 状态命令）、`specs.rs` 工具规格表、`dispatch.rs` 路由壳、`dispatch_write.rs` 写库臂、`dispatch_merge.rs` clipboard.merge 只读拼接臂、`dispatch_agent_editor.rs` skill/plugin/agent/editor 臂、`context.rs` 上下文快照、`envelope.rs` 响应封装 |
| 剪贴板引擎 | `src-tauri/src/clipboard/` | `watcher.rs` 采集监听（热路径走原生 `NSWorkspace`，零 `osascript`）、`capture_worker.rs` 采集队列与工作线程、`cleanup.rs` 保留策略清理（超限移入回收站）、`search_index.rs` 全文索引（v4 单列去冗余截断+汉字逐字切分+升级 VACUUM）、`tag_cleanup.rs` 话题标签校验与存量清理、`ingest.rs` 入库、`read.rs` 读取与 `NSPasteboard.changeCount` 判重、`write.rs` 写回、`storage.rs` 存储、`detect.rs` 检测、`payload.rs` 载荷 |
| 采集去重语义 | `src-tauri/src/lib.rs`（capture 入库路径，`status=promoted`） | 同 content_hash 指纹命中走 promote：软删行复活回列表、刷 last_seen_at 与来源上下文，favorite/copy_count 保留。三类已知重复行为（clipboard-data-integrity 3.1）：① 富文本条目格式漂移（RTF/HTML 变体各自成条）；② HTML 与 plain 同源分条（哈希口径按 plain_text）；③ 文件复制按路径集合为键，同文件不同路径各成条。「同 plain_text 多格式合并」需哈希口径变更，单独立项评估，本期不做 |
| 数据库连接池 | `src-tauri/src/db.rs` | 进程级 SQLite 连接借还池（`DbConn`）、WAL/256MB mmap/32MB 页缓存配置与单次 `init_schema` 路径缓存 |
| 设置服务 | `src-tauri/src/settings_service/` | `settings_service_*` 统一协议（唯一服务入口，供设置窗口 / MCP 复用）：`mod.rs` 门面（写事务/校验/redact）、`cache.rs` 进程内设置缓存、`write.rs` 原子写 + 写锁 + redacted 占位符按 id 回填、`commands.rs` 命令 + 快捷键/托盘同步、`mcp.rs` MCP 分发 |
| 上下文采集 | `src-tauri/src/context_collectors.rs`、`src-tauri/src/context_collectors/`、`src-tauri/src/context_collector_runtime.rs`、`src-tauri/src/context_collector_system.rs` | Agent 上下文收集器 |
| 应用上下文 | `src-tauri/src/application_context.rs` | 应用级上下文聚合 |

## 4. 验证速查

| 改动 | 必跑 |
| --- | --- |
| 前端任意 | `pnpm build:web` |
| Rust 任意 | `cd src-tauri && cargo check` |
| 设置页 | `node scripts/verify-settings-surface.mjs`（已含在 `pnpm test:unit`） |
| 主面板交互 | `pnpm test:interaction` |
| 面板固定 / 失焦收起 / 设置对齐 | `node scripts/verify-panel-dismiss.mjs`（已含在 `pnpm test:unit`：42 设置键前后端对齐、失焦防复活、外部点击监听、死片段清理）+ `pnpm test:perf-panel`（show/hide/点击外部收起 ≤180ms，需机器解锁） |
| 焦点框预取 / 面板定位 | `node scripts/verify-focus-prefetch.mjs`（已含在 `pnpm test:unit`）：扫描全部 Rust 源码，断言预取线程已移除、主链路与兼容面符号完整 |
| i18n 文案 | `pnpm check:i18n` |
| 动效 token | `pnpm verify:motion` |
| 全量门禁 | `pnpm test:unit`（含文件行数、边界、索引防腐校验） |
| 原生能力 / 视觉 | `pnpm tauri dev`（涉及 Tauri 能力或 UI 表面时） |

## 5. 常见排查入口

| 症状 | 首查 |
| --- | --- |
| 窗口 chrome 异常（双标题栏 / 无法拖拽 / 圆角错） | `src-tauri/tauri.conf.json` 窗口块 + 对应 Shell 根类名；页面内禁止绘制假红绿灯（见 DESIGN_SYSTEM 7.2） |
| 内容重复渲染 | 搜索同条件的两个渲染点（如旧内联块与新 section 组件并存） |
| 快捷键无响应 | `src-tauri/src/settings_service/commands.rs` 快捷键注册 + `src/clipboard/use-panel-keyboard.ts` effect deps |
| 设置不保存 / 不刷新 | `src-tauri/src/settings_service/commands.rs` 写入链 + `src/settings/settings-actions.ts` `updateSettings` + `settings_changed` 事件 |
| 列表跳动 / 动画异常 | `src/clipboard/row-animation.ts`、`src/clipboard/anim-freeze-guard.ts`、`src/clipboard/components/VirtualList.tsx` |
| 粘贴后出现重复条目 | `src/clipboard/use-clip-writeback.ts` 写回抑制窗口 |
| 文案缺失 / 中英不对齐 | `src/i18n/locales/` + `pnpm check:i18n` |
