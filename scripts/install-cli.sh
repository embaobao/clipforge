#!/usr/bin/env bash
# ClipForge CLI 一键安装/更新脚本。
# 职责：可选编译原生 clipforge / clipforge-mcp，原子安装到前缀目录，同步 Agent Skill，或生成可分发的 .tgz 包。
# 绝不修改真实 /etc/hosts 或用户业务数据。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CORE_DIR="${REPO_ROOT}/crates/clipforge-core"
PKG_DIR="${REPO_ROOT}/packages/clipforge-cli"
SKILL_SRC="${REPO_ROOT}/.agents/skills/clipforge-hosts"

PREFIX="${HOME}/.local/bin"
INSTALL_SKILL=0
PACK=0
CHECK_ONLY=0
SKIP_BUILD=0

usage() {
  cat <<'EOF'
用法：bash scripts/install-cli.sh [选项]

选项：
  --prefix <dir>    安装目录（默认 $HOME/.local/bin）
  --install-skill   同步 SKILL.md 到 ~/.agents/skills/clipforge-hosts
  --pack            在 packages/clipforge-cli 生成可分发的 .tgz 到 dist/
  --check           检查已安装二进制、PATH 与 clipforge version --json
  --skip-build      跳过 cargo build，仅安装已有 release 二进制
  -h, --help        显示本帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix)
      [[ $# -ge 2 ]] || { echo "错误：--prefix 需要目录参数" >&2; exit 2; }
      PREFIX="$2"; shift 2 ;;
    --install-skill) INSTALL_SKILL=1; shift ;;
    --pack) PACK=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage >&2; exit 2 ;;
  esac
done

# 原子安装单个二进制：先写临时文件再 mv 替换，避免半截文件。
install_bin() {
  local src="$1" dst_dir="$2" name="$3"
  if [[ ! -x "$src" ]]; then
    echo "未找到可执行文件：$src" >&2
    return 1
  fi
  mkdir -p "$dst_dir"
  local tmp="$dst_dir/.${name}.tmp.$$"
  install -m 755 "$src" "$tmp"
  mv -f "$tmp" "$dst_dir/${name}"
  echo "已安装：$dst_dir/${name}"
}

sync_skill() {
  local dst_dir="${HOME}/.agents/skills/clipforge-hosts"
  if [[ ! -f "${SKILL_SRC}/SKILL.md" ]]; then
    echo "未找到 Skill 源文件：${SKILL_SRC}/SKILL.md" >&2
    return 1
  fi
  mkdir -p "$dst_dir"
  local tmp="${dst_dir}/.SKILL.md.tmp.$$"
  cp "${SKILL_SRC}/SKILL.md" "$tmp"
  mv -f "$tmp" "${dst_dir}/SKILL.md"
  echo "已同步 Skill：${dst_dir}/SKILL.md"
}

pack_pkg() {
  if [[ ! -f "${PKG_DIR}/package.json" ]]; then
    echo "未找到包目录：${PKG_DIR}" >&2
    return 1
  fi
  mkdir -p "${PKG_DIR}/dist"
  (cd "$PKG_DIR" && npm pack --pack-destination dist)
  echo "已生成压缩包：${PKG_DIR}/dist/"
}

path_hint() {
  case ":${PATH}:" in
    *":${PREFIX}:"*) ;;
    *) echo "提示：${PREFIX} 不在 PATH 中，请追加：export PATH=\"${PREFIX}:\$PATH\"" ;;
  esac
}

do_check() {
  local rc=0
  for name in clipforge clipforge-mcp; do
    local p="${PREFIX}/${name}"
    if [[ -x "$p" ]]; then
      echo "OK  ${name}: ${p}"
    elif command -v "$name" >/dev/null 2>&1; then
      echo "OK  ${name}: $(command -v "$name")"
    else
      echo "缺失 ${name}（未在 ${PREFIX} 或 PATH 中找到）" >&2
      rc=1
    fi
  done
  path_hint
  if command -v clipforge >/dev/null 2>&1; then
    echo "--- clipforge version --json ---"
    clipforge version --json || rc=1
  else
    echo "clipforge 不可直接执行，无法运行 version --json" >&2
    rc=1
  fi
  return "$rc"
}

if [[ $CHECK_ONLY -eq 1 ]]; then
  do_check
  exit $?
fi

if [[ $PACK -eq 1 ]]; then
  pack_pkg
fi

if [[ $SKIP_BUILD -eq 0 ]]; then
  echo "编译原生二进制（cargo build --release）..."
  (cd "$CORE_DIR" && cargo build --release --bin clipforge --bin clipforge-mcp)
fi

RELEASE_DIR="${CORE_DIR}/target/release"
install_bin "${RELEASE_DIR}/clipforge" "$PREFIX" "clipforge"
if [[ -x "${RELEASE_DIR}/clipforge-mcp" ]]; then
  install_bin "${RELEASE_DIR}/clipforge-mcp" "$PREFIX" "clipforge-mcp"
else
  echo "跳过 clipforge-mcp（未找到 ${RELEASE_DIR}/clipforge-mcp）"
fi

if [[ $INSTALL_SKILL -eq 1 ]]; then
  sync_skill
fi

path_hint
echo "完成。运行 clipforge --help 查看用法。"
