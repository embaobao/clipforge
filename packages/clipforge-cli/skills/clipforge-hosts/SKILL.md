---
name: clipforge-hosts
description: 使用 ClipForge 轻量 CLI 管理 macOS /etc/hosts 托管区块与项目级域声明（分组开关、校验、备份回滚、`.clipforge/hosts.json` 同步），或直调 ClipForge MCP 工具时使用。严禁绕过 CLI 直接改 /etc/hosts。
---

# ClipForge Hosts CLI 与项目级同步（clipforge-hosts）

## 何时使用

- 需要查看、添加、切换分组或删除本机 `/etc/hosts` 托管条目（开发域名、本地服务切换）。
- 克隆项目后需要一条命令同步该项目声明的 hosts 分组（`.clipforge/hosts.json`）。
- 需要在改动前校验、改动后回滚，或查看/恢复备份。
- 需要以命令行方式调用 ClipForge 已注册的 MCP 工具（`clipforge tool <mcpName>`）。
- 面板/UI 不便操作时，用 CLI 完成同一套单源逻辑（无需挂载 MCP）。

## 首选：轻量 CLI 速查

> 若找不到 `clipforge`：在 ClipForge 仓库运行 `bash scripts/install-cli.sh`（默认装到 `~/.local/bin`）。
> 所有命令均支持 `--json`（干净 JSON 输出到 stdout）；退出码：`0` 成功、`1` 校验/业务失败、`2` 参数错误。

```bash
# 状态与列表
clipforge hosts status --json
clipforge hosts list --group <name> --json
clipforge hosts list --json

# 增改 / 开关 / 删除
clipforge hosts upsert --group <name> --host 127.0.0.1 --domain api.local --json
clipforge hosts toggle --id <id>        # 或 --group <name>
clipforge hosts delete --id <id>

# 预览 / 校验 / 应用（apply 支持 --dry-run）
clipforge hosts preview --json
clipforge hosts validate --json
clipforge hosts apply --dry-run --json
clipforge hosts apply --json

# 备份与回滚
clipforge hosts backups --json
clipforge hosts rollback --backup <name> --json

# 项目级声明式同步与初始化
clipforge hosts init-project --dir .clipforge --group <name>
clipforge hosts sync --file .clipforge/hosts.json --apply --json
clipforge hosts sync --file .clipforge/hosts.hosts --apply --json

# 别名（等价于 clipforge hosts ...）
clipforge-hosts list --json
clipforge-hosts toggle --group <name>

# 通用 MCP 工具直调 & 快捷命令
clipforge tool <mcpToolName> --args '<json>' --json
clipforge clips list --json
clipforge clips search <关键词> --json
clipforge plugins doctor --json
clipforge config get --json
clipforge version --json
```

- 路径隔离参数（测试/脚本用，绝不污染真实环境）：`--store`、`--target`、`--backup-dir`、`--log-dir`、`--config`、`--db`、`--actor`（默认 `cli`）。

## 项目级声明式配置（`.clipforge/hosts.json`）

```json
{
  "groups": {
    "myapp": {
      "enabled": true,
      "entries": [
        { "ip": "127.0.0.1", "domain": "api.myapp.local" },
        { "ip": "127.0.0.1", "domain": "web.myapp.local", "comment": "本地前端" }
      ]
    }
  }
}
```

在项目 `package.json` 中固化同步命令，克隆后一键生效：

```json
{
  "scripts": {
    "hosts:sync": "clipforge hosts sync --file .clipforge/hosts.json --apply",
    "hosts:dry": "clipforge hosts sync --file .clipforge/hosts.json --dry-run --json"
  }
}
```

- `sync` 幂等写入共享 `hosts.json`，与独立 Hosts 窗口、菜单栏实时同源。
- 先跑 `--dry-run` 预览，再 `--apply`；失败时依据退出码与备份记录用 `hosts rollback` 恢复。

## 安全红线

1. **绝不**直接 `sudo tee /etc/hosts`、`echo >> /etc/hosts` 或编辑托管区块之外的任何内容。
2. **只**通过 `clipforge hosts ...`（或 ClipForge 菜单栏 → Hosts 管理）读写 hosts；所有写入须在写前通过 `validate`。
3. 修改前保留备份，失败先看退出码与错误信息，不要重复盲目重试；需要恢复时用 `hosts backups` 查名再 `rollback`。
4. 自动化测试必须使用临时 `--store` / `--target` / `--backup-dir`，不得触碰真实 `/etc/hosts` 与生产数据目录。

## 排障

- **提示无写入权限**：引导用户在 **ClipForge 菜单栏图标 → Hosts 管理** 完成一次系统授权（或按提示授权），再重新执行命令；不要用 `sudo` 绕过。
- **找不到 `clipforge` 命令**：在 ClipForge 仓库运行 `bash scripts/install-cli.sh`（可选 `--install-skill`、`--pack`、`--check`），并确认 `~/.local/bin` 在 `PATH` 中；也可临时设置 `CLIPFORGE_CLI_BIN=/path/to/clipforge`。
- **校验失败 / 退出码 1**：查看 `--json` 输出中的错误字段，修正 `.clipforge/hosts.json` 后重跑 `validate`；退出码 `2` 表示参数错误，用 `--help` 核对用法。
- **其他项目接入**：`pnpm add -D file:/绝对路径/packages/clipforge-cli` 或安装 `.tgz`（`bash scripts/install-cli.sh --pack` 生成），升级只需重新安装新版本包。
