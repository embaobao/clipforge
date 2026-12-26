#!/usr/bin/env bash
# 构建并永久签名 ClipForgeNative（支持 --install 原地安装到 /Applications/ClipForge.app 并确保本机仅保留一个 App）。
# 强制使用钥匙串中固定自签证书 "ClipForge Dev"（与老版本一致），保证每次重编 designated requirement 恒定，
# 避免 ad-hoc 随机 CDHash 导致 macOS TCC（辅助功能 / 提醒事项 / 屏幕录制）反复要求重新授权。
# 绝不写入 crates/clipforge-core、src-tauri 或 ~/Library/Application Support/ClipForge。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PKG_ROOT"

INSTALL_SINGLE=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL_SINGLE=1 ;;
    *)
      echo "error: 未知参数：$arg（支持 --install）" >&2
      exit 2
      ;;
  esac
done

APP_NAME="ClipForgeNative"
BUNDLE_ID="dev.clipforge.native"
SIGN_IDENTITY="${CLIPFORGE_SIGN_IDENTITY:-ClipForge Dev}"
DIST_APP="$PKG_ROOT/dist/$APP_NAME.app"
INSTALL_APP="/Applications/ClipForge.app"
TARGET_APP="$DIST_APP"

if [[ "$INSTALL_SINGLE" -eq 1 ]]; then
  TARGET_APP="$INSTALL_APP"
fi

# 校验稳定签名证书存在：缺失时直接报错，绝不静默降级为 ad-hoc 导致 TCC 反复失效。
if ! security find-identity -v -p codesigning | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "error: 未在钥匙串中找到代码签名证书 \"$SIGN_IDENTITY\"（可通过 CLIPFORGE_SIGN_IDENTITY 指定）。" >&2
  echo "       为避免 ad-hoc 重签导致 macOS 权限反复失效，已中止打包。" >&2
  exit 1
fi

echo "==> swift build -c release"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

if [[ ! -x "$BIN_DIR/$APP_NAME" ]]; then
  echo "error: 未找到 release 可执行文件：$BIN_DIR/$APP_NAME" >&2
  exit 1
fi

STAGE_APP="$(mktemp -d "${TMPDIR:-/tmp}/clipforge-stage.XXXXXX")/ClipForge.app"
cleanup_stage() {
  local stage_root
  stage_root="$(dirname "$STAGE_APP")"
  [[ -d "$stage_root" ]] && mv "$stage_root" "$HOME/.Trash/$(basename "$stage_root")-$(date +%s)" 2>/dev/null || true
}
trap cleanup_stage EXIT

mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$STAGE_APP/Contents/MacOS/$APP_NAME"
chmod +x "$STAGE_APP/Contents/MacOS/$APP_NAME"
cp "$PKG_ROOT/Resources/Info.plist" "$STAGE_APP/Contents/Info.plist"
cp "$PKG_ROOT/Resources/AppIcon.icns" "$STAGE_APP/Contents/Resources/AppIcon.icns"
cp "$PKG_ROOT/Resources/MenuBarTemplate.png" "$STAGE_APP/Contents/Resources/MenuBarTemplate.png"
cp "$PKG_ROOT/Resources/MenuBarTemplate@2x.png" "$STAGE_APP/Contents/Resources/MenuBarTemplate@2x.png"

# SwiftPM 资源包（含 Resources/ 图标与模板图）：优先从 bin 目录复制，缺失时兜底查找 .build。
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"
if [[ -d "$RESOURCE_BUNDLE" ]]; then
  cp -R "$RESOURCE_BUNDLE" "$STAGE_APP/Contents/Resources/"
else
  FOUND="$(find "$PKG_ROOT/.build" -maxdepth 4 -type d -name "${APP_NAME}_${APP_NAME}.bundle" -print -quit)"
  if [[ -n "$FOUND" ]]; then
    cp -R "$FOUND" "$STAGE_APP/Contents/Resources/"
  else
    echo "warning: 未找到 SwiftPM 资源包 ${APP_NAME}_${APP_NAME}.bundle（App 仍可通过内置 Resources 兜底加载）" >&2
  fi
fi

echo "==> codesign --sign \"$SIGN_IDENTITY\" (stable TCC requirement)"
codesign \
  --force \
  --deep \
  --sign "$SIGN_IDENTITY" \
  --options runtime \
  --timestamp=none \
  --identifier "$BUNDLE_ID" \
  --requirements "=designated => identifier \"${BUNDLE_ID}\"" \
  "$STAGE_APP"
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"
echo "==> designated requirement:"
codesign -d -r- "$STAGE_APP" 2>&1 | sed -n '1,4p'

TS="$(date +%Y%m%d-%H%M%S)"
if [[ "$INSTALL_SINGLE" -eq 1 ]]; then
  # 原子替换 /Applications/ClipForge.app，并把旧版与重复 dist 包移入废纸篓（保持本机唯一 App）。
  if [[ -d "$INSTALL_APP" ]]; then
    mv "$INSTALL_APP" "$HOME/.Trash/ClipForge-prev-$TS.app"
  fi
  mv "$STAGE_APP" "$INSTALL_APP"
  if [[ -d "$DIST_APP" ]]; then
    mv "$DIST_APP" "$HOME/.Trash/ClipForgeNative-dist-$TS.app"
  fi
  # 若有旧的 ClipForgeNative.app 残留于 /Applications，一并移入废纸篓。
  if [[ -d "/Applications/ClipForgeNative.app" ]]; then
    mv "/Applications/ClipForgeNative.app" "$HOME/.Trash/ClipForgeNative-apps-$TS.app"
  fi
else
  mkdir -p "$PKG_ROOT/dist"
  if [[ -d "$DIST_APP" ]]; then
    mv "$DIST_APP" "$HOME/.Trash/ClipForgeNative-dist-$TS.app"
  fi
  mv "$STAGE_APP" "$DIST_APP"
fi

# 刷新 LaunchServices 登记并更新 mtime，确保 Finder / Spotlight / 系统设置立即加载新 AppIcon.icns。
touch "$TARGET_APP"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
fi

SIZE="$(du -sh "$TARGET_APP" | awk '{print $1}')"
echo "==> 已生成并永久签名 $TARGET_APP ($SIZE)"
