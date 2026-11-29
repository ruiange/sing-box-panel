import Foundation

enum VPNRoutingMode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case rule
    case global

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rule:
            return "规则分流"
        case .global:
            return "全局代理"
        }
    }

    var shortDescription: String {
        switch self {
        case .rule:
            return "局域网与中国大陆直连，其余流量走当前节点"
        case .global:
            return "除局域网与代理服务器本身外，全部流量走当前节点"
        }
    }

    var symbol: String {
        switch self {
        case .rule:
            return "arrow.triangle.branch"
        case .global:
            return "globe"
        }
    }
}

enum RemoteDNSPreset: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case cloudflare
    case google
    case quad9

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cloudflare: return "Cloudflare DoH (1.1.1.1)"
        case .google: return "Google DoH (8.8.8.8)"
        case .quad9: return "Quad9 DoH (9.9.9.9)"
        }
    }

    var serverIP: String {
        switch self {
        case .cloudflare: return "1.1.1.1"
        case .google: return "8.8.8.8"
        case .quad9: return "9.9.9.9"
        }
    }
}

enum TunnelLogLevel: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case warn
    case info
    case debug

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .warn: return "精简（仅警告与错误）"
        case .info: return "标准（含连接与路由记录）"
        case .debug: return "调试（详细内部日志）"
        }
    }
}

enum CustomRuleMatchType: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case domainSuffix = "domain_suffix"
    case domain = "domain"
    case domainKeyword = "domain_keyword"
    case ipCIDR = "ip_cidr"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .domainSuffix: return "域名后缀"
        case .domain: return "精确域名"
        case .domainKeyword: return "域名关键词"
        case .ipCIDR: return "IP / 网段"
        }
    }

    var placeholder: String {
        switch self {
        case .domainSuffix: return "例如 openai.com 或 company.internal"
        case .domain: return "例如 chatgpt.com"
        case .domainKeyword: return "例如 google"
        case .ipCIDR: return "例如 10.20.0.0/16 或 1.2.3.4/32"
        }
    }
}

enum CustomRuleAction: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case proxy
    case direct
    case block

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .proxy: return "走代理"
        case .direct: return "直连"
        case .block: return "屏蔽"
        }
    }
}

struct CustomRoutingRule: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var matchType: CustomRuleMatchType
    var value: String
    var action: CustomRuleAction
    var enabled: Bool
    var note: String

    init(
        id: UUID = UUID(),
        matchType: CustomRuleMatchType,
        value: String,
        action: CustomRuleAction,
        enabled: Bool = true,
        note: String = ""
    ) {
        self.id = id
        self.matchType = matchType
        self.value = value
        self.action = action
        self.enabled = enabled
        self.note = note
    }
}

struct VPNRuntimeOptions: Codable, Equatable, Sendable {
    var localProxyEnabled: Bool
    var localProxyPort: Int
    var remoteDNS: RemoteDNSPreset
    var logLevel: TunnelLogLevel
    var customBypassHosts: [String]
    var customRules: [CustomRoutingRule]

    static let `default` = VPNRuntimeOptions(
        localProxyEnabled: true,
        localProxyPort: 7890,
        remoteDNS: .cloudflare,
        logLevel: .info,
        customBypassHosts: [],
        customRules: []
    )

    var shellExportCommand: String {
        "export https_proxy=http://127.0.0.1:\(localProxyPort) http_proxy=http://127.0.0.1:\(localProxyPort) all_proxy=socks5://127.0.0.1:\(localProxyPort)"
    }
}

enum VPNConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected(since: Date)
    case disconnecting
    case extensionNotInstalled
    case failed(message: String)

    var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }

    var isTransitioning: Bool {
        switch self {
        case .connecting, .disconnecting:
            return true
        default:
            return false
        }
    }

    var statusTitle: String {
        switch self {
        case .disconnected:
            return "未连接"
        case .connecting:
            return "正在连接…"
        case .connected:
            return "已连接"
        case .disconnecting:
            return "正在断开…"
        case .extensionNotInstalled:
            return "配置已就绪 · 待接入系统扩展"
        case .failed:
            return "连接失败"
        }
    }

    var connectedSince: Date? {
        if case .connected(let since) = self {
            return since
        }
        return nil
    }
}

struct VPNConfigSummary: Equatable, Sendable {
    let nodeTag: String
    let protocolKind: NodeProtocolKind
    let endpointSummary: String?
    let routingMode: VPNRoutingMode
    let inboundDescription: String
    let localProxyEndpoint: String?
    let dnsDescription: String
    let includesDetourOutbound: Bool
    let detourTag: String?
    let bypassedHosts: [String]
    let ruleSetTags: [String]
    let activeCustomRuleCount: Int
    let generatedAt: Date
}

struct VPNRuntimeConfiguration: Equatable, Sendable {
    /// Complete sing-box 1.14 runtime JSON containing node credentials; keep in memory or App Group container only, never log.
    let configJSONData: Data
    let summary: VPNConfigSummary
}

enum VPNConfigBuildError: LocalizedError, Equatable, Sendable {
    case noNodeSelected
    case unsupportedNode(reason: String)
    case invalidOutboundJSON
    case missingDetourOutbound(tag: String)
    case serializationFailed

    var errorDescription: String? {
        switch self {
        case .noNodeSelected:
            return "请先在「订阅管理」导入设备订阅并选择一个可用节点"
        case .unsupportedNode(let reason):
            return "当前节点暂不支持建立 VPN 连接：\(reason)"
        case .invalidOutboundJSON:
            return "节点出站配置数据格式异常，请重新刷新订阅"
        case .missingDetourOutbound(let tag):
            return "缺少前置依赖出站「\(tag)」，请重新刷新订阅"
        case .serializationFailed:
            return "生成 sing-box 运行配置失败"
        }
    }
}

enum VPNTunnelMetadata {
    static let appDisplayName = "趣多多"
    static let tunnelBundleSuffix = ".PacketTunnel"
    static let geositeCNTag = "geosite-cn"
    static let geoipCNTag = "geoip-cn"
    static let geositeCNRemoteURL = "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs"
    static let geoipCNRemoteURL = "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs"

    static var expectedTunnelBundleIdentifier: String {
        (Bundle.main.bundleIdentifier ?? "com.ruiange.quduoduo") + tunnelBundleSuffix
    }
}
