import Darwin
import Foundation
import Libbox
import Network
import NetworkExtension
import OSLog

enum TunnelError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

final class StringArrayIterator: NSObject, LibboxStringIteratorProtocol {
    private let values: [String]
    private var index = 0

    init(_ values: [String]) {
        self.values = values
    }

    func hasNext() -> Bool {
        index < values.count
    }

    func len() -> Int32 {
        Int32(values.count)
    }

    func next() -> String {
        guard index < values.count else { return "" }
        let value = values[index]
        index += 1
        return value
    }
}

final class NetworkInterfaceArrayIterator: NSObject, LibboxNetworkInterfaceIteratorProtocol {
    private let values: [LibboxNetworkInterface]
    private var index = 0

    init(_ values: [LibboxNetworkInterface]) {
        self.values = values
    }

    func hasNext() -> Bool {
        index < values.count
    }

    func next() -> LibboxNetworkInterface? {
        guard index < values.count else { return nil }
        let value = values[index]
        index += 1
        return value
    }
}

final class TunnelPlatformInterface: NSObject, LibboxPlatformInterfaceProtocol {
    private weak var tunnel: NEPacketTunnelProvider?
    private let logger = Logger(subsystem: "com.ruiange.quduoduo.PacketTunnel", category: "Platform")
    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "com.ruiange.quduoduo.path-monitor")

    private var pathMonitor: NWPathMonitor?
    private var lastNetworkSettings: NEPacketTunnelNetworkSettings?
    private var serviceReady = false
    private var settingsGeneration: UInt64 = 0
    private var settingsChangesInFlight = 0
    private var settingsConfirmed = false
    private var myInterfaces: Set<String> = []

    init(tunnel: NEPacketTunnelProvider) {
        self.tunnel = tunnel
    }

    func reset() {
        lock.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        lastNetworkSettings = nil
        serviceReady = false
        settingsGeneration &+= 1
        settingsConfirmed = false
        myInterfaces.removeAll()
        lock.unlock()
        monitor?.cancel()
    }

    func localDNSTransport() -> (any LibboxLocalDNSTransportProtocol)? {
        nil
    }

    func usePlatformAutoDetectControl() -> Bool {
        false
    }

    func autoDetectControl(_ fd: Int32) throws {
    }

    func underNetworkExtension() -> Bool {
        true
    }

    func includeAllNetworks() -> Bool {
        false
    }

    func readWIFIState() -> LibboxWIFIState? {
        nil
    }

    func registerMyInterface(_ name: String?) {
        guard let name, !name.isEmpty else { return }
        lock.lock()
        myInterfaces.insert(name)
        lock.unlock()
    }

    func setServiceReady(_ ready: Bool) {
        lock.lock()
        serviceReady = ready
        lock.unlock()
    }

    /// Report only host routes installed in the current NE session. A domain or a
    /// routing rule inside sing-box alone cannot bypass the macOS tunnel.
    func appliedExcludedHosts() -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        guard serviceReady, settingsConfirmed, settingsChangesInFlight == 0,
              let settings = lastNetworkSettings else { return nil }
        let ipv4 = (settings.ipv4Settings?.excludedRoutes ?? [])
            .filter { $0.destinationSubnetMask == "255.255.255.255" }.map(\.destinationAddress)
        let ipv6 = (settings.ipv6Settings?.excludedRoutes ?? [])
            .filter { $0.destinationNetworkPrefixLength.intValue == 128 }.map(\.destinationAddress)
        return ipv4 + ipv6
    }

    private func beginSettingsChange() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        settingsGeneration &+= 1
        settingsChangesInFlight += 1
        settingsConfirmed = false
        return settingsGeneration
    }

    private func finishSettingsChange(
        _ settings: NEPacketTunnelNetworkSettings,
        generation: UInt64,
        error: Error?
    ) {
        lock.lock()
        defer { lock.unlock() }
        settingsChangesInFlight = max(0, settingsChangesInFlight - 1)
        // Confirm only when this update is still the latest generation and no other
        // overlapping setTunnelNetworkSettings call remains in flight.
        if error == nil && generation == settingsGeneration && settingsChangesInFlight == 0 {
            lastNetworkSettings = settings
            settingsConfirmed = true
        } else if generation == settingsGeneration {
            settingsConfirmed = false
        }
    }

    func clearDNSCache() {
        lock.lock()
        let canClear = serviceReady && settingsChangesInFlight == 0
        let settings = canClear ? lastNetworkSettings : nil
        lock.unlock()
        guard let tunnel, let settings else { return }

        let semaphore = DispatchSemaphore(value: 0)
        let generation = beginSettingsChange()
        tunnel.setTunnelNetworkSettings(nil) { [weak self, weak tunnel] clearError in
            guard let self else {
                semaphore.signal()
                return
            }
            if let clearError {
                self.finishSettingsChange(settings, generation: generation, error: clearError)
                semaphore.signal()
                return
            }
            guard let tunnel else {
                self.finishSettingsChange(settings, generation: generation, error: TunnelError.message("VPN 扩展实例已释放"))
                semaphore.signal()
                return
            }
            tunnel.setTunnelNetworkSettings(settings) { [weak self] error in
                self?.finishSettingsChange(settings, generation: generation, error: error)
                semaphore.signal()
            }
        }
        _ = semaphore.wait(timeout: .now() + 3)
    }

    func openTun(_ options: (any LibboxTunOptionsProtocol)?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        guard let tunnel else {
            throw TunnelError.message("VPN 扩展实例已释放")
        }
        guard let options else {
            throw TunnelError.message("缺少 TUN 配置参数")
        }

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let mtu = options.getMTU()
        if mtu > 0 {
            settings.mtu = NSNumber(value: mtu)
        }

        let autoRoute = options.getAutoRoute()

        let inet4Prefixes = collectPrefixes(options.getInet4Address())
        if !inet4Prefixes.isEmpty {
            let addresses = inet4Prefixes.map { $0.address() }
            let masks = inet4Prefixes.map { $0.mask() }
            let ipv4Settings = NEIPv4Settings(addresses: addresses, subnetMasks: masks)

            if autoRoute {
                let explicitRoutes = collectPrefixes(options.getInet4RouteAddress())
                let rangeRoutes = collectPrefixes(options.getInet4RouteRange())
                let includedSource = !explicitRoutes.isEmpty ? explicitRoutes : rangeRoutes

                if includedSource.isEmpty {
                    ipv4Settings.includedRoutes = [NEIPv4Route.default()]
                } else {
                    ipv4Settings.includedRoutes = includedSource.map {
                        NEIPv4Route(destinationAddress: $0.address(), subnetMask: $0.mask())
                    }
                }

                let excluded = collectPrefixes(options.getInet4RouteExcludeAddress())
                if !excluded.isEmpty {
                    ipv4Settings.excludedRoutes = excluded.map {
                        NEIPv4Route(destinationAddress: $0.address(), subnetMask: $0.mask())
                    }
                }
            }
            settings.ipv4Settings = ipv4Settings
        }

        let inet6Prefixes = collectPrefixes(options.getInet6Address())
        if !inet6Prefixes.isEmpty {
            let addresses = inet6Prefixes.map { $0.address() }
            let prefixLengths = inet6Prefixes.map { NSNumber(value: $0.prefix()) }
            let ipv6Settings = NEIPv6Settings(addresses: addresses, networkPrefixLengths: prefixLengths)

            if autoRoute {
                let explicitRoutes = collectPrefixes(options.getInet6RouteAddress())
                let rangeRoutes = collectPrefixes(options.getInet6RouteRange())
                let includedSource = !explicitRoutes.isEmpty ? explicitRoutes : rangeRoutes

                if includedSource.isEmpty {
                    ipv6Settings.includedRoutes = [NEIPv6Route.default()]
                } else {
                    ipv6Settings.includedRoutes = includedSource.map {
                        NEIPv6Route(
                            destinationAddress: $0.address(),
                            networkPrefixLength: NSNumber(value: $0.prefix())
                        )
                    }
                }

                let excluded = collectPrefixes(options.getInet6RouteExcludeAddress())
                if !excluded.isEmpty {
                    ipv6Settings.excludedRoutes = excluded.map {
                        NEIPv6Route(
                            destinationAddress: $0.address(),
                            networkPrefixLength: NSNumber(value: $0.prefix())
                        )
                    }
                }
            }
            settings.ipv6Settings = ipv6Settings
        }

        let dnsIterator = try options.getDNSServerAddress()
        let dnsServers = collectStrings(dnsIterator)
        if !dnsServers.isEmpty {
            let dnsSettings = NEDNSSettings(servers: dnsServers)
            dnsSettings.matchDomains = [""]
            settings.dnsSettings = dnsSettings
        }

        let semaphore = DispatchSemaphore(value: 0)
        var applyError: Error?
        let generation = beginSettingsChange()
        tunnel.setTunnelNetworkSettings(settings) { error in
            applyError = error
            semaphore.signal()
        }
        semaphore.wait()
        finishSettingsChange(settings, generation: generation, error: applyError)
        if let applyError {
            throw applyError
        }

        var tunFd: Int32 = -1
        if let fd = tunnel.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd >= 0 {
            tunFd = fd
        } else {
            tunFd = LibboxGetTunnelFileDescriptor()
        }

        guard tunFd >= 0 else {
            throw TunnelError.message("无法获取系统 utun 文件描述符")
        }

        ret0_?.pointee = tunFd
        logger.info("Opened macOS Packet Tunnel utun fd=\(tunFd)")
    }

    func startDefaultInterfaceMonitor(_ listener: (any LibboxInterfaceUpdateListenerProtocol)?) throws {
        guard let listener else { return }

        let monitor = NWPathMonitor()
        let initialSignal = DispatchSemaphore(value: 0)
        var signaled = false

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.notifyDefaultInterface(path: path, listener: listener)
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
        lock.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        lock.unlock()
        monitor?.cancel()
    }

    func getInterfaces() throws -> any LibboxNetworkInterfaceIteratorProtocol {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            throw TunnelError.message("枚举系统网络接口失败")
        }
        defer { freeifaddrs(ifaddrPointer) }

        struct Builder {
            let name: String
            let index: Int32
            let flags: Int32
            let mtu: Int32
            let type: Int32
            var addresses: [String] = []
        }

        var map: [String: Builder] = [:]
        var orderedNames: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let current = cursor {
            let ifa = current.pointee
            let name = String(cString: ifa.ifa_name)
            let ifIndex = Int32(if_nametoindex(ifa.ifa_name))

            if map[name] == nil && ifIndex > 0 {
                orderedNames.append(name)
                map[name] = Builder(
                    name: name,
                    index: ifIndex,
                    flags: Int32(bitPattern: ifa.ifa_flags),
                    mtu: Self.queryMTU(interfaceName: name),
                    type: Self.guessInterfaceType(name: name)
                )
            }

            if let addrPtr = ifa.ifa_addr,
               let maskPtr = ifa.ifa_netmask,
               let cidr = Self.formatCIDR(address: addrPtr, netmask: maskPtr) {
                map[name]?.addresses.append(cidr)
            }

            cursor = ifa.ifa_next
        }

        var result: [LibboxNetworkInterface] = []
        for name in orderedNames {
            guard let item = map[name], !item.addresses.isEmpty else { continue }
            let boxIface = LibboxNetworkInterface()
            boxIface.index = item.index
            boxIface.mtu = item.mtu
            boxIface.name = item.name
            boxIface.flags = item.flags
            boxIface.type = item.type
            boxIface.addresses = StringArrayIterator(item.addresses)
            boxIface.dnsServer = StringArrayIterator([])
            boxIface.gateway = StringArrayIterator([])
            boxIface.metered = false
            result.append(boxIface)
        }

        return NetworkInterfaceArrayIterator(result)
    }

    func findConnectionOwner(
        _ ipProtocol: Int32,
        sourceAddress: String?,
        sourcePort: Int32,
        destinationAddress: String?,
        destinationPort: Int32
    ) throws -> LibboxConnectionOwner {
        throw TunnelError.message("unsupported")
    }

    func send(_ notification: LibboxNotification?) throws {
    }

    func cancelNotification(_ identifier: String?, typeID: Int32) throws {
    }

    func startNeighborMonitor(_ listener: (any LibboxNeighborUpdateListenerProtocol)?) throws {
    }

    func closeNeighborMonitor(_ listener: (any LibboxNeighborUpdateListenerProtocol)?) throws {
    }

    func usePlatformShell() -> Bool {
        false
    }

    func checkPlatformShell() throws {
        throw TunnelError.message("unsupported")
    }

    func openShellSession(
        _ user: LibboxPlatformUser?,
        command: String?,
        environ: (any LibboxStringIteratorProtocol)?,
        term: String?,
        rows: Int32,
        cols: Int32
    ) throws -> any LibboxShellSessionProtocol {
        throw TunnelError.message("unsupported")
    }

    func lookupUser(_ username: String?) throws -> LibboxPlatformUser {
        throw TunnelError.message("unsupported")
    }

    func lookupSFTPServer(_ error: NSErrorPointer) -> String {
        error?.pointee = TunnelError.message("unsupported") as NSError
        return ""
    }

    func readSystemSSHHostKey(_ error: NSErrorPointer) -> String {
        error?.pointee = TunnelError.message("unsupported") as NSError
        return ""
    }

    func tailscaleHostname() -> String {
        ""
    }

    func usePlatformBridge() -> Bool {
        false
    }

    func createBridge(_ options: LibboxBridgeOptions?) throws -> any LibboxBridgeSessionProtocol {
        throw TunnelError.message("unsupported")
    }

    private func notifyDefaultInterface(
        path: Network.NWPath,
        listener: any LibboxInterfaceUpdateListenerProtocol
    ) {
        lock.lock()
        let excluded = myInterfaces
        lock.unlock()

        guard path.status == .satisfied else {
            listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
            return
        }

        let candidate = path.availableInterfaces.first { iface in
            !excluded.contains(iface.name) && !iface.name.hasPrefix("utun")
        }

        if let candidate {
            listener.updateDefaultInterface(
                candidate.name,
                interfaceIndex: Int32(candidate.index),
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
            listener.updateNetworkPath("\(candidate.name):\(path.status)")
        } else {
            listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
        }
    }

    private func collectPrefixes(_ iterator: (any LibboxRoutePrefixIteratorProtocol)?) -> [LibboxRoutePrefix] {
        guard let iterator else { return [] }
        var items: [LibboxRoutePrefix] = []
        while iterator.hasNext() {
            if let next = iterator.next() {
                items.append(next)
            }
        }
        return items
    }

    private func collectStrings(_ iterator: (any LibboxStringIteratorProtocol)?) -> [String] {
        guard let iterator else { return [] }
        var items: [String] = []
        while iterator.hasNext() {
            items.append(iterator.next())
        }
        return items
    }

    private static func guessInterfaceType(name: String) -> Int32 {
        if name.hasPrefix("en") {
            return LibboxInterfaceTypeWIFI
        }
        if name.hasPrefix("pdp_ip") {
            return LibboxInterfaceTypeCellular
        }
        return LibboxInterfaceTypeOther
    }

    private static func queryMTU(interfaceName: String) -> Int32 {
        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else { return 1500 }
        defer { close(sock) }

        var ifr = ifreq()
        let utf8 = Array(interfaceName.utf8)
        withUnsafeMutableBytes(of: &ifr.ifr_name) { rawBuffer in
            let limit = min(utf8.count, rawBuffer.count - 1)
            for idx in 0..<limit {
                rawBuffer[idx] = utf8[idx]
            }
        }
        if ioctl(sock, 0xC0206933, &ifr) == 0 {
            return max(576, ifr.ifr_ifru.ifru_mtu)
        }
        return 1500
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
            guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                return nil
            }
            let ip = String(cString: buffer)
            let prefix = UInt32(bigEndian: mask.s_addr).nonzeroBitCount
            return "\(ip)/\(prefix)"

        case AF_INET6:
            var addr = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                return nil
            }
            let ip = String(cString: buffer)
            let prefix = withUnsafeBytes(of: mask) { bytes in
                bytes.reduce(0) { $0 + $1.nonzeroBitCount }
            }
            return "\(ip)/\(prefix)"

        default:
            return nil
        }
    }
}
