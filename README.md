# Mac Power Monitor（Mac 能耗监控 · Antigravity 插件）

免管理员密码（无需 `sudo`）的 **Apple Silicon Mac 实时功耗、休眠能耗与单软件耗电统计** Antigravity 插件，配套极低开销原生后台采集守护进程（关闭 Antigravity 后依然 24 小时连续记录）。

## 核心特性

- **实时硬件功耗监控（5 秒级）**
  - 读取 AppleSMC `PSTR`（整机系统功耗）、`PDTR`（直流输入）、`PHPC`（SoC 芯片域）与芯片温度；
  - 通过 `IOReport` 读取 GPU 实时功耗；
  - 支持一键切换「**整机功耗**」与「**墙插估算**（含电源转换损耗）」，附带 15 分钟实时波形图。
- **日总 / 日均 & 周总 / 周均统计**
  - 今日总能耗（Wh / kWh）、峰值功耗、24 小时分时柱状图与电费估算（可原地自定义电价）；
  - 近 7 天 / 自然周一键切换、每日趋势柱状图与日均参考线。
- **历史耗电日历**
  - 直接选择年份、月份和日期，查看月累计、日均、当天耗电量（Wh / 度）、分时走势和预估电费。
  - 点击周趋势中的柱形可直接打开当天明细。宽屏并排显示日历和明细，窄侧栏上下排列。
- **休眠功耗独立记录，算平均严格分开**
  - 利用 `CLOCK_UPTIME_RAW` 与墙钟差值精准识别休眠窗口，并读取 Apple Silicon PMU 硬件微瓦时累加器（`AccumulatedSystemEnergyConsumed` / `AccumulatedWallEnergyEstimate`）计量休眠真实耗电量；
  - **运行平均功耗**与**休眠平均功耗**严格分开计算与展示，休眠不会稀释运行均值；24h / 7d 图表以双色堆叠柱状图直观区分运行与休眠能耗。
- **单软件（App）能耗排行与历史曲线**
  - 基于 macOS 内核 `rusage_info_v6` 硬件能量计数器（`ri_energy_nj` + `ri_billed_energy`），自动合并各软件的 Helper / Renderer / GPU 子进程；
  - 支持切换 **实时 / 今日 / 本周** 排行与关键词搜索，点击任意软件行可展开近 7 天分时能耗趋势。
- **关闭 Antigravity 也能持续记录**
  - 原生 Objective-C/C 编译的后台守护进程由 macOS `launchd` 托管，实测稳态 CPU 占用约 `0.0%`、内存约 `7–10 MB`，数据持久化至本地 SQLite（WAL 模式）。
- **深度集成 Antigravity**
  - 遵循 MCP Apps（`@modelcontextprotocol/ext-apps`）规范，支持深浅主题自动同步；
  - 同时提供**右侧辅助面板**与**左侧导航全页入口**，并在对话中支持让 AI 直接调用工具排查高耗电软件。

---

## 查看过去某一天的耗电量

打开 **Mac 能耗 → 历史日历**，选择年份、月份，再点击日期。也可以在对话里问「上个月 15 日用了多少度电？运行和休眠各占多少？」。

![历史日历和所选日期的分时耗电量，使用模拟数据](docs/history.png)

- 日历中的数字是当天耗电量（Wh），蓝条长度表示相对当月最高值的比例。点击日期可查看精确到 0.01 Wh 的数值。1 度电等于 1,000 Wh。
- 日期按 Mac 本机时间划分。切换「整机 / 墙插」会同步更新月统计、单日明细和分时图。电费按当前设置的电价估算。
- 「—」表示没有采集记录。月日均仅统计有记录的日期，采集不满一天时只计算已记录时段。历史数据来自长期保留的小时汇总，不受原始采样保留 14 天的限制。
- 概览每 5 秒自动更新。历史日历按需查询，点击「刷新记录」可以更新所选日期的数据。

<details>
<summary>查看新版能耗概览（模拟数据）</summary>

![浅色主题的能耗概览、功耗趋势和软件排行](docs/overview.png)

</details>

## 适用范围与功耗口径说明

### 适用范围
- **已实机验证**：Apple Silicon 台式 Mac（实测 **Mac mini M4 · `Mac16,10`**，macOS 27 / Darwin 26），免 `sudo` 完整可用。
- **MacBook 笔记本说明（未实机验证）**：
  - 整机功耗、SoC/GPU、休眠功耗与单软件能耗逻辑在 Apple Silicon MacBook（M1–M4）上理论通用；
  - **不包含**内置屏幕背光、键盘背光、扬声器、SSD 等单个外设的独立硬件功耗拆解，也尚未在笔记本真机上实测电池充放电面板（仅数据库预留了电量/充电状态字段）。
- **Intel Mac**：部分 AppleSMC / PMU 累加器键名与 Apple Silicon 不同，不保证完整支持。

### 统计的是整机功耗还是 SoC 功耗？
- **主统计口径（日总/日均、周总/周均、电费）= 整机总功耗**：采集自 AppleSMC `PSTR`，包含整台 Mac 内部所有直流负载（SoC 芯片 + 内存 + SSD + 风扇 + 主板 + USB 供电等），**不仅仅是 SoC 功耗**。
- **墙插估算（可一键切换）**：基于硬件 `PowerTelemetryData` 效率比值折算电源转换损耗，更贴近插座电表真实用电。
- **分项副指标**：实时面板同时单独展示 **SoC 芯片域功耗（`PHPC`）**、**GPU 功耗（`IOReport`）** 与芯片温度，方便区分“芯片在忙”还是“外围/基础功耗高”。
- **单软件排行**：底层取自 macOS 内核 `rusage_info_v6` 硬件能量计数器（芯片实测值），并按占比折算整机能耗，两项同步展示。

---

## 架构概览

```text
AppleSMC / IOReport / IOKit PMU / rusage_info_v6 (免 sudo)
                 │
                 ▼  每 5 秒采样（CPU ~0.0%, 内存 ~8 MB）
   mac-power-daemon (launchd 用户级常驻后台)
                 │
                 ▼  SQLite WAL 持久化
 ~/Library/Application Support/MacPowerStats/power.db
                 │
                 ▼  只读查询 + 偏好写入
   MCP Server (plugin/bin/mcp-server.py，零第三方 Python 依赖)
                 │
                 ▼  MCP Apps (ui://mac-power/dashboard.html)
   Antigravity 侧边栏 / 左侧全局视图 / 对话 AI 技能
```

---

## 快速安装

### 环境要求
- macOS（推荐 Apple Silicon M1–M4）
- Xcode Command Line Tools（用于编译原生 `mac-power-daemon`，若未安装可执行 `xcode-select --install`）
- Python 3.9 或更高版本（系统自带或 Conda / Homebrew 均可，无需安装任何第三方 pip 包）
- Google Antigravity

### 一键安装

```bash
git clone https://github.com/s0mnu3/mac-power-monitor.git
cd mac-power-monitor
./install.sh
```

`install.sh` 会自动完成：
1. 编译原生守护进程 `mac-power-daemon`；
2. 将 Antigravity 插件安装到 `~/.gemini/config/plugins/mac-power/`（自动适配本机 `python3` 路径）；
3. 安装并启动用户级 `launchd` 后台采集服务（开机登录自启）。

安装完成后，在 Antigravity 中：
- 点击右侧边栏 **`+` → `Mac 能耗`**，或从左侧导航栏点击 **`Mac 能耗`** 即可查看面板（如桌面端尚未刷新出入口，刷新界面或重启一次 Antigravity 即可）；
- 也可以直接在对话里问：「帮我看看今天电脑用了多少电，哪个软件最费电」。

---

## 常用运维与卸载

查看后台采集器运行状态：
```bash
launchctl print "gui/$(id -u)/com.mac-power-monitor.daemon" | grep -E "state =|pid ="
```

一键卸载（默认保留历史数据库，传入 `--purge-data` 可同时清理数据库）：
```bash
./uninstall.sh
# 或彻底删除历史数据：
./uninstall.sh --purge-data
```

---

## 开发者二次开发（修改前端 UI）

仓库中已内置预打包好的 [plugin/ui/app.html](plugin/ui/app.html)，普通用户安装**不需要 Node.js**。如需修改仪表盘界面并重新打包：

```bash
cd ui-src
npm install
npm run build
```

构建产物会自动输出到 `plugin/ui/app.html`，再运行 `./install.sh` 即可更新本机插件。

历史查询由 MCP 工具 `get_power_history` 提供。传入 `{"month":"2026-11"}` 可查询整月，传入 `{"date":"2026-11-18"}` 可查询指定日期。不传参数时返回本月及最近有记录的一天。返回值中的 `day.has_data` 标记所选日期是否有记录。

在仓库根目录运行后端测试，测试使用临时 SQLite 数据库。

```bash
python3 -m unittest discover -s tests -v
```

---

## 文档与许可

- 详细需求与技术口径记录见 [REQUIREMENTS.md](REQUIREMENTS.md)
- 开源协议：[MIT License](LICENSE)
