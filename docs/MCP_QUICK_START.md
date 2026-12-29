# ClipForge MCP 快速接入

ClipForge v2 的 MCP 服务是独立的 stdio JSON-RPC 2.0 进程 `clipforge-mcp`，与原生壳、FFI、轻量 CLI（`clipforge`）共用**同一份**按名排序的 `tool_specs()` 注册表（`crates/clipforge-core/src/mcp_registry.rs`），不存在第二份工具定义。当前 **38 个工具**，命名空间为 `clipf.*`（剪贴板）与 `clipforge.*`（配置 / 网关 / 插件 / 模板 / 分组 / **Hosts** / 技能 / 翻译 / 日志 / 校验），不保留任何旧别名。

> 旧版 Tauri 壳的 `/Applications/ClipForge.app/Contents/MacOS/clipforge --mcp` 与 `clipf.analyze` / `clipf.export` / `clipf.import` **已退役**，请勿再使用。

## 启动方式

```bash
# 二进制（先 cargo build --release）
crates/clipforge-core/target/release/clipforge-mcp

# 指定配置文件（推荐；clips.db 与之同目录）
clipforge-mcp --config /path/to/ClipForgeNative/app-config.json
```

服务端逐行读 stdin、逐行写 stdout 并 flush，无后台线程、无网络监听。支持 `initialize` / `notifications/initialized` / `ping` / `tools/list` / `tools/call`。

### 路径隔离（4 个环境变量）

| 变量 | 缺省 | 用途 |
| --- | --- | --- |
| `CLIPFORGE_NATIVE_CONFIG` | `~/Library/Application Support/ClipForgeNative/app-config.json` | 统一配置单源（也可用 `--config`） |
| `CLIPFORGE_NATIVE_DB` | 与配置同目录的 `clips.db` | 剪贴板 SQLite（FTS5） |
| `CLIPFORGE_NATIVE_LOG_DIR` | `…/ClipForgeNative/logs` | 审计日志 `events.jsonl`（10 MB × 3 轮转） |
| `CLIPFORGE_NATIVE_TRANSLATE_DB` | `…/ClipForgeNative/translate_cache.db` | 翻译缓存 |

把 4 个变量全部指向临时目录并把 `HOME` 指向临时 HOME，即可完全隔离地跑一个 MCP 实例而不触碰生产数据——这正是 `apps/macos-native/scripts/verify-mcp-e2e.py` 的做法。老库 `ClipForge/clipforge.sqlite` 的只读迁移只由 Swift 宿主的 `init_and_import` 触发，MCP 进程内没有这条调用路径。

## MCP Client 配置

```json
{
  "mcpServers": {
    "clipforge": {
      "command": "/absolute/path/to/crates/clipforge-core/target/release/clipforge-mcp",
      "args": ["--config", "/Users/you/Library/Application Support/ClipForgeNative/app-config.json"]
    }
  }
}
```

用绝对路径，避免 Agent 工作目录变化导致找不到二进制。

## 调用约定

- 先 `tools/list` 取 schema，不要硬猜参数名；全部 `inputSchema` 为 `object` 且 `additionalProperties: true`。
- `tools/call` 的 `params.arguments` 必须是 JSON 对象。
- **成功**：`result.isError` 缺省/false，`content[0].text` 是 JSON 字符串，解析后顶层带 `ok: true`。
- **失败**：`result.isError: true`，`content[0].text` 解析后为 `{ "ok": false, "error": "<中文或英文原因>" }`。
- 协议级错误走 JSON-RPC `error`：`-32601` 未知方法、`-32602` 缺工具名 / `arguments` 非对象、`-32700` JSON 解析失败。
- **业务上「拒绝但非异常」也返回 `ok: true`**，用字段表达：如 `clipf.delete` 命中收藏返回 `{ ok: true, deleted: false, reason: "收藏条目受保护" }`，Agent 应读 `deleted` 而不是只看 `ok`。

## 推荐给 Agent 的系统描述

```text
You have access to the ClipForge MCP server named "clipforge".
Use it for clipboard history and local configuration management.

Rules:
- Discover tools with tools/list before first use; there are exactly 38.
- Clipboard data lives under clipf.*; configuration under clipforge.*.
- Prefer clipf.list limit=9 to inspect recent items.
- Use clipf.get id=<clip_id> before operating on a specific item when content matters.
- Use clipf.copy id=<clip_id> to read text/html/rtf/filePaths for write-back (increments copyCount).
- Use clipf.capture content=<text> to save new content (dedupes by content hash).
- On success parse content[0].text as JSON and read the fields you need, not just ok.
- On isError read content[0].text.error and correct the arguments.
- clipf.delete returns ok:true with deleted:false for favorites — respect it.
```

## 最小验证

```json
{"jsonrpc":"2.0","id":1,"method":"tools/list"}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"clipf.list","arguments":{"limit":9}}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"clipf.get","arguments":{"id":"<上一步 id>"}}}
```

一键端到端自检（隔离 HOME，38 工具全闭环，生产库与 `/etc/hosts` 零改动）：

```bash
python3 apps/macos-native/scripts/verify-mcp-e2e.py
```

## 38 个工具速查

### 剪贴板 `clipf.*`（8）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipf.list` | `limit?` `offset?` `favoriteOnly?` `tag?` | 最近条目 → `{ok,total,clips[]}` |
| `clipf.search` | **`query`** `tag?` `priorityFavorite?` `limit?` `offset?` | FTS5 检索，当前分组优先 |
| `clipf.get` | **`id`** | 完整条目 → `{ok,clip}`；已删 / 不存在报 `clip not found` |
| `clipf.capture` | **`content`** `kind?` `title?` `appName?` `tags?` `url?` `note?` `html?` `rtf?` `filePaths?` `imageFile?` | 按内容哈希去重 → `{ok,clip,inserted}` |
| `clipf.update` | **`id`** `content?` `favorite?` `tags?` `note?` | 更新正文 / 收藏 / 标签 / 备注 |
| `clipf.delete` | **`id`** | 软删至回收站；收藏受保护 `deleted:false` |
| `clipf.copy` | **`id`** | 读取回贴内容并 `copyCount+1` → `{ok,clip,content,html,rtf,filePaths,copyCount}` |
| `clipf.merge` | **`ids[]`** `separator?`（默认 `\n`） | 合并拼接为新条目 |

### 配置 `clipforge.config.*`（2）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.config.get` | — | `{ok,config,presets[]}` |
| `clipforge.config.patch` | **`patch`**（object） | 仅接受顶层 patchable 字段；`version` / `revision` / `warning` 被忽略；每次落盘 `revision` 单调 +1 |

### 网关 `clipforge.gateways.*`（3）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.gateways.list` | — | `{ok,gateways[]}`，不含密钥 |
| `clipforge.gateways.upsert` | **`gateway`**：`id` `name` `model` `url` `isDefault` `requiresKey` | 未知字段（如 `apiKey`）被 serde 丢弃，绝不落盘 |
| `clipforge.gateways.set_default` | **`id`** | 须为已存在网关，否则 `gateway not found` |

### 插件 / 技能 `clipforge.plugins.*` · `clipforge.skills.*`（5）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.plugins.list` | — | 已安装 Skill 插件记录 |
| `clipforge.plugins.toggle` | **`id`** `enabled?` | 省略 `enabled` 时取反 |
| `clipforge.plugins.doctor` | — | 6 大能力域体检：启用态、权限提示、`configuredGateways`、`mcpToolTotal` |
| `clipforge.skills.scan` | `extraRoots?[]` | 扫描 `~/.agents/skills` `~/.claude/skills` `~/.codex/skills` `~/.gemini/config/skills`（深度 ≤2） |
| `clipforge.skills.install_as_templates` | `skillIds?[]` `extraRoots?[]` | 安装为 `skill:<slug>` 预设 + 插件记录；`skillIds` 为空时安装全部 |

### 模板 / 分组 `clipforge.presets.*` · `clipforge.groups.*`（6）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.presets.list` | — | 内置 9 个 + 自定义合并后的列表 |
| `clipforge.presets.upsert` | **`preset`**：`id` `label` `description` `kind` `systemPrompt` `supportsCustomInstruction` | 三项非空校验 |
| `clipforge.presets.delete` | **`presetId`** | 自定义直接删；内置则加入 `disabledPresetIds` |
| `clipforge.groups.list` | — | 内容分组 |
| `clipforge.groups.upsert` | **`group`**：`id` `name` `rule` | `id` / `name` 非空 |
| `clipforge.groups.delete` | **`id`** | 不存在报 `group not found` |

### 协议 / 日志 / 其它 `clipforge.*`（7）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.onboard.apply` | `defaultChannel?` `oneClickTemplate?` `autoCopyResult?` `redactBeforeSend?` `groups?[]` `gateways?[]` `plugins?[]` | 单次原子写入并置 `onboarded=true` |
| `clipforge.optimize.preview` | **`content`** `presetId?`（默认 `structured`）`customInstruction?` `maxChars?` | 组装 `system` / `userPrompt`，含 `truncated` |
| `clipforge.output.validate` | **`output`** `original?` `expectRedacted?` | 空 / 报错载荷 / 密钥回泄 → `block`；占位符丢失 / 截断 → `warn` |
| `clipforge.logs.recent` | `limit?`（≤1000）`plugin?` `logDir?` | 倒序审计日志 + p50/p95 统计 |
| `clipforge.llm.local_gateways` | — | 内置 Ollama `:11434` / LM Studio `:1234` / Magpie `:3425` |
| `clipforge.translate.prepare` | **`text`** `policy?` `targetLang?` `model?` `translateCodeComments?` `cacheTtlDays?` `dbPath?` `useCache?` | 策略判定 → 遮罩 → `<source_text>` 包裹 → 缓存键；跳过时 `skip:true` + `skipReason` |
| `clipforge.translate.cache_lookup` | `key?` 或 `text`+`model`+`targetLang` `ttlDays?` `dbPath?` | `{ok,key,hit,result}` |

### Hosts 共管 `clipforge.hosts.*`（7）

| 工具 | 入参 | 说明 |
| --- | --- | --- |
| `clipforge.hosts.list` | `group?` `storePath?` `targetPath?` `backupDir?` | 返回 `profiles`、`groups` 分组摘要、系统 hosts、托管区块与可写授权状态 |
| `clipforge.hosts.upsert` | **`profile`**（`id` `title` `group?` `enabled?` `content` `remoteUrl?`）`apply?` | 新增/编辑方案（未传 `group` 保留原组），可选立即热应用 |
| `clipforge.hosts.toggle` | `id` 或 `group` `enabled?` `apply?` | 开关单方案或整组方案（省略 `enabled` 自动反向），`apply:true` 单次合并备份热应用 |
| `clipforge.hosts.delete` | **`id`** `apply?` | 删除方案 |
| `clipforge.hosts.apply` | `previewOnly?` | 合并启用方案写入托管区块（`START/END`），自动备份与审计 |
| `clipforge.hosts.backups` | — | 按时间倒序列出自动快照（最多 50 份） |
| `clipforge.hosts.rollback` | **`backupId`** | 回滚前先做安全备份，再恢复指定快照 |

完整契约与 C ABI（48 符号）见 [`docs/CONTRACT_SPEC.md`](CONTRACT_SPEC.md)。

## 端到端自检状态

`verify-mcp-e2e.py` 实测 **86 / 86** 全部通过（38 工具 / 6 插件 / Hosts 隔离共管与审计日志校验）。

## 规划中：插件工具面（`powerpack.*` / `plugin.*`，未实施）

以下命名空间随 [agent-plugin-runtime](../openspec/changes/agent-plugin-runtime/proposal.md) 提案落地，当前**尚不存在于 `tools/list`**，Agent 不应调用：

- `powerpack.*`：宿主固有工具——插件脚手架/校验/打包/安装/卸载/列举/日志/配置/自检。`install` 与 `config.set` 需用户逐次确认。
- `plugin.<包名>.<工具名>`：已安装插件注册的动态工具，`tools/list` 聚合时带 `source: "plugin:<id>"` 来源标记。

错误面：插件桥错误用 `PLUGIN_<域>_<原因>` 稳定前缀。完整契约见提案 [docs/API_REFERENCE.md](../openspec/changes/agent-plugin-runtime/docs/API_REFERENCE.md)。
