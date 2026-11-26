#!/usr/bin/env bash
# One-line installer / uninstaller for Antigravity Token Monitor (macOS & Linux).
# Remote install:
#   curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.sh | bash
# Uninstall:
#   curl -fsSL https://raw.githubusercontent.com/YongzWang/agy-token-monitor/main/install.sh | bash -s -- --uninstall
set -euo pipefail

REPO_SLUG="${REPO_SLUG:-YongzWang/agy-token-monitor}"
REPO_URL="${REPO_URL:-https://github.com/${REPO_SLUG}.git}"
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

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

install_from_local() {
  echo "📦 正在安装依赖并从本地构建..."
  npm install --no-audit --no-fund
  npm run build
}

install_from_release() {
  local os_name arch_name asset url
  os_name="$(uname -s)"
  arch_name="$(uname -m)"

  if [ "$os_name" = "Darwin" ] && [ "$arch_name" = "arm64" ]; then
    asset="agy-token-monitor-darwin-arm64.tar.gz"
  elif [ "$os_name" = "Linux" ]; then
    asset="agy-token-monitor-linux-x64.tar.gz"
  else
    return 1
  fi

  url="https://github.com/${REPO_SLUG}/releases/latest/download/${asset}"
  echo "⬇ 正在下载预编译包 (${asset})..."
  if ! curl -fsSL "$url" -o "$TMP_DIR/$asset" 2>/dev/null; then
    return 1
  fi

  if [ -x "$PLUGIN_DIR/bin/hud.sh" ]; then
    "$PLUGIN_DIR/bin/hud.sh" stop || true
  fi
  rm -rf "$PLUGIN_DIR"
  mkdir -p "$PLUGIN_DIR"
  tar -xzf "$TMP_DIR/$asset" -C "$PLUGIN_DIR"
  chmod +x "$PLUGIN_DIR/bin/hud.sh" 2>/dev/null || true
  chmod +x "$PLUGIN_DIR/bin/agy-token-hud" 2>/dev/null || true
  return 0
}

install_from_source() {
  if ! command -v git >/dev/null 2>&1; then
    echo "❌ 预编译包不可用且未检测到 git，无法回退源码构建。" >&2
    exit 1
  fi
  echo "⬇ 正在从源码拉取并构建..."
  git clone --depth 1 "$REPO_URL" "$TMP_DIR/repo"
  (cd "$TMP_DIR/repo" && npm install --no-audit --no-fund && npm run build)
}

if [ -f "./build.mjs" ] && [ -f "./package.json" ]; then
  install_from_local
elif install_from_release; then
  echo "✨ 预编译包安装成功"
else
  echo "ℹ 未找到对应预编译包，自动切换为源码构建..."
  install_from_source
fi

if [ "$(uname -s)" = "Darwin" ] && [ -x "$PLUGIN_DIR/bin/hud.sh" ]; then
  "$PLUGIN_DIR/bin/hud.sh" restart || true
fi

echo ""
echo "✅ 安装完成！插件已安装到: $PLUGIN_DIR"
echo "👉 在 Antigravity 右侧面板点击「+」→「Token 监视器」即可打开（无需重启）。"
