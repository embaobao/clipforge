#!/usr/bin/env bash
# 在 bundle-app.sh 的稳定签名基础上生成可分发的 ClipForge-2.0.dmg。
# 复用同一把钥匙串证书 "ClipForge Dev"（或 CLIPFORGE_SIGN_IDENTITY 指定的 Developer ID），
# 不重新签名、不改 designated requirement；只做「拷贝 → hdiutils 打包 → 校验 → 可选 notarize」。
# 绝不写入 /Applications、crates/、src-tauri 或 ~/Library/Application Support/*。
#
# 用法：
#   bash apps/macos-native/scripts/build-release-dmg.sh            # 产物到 apps/macos-native/release/
#   CLIPFORGE_NOTARIZE=1 bash apps/macos-native/scripts/build-release-dmg.sh   # 额外提交公证并 staple
#
# 前置：已执行 bundle-app.sh（dist/ClipForgeNative.app 存在且签名有效）。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PKG_ROOT"

APP_NAME="ClipForgeNative"
BUNDLE_ID="dev.clipforge.native"
SIGN_IDENTITY="${CLIPFORGE_SIGN_IDENTITY:-ClipForge Dev}"
SRC_APP="$PKG_ROOT/dist/$APP_NAME.app"
OUT_DIR="$PKG_ROOT/release"
VOL_NAME="ClipForge"
BACKGROUND_COLOR="#f4f4f4"   # 与 pi.dev 式黑白对比的中性工具风格一致，不绑定某一平台视觉

# 版本号直接读 Info.plist，避免与 CFBundleShortVersionString 脱节。
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PKG_ROOT/Resources/Info.plist" | tr -d '[:space:]')"
[[ -n "$VERSION" ]] || { echo "error: 无法从 Resources/Info.plist 读取 CFBundleShortVersionString" >&2; exit 1; }
DMG="$OUT_DIR/ClipForge-$VERSION.dmg"
CHECKSUMS="$OUT_DIR/SHA256SUMS.txt"

# ── 前置校验：源 .app 必须已由 bundle-app.sh 稳定签名 ─────────────────────────────
if [[ ! -d "$SRC_APP" ]]; then
  echo "error: 未找到 $SRC_APP，请先执行：bash apps/macos-native/scripts/bundle-app.sh" >&2
  exit 1
fi
if ! codesign --verify --deep --strict "$SRC_APP" 2>/dev/null; then
  echo "error: $SRC_APP 签名校验失败，请重新运行 bundle-app.sh" >&2
  exit 1
fi
SIGNED_BY="$(codesign -dvv "$SRC_APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ "$SIGNED_BY" != "$SIGN_IDENTITY" ]]; then
  echo "error: $SRC_APP 的签名方为 \"$SIGNED_BY\"，与目标 \"$SIGN_IDENTITY\" 不一致；请用对应证书重新 bundle" >&2
  exit 1
fi

# ── 准备输出目录：旧产物移入废纸篓而非 rm ────────────────────────────────────────
mkdir -p "$OUT_DIR"
TS="$(date +%Y%m%d-%H%M%S)"
for old in "$DMG" "$CHECKSUMS"; do
  [[ -e "$old" ]] && mv "$old" "$HOME/.Trash/$(basename "$old")-$TS"
done

# ── 暂存目录：/Applications 软链 + 拖拽安装布局 ───────────────────────────────────
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/clipforge-dmg-stage.XXXXXX")"
cleanup_stage() {
  [[ -d "$STAGE" ]] && mv "$STAGE" "$HOME/.Trash/$(basename "$STAGE")-$TS" 2>/dev/null || true
}
trap cleanup_stage EXIT

cp -R "$SRC_APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
# 复制后再校验一次：cp -R 不该破坏签名，但分发前必须确认。
codesign --verify --deep --strict "$STAGE/$APP_NAME.app"

echo "==> hdiutils create (UDZO, $VOL_NAME)"
hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  -fs HFS+ \
  -imagekey zlib-level=9 \
  "$DMG"

# ── 校验：挂载 → 验签 → 卸载 ─────────────────────────────────────────────────────
MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clipforge-dmg-verify.XXXXXX")"
unmount() { hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || true; rmdir "$MOUNT_DIR" 2>/dev/null || true; }
trap 'cleanup_stage; unmount' EXIT
hdiutil attach "$DMG" -mountpoint "$MOUNT_DIR" -quiet -nobrowse
codesign --verify --deep --strict "$MOUNT_DIR/$APP_NAME.app"
spctl --assess --type execute "$MOUNT_DIR/$APP_NAME.app" 2>/dev/null \
  || echo "warning: spctl 未接受（自签证书的预期行为；Developer ID + 公证后应通过）" >&2
hdiutil detach "$MOUNT_DIR" -quiet
rmdir "$MOUNT_DIR" 2>/dev/null || true

# ── SHA256 ────────────────────────────────────────────────────────────────────────
(cd "$OUT_DIR" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$CHECKSUMS")")

# ── 可选公证（需要 Developer ID；自签 "ClipForge Dev" 无法公证）────────────────
if [[ "${CLIPFORGE_NOTARIZE:-0}" == "1" ]]; then
  PROFILE="${CLIPFORGE_NOTARY_KEYCHAIN_PROFILE:?CLIPFORGE_NOTARIZE=1 时必须提供 xcrun notarytool 的 keychain profile 名}"
  echo "==> xcrun notarytool submit --wait"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

SIZE="$(du -sh "$DMG" | awk '{print $1}')"
echo "==> 已生成 $DMG ($SIZE)"
echo "==> 校验和 $CHECKSUMS"
echo "==> 签名方：$SIGNED_BY（designated requirement 见 codesign -d -r-）"
