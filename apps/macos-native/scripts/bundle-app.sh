#!/usr/bin/env bash
# 构建独立正式版 ClipForgeNative.app：仅在 apps/macos-native/dist 内组装并 ad-hoc 签名，
# 绝不写入 /Applications/ClipForge.app、crates/clipforge-core、src-tauri 或 ~/Library/Application Support/ClipForge。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PKG_ROOT"

APP_NAME="ClipForgeNative"
APP="$PKG_ROOT/dist/$APP_NAME.app"

echo "==> swift build -c release"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

if [[ ! -x "$BIN_DIR/$APP_NAME" ]]; then
  echo "error: 未找到 release 可执行文件：$BIN_DIR/$APP_NAME" >&2
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
chmod +x "$APP/Contents/MacOS/$APP_NAME"
cp "$PKG_ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$PKG_ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$PKG_ROOT/Resources/MenuBarTemplate.png" "$APP/Contents/Resources/MenuBarTemplate.png"
cp "$PKG_ROOT/Resources/MenuBarTemplate@2x.png" "$APP/Contents/Resources/MenuBarTemplate@2x.png"

# SwiftPM 资源包（含 Resources/ 图标与模板图）：优先从 bin 目录复制，缺失时兜底查找 .build。
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"
if [[ -d "$RESOURCE_BUNDLE" ]]; then
  cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/"
else
  FOUND="$(find "$PKG_ROOT/.build" -maxdepth 4 -type d -name "${APP_NAME}_${APP_NAME}.bundle" -print -quit)"
  if [[ -n "$FOUND" ]]; then
    cp -R "$FOUND" "$APP/Contents/Resources/"
  else
    echo "warning: 未找到 SwiftPM 资源包 ${APP_NAME}_${APP_NAME}.bundle（App 仍可通过内置 Resources 兜底加载）" >&2
  fi
fi

echo "==> codesign --force --deep --sign -"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

SIZE="$(du -sh "$APP" | awk '{print $1}')"
echo "==> 已生成 $APP ($SIZE)"
