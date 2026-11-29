import Foundation

/// Formats single-node speed test and protocol comparison reports as clean, credential-free Markdown
/// for one-click clipboard copy.
enum MeasurementReportExporter {
    static func markdown(for report: NodeMeasurementReport) -> String {
        var lines: [String] = [
            "## 趣多多节点测速报告",
            "- 时间：\(SubscriptionDateFormat.string(from: report.startedAt))",
            "- 节点：\(report.nodeTag)（\(report.nodeProtocol.displayName)）",
            "- 模式：\(report.mode.displayName) · 测速端点：\(report.speedEndpointHost)"
        ]
        if report.totalPayloadBytes > 0 {
            lines.append("- 测速流量：\(MeasurementMath.formatMegabytes(report.totalPayloadBytes))")
        }
        if report.mode == .full {
            let dlText = report.download?.mbps != nil
                ? "\(MeasurementMath.formatMbps(report.download?.mbps)) Mbps\(report.download?.isShortEstimate == true ? "（短时估算）" : "")"
                : "—"
            let ulText = report.upload?.mbps != nil ? "\(MeasurementMath.formatMbps(report.upload?.mbps)) Mbps" : "—"
            let idleText = MeasurementMath.formatMs(report.idleLatency?.medianMs)
            let loadedBase = MeasurementMath.formatMs(report.loadedLatency?.medianMs)
            let loadedText = report.latencyDeltaBadgeText.map { "\(loadedBase)（\($0)）" } ?? loadedBase
            lines.append("- 下载：\(dlText) · 上传：\(ulText)")
            lines.append("- 空闲延迟：\(idleText) · 负载延迟：\(loadedText)")
        }
        if !report.siteResults.isEmpty {
            lines.append("")
            lines.append("| 网站 | 首字节 | 首页耗时 | 成功次数 | 状态 |")
            lines.append("| --- | --- | --- | --- | --- |")
            for site in report.siteResults {
                lines.append("| \(site.site.rawValue) | \(MeasurementMath.formatMs(site.medianFirstByteMs)) | \(MeasurementMath.formatMs(site.medianPageTimeMs)) | \(site.successFractionText) | \(site.statusSummaryText) |")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func markdown(for report: ProtocolComparisonReport) -> String {
        let rankable = report.results
            .filter(\.isRankableForSpeed)
            .sorted { ($0.download?.mbps ?? 0) > ($1.download?.mbps ?? 0) }
        var rankMap: [UUID: Int] = [:]
        for (idx, item) in rankable.enumerated() {
            rankMap[item.id] = idx + 1
        }

        var lines: [String] = [
            "## 趣多多协议对比报告",
            "- 时间：\(SubscriptionDateFormat.string(from: report.startedAt))",
            "- 模式：\(report.mode.displayName) · 测速端点：\(report.speedEndpointHost) · 共 \(report.results.count) 项",
            "",
            "| 排名/状态 | 节点 | 协议 | 下载 | 上传 | 空闲/负载延迟 | 网站通过 |",
            "| --- | --- | --- | --- | --- | --- | --- |"
        ]
        for item in report.results {
            let status: String
            if let r = rankMap[item.id] {
                status = "#\(r)"
            } else if item.wasCancelled {
                status = "已取消"
            } else if item.mode == .sitesOnly {
                status = "仅网站"
            } else if item.download?.isShortEstimate == true {
                status = "短时估算"
            } else {
                status = "未完成"
            }
            let dl = item.download?.mbps != nil ? "\(MeasurementMath.formatMbps(item.download?.mbps)) Mbps" : "—"
            let ul = item.upload?.mbps != nil ? "\(MeasurementMath.formatMbps(item.upload?.mbps)) Mbps" : "—"
            let lat = "\(MeasurementMath.formatMs(item.idleLatency?.medianMs, includeUnit: false)) / \(MeasurementMath.formatMs(item.loadedLatency?.medianMs, includeUnit: false)) ms"
            let sites = item.siteResults.isEmpty
                ? "—"
                : item.siteResults.map { "\($0.site.rawValue) \($0.successFractionText)" }.joined(separator: " · ")
            lines.append("| \(status) | \(item.nodeTag) | \(item.nodeProtocol.displayName) | \(dl) | \(ul) | \(lat) | \(sites) |")
        }
        return lines.joined(separator: "\n")
    }
}
