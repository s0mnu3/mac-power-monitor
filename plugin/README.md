# Mac 能耗监控（Antigravity 插件）

基于原生 Apple Silicon 硬件接口（免 `sudo`）的 Mac 实时功耗与软件级能耗统计插件。

## 核心特性

- **实时功耗监控**：AppleSMC `PSTR` 整机功耗、`PDTR` 直流输入、墙插估算、IOReport GPU 实时功耗、芯片温度与 15 分钟实时波形。
- **日/周能耗汇总**：今日总能耗（Wh）与日均功耗（W）、近 7 天 / 自然周总能耗与周均功耗、24 小时分时柱状图、7 天每日趋势图、电费估算。
- **历史日历**：选择年份、月份和日期查看每天的耗电量、运行与休眠时长、分时趋势和预估电费。也可从周趋势点击某天进入详情。
- **软件级能耗排行**：基于 macOS 内核 `rusage_info_v6` 硬件能量计数器，自动合并 `.app` 的所有 Helper/Renderer 子进程，支持按「实时 / 今日 / 本周」查看各软件折算能耗、芯片实测功耗、占比及单软件历史曲线。
- **24 小时后台连续记录**：通过用户级 `launchd` 服务 `com.mac-power-monitor.daemon` 后台低开销常驻采集，数据保存在 `~/Library/Application Support/MacPowerStats/power.db`。

## 查询历史耗电量

在「历史日历」中选择月份，再点击日期。日历按本机时间统计，月日均只计算有记录的天数。「—」表示无记录。点击「今天」回到当天，点击「刷新记录」重新读取所选日期。电费按当前电价计算。

对话中可直接问「上个月 15 号用了几度电？」。对应工具 `get_power_history` 支持按日传入 `date`（YYYY-MM-DD）或按月传入 `month`（YYYY-MM）。

## 常用运维命令

查看后台采集器状态：
```bash
launchctl print "gui/$(id -u)/com.mac-power-monitor.daemon" | grep -E "state =|pid ="
```

停止/卸载后台采集器：
```bash
launchctl bootout "gui/$(id -u)/com.mac-power-monitor.daemon"
rm -f ~/Library/LaunchAgents/com.mac-power-monitor.daemon.plist
```
