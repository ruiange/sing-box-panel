import Combine
import Foundation
import NetworkExtension
import OSLog

@MainActor
final class VPNConnectionController: ObservableObject {
    enum MeasurementTunnelState {
        case inactive, connected, unavailable
    }

    private enum PreferenceKeys {
        static let routingMode = "NodeSpeed.vpn.routingMode"
    }

    @Published private(set) var connectionState: VPNConnectionState = .disconnected
    @Published var routingMode: VPNRoutingMode
    @Published private(set) var activeNodeTag: String?
    @Published private(set) var activeProtocolTitle: String?
    @Published private(set) var lastBuiltSummary: VPNConfigSummary?
    @Published private(set) var statusBannerMessage: String?
    @Published private(set) var isTunnelExtensionEmbedded: Bool
    @Published private(set) var hasPendingSettingsReload: Bool = false

    let telemetry = TunnelTelemetryMonitor()

    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "com.ruiange.quduoduo", category: "VPN")
    private var tunnelManager: NETunnelProviderManager?
    private var didLoadTunnelManagers = false
    private var configurationRequestsInFlight = 0
    private var sessionRevision = UUID()
    private var statusObserver: NSObjectProtocol?
    private var runtimeOptions: VPNRuntimeOptions = .default
    private var subscriptionNodeBypassHosts: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: PreferenceKeys.routingMode),
           let mode = VPNRoutingMode(rawValue: saved) {
            self.routingMode = mode
        } else {
            self.routingMode = .rule
        }
        self.isTunnelExtensionEmbedded = Self.detectEmbeddedTunnelExtension()

        if isTunnelExtensionEmbedded {
            Task { [weak self] in
                await self?.loadTunnelManager()
            }
        }
    }

    func updateSubscriptionNodeBypassHosts(_ nodes: [SubscriptionNode]) {
        var hosts: [String] = []
        for node in nodes where node.isSupported {
            for candidate in [node.effectiveDirectServerHost, node.server] {
                if let server = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !server.isEmpty,
                   !hosts.contains(server) {
                    hosts.append(server)
                }
            }
        }
        subscriptionNodeBypassHosts = hosts
    }

    func updateRuntimeOptions(
        _ options: VPNRuntimeOptions,
        currentNode: SubscriptionNode?,
        panelHost: String?,
        markReloadNeeded: Bool = true
    ) {
        let changed = (runtimeOptions != options)
        runtimeOptions = options
        refreshConfigPreview(for: currentNode, panelHost: panelHost)
        if changed && markReloadNeeded && connectionState.isConnected {
            hasPendingSettingsReload = true
        }
    }

    func applySettingsNow(node: SubscriptionNode?, panelHost: String?) {
        hasPendingSettingsReload = false
        guard connectionState.isConnected, let node, node.isSupported else { return }
        Task { [weak self] in
            await self?.connect(node: node, panelHost: panelHost)
        }
    }

    func setRoutingMode(
        _ mode: VPNRoutingMode,
        currentNode: SubscriptionNode?,
        panelHost: String?
    ) {
        guard routingMode != mode else { return }
        routingMode = mode
        defaults.set(mode.rawValue, forKey: PreferenceKeys.routingMode)
        refreshConfigPreview(for: currentNode, panelHost: panelHost)

        if connectionState.isConnected, let currentNode {
            Task { [weak self] in
                await self?.connect(node: currentNode, panelHost: panelHost)
            }
        }
    }

    func refreshConfigPreview(for node: SubscriptionNode?, panelHost: String?) {
        guard let node, node.isSupported else {
            lastBuiltSummary = nil
            return
        }
        if let runtime = try? SingBoxConfigBuilder.build(
            node: node,
            routingMode: routingMode,
            panelBypassHost: panelHost,
            additionalBypassHosts: subscriptionNodeBypassHosts,
            options: runtimeOptions
        ) {
            lastBuiltSummary = runtime.summary
        }
    }

    func handleNodeSelectionChanged(to node: SubscriptionNode?, panelHost: String?) {
        refreshConfigPreview(for: node, panelHost: panelHost)

        if connectionState == .extensionNotInstalled {
            if let node, node.isSupported {
                statusBannerMessage = "已切换为「\(node.tag)」（\(node.protocolKind.badgeTitle)），\(routingMode.displayName)运行配置已更新。"
            } else {
                connectionState = .disconnected
                statusBannerMessage = nil
            }
            return
        }

        if connectionState.isConnected,
           let node,
           node.isSupported,
           activeNodeTag != node.tag {
            Task { [weak self] in
                await self?.connect(node: node, panelHost: panelHost)
            }
        }
    }

    func toggleConnection(node: SubscriptionNode?, panelHost: String?) {
        switch connectionState {
        case .connected, .connecting:
            disconnect()
        case .disconnected, .extensionNotInstalled, .failed:
            Task { [weak self] in
                await self?.connect(node: node, panelHost: panelHost)
            }
        case .disconnecting:
            break
        }
    }

    func connect(node: SubscriptionNode?, panelHost: String?) async {
        sessionRevision = UUID()
        configurationRequestsInFlight += 1
        defer { configurationRequestsInFlight -= 1 }
        guard let node else {
            connectionState = .failed(message: VPNConfigBuildError.noNodeSelected.localizedDescription)
            statusBannerMessage = VPNConfigBuildError.noNodeSelected.localizedDescription
            return
        }

        let runtime: VPNRuntimeConfiguration
        do {
            runtime = try SingBoxConfigBuilder.build(
                node: node,
                routingMode: routingMode,
                panelBypassHost: panelHost,
                additionalBypassHosts: subscriptionNodeBypassHosts,
                options: runtimeOptions
            )
        } catch {
            let message = error.localizedDescription
            connectionState = .failed(message: message)
            statusBannerMessage = message
            return
        }

        lastBuiltSummary = runtime.summary
        activeNodeTag = node.tag
        activeProtocolTitle = node.protocolKind.badgeTitle
        hasPendingSettingsReload = false

        guard isTunnelExtensionEmbedded else {
            connectionState = .extensionNotInstalled
            statusBannerMessage = "已为「\(node.tag)」（\(node.protocolKind.displayName)）生成 sing-box 1.14 \(routingMode.displayName)配置，未检测到嵌入的 PacketTunnel 系统扩展。"
            return
        }

        connectionState = .connecting
        statusBannerMessage = nil

        do {
            SharedTunnelContainer.writeLastTunnelError(nil)
            let localRuleSetDir = try? SharedTunnelContainer.ruleSetDirectoryURL()
            let configToWrite: VPNRuntimeConfiguration
            if let localRuleSetDir {
                configToWrite = try SingBoxConfigBuilder.build(
                    node: node,
                    routingMode: routingMode,
                    panelBypassHost: panelHost,
                    additionalBypassHosts: subscriptionNodeBypassHosts,
                    localRuleSetDirectory: localRuleSetDir,
                    options: runtimeOptions
                )
            } else {
                configToWrite = runtime
            }
            try SharedTunnelContainer.writeActiveConfig(configToWrite.configJSONData)
            lastBuiltSummary = configToWrite.summary

            let manager = try await ensureTunnelManager()
            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = VPNTunnelMetadata.expectedTunnelBundleIdentifier
            proto.serverAddress = node.endpointSummary ?? node.tag
            manager.protocolConfiguration = proto
            manager.localizedDescription = VPNTunnelMetadata.appDisplayName
            manager.isEnabled = true

            try await saveTunnelPreferences(manager)
            try await loadTunnelPreferences(manager)

            if manager.connection.status == .connected,
               let session = manager.connection as? NETunnelProviderSession {
                switch await sendReloadMessage(to: session) {
                case .reloaded:
                    syncFromNEStatus(manager.connection.status, connectedDate: manager.connection.connectedDate)
                    logger.info("Hot-reloaded NEPacketTunnelProvider: mode=\(self.routingMode.rawValue, privacy: .public)")
                    return
                case .failed:
                    let detail = SharedTunnelContainer.readLastTunnelError()
                        ?? "热重载 VPN 配置失败，请检查节点配置后重试。"
                    connectionState = .failed(message: detail)
                    statusBannerMessage = detail
                    telemetry.stopStreaming()
                    manager.connection.stopVPNTunnel()
                    logger.error("PacketTunnel hot-reload returned failure")
                    return
                case .unavailable:
                    if manager.connection.status == .connected {
                        let detail = "热重载 VPN 隧道无响应，请断开后重新连接。"
                        connectionState = .failed(message: detail)
                        statusBannerMessage = detail
                        telemetry.stopStreaming()
                        manager.connection.stopVPNTunnel()
                        logger.error("PacketTunnel hot-reload timed out or unavailable while connected")
                        return
                    }
                }
            }

            try manager.connection.startVPNTunnel(options: [
                "routingMode": routingMode.rawValue as NSString,
                "nodeTag": node.tag as NSString
            ])
            syncFromNEStatus(manager.connection.status, connectedDate: manager.connection.connectedDate)
            logger.info("Requested NEPacketTunnelProvider start: mode=\(self.routingMode.rawValue, privacy: .public)")
        } catch let containerError as SharedTunnelContainerError {
            connectionState = .failed(message: containerError.localizedDescription)
            statusBannerMessage = containerError.localizedDescription
            logger.error("Shared App Group container unavailable when starting VPN")
        } catch {
            let detail = SharedTunnelContainer.readLastTunnelError()
                ?? "启动系统 VPN 扩展失败（\(error.localizedDescription)），请检查开发者签名与系统「网络 → VPN」权限。"
            connectionState = .failed(message: detail)
            statusBannerMessage = detail
            logger.error("Failed to start NEPacketTunnelProvider")
        }
    }

    func disconnect() {
        sessionRevision = UUID()
        hasPendingSettingsReload = false
        telemetry.stopStreaming()
        if let manager = tunnelManager {
            connectionState = .disconnecting
            manager.connection.stopVPNTunnel()
        } else {
            connectionState = .disconnected
            statusBannerMessage = nil
        }
    }

    func shutdownTelemetry() {
        telemetry.stopStreaming(resetMetrics: false)
    }

    /// A restored system tunnel can already be connected before our initial
    /// status notification. Resolve preferences before treating it as inactive.
    func resolveMeasurementTunnelState() async -> MeasurementTunnelState {
        guard isTunnelExtensionEmbedded else { return .inactive }
        if tunnelManager == nil && !didLoadTunnelManagers {
            await loadTunnelManager()
        }
        return measurementTunnelState
    }

    var measurementTunnelState: MeasurementTunnelState {
        guard isTunnelExtensionEmbedded else { return .inactive }
        guard configurationRequestsInFlight == 0,
              connectionState != .connecting, connectionState != .disconnecting else { return .unavailable }
        guard let manager = tunnelManager else { return didLoadTunnelManagers ? .inactive : .unavailable }
        switch manager.connection.status {
        case .connected:
            return connectionState.isConnected ? .connected : .unavailable
        case .disconnected:
            return connectionState.isConnected ? .unavailable : .inactive
        default:
            return .unavailable
        }
    }

    /// Query the live provider. The shared JSON file is the requested configuration
    /// and can already have been replaced before an attempted reload has succeeded.
    func appliedExcludedHostsForMeasurement() async -> [String]? {
        guard measurementTunnelState == .connected,
              let session = tunnelManager?.connection as? NETunnelProviderSession else { return nil }
        let revision = sessionRevision
        let connectedDate = session.connectedDate
        let messages = AsyncStream<Data> { continuation in
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continuation.finish()
            }
            continuation.onTermination = { _ in timeout.cancel() }
            do {
                try session.sendProviderMessage(Data(SharedTunnelContainer.excludedHostsMessage.utf8)) { data in
                    if let data { continuation.yield(data) }
                    continuation.finish()
                }
            } catch {
                continuation.finish()
            }
        }
        for await data in messages {
            guard !Task.isCancelled, sessionRevision == revision,
                  measurementTunnelState == .connected, tunnelManager?.connection === session,
                  session.connectedDate == connectedDate else { return nil }
            return try? JSONDecoder().decode([String].self, from: data)
        }
        return nil
    }

    /// Temporarily pauses our own VPN tunnel before speed measurement to prevent double-hop distortion.
    func suspendForMeasurement() async -> Bool {
        guard connectionState.isConnected || connectionState == .connecting else {
            return false
        }
        disconnect()
        for _ in 0..<40 {
            if measurementTunnelState == .inactive {
                break
            }
            if let manager = tunnelManager,
               manager.connection.status == .disconnected || manager.connection.status == .invalid,
               !connectionState.isConnected && connectionState != .connecting && connectionState != .disconnecting {
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }

    /// Restores our VPN tunnel if it was suspended for measurement.
    func resumeAfterMeasurement(node: SubscriptionNode?, panelHost: String?) async {
        guard let node, node.isSupported, isTunnelExtensionEmbedded else {
            return
        }
        await connect(node: node, panelHost: panelHost)
    }

    private enum ReloadMessageOutcome {
        case reloaded
        case failed
        case unavailable
    }

    private func sendReloadMessage(to session: NETunnelProviderSession) async -> ReloadMessageOutcome {
        let responses = AsyncStream<ReloadMessageOutcome> { continuation in
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                continuation.yield(.unavailable)
                continuation.finish()
            }
            continuation.onTermination = { _ in timeout.cancel() }
            do {
                try session.sendProviderMessage(Data("reload".utf8)) { response in
                    guard let response,
                          let text = String(data: response, encoding: .utf8) else {
                        continuation.yield(.unavailable)
                        continuation.finish()
                        return
                    }
                    if text == "ok" {
                        continuation.yield(.reloaded)
                    } else if text == "err" {
                        continuation.yield(.failed)
                    } else {
                        continuation.yield(.unavailable)
                    }
                    continuation.finish()
                }
            } catch {
                continuation.yield(.unavailable)
                continuation.finish()
            }
        }
        for await outcome in responses {
            return outcome
        }
        return .unavailable
    }

    private func loadTunnelManager() async {
        do {
            let managers = try await loadAllManagers()
            didLoadTunnelManagers = true
            let matched = managers.first { manager in
                (manager.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == VPNTunnelMetadata.expectedTunnelBundleIdentifier
            }
            if tunnelManager == nil, let matched {
                attachManager(matched)
            }
        } catch {
            logger.warning("Could not load existing NETunnelProviderManager preferences")
        }
    }

    private func ensureTunnelManager() async throws -> NETunnelProviderManager {
        if let tunnelManager {
            return tunnelManager
        }
        let managers = try await loadAllManagers()
        didLoadTunnelManagers = true
        if let existing = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?
                .providerBundleIdentifier == VPNTunnelMetadata.expectedTunnelBundleIdentifier
        }) {
            attachManager(existing)
            return existing
        }
        let created = NETunnelProviderManager()
        attachManager(created)
        return created
    }

    private func attachManager(_ manager: NETunnelProviderManager) {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
            self.statusObserver = nil
        }
        tunnelManager = manager
        syncFromNEStatus(manager.connection.status, connectedDate: manager.connection.connectedDate)

        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let current = self.tunnelManager else { return }
                self.syncFromNEStatus(
                    current.connection.status,
                    connectedDate: current.connection.connectedDate
                )
            }
        }
    }

    private func syncFromNEStatus(_ status: NEVPNStatus, connectedDate: Date?) {
        let wasConnecting = (connectionState == .connecting)
        switch status {
        case .connected:
            connectionState = .connected(since: connectedDate ?? Date())
            statusBannerMessage = nil
            telemetry.startStreaming()
        case .connecting, .reasserting:
            connectionState = .connecting
        case .disconnecting:
            connectionState = .disconnecting
            telemetry.stopStreaming()
        case .disconnected, .invalid:
            telemetry.stopStreaming()
            if wasConnecting, let tunnelError = SharedTunnelContainer.readLastTunnelError() {
                connectionState = .failed(message: tunnelError)
                statusBannerMessage = tunnelError
            } else {
                connectionState = .disconnected
            }
        @unknown default:
            telemetry.stopStreaming()
            connectionState = .disconnected
        }
    }

    private func loadAllManagers() async throws -> [NETunnelProviderManager] {
        try await withCheckedThrowingContinuation { continuation in
            NETunnelProviderManager.loadAllFromPreferences { managers, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: managers ?? [])
                }
            }
        }
    }

    private func saveTunnelPreferences(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func loadTunnelPreferences(_ manager: NETunnelProviderManager) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private static func detectEmbeddedTunnelExtension() -> Bool {
        let fm = FileManager.default
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let items = try? fm.contentsOfDirectory(at: plugInsURL, includingPropertiesForKeys: nil),
           items.contains(where: { $0.pathExtension == "appex" }) {
            return true
        }
        let sysExtURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: sysExtURL, includingPropertiesForKeys: nil),
           items.contains(where: { $0.pathExtension == "systemextension" }) {
            return true
        }
        return false
    }
}
