#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_DIR="/Applications"
if [ ! -w "$TARGET_DIR" ]; then
  TARGET_DIR="$HOME/Applications"
  mkdir -p "$TARGET_DIR"
fi
TARGET_APP="$TARGET_DIR/MacPowerBar.app"

"$REPO_DIR/build.sh"

echo "==> 停止旧版 MacPowerBar（如有）..."
pkill -x MacPowerBar 2>/dev/null || true
sleep 1

echo "==> 安装到 $TARGET_APP ..."
rm -rf "$TARGET_APP"
cp -R "$REPO_DIR/dist/MacPowerBar.app" "$TARGET_APP"

echo "==> 启动 MacPowerBar ..."
open "$TARGET_APP"

echo ""
echo "✅ 已安装并启动 $TARGET_APP"
echo "   顶部状态栏将显示实时功耗（点击展开完整面板，右键菜单可开启「开机登录自启」）。"
echo "   历史数据保存于：$HOME/Library/Application Support/MacPowerStats/power.db"
