#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$HOME/.gemini/config/plugins/mac-power"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
LABEL="com.mac-power-monitor.daemon"
PLIST_PATH="$LAUNCH_AGENTS_DIR/${LABEL}.plist"
INTERVAL="${MAC_POWER_INTERVAL:-5}"
UID_NUM="$(id -u)"

echo "==> 检查依赖..."
if ! command -v clang >/dev/null 2>&1; then
  echo "错误：未找到 clang，请先运行 xcode-select --install" >&2
  exit 1
fi

PYTHON_BIN="$(command -v python3 || true)"
if [ -z "$PYTHON_BIN" ]; then
  echo "错误：未找到 python3" >&2
  exit 1
fi
echo "    clang: $(command -v clang)"
echo "    python3: $PYTHON_BIN"

echo "==> 安装 Antigravity 插件文件到 $PLUGIN_DIR ..."
mkdir -p "$PLUGIN_DIR/bin" "$PLUGIN_DIR/ui" "$PLUGIN_DIR/assets" "$PLUGIN_DIR/skills/mac-power" "$PLUGIN_DIR/src"

cp "$REPO_DIR/plugin/plugin.json" "$PLUGIN_DIR/plugin.json"
cp "$REPO_DIR/plugin/README.md" "$PLUGIN_DIR/README.md"
cp "$REPO_DIR/plugin/assets/logo.svg" "$PLUGIN_DIR/assets/logo.svg"
cp "$REPO_DIR/plugin/bin/mcp-server.py" "$PLUGIN_DIR/bin/mcp-server.py"
cp "$REPO_DIR/plugin/ui/app.html" "$PLUGIN_DIR/ui/app.html"
cp "$REPO_DIR/plugin/skills/mac-power/SKILL.md" "$PLUGIN_DIR/skills/mac-power/SKILL.md"
cp "$REPO_DIR/daemon/mac_power_daemon.m" "$PLUGIN_DIR/src/mac_power_daemon.m"
chmod +x "$PLUGIN_DIR/bin/mcp-server.py"

# 写入绑定本机绝对路径 python3 的 mcp_config.json（避免 GUI 进程 PATH 缺失）
cat > "$PLUGIN_DIR/mcp_config.json" <<EOF
{
  "mcpServers": {
    "monitor": {
      "command": "${PYTHON_BIN}",
      "args": ["\${PLUGIN_ROOT}/bin/mcp-server.py"]
    }
  }
}
EOF

echo "==> 编译原生功耗采集守护进程 mac-power-daemon ..."
clang -O2 -Wall -Wextra -fobjc-arc -framework Foundation -framework IOKit -lsqlite3 \
  "$REPO_DIR/daemon/mac_power_daemon.m" \
  -o "$PLUGIN_DIR/bin/mac-power-daemon.new"
mv "$PLUGIN_DIR/bin/mac-power-daemon.new" "$PLUGIN_DIR/bin/mac-power-daemon"
chmod +x "$PLUGIN_DIR/bin/mac-power-daemon"

echo "==> 注册并启动 launchd 后台守护进程 ($LABEL)..."
mkdir -p "$LAUNCH_AGENTS_DIR" "$HOME/Library/Logs"

sed \
  -e "s|__LABEL__|${LABEL}|g" \
  -e "s|__DAEMON_BIN__|${PLUGIN_DIR}/bin/mac-power-daemon|g" \
  -e "s|__INTERVAL__|${INTERVAL}|g" \
  -e "s|__HOME__|${HOME}|g" \
  "$REPO_DIR/launchd/com.mac-power-monitor.daemon.plist.template" > "$PLIST_PATH"

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH" 2>/dev/null || launchctl kickstart -k "gui/$UID_NUM/$LABEL"

echo ""
echo "✅ 安装完成！"
echo "   - 后台采集服务：$LABEL（每 ${INTERVAL}s 采样，关闭 Antigravity 也会继续记录）"
echo "   - 数据文件：$HOME/Library/Application Support/MacPowerStats/power.db"
echo "   - 插件目录：$PLUGIN_DIR"
echo ""
echo "打开 Antigravity 后，可在右侧边栏 '+' 菜单或左侧导航栏打开「Mac 能耗」面板。"
