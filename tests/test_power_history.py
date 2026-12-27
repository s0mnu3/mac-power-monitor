import contextlib
import datetime
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import tempfile
import time
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("power_server", ROOT / "plugin/bin/mcp-server.py")
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)


def create_database(path):
    # Use the schema shipped with the collector, without requiring Apple hardware.
    daemon = (ROOT / "daemon/mac_power_daemon.m").read_text()
    schema = daemon.split("const char *schema =", 1)[1].split("exec_sql(db, schema)", 1)[0]
    conn = sqlite3.connect(path)
    conn.executescript("".join(re.findall(r'"([^"]*)"', schema)))
    return conn


class PowerHistoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.enter_patch(patch.object(server, "DB_PATH", Path(tmp.name) / "power.db"))
        self.addCleanup(time.tzset)
        self.enter_patch(patch.dict(os.environ, TZ="Asia/Shanghai"))
        time.tzset()
        now = datetime.datetime(2024, 3, 3, 12).timestamp()
        self.enter_patch(patch.object(server.time, "time", return_value=now))
        self.db = create_database(server.DB_PATH)
        self.addCleanup(self.db.close)
        server.set_meta(self.db, "price_per_kwh", "0.8")

    def enter_patch(self, replacement):
        replacement.start()
        self.addCleanup(replacement.stop)

    def add_hour(self, stamp, active, sleep, active_sec=3600, sleep_sec=0):
        ts = int(datetime.datetime.fromisoformat(stamp).timestamp()) if isinstance(stamp, str) else stamp
        self.db.execute(
            """INSERT INTO hourly_stats
               (hour_ts, energy_wh, wall_energy_wh, active_sec, sleep_energy_wh, sleep_wall_energy_wh, sleep_sec)
               VALUES (?, ?, ?, ?, ?, ?, ?)""",
            (ts, active, active * 1.2, active_sec, sleep, sleep * 1.5, sleep_sec),
        )
        self.db.commit()

    def test_leap_day_boundaries_and_averages(self):
        self.add_hour("2024-01-31 23:00", 100, 0)
        self.add_hour("2024-02-01 00:00", 0, 2, 0, 3600)
        self.add_hour("2024-02-29 00:00", 20, 0)
        self.add_hour("2024-02-29 23:00", 10, 1, 1800, 1800)
        self.add_hour("2024-03-01 00:00", 50, 0)
        h = server.query_power_history(month="2024-02")
        self.assertEqual(h["first_weekday"], 3)
        self.assertEqual(len(h["days"]), 29)
        self.assertEqual(h["summary"]["total_wh"], 33)
        self.assertEqual(h["summary"]["days_recorded"], 2)
        self.assertEqual(h["summary"]["daily_avg_wh"], 16.5)
        self.assertEqual(h["summary"]["wall_total_wh"], 40.5)
        self.assertEqual(h["day"]["date"], "2024-02-29")
        self.assertEqual(h["day"]["total_wh"], 31)
        self.assertEqual(h["day"]["active_avg_w"], 20)
        self.assertEqual(h["day"]["sleep_avg_w"], 2)
        self.assertEqual(h["day"]["cost_cny"], 0.0248)
        self.assertEqual(h["day"]["wall_cost_cny"], 0.03)
        self.assertEqual(len(h["hourly"]), 24)
        self.assertEqual(h["hourly"][23]["energy_wh"], 11)
        self.assertEqual(h["hourly"][23]["wall_energy_wh"], 13.5)
        self.assertEqual(h["hourly"][1]["energy_wh"], 0)
        self.assertEqual(server.query_power_history(date="2024-02-01")["day"]["sleep_avg_w"], 2)

    def test_no_record_is_distinct_from_zero(self):
        self.add_hour("2024-03-01 12:00", 0, 0)
        h = server.query_power_history(date="2024-03-02")
        self.assertEqual(h["days"][0]["total_wh"], 0)
        self.assertTrue(h["days"][0]["has_data"])
        self.assertIsNone(h["days"][1]["total_wh"])
        self.assertFalse(h["day"]["has_data"])
        self.assertIn("暂无采集记录", server.format_history_text(h, False))
        self.assertEqual(len(h["days"]), 31)
        self.assertEqual(h["today"], "2024-03-03")
        self.assertEqual(server.query_power_history()["day"]["date"], "2024-03-01")
        empty = server.query_power_history(month="2023-12")
        self.assertFalse(empty["summary"]["has_data"])
        self.assertEqual(empty["summary"]["days_recorded"], 0)

    def test_history_agrees_with_dashboard(self):
        self.add_hour("2024-02-29 23:00", 1.004, 0)
        self.add_hour("2024-03-03 10:00", 1.004, 0)
        self.add_hour("2024-03-03 11:00", 0, 1, 0, 3600)
        overview = server.query_power_summary()
        h = server.query_power_history(date="2024-03-03")
        self.assertEqual(overview["today"], h["day"])
        self.assertEqual(overview["today_hourly"], h["hourly"])
        self.assertEqual(overview["week"]["total_wh"], 3.01)
        self.assertEqual(overview["week"]["days_recorded"], 2)
        self.assertEqual(len(server.query_power_summary(week_mode="calendar")["daily_series"]), 7)

    def test_dst_transitions(self):
        os.environ["TZ"] = "America/New_York"
        time.tzset()
        for date, hours in [("2023-03-12", 23), ("2023-11-05", 25)]:
            start = server.midnight(datetime.date.fromisoformat(date))
            for index in range(hours):
                self.add_hour(start + index * 3600, 1, 0)
            self.add_hour(start + hours * 3600, 99, 0)
            h = server.query_power_history(date=date)
            self.assertEqual(len(h["hourly"]), hours)
            self.assertEqual(len({p["label"] for p in h["hourly"]}), hours)
            self.assertEqual(h["day"]["total_wh"], hours)
            self.assertEqual(sum(p["energy_wh"] for p in h["hourly"]), hours)

    def test_invalid_or_future_dates(self):
        for args in [
            {"month": "2024-13"}, {"month": "2024-04"}, {"month": "2024-2"},
            {"date": "2023-02-29"}, {"date": "2024-03-04"}, {"date": "abc"},
            {"month": "2024-02", "date": "2024-01-31"},
        ]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                server.query_power_history(**args)

    def test_tool_protocol(self):
        self.add_hour("2024-02-02 09:00", 10, 0)
        def call(args):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                server.handle_request({
                    "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                    "params": {"name": "get_power_history", "arguments": args},
                })
            return json.loads(output.getvalue())["result"]

        result = call({"date": "2024-02-02"})
        self.assertEqual(result["structuredContent"]["day"]["total_wh"], 10)
        self.assertIn("10.00 Wh", result["content"][0]["text"])
        self.assertIn("2024-02-02", call({"month": "2024-02"})["content"][0]["text"])
        self.assertTrue(call({"date": "2024-02-30"})["isError"])


if __name__ == "__main__":
    unittest.main()
