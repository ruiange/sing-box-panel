import AppKit
import SwiftUI

struct ComparisonView: View {
    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    var onOpenSubscriptions: () -> Void

    @State private var selectedNodeIDs: Set<String> = []
    @State private var runMode: SpeedTestRunMode = .full
    @State private var expandedReportIDs: Set<UUID> = []
    @State private var copiedComparisonReport = false
    @State private var showingSitePicker = false

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    private var supportedNodes: [SubscriptionNode] {
        subscriptionStore.supportedNodes
    }

    private var selectedNodes: [SubscriptionNode] {
        supportedNodes.filter { selectedNodeIDs.contains($0.id) }
    }

    private var displayedResults: [NodeMeasurementReport] {
        if speedTestController.isComparisonRunning {
            return speedTestController.currentComparisonResults
        }
        return speedTestController.lastComparisonReport?.results ?? []
    }

    private var speedRanksByID: [UUID: Int] {
        let rankable = displayedResults
            .filter(\.isRankableForSpeed)
            .sorted { ($0.download?.mbps ?? 0) > ($1.download?.mbps ?? 0) }
        var map: [UUID: Int] = [:]
        for (index, item) in rankable.enumerated() {
            map[item.id] = index + 1
        }
        return map
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let suspended = speedTestController.vpnSuspendedNotice {
                noticeBanner(
                    text: suspended,
                    symbol: "shield.slash.fill",
                    foreground: Color(red: 0.10, green: 0.34, blue: 0.62),
                    background: Color.blue.opacity(0.09),
                    border: Color.blue.opacity(0.24)
                )
            }

            if let warning = speedTestController.externalVPNWarning {
                noticeBanner(
                    text: warning,
                    symbol: "exclamationmark.shield.fill",
                    foreground: warningTextColor,
                    background: Color.orange.opacity(0.12),
                    border: Color.orange.opacity(0.30)
                )
            }

            if supportedNodes.isEmpty {
                emptySubscriptionPanel
            } else {
                selectionPanel
            }

            if speedTestController.isComparisonRunning {
                progressPanel
            }

            if !displayedResults.isEmpty {
                resultsPanel
            }
        }
        .foregroundStyle(GlassPalette.ink)
        .onAppear {
            syncDefaultSelection()
        }
        .onChange(of: subscriptionStore.supportedNodes.map(\.id)) { _ in
            syncDefaultSelection()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("协议对比")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(spacing: 9) {
                    Text("严格串行逐协议测试")
                    Text("·")
                    Text("测速端点 \(speedTestController.endpoint.host)")
                    if let last = speedTestController.lastComparisonReport, !speedTestController.isComparisonRunning {
                        Text("上次 \(SubscriptionDateFormat.string(from: last.startedAt))")
                            .font(.caption)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.45), in: Capsule())
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.leading, 18)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 4)
    }

    private var emptySubscriptionPanel: some View {
        GlassPanel {
            VStack(spacing: 14) {
                Image(systemName: "square.2.layers.3d")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(GlassPalette.green)
                Text(subscriptionStore.hasSubscription
                     ? "当前订阅没有 Darwin sing-box 支持的协议节点，无法发起协议对比。"
                     : "请先在「订阅管理」导入设备订阅，即可在这里对同一台 VPS 上的多协议串行对比测速。")
                    .font(.system(size: 14.5))
                    .foregroundStyle(GlassPalette.secondary)
                    .multilineTextAlignment(.center)
                Button(action: onOpenSubscriptions) {
                    Text("前往订阅管理")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(.white.opacity(0.65), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.88), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
    }

    private var selectionPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Label("选择待对比协议（已选 \(selectedNodes.count)/\(supportedNodes.count)）", systemImage: "checklist")
                        .font(.system(size: 18, weight: .semibold))

                    Spacer(minLength: 8)

                    quickSelectButton("常用 3 协议") {
                        selectedNodeIDs = Set(supportedNodes.prefix(3).map(\.id))
                    }
                    quickSelectButton("全选") {
                        selectedNodeIDs = Set(supportedNodes.map(\.id))
                    }
                    quickSelectButton("清空") {
                        selectedNodeIDs = []
                    }

                    Button {
                        showingSitePicker.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("测速网站（\(settingsStore.enabledSiteTargets.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(GlassPalette.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.58), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)
                    .disabled(speedTestController.isRunning)
                    .popover(isPresented: $showingSitePicker, arrowEdge: .bottom) {
                        SiteTargetPickerPopover(settingsStore: settingsStore) {
                            showingSitePicker = false
                        }
                    }
                }

                let columns = [GridItem(.adaptive(minimum: 225, maximum: 320), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(supportedNodes) { node in
                        nodeToggleTile(node)
                    }
                }

                Divider().opacity(0.35)

                HStack(alignment: .center, spacing: 14) {
                    HStack(spacing: 6) {
                        ForEach(SpeedTestRunMode.allCases) { mode in
                            let selected = runMode == mode
                            Button {
                                runMode = mode
                            } label: {
                                Text(mode.displayName)
                                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? GlassPalette.ink : GlassPalette.secondary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(
                                        (selected ? Color.white.opacity(0.76) : Color.white.opacity(0.28)),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            selected ? GlassPalette.green.opacity(0.55) : Color.white.opacity(0.7),
                                            lineWidth: selected ? 1.2 : 0.8
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(speedTestController.isRunning)
                        }
                    }

                    budgetNoticeText
                        .frame(maxWidth: .infinity, alignment: .leading)

                    comparisonActionButton
                }
            }
            .padding(18)
        }
    }

    private func nodeToggleTile(_ node: SubscriptionNode) -> some View {
        let isSelected = selectedNodeIDs.contains(node.id)
        let isActiveNow = speedTestController.isComparisonRunning && speedTestController.currentComparisonNodeTag == node.tag

        return Button {
            guard !speedTestController.isRunning else { return }
            if isSelected {
                selectedNodeIDs.remove(node.id)
            } else {
                selectedNodeIDs.insert(node.id)
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary.opacity(0.45))

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.tag)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(node.protocolKind.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(successTextColor)
                        if let ep = node.endpointSummary {
                            Text("·")
                                .foregroundStyle(GlassPalette.secondary.opacity(0.5))
                            Text(ep)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 2)

                if isActiveNow {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isSelected ? Color.white.opacity(0.62) : Color.white.opacity(0.28)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isActiveNow ? GlassPalette.green : (isSelected ? GlassPalette.green.opacity(0.48) : Color.white.opacity(0.65)),
                        lineWidth: isActiveNow ? 1.5 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(speedTestController.isRunning)
    }

    private var budgetNoticeText: some View {
        let count = selectedNodes.count
        let maxMB = count * speedTestController.budget.maxRoundTripMB
        let text: String
        if count == 0 {
            text = "请至少勾选 1 个协议开始对比。"
        } else if runMode == .full {
            text = "流量预算提醒：本轮共 \(count) 个协议，单协议双向 ≤\(speedTestController.budget.maxRoundTripMB) MB，总流量上限约 \(maxMB) MB。"
        } else {
            text = "「只测网站」模式跳过带宽测速，仅串行测试 \(count) 个协议访问已勾选的 \(settingsStore.enabledSiteTargets.count) 个常用网站的响应表现。"
        }
        return HStack(spacing: 6) {
            Image(systemName: runMode == .full ? "gauge.with.dots.needle.67percent" : "globe")
                .font(.system(size: 12.5))
                .foregroundStyle(runMode == .full ? warningTextColor : successTextColor)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(runMode == .full ? warningTextColor : GlassPalette.secondary)
                .lineLimit(2)
        }
    }

    private var comparisonActionButton: some View {
        let running = speedTestController.isRunning
        let disabled = !running && selectedNodes.isEmpty

        return Button {
            if running {
                speedTestController.cancelCurrentRun()
            } else {
                expandedReportIDs = []
                speedTestController.startComparison(
                    nodes: selectedNodes,
                    mode: runMode,
                    siteTargets: settingsStore.enabledSiteTargets,
                    vpnController: vpnController,
                    restoreNode: subscriptionStore.selectedNode,
                    panelHost: subscriptionStore.activeSubscription?.source.host
                )
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: running ? "stop.fill" : "play.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(running ? "停止测速" : "开始串行对比（\(selectedNodes.count)）")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .padding(.horizontal, 20)
            .frame(height: 42)
            .foregroundStyle(running ? errorTextColor : GlassPalette.ink)
            .background {
                if running {
                    Capsule().fill(Color.red.opacity(0.16))
                } else {
                    Capsule().fill(LinearGradient(
                        colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                }
            }
            .overlay(
                Capsule().strokeBorder(
                    running ? Color.red.opacity(0.32) : Color.white.opacity(0.82),
                    lineWidth: 1
                )
            )
            .opacity(disabled ? 0.52 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var progressPanel: some View {
        GlassPanel(cornerRadius: 16) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text(speedTestController.comparisonProgressText ?? "正在执行协议对比…")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(speedTestController.phase.statusText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(GlassPalette.secondary)
                }
                Spacer(minLength: 8)
                Text("已完成 \(speedTestController.currentComparisonResults.count)/\(max(selectedNodes.count, speedTestController.currentComparisonResults.count))")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(successTextColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(GlassPalette.green.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var resultsPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center) {
                    Label("对比结果（\(displayedResults.count) 项）", systemImage: "chart.bar.doc.horizontal")
                        .font(.system(size: 20, weight: .semibold))
                    Spacer(minLength: 8)
                    Text("仅完整达标下载参与速度排名 · 点击行展开网站明细")
                        .font(.system(size: 12))
                        .foregroundStyle(GlassPalette.secondary)
                    if let lastReport = speedTestController.lastComparisonReport, !speedTestController.isComparisonRunning {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(MeasurementReportExporter.markdown(for: lastReport), forType: .string)
                            copiedComparisonReport = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedComparisonReport = false
                            }
                        } label: {
                            Label(copiedComparisonReport ? "已复制" : "复制对比报告", systemImage: copiedComparisonReport ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(copiedComparisonReport ? successTextColor : GlassPalette.ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.white.opacity(0.55), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 0.9))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 4)

                HStack(spacing: 0) {
                    Text("状态/排名").frame(width: 96, alignment: .leading)
                    Text("协议与节点").frame(width: 215, alignment: .leading)
                    Text("下载").frame(width: 96, alignment: .leading)
                    Text("上传").frame(width: 82, alignment: .leading)
                    Text("空闲 / 负载延迟").frame(width: 155, alignment: .leading)
                    Text("网站响应摘要").frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.65)))

                ForEach(displayedResults) { report in
                    comparisonRowBlock(report)
                }
            }
            .padding(18)
        }
    }

    private func comparisonRowBlock(_ report: NodeMeasurementReport) -> some View {
        let isExpanded = expandedReportIDs.contains(report.id)
        let rank = speedRanksByID[report.id]

        return VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedReportIDs.remove(report.id)
                    } else {
                        expandedReportIDs.insert(report.id)
                    }
                }
            } label: {
                HStack(spacing: 0) {
                    statusOrRankBadge(report: report, rank: rank)
                        .frame(width: 96, alignment: .leading)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(report.nodeTag)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(report.nodeProtocol.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                    .frame(width: 215, alignment: .leading)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(report.download?.mbps != nil ? "\(MeasurementMath.formatMbps(report.download?.mbps)) Mbps" : "—")
                            .font(.system(size: 14, weight: .semibold))
                        if let bytes = report.download?.payloadBytes, bytes > 0 {
                            Text(MeasurementMath.formatMegabytes(bytes))
                                .font(.system(size: 10.5))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                    }
                    .frame(width: 96, alignment: .leading)

                    Text(report.upload?.mbps != nil ? "\(MeasurementMath.formatMbps(report.upload?.mbps)) Mbps" : "—")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 82, alignment: .leading)

                    HStack(spacing: 5) {
                        Text("\(MeasurementMath.formatMs(report.idleLatency?.medianMs, includeUnit: false)) / \(MeasurementMath.formatMs(report.loadedLatency?.medianMs, includeUnit: false)) ms")
                            .font(.system(size: 13.5, weight: .medium))
                        if let badge = report.latencyDeltaBadgeText {
                            Text(badge)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(warningTextColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.22), in: Capsule())
                        }
                    }
                    .frame(width: 155, alignment: .leading)

                    HStack(spacing: 6) {
                        let shownResults = Array(report.siteResults.prefix(3))
                        if shownResults.isEmpty {
                            Text("—")
                                .font(.system(size: 12))
                                .foregroundStyle(GlassPalette.secondary)
                        } else {
                            ForEach(shownResults) { siteResult in
                                siteMiniChip(target: siteResult.site, result: siteResult)
                            }
                            if report.siteResults.count > 3 {
                                let extraPass = report.siteResults.dropFirst(3).filter { $0.homepageSuccessCount > 0 }.count
                                let extraTotal = report.siteResults.count - 3
                                Text("+\(extraTotal) 站（\(extraPass)/\(extraTotal)通）")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(GlassPalette.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.white.opacity(0.40), in: Capsule())
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .monospacedDigit()
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.white.opacity(isExpanded ? 0.50 : 0.36), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.68)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let matchedNode = supportedNodes.first(where: { $0.tag == report.nodeTag }) {
                        let isAlreadySelected = subscriptionStore.selectedNodeID == matchedNode.id
                        HStack {
                            Text("节点出口：\(matchedNode.endpointSummary ?? matchedNode.tag)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                            Spacer()
                            Button {
                                subscriptionStore.selectNode(matchedNode.id)
                            } label: {
                                Label(isAlreadySelected ? "已是当前 VPN 节点" : "设为当前 VPN 节点", systemImage: isAlreadySelected ? "checkmark.circle.fill" : "shield.lefthalf.filled")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(isAlreadySelected ? successTextColor : GlassPalette.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(
                                        (isAlreadySelected ? GlassPalette.green.opacity(0.16) : Color.white.opacity(0.62)),
                                        in: Capsule()
                                    )
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.86), lineWidth: 0.9))
                            }
                            .buttonStyle(.plain)
                            .disabled(isAlreadySelected)
                        }
                    }

                    if let failure = report.failureMessage {
                        Text("异常说明：\(failure)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(errorTextColor)
                    } else if let dlReason = report.download?.status.failureReason {
                        Text("下载异常：\(dlReason)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(warningTextColor)
                    }
                    if let ulReason = report.upload?.status.failureReason {
                        Text("上传异常：\(ulReason)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(warningTextColor)
                    }

                    if !report.siteResults.isEmpty {
                        SiteResultsView(results: report.siteResults, embedded: true)
                    } else {
                        Text("该协议未能完成网站响应检测。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(GlassPalette.secondary)
                    }
                }
                .padding(12)
                .background(.white.opacity(0.24), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.6)))
            }
        }
    }

    @ViewBuilder
    private func statusOrRankBadge(report: NodeMeasurementReport, rank: Int?) -> some View {
        if let rank {
            Text("#\(rank)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(successTextColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(GlassPalette.green.opacity(rank == 1 ? 0.24 : 0.14), in: Capsule())
        } else if report.wasCancelled {
            pillBadge("已取消", foreground: GlassPalette.secondary, bg: Color.white.opacity(0.55))
        } else if report.mode == .sitesOnly {
            pillBadge("仅测网站", foreground: Color(red: 0.10, green: 0.34, blue: 0.62), bg: Color.blue.opacity(0.12))
        } else if report.download?.isShortEstimate == true {
            pillBadge("短时估算", foreground: warningTextColor, bg: Color.orange.opacity(0.22))
        } else if report.failureMessage != nil || report.download?.mbps == nil {
            pillBadge("未完成", foreground: errorTextColor, bg: Color.red.opacity(0.14))
        } else {
            pillBadge("部分异常", foreground: warningTextColor, bg: Color.orange.opacity(0.22))
        }
    }

    private func pillBadge(_ text: String, foreground: Color, bg: Color) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg, in: Capsule())
    }

    private func siteMiniChip(target: SiteTarget, result: SiteMeasurementResult?) -> some View {
        let shortName = target.shortLabel

        let dotColor: Color
        let label: String
        if let result {
            switch result.statusTone {
            case .good: dotColor = GlassPalette.green
            case .warning: dotColor = .orange
            case .error: dotColor = .red
            case .neutral: dotColor = GlassPalette.secondary.opacity(0.4)
            }
            label = "\(shortName) \(result.homepageSuccessCount)/\(max(result.completedAttempts.count, result.plannedAttempts))"
        } else {
            dotColor = GlassPalette.secondary.opacity(0.35)
            label = "\(shortName) —"
        }

        return HStack(spacing: 4) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.white.opacity(0.45), in: Capsule())
        .help(result.map { "\(target.rawValue)：\($0.statusSummaryText)（\($0.successFractionText)）" } ?? "\(target.rawValue)：未测")
    }

    private func quickSelectButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(GlassPalette.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.white.opacity(0.5), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.78), lineWidth: 0.9))
            .disabled(speedTestController.isRunning)
    }

    private func noticeBanner(
        text: String,
        symbol: String,
        foreground: Color,
        background: Color,
        border: Color
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(foreground)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(border, lineWidth: 1))
    }

    private func syncDefaultSelection() {
        let validIDs = Set(supportedNodes.map(\.id))
        selectedNodeIDs = selectedNodeIDs.intersection(validIDs)
        if selectedNodeIDs.isEmpty && !supportedNodes.isEmpty {
            selectedNodeIDs = Set(supportedNodes.prefix(3).map(\.id))
        }
    }
}
