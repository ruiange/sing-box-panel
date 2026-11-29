import Combine
import Darwin
import Foundation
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

    init(historyStore: any MeasurementHistoryStoring = FileMeasurementHistoryStore()) {
        self.historyStore = historyStore
        self.history = historyStore.load()
        refreshExternalVPNCheck(ourVPNConnected: false)
    }

    var isRunning: Bool {
        phase.isRunning || isProbingAllNodes || isAutoBenchmarkRunning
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
        if isRunning && !isComparisonRunning && !isProbingAllNodes && !isAutoBenchmarkRunning {
            cancelCurrentRun()
        }
        if let last = lastSingleReport, let node, last.nodeTag != node.tag {
            clearLiveDashboardReadings()
        }
    }

    // MARK: - Scheduled Auto-Benchmark & Best-Node Selection

    func configureAutoBenchmarkScheduler(
        settingsStore: AppSettingsStore,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) {
        schedulerTask?.cancel()
        schedulerTask = nil

        let settings = settingsStore.autoBenchmark
        guard settings.enabled else {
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
                if trigger == .launch {
                    self.hasRunLaunchBenchmark = true
                }

                // Do not interrupt active manual speed tests or comparisons.
                if !self.isRunning && !subscriptionStore.supportedNodes.isEmpty {
                    await self.executeAutoBenchmarkNow(
                        trigger: trigger,
                        settings: settingsStore.autoBenchmark,
                        subscriptionStore: subscriptionStore,
                        vpnController: vpnController
                    )
                }
            }
        }
    }

    func triggerManualAutoBenchmark(
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) {
        guard !subscriptionStore.supportedNodes.isEmpty else { return }
        cancelCurrentRun(restoreVPNIfNeeded: false)

        let runID = UUID()
        currentRunID = runID
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runAutoBenchmarkCore(
                runID: runID,
                trigger: .manual,
                settings: settings,
                subscriptionStore: subscriptionStore,
                vpnController: vpnController
            )
        }
    }

    private func executeAutoBenchmarkNow(
        trigger: AutoBenchmarkSummary.Trigger,
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) async {
        let runID = UUID()
        currentRunID = runID
        await runAutoBenchmarkCore(
            runID: runID,
            trigger: trigger,
            settings: settings,
            subscriptionStore: subscriptionStore,
            vpnController: vpnController
        )
    }

    private func runAutoBenchmarkCore(
        runID: UUID,
        trigger: AutoBenchmarkSummary.Trigger,
        settings: AutoBenchmarkSettings,
        subscriptionStore: SubscriptionStore,
        vpnController: VPNConnectionController
    ) async {
        let nodes = subscriptionStore.supportedNodes
        guard !nodes.isEmpty else { return }

        let startedAt = Date()
        isAutoBenchmarkRunning = true
        isComparisonRunning = false
        isProbingAllNodes = false
        autoBenchmarkProgressText = "正在\(trigger.label)（0/\(nodes.count)）…"

        defer {
            if isCurrentRun(runID) {
                isAutoBenchmarkRunning = false
                autoBenchmarkProgressText = nil
                if phase == .suspendingVPN || phase == .restoringVPN {
                    phase = .idle
                }
            }
        }

        let vpnIsActive = vpnController.connectionState.isConnected || vpnController.connectionState == .connecting
        let canBypassQuietly = canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController)
        var didSuspendVPN = false

        if vpnIsActive && !canBypassQuietly {
            if trigger != .manual {
                // Never disrupt a live VPN session on background scheduled runs when bypass isn't guaranteed.
                lastAutoBenchmark = AutoBenchmarkSummary(
                    id: UUID(),
                    startedAt: startedAt,
                    finishedAt: Date(),
                    profile: settings.profile,
                    trigger: trigger,
                    scores: [],
                    bestNodeID: nil,
                    switchedFromTag: nil,
                    switchedToTag: nil,
                    zeroDowntimeBypass: false,
                    note: "当前 VPN 运行中且存在域名节点，为避免打断连接已跳过本轮后台巡检；可点击「立即优选」手动测速。"
                )
                return
            }
            didSuspendVPN = await suspendVPNIfNeeded(
                runID: runID,
                vpnController: vpnController,
                restoreNode: subscriptionStore.selectedNode,
                panelHost: subscriptionStore.activeSubscription?.source.host
            )
            guard isCurrentRun(runID) else { return }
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
                    if let ttfb = await client.probeTTFB(url: probeURL, timeout: 5.0) {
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
            let shouldSwitch = settings.autoSwitchEnabled && NodeScorer.shouldAutoSwitch(
                currentNodeID: subscriptionStore.selectedNodeID,
                best: best,
                allScores: sortedScores,
                minImprovement: settings.minScoreImprovement
            )

            if shouldSwitch {
                if didSuspendVPN {
                    // Restore VPN directly onto the newly chosen best node.
                    suspendedVPNContext = SuspendedVPNContext(
                        controller: vpnController,
                        restoreNode: nodes.first { $0.id == best.id },
                        panelHost: subscriptionStore.activeSubscription?.source.host
                    )
                }
                subscriptionStore.selectNode(best.id)
                switchedFrom = previousTag
                switchedTo = best.nodeTag
                noteText = "已自动切换至最优节点「\(best.nodeTag)」（\(best.summaryLine)）"
                logger.info("Auto-benchmark switched to optimal protocol: \(best.protocolKind.displayName, privacy: .public) score=\(best.roundedScore)")
            } else if best.id == subscriptionStore.selectedNodeID {
                noteText = "当前节点「\(best.nodeTag)」已是本轮最优（\(best.summaryLine)）"
            } else if settings.autoSwitchEnabled {
                noteText = "推荐最优「\(best.nodeTag)」（\(best.summaryLine)），与当前节点分差不足 \(Int(settings.minScoreImprovement)) 分，保持当前连接不抖动"
            } else {
                noteText = "本轮推荐最优节点：「\(best.nodeTag)」（\(best.summaryLine)），可在主页一键切换"
            }
        } else {
            noteText = "本轮未检测到可用节点，请检查服务器或本地网络状态"
        }

        if didSuspendVPN {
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
    ) -> Bool {
        guard vpnController.connectionState.isConnected else { return false }
        guard let bypassed = vpnController.lastBuiltSummary?.bypassedHosts, !bypassed.isEmpty else {
            return false
        }
        let bypassedSet = Set(bypassed)
        for node in nodes where node.isSupported {
            guard let server = node.server?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !server.isEmpty,
                  SingBoxConfigBuilder.isValidIPOrCIDR(server),
                  bypassedSet.contains(server) else {
                return false
            }
        }
        return true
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

        cancelCurrentRun(restoreVPNIfNeeded: false)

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
        cancelCurrentRun(restoreVPNIfNeeded: false)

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
        cancelCurrentRun(restoreVPNIfNeeded: false)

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

    func cancelCurrentRun(restoreVPNIfNeeded: Bool = true) {
        let wasRunning = isRunning
        let cancelRunID = UUID()
        currentRunID = cancelRunID
        activeTask?.cancel()
        activeTask = nil
        activeCoreSession?.stop()
        activeCoreSession = nil
        isComparisonRunning = false
        isProbingAllNodes = false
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
                self.phase = .cancelled
            }
            return
        }

        if restoreVPNIfNeeded {
            vpnSuspendedNotice = nil
        }
        if wasRunning {
            phase = .cancelled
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
        history.removeAll { $0.id == id }
        historyStore.save(history)
    }

    func clearHistory() {
        history = []
        historyStore.clear()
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
        let canQuietBypass = mode == .sitesOnly && canMeasureWithoutSuspendingVPN(nodes: [node], vpnController: vpnController)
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
        let canQuietBypass = mode == .sitesOnly && canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController)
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
        let canQuietBypass = canMeasureWithoutSuspendingVPN(nodes: nodes, vpnController: vpnController)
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
                if let ttfb = await client.probeTTFB(url: probeURL, timeout: 5.0) {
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
                    if let ttfb = await client.probeTTFB(url: probeURL) {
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
        hasLiveSessionData = true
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
        hasLiveSessionData = false
        activeTestedNodeTag = nil
        activeTestedProtocol = nil
        liveDownloadMbps = nil
        liveUploadMbps = nil
        liveIdleLatency = nil
        liveLoadedLatency = nil
        liveThroughputSamples = []
        liveSiteResults = []
        lastSingleReport = nil
        phase = .idle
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
                    if !ip.hasPrefix("127.") {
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
