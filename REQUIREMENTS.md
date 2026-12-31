# 需求记录与技术规格（REQUIREMENTS）

本文档完整记录了 `mac-power-monitor` 从想法提出到落地验证的全部用户原始需求、已确认产品决策与技术实现规格。

---

## 1. 用户原始需求记录

按对话顺序保留原始诉求要点：

1. **初始诉求**：「能不能写一个 mac 能耗统计的软件」
2. **形态确认**：「或者做一个插件」→「Antigravity 插件我天天看，要去能看实时功耗和日总能耗平均能耗和周总周均，如果可以每个软件的也可以记录一下」
3. **后台采集模式选择**：在「A（`launchd` 后台常驻采集，关闭 Antigravity 也持续记录）」与「B（仅打开 Antigravity 时采集）」之间确认选择 **A**。
4. **离线运行确认**：「这个我关闭 agt 也可以记录是吗」→ 明确要求关闭 Antigravity 后及开机登录时后台持续独立记录。
5. **休眠功耗与均值分离**：「休眠功耗可以记录吗，但是算平均时要分开」→ 明确要求：
   - 记录 Mac 休眠期间消耗的电量与休眠平均功耗；
   - **运行平均功耗**与**休眠平均功耗**严格分开计算，休眠不能稀释运行日均/周均功耗。
6. **打包发布**：「把要求记录然后打包发布一个新项目到 github 里」
7. **独立系统菜单栏分支**：「mac 的做一个分支吧，不是 atg 的插件而是系统的插件单独存在」→ 新增 `standalone-menubar` 分支，以纯原生 Swift + SwiftUI macOS 菜单栏常驻应用（`MacPowerBar.app`，`LSUIElement = true`）独立运行，不依赖 Antigravity、Python 或 Node.js，且与 `main` 分支共用同一 SQLite 数据库。

---

## 2. 已确认功能需求清单

### 2.1 硬件功耗采集（免管理员权限 `sudo`）
- **实时整机功耗**：通过 AppleSMC 读取 `PSTR`（整机系统功耗）、`PDTR`/`PD0R`（直流输入功率）、`PHPC`/`PMVC`/`PPMR`（芯片核心域功率）与芯片温度传感器（`Tp09`/`Tp01` 等）。
- **GPU 实时功耗**：通过 `/usr/lib/libIOReport.dylib` 订阅 `Energy Model` 读取 `GPU Energy`。
- **电源转换效率与墙插估算**：结合 IOKit `AppleSmartBattery` 的 `PowerTelemetryData` 计算墙插估算功率（`wall_est_w`），支持在 UI 一键切换「整机」/「墙插」口径。
- **极低自身开销**：原生 Objective-C/C 编译守护进程，每 5 秒采样一次，稳态 CPU 占用接近 `0.0%`，内存约 `7–10 MB`。

### 2.2 休眠功耗独立计量与均值分离
- **休眠窗口检测**：对比墙钟时间 `time(NULL)` 与 `CLOCK_UPTIME_RAW`（系统休眠时暂停计数），精确计算休眠时长 `sleep_sec = wall_dt - uptime_dt`，并与关机重启区分。
- **硬件能耗计量**：利用 Apple Silicon 电源管理单元（PMU）在休眠期持续累加的微瓦时计数器 `AccumulatedSystemEnergyConsumed` 与 `AccumulatedWallEnergyEstimate`（1 单位 = `1 μWh = 1e-6 Wh`），唤醒后扣除边沿工作能耗，得出真实休眠能耗。
- **严格分开算平均**：
  - **运行平均功耗（Active Avg W）** = `运行总能耗 Wh × 3600 ÷ 运行时长 s`
  - **休眠平均功耗（Sleep Avg W）** = `休眠总能耗 Wh × 3600 ÷ 休眠时长 s`
  - **合计总能耗（Total Wh）** = `运行总能耗 + 休眠总能耗`（用于真实总用电与电费估算）。

### 2.3 日总/日均与周总/周均统计
- **今日统计**：今日合计总能耗（Wh / kWh）、运行总能耗与运行日均功耗、休眠总能耗与休眠日均功耗、峰值功耗、活跃时长、预估电费、24 小时分时运行+休眠堆叠柱状图。
- **周统计**：支持一键切换「近 7 天（滚动 7 天）」与「自然周（本周一至今）」，展示周总能耗、运行周均功耗、休眠周均功耗、日均耗电参考线与每日堆叠柱状图。
- **自定义电价**：支持在界面原地修改电价（元/度）并持久化到 SQLite。

### 2.4 单软件（App）级能耗记录与排行
- **内核级能量计量**：基于 macOS `proc_pid_rusage(..., RUSAGE_INFO_V6, ...)` 读取 `ri_energy_nj`（进程自身硬件 CPU 能耗）与 `ri_billed_energy`（系统服务代计费能耗）。
- **自动归并子进程**：解析 `proc_pidpath` 中最外层 `*.app` 路径，将 Electron / Chromium / Xcode 等多进程 Helper、Renderer、GPU 子进程统一归并回所属软件。
- **多维度排行与单软件历史**：支持「实时 / 今日 / 本周」三档切换与关键词搜索，点击任意软件行展开其近 7 天按小时能耗柱状图。

### 2.5 Antigravity 插件与跨会话后台持久化
- **后台独立常驻**：通过用户级 `launchd` 服务运行原生守护进程，关闭 Antigravity 或重启登录均持续采集，数据以 WAL 模式持久化于 `~/Library/Application Support/MacPowerStats/power.db`。
- **数据保留策略**：5 秒级原始波形保留最近 14 天自动清理；小时汇总表（`hourly_stats`）、休眠记录表（`sleep_sessions`）与软件分时表（`app_hourly_stats`）长期保留。
- **Antigravity MCP App 界面**：
  - 使用官方 `@modelcontextprotocol/ext-apps` SDK 打包为单文件自包含 HTML，自动同步宿主深浅色主题与字体变量；
  - 同时注册到右侧辅助面板（`aux_pane`）和左侧导航栏全页视图（`global`），每 5 秒自动静默刷新；
  - 配套 AI Skill，支持在对话中直接查询和诊断异常耗电软件。

---

## 3. 适用范围与已验证边界

- **实测机型**：Apple M4 Mac mini（`Mac16,10`，arm64）
- **实测系统**：macOS 27.2.1（Darwin 26）
- **主统计口径**：默认统计**整机直流总功耗**（AppleSMC `PSTR`，含 SoC、内存、SSD、主板、风扇与接口等全机负载），可一键切换至含电源损耗的**墙插估算**；同时单独采集并展示 **SoC 芯片域（`PHPC`）** 与 **GPU（`IOReport`）** 分项功耗。
- **适用范围与明确限制**：
  - 本版本优先面向 **Apple Silicon 台式 Mac（如 Mac mini / Mac Studio）** 并完成实机全链路验证。
  - **不支持独立记录内置屏幕、键盘背光、SSD、Wi-Fi 等外设分项功耗**（这些功耗包含在整机 `PSTR` 总值中）。
  - Apple Silicon MacBook（M1–M4）理论可运行整机与软件统计，但因缺乏笔记本真机测试环境，**笔记本电池充放电专卡与内置屏幕背光轨采集未纳入本版本**（数据库表已预留 `battery_pct` / `is_charging` / `external_connected` 字段）。
  - Intel Mac 未测试，不保证 PMU 硬件累加器与 SMC 键名兼容。

---

## 4. 后续演进方向（草案）

- [ ] 支持导出 CSV / JSON 能耗月报
- [ ] 支持月度总能耗与同比对比视图
- [ ] 电池机型展示电池循环次数、健康度与充放电曲线
- [ ] 支持可配置的高功耗告警阈值通知
