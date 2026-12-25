# ClipForge Native 边界规则

本文件约束 `apps/macos-native` 与 `crates/clipforge-core` 的分层边界、开发门禁与文档同步规则；全仓总则见根目录 `AGENTS.md`。

## 依赖红线

1. **`crates/clipforge-core`（纯 Rust 核心契约与存储层）**
   - 严禁依赖 `AppKit` / `SwiftUI` / `Tauri` / `tokio` / `reqwest` / `rquickjs`。
   - 只提供确定性纯逻辑、SQLite 存储（FTS5 / 回收站 / 缓存）、JSONL 轮转审计日志、单源 MCP 注册表与 `extern "C"` JSON ABI。
   - 绝不落盘明文 API Key（只存 `keychain_account` 引用）。
2. **`apps/macos-native/Sources/ClipForgeNative/Services/`（原生宿主服务层）**
   - 网络请求、代理、macOS Keychain、`NSPasteboard` 采集与回写、`Vision` OCR、`ScreenCaptureKit` 截图、`SMAppService` 开机自启全部在此层实现。
   - 对 Rust 核心仅通过 `RustCoreClient*.swift` 调用 C ABI。
3. **`apps/macos-native/Sources/ClipForgeNative/Views/`（纯渲染与交互壳）**
   - 严禁在视图 `body` 中执行全列表 `.lowercased()` 拼接、SQLite 查询、网络探测或阻塞 I/O。
   - 列表必须使用 `LazyVStack` + 分页（`pageSize = 20`）；hover 状态收归行内 `@State`。
4. **数据隔离铁律**
   - 生产老库 `~/Library/Application Support/ClipForge/clipforge.sqlite` 只允许以 `SQLITE_OPEN_READ_ONLY` + `PRAGMA query_only=ON` 读取，严禁写入。
   - 原生版数据一律写入 `~/Library/Application Support/ClipForgeNative/`。

## 可维护性与门禁

- 单文件严格 `≤ 500` 行（含注释）；所有公共类型、方法与 FFI 函数附中文文档注释。
- 每次改动至少执行：
  ```bash
  cd crates/clipforge-core && cargo test && cargo build --release
  cd apps/macos-native && swift build && swift test && swift build -c release
  ```
- 凡改动 `clipforge_core.h`、`ffi*.rs`、`mcp_registry.rs`、`plugin_hub.rs` 或 `app_config.rs` 契约时，必须按 `.agents/skills/arch-doc-sync/SKILL.md` 同步更新 `docs/CONTRACT_SPEC.md`。
- 新增可插拔能力（采集 / 翻译 / 网关 / 截图 / OCR）必须按 `.agents/skills/new-plugin/SKILL.md` 注册。
