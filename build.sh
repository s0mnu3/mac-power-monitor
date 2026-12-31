#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_DIR="$REPO_DIR/dist"
APP_BUNDLE="$DIST_DIR/MacPowerBar.app"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
RES_DIR="$APP_BUNDLE/Contents/Resources"

if ! command -v clang >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
  echo "错误：未找到 clang 或 swiftc，请先运行 xcode-select --install" >&2
  exit 1
fi

echo "==> 准备应用包目录 $APP_BUNDLE ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$REPO_DIR/app/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

echo "==> 编译原生后台采集守护进程 mac-power-daemon ..."
clang -O2 -Wall -Wextra -fobjc-arc -framework Foundation -framework IOKit -lsqlite3 \
  "$REPO_DIR/daemon/mac_power_daemon.m" \
  -o "$MACOS_DIR/mac-power-daemon"
chmod +x "$MACOS_DIR/mac-power-daemon"

echo "==> 编译原生 SwiftUI 菜单栏应用 MacPowerBar ..."
swiftc -O -swift-version 5 \
  -framework AppKit -framework SwiftUI -framework UniformTypeIdentifiers -lsqlite3 \
  "$REPO_DIR/app/Sources/PowerDatabase.swift" \
  "$REPO_DIR/app/Sources/DaemonManager.swift" \
  "$REPO_DIR/app/Sources/ChartsView.swift" \
  "$REPO_DIR/app/Sources/DashboardView.swift" \
  "$REPO_DIR/app/Sources/MacPowerBarApp.swift" \
  -o "$MACOS_DIR/MacPowerBar"
chmod +x "$MACOS_DIR/MacPowerBar"

# Ad-hoc 签名以便 macOS 本地顺畅运行
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> 执行冒烟自检 (--smoke)..."
"$MACOS_DIR/MacPowerBar" --smoke

echo ""
echo "✅ 构建完成：$APP_BUNDLE"
echo "   直接运行：open \"$APP_BUNDLE\""
echo "   安装到应用程序目录：./install.sh"
