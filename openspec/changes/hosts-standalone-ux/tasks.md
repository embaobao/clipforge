# Tasks: 独立 SwitchHosts 级 Hosts 工作台与菜单栏直达（`hosts-standalone-ux`）

## 0. 方案设计（协调者）
- [x] 定位初版 5 大体验痛点（嵌套滚动、按键同步 C ABI、无分组、无自动生效、无独立窗口与菜单栏入口）
- [x] 创建 `proposal.md` 与 `tasks.md`

## 1. Rust 分组能力对齐（Worker 1 · `omp dsf4.1`）
- [x] `crates/clipforge-core/src/hosts.rs`（434 行）+ `hosts_groups.rs`（265 行）：`HostProfile` 增加 `group: Option<String>`，`list` 返回 `groups` 摘要并支持 `group` 过滤，`toggle` 支持按 `group` 整组开关并一次热应用
- [x] `crates/clipforge-core/src/mcp_registry.rs`（448 行）：更新 `clipforge.hosts.{list,upsert,toggle}` schema 描述与属性（保持 38 工具字典序）
- [x] `crates/clipforge-core/tests/hosts_and_mcp.rs`（412 行）：补充向后兼容、分组汇总、按组筛选、按组一键开关（FFI 与 MCP）隔离测试（**64 passed**）

## 2. 独立窗口 + 流畅编辑器 + 改完即生效 + 菜单栏直达（Worker 2 · `omp dsf4.1`）
- [x] 更新 `Services/HostsService.swift`（257 行）：对齐 `group` 字段、`HostsGroupSummary`、`toggleGroup(...)` 与可选分组过滤
- [x] 新增 `Views/HostsCodeEditor.swift`（328 行）：原生 `NSScrollView` + `NSTextView` 编辑器（语法着色、选区级 `⌘/` 注释、`⌘S`、`⌘F`、120Hz 滚动）
- [x] 新增 `Views/HostsManagerView.swift`（288 行）：SwitchHosts 式双栏工作台（可折叠分组 + 组级开关 + 人/MCP 角标 + 300ms 防抖自动校验/自动应用 + 窗口可见时轻量同步 `hosts.json` mtime）
- [x] 新增 `Windows/HostsWindowController.swift`（498 行）：独立可缩放窗口（记忆位置尺寸、单例复用）
- [x] 更新 `AppMain.swift`（331 行）：菜单栏新增「Hosts 管理…」与分组「Hosts 快捷切换」子菜单（`✓` 勾选、1 击热切换）
- [x] 瘦身 `Views/SettingsHostsSection.swift`（124 行）：清爽状态与授权卡片 + 一键打开独立窗口（移除嵌套滚动编辑器）
- [x] 更新 `Tests/ClipForgeNativeTests/HostsServiceTests.swift`（365 行）：补齐分组与整组开关 FFI 测试、选区注释测试

## 3. 协调者把关验收与交付
- [x] `bash apps/macos-native/scripts/verify-all-native.sh` **EXIT 0**（Rust `64 passed` + C ABI `48` + MCP `86/86` + Swift **`218/218`** + 全文件 ≤ 500 行 + 旧库与 `/etc/hosts` 零改动）
- [x] 打包部署 `/Applications/ClipForge.app`，复核签名与内存
- [x] 更新 `docs/PROPOSAL_ROADMAP.md` 与 `tasks.md`，提交并推送 `origin/feat/macos-native-v2`
