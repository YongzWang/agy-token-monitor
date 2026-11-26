#!/usr/bin/env bash
# Manage the native macOS Token Monitor HUD (Menu Bar + Floating Overlay).
# Usage: hud.sh [start|stop|restart|status]
set -euo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$DIR/bin/agy-token-hud"
DATA_DIR="${TOKEN_MONITOR_DATA_DIR:-$HOME/.gemini/antigravity/plugin_data/agy-token-monitor}"
PID_FILE="$DATA_DIR/hud.pid"

read_pid() {
  if [ -f "$PID_FILE" ]; then
    local pid
    pid="$(tr -d '[:space:]' < "$PID_FILE")"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      echo "$pid"
      return 0
    fi
  fi
  return 1
}

cmd="${1:-status}"
case "$cmd" in
  start)
    if pid="$(read_pid)"; then
      kill -USR1 "$pid" 2>/dev/null || true
      echo "agy-token-hud 已在运行 (PID $pid)，已发送配置重载信号"
    else
      mkdir -p "$DATA_DIR"
      nohup "$BIN" --data-dir "$DATA_DIR" >/dev/null 2>&1 &
      echo "agy-token-hud 已启动 (PID $!)"
    fi
    ;;
  stop)
    if pid="$(read_pid)"; then
      kill -TERM "$pid" 2>/dev/null || true
      echo "agy-token-hud 已停止 (PID $pid)"
    else
      echo "agy-token-hud 未运行"
    fi
    ;;
  restart)
    "$0" stop
    sleep 0.5
    "$0" start
    ;;
  status)
    if pid="$(read_pid)"; then
      echo "running (PID $pid)"
    else
      echo "stopped"
    fi
    ;;
  *)
    echo "用法: $0 {start|stop|restart|status}" >&2
    exit 1
    ;;
esac
