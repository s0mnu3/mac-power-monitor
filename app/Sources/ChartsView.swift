import SwiftUI

final class ChartHoverState: ObservableObject {
    @Published var hoverIdx: Int? = nil
    @Published var hoverTip: String = "悬停图表查看运行 / 休眠精确数值"
}

struct RealtimeWaveformChart: View {
    let points: [WaveformPoint]
    let metricMode: MetricMode
    @ObservedObject var hover: ChartHoverState

    var body: some View {
        if points.count < 2 {
            Text("后台采集中，等待生成更多实时采样点（每 5 秒一条）...")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, minHeight: 165)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let padL: CGFloat = 40
                    let padR: CGFloat = 10
                    let padT: CGFloat = 10
                    let padB: CGFloat = 20
                    let plotW = max(10, w - padL - padR)
                    let plotH = max(10, h - padT - padB)

                    let vals = points.map { metricMode == .wall ? $0.wallEstW : $0.systemW }
                    let maxRaw = max(10.0, (vals.max() ?? 10.0) * 1.18)
                    let maxVal = ceil(maxRaw / 5.0) * 5.0

                    Canvas { ctx, _ in
                        // Grid lines & Y labels
                        for frac in [0.0, 0.25, 0.5, 0.75, 1.0] {
                            let y = padT + plotH * CGFloat(1.0 - frac)
                            var line = Path()
                            line.move(to: CGPoint(x: padL, y: y))
                            line.addLine(to: CGPoint(x: w - padR, y: y))
                            ctx.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

                            let lbl = Text("\(Int((maxVal * frac).rounded()))W")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                            ctx.draw(lbl, at: CGPoint(x: padL - 6, y: y), anchor: .trailing)
                        }

                        // Area + Main line
                        var linePath = Path()
                        var gpuPath = Path()
                        for (i, pt) in points.enumerated() {
                            let x = padL + (CGFloat(i) / CGFloat(max(1, points.count - 1))) * plotW
                            let v = vals[i]
                            let y = padT + plotH - CGFloat(v / maxVal) * plotH
                            let gy = padT + plotH - CGFloat(min(pt.gpuW, maxVal) / maxVal) * plotH
                            if i == 0 {
                                linePath.move(to: CGPoint(x: x, y: y))
                                gpuPath.move(to: CGPoint(x: x, y: gy))
                            } else {
                                linePath.addLine(to: CGPoint(x: x, y: y))
                                gpuPath.addLine(to: CGPoint(x: x, y: gy))
                            }
                        }

                        var areaPath = linePath
                        areaPath.addLine(to: CGPoint(x: padL + plotW, y: padT + plotH))
                        areaPath.addLine(to: CGPoint(x: padL, y: padT + plotH))
                        areaPath.closeSubpath()

                        let grad = Gradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.01)])
                        ctx.fill(areaPath, with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: padT), endPoint: CGPoint(x: 0, y: padT + plotH)))

                        ctx.stroke(gpuPath, with: .color(.purple.opacity(0.7)), style: StrokeStyle(lineWidth: 1.3, dash: [3, 3]))
                        ctx.stroke(linePath, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))

                        // X ticks
                        let tickCount = min(5, points.count)
                        for t in 0..<tickCount {
                            let idx = Int(round(Double(t) / Double(max(1, tickCount - 1)) * Double(points.count - 1)))
                            let x = padL + (CGFloat(idx) / CGFloat(max(1, points.count - 1))) * plotW
                            let txt = Text(String(points[idx].timeLabel.prefix(5)))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                            ctx.draw(txt, at: CGPoint(x: x, y: h - 7), anchor: .center)
                        }

                        // Hover dot
                        let hi = hover.hoverIdx ?? (points.count - 1)
                        if hi >= 0 && hi < points.count {
                            let x = padL + (CGFloat(hi) / CGFloat(max(1, points.count - 1))) * plotW
                            let y = padT + plotH - CGFloat(vals[hi] / maxVal) * plotH
                            let dot = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                            ctx.fill(dot, with: .color(.accentColor))
                        }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            let rel = (loc.x - padL) / plotW
                            if rel >= 0 && rel <= 1 {
                                let idx = max(0, min(points.count - 1, Int(round(rel * CGFloat(points.count - 1)))))
                                hover.hoverIdx = idx
                                let p = points[idx]
                                let v = vals[idx]
                                hover.hoverTip = String(format: "%@ · %@ %.2fW · GPU %.2fW · %.1f°C",
                                                        p.timeLabel, metricMode == .wall ? "墙插" : "整机", v, p.gpuW, p.cpuTempC)
                            }
                        case .ended:
                            hover.hoverIdx = nil
                            hover.hoverTip = "悬停图表查看运行 / 休眠精确数值"
                        }
                    }
                }
                .frame(height: 165)

                HStack(spacing: 14) {
                    LegendDot(color: .accentColor, text: metricMode == .wall ? "墙插估算功耗" : "整机功耗 (PSTR)")
                    LegendDot(color: .purple, text: "GPU 功耗")
                }
                .padding(.leading, 40)
            }
        }
    }
}

struct StackedEnergyBarChart: View {
    let buckets: [BucketPoint]
    let metricMode: MetricMode
    let avgRefWh: Double?
    @ObservedObject var hover: ChartHoverState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let padL: CGFloat = 46
                let padR: CGFloat = 10
                let padT: CGFloat = 12
                let padB: CGFloat = 20
                let plotW = max(10, w - padL - padR)
                let plotH = max(10, h - padT - padB)

                let totals = buckets.map { b -> Double in
                    metricMode == .wall ? (b.wallActiveWh + b.wallSleepWh) : (b.activeWh + b.sleepWh)
                }
                let maxWh = max(1.0, max(totals.max() ?? 1.0, avgRefWh ?? 0)) * 1.18

                Canvas { ctx, _ in
                    for frac in [0.0, 0.5, 1.0] {
                        let y = padT + plotH * CGFloat(1.0 - frac)
                        var line = Path()
                        line.move(to: CGPoint(x: padL, y: y))
                        line.addLine(to: CGPoint(x: w - padR, y: y))
                        ctx.stroke(line, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

                        let v = maxWh * frac
                        let s = v >= 100 ? String(format: "%.0f", v) : (v >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v))
                        let lbl = Text("\(s)Wh")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                        ctx.draw(lbl, at: CGPoint(x: padL - 6, y: y), anchor: .trailing)
                    }

                    let slotW = plotW / CGFloat(max(1, buckets.count))
                    let barW = max(6, min(38, slotW * 0.62))

                    for (i, b) in buckets.enumerated() {
                        let act = metricMode == .wall ? b.wallActiveWh : b.activeWh
                        let slp = metricMode == .wall ? b.wallSleepWh : b.sleepWh
                        let cx = padL + (CGFloat(i) + 0.5) * slotW
                        let x = cx - barW / 2

                        let actH = act > 0 ? max(2.5, CGFloat(act / maxWh) * plotH) : 0
                        let slpH = slp > 0 ? max(2.5, CGFloat(slp / maxWh) * plotH) : 0
                        let actY = padT + plotH - actH
                        let slpY = actY - slpH

                        let isHovered = (hover.hoverIdx == i)
                        let actColor: Color = b.highlight ? .green : .accentColor
                        if actH > 0 {
                            let r = CGRect(x: x, y: actY, width: barW, height: actH)
                            ctx.fill(Path(roundedRect: r, cornerRadius: slpH > 0 ? 1.5 : 3), with: .color(actColor.opacity(isHovered ? 1.0 : 0.84)))
                        }
                        if slpH > 0 {
                            let r = CGRect(x: x, y: slpY, width: barW, height: slpH)
                            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(Color.purple.opacity(isHovered ? 1.0 : 0.82)))
                        }

                        if buckets.count <= 10 || i % 3 == 0 || i == buckets.count - 1 {
                            let lbl = Text(b.label)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                            ctx.draw(lbl, at: CGPoint(x: cx, y: h - 7), anchor: .center)
                        }
                    }

                    if let ref = avgRefWh, ref > 0 {
                        let ry = padT + plotH - CGFloat(ref / maxWh) * plotH
                        var refLine = Path()
                        refLine.move(to: CGPoint(x: padL, y: ry))
                        refLine.addLine(to: CGPoint(x: w - padR, y: ry))
                        ctx.stroke(refLine, with: .color(.orange), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
                        let lbl = Text(String(format: "日均 %.1f Wh", ref))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.orange)
                        ctx.draw(lbl, at: CGPoint(x: w - padR - 2, y: max(padT + 8, ry - 6)), anchor: .trailing)
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        let rel = (loc.x - padL) / plotW
                        if rel >= 0 && rel < 1 && !buckets.isEmpty {
                            let idx = max(0, min(buckets.count - 1, Int(rel * CGFloat(buckets.count))))
                            hover.hoverIdx = idx
                            let b = buckets[idx]
                            let act = metricMode == .wall ? b.wallActiveWh : b.activeWh
                            let slp = metricMode == .wall ? b.wallSleepWh : b.sleepWh
                            let actAvg = metricMode == .wall ? b.wallActiveAvgW : b.activeAvgW
                            let slpAvg = metricMode == .wall ? b.wallSleepAvgW : b.sleepAvgW
                            if b.activeSec > 0 || b.sleepSec > 0 {
                                var parts = [String(format: "%@ · 合计 %.2fWh", b.tipTitle, act + slp)]
                                if b.activeSec > 0 {
                                    parts.append(String(format: "运行 %.2fWh (均 %.1fW · %@)", act, actAvg, fmtDur(b.activeSec)))
                                }
                                if b.sleepSec > 0 {
                                    parts.append(String(format: "休眠 %.2fWh (均 %.2fW · %@)", slp, slpAvg, fmtDur(b.sleepSec)))
                                }
                                hover.hoverTip = parts.joined(separator: " | ")
                            } else {
                                hover.hoverTip = "\(b.tipTitle) · 暂无采样数据"
                            }
                        }
                    case .ended:
                        hover.hoverIdx = nil
                        hover.hoverTip = "悬停图表查看运行 / 休眠精确数值"
                    }
                }
            }
            .frame(height: 165)

            HStack(spacing: 14) {
                LegendDot(color: .accentColor, text: "运行能耗")
                LegendDot(color: .purple, text: "休眠能耗 (PMU 硬件实测)")
            }
            .padding(.leading, 46)
        }
    }
}

struct LegendDot: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11)).foregroundColor(.secondary)
        }
    }
}

func fmtDur(_ sec: Double) -> String {
    if sec < 60 { return "\(Int(sec.rounded()))秒" }
    let mins = Int(sec / 60)
    if mins < 60 { return "\(mins)分" }
    let h = mins / 60
    let m = mins % 60
    return m > 0 ? "\(h)h\(m)m" : "\(h)h"
}
