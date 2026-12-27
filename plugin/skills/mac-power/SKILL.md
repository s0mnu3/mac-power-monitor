---
name: mac-power
description: 查看和分析本机 Mac 的实时功耗、日总/日均能耗、周总/周均能耗、休眠功耗（与运行平均功耗严格分开计算），以及各个软件（App）的耗电排行和历史趋势。当用户询问电脑耗电、实时瓦数、今天、本周、历史某月或指定日期用了多少电、休眠耗电多少、哪个软件最费电、电费估算或打开能耗面板时使用。
---

# Mac 能耗监控

本插件通过本地后台守护进程（`com.mac-power-monitor.daemon`）免权限持续采样：
- **整机实时功耗**：AppleSMC `PSTR`（整机系统功耗）、`PDTR`（直流输入）、`PHPC`（芯片域）、芯片温度，以及 IOReport GPU 实时功耗与 IOKit 电源效率估算。
- **休眠功耗（独立计量）**：通过 `CLOCK_UPTIME_RAW` 与墙钟差值精确识别休眠窗口，并用 Apple Silicon 硬件 PMU 微瓦时累加器（`AccumulatedSystemEnergyConsumed` / `AccumulatedWallEnergyEstimate`）计算休眠期间真实耗电量。
- **单软件能耗**：macOS 内核 `rusage_info_v6` 硬件能量计数器（`ri_energy_nj` + `ri_billed_energy`），自动将多进程/Helper/Renderer 归并至所属 `.app`。

## 汇报口径（重要）

- **运行平均功耗**（`active_avg_w`）与**休眠平均功耗**（`sleep_avg_w`）严格分开计算，绝不混合摊薄。
- **总能耗**（`total_wh = active_wh + sleep_wh`）与电费合并统计运行与休眠，同时明确拆分“运行 Wh（运行均 W）”和“休眠 Wh（休眠均 W）”。
- 用户想打开面板时调用 `open_power_dashboard`；查询当前概览用 `get_power_summary`，单软件历史用 `get_app_power_history`。
- 查询过去某天或某月的耗电量用 `get_power_history`。查单日传 `date`（YYYY-MM-DD），读取 `day` 和 `hourly`。查整月传 `month`（YYYY-MM），读取 `summary` 和 `days`。不传参数时默认本月。
- 按本机日期解读。若 `has_data` 为假，说明该日没有采集记录。报告电费时注明按当前电价估算，必要时说明实际记录时长。
