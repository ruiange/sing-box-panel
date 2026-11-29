import CFNetwork
import Foundation

/// HTTP/HTTPS measurement client strictly pinned to the local loopback proxy (`127.0.0.1:<port>`).
/// Never falls back to direct connection or system proxy settings, and validates HTTPS certificates.
final class ProxyHTTPMeasureClient: @unchecked Sendable {
    private let proxyPort: Int

    init(proxyPort: Int) {
        self.proxyPort = proxyPort
    }

    // MARK: - Lightweight HTTPS TTFB Probe

    func probeTTFB(url: URL, timeout: Double = 8.0, expectedPayloadBytes: Int? = nil) async -> Double? {
        let delegate = ProbeSessionDelegate()
        let session = makeSession(timeout: timeout, delegate: delegate)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("close", forHTTPHeaderField: "Connection")
        request.setValue("NodeSpeed/0.3", forHTTPHeaderField: "User-Agent")

        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...499).contains(http.statusCode) else {
                return nil
            }
            if let expectedPayloadBytes {
                guard (200...299).contains(http.statusCode),
                      http.url == url,
                      data.count == expectedPayloadBytes else { return nil }
            }
            if let metricMs = delegate.firstHopTTFBMs, metricMs > 0 {
                return metricMs
            }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
            return elapsedMs > 0 ? elapsedMs : nil
        } catch {
            return nil
        }
    }

    /// Performs a compact single-stream download (e.g. 1 MB or 4 MB) strictly through the loopback proxy
    /// for scheduled auto-benchmarking without consuming large bandwidth.
    func measureQuickDownload(
        bytes: Int,
        endpoint: SpeedTestEndpoint,
        timeout: Double = 8.0
    ) async -> Double? {
        guard !Task.isCancelled,
              bytes > 0,
              let url = endpoint.downloadURL(bytes: bytes) else {
            return nil
        }
        let session = makeSession(timeout: timeout, delegate: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("close", forHTTPHeaderField: "Connection")
        request.setValue("NodeSpeed/0.5", forHTTPHeaderField: "User-Agent")

        let startNs = DispatchTime.now().uptimeNanoseconds
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  http.url == url,
                  data.count == bytes else {
                return nil
            }
            let elapsedSec = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000_000.0
            return DirectionMeasurement.computeMbps(payloadBytes: Int64(data.count), durationSeconds: elapsedSec)
        } catch {
            return nil
        }
    }

    // MARK: - Website Attempt Measurement

    func measureSiteAttempt(
        site: SiteTarget,
        attemptIndex: Int,
        budget: MeasurementBudget
    ) async -> SiteAttemptRecord {
        if Task.isCancelled {
            return SiteAttemptRecord(
                attemptIndex: attemptIndex,
                firstByteMs: nil,
                totalPageMs: nil,
                initialStatusCode: nil,
                finalStatusCode: nil,
                finalHost: nil,
                redirectChain: [],
                receivedBytes: 0,
                classification: .cancelled,
                errorSummary: nil
            )
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let delegate = SiteAttemptDelegate(
            startNs: startNs,
            maxRedirects: budget.siteMaxRedirects,
            maxBodyBytes: budget.siteMaxBodyBytes
        )
        let session = makeSession(timeout: budget.siteTimeoutSeconds, delegate: delegate)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: site.url)
        request.httpMethod = "GET"
        request.timeoutInterval = budget.siteTimeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("close", forHTTPHeaderField: "Connection")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.onComplete = { record in
                    continuation.resume(returning: record)
                }
                let task = session.dataTask(with: request)
                delegate.attach(task: task, attemptIndex: attemptIndex)
                task.resume()
            }
        } onCancel: {
            delegate.cancelByUser()
        }
    }

    // MARK: - Download Bandwidth + Concurrent Loaded Latency Probes

    func measureDownload(
        endpoint: SpeedTestEndpoint,
        budget: MeasurementBudget,
        onRealtimeSample: @escaping @Sendable (ThroughputSample) -> Void,
        onLoadedProbe: @escaping @Sendable (Double) -> Void
    ) async -> DirectionMeasurement {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let coordinator = TransferBudgetCoordinator(
            maxBytes: budget.maxDirectionBytes,
            launchDeadlineNs: startNs + UInt64(budget.maxLaunchSeconds * 1_000_000_000),
            drainDeadlineNs: startNs + UInt64((budget.maxLaunchSeconds + budget.drainGraceSeconds) * 1_000_000_000)
        )

        let samplerTask = Task {
            var lastBytes: Int64 = 0
            var lastTimeNs = startNs
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { break }
                let nowNs = DispatchTime.now().uptimeNanoseconds
                let currentBytes = await coordinator.liveBytes()
                let deltaBytes = max(0, currentBytes - lastBytes)
                let deltaSec = Double(nowNs - lastTimeNs) / 1_000_000_000.0
                let elapsedSec = Double(nowNs - startNs) / 1_000_000_000.0
                if deltaSec > 0.05 {
                    let instantMbps = (Double(deltaBytes) * 8.0) / deltaSec / 1_000_000.0
                    let sample = ThroughputSample(elapsedSeconds: elapsedSec, mbps: instantMbps)
                    await coordinator.appendSample(sample)
                    onRealtimeSample(sample)
                }
                lastBytes = currentBytes
                lastTimeNs = nowNs
                if await coordinator.isFinished() {
                    break
                }
            }
        }

        let probeTask = Task {
            guard let probeURL = URL(string: endpoint.probeURL) else { return }
            try? await Task.sleep(nanoseconds: 600_000_000)
            while !Task.isCancelled {
                if await coordinator.isFinished() { break }
                if await coordinator.hasActiveTransfer() {
                    if let ttfb = await self.probeTTFB(url: probeURL, timeout: 5.0) {
                        if await coordinator.shouldAcceptLoadedProbe() {
                            onLoadedProbe(ttfb)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        await withTaskGroup(of: Void.self) { group in
            for workerIndex in 0..<budget.maxConcurrency {
                group.addTask {
                    await self.runDownloadWorker(
                        workerIndex: workerIndex,
                        endpoint: endpoint,
                        coordinator: coordinator
                    )
                }
            }
        }

        await coordinator.markFinished()
        samplerTask.cancel()
        probeTask.cancel()

        let endNs = DispatchTime.now().uptimeNanoseconds
        let totalDuration = max(0.001, Double(endNs - startNs) / 1_000_000_000.0)
        let summary = await coordinator.finalize()
        let finalSamples = await coordinator.allSamples()

        if Task.isCancelled {
            return DirectionMeasurement(
                payloadBytes: summary.completedBytes,
                durationSeconds: totalDuration,
                mbps: DirectionMeasurement.computeMbps(payloadBytes: summary.completedBytes, durationSeconds: totalDuration),
                isShortEstimate: false,
                status: .cancelled,
                samples: finalSamples
            )
        }

        let mbps = DirectionMeasurement.computeMbps(
            payloadBytes: summary.completedBytes,
            durationSeconds: totalDuration
        )
        let isShort = totalDuration < 2.0 && summary.completedBytes > 0

        let status: DirectionMeasurement.Status
        if summary.completedBytes == 0 {
            status = .failed(reason: summary.lastError ?? "未收到有效的下载测速数据")
        } else if let err = summary.lastError, summary.failedChunks > 0 {
            status = .partial(reason: err)
        } else {
            status = .succeeded
        }

        return DirectionMeasurement(
            payloadBytes: summary.completedBytes,
            durationSeconds: totalDuration,
            mbps: mbps,
            isShortEstimate: isShort,
            status: status,
            samples: finalSamples
        )
    }

    // MARK: - Upload Bandwidth Measurement

    func measureUpload(
        endpoint: SpeedTestEndpoint,
        budget: MeasurementBudget,
        onRealtimeSample: @escaping @Sendable (ThroughputSample) -> Void
    ) async -> DirectionMeasurement {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let coordinator = TransferBudgetCoordinator(
            maxBytes: budget.maxDirectionBytes,
            launchDeadlineNs: startNs + UInt64(budget.maxLaunchSeconds * 1_000_000_000),
            drainDeadlineNs: startNs + UInt64((budget.maxLaunchSeconds + budget.drainGraceSeconds) * 1_000_000_000)
        )

        let samplerTask = Task {
            var lastBytes: Int64 = 0
            var lastTimeNs = startNs
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { break }
                let nowNs = DispatchTime.now().uptimeNanoseconds
                let currentBytes = await coordinator.liveBytes()
                let deltaBytes = max(0, currentBytes - lastBytes)
                let deltaSec = Double(nowNs - lastTimeNs) / 1_000_000_000.0
                let elapsedSec = Double(nowNs - startNs) / 1_000_000_000.0
                if deltaSec > 0.05 {
                    let instantMbps = (Double(deltaBytes) * 8.0) / deltaSec / 1_000_000.0
                    let sample = ThroughputSample(elapsedSeconds: elapsedSec, mbps: instantMbps)
                    await coordinator.appendSample(sample)
                    onRealtimeSample(sample)
                }
                lastBytes = currentBytes
                lastTimeNs = nowNs
                if await coordinator.isFinished() {
                    break
                }
            }
        }

        await withTaskGroup(of: Void.self) { group in
            for workerIndex in 0..<budget.maxConcurrency {
                group.addTask {
                    await self.runUploadWorker(
                        workerIndex: workerIndex,
                        endpoint: endpoint,
                        coordinator: coordinator
                    )
                }
            }
        }

        await coordinator.markFinished()
        samplerTask.cancel()

        let endNs = DispatchTime.now().uptimeNanoseconds
        let totalDuration = max(0.001, Double(endNs - startNs) / 1_000_000_000.0)
        let summary = await coordinator.finalize()
        let finalSamples = await coordinator.allSamples()

        if Task.isCancelled {
            return DirectionMeasurement(
                payloadBytes: summary.completedBytes,
                durationSeconds: totalDuration,
                mbps: DirectionMeasurement.computeMbps(payloadBytes: summary.completedBytes, durationSeconds: totalDuration),
                isShortEstimate: false,
                status: .cancelled,
                samples: finalSamples
            )
        }

        let mbps = DirectionMeasurement.computeMbps(
            payloadBytes: summary.completedBytes,
            durationSeconds: totalDuration
        )
        let isShort = totalDuration < 2.0 && summary.completedBytes > 0

        let status: DirectionMeasurement.Status
        if summary.completedBytes == 0 {
            status = .failed(reason: summary.lastError ?? "未收到上传端点有效回执")
        } else if let err = summary.lastError, summary.failedChunks > 0 {
            status = .partial(reason: err)
        } else {
            status = .succeeded
        }

        return DirectionMeasurement(
            payloadBytes: summary.completedBytes,
            durationSeconds: totalDuration,
            mbps: mbps,
            isShortEstimate: isShort,
            status: status,
            samples: finalSamples
        )
    }

    // MARK: - Workers

    private func runDownloadWorker(
        workerIndex: Int,
        endpoint: SpeedTestEndpoint,
        coordinator: TransferBudgetCoordinator
    ) async {
        let minChunk: Int64 = 256_000
        let maxChunk: Int64 = 8_000_000
        var currentChunk: Int64 = workerIndex == 0 ? 1_000_000 : 1_000_000

        while !Task.isCancelled {
            let remainingSec = await coordinator.remainingDrainSeconds()
            guard remainingSec > 0.5 else {
                break
            }

            guard let allocated = await coordinator.allocateChunk(desiredBytes: currentChunk) else {
                break
            }
            guard let url = endpoint.downloadURL(bytes: Int(allocated)) else {
                await coordinator.recordFailure(allocated: allocated, reason: "测速下载地址无效")
                break
            }

            let chunkStartNs = DispatchTime.now().uptimeNanoseconds
            let timeout = max(2.0, min(12.0, remainingSec))
            let delegate = ChunkDownloadDelegate(
                expectedBytes: allocated,
                onProgressDelta: { delta in
                    Task { await coordinator.addLiveBytes(delta) }
                }
            )
            let session = makeSession(timeout: timeout, delegate: delegate)

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = timeout
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("NodeSpeed/0.3", forHTTPHeaderField: "User-Agent")

            let outcome = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    delegate.onComplete = { result in
                        continuation.resume(returning: result)
                    }
                    let task = session.dataTask(with: request)
                    delegate.task = task
                    task.resume()
                }
            } onCancel: {
                delegate.cancel()
            }

            session.invalidateAndCancel()

            switch outcome {
            case .success(let received):
                await coordinator.recordCompletion(completedBytes: received)
                let elapsedSec = max(0.05, Double(DispatchTime.now().uptimeNanoseconds - chunkStartNs) / 1_000_000_000.0)
                let bytesPerSec = Double(received) / elapsedSec
                // Target ~1.8s per chunk so final in-flight chunks finish cleanly inside the 5s drain window.
                let targetBytes = Int64((bytesPerSec * 1.8).rounded())
                let clamped = min(maxChunk, max(minChunk, targetBytes))
                currentChunk = (clamped / 64_000) * 64_000
                if currentChunk < minChunk { currentChunk = minChunk }
            case .failure(let reason):
                await coordinator.recordFailure(allocated: allocated, reason: reason)
                if Task.isCancelled { return }
                return
            }
        }
    }

    private func runUploadWorker(
        workerIndex: Int,
        endpoint: SpeedTestEndpoint,
        coordinator: TransferBudgetCoordinator
    ) async {
        guard let uploadURL = URL(string: endpoint.uploadURL) else {
            await coordinator.recordFailure(allocated: 0, reason: "测速上传地址无效")
            return
        }

        let minChunk: Int64 = 256_000
        let maxChunk: Int64 = 4_000_000
        var currentChunk: Int64 = workerIndex == 0 ? 512_000 : 512_000

        while !Task.isCancelled {
            let remainingSec = await coordinator.remainingDrainSeconds()
            guard remainingSec > 0.5 else {
                break
            }

            guard let allocated = await coordinator.allocateChunk(desiredBytes: currentChunk) else {
                break
            }

            let chunkStartNs = DispatchTime.now().uptimeNanoseconds
            let timeout = max(2.0, min(12.0, remainingSec))
            let payload = Data(count: Int(allocated))
            let delegate = ChunkUploadDelegate(
                expectedBytes: allocated,
                onProgressDelta: { delta in
                    Task { await coordinator.addLiveBytes(delta) }
                }
            )
            let session = makeSession(timeout: timeout, delegate: delegate)

            var request = URLRequest(url: uploadURL)
            request.httpMethod = "POST"
            request.timeoutInterval = timeout
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("NodeSpeed/0.3", forHTTPHeaderField: "User-Agent")

            let outcome = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    delegate.onComplete = { result in
                        continuation.resume(returning: result)
                    }
                    let task = session.uploadTask(with: request, from: payload)
                    delegate.task = task
                    task.resume()
                }
            } onCancel: {
                delegate.cancel()
            }

            session.invalidateAndCancel()

            switch outcome {
            case .success(let confirmedBytes):
                await coordinator.recordCompletion(completedBytes: confirmedBytes)
                let elapsedSec = max(0.05, Double(DispatchTime.now().uptimeNanoseconds - chunkStartNs) / 1_000_000_000.0)
                let bytesPerSec = Double(confirmedBytes) / elapsedSec
                let targetBytes = Int64((bytesPerSec * 1.8).rounded())
                let clamped = min(maxChunk, max(minChunk, targetBytes))
                currentChunk = (clamped / 64_000) * 64_000
                if currentChunk < minChunk { currentChunk = minChunk }
            case .failure(let reason):
                await coordinator.recordFailure(allocated: allocated, reason: reason)
                if Task.isCancelled { return }
                return
            }
        }
    }

    // MARK: - Session Factory (Strict Loopback Proxy Pinning)

    private func makeSession(timeout: Double, delegate: URLSessionDelegate?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 3.0
        config.httpMaximumConnectionsPerHost = 2
        config.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: proxyPort,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: proxyPort,
            kCFNetworkProxiesSOCKSEnable as String: 0,
            kCFNetworkProxiesExcludeSimpleHostnames as String: 0,
            kCFNetworkProxiesExceptionsList as String: []
        ]
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
}

// MARK: - Transfer Coordinator Actor

private actor TransferBudgetCoordinator {
    struct Summary: Sendable {
        let completedBytes: Int64
        let failedChunks: Int
        let lastError: String?
    }

    private let maxBytes: Int64
    private let launchDeadlineNs: UInt64
    private let drainDeadlineNs: UInt64

    private var allocatedBytes: Int64 = 0
    private var liveReceivedBytes: Int64 = 0
    private var completedBytes: Int64 = 0
    private var activeWorkers: Int = 0
    private var failedChunks: Int = 0
    private var lastError: String?
    private var finished = false
    private var samples: [ThroughputSample] = []

    init(maxBytes: Int64, launchDeadlineNs: UInt64, drainDeadlineNs: UInt64) {
        self.maxBytes = maxBytes
        self.launchDeadlineNs = launchDeadlineNs
        self.drainDeadlineNs = drainDeadlineNs
    }

    func appendSample(_ sample: ThroughputSample) {
        samples.append(sample)
    }

    func allSamples() -> [ThroughputSample] {
        samples
    }

    func shouldAcceptLoadedProbe() -> Bool {
        (activeWorkers > 0 && liveReceivedBytes > 0) || !finished
    }

    func allocateChunk(desiredBytes: Int64) -> Int64? {
        let now = DispatchTime.now().uptimeNanoseconds
        guard !finished, now < launchDeadlineNs, allocatedBytes < maxBytes else {
            return nil
        }
        let remaining = maxBytes - allocatedBytes
        let grant = min(desiredBytes, remaining)
        guard grant > 0 else { return nil }
        allocatedBytes += grant
        activeWorkers += 1
        return grant
    }

    func addLiveBytes(_ delta: Int64) {
        liveReceivedBytes += max(0, delta)
    }

    func liveBytes() -> Int64 {
        liveReceivedBytes
    }

    func hasActiveTransfer() -> Bool {
        activeWorkers > 0 && liveReceivedBytes > 0
    }

    func remainingDrainSeconds() -> Double {
        let now = DispatchTime.now().uptimeNanoseconds
        guard drainDeadlineNs > now else { return 0 }
        return Double(drainDeadlineNs - now) / 1_000_000_000.0
    }

    func recordCompletion(completedBytes chunkBytes: Int64) {
        completedBytes += chunkBytes
        activeWorkers = max(0, activeWorkers - 1)
    }

    func releaseUnused(allocated: Int64) {
        allocatedBytes = max(0, allocatedBytes - allocated)
        activeWorkers = max(0, activeWorkers - 1)
    }

    func recordFailure(allocated: Int64, reason: String) {
        allocatedBytes = max(0, allocatedBytes - allocated)
        activeWorkers = max(0, activeWorkers - 1)
        failedChunks += 1
        if lastError == nil {
            lastError = reason
        }
    }

    func markFinished() {
        finished = true
    }

    func isFinished() -> Bool {
        finished
    }

    func finalize() -> Summary {
        Summary(
            completedBytes: completedBytes,
            failedChunks: failedChunks,
            lastError: lastError
        )
    }
}

// MARK: - URLSession Delegates

private final class ProbeSessionDelegate: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var _firstHopTTFBMs: Double?

    var firstHopTTFBMs: Double? {
        lock.lock()
        defer { lock.unlock() }
        return _firstHopTTFBMs
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        guard let first = metrics.transactionMetrics.first,
              let start = first.fetchStartDate,
              let responseStart = first.responseStartDate else {
            return
        }
        let ms = responseStart.timeIntervalSince(start) * 1000.0
        if ms > 0 {
            lock.lock()
            _firstHopTTFBMs = ms
            lock.unlock()
        }
    }
}

private enum ChunkOutcome: Sendable {
    case success(Int64)
    case failure(String)
}

private final class ChunkDownloadDelegate: NSObject, URLSessionDataDelegate {
    private let expectedBytes: Int64
    private let onProgressDelta: @Sendable (Int64) -> Void
    private let lock = NSLock()

    var task: URLSessionDataTask?
    var onComplete: ((ChunkOutcome) -> Void)?

    private var receivedBytes: Int64 = 0
    private var statusCode: Int?
    private var finished = false

    init(expectedBytes: Int64, onProgressDelta: @escaping @Sendable (Int64) -> Void) {
        self.expectedBytes = expectedBytes
        self.onProgressDelta = onProgressDelta
    }

    func cancel() {
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            lock.lock()
            statusCode = http.statusCode
            lock.unlock()
            if !(200...299).contains(http.statusCode) {
                completionHandler(.cancel)
                finish(.failure("下载端点返回 HTTP \(http.statusCode)"))
                return
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let count = Int64(data.count)
        lock.lock()
        receivedBytes += count
        lock.unlock()
        onProgressDelta(count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let total = receivedBytes
        let code = statusCode
        lock.unlock()

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finish(.failure("下载已取消"))
                return
            }
            finish(.failure("下载失败（\(Self.friendlyError(error))）"))
            return
        }

        guard let code, (200...299).contains(code) else {
            finish(.failure("下载端点响应异常"))
            return
        }

        // Verify payload length matches requested bytes (tolerance for minor framing mismatch avoided: require >= 95%)
        guard total >= expectedBytes else {
            finish(.failure("下载长度校验未通过（期望 \(expectedBytes) 字节，实际 \(total) 字节）"))
            return
        }

        finish(.success(total))
    }

    private func finish(_ outcome: ChunkOutcome) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = onComplete
        onComplete = nil
        lock.unlock()
        callback?(outcome)
    }

    fileprivate static func friendlyError(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return "网络异常"
        }
        switch urlError.code {
        case .timedOut: return "连接超时"
        case .cannotConnectToHost: return "本地代理连接断开"
        case .networkConnectionLost: return "连接中断"
        case .serverCertificateUntrusted, .secureConnectionFailed: return "TLS 证书校验失败"
        default: return "网络错误 \(urlError.code.rawValue)"
        }
    }
}

private final class ChunkUploadDelegate: NSObject, URLSessionDataDelegate {
    private let expectedBytes: Int64
    private let onProgressDelta: @Sendable (Int64) -> Void
    private let lock = NSLock()

    var task: URLSessionUploadTask?
    var onComplete: ((ChunkOutcome) -> Void)?

    private var statusCode: Int?
    private var finished = false

    init(expectedBytes: Int64, onProgressDelta: @escaping @Sendable (Int64) -> Void) {
        self.expectedBytes = expectedBytes
        self.onProgressDelta = onProgressDelta
    }

    func cancel() {
        task?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        onProgressDelta(bytesSent)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            lock.lock()
            statusCode = http.statusCode
            lock.unlock()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let code = statusCode
        lock.unlock()

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finish(.failure("上传已取消"))
                return
            }
            finish(.failure("上传失败（\(ChunkDownloadDelegate.friendlyError(error))）"))
            return
        }

        guard let code else {
            finish(.failure("上传端点未返回状态回执"))
            return
        }
        if code == 429 {
            finish(.failure("上传端点限流（HTTP 429）"))
            return
        }
        guard (200...299).contains(code) else {
            finish(.failure("上传被端点拒绝（HTTP \(code)）"))
            return
        }

        finish(.success(expectedBytes))
    }

    private func finish(_ outcome: ChunkOutcome) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let callback = onComplete
        onComplete = nil
        lock.unlock()
        callback?(outcome)
    }
}

private final class SiteAttemptDelegate: NSObject, URLSessionDataDelegate {
    private let startNs: UInt64
    private let maxRedirects: Int
    private let maxBodyBytes: Int
    private let lock = NSLock()

    var onComplete: ((SiteAttemptRecord) -> Void)?

    private var task: URLSessionDataTask?
    private var attemptIndex: Int = 1
    private var initialStatusCode: Int?
    private var finalStatusCode: Int?
    private var finalResponseHeaders: [String: String] = [:]
    private var finalURL: URL?
    private var redirectChain: [String] = []
    private var redirectCount = 0
    private var firstByteFallbackMs: Double?
    private var metricFirstByteMs: Double?
    private var bodyData = Data()
    private var receivedBytes = 0
    private var truncated = false
    private var cancelledByUser = false
    private var finished = false

    init(startNs: UInt64, maxRedirects: Int, maxBodyBytes: Int) {
        self.startNs = startNs
        self.maxRedirects = maxRedirects
        self.maxBodyBytes = maxBodyBytes
    }

    func attach(task: URLSessionDataTask, attemptIndex: Int) {
        lock.lock()
        self.task = task
        self.attemptIndex = attemptIndex
        lock.unlock()
    }

    func cancelByUser() {
        lock.lock()
        cancelledByUser = true
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let nowMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        lock.lock()
        if initialStatusCode == nil {
            initialStatusCode = response.statusCode
        }
        if firstByteFallbackMs == nil {
            firstByteFallbackMs = nowMs
        }
        if let target = request.url {
            let hopText = "\(response.statusCode) → \(Self.redactedURLSummary(target))"
            redirectChain.append(hopText)
            finalURL = target
        }
        redirectCount += 1
        let allowRedirect = redirectCount <= maxRedirects && request.url?.scheme?.lowercased() == "https"
        lock.unlock()

        completionHandler(allowRedirect ? request : nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let nowMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        lock.lock()
        if firstByteFallbackMs == nil {
            firstByteFallbackMs = nowMs
        }
        if let http = response as? HTTPURLResponse {
            if initialStatusCode == nil {
                initialStatusCode = http.statusCode
            }
            finalStatusCode = http.statusCode
            finalURL = http.url
            var lowered: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    lowered[ks.lowercased()] = vs
                }
            }
            finalResponseHeaders = lowered
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        receivedBytes += data.count
        if receivedBytes > maxBodyBytes {
            truncated = true
            lock.unlock()
            dataTask.cancel()
            return
        }
        // Keep up to 128 KB of HTML head/snippet for classification (never persisted)
        let inspectionLimit = 128 * 1024
        if bodyData.count < inspectionLimit {
            let take = min(data.count, inspectionLimit - bodyData.count)
            bodyData.append(data.prefix(take))
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        guard let first = metrics.transactionMetrics.first,
              let start = first.fetchStartDate,
              let responseStart = first.responseStartDate else {
            return
        }
        let ms = responseStart.timeIntervalSince(start) * 1000.0
        if ms > 0 {
            lock.lock()
            metricFirstByteMs = ms
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let totalMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0

        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let attemptIdx = attemptIndex
        let initCode = initialStatusCode
        let finalCode = finalStatusCode
        let headers = finalResponseHeaders
        let url = finalURL ?? task.currentRequest?.url
        let chain = redirectChain
        let bytes = receivedBytes
        let snippet = String(data: bodyData, encoding: .utf8) ?? String(decoding: bodyData, as: UTF8.self)
        let wasTruncated = truncated
        let wasCancelled = cancelledByUser
        let firstByte = metricFirstByteMs ?? firstByteFallbackMs
        let callback = onComplete
        onComplete = nil
        lock.unlock()

        let classification: SiteAccessClassification
        let errorSummary: String?

        if wasCancelled {
            classification = .cancelled
            errorSummary = nil
        } else if wasTruncated {
            classification = .truncatedBody
            errorSummary = "正文超过 2 MB 上限"
        } else if let error {
            let (cls, desc) = Self.classifyNetworkError(error)
            classification = cls
            errorSummary = desc
        } else {
            classification = Self.classifyHTTPResponse(
                statusCode: finalCode ?? initCode ?? 0,
                headers: headers,
                finalURL: url,
                bodySnippet: snippet,
                receivedBytes: bytes
            )
            errorSummary = nil
        }

        let record = SiteAttemptRecord(
            attemptIndex: attemptIdx,
            firstByteMs: firstByte,
            totalPageMs: classification == .homepageReturned ? totalMs : nil,
            initialStatusCode: initCode,
            finalStatusCode: finalCode,
            finalHost: url?.host,
            redirectChain: chain,
            receivedBytes: bytes,
            classification: classification,
            errorSummary: errorSummary
        )
        callback?(record)
    }

    private static func classifyNetworkError(_ error: Error) -> (SiteAccessClassification, String) {
        guard let urlError = error as? URLError else {
            return (.networkError, "请求失败")
        }
        switch urlError.code {
        case .timedOut:
            return (.timeout, "请求超时（> 10s）")
        case .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .secureConnectionFailed:
            return (.certificateError, "HTTPS 证书校验失败")
        case .cancelled:
            return (.cancelled, "已取消")
        default:
            return (.networkError, "连接失败（错误码 \(urlError.code.rawValue)）")
        }
    }

    private static func classifyHTTPResponse(
        statusCode: Int,
        headers: [String: String],
        finalURL: URL?,
        bodySnippet: String,
        receivedBytes: Int
    ) -> SiteAccessClassification {
        let lowerBody = bodySnippet.lowercased()
        let cfMitigated = headers["cf-mitigated"]?.lowercased() ?? ""

        if cfMitigated.contains("challenge") {
            return .verificationRequired
        }
        if statusCode == 429 {
            return .rateLimited
        }

        let challengeMarkers = [
            "just a moment...",
            "cf-challenge",
            "challenge-platform",
            "checking your browser",
            "verify you are human",
            "g-recaptcha",
            "hcaptcha",
            "attention required! | cloudflare",
            "sorry/index"
        ]
        if challengeMarkers.contains(where: { lowerBody.contains($0) }) {
            return .verificationRequired
        }

        if let finalURL {
            let host = finalURL.host?.lowercased() ?? ""
            let path = finalURL.path.lowercased()
            let loginHosts = ["accounts.google.com", "auth.openai.com", "auth0.openai.com", "login.live.com"]
            let loginPaths = ["/login", "/auth/login", "/signin", "/sign-in", "/log-in"]
            if loginHosts.contains(host) || loginPaths.contains(where: { path.hasPrefix($0) }) {
                return .loginRedirect
            }
        }

        if statusCode == 403 {
            return .accessDenied
        }

        guard (200...299).contains(statusCode) else {
            return .unrecognizedContent
        }

        let contentType = headers["content-type"]?.lowercased() ?? ""
        let looksHTML = contentType.contains("text/html")
            || contentType.contains("xhtml")
            || lowerBody.contains("<!doctype html")
            || lowerBody.contains("<html")

        if looksHTML && receivedBytes > 0 {
            return .homepageReturned
        }

        return .unrecognizedContent
    }

    private static func redactedURLSummary(_ url: URL) -> String {
        let host = url.host ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        return "\(host)\(path)"
    }
}
