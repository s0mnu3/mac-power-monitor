import {
  App,
  applyDocumentTheme,
  applyHostFonts,
  applyHostStyleVariables,
} from "@modelcontextprotocol/ext-apps/app-with-deps";
import { icon } from "./icons";
import { renderCalendar, shiftMonth, type CalendarMonth } from "./calendar";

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

interface DayStats {
  has_data: boolean;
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
  today: DayStats;
  week: WeekStats;
  sleep_sessions: SleepSession[];
  top_app: AppItem | null;
  realtime_series: RealtimePoint[];
  today_hourly: HourlyPoint[];
  daily_series: DailyPoint[];
  app_range: "realtime" | "today" | "week";
  apps: AppItem[];
}

interface PowerHistory extends CalendarMonth {
  price_per_kwh: number;
  day: DayStats;
  hourly: HourlyPoint[];
}

type HistoryQuery = { month?: string; date?: string };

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
let view: "overview" | "history" = "overview";
let historyData: PowerHistory | null = null;
let historyQuery: HistoryQuery = {};
let historyError = "";
let historyRequest = 0;
let chartTab: "realtime" | "hourly" | "daily" = "realtime";
let appRange: "realtime" | "today" | "week" = "today";
let weekMode: "7d" | "calendar" = "7d";
let metricMode: "system" | "wall" = "system";
let pricePerKwh = 0.6;
let autoRefresh = true;
let searchQuery = "";
let expandedApp: string | null = null;
let appHistoryCache = new Map<string, AppHistory>();
let summaryRequest = 0;
let summaryError = "";
let canSendMessage = false;
let editingPrice = false;

const app = new App({ name: "MacPowerMonitor", version: "1.2.0" }, {});

function esc(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function energyValue(wh: number): string {
  return wh >= 1000
    ? `${(wh / 1000).toFixed(2)} <small>kWh</small>`
    : `${wh.toFixed(wh < 10 ? 2 : 1)} <small>Wh</small>`;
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

function chartSize() {
  const width = Math.min(1120, document.documentElement.clientWidth);
  const split = view === "history" && width > 820;
  const available = split ? (width - 56) / 2 : width - (width <= 560 ? 18 : width <= 864 ? 24 : 44);
  return {
    W: Math.max(240, available - (width <= 560 ? 26 : 38)),
    H: width <= 560 ? 158 : 196,
  };
}

function renderRealtimeChart(series: RealtimePoint[]): string {
  if (!series || series.length < 2) {
    return `<div class="chart-empty">后台采集中，等待生成更多实时功耗采样点（每 5 秒一条）...</div>`;
  }
  const { W, H } = chartSize();
  const padL = 44;
  const padR = 14;
  const padT = 16;
  const padB = 26;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const vals = series.map((p) => (metricMode === "wall" ? p.wall_est_w : p.system_w));
  const gpuVals = series.map((p) => p.gpu_w);
  const maxVal = Math.max(8, Math.ceil((Math.max(...vals, ...gpuVals) * 1.1) / 4) * 4);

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

  const xCount = Math.min(W < 380 ? 4 : 6, series.length);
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
        <span><i class="dot" style="background:var(--accent-blue)"></i>${metricMode === "wall" ? "墙插估算功耗" : "整机功耗"}</span>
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
    date?: string;
    tipTitle: string;
  }>,
  avgRefWh?: number
): string {
  const { W, H } = chartSize();
  const padL = 53;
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
      const lbl = Number(val.toFixed(val >= 100 ? 0 : val >= 10 ? 1 : 2));
      return `
        <line x1="${padL}" y1="${y.toFixed(1)}" x2="${W - padR}" y2="${y.toFixed(1)}" class="grid-line"/>
        <text x="${padL - 8}" y="${(y + 3.5).toFixed(1)}" class="axis-label" text-anchor="end">${lbl}Wh</text>
      `;
    })
    .join("");

  const slotW = plotW / Math.max(1, items.length);
  const barW = Math.min(52, slotW * 0.66);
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
      const showLabel = items.length <= 10 || i % (W < 370 ? 4 : 3) === 0;
      const label = it.date && W < 500 ? "周" + it.label.slice(-1) : it.label;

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
        ${showLabel ? `<text x="${cx.toFixed(1)}" y="${H - 6}" class="axis-label" text-anchor="middle">${esc(label)}</text>` : ""}
        <rect class="chart-hit" x="${(padL + i * slotW).toFixed(1)}" y="${padT}" width="${slotW.toFixed(1)}" height="${plotH}" data-tip="${esc(tip)}"
          ${it.date ? `data-history-date="${it.date}" role="button" tabindex="0" aria-label="${esc(tip)}，查看详情"` : ""}/>
      `;
    })
    .join("");

  let refSvg = "";
  if (avgRefWh && avgRefWh > 0) {
    const ry = padT + plotH - (avgRefWh / maxWh) * plotH;
    refSvg = `
      <line x1="${padL}" y1="${ry.toFixed(1)}" x2="${W - padR}" y2="${ry.toFixed(1)}" stroke="var(--accent-amber)" stroke-width="1.3" stroke-dasharray="4 4" pointer-events="none"/>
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
        <span><i class="dot" style="background:var(--accent-purple)"></i>休眠能耗</span>
        ${refSvg ? `<span class="average-legend">日均 ${avgRefWh?.toFixed(1)} Wh</span>` : ""}
      </div>
    </div>
  `;
}

function renderHourlyChart(hours: HourlyPoint[], title: string, highlightNow = false): string {
  const wall = metricMode === "wall";
  const currentHour = new Date().getHours();
  return renderStackedBarChart(
    hours.map(h => ({
      label: h.label.slice(0, 2),
      activeWh: wall ? h.wall_active_wh : h.active_wh,
      sleepWh: wall ? h.wall_sleep_wh : h.sleep_wh,
      activeAvgW: wall ? h.wall_avg_w : h.avg_w,
      sleepAvgW: wall ? h.wall_sleep_avg_w : h.sleep_avg_w,
      peakW: h.peak_w,
      activeSec: h.active_sec,
      sleepSec: h.sleep_sec,
      highlight: highlightNow && h.hour === currentHour,
      tipTitle: `${title} ${h.label}`,
    }))
  );
}

function renderHistory(): string {
  if (historyError) {
    return `<div class="error-shell" role="alert">${esc(historyError)}
      <button class="chip-btn" id="history-retry">重新加载</button></div>`;
  }
  const h = historyData;
  if (!h) {
    return `<div class="loading-shell" role="status"><div class="spinner"></div>正在读取历史记录…</div>`;
  }
  const wall = metricMode === "wall";
  const day = h.day;
  const total = wall ? day.wall_total_wh : day.total_wh;
  const cost = wall ? day.wall_cost_cny : day.cost_cny;
  const weekday = "一二三四五六日"[(h.first_weekday + Number(day.date.slice(-2)) - 1) % 7];
  const breakdown = (label: string, wh: number, avg: number, sec: number) => `
    <div class="day-row">
      <span>${label}</span>
      ${sec > 0 ? `<b>${wh.toFixed(2)} Wh</b><span>${fmtDuration(sec)}</span><span>均 ${avg.toFixed(2)} W</span>` : "<span>暂无记录</span>"}
    </div>`;
  return `
    <div class="history-layout" aria-busy="false">
      ${renderCalendar(h, day.date, wall)}
      <section class="panel day-detail" aria-label="当日耗电明细" aria-live="polite">
        <div class="panel-head">
          <div class="panel-title">${icon("calendar")}${day.date} · 周${weekday}</div>
          ${day.has_data ? `<span class="kpi-badge">已记录 ${fmtDuration(day.active_sec + day.sleep_sec)}</span>` : ""}
        </div>
        ${day.has_data ? `
          <div class="day-total">
            <strong>${total.toFixed(2)} <small>Wh</small></strong>
            <span>${(total / 1000).toFixed(5)} 度</span>
            <span>预估电费 <b>${fmtCost(cost)}</b></span>
          </div>
          <div class="day-breakdown">
            ${breakdown("运行", wall ? day.wall_active_wh : day.active_wh, wall ? day.wall_active_avg_w : day.active_avg_w, day.active_sec)}
            ${breakdown("休眠", wall ? day.wall_sleep_wh : day.sleep_wh, wall ? day.wall_sleep_avg_w : day.sleep_avg_w, day.sleep_sec)}
          </div>
          <div class="panel-head">
            <div class="panel-title">${icon("week")}分时耗电量</div>
            ${day.active_sec > 0 ? `<span class="chart-tip">整机峰值 ${day.peak_w.toFixed(1)} W</span>` : ""}
          </div>
          ${renderHourlyChart(h.hourly, day.date.slice(5))}
          <div id="chart-tooltip" class="chart-tip">悬停查看每小时的运行和休眠耗电量</div>
        ` : `<div class="day-empty">这一天没有采集记录</div>`}
      </section>
    </div>
    <footer class="footnote">按本机时间统计，日均只计算有记录的日期。电费按当前电价估算，未采集的时段不计入耗电量。</footer>`;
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

  if (!data && !summaryError) {
    root.innerHTML = `<div class="loading-shell"><div class="spinner"></div><div>正在读取 Mac 硬件能耗数据...</div></div>`;
    return;
  }

  if (!data || data.error) {
    root.innerHTML = `
      <div class="error-shell">
        <div class="error-title">无法读取能耗数据库</div>
        <div class="error-desc">${esc(data?.error || summaryError)}</div>
        <button class="chip-btn accent" id="btn-retry">重新检查</button>
      </div>
    `;
    document.getElementById("btn-retry")?.addEventListener("click", () => refreshNow());
    return;
  }

  const m = data.machine;
  const statusDot = m.daemon_alive
    ? `<span class="status-pill ok" title="后台每 ${m.interval_sec} 秒采样一次"><i></i>采集中</span>`
    : `<span class="status-pill warn" title="上次采样距今 ${m.last_sample_age_sec} 秒"><i></i>采集暂停</span>`;
  const priceControl = editingPrice
    ? `<form id="price-form" class="price-form" title="按 Esc 取消修改">
         <span>¥</span>
         <input id="price-input" type="number" aria-label="每度电价" step="0.01" min="0" max="20" value="${pricePerKwh.toFixed(2)}" />
         <span>/度</span>
         <button type="submit" class="btn-xs primary">保存</button>
       </form>`
    : `<button id="btn-price" class="chip-btn" title="点击修改电价">¥${pricePerKwh.toFixed(2)}/度</button>`;

  root.innerHTML = `
    <div class="shell">
      <header class="topbar">
        <div class="brand-group">
          <div class="brand-mark" aria-hidden="true"></div>
          <div>
            <div class="brand-title">Mac 能耗监控</div>
            <div class="brand-sub">${esc(m.cpu_brand)} · ${esc(m.model)}</div>
          </div>
          ${view === "overview" ? statusDot : ""}
        </div>
        <div class="controls">
          ${view === "overview" ? `<button id="btn-auto" class="chip-btn" aria-pressed="${autoRefresh}" title="切换每 5 秒自动刷新">
            <span class="toggle"></span><span class="auto-label">自动刷新</span>${autoRefresh ? "5s" : "关"}
          </button>` : ""}
          <button id="btn-refresh" class="chip-btn" title="立即刷新" aria-label="立即刷新">${icon("refresh")}${view === "history" ? "刷新记录" : ""}</button>
          ${view === "overview" && canSendMessage ? `<button id="btn-ask-ai" class="chip-btn accent" aria-label="AI 诊断">${icon("spark")}<span>AI 诊断</span></button>` : ""}
        </div>
      </header>
      <div class="view-bar">
        <nav aria-label="查看能耗">
          <button data-view="overview" aria-pressed="${view === "overview"}">${icon("wave")}能耗概览</button>
          <button data-view="history" aria-pressed="${view === "history"}">${icon("calendar")}历史日历</button>
        </nav>
        <div class="controls">
          <div class="seg" role="group" aria-label="功耗口径">
            <button class="seg-btn ${metricMode === "system" ? "active" : ""}" data-metric="system" title="AppleSMC PSTR 整机直流功耗">整机</button>
            <button class="seg-btn ${metricMode === "wall" ? "active" : ""}" data-metric="wall" title="含电源转换效率损耗的墙插估算">墙插</button>
          </div>
          ${priceControl}
        </div>
      </div>
      ${summaryError && view === "overview" ? `<div role="alert" class="notice">${esc(summaryError)}</div>` : ""}
      ${view === "history" ? renderHistory() : renderOverview(data)}
    </div>
  `;

  bindEvents();
}

function renderAppRows(apps: AppItem[]): string {
  const q = searchQuery.trim().toLowerCase();
  const filteredApps = apps.filter(
    (a) => !q || a.app_name.toLowerCase().includes(q)
  );
  const maxShare = Math.max(1, ...filteredApps.map((a) => a.share_pct));

  if (!filteredApps.length) {
    return `<div class="empty-row">${q ? "没有匹配的软件" : "暂无软件能耗记录"}</div>`;
  }
  return filteredApps.map((a, idx) => {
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
      <div class="app-row ${isExp ? "expanded" : ""}" role="button" tabindex="0" aria-expanded="${isExp}" data-app="${esc(a.app_name)}">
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
          ${icon("right")}
        </div>
        ${isExp ? `<div class="app-detail">${renderMiniAppHistory(appHistoryCache.get(a.app_name))}</div>` : ""}
      </div>
    `;
  }).join("");
}

function renderOverview(data: PowerSummary): string {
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

  let chartHtml = "";
  if (chartTab === "realtime") {
    chartHtml = renderRealtimeChart(data.realtime_series);
  } else if (chartTab === "hourly") {
    chartHtml = renderHourlyChart(data.today_hourly, "今日", true);
  } else {
    chartHtml = renderStackedBarChart(
      data.daily_series.map((d, idx) => ({
        date: d.date,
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

  const appsRowsHtml = renderAppRows(data.apps);

  const topApp = data.top_app;
  const topAppMain = topApp ? topApp.app_name : "—";
  const rangeLabel = appRange === "realtime" ? "实时" : appRange === "today" ? "今日" : weekMode === "7d" ? "近 7 天" : "本周";
  const energyLine = (label: string, wh: number, avg: number, sec: number) =>
    `<div class="kpi-line" title="${label}时长 ${fmtDuration(sec)}">
      <span>${label}</span>
      ${sec > 0 ? `<b>${wh.toFixed(1)} Wh</b><span class="kpi-duration">${fmtDuration(sec)}</span><span>均 ${avg.toFixed(1)} W</span>` : "<span>暂无记录</span>"}
    </div>`;

  const sleepPanelHtml =
    data.sleep_sessions && data.sleep_sessions.length > 0
      ? `
      <section class="panel sleep-panel">
        <div class="panel-head">
          <div class="panel-title">${icon("sleep")}近期休眠</div>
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
                  <span class="sleep-val"><b>${sWh.toFixed(2)} Wh</b> · 平均 ${sAvg.toFixed(2)} W</span>
                </div>
              `;
            })
            .join("")}
        </div>
      </section>`
      : "";

  return `
      <section class="kpi-grid">
        <div class="kpi-card live">
          <div class="kpi-head">
            <span>${icon("bolt")}实时功耗</span>
            <span class="kpi-tag">${isWall ? "墙插估算" : "整机"}</span>
          </div>
          <div class="kpi-value" style="color:${fmtPowerColor(curW)}">${rt.ts ? `${curW.toFixed(1)} <small>W</small>` : "—"}</div>
          <div class="kpi-line"><span>SoC</span><b>${rt.soc_w.toFixed(1)} W</b><span>${rt.cpu_temp_c.toFixed(1)} °C</span></div>
          <div class="kpi-line"><span>GPU</span><b>${rt.gpu_w.toFixed(2)} W</b></div>
        </div>

        <div class="kpi-card today">
          <div class="kpi-head">
            <span title="${td.date}">${icon("today")}今日能耗</span>
            <span class="kpi-tag">${fmtCost(todayCost)}</span>
          </div>
          <div class="kpi-value">${td.has_data ? energyValue(todayTotalWh) : "—"}</div>
          ${energyLine("运行", todayActWh, todayActAvgW, td.active_sec)}
          ${energyLine("休眠", todaySlpWh, todaySlpAvgW, td.sleep_sec)}
        </div>

        <div class="kpi-card week">
          <div class="kpi-head">
            <button id="btn-week-mode" aria-label="切换近 7 天和自然周" title="切换近 7 天和自然周">${icon("week")}${weekMode === "7d" ? "近 7 天" : "自然周"}${icon("switch")}</button>
            <span class="kpi-tag">${fmtCost(weekCost)}</span>
          </div>
          <div class="kpi-value">${wk.days_recorded ? energyValue(weekTotalWh) : "—"}</div>
          ${energyLine("运行", weekActWh, weekActAvgW, wk.active_sec)}
          ${energyLine("休眠", weekSlpWh, weekSlpAvgW, wk.sleep_sec)}
        </div>

        <button class="kpi-card top-app" id="kpi-top-app" title="查看软件能耗明细">
          <span class="kpi-head"><span>${icon("app")}耗电榜首</span><span class="kpi-tag">${rangeLabel}</span></span>
          <span class="kpi-value app-title" title="${esc(topAppMain)}">${esc(topAppMain)}</span>
          ${topApp ? `
            <span class="kpi-line"><span>折算</span><b>${appRange === "realtime" ? topApp.est_system_w.toFixed(2) + " W" : topApp.est_system_wh.toFixed(2) + " Wh"}</b></span>
            <span class="kpi-line"><span>占比</span><b>${topApp.share_pct.toFixed(1)}%</b>${icon("right")}</span>
          ` : '<span class="kpi-line">暂无软件记录</span>'}
        </button>
      </section>

      <section class="panel trend-panel">
        <div class="panel-head">
          <div class="panel-title">${icon("wave")}${chartTab === "realtime" ? "功耗趋势" : "耗电趋势"}</div>
          <div class="seg" role="group" aria-label="图表范围">
            <button class="seg-btn ${chartTab === "realtime" ? "active" : ""}" data-chart="realtime">近 15 分钟</button>
            <button class="seg-btn ${chartTab === "hourly" ? "active" : ""}" data-chart="hourly">今日分时</button>
            <button class="seg-btn ${chartTab === "daily" ? "active" : ""}" data-chart="daily">${weekMode === "7d" ? "近 7 天" : "本周"}</button>
          </div>
        </div>
        ${chartHtml}
        <div id="chart-tooltip" class="chart-tip">${chartTab === "daily" ? "点击柱形查看当日明细" : chartTab === "hourly" ? "悬停查看分时耗电量" : "悬停查看采样值"}</div>
      </section>

      <div class="overview-lower ${sleepPanelHtml ? "with-sleep" : ""}">
        <section class="panel app-panel">
          <div class="panel-head">
            <div class="panel-title-group">
              <div class="panel-title">${icon("app")}软件能耗排行</div>
              <div class="seg" role="group" aria-label="软件排行范围">
                <button class="seg-btn ${appRange === "realtime" ? "active" : ""}" data-apprange="realtime">实时</button>
                <button class="seg-btn ${appRange === "today" ? "active" : ""}" data-apprange="today">今日</button>
                <button class="seg-btn ${appRange === "week" ? "active" : ""}" data-apprange="week">${weekMode === "7d" ? "近 7 天" : "本周"}</button>
              </div>
            </div>
            <label class="search-box">${icon("search")}<input id="app-search" type="search" aria-label="筛选软件" placeholder="筛选软件" value="${esc(searchQuery)}" /></label>
          </div>
          <div class="app-list">${appsRowsHtml}</div>
        </section>
        ${sleepPanelHtml}
      </div>

      <footer class="footnote">
        整机功耗来自 AppleSMC PSTR，GPU 来自 IOReport。休眠能耗由 PMU 记录，单独计算均值。软件排行按运行期的芯片能耗折算整机用电。
      </footer>
  `;
}

function activateOnKey(event: KeyboardEvent): void {
  if (event.key === "Enter" || event.key === " ") {
    event.preventDefault();
    (event.target as Element).dispatchEvent(new MouseEvent("click", { bubbles: true }));
  }
}

function bindHistoryEvents(): void {
  const h = historyData;
  document.getElementById("history-retry")?.addEventListener("click", () => loadHistory(historyQuery));
  if (!h) return;
  document.querySelectorAll<HTMLButtonElement>("[data-date]").forEach(btn => {
    btn.addEventListener("click", () => loadHistory({ date: btn.dataset.date }));
  });
  document.querySelectorAll<HTMLButtonElement>("[data-shift]").forEach(btn => {
    btn.addEventListener("click", () => loadHistory({ month: shiftMonth(h.month, Number(btn.dataset.shift)) }));
  });
  const year = document.querySelector<HTMLSelectElement>("#cal-year");
  const month = document.querySelector<HTMLSelectElement>("#cal-month");
  const changeMonth = () => {
    const target = `${year?.value}-${month?.value}`;
    const latest = h.today.slice(0, 7);
    loadHistory({ month: target > latest ? latest : target });
  };
  year?.addEventListener("change", changeMonth);
  month?.addEventListener("change", changeMonth);
  document.getElementById("cal-today")?.addEventListener("click", () => loadHistory({ date: h.today }));
}

function bindEvents(): void {
  if (view === "history") bindHistoryEvents();
  document.querySelectorAll<HTMLButtonElement>("[data-view]").forEach(btn => {
    btn.addEventListener("click", () => {
      if (view === btn.dataset.view) return;
      view = btn.dataset.view as "overview" | "history";
      editingPrice = false;
      render();
      refreshNow();
    });
  });

  document.querySelectorAll<HTMLButtonElement>("[data-metric]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const m = btn.dataset.metric as "system" | "wall";
      if (m === metricMode) return;
      ++summaryRequest;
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

  document.getElementById("price-input")?.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      editingPrice = false;
      render();
      document.getElementById("btn-price")?.focus();
    }
  });

  const searchEl = document.querySelector<HTMLInputElement>("#app-search");
  const list = document.querySelector<HTMLElement>(".app-list");
  searchEl?.addEventListener("input", () => {
    searchQuery = searchEl.value;
    if (list && data) list.innerHTML = renderAppRows(data.apps);
  });
  list?.addEventListener("keydown", activateOnKey);
  list?.addEventListener("click", event => {
    const row = (event.target as Element).closest<HTMLElement>(".app-row");
    if (row?.dataset.app) toggleAppDetail(row.dataset.app);
  });

  document.getElementById("kpi-top-app")?.addEventListener("click", () => {
    if (!data?.top_app) return;
    searchQuery = "";
    expandedApp = null;
    toggleAppDetail(data.top_app.app_name);
    document.querySelector(".app-row.expanded")?.scrollIntoView({ block: "nearest" });
  });

  const tipEl = document.getElementById("chart-tooltip");
  const defaultTip = tipEl?.textContent || "";
  const hoverDot = document.getElementById("hover-dot");
  document.querySelector(".chart-svg")?.addEventListener("mouseleave", () => {
    if (tipEl) tipEl.textContent = defaultTip;
    if (hoverDot) hoverDot.style.display = "none";
  });
  document.querySelectorAll<SVGRectElement>(".chart-hit").forEach((rect) => {
    if (rect.dataset.historyDate) {
      rect.addEventListener("keydown", activateOnKey);
      rect.addEventListener("click", () => {
        view = "history";
        loadHistory({ date: rect.dataset.historyDate });
      });
    }
    const showPoint = () => {
      if (tipEl && rect.dataset.tip) tipEl.textContent = rect.dataset.tip;
      if (hoverDot && rect.dataset.x && rect.dataset.y) {
        hoverDot.setAttribute("cx", rect.dataset.x);
        hoverDot.setAttribute("cy", rect.dataset.y);
        hoverDot.style.display = "block";
      }
    };
    rect.addEventListener("mouseenter", showPoint);
    rect.addEventListener("focus", showPoint);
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
      if (expandedApp === name && view === "overview") render();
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

async function loadHistory(query: HistoryQuery): Promise<void> {
  const request = ++historyRequest;
  historyQuery = query;
  historyError = "";
  const layout = document.querySelector(".history-layout");
  if (layout) layout.setAttribute("aria-busy", "true");
  else render();
  try {
    const res = await app.callServerTool({ name: "get_power_history", arguments: query });
    if (request !== historyRequest || view !== "history") return;
    const history = res.structuredContent as unknown as PowerHistory | undefined;
    if (res.isError || !history?.day) {
      const first = res.content?.[0];
      throw new Error(first?.type === "text" ? first.text : "无法读取历史记录");
    }
    historyData = history;
    historyQuery = { date: history.day.date };
    pricePerKwh = history.price_per_kwh;
  } catch (err) {
    if (request !== historyRequest || view !== "history") return;
    historyError = err instanceof Error ? err.message : "无法读取历史记录";
  }
  const focus = document.activeElement as HTMLElement | null;
  render();
  if (focus?.dataset.date) {
    document.querySelector<HTMLButtonElement>('.cal-day[aria-pressed="true"]')?.focus({ preventScroll: true });
  } else if (focus?.id) {
    document.getElementById(focus.id)?.focus({ preventScroll: true });
  }
}

async function refreshNow(): Promise<void> {
  if (view === "history") return loadHistory(historyQuery);
  const request = ++summaryRequest;
  try {
    const res = await app.callServerTool({
      name: "get_power_summary",
      arguments: {
        app_range: appRange,
        ...(data?.settings ? { week_mode: weekMode } : {}),
        app_limit: 30,
      },
    });
    const sc = res.structuredContent as unknown as PowerSummary | undefined;
    if (request !== summaryRequest || view !== "overview") return;
    if (res.isError || !sc) {
      const first = res.content?.[0];
      throw new Error(first?.type === "text" ? first.text : "读取失败，请重新刷新。");
    }
    applySummary(sc);
  } catch (err) {
    if (request !== summaryRequest || view !== "overview") return;
    summaryError = err instanceof Error ? err.message : "读取失败，请重新刷新。";
  }
  if (!editingPrice && document.activeElement?.id !== "app-search") render();
}

function applySummary(sc: PowerSummary): void {
  summaryError = "";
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
  if (sc?.machine || sc?.error) {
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

  let viewportWidth = document.documentElement.clientWidth;
  let resizeTimer: number;
  window.addEventListener("resize", () => {
    if (viewportWidth === document.documentElement.clientWidth) return;
    viewportWidth = document.documentElement.clientWidth;
    clearTimeout(resizeTimer);
    resizeTimer = window.setTimeout(() => {
      if (!editingPrice) render();
    }, 120);
  });

  setInterval(() => {
    if (view === "overview" && autoRefresh && !editingPrice && document.activeElement?.id !== "app-search" && document.visibilityState !== "hidden") {
      refreshNow();
    }
  }, 5000);
}

boot();
