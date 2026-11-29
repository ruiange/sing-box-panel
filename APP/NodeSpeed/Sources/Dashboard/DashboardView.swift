import AppKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    var sample = DashboardSamples.design
    var onOpenSubscriptions: () -> Void = {}

    @State private var showingNodePicker = false
    @State private var showingSitePicker = false
    @State private var copiedReport = false

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if subscriptionStore.hasSubscription,
               let outcome = subscriptionStore.lastRefreshOutcome,
               outcome.status == .failed {
                refreshFailureStrip(outcome)
            }

            if let suspended = speedTestController.vpnSuspendedNotice {
                noticeStrip(
                    text: suspended,
                    symbol: "shield.slash.fill",
                    foreground: Color(red: 0.10, green: 0.34, blue: 0.62),
                    background: Color.blue.opacity(0.09),
                    border: Color.blue.opacity(0.24)
                )
            }

            if let warning = speedTestController.externalVPNWarning {
                noticeStrip(
                    text: warning,
                    symbol: "exclamationmark.shield.fill",
                    foreground: warningTextColor,
                    background: Color.orange.opacity(0.12),
                    border: Color.orange.opacity(0.30)
                )
            }

            if let statusAlert = measurementStatusAlert {
                noticeStrip(
                    text: statusAlert.text,
                    symbol: statusAlert.symbol,
                    foreground: statusAlert.isError ? errorTextColor : warningTextColor,
                    background: statusAlert.isError ? Color.red.opacity(0.09) : Color.orange.opacity(0.11),
                    border: statusAlert.isError ? Color.red.opacity(0.24) : Color.orange.opacity(0.28)
                )
            }

            GeometryReader { bounds in
                HStack(spacing: 16) {
                    downloadCard
                        .frame(width: max(280, (bounds.size.width - 16) * 0.37))
                    if speedTestController.hasLiveSessionData {
                        ThroughputChart(
                            samples: speedTestController.liveThroughputSamples,
                            isPreview: false,
                            isRunning: speedTestController.isRunning && !speedTestController.isComparisonRunning,
                            mode: speedTestController.activeMode
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ThroughputChart()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(height: 238)

            HStack(spacing: 14) {
                SummaryMetric(
                    label: "上传速度",
                    symbol: "arrow.up",
                    number: displayedUploadMbps,
                    unit: "Mbps",
                    tint: GlassPalette.green
                )
                SummaryMetric(
                    label: "空闲延迟",
                    symbol: "hourglass",
                    number: displayedIdleLatency,
                    unit: "ms",
                    tint: Color(red: 0.32, green: 0.54, blue: 0.87)
                )
                SummaryMetric(
                    label: "下载负载延迟",
                    symbol: "bolt",
                    number: displayedLoadedLatency,
                    unit: "ms",
                    tint: .orange,
                    difference: displayedLatencyDelta
                )
            }

            if speedTestController.hasLiveSessionData {
                SiteResultsView(
                    results: speedTestController.liveSiteResults,
                    trailingHeader: AnyView(siteConfigButton)
                )
            } else {
                SiteResultsView(
                    sites: sample.sites,
                    trailingHeader: AnyView(siteConfigButton)
                )
            }
        }
        .foregroundStyle(GlassPalette.ink)
    }

    private var siteConfigButton: some View {
        Button {
            showingSitePicker.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                    .font(.system(size: 12, weight: .semibold))
                Text("测速网站（\(settingsStore.enabledSiteTargets.count)）")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(GlassPalette.ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(.white.opacity(0.55), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.9))
        }
        .buttonStyle(.plain)
        .disabled(speedTestController.isRunning)
        .help("勾选常用测速网站（Google / ChatGPT / Claude / Gemini / GitHub / YouTube / Netflix / X）或添加自定义 HTTPS 网站")
        .popover(isPresented: $showingSitePicker, arrowEdge: .bottom) {
            SiteTargetPickerPopover(settingsStore: settingsStore) {
                showingSitePicker = false
            }
        }
    }

    private var isLive: Bool {
        speedTestController.hasLiveSessionData
    }

    private var displayedDownloadMbps: String {
        guard isLive else { return sample.downloadMbps }
        return MeasurementMath.formatMbps(speedTestController.liveDownloadMbps, decimals: 1)
    }

    private var displayedUploadMbps: String {
        guard isLive else { return sample.uploadMbps }
        return MeasurementMath.formatMbps(speedTestController.liveUploadMbps, decimals: 1)
    }

    private var displayedIdleLatency: String {
        guard isLive else { return sample.idleLatency }
        return MeasurementMath.formatMs(speedTestController.liveIdleLatency?.medianMs, includeUnit: false)
    }

    private var displayedLoadedLatency: String {
        guard isLive else { return sample.loadedLatency }
        return MeasurementMath.formatMs(speedTestController.liveLoadedLatency?.medianMs, includeUnit: false)
    }

    private var displayedLatencyDelta: String? {
        guard isLive else { return sample.latencyIncrease }
        return speedTestController.liveLatencyDeltaBadge
    }

    private var isShortDownloadEstimate: Bool {
        isLive && (speedTestController.lastSingleReport?.download?.isShortEstimate == true)
    }

    private var measurementStatusAlert: (text: String, symbol: String, isError: Bool)? {
        guard !speedTestController.isComparisonRunning else { return nil }
        switch speedTestController.phase {
        case .failed(let message):
            return (message, "xmark.octagon.fill", true)
        case .cancelled:
            return ("本次测速已取消，已保留已完成的阶段结果。", "stop.circle.fill", false)
        case .completed:
            if let report = speedTestController.lastSingleReport {
                if let dlReason = report.download?.status.failureReason {
                    return ("下载阶段部分异常：\(dlReason)", "exclamationmark.triangle.fill", false)
                }
                if let ulReason = report.upload?.status.failureReason {
                    return ("上传阶段部分异常：\(ulReason)", "exclamationmark.triangle.fill", false)
                }
            }
            return nil
        default:
            return nil
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("节点测速")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(spacing: 9) {
                    Text("测速端点")
                    Text(speedTestController.endpoint.host)
                    if !isLive {
                        Text("示例数据")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(GlassPalette.secondary.opacity(0.3)))
                    } else if speedTestController.isRunning && !speedTestController.isComparisonRunning {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(speedTestController.phase.statusText)
                                .font(.caption)
                                .foregroundStyle(successTextColor)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(GlassPalette.green.opacity(0.14), in: Capsule())
                    } else {
                        Text("实测数据")
                            .font(.caption)
                            .foregroundStyle(successTextColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(GlassPalette.green.opacity(0.14), in: Capsule())
                        if let report = speedTestController.lastSingleReport {
                            if report.totalPayloadBytes > 0 {
                                Text("流量 \(MeasurementMath.formatMegabytes(report.totalPayloadBytes))")
                                    .font(.caption)
                                    .foregroundStyle(GlassPalette.secondary)
                            }
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(MeasurementReportExporter.markdown(for: report), forType: .string)
                                copiedReport = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                    copiedReport = false
                                }
                            } label: {
                                Label(copiedReport ? "已复制" : "复制报告", systemImage: copiedReport ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(copiedReport ? successTextColor : GlassPalette.ink)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(.white.opacity(0.52), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("复制本次测速的 Markdown 摘要到剪贴板")
                        }
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(GlassPalette.secondary)
                .padding(.leading, 18)
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 4)

            nodeSelectorButton

            refreshSubscriptionButton
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 4)
    }

    private var nodeSelectorButton: some View {
        Button {
            showingNodePicker.toggle()
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(nodeStatusDotColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)

                if let node = subscriptionStore.selectedNode {
                    Text(node.tag)
                        .font(.system(size: 16, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(node.protocolKind.badgeTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.58), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.8))
                } else if subscriptionStore.hasSubscription {
                    Text("无可选节点（\(subscriptionStore.unsupportedNodes.count) 个暂未支持）")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(warningTextColor)
                        .lineLimit(1)
                } else {
                    Text(sample.nodeName)
                        .font(.system(size: 16, weight: .medium))
                        .lineLimit(1)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(height: 41)
            .modifier(PreviewControlSurface())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(nodeSelectorHelpText)
        .accessibilityLabel(nodeSelectorAccessibilityLabel)
        .popover(isPresented: $showingNodePicker, arrowEdge: .bottom) {
            NodePickerPopoverView(
                store: subscriptionStore,
                onSelectAndClose: { showingNodePicker = false },
                onOpenSubscriptions: {
                    showingNodePicker = false
                    onOpenSubscriptions()
                }
            )
        }
    }

    private var refreshSubscriptionButton: some View {
        Button {
            subscriptionStore.refreshActiveSubscription()
        } label: {
            Group {
                if subscriptionStore.operationState == .refreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 20, weight: .medium))
                }
            }
            .frame(width: 43, height: 41)
            .modifier(PreviewControlSurface())
            .opacity(subscriptionStore.hasSubscription ? 1 : 0.58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!subscriptionStore.hasSubscription || subscriptionStore.isBusy)
        .accessibilityLabel(subscriptionStore.hasSubscription ? "刷新设备订阅" : "刷新订阅，需先导入设备订阅")
        .help(refreshButtonHelpText)
    }

    private func noticeStrip(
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
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
                .lineLimit(2)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
    }

    private func refreshFailureStrip(_ outcome: SubscriptionRefreshOutcome) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(errorTextColor)
                .accessibilityHidden(true)
            Text("最近刷新失败（\(SubscriptionDateFormat.string(from: outcome.timestamp))）：\(outcome.message) · 已保留上次可用节点")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(errorTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button("查看详情", action: onOpenSubscriptions)
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(GlassPalette.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.white.opacity(0.55), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(0.24), lineWidth: 1)
        )
    }

    private var nodeStatusDotColor: Color {
        if subscriptionStore.hasSubscription && subscriptionStore.selectedNode == nil {
            return .orange
        }
        return GlassPalette.green
    }

    private var nodeSelectorHelpText: String {
        if let node = subscriptionStore.selectedNode {
            return "当前已选真实节点：\(node.tag)（\(node.protocolKind.displayName)），点击切换节点"
        }
        if subscriptionStore.hasSubscription {
            return "当前订阅未包含 Darwin sing-box 支持的协议节点，点击查看详情"
        }
        return "节点选择 · 当前展示示例节点，点击前往「订阅管理」导入真实设备订阅"
    }

    private var nodeSelectorAccessibilityLabel: String {
        if let node = subscriptionStore.selectedNode {
            return "选择节点，当前为 \(node.tag)，协议 \(node.protocolKind.displayName)"
        }
        if subscriptionStore.hasSubscription {
            return "选择节点，当前订阅无可选节点"
        }
        return "选择节点，当前为示例节点 \(sample.nodeName)"
    }

    private var refreshButtonHelpText: String {
        if subscriptionStore.operationState == .refreshing {
            return "正在刷新已保存的设备订阅…"
        }
        if let source = subscriptionStore.activeSubscription?.source {
            return "刷新订阅（\(source.maskedURLDescription)）"
        }
        return "请先在「订阅管理」导入设备订阅"
    }

    private var downloadCard: some View {
        GlassPanel {
            ZStack(alignment: .topTrailing) {
                RadialGradient(
                    colors: [Color.green.opacity(0.18), .clear],
                    center: .bottomLeading, startRadius: 0, endRadius: 240
                )
                .accessibilityHidden(true)

                CrystalBolt()
                    .frame(width: 78, height: 78)
                    .padding(.top, 18)
                    .padding(.trailing, 21)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 9) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(GlassPalette.green)
                            .frame(width: 27, height: 27)
                            .background(.white.opacity(0.68), in: Circle())
                        Text("下载速度").font(.system(size: 19, weight: .semibold))
                        if isShortDownloadEstimate {
                            Text("短时估算")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(warningTextColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.22), in: Capsule())
                        }
                    }
                    Spacer(minLength: 16)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(displayedDownloadMbps)
                            .font(.system(size: 73, weight: .bold, design: .rounded))
                            .tracking(-3)
                            .monospacedDigit()
                        Text("Mbps").font(.system(size: 29, weight: .semibold))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    Spacer(minLength: 15)
                    HStack(spacing: 9) {
                        primaryActionButton
                        sitesOnlyActionButton
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(18)
            }
        }
    }

    private var primaryActionButton: some View {
        let running = speedTestController.isRunning
        let disabled = !running && subscriptionStore.selectedNode == nil

        return Button {
            if running {
                speedTestController.cancelCurrentRun()
            } else {
                speedTestController.startSingleTest(
                    node: subscriptionStore.selectedNode,
                    mode: .full,
                    siteTargets: settingsStore.enabledSiteTargets,
                    vpnController: vpnController,
                    panelHost: subscriptionStore.activeSubscription?.source.host
                )
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: running ? "stop.fill" : (isLive ? "arrow.clockwise" : "play.fill"))
                    .font(.system(size: 13.5, weight: .semibold))
                Text(running ? "停止测速" : (isLive ? "重新测速" : "开始测速"))
                    .font(.system(size: 15, weight: .semibold))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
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
                    running ? Color.red.opacity(0.32) : Color.white.opacity(0.78),
                    lineWidth: 1
                )
            )
            .opacity(disabled ? 0.52 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(running ? "停止当前测速任务" : (subscriptionStore.selectedNode == nil ? "请先在「订阅管理」导入并选择可用节点" : "通过独立本地代理测试空闲延迟、下载/负载延迟、上传速度与网站响应（双向各 ≤50 MB）"))
    }

    private var sitesOnlyActionButton: some View {
        let disabled = speedTestController.isRunning || subscriptionStore.selectedNode == nil

        return Button {
            speedTestController.startSingleTest(
                node: subscriptionStore.selectedNode,
                mode: .sitesOnly,
                siteTargets: settingsStore.enabledSiteTargets,
                vpnController: vpnController,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .semibold))
                Text("只测网站")
                    .font(.system(size: 15, weight: .semibold))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(Capsule().fill(.white.opacity(0.5)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.78), lineWidth: 1))
            .opacity(disabled ? 0.52 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(subscriptionStore.selectedNode == nil ? "请先在「订阅管理」导入并选择可用节点" : "跳过大流量带宽测速，仅测试已启用的 \(settingsStore.enabledSiteTargets.count) 个常用网站响应")
    }
}

private struct PreviewControlSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.white.opacity(0.38), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.87)))
    }
}

private struct CrystalBolt: View {
    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            tile
                .fill(.white.opacity(0.42))
                .overlay(tile.strokeBorder(.white.opacity(0.95)))
                .offset(x: 5, y: 6)
            tile
                .fill(LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.9), location: 0),
                        .init(color: .mint.opacity(0.5), location: 0.26),
                        .init(color: Color(red: 0.47, green: 0.91, blue: 0.26), location: 0.60),
                        .init(color: .white.opacity(0.88), location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .overlay(tile.strokeBorder(.white.opacity(0.95), lineWidth: 1.4))
                .shadow(color: .green.opacity(0.17), radius: 10, y: 5)
            Image(systemName: "bolt.fill")
                .font(.system(size: 37, weight: .semibold))
                .foregroundStyle(.white)
        }
        .rotation3DEffect(.degrees(17), axis: (x: 1, y: -0.4, z: 0))
        .rotationEffect(.degrees(12))
    }
}

private struct SummaryMetric: View {
    let label: String
    let symbol: String
    let number: String
    let unit: String
    let tint: Color
    var difference: String?

    var body: some View {
        GlassPanel {
            ZStack(alignment: .bottomTrailing) {
                WaveFill()
                    .fill(LinearGradient(
                        colors: [tint.opacity(0.32), tint.opacity(0.08)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .overlay(WaveCrest().stroke(.white.opacity(0.62), lineWidth: 1))
                    .frame(width: 114, height: 39)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Image(systemName: symbol)
                            .foregroundStyle(tint)
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 25, height: 25)
                            .background(tint.opacity(0.09), in: Circle())
                        Text(label).font(.system(size: 16, weight: .medium))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(number)
                            .font(.system(size: 33, weight: .bold, design: .rounded))
                            .monospacedDigit()
                        Text(unit).font(.system(size: 21, weight: .medium))
                        if let difference {
                            Text(difference)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color(red: 0.53, green: 0.23, blue: 0.01))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.orange.opacity(0.25), in: Capsule())
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 101)
        .accessibilityElement(children: .combine)
    }
}

private struct WaveCrest: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: rect.height))
        path.addCurve(
            to: CGPoint(x: rect.width, y: rect.height * 0.24),
            control1: CGPoint(x: rect.width * 0.36, y: rect.height),
            control2: CGPoint(x: rect.width * 0.56, y: -rect.height * 0.35)
        )
        return path
    }
}

private struct WaveFill: Shape {
    func path(in rect: CGRect) -> Path {
        var path = WaveCrest().path(in: rect)
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.closeSubpath()
        return path
    }
}
