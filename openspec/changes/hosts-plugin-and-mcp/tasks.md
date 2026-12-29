# Tasks: SwitchHosts 式 Hosts 管理插件与 Agent MCP 共管（`hosts-plugin-and-mcp`）

## 0. 调研与提案（协调者）
- [x] 读取 `new-plugin`、`arch-doc-sync` 规范，调研 SwitchHosts macOS 授权机制与仓库 MCP/Plugin 注册表
- [x] 创建 `proposal.md` 与 `tasks.md`

## 1. Rust 内核 + Plugin Hub + MCP + C ABI（Worker 1 · `omp dsf4.1`）
- [x] 新增 `crates/clipforge-core/src/hosts.rs`（479 行：方案持久化、托管区块合并、校验、原子写、自动备份回滚、状态与审计）
- [x] 新增 `crates/clipforge-core/src/mcp_hosts_tools.rs`（31 行：7 个 `clipforge.hosts.*` 分发）
- [x] 新增 `crates/clipforge-core/src/ffi_hosts.rs`（17 行）+ `clipforge_core.h` 增加 `clipforge_core_hosts_dispatch`
- [x] 更新 `lib.rs`、`plugin_hub.rs`（第 6 个能力域 `hosts-plugin`）、`mcp_registry.rs`（`31 → 38` 工具字典序）
- [x] 新增 `crates/clipforge-core/tests/hosts_and_mcp.rs`（268 行），更新 `platform_pipeline_and_logs.rs` / `onboard_mcp_guard.rs` / `store_parity_and_mcp.rs`

## 2. Swift 原生授权服务 + 设置页 UI + 单测（Worker 2 & 集成修复 · `omp dsf4.1`）
- [x] 拆出 `apps/macos-native/Sources/ClipForgeNative/Models/PrefsTab.swift`（135 行）并新增 `.hosts`（`DomainModels.swift` 从 499 行降至 369 行）
- [x] 新增 `apps/macos-native/Sources/ClipForgeNative/Services/HostsAuthService.swift`（307 行：一次授权/撤销 + `dscacheutil -flushcache` + 剪贴板 Hosts 识别 + 注释切换）
- [x] 拆出 `apps/macos-native/Sources/ClipForgeNative/Services/HostsService.swift`（220 行：100% 对齐 `hosts.rs` `action` 契约与 `HostsOptions` 隔离参数）
- [x] 新增 `apps/macos-native/Sources/ClipForgeNative/Views/SettingsHostsSection.swift`（460 行：极简双栏 SwitchHosts 交互 + 实时校验 + 备份回滚 + 人机来源标记）
- [x] 更新 `apps/macos-native/Sources/ClipForgeNative/Views/SettingsCenterView.swift` 接入 `.hosts`
- [x] 新增 `apps/macos-native/Tests/ClipForgeNativeTests/HostsServiceTests.swift`（212 行：含临时目录 FFI 端到端闭环），更新 `Batch2ParityTests.swift` / `OnboardAndGuardTests.swift`

## 3. 契约同步、验收与上线（协调者 + `verify-all-native.sh`）
- [x] 新增一键全栈门禁脚本 `apps/macos-native/scripts/verify-all-native.sh`
- [x] 更新 `apps/macos-native/scripts/verify-mcp-e2e.py`（**86 / 86 PASS**，38 工具 / 6 插件 / Hosts 隔离共管 / 审计日志验证）
- [x] 按 `arch-doc-sync` 同步 `docs/CONTRACT_SPEC.md`（真实 `nm -gU` **48 符号** 与 `tools/list` **38 工具**）
- [x] `bash apps/macos-native/scripts/verify-all-native.sh` **EXIT 0**（Rust 全绿 + C ABI `48` + MCP `86/86` + Swift **`215/215`** + 全文件 ≤ 500 行 + 旧库与 `/etc/hosts` 零篡改）
- [x] `swift build -c release && bash scripts/bundle-app.sh --install` 并重启 `/Applications/ClipForge.app`
- [x] 更新 `docs/PROPOSAL_ROADMAP.md` 与 `tasks.md`，提交并推送 `origin/feat/macos-native-v2`
