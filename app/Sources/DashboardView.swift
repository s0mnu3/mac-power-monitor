import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PowerViewModel: ObservableObject {
    @Published var summary = PowerSummary()
    @Published var metricMode: MetricMode = .system
    @Published var weekMode: WeekMode = .rolling7d
    @Published var appRange: AppRange = .today
    @Published var chartTab: Int = 0 // 0=realtime, 1=24h, 2=7d
    @Published var searchText: String = ""
    @Published var expandedApp: String? = nil
    @Published var appHistories: [String: AppHistoryData] = [:]
    @Published var loginItemEnabled: Bool = false
    @Published var priceInput: String = "0.60"
    @Published var editingPrice: Bool = false
    @Published var statusToast: String? = nil

    let db: PowerDatabase
    let daemon: DaemonManager
    let chartHover = ChartHoverState()
    private var timer: Timer?
    private var loadedInitialSettings = false
    var onStatusBarUpdate: ((String) -> Void)?

    init(db: PowerDatabase, daemon: DaemonManager) {
        self.db = db
        self.daemon = daemon
        self.loginItemEnabled = daemon.isLoginItemEnabled
        daemon.ensureCollectorRunning(db: db)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func refresh() {
        daemon.ensureCollectorRunning(db: db)
        let data = db.loadSummary(appRange: appRange, overrideWeekMode: loadedInitialSettings ? weekMode : nil)
        if !loadedInitialSettings && !data.dbMissing {
            metricMode = data.settings.metricMode
            weekMode = data.settings.weekMode
            priceInput = String(format: "%.2f", data.settings.pricePerKwh)
            loadedInitialSettings = true
        }
        summary = data

        let curW = metricMode == .wall ? data.realtime.wallEstW : data.realtime.systemW
        let title = data.dbMissing ? " --W" : String(format: " %.1fW", curW)
        onStatusBarUpdate?(title)
    }

    func setMetricMode(_ mode: MetricMode) {
        metricMode = mode
        db.saveSettings(metricMode: mode)
        refresh()
    }

    func toggleWeekMode() {
        weekMode = (weekMode == .rolling7d) ? .calendar : .rolling7d
        db.saveSettings(weekMode: weekMode)
        refresh()
    }

    func setAppRange(_ range: AppRange) {
        appRange = range
        refresh()
    }

    func savePrice() {
        if let val = Double(priceInput), val >= 0, val <= 20 {
            db.saveSettings(pricePerKwh: val)
            priceInput = String(format: "%.2f", val)
        }
        editingPrice = false
        refresh()
    }

    func toggleLoginItem() {
        let next = !loginItemEnabled
        if daemon.setLoginItem(enabled: next) {
            loginItemEnabled = next
            showToast(next ? "已开启登录自启" : "已关闭登录自启")
        }
    }

    func toggleAppDetail(_ appName: String) {
        if expandedApp == appName {
            expandedApp = nil
            return
        }
        expandedApp = appName
        if let hist = db.loadAppHistory(appName: appName, days: 7) {
            appHistories[appName] = hist
        }
    }

    func exportCSV() {
        guard let csv = db.exportMonthlyCSV() else {
            showToast("暂无可导出的数据")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM"
        panel.nameFieldStringValue = "mac-power-\(fmt.string(from: Date())).csv"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                showToast("已导出 CSV")
            } catch {
                showToast("导出失败")
            }
        }
    }

    private func showToast(_ msg: String) {
        statusToast = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.statusToast == msg { self?.statusToast = nil }
        }
    }
}

// ============================================================================
// Dashboard View
// ============================================================================

struct DashboardView: View {
    @ObservedObject var vm: PowerViewModel
    @ObservedObject var hover: ChartHoverState
    let isDetachedWindow: Bool
    var onDetachWindow: (() -> Void)?
    var onQuit: (() -> Void)?

    private var isWall: Bool { vm.metricMode == .wall }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerBar
                kpiGrid
                chartCard
                if !vm.summary.sleepSessions.isEmpty {
                    sleepSessionsCard
                }
                appsCard
                footnote
            }
            .padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 660, minHeight: 560)
    }

    // MARK: Header
    private var headerBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .foregroundColor(.green)
                    Text("Mac 能耗监控")
                        .font(.system(size: 15, weight: .bold))
                    statusBadge
                }
                Text("\(vm.summary.machine.cpuBrand) · \(vm.summary.machine.model)")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Spacer()

            // Metric switcher
            Picker("", selection: Binding(
                get: { vm.metricMode },
                set: { vm.setMetricMode($0) }
            )) {
                Text("整机").tag(MetricMode.system)
                Text("墙插").tag(MetricMode.wall)
            }
            .pickerStyle(.segmented)
            .frame(width: 96)

            // Price editor
            if vm.editingPrice {
                HStack(spacing: 3) {
                    Text("¥").font(.caption)
                    TextField("0.60", text: $vm.priceInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 52)
                        .onSubmit { vm.savePrice() }
                    Button("存") { vm.savePrice() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            } else {
                Button("¥\(vm.priceInput)/度") { vm.editingPrice = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Menu {
                Toggle("开机登录自启", isOn: Binding(
                    get: { vm.loginItemEnabled },
                    set: { _ in vm.toggleLoginItem() }
                ))
                Button("导出本月分时 CSV...") { vm.exportCSV() }
                if !isDetachedWindow, let detach = onDetachWindow {
                    Button("弹出独立窗口") { detach() }
                }
                Divider()
                Button("立即刷新") { vm.refresh() }
                if let quit = onQuit {
                    Button("退出 Mac 能耗监控") { quit() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 24)
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(vm.summary.machine.daemonAlive ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(vm.summary.machine.daemonAlive ? "后台采集中" : "等待采样")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            if let toast = vm.statusToast {
                Text("· \(toast)")
                    .font(.system(size: 10.5))
                    .foregroundColor(.accentColor)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(Capsule())
    }

    // MARK: KPI Grid
    private var kpiGrid: some View {
        let rt = vm.summary.realtime
        let td = vm.summary.today
        let wk = vm.summary.week
        let curW = isWall ? rt.wallEstW : rt.systemW

        let tdTot = isWall ? td.wallTotalWh : td.totalWh
        let tdAct = isWall ? td.wallActiveWh : td.activeWh
        let tdActAvg = isWall ? td.wallActiveAvgW : td.activeAvgW
        let tdSlp = isWall ? td.wallSleepWh : td.sleepWh
        let tdSlpAvg = isWall ? td.wallSleepAvgW : td.sleepAvgW
        let tdCost = isWall ? td.wallCostCny : td.costCny

        let wkTot = isWall ? wk.wallTotalWh : wk.totalWh
        let wkAct = isWall ? wk.wallActiveWh : wk.activeWh
        let wkActAvg = isWall ? wk.wallActiveAvgW : wk.activeAvgW
        let wkSlp = isWall ? wk.wallSleepWh : wk.sleepWh
        let wkSlpAvg = isWall ? wk.wallSleepAvgW : wk.sleepAvgW
        let wkCost = isWall ? wk.wallCostCny : wk.costCny

        let topApp = vm.summary.apps.first

        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            // Card 1: Realtime
            CardBox {
                HStack {
                    Text("实时功耗").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    PillTag(text: isWall ? "墙插估算" : "整机 PSTR")
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(String(format: "%.1f", curW))
                        .font(.system(size: 26, weight: .bold).monospacedDigit())
                        .foregroundColor(powerColor(curW))
                    Text("W").font(.subheadline).foregroundColor(.secondary)
                }
                HStack(spacing: 10) {
                    Text(String(format: "GPU %.2fW", rt.gpuW))
                    Text(String(format: "SoC %.1fW", rt.socW))
                    Text(String(format: "%.1f°C", rt.cpuTempC))
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundColor(.secondary)
            }

            // Card 2: Today
            CardBox {
                HStack {
                    Text("今日能耗").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    PillTag(text: "\(td.label) · \(fmtCost(tdCost))")
                }
                Text(fmtEnergy(tdTot))
                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                Text(String(format: "运行均 %.1f W · %.1fWh · %@", tdActAvg, tdAct, fmtDur(td.activeSec)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.secondary)
                Divider()
                if td.sleepSec > 0 {
                    Text(String(format: "休眠均 %.2f W · %.2fWh · %@", tdSlpAvg, tdSlp, fmtDur(td.sleepSec)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.purple)
                } else {
                    Text("休眠：今日暂无休眠记录")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.75))
                }
            }

            // Card 3: Week
            CardBox {
                HStack {
                    Text(vm.weekMode == .rolling7d ? "近 7 天能耗" : "自然周能耗")
                        .font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button(vm.weekMode == .rolling7d ? "切自然周" : "切近7天") {
                        vm.toggleWeekMode()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Text(fmtEnergy(wkTot))
                    .font(.system(size: 24, weight: .bold).monospacedDigit())
                Text(String(format: "运行周均 %.1f W · %.1fWh · %@", wkActAvg, wkAct, fmtCost(wkCost)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.secondary)
                Divider()
                if wk.sleepSec > 0 {
                    Text(String(format: "休眠周均 %.2f W · %.2fWh · %@", wkSlpAvg, wkSlp, fmtDur(wk.sleepSec)))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.purple)
                } else {
                    Text("休眠：本周期暂无休眠记录")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.75))
                }
            }

            // Card 4: Top App
            CardBox {
                HStack {
                    Text("耗电榜首").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    PillTag(text: vm.appRange == .realtime ? "实时" : (vm.appRange == .today ? "今日" : "本周"))
                }
                Text(topApp?.appName ?? "—")
                    .font(.system(size: 19, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let a = topApp {
                    Text(vm.appRange == .realtime
                         ? String(format: "折算 %.2f W · 占 %.1f%%", a.estSystemW, a.sharePct)
                         : String(format: "折算 %.2f Wh · 占 %.1f%%", a.estSystemWh, a.sharePct))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.secondary)
                } else {
                    Text("等待采样中").font(.system(size: 11)).foregroundColor(.secondary)
                }
                Divider()
                Text("仅统计运行期间软件能耗")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .onTapGesture {
                if let name = topApp?.appName {
                    vm.toggleAppDetail(name)
                }
            }
        }
    }

    // MARK: Chart Card
    private var chartCard: some View {
        CardBox {
            HStack {
                Picker("", selection: $vm.chartTab) {
                    Text("实时波形").tag(0)
                    Text("今日分时").tag(1)
                    Text(vm.weekMode == .rolling7d ? "近 7 天" : "本周每日").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Spacer()

                Text(hover.hoverTip)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            if vm.chartTab == 0 {
                RealtimeWaveformChart(points: vm.summary.waveform, metricMode: vm.metricMode, hover: hover)
            } else if vm.chartTab == 1 {
                StackedEnergyBarChart(buckets: vm.summary.todayHourly, metricMode: vm.metricMode, avgRefWh: nil, hover: hover)
            } else {
                let ref = isWall ? vm.summary.week.wallDailyAvgWh : vm.summary.week.dailyAvgWh
                StackedEnergyBarChart(buckets: vm.summary.dailySeries, metricMode: vm.metricMode, avgRefWh: ref, hover: hover)
            }
        }
    }

    // MARK: Sleep Sessions
    private var sleepSessionsCard: some View {
        CardBox {
            HStack {
                Text("近期休眠功耗记录（独立统计，不摊入运行均值）")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                PillTag(text: "\(vm.summary.sleepSessions.count) 次")
            }
            VStack(spacing: 4) {
                ForEach(vm.summary.sleepSessions) { s in
                    let avg = isWall ? s.wallAvgW : s.avgW
                    let wh = isWall ? s.wallEnergyWh : s.energyWh
                    HStack {
                        Text("\(s.startLabel) → \(s.endLabel)")
                            .font(.system(size: 11.5).monospacedDigit())
                        Spacer()
                        Text(fmtDur(s.durationSec))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundColor(.secondary)
                        Text(String(format: "%.2f W · %.2f Wh", avg, wh))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundColor(.purple)
                            .frame(width: 125, alignment: .trailing)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
                    .cornerRadius(6)
                }
            }
        }
    }

    // MARK: Apps Ranking
    private var appsCard: some View {
        let q = vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = vm.summary.apps.filter { q.isEmpty || $0.appName.lowercased().contains(q) }
        let maxShare = max(1.0, filtered.map(\.sharePct).max() ?? 1.0)

        return CardBox {
            HStack {
                Text("软件能耗排行").font(.system(size: 13, weight: .semibold))
                Picker("", selection: Binding(
                    get: { vm.appRange },
                    set: { vm.setAppRange($0) }
                )) {
                    Text("实时").tag(AppRange.realtime)
                    Text("今日").tag(AppRange.today)
                    Text("本周").tag(AppRange.week)
                }
                .pickerStyle(.segmented)
                .frame(width: 160)

                Spacer()

                TextField("筛选软件...", text: $vm.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
            }

            if filtered.isEmpty {
                Text("暂无匹配的软件能耗记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, a in
                        let isExp = vm.expandedApp == a.appName
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundColor(.secondary)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(a.appName)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%.1f%%", a.sharePct))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    GeometryReader { g in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.secondary.opacity(0.16))
                                            Capsule()
                                                .fill(LinearGradient(colors: [.accentColor, .green], startPoint: .leading, endPoint: .trailing))
                                                .frame(width: max(4, g.size.width * CGFloat(min(1.0, a.sharePct / maxShare))))
                                        }
                                    }
                                    .frame(height: 5)

                                    Text(vm.appRange == .realtime
                                         ? String(format: "%d 进程 · CPU %.1f%% · %.0f MB", a.procCount, a.cpuPct, a.memMb)
                                         : String(format: "均 CPU %.1f%% · 活跃 %@", a.cpuPct, fmtDur(a.activeSec)))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundColor(.secondary)
                                }

                                VStack(alignment: .trailing, spacing: 2) {
                                    if vm.appRange == .realtime {
                                        Text(String(format: "%.2f W", a.estSystemW))
                                            .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                                        Text("芯片 \(fmtHwW(a.hwPowerW))")
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundColor(.secondary)
                                    } else {
                                        Text(String(format: "%.2f Wh", a.estSystemWh))
                                            .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                                        Text(String(format: "均 %.2fW · 芯片 %@", a.estSystemW, fmtHwWh(a.hwEnergyWh)))
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .frame(minWidth: 115, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { vm.toggleAppDetail(a.appName) }

                            if isExp, let hist = vm.appHistories[a.appName] {
                                AppHistoryDetailView(hist: hist)
                                    .padding(.leading, 30)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(isExp ? Color(nsColor: .windowBackgroundColor).opacity(0.7) : Color.clear)
                        .cornerRadius(7)
                    }
                }
            }
        }
    }

    private var footnote: some View {
        Text("口径说明：整机功耗来自 AppleSMC PSTR，GPU 来自 IOReport，休眠期间能耗由 Apple Silicon 硬件 PMU 微瓦时累加器实测并与运行均值严格分开。软件能耗基于内核 rusage_info_v6 硬件计数器并自动归并子进程。点击任意软件行可查看近 7 天分时趋势。")
            .font(.system(size: 10.5))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func powerColor(_ w: Double) -> Color {
        if w < 15 { return .green }
        if w < 30 { return .blue }
        if w < 50 { return .orange }
        return .red
    }

    private func fmtEnergy(_ wh: Double) -> String {
        if wh >= 1000 { return String(format: "%.2f kWh", wh / 1000.0) }
        if wh >= 10 { return String(format: "%.1f Wh", wh) }
        return String(format: "%.2f Wh", wh)
    }

    private func fmtCost(_ cny: Double) -> String {
        cny < 0.01 ? String(format: "¥%.3f", cny) : String(format: "¥%.2f", cny)
    }

    private func fmtHwW(_ w: Double) -> String {
        w >= 1 ? String(format: "%.2fW", w) : String(format: "%.0fmW", w * 1000)
    }

    private func fmtHwWh(_ wh: Double) -> String {
        wh >= 1 ? String(format: "%.2fWh", wh) : String(format: "%.1fmWh", wh * 1000)
    }
}

struct AppHistoryDetailView: View {
    let hist: AppHistoryData

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(String(format: "今日折算 %.2f Wh", hist.todayEstWh))
                Text(String(format: "近%d天 %.2f Wh", hist.days, hist.totalEstWh))
                Text(String(format: "平均 %.2f W", hist.avgW))
                Text("活跃 \(fmtDur(hist.activeSec))")
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundColor(.secondary)

            let bars = Array(hist.hourly.suffix(24))
            let maxWh = max(0.01, bars.map(\.estSystemWh).max() ?? 0.01)
            if bars.isEmpty {
                Text("暂无分时数据").font(.caption2).foregroundColor(.secondary)
            } else {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(bars) { b in
                        let ratio = max(0.08, b.estSystemWh / maxWh)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(maxWidth: 18, maxHeight: CGFloat(ratio) * 38)
                            .help(String(format: "%@ · 折算 %.2fWh · 均 %.2fW · CPU %.1f%%", b.label, b.estSystemWh, b.avgW, b.cpuPct))
                    }
                }
                .frame(height: 40, alignment: .bottom)
            }
        }
        .padding(.top, 4)
    }
}

struct CardBox<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }
}

struct PillTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(Capsule())
    }
}
