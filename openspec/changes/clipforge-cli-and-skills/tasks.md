# Tasks: 标准轻量 CLI、项目级依赖包与 Agent Skills（`clipforge-cli-and-skills`）

## 0. 方案设计（协调者）
- [x] 盘点 `crates/clipforge-core/Cargo.toml`、`src/bin/clipforge_mcp.rs`、`.agents/skills/` 与 `~/.local/bin/`
- [x] 创建 `proposal.md` 与 `tasks.md`

## 1. 纯 Rust `clipforge` CLI（Worker 1 · `omp dsf4.1`）
- [x] 更新 `crates/clipforge-core/Cargo.toml`：新增 `[[bin]] name = "clipforge"`（零新依赖）
- [x] 新增 `crates/clipforge-core/src/bin/clipforge.rs`（471 行）与 `clipforge_helpers.rs`（296 行）：完整支持 `hosts`（含 `sync` / `init-project`）、`tool`、`clips`、`plugins doctor`、`config`、`version` 与 `--json` / 退出码
- [x] 新增 `crates/clipforge-core/tests/cli_e2e.rs`（410 行）：临时目录全链路验证（修正 1 处未传 `--apply` 的 `Null` 断言后 **`4/4 PASS`**）

## 2. 项目级依赖包 + Agent Skill + 安装更新脚本（Worker 2 · `omp dsf4.1`）
- [x] 新增 `packages/clipforge-cli/package.json`（31 行，零依赖 `@clipforge/cli`）
- [x] 新增 `packages/clipforge-cli/bin/clipforge.js`（104 行，零依赖启动器 + `clipforge-hosts` 别名自动前置）
- [x] 新增 `packages/clipforge-cli/README.md`（84 行）
- [x] 新增 `.agents/skills/clipforge-hosts/SKILL.md` 与 `packages/clipforge-cli/skills/clipforge-hosts/SKILL.md`（104 行，逐字节同源）
- [x] 新增 `scripts/install-cli.sh`（143 行，一键安装 `~/.local/bin/{clipforge,clipforge-mcp}`、`--install-skill`、`--pack`、`--check`）

## 3. 协调者验收与交付
- [x] `bash scripts/install-cli.sh --install-skill --pack && bash scripts/install-cli.sh --check` 安装并验证 `clipforge`（**3.4M**）/ `clipforge-mcp`（**3.3M**）/ `SKILL.md` / `clipforge-cli-0.1.0.tgz`（**5.2K**）
- [x] 实测 `clipforge version --json`、`node packages/clipforge-cli/bin/clipforge.js version --json`、`clipforge hosts status --json`（`/etc/hosts` `writable: true`）
- [x] Rust 全套测试与 `verify-mcp-e2e.py` 全绿
- [x] 更新 `docs/PROPOSAL_ROADMAP.md` 与 `tasks.md`，提交并推送 `origin/feat/macos-native-v2`
