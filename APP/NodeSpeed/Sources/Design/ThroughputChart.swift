import SwiftUI

struct ThroughputChart: View {
    // Evenly spaced samples from the reference artwork, covering 0–10 seconds.
    private static let previewSpeeds: [CGFloat] = [
        0.0, 1.6, 3.8, 6.5, 8.5, 9.2, 10.5, 10.9, 11.5, 11.8,
        12.2, 11.8, 11.5, 12.1, 12.6, 12.4, 11.9, 12.1, 12.5, 12.4,
        12.6, 12.1, 11.9, 12.0, 12.6, 12.4, 11.7, 11.5, 12.1, 12.5,
        12.2, 12.0, 12.4, 12.2, 12.0, 12.2, 12.6, 12.4, 12.0, 11.9,
        12.2, 12.3, 12.1
    ]

    var samples: [ThroughputSample] = []
    var isPreview: Bool = true
    var isRunning: Bool = false
    var mode: SpeedTestRunMode = .full

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Mbps")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(GlassPalette.secondary)
                    Spacer(minLength: 4)
                    if !isPreview && !samples.isEmpty, let peak = samples.map(\.mbps).max() {
                        Text(String(format: "峰值 %.1f Mbps", peak))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundColor(GlassPalette.secondary)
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

                    if !isPreview && samples.isEmpty {
                        Text(emptyHintText)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.52), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.8), lineWidth: 0.8))
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPreview ? "下载速度示例曲线" : "实时下载速度曲线")
        .accessibilityValue(accessibilitySummary)
        .help(isPreview ? "示例下载曲线，横轴为秒，纵轴为 Mbps" : "实时下载吞吐曲线，横轴为秒，纵轴为 Mbps")
    }

    private var emptyHintText: String {
        if mode == .sitesOnly {
            return "当前为「只测网站」模式，不进行下载带宽测速"
        }
        return isRunning ? "正在等待下载速度采样…" : "本次测速未采集到下载速度样本"
    }

    private var accessibilitySummary: String {
        if isPreview {
            return "十秒内从零升至约十二兆比特每秒"
        }
        guard let last = samples.last else { return emptyHintText }
        return String(format: "当前 %.1f Mbps，共 %d 个采样点", last.mbps, samples.count)
    }

    private func resolvedYScale() -> (max: CGFloat, step: CGFloat) {
        if isPreview {
            return (16, 2)
        }
        let peak = samples.map(\.mbps).max() ?? 0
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
        if isPreview {
            return 10.0
        }
        let maxSampleTime = samples.map(\.elapsedSeconds).max() ?? 0
        return max(10.0, ceil(maxSampleTime))
    }

    private func resolvedPoints(plot: CGRect, yMax: CGFloat, maxElapsed: Double) -> [CGPoint] {
        if isPreview {
            let speeds = Self.previewSpeeds
            return speeds.enumerated().map { index, speed in
                CGPoint(
                    x: plot.minX + CGFloat(index) / CGFloat(speeds.count - 1) * plot.width,
                    y: plot.maxY - min(speed, yMax) / yMax * plot.height
                )
            }
        }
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
