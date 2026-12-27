interface CalendarDay {
  date: string;
  has_data: boolean;
  total_wh: number | null;
  wall_total_wh: number | null;
}

export interface CalendarMonth {
  month: string;
  today: string;
  first_weekday: number;
  days: CalendarDay[];
  summary: {
    days_recorded: number;
    total_wh: number;
    wall_total_wh: number;
    daily_avg_wh: number;
    wall_daily_avg_wh: number;
  };
}

export function shiftMonth(month: string, offset: number): string {
  const [year, number] = month.split("-").map(Number);
  return new Date(Date.UTC(year, number - 1 + offset, 1)).toISOString().slice(0, 7);
}

export function renderCalendar(h: CalendarMonth, selected: string, wall: boolean): string {
  const [year, month] = h.month.split("-");
  const currentMonth = h.today.slice(0, 7);
  const currentYear = Number(currentMonth.slice(0, 4));
  const years = Array.from({ length: currentYear - 1970 + 1 }, (_, i) => {
    const value = currentYear - i;
    return `<option value="${value}" ${value === Number(year) ? "selected" : ""}>${value} 年</option>`;
  });
  const months = Array.from({ length: 12 }, (_, i) => {
    const value = String(i + 1).padStart(2, "0");
    return `<option value="${value}" ${value === month ? "selected" : ""} ${year + "-" + value > currentMonth ? "disabled" : ""}>${i + 1} 月</option>`;
  });
  const { summary } = h;
  const total = wall ? summary.wall_total_wh : summary.total_wh;
  const avg = wall ? summary.wall_daily_avg_wh : summary.daily_avg_wh;
  const usage = h.days.map(d => wall ? d.wall_total_wh : d.total_wh);
  const max = Math.max(0.01, ...usage.map(wh => wh ?? 0));
  const cells = h.days.map((day, i) => {
    const wh = usage[i];
    const future = day.date > h.today;
    const label = future ? "未来日期" : wh == null ? "无记录" : `${wh.toFixed(2)} Wh`;
    const value = wh == null ? "—" : wh >= 10 ? wh.toFixed(0) : Number(wh.toFixed(2)).toString();
    return `
      <button type="button" class="cal-day ${day.has_data ? "recorded" : ""}" data-date="${day.date}"
        aria-pressed="${selected === day.date}" ${day.date === h.today ? 'aria-current="date"' : ""}
        aria-label="${day.date} ${label}" title="${day.date} · ${label}" ${future ? "disabled" : ""}
        ${i === 0 ? `style="grid-column-start:${h.first_weekday + 1}"` : ""}>
        <span class="cal-number">${i + 1}</span>
        <span class="cal-value">${future ? "" : value}</span>
        ${wh != null && wh > 0 ? `<span class="cal-bar" style="width:${(wh / max * 100).toFixed(2)}%"></span>` : ""}
      </button>`;
  });
  return `
    <section class="panel calendar" aria-label="历史耗电日历">
      <div class="cal-nav">
        <button class="chip-btn" data-shift="-1" aria-label="上个月" ${h.month === "1970-01" ? "disabled" : ""}>‹</button>
        <select class="chip-btn" id="cal-year" aria-label="年份">${years.join("")}</select>
        <select class="chip-btn" id="cal-month" aria-label="月份">${months.join("")}</select>
        <button class="chip-btn" data-shift="1" aria-label="下个月" ${h.month >= currentMonth ? "disabled" : ""}>›</button>
        <button class="chip-btn" id="cal-today">今天</button>
      </div>
      <div class="cal-summary">
        ${summary.days_recorded
          ? `<span>月累计<b>${total >= 1000 ? (total / 1000).toFixed(2) + " 度" : total.toFixed(2) + " Wh"}</b></span>
             <span>日均耗电<b>${avg.toFixed(1)} Wh</b></span><span>有记录<b>${summary.days_recorded} 天</b></span>`
          : "该月暂无采集记录"}
      </div>
      <div class="cal-grid">
        ${[..."一二三四五六日"].map(d => `<span class="cal-weekday">${d}</span>`).join("")}
        ${cells.join("")}
      </div>
      <div class="cal-caption"><span>每日耗电量（Wh）</span><span>— 无记录</span></div>
    </section>`;
}
