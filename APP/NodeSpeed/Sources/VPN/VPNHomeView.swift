import AppKit
import SwiftUI

struct VPNHomeView: View {
    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var telemetry: TunnelTelemetryMonitor
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    let onOpenSubscriptions: () -> Void
    let onOpenSpeedTest: () -> Void
    let onOpenSettings: (SettingsView.SectionTab) -> Void

    @State private var showingNodePicker = false
    @State private var copiedShell = false

    private let warningTextColor = Color(red: 0.53, green: 0.23, blue: 0.01)
    private let errorTextColor = Color(red: 0.68, green: 0.11, blue: 0.11)
    private let successTextColor = Color(red: 0.04, green: 0.42, blue: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if subscriptionStore.hasSubscription,
               let outcome = subscriptionStore.lastRefreshOutcome,
               outcome.status == .failed {
                refreshFailureBanner(outcome)
            }

            if vpnController.hasPendingSettingsReload {
                pendingReloadBanner
            }

            heroConnectionCard

            if let message = vpnController.statusBannerMessage {
                runtimeNoticeBanner(message)
            }

            if !subscriptionStore.supportedNodes.isEmpty {
                autoBenchmarkStrip
            }

            HStack(alignment: .top, spacing: 16) {
                quickNodesCard
                    .frame(maxWidth: .infinity)
                configPreviewCard
                    .frame(width: 340)
            }
        }
        .foregroundStyle(GlassPalette.ink)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Capsule()
                        .fill(LinearGradient(colors: [.yellow, .green], startPoint: .top, endPoint: .bottom))
                        .frame(width: 6, height: 36)
                    Text("代理连接")
                        .font(.system(size: 35, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                HStack(spacing: 9) {
                    Text("Network Extension")
                    Text("·")
                    Text(vpnController.routingMode.displayName)
                    if settingsStore.options.localProxyEnabled {
                        Text("混合代理 :\(settingsStore.options.localProxyPort)")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.45), in: Capsule())
                    }
                    Text(vpnController.isTunnelExtensionEmbedded ? "系统扩展已就绪" : "扩展未嵌入")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(GlassPalette.secondary.opacity(0.32)))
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

    private var pendingReloadBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(successTextColor)
            Text("自定义规则或代理设置已修改，点击立即热重载使其在当前 VPN 会话生效。")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(successTextColor)
            Spacer(minLength: 8)
            Button("立即热重载") {
                vpnController.applySettingsNow(
                    node: subscriptionStore.selectedNode,
                    panelHost: subscriptionStore.activeSubscription?.source.host
                )
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.white.opacity(0.65), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(GlassPalette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(GlassPalette.green.opacity(0.30), lineWidth: 1)
        )
    }

    private var nodeSelectorButton: some View {
        Button {
            showingNodePicker.toggle()
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(subscriptionStore.selectedNode != nil ? GlassPalette.green : Color.orange)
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
                    Text("请先导入设备订阅")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(height: 41)
            .background(.white.opacity(0.38), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.87)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            .background(.white.opacity(0.38), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.87)))
            .opacity(subscriptionStore.hasSubscription ? 1 : 0.58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!subscriptionStore.hasSubscription || subscriptionStore.isBusy)
        .accessibilityLabel("刷新设备订阅")
    }

    private var heroConnectionCard: some View {
        GlassPanel {
            ZStack(alignment: .topTrailing) {
                RadialGradient(
                    colors: [heroGlowColor.opacity(0.20), .clear],
                    center: .bottomLeading,
                    startRadius: 0,
                    endRadius: 340
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 24) {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(statusDotColor)
                                    .frame(width: 11, height: 11)
                                    .accessibilityHidden(true)
                                Text(vpnController.connectionState.statusTitle)
                                    .font(.system(size: 24, weight: .bold))

                                if let since = vpnController.connectionState.connectedSince {
                                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                        Text(TrafficFormat.duration(since: since, now: context.date))
                                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(successTextColor)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 3)
                                            .background(GlassPalette.green.opacity(0.14), in: Capsule())
                                    }
                                }
                            }

                            if let node = subscriptionStore.selectedNode {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(node.tag)
                                            .font(.system(size: 16, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(node.protocolKind.displayName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(successTextColor)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(GlassPalette.green.opacity(0.16), in: Capsule())
                                        if node.detourTag != nil {
                                            Text("含 ShadowTLS 前置")
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundStyle(GlassPalette.secondary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(.white.opacity(0.55), in: Capsule())
                                        }
                                    }
                                    if let endpoint = node.endpointSummary {
                                        Text("节点出口：\(endpoint)")
                                            .font(.system(size: 13, design: .monospaced))
                                            .foregroundStyle(GlassPalette.secondary)
                                    }
                                }
                            } else {
                                Text("尚未选择可用节点，请先在「订阅管理」导入面板设备订阅。")
                                    .font(.system(size: 14))
                                    .foregroundStyle(GlassPalette.secondary)
                            }

                            HStack(spacing: 9) {
                                Button {
                                    vpnController.toggleConnection(
                                        node: subscriptionStore.selectedNode,
                                        panelHost: subscriptionStore.activeSubscription?.source.host
                                    )
                                } label: {
                                    HStack(spacing: 8) {
                                        if vpnController.connectionState.isTransitioning {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Image(systemName: connectButtonSymbol)
                                                .font(.system(size: 15, weight: .bold))
                                        }
                                        Text(connectButtonTitle)
                                            .font(.system(size: 15.5, weight: .semibold))
                                    }
                                    .padding(.horizontal, 22)
                                    .frame(height: 44)
                                    .background {
                                        if vpnController.connectionState.isConnected {
                                            Capsule().fill(Color.red.opacity(0.16))
                                        } else {
                                            Capsule().fill(LinearGradient(
                                                colors: [
                                                    Color(red: 0.95, green: 1, blue: 0.30),
                                                    Color(red: 0.26, green: 0.87, blue: 0.19)
                                                ],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ))
                                        }
                                    }
                                    .overlay(
                                        Capsule().strokeBorder(
                                            vpnController.connectionState.isConnected
                                                ? Color.red.opacity(0.32)
                                                : Color.white.opacity(0.82),
                                            lineWidth: 1
                                        )
                                    )
                                    .foregroundStyle(
                                        vpnController.connectionState.isConnected ? errorTextColor : GlassPalette.ink
                                    )
                                    .opacity(subscriptionStore.selectedNode == nil ? 0.55 : 1)
                                }
                                .buttonStyle(.plain)
                                .disabled(
                                    subscriptionStore.selectedNode == nil
                                        || vpnController.connectionState.isTransitioning
                                        || speedTestController.isRunning
                                )

                                Button(action: onOpenSpeedTest) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "speedometer")
                                            .font(.system(size: 14, weight: .semibold))
                                        Text("节点测速")
                                            .font(.system(size: 14.5, weight: .semibold))
                                    }
                                    .padding(.horizontal, 16)
                                    .frame(height: 44)
                                    .background(.white.opacity(0.52), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 1))
                                }
                                .buttonStyle(.plain)

                                if settingsStore.options.localProxyEnabled {
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(settingsStore.options.shellExportCommand, forType: .string)
                                        copiedShell = true
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                            copiedShell = false
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: copiedShell ? "checkmark" : "terminal")
                                                .font(.system(size: 13.5, weight: .semibold))
                                            Text(copiedShell ? "已复制命令" : "终端代理")
                                                .font(.system(size: 14, weight: .semibold))
                                        }
                                        .foregroundStyle(copiedShell ? successTextColor : GlassPalette.ink)
                                        .padding(.horizontal, 14)
                                        .frame(height: 44)
                                        .background(.white.opacity(0.46), in: Capsule())
                                        .overlay(Capsule().strokeBorder(.white.opacity(0.80), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .help("复制终端代理环境变量命令（127.0.0.1:\(settingsStore.options.localProxyPort)）")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("路由分流模式")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(GlassPalette.secondary)

                            ForEach(VPNRoutingMode.allCases) { mode in
                                routingModeCard(mode)
                            }
                        }
                        .frame(width: 310)
                    }

                    if vpnController.connectionState.isConnected {
                        liveTelemetryBar
                    }
                }
                .padding(22)
            }
        }
    }

    private var liveTelemetryBar: some View {
        HStack(spacing: 12) {
            telemetryChip(
                icon: "arrow.down.circle.fill",
                tint: GlassPalette.green,
                title: "实时下行",
                value: telemetry.isStreaming ? TrafficFormat.rate(telemetry.downlinkBytesPerSec) : "连接中…"
            )
            telemetryChip(
                icon: "arrow.up.circle.fill",
                tint: Color(red: 0.26, green: 0.54, blue: 0.88),
                title: "实时上行",
                value: telemetry.isStreaming ? TrafficFormat.rate(telemetry.uplinkBytesPerSec) : "—"
            )
            telemetryChip(
                icon: "arrow.up.arrow.down.circle",
                tint: .orange,
                title: "本次会话流量",
                value: telemetry.isStreaming
                    ? "↓ \(TrafficFormat.bytes(telemetry.downlinkTotalBytes))  ↑ \(TrafficFormat.bytes(telemetry.uplinkTotalBytes))"
                    : "—"
            )
            telemetryChip(
                icon: "link.circle",
                tint: GlassPalette.secondary,
                title: "活跃连接 / 内存",
                value: telemetry.isStreaming
                    ? "\(telemetry.connectionsIn) 连接 · \(TrafficFormat.memory(telemetry.memoryBytes))"
                    : "—"
            )

            Spacer(minLength: 4)

            Button {
                telemetry.checkExitConnectivity()
            } label: {
                HStack(spacing: 5) {
                    if telemetry.isCheckingExit {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "globe.badge.chevron.backward")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    if let exit = telemetry.exitCheckResult {
                        Text("\(exit.ip) · \(exit.latencyMs)ms")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    } else {
                        Text("检测出口 IP")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 36)
                .background(.white.opacity(0.56), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.84)))
            }
            .buttonStyle(.plain)
            .disabled(telemetry.isCheckingExit)
            .help(telemetry.exitCheckResult.map { "当前出口：\($0.ip)（\($0.locationSummary)），点击重新检测" } ?? "向 Cloudflare 检测当前实际出口 IP 与延迟")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.white.opacity(0.38), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.75)))
    }

    private func telemetryChip(icon: String, tint: Color, title: String, value: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(GlassPalette.secondary)
                Text(value)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private func routingModeCard(_ mode: VPNRoutingMode) -> some View {
        let isSelected = vpnController.routingMode == mode

        return Button {
            vpnController.setRoutingMode(
                mode,
                currentNode: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
        } label: {
            HStack(spacing: 11) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary)
                    .frame(width: 28, height: 28)
                    .background(
                        isSelected ? GlassPalette.green.opacity(0.14) : Color.white.opacity(0.55),
                        in: Circle()
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.displayName)
                        .font(.system(size: 14, weight: .semibold))
                    Text(mode.shortDescription)
                        .font(.system(size: 11.5))
                        .foregroundStyle(GlassPalette.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isSelected ? Color.white.opacity(0.68) : Color.white.opacity(0.32)),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? GlassPalette.green.opacity(0.55) : Color.white.opacity(0.72),
                        lineWidth: isSelected ? 1.4 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var quickNodesCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Label("可用代理节点（\(subscriptionStore.supportedNodes.count)）", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 18, weight: .semibold))
                    Spacer(minLength: 6)

                    if !subscriptionStore.supportedNodes.isEmpty {
                        if let fastest = speedTestController.fastestProbedNode(in: subscriptionStore.supportedNodes),
                           !speedTestController.isProbingAllNodes {
                            Button {
                                subscriptionStore.selectNode(fastest.id)
                            } label: {
                                Text("选最快")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(successTextColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(GlassPalette.green.opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("切换到实测延迟最低的协议：\(fastest.tag)")
                        }

                        Button {
                            if speedTestController.isProbingAllNodes {
                                speedTestController.cancelCurrentRun()
                            } else {
                                speedTestController.probeAllNodesLatency(
                                    nodes: subscriptionStore.supportedNodes,
                                    vpnController: vpnController,
                                    restoreNode: subscriptionStore.selectedNode,
                                    panelHost: subscriptionStore.activeSubscription?.source.host
                                )
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if speedTestController.isProbingAllNodes {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "bolt.horizontal.circle")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                Text(speedTestController.isProbingAllNodes ? "停止检测" : "一键测延迟")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(speedTestController.isProbingAllNodes ? errorTextColor : GlassPalette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.55), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 0.9))
                        }
                        .buttonStyle(.plain)
                        .disabled(speedTestController.isRunning && !speedTestController.isProbingAllNodes)
                        .help("对全部可用协议依次发起轻量 HTTPS 延迟探测（仅消耗数 KB 流量）")
                    }

                    Button("管理订阅", action: onOpenSubscriptions)
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(successTextColor)
                }

                if let probeProgress = speedTestController.latencyProbeProgressText {
                    Text(probeProgress)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(GlassPalette.secondary)
                }

                if subscriptionStore.supportedNodes.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(subscriptionStore.hasSubscription
                             ? "当前订阅未识别到 Darwin sing-box 支持的协议节点。"
                             : "导入面板的 sing-box 设备订阅后，可在此一键切换全部 13 种可用协议。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(GlassPalette.secondary)
                        Button(action: onOpenSubscriptions) {
                            Text("前往订阅管理")
                                .font(.system(size: 13.5, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(.white.opacity(0.62), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.86), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 8)
                } else {
                    VStack(spacing: 7) {
                        ForEach(subscriptionStore.supportedNodes) { node in
                            quickNodeRow(node)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private var autoBenchmarkStrip: some View {
        let best = speedTestController.recommendedBestScore
        let isAlreadyOnBest = (best != nil && best?.id == subscriptionStore.selectedNodeID)

        return GlassPanel(cornerRadius: 16) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(GlassPalette.green.opacity(0.15))
                        .frame(width: 36, height: 36)
                    if speedTestController.isAutoBenchmarkRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(GlassPalette.green)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("定时测速与智能优选")
                            .font(.system(size: 15, weight: .semibold))

                        Text(settingsStore.autoBenchmark.enabled
                             ? "\(settingsStore.autoBenchmark.interval.displayName.replacingOccurrences(of: "（推荐）", with: "")) · \(settingsStore.autoBenchmark.profile.shortName)"
                             : "定时已关闭")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(settingsStore.autoBenchmark.enabled ? successTextColor : GlassPalette.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                settingsStore.autoBenchmark.enabled ? GlassPalette.green.opacity(0.14) : Color.white.opacity(0.5),
                                in: Capsule()
                            )

                        if settingsStore.autoBenchmark.autoSwitchEnabled {
                            Text("自动切最优")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color(red: 0.10, green: 0.34, blue: 0.62))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.11), in: Capsule())
                        }

                        if let nextDate = speedTestController.nextScheduledBenchmarkAt,
                           settingsStore.autoBenchmark.enabled,
                           !speedTestController.isAutoBenchmarkRunning {
                            Text("下次 \(Self.shortTimeString(nextDate))")
                                .font(.system(size: 11.5))
                                .foregroundStyle(GlassPalette.secondary)
                                .monospacedDigit()
                        }
                    }

                    if let progress = speedTestController.autoBenchmarkProgressText {
                        Text(progress)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(successTextColor)
                    } else if let summary = speedTestController.lastAutoBenchmark {
                        HStack(spacing: 6) {
                            Text(summary.note)
                                .font(.system(size: 12.5))
                                .foregroundStyle(GlassPalette.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if summary.zeroDowntimeBypass {
                                Text("零断流直测")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(successTextColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(GlassPalette.green.opacity(0.12), in: Capsule())
                            }
                        }
                    } else {
                        Text("按定时周期自动评估全部可用协议的延迟与快测带宽，持续为您推荐并切换最优节点。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(GlassPalette.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if let best, !speedTestController.isAutoBenchmarkRunning {
                    if isAlreadyOnBest {
                        Label("当前已是最优", systemImage: "crown.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(successTextColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(GlassPalette.green.opacity(0.15), in: Capsule())
                    } else {
                        Button {
                            subscriptionStore.selectNode(best.id)
                        } label: {
                            Label("切换至最优", systemImage: "crown.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(GlassPalette.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(LinearGradient(
                                        colors: [Color(red: 0.95, green: 1, blue: 0.30), Color(red: 0.26, green: 0.87, blue: 0.19)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    ))
                                )
                                .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("切换为最优节点：\(best.nodeTag)（\(best.summaryLine)）")
                    }
                }

                Button {
                    if speedTestController.isAutoBenchmarkRunning {
                        speedTestController.cancelCurrentRun()
                    } else {
                        speedTestController.triggerManualAutoBenchmark(
                            settings: settingsStore.autoBenchmark,
                            subscriptionStore: subscriptionStore,
                            vpnController: vpnController
                        )
                    }
                } label: {
                    Text(speedTestController.isAutoBenchmarkRunning ? "停止" : "立即优选")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(speedTestController.isAutoBenchmarkRunning ? errorTextColor : GlassPalette.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.58), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.84), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(speedTestController.isRunning && !speedTestController.isAutoBenchmarkRunning)

                Button("定时设置") { onOpenSettings(.general) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(GlassPalette.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private static func shortTimeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func quickNodeRow(_ node: SubscriptionNode) -> some View {
        let isSelected = subscriptionStore.selectedNodeID == node.id
        let latencyState = speedTestController.nodeLatencies[node.id]
        let scoreEntry = speedTestController.nodeScores[node.id]
        let isRecommendedBest = speedTestController.lastAutoBenchmark?.bestNodeID == node.id

        return Button {
            subscriptionStore.selectNode(node.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? GlassPalette.green : GlassPalette.secondary.opacity(0.45))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(node.tag)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isRecommendedBest {
                            Label("最优", systemImage: "crown.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color(red: 0.56, green: 0.34, blue: 0.0))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.yellow.opacity(0.32), in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Text(node.protocolKind.displayName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(successTextColor)
                        if let endpoint = node.endpointSummary {
                            Text("·")
                                .foregroundStyle(GlassPalette.secondary.opacity(0.5))
                            Text(endpoint)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(GlassPalette.secondary)
                        }
                    }
                }

                Spacer(minLength: 6)

                if let scoreEntry, scoreEntry.reachable, let mbps = scoreEntry.downloadMbps {
                    Text("↓ \(MeasurementMath.formatMbps(mbps))M")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(GlassPalette.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.52), in: Capsule())
                }

                if let latencyState {
                    latencyBadge(latencyState)
                }

                if isSelected {
                    Text("当前")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(successTextColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(GlassPalette.green.opacity(0.16), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (isSelected ? Color.white.opacity(0.64) : Color.white.opacity(0.32)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? GlassPalette.green.opacity(0.52) : Color.white.opacity(0.68),
                        lineWidth: isSelected ? 1.3 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func latencyBadge(_ state: NodeLatencyProbeState) -> some View {
        switch state {
        case .probing:
            ProgressView()
                .controlSize(.mini)
        case .measured(let ms):
            let fg: Color = ms < 200 ? successTextColor : (ms < 450 ? warningTextColor : errorTextColor)
            let bg: Color = ms < 200 ? GlassPalette.green.opacity(0.15) : (ms < 450 ? Color.orange.opacity(0.20) : Color.red.opacity(0.14))
            Text("\(ms) ms")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(fg)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(bg, in: Capsule())
        case .failed:
            Text("超时")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(errorTextColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.14), in: Capsule())
        }
    }

    private var configPreviewCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label("运行配置摘要", systemImage: "doc.text.magnifyingglass")
                        .font(.system(size: 18, weight: .semibold))
                    Spacer(minLength: 6)
                    Button("规则与设置") { onOpenSettings(.rules) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(successTextColor)
                }

                if let summary = vpnController.lastBuiltSummary {
                    VStack(alignment: .leading, spacing: 9) {
                        configField("入站方式", summary.inboundDescription)
                        configField("出站协议", summary.protocolKind.displayName)
                        if summary.includesDetourOutbound, let detourTag = summary.detourTag {
                            configField("前置依赖", "已自动附加 \(detourTag)")
                        }
                        configField(
                            "路由与自定义规则",
                            summary.activeCustomRuleCount > 0
                                ? "\(summary.routingMode.displayName) · 含 \(summary.activeCustomRuleCount) 条自定义规则"
                                : summary.routingMode.displayName
                        )
                        configField(
                            "分流规则集",
                            summary.ruleSetTags.isEmpty
                                ? "全局直走节点（跳过规则集）"
                                : summary.ruleSetTags.joined(separator: "、")
                        )
                        configField("DNS 策略", summary.dnsDescription)
                        if !summary.bypassedHosts.isEmpty {
                            configField("防回环直连", summary.bypassedHosts.joined(separator: "、"))
                        }
                    }

                    Text("注：以上仅展示脱敏后的 sing-box 1.14 架构摘要，完整节点凭据仅保留在内存与系统钥匙串。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(GlassPalette.secondary)
                        .padding(.top, 2)
                } else {
                    Text("选择可用节点后，将自动生成并校验对应的 sing-box 1.14 TUN 运行配置。")
                        .font(.system(size: 13))
                        .foregroundStyle(GlassPalette.secondary)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func configField(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(GlassPalette.secondary)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(GlassPalette.ink)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.36), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func runtimeNoticeBanner(_ message: String) -> some View {
        let isError: Bool
        if case .failed = vpnController.connectionState {
            isError = true
        } else {
            isError = false
        }

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "xmark.octagon.fill" : "info.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(isError ? errorTextColor : warningTextColor)
                .padding(.top, 2)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(isError ? errorTextColor : warningTextColor)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            (isError ? Color.red.opacity(0.09) : Color.orange.opacity(0.13)),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isError ? Color.red.opacity(0.24) : Color.orange.opacity(0.30), lineWidth: 1)
        )
    }

    private func refreshFailureBanner(_ outcome: SubscriptionRefreshOutcome) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(errorTextColor)
            Text("最近刷新失败（\(SubscriptionDateFormat.string(from: outcome.timestamp))）：\(outcome.message) · 已保留上次可用节点")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(errorTextColor)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("查看详情", action: onOpenSubscriptions)
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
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

    private var connectButtonTitle: String {
        switch vpnController.connectionState {
        case .connected:
            return "断开连接"
        case .connecting:
            return "连接中…"
        case .disconnecting:
            return "断开中…"
        case .disconnected, .extensionNotInstalled, .failed:
            return vpnController.isTunnelExtensionEmbedded ? "连接 VPN" : "校验并准备连接"
        }
    }

    private var connectButtonSymbol: String {
        vpnController.connectionState.isConnected ? "stop.circle.fill" : "power"
    }

    private var statusDotColor: Color {
        switch vpnController.connectionState {
        case .connected:
            return GlassPalette.green
        case .connecting, .disconnecting, .extensionNotInstalled:
            return .orange
        case .failed:
            return .red
        case .disconnected:
            return GlassPalette.secondary.opacity(0.5)
        }
    }

    private var heroGlowColor: Color {
        switch vpnController.connectionState {
        case .connected:
            return GlassPalette.green
        case .failed:
            return .red
        case .extensionNotInstalled:
            return .orange
        default:
            return .green
        }
    }
}
