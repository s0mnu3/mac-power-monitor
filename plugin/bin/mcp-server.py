#!/usr/bin/env python3
"""
Mac Power Monitor MCP Server (stdio JSON-RPC 2.0 + MCP Apps ui:// resource).
Reads live, sleep, and historical power metrics collected by mac-power-daemon in SQLite.
Active and sleep average power are strictly separated so sleep never dilutes active averages.
Zero third-party Python dependencies.
"""

import datetime
import json
import os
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


def local_day_bounds(now_dt: datetime.datetime):
    start = now_dt.replace(hour=0, minute=0, second=0, microsecond=0)
    end = start + datetime.timedelta(days=1)
    return int(start.timestamp()), int(end.timestamp())


def local_week_start(now_dt: datetime.datetime, week_mode: str) -> int:
    today_start = now_dt.replace(hour=0, minute=0, second=0, microsecond=0)
    if week_mode == "calendar":
        monday = today_start - datetime.timedelta(days=today_start.weekday())
        return int(monday.timestamp())
    start_7d = today_start - datetime.timedelta(days=6)
    return int(start_7d.timestamp())


def safe_avg_w(wh: float, sec: float) -> float:
    return (wh * 3600.0 / sec) if sec > 0 else 0.0


def query_power_summary(
    app_range: str = "today",
    week_mode: str = "",
    app_limit: int = 25,
    price_per_kwh: float | None = None,
) -> dict:
    now_ts = int(time.time())
    now_dt = datetime.datetime.fromtimestamp(now_ts)
    today_start_ts, today_end_ts = local_day_bounds(now_dt)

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

        week_start_ts = local_week_start(now_dt, eff_week_mode)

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

        # Today stats: strictly separate active vs sleep
        today_row = conn.execute(
            """
            SELECT
                COALESCE(SUM(energy_wh), 0) AS active_wh,
                COALESCE(SUM(wall_energy_wh), 0) AS wall_active_wh,
                COALESCE(SUM(active_sec), 0) AS active_sec,
                COALESCE(SUM(sleep_energy_wh), 0) AS sleep_wh,
                COALESCE(SUM(sleep_wall_energy_wh), 0) AS wall_sleep_wh,
                COALESCE(SUM(sleep_sec), 0) AS sleep_sec,
                COALESCE(MAX(peak_w), 0) AS peak_w,
                COALESCE(MIN(CASE WHEN min_w < 9000 THEN min_w END), 0) AS min_w,
                COALESCE(SUM(gpu_wh), 0) AS gpu_wh,
                COALESCE(MAX(max_temp_c), 0) AS max_temp_c
            FROM hourly_stats
            WHERE hour_ts >= ? AND hour_ts < ?
            """,
            (today_start_ts, today_end_ts),
        ).fetchone()

        t_act_wh = float(today_row["active_wh"])
        t_wall_act_wh = float(today_row["wall_active_wh"])
        t_act_sec = float(today_row["active_sec"])
        t_slp_wh = float(today_row["sleep_wh"])
        t_wall_slp_wh = float(today_row["wall_sleep_wh"])
        t_slp_sec = float(today_row["sleep_sec"])

        t_tot_wh = t_act_wh + t_slp_wh
        t_wall_tot_wh = t_wall_act_wh + t_wall_slp_wh

        today_stats = {
            "date": now_dt.strftime("%Y-%m-%d"),
            "total_wh": round(t_tot_wh, 2),
            "wall_total_wh": round(t_wall_tot_wh, 2),
            "active_wh": round(t_act_wh, 2),
            "wall_active_wh": round(t_wall_act_wh, 2),
            "avg_w": round(safe_avg_w(t_act_wh, t_act_sec), 2),
            "wall_avg_w": round(safe_avg_w(t_wall_act_wh, t_act_sec), 2),
            "active_avg_w": round(safe_avg_w(t_act_wh, t_act_sec), 2),
            "wall_active_avg_w": round(safe_avg_w(t_wall_act_wh, t_act_sec), 2),
            "sleep_wh": round(t_slp_wh, 2),
            "wall_sleep_wh": round(t_wall_slp_wh, 2),
            "sleep_avg_w": round(safe_avg_w(t_slp_wh, t_slp_sec), 2),
            "wall_sleep_avg_w": round(safe_avg_w(t_wall_slp_wh, t_slp_sec), 2),
            "sleep_sec": round(t_slp_sec, 1),
            "peak_w": round(float(today_row["peak_w"]), 2),
            "min_w": round(float(today_row["min_w"]), 2),
            "gpu_wh": round(float(today_row["gpu_wh"]), 2),
            "max_temp_c": round(float(today_row["max_temp_c"]), 1),
            "active_sec": round(t_act_sec, 1),
            "cost_cny": round((t_tot_wh / 1000.0) * eff_price, 4),
            "wall_cost_cny": round((t_wall_tot_wh / 1000.0) * eff_price, 4),
        }

        # Week stats: strictly separate active vs sleep
        week_row = conn.execute(
            """
            SELECT
                COALESCE(SUM(energy_wh), 0) AS active_wh,
                COALESCE(SUM(wall_energy_wh), 0) AS wall_active_wh,
                COALESCE(SUM(active_sec), 0) AS active_sec,
                COALESCE(SUM(sleep_energy_wh), 0) AS sleep_wh,
                COALESCE(SUM(sleep_wall_energy_wh), 0) AS wall_sleep_wh,
                COALESCE(SUM(sleep_sec), 0) AS sleep_sec,
                COALESCE(MAX(peak_w), 0) AS peak_w,
                COALESCE(SUM(gpu_wh), 0) AS gpu_wh
            FROM hourly_stats
            WHERE hour_ts >= ?
            """,
            (week_start_ts,),
        ).fetchone()

        w_act_wh = float(week_row["active_wh"])
        w_wall_act_wh = float(week_row["wall_active_wh"])
        w_act_sec = float(week_row["active_sec"])
        w_slp_wh = float(week_row["sleep_wh"])
        w_wall_slp_wh = float(week_row["wall_sleep_wh"])
        w_slp_sec = float(week_row["sleep_sec"])

        w_tot_wh = w_act_wh + w_slp_wh
        w_wall_tot_wh = w_wall_act_wh + w_wall_slp_wh

        daily_series = []
        days_with_data = 0
        today_zero = now_dt.replace(hour=0, minute=0, second=0, microsecond=0)
        span_days = 7 if eff_week_mode == "7d" else (today_zero.weekday() + 1)
        start_day_dt = today_zero - datetime.timedelta(days=span_days - 1)
        for i in range(span_days):
            d_dt = start_day_dt + datetime.timedelta(days=i)
            d_start = int(d_dt.timestamp())
            d_end = int((d_dt + datetime.timedelta(days=1)).timestamp())
            d_row = conn.execute(
                """
                SELECT
                    COALESCE(SUM(energy_wh), 0) AS act_wh,
                    COALESCE(SUM(wall_energy_wh), 0) AS wall_act_wh,
                    COALESCE(SUM(active_sec), 0) AS act_sec,
                    COALESCE(SUM(sleep_energy_wh), 0) AS slp_wh,
                    COALESCE(SUM(sleep_wall_energy_wh), 0) AS wall_slp_wh,
                    COALESCE(SUM(sleep_sec), 0) AS slp_sec,
                    COALESCE(MAX(peak_w), 0) AS peak_w
                FROM hourly_stats
                WHERE hour_ts >= ? AND hour_ts < ?
                """,
                (d_start, d_end),
            ).fetchone()
            da_wh = float(d_row["act_wh"])
            da_wall = float(d_row["wall_act_wh"])
            da_sec = float(d_row["act_sec"])
            ds_wh = float(d_row["slp_wh"])
            ds_wall = float(d_row["wall_slp_wh"])
            ds_sec = float(d_row["slp_sec"])
            if da_sec > 0 or ds_sec > 0:
                days_with_data += 1
            daily_series.append(
                {
                    "date": d_dt.strftime("%Y-%m-%d"),
                    "label": d_dt.strftime("%m/%d"),
                    "weekday": ["周一", "周二", "周三", "周四", "周五", "周六", "周日"][d_dt.weekday()],
                    "active_wh": round(da_wh, 2),
                    "sleep_wh": round(ds_wh, 2),
                    "energy_wh": round(da_wh + ds_wh, 2),
                    "wall_active_wh": round(da_wall, 2),
                    "wall_sleep_wh": round(ds_wall, 2),
                    "wall_energy_wh": round(da_wall + ds_wall, 2),
                    "avg_w": round(safe_avg_w(da_wh, da_sec), 2),
                    "wall_avg_w": round(safe_avg_w(da_wall, da_sec), 2),
                    "sleep_avg_w": round(safe_avg_w(ds_wh, ds_sec), 2),
                    "wall_sleep_avg_w": round(safe_avg_w(ds_wall, ds_sec), 2),
                    "peak_w": round(float(d_row["peak_w"]), 2),
                    "active_sec": round(da_sec, 1),
                    "sleep_sec": round(ds_sec, 1),
                }
            )

        denom_days = max(1, days_with_data)
        week_stats = {
            "mode": eff_week_mode,
            "start_date": start_day_dt.strftime("%Y-%m-%d"),
            "end_date": now_dt.strftime("%Y-%m-%d"),
            "days_recorded": days_with_data,
            "total_wh": round(w_tot_wh, 2),
            "wall_total_wh": round(w_wall_tot_wh, 2),
            "active_wh": round(w_act_wh, 2),
            "wall_active_wh": round(w_wall_act_wh, 2),
            "avg_w": round(safe_avg_w(w_act_wh, w_act_sec), 2),
            "wall_avg_w": round(safe_avg_w(w_wall_act_wh, w_act_sec), 2),
            "active_avg_w": round(safe_avg_w(w_act_wh, w_act_sec), 2),
            "wall_active_avg_w": round(safe_avg_w(w_wall_act_wh, w_act_sec), 2),
            "sleep_wh": round(w_slp_wh, 2),
            "wall_sleep_wh": round(w_wall_slp_wh, 2),
            "sleep_avg_w": round(safe_avg_w(w_slp_wh, w_slp_sec), 2),
            "wall_sleep_avg_w": round(safe_avg_w(w_wall_slp_wh, w_slp_sec), 2),
            "sleep_sec": round(w_slp_sec, 1),
            "daily_avg_wh": round(w_tot_wh / denom_days, 2),
            "wall_daily_avg_wh": round(w_wall_tot_wh / denom_days, 2),
            "peak_w": round(float(week_row["peak_w"]), 2),
            "gpu_wh": round(float(week_row["gpu_wh"]), 2),
            "active_sec": round(w_act_sec, 1),
            "cost_cny": round((w_tot_wh / 1000.0) * eff_price, 4),
            "wall_cost_cny": round((w_wall_tot_wh / 1000.0) * eff_price, 4),
        }

        # Today 24-hour series (active + sleep separated)
        hourly_rows = conn.execute(
            """
            SELECT hour_ts, energy_wh, wall_energy_wh, active_sec, peak_w, gpu_wh, max_temp_c,
                   sleep_energy_wh, sleep_wall_energy_wh, sleep_sec
            FROM hourly_stats
            WHERE hour_ts >= ? AND hour_ts < ?
            ORDER BY hour_ts ASC
            """,
            (today_start_ts, today_end_ts),
        ).fetchall()
        hourly_map = {int(r["hour_ts"]): r for r in hourly_rows}
        today_hourly = []
        for h in range(24):
            h_ts = today_start_ts + h * 3600
            r = hourly_map.get(h_ts)
            if r:
                ha_wh = float(r["energy_wh"])
                ha_wall = float(r["wall_energy_wh"])
                ha_sec = float(r["active_sec"])
                hs_wh = float(r["sleep_energy_wh"])
                hs_wall = float(r["sleep_wall_energy_wh"])
                hs_sec = float(r["sleep_sec"])
                today_hourly.append(
                    {
                        "hour": h,
                        "label": f"{h:02d}:00",
                        "active_wh": round(ha_wh, 2),
                        "sleep_wh": round(hs_wh, 2),
                        "energy_wh": round(ha_wh + hs_wh, 2),
                        "wall_active_wh": round(ha_wall, 2),
                        "wall_sleep_wh": round(hs_wall, 2),
                        "wall_energy_wh": round(ha_wall + hs_wall, 2),
                        "avg_w": round(safe_avg_w(ha_wh, ha_sec), 2),
                        "wall_avg_w": round(safe_avg_w(ha_wall, ha_sec), 2),
                        "sleep_avg_w": round(safe_avg_w(hs_wh, hs_sec), 2),
                        "wall_sleep_avg_w": round(safe_avg_w(hs_wall, hs_sec), 2),
                        "peak_w": round(float(r["peak_w"]), 2),
                        "active_sec": round(ha_sec, 1),
                        "sleep_sec": round(hs_sec, 1),
                    }
                )
            else:
                today_hourly.append(
                    {
                        "hour": h,
                        "label": f"{h:02d}:00",
                        "active_wh": 0.0,
                        "sleep_wh": 0.0,
                        "energy_wh": 0.0,
                        "wall_active_wh": 0.0,
                        "wall_sleep_wh": 0.0,
                        "wall_energy_wh": 0.0,
                        "avg_w": 0.0,
                        "wall_avg_w": 0.0,
                        "sleep_avg_w": 0.0,
                        "wall_sleep_avg_w": 0.0,
                        "peak_w": 0.0,
                        "active_sec": 0.0,
                        "sleep_sec": 0.0,
                    }
                )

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

            period_sec = t_act_sec if eff_app_range == "today" else w_act_sec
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


def query_app_history(app_name: str, days: int = 7) -> dict:
    if not DB_PATH.exists():
        return {"error": "数据库不存在"}
    days = max(1, min(int(days), 30))
    now_ts = int(time.time())
    now_dt = datetime.datetime.fromtimestamp(now_ts)
    today_start_ts, _ = local_day_bounds(now_dt)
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
        "description": "打开 Mac 实时功耗、运行/休眠分离的日总日均与周总周均能耗，以及单软件耗电排行可视化面板。",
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
                        "version": "1.1.0",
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
                            "description": "实时功耗、运行/休眠分离的日/周能耗与单软件耗电排行仪表盘",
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
