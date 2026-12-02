#!/usr/bin/env bash
set -euo pipefail

KEEP_CONFIG=false
for arg in "$@"; do
  case "$arg" in
    --keep-config)
      KEEP_CONFIG=true
      ;;
    -h|--help)
      echo "用法: $0 [--keep-config]"
      echo "  --keep-config  保留 ~/.config/agy-token-monitor 配置目录"
      exit 0
      ;;
    *)
      echo "未知参数: $arg" >&2
      exit 1
      ;;
  esac
done

LABEL="com.agy.token-monitor"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
BIN_PATH="$HOME/.local/bin/agy-token-monitor"
CFG_DIR="$HOME/.config/agy-token-monitor"

launchctl bootout "gui/$(id -u)/${LABEL}" 2>/dev/null || true

if pgrep -f "$BIN_PATH" >/dev/null 2>&1; then
  pkill -f "$BIN_PATH" || true
  for _ in 1 2 3 4 5; do
    if ! pgrep -f "$BIN_PATH" >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done
fi

rm -f "$PLIST_PATH" "$BIN_PATH"

if [ "$KEEP_CONFIG" = true ]; then
  rm -f "$CFG_DIR/agy-token-monitor.pid" "$CFG_DIR/agy-token-monitor.log"
  echo "✅ 已卸载 agy-token-monitor（保留配置文件于 $CFG_DIR）"
else
  rm -rf "$CFG_DIR"
  echo "✅ 已彻底卸载 agy-token-monitor（LaunchAgent、可执行文件及配置已清理）"
fi
