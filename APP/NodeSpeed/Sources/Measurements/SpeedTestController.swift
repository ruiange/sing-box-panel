import Combine
import Darwin
import Foundation
import Network
import OSLog

enum NodeLatencyProbeState: Equatable, Sendable {
    case probing
    case measured(ms: Int)
    case failed
}

@MainActor
final class SpeedTestController: ObservableObject {
    @Published private(set) var phase: MeasurementPhase = .idle
    @Published private(set) var activeMode: SpeedTestRunMode = .full
    @Published private(set) var isComparisonRunning: Bool = false

    // Lightweight batch latency probing across available protocols
    @Published private(set) var isProbingAllNodes: Bool = false
    @Published private(set) var latencyProbeProgressText: String?
    @Published private(set) var nodeLatencies: [String: NodeLatencyProbeState] = [:]

    // Scheduled auto-benchmark & best-node recommendation
    @Published private(set) var isAutoBenchmarkRunning: Bool = false
    @Published private(set) var autoBenchmarkProgressText: String?
    @Published private(set) var nextScheduledBenchmarkAt: Date?
    @Published private(set) var lastAutoBenchmark: AutoBenchmarkSummary?
    @Published private(set) var nodeScores: [String: NodeBenchmarkScore] = [:]

    // Live single-node dashboard readings (nil = missing/not measured yet, distinct from 0)
    @Published private(set) var hasLiveSessionData: Bool = false
    @Published private(set) var liveDataIsHistorical: Bool = false
    @Published private(set) var activeTestedNodeTag: String?
    @Published private(set) var activeTestedProtocol: NodeProtocolKind?
    @Published private(set) var liveDownloadMbps: Double?
    @Published private(set) var liveUploadMbps: Double?
    @Published private(set) var liveIdleLatency: LatencySummary?
    @Published private(set) var liveLoadedLatency: LatencySummary?
    @Published private(set) var liveThroughputSamples: [ThroughputSample] = []
    @Published private(set) var liveSiteResults: [SiteMeasurementResult] = []
    @Published private(set) var lastSingleReport: NodeMeasurementReport?

    // Protocol comparison state
    @Published private(set) var comparisonProgressText: String?
    @Published private(set) var currentComparisonNodeTag: String?
    @Published private(set) var currentComparisonResults: [NodeMeasurementReport] = []
    @Published private(set) var lastComparisonReport: ProtocolComparisonReport?

    // Anti-nesting status & warnings
    @Published private(set) var vpnSuspendedNotice: String?
    @Published private(set) var externalVPNWarning: String?

    // History (last 30 runs)
    @Published private(set) var history: [HistoryRecord] = []

    let endpoint: SpeedTestEndpoint = .cloudflare
    let budget: MeasurementBudget = .standard

    private struct SuspendedVPNContext {
        let controller: VPNConnectionController
        let restoreNode: SubscriptionNode?
        let panelHost: String?
    }

    private let historyStore: any MeasurementHistoryStoring
    private let logger = Logger(subsystem: "com.ruiange.quduoduo", category: "SpeedTest")
    private var currentRunID = UUID()
    private var activeTask: Task<Void, Never>?
    private var activeCoreSession: MeasurementCoreSession?
    private var suspendedVPNContext: SuspendedVPNContext?

    private var schedulerTask: Task<Void, Never>?
    private var hasRunLaunchBenchmark = false
    private var isViewingPinnedHistoricalReport = false
    private var autoBenchmarkTrigger: AutoBenchmarkSummary.Trigger?
    private var appObservers = Set<AnyCancellable>()
    private weak var appSettings: AppSettingsStore?

    init(historyStore: any MeasurementHistoryStoring = FileMeasurementHistoryStore()) {
        self.historyStore = historyStore
        self.history = historyStore.load()
        refreshExternalVPNCheck(ourVPNConnected: false)
    }

    var isRunning: Bool {
        phase.isRunning || isComparisonRunning || isProbingAllNodes || isAutoBenchmarkRunning
    }

    var recommendedBestScore: NodeBenchmarkScore? {
        lastAutoBenchmark?.bestScore
    }

    func fastestProbedNode(in nodes: [SubscriptionNode]) -> SubscriptionNode? {
        if let bestID = lastAutoBenchmark?.bestNodeID,
           let matched = nodes.first(where: { $0.id == bestID && $0.isSupported }) {
            return matched
        }
        var bestNode: SubscriptionNode?
        var bestMs = Int.max
        for node in nodes where node.isSupported {
            if case .measured(let ms) = nodeLatencies[node.id], ms < bestMs {
                bestMs = ms
                bestNode = node
            }
        }
        return bestNode
    }

    var liveLatencyDeltaBadge: String? {
        if let idle = liveIdleLatency,
           let loaded = liveLoadedLatency,
           idle.hasEnoughSamplesForDelta,
           loaded.hasEnoughSamplesForDelta,
           let idleM = idle.medianMs,
           let loadedM = loaded.medianMs {
            let delta = Int((loadedM - idleM).rounded())
            return delta >= 0 ? "+\(delta) ms" : "\(delta) ms"
        }
        if let loaded = liveLoadedLatency, loaded.attemptedCount > 0, !loaded.hasEnoughSamplesForDelta {
            return "样本不足"
        }
        return nil
    }

    func refreshExternalVPNCheck(ourVPNConnected: Bool) {
        if ourVPNConnected {
            externalVPNWarning = nil
            return
        }
        externalVPNWarning = Self.detectExternalVPNInterface()
            ? "检测到其他活跃 VPN 接口，测速结果可能受二次转发影响，建议先断开其他 VPN 后再测。"
            : nil
    }

    func handleSelectedNodeChanged(to node: SubscriptionNode?) {
        isViewingPinnedHistoricalReport = false
        if isRunning && !isComparisonRunning && !isProbingAllNodes && !isAutoBenchmarkRunning {
            cancelCurrentRun()
        }
        restoreLatestReportIfIdle(for: node)
    }

    func restoreLatestReportIfIdle(for node: SubscriptionNode?) {
        let isForegroundSingleRunning = phase.isRunning && !isComparisonRunning && !isProbingAllNodes && !isAutoBenchmarkRunning
        guard !isForegroundSingleRunning else { return }
        if isViewingPinnedHistoricalReport && hasLiveSessionData { return }

        guard let node else {
            clearLiveDashboardReadings()
            return
        }

        // Already showing a real report for this exact node.
        if hasLiveSessionData,
           let current = lastSingleReport,
           current.nodeTag == node.tag,
           current.nodeProtocol == node.protocolKind {
            return
        }

        if let matched = latestHistoricalReport(for: node) {
            applyReportToDashboard(matched, isHistorical: true)
        } else {
            clearLiveDashboardReadings()
        }
    }

    func loadReportIntoDashboard(_ report: NodeMeasurementReport) {
        let isForegroundSingleRunning = phase.isRunning && !isComparisonRunning && !isProbingAllNodes && !isAutoBenchmarkRunning
        guard !isForegroundSingleRunning else { return }
        isViewingPinnedHistoricalReport = true
        applyReportToDashboard(report, isHistorical: true)
    }

    private func latestHistoricalReport(for node: SubscriptionNode) -> NodeMeasurementReport? {
        for record in history {
            switch record {
            case .single(let report):
                if report.nodeTag == node.tag && report.nodeProtocol == node.protocolKind {
                    return report
                }
            case .comparison(let comparison):
                if let report = comparison.results.first(where: {
                    $0.nodeTag == node.tag && $0.nodeProtocol == node.protocolKind
                }) {
                    return report
                }
            }
        }
        return nil
    }

    private func applyReportToDashboard(_ report: NodeMeasurementReport, isHistorical: Bool) {
        hasLiveSessionData = true
        liveDataIsHistorical = isHistorical
        activeMode = report.mode
        activeTestedNodeTag = report.nodeTag
        activeTestedProtocol = report.nodeProtocol
        liveDownloadMbps = report.download?.mbps
        liveUploadMbps = report.upload?.mbps
        liveIdleLatency = report.idleLatency
        liveLoadedLatency = report.loadedLatency
        liveThroughputSamples = report.download?.samples ?? []
        liveSiteResults = report.siteResults
        lastSingleReport = report
        if !isRunning {
            phase = .idle
        }
    }

    // MARK: - Scheduled Auto-Benchmark & Best-Node Selection

    func observeAutoBenchmark(settings: AppSettingsStore, subscriptions: SubscriptionStore, vpn: VPNConnectionController) {
        appObservers.removeAll()
        appSettings = settings
        // @Published emits before the assignment. Deliver on the following main turn so related
        // values (the active subscription and its selected node) form one committed snapshot.
        let candidates = subscriptions.$activeSubscription.map { $0?.parsed.supportedNodes ?? [] }.removeDuplicates()
        var previousNodes: [SubscriptionNode] = []
        settings.$autoBenchmark.removeDuplicates().combineLatest(candidates)
            .receive(on: RunLoop.main)
            .sink { [weak self, weak subscriptions, weak settings, weak vpn] values in
                guard let self, let subscriptions, let settings, let vpn else { return }
                let (options, nodes) = values
                guard options == settings.autoBenchmark, nodes == subscriptions.supportedNodes else { return }
                if previousNodes != nodes {
                    if !previousNodes.isEmpty && self.isRunning {
                        if nodes.isEmpty {
                            self.cancelCurrentRun(restoreVPNIfNeeded: false, clearSuspendedContext: true)
                        } else {
                            self.updateBenchmarkRestoreTarget(subscriptions)
                            self.cancelCurrentRun()
                        }
                    }
                    previousNodes = nodes
                    self.nodeScores.removeAll()
                    self.nodeLatencies.removeAll()
                    self.lastAutoBenchmark = nil
                    vpn.updateSubscriptionNodeBypassHosts(nodes)
                    vpn.refreshConfigPreview(for: subscriptions.selectedNode, panelHost: subscriptions.activeSubscription?.source.host)
                    self.restoreLatestReportIfIdle(for: subscriptions.selectedNode)
                }
                self.configureAutoBenchmarkScheduler(settingsStore: settings, subscriptionStore: subscriptions, vpnController: vpn)
            }
            .store(in: &appObservers)

        subscriptions.$selectedNodeID.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self, weak subscriptions, weak vpn] id in
                guard let subscriptions, subscriptions.selectedNodeID == id else { return }
                let node = subscriptions.selectedNode
                self?.updateBenchmarkRestoreTarget(subscriptions)
                vpn?.handleNodeSelectionChanged(to: node, panelHost: subscriptions.activeSubscription?.source.host)
                self?.handleSelectedNodeChanged(to: node)
            }
            .store(in: &appObservers)
    }

    private func updateBenchmarkRestoreTarget(_ subscriptions: SubscriptionStore) {
        guard let context = suspendedVPNContext else { return }
        suspendedVPNContext = SuspendedVPNContext(controller: context.controller,
                                                 restoreNode: subscriptions.selectedNode,
                                                 panelHost: subscriptions.activeSubscription?.source.host)
    }

    private func configureAutoBenchmarkScheduler(
        settingsStore: AppSettingsStore,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) {
        schedulerTask?.cancel()
        schedulerTask = nil
        if let trigger = autoBenchmarkTrigger, trigger != .manual { cancelCurrentRun() }

        let settings = settingsStore.autoBenchmark
        guard settings.enabled, !subscriptionStore.supportedNodes.isEmpty else {
            nextScheduledBenchmarkAt = nil
            return
        }

        let shouldLaunchSoon = settings.runOnLaunch
            && !hasRunLaunchBenchmark
            && !subscriptionStore.supportedNodes.isEmpty

        let firstDelaySeconds: TimeInterval = shouldLaunchSoon ? 6.0 : settings.interval.seconds
        nextScheduledBenchmarkAt = Date().addingTimeInterval(firstDelaySeconds)

        schedulerTask = Task { [weak self, weak settingsStore, weak subscriptionStore, weak vpnController] in
            guard let self else { return }
            var firstIteration = true

            while !Task.isCancelled {
                guard let settingsStore, let subscriptionStore, let vpnController else { return }
                let currentSettings = settingsStore.autoBenchmark
                guard currentSettings.enabled else {
                    self.nextScheduledBenchmarkAt = nil
                    return
                }

                let waitSeconds: TimeInterval
                let trigger: AutoBenchmarkSummary.Trigger
                if firstIteration && shouldLaunchSoon {
                    waitSeconds = 6.0
                    trigger = .launch
                } else {
                    waitSeconds = currentSettings.interval.seconds
                    trigger = .scheduled
                }
                firstIteration = false

                self.nextScheduledBenchmarkAt = Date().addingTimeInterval(waitSeconds)
                let sleepNs = UInt64(max(1.0, waitSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
                if Task.isCancelled { return }

                guard settingsStore.autoBenchmark.enabled else {
                    self.nextScheduledBenchmarkAt = nil
                    return
                }
                // A due check waits for manual work rather than consuming an entire interval.
                while self.isRunning || subscriptionStore.isBusy || vpnController.connectionState.isTransitioning {
                    self.nextScheduledBenchmarkAt = Date().addingTimeInterval(15)
                    do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                }
                guard !Task.isCancelled, settingsStore.autoBenchmark.enabled,
                      !subscriptionStore.supportedNodes.isEmpty else { return }
                if trigger == .launch { self.hasRunLaunchBenchmark = true }
                self.nextScheduledBenchmarkAt = nil
                await self.startAutoBenchmark(
                    trigger: trigger,
                    settings: settingsStore.autoBenchmark,
                    subscriptionStore: subscriptionStore,
                    vpnController: vpnController
                ).value
            }
        }
    }

    func triggerManualAutoBenchmark(
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) {
        guard !isRunning, !subscriptionStore.supportedNodes.isEmpty else { return }
        startAutoBenchmark(trigger: .manual, settings: settings,
                           subscriptionStore: subscriptionStore, vpnController: vpnController)
    }

    @discardableResult
    private func startAutoBenchmark(
        trigger: AutoBenchmarkSummary.Trigger,
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) -> Task<Void, Never> {
        let runID = UUID()
        currentRunID = runID
        autoBenchmarkTrigger = trigger
        isAutoBenchmarkRunning = true
        let run = Task {
            await self.runAutoBenchmarkCore(runID: runID, trigger: trigger, settings: settings,
                                            subscriptionStore: subscriptionStore, vpnController: vpnController)
            if self.isCurrentRun(runID) {
                self.autoBenchmarkTrigger = nil
                self.isAutoBenchmarkRunning = false
                self.activeTask = nil
            }
        }
        activeTask = run
        return run
    }

    private func runAutoBenchmarkCore(
        runID: UUID,
        trigger: AutoBenchmarkSummary.Trigger,
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) async {
        let nodes = subscriptionStore.supportedNodes
        guard !nodes.isEmpty, !Task.isCancelled, isCurrentRun(runID) else { return }

        let startedAt = Date()
        let selectedAtStart = subscriptionStore.selectedNodeID
        let subscriptionAtStart = subscriptionStore.activeSubscription?.source.importedAt
        isComparisonRunning = false
        isProbingAllNodes = false
        autoBenchmarkProgressText = "正在\(trigger.label)（0/\(nodes.count)）…"

        defer {
            if isCurrentRun(runID) {
                autoBenchmarkProgressText = nil
                if phase == .suspendingVPN || phase == .restoringVPN {
                    phase = .idle
                }
            }
        }

        func skipRound(_ reason: String) {
            lastAutoBenchmark = AutoBenchmarkSummary(
                id: UUID(), startedAt: startedAt, finishedAt: Date(), profile: settings.profile,
                trigger: trigger, scores: [], bestNodeID: nil, switchedFromTag: nil, switchedToTag: nil,
                zeroDowntimeBypass: false, note: reason
            )
        }

        let initialTunnelState = await vpnController.resolveMeasurementTunnelState()
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        guard initialTunnelState != .unavailable else {
            skipRound("系统 VPN 状态尚未稳定或无法读取，已跳过本轮优选。")
            return
        }
        let vpnIsActive = initialTunnelState == .connected
        let canBypassQuietly = vpnIsActive
            ? await canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController)
            : false
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        guard vpnController.measurementTunnelState == initialTunnelState else {
            skipRound("系统 VPN 状态已变化，已跳过本轮优选。")
            return
        }
        var didSuspendVPN = false

        if vpnIsActive && !canBypassQuietly {
            if trigger != .manual {
                skipRound("当前隧道未确认所有候选节点的地址都已从系统路由排除，为保持连接已跳过本轮后台优选。")
                return
            }
            didSuspendVPN = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
            guard isCurrentRun(runID) else { return }
            guard didSuspendVPN, vpnController.measurementTunnelState == .inactive else {
                if didSuspendVPN { await restoreSuspendedVPNIfNeeded(runID: runID) }
                guard isCurrentRun(runID) else { return }
                skipRound("系统 VPN 未确认已断开，已跳过本轮优选。")
                return
            }
        }

        guard let probeURL = URL(string: endpoint.probeURL) else {
            if didSuspendVPN {
                await restoreSuspendedVPNIfNeeded(runID: runID)
            }
            return
        }

        for node in nodes {
            nodeLatencies[node.id] = .probing
        }

        var scoredList: [NodeBenchmarkScore] = []

        for (index, node) in nodes.enumerated() {
            if Task.isCancelled || !isCurrentRun(runID) { break }
            autoBenchmarkProgressText = "\(trigger.label) \(index + 1)/\(nodes.count)：\(node.protocolKind.badgeTitle)…"
            nodeLatencies[node.id] = .probing

            let core = MeasurementCoreSession()
            activeCoreSession = core

            var probeSamples: [Double] = []
            var downloadMbps: Double?

            do {
                let port = try await core.start(node: node)
                let client = ProxyHTTPMeasureClient(proxyPort: port)

                for _ in 0..<settings.profile.probeCount {
                    if Task.isCancelled || !isCurrentRun(runID) { break }
                    if let ttfb = await client.probeTTFB(url: probeURL, timeout: 5.0, expectedPayloadBytes: 0) {
                        probeSamples.append(ttfb)
                    }
                }

                if !probeSamples.isEmpty,
                   let dlBytes = settings.profile.quickDownloadBytes,
                   !Task.isCancelled,
                   isCurrentRun(runID) {
                    downloadMbps = await client.measureQuickDownload(
                        bytes: dlBytes,
                        endpoint: endpoint,
                        timeout: 8.0
                    )
                }
            } catch {
                // Handled as unreachable below
            }

            core.stop()
            if activeCoreSession === core {
                activeCoreSession = nil
            }

            guard isCurrentRun(runID) else { return }

            let medianLatency = MeasurementMath.median(probeSamples)
            let reachable = medianLatency != nil
            let computedScore = NodeScorer.computeScore(
                latencyMs: medianLatency,
                downloadMbps: downloadMbps,
                successfulProbeCount: probeSamples.count,
                profile: settings.profile
            )
            let entry = NodeBenchmarkScore(
                id: node.id,
                nodeTag: node.tag,
                protocolKind: node.protocolKind,
                endpointSummary: node.endpointSummary,
                latencyMs: medianLatency.map { max(1, Int($0.rounded())) },
                downloadMbps: downloadMbps,
                reachable: reachable,
                score: computedScore,
                measuredAt: Date()
            )
            scoredList.append(entry)
            nodeScores[node.id] = entry
            if let ms = entry.latencyMs {
                nodeLatencies[node.id] = .measured(ms: ms)
            } else {
                nodeLatencies[node.id] = .failed
            }
        }

        guard isCurrentRun(runID) else { return }

        let sortedScores = scoredList.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return (lhs.latencyMs ?? Int.max) < (rhs.latencyMs ?? Int.max)
        }
        let best = sortedScores.first(where: { $0.reachable && $0.score > 0 })

        let previousTag = subscriptionStore.selectedNode?.tag
        var switchedFrom: String?
        var switchedTo: String?
        let noteText: String

        if let best {
            let selectionUnchanged = selectedAtStart == subscriptionStore.selectedNodeID
            let subscriptionUnchanged = subscriptionAtStart == subscriptionStore.activeSubscription?.source.importedAt
                && nodes == subscriptionStore.supportedNodes
            let switchEnabled = appSettings?.autoBenchmark.autoSwitchEnabled ?? settings.autoSwitchEnabled
            let minImprovement = appSettings?.autoBenchmark.minScoreImprovement ?? settings.minScoreImprovement
            let shouldSwitch = subscriptionUnchanged && selectionUnchanged && switchEnabled && NodeScorer.shouldAutoSwitch(
                currentNodeID: subscriptionStore.selectedNodeID,
                best: best,
                allScores: sortedScores,
                minImprovement: minImprovement
            )

            if shouldSwitch {
                subscriptionStore.selectNode(best.id)
                switchedFrom = previousTag
                switchedTo = best.nodeTag
                noteText = "已选用「\(best.nodeTag)」（\(best.summaryLine)）"
                logger.info("Auto-benchmark switched to optimal protocol: \(best.protocolKind.displayName, privacy: .public) score=\(best.roundedScore)")
            } else if !selectionUnchanged || !subscriptionUnchanged {
                noteText = "测速期间节点选择或订阅已变更，保留最新选择。"
            } else if best.id == subscriptionStore.selectedNodeID {
                noteText = "当前节点「\(best.nodeTag)」已是本轮最优（\(best.summaryLine)）"
            } else if switchEnabled {
                noteText = "推荐最优「\(best.nodeTag)」（\(best.summaryLine)），与当前节点分差不足 \(Int(minImprovement)) 分，保持当前连接不抖动"
            } else {
                noteText = "本轮推荐最优节点：「\(best.nodeTag)」（\(best.summaryLine)），可在主页一键切换"
            }
        } else {
            noteText = "本轮没有节点取得当前档位所需的有效测量结果，保留当前选择。"
        }

        if didSuspendVPN {
            updateBenchmarkRestoreTarget(subscriptionStore)
            await restoreSuspendedVPNIfNeeded(runID: runID)
            guard isCurrentRun(runID) else { return }
        }

        lastAutoBenchmark = AutoBenchmarkSummary(
            id: UUID(),
            startedAt: startedAt,
            finishedAt: Date(),
            profile: settings.profile,
            trigger: trigger,
            scores: sortedScores,
            bestNodeID: best?.id,
            switchedFromTag: switchedFrom,
            switchedToTag: switchedTo,
            zeroDowntimeBypass: vpnIsActive && canBypassQuietly,
            note: noteText
        )
    }

    /// Returns true if all candidate nodes use IP servers that are already excluded from the active TUN
    /// via `route_exclude_address`, allowing isolated loopback probes to bypass TUN cleanly with zero VPN downtime.
    private func canMeasureWithoutSuspendingVPN(
        nodes: [SubscriptionNode],
        vpnController: VPNConnectionController
    ) async -> Bool {
        let candidates = nodes.filter(\.isSupported)
        guard !candidates.isEmpty, let hosts = await vpnController.appliedExcludedHostsForMeasurement() else { return false }
        let exclusions = Set(hosts.compactMap(Self.literalAddressBytes))
        return candidates.allSatisfy { node in
            guard let server = node.effectiveDirectServerHost,
                  let bytes = Self.literalAddressBytes(server) else { return false }
            return exclusions.contains(bytes)
        }
    }

    private static func literalAddressBytes(_ raw: String) -> Data? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.contains("%"), !host.contains("/") else { return nil }
        return IPv4Address(host)?.rawValue ?? IPv6Address(host)?.rawValue
    }

    // MARK: - Lightweight Manual Batch Latency Probe

    func probeAllNodesLatency(
        nodes: [SubscriptionNode],
        vpnController: VPNConnectionController,
        restoreNode: SubscriptionNode?,
        panelHost: String?
    ) {
        let supported = nodes.filter(\.isSupported)
        guard !supported.isEmpty else { return }

        cancelCurrentRun(restoreVPNIfNeeded: false, clearSuspendedContext: false)

        let runID = UUID()
        currentRunID = runID
        isProbingAllNodes = true
        isComparisonRunning = false
        latencyProbeProgressText = "正在检测 0/\(supported.count) 个协议延迟…"
        for node in supported {
            nodeLatencies[node.id] = .probing
        }

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeBatchLatencyProbe(
                runID: runID,
                nodes: supported,
                vpnController: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
        }
    }

    // MARK: - Single Node Test & Comparison

    func startSingleTest(
        node: SubscriptionNode?,
        mode: SpeedTestRunMode,
        siteTargets: [SiteTarget] = SiteTarget.builtinPresets,
        vpnController: VPNConnectionController,
        panelHost: String?
    ) {
        guard let node, node.isSupported else {
            phase = .failed(message: "请先在「订阅管理」导入订阅并选择一个可用节点")
            return
        }

        let effectiveSites = siteTargets.isEmpty ? SiteTarget.coreThree : siteTargets
        cancelCurrentRun(restoreVPNIfNeeded: false, clearSuspendedContext: false)

        let runID = UUID()
        currentRunID = runID
        isComparisonRunning = false
        activeMode = mode
        resetLiveDashboardForNewRun(node: node, siteTargets: effectiveSites)

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeSingleRun(
                runID: runID,
                node: node,
                mode: mode,
                siteTargets: effectiveSites,
                vpnController: vpnController,
                panelHost: panelHost
            )
        }
    }

    /// Re-tests a single website against the selected node while preserving existing bandwidth/latency
    /// and other website measurements already displayed for the same node.
    func retestSingleSite(
        _ target: SiteTarget,
        node: SubscriptionNode?,
        allEnabledSites: [SiteTarget],
        vpnController: VPNConnectionController,
        panelHost: String?
    ) {
        guard let node, node.isSupported else {
            phase = .failed(message: "请先在「订阅管理」导入订阅并选择一个可用节点")
            return
        }
        guard !isRunning else { return }

        let runID = UUID()
        currentRunID = runID
        isComparisonRunning = false
        isViewingPinnedHistoricalReport = false
        liveDataIsHistorical = false

        let preserveExisting = hasLiveSessionData
            && activeTestedNodeTag == node.tag
            && activeTestedProtocol == node.protocolKind

        if !preserveExisting {
            activeMode = .sitesOnly
            resetLiveDashboardForNewRun(node: node, siteTargets: allEnabledSites.isEmpty ? [target] : allEnabledSites)
        } else {
            updateSiteResult(
                &liveSiteResults,
                with: SiteMeasurementResult(
                    site: target,
                    targetURL: target.urlString,
                    plannedAttempts: budget.siteRequestCount,
                    attempts: []
                )
            )
        }

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeSingleSiteRetest(
                runID: runID,
                target: target,
                node: node,
                preserveExisting: preserveExisting,
                vpnController: vpnController,
                panelHost: panelHost
            )
        }
    }

    func startComparison(
        nodes: [SubscriptionNode],
        mode: SpeedTestRunMode,
        siteTargets: [SiteTarget] = SiteTarget.builtinPresets,
        vpnController: VPNConnectionController,
        restoreNode: SubscriptionNode?,
        panelHost: String?
    ) {
        let supported = nodes.filter(\.isSupported)
        guard !supported.isEmpty else {
            phase = .failed(message: "请至少选择一个可用协议节点进行对比")
            return
        }

        let effectiveSites = siteTargets.isEmpty ? SiteTarget.coreThree : siteTargets
        cancelCurrentRun(restoreVPNIfNeeded: false, clearSuspendedContext: false)

        let runID = UUID()
        currentRunID = runID
        isComparisonRunning = true
        activeMode = mode
        currentComparisonResults = []
        currentComparisonNodeTag = nil
        comparisonProgressText = "准备对比 \(supported.count) 个协议…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.executeComparisonRun(
                runID: runID,
                nodes: supported,
                mode: mode,
                siteTargets: effectiveSites,
                vpnController: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
        }
    }

    func cancelCurrentRun(restoreVPNIfNeeded: Bool = true, clearSuspendedContext: Bool = true) {
        let wasForegroundTest = isComparisonRunning
            || (phase.isRunning && !isAutoBenchmarkRunning && !isProbingAllNodes)
        let cancelRunID = UUID()
        currentRunID = cancelRunID
        activeTask?.cancel()
        activeTask = nil
        activeCoreSession?.stop()
        activeCoreSession = nil
        isComparisonRunning = false
        isProbingAllNodes = false
        autoBenchmarkTrigger = nil
        isAutoBenchmarkRunning = false
        latencyProbeProgressText = nil
        autoBenchmarkProgressText = nil
        currentComparisonNodeTag = nil
        comparisonProgressText = nil
        for (id, state) in nodeLatencies where state == .probing {
            nodeLatencies.removeValue(forKey: id)
        }

        if restoreVPNIfNeeded, let ctx = suspendedVPNContext {
            suspendedVPNContext = nil
            phase = .restoringVPN
            Task { @MainActor [weak self] in
                await ctx.controller.resumeAfterMeasurement(
                    node: ctx.restoreNode,
                    panelHost: ctx.panelHost
                )
                guard let self, self.currentRunID == cancelRunID else { return }
                self.vpnSuspendedNotice = nil
                self.phase = wasForegroundTest ? .cancelled : .idle
            }
            return
        }

        if restoreVPNIfNeeded || clearSuspendedContext {
            suspendedVPNContext = nil
            vpnSuspendedNotice = nil
        }
        if wasForegroundTest {
            phase = .cancelled
        } else if phase == .suspendingVPN || phase == .restoringVPN {
            phase = .idle
        }
    }

    func shutdownForAppTermination() {
        schedulerTask?.cancel()
        schedulerTask = nil
        currentRunID = UUID()
        activeTask?.cancel()
        activeTask = nil
        activeCoreSession?.stop()
        activeCoreSession = nil
        suspendedVPNContext = nil
    }

    func deleteHistoryRecord(id: UUID) {
        let deletedCurrent = liveDataIsHistorical && lastSingleReport?.id == id
        history.removeAll { $0.id == id }
        historyStore.save(history)
        if deletedCurrent {
            clearLiveDashboardReadings()
        }
    }

    func clearHistory() {
        history = []
        historyStore.clear()
        if liveDataIsHistorical {
            clearLiveDashboardReadings()
        }
    }

    // MARK: - Single Node Execution

    private func executeSingleRun(
        runID: UUID,
        node: SubscriptionNode,
        mode: SpeedTestRunMode,
        siteTargets: [SiteTarget],
        vpnController: VPNConnectionController,
        panelHost: String?
    ) async {
        _ = await vpnController.resolveMeasurementTunnelState()
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        let canQuietBypass = mode == .sitesOnly ? await canMeasureWithoutSuspendingVPN(nodes: [node], vpnController: vpnController) : false
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        if !canQuietBypass {
            _ = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: node,
                panelHost: panelHost
            )
            guard isCurrentRun(runID) else { return }
            refreshExternalVPNCheck(ourVPNConnected: false)
        }

        let report = await runMeasurementForNode(
            runID: runID,
            node: node,
            mode: mode,
            siteTargets: siteTargets,
            updateDashboardLive: true
        )

        guard isCurrentRun(runID) else { return }

        await restoreSuspendedVPNIfNeeded(runID: runID)
        guard isCurrentRun(runID) else { return }

        lastSingleReport = report
        if !report.wasCancelled || report.totalPayloadBytes > 0 || !report.siteResults.isEmpty {
            appendHistory(.single(report))
        }

        if report.wasCancelled {
            phase = .cancelled
        } else if let failure = report.failureMessage,
                  report.download?.mbps == nil,
                  report.siteResults.allSatisfy({ $0.completedAttempts.isEmpty }) {
            phase = .failed(message: failure)
        } else {
            phase = .completed
        }
    }

    private func executeSingleSiteRetest(
        runID: UUID,
        target: SiteTarget,
        node: SubscriptionNode,
        preserveExisting: Bool,
        vpnController: VPNConnectionController,
        panelHost: String?
    ) async {
        _ = await vpnController.resolveMeasurementTunnelState()
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        let canQuietBypass = await canMeasureWithoutSuspendingVPN(nodes: [node], vpnController: vpnController)
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        if !canQuietBypass {
            _ = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: node,
                panelHost: panelHost
            )
            guard isCurrentRun(runID) else { return }
            refreshExternalVPNCheck(ourVPNConnected: false)
        }

        let core = MeasurementCoreSession()
        activeCoreSession = core
        defer {
            core.stop()
            if activeCoreSession === core {
                activeCoreSession = nil
            }
        }

        if isCurrentRun(runID) {
            phase = .preparingCore
        }

        let listenPort: Int
        do {
            listenPort = try await core.start(node: node)
        } catch {
            guard isCurrentRun(runID) else { return }
            await restoreSuspendedVPNIfNeeded(runID: runID)
            guard isCurrentRun(runID) else { return }
            phase = .failed(message: error.localizedDescription)
            return
        }

        let client = ProxyHTTPMeasureClient(proxyPort: listenPort)
        var attempts: [SiteAttemptRecord] = []
        for idx in 1...budget.siteRequestCount {
            if Task.isCancelled || !isCurrentRun(runID) { break }
            phase = .testingSites(siteName: target.displayName, completed: idx - 1, total: budget.siteRequestCount)
            let attempt = await client.measureSiteAttempt(
                site: target,
                attemptIndex: idx,
                budget: budget
            )
            attempts.append(attempt)
            let partial = SiteMeasurementResult(
                site: target,
                targetURL: target.urlString,
                plannedAttempts: budget.siteRequestCount,
                attempts: attempts
            )
            if isCurrentRun(runID) {
                updateSiteResult(&liveSiteResults, with: partial)
            }
        }

        guard isCurrentRun(runID) else { return }
        await restoreSuspendedVPNIfNeeded(runID: runID)
        guard isCurrentRun(runID) else { return }

        let now = Date()
        if preserveExisting, let previous = lastSingleReport {
            let updated = NodeMeasurementReport(
                id: UUID(),
                startedAt: previous.startedAt,
                finishedAt: now,
                mode: previous.mode,
                nodeTag: previous.nodeTag,
                nodeProtocol: previous.nodeProtocol,
                nodeEndpointSummary: previous.nodeEndpointSummary,
                speedEndpointHost: previous.speedEndpointHost,
                budget: previous.budget,
                download: previous.download,
                upload: previous.upload,
                idleLatency: previous.idleLatency,
                loadedLatency: previous.loadedLatency,
                siteResults: liveSiteResults,
                wasCancelled: Task.isCancelled,
                failureMessage: previous.failureMessage
            )
            lastSingleReport = updated
        } else {
            let report = NodeMeasurementReport(
                id: UUID(),
                startedAt: now,
                finishedAt: now,
                mode: .sitesOnly,
                nodeTag: node.tag,
                nodeProtocol: node.protocolKind,
                nodeEndpointSummary: node.endpointSummary,
                speedEndpointHost: endpoint.host,
                budget: budget,
                download: nil,
                upload: nil,
                idleLatency: nil,
                loadedLatency: nil,
                siteResults: liveSiteResults,
                wasCancelled: Task.isCancelled,
                failureMessage: nil
            )
            lastSingleReport = report
            if !Task.isCancelled {
                appendHistory(.single(report))
            }
        }
        phase = Task.isCancelled ? .cancelled : .completed
    }

    // MARK: - Protocol Comparison Execution (Strict Serial)

    private func executeComparisonRun(
        runID: UUID,
        nodes: [SubscriptionNode],
        mode: SpeedTestRunMode,
        siteTargets: [SiteTarget],
        vpnController: VPNConnectionController,
        restoreNode: SubscriptionNode?,
        panelHost: String?
    ) async {
        let startedAt = Date()
        _ = await vpnController.resolveMeasurementTunnelState()
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        let canQuietBypass = mode == .sitesOnly ? await canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController) : false
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        if !canQuietBypass {
            _ = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
            guard isCurrentRun(runID) else { return }
            refreshExternalVPNCheck(ourVPNConnected: false)
        }

        var collected: [NodeMeasurementReport] = []
        var cancelled = false

        for (idx, node) in nodes.enumerated() {
            if Task.isCancelled || !isCurrentRun(runID) {
                cancelled = true
                break
            }
            currentComparisonNodeTag = node.tag
            comparisonProgressText = "正在测试 \(idx + 1)/\(nodes.count)：\(node.protocolKind.displayName)"

            let report = await runMeasurementForNode(
                runID: runID,
                node: node,
                mode: mode,
                siteTargets: siteTargets,
                updateDashboardLive: false
            )

            guard isCurrentRun(runID) else {
                cancelled = true
                break
            }

            collected.append(report)
            currentComparisonResults = collected

            if report.wasCancelled || Task.isCancelled {
                cancelled = true
                break
            }
        }

        guard isCurrentRun(runID) else { return }

        await restoreSuspendedVPNIfNeeded(runID: runID)
        guard isCurrentRun(runID) else { return }

        isComparisonRunning = false
        currentComparisonNodeTag = nil
        comparisonProgressText = nil

        let comparisonReport = ProtocolComparisonReport(
            id: UUID(),
            startedAt: startedAt,
            finishedAt: Date(),
            mode: mode,
            speedEndpointHost: endpoint.host,
            budget: budget,
            results: collected,
            wasCancelled: cancelled
        )
        lastComparisonReport = comparisonReport
        if !collected.isEmpty {
            appendHistory(.comparison(comparisonReport))
        }
        phase = cancelled ? .cancelled : .completed
    }

    // MARK: - Lightweight Batch Node Latency Probe

    private func executeBatchLatencyProbe(
        runID: UUID,
        nodes: [SubscriptionNode],
        vpnController: VPNConnectionController,
        restoreNode: SubscriptionNode?,
        panelHost: String?
    ) async {
        _ = await vpnController.resolveMeasurementTunnelState()
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        let canQuietBypass = await canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController)
        guard !Task.isCancelled, isCurrentRun(runID) else { return }
        if !canQuietBypass {
            _ = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
            guard isCurrentRun(runID) else { return }
            refreshExternalVPNCheck(ourVPNConnected: false)
        }

        guard let probeURL = URL(string: endpoint.probeURL) else {
            isProbingAllNodes = false
            latencyProbeProgressText = nil
            await restoreSuspendedVPNIfNeeded(runID: runID)
            return
        }

        for (index, node) in nodes.enumerated() {
            if Task.isCancelled || !isCurrentRun(runID) { break }
            latencyProbeProgressText = "正在检测 \(index + 1)/\(nodes.count)：\(node.protocolKind.badgeTitle)…"
            nodeLatencies[node.id] = .probing

            let core = MeasurementCoreSession()
            activeCoreSession = core
            do {
                let port = try await core.start(node: node)
                let client = ProxyHTTPMeasureClient(proxyPort: port)
                if let ttfb = await client.probeTTFB(url: probeURL, timeout: 5.0, expectedPayloadBytes: 0) {
                    if isCurrentRun(runID) {
                        nodeLatencies[node.id] = .measured(ms: max(1, Int(ttfb.rounded())))
                    }
                } else if isCurrentRun(runID) {
                    nodeLatencies[node.id] = .failed
                }
            } catch {
                if isCurrentRun(runID) {
                    nodeLatencies[node.id] = .failed
                }
            }
            core.stop()
            if activeCoreSession === core {
                activeCoreSession = nil
            }
        }

        guard isCurrentRun(runID) else { return }

        await restoreSuspendedVPNIfNeeded(runID: runID)
        guard isCurrentRun(runID) else { return }

        isProbingAllNodes = false
        latencyProbeProgressText = nil
        if phase == .suspendingVPN || phase == .restoringVPN {
            phase = .idle
        }
    }

    // MARK: - Core Measurement Sequence

    private func runMeasurementForNode(
        runID: UUID,
        node: SubscriptionNode,
        mode: SpeedTestRunMode,
        siteTargets: [SiteTarget],
        updateDashboardLive: Bool
    ) async -> NodeMeasurementReport {
        let startedAt = Date()
        let core = MeasurementCoreSession()
        activeCoreSession = core

        defer {
            core.stop()
            if activeCoreSession === core {
                activeCoreSession = nil
            }
        }

        if isCurrentRun(runID) {
            phase = .preparingCore
        }

        let listenPort: Int
        do {
            listenPort = try await core.start(node: node)
        } catch {
            return NodeMeasurementReport(
                id: UUID(),
                startedAt: startedAt,
                finishedAt: Date(),
                mode: mode,
                nodeTag: node.tag,
                nodeProtocol: node.protocolKind,
                nodeEndpointSummary: node.endpointSummary,
                speedEndpointHost: endpoint.host,
                budget: budget,
                download: nil,
                upload: nil,
                idleLatency: nil,
                loadedLatency: nil,
                siteResults: [],
                wasCancelled: Task.isCancelled,
                failureMessage: error.localizedDescription
            )
        }

        let client = ProxyHTTPMeasureClient(proxyPort: listenPort)

        var idleSummary: LatencySummary?
        var loadedSummary: LatencySummary?
        var downloadResult: DirectionMeasurement?
        var uploadResult: DirectionMeasurement?
        var siteResults: [SiteMeasurementResult] = []
        var failureMessage: String?

        if mode == .full {
            // 1. Idle Latency (5 fresh HTTPS probes)
            var idleSamples: [Double] = []
            var idleAttempts = 0
            if let probeURL = URL(string: endpoint.probeURL) {
                for i in 1...budget.idleProbeCount {
                    if Task.isCancelled || !isCurrentRun(runID) { break }
                    phase = .idleLatency(completed: i - 1, total: budget.idleProbeCount)
                    idleAttempts += 1
                    if let ttfb = await client.probeTTFB(url: probeURL, expectedPayloadBytes: 0) {
                        idleSamples.append(ttfb)
                    }
                    let snapshot = LatencySummary(samplesMs: idleSamples, attemptedCount: idleAttempts)
                    idleSummary = snapshot
                    if updateDashboardLive && isCurrentRun(runID) {
                        liveIdleLatency = snapshot
                    }
                }
            }

            // 2. Download + Concurrent Loaded Latency Probes
            if !Task.isCancelled && isCurrentRun(runID) {
                phase = .downloading(elapsed: 0)
                let loadedCollector = LoadedLatencyCollector()

                let dl = await client.measureDownload(
                    endpoint: endpoint,
                    budget: budget,
                    onRealtimeSample: { [weak self] sample in
                        Task { @MainActor [weak self] in
                            guard let self, self.isCurrentRun(runID) else { return }
                            self.phase = .downloading(elapsed: sample.elapsedSeconds)
                            if updateDashboardLive {
                                self.liveThroughputSamples.append(sample)
                                self.liveDownloadMbps = sample.mbps
                            }
                        }
                    },
                    onLoadedProbe: { [weak self] ttfbMs in
                        let current = loadedCollector.appendAndSnapshot(ttfbMs)
                        Task { @MainActor [weak self] in
                            guard let self, self.isCurrentRun(runID) else { return }
                            let snapshot = LatencySummary(samplesMs: current, attemptedCount: current.count)
                            if updateDashboardLive {
                                self.liveLoadedLatency = snapshot
                            }
                        }
                    }
                )

                downloadResult = dl
                let finalLoaded = loadedCollector.snapshot()
                loadedSummary = LatencySummary(samplesMs: finalLoaded, attemptedCount: finalLoaded.count)

                if updateDashboardLive && isCurrentRun(runID) {
                    liveDownloadMbps = dl.mbps
                    liveLoadedLatency = loadedSummary
                    if !dl.samples.isEmpty {
                        liveThroughputSamples = dl.samples
                    }
                }
                if let err = dl.status.failureReason, dl.mbps == nil {
                    failureMessage = err
                }
            }

            // 3. Upload Bandwidth
            if !Task.isCancelled && isCurrentRun(runID) {
                phase = .uploading(elapsed: 0)
                let ul = await client.measureUpload(
                    endpoint: endpoint,
                    budget: budget,
                    onRealtimeSample: { [weak self] sample in
                        Task { @MainActor [weak self] in
                            guard let self, self.isCurrentRun(runID) else { return }
                            self.phase = .uploading(elapsed: sample.elapsedSeconds)
                            if updateDashboardLive {
                                self.liveUploadMbps = sample.mbps
                            }
                        }
                    }
                )
                uploadResult = ul
                if updateDashboardLive && isCurrentRun(runID) {
                    liveUploadMbps = ul.mbps
                }
                if let err = ul.status.failureReason, ul.mbps == nil, failureMessage == nil {
                    failureMessage = err
                }
            }
        }

        // 4. Website Tests (user-configured popular + custom HTTPS websites)
        if !Task.isCancelled && isCurrentRun(runID) {
            for target in siteTargets {
                if Task.isCancelled || !isCurrentRun(runID) { break }
                var attempts: [SiteAttemptRecord] = []
                for idx in 1...budget.siteRequestCount {
                    if Task.isCancelled || !isCurrentRun(runID) { break }
                    phase = .testingSites(siteName: target.displayName, completed: idx - 1, total: budget.siteRequestCount)
                    let attempt = await client.measureSiteAttempt(
                        site: target,
                        attemptIndex: idx,
                        budget: budget
                    )
                    attempts.append(attempt)

                    let partialResult = SiteMeasurementResult(
                        site: target,
                        targetURL: target.urlString,
                        plannedAttempts: budget.siteRequestCount,
                        attempts: attempts
                    )
                    updateSiteResult(&siteResults, with: partialResult)
                    if updateDashboardLive && isCurrentRun(runID) {
                        liveSiteResults = siteResults
                    }
                }
            }
        }

        return NodeMeasurementReport(
            id: UUID(),
            startedAt: startedAt,
            finishedAt: Date(),
            mode: mode,
            nodeTag: node.tag,
            nodeProtocol: node.protocolKind,
            nodeEndpointSummary: node.endpointSummary,
            speedEndpointHost: endpoint.host,
            budget: budget,
            download: downloadResult,
            upload: uploadResult,
            idleLatency: idleSummary,
            loadedLatency: loadedSummary,
            siteResults: siteResults,
            wasCancelled: Task.isCancelled || !isCurrentRun(runID),
            failureMessage: failureMessage
        )
    }

    // MARK: - Helpers

    private func suspendVPNIfNeeded(
        runID: UUID,
        vpnController: VPNConnectionController,
        restoreNode: SubscriptionNode?,
        panelHost: String?
    ) async -> Bool {
        if suspendedVPNContext != nil {
            suspendedVPNContext = SuspendedVPNContext(
                controller: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
            return true
        }
        guard vpnController.connectionState.isConnected || vpnController.connectionState == .connecting else {
            vpnSuspendedNotice = nil
            return false
        }
        phase = .suspendingVPN
        vpnSuspendedNotice = "测速期间已临时暂停系统 VPN（避免双层套娃），测完后自动恢复。"
        let suspended = await vpnController.suspendForMeasurement()
        if suspended {
            suspendedVPNContext = SuspendedVPNContext(
                controller: vpnController,
                restoreNode: restoreNode,
                panelHost: panelHost
            )
        } else if isCurrentRun(runID) {
            vpnSuspendedNotice = nil
        }
        return suspended
    }

    private func restoreSuspendedVPNIfNeeded(runID: UUID) async {
        guard isCurrentRun(runID), let ctx = suspendedVPNContext else { return }
        suspendedVPNContext = nil
        phase = .restoringVPN
        await ctx.controller.resumeAfterMeasurement(
            node: ctx.restoreNode,
            panelHost: ctx.panelHost
        )
        if isCurrentRun(runID) {
            vpnSuspendedNotice = nil
        }
    }

    private func isCurrentRun(_ runID: UUID) -> Bool {
        currentRunID == runID
    }

    private func resetLiveDashboardForNewRun(node: SubscriptionNode, siteTargets: [SiteTarget]) {
        isViewingPinnedHistoricalReport = false
        hasLiveSessionData = true
        liveDataIsHistorical = false
        activeTestedNodeTag = node.tag
        activeTestedProtocol = node.protocolKind
        liveDownloadMbps = nil
        liveUploadMbps = nil
        liveIdleLatency = nil
        liveLoadedLatency = nil
        liveThroughputSamples = []
        liveSiteResults = siteTargets.map {
            SiteMeasurementResult(
                site: $0,
                targetURL: $0.urlString,
                plannedAttempts: budget.siteRequestCount,
                attempts: []
            )
        }
        lastSingleReport = nil
    }

    private func clearLiveDashboardReadings() {
        isViewingPinnedHistoricalReport = false
        hasLiveSessionData = false
        liveDataIsHistorical = false
        activeTestedNodeTag = nil
        activeTestedProtocol = nil
        liveDownloadMbps = nil
        liveUploadMbps = nil
        liveIdleLatency = nil
        liveLoadedLatency = nil
        liveThroughputSamples = []
        liveSiteResults = []
        lastSingleReport = nil
        if !isRunning {
            phase = .idle
        }
    }

    private func updateSiteResult(_ list: inout [SiteMeasurementResult], with result: SiteMeasurementResult) {
        if let idx = list.firstIndex(where: { $0.site.id == result.site.id }) {
            list[idx] = result
        } else {
            list.append(result)
        }
    }

    private func appendHistory(_ record: HistoryRecord) {
        history.insert(record, at: 0)
        if history.count > FileMeasurementHistoryStore.maxRecords {
            history = Array(history.prefix(FileMeasurementHistoryStore.maxRecords))
        }
        historyStore.save(history)
        logger.info("Saved measurement history record (total=\(self.history.count))")
    }

    private static func detectExternalVPNInterface() -> Bool {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return false
        }
        defer { freeifaddrs(ifaddrPointer) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let ifa = current.pointee
            let name = String(cString: ifa.ifa_name)
            let isUp = (ifa.ifa_flags & UInt32(IFF_UP)) != 0
            let isRunning = (ifa.ifa_flags & UInt32(IFF_RUNNING)) != 0
            if name.hasPrefix("utun"), isUp, isRunning,
               let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), ip != "172.19.0.1" {
                        return true
                    }
                }
            }
            cursor = ifa.ifa_next
        }
        return false
    }
}

private final class LoadedLatencyCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Double] = []

    func appendAndSnapshot(_ value: Double) -> [Double] {
        lock.withLock {
            samples.append(value)
            return samples
        }
    }

    func snapshot() -> [Double] {
        lock.withLock { samples }
    }
}
