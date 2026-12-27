#!/usr/bin/env python3
"""
Mac Power Monitor MCP Server (stdio JSON-RPC 2.0 + MCP Apps ui:// resource).
Reads live, sleep, and historical power metrics collected by mac-power-daemon in SQLite.
Active and sleep average power are strictly separated so sleep never dilutes active averages.
Zero third-party Python dependencies.
"""

from __future__ import annotations

import calendar
import datetime
import json
import os
import re
import sqlite3
import sys
import time
from pathlib import Path

PLUGIN_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_DB = Path.home() / "Library" / "Application Support" / "MacPowerStats" / "power.db"
DB_PATH = Path(os.environ.get("MAC_POWER_DB", str(DEFAULT_DB)))
APP_HTML_PATH = Path(os.environ.get("MAC_POWER_APP_HTML", str(PLUGIN_ROOT / "ui" / "app.html")))

APP_URI = "ui://mac-power/dashboard.html"
MIME_MCP_APP = "text/html;profile=mcp-app"


def open_db() -> sqlite3.Connection:
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(DB_PATH), timeout=5.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    return conn


def get_meta(conn: sqlite3.Connection) -> dict:
    try:
        rows = conn.execute("SELECT key, value FROM meta").fetchall()
        return {r["key"]: r["value"] for r in rows}
    except sqlite3.OperationalError:
        return {}


def set_meta(conn: sqlite3.Connection, key: str, value: str) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)"
    )
    conn.execute(
        "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", (key, str(value))
    )
    conn.commit()


def midnight(day: datetime.date) -> int:
    return int(datetime.datetime.combine(day, datetime.time.min).timestamp())


def safe_avg_w(wh: float, sec: float) -> float:
    return (wh * 3600.0 / sec) if sec > 0 else 0.0


def energy_stats(rows: list[sqlite3.Row], price: float) -> dict:
    """Sum unrounded hourly readings before computing costs and time-weighted averages."""
    active_sec = sum(r["active_sec"] for r in rows)
    sleep_sec = sum(r["sleep_sec"] for r in rows)
    stats = {
        "has_data": bool(rows),
        "active_sec": round(active_sec, 1),
        "sleep_sec": round(sleep_sec, 1),
        "peak_w": round(max((r["peak_w"] for r in rows), default=0.0), 2),
        "min_w": round(min((r["min_w"] for r in rows if r["min_w"] < 9000), default=0.0), 2),
        "gpu_wh": round(sum(r["gpu_wh"] for r in rows), 2),
        "max_temp_c": round(max((r["max_temp_c"] for r in rows), default=0.0), 1),
    }
    for prefix, active_col, sleep_col in (
        ("", "energy_wh", "sleep_energy_wh"),
        ("wall_", "wall_energy_wh", "sleep_wall_energy_wh"),
    ):
        active = sum(r[active_col] for r in rows)
        sleep = sum(r[sleep_col] for r in rows)
        stats[prefix + "total_wh"] = round(active + sleep, 2)
        stats[prefix + "active_wh"] = round(active, 2)
        stats[prefix + "sleep_wh"] = round(sleep, 2)
        stats[prefix + "active_avg_w"] = round(safe_avg_w(active, active_sec), 2)
        stats[prefix + "avg_w"] = stats[prefix + "active_avg_w"]
        stats[prefix + "sleep_avg_w"] = round(safe_avg_w(sleep, sleep_sec), 2)
        stats[prefix + "cost_cny"] = round((active + sleep) / 1000 * price, 4)
    return stats


def read_period(conn: sqlite3.Connection, first: datetime.date, last: datetime.date, price: float):
    """Read one inclusive local date range in a single indexed query."""
    rows = conn.execute(
        "SELECT * FROM hourly_stats WHERE hour_ts >= ? AND hour_ts < ? ORDER BY hour_ts",
        (midnight(first), midnight(last + datetime.timedelta(days=1))),
    ).fetchall()
    by_day = {first + datetime.timedelta(days=i): [] for i in range((last - first).days + 1)}
    for row in rows:
        by_day[datetime.date.fromtimestamp(row["hour_ts"])].append(row)

    daily = {
        day: {"date": day.isoformat(), **energy_stats(hours, price)}
        for day, hours in by_day.items()
    }
    stats = energy_stats(rows, price)
    stats["days_recorded"] = sum(bool(hours) for hours in by_day.values())
    denom = max(1, stats["days_recorded"])
    stats["daily_avg_wh"] = round(sum(r["energy_wh"] + r["sleep_energy_wh"] for r in rows) / denom, 2)
    stats["wall_daily_avg_wh"] = round(sum(r["wall_energy_wh"] + r["sleep_wall_energy_wh"] for r in rows) / denom, 2)
    return stats, daily, by_day


def chart_point(stats: dict) -> dict:
    fields = (
        "active_wh", "sleep_wh", "wall_active_wh", "wall_sleep_wh",
        "avg_w", "wall_avg_w", "sleep_avg_w", "wall_sleep_avg_w",
        "peak_w", "active_sec", "sleep_sec",
    )
    return {
        **{key: stats[key] for key in fields},
        "energy_wh": stats["total_wh"],
        "wall_energy_wh": stats["wall_total_wh"],
    }


def hourly_series(day: datetime.date, rows: list[sqlite3.Row]) -> list[dict]:
    # The daemon buckets by epoch hour. Walk real hours between local midnights
    # so a daylight-saving change doesn't lose an hour or include tomorrow.
    first = (midnight(day) + 3599) // 3600 * 3600
    end = midnight(day + datetime.timedelta(days=1))
    by_hour = {r["hour_ts"]: r for r in rows}
    points = []
    for ts in range(first, end, 3600):
        dt = datetime.datetime.fromtimestamp(ts)
        row = by_hour.get(ts)
        points.append({
            "hour": dt.hour,
            "label": dt.strftime("%H:%M") + (" (2)" if dt.fold else ""),
            **chart_point(energy_stats([row] if row else [], 0)),
        })
    return points


def query_power_summary(
    app_range: str = "today",
    week_mode: str = "",
    app_limit: int = 25,
    price_per_kwh: float | None = None,
) -> dict:
    now_ts = int(time.time())
    now_dt = datetime.datetime.fromtimestamp(now_ts)
    today = now_dt.date()
    today_start_ts = midnight(today)

    if not DB_PATH.exists():
        return {
            "error": "数据库尚未生成，请确认后台采集服务 mac-power-daemon 已启动。",
            "db_path": str(DB_PATH),
        }

    conn = open_db()
    try:
        meta = get_meta(conn)
        saved_price = float(meta.get("price_per_kwh", "0.60"))
        eff_price = float(price_per_kwh) if price_per_kwh is not None else saved_price
        eff_week_mode = week_mode or meta.get("week_mode", "7d")
        if eff_week_mode not in ("7d", "calendar"):
            eff_week_mode = "7d"
        metric_mode = meta.get("metric_mode", "system")
        if metric_mode not in ("system", "wall"):
            metric_mode = "system"

        week_start = today - datetime.timedelta(days=today.weekday() if eff_week_mode == "calendar" else 6)
        week_start_ts = midnight(week_start)

        latest = conn.execute(
            "SELECT * FROM samples ORDER BY ts DESC LIMIT 1"
        ).fetchone()
        last_ts = int(latest["ts"]) if latest else 0
        age_sec = max(0, now_ts - last_ts) if last_ts else 999999
        daemon_alive = age_sec <= 30

        realtime = {
            "ts": last_ts,
            "age_sec": age_sec,
            "system_w": round(float(latest["system_w"]), 2) if latest else 0.0,
            "dc_in_w": round(float(latest["dc_in_w"]), 2) if latest else 0.0,
            "wall_est_w": round(float(latest["wall_est_w"]), 2) if latest else 0.0,
            "soc_w": round(float(latest["soc_w"]), 2) if latest else 0.0,
            "gpu_w": round(float(latest["gpu_w"]), 2) if latest else 0.0,
            "cpu_temp_c": round(float(latest["cpu_temp_c"]), 1) if latest else 0.0,
            "battery_pct": int(latest["battery_pct"]) if latest else -1,
            "has_battery": (int(latest["battery_pct"]) >= 0) if latest else False,
            "is_charging": bool(latest["is_charging"]) if latest else False,
            "external_connected": bool(latest["external_connected"]) if latest else True,
        }

        week_stats, daily, by_day = read_period(conn, week_start, today, eff_price)
        week_stats.update(mode=eff_week_mode, start_date=week_start.isoformat(), end_date=today.isoformat())
        today_stats = daily[today]
        today_hourly = hourly_series(today, by_day[today])
        daily_series = [
            {
                "date": stats["date"],
                "label": day.strftime("%m/%d"),
                "weekday": "周" + "一二三四五六日"[day.weekday()],
                **chart_point(stats),
            }
            for day, stats in daily.items()
        ]

        # Recent sleep sessions (within selected week range)
        sleep_sessions = []
        try:
            s_rows = conn.execute(
                """
                SELECT start_ts, end_ts, duration_sec, energy_wh, wall_energy_wh, avg_w, wall_avg_w
                FROM sleep_sessions
                WHERE end_ts >= ?
                ORDER BY start_ts DESC
                LIMIT 10
                """,
                (week_start_ts,),
            ).fetchall()
            for sr in s_rows:
                st = datetime.datetime.fromtimestamp(int(sr["start_ts"]))
                et = datetime.datetime.fromtimestamp(int(sr["end_ts"]))
                sleep_sessions.append(
                    {
                        "start_ts": int(sr["start_ts"]),
                        "end_ts": int(sr["end_ts"]),
                        "start_label": st.strftime("%m/%d %H:%M"),
                        "end_label": et.strftime("%H:%M") if st.date() == et.date() else et.strftime("%m/%d %H:%M"),
                        "duration_sec": round(float(sr["duration_sec"]), 1),
                        "energy_wh": round(float(sr["energy_wh"]), 3),
                        "wall_energy_wh": round(float(sr["wall_energy_wh"]), 3),
                        "avg_w": round(float(sr["avg_w"]), 2),
                        "wall_avg_w": round(float(sr["wall_avg_w"]), 2),
                    }
                )
        except sqlite3.OperationalError:
            sleep_sessions = []

        # Recent 15 min realtime waveform
        rt_rows = conn.execute(
            """
            SELECT ts, system_w, wall_est_w, soc_w, gpu_w, cpu_temp_c
            FROM samples
            WHERE ts >= ?
            ORDER BY ts ASC
            """,
            (now_ts - 900,),
        ).fetchall()
        realtime_series = [
            {
                "ts": int(r["ts"]),
                "time": datetime.datetime.fromtimestamp(int(r["ts"])).strftime("%H:%M:%S"),
                "system_w": round(float(r["system_w"]), 2),
                "wall_est_w": round(float(r["wall_est_w"]), 2),
                "soc_w": round(float(r["soc_w"]), 2),
                "gpu_w": round(float(r["gpu_w"]), 2),
                "cpu_temp_c": round(float(r["cpu_temp_c"]), 1),
            }
            for r in rt_rows[-180:]
        ]

        # App power ranking (active periods only)
        eff_app_range = app_range if app_range in ("realtime", "today", "week") else "today"
        apps = []
        if eff_app_range == "realtime":
            rows = conn.execute(
                """
                SELECT app_name, bundle_path, power_w, self_w, billed_w, est_system_w,
                       cpu_pct, wakeups_per_sec, mem_mb, proc_count
                FROM app_realtime
                ORDER BY power_w DESC
                LIMIT ?
                """,
                (max(1, min(app_limit, 100)),),
            ).fetchall()
            total_hw_w = sum(float(r["power_w"]) for r in rows) or 1e-9
            for r in rows:
                hw_w = float(r["power_w"])
                apps.append(
                    {
                        "app_name": r["app_name"],
                        "bundle_path": r["bundle_path"],
                        "est_system_w": round(float(r["est_system_w"]), 2),
                        "est_system_wh": 0.0,
                        "hw_power_w": round(hw_w, 3),
                        "hw_energy_wh": 0.0,
                        "share_pct": round((hw_w / total_hw_w) * 100.0, 1),
                        "cpu_pct": round(float(r["cpu_pct"]), 1),
                        "wakeups_per_sec": round(float(r["wakeups_per_sec"]), 1),
                        "mem_mb": round(float(r["mem_mb"]), 0),
                        "proc_count": int(r["proc_count"]),
                        "active_sec": 0.0,
                    }
                )
        else:
            since_ts = today_start_ts if eff_app_range == "today" else week_start_ts
            total_row = conn.execute(
                "SELECT COALESCE(SUM(est_system_wh), 0) AS s FROM app_hourly_stats WHERE hour_ts >= ?",
                (since_ts,),
            ).fetchone()
            total_app_sys_wh = float(total_row["s"]) or 1e-9

            rows = conn.execute(
                """
                SELECT
                    app_name,
                    MAX(bundle_path) AS bundle_path,
                    SUM(energy_wh) AS hw_wh,
                    SUM(self_energy_wh) AS self_wh,
                    SUM(billed_energy_wh) AS billed_wh,
                    SUM(est_system_wh) AS est_sys_wh,
                    SUM(cpu_sec) AS cpu_sec,
                    SUM(wakeups) AS wakeups,
                    SUM(active_sec) AS active_sec
                FROM app_hourly_stats
                WHERE hour_ts >= ?
                GROUP BY app_name
                ORDER BY est_sys_wh DESC
                LIMIT ?
                """,
                (since_ts, max(1, min(app_limit, 100))),
            ).fetchall()

            rt_info = {
                r["app_name"]: (float(r["mem_mb"]), int(r["proc_count"]), float(r["est_system_w"]))
                for r in conn.execute("SELECT app_name, mem_mb, proc_count, est_system_w FROM app_realtime").fetchall()
            }

            period_sec = (today_stats if eff_app_range == "today" else week_stats)["active_sec"]
            for r in rows:
                hw_wh = float(r["hw_wh"])
                est_wh = float(r["est_sys_wh"])
                a_sec = float(r["active_sec"])
                denom_sec = a_sec if a_sec > 0 else max(period_sec, 1.0)
                mem_mb, p_cnt, rt_w = rt_info.get(r["app_name"], (0.0, 0, 0.0))
                apps.append(
                    {
                        "app_name": r["app_name"],
                        "bundle_path": r["bundle_path"] or "",
                        "est_system_wh": round(est_wh, 3),
                        "est_system_w": round(safe_avg_w(est_wh, denom_sec), 2),
                        "realtime_w": round(rt_w, 2),
                        "hw_energy_wh": round(hw_wh, 4),
                        "hw_power_w": round(safe_avg_w(hw_wh, denom_sec), 3),
                        "share_pct": round((est_wh / total_app_sys_wh) * 100.0, 1),
                        "cpu_pct": round((float(r["cpu_sec"]) / denom_sec) * 100.0, 1),
                        "wakeups": int(r["wakeups"]),
                        "mem_mb": round(mem_mb, 0),
                        "proc_count": p_cnt,
                        "active_sec": round(a_sec, 1),
                    }
                )

        top_app = apps[0] if apps else None

        return {
            "generated_at": now_ts,
            "machine": {
                "model": meta.get("hw_model", "Mac"),
                "cpu_brand": meta.get("cpu_brand", "Apple Silicon"),
                "interval_sec": int(meta.get("interval_sec", "5")),
                "daemon_alive": daemon_alive,
                "last_sample_age_sec": age_sec,
            },
            "settings": {
                "price_per_kwh": round(eff_price, 3),
                "week_mode": eff_week_mode,
                "metric_mode": metric_mode,
            },
            "realtime": realtime,
            "today": today_stats,
            "week": week_stats,
            "sleep_sessions": sleep_sessions,
            "top_app": top_app,
            "realtime_series": realtime_series,
            "today_hourly": today_hourly,
            "daily_series": daily_series,
            "app_range": eff_app_range,
            "apps": apps,
        }
    finally:
        conn.close()


def query_power_history(month: str | None = None, date: str | None = None) -> dict:
    today = datetime.date.fromtimestamp(time.time())
    selected = None
    if date is not None:
        if not isinstance(date, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", date):
            raise ValueError("请按 YYYY-MM-DD 指定日期")
        try:
            selected = datetime.date.fromisoformat(date)
        except ValueError:
            raise ValueError("指定的日期不存在") from None
        if selected > today:
            raise ValueError("不能查询未来日期")
    if month is None:
        month = (selected or today).isoformat()[:7]
    if not isinstance(month, str) or not re.fullmatch(r"[0-9]{4}-(0[1-9]|1[0-2])", month):
        raise ValueError("请按 YYYY-MM 指定月份")
    if month < "1970-01" or month > today.isoformat()[:7]:
        raise ValueError("请选择 1970 年 1 月至本月之间的月份")
    if selected and not selected.isoformat().startswith(month):
        raise ValueError("指定的日期与月份不一致")

    first = datetime.date.fromisoformat(month + "-01")
    last = first.replace(day=calendar.monthrange(first.year, first.month)[1])
    if not DB_PATH.exists():
        raise ValueError("数据库尚未生成，请确认后台采集服务 mac-power-daemon 已启动。")
    conn = open_db()
    try:
        price = float(get_meta(conn).get("price_per_kwh", "0.60"))
        summary, daily, by_day = read_period(conn, first, min(last, today), price)
    finally:
        conn.close()

    if selected is None:
        selected = max((d for d, hours in by_day.items() if hours), default=min(last, today))
    days = []
    for number in range(1, last.day + 1):
        day = first.replace(day=number)
        stats = daily.get(day)
        recorded = bool(stats and stats["has_data"])
        days.append({
            "date": day.isoformat(),
            "has_data": recorded,
            "total_wh": stats["total_wh"] if recorded else None,
            "wall_total_wh": stats["wall_total_wh"] if recorded else None,
        })
    return {
        "month": month,
        "today": today.isoformat(),
        "first_weekday": first.weekday(),
        "price_per_kwh": price,
        "summary": summary,
        "days": days,
        "day": daily[selected],
        "hourly": hourly_series(selected, by_day[selected]),
    }


def format_history_text(data: dict, show_days: bool) -> str:
    month, summary, day = data["month"], data["summary"], data["day"]
    if not summary["has_data"]:
        target = month if show_days else day["date"]
        return f"{target} 暂无采集记录。"
    lines = [
        f"{month} 已记录 {summary['days_recorded']} 天，整机合计 {summary['total_wh']:.2f} Wh，"
        f"墙插估算 {summary['wall_total_wh']:.2f} Wh。"
    ]
    if show_days:
        lines.extend(
            f"{d['date']} 整机 {d['total_wh']:.2f} Wh，墙插估算 {d['wall_total_wh']:.2f} Wh"
            for d in data["days"] if d["has_data"]
        )
    elif day["has_data"]:
        lines.append(
            f"{day['date']} 整机 {day['total_wh']:.2f} Wh（{day['total_wh']/1000:.5f} 度），"
            f"运行 {day['active_wh']:.2f} Wh（均 {day['active_avg_w']:.2f} W，{day['active_sec']/3600:.2f} 小时），"
            f"休眠 {day['sleep_wh']:.2f} Wh（均 {day['sleep_avg_w']:.2f} W，{day['sleep_sec']/3600:.2f} 小时）。"
            f"墙插估算 {day['wall_total_wh']:.2f} Wh。按当前电价 ¥{data['price_per_kwh']:.3f}/度，"
            f"整机电费约 ¥{day['cost_cny']:.4f}，墙插电费约 ¥{day['wall_cost_cny']:.4f}。"
        )
    else:
        lines.append(f"{day['date']} 暂无采集记录。")
    return "\n".join(lines)


def query_app_history(app_name: str, days: int = 7) -> dict:
    if not DB_PATH.exists():
        return {"error": "数据库不存在"}
    days = max(1, min(int(days), 30))
    now_ts = int(time.time())
    now_dt = datetime.datetime.fromtimestamp(now_ts)
    today_start_ts = midnight(now_dt.date())
    since_ts = int((now_dt.replace(hour=0, minute=0, second=0, microsecond=0) - datetime.timedelta(days=days - 1)).timestamp())

    conn = open_db()
    try:
        rows = conn.execute(
            """
            SELECT hour_ts, energy_wh, est_system_wh, cpu_sec, wakeups, active_sec
            FROM app_hourly_stats
            WHERE app_name = ? AND hour_ts >= ?
            ORDER BY hour_ts ASC
            """,
            (app_name, since_ts),
        ).fetchall()

        today_est_wh = 0.0
        today_hw_wh = 0.0
        total_est_wh = 0.0
        total_hw_wh = 0.0
        total_sec = 0.0
        hourly = []
        for r in rows:
            hts = int(r["hour_ts"])
            ew = float(r["est_system_wh"])
            hw = float(r["energy_wh"])
            sec = float(r["active_sec"])
            total_est_wh += ew
            total_hw_wh += hw
            total_sec += sec
            if hts >= today_start_ts:
                today_est_wh += ew
                today_hw_wh += hw
            dt = datetime.datetime.fromtimestamp(hts)
            hourly.append(
                {
                    "hour_ts": hts,
                    "label": dt.strftime("%m/%d %H:00"),
                    "est_system_wh": round(ew, 3),
                    "hw_energy_wh": round(hw, 4),
                    "avg_w": round(safe_avg_w(ew, sec), 2),
                    "cpu_pct": round((float(r["cpu_sec"]) / sec) * 100.0 if sec > 0 else 0.0, 1),
                    "active_sec": round(sec, 1),
                }
            )
        return {
            "app_name": app_name,
            "days": days,
            "today_est_system_wh": round(today_est_wh, 3),
            "today_hw_energy_wh": round(today_hw_wh, 4),
            "total_est_system_wh": round(total_est_wh, 3),
            "total_hw_energy_wh": round(total_hw_wh, 4),
            "avg_w": round(safe_avg_w(total_est_wh, total_sec), 2),
            "active_sec": round(total_sec, 1),
            "hourly": hourly,
        }
    finally:
        conn.close()


def format_summary_text(data: dict) -> str:
    if "error" in data:
        return data["error"]
    rt = data["realtime"]
    td = data["today"]
    wk = data["week"]
    m = data["machine"]

    td_sleep_str = (
        f" | 休眠 {td['sleep_wh']:.2f} Wh（休眠均 {td['sleep_avg_w']:.2f} W，{td['sleep_sec']/60:.1f} 分钟）"
        if td["sleep_sec"] > 0
        else " | 休眠 0 分钟"
    )
    wk_sleep_str = (
        f" | 休眠 {wk['sleep_wh']:.2f} Wh（休眠均 {wk['sleep_avg_w']:.2f} W，{wk['sleep_sec']/3600:.2f} 小时）"
        if wk["sleep_sec"] > 0
        else " | 休眠 0 小时"
    )

    lines = [
        f"【Mac 能耗概览 · {m['cpu_brand']} ({m['model']})】",
        f"- 实时功耗: {rt['system_w']:.2f} W（墙插估算 {rt['wall_est_w']:.2f} W | GPU {rt['gpu_w']:.2f} W | 芯片温度 {rt['cpu_temp_c']:.1f}°C）",
        f"- 今日统计 ({td['date']}): 合计 {td['total_wh']:.2f} Wh（运行 {td['active_wh']:.2f} Wh，运行均 {td['active_avg_w']:.2f} W，峰 {td['peak_w']:.2f} W{td_sleep_str}，预估电费 ¥{td['cost_cny']:.3f}）",
        f"- 周统计 ({wk['start_date']} ~ {wk['end_date']}): 合计 {wk['total_wh']:.2f} Wh（运行 {wk['active_wh']:.2f} Wh，运行均 {wk['active_avg_w']:.2f} W{wk_sleep_str}，日均 {wk['daily_avg_wh']:.2f} Wh/天，预估电费 ¥{wk['cost_cny']:.3f}）",
    ]
    apps = data.get("apps") or []
    if apps:
        lines.append(f"- Top 耗电软件 ({data.get('app_range')}):")
        for idx, a in enumerate(apps[:8], 1):
            if data.get("app_range") == "realtime":
                lines.append(
                    f"  {idx}. {a['app_name']}: 折算 {a['est_system_w']:.2f} W (芯片实测 {a['hw_power_w']*1000:.0f} mW, 占比 {a['share_pct']:.1f}%, CPU {a['cpu_pct']:.1f}%)"
                )
            else:
                lines.append(
                    f"  {idx}. {a['app_name']}: 折算 {a['est_system_wh']:.2f} Wh (均 {a['est_system_w']:.2f} W, 占比 {a['share_pct']:.1f}%, CPU {a['cpu_pct']:.1f}%)"
                )
    return "\n".join(lines)


TOOLS = [
    {
        "name": "open_power_dashboard",
        "title": "Mac 能耗监控",
        "description": "打开 Mac 实时功耗、运行/休眠分离的日周能耗、历史耗电日历与单软件耗电排行面板。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "app_range": {
                    "type": "string",
                    "enum": ["realtime", "today", "week"],
                    "description": "软件能耗排行默认时间范围：realtime（实时）、today（今日）、week（本周）。",
                },
                "week_mode": {
                    "type": "string",
                    "enum": ["7d", "calendar"],
                    "description": "周统计口径：7d（近7天）或 calendar（本周一至今自然周）。",
                },
            },
        },
        "_meta": {
            "ui": {
                "resourceUri": APP_URI,
            },
            "com.google.antigravity/ui": {
                "entrypoints": [
                    {"type": "aux_pane", "title": "Mac 能耗", "hideFloatingComposer": True},
                    {"type": "global", "title": "Mac 能耗"},
                ]
            },
        },
    },
    {
        "name": "get_power_summary",
        "title": "查询 Mac 能耗统计数据",
        "description": "获取 Mac 实时功耗、今日与本周的运行/休眠分离统计、休眠记录、分时趋势与各软件能耗排行（纯数据查询，不弹出面板）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "app_range": {
                    "type": "string",
                    "enum": ["realtime", "today", "week"],
                    "description": "软件排行统计维度：realtime / today / week",
                },
                "week_mode": {
                    "type": "string",
                    "enum": ["7d", "calendar"],
                    "description": "周统计口径：7d（近7天）或 calendar（自然周）",
                },
                "app_limit": {
                    "type": "integer",
                    "description": "返回前 N 个软件，默认 25",
                },
                "price_per_kwh": {
                    "type": "number",
                    "description": "临时指定电价（元/kWh），不传则用已保存设置",
                },
            },
        },
        "_meta": {
            "ui": {
                "visibility": ["app", "model"],
            }
        },
    },
    {
        "name": "get_power_history",
        "title": "查询 Mac 历史每日耗电量",
        "description": "按本机日期查询某天的整机及墙插耗电、运行和休眠明细、分时趋势与电费，或按月查看每天的耗电量。默认查询本月，未指定日期时附带该月最近有记录的一天。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "month": {"type": "string", "description": "查询月份，格式 YYYY-MM，例如 2026-01。"},
                "date": {"type": "string", "description": "查询日期，格式 YYYY-MM-DD，例如 2026-01-15。可单独传入。"},
            },
            "additionalProperties": False,
        },
        "annotations": {"readOnlyHint": True},
        "_meta": {"ui": {"visibility": ["app", "model"]}},
    },
    {
        "name": "get_app_power_history",
        "title": "查询单个软件的历史能耗趋势",
        "description": "按小时查询指定软件（如 Antigravity、Microsoft Edge、ChatGPT）在近 N 天的能耗与平均功耗变化。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "app_name": {
                    "type": "string",
                    "description": "软件名称，如 Microsoft Edge、Antigravity、ChatGPT",
                },
                "days": {
                    "type": "integer",
                    "description": "查询最近天数（1-30，默认 7）",
                },
            },
            "required": ["app_name"],
        },
        "_meta": {
            "ui": {
                "visibility": ["app", "model"],
            }
        },
    },
    {
        "name": "update_power_settings",
        "title": "更新能耗面板偏好设置",
        "description": "保存电价、周统计口径或主显示功耗口径（整机/墙插）到数据库。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "price_per_kwh": {"type": "number"},
                "week_mode": {"type": "string", "enum": ["7d", "calendar"]},
                "metric_mode": {"type": "string", "enum": ["system", "wall"]},
            },
        },
        "_meta": {
            "ui": {
                "visibility": ["app"],
            }
        },
    },
]


def send_response(msg: dict) -> None:
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle_request(req: dict) -> None:
    method = req.get("method")
    req_id = req.get("id")
    params = req.get("params") or {}

    if method == "notifications/initialized" or req_id is None:
        return

    if method == "initialize":
        client_ver = params.get("protocolVersion") or "2025-03-26"
        send_response(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": client_ver,
                    "capabilities": {
                        "tools": {},
                        "resources": {},
                    },
                    "serverInfo": {
                        "name": "mac-power-monitor",
                        "version": "1.2.0",
                    },
                },
            }
        )
        return

    if method == "ping":
        send_response({"jsonrpc": "2.0", "id": req_id, "result": {}})
        return

    if method == "resources/list":
        send_response(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "resources": [
                        {
                            "uri": APP_URI,
                            "name": "Mac 能耗监控面板",
                            "description": "实时功耗、运行/休眠分离的日/周能耗、历史日历与单软件耗电排行仪表盘",
                            "mimeType": MIME_MCP_APP,
                            "_meta": {"ui": {"prefersBorder": False}},
                        }
                    ]
                },
            }
        )
        return

    if method == "resources/read":
        uri = params.get("uri")
        if uri != APP_URI:
            send_response(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32602, "message": f"Unknown resource URI: {uri}"},
                }
            )
            return
        try:
            html = APP_HTML_PATH.read_text(encoding="utf-8")
        except Exception as exc:
            send_response(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32603, "message": f"Failed to read UI HTML: {exc}"},
                }
            )
            return
        send_response(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "contents": [
                        {
                            "uri": APP_URI,
                            "mimeType": MIME_MCP_APP,
                            "text": html,
                            "_meta": {"ui": {"prefersBorder": False}},
                        }
                    ]
                },
            }
        )
        return

    if method == "tools/list":
        send_response({"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}})
        return

    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        try:
            if name in ("open_power_dashboard", "get_power_summary"):
                data = query_power_summary(
                    app_range=args.get("app_range", "today"),
                    week_mode=args.get("week_mode", ""),
                    app_limit=int(args.get("app_limit", 25)),
                    price_per_kwh=args.get("price_per_kwh"),
                )
                send_response(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": format_summary_text(data)}],
                            "structuredContent": data,
                        },
                    }
                )
                return

            if name == "get_power_history":
                data = query_power_history(month=args.get("month"), date=args.get("date"))
                txt = format_history_text(data, show_days=args.get("date") is None)
                send_response({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": txt}],
                        "structuredContent": data,
                    },
                })
                return

            if name == "get_app_power_history":
                app_name = str(args.get("app_name", "")).strip()
                if not app_name:
                    raise ValueError("app_name 不能为空")
                data = query_app_history(app_name, int(args.get("days", 7)))
                txt = (
                    f"{app_name} 近 {data.get('days')} 天折算总能耗 {data.get('total_est_system_wh', 0):.2f} Wh"
                    f"（今日 {data.get('today_est_system_wh', 0):.2f} Wh，平均 {data.get('avg_w', 0):.2f} W）。"
                )
                send_response(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": txt}],
                            "structuredContent": data,
                        },
                    }
                )
                return

            if name == "update_power_settings":
                conn = open_db()
                try:
                    if "price_per_kwh" in args and args["price_per_kwh"] is not None:
                        p = max(0.0, min(float(args["price_per_kwh"]), 20.0))
                        set_meta(conn, "price_per_kwh", f"{p:.3f}")
                    if args.get("week_mode") in ("7d", "calendar"):
                        set_meta(conn, "week_mode", args["week_mode"])
                    if args.get("metric_mode") in ("system", "wall"):
                        set_meta(conn, "metric_mode", args["metric_mode"])
                    meta = get_meta(conn)
                finally:
                    conn.close()
                result_obj = {
                    "ok": True,
                    "settings": {
                        "price_per_kwh": float(meta.get("price_per_kwh", "0.60")),
                        "week_mode": meta.get("week_mode", "7d"),
                        "metric_mode": meta.get("metric_mode", "system"),
                    },
                }
                send_response(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "content": [{"type": "text", "text": "设置已保存"}],
                            "structuredContent": result_obj,
                        },
                    }
                )
                return

            send_response(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Unknown tool: {name}"},
                }
            )
            return
        except Exception as exc:
            send_response(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "isError": True,
                        "content": [{"type": "text", "text": f"工具执行失败: {exc}"}],
                    },
                }
            )
            return

    send_response(
        {
            "jsonrpc": "2.0",
            "id": req_id,
            "error": {"code": -32601, "message": f"Method not found: {method}"},
        }
    )


def main() -> None:
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        handle_request(req)


if __name__ == "__main__":
    main()
