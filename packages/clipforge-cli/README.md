# @clipforge/cli

ClipForge 标准轻量 CLI 的项目级包装包。零 npm 运行时依赖，提供 `clipforge` 与 `clipforge-hosts` 两个 bin，真正执行逻辑在本机原生 Rust 可执行文件 `clipforge`（单源、冷启动 < 5ms），包内同时附带标准 Agent Skill。

## 接入方式

### 1. 本机一键安装 / 更新（推荐）

在 ClipForge 仓库执行：

```bash
bash scripts/install-cli.sh                 # cargo build --release 并安装 clipforge / clipforge-mcp 到 ~/.local/bin
bash scripts/install-cli.sh --install-skill # 同时同步 SKILL.md 到 ~/.agents/skills/clipforge-hosts
bash scripts/install-cli.sh --skip-build    # 跳过编译，仅安装已有 release 二进制
bash scripts/install-cli.sh --check         # 检查安装、PATH 与 clipforge version --json
```

如果提示目录不在 `PATH`，按输出追加一行 `export PATH="$HOME/.local/bin:$PATH"` 到 shell 配置。

### 2. 其他项目安装与更新（项目级依赖）

```bash
# 直接引用本地路径（版本随仓库更新，重新 install 即更新）
pnpm add -D file:/绝对路径/clipforge/packages/clipforge-cli
# 或使用可分发压缩包（先在 ClipForge 仓库生成 .tgz）
bash scripts/install-cli.sh --pack
pnpm add -D /绝对路径/clipforge/packages/clipforge-cli/dist/clipforge-cli-0.1.0.tgz
```

升级：重新执行 `pnpm add -D ...` 指向新路径 / 新 `.tgz` 即可。包装器按以下优先级解析原生二进制：

1. 环境变量 `CLIPFORGE_CLI_BIN`
2. 包内预置 `bin/clipforge-<platform>-<arch>`
3. `~/.local/bin/clipforge`
4. 仓库 `crates/clipforge-core/target/release/clipforge`
5. `PATH` 中非自身路径的 `clipforge`

找不到时以退出码 `127` 结束并打印安装提示。

### 3. Agent Skill 安装

```bash
bash scripts/install-cli.sh --install-skill
# 等价于把 .agents/skills/clipforge-hosts/SKILL.md 同步到 ~/.agents/skills/clipforge-hosts/SKILL.md
```

Skill 供 Claude Code / Codex / Cursor / Antigravity / omp 通用，说明何时使用、CLI 速查、`.clipforge/hosts.json`、安全红线与排障。

## 常用命令

```bash
clipforge hosts status --json
clipforge hosts list --group <name> --json
clipforge hosts upsert --group <name> --host 127.0.0.1 --domain api.local
clipforge hosts toggle --group <name>
clipforge hosts init-project --dir .clipforge --group <name>
clipforge hosts sync --file .clipforge/hosts.json --apply --json
clipforge hosts validate --json
clipforge hosts apply --dry-run --json
clipforge hosts backups --json
clipforge hosts rollback --backup <name> --json
clipforge-hosts list --json            # 别名：自动前置 hosts
clipforge tool <mcpToolName> --args '<json>' --json
clipforge version --json
```

退出码约定：`0` 成功、`1` 校验/业务失败、`2` 参数错误。

## 项目级声明式 Hosts

```json
{
  "scripts": {
    "hosts:sync": "clipforge hosts sync --file .clipforge/hosts.json --apply",
    "hosts:dry": "clipforge hosts sync --file .clipforge/hosts.json --dry-run --json"
  }
}
```

`.clipforge/hosts.json` 示例与完整字段见 `skills/clipforge-hosts/SKILL.md`。请始终通过 CLI 修改托管区块，绝不手改 `/etc/hosts`；失败时用 `hosts backups` / `hosts rollback` 恢复。

## 许可

MIT
