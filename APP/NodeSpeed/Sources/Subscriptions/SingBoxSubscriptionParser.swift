import CoreFoundation
import Foundation

enum SingBoxSubscriptionParser {
    private static let utilityOutboundTypes: Set<String> = [
        "direct", "block", "dns", "selector", "urltest"
    ]

    static func parse(_ data: Data) throws -> ParsedSubscription {
        let trimmedPrefix = leadingNonWhitespaceByte(in: data)
        guard let firstByte = trimmedPrefix else {
            throw SubscriptionImportError.nonJSONSubscription
        }

        if firstByte == UInt8(ascii: "<") {
            throw SubscriptionImportError.htmlResponse
        }

        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SubscriptionImportError.nonJSONSubscription
        }

        guard let root = jsonObject as? [String: Any] else {
            throw SubscriptionImportError.nonJSONSubscription
        }

        if root["outbounds"] == nil {
            if root["code"] != nil && root["message"] != nil {
                throw SubscriptionImportError.panelAPIEnvelope
            }
            if root["proxies"] is [Any] {
                throw SubscriptionImportError.clashFormatNotSupported
            }
            throw SubscriptionImportError.missingOutbounds
        }

        guard let rawOutbounds = root["outbounds"] as? [[String: Any]] else {
            throw SubscriptionImportError.missingOutbounds
        }

        let rawEndpoints = (root["endpoints"] as? [[String: Any]]) ?? []
        let routeFinal = nonEmptyString((root["route"] as? [String: Any])?["final"])

        var outboundsByTag: [String: [String: Any]] = [:]
        var orderedOutbounds: [(tag: String, dict: [String: Any])] = []
        var endpointsByTag: [String: [String: Any]] = [:]
        var orderedEndpoints: [(tag: String, dict: [String: Any])] = []
        var detourTargetTags: Set<String> = []

        for outbound in rawOutbounds {
            guard let tag = nonEmptyString(outbound["tag"]),
                  nonEmptyString(outbound["type"]) != nil else {
                continue
            }
            if outboundsByTag[tag] == nil {
                outboundsByTag[tag] = outbound
            }
            orderedOutbounds.append((tag: tag, dict: outbound))
            if let detour = nonEmptyString(outbound["detour"]) {
                detourTargetTags.insert(detour)
            }
        }

        for endpoint in rawEndpoints {
            guard let tag = nonEmptyString(endpoint["tag"]),
                  nonEmptyString(endpoint["type"]) != nil else {
                continue
            }
            if endpointsByTag[tag] == nil {
                endpointsByTag[tag] = endpoint
            }
            orderedEndpoints.append((tag: tag, dict: endpoint))
        }

        let selector = findSelectorOutbound(
            orderedOutbounds: orderedOutbounds,
            outboundsByTag: outboundsByTag,
            routeFinal: routeFinal
        )

        let structure: SubscriptionStructure
        let selectorTag: String?
        let defaultNodeTag: String?
        let candidateItems: [(tag: String, dict: [String: Any], isEndpoint: Bool)]

        if let selector {
            structure = .multiProtocol
            selectorTag = selector.tag
            defaultNodeTag = nonEmptyString(selector.dict["default"])

            let rawChoices = (selector.dict["outbounds"] as? [Any])?.compactMap { nonEmptyString($0) } ?? []
            candidateItems = rawChoices.compactMap { tag in
                if let dict = outboundsByTag[tag],
                   let type = nonEmptyString(dict["type"])?.lowercased(),
                   !utilityOutboundTypes.contains(type) {
                    return (tag: tag, dict: dict, isEndpoint: false)
                }
                if let dict = endpointsByTag[tag],
                   nonEmptyString(dict["type"]) != nil {
                    return (tag: tag, dict: dict, isEndpoint: true)
                }
                return nil
            }
        } else {
            structure = .singleProtocol
            selectorTag = nil

            var candidates: [(tag: String, dict: [String: Any], isEndpoint: Bool)] = orderedOutbounds.compactMap { item in
                guard let type = nonEmptyString(item.dict["type"])?.lowercased(),
                      !utilityOutboundTypes.contains(type) else {
                    return nil
                }
                if detourTargetTags.contains(item.tag) {
                    return nil
                }
                if type == "shadowtls" {
                    return nil
                }
                return (tag: item.tag, dict: item.dict, isEndpoint: false)
            }
            for endpoint in orderedEndpoints {
                candidates.append((tag: endpoint.tag, dict: endpoint.dict, isEndpoint: true))
            }

            candidateItems = candidates
            if let routeFinal, candidates.contains(where: { $0.tag == routeFinal }) {
                defaultNodeTag = routeFinal
            } else {
                defaultNodeTag = candidates.first?.tag
            }
        }

        guard !candidateItems.isEmpty else {
            throw SubscriptionImportError.noNodesFound
        }

        var seenTagCounts: [String: Int] = [:]
        var parsedNodes: [SubscriptionNode] = []
        parsedNodes.reserveCapacity(candidateItems.count)

        for item in candidateItems {
            let count = (seenTagCounts[item.tag] ?? 0) + 1
            seenTagCounts[item.tag] = count
            let uniqueID = count == 1 ? item.tag : "\(item.tag)#\(count)"

            let outboundJSON = (try? JSONSerialization.data(
                withJSONObject: item.dict,
                options: [.sortedKeys]
            )) ?? Data()

            let node = buildNode(
                id: uniqueID,
                tag: item.tag,
                dict: item.dict,
                outboundJSON: outboundJSON,
                outboundsByTag: outboundsByTag,
                isDefault: defaultNodeTag == item.tag,
                isEndpoint: item.isEndpoint
            )
            parsedNodes.append(node)
        }

        return ParsedSubscription(
            structure: structure,
            selectorTag: selectorTag,
            defaultNodeTag: defaultNodeTag,
            nodes: parsedNodes,
            rawDocumentData: data
        )
    }

    private static func findSelectorOutbound(
        orderedOutbounds: [(tag: String, dict: [String: Any])],
        outboundsByTag: [String: [String: Any]],
        routeFinal: String?
    ) -> (tag: String, dict: [String: Any])? {
        if let routeFinal,
           let finalDict = outboundsByTag[routeFinal],
           nonEmptyString(finalDict["type"])?.lowercased() == "selector" {
            return (routeFinal, finalDict)
        }

        if let proxyDict = outboundsByTag["proxy"],
           nonEmptyString(proxyDict["type"])?.lowercased() == "selector" {
            return ("proxy", proxyDict)
        }

        return orderedOutbounds.first {
            nonEmptyString($0.dict["type"])?.lowercased() == "selector"
        }
    }

    private static func buildNode(
        id: String,
        tag: String,
        dict: [String: Any],
        outboundJSON: Data,
        outboundsByTag: [String: [String: Any]],
        isDefault: Bool,
        isEndpoint: Bool
    ) -> SubscriptionNode {
        let rawType = nonEmptyString(dict["type"]) ?? ""
        let lowerType = rawType.lowercased()
        let detourTag = nonEmptyString(dict["detour"])
        var resolvedServer = nonEmptyString(dict["server"])
        var resolvedPort = validPort(intValue(dict["server_port"]))

        let tls = dict["tls"] as? [String: Any]
        let tlsEnabled = boolValue(tls?["enabled"]) == true
        let reality = tls?["reality"] as? [String: Any]
        let realityEnabled = boolValue(reality?["enabled"]) == true
        let realityPublicKey = nonEmptyString(reality?["public_key"])

        let transport = dict["transport"] as? [String: Any]
        let transportType = nonEmptyString(transport?["type"])?.lowercased()

        let protocolKind: NodeProtocolKind
        var unsupportedDetail: String?
        var detourOutboundJSON: Data?

        switch lowerType {
        case "vless":
            let uuid = nonEmptyString(dict["uuid"])
            if let detourTag {
                protocolKind = .vlessOther(detail: "VLESS（前置代理）")
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if let transportType {
                switch transportType {
                case "ws":
                    if tlsEnabled && realityEnabled {
                        protocolKind = .vlessOther(detail: "VLESS WebSocket Reality")
                    } else if tlsEnabled {
                        protocolKind = .vlessWSTLS
                        if resolvedServer == nil || resolvedPort == nil || uuid == nil {
                            unsupportedDetail = "VLESS WebSocket TLS 缺少服务器、端口或 UUID 字段"
                        }
                    } else {
                        protocolKind = .vlessOther(detail: "VLESS WebSocket")
                    }
                case "http":
                    if tlsEnabled && realityEnabled {
                        protocolKind = .vlessH2Reality
                        if resolvedServer == nil || resolvedPort == nil || uuid == nil || realityPublicKey == nil {
                            unsupportedDetail = "VLESS H2 Reality 缺少服务器、UUID 或 Reality 公钥字段"
                        }
                    } else {
                        protocolKind = .vlessOther(detail: "VLESS HTTP")
                    }
                case "grpc":
                    if tlsEnabled && realityEnabled {
                        protocolKind = .vlessGRPCReality
                        if resolvedServer == nil || resolvedPort == nil || uuid == nil || realityPublicKey == nil {
                            unsupportedDetail = "VLESS gRPC Reality 缺少服务器、UUID 或 Reality 公钥字段"
                        }
                    } else {
                        protocolKind = .vlessOther(detail: "VLESS gRPC")
                    }
                case "httpupgrade":
                    if tlsEnabled && !realityEnabled {
                        protocolKind = .vlessHTTPUpgradeTLS
                        if resolvedServer == nil || resolvedPort == nil || uuid == nil {
                            unsupportedDetail = "VLESS HTTPUpgrade TLS 缺少服务器、端口或 UUID 字段"
                        }
                    } else {
                        protocolKind = .vlessOther(detail: "VLESS HTTPUpgrade")
                    }
                default:
                    protocolKind = .vlessOther(detail: "VLESS（\(transportType)）")
                }
            } else if tlsEnabled && realityEnabled {
                let flow = nonEmptyString(dict["flow"])?.lowercased()
                if flow == "xtls-rprx-vision" {
                    protocolKind = .vlessRealityVision
                    if resolvedServer == nil || resolvedPort == nil || uuid == nil || realityPublicKey == nil {
                        unsupportedDetail = "VLESS Reality / Vision 缺少必要的服务器、UUID 或 Reality 公钥字段"
                    }
                } else {
                    protocolKind = .vlessOther(detail: "VLESS Reality")
                    unsupportedDetail = "未启用 xtls-rprx-vision 流控，请核对 VLESS Reality 配置"
                }
            } else if tlsEnabled {
                protocolKind = .vlessTLSTCP
                if resolvedServer == nil || resolvedPort == nil || uuid == nil {
                    unsupportedDetail = "VLESS TCP TLS 缺少服务器、端口或 UUID 字段"
                }
            } else {
                protocolKind = .vlessOther(detail: "VLESS")
            }

        case "hysteria2":
            protocolKind = .hysteria2
            let password = nonEmptyString(dict["password"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || password == nil || !tlsEnabled {
                unsupportedDetail = "Hysteria2 缺少服务器、密码或 TLS 配置"
            }

        case "shadowsocks":
            let method = nonEmptyString(dict["method"])
            let password = nonEmptyString(dict["password"])
            if let detourTag {
                let detourDict = outboundsByTag[detourTag]
                let detourType = nonEmptyString(detourDict?["type"])?.lowercased()
                if resolvedServer == nil {
                    resolvedServer = nonEmptyString(detourDict?["server"])
                }
                if resolvedPort == nil {
                    resolvedPort = validPort(intValue(detourDict?["server_port"]))
                }

                if detourType == "shadowtls", let detourDict {
                    let version = intValue(detourDict["version"])
                    protocolKind = .shadowTLSShadowsocks(version: version)
                    let detourTLS = detourDict["tls"] as? [String: Any]
                    let detourTLSEnabled = boolValue(detourTLS?["enabled"]) == true
                    let detourPassword = nonEmptyString(detourDict["password"])
                    if resolvedServer == nil || resolvedPort == nil || method == nil || password == nil || detourPassword == nil || !detourTLSEnabled {
                        unsupportedDetail = "ShadowTLS + Shadowsocks 缺少前置传输服务器、密码或 TLS 配置"
                    } else {
                        detourOutboundJSON = try? JSONSerialization.data(
                            withJSONObject: detourDict,
                            options: [.sortedKeys]
                        )
                    }
                } else {
                    protocolKind = .chainedShadowsocks(
                        reason: "依赖未知或非 ShadowTLS 前置代理「\(detourTag)」，暂未支持"
                    )
                }
            } else if let plugin = nonEmptyString(dict["plugin"]) {
                protocolKind = .chainedShadowsocks(
                    reason: "使用外部插件（\(plugin)），暂未支持"
                )
            } else {
                protocolKind = .shadowsocks
                if resolvedServer == nil || resolvedPort == nil || method == nil || password == nil {
                    unsupportedDetail = "独立 Shadowsocks 缺少服务器、加密方式或密码"
                }
            }

        case "tuic":
            protocolKind = .tuic
            let uuid = nonEmptyString(dict["uuid"])
            let password = nonEmptyString(dict["password"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || uuid == nil || password == nil || !tlsEnabled {
                unsupportedDetail = "TUIC 缺少服务器、UUID、密码或 TLS 配置"
            }

        case "trojan":
            switch transportType {
            case "ws":
                protocolKind = .trojanWSTLS
            case "grpc":
                protocolKind = .trojanGRPCTLS
            default:
                protocolKind = .trojan
            }
            let password = nonEmptyString(dict["password"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || password == nil || !tlsEnabled {
                unsupportedDetail = "\(protocolKind.displayName) 缺少服务器、密码或 TLS 配置"
            }

        case "vmess":
            protocolKind = (transportType == "ws") ? .vmessWS : .vmess
            let uuid = nonEmptyString(dict["uuid"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || uuid == nil {
                unsupportedDetail = "VMess 缺少服务器、端口或 UUID 配置"
            }

        case "anytls":
            protocolKind = .anyTLS
            let password = nonEmptyString(dict["password"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || password == nil || !tlsEnabled {
                unsupportedDetail = "AnyTLS 缺少服务器、密码或 TLS 配置"
            }

        case "naive":
            let usesQuic = boolValue(dict["quic"]) == true
            protocolKind = usesQuic ? .naiveHTTP3 : .naiveHTTP2
            let tlsInsecure = boolValue(tls?["insecure"]) == true
            let tlsDisableSNI = boolValue(tls?["disable_sni"]) == true
            let uTLS = tls?["utls"] as? [String: Any]
            let uTLSEnabled = boolValue(uTLS?["enabled"]) == true
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || !tlsEnabled {
                unsupportedDetail = "\(protocolKind.displayName) 缺少服务器、端口或 TLS 配置"
            } else if tlsInsecure || tlsDisableSNI || uTLSEnabled || realityEnabled {
                unsupportedDetail = "\(protocolKind.displayName) 不支持 insecure、disable_sni、uTLS 或 Reality 参数"
            }

        case "hysteria":
            protocolKind = .hysteria
            let auth = nonEmptyString(dict["auth_str"]) ?? nonEmptyString(dict["auth"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || auth == nil || !tlsEnabled {
                unsupportedDetail = "Hysteria 1 缺少服务器、认证凭据或 TLS 配置"
            }

        case "http":
            if tlsEnabled {
                protocolKind = .httpsProxy
                let username = nonEmptyString(dict["username"])
                let password = nonEmptyString(dict["password"])
                if let detourTag {
                    unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
                } else if resolvedServer == nil || resolvedPort == nil || username == nil || password == nil {
                    unsupportedDetail = "HTTPS Proxy 缺少服务器、端口、用户名或密码配置"
                }
            } else {
                protocolKind = .unsupported(rawType: rawType)
            }

        case "snell":
            let version = intValue(dict["version"]) ?? 6
            protocolKind = .snell(version: version)
            let psk = nonEmptyString(dict["psk"])
            if let detourTag {
                unsupportedDetail = "依赖前置代理「\(detourTag)」，暂未支持"
            } else if resolvedServer == nil || resolvedPort == nil || psk == nil {
                unsupportedDetail = "Snell v\(version) 缺少服务器、端口或 PSK 密钥"
            }

        case "wireguard":
            if isEndpoint {
                protocolKind = .wireGuard
                let privateKey = nonEmptyString(dict["private_key"])
                let addresses = (dict["address"] as? [Any])?.compactMap { nonEmptyString($0) } ?? []
                let firstPeer = (dict["peers"] as? [[String: Any]])?.first
                if resolvedServer == nil {
                    resolvedServer = nonEmptyString(firstPeer?["address"])
                }
                if resolvedPort == nil {
                    resolvedPort = validPort(intValue(firstPeer?["port"]))
                }
                let peerPublicKey = nonEmptyString(firstPeer?["public_key"])
                if privateKey == nil || addresses.isEmpty || resolvedServer == nil || resolvedPort == nil || peerPublicKey == nil {
                    unsupportedDetail = "WireGuard 端点缺少私钥、隧道地址或对端公钥配置"
                }
            } else {
                protocolKind = .unsupported(rawType: rawType)
            }

        case "openvpn-client":
            if isEndpoint {
                let ovpnTransport = nonEmptyString(dict["transport"])?.lowercased() ?? "udp"
                protocolKind = (ovpnTransport == "tcp") ? .openVPNTCP : .openVPNUDP
                let username = nonEmptyString(dict["username"])
                let password = nonEmptyString(dict["password"])
                if resolvedServer == nil || resolvedPort == nil || username == nil || password == nil {
                    unsupportedDetail = "\(protocolKind.displayName) 缺少服务器、端口、用户名或密码配置"
                }
            } else {
                protocolKind = .unsupported(rawType: rawType)
            }

        default:
            protocolKind = .unsupported(rawType: rawType)
        }

        return SubscriptionNode(
            id: id,
            tag: tag,
            protocolKind: protocolKind,
            rawType: rawType,
            server: resolvedServer,
            serverPort: resolvedPort,
            detourTag: detourTag,
            isDefaultInSubscription: isDefault,
            unsupportedDetail: unsupportedDetail,
            outboundJSON: outboundJSON,
            detourOutboundJSON: detourOutboundJSON,
            isEndpoint: isEndpoint
        )
    }

    private static func leadingNonWhitespaceByte(in data: Data) -> UInt8? {
        for byte in data {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                continue
            default:
                return byte
            }
        }
        return nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return nil
        }
        return number.intValue
    }

    private static func validPort(_ port: Int?) -> Int? {
        guard let port, (1...65535).contains(port) else { return nil }
        return port
    }
}
