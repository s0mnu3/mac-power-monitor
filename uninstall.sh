#!/usr/bin/env bash
set -euo pipefail

UID_NUM="$(id -u)"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLUGIN_DIR="$HOME/.gemini/config/plugins/mac-power"
DATA_DIR="$HOME/Library/Application Support/MacPowerStats"

echo "==> 停止并移除 launchd 后台守护进程..."
LABEL="com.mac-power-monitor.daemon"
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$LAUNCH_AGENTS_DIR/${LABEL}.plist"

echo "==> 移除 Antigravity 插件目录 ($PLUGIN_DIR)..."
rm -rf "$PLUGIN_DIR"

if [ "${1:-}" = "--purge-data" ]; then
  echo "==> 清理历史能耗数据库 ($DATA_DIR)..."
  rm -rf "$DATA_DIR"
  echo "✅ 已彻底卸载插件与所有历史数据。"
else
  echo "✅ 已卸载插件与后台采集服务（历史数据库已保留于 $DATA_DIR，如需清理请执行 ./uninstall.sh --purge-data）。"
fi
