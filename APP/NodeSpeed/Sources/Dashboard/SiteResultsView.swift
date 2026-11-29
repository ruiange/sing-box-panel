import SwiftUI

struct SiteResultsView: View {
    private let results: [SiteMeasurementResult]
    private let title: String
    private let embedded: Bool
    private let trailingHeaderContent: AnyView?
    private let isTestBusy: Bool
    private let onTestSingleSite: ((SiteTarget) -> Void)?

    @State private var expandedSiteIDs: Set<String> = []

    init(
        results: [SiteMeasurementResult],
        title: String = "网站响应",
        embedded: Bool = false,
        trailingHeader: AnyView? = nil,
        isTestBusy: Bool = false,
        onTestSingleSite: ((SiteTarget) -> Void)? = nil
    ) {
        self.results = results
        self.title = title
        self.embedded = embedded
        self.trailingHeaderContent = trailingHeader
        self.isTestBusy = isTestBusy
        self.onTestSingleSite = onTestSingleSite
    }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                GlassPanel {
                    content
                        .padding(18)
                }
            }
        }
        .foregroundStyle(GlassPalette.ink)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !embedded {
                HStack(alignment: .center, spacing: 10) {
                    Label(title, systemImage: "square.3.layers.3d")
                        .font(.system(size: 21, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(headerStatusSummary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                    if let trailingHeaderContent {
                        trailingHeaderContent
                    }
                }
                .padding(.bottom, 6)
            }

            tableHeader

            if results.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 14))
                        .foregroundStyle(GlassPalette.secondary)
                    Text("暂未勾选测速网站，请点击右上角「测速网站」添加常用或自定义 HTTPS 网站。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(GlassPalette.secondary)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .center)
                .modifier(TableSurface(minHeight: 46, opacity: 0.28))
            } else {
                VStack(spacing: 4) {
                    ForEach(results) { result in
                        liveRowBlock(result)
                    }
                }
            }
        }
    }

    private var headerStatusSummary: String {
        let tested = results.filter { !$0.attempts.isEmpty }
        if tested.isEmpty {
            return "已选 \(results.count) 个测速网站 · 待测速"
        }
        let reachable = tested.filter { $0.homepageSuccessCount > 0 }.count
        return "已通 \(reachable)/\(tested.count) 站 · 点击任意行展开明细"
    }

    private var tableHeader: some View {
        HStack(spacing: 0) {
            Text("网站").frame(width: 175, alignment: .leading)
            Text("首字节").frame(width: 118, alignment: .leading)
            Text("首页耗时").frame(width: 112, alignment: .leading)
            Text("成功次数").frame(width: 100, alignment: .leading)
            Text("状态").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(GlassPalette.secondary)
        .modifier(TableSurface(minHeight: 36, opacity: 0.23))
    }

    private func liveRowBlock(_ result: SiteMeasurementResult) -> some View {
        let isExpanded = expandedSiteIDs.contains(result.site.id)
        let canExpand = !result.attempts.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    guard canExpand else { return }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isExpanded {
                            expandedSiteIDs.remove(result.site.id)
                        } else {
                            expandedSiteIDs.insert(result.site.id)
                        }
                    }
                } label: {
                    HStack(spacing: 0) {
                        HStack(spacing: 9) {
                            SiteMark(site: result.site).frame(width: 23, height: 23)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(result.site.displayName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if let host = URL(string: result.targetURL)?.host {
                                    Text(host)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(GlassPalette.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                        .frame(width: 175, alignment: .leading)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(MeasurementMath.formatMs(result.medianFirstByteMs))
                            if let slowest = result.slowestFirstByteMs,
                               let median = result.medianFirstByteMs,
                               result.completedAttempts.count >= 2,
                               slowest > median + 25 {
                                Text("最慢 \(MeasurementMath.formatMs(slowest))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                        }
                        .frame(width: 118, alignment: .leading)

                        Text(MeasurementMath.formatMs(result.medianPageTimeMs))
                            .frame(width: 112, alignment: .leading)

                        Text(result.attempts.isEmpty ? "0/\(result.plannedAttempts)" : result.successFractionText)
                            .foregroundStyle(result.attempts.isEmpty ? GlassPalette.secondary : GlassPalette.ink)
                            .frame(width: 100, alignment: .leading)

                        HStack(spacing: 7) {
                            Circle()
                                .fill(toneColor(result.statusTone))
                                .frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            Text(result.statusSummaryText)
                                .foregroundStyle(result.attempts.isEmpty ? GlassPalette.secondary : GlassPalette.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            if canExpand {
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(GlassPalette.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(canExpand ? "点击展开或收起 \(result.site.displayName) 的每次请求明细" : "\(result.site.displayName) · \(result.targetURL)")

                if let onTestSingleSite {
                    Button {
                        onTestSingleSite(result.site)
                    } label: {
                        Image(systemName: result.attempts.isEmpty ? "play.fill" : "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(GlassPalette.secondary)
                            .frame(width: 26, height: 26)
                            .background(.white.opacity(0.45), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.72), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .disabled(isTestBusy)
                    .opacity(isTestBusy ? 0.45 : 1)
                    .help("单独测试 \(result.site.displayName)（5 次 HTTPS 探测）")
                    .accessibilityLabel("单独测试 \(result.site.displayName)")
                }
            }
            .modifier(TableSurface(minHeight: 44, opacity: isExpanded ? 0.50 : 0.36))

            if isExpanded && canExpand {
                attemptsDetailPanel(result)
                    .padding(.top, 4)
                    .padding(.bottom, 4)
            }
        }
    }

    private func attemptsDetailPanel(_ result: SiteMeasurementResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("目标地址：\(result.targetURL)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(GlassPalette.secondary)
                Spacer()
                Text("共 \(result.attempts.count) 次请求（含 2 MB 正文上限保护）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(GlassPalette.secondary)
            }

            ForEach(result.attempts) { attempt in
                HStack(spacing: 10) {
                    Text("#\(attempt.attemptIndex)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .frame(width: 24, alignment: .leading)

                    Text("首字节 \(MeasurementMath.formatMs(attempt.firstByteMs))")
                        .frame(width: 100, alignment: .leading)

                    Text("首页 \(MeasurementMath.formatMs(attempt.totalPageMs))")
                        .frame(width: 92, alignment: .leading)

                    Text(statusCodeSummary(attempt))
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 96, alignment: .leading)

                    Text(hostOrRedirectSummary(attempt))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(attempt.receivedBytes > 0 ? MeasurementMath.formatMegabytes(Int64(attempt.receivedBytes)) : "—")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .frame(width: 66, alignment: .trailing)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(classificationColor(attempt.classification))
                            .frame(width: 7, height: 7)
                        Text(attempt.errorSummary ?? attempt.classification.rawValue)
                            .lineLimit(1)
                    }
                    .frame(width: 138, alignment: .leading)
                }
                .font(.system(size: 12.5))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(12)
        .background(.white.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.65), lineWidth: 0.8)
        )
    }

    private func statusCodeSummary(_ attempt: SiteAttemptRecord) -> String {
        switch (attempt.initialStatusCode, attempt.finalStatusCode) {
        case (let first?, let last?) where first != last:
            return "HTTP \(first)→\(last)"
        case (let first?, _):
            return "HTTP \(first)"
        case (_, let last?):
            return "HTTP \(last)"
        default:
            return "HTTP —"
        }
    }

    private func hostOrRedirectSummary(_ attempt: SiteAttemptRecord) -> String {
        if !attempt.redirectChain.isEmpty {
            return attempt.redirectChain.joined(separator: " → ")
        }
        return attempt.finalHost ?? "—"
    }

    private func toneColor(_ tone: SiteMeasurementResult.Tone) -> Color {
        switch tone {
        case .good: return GlassPalette.green
        case .warning: return .orange
        case .error: return .red
        case .neutral: return GlassPalette.secondary.opacity(0.45)
        }
    }

    private func classificationColor(_ cls: SiteAccessClassification) -> Color {
        if cls.isPositive { return GlassPalette.green }
        if cls.isWarning { return .orange }
        if cls == .cancelled { return GlassPalette.secondary }
        return .red
    }
}

private struct TableSurface: ViewModifier {
    let minHeight: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: 13, style: .continuous)
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(.white.opacity(opacity), in: outline)
            .overlay(outline.strokeBorder(.white.opacity(0.67)))
    }
}

struct SiteMark: View {
    let site: SiteTarget

    var body: some View {
        Group {
            switch site.id {
            case SiteTarget.google.id:
                Text(verbatim: "G")
                    .font(.system(size: 23, weight: .heavy))
                    .foregroundStyle(AngularGradient(
                        stops: [
                            .init(color: .blue, location: 0),
                            .init(color: .blue, location: 0.13),
                            .init(color: .green, location: 0.14),
                            .init(color: .green, location: 0.42),
                            .init(color: .yellow, location: 0.43),
                            .init(color: .yellow, location: 0.55),
                            .init(color: .red, location: 0.56),
                            .init(color: .red, location: 0.88),
                            .init(color: .blue, location: 0.89)
                        ], center: .center
                    ))
            case SiteTarget.chatGPT.id:
                Canvas { context, size in
                    let side = min(size.width, size.height)
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    context.scaleBy(x: side / 24, y: side / 24)
                    var petal = Path()
                    petal.move(to: CGPoint(x: -0.5, y: -3.9))
                    petal.addLine(to: CGPoint(x: 5.1, y: -7.1))
                    petal.addQuadCurve(to: CGPoint(x: 8.6, y: -1.2), control: CGPoint(x: 10.9, y: -6.2))
                    petal.addLine(to: CGPoint(x: 8.6, y: 2))
                    petal.addLine(to: CGPoint(x: 2.8, y: 5.1))
                    for _ in 0..<6 {
                        context.stroke(
                            petal,
                            with: .color(GlassPalette.ink),
                            style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                        )
                        context.rotate(by: .degrees(60))
                    }
                }
            case SiteTarget.claude.id:
                Canvas { context, size in
                    let side = min(size.width, size.height)
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    let lengths = [0.46, 0.36, 0.48, 0.42, 0.45, 0.37, 0.49, 0.40, 0.45, 0.39, 0.47, 0.41]
                    for length in lengths {
                        var ray = Path()
                        ray.move(to: .zero)
                        ray.addLine(to: CGPoint(x: side * CGFloat(length), y: 0))
                        context.stroke(
                            ray,
                            with: .color(Color(red: 0.95, green: 0.41, blue: 0.12)),
                            style: StrokeStyle(lineWidth: side * 0.075, lineCap: .round)
                        )
                        context.rotate(by: .degrees(30))
                    }
                }
            case SiteTarget.gemini.id:
                Image(systemName: "sparkle")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(LinearGradient(
                        colors: [Color(red: 0.25, green: 0.52, blue: 0.96), Color(red: 0.62, green: 0.35, blue: 0.95)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
            case SiteTarget.github.id:
                ZStack {
                    Circle().fill(Color(red: 0.12, green: 0.14, blue: 0.18))
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            case SiteTarget.youtube.id:
                ZStack {
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(Color(red: 0.92, green: 0.12, blue: 0.14))
                        .frame(width: 22, height: 16)
                    Image(systemName: "play.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            case SiteTarget.netflix.id:
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.10, green: 0.10, blue: 0.12))
                    Text(verbatim: "N")
                        .font(.system(size: 15, weight: .black, design: .rounded))
                        .foregroundStyle(Color(red: 0.90, green: 0.08, blue: 0.14))
                }
            case SiteTarget.xTwitter.id:
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.12))
                    Text(verbatim: "𝕏")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                }
            default:
                ZStack {
                    Circle()
                        .fill(LinearGradient(
                            colors: [Color(red: 0.24, green: 0.68, blue: 0.92), Color(red: 0.22, green: 0.80, blue: 0.44)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                    Image(systemName: "globe")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
