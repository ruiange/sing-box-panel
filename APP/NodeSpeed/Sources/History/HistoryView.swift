import AppKit
import SwiftUI

struct HistoryView: View {
    @ObservedObject var speedTestController: SpeedTestController
    var onInspectSingleReport: ((NodeMeasurementReport) -> Void)? = nil

    @State private var expandedIDs: Set<UUID> = []
    @State private var showingClearAlert = false
    @State private var copiedRecordID: UUID?

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if speedTestController.history.isEmpty {
                emptyState
            } else {
                VStack(spacing: 12) {
                    ForEach(speedTestController.history) { record in
                        historyCard(record)
                    }
                }
            }
        }
        .foregroundStyle(GlassPalette.ink)
        .alert("确认清空历史记录？", isPresented: $showingClearAlert) {
            Button("取消", role: .cancel) {}
            Button("清空全部", role: .destructive) {
                expandedIDs = []
                speedTestController.clearHistory()
            }
        } message: {
            Text("将删除本地保存的 \(speedTestController.history.count) 条测速与协议对比记录，不影响已保存的设备订阅和 VPN 配置。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("历史记录")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text("本地保留最近 \(FileMeasurementHistoryStore.maxRecords) 次测速与协议对比汇总 · 不保存订阅凭据与网页正文")
                    .font(.system(size: 14))
                    .foregroundStyle(GlassPalette.secondary)
                    .padding(.leading, 18)
            }

            Spacer(minLength: 8)

            Button {
                showingClearAlert = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                        .font(.system(size: 13.5, weight: .medium))
                    Text("清空历史")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(speedTestController.history.isEmpty ? GlassPalette.secondary : errorTextColor)
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(.white.opacity(0.42), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 1))
                .opacity(speedTestController.history.isEmpty ? 0.55 : 1)
            }
            .buttonStyle(.plain)
            .disabled(speedTestController.history.isEmpty)
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 4)
    }

    private var emptyState: some View {
        GlassPanel {
            VStack(spacing: 14) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(GlassPalette.green)
                Text("暂无测速历史记录")
                    .font(.system(size: 17, weight: .semibold))
                Text("在「节点测速」或「协议对比」完成一次测试后，结果将自动保存在这里，方便跨时间对比同一节点的表现。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(GlassPalette.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .padding(36)
            .frame(maxWidth: .infinity)
        }
    }

    private func historyCard(_ record: HistoryRecord) -> some View {
        let isExpanded = expandedIDs.contains(record.id)

        return GlassPanel(cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if isExpanded {
                                expandedIDs.remove(record.id)
                            } else {
                                expandedIDs.insert(record.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: recordSymbol(record))
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(GlassPalette.green)
                                .frame(width: 34, height: 34)
                                .background(.white.opacity(0.62), in: Circle())

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(record.title)
                                        .font(.system(size: 16, weight: .semibold))
                                        .lineLimit(1)
                                    recordTypeBadge(record)
                                    if recordWasCancelled(record) {
                                        Text("已取消")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(warningTextColor)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.orange.opacity(0.20), in: Capsule())
                                    }
                                }
                                Text(recordSubtitle(record))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(GlassPalette.secondary)
                            }

                            Spacer(minLength: 8)

                            recordQuickMetrics(record)

                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(GlassPalette.secondary)
                                .padding(.leading, 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        let text: String
                        switch record {
                        case .single(let report):
                            text = MeasurementReportExporter.markdown(for: report)
                        case .comparison(let report):
                            text = MeasurementReportExporter.markdown(for: report)
                        }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copiedRecordID = record.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                            if copiedRecordID == record.id {
                                copiedRecordID = nil
                            }
                        }
                    } label: {
                        Image(systemName: copiedRecordID == record.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12.5))
                            .foregroundStyle(copiedRecordID == record.id ? successTextColor : GlassPalette.secondary)
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.4), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("复制 Markdown 摘要到剪贴板")

                    if case .single(let report) = record, let onInspectSingleReport {
                        Button {
                            onInspectSingleReport(report)
                        } label: {
                            Text("在测速页查看")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(successTextColor)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(GlassPalette.green.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(speedTestController.isRunning)
                        .help("在「节点测速」页查看本次测速曲线与完整网站明细")
                    }

                    Button {
                        expandedIDs.remove(record.id)
                        speedTestController.deleteHistoryRecord(id: record.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(GlassPalette.secondary)
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.4), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("删除这条记录")
                }

                if isExpanded {
                    Divider().opacity(0.35)
                    switch record {
                    case .single(let report):
                        singleDetailView(report)
                    case .comparison(let report):
                        comparisonDetailView(report)
                    }
                }
            }
            .padding(16)
        }
    }

    private func singleDetailView(_ report: NodeMeasurementReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                compactMetricBox(
                    title: report.download?.isShortEstimate == true ? "下载速度（短时估算）" : "下载速度",
                    value: report.download?.mbps != nil ? "\(MeasurementMath.formatMbps(report.download?.mbps)) Mbps" : "—"
                )
                compactMetricBox(
                    title: "上传速度",
                    value: report.upload?.mbps != nil ? "\(MeasurementMath.formatMbps(report.upload?.mbps)) Mbps" : "—"
                )
                compactMetricBox(
                    title: "空闲延迟",
                    value: MeasurementMath.formatMs(report.idleLatency?.medianMs)
                )
                compactMetricBox(
                    title: "下载负载延迟",
                    value: {
                        let base = MeasurementMath.formatMs(report.loadedLatency?.medianMs)
                        if let delta = report.latencyDeltaBadgeText {
                            return "\(base)（\(delta)）"
                        }
                        return base
                    }()
                )
            }

            if let failure = report.failureMessage {
                Text("异常说明：\(failure)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(errorTextColor)
            }

            if !report.siteResults.isEmpty {
                SiteResultsView(results: report.siteResults, embedded: true)
            }
        }
    }

    private func comparisonDetailView(_ report: ProtocolComparisonReport) -> some View {
        let rankable = report.results
            .filter(\.isRankableForSpeed)
            .sorted { ($0.download?.mbps ?? 0) > ($1.download?.mbps ?? 0) }
        var rankMap: [UUID: Int] = [:]
        for (idx, item) in rankable.enumerated() {
            rankMap[item.id] = idx + 1
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("排名").frame(width: 68, alignment: .leading)
                Text("协议与节点").frame(width: 220, alignment: .leading)
                Text("下载").frame(width: 96, alignment: .leading)
                Text("上传").frame(width: 86, alignment: .leading)
                Text("空闲 / 负载延迟").frame(width: 155, alignment: .leading)
                Text("网站通过数").frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(GlassPalette.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ForEach(report.results) { item in
                HStack(spacing: 0) {
                    Text(rankLabel(for: item, rank: rankMap[item.id]))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(rankMap[item.id] != nil ? successTextColor : GlassPalette.secondary)
                        .frame(width: 68, alignment: .leading)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.nodeTag)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.nodeProtocol.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                    .frame(width: 220, alignment: .leading)

                    Text(item.download?.mbps != nil ? "\(MeasurementMath.formatMbps(item.download?.mbps)) Mbps" : "—")
                        .frame(width: 96, alignment: .leading)
                    Text(item.upload?.mbps != nil ? "\(MeasurementMath.formatMbps(item.upload?.mbps)) Mbps" : "—")
                        .frame(width: 86, alignment: .leading)
                    Text("\(MeasurementMath.formatMs(item.idleLatency?.medianMs, includeUnit: false)) / \(MeasurementMath.formatMs(item.loadedLatency?.medianMs, includeUnit: false)) ms")
                        .frame(width: 155, alignment: .leading)

                    Text(siteSummaryLine(item.siteResults))
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func compactMetricBox(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.42), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func recordSymbol(_ record: HistoryRecord) -> String {
        switch record {
        case .single: return "speedometer"
        case .comparison: return "square.2.layers.3d"
        }
    }

    @ViewBuilder
    private func recordTypeBadge(_ record: HistoryRecord) -> some View {
        switch record {
        case .single(let report):
            Text(report.nodeProtocol.badgeTitle)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(successTextColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(GlassPalette.green.opacity(0.14), in: Capsule())
        case .comparison:
            Text("协议对比")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color(red: 0.10, green: 0.34, blue: 0.62))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.12), in: Capsule())
        }
    }

    private func recordWasCancelled(_ record: HistoryRecord) -> Bool {
        switch record {
        case .single(let r): return r.wasCancelled
        case .comparison(let r): return r.wasCancelled
        }
    }

    private func recordSubtitle(_ record: HistoryRecord) -> String {
        let time = SubscriptionDateFormat.string(from: record.startedAt)
        switch record {
        case .single(let report):
            var parts = [time, "端点 \(report.speedEndpointHost)"]
            if report.totalPayloadBytes > 0 {
                parts.append("流量 \(MeasurementMath.formatMegabytes(report.totalPayloadBytes))")
            }
            return parts.joined(separator: " · ")
        case .comparison(let report):
            let totalBytes = report.results.reduce(Int64(0)) { $0 + $1.totalPayloadBytes }
            var parts = [time, "端点 \(report.speedEndpointHost)", "\(report.results.count) 个协议"]
            if totalBytes > 0 {
                parts.append("总流量 \(MeasurementMath.formatMegabytes(totalBytes))")
            }
            return parts.joined(separator: " · ")
        }
    }

    @ViewBuilder
    private func recordQuickMetrics(_ record: HistoryRecord) -> some View {
        switch record {
        case .single(let report):
            HStack(spacing: 10) {
                if let dl = report.download?.mbps {
                    metricPill("↓ \(MeasurementMath.formatMbps(dl)) Mbps")
                }
                if let ul = report.upload?.mbps {
                    metricPill("↑ \(MeasurementMath.formatMbps(ul)) Mbps")
                }
                if let idle = report.idleLatency?.medianMs {
                    metricPill("\(MeasurementMath.formatMs(idle))")
                }
            }
        case .comparison(let report):
            if let best = report.results
                .filter(\.isRankableForSpeed)
                .max(by: { ($0.download?.mbps ?? 0) < ($1.download?.mbps ?? 0) }),
               let bestMbps = best.download?.mbps {
                metricPill("最快 \(best.nodeProtocol.badgeTitle) · \(MeasurementMath.formatMbps(bestMbps)) Mbps")
            } else {
                metricPill("共 \(report.results.count) 项")
            }
        }
    }

    private func metricPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold))
            .monospacedDigit()
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.white.opacity(0.55), in: Capsule())
    }

    private func rankLabel(for report: NodeMeasurementReport, rank: Int?) -> String {
        if let rank { return "#\(rank)" }
        if report.wasCancelled { return "已取消" }
        if report.mode == .sitesOnly { return "仅网站" }
        if report.download?.isShortEstimate == true { return "短时" }
        return "未完成"
    }

    private func siteSummaryLine(_ results: [SiteMeasurementResult]) -> String {
        guard !results.isEmpty else { return "—" }
        return results.map { "\($0.site.rawValue) \($0.successFractionText)" }.joined(separator: " · ")
    }
}
