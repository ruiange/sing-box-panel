import Foundation

struct SpeedTestEndpoint: Codable, Equatable, Sendable {
    let host: String
    let downloadBaseURL: String
    let uploadURL: String
    let probeURL: String

    static let cloudflare = SpeedTestEndpoint(
        host: "speed.cloudflare.com",
        downloadBaseURL: "https://speed.cloudflare.com/__down",
        uploadURL: "https://speed.cloudflare.com/__up",
        probeURL: "https://speed.cloudflare.com/__down?bytes=0"
    )

    func downloadURL(bytes: Int) -> URL? {
        URL(string: "\(downloadBaseURL)?bytes=\(bytes)")
    }
}

struct MeasurementBudget: Codable, Equatable, Sendable {
    let maxDirectionBytes: Int64
    let maxLaunchSeconds: Double
    let drainGraceSeconds: Double
    let maxConcurrency: Int
    let idleProbeCount: Int
    let siteRequestCount: Int
    let siteTimeoutSeconds: Double
    let siteMaxRedirects: Int
    let siteMaxBodyBytes: Int

    static let standard = MeasurementBudget(
        maxDirectionBytes: 50 * 1024 * 1024,
        maxLaunchSeconds: 10.0,
        drainGraceSeconds: 5.0,
        maxConcurrency: 2,
        idleProbeCount: 5,
        siteRequestCount: 5,
        siteTimeoutSeconds: 10.0,
        siteMaxRedirects: 5,
        siteMaxBodyBytes: 2 * 1024 * 1024
    )

    var maxDirectionMB: Int {
        Int(maxDirectionBytes / (1024 * 1024))
    }

    var maxRoundTripMB: Int {
        maxDirectionMB * 2
    }
}

enum SpeedTestRunMode: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case full
    case sitesOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .full: return "完整测速"
        case .sitesOnly: return "只测网站"
        }
    }
}

enum MeasurementPhase: Equatable, Sendable {
    case idle
    case suspendingVPN
    case preparingCore
    case idleLatency(completed: Int, total: Int)
    case downloading(elapsed: Double)
    case uploading(elapsed: Double)
    case testingSites(siteName: String, completed: Int, total: Int)
    case restoringVPN
    case completed
    case cancelled
    case failed(message: String)

    var isRunning: Bool {
        switch self {
        case .suspendingVPN, .preparingCore, .idleLatency, .downloading, .uploading, .testingSites, .restoringVPN:
            return true
        case .idle, .completed, .cancelled, .failed:
            return false
        }
    }

    var statusText: String {
        switch self {
        case .idle:
            return "就绪"
        case .suspendingVPN:
            return "正在临时暂停系统 VPN，避免套娃测速…"
        case .preparingCore:
            return "正在启动独立 sing-box 测速核心…"
        case .idleLatency(let completed, let total):
            return "正在测量空闲延迟（\(completed)/\(total)）…"
        case .downloading(let elapsed):
            return String(format: "正在测量下载速度与负载延迟（%.0f s）…", elapsed)
        case .uploading(let elapsed):
            return String(format: "正在测量上传速度（%.0f s）…", elapsed)
        case .testingSites(let siteName, let completed, let total):
            return "正在测试网站响应：\(siteName)（\(completed)/\(total)）…"
        case .restoringVPN:
            return "测速结束，正在自动恢复系统 VPN…"
        case .completed:
            return "测速完成"
        case .cancelled:
            return "已取消测速"
        case .failed(let message):
            return message
        }
    }
}

struct ThroughputSample: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let elapsedSeconds: Double
    let mbps: Double

    init(id: UUID = UUID(), elapsedSeconds: Double, mbps: Double) {
        self.id = id
        self.elapsedSeconds = elapsedSeconds
        self.mbps = mbps
    }
}

struct DirectionMeasurement: Codable, Equatable, Sendable {
    enum Status: Codable, Equatable, Sendable {
        case succeeded
        case partial(reason: String)
        case failed(reason: String)
        case cancelled

        var isCompleteSuccess: Bool {
            if case .succeeded = self { return true }
            return false
        }

        var failureReason: String? {
            switch self {
            case .partial(let reason), .failed(let reason):
                return reason
            case .succeeded, .cancelled:
                return nil
            }
        }
    }

    let payloadBytes: Int64
    let durationSeconds: Double
    let mbps: Double?
    let isShortEstimate: Bool
    let status: Status
    let samples: [ThroughputSample]

    static func computeMbps(payloadBytes: Int64, durationSeconds: Double) -> Double? {
        guard payloadBytes > 0, durationSeconds > 0.001 else { return nil }
        return (Double(payloadBytes) * 8.0) / durationSeconds / 1_000_000.0
    }
}

struct LatencySummary: Codable, Equatable, Sendable {
    let samplesMs: [Double]
    let attemptedCount: Int

    var medianMs: Double? {
        MeasurementMath.median(samplesMs)
    }

    var maxMs: Double? {
        samplesMs.max()
    }

    var hasEnoughSamplesForDelta: Bool {
        samplesMs.count >= 3
    }
}

/// Website measurement target supporting 8 built-in popular services plus unlimited custom HTTPS sites.
/// Maintains Codable backwards compatibility with legacy string-encoded enum values ("Google", "ChatGPT", "Claude").
struct SiteTarget: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortLabel: String
    let urlString: String
    let category: String
    let isBuiltin: Bool

    var rawValue: String { displayName }

    var url: URL {
        URL(string: urlString) ?? URL(string: "https://www.google.com/")!
    }

    static let google = SiteTarget(
        id: "Google",
        displayName: "Google",
        shortLabel: "G",
        urlString: "https://www.google.com/",
        category: "搜索",
        isBuiltin: true
    )
    static let chatGPT = SiteTarget(
        id: "ChatGPT",
        displayName: "ChatGPT",
        shortLabel: "GPT",
        urlString: "https://chatgpt.com/",
        category: "AI",
        isBuiltin: true
    )
    static let claude = SiteTarget(
        id: "Claude",
        displayName: "Claude",
        shortLabel: "C",
        urlString: "https://claude.ai/",
        category: "AI",
        isBuiltin: true
    )
    static let gemini = SiteTarget(
        id: "Gemini",
        displayName: "Gemini",
        shortLabel: "Gem",
        urlString: "https://gemini.google.com/",
        category: "AI",
        isBuiltin: true
    )
    static let github = SiteTarget(
        id: "GitHub",
        displayName: "GitHub",
        shortLabel: "GH",
        urlString: "https://github.com/",
        category: "开发",
        isBuiltin: true
    )
    static let youtube = SiteTarget(
        id: "YouTube",
        displayName: "YouTube",
        shortLabel: "YT",
        urlString: "https://www.youtube.com/",
        category: "视频",
        isBuiltin: true
    )
    static let netflix = SiteTarget(
        id: "Netflix",
        displayName: "Netflix",
        shortLabel: "NF",
        urlString: "https://www.netflix.com/",
        category: "流媒体",
        isBuiltin: true
    )
    static let xTwitter = SiteTarget(
        id: "X",
        displayName: "X (Twitter)",
        shortLabel: "X",
        urlString: "https://x.com/",
        category: "社交",
        isBuiltin: true
    )

    static let coreThree: [SiteTarget] = [.google, .chatGPT, .claude]

    static let builtinPresets: [SiteTarget] = [
        .google,
        .chatGPT,
        .claude,
        .gemini,
        .github,
        .youtube,
        .netflix,
        .xTwitter
    ]

    /// Quick-add popular community suggestions beyond the 8 built-in defaults.
    static let quickAddSuggestions: [SiteTarget] = [
        SiteTarget(id: "custom:web.telegram.org", displayName: "Telegram", shortLabel: "TG", urlString: "https://web.telegram.org/", category: "通讯", isBuiltin: false),
        SiteTarget(id: "custom:www.reddit.com", displayName: "Reddit", shortLabel: "RD", urlString: "https://www.reddit.com/", category: "社区", isBuiltin: false),
        SiteTarget(id: "custom:discord.com", displayName: "Discord", shortLabel: "DC", urlString: "https://discord.com/", category: "通讯", isBuiltin: false),
        SiteTarget(id: "custom:www.wikipedia.org", displayName: "Wikipedia", shortLabel: "WK", urlString: "https://www.wikipedia.org/", category: "百科", isBuiltin: false)
    ]

    static var allCases: [SiteTarget] { builtinPresets }

    static func builtin(forLegacyRawValue raw: String) -> SiteTarget? {
        builtinPresets.first { $0.id == raw || $0.displayName == raw }
    }

    static func makeCustom(name: String, rawURL: String) -> Result<SiteTarget, SiteTargetValidationError> {
        var trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            return .failure(.emptyURL)
        }
        if !trimmedURL.contains("://") {
            trimmedURL = "https://\(trimmedURL)"
        }
        guard let components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              host.contains(".") else {
            return .failure(.invalidHTTPSURL)
        }

        let normalizedURLString: String
        if components.path.isEmpty {
            var copy = components
            copy.path = "/"
            normalizedURLString = copy.url?.absoluteString ?? trimmedURL
        } else {
            normalizedURLString = components.url?.absoluteString ?? trimmedURL
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? host : trimmedName
        let cleanShort = String(resolvedName.replacingOccurrences(of: " ", with: "").prefix(3)).uppercased()
        let id = "custom:\(host.lowercased())\(components.path.lowercased())"

        return .success(SiteTarget(
            id: id,
            displayName: resolvedName,
            shortLabel: cleanShort.isEmpty ? "WEB" : cleanShort,
            urlString: normalizedURLString,
            category: "自定义",
            isBuiltin: false
        ))
    }

    init(
        id: String,
        displayName: String,
        shortLabel: String,
        urlString: String,
        category: String,
        isBuiltin: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.shortLabel = shortLabel
        self.urlString = urlString
        self.category = category
        self.isBuiltin = isBuiltin
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, shortLabel, urlString, category, isBuiltin
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let legacyRaw = try? single.decode(String.self) {
            if let matched = Self.builtin(forLegacyRawValue: legacyRaw) {
                self = matched
                return
            }
            self = SiteTarget(
                id: legacyRaw,
                displayName: legacyRaw,
                shortLabel: String(legacyRaw.prefix(3)).uppercased(),
                urlString: "https://www.google.com/",
                category: "自定义",
                isBuiltin: false
            )
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.shortLabel = try container.decodeIfPresent(String.self, forKey: .shortLabel)
            ?? String(displayName.prefix(3)).uppercased()
        self.urlString = try container.decode(String.self, forKey: .urlString)
        self.category = try container.decodeIfPresent(String.self, forKey: .category) ?? "自定义"
        self.isBuiltin = try container.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(shortLabel, forKey: .shortLabel)
        try container.encode(urlString, forKey: .urlString)
        try container.encode(category, forKey: .category)
        try container.encode(isBuiltin, forKey: .isBuiltin)
    }
}

enum SiteTargetValidationError: LocalizedError, Equatable {
    case emptyURL
    case invalidHTTPSURL

    var errorDescription: String? {
        switch self {
        case .emptyURL:
            return "请输入网站域名或 HTTPS 地址"
        case .invalidHTTPSURL:
            return "请输入有效的 HTTPS 网站地址（例如 https://www.youtube.com/ 或 cursor.com）"
        }
    }
}

enum SiteAccessClassification: String, Codable, Equatable, Hashable, Sendable {
    case homepageReturned = "首页已返回"
    case verificationRequired = "要求验证"
    case loginRedirect = "跳转登录"
    case accessDenied = "访问被拒绝"
    case rateLimited = "请求受限"
    case truncatedBody = "正文截断"
    case timeout = "请求超时"
    case certificateError = "证书错误"
    case networkError = "连接失败"
    case unrecognizedContent = "内容未识别"
    case cancelled = "已取消"

    var isPositive: Bool {
        self == .homepageReturned
    }

    var isWarning: Bool {
        switch self {
        case .verificationRequired, .loginRedirect, .rateLimited, .truncatedBody, .unrecognizedContent:
            return true
        default:
            return false
        }
    }
}

struct SiteAttemptRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let attemptIndex: Int
    let firstByteMs: Double?
    let totalPageMs: Double?
    let initialStatusCode: Int?
    let finalStatusCode: Int?
    let finalHost: String?
    let redirectChain: [String]
    let receivedBytes: Int
    let classification: SiteAccessClassification
    let errorSummary: String?

    init(
        id: UUID = UUID(),
        attemptIndex: Int,
        firstByteMs: Double?,
        totalPageMs: Double?,
        initialStatusCode: Int?,
        finalStatusCode: Int?,
        finalHost: String?,
        redirectChain: [String],
        receivedBytes: Int,
        classification: SiteAccessClassification,
        errorSummary: String?
    ) {
        self.id = id
        self.attemptIndex = attemptIndex
        self.firstByteMs = firstByteMs
        self.totalPageMs = totalPageMs
        self.initialStatusCode = initialStatusCode
        self.finalStatusCode = finalStatusCode
        self.finalHost = finalHost
        self.redirectChain = redirectChain
        self.receivedBytes = receivedBytes
        self.classification = classification
        self.errorSummary = errorSummary
    }
}

struct SiteMeasurementResult: Identifiable, Codable, Equatable, Sendable {
    enum Tone: String, Codable, Equatable, Sendable {
        case good
        case warning
        case error
        case neutral
    }

    var id: String { site.id }

    let site: SiteTarget
    let targetURL: String
    let plannedAttempts: Int
    let attempts: [SiteAttemptRecord]

    var completedAttempts: [SiteAttemptRecord] {
        attempts.filter { $0.classification != .cancelled }
    }

    var homepageSuccessCount: Int {
        completedAttempts.filter { $0.classification == .homepageReturned }.count
    }

    var wasPartiallyCancelled: Bool {
        completedAttempts.count < plannedAttempts
    }

    var successFractionText: String {
        let count = completedAttempts.count
        if count == 0 {
            return "0/\(plannedAttempts)"
        }
        if count < plannedAttempts {
            return "已测 \(homepageSuccessCount)/\(count)"
        }
        return "\(homepageSuccessCount)/\(count)"
    }

    var medianFirstByteMs: Double? {
        MeasurementMath.median(completedAttempts.compactMap(\.firstByteMs))
    }

    var slowestFirstByteMs: Double? {
        completedAttempts.compactMap(\.firstByteMs).max()
    }

    var medianPageTimeMs: Double? {
        let values = completedAttempts
            .filter { $0.classification == .homepageReturned }
            .compactMap(\.totalPageMs)
        return MeasurementMath.median(values)
    }

    var statusSummaryText: String {
        let completed = completedAttempts
        if completed.isEmpty {
            return attempts.isEmpty ? "等待测试" : "已取消"
        }

        var order: [SiteAccessClassification] = []
        var counts: [SiteAccessClassification: Int] = [:]
        for item in completed {
            if counts[item.classification] == nil {
                order.append(item.classification)
            }
            counts[item.classification, default: 0] += 1
        }

        if order.count == 1, let single = order.first {
            return single.rawValue
        }

        return order
            .map { "\($0.rawValue)×\(counts[$0] ?? 0)" }
            .joined(separator: " · ")
    }

    var statusTone: Tone {
        let completed = completedAttempts
        guard !completed.isEmpty else { return .neutral }
        if completed.allSatisfy({ $0.classification == .homepageReturned }) {
            return .good
        }
        if completed.contains(where: { $0.classification.isPositive || $0.classification.isWarning }) {
            return .warning
        }
        return .error
    }
}

struct NodeMeasurementReport: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let finishedAt: Date
    let mode: SpeedTestRunMode
    let nodeTag: String
    let nodeProtocol: NodeProtocolKind
    let nodeEndpointSummary: String?
    let speedEndpointHost: String
    let budget: MeasurementBudget
    let download: DirectionMeasurement?
    let upload: DirectionMeasurement?
    let idleLatency: LatencySummary?
    let loadedLatency: LatencySummary?
    let siteResults: [SiteMeasurementResult]
    let wasCancelled: Bool
    let failureMessage: String?

    var latencyIncreaseMs: Double? {
        guard let idle = idleLatency,
              let loaded = loadedLatency,
              idle.hasEnoughSamplesForDelta,
              loaded.hasEnoughSamplesForDelta,
              let idleMedian = idle.medianMs,
              let loadedMedian = loaded.medianMs else {
            return nil
        }
        return loadedMedian - idleMedian
    }

    var latencyDeltaBadgeText: String? {
        if let delta = latencyIncreaseMs {
            let rounded = Int(delta.rounded())
            return rounded >= 0 ? "+\(rounded) ms" : "\(rounded) ms"
        }
        if let loaded = loadedLatency, loaded.attemptedCount > 0, !loaded.hasEnoughSamplesForDelta {
            return "样本不足"
        }
        return nil
    }

    var isRankableForSpeed: Bool {
        guard !wasCancelled,
              let download,
              download.status.isCompleteSuccess,
              !download.isShortEstimate,
              download.mbps != nil else {
            return false
        }
        return true
    }

    var totalPayloadBytes: Int64 {
        (download?.payloadBytes ?? 0) + (upload?.payloadBytes ?? 0)
    }
}

struct ProtocolComparisonReport: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let startedAt: Date
    let finishedAt: Date
    let mode: SpeedTestRunMode
    let speedEndpointHost: String
    let budget: MeasurementBudget
    let results: [NodeMeasurementReport]
    let wasCancelled: Bool
}

enum HistoryRecord: Identifiable, Codable, Equatable, Sendable {
    case single(NodeMeasurementReport)
    case comparison(ProtocolComparisonReport)

    var id: UUID {
        switch self {
        case .single(let report): return report.id
        case .comparison(let report): return report.id
        }
    }

    var startedAt: Date {
        switch self {
        case .single(let report): return report.startedAt
        case .comparison(let report): return report.startedAt
        }
    }

    var title: String {
        switch self {
        case .single(let report):
            return "\(report.nodeTag) · \(report.mode.displayName)"
        case .comparison(let report):
            return "协议对比（\(report.results.count) 项 · \(report.mode.displayName)）"
        }
    }
}

// MARK: - Scheduled Auto-Benchmark & Best Node Recommendation

enum AutoBenchmarkInterval: Int, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case minutes15 = 15
    case minutes30 = 30
    case minutes60 = 60
    case minutes120 = 120
    case minutes360 = 360

    var id: Int { rawValue }

    var seconds: TimeInterval {
        TimeInterval(rawValue * 60)
    }

    var displayName: String {
        switch self {
        case .minutes15: return "每 15 分钟"
        case .minutes30: return "每 30 分钟（推荐）"
        case .minutes60: return "每 1 小时"
        case .minutes120: return "每 2 小时"
        case .minutes360: return "每 6 小时"
        }
    }
}

enum AutoBenchmarkProfile: String, CaseIterable, Identifiable, Codable, Equatable, Sendable {
    case latencyOnly
    case balanced
    case thorough

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .latencyOnly: return "极速延迟优选（省流量）"
        case .balanced: return "均衡优选（延迟 + 1 MB 快测）"
        case .thorough: return "深度优选（延迟 + 4 MB 测速）"
        }
    }

    var shortName: String {
        switch self {
        case .latencyOnly: return "极速延迟"
        case .balanced: return "均衡优选"
        case .thorough: return "深度优选"
        }
    }

    var probeCount: Int {
        switch self {
        case .latencyOnly: return 2
        case .balanced: return 2
        case .thorough: return 3
        }
    }

    var quickDownloadBytes: Int? {
        switch self {
        case .latencyOnly: return nil
        case .balanced: return 1_000_000
        case .thorough: return 4_000_000
        }
    }
}

struct AutoBenchmarkSettings: Codable, Equatable, Sendable {
    var enabled: Bool
    var interval: AutoBenchmarkInterval
    var profile: AutoBenchmarkProfile
    var autoSwitchEnabled: Bool
    var runOnLaunch: Bool
    /// Minimum score improvement over a healthy current node before auto-switching (prevents flapping).
    var minScoreImprovement: Double

    static let `default` = AutoBenchmarkSettings(
        enabled: true,
        interval: .minutes30,
        profile: .balanced,
        autoSwitchEnabled: true,
        runOnLaunch: true,
        minScoreImprovement: 12.0
    )
}

struct NodeBenchmarkScore: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let nodeTag: String
    let protocolKind: NodeProtocolKind
    let endpointSummary: String?
    let latencyMs: Int?
    let downloadMbps: Double?
    let reachable: Bool
    let score: Double
    let measuredAt: Date

    var roundedScore: Int {
        Int(score.rounded())
    }

    var hasValidScore: Bool {
        reachable && score > 0
    }

    var summaryLine: String {
        guard reachable, let latencyMs else {
            return "节点超时或不可达"
        }
        guard score > 0 else {
            return "未计分（下载失败）· \(latencyMs) ms"
        }
        var parts = ["综合 \(roundedScore) 分", "\(latencyMs) ms"]
        if let downloadMbps {
            parts.append("↓ \(MeasurementMath.formatMbps(downloadMbps)) Mbps")
        }
        return parts.joined(separator: " · ")
    }
}

struct AutoBenchmarkSummary: Identifiable, Codable, Equatable, Sendable {
    enum Trigger: String, Codable, Equatable, Sendable {
        case scheduled
        case manual
        case launch

        var label: String {
            switch self {
            case .scheduled: return "定时优选"
            case .manual: return "手动优选"
            case .launch: return "启动优选"
            }
        }
    }

    let id: UUID
    let startedAt: Date
    let finishedAt: Date
    let profile: AutoBenchmarkProfile
    let trigger: Trigger
    let scores: [NodeBenchmarkScore]
    let bestNodeID: String?
    let switchedFromTag: String?
    let switchedToTag: String?
    let zeroDowntimeBypass: Bool
    let note: String

    var bestScore: NodeBenchmarkScore? {
        guard let bestNodeID else { return nil }
        return scores.first { $0.id == bestNodeID }
    }
}

enum NodeScorer {
    static func latencyScore(ms: Double) -> Double {
        guard ms > 0 else { return 0 }
        if ms <= 80 { return 100.0 }
        if ms <= 250 {
            return 100.0 - (ms - 80.0) / 170.0 * 30.0
        }
        if ms <= 600 {
            return 70.0 - (ms - 250.0) / 350.0 * 45.0
        }
        return max(5.0, 25.0 - (ms - 600.0) / 40.0)
    }

    static func speedScore(mbps: Double) -> Double {
        guard mbps > 0 else { return 0 }
        let normalized = log2(1.0 + mbps) / log2(1.0 + 150.0) * 100.0
        return min(100.0, max(0.0, normalized))
    }

    static func computeScore(
        latencyMs: Double?,
        downloadMbps: Double?,
        successfulProbeCount: Int,
        profile: AutoBenchmarkProfile
    ) -> Double {
        guard let latencyMs, latencyMs.isFinite, latencyMs > 0, successfulProbeCount > 0 else { return 0 }
        let successRate = Double(min(successfulProbeCount, profile.probeCount)) / Double(profile.probeCount)
        let latencyPoints = latencyScore(ms: latencyMs)
        let latencyWeight: Double
        switch profile {
        case .latencyOnly:
            return latencyPoints * successRate
        case .balanced:
            latencyWeight = 0.50
        case .thorough:
            latencyWeight = 0.35
        }
        // The bandwidth profiles require a completed download to rank the node.
        guard let downloadMbps, downloadMbps.isFinite, downloadMbps > 0 else { return 0 }
        let points = latencyWeight * latencyPoints + (1 - latencyWeight) * speedScore(mbps: downloadMbps)
        return points * successRate
    }

    static func shouldAutoSwitch(
        currentNodeID: String?,
        best: NodeBenchmarkScore,
        allScores: [NodeBenchmarkScore],
        minImprovement: Double
    ) -> Bool {
        guard best.reachable, best.score > 0 else { return false }
        guard let currentNodeID else { return true }
        if best.id == currentNodeID { return false }
        guard let current = allScores.first(where: { $0.id == currentNodeID }),
              current.reachable,
              current.score > 0 else {
            // Current node failed or became unreachable: failover immediately.
            return true
        }
        return (best.score - current.score) >= max(0, minImprovement)
    }
}

enum MeasurementMath {
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    static func formatMbps(_ value: Double?, decimals: Int = 1) -> String {
        guard let value, value.isFinite else { return "—" }
        if decimals == 0 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.\(decimals)f", value)
    }

    static func formatMs(_ value: Double?, includeUnit: Bool = true) -> String {
        guard let value, value.isFinite else { return "—" }
        let rounded = Int(value.rounded())
        return includeUnit ? "\(rounded) ms" : "\(rounded)"
    }

    static func formatMegabytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000.0
        if mb < 0.1 {
            let kb = Double(bytes) / 1_000.0
            return String(format: "%.0f KB", kb)
        }
        return String(format: "%.1f MB", mb)
    }
}
