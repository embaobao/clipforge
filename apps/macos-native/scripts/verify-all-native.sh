#!/usr/bin/env bash
# ClipForge Native v2 一键全栈验收门禁脚本（可反复巡检调用，零副作用）。
# 覆盖：
#   1. Rust release 构建与 cargo test
#   2. C ABI 导出符号数校验（实测 ≥ 48，含 clipforge_core_hosts_dispatch）
#   3. MCP stdio E2E（临时 HOME 隔离，38 工具 / 6 插件 / Hosts 隔离共管）
#   4. Swift debug build 与 swift test
#   5. 新增/核心源文件 500 行门禁
#   6. 历史旧库 clipforge.sqlite 与系统 /etc/hosts 只读哈希前后零变化核验
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$NATIVE_DIR/../.." && pwd)"
CORE_DIR="$REPO_ROOT/crates/clipforge-core"

LEGACY_DB="$HOME/Library/Application Support/ClipForge/clipforge.sqlite"
ETC_HOSTS="/etc/hosts"
snap_file() {
  local p="$1"
  if [[ -f "$p" ]]; then
    shasum -a 256 "$p" | awk '{print $1}'
  else
    echo "MISSING"
  fi
}

LEGACY_BEFORE="$(snap_file "$LEGACY_DB")"
HOSTS_BEFORE="$(snap_file "$ETC_HOSTS")"

echo "==> [1/5] Rust release 构建与 cargo test"
(cd "$CORE_DIR" && cargo build --release && cargo test --quiet)

echo "==> [2/5] C ABI 导出符号校验"
SYMBOLS="$(nm -gU "$CORE_DIR/target/release/libclipforge_core.a" 2>/dev/null | grep " _clipforge_core_" | awk '{print $3}' | sort -u)"
SYM_COUNT="$(echo "$SYMBOLS" | wc -l | tr -d ' ')"
echo "C ABI symbols: $SYM_COUNT"
echo "$SYMBOLS" | grep -q "^_clipforge_core_hosts_dispatch$" || { echo "FAIL: missing clipforge_core_hosts_dispatch" >&2; exit 1; }
[[ "$SYM_COUNT" -ge 48 ]] || { echo "FAIL: expected >=48 symbols, got $SYM_COUNT" >&2; exit 1; }

echo "==> [3/5] MCP 38 工具隔离 E2E"
python3 "$NATIVE_DIR/scripts/verify-mcp-e2e.py"

echo "==> [4/5] Swift build 与 swift test"
(cd "$NATIVE_DIR" && swift build && swift test --quiet)

echo "==> [5/5] 500 行门禁（本次核心模块）"
for f in \
  "$CORE_DIR/src/hosts.rs" \
  "$CORE_DIR/src/hosts_groups.rs" \
  "$CORE_DIR/src/mcp_hosts_tools.rs" \
  "$CORE_DIR/src/ffi_hosts.rs" \
  "$CORE_DIR/src/mcp_registry.rs" \
  "$CORE_DIR/src/plugin_hub.rs" \
  "$NATIVE_DIR/Sources/ClipForgeNative/AppMain.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Models/PrefsTab.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Models/DomainModels.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Services/HostsAuthService.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Services/HostsService.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Views/HostsCodeEditor.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Views/HostsManagerView.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Windows/HostsWindowController.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Views/SettingsHostsSection.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Views/SettingsCenterView.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Windows/PanelManager.swift" \
  "$NATIVE_DIR/Sources/ClipForgeNative/Views/MainPanelView.swift"; do
  lines="$(wc -l < "$f" | tr -d ' ')"
  if [[ "$lines" -gt 500 ]]; then
    echo "FAIL: $f has $lines lines (> 500)" >&2
    exit 1
  fi
  echo "  OK  $lines  ${f#"$REPO_ROOT/"}"
done

LEGACY_AFTER="$(snap_file "$LEGACY_DB")"
HOSTS_AFTER="$(snap_file "$ETC_HOSTS")"
[[ "$LEGACY_BEFORE" == "$LEGACY_AFTER" ]] || { echo "FAIL: legacy DB modified!" >&2; exit 1; }
[[ "$HOSTS_BEFORE" == "$HOSTS_AFTER" ]] || { echo "FAIL: /etc/hosts modified!" >&2; exit 1; }

echo "==> ALL GATES PASS (symbols=$SYM_COUNT, legacy_db & /etc/hosts untouched)"
