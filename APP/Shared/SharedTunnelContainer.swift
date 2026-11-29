import Foundation

enum SharedTunnelContainerError: LocalizedError {
    case appGroupUnavailable(groupID: String)
    case configMissing

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable(let groupID):
            return "无法访问应用共享容器（\(groupID)），请确认 App Group 签名配置生效"
        case .configMissing:
            return "未找到 VPN 运行配置，请回到「趣多多」主界面选择节点后重试"
        }
    }
}

enum SharedTunnelContainer {
    static let defaultAppGroupID = "D4NJURH3YD.com.ruiange.quduoduo"
    static let excludedHostsMessage = "applied-excluded-hosts"

    static var appGroupID: String {
        if let value = Bundle.main.object(forInfoDictionaryKey: "QuduoduoAppGroupID") as? String,
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !value.contains("$(") {
            return value
        }
        return defaultAppGroupID
    }

    static func containerURL() throws -> URL {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw SharedTunnelContainerError.appGroupUnavailable(groupID: appGroupID)
        }
        return url
    }

    /// Root directory used as `LibboxSetupOptions.basePath` so `command.sock` stays well within
    /// Darwin's 104-byte Unix domain socket path limit and is shared between App and PacketTunnel.
    static func socketBaseDirectoryURL() throws -> URL {
        try containerURL()
    }

    static func baseDirectoryURL() throws -> URL {
        try ensureDirectory(containerURL().appendingPathComponent("base", isDirectory: true))
    }

    static func workingDirectoryURL() throws -> URL {
        try ensureDirectory(containerURL().appendingPathComponent("working", isDirectory: true))
    }

    static func tempDirectoryURL() throws -> URL {
        try ensureDirectory(containerURL().appendingPathComponent("temp", isDirectory: true))
    }

    static func ruleSetDirectoryURL() throws -> URL {
        try ensureDirectory(containerURL().appendingPathComponent("rulesets", isDirectory: true))
    }

    static func runtimeDirectoryURL() throws -> URL {
        try ensureDirectory(containerURL().appendingPathComponent("runtime", isDirectory: true))
    }

    static func activeConfigURL() throws -> URL {
        try runtimeDirectoryURL().appendingPathComponent("active-config.json", isDirectory: false)
    }

    static func lastErrorURL() throws -> URL {
        try runtimeDirectoryURL().appendingPathComponent("last-error.txt", isDirectory: false)
    }

    static func writeActiveConfig(_ data: Data) throws {
        let url = try activeConfigURL()
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func readActiveConfigString() throws -> String {
        let url = try activeConfigURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SharedTunnelContainerError.configMissing
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw SharedTunnelContainerError.configMissing
        }
        return text
    }

    static func removeActiveConfig() {
        guard let url = try? activeConfigURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func writeLastTunnelError(_ message: String?) {
        guard let url = try? lastErrorURL() else { return }
        guard let message, !message.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let data = Data(message.utf8)
        try? data.write(to: url, options: [.atomic])
    }

    static func readLastTunnelError() -> String? {
        guard let url = try? lastErrorURL(),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func ensureDirectory(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
