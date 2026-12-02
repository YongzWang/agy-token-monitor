#!/usr/bin/env bash
set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
  echo "❌ agy-token-monitor 仅支持 macOS (Darwin)" >&2
  exit 1
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "❌ 未检测到 swiftc，请先安装 Xcode Command Line Tools：" >&2
  echo "   xcode-select --install" >&2
  exit 1
fi

REPO_SLUG="${REPO_SLUG:-YongzWang/agy-token-monitor}"
REPO_URL="${REPO_URL:-https://github.com/${REPO_SLUG}.git}"
LABEL="com.agy.token-monitor"
BIN_DIR="$HOME/.local/bin"
BIN_PATH="$BIN_DIR/agy-token-monitor"
CFG_DIR="$HOME/.config/agy-token-monitor"
LOG_PATH="$CFG_DIR/agy-token-monitor.log"
LAUNCH_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_DIR/${LABEL}.plist"

TMP_DIR=""
cleanup() {
  if [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

SRC_ROOT=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  CANDIDATE="$(cd "$SCRIPT_DIR/.." && pwd)"
  if [ -f "$CANDIDATE/src/AgyTokenMonitor.swift" ] && [ -f "$CANDIDATE/launchd/com.agy.token-monitor.plist.template" ]; then
    SRC_ROOT="$CANDIDATE"
  fi
fi

if [ -z "$SRC_ROOT" ] && [ -f "./src/AgyTokenMonitor.swift" ] && [ -f "./launchd/com.agy.token-monitor.plist.template" ]; then
  SRC_ROOT="$(pwd)"
fi

if [ -z "$SRC_ROOT" ]; then
  if ! command -v git >/dev/null 2>&1; then
    echo "❌ 未找到本地源码且系统未安装 git，无法拉取仓库。" >&2
    exit 1
  fi
  TMP_DIR="$(mktemp -d)"
  echo "⬇ 正在拉取源码仓库 (${REPO_URL})..."
  git clone --depth 1 "$REPO_URL" "$TMP_DIR/repo"
  SRC_ROOT="$TMP_DIR/repo"
fi

mkdir -p "$BIN_DIR" "$CFG_DIR" "$LAUNCH_DIR"

echo "🔨 正在编译 agy-token-monitor..."
swiftc -O -framework AppKit -framework Foundation \
  "$SRC_ROOT/src/AgyTokenMonitor.swift" \
  -o "$BIN_PATH"
chmod +x "$BIN_PATH"

sed \
  -e "s|__LABEL__|${LABEL}|g" \
  -e "s|__BIN_PATH__|${BIN_PATH}|g" \
  -e "s|__LOG_PATH__|${LOG_PATH}|g" \
  "$SRC_ROOT/launchd/com.agy.token-monitor.plist.template" > "$PLIST_PATH"

UID_NUM="$(id -u)"
launchctl bootout "gui/${UID_NUM}/${LABEL}" 2>/dev/null || true

if pgrep -f "$BIN_PATH" >/dev/null 2>&1; then
  pkill -f "$BIN_PATH" || true
  for _ in 1 2 3 4 5; do
    if ! pgrep -f "$BIN_PATH" >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done
fi

launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH"

echo "✅ 安装并启动成功！"
echo "   - 可执行文件: $BIN_PATH"
echo "   - LaunchAgent: $PLIST_PATH"
echo "   - 配置目录: $CFG_DIR"
