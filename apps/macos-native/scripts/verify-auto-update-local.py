#!/usr/bin/env python3
"""ClipForge 自动更新本地 $0 回环验证：用 http.server 模拟 GitHub Release 服务器，跑通 fail-closed 校验链。

流程：先绑定 127.0.0.1:0 拿到空闲端口 → 调用 package-update-zip.sh 把已签名 App 打成 9.9.9 更新包（清单里的
下载地址指向本机端口）→ 在站点根目录布置「篡改包」「缺 sha256 清单」两条路由 → 按与 AutoUpdater 相同的顺序验证：

  1. manifest_and_download      读 update-manifest.json → 按 arm64 选 zip → 流式下载 → size / sha256 与清单一致
  2. extract_and_verify_bundle  ditto -x -k 解压 → 唯一 .app → CFBundleIdentifier=dev.clipforge.native → codesign 通过
  3. tampered_zip_rejected      改了 1 字节的 zip：SHA-256 不匹配，拒绝并删除下载包
  4. missing_sha256_rejected    清单缺 sha256 且 SHA256SUMS.txt 为 404：拒绝；格式非法的 sha256 同样拒绝
  5. atomic_swap_and_rollback   临时目录内模拟「备份旧包 → 原子移入新包」成功分支 + 新包缺失 / 移入失败的回滚分支
  6. real_app_untouched         收尾复核 /Applications/ClipForge.app 仍存在且内容哈希与开始时一致

参数：
    --app <path>   已稳定签名的源 .app，默认 /Applications/ClipForge.app（只读）
    --keep-tmp     保留临时目录以便调试

边界：
    - 所有写入都发生在 tempfile 临时目录，结束时整目录删除；不写 ~/.Trash（回滚用临时 trash 目录模拟）、
      不写 ~/Library/Application Support、不调用 lsregister / open，不触发任何真实安装。
    - 绝不修改 /Applications/ClipForge.app；--version 9.9.9 只改产物名与清单，包内 Info.plist 仍是真实版本。
    - 仅用 Python 标准库；不要用 sudo 运行（root 会绕过只读目录，回滚分支无法构造）。

退出码：全部通过 0；任一场景失败 1；前置条件不满足（源 App 缺失 / 打包失败）2
"""

import argparse
import functools
import hashlib
import http.server
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

PACKAGE_SH = Path(__file__).resolve().parent / "package-update-zip.sh"
REAL_APP = Path("/Applications/ClipForge.app")
BUNDLE_ID = "dev.clipforge.native"
VERSION, BUILD, ARCH = "9.9.9", "99", "arm64"
ZIP_NAME = f"ClipForge-{VERSION}-{ARCH}.zip"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
# 回环地址强制直连：忽略系统 / 环境代理，避免本机代理拦截 127.0.0.1（对应 AutoUpdater 的 proxyURL 处理）。
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    """静态文件处理器，关闭逐请求访问日志保持输出简洁。"""

    def log_message(self, *args):
        pass


class Ctx:
    """一次验证运行共享的状态：本机基址、临时目录与各阶段产物路径。"""

    def __init__(self, base, tmp):
        self.base, self.tmp = base, Path(tmp)
        self.staged_app = None  # 场景 2 解压出的已验证 .app，交给场景 5 做真实安装
        self.real_app_digest = None


def run(cmd):
    """运行子进程；非零退出即抛出带输出的问题，不吞错。"""
    cmd = [str(c) for c in cmd]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"命令失败（{proc.returncode}）：{' '.join(cmd)}\n{proc.stdout}{proc.stderr}")
    return proc.stdout


def fetch(url):
    with OPENER.open(url, timeout=30) as resp:
        return resp.read()


def http_status(url):
    """GET 的状态码；404 等错误码不抛异常，便于断言「路由必须缺失」。"""
    try:
        with OPENER.open(url, timeout=30) as resp:
            return resp.status
    except urllib.error.HTTPError as e:
        return e.code


def download(url, dest, chunk=64 * 1024):
    """流式下载到 dest，边读边算 SHA-256（对应 AutoUpdater 的 URLSession 分块写入 + CryptoKit）。"""
    digest, size = hashlib.sha256(), 0
    Path(dest).parent.mkdir(parents=True, exist_ok=True)
    with OPENER.open(url, timeout=30) as resp, open(dest, "wb") as out:
        while True:
            block = resp.read(chunk)
            if not block:
                break
            digest.update(block)
            out.write(block)
            size += len(block)
    return size, digest.hexdigest()


def parse_sums(text):
    """解析 shasum -a 256 输出（每行 `<hex>␠␠<name>`）为 {name: hex}。"""
    sums = {}
    for line in text.splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2:
            sums[parts[1].lstrip("*")] = parts[0]
    return sums


def pick_asset(manifest, arch):
    """按架构选 zip 资产（AutoUpdater「优先当前架构的 .zip」）；没有返回 None。"""
    return next((a for a in manifest.get("assets", []) if a.get("arch") == arch and a.get("kind") == "zip"), None)


def reject_reason(actual_sha, asset, sums):
    """镜像 AutoUpdater 的 SHA-256 fail-closed 判定：通过返回 None，否则返回拒绝原因。
    清单 sha256 缺失时退回 SHA256SUMS.txt 对应条目；缺失 / 格式非法 / 不匹配一律拒绝。"""
    expected = str(asset.get("sha256") or (sums or {}).get(asset.get("name")) or "")
    if not expected:
        return "缺少 sha256 且 SHA256SUMS.txt 无对应条目"
    if not SHA256_RE.match(expected):
        return f"sha256 格式非法：{expected!r}"
    if expected != actual_sha:
        return f"sha256 不匹配（期望 {expected[:12]}…，实际 {actual_sha[:12]}…）"
    return None


def accept_download(path, actual_sha, asset, sums):
    """判定下载包：通过返回 None；拒绝时删除下载包并返回原因（fail-closed：拒绝即清理）。"""
    reason = reject_reason(actual_sha, asset, sums)
    if reason:
        os.unlink(path)
    return reason


def tree_digest(root):
    """递归内容哈希：相对路径 + 文件类型/权限位 + 文件内容或链接目标，用于证明「前后逐字节未修改」。"""
    digest = hashlib.sha256()
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(dirnames + filenames):
            path = os.path.join(dirpath, name)
            mode = os.lstat(path).st_mode
            digest.update(f"{os.path.relpath(path, root)}:{mode:x}:".encode())
            if stat.S_ISLNK(mode):
                digest.update(os.readlink(path).encode())
            elif stat.S_ISREG(mode):
                with open(path, "rb") as f:
                    for block in iter(lambda: f.read(1 << 20), b""):
                        digest.update(block)
    return digest.hexdigest()


def atomic_swap(install_app, staged_app, trash_dir, stamp):
    """镜像安装脚本的原子替换，返回 (是否成功, 说明)。
    任何失败时刻 install_app 都要么是旧包、要么是新包，绝不处于「旧包已搬走、新包未就位」的状态。"""
    if not os.path.isdir(staged_app):
        return False, "新包不存在，未触碰当前 App"
    backup = os.path.join(trash_dir, f"ClipForge-prev-{stamp}.app")
    try:
        os.rename(install_app, backup)  # 备份旧包到废纸篓（用户可随时拖回回滚）
    except OSError as e:
        return False, f"备份失败（{e.strerror}），当前 App 未动"
    try:
        os.rename(staged_app, install_app)  # 同一卷内 rename = 原子替换
    except OSError as e:
        os.rename(backup, install_app)  # 回滚
        return False, f"移入新包失败（{e.strerror}），旧包已恢复原位"
    return True, f"旧包备份为 {os.path.basename(backup)}"


def make_fake_app(path, marker):
    """造一个带标记文件的假 .app 充当旧包（不签名、不触碰任何真实 App）。"""
    (path / "Contents/MacOS").mkdir(parents=True)
    (path / "Contents/MacOS/ClipForgeNative").write_text(marker)
    return path


def prepare_fixtures(ctx):
    """把打包产物布置成站点根目录，并构造「篡改包」「缺 sha256 清单」两条路由。"""
    www = ctx.tmp / "www"
    for name in (ZIP_NAME, "update-manifest.json", "SHA256SUMS.txt"):
        shutil.copy2(ctx.tmp / "release" / name, www / name)
    (www / "release").write_text("<html><body>ClipForge 9.9.9</body></html>\n", encoding="utf-8")
    # 篡改包：复制真实 zip 后翻转正中间的 1 个字节
    data = bytearray((www / ZIP_NAME).read_bytes())
    data[len(data) // 2] ^= 0xFF
    (www / "tampered").mkdir()
    (www / "tampered" / ZIP_NAME).write_bytes(data)
    # 缺 sha256 的清单：zip 本身完好，只缺校验信息；该目录故意不放 SHA256SUMS.txt（路由返回 404）
    manifest = json.loads((www / "update-manifest.json").read_text(encoding="utf-8"))
    for asset in manifest["assets"]:
        asset.pop("sha256", None)
    (www / "no-sha").mkdir()
    (www / "no-sha" / "update-manifest.json").write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
    shutil.copy2(www / ZIP_NAME, www / "no-sha" / ZIP_NAME)


def test_manifest_and_download(ctx):
    """1. 清单可达、版本正确、按架构选包、流式下载后 size 与 sha256 与清单一致。"""
    manifest = json.loads(fetch(f"{ctx.base}/update-manifest.json"))
    assert manifest["version"] == VERSION and manifest["build"] == BUILD, f"清单版本不符：{manifest.get('version')} ({manifest.get('build')})"
    assert http_status(f"{ctx.base}/release") == 200, "release-url 不可达"
    asset = pick_asset(manifest, ARCH)
    assert asset is not None, f"清单中没有 {ARCH} zip 资产"
    assert asset["name"] == ZIP_NAME and asset["url"] == f"{ctx.base}/{ZIP_NAME}", f"资产名 / URL 不符：{asset}"
    path = ctx.tmp / "downloads" / ZIP_NAME
    size, sha = download(asset["url"], path)
    assert size == asset["size"], f"size 不符：清单 {asset['size']} / 实际 {size}"
    sums = parse_sums(fetch(f"{ctx.base}/SHA256SUMS.txt").decode("utf-8"))
    reason = accept_download(path, sha, asset, sums)
    assert reason is None, f"合法下载包被拒：{reason}"
    assert sums.get(ZIP_NAME) == asset["sha256"], "SHA256SUMS.txt 与清单 sha256 不一致"
    return f"{VERSION} (build {BUILD}) · {ZIP_NAME} · {size:,} bytes · sha256 {sha[:16]}…"


def test_extract_and_verify_bundle(ctx):
    """2. ditto 解压后只有一个 .app，Bundle ID 正确且 codesign --deep --strict 通过。"""
    stage = ctx.tmp / "stage"
    stage.mkdir()
    run(["/usr/bin/ditto", "-x", "-k", ctx.tmp / "downloads" / ZIP_NAME, stage])
    apps = sorted(stage.glob("*.app"))
    assert len(apps) == 1, f"解压后应只有一个 .app，实际：{[p.name for p in stage.iterdir()]}"
    app = apps[0]
    with open(app / "Contents/Info.plist", "rb") as f:
        bundle_id = plistlib.load(f)["CFBundleIdentifier"]
    assert bundle_id == BUNDLE_ID, f"CFBundleIdentifier 不符：{bundle_id}"
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app])
    ctx.staged_app = app
    return f"{app.name} · CFBundleIdentifier={bundle_id} · codesign OK"


def test_tampered_zip_rejected(ctx):
    """3. 改了 1 字节的 zip 必须被 SHA-256 拒绝，并删除下载包。"""
    asset = pick_asset(json.loads(fetch(f"{ctx.base}/update-manifest.json")), ARCH)
    path = ctx.tmp / "downloads/tampered" / ZIP_NAME
    _, sha = download(f"{ctx.base}/tampered/{ZIP_NAME}", path)
    assert sha != asset["sha256"], "篡改包的哈希竟与原包相同（fixture 失效）"
    reason = accept_download(path, sha, asset, None)
    assert reason is not None, "篡改包通过了校验（fail-open！）"
    assert not path.exists(), "被拒绝的下载包未删除"
    return f"已拒绝：{reason}；下载包已删除"


def test_missing_sha256_rejected(ctx):
    """4. 清单缺 sha256 且 SHA256SUMS.txt 为 404 时必须拒绝（zip 本身完好也不能放行）。"""
    asset = pick_asset(json.loads(fetch(f"{ctx.base}/no-sha/update-manifest.json")), ARCH)
    assert asset is not None and "sha256" not in asset, "fixture 应缺少 sha256"
    status = http_status(f"{ctx.base}/no-sha/SHA256SUMS.txt")
    assert status == 404, f"SHA256SUMS.txt 应为 404，实际 {status}"
    path = ctx.tmp / "downloads/no-sha" / ZIP_NAME
    _, sha = download(f"{ctx.base}/no-sha/{ZIP_NAME}", path)
    reason = accept_download(path, sha, asset, None)
    assert reason is not None, "缺少 sha256 的包通过了校验（fail-open！）"
    assert not path.exists(), "被拒绝的下载包未删除"
    malformed = reject_reason(sha, dict(asset, sha256="DEADBEEF"), None)
    assert malformed is not None, "格式非法的 sha256 未被拒绝"
    return f"已拒绝：{reason}；SHA256SUMS.txt=404；格式非法同样拒绝"


def test_atomic_swap_and_rollback(ctx):
    """5. 临时目录内模拟安装：<tmp>/install/ClipForge.app 的成功替换与两条失败回滚分支。"""
    assert ctx.staged_app is not None, "场景 2 未产出已验证的 .app"
    install, trash = ctx.tmp / "install", ctx.tmp / "trash"
    install.mkdir()
    trash.mkdir()
    old = make_fake_app(install / "ClipForge.app", "old-build")
    before = tree_digest(old)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")

    # 5a 新包不存在：必须在搬动旧包之前就失败
    ok, msg = atomic_swap(str(old), str(ctx.tmp / "nowhere.app"), str(trash), stamp)
    assert not ok and tree_digest(old) == before and not any(trash.iterdir()), f"新包缺失分支不应触碰旧包 / 产生备份：{msg}"

    # 5b 移入失败：新包放在只读目录里，rename 必然 EACCES → 旧包必须恢复原位且不留备份
    readonly = ctx.tmp / "readonly-stage"
    readonly.mkdir()
    make_fake_app(readonly / "ClipForge.app", "stuck-build")
    os.chmod(readonly, 0o555)
    try:
        ok, msg = atomic_swap(str(old), str(readonly / "ClipForge.app"), str(trash), stamp)
    finally:
        os.chmod(readonly, 0o755)
    assert not ok and tree_digest(old) == before and not any(trash.iterdir()), f"移入失败分支应回滚且不留备份：{msg}"

    # 5c 成功：旧包完整进入废纸篓，真实已签名新包原子落位
    ok, msg = atomic_swap(str(old), str(ctx.staged_app), str(trash), stamp)
    backups = list(trash.iterdir())
    assert ok and len(backups) == 1 and tree_digest(backups[0]) == before, f"成功分支旧包应完整进入废纸篓：{msg}"
    with open(old / "Contents/Info.plist", "rb") as f:
        assert plistlib.load(f)["CFBundleIdentifier"] == BUNDLE_ID, "落位的不是已验证的新包"
    shutil.rmtree(trash)  # 测试备份立即清理，不污染用户 ~/.Trash
    return f"成功分支 OK（{msg}）；新包缺失未触碰旧包；移入失败已回滚"


def test_real_app_untouched(ctx):
    """6. 收尾复核：真正的 /Applications/ClipForge.app 仍存在且递归内容哈希与开始时一致。"""
    if ctx.real_app_digest is None:
        assert not REAL_APP.exists(), f"{REAL_APP} 在验证过程中被创建（不应发生）"
        return "本机未安装 /Applications/ClipForge.app，跳过"
    assert REAL_APP.is_dir(), f"{REAL_APP} 不存在了！"
    after = tree_digest(REAL_APP)
    assert after == ctx.real_app_digest, f"{REAL_APP} 内容在验证过程中发生了变化"
    return f"{REAL_APP} 递归哈希前后一致（{after[:16]}…）"


TESTS = [
    test_manifest_and_download,
    test_extract_and_verify_bundle,
    test_tampered_zip_rejected,
    test_missing_sha256_rejected,
    test_atomic_swap_and_rollback,
    test_real_app_untouched,
]


def main():
    parser = argparse.ArgumentParser(description="ClipForge 自动更新本地 $0 回环验证（模拟 GitHub Release 服务器）")
    parser.add_argument("--app", default=str(REAL_APP), help="已稳定签名的源 .app（只读）")
    parser.add_argument("--keep-tmp", action="store_true", help="保留临时目录以便调试")
    args = parser.parse_args()

    app = Path(args.app).expanduser().resolve()
    if not (app.is_dir() and app.suffix == ".app"):
        print(f"error: 源 App 不存在或不是 .app：{app}（先执行 bash apps/macos-native/scripts/bundle-app.sh --install）", file=sys.stderr)
        return 2

    tmp = Path(tempfile.mkdtemp(prefix="clipforge-verify-update."))
    (tmp / "www").mkdir()
    # 先绑定 127.0.0.1:0 拿到端口，打包脚本才能把该端口写进清单；serve_forever 在后台线程运行。
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(QuietHandler, directory=str(tmp / "www")))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    ctx = Ctx(f"http://127.0.0.1:{server.server_address[1]}", tmp)
    ctx.real_app_digest = tree_digest(REAL_APP) if REAL_APP.is_dir() else None
    print(f"==> 模拟 Release 服务器 {ctx.base} · 源 App {app}")

    results = []
    try:
        try:
            # 用真实已签名 App 生成 9.9.9 更新包与清单（清单地址指向本机端口）
            print(run([
                "bash", PACKAGE_SH, "--app", app, "--out-dir", tmp / "release", "--version", VERSION,
                "--build", BUILD, "--base-url", ctx.base, "--release-url", f"{ctx.base}/release",
            ]).strip())
            prepare_fixtures(ctx)
        except Exception as e:
            print(f"error: 准备阶段失败：{e}", file=sys.stderr)
            return 2
        for test in TESTS:
            try:
                results.append((test.__name__, "PASS", test(ctx)))
            except Exception as e:  # 任何异常（断言 / 子进程 / 网络）都算该场景失败，继续跑完其余场景
                results.append((test.__name__, "FAIL", f"{type(e).__name__}: {e}"))
    finally:
        server.shutdown()
        server.server_close()
        if args.keep_tmp:
            print(f"==> 临时目录已保留：{tmp}")
        else:
            shutil.rmtree(tmp, ignore_errors=True)

    print(f"\n{'scenario':<28}{'result':<7}detail")
    for name, status, detail in results:
        print(f"{name:<28}{status:<7}{detail}")
    failed = [name for name, status, _ in results if status != "PASS"]
    print(f"\n{'FAIL' if failed else 'PASS'}：{len(results) - len(failed)}/{len(results)} 场景通过"
          + (f"；失败：{', '.join(failed)}" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
