import {
  App,
  applyDocumentTheme,
  applyHostFonts,
  applyHostStyleVariables,
} from "@modelcontextprotocol/ext-apps";

interface MachineInfo {
  model: string;
  cpu_brand: string;
  interval_sec: number;
  daemon_alive: boolean;
  last_sample_age_sec: number;
}

interface SettingsInfo {
  price_per_kwh: number;
  week_mode: "7d" | "calendar";
  metric_mode: "system" | "wall";
}

interface RealtimeInfo {
  ts: number;
  age_sec: number;
  system_w: number;
  dc_in_w: number;
  wall_est_w: number;
  soc_w: number;
  gpu_w: number;
  cpu_temp_c: number;
  battery_pct: number;
  has_battery: boolean;
  is_charging: boolean;
  external_connected: boolean;
}

interface TodayStats {
  date: string;
  total_wh: number;
  wall_total_wh: number;
  active_wh: number;
  wall_active_wh: number;
  avg_w: number;
  wall_avg_w: number;
  active_avg_w: number;
  wall_active_avg_w: number;
  sleep_wh: number;
  wall_sleep_wh: number;
  sleep_avg_w: number;
  wall_sleep_avg_w: number;
  sleep_sec: number;
  peak_w: number;
  min_w: number;
  gpu_wh: number;
  max_temp_c: number;
  active_sec: number;
  cost_cny: number;
  wall_cost_cny: number;
}

interface WeekStats {
  mode: "7d" | "calendar";
  start_date: string;
  end_date: string;
  days_recorded: number;
  total_wh: number;
  wall_total_wh: number;
  active_wh: number;
  wall_active_wh: number;
  avg_w: number;
  wall_avg_w: number;
  active_avg_w: number;
  wall_active_avg_w: number;
  sleep_wh: number;
  wall_sleep_wh: number;
  sleep_avg_w: number;
  wall_sleep_avg_w: number;
  sleep_sec: number;
  daily_avg_wh: number;
  wall_daily_avg_wh: number;
  peak_w: number;
  gpu_wh: number;
  active_sec: number;
  cost_cny: number;
  wall_cost_cny: number;
}

interface SleepSession {
  start_ts: number;
  end_ts: number;
  start_label: string;
  end_label: string;
  duration_sec: number;
  energy_wh: number;
  wall_energy_wh: number;
  avg_w: number;
  wall_avg_w: number;
}

interface RealtimePoint {
  ts: number;
  time: string;
  system_w: number;
  wall_est_w: number;
  soc_w: number;
  gpu_w: number;
  cpu_temp_c: number;
}

interface HourlyPoint {
  hour: number;
  label: string;
  active_wh: number;
  sleep_wh: number;
  energy_wh: number;
  wall_active_wh: number;
  wall_sleep_wh: number;
  wall_energy_wh: number;
  avg_w: number;
  wall_avg_w: number;
  sleep_avg_w: number;
  wall_sleep_avg_w: number;
  peak_w: number;
  active_sec: number;
  sleep_sec: number;
}

interface DailyPoint {
  date: string;
  label: string;
  weekday: string;
  active_wh: number;
  sleep_wh: number;
  energy_wh: number;
  wall_active_wh: number;
  wall_sleep_wh: number;
  wall_energy_wh: number;
  avg_w: number;
  wall_avg_w: number;
  sleep_avg_w: number;
  wall_sleep_avg_w: number;
  peak_w: number;
  active_sec: number;
  sleep_sec: number;
}

interface AppItem {
  app_name: string;
  bundle_path: string;
  est_system_w: number;
  est_system_wh: number;
  realtime_w?: number;
  hw_power_w: number;
  hw_energy_wh: number;
  share_pct: number;
  cpu_pct: number;
  wakeups_per_sec?: number;
  wakeups?: number;
  mem_mb: number;
  proc_count: number;
  active_sec: number;
}

interface PowerSummary {
  error?: string;
  generated_at: number;
  machine: MachineInfo;
  settings: SettingsInfo;
  realtime: RealtimeInfo;
  today: TodayStats;
  week: WeekStats;
  sleep_sessions: SleepSession[];
  top_app: AppItem | null;
  realtime_series: RealtimePoint[];
  today_hourly: HourlyPoint[];
  daily_series: DailyPoint[];
  app_range: "realtime" | "today" | "week";
  apps: AppItem[];
}

interface AppHistory {
  app_name: string;
  days: number;
  today_est_system_wh: number;
  today_hw_energy_wh: number;
  total_est_system_wh: number;
  total_hw_energy_wh: number;
  avg_w: number;
  active_sec: number;
  hourly: Array<{
    hour_ts: number;
    label: string;
    est_system_wh: number;
    hw_energy_wh: number;
    avg_w: number;
    cpu_pct: number;
    active_sec: number;
  }>;
}

let data: PowerSummary | null = null;
let chartTab: "realtime" | "hourly" | "daily" = "realtime";
let appRange: "realtime" | "today" | "week" = "today";
let weekMode: "7d" | "calendar" = "7d";
let metricMode: "system" | "wall" = "system";
let pricePerKwh = 0.6;
let autoRefresh = true;
let searchQuery = "";
let expandedApp: string | null = null;
let appHistoryCache = new Map<string, AppHistory>();
let inFlight = false;
let canSendMessage = false;
let editingPrice = false;

const app = new App({ name: "MacPowerMonitor", version: "1.1.0" }, {});

function esc(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function fmtEnergy(wh: number): { main: string; sub: string } {
  if (wh >= 1000) {
    return { main: `${(wh / 1000).toFixed(2)} kWh`, sub: `${wh.toFixed(0)} Wh` };
  }
  if (wh >= 10) {
    return { main: `${wh.toFixed(1)} Wh`, sub: `${(wh / 1000).toFixed(3)} kWh` };
  }
  return { main: `${wh.toFixed(2)} Wh`, sub: `${(wh * 1000).toFixed(0)} mWh` };
}

function fmtDuration(sec: number): string {
  if (sec < 60) return `${Math.round(sec)}秒`;
  const mins = Math.floor(sec / 60);
  if (mins < 60) return `${mins}分`;
  const h = Math.floor(mins / 60);
  const m = mins % 60;
  return m > 0 ? `${h}h${m}m` : `${h}h`;
}

function fmtPowerColor(w: number): string {
  if (w < 15) return "var(--accent-green)";
  if (w < 30) return "var(--accent-blue)";
  if (w < 50) return "var(--accent-amber)";
  return "var(--accent-red)";
}

function fmtHwPower(w: number): string {
  if (w >= 1) return `${w.toFixed(2)} W`;
  return `${Math.round(w * 1000)} mW`;
}

function fmtHwEnergy(wh: number): string {
  if (wh >= 1) return `${wh.toFixed(2)} Wh`;
  return `${(wh * 1000).toFixed(1)} mWh`;
}

function fmtCost(cny: number): string {
  if (cny < 0.01) return `¥${cny.toFixed(3)}`;
  return `¥${cny.toFixed(2)}`;
}

function renderRealtimeChart(series: RealtimePoint[]): string {
  if (!series || series.length < 2) {
    return `<div class="chart-empty">后台采集中，等待生成更多实时功耗采样点（每 5 秒一条）...</div>`;
  }
  const W = 720;
  const H = 190;
  const padL = 44;
  const padR = 14;
  const padT = 16;
  const padB = 26;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const vals = series.map((p) => (metricMode === "wall" ? p.wall_est_w : p.system_w));
  const gpuVals = series.map((p) => p.gpu_w);
  const maxVal = Math.max(10, Math.ceil((Math.max(...vals) * 1.18) / 5) * 5);

  const pts = series.map((p, i) => {
    const x = padL + (i / (series.length - 1)) * plotW;
    const v = vals[i];
    const y = padT + plotH - (v / maxVal) * plotH;
    return { x, y, v, p };
  });

  const gpuPts = series.map((p, i) => {
    const x = padL + (i / (series.length - 1)) * plotW;
    const y = padT + plotH - (gpuVals[i] / maxVal) * plotH;
    return `${x.toFixed(1)},${y.toFixed(1)}`;
  });

  const linePath = pts
    .map((pt, i) => `${i === 0 ? "M" : "L"} ${pt.x.toFixed(1)} ${pt.y.toFixed(1)}`)
    .join(" ");
  const areaPath = `${linePath} L ${pts[pts.length - 1].x.toFixed(1)} ${(padT + plotH).toFixed(1)} L ${pts[0].x.toFixed(1)} ${(padT + plotH).toFixed(1)} Z`;

  const gridTicks = [0, 0.25, 0.5, 0.75, 1];
  const gridSvg = gridTicks
    .map((t) => {
      const y = padT + plotH * (1 - t);
      const label = `${(maxVal * t).toFixed(0)}W`;
      return `
        <line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" class="grid-line"/>
        <text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" class="axis-label" text-anchor="end">${label}</text>
      `;
    })
    .join("");

  const xCount = Math.min(5, series.length);
  let xAxisSvg = "";
  for (let i = 0; i < xCount; i++) {
    const idx = Math.round((i / Math.max(1, xCount - 1)) * (series.length - 1));
    const pt = pts[idx];
    xAxisSvg += `<text x="${pt.x.toFixed(1)}" y="${H - 6}" class="axis-label" text-anchor="middle">${series[idx].time.slice(0, 5)}</text>`;
  }

  const stepW = plotW / Math.max(1, series.length - 1);
  const hitSvg = pts
    .map((pt, i) => {
      const tip = `${pt.p.time} · ${metricMode === "wall" ? "墙插" : "整机"} ${pt.v.toFixed(2)}W · GPU ${pt.p.gpu_w.toFixed(2)}W · ${pt.p.cpu_temp_c.toFixed(1)}°C`;
      return `<rect class="chart-hit" x="${(pt.x - stepW / 2).toFixed(1)}" y="${padT}" width="${Math.max(stepW, 4).toFixed(1)}" height="${plotH}" data-tip="${esc(tip)}" data-x="${pt.x.toFixed(1)}" data-y="${pt.y.toFixed(1)}" data-idx="${i}"/>`;
    })
    .join("");

  const last = pts[pts.length - 1];
  return `
    <div class="svg-wrap">
      <svg viewBox="0 0 ${W} ${H}" class="chart-svg" preserveAspectRatio="none">
        <defs>
          <linearGradient id="rtFill" x1="0" y1="0" x2="0" y2="1">
            <stop offset="0%" stop-color="var(--accent-blue)" stop-opacity="0.32"/>
            <stop offset="100%" stop-color="var(--accent-blue)" stop-opacity="0.01"/>
          </linearGradient>
        </defs>
        ${gridSvg}
        <path d="${areaPath}" fill="url(#rtFill)"/>
        <polyline points="${gpuPts.join(" ")}" fill="none" stroke="var(--accent-purple)" stroke-width="1.4" stroke-opacity="0.7" stroke-dasharray="3 3"/>
        <path d="${linePath}" fill="none" stroke="var(--accent-blue)" stroke-width="2.2" stroke-linejoin="round" stroke-linecap="round"/>
        <circle cx="${last.x.toFixed(1)}" cy="${last.y.toFixed(1)}" r="4" fill="var(--accent-blue)" class="pulse-dot"/>
        <circle id="hover-dot" cx="-10" cy="-10" r="4.5" fill="var(--accent-blue)" stroke="var(--bg-card)" stroke-width="2" style="display:none"/>
        ${xAxisSvg}
        ${hitSvg}
      </svg>
      <div class="chart-legend">
        <span><i class="dot" style="background:var(--accent-blue)"></i>${metricMode === "wall" ? "墙插估算功耗" : "整机功耗 (PSTR)"}</span>
        <span><i class="dot" style="background:var(--accent-purple)"></i>GPU 功耗</span>
      </div>
    </div>
  `;
}

function renderStackedBarChart(
  items: Array<{
    label: string;
    activeWh: number;
    sleepWh: number;
    activeAvgW: number;
    sleepAvgW: number;
    peakW: number;
    activeSec: number;
    sleepSec: number;
    highlight?: boolean;
    tipTitle: string;
  }>,
  avgRefWh?: number
): string {
  const W = 720;
  const H = 190;
  const padL = 48;
  const padR = 14;
  const padT = 16;
  const padB = 26;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const totals = items.map((x) => x.activeWh + x.sleepWh);
  const maxWh = Math.max(1, ...totals, avgRefWh || 0) * 1.18;
  const gridTicks = [0, 0.5, 1];
  const gridSvg = gridTicks
    .map((t) => {
      const y = padT + plotH * (1 - t);
      const val = maxWh * t;
      const lbl = val >= 100 ? `${val.toFixed(0)}` : val >= 10 ? `${val.toFixed(1)}` : `${val.toFixed(2)}`;
      return `
        <line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" class="grid-line"/>
        <text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" class="axis-label" text-anchor="end">${lbl}Wh</text>
      `;
    })
    .join("");

  const slotW = plotW / Math.max(1, items.length);
  const barW = Math.max(8, Math.min(44, slotW * 0.62));
  const barsSvg = items
    .map((it, i) => {
      const cx = padL + (i + 0.5) * slotW;
      const x = cx - barW / 2;
      const total = it.activeWh + it.sleepWh;
      const actH = it.activeWh > 0 ? Math.max(2.5, (it.activeWh / maxWh) * plotH) : 0;
      const slpH = it.sleepWh > 0 ? Math.max(2.5, (it.sleepWh / maxWh) * plotH) : 0;
      const actY = padT + plotH - actH;
      const slpY = actY - slpH;
      const fillAct = it.highlight ? "var(--accent-green)" : "var(--accent-blue)";
      const showLabel = items.length <= 10 || i % 3 === 0 || i === items.length - 1;

      let tip = `${it.tipTitle} · 暂无采样数据`;
      if (it.activeSec > 0 || it.sleepSec > 0) {
        const parts = [`${it.tipTitle} · 合计 ${total.toFixed(2)}Wh`];
        if (it.activeSec > 0) {
          parts.push(`运行 ${it.activeWh.toFixed(2)}Wh (均 ${it.activeAvgW.toFixed(1)}W · ${fmtDuration(it.activeSec)})`);
        }
        if (it.sleepSec > 0) {
          parts.push(`休眠 ${it.sleepWh.toFixed(2)}Wh (均 ${it.sleepAvgW.toFixed(2)}W · ${fmtDuration(it.sleepSec)})`);
        }
        tip = parts.join(" | ");
      }

      return `
        ${actH > 0 ? `<rect x="${x.toFixed(1)}" y="${actY.toFixed(1)}" width="${barW.toFixed(1)}" height="${actH.toFixed(1)}" rx="${slpH > 0 ? 1.5 : 3.5}" fill="${fillAct}" fill-opacity="0.86"/>` : ""}
        ${slpH > 0 ? `<rect x="${x.toFixed(1)}" y="${slpY.toFixed(1)}" width="${barW.toFixed(1)}" height="${slpH.toFixed(1)}" rx="3" fill="var(--accent-purple)" fill-opacity="0.82"/>` : ""}
        ${showLabel ? `<text x="${cx.toFixed(1)}" y="${H - 6}" class="axis-label" text-anchor="middle">${esc(it.label)}</text>` : ""}
        <rect class="chart-hit" x="${(padL + i * slotW).toFixed(1)}" y="${padT}" width="${slotW.toFixed(1)}" height="${plotH}" data-tip="${esc(tip)}"/>
      `;
    })
    .join("");

  let refSvg = "";
  if (avgRefWh && avgRefWh > 0) {
    const ry = padT + plotH - (avgRefWh / maxWh) * plotH;
    refSvg = `
      <line x1="${padL}" y1="${ry.toFixed(1)}" x2="${W - padR}" y2="${ry.toFixed(1)}" stroke="var(--accent-amber)" stroke-width="1.3" stroke-dasharray="4 4"/>
      <text x="${W - padR - 4}" y="${Math.max(padT + 10, ry - 4).toFixed(1)}" class="axis-label" fill="var(--accent-amber)" text-anchor="end">日均 ${avgRefWh.toFixed(1)} Wh</text>
    `;
  }

  return `
    <div class="svg-wrap">
      <svg viewBox="0 0 ${W} ${H}" class="chart-svg" preserveAspectRatio="none">
        ${gridSvg}
        ${barsSvg}
        ${refSvg}
      </svg>
      <div class="chart-legend">
        <span><i class="dot" style="background:var(--accent-blue)"></i>运行能耗</span>
        <span><i class="dot" style="background:var(--accent-purple)"></i>休眠能耗 (PMU 硬件实测)</span>
      </div>
    </div>
  `;
}

function renderMiniAppHistory(hist: AppHistory | undefined): string {
  if (!hist) {
    return `<div class="app-detail-loading">正在加载该软件的历史分时趋势...</div>`;
  }
  const bars = hist.hourly.slice(-24);
  const maxWh = Math.max(0.01, ...bars.map((b) => b.est_system_wh));
  const barsHtml =
    bars.length === 0
      ? `<span class="muted">暂无历史分时数据</span>`
      : bars
          .map((b) => {
            const pct = Math.max(6, Math.round((b.est_system_wh / maxWh) * 100));
            return `<div class="mini-bar-col" title="${esc(`${b.label} · 折算 ${b.est_system_wh.toFixed(2)}Wh · 均 ${b.avg_w.toFixed(2)}W · CPU ${b.cpu_pct}%`)}">
              <div class="mini-bar" style="height:${pct}%"></div>
            </div>`;
          })
          .join("");

  return `
    <div class="app-detail-inner">
      <div class="app-detail-metrics">
        <span>今日折算：<b>${hist.today_est_system_wh.toFixed(2)} Wh</b></span>
        <span>近 ${hist.days} 天累计：<b>${hist.total_est_system_wh.toFixed(2)} Wh</b></span>
        <span>芯片实测：<b>${fmtHwEnergy(hist.total_hw_energy_wh)}</b></span>
        <span>平均功耗：<b>${hist.avg_w.toFixed(2)} W</b></span>
        <span>活跃时长：<b>${fmtDuration(hist.active_sec)}</b></span>
      </div>
      <div class="mini-bars">${barsHtml}</div>
    </div>
  `;
}

function render(): void {
  const root = document.getElementById("root");
  if (!root) return;

  if (!data) {
    root.innerHTML = `<div class="loading-shell"><div class="spinner"></div><div>正在读取 Mac 硬件能耗数据...</div></div>`;
    return;
  }

  if (data.error) {
    root.innerHTML = `
      <div class="error-shell">
        <div class="error-title">无法读取能耗数据库</div>
        <div class="error-desc">${esc(data.error)}</div>
        <button class="chip-btn accent" id="btn-retry">重新检查</button>
      </div>
    `;
    document.getElementById("btn-retry")?.addEventListener("click", () => refreshNow());
    return;
  }

  const m = data.machine;
  const rt = data.realtime;
  const td = data.today;
  const wk = data.week;

  const isWall = metricMode === "wall";
  const curW = isWall ? rt.wall_est_w : rt.system_w;

  const todayTotalWh = isWall ? td.wall_total_wh : td.total_wh;
  const todayActWh = isWall ? td.wall_active_wh : td.active_wh;
  const todayActAvgW = isWall ? td.wall_active_avg_w : td.active_avg_w;
  const todaySlpWh = isWall ? td.wall_sleep_wh : td.sleep_wh;
  const todaySlpAvgW = isWall ? td.wall_sleep_avg_w : td.sleep_avg_w;
  const todayCost = isWall ? td.wall_cost_cny : td.cost_cny;

  const weekTotalWh = isWall ? wk.wall_total_wh : wk.total_wh;
  const weekActWh = isWall ? wk.wall_active_wh : wk.active_wh;
  const weekActAvgW = isWall ? wk.wall_active_avg_w : wk.active_avg_w;
  const weekSlpWh = isWall ? wk.wall_sleep_wh : wk.sleep_wh;
  const weekSlpAvgW = isWall ? wk.wall_sleep_avg_w : wk.sleep_avg_w;
  const weekDailyAvgWh = isWall ? wk.wall_daily_avg_wh : wk.daily_avg_wh;
  const weekCost = isWall ? wk.wall_cost_cny : wk.cost_cny;

  const todayFmt = fmtEnergy(todayTotalWh);
  const weekFmt = fmtEnergy(weekTotalWh);

  const curHour = new Date().getHours();
  let chartHtml = "";
  if (chartTab === "realtime") {
    chartHtml = renderRealtimeChart(data.realtime_series);
  } else if (chartTab === "hourly") {
    chartHtml = renderStackedBarChart(
      data.today_hourly.map((h) => ({
        label: `${String(h.hour).padStart(2, "0")}`,
        activeWh: isWall ? h.wall_active_wh : h.active_wh,
        sleepWh: isWall ? h.wall_sleep_wh : h.sleep_wh,
        activeAvgW: isWall ? h.wall_avg_w : h.avg_w,
        sleepAvgW: isWall ? h.wall_sleep_avg_w : h.sleep_avg_w,
        peakW: h.peak_w,
        activeSec: h.active_sec,
        sleepSec: h.sleep_sec,
        highlight: h.hour === curHour,
        tipTitle: `今日 ${h.label}`,
      }))
    );
  } else {
    chartHtml = renderStackedBarChart(
      data.daily_series.map((d, idx) => ({
        label: `${d.label} ${d.weekday.replace("周", "")}`,
        activeWh: isWall ? d.wall_active_wh : d.active_wh,
        sleepWh: isWall ? d.wall_sleep_wh : d.sleep_wh,
        activeAvgW: isWall ? d.wall_avg_w : d.avg_w,
        sleepAvgW: isWall ? d.wall_sleep_avg_w : d.sleep_avg_w,
        peakW: d.peak_w,
        activeSec: d.active_sec,
        sleepSec: d.sleep_sec,
        highlight: idx === data.daily_series.length - 1,
        tipTitle: `${d.date} (${d.weekday})`,
      })),
      weekDailyAvgWh
    );
  }

  const q = searchQuery.trim().toLowerCase();
  const filteredApps = (data.apps || []).filter(
    (a) => !q || a.app_name.toLowerCase().includes(q)
  );
  const maxShare = Math.max(1, ...filteredApps.map((a) => a.share_pct));

  const appsRowsHtml =
    filteredApps.length === 0
      ? `<div class="empty-row">暂无匹配的软件能耗记录</div>`
      : filteredApps
          .map((a, idx) => {
            const isExp = expandedApp === a.app_name;
            const barW = Math.max(2, Math.min(100, (a.share_pct / maxShare) * 100));
            const primaryMetric =
              appRange === "realtime"
                ? `<div class="cell-strong">${a.est_system_w.toFixed(2)} W</div><div class="cell-sub">芯片 ${fmtHwPower(a.hw_power_w)}</div>`
                : `<div class="cell-strong">${a.est_system_wh.toFixed(2)} Wh</div><div class="cell-sub">均 ${a.est_system_w.toFixed(2)} W · 芯片 ${fmtHwEnergy(a.hw_energy_wh)}</div>`;
            const metaLine =
              appRange === "realtime"
                ? `${a.proc_count} 进程 · CPU ${a.cpu_pct.toFixed(1)}% · ${Math.round(a.mem_mb)} MB`
                : `${a.proc_count > 0 ? `${a.proc_count} 进程 · ` : ""}均 CPU ${a.cpu_pct.toFixed(1)}% · ${fmtDuration(a.active_sec)}`;
            return `
              <div class="app-row ${isExp ? "expanded" : ""}" data-app="${esc(a.app_name)}">
                <div class="app-row-main">
                  <div class="app-rank">${idx + 1}</div>
                  <div class="app-info">
                    <div class="app-name-line">
                      <span class="app-name" title="${esc(a.bundle_path || a.app_name)}">${esc(a.app_name)}</span>
                      <span class="app-share">${a.share_pct.toFixed(1)}%</span>
                    </div>
                    <div class="bar-track"><div class="bar-fill" style="width:${barW.toFixed(1)}%"></div></div>
                    <div class="app-meta">${esc(metaLine)}</div>
                  </div>
                  <div class="app-metrics">${primaryMetric}</div>
                </div>
                ${isExp ? `<div class="app-detail">${renderMiniAppHistory(appHistoryCache.get(a.app_name))}</div>` : ""}
              </div>
            `;
          })
          .join("");

  const topApp = data.top_app;
  const topAppMain = topApp ? topApp.app_name : "—";
  const topAppSub = topApp
    ? appRange === "realtime"
      ? `折算 ${topApp.est_system_w.toFixed(2)} W · 占 ${topApp.share_pct.toFixed(1)}%`
      : `折算 ${topApp.est_system_wh.toFixed(2)} Wh · 占 ${topApp.share_pct.toFixed(1)}%`
    : "等待采样中";

  const statusDot = m.daemon_alive
    ? `<span class="status-pill ok"><i class="sdot"></i>后台采集中 · ${m.interval_sec}s</span>`
    : `<span class="status-pill warn"><i class="sdot"></i>已暂停 (${m.last_sample_age_sec}s 前)</span>`;

  const priceControl = editingPrice
    ? `<form id="price-form" class="price-form">
         <span>¥</span>
         <input id="price-input" type="number" step="0.01" min="0" max="20" value="${pricePerKwh.toFixed(2)}" />
         <span>/度</span>
         <button type="submit" class="btn-xs primary">保存</button>
       </form>`
    : `<button id="btn-price" class="chip-btn" title="点击修改电价">电价 ¥${pricePerKwh.toFixed(2)}/度</button>`;

  const todaySleepLine =
    td.sleep_sec > 0
      ? `<div class="kpi-sleep"><span class="sleep-tag">休眠</span> 均 <b>${todaySlpAvgW.toFixed(2)} W</b> · ${todaySlpWh.toFixed(2)} Wh · ${fmtDuration(td.sleep_sec)}</div>`
      : `<div class="kpi-sleep muted"><span class="sleep-tag dim">休眠</span> 今日暂无休眠记录</div>`;

  const weekSleepLine =
    wk.sleep_sec > 0
      ? `<div class="kpi-sleep"><span class="sleep-tag">休眠</span> 周均 <b>${weekSlpAvgW.toFixed(2)} W</b> · ${weekSlpWh.toFixed(2)} Wh · ${fmtDuration(wk.sleep_sec)}</div>`
      : `<div class="kpi-sleep muted"><span class="sleep-tag dim">休眠</span> 本周期暂无休眠记录</div>`;

  const sleepPanelHtml =
    data.sleep_sessions && data.sleep_sessions.length > 0
      ? `
      <section class="panel">
        <div class="panel-head">
          <div class="panel-title">近期休眠功耗记录（独立统计，不摊入运行均值）</div>
          <span class="kpi-badge">${data.sleep_sessions.length} 次</span>
        </div>
        <div class="sleep-list">
          ${data.sleep_sessions
            .map((s) => {
              const sWh = isWall ? s.wall_energy_wh : s.energy_wh;
              const sAvg = isWall ? s.wall_avg_w : s.avg_w;
              return `
                <div class="sleep-row">
                  <span class="sleep-time">${esc(s.start_label)} → ${esc(s.end_label)}</span>
                  <span class="sleep-dur">${fmtDuration(s.duration_sec)}</span>
                  <span class="sleep-val"><b>${sAvg.toFixed(2)} W</b> · ${sWh.toFixed(2)} Wh</span>
                </div>
              `;
            })
            .join("")}
        </div>
      </section>`
      : "";

  root.innerHTML = `
    <div class="shell">
      <header class="topbar">
        <div class="brand">
          <div class="brand-title">Mac 能耗监控</div>
          <div class="brand-sub">${esc(m.cpu_brand)} · ${esc(m.model)}</div>
        </div>
        <div class="controls">
          ${statusDot}
          <div class="seg" role="group" aria-label="功耗口径">
            <button class="seg-btn ${metricMode === "system" ? "active" : ""}" data-metric="system" title="AppleSMC PSTR 整机直流功耗">整机</button>
            <button class="seg-btn ${metricMode === "wall" ? "active" : ""}" data-metric="wall" title="含电源转换效率损耗的墙插估算">墙插</button>
          </div>
          ${priceControl}
          <button id="btn-auto" class="chip-btn ${autoRefresh ? "active" : ""}" title="切换 5 秒自动刷新">${autoRefresh ? "自动刷新: 开" : "自动刷新: 关"}</button>
          <button id="btn-refresh" class="chip-btn" title="立即刷新">↻</button>
          ${canSendMessage ? `<button id="btn-ask-ai" class="chip-btn accent">AI 诊断</button>` : ""}
        </div>
      </header>

      <section class="kpi-grid">
        <div class="kpi-card">
          <div class="kpi-head">
            <span>实时功耗</span>
            <span class="kpi-badge">${isWall ? "墙插估算" : "整机 PSTR"}</span>
          </div>
          <div class="kpi-value" style="color:${fmtPowerColor(curW)}">${curW.toFixed(1)} <small>W</small></div>
          <div class="kpi-foot">
            <span>GPU <b>${rt.gpu_w.toFixed(2)}W</b></span>
            <span>SoC <b>${rt.soc_w.toFixed(1)}W</b></span>
            <span>温度 <b>${rt.cpu_temp_c.toFixed(1)}°C</b></span>
          </div>
        </div>

        <div class="kpi-card">
          <div class="kpi-head">
            <span>今日能耗</span>
            <span class="kpi-badge">${td.date} · ${fmtCost(todayCost)}</span>
          </div>
          <div class="kpi-value">${todayFmt.main}</div>
          <div class="kpi-foot">
            <span>运行均 <b>${todayActAvgW.toFixed(1)} W</b></span>
            <span>${todayActWh.toFixed(1)}Wh · ${fmtDuration(td.active_sec)}</span>
          </div>
          ${todaySleepLine}
        </div>

        <div class="kpi-card">
          <div class="kpi-head">
            <span>${weekMode === "7d" ? "近 7 天能耗" : "自然周能耗"}</span>
            <button id="btn-week-mode" class="mini-switch" title="切换近7天 / 自然周">${weekMode === "7d" ? "切自然周" : "切近7天"}</button>
          </div>
          <div class="kpi-value">${weekFmt.main}</div>
          <div class="kpi-foot">
            <span>运行周均 <b>${weekActAvgW.toFixed(1)} W</b></span>
            <span>${weekActWh.toFixed(1)}Wh · ${fmtCost(weekCost)}</span>
          </div>
          ${weekSleepLine}
        </div>

        <div class="kpi-card clickable" id="kpi-top-app" title="点击定位并展开详情">
          <div class="kpi-head">
            <span>耗电榜首</span>
            <span class="kpi-badge">${appRange === "realtime" ? "实时" : appRange === "today" ? "今日" : "本周"}</span>
          </div>
          <div class="kpi-value small-val" title="${esc(topAppMain)}">${esc(topAppMain)}</div>
          <div class="kpi-foot">
            <span>${esc(topAppSub)}</span>
          </div>
          <div class="kpi-sleep muted">仅统计运行期间软件能耗</div>
        </div>
      </section>

      <section class="panel">
        <div class="panel-head">
          <div class="seg">
            <button class="seg-btn ${chartTab === "realtime" ? "active" : ""}" data-chart="realtime">实时波形 (15m)</button>
            <button class="seg-btn ${chartTab === "hourly" ? "active" : ""}" data-chart="hourly">今日分时 (24h)</button>
            <button class="seg-btn ${chartTab === "daily" ? "active" : ""}" data-chart="daily">${weekMode === "7d" ? "近 7 天趋势" : "本周每日趋势"}</button>
          </div>
          <div id="chart-tooltip" class="chart-tip">悬停图表查看运行 / 休眠精确数值</div>
        </div>
        ${chartHtml}
      </section>

      ${sleepPanelHtml}

      <section class="panel">
        <div class="panel-head wrap">
          <div class="panel-title-group">
            <div class="panel-title">软件能耗排行</div>
            <div class="seg">
              <button class="seg-btn ${appRange === "realtime" ? "active" : ""}" data-apprange="realtime">实时</button>
              <button class="seg-btn ${appRange === "today" ? "active" : ""}" data-apprange="today">今日</button>
              <button class="seg-btn ${appRange === "week" ? "active" : ""}" data-apprange="week">本周</button>
            </div>
          </div>
          <input id="app-search" class="search-input" type="search" placeholder="筛选软件..." value="${esc(searchQuery)}" />
        </div>
        <div class="app-list">${appsRowsHtml}</div>
      </section>

      <footer class="footnote">
        口径说明：实时整机功耗来自 AppleSMC <code>PSTR</code>，GPU 来自 <code>IOReport</code>，休眠期间能耗由 Apple Silicon 硬件 PMU 微瓦时累加器自动记录，并与运行平均功耗严格分开统计（总能耗与电费包含运行+休眠）。软件能耗基于内核 <code>rusage_info_v6</code> 硬件能量计数器并自动归并子进程。
      </footer>
    </div>
  `;

  bindEvents();
}

function bindEvents(): void {
  document.querySelectorAll<HTMLButtonElement>("[data-metric]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const m = btn.dataset.metric as "system" | "wall";
      if (m === metricMode) return;
      metricMode = m;
      render();
      await saveSettings({ metric_mode: m });
    });
  });

  document.getElementById("btn-week-mode")?.addEventListener("click", async () => {
    weekMode = weekMode === "7d" ? "calendar" : "7d";
    await saveSettings({ week_mode: weekMode });
    await refreshNow();
  });

  document.querySelectorAll<HTMLButtonElement>("[data-chart]").forEach((btn) => {
    btn.addEventListener("click", () => {
      chartTab = btn.dataset.chart as "realtime" | "hourly" | "daily";
      render();
    });
  });

  document.querySelectorAll<HTMLButtonElement>("[data-apprange]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const r = btn.dataset.apprange as "realtime" | "today" | "week";
      if (r === appRange) return;
      appRange = r;
      await refreshNow();
    });
  });

  document.getElementById("btn-auto")?.addEventListener("click", () => {
    autoRefresh = !autoRefresh;
    render();
  });

  document.getElementById("btn-refresh")?.addEventListener("click", () => {
    refreshNow();
  });

  document.getElementById("btn-ask-ai")?.addEventListener("click", async () => {
    if (!data) return;
    const top3 = (data.apps || [])
      .slice(0, 3)
      .map((a) => `${a.app_name}(${a.share_pct}%)`)
      .join("、");
    try {
      await app.sendMessage({
        role: "user",
        content: [
          {
            type: "text",
            text: `帮我分析一下我这台 Mac 当前的能耗情况：实时 ${data.realtime.system_w}W，今日合计 ${data.today.total_wh}Wh（运行均 ${data.today.active_avg_w}W，休眠均 ${data.today.sleep_avg_w}W），本周合计 ${data.week.total_wh}Wh（运行周均 ${data.week.active_avg_w}W，休眠周均 ${data.week.sleep_avg_w}W），Top 耗电软件：${top3}。有没有异常耗电或省电建议？`,
          },
        ],
      });
    } catch {
      // ignore
    }
  });

  document.getElementById("btn-price")?.addEventListener("click", () => {
    editingPrice = true;
    render();
    const inp = document.getElementById("price-input") as HTMLInputElement | null;
    inp?.focus();
    inp?.select();
  });

  document.getElementById("price-form")?.addEventListener("submit", async (e) => {
    e.preventDefault();
    const inp = document.getElementById("price-input") as HTMLInputElement | null;
    const val = parseFloat(inp?.value || "0.6");
    if (Number.isFinite(val) && val >= 0 && val <= 20) {
      pricePerKwh = val;
      editingPrice = false;
      await saveSettings({ price_per_kwh: val });
      await refreshNow();
    } else {
      editingPrice = false;
      render();
    }
  });

  const searchEl = document.getElementById("app-search") as HTMLInputElement | null;
  searchEl?.addEventListener("input", () => {
    searchQuery = searchEl.value;
    const pos = searchEl.selectionStart || searchQuery.length;
    render();
    const nextEl = document.getElementById("app-search") as HTMLInputElement | null;
    if (nextEl) {
      nextEl.focus();
      nextEl.setSelectionRange(pos, pos);
    }
  });

  document.getElementById("kpi-top-app")?.addEventListener("click", () => {
    if (!data?.top_app) return;
    toggleAppDetail(data.top_app.app_name);
  });

  document.querySelectorAll<HTMLElement>(".app-row").forEach((row) => {
    row.addEventListener("click", () => {
      const name = row.dataset.app;
      if (name) toggleAppDetail(name);
    });
  });

  const tipEl = document.getElementById("chart-tooltip");
  const hoverDot = document.getElementById("hover-dot");
  document.querySelectorAll<SVGRectElement>(".chart-hit").forEach((rect) => {
    rect.addEventListener("mouseenter", () => {
      if (tipEl && rect.dataset.tip) tipEl.textContent = rect.dataset.tip;
      if (hoverDot && rect.dataset.x && rect.dataset.y) {
        hoverDot.setAttribute("cx", rect.dataset.x);
        hoverDot.setAttribute("cy", rect.dataset.y);
        hoverDot.style.display = "block";
      }
    });
  });
}

async function toggleAppDetail(name: string): Promise<void> {
  if (expandedApp === name) {
    expandedApp = null;
    render();
    return;
  }
  expandedApp = name;
  render();
  try {
    const res = await app.callServerTool({
      name: "get_app_power_history",
      arguments: { app_name: name, days: 7 },
    });
    const hist = (res.structuredContent as unknown as AppHistory) || undefined;
    if (hist && hist.app_name) {
      appHistoryCache.set(name, hist);
      if (expandedApp === name) render();
    }
  } catch {
    // ignore
  }
}

async function saveSettings(patch: Record<string, unknown>): Promise<void> {
  try {
    await app.callServerTool({
      name: "update_power_settings",
      arguments: patch,
    });
  } catch {
    // ignore
  }
}

async function refreshNow(): Promise<void> {
  if (inFlight) return;
  inFlight = true;
  try {
    const res = await app.callServerTool({
      name: "get_power_summary",
      arguments: {
        app_range: appRange,
        week_mode: weekMode,
        app_limit: 30,
      },
    });
    const sc = res.structuredContent as unknown as PowerSummary | undefined;
    if (sc) {
      applySummary(sc);
      render();
    }
  } catch {
    // ignore
  } finally {
    inFlight = false;
  }
}

function applySummary(sc: PowerSummary): void {
  data = sc;
  if (sc.settings) {
    pricePerKwh = sc.settings.price_per_kwh ?? pricePerKwh;
    weekMode = sc.settings.week_mode || weekMode;
    metricMode = sc.settings.metric_mode || metricMode;
  }
  if (sc.app_range) {
    appRange = sc.app_range;
  }
}

app.ontoolinput = () => {
  if (!data) render();
};

app.ontoolresult = (result) => {
  const sc = result.structuredContent as unknown as PowerSummary | undefined;
  if (sc) {
    applySummary(sc);
    render();
  }
};

app.onhostcontextchanged = (ctx) => {
  if (ctx.theme) applyDocumentTheme(ctx.theme);
  if (ctx.styles?.variables) applyHostStyleVariables(ctx.styles.variables);
  if (ctx.styles?.css?.fonts) applyHostFonts(ctx.styles.css.fonts);
};

async function boot(): Promise<void> {
  render();
  await app.connect();
  const ctx = app.getHostContext();
  if (ctx?.theme) applyDocumentTheme(ctx.theme);
  if (ctx?.styles?.variables) applyHostStyleVariables(ctx.styles.variables);
  if (ctx?.styles?.css?.fonts) applyHostFonts(ctx.styles.css.fonts);
  const caps = app.getHostCapabilities();
  canSendMessage = Boolean(caps && (caps as Record<string, unknown>).message);

  setTimeout(() => {
    if (!data) refreshNow();
  }, 400);

  setInterval(() => {
    if (autoRefresh && !editingPrice && document.visibilityState !== "hidden") {
      refreshNow();
    }
  }, 5000);
}

boot();
