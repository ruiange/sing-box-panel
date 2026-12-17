import Darwin
import Foundation

/// Builds a sing-box v1.14+ client TUN configuration for macOS Network Extension (`Libbox`).
/// Preserves every node TLS / Reality / SPKI pin / transport / ShadowTLS detour parameter verbatim.
enum SingBoxConfigBuilder {
    static func build(
        node: SubscriptionNode,
        routingMode: VPNRoutingMode,
        panelBypassHost: String? = nil,
        additionalBypassHosts: [String] = [],
        localRuleSetDirectory: URL? = nil,
        options: VPNRuntimeOptions = .default
    ) throws -> VPNRuntimeConfiguration {
        guard node.isSupported else {
            throw VPNConfigBuildError.unsupportedNode(
                reason: node.effectiveUnsupportedReason ?? "暂未支持该协议"
            )
        }

        guard let primaryOutbound = try decodeJSONObject(node.outboundJSON) else {
            throw VPNConfigBuildError.invalidOutboundJSON
        }

        var outbounds: [[String: Any]] = []
        var endpoints: [[String: Any]] = []
        var includesDetour = false

        if node.isEndpoint {
            endpoints.append(primaryOutbound)
        } else {
            outbounds.append(primaryOutbound)
        }

        if let detourTag = node.detourTag {
            guard let detourData = node.detourOutboundJSON,
                  let detourOutbound = try decodeJSONObject(detourData) else {
                throw VPNConfigBuildError.missingDetourOutbound(tag: detourTag)
            }
            outbounds.append(detourOutbound)
            includesDetour = true
        }

        outbounds.append([
            "type": "direct",
            "tag": "direct"
        ])

        var bypassedHosts: [String] = []
        var bypassedIPCIDRs: [String] = []
        var bypassedDomains: [String] = []

        let allBypassCandidates: [String?] =
            [node.effectiveDirectServerHost, node.server, panelBypassHost]
            + additionalBypassHosts.map { Optional($0) }
            + options.customBypassHosts.map { Optional($0) }
        for candidate in allBypassCandidates {
            guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                continue
            }
            let normalizedHost = stripBrackets(raw)
            guard !bypassedHosts.contains(normalizedHost) else { continue }
            bypassedHosts.append(normalizedHost)

            if let cidr = normalizedCIDR(for: normalizedHost) {
                bypassedIPCIDRs.append(cidr)
            } else {
                bypassedDomains.append(normalizedHost)
            }
        }

        let enabledCustomRules = options.customRules.filter {
            $0.enabled && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var dnsRules: [[String: Any]] = []
        if !bypassedDomains.isEmpty {
            dnsRules.append([
                "domain": bypassedDomains,
                "server": "dns-local"
            ])
        }

        // Direct custom domain rules should also resolve with local DNS for lowest latency.
        let directDomains = enabledCustomRules
            .filter { $0.action == .direct && $0.matchType == .domain }
            .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !directDomains.isEmpty {
            dnsRules.append([
                "domain": directDomains,
                "server": "dns-local"
            ])
        }
        let directSuffixes = enabledCustomRules
            .filter { $0.action == .direct && $0.matchType == .domainSuffix }
            .map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
        if !directSuffixes.isEmpty {
            dnsRules.append([
                "domain_suffix": directSuffixes,
                "server": "dns-local"
            ])
        }

        if routingMode == .rule {
            dnsRules.append([
                "rule_set": [VPNTunnelMetadata.geositeCNTag],
                "server": "dns-local"
            ])
        }

        let dnsConfig: [String: Any] = [
            "servers": [
                [
                    "type": "local",
                    "tag": "dns-local"
                ],
                [
                    "type": "https",
                    "tag": "dns-remote",
                    "server": options.remoteDNS.serverIP,
                    "detour": node.tag
                ]
            ],
            "rules": dnsRules,
            "final": "dns-remote",
            "independent_cache": true
        ]

        var tunInbound: [String: Any] = [
            "type": "tun",
            "tag": "tun-in",
            "address": ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
            "auto_route": true,
            "strict_route": true,
            "stack": "gvisor"
        ]
        if !bypassedIPCIDRs.isEmpty {
            tunInbound["route_exclude_address"] = bypassedIPCIDRs
        }

        var inbounds: [[String: Any]] = [tunInbound]
        var localProxyEndpoint: String?
        if options.localProxyEnabled, (1024...65535).contains(options.localProxyPort) {
            inbounds.append([
                "type": "mixed",
                "tag": "mixed-in",
                "listen": "127.0.0.1",
                "listen_port": options.localProxyPort
            ])
            localProxyEndpoint = "127.0.0.1:\(options.localProxyPort)"
        }

        var routeRules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
            ["ip_is_private": true, "outbound": "direct"]
        ]

        if !bypassedIPCIDRs.isEmpty {
            routeRules.append([
                "ip_cidr": bypassedIPCIDRs,
                "outbound": "direct"
            ])
        }
        if !bypassedDomains.isEmpty {
            routeRules.append([
                "domain": bypassedDomains,
                "outbound": "direct"
            ])
        }

        // User-defined custom rules take precedence over default CN rule-set & final route.
        for rule in enabledCustomRules {
            let trimmed = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var entry: [String: Any] = [:]
            switch rule.matchType {
            case .domainSuffix:
                entry["domain_suffix"] = [trimmed]
            case .domain:
                entry["domain"] = [trimmed]
            case .domainKeyword:
                entry["domain_keyword"] = [trimmed]
            case .ipCIDR:
                guard let cidr = normalizedCIDR(for: stripBrackets(trimmed)) else { continue }
                entry["ip_cidr"] = [cidr]
            }

            switch rule.action {
            case .proxy:
                entry["outbound"] = node.tag
            case .direct:
                entry["outbound"] = "direct"
            case .block:
                entry["action"] = "reject"
            }
            routeRules.append(entry)
        }

        var ruleSets: [[String: Any]] = []
        var ruleSetTags: [String] = []

        if routingMode == .rule {
            let tags = [VPNTunnelMetadata.geositeCNTag, VPNTunnelMetadata.geoipCNTag]
            ruleSetTags = tags
            routeRules.append([
                "rule_set": tags,
                "outbound": "direct"
            ])
            ruleSets = [
                makeRuleSetEntry(
                    tag: VPNTunnelMetadata.geositeCNTag,
                    remoteURL: VPNTunnelMetadata.geositeCNRemoteURL,
                    downloadDetour: node.tag,
                    localDirectory: localRuleSetDirectory
                ),
                makeRuleSetEntry(
                    tag: VPNTunnelMetadata.geoipCNTag,
                    remoteURL: VPNTunnelMetadata.geoipCNRemoteURL,
                    downloadDetour: node.tag,
                    localDirectory: localRuleSetDirectory
                )
            ]
        }

        var routeConfig: [String: Any] = [
            "auto_detect_interface": true,
            "default_domain_resolver": "dns-local",
            "rules": routeRules,
            "final": node.tag
        ]
        if !ruleSets.isEmpty {
            routeConfig["rule_set"] = ruleSets
        }

        var rootConfig: [String: Any] = [
            "log": [
                "level": options.logLevel.rawValue,
                "timestamp": true
            ],
            "dns": dnsConfig,
            "inbounds": inbounds,
            "outbounds": outbounds,
            "route": routeConfig,
            "experimental": [
                "cache_file": [
                    "enabled": true
                ]
            ]
        ]
        if !endpoints.isEmpty {
            rootConfig["endpoints"] = endpoints
        }

        let data: Data
        do {
            data = try JSONSerialization.data(
                withJSONObject: rootConfig,
                options: [.sortedKeys]
            )
        } catch {
            throw VPNConfigBuildError.serializationFailed
        }

        let dnsDescription = routingMode == .rule
            ? "国内直连系统 DNS · 海外走 \(options.remoteDNS.displayName)"
            : "解析走 \(options.remoteDNS.displayName) · 节点域名直连系统 DNS"

        let inboundDescription = localProxyEndpoint != nil
            ? "TUN（gVisor）+ 本地混合代理 \(localProxyEndpoint!)"
            : "TUN 虚拟网卡（gVisor · MTU 4064 · IPv4/IPv6）"

        let summary = VPNConfigSummary(
            nodeTag: node.tag,
            protocolKind: node.protocolKind,
            endpointSummary: node.endpointSummary,
            routingMode: routingMode,
            inboundDescription: inboundDescription,
            localProxyEndpoint: localProxyEndpoint,
            dnsDescription: dnsDescription,
            includesDetourOutbound: includesDetour,
            detourTag: node.detourTag,
            bypassedHosts: bypassedHosts,
            ruleSetTags: ruleSetTags,
            activeCustomRuleCount: enabledCustomRules.count,
            generatedAt: Date()
        )

        return VPNRuntimeConfiguration(
            configJSONData: data,
            summary: summary
        )
    }

    /// Builds a minimal loopback-only `mixed` sing-box v1.14 config for isolated node speed & website measurements.
    /// Does not create any TUN interface or modify system routes.
    static func buildMeasurementConfig(
        node: SubscriptionNode,
        listenPort: Int
    ) throws -> String {
        guard node.isSupported else {
            throw VPNConfigBuildError.unsupportedNode(
                reason: node.effectiveUnsupportedReason ?? "暂未支持该协议"
            )
        }

        guard let primaryOutbound = try decodeJSONObject(node.outboundJSON) else {
            throw VPNConfigBuildError.invalidOutboundJSON
        }

        var outbounds: [[String: Any]] = []
        var endpoints: [[String: Any]] = []
        if node.isEndpoint {
            endpoints.append(primaryOutbound)
        } else {
            outbounds.append(primaryOutbound)
        }
        if let detourTag = node.detourTag {
            guard let detourData = node.detourOutboundJSON,
                  let detourOutbound = try decodeJSONObject(detourData) else {
                throw VPNConfigBuildError.missingDetourOutbound(tag: detourTag)
            }
            outbounds.append(detourOutbound)
        }
        outbounds.append([
            "type": "direct",
            "tag": "direct"
        ])

        var config: [String: Any] = [
            "log": [
                "level": "error",
                "timestamp": false
            ],
            "dns": [
                "servers": [
                    [
                        "type": "local",
                        "tag": "dns-local"
                    ]
                ],
                "final": "dns-local"
            ],
            "inbounds": [
                [
                    "type": "mixed",
                    "tag": "measure-in",
                    "listen": "127.0.0.1",
                    "listen_port": listenPort
                ]
            ],
            "outbounds": outbounds,
            "route": [
                "final": node.tag,
                "default_domain_resolver": "dns-local"
            ]
        ]
        if !endpoints.isEmpty {
            config["endpoints"] = endpoints
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        } catch {
            throw VPNConfigBuildError.serializationFailed
        }

        guard let text = String(data: data, encoding: .utf8) else {
            throw VPNConfigBuildError.serializationFailed
        }
        return text
    }

    private static func makeRuleSetEntry(
        tag: String,
        remoteURL: String,
        downloadDetour: String,
        localDirectory: URL?
    ) -> [String: Any] {
        if let localDirectory {
            let localFile = localDirectory.appendingPathComponent("\(tag).srs")
            if FileManager.default.fileExists(atPath: localFile.path) {
                return [
                    "tag": tag,
                    "type": "local",
                    "format": "binary",
                    "path": localFile.path
                ]
            }
        }

        return [
            "tag": tag,
            "type": "remote",
            "format": "binary",
            "url": remoteURL,
            "download_detour": downloadDetour
        ]
    }

    private static func decodeJSONObject(_ data: Data) throws -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        } catch {
            throw VPNConfigBuildError.invalidOutboundJSON
        }
    }

    private static func stripBrackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    static func isValidIPOrCIDR(_ text: String) -> Bool {
        normalizedCIDR(for: stripBrackets(text.trimmingCharacters(in: .whitespacesAndNewlines))) != nil
    }

    private static func normalizedCIDR(for host: String) -> String? {
        if let slashIndex = host.firstIndex(of: "/") {
            let ipPart = String(host[..<slashIndex])
            let prefixPart = String(host[host.index(after: slashIndex)...])
            guard let prefix = Int(prefixPart) else { return nil }
            var v4 = in_addr()
            if ipPart.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1, (0...32).contains(prefix) {
                return "\(ipPart)/\(prefix)"
            }
            var v6 = in6_addr()
            if ipPart.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1, (0...128).contains(prefix) {
                return "\(ipPart)/\(prefix)"
            }
            return nil
        }

        var v4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return "\(host)/32"
        }
        var v6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            return "\(host)/128"
        }
        return nil
    }
}
