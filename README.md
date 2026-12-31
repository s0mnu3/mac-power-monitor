# MacPowerBar · 独立 macOS 菜单栏能耗监控（`standalone-menubar` 分支）

本分支为 **`mac-power-monitor` 的独立系统原生菜单栏版本**：**完全不依赖 Antigravity、Python 或 Node.js**，以 macOS 系统菜单栏常驻应用（`MacPowerBar.app`，`LSUIElement = true`，不占 Dock 栏）的形式独立运行。

> 如需 Antigravity MCP 插件版本，请切换至 [`main`](https://github.com/s0mnu3/mac-power-monitor/tree/main) 分支。两个版本共用同一个本地 SQLite 数据库（`~/Library/Application Support/MacPowerStats/power.db`），可无缝共享历史记录且自动防重复采样。

---

## 核心特性

- **顶部状态栏常驻实时显示**：状态栏实时展示 `⚡ X.XW`，左键展开原生 SwiftUI 仪表盘（支持一键弹出独立窗口），右键快捷菜单切换整机/墙插口径、开关开机自启或退出。
- **零外部依赖、免 `sudo`**：纯 Swift + SwiftUI + AppKit + 原生 ObjC/C 硬件采集器，仅需 macOS 自带工具链编译，稳态 CPU 占用约 `0.0%`、内存约 `8–15 MB`。
- **整机与墙插双口径**：主统计采集自 AppleSMC `PSTR` 整机直流总功耗，可一键切换含电源损耗的「墙插估算」；实时大卡同步显示 `GPU`、`SoC` 与芯片温度。
- **休眠功耗独立计量，算平均严格分开**：利用 `CLOCK_UPTIME_RAW` 与 Apple Silicon PMU 硬件微瓦时累加器独立计量休眠真实耗电，运行均功与休眠均功严格分开统计；24h / 7d 图表以双色堆叠柱状图直观区分。
- **单软件（App）能耗排行与历史曲线**：基于内核 `rusage_info_v6` 硬件计数器自动归并子进程，支持「实时 / 今日 / 本周」切换、搜索过滤与单软件近 7 天分时柱状图。
- **当月数据导出**：支持一键导出当月各小时运行/休眠分离明细 CSV。

---

## 适用范围与口径说明

- **已实机验证**：Apple Silicon 台式 Mac（实测 **Mac mini M4 · `Mac16,10`**，macOS 27 / Darwin 26），免 `sudo` 完整可用。
- **MacBook 笔记本说明**：整机、SoC/GPU、休眠与软件统计逻辑在 Apple Silicon MacBook（M1–M4）上理论通用，但**不包含**内置屏幕背光、键盘背光、SSD 等外设独立功耗拆解，也尚未在笔记本真机实测电池专卡。
- **Intel Mac**：未实测，不保证 SMC / PMU 累加器键名兼容。

---

## 快速构建与安装

### 环境要求
- macOS 13+（推荐 Apple Silicon M1–M4）
- Xcode Command Line Tools（`xcode-select --install`）

### 一键编译并安装到「应用程序」

```bash
git clone -b standalone-menubar https://github.com/s0mnu3/mac-power-monitor.git
cd mac-power-monitor
./install.sh
```

仅编译到本地 `dist/MacPowerBar.app` 试用（不写入 `/Applications`）：
```bash
./build.sh
open dist/MacPowerBar.app
```

### 卸载

```bash
./uninstall.sh
# 如需同时清除历史数据库：
./uninstall.sh --purge-data
```

---

## 文档与许可

- 需求与技术规格记录见 [REQUIREMENTS.md](REQUIREMENTS.md)
- 开源协议：[MIT License](LICENSE)
