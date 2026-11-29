import SwiftUI

struct ThroughputChart: View {
    var samples: [ThroughputSample] = []
    var isRunning: Bool = false
    var mode: SpeedTestRunMode = .full
    var phaseHint: String? = nil
    var hasSelectedNode: Bool = true

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Mbps")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(GlassPalette.secondary)
                    Spacer(minLength: 4)
                    if !samples.isEmpty, let peak = samples.map(\.mbps).max() {
                        if let avg = averageMbps {
                            Text(String(format: "均值 %.1f · 峰值 %.1f Mbps", avg, peak))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundColor(GlassPalette.secondary)
                        } else {
                            Text(String(format: "峰值 %.1f Mbps", peak))
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundColor(GlassPalette.secondary)
                        }
                    } else if isRunning {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("实时采样中")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(GlassPalette.secondary)
                        }
                    }
                }

                ZStack {
                    Canvas { context, size in
                        let plot = CGRect(x: 34, y: 8, width: size.width - 44, height: size.height - 30)
                        guard plot.width > 0, plot.height > 0 else { return }

                        let yScale = resolvedYScale()
                        let maxElapsed = resolvedMaxElapsed()

                        drawGrid(
                            context: &context,
                            plot: plot,
                            yMax: yScale.max,
                            yStep: yScale.step,
                            maxElapsed: maxElapsed
                        )

                        let points = resolvedPoints(plot: plot, yMax: yScale.max, maxElapsed: maxElapsed)
                        guard let first = points.first, let last = points.last else { return }

                        var curve = Path()
                        curve.move(to: first)
                        if points.count == 1 {
                            curve.addLine(to: first)
                        } else {
                            for (left, right) in zip(points, points.dropFirst()) {
                                let middle = (left.x + right.x) / 2
                                curve.addCurve(
                                    to: right,
                                    control1: CGPoint(x: middle, y: left.y),
                                    control2: CGPoint(x: middle, y: right.y)
                                )
                            }
                        }

                        if points.count >= 2 {
                            var area = curve
                            area.addLine(to: CGPoint(x: last.x, y: plot.maxY))
                            area.addLine(to: CGPoint(x: first.x, y: plot.maxY))
                            area.closeSubpath()
                            context.fill(
                                area,
                                with: .linearGradient(
                                    Gradient(colors: [GlassPalette.green.opacity(0.52), Color.mint.opacity(0.08)]),
                                    startPoint: CGPoint(x: 0, y: plot.minY),
                                    endPoint: CGPoint(x: 0, y: plot.maxY)
                                )
                            )
                        }

                        context.stroke(curve, with: .color(.white.opacity(0.85)), lineWidth: 4)
                        context.stroke(curve, with: .color(GlassPalette.green), lineWidth: 2.4)

                        let marker = Path(ellipseIn: CGRect(x: last.x - 5.5, y: last.y - 5.5, width: 11, height: 11))
                        context.fill(marker, with: .color(GlassPalette.green))
                        context.stroke(marker, with: .color(.white), lineWidth: 2.5)
                    }

                    if samples.isEmpty {
                        HStack(spacing: 6) {
                            if isRunning {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: emptyHintSymbol)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                            Text(emptyHintText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.56), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.9))
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("实时下载速度曲线")
        .accessibilityValue(accessibilitySummary)
        .help("实时下载吞吐曲线，横轴为秒，纵轴为 Mbps")
    }

    private var averageMbps: Double? {
        guard samples.count >= 2 else { return nil }
        let sum = samples.reduce(0.0) { $0 + $1.mbps }
        return sum / Double(samples.count)
    }

    private var emptyHintSymbol: String {
        if !hasSelectedNode { return "tray" }
        if mode == .sitesOnly { return "globe" }
        return "waveform.path.ecg"
    }

    private var emptyHintText: String {
        if !hasSelectedNode {
            return "请先在「订阅管理」导入设备订阅"
        }
        if isRunning {
            if let phaseHint, !phaseHint.isEmpty {
                return phaseHint
            }
            return mode == .sitesOnly ? "正在测试网站响应（跳过带宽测速）…" : "正在等待下载速度采样…"
        }
        if mode == .sitesOnly {
            return "上次为「只测网站」模式，未采集下载带宽曲线"
        }
        return "点击左侧「开始测速」，实时绘制真实下载曲线"
    }

    private var accessibilitySummary: String {
        guard let last = samples.last else { return emptyHintText }
        return String(format: "当前 %.1f Mbps，共 %d 个采样点", last.mbps, samples.count)
    }

    private func resolvedYScale() -> (max: CGFloat, step: CGFloat) {
        let peak = samples.map(\.mbps).max() ?? 0
        if peak <= 0 { return (100, 25) }
        if peak <= 14 { return (16, 4) }
        if peak <= 36 { return (40, 10) }
        if peak <= 72 { return (80, 20) }
        if peak <= 145 { return (160, 40) }
        if peak <= 290 { return (320, 80) }
        if peak <= 580 { return (640, 160) }
        let ceiling = ceil(peak / 200.0) * 200.0
        return (CGFloat(ceiling), CGFloat(ceiling / 4.0))
    }

    private func resolvedMaxElapsed() -> Double {
        let maxSampleTime = samples.map(\.elapsedSeconds).max() ?? 0
        return max(10.0, ceil(maxSampleTime))
    }

    private func resolvedPoints(plot: CGRect, yMax: CGFloat, maxElapsed: Double) -> [CGPoint] {
        guard !samples.isEmpty else { return [] }
        var pts: [CGPoint] = [CGPoint(x: plot.minX, y: plot.maxY)]
        for sample in samples {
            let xRatio = CGFloat(min(max(sample.elapsedSeconds / maxElapsed, 0), 1))
            let yRatio = CGFloat(min(max(sample.mbps / Double(yMax), 0), 1))
            pts.append(CGPoint(
                x: plot.minX + xRatio * plot.width,
                y: plot.maxY - yRatio * plot.height
            ))
        }
        return pts
    }

    private func drawGrid(
        context: inout GraphicsContext,
        plot: CGRect,
        yMax: CGFloat,
        yStep: CGFloat,
        maxElapsed: Double
    ) {
        var tick: CGFloat = 0
        while tick <= yMax + 0.001 {
            let y = plot.maxY - tick / yMax * plot.height
            var gridLine = Path()
            gridLine.move(to: CGPoint(x: plot.minX, y: y))
            gridLine.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(gridLine, with: .color(.white.opacity(0.7)), lineWidth: 0.75)
            context.draw(
                tickLabel(String(Int(tick.rounded()))),
                at: CGPoint(x: plot.minX - 8, y: y),
                anchor: .trailing
            )
            tick += yStep
        }

        var axes = Path()
        axes.move(to: CGPoint(x: plot.minX, y: plot.minY))
        axes.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        axes.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        context.stroke(axes, with: .color(GlassPalette.secondary.opacity(0.34)), lineWidth: 0.8)

        context.draw(
            tickLabel("0 s"),
            at: CGPoint(x: plot.minX, y: plot.maxY + 6),
            anchor: .topLeading
        )
        context.draw(
            tickLabel("\(Int(maxElapsed.rounded())) s"),
            at: CGPoint(x: plot.maxX, y: plot.maxY + 6),
            anchor: .topTrailing
        )
    }

    private func tickLabel(_ value: String) -> Text {
        Text(verbatim: value).font(.system(size: 12)).foregroundColor(GlassPalette.secondary)
    }
}
