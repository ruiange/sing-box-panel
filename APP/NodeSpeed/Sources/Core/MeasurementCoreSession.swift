import Darwin
import Foundation
import Libbox
import Network
import OSLog

enum MeasurementCoreError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

/// Manages an isolated, in-process Darwin `Libbox` loopback proxy (`127.0.0.1:<freePort>`)
/// for measuring a specific node without creating a TUN interface or modifying system routes.
final class MeasurementCoreSession {
    private let logger = Logger(subsystem: "com.ruiange.quduoduo", category: "MeasureCore")
    private let stateLock = NSLock()

    private var commandServer: LibboxCommandServer?
    private var platformInterface: MeasurementPlatformInterface?
    private var handler: MeasurementServerHandler?
    private var activePort: Int?

    deinit {
        stop()
    }

    func start(node: SubscriptionNode) async throws -> Int {
        stop()

        try MainAppLibboxBootstrap.ensureInitialized()

        let startCandidate = Int32.random(in: 22000...48000)
        var portValue: Int32 = 0
        var portError: NSError?
        guard LibboxAvailablePort(startCandidate, &portValue, &portError), portValue > 0 else {
            throw MeasurementCoreError.message("无法分配本地空闲测速端口")
        }
        let listenPort = Int(portValue)
        let configJSON = try SingBoxConfigBuilder.buildMeasurementConfig(
            node: node,
            listenPort: listenPort
        )

        let platform = MeasurementPlatformInterface()
        let serverHandler = MeasurementServerHandler(logger: logger)

        var serverError: NSError?
        guard let server = LibboxNewCommandServer(serverHandler, platform, &serverError) else {
            throw serverError ?? MeasurementCoreError.message("创建本地测速核心失败")
        }

        storeActiveSession(
            platform: platform,
            handler: serverHandler,
            server: server,
            port: listenPort
        )

        do {
            let overrideOptions = LibboxOverrideOptions()
            try server.startOrReloadService(configJSON, options: overrideOptions)
        } catch {
            stop()
            let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            throw MeasurementCoreError.message(
                detail.isEmpty ? "启动节点测速核心失败" : "启动节点测速核心失败：\(detail)"
            )
        }

        let ready = await Self.waitForLoopbackPortReady(port: listenPort, timeoutSeconds: 3.0)
        guard ready else {
            stop()
            throw MeasurementCoreError.message("本地测速代理端口（127.0.0.1:\(listenPort)）启动超时")
        }

        logger.info("Started measurement core on loopback port \(listenPort) for protocol \(node.protocolKind.displayName, privacy: .public)")
        return listenPort
    }

    func stop() {
        stateLock.lock()
        let server = commandServer
        let platform = platformInterface
        commandServer = nil
        platformInterface = nil
        handler = nil
        activePort = nil
        stateLock.unlock()

        try? server?.closeService()
        server?.close()
        platform?.reset()
    }

    private func storeActiveSession(
        platform: MeasurementPlatformInterface,
        handler: MeasurementServerHandler,
        server: LibboxCommandServer,
        port: Int
    ) {
        stateLock.withLock {
            self.platformInterface = platform
            self.handler = handler
            self.commandServer = server
            self.activePort = port
        }
    }

    private static func waitForLoopbackPortReady(port: Int, timeoutSeconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if canConnectLoopback(port: port) {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    private static func canConnectLoopback(port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}

private final class MeasurementServerHandler: NSObject, LibboxCommandServerHandlerProtocol {
    private let logger: Logger

    init(logger: Logger) {
        self.logger = logger
    }

    func serviceStop() throws {}
    func serviceReload() throws {}

    func getSystemProxyStatus() throws -> LibboxSystemProxyStatus {
        let status = LibboxSystemProxyStatus()
        status.available = false
        status.enabled = false
        return status
    }

    func setSystemProxyEnabled(_ enabled: Bool) throws {}

    func triggerNativeCrash() throws {
        throw MeasurementCoreError.message("unsupported")
    }

    func writeDebugMessage(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        logger.debug("measure-libbox: \(message, privacy: .private)")
    }

    func connectSSHAgent(_ ret0_: UnsafeMutablePointer<Int32>?) throws {
        throw MeasurementCoreError.message("unsupported")
    }
}

private final class MeasureStringIterator: NSObject, LibboxStringIteratorProtocol {
    private let values: [String]
    private var index = 0

    init(_ values: [String]) {
        self.values = values
    }

    func hasNext() -> Bool { index < values.count }
    func len() -> Int32 { Int32(values.count) }
    func next() -> String {
        guard index < values.count else { return "" }
        defer { index += 1 }
        return values[index]
    }
}

private final class MeasureInterfaceIterator: NSObject, LibboxNetworkInterfaceIteratorProtocol {
    private let values: [LibboxNetworkInterface]
    private var index = 0

    init(_ values: [LibboxNetworkInterface]) {
        self.values = values
    }

    func hasNext() -> Bool { index < values.count }
    func next() -> LibboxNetworkInterface? {
        guard index < values.count else { return nil }
        defer { index += 1 }
        return values[index]
    }
}

private final class MeasurementPlatformInterface: NSObject, LibboxPlatformInterfaceProtocol {
    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "com.ruiange.quduoduo.measure-path-monitor")
    private var pathMonitor: NWPathMonitor?

    func reset() {
        lock.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        lock.unlock()
        monitor?.cancel()
    }

    func localDNSTransport() -> (any LibboxLocalDNSTransportProtocol)? { nil }
    func usePlatformAutoDetectControl() -> Bool { false }
    func autoDetectControl(_ fd: Int32) throws {}
    func underNetworkExtension() -> Bool { false }
    func includeAllNetworks() -> Bool { false }
    func readWIFIState() -> LibboxWIFIState? { nil }
    func registerMyInterface(_ name: String?) {}
    func clearDNSCache() {}

    func openTun(_ options: (any LibboxTunOptionsProtocol)?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        throw MeasurementCoreError.message("测速核心不使用 TUN 接口")
    }

    func startDefaultInterfaceMonitor(_ listener: (any LibboxInterfaceUpdateListenerProtocol)?) throws {
        guard let listener else { return }
        let monitor = NWPathMonitor()
        let initialSignal = DispatchSemaphore(value: 0)
        var signaled = false

        monitor.pathUpdateHandler = { path in
            if path.status == .satisfied,
               let iface = path.availableInterfaces.first(where: { !$0.name.hasPrefix("utun") })
                    ?? path.availableInterfaces.first {
                listener.updateDefaultInterface(
                    iface.name,
                    interfaceIndex: Int32(iface.index),
                    isExpensive: path.isExpensive,
                    isConstrained: path.isConstrained
                )
            } else {
                listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
            }
            if !signaled {
                signaled = true
                initialSignal.signal()
            }
        }

        lock.lock()
        pathMonitor?.cancel()
        pathMonitor = monitor
        lock.unlock()

        monitor.start(queue: monitorQueue)
        _ = initialSignal.wait(timeout: .now() + 2)
    }

    func closeDefaultInterfaceMonitor(_ listener: (any LibboxInterfaceUpdateListenerProtocol)?) throws {
        reset()
    }

    func getInterfaces() throws -> any LibboxNetworkInterfaceIteratorProtocol {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return MeasureInterfaceIterator([])
        }
        defer { freeifaddrs(ifaddrPointer) }

        struct Builder {
            let name: String
            let index: Int32
            let flags: Int32
            var addresses: [String] = []
        }

        var map: [String: Builder] = [:]
        var ordered: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let current = cursor {
            let ifa = current.pointee
            let name = String(cString: ifa.ifa_name)
            let ifIndex = Int32(if_nametoindex(ifa.ifa_name))
            if map[name] == nil && ifIndex > 0 {
                ordered.append(name)
                map[name] = Builder(name: name, index: ifIndex, flags: Int32(bitPattern: ifa.ifa_flags))
            }
            if let addrPtr = ifa.ifa_addr,
               let maskPtr = ifa.ifa_netmask,
               let cidr = Self.formatCIDR(address: addrPtr, netmask: maskPtr) {
                map[name]?.addresses.append(cidr)
            }
            cursor = ifa.ifa_next
        }

        var result: [LibboxNetworkInterface] = []
        for name in ordered {
            guard let item = map[name], !item.addresses.isEmpty else { continue }
            let boxIface = LibboxNetworkInterface()
            boxIface.index = item.index
            boxIface.mtu = 1500
            boxIface.name = item.name
            boxIface.flags = item.flags
            boxIface.type = name.hasPrefix("en") ? LibboxInterfaceTypeWIFI : LibboxInterfaceTypeOther
            boxIface.addresses = MeasureStringIterator(item.addresses)
            boxIface.dnsServer = MeasureStringIterator([])
            boxIface.gateway = MeasureStringIterator([])
            boxIface.metered = false
            result.append(boxIface)
        }
        return MeasureInterfaceIterator(result)
    }

    func findConnectionOwner(
        _ ipProtocol: Int32,
        sourceAddress: String?,
        sourcePort: Int32,
        destinationAddress: String?,
        destinationPort: Int32
    ) throws -> LibboxConnectionOwner {
        throw MeasurementCoreError.message("unsupported")
    }

    func send(_ notification: LibboxNotification?) throws {}
    func cancelNotification(_ identifier: String?, typeID: Int32) throws {}
    func startNeighborMonitor(_ listener: (any LibboxNeighborUpdateListenerProtocol)?) throws {}
    func closeNeighborMonitor(_ listener: (any LibboxNeighborUpdateListenerProtocol)?) throws {}
    func usePlatformShell() -> Bool { false }
    func checkPlatformShell() throws { throw MeasurementCoreError.message("unsupported") }

    func openShellSession(
        _ user: LibboxPlatformUser?,
        command: String?,
        environ: (any LibboxStringIteratorProtocol)?,
        term: String?,
        rows: Int32,
        cols: Int32
    ) throws -> any LibboxShellSessionProtocol {
        throw MeasurementCoreError.message("unsupported")
    }

    func lookupUser(_ username: String?) throws -> LibboxPlatformUser {
        throw MeasurementCoreError.message("unsupported")
    }

    func lookupSFTPServer(_ error: NSErrorPointer) -> String {
        error?.pointee = MeasurementCoreError.message("unsupported") as NSError
        return ""
    }

    func readSystemSSHHostKey(_ error: NSErrorPointer) -> String {
        error?.pointee = MeasurementCoreError.message("unsupported") as NSError
        return ""
    }

    func tailscaleHostname() -> String { "" }
    func usePlatformBridge() -> Bool { false }

    func createBridge(_ options: LibboxBridgeOptions?) throws -> any LibboxBridgeSessionProtocol {
        throw MeasurementCoreError.message("unsupported")
    }

    private static func formatCIDR(
        address: UnsafeMutablePointer<sockaddr>,
        netmask: UnsafeMutablePointer<sockaddr>
    ) -> String? {
        let family = Int32(address.pointee.sa_family)
        switch family {
        case AF_INET:
            var addr = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
            let prefix = UInt32(bigEndian: mask.s_addr).nonzeroBitCount
            return "\(String(cString: buffer))/\(prefix)"
        case AF_INET6:
            var addr = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
            let prefix = withUnsafeBytes(of: mask) { bytes in bytes.reduce(0) { $0 + $1.nonzeroBitCount } }
            return "\(String(cString: buffer))/\(prefix)"
        default:
            return nil
        }
    }
}
