import Foundation
import SQLite3

// ============================================================================
// Data Models
// ============================================================================

enum MetricMode: String, CaseIterable {
    case system = "system"
    case wall = "wall"
}

enum WeekMode: String, CaseIterable {
    case rolling7d = "7d"
    case calendar = "calendar"
}

enum AppRange: String, CaseIterable {
    case realtime = "realtime"
    case today = "today"
    case week = "week"
}

struct MachineInfo {
    var model: String = "Mac"
    var cpuBrand: String = "Apple Silicon"
    var intervalSec: Int = 5
    var daemonAlive: Bool = false
    var lastSampleAgeSec: Int = 999999
}

struct PowerSettings {
    var pricePerKwh: Double = 0.60
    var weekMode: WeekMode = .rolling7d
    var metricMode: MetricMode = .system
}

struct RealtimeSample {
    var ts: Int64 = 0
    var systemW: Double = 0
    var dcInW: Double = 0
    var wallEstW: Double = 0
    var socW: Double = 0
    var gpuW: Double = 0
    var cpuTempC: Double = 0
}

struct PeriodStats {
    var label: String = ""
    var daysRecorded: Int = 0
    var activeWh: Double = 0
    var wallActiveWh: Double = 0
    var activeAvgW: Double = 0
    var wallActiveAvgW: Double = 0
    var activeSec: Double = 0
    var sleepWh: Double = 0
    var wallSleepWh: Double = 0
    var sleepAvgW: Double = 0
    var wallSleepAvgW: Double = 0
    var sleepSec: Double = 0
    var peakW: Double = 0
    var costCny: Double = 0
    var wallCostCny: Double = 0

    var totalWh: Double { activeWh + sleepWh }
    var wallTotalWh: Double { wallActiveWh + wallSleepWh }
    var dailyAvgWh: Double { totalWh / Double(max(1, daysRecorded)) }
    var wallDailyAvgWh: Double { wallTotalWh / Double(max(1, daysRecorded)) }
}

struct WaveformPoint: Identifiable {
    let id: Int64
    let ts: Int64
    let timeLabel: String
    let systemW: Double
    let wallEstW: Double
    let gpuW: Double
    let cpuTempC: Double
}

struct BucketPoint: Identifiable {
    let id: String
    let label: String
    let tipTitle: String
    let activeWh: Double
    let sleepWh: Double
    let wallActiveWh: Double
    let wallSleepWh: Double
    let activeAvgW: Double
    let wallActiveAvgW: Double
    let sleepAvgW: Double
    let wallSleepAvgW: Double
    let peakW: Double
    let activeSec: Double
    let sleepSec: Double
    let highlight: Bool
}

struct SleepSessionItem: Identifiable {
    let id: Int64
    let startLabel: String
    let endLabel: String
    let durationSec: Double
    let energyWh: Double
    let wallEnergyWh: Double
    let avgW: Double
    let wallAvgW: Double
}

struct AppPowerItem: Identifiable {
    var id: String { appName }
    let appName: String
    let bundlePath: String
    let estSystemW: Double
    let estSystemWh: Double
    let hwPowerW: Double
    let hwEnergyWh: Double
    let sharePct: Double
    let cpuPct: Double
    let memMb: Double
    let procCount: Int
    let activeSec: Double
}

struct AppHistoryPoint: Identifiable {
    let id: Int64
    let label: String
    let estSystemWh: Double
    let hwEnergyWh: Double
    let avgW: Double
    let cpuPct: Double
    let activeSec: Double
}

struct AppHistoryData {
    let appName: String
    let days: Int
    let todayEstWh: Double
    let totalEstWh: Double
    let totalHwWh: Double
    let avgW: Double
    let activeSec: Double
    let hourly: [AppHistoryPoint]
}

struct PowerSummary {
    var machine = MachineInfo()
    var settings = PowerSettings()
    var realtime = RealtimeSample()
    var today = PeriodStats()
    var week = PeriodStats()
    var waveform: [WaveformPoint] = []
    var todayHourly: [BucketPoint] = []
    var dailySeries: [BucketPoint] = []
    var sleepSessions: [SleepSessionItem] = []
    var apps: [AppPowerItem] = []
    var appRange: AppRange = .today
    var dbMissing: Bool = false
}

// ============================================================================
// SQLite Reader / Settings Persistence
// ============================================================================

final class PowerDatabase {
    let dbPath: String

    init(dbPath: String? = nil) {
        if let env = ProcessInfo.processInfo.environment["MAC_POWER_DB"], !env.isEmpty {
            self.dbPath = env
        } else if let custom = dbPath {
            self.dbPath = custom
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            self.dbPath = "\(home)/Library/Application Support/MacPowerStats/power.db"
        }
    }

    private func open(readOnly: Bool) -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        if sqlite3_open_v2(dbPath, &db, flags, nil) != SQLITE_OK {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 3000)
        return db
    }

    private func safeAvgW(_ wh: Double, _ sec: Double) -> Double {
        sec > 0 ? (wh * 3600.0 / sec) : 0.0
    }

    private func readMeta(_ db: OpaquePointer) -> [String: String] {
        var res: [String: String] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT key, value FROM meta", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) {
                    res[String(cString: k)] = String(cString: v)
                }
            }
        }
        sqlite3_finalize(stmt)
        return res
    }

    func saveSettings(pricePerKwh: Double? = nil, weekMode: WeekMode? = nil, metricMode: MetricMode? = nil) {
        guard let db = open(readOnly: false) else { return }
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);", nil, nil, nil)
        let pairs: [(String, String?)] = [
            ("price_per_kwh", pricePerKwh.map { String(format: "%.3f", max(0, min($0, 20))) }),
            ("week_mode", weekMode?.rawValue),
            ("metric_mode", metricMode?.rawValue),
        ]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?);", -1, &stmt, nil) == SQLITE_OK {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (k, v) in pairs {
                guard let val = v else { continue }
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, k, -1, transient)
                sqlite3_bind_text(stmt, 2, val, -1, transient)
                sqlite3_step(stmt)
            }
        }
        sqlite3_finalize(stmt)
    }

    func loadSummary(appRange: AppRange, overrideWeekMode: WeekMode? = nil, appLimit: Int = 35) -> PowerSummary {
        var summary = PowerSummary()
        summary.appRange = appRange

        guard FileManager.default.fileExists(atPath: dbPath), let db = open(readOnly: true) else {
            summary.dbMissing = true
            return summary
        }
        defer { sqlite3_close(db) }

        let meta = readMeta(db)
        let price = Double(meta["price_per_kwh"] ?? "0.60") ?? 0.60
        let savedWeek = WeekMode(rawValue: meta["week_mode"] ?? "7d") ?? .rolling7d
        let effWeek = overrideWeekMode ?? savedWeek
        let savedMetric = MetricMode(rawValue: meta["metric_mode"] ?? "system") ?? .system
        summary.settings = PowerSettings(pricePerKwh: price, weekMode: effWeek, metricMode: savedMetric)

        let now = Date()
        let nowTs = Int64(now.timeIntervalSince1970)
        var cal = Calendar.current
        cal.firstWeekday = 2 // Monday
        let todayStart = cal.startOfDay(for: now)
        let todayStartTs = Int64(todayStart.timeIntervalSince1970)
        let todayEndTs = todayStartTs + 86400

        let spanDays: Int
        if effWeek == .calendar {
            let wd = cal.component(.weekday, from: todayStart)
            // Sunday=1 -> 7, Monday=2 -> 1 ...
            spanDays = (wd == 1) ? 7 : (wd - 1)
        } else {
            spanDays = 7
        }
        let weekStartDate = cal.date(byAdding: .day, value: -(spanDays - 1), to: todayStart) ?? todayStart
        let weekStartTs = Int64(weekStartDate.timeIntervalSince1970)

        // Latest sample
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ts, system_w, dc_in_w, wall_est_w, soc_w, gpu_w, cpu_temp_c FROM samples ORDER BY ts DESC LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                summary.realtime = RealtimeSample(
                    ts: sqlite3_column_int64(stmt, 0),
                    systemW: sqlite3_column_double(stmt, 1),
                    dcInW: sqlite3_column_double(stmt, 2),
                    wallEstW: sqlite3_column_double(stmt, 3),
                    socW: sqlite3_column_double(stmt, 4),
                    gpuW: sqlite3_column_double(stmt, 5),
                    cpuTempC: sqlite3_column_double(stmt, 6)
                )
            }
        }
        sqlite3_finalize(stmt)

        let age = summary.realtime.ts > 0 ? max(0, Int(nowTs - summary.realtime.ts)) : 999999
        summary.machine = MachineInfo(
            model: meta["hw_model"] ?? "Mac",
            cpuBrand: meta["cpu_brand"] ?? "Apple Silicon",
            intervalSec: Int(meta["interval_sec"] ?? "5") ?? 5,
            daemonAlive: age <= 30,
            lastSampleAgeSec: age
        )

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let shortDateFmt = DateFormatter()
        shortDateFmt.dateFormat = "MM/dd"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm:ss"

        // Today aggregate (active & sleep strictly separated)
        summary.today = queryPeriod(db: db, startTs: todayStartTs, endTs: todayEndTs, price: price, label: dateFmt.string(from: now))
        summary.today.daysRecorded = 1

        // Week aggregate
        summary.week = queryPeriod(
            db: db,
            startTs: weekStartTs,
            endTs: todayEndTs,
            price: price,
            label: "\(shortDateFmt.string(from: weekStartDate))–\(shortDateFmt.string(from: now))"
        )

        // Daily series
        let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
        var daysWithData = 0
        var daily: [BucketPoint] = []
        for i in 0..<spanDays {
            guard let d = cal.date(byAdding: .day, value: i, to: weekStartDate) else { continue }
            let ds = Int64(d.timeIntervalSince1970)
            let de = ds + 86400
            let p = queryPeriod(db: db, startTs: ds, endTs: de, price: price, label: "")
            if p.activeSec > 0 || p.sleepSec > 0 { daysWithData += 1 }
            let wdIdx = max(0, min(6, cal.component(.weekday, from: d) - 1))
            let lbl = "\(shortDateFmt.string(from: d)) \(weekdays[wdIdx])"
            daily.append(BucketPoint(
                id: dateFmt.string(from: d),
                label: lbl,
                tipTitle: "\(dateFmt.string(from: d)) (周\(weekdays[wdIdx]))",
                activeWh: p.activeWh,
                sleepWh: p.sleepWh,
                wallActiveWh: p.wallActiveWh,
                wallSleepWh: p.wallSleepWh,
                activeAvgW: p.activeAvgW,
                wallActiveAvgW: p.wallActiveAvgW,
                sleepAvgW: p.sleepAvgW,
                wallSleepAvgW: p.wallSleepAvgW,
                peakW: p.peakW,
                activeSec: p.activeSec,
                sleepSec: p.sleepSec,
                highlight: i == spanDays - 1
            ))
        }
        summary.dailySeries = daily
        summary.week.daysRecorded = daysWithData

        // Today 24h series
        var hourlyMap: [Int64: (Double, Double, Double, Double, Double, Double, Double)] = [:]
        let hSql = """
            SELECT hour_ts, energy_wh, wall_energy_wh, active_sec, peak_w,
                   COALESCE(sleep_energy_wh, 0), COALESCE(sleep_wall_energy_wh, 0), COALESCE(sleep_sec, 0)
            FROM hourly_stats WHERE hour_ts >= ? AND hour_ts < ?;
        """
        if sqlite3_prepare_v2(db, hSql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, todayStartTs)
            sqlite3_bind_int64(stmt, 2, todayEndTs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let hts = sqlite3_column_int64(stmt, 0)
                hourlyMap[hts] = (
                    sqlite3_column_double(stmt, 1),
                    sqlite3_column_double(stmt, 2),
                    sqlite3_column_double(stmt, 3),
                    sqlite3_column_double(stmt, 4),
                    sqlite3_column_double(stmt, 5),
                    sqlite3_column_double(stmt, 6),
                    sqlite3_column_double(stmt, 7)
                )
            }
        }
        sqlite3_finalize(stmt)

        let curHour = cal.component(.hour, from: now)
        var hours: [BucketPoint] = []
        for h in 0..<24 {
            let hts = todayStartTs + Int64(h * 3600)
            let v = hourlyMap[hts] ?? (0, 0, 0, 0, 0, 0, 0)
            hours.append(BucketPoint(
                id: "h-\(h)",
                label: String(format: "%02d", h),
                tipTitle: String(format: "今日 %02d:00", h),
                activeWh: v.0,
                sleepWh: v.4,
                wallActiveWh: v.1,
                wallSleepWh: v.5,
                activeAvgW: safeAvgW(v.0, v.2),
                wallActiveAvgW: safeAvgW(v.1, v.2),
                sleepAvgW: safeAvgW(v.4, v.6),
                wallSleepAvgW: safeAvgW(v.5, v.6),
                peakW: v.3,
                activeSec: v.2,
                sleepSec: v.6,
                highlight: h == curHour
            ))
        }
        summary.todayHourly = hours

        // Recent 15m waveform
        var wave: [WaveformPoint] = []
        if sqlite3_prepare_v2(db, "SELECT ts, system_w, wall_est_w, gpu_w, cpu_temp_c FROM samples WHERE ts >= ? ORDER BY ts ASC;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, nowTs - 900)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let ts = sqlite3_column_int64(stmt, 0)
                wave.append(WaveformPoint(
                    id: ts,
                    ts: ts,
                    timeLabel: timeFmt.string(from: Date(timeIntervalSince1970: Double(ts))),
                    systemW: sqlite3_column_double(stmt, 1),
                    wallEstW: sqlite3_column_double(stmt, 2),
                    gpuW: sqlite3_column_double(stmt, 3),
                    cpuTempC: sqlite3_column_double(stmt, 4)
                ))
            }
        }
        sqlite3_finalize(stmt)
        if wave.count > 180 { wave = Array(wave.suffix(180)) }
        summary.waveform = wave

        // Recent sleep sessions
        let sFmt = DateFormatter()
        sFmt.dateFormat = "MM/dd HH:mm"
        let eFmt = DateFormatter()
        eFmt.dateFormat = "HH:mm"
        var sessions: [SleepSessionItem] = []
        if sqlite3_prepare_v2(db, "SELECT start_ts, end_ts, duration_sec, energy_wh, wall_energy_wh, avg_w, wall_avg_w FROM sleep_sessions WHERE end_ts >= ? ORDER BY start_ts DESC LIMIT 8;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, weekStartTs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let sts = sqlite3_column_int64(stmt, 0)
                let ets = sqlite3_column_int64(stmt, 1)
                let sd = Date(timeIntervalSince1970: Double(sts))
                let ed = Date(timeIntervalSince1970: Double(ets))
                let sameDay = cal.isDate(sd, inSameDayAs: ed)
                sessions.append(SleepSessionItem(
                    id: sts,
                    startLabel: sFmt.string(from: sd),
                    endLabel: sameDay ? eFmt.string(from: ed) : sFmt.string(from: ed),
                    durationSec: sqlite3_column_double(stmt, 2),
                    energyWh: sqlite3_column_double(stmt, 3),
                    wallEnergyWh: sqlite3_column_double(stmt, 4),
                    avgW: sqlite3_column_double(stmt, 5),
                    wallAvgW: sqlite3_column_double(stmt, 6)
                ))
            }
        }
        sqlite3_finalize(stmt)
        summary.sleepSessions = sessions

        // Apps ranking
        summary.apps = queryApps(db: db, range: appRange, todayStartTs: todayStartTs, weekStartTs: weekStartTs, todaySec: summary.today.activeSec, weekSec: summary.week.activeSec, limit: appLimit)

        return summary
    }

    private func queryPeriod(db: OpaquePointer, startTs: Int64, endTs: Int64, price: Double, label: String) -> PeriodStats {
        var st = PeriodStats()
        st.label = label
        let sql = """
            SELECT
                COALESCE(SUM(energy_wh), 0),
                COALESCE(SUM(wall_energy_wh), 0),
                COALESCE(SUM(active_sec), 0),
                COALESCE(SUM(sleep_energy_wh), 0),
                COALESCE(SUM(sleep_wall_energy_wh), 0),
                COALESCE(SUM(sleep_sec), 0),
                COALESCE(MAX(peak_w), 0)
            FROM hourly_stats WHERE hour_ts >= ? AND hour_ts < ?;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, startTs)
            sqlite3_bind_int64(stmt, 2, endTs)
            if sqlite3_step(stmt) == SQLITE_ROW {
                st.activeWh = sqlite3_column_double(stmt, 0)
                st.wallActiveWh = sqlite3_column_double(stmt, 1)
                st.activeSec = sqlite3_column_double(stmt, 2)
                st.sleepWh = sqlite3_column_double(stmt, 3)
                st.wallSleepWh = sqlite3_column_double(stmt, 4)
                st.sleepSec = sqlite3_column_double(stmt, 5)
                st.peakW = sqlite3_column_double(stmt, 6)
                st.activeAvgW = safeAvgW(st.activeWh, st.activeSec)
                st.wallActiveAvgW = safeAvgW(st.wallActiveWh, st.activeSec)
                st.sleepAvgW = safeAvgW(st.sleepWh, st.sleepSec)
                st.wallSleepAvgW = safeAvgW(st.wallSleepWh, st.sleepSec)
                st.costCny = (st.totalWh / 1000.0) * price
                st.wallCostCny = (st.wallTotalWh / 1000.0) * price
            }
        }
        sqlite3_finalize(stmt)
        return st
    }

    private func queryApps(db: OpaquePointer, range: AppRange, todayStartTs: Int64, weekStartTs: Int64, todaySec: Double, weekSec: Double, limit: Int) -> [AppPowerItem] {
        var result: [AppPowerItem] = []
        var stmt: OpaquePointer?

        if range == .realtime {
            var raw: [(String, String, Double, Double, Double, Double, Int)] = []
            if sqlite3_prepare_v2(db, "SELECT app_name, bundle_path, power_w, est_system_w, cpu_pct, mem_mb, proc_count FROM app_realtime ORDER BY power_w DESC LIMIT ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let name = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "Unknown"
                    let path = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                    raw.append((name, path, sqlite3_column_double(stmt, 2), sqlite3_column_double(stmt, 3), sqlite3_column_double(stmt, 4), sqlite3_column_double(stmt, 5), Int(sqlite3_column_int(stmt, 6))))
                }
            }
            sqlite3_finalize(stmt)
            let sumW = max(1e-9, raw.reduce(0.0) { $0 + $1.2 })
            for r in raw {
                result.append(AppPowerItem(
                    appName: r.0, bundlePath: r.1, estSystemW: r.3, estSystemWh: 0,
                    hwPowerW: r.2, hwEnergyWh: 0, sharePct: (r.2 / sumW) * 100.0,
                    cpuPct: r.4, memMb: r.5, procCount: r.6, activeSec: 0
                ))
            }
            return result
        }

        let sinceTs = (range == .today) ? todayStartTs : weekStartTs
        var totalSysWh = 1e-9
        if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(est_system_wh), 0) FROM app_hourly_stats WHERE hour_ts >= ?;", -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, sinceTs)
            if sqlite3_step(stmt) == SQLITE_ROW {
                totalSysWh = max(1e-9, sqlite3_column_double(stmt, 0))
            }
        }
        sqlite3_finalize(stmt)

        var rtMap: [String: (Double, Int)] = [:]
        if sqlite3_prepare_v2(db, "SELECT app_name, mem_mb, proc_count FROM app_realtime;", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let n = sqlite3_column_text(stmt, 0) {
                    rtMap[String(cString: n)] = (sqlite3_column_double(stmt, 1), Int(sqlite3_column_int(stmt, 2)))
                }
            }
        }
        sqlite3_finalize(stmt)

        let sql = """
            SELECT app_name, MAX(bundle_path), SUM(energy_wh), SUM(est_system_wh), SUM(cpu_sec), SUM(active_sec)
            FROM app_hourly_stats WHERE hour_ts >= ?
            GROUP BY app_name ORDER BY SUM(est_system_wh) DESC LIMIT ?;
        """
        let fallbackSec = max(1.0, (range == .today) ? todaySec : weekSec)
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, sinceTs)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                let name = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "Unknown"
                let path = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let hwWh = sqlite3_column_double(stmt, 2)
                let estWh = sqlite3_column_double(stmt, 3)
                let cpuSec = sqlite3_column_double(stmt, 4)
                let aSec = sqlite3_column_double(stmt, 5)
                let denom = aSec > 0 ? aSec : fallbackSec
                let rt = rtMap[name] ?? (0, 0)
                result.append(AppPowerItem(
                    appName: name, bundlePath: path,
                    estSystemW: safeAvgW(estWh, denom), estSystemWh: estWh,
                    hwPowerW: safeAvgW(hwWh, denom), hwEnergyWh: hwWh,
                    sharePct: (estWh / totalSysWh) * 100.0,
                    cpuPct: (cpuSec / denom) * 100.0,
                    memMb: rt.0, procCount: rt.1, activeSec: aSec
                ))
            }
        }
        sqlite3_finalize(stmt)
        return result
    }

    func loadAppHistory(appName: String, days: Int = 7) -> AppHistoryData? {
        guard let db = open(readOnly: true) else { return nil }
        defer { sqlite3_close(db) }

        let now = Date()
        let cal = Calendar.current
        let todayStartTs = Int64(cal.startOfDay(for: now).timeIntervalSince1970)
        let startDate = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now)) ?? now
        let sinceTs = Int64(startDate.timeIntervalSince1970)

        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd HH:00"

        var points: [AppHistoryPoint] = []
        var todayEst = 0.0, totalEst = 0.0, totalHw = 0.0, totalSec = 0.0

        var stmt: OpaquePointer?
        let sql = "SELECT hour_ts, energy_wh, est_system_wh, cpu_sec, active_sec FROM app_hourly_stats WHERE app_name = ? AND hour_ts >= ? ORDER BY hour_ts ASC;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, appName, -1, transient)
            sqlite3_bind_int64(stmt, 2, sinceTs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let hts = sqlite3_column_int64(stmt, 0)
                let hw = sqlite3_column_double(stmt, 1)
                let est = sqlite3_column_double(stmt, 2)
                let csec = sqlite3_column_double(stmt, 3)
                let asec = sqlite3_column_double(stmt, 4)
                totalEst += est
                totalHw += hw
                totalSec += asec
                if hts >= todayStartTs { todayEst += est }
                points.append(AppHistoryPoint(
                    id: hts,
                    label: fmt.string(from: Date(timeIntervalSince1970: Double(hts))),
                    estSystemWh: est,
                    hwEnergyWh: hw,
                    avgW: safeAvgW(est, asec),
                    cpuPct: asec > 0 ? (csec / asec) * 100.0 : 0,
                    activeSec: asec
                ))
            }
        }
        sqlite3_finalize(stmt)

        return AppHistoryData(
            appName: appName, days: days,
            todayEstWh: todayEst, totalEstWh: totalEst, totalHwWh: totalHw,
            avgW: safeAvgW(totalEst, totalSec), activeSec: totalSec, hourly: points
        )
    }

    func exportMonthlyCSV() -> String? {
        guard let db = open(readOnly: true) else { return nil }
        defer { sqlite3_close(db) }

        let cal = Calendar.current
        let now = Date()
        let comps = cal.dateComponents([.year, .month], from: now)
        guard let monthStart = cal.date(from: comps) else { return nil }
        let startTs = Int64(monthStart.timeIntervalSince1970)

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:00"

        var lines = ["hour,active_wh,active_avg_w,active_sec,sleep_wh,sleep_avg_w,sleep_sec,wall_total_wh,peak_w"]
        var stmt: OpaquePointer?
        let sql = """
            SELECT hour_ts, energy_wh, active_sec,
                   COALESCE(sleep_energy_wh, 0), COALESCE(sleep_sec, 0),
                   wall_energy_wh + COALESCE(sleep_wall_energy_wh, 0), peak_w
            FROM hourly_stats WHERE hour_ts >= ? ORDER BY hour_ts ASC;
        """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, startTs)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let hts = sqlite3_column_int64(stmt, 0)
                let awh = sqlite3_column_double(stmt, 1)
                let asec = sqlite3_column_double(stmt, 2)
                let swh = sqlite3_column_double(stmt, 3)
                let ssec = sqlite3_column_double(stmt, 4)
                let wtot = sqlite3_column_double(stmt, 5)
                let pk = sqlite3_column_double(stmt, 6)
                let label = fmt.string(from: Date(timeIntervalSince1970: Double(hts)))
                lines.append(String(format: "%@,%.4f,%.2f,%.1f,%.4f,%.2f,%.1f,%.4f,%.2f",
                                    label, awh, safeAvgW(awh, asec), asec, swh, safeAvgW(swh, ssec), ssec, wtot, pk))
            }
        }
        sqlite3_finalize(stmt)
        return lines.joined(separator: "\n") + "\n"
    }
}
