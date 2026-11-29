import AppKit
import Combine
import SwiftUI

private final class NodeSpeedAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = NSImage(named: NSImage.Name("AppIcon")) {
            NSApplication.shared.applicationIconImage = icon
        }
    }
}

/// Single app-lifetime owner for all stateful stores and background observers.
/// Constructed lazily inside `@StateObject` so SwiftUI `App` re-initialization
/// never duplicates Keychain loads, Combine observers, or benchmark schedulers.
@MainActor
private final class AppRuntime: ObservableObject {
    let subscriptionStore: SubscriptionStore
    let vpnController: VPNConnectionController
    let settingsStore: AppSettingsStore
    let speedTestController: SpeedTestController
    let updateController: AppUpdateController

    private var cancellables = Set<AnyCancellable>()

    init() {
        let subscriptions = SubscriptionStore()
        let vpn = VPNConnectionController()
        let settings = AppSettingsStore()
        let measurements = SpeedTestController()
        let updater = AppUpdateController()

        self.subscriptionStore = subscriptions
        self.vpnController = vpn
        self.settingsStore = settings
        self.speedTestController = measurements
        self.updateController = updater

        vpn.updateSubscriptionNodeBypassHosts(subscriptions.supportedNodes)
        vpn.updateRuntimeOptions(
            settings.options,
            currentNode: subscriptions.selectedNode,
            panelHost: subscriptions.activeSubscription?.source.host,
            markReloadNeeded: false
        )

        settings.$options
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak vpn, weak subscriptions] newOptions in
                guard let vpn, let subscriptions else { return }
                vpn.updateRuntimeOptions(
                    newOptions,
                    currentNode: subscriptions.selectedNode,
                    panelHost: subscriptions.activeSubscription?.source.host,
                    markReloadNeeded: true
                )
            }
            .store(in: &cancellables)

        measurements.observeAutoBenchmark(settings: settings, subscriptions: subscriptions, vpn: vpn)

        subscriptions.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        vpn.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        measurements.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        updater.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
}

@main
struct NodeSpeedApp: App {
    @NSApplicationDelegateAdaptor(NodeSpeedAppDelegate.self) private var appDelegate
    @StateObject private var runtime = AppRuntime()
    @State private var selectedPage: AppPage = .vpn
    @State private var selectedSettingsTab: SettingsView.SectionTab = .rules

    private var subscriptionStore: SubscriptionStore { runtime.subscriptionStore }
    private var vpnController: VPNConnectionController { runtime.vpnController }
    private var settingsStore: AppSettingsStore { runtime.settingsStore }
    private var speedTestController: SpeedTestController { runtime.speedTestController }
    private var updateController: AppUpdateController { runtime.updateController }

    var body: some Scene {
        Window("趣多多", id: "main") {
            AppShell(
                subscriptionStore: subscriptionStore,
                vpnController: vpnController,
                settingsStore: settingsStore,
                speedTestController: speedTestController,
                updateController: updateController,
                selection: $selectedPage,
                settingsTab: $selectedSettingsTab
            )
            .frame(minWidth: 1060, minHeight: 710)
            .preferredColorScheme(.light)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("代理与测速") {
                Button(vpnController.connectionState.isConnected ? "断开 VPN" : "连接 VPN") {
                    vpnController.toggleConnection(
                        node: subscriptionStore.selectedNode,
                        panelHost: subscriptionStore.activeSubscription?.source.host
                    )
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(
                    subscriptionStore.selectedNode == nil
                        || vpnController.connectionState.isTransitioning
                        || speedTestController.isRunning
                )

                Button("刷新设备订阅") {
                    subscriptionStore.refreshActiveSubscription()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!subscriptionStore.hasSubscription || subscriptionStore.isBusy)

                Button("检查软件更新…") {
                    selectedSettingsTab = .general
                    selectedPage = .settings
                    updateController.checkForUpdates(userInitiated: true)
                }
                .disabled(updateController.state.isBusy)

                if settingsStore.options.localProxyEnabled {
                    Button("复制终端代理命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(settingsStore.options.shellExportCommand, forType: .string)
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                }

                Divider()

                Button("代理连接") { selectedPage = .vpn }
                    .keyboardShortcut("1", modifiers: .command)
                Button("节点测速") { selectedPage = .speed }
                    .keyboardShortcut("2", modifiers: .command)
                Button("协议对比") { selectedPage = .comparison }
                    .keyboardShortcut("3", modifiers: .command)
                Button("历史记录") { selectedPage = .history }
                    .keyboardShortcut("4", modifiers: .command)
                Button("规则与设置") { selectedPage = .settings }
                    .keyboardShortcut("5", modifiers: .command)
                Button("订阅管理") { selectedPage = .subscriptions }
                    .keyboardShortcut("6", modifiers: .command)
            }
        }

        MenuBarExtra("趣多多", systemImage: menuBarSymbol) {
            VPNMenuBarContent(
                subscriptionStore: subscriptionStore,
                vpnController: vpnController,
                telemetry: vpnController.telemetry,
                settingsStore: settingsStore,
                speedTestController: speedTestController,
                updateController: updateController,
                onSelectPage: { page in
                    selectedPage = page
                },
                onOpenUpdates: {
                    selectedSettingsTab = .general
                    selectedPage = .settings
                    updateController.checkForUpdates(userInitiated: true)
                }
            )
        }
    }

    private var menuBarSymbol: String {
        if speedTestController.isRunning {
            return "speedometer"
        }
        switch vpnController.connectionState {
        case .connected:
            return "shield.checkered"
        case .connecting, .disconnecting:
            return "arrow.triangle.2.circlepath"
        default:
            return "shield.lefthalf.filled"
        }
    }
}

private struct VPNMenuBarContent: View {
    @ObservedObject var subscriptionStore: SubscriptionStore
    @ObservedObject var vpnController: VPNConnectionController
    @ObservedObject var telemetry: TunnelTelemetryMonitor
    @ObservedObject var settingsStore: AppSettingsStore
    @ObservedObject var speedTestController: SpeedTestController
    @ObservedObject var updateController: AppUpdateController
    let onSelectPage: (AppPage) -> Void
    let onOpenUpdates: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("趣多多 · \(vpnController.connectionState.statusTitle)")

        if vpnController.connectionState.isConnected && telemetry.isStreaming {
            Text("速率 ↓ \(TrafficFormat.rate(telemetry.downlinkBytesPerSec)) · ↑ \(TrafficFormat.rate(telemetry.uplinkBytesPerSec))")
            Text("流量 ↓ \(TrafficFormat.bytes(telemetry.downlinkTotalBytes)) · ↑ \(TrafficFormat.bytes(telemetry.uplinkTotalBytes))")
        }

        if speedTestController.isRunning {
            Text("测速中：\(speedTestController.autoBenchmarkProgressText ?? speedTestController.latencyProbeProgressText ?? speedTestController.phase.statusText)")
            Button("停止当前测速") {
                speedTestController.cancelCurrentRun()
            }
        } else if let best = speedTestController.recommendedBestScore {
            Text("最优推荐：\(best.nodeTag)（\(best.roundedScore)分）")
            if best.id != subscriptionStore.selectedNodeID {
                Button("切换至最优节点（\(best.protocolKind.badgeTitle)）") {
                    subscriptionStore.selectNode(best.id)
                }
            }
        }

        if !subscriptionStore.supportedNodes.isEmpty && !speedTestController.isRunning {
            Button("立即优选最优节点") {
                speedTestController.triggerManualAutoBenchmark(
                    settings: settingsStore.autoBenchmark,
                    subscriptionStore: subscriptionStore,
                    vpnController: vpnController
                )
            }
        }

        if let node = subscriptionStore.selectedNode {
            Text("当前节点：\(node.tag)（\(node.protocolKind.badgeTitle)）")
        } else {
            Text("当前节点：未导入或无可选节点")
        }

        Button(vpnController.connectionState.isConnected ? "断开 VPN" : "连接 VPN") {
            vpnController.toggleConnection(
                node: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
        }
        .disabled(
            subscriptionStore.selectedNode == nil
                || vpnController.connectionState.isTransitioning
                || speedTestController.isRunning
        )

        if settingsStore.options.localProxyEnabled {
            Button("复制终端代理命令（:\(settingsStore.options.localProxyPort)）") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(settingsStore.options.shellExportCommand, forType: .string)
            }
        }

        Divider()

        ForEach(VPNRoutingMode.allCases) { mode in
            Button {
                vpnController.setRoutingMode(
                    mode,
                    currentNode: subscriptionStore.selectedNode,
                    panelHost: subscriptionStore.activeSubscription?.source.host
                )
            } label: {
                Text(mode == vpnController.routingMode ? "✓ \(mode.displayName)" : mode.displayName)
            }
        }

        if !subscriptionStore.supportedNodes.isEmpty {
            Menu("切换节点（\(subscriptionStore.supportedNodes.count)）") {
                ForEach(subscriptionStore.supportedNodes) { node in
                    Button {
                        subscriptionStore.selectNode(node.id)
                    } label: {
                        Text(menuNodeTitle(for: node))
                    }
                }
            }
        }

        Divider()

        Button("打开趣多多主窗口") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button("规则与诊断日志") {
            onSelectPage(.settings)
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button(
            updateController.state.availableRelease.map { "发现新版本 v\($0.normalizedVersion)…" }
                ?? "检查软件更新…"
        ) {
            onOpenUpdates()
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button("退出趣多多") {
            speedTestController.shutdownForAppTermination()
            vpnController.shutdownTelemetry()
            NSApplication.shared.terminate(nil)
        }
    }

    private func menuNodeTitle(for node: SubscriptionNode) -> String {
        let prefix = subscriptionStore.selectedNodeID == node.id ? "✓ " : ""
        let latencySuffix: String
        if case .measured(let ms) = speedTestController.nodeLatencies[node.id] {
            latencySuffix = " · \(ms)ms"
        } else {
            latencySuffix = ""
        }
        return "\(prefix)\(node.tag) · \(node.protocolKind.badgeTitle)\(latencySuffix)"
    }
}
