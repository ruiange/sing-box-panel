import Combine
import Foundation
import OSLog
import Security

@MainActor
final class SubscriptionStore: ObservableObject {
    enum OperationState: Equatable {
        case idle
        case importing
        case refreshing
    }

    @Published var urlInput: String = ""
    @Published private(set) var activeSubscription: ActiveSubscription?
    @Published private(set) var selectedNodeID: String?
    @Published private(set) var operationState: OperationState = .idle
    @Published private(set) var importError: SubscriptionImportError?
    @Published private(set) var lastRefreshOutcome: SubscriptionRefreshOutcome?
    @Published private(set) var storageError: String?

    private let fetcher: any SubscriptionFetching
    private let secretStore: any SubscriptionSecretStoring
    private let preferences: any SubscriptionPreferencesStoring
    private let logger = Logger(subsystem: "local.quduoduo.NodeSpeed", category: "Subscriptions")

    private var activeTask: Task<Void, Never>?
    private var operationToken = UUID()
    private var activeFetchURLString: String?

    init(
        fetcher: any SubscriptionFetching = URLSessionSubscriptionFetcher(),
        secretStore: any SubscriptionSecretStoring = KeychainSubscriptionStore(),
        preferences: any SubscriptionPreferencesStoring = UserDefaultsSubscriptionPreferencesStore(),
        autoRestore: Bool = true
    ) {
        self.fetcher = fetcher
        self.secretStore = secretStore
        self.preferences = preferences
        if autoRestore {
            restoreFromKeychain()
        }
    }

    var hasSubscription: Bool {
        activeSubscription != nil
    }

    var isBusy: Bool {
        operationState != .idle
    }

    var nodes: [SubscriptionNode] {
        activeSubscription?.parsed.nodes ?? []
    }

    var supportedNodes: [SubscriptionNode] {
        activeSubscription?.parsed.supportedNodes ?? []
    }

    var unsupportedNodes: [SubscriptionNode] {
        activeSubscription?.parsed.unsupportedNodes ?? []
    }

    var selectedNode: SubscriptionNode? {
        guard let selectedNodeID else { return nil }
        return supportedNodes.first { $0.id == selectedNodeID }
    }

    var inputUsesCleartextHTTP: Bool {
        SubscriptionURLNormalizer.looksLikeCleartextHTTP(urlInput)
    }

    var activeUsesCleartextHTTP: Bool {
        activeSubscription?.source.usesCleartextHTTP == true
    }

    func clearImportError() {
        importError = nil
    }

    func restoreFromKeychain() {
        storageError = nil
        lastRefreshOutcome = preferences.loadLastRefreshOutcome()

        do {
            guard let record = try secretStore.load() else {
                activeSubscription = nil
                selectedNodeID = nil
                activeFetchURLString = nil
                return
            }

            let parsed = try SingBoxSubscriptionParser.parse(record.rawSubscriptionData)
            let source = try Self.makeSourceSummary(from: record)
            activeSubscription = ActiveSubscription(source: source, parsed: parsed)
            activeFetchURLString = record.fetchURLString

            let savedSelection = preferences.loadSelectedNodeID()
            selectedNodeID = Self.resolveSelection(
                preferredNodeID: savedSelection,
                in: parsed
            )
            preferences.saveSelectedNodeID(selectedNodeID)

            logger.info("Restored subscription: structure=\(parsed.structure.rawValue, privacy: .public) nodes=\(parsed.nodes.count) supported=\(parsed.supportedNodes.count)")
        } catch let error as SubscriptionImportError {
            activeSubscription = nil
            selectedNodeID = nil
            activeFetchURLString = nil
            storageError = error.localizedDescription
            logger.error("Failed to restore subscription from Keychain")
        } catch {
            activeSubscription = nil
            selectedNodeID = nil
            activeFetchURLString = nil
            storageError = "读取本地保存的订阅失败，请重新导入设备订阅"
            logger.error("Unexpected failure while restoring subscription")
        }
    }

    func importFromInput() {
        guard !isBusy else { return }

        importError = nil
        storageError = nil

        let normalized: NormalizedSubscriptionURL
        do {
            normalized = try SubscriptionURLNormalizer.normalize(urlInput)
        } catch let error as SubscriptionImportError {
            importError = error
            return
        } catch {
            importError = .invalidURL
            return
        }

        let token = beginOperation(.importing)
        let previousFetchURL = activeFetchURLString
        let previousSelectedID = selectedNodeID
        let fetcher = self.fetcher

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await fetcher.fetch(from: normalized.fetchURL)
                let parsed = try SingBoxSubscriptionParser.parse(data)

                guard self.operationToken == token, !Task.isCancelled else { return }

                let now = Date()
                let record = SubscriptionSecretRecord(
                    inputURLString: normalized.inputURLString,
                    fetchURLString: normalized.fetchURL.absoluteString,
                    rawSubscriptionData: data,
                    importedAt: now,
                    lastSyncedAt: now,
                    didAppendSingBoxFormat: normalized.didAppendSingBoxFormat
                )
                try self.secretStore.save(record)

                let source = SubscriptionSourceSummary(
                    scheme: normalized.scheme,
                    host: normalized.host,
                    port: normalized.port,
                    didAppendSingBoxFormat: normalized.didAppendSingBoxFormat,
                    maskedURLDescription: normalized.maskedURLDescription,
                    importedAt: now,
                    lastSyncedAt: now
                )

                let keepSelection = previousFetchURL == record.fetchURLString ? previousSelectedID : nil
                let nextSelection = Self.resolveSelection(preferredNodeID: keepSelection, in: parsed)

                let outcome = SubscriptionRefreshOutcome(
                    status: .succeeded,
                    timestamp: now,
                    message: Self.syncSuccessMessage(for: parsed),
                    detail: nil
                )

                self.activeSubscription = ActiveSubscription(source: source, parsed: parsed)
                self.activeFetchURLString = record.fetchURLString
                self.selectedNodeID = nextSelection
                self.lastRefreshOutcome = outcome
                self.importError = nil
                self.storageError = nil
                self.urlInput = ""
                self.preferences.saveSelectedNodeID(nextSelection)
                self.preferences.saveLastRefreshOutcome(outcome)
                self.operationState = .idle

                self.logger.info("Imported subscription: structure=\(parsed.structure.rawValue, privacy: .public) nodes=\(parsed.nodes.count) supported=\(parsed.supportedNodes.count)")
            } catch is CancellationError {
                if self.operationToken == token {
                    self.operationState = .idle
                }
            } catch let error as SubscriptionImportError {
                guard self.operationToken == token else { return }
                self.importError = error
                self.operationState = .idle
                self.logger.warning("Subscription import rejected")
            } catch {
                guard self.operationToken == token else { return }
                self.importError = .networkFailed(message: "导入订阅失败，请稍后重试")
                self.operationState = .idle
                self.logger.warning("Subscription import failed with unexpected error")
            }
        }
    }

    func refreshActiveSubscription() {
        guard !isBusy, activeSubscription != nil else { return }

        importError = nil
        storageError = nil

        let storedRecord: SubscriptionSecretRecord
        let fetchURL: URL
        do {
            guard let record = try secretStore.load() else {
                recordRefreshFailure(.subscriptionNotFoundOrDisabled)
                return
            }
            guard let url = URL(string: record.fetchURLString) else {
                recordRefreshFailure(.invalidURL)
                return
            }
            storedRecord = record
            fetchURL = url
        } catch let error as SubscriptionImportError {
            recordRefreshFailure(error)
            return
        } catch {
            recordRefreshFailure(.keychainFailed(status: errSecIO))
            return
        }

        let token = beginOperation(.refreshing)
        let previousSelectedID = selectedNodeID
        let fetcher = self.fetcher

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await fetcher.fetch(from: fetchURL)
                let parsed = try SingBoxSubscriptionParser.parse(data)

                guard self.operationToken == token, !Task.isCancelled else { return }

                let now = Date()
                let updatedRecord = SubscriptionSecretRecord(
                    inputURLString: storedRecord.inputURLString,
                    fetchURLString: storedRecord.fetchURLString,
                    rawSubscriptionData: data,
                    importedAt: storedRecord.importedAt,
                    lastSyncedAt: now,
                    didAppendSingBoxFormat: storedRecord.didAppendSingBoxFormat
                )
                try self.secretStore.save(updatedRecord)

                let updatedSource = try Self.makeSourceSummary(from: updatedRecord)
                let nextSelection = Self.resolveSelection(preferredNodeID: previousSelectedID, in: parsed)
                let outcome = SubscriptionRefreshOutcome(
                    status: .succeeded,
                    timestamp: now,
                    message: Self.syncSuccessMessage(for: parsed),
                    detail: nil
                )

                self.activeSubscription = ActiveSubscription(source: updatedSource, parsed: parsed)
                self.activeFetchURLString = updatedRecord.fetchURLString
                self.selectedNodeID = nextSelection
                self.lastRefreshOutcome = outcome
                self.preferences.saveSelectedNodeID(nextSelection)
                self.preferences.saveLastRefreshOutcome(outcome)
                self.operationState = .idle

                self.logger.info("Refreshed subscription: structure=\(parsed.structure.rawValue, privacy: .public) nodes=\(parsed.nodes.count) supported=\(parsed.supportedNodes.count)")
            } catch is CancellationError {
                if self.operationToken == token {
                    self.operationState = .idle
                }
            } catch let error as SubscriptionImportError {
                guard self.operationToken == token else { return }
                self.recordRefreshFailure(error)
                self.operationState = .idle
                self.logger.warning("Subscription refresh failed; retained previous usable selection")
            } catch {
                guard self.operationToken == token else { return }
                self.recordRefreshFailure(.networkFailed(message: "刷新订阅失败，请稍后重试"))
                self.operationState = .idle
                self.logger.warning("Subscription refresh failed unexpectedly; retained previous usable selection")
            }
        }
    }

    func selectNode(_ id: String) {
        guard supportedNodes.contains(where: { $0.id == id }) else {
            return
        }
        selectedNodeID = id
        preferences.saveSelectedNodeID(id)
    }

    func removeSubscription() {
        activeTask?.cancel()
        activeTask = nil
        operationToken = UUID()
        operationState = .idle

        do {
            try secretStore.delete()
            storageError = nil
        } catch let error as SubscriptionImportError {
            storageError = error.localizedDescription
            return
        } catch {
            storageError = "清除钥匙串中的订阅失败"
            return
        }

        preferences.clear()
        SharedTunnelContainer.removeActiveConfig()
        SharedTunnelContainer.writeLastTunnelError(nil)
        activeSubscription = nil
        activeFetchURLString = nil
        selectedNodeID = nil
        lastRefreshOutcome = nil
        importError = nil
        urlInput = ""
        logger.info("Removed stored subscription")
    }

    private func beginOperation(_ state: OperationState) -> UUID {
        activeTask?.cancel()
        let token = UUID()
        operationToken = token
        operationState = state
        return token
    }

    private func recordRefreshFailure(_ error: SubscriptionImportError) {
        let outcome = SubscriptionRefreshOutcome(
            status: .failed,
            timestamp: Date(),
            message: error.localizedDescription,
            detail: error.recoverySuggestion
        )
        lastRefreshOutcome = outcome
        preferences.saveLastRefreshOutcome(outcome)
    }

    private static func resolveSelection(
        preferredNodeID: String?,
        in parsed: ParsedSubscription
    ) -> String? {
        if let preferredNodeID,
           parsed.supportedNodes.contains(where: { $0.id == preferredNodeID }) {
            return preferredNodeID
        }
        return parsed.recommendedNodeID
    }

    private static func syncSuccessMessage(for parsed: ParsedSubscription) -> String {
        if parsed.supportedNodes.isEmpty {
            return "已解析 \(parsed.nodes.count) 个节点，当前均暂未支持"
        }
        if parsed.unsupportedNodes.isEmpty {
            return "已同步 \(parsed.nodes.count) 个可选节点"
        }
        return "已同步 \(parsed.nodes.count) 个节点（\(parsed.supportedNodes.count) 个可选，\(parsed.unsupportedNodes.count) 个暂未支持）"
    }

    private static func makeSourceSummary(
        from record: SubscriptionSecretRecord
    ) throws -> SubscriptionSourceSummary {
        guard let url = URL(string: record.fetchURLString),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw SubscriptionImportError.invalidURL
        }
        return SubscriptionSourceSummary(
            scheme: scheme,
            host: host,
            port: components.port,
            didAppendSingBoxFormat: record.didAppendSingBoxFormat,
            maskedURLDescription: SubscriptionURLNormalizer.maskForDisplay(
                scheme: scheme,
                host: host,
                port: components.port,
                path: components.path
            ),
            importedAt: record.importedAt,
            lastSyncedAt: record.lastSyncedAt
        )
    }
}
