import Foundation
import Libbox

/// Single process-wide `LibboxSetup` bootstrap for the main app target.
/// Shares `basePath` with `PacketTunnelProvider` (App Group root) so `LibboxCommandClient`
/// can stream real-time traffic, connection counts, and logs over `command.sock`, while keeping
/// working/temp directories isolated inside the main app sandbox temp directory for speed tests.
enum MainAppLibboxBootstrap {
    private static let lock = NSLock()
    private static var initialized = false

    static func ensureInitialized() throws {
        try lock.withLock {
            if initialized {
                return
            }

            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("quduoduo-measure-core", isDirectory: true)
            let fallbackBase = tempRoot.appendingPathComponent("base", isDirectory: true)
            let workingDir = tempRoot.appendingPathComponent("working", isDirectory: true)
            let tempDir = tempRoot.appendingPathComponent("temp", isDirectory: true)

            try FileManager.default.createDirectory(at: workingDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            let baseDir: URL
            if let sharedBase = try? SharedTunnelContainer.socketBaseDirectoryURL() {
                baseDir = sharedBase
            } else {
                try FileManager.default.createDirectory(at: fallbackBase, withIntermediateDirectories: true)
                baseDir = fallbackBase
            }

            let options = LibboxSetupOptions()
            options.basePath = baseDir.path
            options.workingPath = workingDir.path
            options.tempPath = tempDir.path
            options.logMaxLines = 200
            options.crashReportSource = "MainApp"
            options.appVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "12"
            options.appMarketingVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.12"

            var setupError: NSError?
            guard LibboxSetup(options, &setupError) else {
                throw setupError ?? MeasurementCoreError.message("初始化本地 Libbox 运行环境失败")
            }

            initialized = true
        }
    }

    static var coreVersion: String {
        LibboxVersion()
    }
}
