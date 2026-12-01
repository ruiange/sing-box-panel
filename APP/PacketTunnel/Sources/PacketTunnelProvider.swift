import Foundation
import Libbox
import NetworkExtension
import OSLog

final class PacketTunnelProvider: NEPacketTunnelProvider, LibboxCommandServerHandlerProtocol {
    private let logger = Logger(subsystem: "com.ruiange.quduoduo.PacketTunnel", category: "Provider")
    private let lifecycleLock = NSLock()
    private var commandServer: LibboxCommandServer?
    private var platformInterface: TunnelPlatformInterface?

    override func startTunnel(options: [String: NSObject]?) async throws {
        SharedTunnelContainer.writeLastTunnelError(nil)

        do {
            let basePath = try SharedTunnelContainer.socketBaseDirectoryURL().path
            let workingPath = try SharedTunnelContainer.workingDirectoryURL().path
            let tempPath = try SharedTunnelContainer.tempDirectoryURL().path

            let setupOptions = LibboxSetupOptions()
            setupOptions.basePath = basePath
            setupOptions.workingPath = workingPath
            setupOptions.tempPath = tempPath
            setupOptions.logMaxLines = 300
            setupOptions.crashReportSource = "PacketTunnel"
            setupOptions.appVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "14"
            setupOptions.appMarketingVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.14"

            var setupError: NSError?
            guard LibboxSetup(setupOptions, &setupError) else {
                throw setupError ?? TunnelError.message("初始化 Libbox 运行环境失败")
            }

            let configContent = try SharedTunnelContainer.readActiveConfigString()

            let platform = TunnelPlatformInterface(tunnel: self)
            var serverError: NSError?
            guard let server = LibboxNewCommandServer(self, platform, &serverError) else {
                throw serverError ?? TunnelError.message("创建 Libbox 核心服务失败")
            }

            self.platformInterface = platform
            self.commandServer = server

            // Expose local App Group Unix socket (`command.sock`) for live traffic stats & logs.
            // Failure is non-fatal so VPN startup stays reliable even under unusual path limits.
            do {
                try server.start()
            } catch {
                logger.warning("Libbox command socket server failed to bind; continuing without live telemetry")
            }

            let overrideOptions = LibboxOverrideOptions()
            try server.startOrReloadService(configContent, options: overrideOptions)
            platform.setServiceReady(true)
            logger.info("PacketTunnel started with Libbox \(LibboxVersion(), privacy: .public)")
        } catch {
            let sanitized = Self.sanitizeTunnelError(error)
            SharedTunnelContainer.writeLastTunnelError(sanitized)
            teardown()
            logger.error("PacketTunnel failed to start")
            throw TunnelError.message(sanitized)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        logger.info("PacketTunnel stopping: reason=\(reason.rawValue)")
        teardown()
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        guard let command = String(data: messageData, encoding: .utf8) else {
            return nil
        }

        if command == SharedTunnelContainer.excludedHostsMessage {
            guard let hosts = platformInterface?.appliedExcludedHosts() else { return nil }
            return try? JSONEncoder().encode(hosts)
        }

        if command == "reload" {
            do {
                try reloadActiveConfig()
                return Data("ok".utf8)
            } catch {
                let sanitized = Self.sanitizeTunnelError(error)
                SharedTunnelContainer.writeLastTunnelError(sanitized)
                logger.error("PacketTunnel hot-reload failed")
                return Data("err".utf8)
            }
        }

        return nil
    }

    override func sleep() async {
        commandServer?.pause()
    }

    override func wake() {
        commandServer?.wakeNow()
        commandServer?.resetNetwork()
    }

    // MARK: - LibboxCommandServerHandlerProtocol

    func serviceStop() throws {
        cancelTunnelWithError(nil)
    }

    func serviceReload() throws {
        try reloadActiveConfig()
    }

    func getSystemProxyStatus() throws -> LibboxSystemProxyStatus {
        let status = LibboxSystemProxyStatus()
        status.available = false
        status.enabled = false
        return status
    }

    func setSystemProxyEnabled(_ enabled: Bool) throws {
    }

    func triggerNativeCrash() throws {
        throw TunnelError.message("unsupported")
    }

    func writeDebugMessage(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        logger.debug("libbox: \(message, privacy: .private)")
    }

    func connectSSHAgent(_ ret0_: UnsafeMutablePointer<Int32>?) throws {
        throw TunnelError.message("unsupported")
    }

    // MARK: - Helpers

    private func reloadActiveConfig() throws {
        try lifecycleLock.withLock {
            platformInterface?.setServiceReady(false)
            guard let server = commandServer else {
                throw TunnelError.message("核心服务尚未启动")
            }
            let configContent = try SharedTunnelContainer.readActiveConfigString()
            let overrideOptions = LibboxOverrideOptions()
            try server.startOrReloadService(configContent, options: overrideOptions)
            platformInterface?.setServiceReady(true)
            SharedTunnelContainer.writeLastTunnelError(nil)
            logger.info("PacketTunnel reloaded sing-box config")
        }
    }

    private func teardown() {
        lifecycleLock.withLock {
            platformInterface?.setServiceReady(false)
            try? commandServer?.closeService()
            commandServer?.close()
            commandServer = nil
            platformInterface?.reset()
            platformInterface = nil
        }
    }

    private static func sanitizeTunnelError(_ error: Error) -> String {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return "启动 VPN 隧道失败，请检查节点配置与网络连接"
        }
        return raw.count > 260 ? String(raw.prefix(260)) + "…" : raw
    }
}
