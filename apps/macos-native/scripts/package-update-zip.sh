#!/usr/bin/env bash
# 将已稳定签名的 .app 打包为 GitHub Releases 自动更新三件套（openspec/changes/github-auto-update）。
#
# 用途：AutoUpdater 按「静态清单 → 流式下载 → SHA-256 → ditto 解压 → codesign」链路消费以下产物：
#   ClipForge-<version>-<arch>.zip  由 /usr/bin/ditto -c -k --sequesterRsrc --keepParent 生成，保留符号链接、
#                                   可执行位与签名扩展属性（用 ditto -x -k 解压可原样还原并通过 codesign 校验）
#   SHA256SUMS.txt                  标准 shasum -a 256 两空格格式：覆盖本次 .zip，并合并目录内同版本 .dmg
#   update-manifest.json            字段严格匹配 proposal.md：version / build / publishedAt / notes /
#                                   releaseURL / assets[{name, arch, kind, url, size, sha256}]
#
# 参数：
#   --app <path>             源 .app。默认 /Applications/ClipForge.app，不存在时回退 dist/ClipForgeNative.app
#   --out-dir <dir>          输出目录，默认 apps/macos-native/release
#   --version <ver>          默认读源 .app 的 CFBundleShortVersionString
#   --build <num>            默认读源 .app 的 CFBundleVersion
#   --arch <arch>            默认 arm64
#   --base-url <url>         资产下载地址前缀，默认 https://github.com/embaobao/clipforge/releases/download/v<ver>
#   --release-url <url>      Release 页面，默认 https://github.com/embaobao/clipforge/releases/tag/v<ver>
#   --notes <text>           更新说明；默认读环境变量 CLIPFORGE_RELEASE_NOTES，否则「ClipForge <ver>（build <num>）」
#   --skip-codesign-verify   跳过签名校验（仅调试用）。默认必须通过 codesign --verify --deep --strict，ad-hoc 一律拒绝
#
# 边界：
#   - 只读源 .app；绝不修改 /Applications、~/Library/Application Support、crates/、src-tauri/。
#   - --version / --build 只影响产物名与清单，不改包内 Info.plist（改了会破坏签名）。客户端会校验包内
#     CFBundleShortVersionString 与清单版本一致，正式发版请让 Info.plist 版本与 --version 相同。
#   - 旧同名产物移入 ~/.Trash/（加时间戳后缀），不做 rm -rf。
#   - 生成 JSON 依赖 python3（保证 notes 等字段的 JSON 转义正确）。
#   - build-release-dmg.sh 会把 SHA256SUMS.txt 重写为只含 .dmg；两者都跑过后以最后一步重算的清单为准
#     （见 .github/workflows/release-native.yml 的合并步骤），或把本脚本放在 DMG 之后执行。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_GITHUB="https://github.com/embaobao/clipforge"
INSTALL_APP="/Applications/ClipForge.app"
DIST_APP="$PKG_ROOT/dist/ClipForgeNative.app"

APP="" OUT_DIR="$PKG_ROOT/release" VERSION="" BUILD="" ARCH="arm64" BASE_URL="" RELEASE_URL="" NOTES="" SKIP_VERIFY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-codesign-verify) SKIP_VERIFY=1; shift ;;
    --app|--out-dir|--version|--build|--arch|--base-url|--release-url|--notes)
      [[ $# -ge 2 ]] || { echo "error: $1 需要一个参数值" >&2; exit 2; }
      case "$1" in
        --app) APP="$2" ;; --out-dir) OUT_DIR="$2" ;; --version) VERSION="$2" ;; --build) BUILD="$2" ;;
        --arch) ARCH="$2" ;; --base-url) BASE_URL="$2" ;; --release-url) RELEASE_URL="$2" ;; --notes) NOTES="$2" ;;
      esac
      shift 2 ;;
    *) echo "error: 未知参数：$1（支持的参数见文件头注释）" >&2; exit 2 ;;
  esac
done

# ── 源 App：默认 /Applications/ClipForge.app，不存在时回退 dist 包 ──────────────
if [[ -z "$APP" ]]; then
  if [[ -d "$INSTALL_APP" ]]; then APP="$INSTALL_APP"; else APP="$DIST_APP"; fi
fi
[[ -d "$APP" ]] || { echo "error: 未找到源 .app：${APP}（可用 --app 指定，或先执行 bundle-app.sh）" >&2; exit 1; }
APP="$(cd "$APP" && pwd)"
PLIST="$APP/Contents/Info.plist"
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null | tr -d '[:space:]' || true; }
VERSION="${VERSION:-$(plist_value CFBundleShortVersionString)}"
BUILD="${BUILD:-$(plist_value CFBundleVersion)}"
[[ -n "$VERSION" && -n "$BUILD" ]] || { echo "error: 无法从 $PLIST 读取 CFBundleShortVersionString / CFBundleVersion" >&2; exit 1; }

# ── 签名校验：默认必须通过。ad-hoc / 未签名包没有 Authority，CDHash 每次重编都变，会让 TCC 授权反复失效 ──
AUTHORITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ "$SKIP_VERIFY" -eq 0 ]]; then
  if ! codesign --verify --deep --strict "$APP" 2>/dev/null; then
    echo "error: $APP 未通过 codesign --verify --deep --strict，请重新执行 bundle-app.sh" >&2
    exit 1
  fi
  if [[ -z "$AUTHORITY" ]]; then
    echo "error: $APP 没有签名方（ad-hoc 或未签名），不可分发；请用固定证书重新签名（见 bundle-app.sh）" >&2
    exit 1
  fi
fi

# ── 下载地址与更新说明 ─────────────────────────────────────────────────────────
BASE_URL="${BASE_URL:-$REPO_GITHUB/releases/download/v$VERSION}"
BASE_URL="${BASE_URL%/}"
RELEASE_URL="${RELEASE_URL:-$REPO_GITHUB/releases/tag/v$VERSION}"
# 注意：变量后紧跟全角标点必须写成 ${VAR}，否则 macOS 自带的 /bin/bash 3.2 会把 UTF-8 首字节并入变量名。
NOTES="${NOTES:-${CLIPFORGE_RELEASE_NOTES:-ClipForge ${VERSION}（build ${BUILD}）}}"

# ── 输出目录：旧产物移入废纸篓（加时间戳避免同名覆盖），不做 rm -rf ──────────────
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
ZIP_NAME="ClipForge-$VERSION-$ARCH.zip"
ZIP="$OUT_DIR/$ZIP_NAME"
SUMS="$OUT_DIR/SHA256SUMS.txt"
MANIFEST="$OUT_DIR/update-manifest.json"
TS="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$HOME/.Trash"
for old in "$ZIP" "$SUMS" "$MANIFEST"; do
  [[ -e "$old" ]] && mv "$old" "$HOME/.Trash/$(basename "$old")-$TS"
done

# ── 打包 + 校验和 ───────────────────────────────────────────────────────────────
echo "==> ditto -c -k --sequesterRsrc --keepParent \"$APP\""
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
ZIP_SIZE="$(wc -c < "$ZIP" | tr -d ' ')"
ZIP_SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
[[ "$ZIP_SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "error: SHA-256 计算异常：$ZIP_SHA" >&2; exit 1; }
# 清单覆盖本次 .zip 与目录内同版本 .dmg；没有 .dmg 时 nullglob 让通配符展开为空。
( cd "$OUT_DIR" && shopt -s nullglob && shasum -a 256 "$ZIP_NAME" "ClipForge-$VERSION"*.dmg ) > "$SUMS"

# ── update-manifest.json：字段严格匹配 proposal.md（python3 负责 JSON 转义）──────────
python3 - "$MANIFEST" "$VERSION" "$BUILD" "$RELEASE_URL" "$NOTES" "$ZIP_NAME" "$ARCH" \
  "$BASE_URL/$ZIP_NAME" "$ZIP_SIZE" "$ZIP_SHA" <<'PY'
import json
import sys
from datetime import datetime, timezone

out, version, build, release_url, notes, name, arch, url, size, sha256 = sys.argv[1:]
manifest = {
    "version": version,
    "build": build,
    "publishedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "notes": notes,
    "releaseURL": release_url,
    "assets": [{"name": name, "arch": arch, "kind": "zip", "url": url, "size": int(size), "sha256": sha256}],
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

echo "==> 已生成 ${ZIP}（$(du -h "$ZIP" | awk '{print $1}')，$ZIP_SIZE bytes）"
echo "==> SHA-256 $ZIP_SHA"
echo "==> 校验和 $SUMS"
cat "$SUMS"
echo "==> 清单 $MANIFEST"
cat "$MANIFEST"
echo "==> 来源 $APP · 签名方 ${AUTHORITY:-未校验} · 版本 ${VERSION}（build ${BUILD}）· 架构 $ARCH"
