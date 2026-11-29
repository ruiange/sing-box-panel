import AppKit
import SwiftUI

enum AppPage: String, CaseIterable {
    case vpn = "代理连接"
    case speed = "节点测速"
    case comparison = "协议对比"
    case history = "历史记录"
    case settings = "规则与设置"
    case subscriptions = "订阅管理"

    var symbol: String {
        switch self {
        case .vpn: return "shield.lefthalf.filled"
        case .speed: return "speedometer"
        case .comparison: return "square.2.layers.3d"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "slider.horizontal.3"
        case .subscriptions: return "gearshape"
        }
    }
}

struct AppShell: View {
    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    @Binding var selection: AppPage

    var body: some View {
        ZStack {
            GlassBackdrop().ignoresSafeArea()
            HStack(alignment: .top, spacing: 0) {
                sidebar
                    .frame(width: 202)
                    .padding(.leading, 6)
                    .padding(.vertical, 8)
                ScrollView {
                    Group {
                        switch selection {
                        case .vpn:
                            VPNHomeView(
                                subscriptionStore: subscriptionStore,
                                vpnController: vpnController,
                                telemetry: vpnController.telemetry,
                                settingsStore: settingsStore,
                                speedTestController: speedTestController,
                                onOpenSubscriptions: { selection = .subscriptions },
                                onOpenSpeedTest: { selection = .speed },
                                onOpenSettings: { selection = .settings }
                            )
                        case .speed:
                            DashboardView(
                                subscriptionStore: subscriptionStore,
                                vpnController: vpnController,
                                settingsStore: settingsStore,
                                speedTestController: speedTestController,
                                onOpenSubscriptions: { selection = .subscriptions }
                            )
                        case .comparison:
                            ComparisonView(
                                subscriptionStore: subscriptionStore,
                                vpnController: vpnController,
                                settingsStore: settingsStore,
                                speedTestController: speedTestController,
                                onOpenSubscriptions: { selection = .subscriptions }
                            )
                        case .history:
                            HistoryView(speedTestController: speedTestController)
                        case .settings:
                            SettingsView(
                                subscriptionStore: subscriptionStore,
                                vpnController: vpnController,
                                telemetry: vpnController.telemetry,
                                settingsStore: settingsStore,
                                speedTestController: speedTestController
                            )
                        case .subscriptions:
                            SubscriptionsView(
                                store: subscriptionStore,
                                onReturnToHome: { selection = .vpn },
                                onSubscriptionRemoved: {
                                    speedTestController.cancelCurrentRun(restoreVPNIfNeeded: false)
                                    vpnController.disconnect()
                                }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 24)
                    .padding(.top, 34)
                    .padding(.bottom, 24)
                }
                .id(selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .foregroundStyle(GlassPalette.ink)
        .onAppear {
            vpnController.updateSubscriptionNodeBypassHosts(subscriptionStore.supportedNodes)
            vpnController.updateRuntimeOptions(
                settingsStore.options,
                currentNode: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host,
                markReloadNeeded: false
            )
            speedTestController.refreshExternalVPNCheck(
                ourVPNConnected: vpnController.connectionState.isConnected
            )
            speedTestController.configureAutoBenchmarkScheduler(
                settingsStore: settingsStore,
                subscriptionStore: subscriptionStore,
                vpnController: vpnController
            )
        }
        .onChange(of: settingsStore.options) { newOptions in
            vpnController.updateRuntimeOptions(
                newOptions,
                currentNode: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host,
                markReloadNeeded: true
            )
        }
        .onChange(of: settingsStore.autoBenchmark) { _ in
            speedTestController.configureAutoBenchmarkScheduler(
                settingsStore: settingsStore,
                subscriptionStore: subscriptionStore,
                vpnController: vpnController
            )
        }
        .onChange(of: subscriptionStore.supportedNodes.map(\.id)) { _ in
            vpnController.updateSubscriptionNodeBypassHosts(subscriptionStore.supportedNodes)
            vpnController.refreshConfigPreview(
                for: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
            speedTestController.configureAutoBenchmarkScheduler(
                settingsStore: settingsStore,
                subscriptionStore: subscriptionStore,
                vpnController: vpnController
            )
        }
        .onChange(of: subscriptionStore.selectedNodeID) { _ in
            vpnController.handleNodeSelectionChanged(
                to: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
            speedTestController.handleSelectedNodeChanged(to: subscriptionStore.selectedNode)
        }
        .onChange(of: subscriptionStore.activeSubscription?.source.lastSyncedAt) { _ in
            vpnController.refreshConfigPreview(
                for: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
        }
        .onChange(of: vpnController.connectionState.isConnected) { connected in
            speedTestController.refreshExternalVPNCheck(ourVPNConnected: connected)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            speedTestController.shutdownForAppTermination()
            vpnController.shutdownTelemetry()
        }
    }

    private var sidebar: some View {
        GlassPanel(cornerRadius: 26) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image("BrandIcon")
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(.white.opacity(0.9), lineWidth: 1)
                        )
                        .shadow(color: GlassPalette.ink.opacity(0.12), radius: 5, y: 2)
                        .accessibilityHidden(true)
                    Text("趣多多")
                        .font(.system(size: 22, weight: .bold))
                }
                .padding(.leading, 11)
                .padding(.top, 64)
                .padding(.bottom, 22)

                sidebarButton(.vpn)
                sidebarButton(.speed)
                sidebarButton(.comparison)
                sidebarButton(.history)
                Spacer(minLength: 16)
                sidebarButton(.settings)
                sidebarButton(.subscriptions)
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func sidebarButton(_ page: AppPage) -> some View {
        let selected = selection == page
        return Button {
            selection = page
        } label: {
            HStack(spacing: 13) {
                Image(systemName: page.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(selected ? GlassPalette.green : GlassPalette.secondary)
                    .frame(width: 24)
                Text(page.rawValue)
                    .font(.system(size: 16.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                sidebarTrailingIndicator(for: page)
            }
            .padding(.horizontal, 15)
            .frame(height: 46)
            .background {
                if selected {
                    Capsule()
                        .fill(LinearGradient(colors: [.white.opacity(0.78), .mint.opacity(0.2)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.82), lineWidth: 1))
                } else if page == .subscriptions {
                    Capsule()
                        .fill(.white.opacity(0.22))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.68), lineWidth: 1))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarTrailingIndicator(for page: AppPage) -> some View {
        switch page {
        case .vpn:
            if vpnController.connectionState.isConnected {
                Circle()
                    .fill(GlassPalette.green)
                    .frame(width: 8, height: 8)
            }
        case .speed:
            if speedTestController.isRunning && !speedTestController.isComparisonRunning && !speedTestController.isProbingAllNodes {
                ProgressView()
                    .controlSize(.mini)
            }
        case .comparison:
            if speedTestController.isComparisonRunning {
                ProgressView()
                    .controlSize(.mini)
            }
        case .history:
            if !speedTestController.history.isEmpty {
                Text("\(speedTestController.history.count)")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(GlassPalette.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.white.opacity(0.5), in: Capsule())
            }
        case .settings:
            if vpnController.hasPendingSettingsReload {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
            }
        case .subscriptions:
            EmptyView()
        }
    }
}
