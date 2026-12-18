import CryptoKit
import Foundation
import Security

/// Stores persistent iPhoneDeck pairing credentials (auth token, TOFU server ECDSA fingerprint,
/// and client ECDSA identity key) inside the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
final class KeychainStore: Sendable {
    private let service: String
    private let defaultsSuiteName: String?

    private enum Account {
        static let authToken = "auth_token_v1"
        static let serverFingerprint = "server_fingerprint_v1"
        static let clientIdentityKey = "client_identity_p256_v1"
    }

    private enum DefaultsKey {
        static let lastHost = "iphonedeck.lastHost"
        static let lastPort = "iphonedeck.lastPort"
        static let lastServiceName = "iphonedeck.lastServiceName"
        static let nightModeAutoSchedule = "iphonedeck.nightModeAutoSchedule"
    }

    init(service: String = "dev.iphonedeck.ios-client", defaultsSuiteName: String? = nil) {
        self.service = service
        self.defaultsSuiteName = defaultsSuiteName
    }

    private var defaults: UserDefaults {
        if let defaultsSuiteName, let suite = UserDefaults(suiteName: defaultsSuiteName) {
            return suite
        }
        return .standard
    }

    // MARK: - Persistent Auth Token

    var authToken: String? {
        get { readString(account: Account.authToken) }
        set {
            if let newValue, !newValue.isEmpty {
                saveString(newValue, account: Account.authToken)
            } else {
                deleteItem(account: Account.authToken)
            }
        }
    }

    // MARK: - TOFU Pinned Server ECDSA Fingerprint

    var pinnedServerFingerprint: String? {
        get { readString(account: Account.serverFingerprint) }
        set {
            if let newValue, !newValue.isEmpty {
                saveString(newValue, account: Account.serverFingerprint)
            } else {
                deleteItem(account: Account.serverFingerprint)
            }
        }
    }

    // MARK: - Persistent Client Identity Key (P-256) in Keychain

    func getOrCreateClientIdentityKey() -> P256.Signing.PrivateKey {
        if let raw = readData(account: Account.clientIdentityKey),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            return key
        }
        let fresh = P256.Signing.PrivateKey()
        saveData(fresh.rawRepresentation, account: Account.clientIdentityKey)
        return fresh
    }

    // MARK: - Last Endpoint & Preferences

    var lastHost: String? {
        get { defaults.string(forKey: DefaultsKey.lastHost) }
        set { defaults.set(newValue, forKey: DefaultsKey.lastHost) }
    }

    var lastPort: UInt16 {
        get {
            let stored = defaults.integer(forKey: DefaultsKey.lastPort)
            return stored > 0 ? UInt16(clamping: stored) : 8766
        }
        set { defaults.set(Int(newValue), forKey: DefaultsKey.lastPort) }
    }

    var lastServiceName: String? {
        get { defaults.string(forKey: DefaultsKey.lastServiceName) }
        set { defaults.set(newValue, forKey: DefaultsKey.lastServiceName) }
    }

    var autoNightScheduleEnabled: Bool {
        get { defaults.bool(forKey: DefaultsKey.nightModeAutoSchedule) }
        set { defaults.set(newValue, forKey: DefaultsKey.nightModeAutoSchedule) }
    }

    func clearPairing() {
        authToken = nil
        pinnedServerFingerprint = nil
    }

    // MARK: - Keychain Primitives

    private func saveString(_ value: String, account: String) {
        saveData(Data(value.utf8), account: account)
    }

    private func readString(account: String) -> String? {
        guard let data = readData(account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func saveData(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private func readData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func deleteItem(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
