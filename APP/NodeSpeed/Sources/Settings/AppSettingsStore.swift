import Combine
import Foundation
import ServiceManagement

struct RuleSetFileStatus: Identifiable, Equatable {
    let tag: String
    let remoteURL: String
    let exists: Bool
    let sizeBytes: Int64
    let updatedAt: Date?

    var id: String { tag }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    private enum Keys {
        static let runtimeOptions = "NodeSpeed.settings.runtimeOptions.v1"
        static let siteTargets = "NodeSpeed.settings.siteTargets.v1"
        static let autoBenchmark = "NodeSpeed.settings.autoBenchmark.v1"
    }

    @Published var options: VPNRuntimeOptions {
        didSet {
            persistOptions()
        }
    }

    @Published var enabledSiteTargets: [SiteTarget] {
        didSet {
            persistSiteTargets()
        }
    }

    @Published var autoBenchmark: AutoBenchmarkSettings {
        didSet {
            persistAutoBenchmark()
        }
    }

    @Published private(set) var launchAtLoginEnabled: Bool = false
    @Published private(set) var launchAtLoginStatusMessage: String?
    @Published private(set) var ruleSetStatuses: [RuleSetFileStatus] = []
    @Published private(set) var isUpdatingRuleSets: Bool = false
    @Published private(set) var ruleSetUpdateMessage: String?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.runtimeOptions),
           let decoded = try? JSONDecoder().decode(VPNRuntimeOptions.self, from: data) {
            self.options = decoded
        } else {
            self.options = .default
        }
        if let data = defaults.data(forKey: Keys.siteTargets),
           let decoded = try? JSONDecoder().decode([SiteTarget].self, from: data),
           !decoded.isEmpty {
            self.enabledSiteTargets = decoded
        } else {
            self.enabledSiteTargets = SiteTarget.builtinPresets
        }
        if let data = defaults.data(forKey: Keys.autoBenchmark),
           let decoded = try? JSONDecoder().decode(AutoBenchmarkSettings.self, from: data) {
            self.autoBenchmark = decoded
        } else {
            self.autoBenchmark = .default
        }
        refreshLaunchAtLoginStatus()
        refreshRuleSetStatuses()
    }

    // MARK: - Website Measurement Targets

    func isSiteEnabled(_ site: SiteTarget) -> Bool {
        enabledSiteTargets.contains { $0.id == site.id }
    }

    func toggleBuiltinSite(_ site: SiteTarget) {
        if let idx = enabledSiteTargets.firstIndex(where: { $0.id == site.id }) {
            // Keep at least 1 site enabled so website testing is never empty.
            guard enabledSiteTargets.count > 1 else { return }
            enabledSiteTargets.remove(at: idx)
        } else {
            enabledSiteTargets.append(site)
        }
    }

    func selectCoreThreeSites() {
        enabledSiteTargets = SiteTarget.coreThree
    }

    func selectAllBuiltinSites() {
        let customOnes = enabledSiteTargets.filter { !$0.isBuiltin }
        enabledSiteTargets = SiteTarget.builtinPresets + customOnes
    }

    func addCustomSite(name: String, rawURL: String) -> String? {
        switch SiteTarget.makeCustom(name: name, rawURL: rawURL) {
        case .failure(let error):
            return error.localizedDescription
        case .success(let site):
            if enabledSiteTargets.contains(where: { $0.id == site.id || $0.urlString.caseInsensitiveCompare(site.urlString) == .orderedSame }) {
                return "该测速网站已在列表中"
            }
            enabledSiteTargets.append(site)
            return nil
        }
    }

    func addSuggestedSite(_ site: SiteTarget) {
        guard !enabledSiteTargets.contains(where: { $0.id == site.id }) else { return }
        enabledSiteTargets.append(site)
    }

    func removeCustomSite(id: String) {
        guard enabledSiteTargets.count > 1 else { return }
        enabledSiteTargets.removeAll { $0.id == id && !$0.isBuiltin }
    }

    // MARK: - Custom Routing Rules

    func addCustomRule(
        matchType: CustomRuleMatchType,
        rawValue: String,
        action: CustomRuleAction,
        note: String = ""
    ) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "请输入有效的匹配内容"
        }
        if matchType == .ipCIDR, !SingBoxConfigBuilder.isValidIPOrCIDR(trimmed) {
            return "IP 或网段格式无效，请输入例如 10.20.0.0/16 或 1.2.3.4"
        }
        if matchType != .ipCIDR, trimmed.contains("://") || trimmed.contains("/") || trimmed.contains(" ") {
            return "域名规则仅需填写主机名或关键词，无需包含协议头或路径"
        }
        let lower = trimmed.lowercased()
        let exists = options.customRules.contains {
            $0.matchType == matchType && $0.value.lowercased() == lower
        }
        if exists {
            return "已存在相同的分流规则"
        }

        let rule = CustomRoutingRule(
            matchType: matchType,
            value: matchType == .ipCIDR ? trimmed : lower,
            action: action,
            enabled: true,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        options.customRules.insert(rule, at: 0)
        return nil
    }

    func toggleRule(id: UUID) {
        guard let idx = options.customRules.firstIndex(where: { $0.id == id }) else { return }
        options.customRules[idx].enabled.toggle()
    }

    func deleteRule(id: UUID) {
        options.customRules.removeAll { $0.id == id }
    }

    func applyPresetRules(_ preset: RulePresetPack) -> Int {
        var added = 0
        for item in preset.rules {
            if addCustomRule(matchType: item.matchType, rawValue: item.value, action: item.action, note: item.note) == nil {
                added += 1
            }
        }
        return added
    }

    // MARK: - Custom Bypass Hosts

    func addBypassHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "请输入要直连绕过的域名或 IP / 网段" }
        guard !trimmed.contains(" "), !trimmed.contains("://") else {
            return "请直接填写主机名、IP 或 CIDR，例如 10.0.0.0/8 或 internal.company.com"
        }
        if options.customBypassHosts.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return "该地址已在直连绕过列表中"
        }
        options.customBypassHosts.append(trimmed)
        return nil
    }

    func removeBypassHost(_ host: String) {
        options.customBypassHosts.removeAll { $0 == host }
    }

    // MARK: - Launch at Login (macOS 13 ServiceManagement)

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            launchAtLoginEnabled = true
            launchAtLoginStatusMessage = "已开启开机自启"
        case .requiresApproval:
            launchAtLoginEnabled = false
            launchAtLoginStatusMessage = "需要在「系统设置 → 通用 → 登录项」中允许「趣多多」"
        case .notRegistered, .notFound:
            launchAtLoginEnabled = false
            launchAtLoginStatusMessage = nil
        @unknown default:
            launchAtLoginEnabled = false
            launchAtLoginStatusMessage = nil
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            refreshLaunchAtLoginStatus()
            launchAtLoginStatusMessage = "修改登录项失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Local Rule-Set Cache (geosite-cn / geoip-cn)

    func refreshRuleSetStatuses() {
        let dir = try? SharedTunnelContainer.ruleSetDirectoryURL()
        let targets: [(String, String)] = [
            (VPNTunnelMetadata.geositeCNTag, VPNTunnelMetadata.geositeCNRemoteURL),
            (VPNTunnelMetadata.geoipCNTag, VPNTunnelMetadata.geoipCNRemoteURL)
        ]

        ruleSetStatuses = targets.map { tag, remoteURL in
            guard let dir else {
                return RuleSetFileStatus(tag: tag, remoteURL: remoteURL, exists: false, sizeBytes: 0, updatedAt: nil)
            }
            let fileURL = dir.appendingPathComponent("\(tag).srs")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path) {
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let modified = attrs[.modificationDate] as? Date
                return RuleSetFileStatus(tag: tag, remoteURL: remoteURL, exists: size > 0, sizeBytes: size, updatedAt: modified)
            }
            return RuleSetFileStatus(tag: tag, remoteURL: remoteURL, exists: false, sizeBytes: 0, updatedAt: nil)
        }
    }

    func updateLocalRuleSets(usingNode node: SubscriptionNode?) async {
        guard !isUpdatingRuleSets else { return }
        guard let dir = try? SharedTunnelContainer.ruleSetDirectoryURL() else {
            ruleSetUpdateMessage = "无法访问 App Group 共享目录，请检查签名配置"
            return
        }

        isUpdatingRuleSets = true
        ruleSetUpdateMessage = "正在更新国内分流规则集（geosite-cn / geoip-cn）…"
        defer {
            isUpdatingRuleSets = false
            refreshRuleSetStatuses()
        }

        let targets: [(String, String)] = [
            (VPNTunnelMetadata.geositeCNTag, VPNTunnelMetadata.geositeCNRemoteURL),
            (VPNTunnelMetadata.geoipCNTag, VPNTunnelMetadata.geoipCNRemoteURL)
        ]

        // Prefer downloading via isolated loopback proxy if a supported node is available,
        // falling back to system network so GitHub downloads succeed reliably in China.
        var coreSession: MeasurementCoreSession?
        var proxyPort: Int?
        if let node, node.isSupported {
            let core = MeasurementCoreSession()
            if let port = try? await core.start(node: node) {
                coreSession = core
                proxyPort = port
            }
        }
        defer { coreSession?.stop() }

        let session = Self.makeRuleSetSession(proxyPort: proxyPort)
        defer { session.invalidateAndCancel() }

        var succeededCount = 0
        var lastError: String?

        for (tag, urlString) in targets {
            guard let url = URL(string: urlString) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      data.count > 1024 else {
                    lastError = "\(tag) 返回无效数据"
                    continue
                }
                let dest = dir.appendingPathComponent("\(tag).srs")
                try data.write(to: dest, options: [.atomic])
                succeededCount += 1
            } catch {
                lastError = "\(tag) 下载失败（\(error.localizedDescription)）"
            }
        }

        if succeededCount == targets.count {
            ruleSetUpdateMessage = "已完成 \(succeededCount) 份国内规则集本地缓存，后续启用「规则分流」将直接离线加载。"
        } else if succeededCount > 0 {
            ruleSetUpdateMessage = "已更新 \(succeededCount)/\(targets.count) 份规则集（\(lastError ?? "部分失败")）。"
        } else {
            ruleSetUpdateMessage = "规则集更新失败：\(lastError ?? "请检查网络连接或先连接 VPN 后重试")。"
        }
    }

    func clearLocalRuleSets() {
        guard let dir = try? SharedTunnelContainer.ruleSetDirectoryURL() else { return }
        for tag in [VPNTunnelMetadata.geositeCNTag, VPNTunnelMetadata.geoipCNTag] {
            let fileURL = dir.appendingPathComponent("\(tag).srs")
            try? FileManager.default.removeItem(at: fileURL)
        }
        ruleSetUpdateMessage = "已清除本地缓存，下次连接时 sing-box 将按需自动拉取。"
        refreshRuleSetStatuses()
    }

    private func persistOptions() {
        guard let data = try? JSONEncoder().encode(options) else { return }
        defaults.set(data, forKey: Keys.runtimeOptions)
    }

    private func persistSiteTargets() {
        guard let data = try? JSONEncoder().encode(enabledSiteTargets) else { return }
        defaults.set(data, forKey: Keys.siteTargets)
    }

    private func persistAutoBenchmark() {
        guard let data = try? JSONEncoder().encode(autoBenchmark) else { return }
        defaults.set(data, forKey: Keys.autoBenchmark)
    }

    private static func makeRuleSetSession(proxyPort: Int?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        if let proxyPort {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: proxyPort,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: proxyPort
            ]
        }
        return URLSession(configuration: config)
    }
}

enum RulePresetPack: String, CaseIterable, Identifiable {
    case aiServices
    case devTools
    case cnDirectFix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aiServices: return "AI 服务强制走代理"
        case .devTools: return "GitHub / 开发服务走代理"
        case .cnDirectFix: return "常见国内服务强制直连"
        }
    }

    var rules: [(matchType: CustomRuleMatchType, value: String, action: CustomRuleAction, note: String)] {
        switch self {
        case .aiServices:
            return [
                (.domainSuffix, "openai.com", .proxy, "OpenAI"),
                (.domainSuffix, "chatgpt.com", .proxy, "ChatGPT"),
                (.domainSuffix, "claude.ai", .proxy, "Claude"),
                (.domainSuffix, "anthropic.com", .proxy, "Anthropic"),
                (.domainSuffix, "gemini.google.com", .proxy, "Gemini")
            ]
        case .devTools:
            return [
                (.domainSuffix, "github.com", .proxy, "GitHub"),
                (.domainSuffix, "githubusercontent.com", .proxy, "GitHub Raw"),
                (.domainSuffix, "npmjs.org", .proxy, "npm"),
                (.domainSuffix, "docker.io", .proxy, "Docker Hub")
            ]
        case .cnDirectFix:
            return [
                (.domainSuffix, "weixin.qq.com", .direct, "微信"),
                (.domainSuffix, "alipay.com", .direct, "支付宝"),
                (.domainSuffix, "dingtalk.com", .direct, "钉钉")
            ]
        }
    }
}
