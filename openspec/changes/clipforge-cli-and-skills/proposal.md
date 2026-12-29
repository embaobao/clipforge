# Proposal: 标准轻量 CLI、项目级依赖包与 Agent Skills（`clipforge-cli-and-skills`）

## 背景与目标

用户诉求：希望在不依赖桌面 UI 弹窗或重型 MCP 挂载的前提下，直接提供**标准轻量 CLI** 和 **Agent Skill（`SKILL.md`）**，并且能够**作为项目级依赖安装、版本化维护与快速更新**（例如克隆项目后一条命令同步该项目所需的 Hosts 分组与配置）。

## 架构设计（单源零重复，零新第三方依赖）

### 1. 纯 Rust 轻量 CLI（`clipforge`）
- 入口：`crates/clipforge-core/src/bin/clipforge.rs`（复用 `crates/clipforge-core` 单源逻辑，零 Node/Python 运行时，冷启 < 5ms）。
- 统一约定：支持 `--json`（干净 JSON 输出到 stdout，人类可读模式友好排版）与标准退出码（`0` 成功、`1` 校验/业务失败、`2` 参数错误）。
- 核心子命令：
  - `hosts`：`status` / `list [--group]` / `upsert` / `toggle (--id | --group)` / `delete` / `preview` / `apply [--dry-run]` / `validate` / `backups` / `rollback`
  - **项目级声明式同步**：`hosts sync --file <path> [--group <name>] [--apply] [--dry-run] [--json]`（支持 `.clipforge/hosts.json` 或纯 `.hosts` 文件，幂等写入共享 `hosts.json`，与独立 Hosts 窗口和菜单栏实时同源！）
  - **项目初始化**：`hosts init-project [--dir .clipforge] [--group <name>]`（生成 `.clipforge/hosts.json` 模板与说明）
  - **通用 MCP 工具直调**：`tool <mcpToolName> [--args '<json>'] [--json]`（直接调用全部 **38 个**单源 MCP 工具，零重复实现）
  - **高频快捷命令**：`clips {list,search,capture}`、`plugins doctor`、`config {get,patch}`、`version`
- 支持路径隔离参数（`--store` / `--target` / `--backup-dir` / `--log-dir` / `--config` / `--db` / `--actor`），默认 `actor=cli`。

### 2. 项目级依赖包（`packages/clipforge-cli/`）
- `@clipforge/cli`（零 npm 运行时依赖）：提供 `clipforge` / `clipforge-hosts` bin 入口，按优先级解析本地二进制（`CLIPFORGE_CLI_BIN` → 包内预置 → `~/.local/bin/clipforge` → 仓库 release → `PATH`）。
- 支持任意项目通过 `pnpm add -D <path-or-tgz>` / `npm` 接入，并在项目 `package.json` 中固化 `"hosts:sync": "clipforge hosts sync --apply"`。
- 包内随附 `skills/clipforge-hosts/SKILL.md`，升级包即同步更新 Skill 文档。

### 3. 标准 Agent Skill 与一键安装更新脚本
- `.agents/skills/clipforge-hosts/SKILL.md`：符合通用 Agent Skill 规范（Claude Code / Codex / Cursor / Antigravity / omp 通用），精炼描述 CLI 命令、项目级 `.clipforge/hosts.json`、安全边界（托管区块/校验/备份回滚）与常见故障排查。
- `scripts/install-cli.sh`：一键编译并安装/更新 `~/.local/bin/clipforge` 与 `clipforge-mcp`，支持 `--install-skill`、`--pack`（打出可分发 `.tgz` 供其他项目安装）、`--check`（校验版本与 PATH）。

## 非目标
- 不新增 C ABI 符号（保持 **48**）或新增 MCP 工具（保持 **38**）。
- 不修改真实 `/etc/hosts` 或 `clipforge.sqlite`（全部测试隔离在临时目录）。
- 不引入任何新的 Rust 或 npm 第三方依赖。
