import AppKit
import CryptoKit
import Foundation

// MARK: - SemVer & Build Comparison

struct AppSemanticVersion: Equatable, Comparable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: [String]

    init?(parsing raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if let plusIdx = text.firstIndex(of: "+") {
            text = String(text[..<plusIdx])
        }
        guard !text.isEmpty else { return nil }

        let corePart: String
        let prePart: String?
        if let dashIdx = text.firstIndex(of: "-") {
            corePart = String(text[..<dashIdx])
            let suffix = String(text[text.index(after: dashIdx)...])
            guard !suffix.isEmpty else { return nil }
            prePart = suffix
        } else {
            corePart = text
            prePart = nil
        }

        let coreComponents = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard coreComponents.count == 3,
              let major = Int(coreComponents[0]), major >= 0,
              let minor = Int(coreComponents[1]), minor >= 0,
              let patch = Int(coreComponents[2]), patch >= 0
        else {
            return nil
        }

        var prereleaseIDs: [String] = []
        if let prePart {
            let parts = prePart.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            prereleaseIDs = parts.map(String.init)
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prereleaseIDs
    }

    static func < (lhs: AppSemanticVersion, rhs: AppSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true):
            return false
        case (true, false):
            return false
        case (false, true):
            return true
        case (false, false):
            let count = min(lhs.prerelease.count, rhs.prerelease.count)
            for idx in 0..<count {
                let left = lhs.prerelease[idx]
                let right = rhs.prerelease[idx]
                if left == right { continue }
                switch (Int(left), Int(right)) {
                case (let lNum?, let rNum?):
                    return lNum < rNum
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return left < right
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }

    static func isRemoteNewer(
        currentVersion: String,
        currentBuild: Int?,
        remoteVersion: String,
        remoteBuild: Int?
    ) -> Bool {
        guard let current = AppSemanticVersion(parsing: currentVersion),
              let remote = AppSemanticVersion(parsing: remoteVersion)
        else {
            return false
        }
        if remote != current {
            return remote > current
        }
        if let remoteBuild, let currentBuild {
            return remoteBuild > currentBuild
        }
        return false
    }
}

// MARK: - AppDownload Public Desktop Update DTOs

struct DesktopUpdateEnvelope: Decodable, Sendable {
    let code: Int
    let data: DesktopUpdateRelease?
    let message: String
}

struct DesktopUpdateRelease: Decodable, Equatable, Sendable {
    let projectKey: String
    let version: String
    let buildNumber: Int?
    let channel: String
    let notes: String
    let publishedAt: String?
    let assets: [DesktopUpdateAsset]

    var normalizedVersion: String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    var matchingMacOSAppleSiliconDMG: DesktopUpdateAsset? {
        let candidates = assets.filter { asset in
            asset.target.lowercased() == "darwin"
                && asset.bundleType.lowercased() == "dmg"
                && asset.artifactKind.lowercased() == "desktop"
                && asset.visibility.lowercased() == "public"
                && asset.isValid
        }
        if let arm64 = candidates.first(where: { ["aarch64", "arm64"].contains($0.arch.lowercased()) }) {
            return arm64
        }
        return candidates.first(where: { $0.arch.lowercased() == "universal" })
    }
}

struct DesktopUpdateAsset: Decodable, Equatable, Sendable {
    let assetId: String
    let target: String
    let arch: String
    let bundleType: String
    let artifactKind: String
    let visibility: String
    let originalName: String
    let size: Int64
    let sha256: String
    let downloadUrl: String

    var resolvedDownloadURL: URL? {
        guard let url = URL(string: downloadUrl),
              url.scheme?.lowercased() == "https",
              url.host != nil
        else {
            return nil
        }
        return url
    }

    var normalizedSHA256: String {
        sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var isValid: Bool {
        guard size > 0, resolvedDownloadURL != nil else { return false }
        let hex = normalizedSHA256
        guard hex.count == 64 else { return false }
        return hex.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value) || (97...102).contains(scalar.value)
        }
    }

    var sanitizedFileName: String {
        let base = URL(fileURLWithPath: originalName).lastPathComponent
        let cleaned = base.replacingOccurrences(
            of: "[^A-Za-z0-9._-]",
            with: "_",
            options: .regularExpression
        )
        if cleaned.isEmpty || !cleaned.lowercased().hasSuffix(".dmg") {
            return "Quduoduo-\(assetId).dmg"
        }
        return cleaned
    }
}

// MARK: - Download Progress Delegate

private final class DMGDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let onFinished: @Sendable (Result<URL, Error>) -> Void
    private var completed = false
    private let lock = NSLock()

    init(
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onFinished: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
    }

    private func finishOnce(_ result: Result<URL, Error>) {
        lock.lock()
        let shouldFire = !completed
        completed = true
        lock.unlock()
        if shouldFire {
            onFinished(result)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            finishOnce(.failure(NSError(
                domain: "AppUpdateDownload",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "下载安装包失败（HTTP \(http.statusCode)）"]
            )))
            return
        }

        // Move out of URLSession's ephemeral temp location before returning from delegate callback.
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("quduoduo-update-\(UUID().uuidString).dmg")
        do {
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.moveItem(at: location, to: staging)
            finishOnce(.success(staging))
        } catch {
            finishOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishOnce(.failure(error))
        }
    }
}

// MARK: - Update State & Controller

enum AppUpdateState: Equatable {
    case idle
    case checking
    case upToDate(checkedAt: Date, latestVersion: String, latestBuild: Int?)
    case noPublishedPackage(checkedAt: Date)
    case updateAvailable(release: DesktopUpdateRelease, asset: DesktopUpdateAsset, checkedAt: Date)
    case downloading(release: DesktopUpdateRelease, asset: DesktopUpdateAsset, receivedBytes: Int64, totalBytes: Int64)
    case verifying(release: DesktopUpdateRelease, asset: DesktopUpdateAsset)
    case readyToInstall(release: DesktopUpdateRelease, asset: DesktopUpdateAsset, dmgURL: URL)
    case failed(message: String, retryableRelease: DesktopUpdateRelease?, retryableAsset: DesktopUpdateAsset?)

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying:
            return true
        default:
            return false
        }
    }

    var availableRelease: DesktopUpdateRelease? {
        switch self {
        case .updateAvailable(let release, _, _),
             .downloading(let release, _, _, _),
             .verifying(let release, _),
             .readyToInstall(let release, _, _):
            return release
        default:
            return nil
        }
    }
}

@MainActor
final class AppUpdateController: ObservableObject {
    nonisolated static let defaultOrigin = "https://download.ruiange.work"
    nonisolated static let projectKey = "quduoduo"
    nonisolated static let channel = "stable"

    @Published private(set) var state: AppUpdateState = .idle
    @Published private(set) var lastCheckedAt: Date?

    let currentVersion: String
    let currentBuildNumber: Int?
    let manifestURL: URL
    let downloadCenterURL: URL

    private var checkTask: Task<Void, Never>?
    private var activeDownloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var hasPerformedLaunchCheck = false

    init(
        bundle: Bundle = .main,
        origin: String = AppUpdateController.defaultOrigin,
        projectKey: String = AppUpdateController.projectKey,
        channel: String = AppUpdateController.channel
    ) {
        let shortVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersion = (shortVersion?.isEmpty == false) ? shortVersion! : "0.1.14"
        if let rawBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           let parsed = Int(rawBuild.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0 {
            self.currentBuildNumber = parsed
        } else {
            self.currentBuildNumber = nil
        }

        let cleanOrigin = origin.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.manifestURL = URL(
            string: "\(cleanOrigin)/api/v1/desktop-updates/\(projectKey)/darwin/aarch64?channel=\(channel)&bundle_type=dmg"
        )!
        self.downloadCenterURL = URL(string: "\(cleanOrigin)/projects/\(projectKey)") ?? URL(string: cleanOrigin)!
    }

    var currentVersionDisplay: String {
        if let build = currentBuildNumber {
            return "v\(currentVersion) (Build \(build))"
        }
        return "v\(currentVersion)"
    }

    var hasAvailableUpdate: Bool {
        state.availableRelease != nil
    }

    func checkOnLaunchIfNeeded() {
        guard !hasPerformedLaunchCheck else { return }
        hasPerformedLaunchCheck = true
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !state.isBusy else { return }
        checkTask?.cancel()
        if userInitiated {
            state = .checking
        }

        let targetURL = manifestURL
        let localVersion = currentVersion
        let localBuild = currentBuildNumber

        checkTask = Task { [weak self] in
            do {
                var request = URLRequest(url: targetURL)
                request.httpMethod = "GET"
                request.timeoutInterval = 20
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("Quduoduo/\(localVersion) (macOS; arm64)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()

                guard let http = response as? HTTPURLResponse else {
                    throw NSError(
                        domain: "AppUpdateCheck",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "软件中心返回了无效响应"]
                    )
                }
                guard (200...299).contains(http.statusCode) else {
                    throw NSError(
                        domain: "AppUpdateCheck",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "检查更新失败（HTTP \(http.statusCode)）"]
                    )
                }

                let envelope = try JSONDecoder().decode(DesktopUpdateEnvelope.self, from: data)
                guard envelope.code == 0 else {
                    throw NSError(
                        domain: "AppUpdateCheck",
                        code: envelope.code,
                        userInfo: [NSLocalizedDescriptionKey: "软件中心返回错误：\(envelope.message)"]
                    )
                }

                let now = Date()
                await MainActor.run {
                    guard let self else { return }
                    self.lastCheckedAt = now

                    guard let release = envelope.data,
                          let asset = release.matchingMacOSAppleSiliconDMG
                    else {
                        if userInitiated {
                            self.state = .noPublishedPackage(checkedAt: now)
                        } else if case .checking = self.state {
                            self.state = .idle
                        }
                        return
                    }

                    let newer = AppSemanticVersion.isRemoteNewer(
                        currentVersion: localVersion,
                        currentBuild: localBuild,
                        remoteVersion: release.version,
                        remoteBuild: release.buildNumber
                    )
                    if newer {
                        self.state = .updateAvailable(release: release, asset: asset, checkedAt: now)
                    } else if userInitiated {
                        self.state = .upToDate(
                            checkedAt: now,
                            latestVersion: release.normalizedVersion,
                            latestBuild: release.buildNumber
                        )
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    if userInitiated {
                        self.state = .failed(
                            message: "检查更新失败：\(error.localizedDescription)",
                            retryableRelease: nil,
                            retryableAsset: nil
                        )
                    }
                }
            }
        }
    }

    func downloadUpdate(release: DesktopUpdateRelease, asset: DesktopUpdateAsset) {
        guard !state.isBusy else { return }
        guard let downloadURL = asset.resolvedDownloadURL else {
            state = .failed(
                message: "软件中心返回的下载地址无效，请重新检查更新。",
                retryableRelease: nil,
                retryableAsset: nil
            )
            return
        }

        // Reuse an already verified local DMG if size and SHA-256 match.
        let cachedURL = cachedDMGURL(for: release, asset: asset)
        if FileManager.default.fileExists(atPath: cachedURL.path),
           (try? Self.verifyFile(at: cachedURL, expectedSize: asset.size, expectedSHA256: asset.normalizedSHA256)) != nil {
            state = .readyToInstall(release: release, asset: asset, dmgURL: cachedURL)
            return
        }

        state = .downloading(release: release, asset: asset, receivedBytes: 0, totalBytes: asset.size)

        let delegate = DMGDownloadDelegate(
            onProgress: { [weak self] received, expected in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .downloading(let rel, let ast, _, _) = self.state {
                        let total = expected > 0 ? expected : ast.size
                        self.state = .downloading(
                            release: rel,
                            asset: ast,
                            receivedBytes: received,
                            totalBytes: total
                        )
                    }
                }
            },
            onFinished: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.finishDownload(result: result, release: release, asset: asset)
                }
            }
        )

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        activeDownloadSession = session

        var request = URLRequest(url: downloadURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Quduoduo/\(currentVersion) (macOS; arm64)", forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: request)
        activeDownloadTask = task
        task.resume()
    }

    func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        if case .downloading(let release, let asset, _, _) = state {
            state = .updateAvailable(release: release, asset: asset, checkedAt: lastCheckedAt ?? Date())
        }
    }

    func openDownloadedDMG(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func revealDownloadedDMG(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openDownloadCenterInBrowser() {
        NSWorkspace.shared.open(downloadCenterURL)
    }

    // MARK: - Private Helpers

    private func finishDownload(
        result: Result<URL, Error>,
        release: DesktopUpdateRelease,
        asset: DesktopUpdateAsset
    ) {
        activeDownloadTask = nil
        activeDownloadSession?.finishTasksAndInvalidate()
        activeDownloadSession = nil

        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                state = .updateAvailable(release: release, asset: asset, checkedAt: lastCheckedAt ?? Date())
                return
            }
            state = .failed(
                message: "下载安装包失败：\(error.localizedDescription)",
                retryableRelease: release,
                retryableAsset: asset
            )

        case .success(let stagingURL):
            state = .verifying(release: release, asset: asset)
            let destinationURL = cachedDMGURL(for: release, asset: asset)
            let expectedSize = asset.size
            let expectedSHA = asset.normalizedSHA256

            Task.detached(priority: .userInitiated) {
                do {
                    try Self.verifyFile(at: stagingURL, expectedSize: expectedSize, expectedSHA256: expectedSHA)
                    let fm = FileManager.default
                    try fm.createDirectory(
                        at: destinationURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? fm.removeItem(at: destinationURL)
                    try fm.moveItem(at: stagingURL, to: destinationURL)
                    await MainActor.run { [weak self] in
                        self?.state = .readyToInstall(release: release, asset: asset, dmgURL: destinationURL)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: stagingURL)
                    await MainActor.run { [weak self] in
                        self?.state = .failed(
                            message: error.localizedDescription,
                            retryableRelease: release,
                            retryableAsset: asset
                        )
                    }
                }
            }
        }
    }

    private func cachedDMGURL(for release: DesktopUpdateRelease, asset: DesktopUpdateAsset) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = caches
            .appendingPathComponent("com.ruiange.quduoduo", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
            .appendingPathComponent(release.normalizedVersion, isDirectory: true)
        return folder.appendingPathComponent(asset.sanitizedFileName)
    }

    nonisolated static func verifyFile(at url: URL, expectedSize: Int64, expectedSHA256: String) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? -1
        guard actualSize == expectedSize else {
            throw NSError(
                domain: "AppUpdateVerify",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "安装包大小校验失败（期望 \(expectedSize) 字节，实际 \(actualSize) 字节），请重新下载。"
                ]
            )
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256.lowercased() else {
            throw NSError(
                domain: "AppUpdateVerify",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: "安装包 SHA-256 校验不匹配，已丢弃文件。请重新下载或前往软件中心核对。"
                ]
            )
        }
    }
}
