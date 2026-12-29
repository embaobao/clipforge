#!/usr/bin/env python3
"""ClipForge MCP 端到端自检：在完全隔离的临时 HOME 中实测 38 个单源工具的 Agent 管理闭环（含 Hosts 隔离共管）。

隔离方式：子进程 `HOME` 指向临时目录，并显式设置 Rust 核心读取的全部 4 个路径环境变量
（`CLIPFORGE_NATIVE_CONFIG` / `_DB` / `_LOG_DIR` / `_TRANSLATE_DB`），既不读也不写真实的
`~/Library/Application Support/ClipForgeNative/` 与老版 `ClipForge/`。老库只读迁移只由 Swift 宿主的
`init_and_import` 触发，`clipforge-mcp` 进程内不存在该调用路径。

用法（先 `cargo build --release`）：
    python3 apps/macos-native/scripts/verify-mcp-e2e.py [--bin <clipforge-mcp>] [--keep]

退出码：全部通过 0；任一断言失败 1；二进制缺失 / 无法启动 2。
"""

import argparse
import hashlib
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
DEFAULT_BIN = REPO_ROOT / "crates" / "clipforge-core" / "target" / "release" / "clipforge-mcp"

# 与 docs/CONTRACT_SPEC.md §3 及 tests/{platform_pipeline_and_logs,onboard_mcp_guard,store_parity_and_mcp}.rs 的 38 断言同源。
EXPECTED_TOOLS = sorted([
    "clipf.capture", "clipf.copy", "clipf.delete", "clipf.get", "clipf.list", "clipf.merge",
    "clipf.search", "clipf.update",
    "clipforge.config.get", "clipforge.config.patch",
    "clipforge.gateways.list", "clipforge.gateways.set_default", "clipforge.gateways.upsert",
    "clipforge.groups.delete", "clipforge.groups.list", "clipforge.groups.upsert",
    "clipforge.hosts.apply", "clipforge.hosts.backups", "clipforge.hosts.delete",
    "clipforge.hosts.list", "clipforge.hosts.rollback", "clipforge.hosts.toggle",
    "clipforge.hosts.upsert",
    "clipforge.llm.local_gateways", "clipforge.logs.recent", "clipforge.onboard.apply",
    "clipforge.optimize.preview", "clipforge.output.validate",
    "clipforge.plugins.doctor", "clipforge.plugins.list", "clipforge.plugins.toggle",
    "clipforge.presets.delete", "clipforge.presets.list", "clipforge.presets.upsert",
    "clipforge.skills.install_as_templates", "clipforge.skills.scan",
    "clipforge.translate.cache_lookup", "clipforge.translate.prepare",
])

# 生产数据文件：只做只读 stat + sha256 对账，绝不打开写句柄；不存在时记为 None。
PROD_FILES = [
    Path("~/Library/Application Support/ClipForgeNative/clips.db").expanduser(),
    Path("~/Library/Application Support/ClipForgeNative/app-config.json").expanduser(),
    Path("~/Library/Application Support/ClipForge/clipforge.sqlite").expanduser(),
]

# 相对临时 HOME 的路径；同时作为 --config 目录（clips.db 与 app-config.json 同目录）。
ISOLATED_PATHS = {
    "CLIPFORGE_NATIVE_CONFIG": "ClipForgeNative/app-config.json",
    "CLIPFORGE_NATIVE_DB": "ClipForgeNative/clips.db",
    "CLIPFORGE_NATIVE_LOG_DIR": "ClipForgeNative/logs",
    "CLIPFORGE_NATIVE_TRANSLATE_DB": "ClipForgeNative/translate_cache.db",
}


def _dumps(value, limit=300):
    return json.dumps(value, ensure_ascii=False)[:limit]


class Check:
    """一条具名断言；失败时保留工具名、入参与返回体供排障。"""

    def __init__(self, label, tool=None, args=None):
        self.label, self.tool, self.args = label, tool, args
        self.response = None
        self.error = None


class Client:
    """逐行 JSON-RPC 2.0 stdio 客户端；每次请求校验 id 并返回完整响应。"""

    def __init__(self, proc):
        self.proc = proc
        self.next_id = 0
        self._buffer = bytearray()

    def request(self, method, params=None, timeout=20.0):
        self.next_id += 1
        rid = self.next_id
        payload = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            payload["params"] = params
        self.proc.stdin.write(json.dumps(payload, ensure_ascii=False) + "\n")
        self.proc.stdin.flush()
        deadline = time.monotonic() + timeout
        while True:
            response = json.loads(self._read_line(deadline))
            if response.get("id") == rid:
                return response

    def notify(self, method):
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method}) + "\n")
        self.proc.stdin.flush()

    def call(self, tool, arguments, timeout=20.0):
        """调用工具，返回 `(ok, text_json 或 None, raw_response)`；isError / JSON-RPC error 均视为失败。"""
        raw = self.request("tools/call", {"name": tool, "arguments": arguments}, timeout)
        result = raw.get("result")
        if raw.get("error") is not None:
            return False, None, raw
        if not isinstance(result, dict) or result.get("isError") is True:
            return False, _unwrap_text(result), raw
        return True, _unwrap_text(result), raw

    def _read_line(self, deadline):
        """带超时的逐行读取：select 轮询 + 按 `\\n` 切分，避免 readline 在超时后残留半行。"""
        while True:
            index = self._buffer.find(b"\n")
            if index >= 0:
                line = self._buffer[:index]
                del self._buffer[: index + 1]
                return line.decode("utf-8")
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("等待 clipforge-mcp 响应超时")
            ready, _, _ = select.select([self.proc.stdout], [], [], min(remaining, 1.0))
            if not ready:
                continue
            chunk = os.read(self.proc.stdout.fileno(), 65536)
            if not chunk:
                raise EOFError("clipforge-mcp 提前退出（stdout 关闭）")
            self._buffer.extend(chunk)


def _unwrap_text(result):
    content = (result or {}).get("content") if isinstance(result, dict) else None
    if content and isinstance(content[0], dict):
        try:
            return json.loads(content[0].get("text", "null"))
        except (TypeError, ValueError):
            return None
    return None


def _snapshot(paths):
    """只读快照：size / mtime_ns / sha256；文件缺失记 None。"""
    snapshot = {}
    for path in paths:
        try:
            stat = path.stat()
            digest = hashlib.sha256()
            with path.open("rb") as handle:
                for block in iter(lambda: handle.read(1 << 20), b""):
                    digest.update(block)
            snapshot[path] = (stat.st_size, stat.st_mtime_ns, digest.hexdigest())
        except FileNotFoundError:
            snapshot[path] = None
    return snapshot


def _trash(path):
    """把临时目录移入 ~/.Trash（可恢复），而非 rm -rf。"""
    trash = Path.home() / ".Trash"
    trash.mkdir(exist_ok=True)
    target = trash / f"{path.name}-{time.strftime('%Y%m%d-%H%M%S')}"
    shutil.move(str(path), str(target))
    return target


class Runner:
    """记录每条断言：`ok()` 期望工具成功且谓词成立，`fail()` 期望工具报错。"""

    def __init__(self, client):
        self.client = client
        self.checks = []

    def expect(self, label, condition, detail="", tool=None, args=None, response=None):
        record = Check(label, tool, args)
        record.response = response
        if not condition:
            record.error = detail or "断言不成立"
        self.checks.append(record)
        return record

    def ok(self, label, tool, arguments, predicate=None, timeout=20.0):
        """期望成功；`predicate(data)` 为假时记失败。返回 `(check, data)`。"""
        try:
            succeeded, data, raw = self.client.call(tool, arguments, timeout)
        except (TimeoutError, EOFError, OSError, ValueError) as error:
            record = self.expect(label, False, f"{type(error).__name__}: {error}", tool, arguments)
            return record, None
        if not succeeded:
            return self.expect(label, False, "工具返回 isError / JSON-RPC error", tool, arguments, raw), data
        if not isinstance(data, dict) or data.get("ok") is not True:
            return self.expect(label, False, f"返回体缺少 ok:true（实际 {_dumps(data, 200)}）", tool, arguments, raw), data
        if predicate is None:
            return self.expect(label, True, tool=tool, args=args, response=raw), data
        try:
            passed = bool(predicate(data))
            detail = "" if passed else f"谓词不成立：{_dumps(data)}"
        except (KeyError, TypeError, IndexError, AttributeError) as error:
            passed, detail = False, f"谓词异常 {type(error).__name__}: {error}（data={_dumps(data)}）"
        return self.expect(label, passed, detail, tool, arguments, raw), data

    def fail(self, label, tool, arguments, expect_substring="", timeout=20.0):
        """期望失败（负向用例）；`expect_substring` 非空时须出现在错误体中。"""
        try:
            succeeded, data, raw = self.client.call(tool, arguments, timeout)
        except (TimeoutError, EOFError, OSError, ValueError) as error:
            return self.expect(label, False, f"{type(error).__name__}: {error}", tool, arguments)
        if succeeded:
            return self.expect(label, False, "期望失败但工具返回成功", tool, arguments, raw)
        message = _dumps(data if data is not None else raw, 400)
        bad = expect_substring and expect_substring not in message
        return self.expect(label, not bad, f"错误信息不含 `{expect_substring}`（实际 {message}）" if bad else "",
                           tool, arguments, raw)


def run(binary, home):
    """主流程：启动 → 握手 → 7 组闭环 → 隔离对账。返回检查列表。"""
    before = _snapshot(PROD_FILES)
    runner = Runner(None)
    r = runner

    env = {"HOME": str(home), "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "LANG": "en_US.UTF-8",
           "TMPDIR": str(home / "tmp")}
    env.update({key: str(home / rel) for key, rel in ISOLATED_PATHS.items()})
    (home / "tmp").mkdir(parents=True, exist_ok=True)
    # 放到 default_skill_roots() 真实扫描的 ~/.agents/skills 下，顺带验证隔离 HOME 生效。
    skill_dir = home / ".agents" / "skills" / "demo-skill"
    skill_dir.mkdir(parents=True)
    (skill_dir / "SKILL.md").write_text("---\nname: demo-skill\ndescription: E2E 测试用技能\n---\n# demo\n", encoding="utf-8")

    proc = subprocess.Popen([str(binary), "--config", env["CLIPFORGE_NATIVE_CONFIG"]],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, encoding="utf-8", bufsize=0, env=env)
    runner.client = Client(proc)
    try:
        _checks(r, env)
    finally:
        try:
            proc.stdin.close()
        except OSError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
        stderr = proc.stderr.read() if proc.stderr else ""
        if stderr.strip():
            print(f"[stderr] {stderr.strip()[:400]}", file=sys.stderr)

    after = _snapshot(PROD_FILES)
    for path in PROD_FILES:
        r.expect(f"生产数据零修改：{path.name}", before[path] == after[path], f"before={before[path]} after={after[path]}")
    return runner.checks


def _checks(r, env):
    """全部断言，按 握手 → 配置 → 网关 → 插件 → 模板分组 → 剪贴板 → 协议日志 → 隔离 顺序。"""
    client, ok, fail, expect = r.client, r.ok, r.fail, r.expect

    # ── 1. 握手与工具清单 ────────────────────────────────────────────────
    init = client.request("initialize")
    expect("initialize 握手", init.get("result", {}).get("serverInfo", {}).get("name") == "clipforge-mcp"
           and init.get("result", {}).get("protocolVersion") == "2024-11-05", _dumps(init), response=init)
    client.notify("notifications/initialized")
    ping = client.request("ping")
    expect("ping 往返", ping.get("result") == {}, _dumps(ping), response=ping)
    listed = client.request("tools/list")
    tools = listed.get("result", {}).get("tools", [])
    names = [tool.get("name") for tool in tools]
    expect("tools/list 恰好 38 个工具", len(names) == 38, f"实际 {len(names)} 个", response=listed)
    expect("tools/list 无重复且字典序", names == sorted(set(names)), response=listed)
    expect("tools/list 与契约清单完全一致", names == EXPECTED_TOOLS, f"差异：{sorted(set(names) ^ set(EXPECTED_TOOLS))}", response=listed)
    expect("每个工具带 object inputSchema", all(isinstance(t.get("inputSchema"), dict) and t["inputSchema"].get("type") == "object" for t in tools))

    # ── 2. 配置读写 ──────────────────────────────────────────────────────
    ok("config.get 初始 revision=0 且带 ≥9 预设", "clipforge.config.get", {},
       lambda d: d["config"]["revision"] == 0 and len(d["presets"]) >= 9)
    ok("config.patch 写入 maxStoredItems=777", "clipforge.config.patch", {"patch": {"maxStoredItems": 777}},
       lambda d: d["config"]["maxStoredItems"] == 777)
    ok("config.patch 已落盘（复读 revision=1）", "clipforge.config.get", {},
       lambda d: d["config"]["maxStoredItems"] == 777 and d["config"]["revision"] == 1)
    # save_app_config_atomic 每次落盘 revision 单调 +1（此处 → 2），但非 patchable 字段绝不能被外部改写成 999。
    ok("config.patch 非 patchable 字段被忽略", "clipforge.config.patch", {"patch": {"revision": 999}},
       lambda d: d["config"]["revision"] == 2)
    ok("config.get 复核 revision=2", "clipforge.config.get", {}, lambda d: d["config"]["revision"] == 2)
    fail("config.patch 非对象 patch 报错", "clipforge.config.patch", {"patch": "not-an-object"}, "patch must be a JSON object")

    # ── 3. 网关管理（虚拟 URL，不发真实外网） ───────────────────────────
    ok("gateways.list 初始为空", "clipforge.gateways.list", {}, lambda d: d["gateways"] == [])
    fake = {"id": "e2e-fake", "name": "E2E 虚拟网关", "model": "fake-model",
            "url": "http://127.0.0.1:9/v1", "isDefault": False, "requiresKey": False}
    ok("gateways.upsert 新增虚拟网关", "clipforge.gateways.upsert", {"gateway": fake},
       lambda d: [g["id"] for g in d["config"]["gateways"]] == ["e2e-fake"])
    ok("gateways.set_default 置 isDefault", "clipforge.gateways.set_default", {"id": "e2e-fake"},
       lambda d: [g["isDefault"] for g in d["config"]["gateways"]] == [True])
    ok("gateways.list 复读到默认网关", "clipforge.gateways.list", {}, lambda d: [g["isDefault"] for g in d["gateways"]] == [True])
    ok("gateways.upsert 未知字段 apiKey 被忽略", "clipforge.gateways.upsert",
       {"gateway": {**fake, "apiKey": "sk-leaked-onboard-secret"}}, lambda d: "apiKey" not in d["config"]["gateways"][0])
    cfg_text = Path(env["CLIPFORGE_NATIVE_CONFIG"]).read_text(encoding="utf-8")
    expect("配置文件不含明文密钥", "sk-leaked" not in cfg_text and "apiKey" not in cfg_text)
    fail("gateways.set_default 未知 id 报错", "clipforge.gateways.set_default", {"id": "nope"}, "gateway not found")
    fail("gateways.upsert 空 id 报错", "clipforge.gateways.upsert", {"gateway": {**fake, "id": " "}}, "gateway id must not be empty")

    # ── 4. 插件管理 ──────────────────────────────────────────────────────
    ok("plugins.list 初始为空", "clipforge.plugins.list", {}, lambda d: d["plugins"] == [])
    ok("plugins.doctor 6 大能力域 + 权限提示", "clipforge.plugins.doctor", {},
       lambda d: d["total"] == 6 and all(p["permissionHint"] for p in d["plugins"]))
    ok("skills.install_as_templates 生成 skill:demo-skill 预设", "clipforge.skills.install_as_templates", {"skillIds": ["demo-skill"]},
       lambda d: [p["id"] for p in d["installed"]] == ["skill:demo-skill"])
    ok("plugins.list 读到 demo-skill(enabled)", "clipforge.plugins.list", {},
       lambda d: [(p["id"], p["enabled"]) for p in d["plugins"]] == [("demo-skill", True)])
    ok("plugins.toggle 停用", "clipforge.plugins.toggle", {"id": "demo-skill", "enabled": False},
       lambda d: [p["enabled"] for p in d["config"]["plugins"]] == [False])
    ok("plugins.toggle 省略 enabled 时取反", "clipforge.plugins.toggle", {"id": "demo-skill"},
       lambda d: [p["enabled"] for p in d["config"]["plugins"]] == [True])
    fail("plugins.toggle 未知插件报错", "clipforge.plugins.toggle", {"id": "nope"}, "plugin not found")
    ok("plugins.doctor 反映 configuredGateways=1", "clipforge.plugins.doctor", {}, lambda d: d["configuredGateways"] == 1)

    # ── 5. 模板（预设）与分组 ───────────────────────────────────────────
    ok("presets.list 内置 ≥9", "clipforge.presets.list", {}, lambda d: len(d["presets"]) >= 9)
    custom = {"id": "e2e-preset", "label": "E2E 预设", "description": "测试", "kind": "optimize",
              "systemPrompt": "把用户输入原样返回。", "supportsCustomInstruction": False}
    ok("presets.upsert 新增自定义预设", "clipforge.presets.upsert", {"preset": custom},
       lambda d: "e2e-preset" in [p["id"] for p in d["presets"]])
    ok("presets.list 复读含 e2e-preset", "clipforge.presets.list", {}, lambda d: "e2e-preset" in [p["id"] for p in d["presets"]])
    fail("presets.upsert 空 systemPrompt 报错", "clipforge.presets.upsert", {"preset": {**custom, "id": "bad", "systemPrompt": " "}},
         "systemPrompt must not be empty")
    ok("presets.delete 删除自定义预设", "clipforge.presets.delete", {"presetId": "e2e-preset"},
       lambda d: "e2e-preset" not in [p["id"] for p in d["presets"]])
    fail("presets.delete 不存在的预设报错", "clipforge.presets.delete", {"presetId": "ghost"}, "preset not found")
    group = {"id": "e2e-group", "name": "E2E 分组", "rule": "e2e-needle"}
    ok("groups.upsert 新增分组", "clipforge.groups.upsert", {"group": group}, lambda d: [g["id"] for g in d["config"]["groups"]] == ["e2e-group"])
    ok("groups.list 复读含 e2e-group", "clipforge.groups.list", {}, lambda d: [g["id"] for g in d["groups"]] == ["e2e-group"])
    fail("groups.upsert 空 name 报错", "clipforge.groups.upsert", {"group": {**group, "id": "x", "name": ""}}, "group name must not be empty")
    ok("groups.delete 删除分组", "clipforge.groups.delete", {"id": "e2e-group"}, lambda d: d["config"]["groups"] == [])
    fail("groups.delete 不存在报错", "clipforge.groups.delete", {"id": "ghost"}, "group not found")

    # ── 6. 剪贴板数据闭环 ───────────────────────────────────────────────
    content = "e2e-needle Hello world from ClipForge MCP"
    _, cap = ok("clipf.capture 写入条目", "clipf.capture", {"content": content, "appName": "verify-mcp-e2e", "tags": ["e2e"], "note": "created"},
                lambda d: d["inserted"] is True and d["clip"]["kind"] == "TEXT")
    clip_id = (cap or {}).get("clip", {}).get("id")
    ok("clipf.capture 重复内容去重 copyCount=2", "clipf.capture", {"content": content}, lambda d: d["inserted"] is False and d["clip"]["copyCount"] == 2)
    ok("clipf.list total=1", "clipf.list", {"limit": 10}, lambda d: d["total"] == 1)
    ok("clipf.list 按标签筛选命中 1 条", "clipf.list", {"tag": "e2e"}, lambda d: d["total"] == 1)
    ok("clipf.search 命中刚写入条目", "clipf.search", {"query": "needle"}, lambda d: [c["id"] for c in d["clips"]] == [clip_id])
    ok("clipf.update 收藏 + 备注 + 标签", "clipf.update", {"id": clip_id, "favorite": True, "note": "updated", "tags": ["e2e", "fav"]},
       lambda d: d["clip"]["favorite"] is True and d["clip"]["note"] == "updated" and d["clip"]["tags"] == ["e2e", "fav"])
    ok("clipf.delete 收藏条目受保护 deleted=false", "clipf.delete", {"id": clip_id},
       lambda d: d["deleted"] is False and d["reason"] == "收藏条目受保护")
    ok("clipf.update 取消收藏", "clipf.update", {"id": clip_id, "favorite": False}, lambda d: d["clip"]["favorite"] is False)
    ok("clipf.copy 递增 copyCount=3", "clipf.copy", {"id": clip_id}, lambda d: d["copyCount"] == 3)
    ok("clipf.get 内容一致", "clipf.get", {"id": clip_id}, lambda d: d["clip"]["content"] == content)
    ok("clipf.merge 合并拼接", "clipf.merge", {"ids": [clip_id, clip_id], "separator": " | "},
       lambda d: d["clip"]["content"] == f"{content} | {content}")
    ok("clipf.delete 软删到回收站", "clipf.delete", {"id": clip_id}, lambda d: d["deleted"] is True)
    fail("clipf.get 已删条目不可见", "clipf.get", {"id": clip_id}, "clip not found")
    # 契约断言：inputSchema 声明 query 为 required，服务端应拒绝缺省调用。
    # 目前 Rust 分发用 opt_str(...).unwrap_or_default() 未校验（见报告「需修复的 MCP 缺陷」），此处按契约保持 FAIL 直到 Rust 修复。
    fail("clipf.search 缺 query 按 schema required 应报错", "clipf.search", {})
    fail("clipf.capture 缺 content 报错", "clipf.capture", {}, "content 不能为空")

    # ── 7. 协议与日志 ────────────────────────────────────────────────────
    ok("output.validate status=ok", "clipforge.output.validate", {"original": "keep {{name}}", "output": "Hello {{name}}"},
       lambda d: d["validation"]["status"] == "ok")
    ok("output.validate 拦截密钥回泄 status=block", "clipforge.output.validate",
       {"original": "x", "output": "Authorization: sk-e2e-fake-leaked-secret-0000", "expectRedacted": True},
       lambda d: d["validation"]["status"] == "block" and d["validation"]["leakedSecretCount"] >= 1)
    ok("output.validate 占位符丢失 status=warn", "clipforge.output.validate",
       {"original": "keep {{name}} and {{age}}", "output": "Hello world"},
       lambda d: d["validation"]["status"] == "warn" and sorted(d["validation"]["missingPlaceholders"]) == ["{{age}}", "{{name}}"])
    ok("optimize.preview 组装 system/userPrompt", "clipforge.optimize.preview", {"content": "写个排序", "presetId": "structured"},
       lambda d: d["presetId"] == "structured" and bool(d["system"]) and bool(d["userPrompt"]))
    fail("optimize.preview 未知预设报错", "clipforge.optimize.preview", {"content": "x", "presetId": "ghost"}, "preset not found")
    ok("logs.recent 空日志返回统计", "clipforge.logs.recent", {"limit": 10}, lambda d: d["entries"] == [] and isinstance(d["stats"], dict))
    ok("skills.scan 发现 demo-skill", "clipforge.skills.scan", {}, lambda d: "demo-skill" in [s["id"] for s in d["skills"]])
    ok("llm.local_gateways 内置 3 个", "clipforge.llm.local_gateways", {},
       lambda d: [g["id"] for g in d["gateways"]] == ["ollama", "lmstudio", "magpie"])
    ok("translate.prepare 遮罩 + 包裹", "clipforge.translate.prepare",
       {"text": "Hello `world`, check https://example.com/x and /Users/me/app.rs"},
       lambda d: d["skip"] is False and "<source_text>" in d["wrapped"])
    ok("translate.prepare 中文跳过 skipReason=short", "clipforge.translate.prepare", {"text": "你好世界"},
       lambda d: d["skip"] is True and d["skipReason"] == "short")
    ok("translate.cache_lookup 未命中 hit=false", "clipforge.translate.cache_lookup", {"key": "e2e-miss"}, lambda d: d["hit"] is False)
    ok("onboard.apply 一次性应用 groups/gateways", "clipforge.onboard.apply",
       {"defaultChannel": "agent:omp", "groups": [group], "gateways": [fake]},
       lambda d: d["config"]["onboarded"] is True and d["config"]["groups"][0]["name"] == "E2E 分组")
    bad = client.request("tools/call", {"name": "no.such.tool", "arguments": {}})
    expect("未知工具返回 isError", (bad.get("result") or {}).get("isError") is True, _dumps(bad, 200), response=bad)
    nf = client.request("no/such/method")
    expect("未知方法返回 -32601", (nf.get("error") or {}).get("code") == -32601, _dumps(nf, 200), response=nf)
    malformed = client.request("tools/call", {"arguments": {}})
    expect("缺 tool name 返回 -32602", (malformed.get("error") or {}).get("code") == -32602, _dumps(malformed, 200), response=malformed)

    # ── 7.5 Hosts 管理共管闭环（严格使用临时文件，绝不碰 /etc/hosts） ───
    hosts_dir = Path(env["HOME"]) / "hosts-e2e"
    hosts_dir.mkdir(parents=True, exist_ok=True)
    h_store = str(hosts_dir / "hosts.json")
    h_target = str(hosts_dir / "etc-hosts")
    h_backup = str(hosts_dir / "backups")
    Path(h_target).write_text("127.0.0.1 localhost\n", encoding="utf-8")
    h_common = {"storePath": h_store, "targetPath": h_target, "backupDir": h_backup}
    ok("hosts.list 初始为空且保留系统内容", "clipforge.hosts.list", h_common,
       lambda d: d["profiles"] == [] and "127.0.0.1 localhost" in d["systemHosts"])
    ok("hosts.upsert 新增方案并自动应用", "clipforge.hosts.upsert",
       {**h_common, "profile": {"id": "dev", "title": "本地开发", "enabled": True, "content": "127.0.0.1 api.dev.local"}, "apply": True},
       lambda d: d["profile"]["id"] == "dev" and d["profile"]["updatedBy"] == "mcp" and d["applied"] is True)
    expect("托管区块写入且系统行完整保留", "127.0.0.1 localhost" in Path(h_target).read_text(encoding="utf-8")
           and "api.dev.local" in Path(h_target).read_text(encoding="utf-8"))
    ok("hosts.apply previewOnly 不改文件", "clipforge.hosts.apply", {**h_common, "previewOnly": True},
       lambda d: d["previewOnly"] is True and d["applied"] is False)
    ok("hosts.toggle 关闭并热应用", "clipforge.hosts.toggle", {**h_common, "id": "dev", "enabled": False, "apply": True},
       lambda d: d["profile"]["enabled"] is False and "api.dev.local" not in Path(h_target).read_text(encoding="utf-8"))
    _, bk = ok("hosts.backups 至少 2 份快照", "clipforge.hosts.backups", h_common, lambda d: len(d["backups"]) >= 2)
    restore_id = (bk or {}).get("backups", [{}])[0].get("id")
    ok("hosts.rollback 恢复快照", "clipforge.hosts.rollback", {**h_common, "backupId": restore_id},
       lambda d: d["restoredBackupId"] == restore_id)
    ok("hosts.delete 删除方案", "clipforge.hosts.delete", {**h_common, "id": "dev", "apply": True},
       lambda d: d["deleted"] is True and d["profiles"] == [])
    fail("hosts.upsert 非法 IP 被拒", "clipforge.hosts.upsert",
         {**h_common, "profile": {"id": "bad", "title": "坏", "enabled": True, "content": "not-an-ip foo.local"}})

    # ── 8. 隔离对账：数据全部落在临时 HOME ─────────────────────────────
    expect("临时 clips.db 已创建", Path(env["CLIPFORGE_NATIVE_DB"]).is_file())
    expect("临时 app-config.json 已创建", Path(env["CLIPFORGE_NATIVE_CONFIG"]).is_file())
    log_dir = Path(env["CLIPFORGE_NATIVE_LOG_DIR"])
    log_file = log_dir / "events.jsonl"
    expect("临时日志目录记录了 hosts 审计事件", log_file.is_file(), f"log_dir={log_dir}")
    log_text = log_file.read_text(encoding="utf-8") if log_file.is_file() else ""
    audit_entries = []
    for line in log_text.splitlines():
        try:
            audit_entries.append(json.loads(line))
        except ValueError:
            continue
    hosts_events = [e for e in audit_entries if e.get("plugin") == "hosts" and e.get("engine") == "mcp"]
    expect("hosts 审计事件含 apply 与 rollback 且由 mcp 触发",
           any(e.get("action") == "apply" for e in hosts_events)
           and any(e.get("action") == "rollback" for e in hosts_events),
           f"hosts_events={_dumps(hosts_events, 300)}")
    expect("审计日志未泄漏方案正文与密钥",
           "api.dev.local" not in log_text and "sk-" not in log_text)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--bin", type=Path, default=DEFAULT_BIN, help="clipforge-mcp 二进制路径")
    parser.add_argument("--keep", action="store_true", help="保留临时目录（默认移入 ~/.Trash）")
    args = parser.parse_args()
    binary = args.bin.expanduser().resolve()
    if not binary.is_file() or not os.access(binary, os.X_OK):
        print(f"错误：找不到可执行的 clipforge-mcp：{binary}\n请先在 crates/clipforge-core 执行 cargo build --release", file=sys.stderr)
        return 2

    home = Path(tempfile.mkdtemp(prefix="clipforge-mcp-e2e-home-")).resolve()
    try:
        checks = run(binary, home)
    except Exception as error:  # noqa: BLE001 - 自检脚本：任何异常都要落到报告而不是栈追踪
        print(f"致命错误：{type(error).__name__}: {error}", file=sys.stderr)
        return 2
    finally:
        print(f"临时目录{'保留' if args.keep else '已移入'}：{home if args.keep else _trash(home)}")

    failed = [c for c in checks if c.error is not None]
    print(f"\nMCP E2E：通过 {len(checks) - len(failed)} / 失败 {len(failed)} / 共 {len(checks)}"
          f"（工具覆盖 {len({c.tool for c in checks if c.tool})} 个）")
    for record in checks:
        print(f"  [{'PASS' if record.error is None else 'FAIL'}] {record.label}" + (f"  ← {record.tool}" if record.tool else ""))
        if record.error is not None:
            print(f"         原因：{record.error}")
            if record.args is not None:
                print(f"         入参：{_dumps(record.args, 400)}")
            if record.response is not None:
                print(f"         返回：{_dumps(record.response, 600)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
