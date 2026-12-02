import Combine
import Foundation
import Libbox
import OSLog

struct TunnelLogLine: Identifiable, Equatable, Sendable {
    enum Level: Int32, Equatable, Sendable {
        case panic = 0
        case fatal = 1
        case error = 2
        case warn = 3
        case info = 4
        case debug = 5
        case trace = 6

        var tag: String {
            switch self {
            case .panic, .fatal: return "FATAL"
            case .error: return "ERROR"
            case .warn: return "WARN"
            case .info: return "INFO"
            case .debug: return "DEBUG"
            case .trace: return "TRACE"
            }
        }
    }

    let id: UUID
    let timestamp: Date
    let level: Level
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), level: Level, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

struct ExitConnectivityCheck: Equatable, Sendable {
    let ip: String
    let country: String?
    let city: String?
    let organization: String?
    let colo: String?
    let latencyMs: Int
    let checkedAt: Date

    var locationSummary: String {
        let parts = [country, city, colo].compactMap { item -> String? in
            guard let s = item?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        return parts.isEmpty ? "未知地区" : parts.joined(separator: " · ")
    }
}

enum TrafficFormat {
    static func rate(_ bytesPerSec: Int64) -> String {
        let val = max(0, Double(bytesPerSec))
        if val < 1024 {
            return String(format: "%.0f B/s", val)
        }
        if val < 1024 * 1024 {
            return String(format: "%.1f KB/s", val / 1024.0)
        }
        return String(format: "%.2f MB/s", val / (1024.0 * 1024.0))
    }

    static func bytes(_ totalBytes: Int64) -> String {
        let val = max(0, Double(totalBytes))
        if val < 1024 {
            return "\(Int(val)) B"
        }
        if val < 1024 * 1024 {
            return String(format: "%.1f KB", val / 1024.0)
        }
        if val < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", val / (1024.0 * 1024.0))
        }
        return String(format: "%.2f GB", val / (1024.0 * 1024.0 * 1024.0))
    }

    static func memory(_ bytes: Int64) -> String {
        let mb = max(0, Double(bytes)) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    static func duration(since start: Date, now: Date = Date()) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// Streams real-time traffic throughput, session totals, memory, connection counts, and sanitized
/// runtime logs from `PacketTunnel`'s `LibboxCommandServer` over the App Group Unix domain socket.
@MainActor
final class TunnelTelemetryMonitor: ObservableObject {
    @Published private(set) var isStreaming: Bool = false
    @Published private(set) var trafficAvailable: Bool = false
    @Published private(set) var uplinkBytesPerSec: Int64 = 0
    @Published private(set) var downlinkBytesPerSec: Int64 = 0
    @Published private(set) var uplinkTotalBytes: Int64 = 0
    @Published private(set) var downlinkTotalBytes: Int64 = 0
    @Published private(set) var connectionsIn: Int32 = 0
    @Published private(set) var connectionsOut: Int32 = 0
    @Published private(set) var memoryBytes: Int64 = 0
    @Published private(set) var recentLogs: [TunnelLogLine] = []

    // Exit IP / live connectivity self-check
    @Published private(set) var isCheckingExit: Bool = false
    @Published private(set) var exitCheckResult: ExitConnectivityCheck?
    @Published private(set) var exitCheckError: String?

    private static let maxLogLines = 300

    private let logger = Logger(subsystem: "com.ruiange.quduoduo", category: "Telemetry")
    private let workQueue = DispatchQueue(label: "com.ruiange.quduoduo.telemetry-ipc")
    private var commandClientBox: SendableCommandClientBox?
    private var bridgeHandler: CommandClientBridge?
    private var connectTask: Task<Void, Never>?
    private var shouldBeConnected = false

    func startStreaming() {
        shouldBeConnected = true
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            // Give PacketTunnel a brief moment to bind command.sock after NE status turns connected.
            for attempt in 0..<6 {
                if Task.isCancelled || !self.shouldBeConnected { return }
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                if Task.isCancelled || !self.shouldBeConnected { return }
                let ok = await self.connectClientOnce()
                if ok { return }
            }
        }
    }

    func stopStreaming(resetMetrics: Bool = true) {
        shouldBeConnected = false
        connectTask?.cancel()
        connectTask = nil

        let oldBox = commandClientBox
        commandClientBox = nil
        bridgeHandler = nil

        if let oldBox {
            workQueue.async {
                try? oldBox.client.disconnect()
            }
        }

        isStreaming = false
        if resetMetrics {
            trafficAvailable = false
            uplinkBytesPerSec = 0
            downlinkBytesPerSec = 0
            uplinkTotalBytes = 0
            downlinkTotalBytes = 0
            connectionsIn = 0
            connectionsOut = 0
            memoryBytes = 0
        }
    }

    func clearLogs() {
        recentLogs = []
        guard let box = commandClientBox else { return }
        workQueue.async {
            try? box.client.clearLogs()
        }
    }

    func closeAllConnections() {
        guard let box = commandClientBox else { return }
        workQueue.async {
            try? box.client.closeConnections()
        }
    }

    func checkExitConnectivity() {
        guard !isCheckingExit else { return }
        isCheckingExit = true
        exitCheckError = nil

        Task { [weak self] in
            guard let self else { return }
            defer { self.isCheckingExit = false }

            guard let url = URL(string: "https://speed.cloudflare.com/meta") else {
                self.exitCheckError = "检测地址无效"
                return
            }

            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 10
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            var request = URLRequest(url: url)
            request.setValue("NodeSpeed/0.4", forHTTPHeaderField: "User-Agent")

            let startNs = DispatchTime.now().uptimeNanoseconds
            do {
                let (data, response) = try await session.data(for: request)
                let elapsedMs = Int((Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0).rounded())
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    self.exitCheckError = "出口检测接口返回异常状态"
                    return
                }
                guard let obj = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                      let ip = obj["clientIp"] as? String, !ip.isEmpty else {
                    self.exitCheckError = "未能解析出口 IP 信息"
                    return
                }
                self.exitCheckResult = ExitConnectivityCheck(
                    ip: ip,
                    country: obj["country"] as? String,
                    city: obj["city"] as? String,
                    organization: obj["asOrganization"] as? String,
                    colo: obj["colo"] as? String,
                    latencyMs: max(1, elapsedMs),
                    checkedAt: Date()
                )
            } catch {
                self.exitCheckError = "出口连通性检测失败：\(error.localizedDescription)"
            }
        }
    }

    func buildSanitizedDiagnosticSummary(
        connectionState: VPNConnectionState,
        routingMode: VPNRoutingMode,
        summary: VPNConfigSummary?,
        options: VPNRuntimeOptions
    ) -> String {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.15"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "15"
        var lines: [String] = [
            "# 趣多多运行诊断摘要（已脱敏）",
            "- 应用版本：\(appVersion) (\(buildNumber))",
            "- sing-box 核心：\(MainAppLibboxBootstrap.coreVersion)",
            "- VPN 状态：\(connectionState.statusTitle)",
            "- 路由模式：\(routingMode.displayName)",
            "- 本地混合代理：\(options.localProxyEnabled ? "127.0.0.1:\(options.localProxyPort)" : "已关闭")",
            "- 远程 DNS：\(options.remoteDNS.displayName)",
            "- 自定义分流规则：\(options.customRules.filter(\.enabled).count) 条已启用"
        ]
        if let summary {
            lines.append("- 当前节点：\(summary.nodeTag)（\(summary.protocolKind.displayName)）")
            if let ep = summary.endpointSummary {
                lines.append("- 节点出口：\(ep)")
            }
        }
        if isStreaming {
            lines.append("- 会话流量：↑ \(TrafficFormat.bytes(uplinkTotalBytes)) / ↓ \(TrafficFormat.bytes(downlinkTotalBytes))")
            lines.append("- 活跃连接：\(connectionsIn) / 内存 \(TrafficFormat.memory(memoryBytes))")
        }
        if let exit = exitCheckResult {
            lines.append("- 出口检测：\(exit.ip) · \(exit.locationSummary) · \(exit.latencyMs) ms")
        }
        if !recentLogs.isEmpty {
            lines.append("")
            lines.append("## 最近运行日志（最多 50 条）")
            for entry in recentLogs.suffix(50) {
                lines.append("[\(entry.level.tag)] \(entry.message)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Private IPC Connect

    private func connectClientOnce() async -> Bool {
        do {
            try MainAppLibboxBootstrap.ensureInitialized()
        } catch {
            logger.warning("Libbox bootstrap failed before telemetry connect")
            return false
        }

        let options = LibboxCommandClientOptions()
        options.statusInterval = 1_000_000_000
        options.addCommand(LibboxCommandStatus)
        options.addCommand(LibboxCommandLog)

        let handler = CommandClientBridge(
            onConnected: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.isStreaming = true
                }
            },
            onDisconnected: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isStreaming = false
                    if self.shouldBeConnected {
                        self.startStreaming()
                    }
                }
            },
            onStatus: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.trafficAvailable = snapshot.trafficAvailable
                    self.uplinkBytesPerSec = snapshot.uplink
                    self.downlinkBytesPerSec = snapshot.downlink
                    self.uplinkTotalBytes = snapshot.uplinkTotal
                    self.downlinkTotalBytes = snapshot.downlinkTotal
                    self.connectionsIn = snapshot.connectionsIn
                    self.connectionsOut = snapshot.connectionsOut
                    self.memoryBytes = snapshot.memory
                }
            },
            onLogs: { [weak self] entries in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.recentLogs.append(contentsOf: entries)
                    if self.recentLogs.count > Self.maxLogLines {
                        self.recentLogs.removeFirst(self.recentLogs.count - Self.maxLogLines)
                    }
                }
            },
            onClearLogs: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.recentLogs = []
                }
            }
        )

        guard let client = LibboxNewCommandClient(handler, options) else {
            return false
        }
        let box = SendableCommandClientBox(client)

        let connected: Bool = await withCheckedContinuation { continuation in
            workQueue.async {
                do {
                    try box.client.connect()
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }

        if connected && shouldBeConnected {
            let previous = commandClientBox
            commandClientBox = box
            bridgeHandler = handler
            if let previous {
                workQueue.async {
                    try? previous.client.disconnect()
                }
            }
            return true
        } else {
            workQueue.async {
                try? box.client.disconnect()
            }
            return false
        }
    }
}

private final class SendableCommandClientBox: @unchecked Sendable {
    let client: LibboxCommandClient

    init(_ client: LibboxCommandClient) {
        self.client = client
    }
}

private struct StatusSnapshot: Sendable {
    let trafficAvailable: Bool
    let uplink: Int64
    let downlink: Int64
    let uplinkTotal: Int64
    let downlinkTotal: Int64
    let connectionsIn: Int32
    let connectionsOut: Int32
    let memory: Int64
}

private final class CommandClientBridge: NSObject, LibboxCommandClientHandlerProtocol {
    private let onConnected: @Sendable () -> Void
    private let onDisconnected: @Sendable () -> Void
    private let onStatus: @Sendable (StatusSnapshot) -> Void
    private let onLogs: @Sendable ([TunnelLogLine]) -> Void
    private let onClearLogs: @Sendable () -> Void

    init(
        onConnected: @escaping @Sendable () -> Void,
        onDisconnected: @escaping @Sendable () -> Void,
        onStatus: @escaping @Sendable (StatusSnapshot) -> Void,
        onLogs: @escaping @Sendable ([TunnelLogLine]) -> Void,
        onClearLogs: @escaping @Sendable () -> Void
    ) {
        self.onConnected = onConnected
        self.onDisconnected = onDisconnected
        self.onStatus = onStatus
        self.onLogs = onLogs
        self.onClearLogs = onClearLogs
    }

    func connected() {
        onConnected()
    }

    func disconnected(_ message: String?) {
        onDisconnected()
    }

    func clearLogs() {
        onClearLogs()
    }

    func setDefaultLogLevel(_ level: Int32) {}

    func writeLogs(_ messageList: (any LibboxLogIteratorProtocol)?) {
        guard let messageList else { return }
        var batch: [TunnelLogLine] = []
        while messageList.hasNext() {
            guard let item = messageList.next() else { break }
            let clean = Self.sanitizeLogLine(item.message)
            let lvl = TunnelLogLine.Level(rawValue: item.level) ?? .info
            batch.append(TunnelLogLine(level: lvl, message: clean))
        }
        if !batch.isEmpty {
            onLogs(batch)
        }
    }

    func writeStatus(_ message: LibboxStatusMessage?) {
        guard let message else { return }
        onStatus(StatusSnapshot(
            trafficAvailable: message.trafficAvailable,
            uplink: message.uplink,
            downlink: message.downlink,
            uplinkTotal: message.uplinkTotal,
            downlinkTotal: message.downlinkTotal,
            connectionsIn: message.connectionsIn,
            connectionsOut: message.connectionsOut,
            memory: message.memory
        ))
    }

    func writeGroups(_ message: (any LibboxOutboundGroupIteratorProtocol)?) {}
    func writeOutbounds(_ message: (any LibboxOutboundGroupItemIteratorProtocol)?) {}
    func initializeClashMode(_ modeList: (any LibboxStringIteratorProtocol)?, currentMode: String?) {}
    func updateClashMode(_ newMode: String?) {}
    func write(_ events: LibboxConnectionEvents?) {}

    /// Strips ANSI escape codes and redacts any accidental UUID / subscription token substrings.
    private static func sanitizeLogLine(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: #"\u{001B}\[[0-9;]*[a-zA-Z]"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"/sub/[^/\s]+"#,
            with: "/sub/<redacted>",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#,
            with: "<uuid>",
            options: .regularExpression
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
