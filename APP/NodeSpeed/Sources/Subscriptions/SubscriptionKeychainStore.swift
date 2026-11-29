import Foundation
import Security

struct SubscriptionSecretRecord: Codable, Equatable, Sendable {
    let inputURLString: String
    let fetchURLString: String
    let rawSubscriptionData: Data
    let importedAt: Date
    let lastSyncedAt: Date
    let didAppendSingBoxFormat: Bool
}

protocol SubscriptionSecretStoring {
    func load() throws -> SubscriptionSecretRecord?
    func save(_ record: SubscriptionSecretRecord) throws
    func delete() throws
}

struct KeychainSubscriptionStore: SubscriptionSecretStoring {
    private let service: String
    private let account: String
    private let label: String

    init(
        service: String = (Bundle.main.bundleIdentifier ?? "local.quduoduo.NodeSpeed") + ".subscription",
        account: String = "active-device-subscription",
        label: String = "趣多多 · 设备订阅"
    ) {
        self.service = service
        self.account = account
        self.label = label
    }

    func load() throws -> SubscriptionSecretRecord? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SubscriptionImportError.keychainFailed(status: status)
        }
        guard let data = item as? Data else {
            throw SubscriptionImportError.keychainFailed(status: errSecDecode)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(SubscriptionSecretRecord.self, from: data)
        } catch {
            throw SubscriptionImportError.keychainFailed(status: errSecDecode)
        }
    }

    func save(_ record: SubscriptionSecretRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(record)
        } catch {
            throw SubscriptionImportError.keychainFailed(status: errSecParam)
        }

        let query = baseQuery()
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: label
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw SubscriptionImportError.keychainFailed(status: updateStatus)
        }

        var addQuery = query
        addQuery[kSecAttrLabel as String] = label
        addQuery[kSecValueData as String] = data

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SubscriptionImportError.keychainFailed(status: addStatus)
        }
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SubscriptionImportError.keychainFailed(status: status)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

protocol SubscriptionPreferencesStoring {
    func loadSelectedNodeID() -> String?
    func saveSelectedNodeID(_ id: String?)
    func loadLastRefreshOutcome() -> SubscriptionRefreshOutcome?
    func saveLastRefreshOutcome(_ outcome: SubscriptionRefreshOutcome?)
    func clear()
}

/// Persists only non-sensitive UI metadata (selected node ID and sanitized refresh status).
/// Subscription URLs, tokens, UUIDs, passwords, and raw sing-box configs remain strictly in Keychain.
struct UserDefaultsSubscriptionPreferencesStore: SubscriptionPreferencesStoring {
    private enum Keys {
        static let selectedNodeID = "NodeSpeed.subscription.selectedNodeID"
        static let lastRefreshOutcome = "NodeSpeed.subscription.lastRefreshOutcome"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadSelectedNodeID() -> String? {
        defaults.string(forKey: Keys.selectedNodeID)
    }

    func saveSelectedNodeID(_ id: String?) {
        if let id {
            defaults.set(id, forKey: Keys.selectedNodeID)
        } else {
            defaults.removeObject(forKey: Keys.selectedNodeID)
        }
    }

    func loadLastRefreshOutcome() -> SubscriptionRefreshOutcome? {
        guard let data = defaults.data(forKey: Keys.lastRefreshOutcome) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SubscriptionRefreshOutcome.self, from: data)
    }

    func saveLastRefreshOutcome(_ outcome: SubscriptionRefreshOutcome?) {
        guard let outcome else {
            defaults.removeObject(forKey: Keys.lastRefreshOutcome)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(outcome) {
            defaults.set(data, forKey: Keys.lastRefreshOutcome)
        }
    }

    func clear() {
        defaults.removeObject(forKey: Keys.selectedNodeID)
        defaults.removeObject(forKey: Keys.lastRefreshOutcome)
    }
}
