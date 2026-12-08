# 设计说明：system-performance-and-architecture-overhaul

> 第一性原理：**剪贴板面板的本质是「16ms 内展示最近轻量摘要，16ms 内回写并贴出选中项」**。一切非即时展示所需的字节、子进程、DDL、跨进程状态同步和重量级 SDK，都不应出现在主面板与热路径上。

## 1. 架构重构核心决策

### D1. 常驻连接池 + 内存配置缓存（消除每命令 IO）
- **现状**：每次 command 调 `open_clip_db()` → `Connection::open` + 4 条 `PRAGMA` + `init_schema()`（8 条 DDL）；每次采集调 `read_user_settings()` 读并解析 `settings.json5`。
- **决策**：
  - 新增 `src-tauri/src/db.rs`（≤500 行），维护进程级单例连接管理（主线程安全 `Mutex<Connection>` 或按用途分离写/只读连接），启动仅执行 1 次 `init_schema`；
  - 统一开启 `WAL`、`synchronous=NORMAL`、`mmap_size=268435456`（256MB）、`cache_size=-32000`（32MB）、`temp_store=MEMORY`、`busy_timeout=2000`；
  - `settings_service` 增加进程内 `RwLock<Option<UserSettingsPayload>>` 缓存，所有 `run_settings_write` 成功落盘后原子刷新缓存。

### D2. 采集 / 唤起 / 粘贴热路径去子进程化
- **采集热路径**：`capture_clip_payload` 在自动监听路径固定只走 `application_context::capture(false)`（macOS 原生 `NSWorkspace.frontmostApplication`，`<0.2ms`），彻底移除 `osascript`；仅在显式调用 `context_collectors::capture_live_context`（MCP/Agent 调试）时才允许采集深度应用上下文。
- **唤起热路径**：`open_panel` 在 macOS 上先读取 `NSPasteboard.generalPasteboard.changeCount` 与 `watcher` 最近处理的 `changeCount` 比对；未变化时跳过 `read_clipboard_payload()` 与数据库写入，直接计算位置并 `show_panel_window`。
- **粘贴热路径**：
  - `show_floating_window_by_label` 对 `NSNonactivatingPanel` 仅执行 `order_front_regardless + show_and_make_key + makeFirstResponder(WKWebView)`，不调用会激活整应用的 `window.set_focus()`；
  - `activate_paste_target_app` 改用原生 `NSRunningApplication::runningApplicationsWithBundleIdentifier` + `activateWithOptions`（`<0.5ms`），彻底删除 `Command::new("open").arg("-b")` 子进程 fork；
  - 精简无意义的 `thread::sleep` 与 20ms 轮询（等待上限从 140ms+90ms+48ms 压到确定性最短窗口）；
  - 粘贴/复制写回的 `copied=true` 更新走单条 `UPDATE clips SET copy_count = copy_count + 1, last_copied_at = ?1, updated_at = ?1 WHERE id = ?2`，不触发 `init_schema`、`upsert_fts` 和 4 次重复 `load_clip`。

### D3. 列表读写分离（`ClipSummary` vs `ClipDetail`）与 FTS5 瘦身
- **列表投影**：为前端主面板提供轻量投影（截断 `preview_text` 到 280 字符、不含 `representations_json` / 4.85MB `content` / `capture_context_json` / 逐行 `source_app_icon` base64），同时保持 MCP 接口与既有全量查询兼容（`summary_only: Option<bool>` 与 `get_clip_detail(id)` 按需加载）。
- **App Icon 缓存**：`source_app_icon` 按 `bundle_id` 单独查询或缓存，不再在 200 行列表载荷里重复下发 200 份 7.5 KB PNG base64。
- **FTS5 去冗余**：`SCHEMA_VERSION` 升级到 4，将 `clip_fts` 从「存 3 份未截断正文的存储表」改为仅存单一归并截断检索列（`plain_text` 截断上限 + `title` + `tags` + `source_app_name`），并在升级事务后执行 `VACUUM` 回收历史空闲页与膨胀体积。

### D4. 窗口按需生命周期 & 前端动态分包
- `tauri.conf.json` 仅保留常驻 `main` 窗口；`settings` 与 `onboarding` 删除预创建声明，统一由 `WebviewWindowBuilder` 按需创建、关闭时真正释放（销毁闲置 `WebContent` 进程）。
- 前端 `App.tsx` 通过 `React.lazy()` 延迟加载 `ClipDetailRoute`、`AggregateRoute`、`QuickPreviewCard`（将 1.3 MB `@earendil-works/pi-*` SDK 完全剥离出主面板首包）；`pinyin-pro` 改为按需动态 `import()`；去除 `usePanelBootstrap` 与 `useSearchSnapshotQuery` 首启双发重复请求；`view-clip-cache` 上限从 512 降为 16；`clip-search.ts` 缓存并截断单条 haystack（≤4000 字符）。

### D5. 删除不需要的功能/工作 & 与 `clipforge-next-major` 整合策略
1. **立即删除的无用工作**：
   - 自动剪贴板监听对每次复制跑 `osascript`（118 次全超时且用户无感知）；
   - `paste` 时 fork `/usr/bin/open -b` 及 4 次重复读库；
   - 每次 command 重连 DB + 跑 DDL；
   - 开机预拉起 `settings`/`onboarding` 隐藏 WebView；
   - 前端 `normalizeClip` 重复调用 `analyzeContent` 两次 + `new Blob` 重复算字节 + `filteredClips` 对几兆 HTML 串暴力全扫。
2. **与 `clipforge-next-major` 五阶段能力整合**：
   - **P1 键盘环形**：直接复用瘦 `ClipSummary` 列表与零阻塞 `open_panel`，松开粘贴直走 `<45ms` 原生通道；
   - **P2 预览小窗 (`preview`)** & **P4 独立截图 (`screenshot`)**：严格采用与 `settings` 相同的**按需创建/销毁（或超时自动释放）策略**，禁止在 `tauri.conf.json` 里静态预创建 5 个常驻 WKWebView（否则内存会突破 1 GB）；
   - **P3 详情与快速总结 (`D`/`S`)**：懒加载组件与按 `id` 读取的 `get_clip_detail`，LLM SDK 不污染 `main` 面板首包；
   - **P5 架构收敛**：定位与失焦关闭统一由 Rust `window/` 单一权威驱动，前端彻底移除竞态定时器。
