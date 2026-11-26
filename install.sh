#!/usr/bin/env bash
# One-command installer / uninstaller for Antigravity Token Monitor (macOS & Linux).
# Usage:
#   ./install.sh                # install from local checkout
#   ./install.sh --uninstall    # stop HUD and remove installed plugin
#   REPO_URL=https://github.com/<user>/<repo>.git bash <(curl -fsSL ...)
set -euo pipefail

PLUGIN_DIR="$HOME/.gemini/config/plugins/agy-token-monitor"
DATA_DIR="$HOME/.gemini/antigravity/plugin_data/agy-token-monitor"

if [ "${1:-}" = "--uninstall" ]; then
  if [ -x "$PLUGIN_DIR/bin/hud.sh" ]; then
    "$PLUGIN_DIR/bin/hud.sh" stop || true
  fi
  rm -rf "$PLUGIN_DIR"
  echo "✅ 已卸载 agy-token-monitor（保留配置文件于 $DATA_DIR）"
  exit 0
fi

if ! command -v node >/dev/null 2>&1; then
  echo "❌ 未检测到 Node.js，请先安装 Node.js >= 18: https://nodejs.org" >&2
  exit 1
fi

NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
if [ "$NODE_MAJOR" -lt 18 ]; then
  echo "❌ 当前 Node.js 版本为 v$NODE_MAJOR，需要 >= 18" >&2
  exit 1
fi

WORK_DIR=""
CLEANUP_DIR=""

if [ -f "./build.mjs" ] && [ -f "./package.json" ]; then
  WORK_DIR="$(pwd)"
elif [ -n "${REPO_URL:-}" ]; then
  CLEANUP_DIR="$(mktemp -d)"
  echo "⬇ 正在克隆仓库 $REPO_URL ..."
  git clone --depth 1 "$REPO_URL" "$CLEANUP_DIR/repo"
  WORK_DIR="$CLEANUP_DIR/repo"
else
  echo "❌ 请在项目根目录运行 ./install.sh，或通过 REPO_URL=<git-url> 指定仓库地址。" >&2
  exit 1
fi

trap '[ -n "$CLEANUP_DIR" ] && rm -rf "$CLEANUP_DIR"' EXIT

cd "$WORK_DIR"
echo "📦 正在安装依赖..."
npm install --no-audit --no-fund
echo "🔨 正在构建并安装插件..."
npm run build

if [ "$(uname -s)" = "Darwin" ] && [ -x "$PLUGIN_DIR/bin/hud.sh" ]; then
  "$PLUGIN_DIR/bin/hud.sh" restart || true
fi

echo ""
echo "✅ 安装完成！插件已安装到: $PLUGIN_DIR"
echo "👉 在 Antigravity 右侧面板点击「+」→「Token 监视器」即可打开（无需重启）。"
