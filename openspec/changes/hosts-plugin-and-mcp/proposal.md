# Proposal: 集成 SwitchHosts 式 Hosts 管理插件与 Agent MCP 共管（`hosts-plugin-and-mcp`）

## 背景与目标

用户诉求：参考 `https://github.com/oldj/switchHosts`，不想再单独维护一个 Hosts 管理软件，希望将 **Hosts 编辑、热更新（DNS 刷新）、一次授权免密修改、Agent MCP 共管** 以最简洁的交互合入 ClipForge（按 `new-plugin` + `arch-doc-sync` 规范作为独立可插拔能力域落地）。

## 核心设计（极简、安全、人机共管）

### 1. Rust 单源内核（`crates/clipforge-core/src/hosts.rs`）
- **配置与备份存储**（与 `clipforge.sqlite` 完全隔离）：
  - 方案库：`~/Library/Application Support/ClipForgeNative/hosts.json`
  - 自动快照：`~/Library/Application Support/ClipForgeNative/hosts-backups/<ts>.hosts`（每次写入前自动备份，保留最近 50 份，支持一键回滚）
- **托管区块隔离（绝对不破坏系统原生 hosts）**：
  - 所有启用的方案仅合入 `# --- ClipForge Hosts START ---` 与 `# --- ClipForge Hosts END ---` 标记之间；
  - 标记外系统内容逐字节原样保留；若发现孤立/损坏标记，直接 fail-closed 拒绝写入。
- **写入前强校验**：
  - 拒绝 `\0`、控制字符（除 `\n`/`\t`）、非法 IP / 非法域名语法行；
  - 针对覆盖 `localhost` 与跨方案重复域名产出非阻断告警。
- **原子写入与审计**：
  - 计算变更行数（`added`/`removed`）并记录 `audit_log`（`plugin: "hosts"`，`actor: "human" | "mcp"`）。
- **单源 C ABI**：`clipforge_core_hosts_dispatch(req_json)`（仅新增 1 个 C 符号 `47 → 48`，覆盖 `status/list/upsert/toggle/delete/preview/apply/backups/rollback/validate`）。

### 2. Plugin Hub & MCP 共管工具（`31 → 38`）
- 在 `plugin_hub.rs` 注册第 6 个能力域 `hosts-plugin`（`kind: "hosts"`）。
- 在 `mcp_hosts_tools.rs` + `mcp_registry.rs` 注册 7 个按字典序排序的单源工具：
  1. `clipforge.hosts.apply`（合并启用方案写入 `/etc/hosts`，支持 `previewOnly: true`）
  2. `clipforge.hosts.backups`（列出回滚快照）
  3. `clipforge.hosts.delete`（删除方案）
  4. `clipforge.hosts.list`（列出方案、托管区块预览与授权状态）
  5. `clipforge.hosts.rollback`（从快照一键恢复）
  6. `clipforge.hosts.toggle`（启停方案并可选立即热应用）
  7. `clipforge.hosts.upsert`（新增/编辑本地或远程方案并可选立即热应用）
- 人类 UI 与外部 Agent（`clipforge-mcp`）共享同一份 `hosts.json`、校验器、快照目录和审计日志，真正实现「人机共管」。

### 3. macOS 一次授权免密热切换（SwitchHosts 风格 + 可一键撤销）
- `HostsAuthService.swift`：
  - 状态检测：`isWritableFile("/etc/hosts")` + 文件属主（0ms 无弹窗）。
  - **一次授权**：通过单次 `osascript ... with administrator privileges` 执行 `chown <uid>:wheel /etc/hosts && chmod 644 /etc/hosts`（适配自签 `"ClipForge Dev"` 构建，无需后台 root 守护进程；授权后 UI 开关与 `clipforge-mcp` 全部 0ms 免密写入）。
  - **安全透明**：界面明确提示授权含义，并提供一键 **「撤销授权（恢复 root:wheel 644）」** 按钮。
  - **热更新**：每次写入后自动执行 `/usr/bin/dscacheutil -flushcache`（免 sudo）。

### 4. 极简设置页交互（不污染主剪贴板面板）
- 将 `PrefsGroup` / `PrefsTab` 从 `DomainModels.swift`（499 行）无损拆出至 `Models/PrefsTab.swift`，新增 `PrefsTab.hosts`（「Hosts 管理」）。
- 新增 `Views/SettingsHostsSection.swift`（参考 SwitchHosts 左右双栏）：
  - 顶部状态条：授权徽章（「已免密授权」/「需一次授权」）+「一次授权」/「撤销授权」+「刷新 DNS」+「历史回滚 ▾」
  - 左侧：只读「系统 hosts」+ 方案列表（开关即热生效、新建 `+`、删除、`人`/`Agent` 最近修改标记）
  - 右侧：名称、远程 URL 拉取（可选）、等宽编辑器（`⌘/` 注释切换 + 实时校验提示）、保存并应用、变更行数反馈。

## 非目标
- 不在主剪贴板热路径添加 Hosts 面板（保持剪贴板第一优先级）。
- 不修改系统 `/etc/hosts` 进行自动化测试（全部单测均在临时目录隔离验证）。
- 不修改 `~/Library/Application Support/ClipForge/clipforge.sqlite`（只读历史库）。
