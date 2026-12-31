#!/usr/bin/env bash
set -euo pipefail

UID_NUM="$(id -u)"
LABEL="com.mac-power-monitor.menubar"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
DATA_DIR="$HOME/Library/Application Support/MacPowerStats"

echo "==> 退出运行中的 MacPowerBar 并移除登录自启项..."
pkill -x MacPowerBar 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$PLIST_PATH"

echo "==> 移除应用包..."
rm -rf "/Applications/MacPowerBar.app" "$HOME/Applications/MacPowerBar.app"

if [ "${1:-}" = "--purge-data" ]; then
  echo "==> 清理历史能耗数据库 (${DATA_DIR})..."
  rm -rf "$DATA_DIR"
  echo "✅ 已彻底卸载 MacPowerBar 及所有历史数据。"
else
  echo "✅ 已卸载 MacPowerBar（历史数据库保留于 ${DATA_DIR}，如需清理请执行 ./uninstall.sh --purge-data）。"
fi
