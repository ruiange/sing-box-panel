import Foundation

enum NodeProtocolKind: Equatable, Hashable, Codable, Sendable {
    case vlessRealityVision
    case hysteria2
    case shadowsocks
    case shadowTLSShadowsocks(version: Int?)
    case chainedShadowsocks(reason: String)
    case tuic
    case trojan
    case vmessWS
    case vmess
    case vlessWSTLS
    case vlessH2Reality
    case vlessGRPCReality
    case vlessOther(detail: String)
    case anyTLS
    case naiveHTTP2
    case naiveHTTP3
    case wireGuard
    case vlessTLSTCP
    case trojanWSTLS
    case trojanGRPCTLS
    case vlessHTTPUpgradeTLS
    case hysteria
    case httpsProxy
    case snell(version: Int)
    case openVPNUDP
    case openVPNTCP
    case unsupported(rawType: String)

    var isSupported: Bool {
        switch self {
        case .vlessRealityVision,
             .hysteria2,
             .tuic,
             .shadowTLSShadowsocks,
             .shadowsocks,
             .trojan,
             .vmessWS,
             .vmess,
             .vlessWSTLS,
             .vlessH2Reality,
             .vlessGRPCReality,
             .anyTLS,
             .naiveHTTP2,
             .naiveHTTP3,
             .wireGuard,
             .vlessTLSTCP,
             .trojanWSTLS,
             .trojanGRPCTLS,
             .vlessHTTPUpgradeTLS,
             .hysteria,
             .httpsProxy,
             .snell,
             .openVPNUDP,
             .openVPNTCP:
            return true
        case .chainedShadowsocks, .vlessOther, .unsupported:
            return false
        }
    }

    var displayName: String {
        switch self {
        case .vlessRealityVision:
            return "VLESS Reality / Vision"
        case .hysteria2:
            return "Hysteria2"
        case .shadowsocks:
            return "独立 Shadowsocks"
        case .shadowTLSShadowsocks(let version):
            if let version {
                return "ShadowTLS v\(version) + Shadowsocks"
            }
            return "ShadowTLS + Shadowsocks"
        case .chainedShadowsocks:
            return "Shadowsocks（组合代理）"
        case .tuic:
            return "TUIC v5"
        case .trojan:
            return "Trojan"
        case .vmessWS:
            return "VMess WebSocket"
        case .vmess:
            return "VMess"
        case .vlessWSTLS:
            return "VLESS WebSocket TLS"
        case .vlessH2Reality:
            return "VLESS H2 Reality"
        case .vlessGRPCReality:
            return "VLESS gRPC Reality"
        case .vlessOther(let detail):
            return detail
        case .anyTLS:
            return "AnyTLS"
        case .naiveHTTP2:
            return "Naive HTTP/2"
        case .naiveHTTP3:
            return "Naive HTTP/3"
        case .wireGuard:
            return "WireGuard"
        case .vlessTLSTCP:
            return "VLESS TCP TLS"
        case .trojanWSTLS:
            return "Trojan WebSocket TLS"
        case .trojanGRPCTLS:
            return "Trojan gRPC TLS"
        case .vlessHTTPUpgradeTLS:
            return "VLESS HTTPUpgrade TLS"
        case .hysteria:
            return "Hysteria 1"
        case .httpsProxy:
            return "HTTPS Proxy"
        case .snell(let version):
            return "Snell v\(version)"
        case .openVPNUDP:
            return "OpenVPN UDP"
        case .openVPNTCP:
            return "OpenVPN TCP"
        case .unsupported(let rawType):
            return rawType.isEmpty ? "未知协议" : rawType
        }
    }

    var badgeTitle: String {
        switch self {
        case .vlessRealityVision:
            return "VLESS Reality / Vision"
        case .hysteria2:
            return "Hysteria2"
        case .tuic:
            return "TUIC v5"
        case .shadowTLSShadowsocks:
            return "ShadowTLS v3"
        case .shadowsocks:
            return "Shadowsocks"
        case .trojan:
            return "Trojan"
        case .vmessWS:
            return "VMess WS"
        case .vmess:
            return "VMess"
        case .vlessWSTLS:
            return "VLESS WS TLS"
        case .vlessH2Reality:
            return "VLESS H2 Reality"
        case .vlessGRPCReality:
            return "VLESS gRPC Reality"
        case .anyTLS:
            return "AnyTLS"
        case .naiveHTTP2:
            return "Naive HTTP/2"
        case .naiveHTTP3:
            return "Naive HTTP/3"
        case .wireGuard:
            return "WireGuard"
        case .vlessTLSTCP:
            return "VLESS TCP TLS"
        case .trojanWSTLS:
            return "Trojan WS TLS"
        case .trojanGRPCTLS:
            return "Trojan gRPC TLS"
        case .vlessHTTPUpgradeTLS:
            return "VLESS HTTPUpgrade"
        case .hysteria:
            return "Hysteria 1"
        case .httpsProxy:
            return "HTTPS Proxy"
        case .snell(let version):
            return "Snell v\(version)"
        case .openVPNUDP:
            return "OpenVPN UDP"
        case .openVPNTCP:
            return "OpenVPN TCP"
        default:
            return displayName
        }
    }

    var unsupportedReason: String? {
        switch self {
        case .vlessRealityVision,
             .hysteria2,
             .tuic,
             .shadowTLSShadowsocks,
             .shadowsocks,
             .trojan,
             .vmessWS,
             .vmess,
             .vlessWSTLS,
             .vlessH2Reality,
             .vlessGRPCReality,
             .anyTLS,
             .naiveHTTP2,
             .naiveHTTP3,
             .wireGuard,
             .vlessTLSTCP,
             .trojanWSTLS,
             .trojanGRPCTLS,
             .vlessHTTPUpgradeTLS,
             .hysteria,
             .httpsProxy,
             .snell,
             .openVPNUDP,
             .openVPNTCP:
            return nil
        case .chainedShadowsocks(let reason):
            return reason
        case .vlessOther:
            return "该 VLESS 配置变体未包含完整传输或安全参数，暂未支持"
        case .unsupported:
            return "Darwin 内置 sing-box 暂未支持该协议"
        }
    }
}

enum SubscriptionStructure: String, Codable, Equatable, Sendable {
    case singleProtocol
    case multiProtocol

    var displayName: String {
        switch self {
        case .singleProtocol:
            return "单协议订阅"
        case .multiProtocol:
            return "多协议订阅"
        }
    }
}

struct SubscriptionNode: Identifiable, Equatable, Sendable {
    let id: String
    let tag: String
    let protocolKind: NodeProtocolKind
    let rawType: String
    let server: String?
    let serverPort: Int?
    let detourTag: String?
    let isDefaultInSubscription: Bool
    let unsupportedDetail: String?
    let outboundJSON: Data
    let detourOutboundJSON: Data?
    let isEndpoint: Bool

    init(
        id: String,
        tag: String,
        protocolKind: NodeProtocolKind,
        rawType: String,
        server: String?,
        serverPort: Int?,
        detourTag: String?,
        isDefaultInSubscription: Bool,
        unsupportedDetail: String?,
        outboundJSON: Data,
        detourOutboundJSON: Data?,
        isEndpoint: Bool = false
    ) {
        self.id = id
        self.tag = tag
        self.protocolKind = protocolKind
        self.rawType = rawType
        self.server = server
        self.serverPort = serverPort
        self.detourTag = detourTag
        self.isDefaultInSubscription = isDefaultInSubscription
        self.unsupportedDetail = unsupportedDetail
        self.outboundJSON = outboundJSON
        self.detourOutboundJSON = detourOutboundJSON
        self.isEndpoint = isEndpoint
    }

    var isSupported: Bool {
        protocolKind.isSupported && unsupportedDetail == nil
    }

    var effectiveUnsupportedReason: String? {
        unsupportedDetail ?? protocolKind.unsupportedReason
    }

    var endpointSummary: String? {
        guard let server, !server.isEmpty else { return nil }
        return SubscriptionURLNormalizer.formatHostPort(host: server, port: serverPort)
    }

    /// The remote host dialed on the physical network (outer transport `server` for single-hop chains).
    /// Returns `nil` when a chained outbound lacks outer JSON or chains through yet another detour.
    var effectiveDirectServerHost: String? {
        if detourTag != nil {
            guard let data = detourOutboundJSON,
                  let outer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  outer["detour"] == nil,
                  let host = (outer["server"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !host.isEmpty else {
                return nil
            }
            return host
        }
        guard let host = server?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }
        return host
    }
}

struct ParsedSubscription: Equatable, Sendable {
    let structure: SubscriptionStructure
    let selectorTag: String?
    let defaultNodeTag: String?
    let nodes: [SubscriptionNode]
    let rawDocumentData: Data

    var supportedNodes: [SubscriptionNode] {
        nodes.filter(\.isSupported)
    }

    var unsupportedNodes: [SubscriptionNode] {
        nodes.filter { !$0.isSupported }
    }

    var recommendedNodeID: String? {
        if let defaultNodeTag,
           let matched = supportedNodes.first(where: { $0.tag == defaultNodeTag }) {
            return matched.id
        }
        return supportedNodes.first?.id
    }
}

struct NormalizedSubscriptionURL: Equatable, Sendable {
    let inputURLString: String
    let fetchURL: URL
    let scheme: String
    let host: String
    let port: Int?
    let didAppendSingBoxFormat: Bool
    let maskedURLDescription: String

    var usesCleartextHTTP: Bool {
        scheme == "http"
    }
}

struct SubscriptionSourceSummary: Codable, Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int?
    let didAppendSingBoxFormat: Bool
    let maskedURLDescription: String
    let importedAt: Date
    let lastSyncedAt: Date

    var usesCleartextHTTP: Bool {
        scheme.lowercased() == "http"
    }

    var hostSummary: String {
        SubscriptionURLNormalizer.formatHostPort(host: host, port: port)
    }
}

struct ActiveSubscription: Equatable, Sendable {
    let source: SubscriptionSourceSummary
    let parsed: ParsedSubscription
}

struct SubscriptionRefreshOutcome: Codable, Equatable, Sendable {
    enum Status: String, Codable, Equatable, Sendable {
        case succeeded
        case failed
    }

    let status: Status
    let timestamp: Date
    let message: String
    let detail: String?
}

enum SubscriptionImportError: LocalizedError, Equatable, Sendable {
    case emptyURL
    case shareLinkNotSupported(scheme: String)
    case invalidURL
    case unsupportedScheme(String)
    case missingHost
    case networkFailed(message: String)
    case subscriptionNotFoundOrDisabled
    case serviceUnavailable
    case unauthorized(statusCode: Int)
    case httpError(statusCode: Int)
    case responseTooLarge
    case htmlResponse
    case panelAPIEnvelope
    case clashFormatNotSupported
    case nonJSONSubscription
    case missingOutbounds
    case noNodesFound
    case keychainFailed(status: OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyURL:
            return "请输入设备订阅地址"
        case .shareLinkNotSupported(let scheme):
            return "不支持直接导入 \(scheme):// 单节点分享链接"
        case .invalidURL:
            return "订阅链接格式无效"
        case .unsupportedScheme(let scheme):
            return scheme.isEmpty
                ? "订阅链接缺少 http:// 或 https:// 协议头"
                : "不支持的链接协议（\(scheme)）"
        case .missingHost:
            return "订阅链接缺少服务器地址或主机名"
        case .networkFailed(let message):
            return message
        case .subscriptionNotFoundOrDisabled:
            return "订阅不存在、链接已失效或设备已停用（HTTP 404）"
        case .serviceUnavailable:
            return "面板订阅服务暂不可用（HTTP 503）"
        case .unauthorized(let statusCode):
            return "订阅地址拒绝访问（HTTP \(statusCode)）"
        case .httpError(let statusCode):
            return "获取订阅失败（HTTP \(statusCode)）"
        case .responseTooLarge:
            return "订阅响应体积超出限制，无法作为 sing-box 配置解析"
        case .htmlResponse:
            return "目标地址返回了网页内容，而不是 sing-box JSON 订阅"
        case .panelAPIEnvelope:
            return "目标地址返回的是面板管理接口数据，而不是设备订阅配置"
        case .clashFormatNotSupported:
            return "检测到 Clash 订阅配置，暂不支持直接导入"
        case .nonJSONSubscription:
            return "订阅内容不是有效的 sing-box JSON 配置"
        case .missingOutbounds:
            return "JSON 缺少 sing-box 的 outbounds 节点配置"
        case .noNodesFound:
            return "订阅中未找到可供识别的代理节点"
        case .keychainFailed(let status):
            return "访问系统钥匙串失败（状态码 \(status)）"
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .emptyURL, .invalidURL, .unsupportedScheme, .missingHost:
            return "请粘贴面板「设备管理 → 订阅」中的完整 HTTP 或 HTTPS 订阅链接。"
        case .shareLinkNotSupported:
            return "请到面板复制该设备的 sing-box 订阅链接或基础订阅路径 /sub/{token}。"
        case .networkFailed:
            return "请确认服务器地址、端口（默认 HTTP 9443）与网络连通性后重试。"
        case .subscriptionNotFoundOrDisabled:
            return "请到面板检查该设备是否处于启用状态，或复制轮换后的新订阅链接。"
        case .serviceUnavailable:
            return "请确认面板服务与 sing-box 节点已启动后重试。"
        case .unauthorized, .httpError:
            return "请确认链接为免登录的设备订阅地址（/sub/{token}/sing-box）。"
        case .responseTooLarge, .htmlResponse, .panelAPIEnvelope:
            return "请使用设备订阅链接 /sub/{token}/sing-box，而非面板网页或管理 API 地址。"
        case .clashFormatNotSupported:
            return "请在面板订阅弹窗切换到「sing-box」格式，或粘贴不带格式后缀的基础订阅路径。"
        case .nonJSONSubscription:
            return "如果复制了 v2rayN 或小火箭链接，请改为面板的 sing-box 订阅链接或基础路径 /sub/{token}。"
        case .missingOutbounds, .noNodesFound:
            return "请确认该链接返回的是完整的 sing-box 客户端配置。"
        case .keychainFailed:
            return "请在系统弹窗中允许「趣多多」访问登录钥匙串后重试。"
        }
    }
}

enum SubscriptionDateFormat {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }
}
