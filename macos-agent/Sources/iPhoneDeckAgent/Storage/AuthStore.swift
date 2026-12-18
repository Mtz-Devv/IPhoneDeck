import CryptoKit
import Foundation
import Security

struct PairedDevice: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let token: String
    let deviceName: String
    let pairedAt: Date
}

private struct PersistedAuthData: Codable {
    var devices: [PairedDevice]
    var serverIdentityPrivateKeyBase64: String?
}

actor AuthStore {
    static let pinDigitsCount = 6
    static let defaultPinTTL: TimeInterval = 5 * 60 // 5 minutes
    static let maxFailedAttempts = 5
    static let defaultLockoutDuration: TimeInterval = 60 // 60 seconds

    private let fileURL: URL?
    private let useKeychain: Bool
    private let keychainService: String
    private let keychainAccount = "paired_devices_v1"
    private let pinTTL: TimeInterval
    private let lockoutDuration: TimeInterval

    private(set) var currentPIN: String
    private(set) var pinExpiresAt: Date
    private(set) var pairedDevices: [PairedDevice] = []
    private(set) var failedPinAttempts: Int = 0
    private(set) var lockoutUntil: Date?
    private let serverIdentityKey: P256.Signing.PrivateKey

    init(
        storageDirectory: URL? = nil,
        useKeychain: Bool = true,
        keychainService: String = "dev.iphonedeck.macos-agent",
        pinTTL: TimeInterval = AuthStore.defaultPinTTL,
        lockoutDuration: TimeInterval = AuthStore.defaultLockoutDuration
    ) {
        self.useKeychain = useKeychain
        self.keychainService = keychainService
        self.pinTTL = pinTTL
        self.lockoutDuration = lockoutDuration

        let dir: URL
        if let storageDirectory {
            dir = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = appSupport.appendingPathComponent("iPhoneDeck", isDirectory: true)
        }
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let fallbackFileURL = dir.appendingPathComponent("auth.json")
        self.fileURL = fallbackFileURL

        let now = Date()
        self.currentPIN = Self.generateRandomPIN()
        self.pinExpiresAt = now.addingTimeInterval(pinTTL)

        let loaded = Self.loadPersistedAuth(
            useKeychain: useKeychain,
            service: keychainService,
            account: keychainAccount,
            fallbackFileURL: fallbackFileURL
        )
        self.pairedDevices = loaded.devices

        if let b64 = loaded.serverIdentityPrivateKeyBase64,
           let raw = Data(base64Encoded: b64),
           let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            self.serverIdentityKey = key
        } else {
            let newKey = P256.Signing.PrivateKey()
            self.serverIdentityKey = newKey
            Self.savePersistedAuth(
                PersistedAuthData(
                    devices: loaded.devices,
                    serverIdentityPrivateKeyBase64: newKey.rawRepresentation.base64EncodedString()
                ),
                useKeychain: useKeychain,
                service: keychainService,
                account: keychainAccount,
                fallbackFileURL: fallbackFileURL
            )
        }
    }

    nonisolated func getServerIdentityPrivateKey() -> P256.Signing.PrivateKey {
        serverIdentityKey
    }

    func regeneratePIN(now: Date = Date()) -> String {
        currentPIN = Self.generateRandomPIN()
        pinExpiresAt = now.addingTimeInterval(pinTTL)
        return currentPIN
    }

    func getPIN(refreshIfExpired: Bool = false, now: Date = Date()) -> String {
        if refreshIfExpired && now >= pinExpiresAt {
            return regeneratePIN(now: now)
        }
        return currentPIN
    }

    func getPINExpiresAt() -> Date {
        pinExpiresAt
    }

    func isPINExpired(now: Date = Date()) -> Bool {
        now >= pinExpiresAt
    }

    func remainingLockoutSeconds(now: Date = Date()) -> Int {
        guard let lockoutUntil, lockoutUntil > now else { return 0 }
        return max(1, Int(ceil(lockoutUntil.timeIntervalSince(now))))
    }

    func getPairedDevices() -> [PairedDevice] {
        pairedDevices
    }

    func revokeAllDevices() {
        pairedDevices.removeAll()
        persist()
    }

    func revokeDevice(id: String) {
        pairedDevices.removeAll { $0.id == id }
        persist()
    }

    enum AuthOutcome: Sendable, Equatable {
        case success(token: String, deviceName: String)
        case failure(reason: String, shouldDisconnect: Bool)
    }

    func authenticate(request: AuthRequestPayload, now: Date = Date()) -> AuthOutcome {
        let sanitizedName = Self.sanitizeDeviceName(request.deviceName)

        // 1. Validate persistent token for silent reconnection (constant-time check)
        if let token = request.token, !token.isEmpty {
            var matchedDevice: PairedDevice?
            for device in pairedDevices {
                if Self.constantTimeEquals(device.token, token) {
                    matchedDevice = device
                }
            }
            if let existing = matchedDevice {
                let effectiveName = sanitizedName.isEmpty ? existing.deviceName : sanitizedName
                return .success(token: existing.token, deviceName: effectiveName)
            }
            return .failure(
                reason: "Token inválido o revocado. Ingresa el PIN de 6 dígitos.",
                shouldDisconnect: false
            )
        }

        // 2. Enforce brute-force lockout before checking PIN
        let lockoutSec = remainingLockoutSeconds(now: now)
        if lockoutSec > 0 {
            return .failure(
                reason: "Demasiados intentos fallidos. Espera \(lockoutSec)s e inténtalo de nuevo.",
                shouldDisconnect: true
            )
        }

        // 3. Validate 6-digit pairing PIN
        if let rawPin = request.pin?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPin.isEmpty {
            if now >= pinExpiresAt {
                _ = regeneratePIN(now: now)
                return .failure(
                    reason: "El PIN expiró. Abre el icono de iPhoneDeck en tu Mac para ver el nuevo PIN.",
                    shouldDisconnect: false
                )
            }

            guard Self.constantTimeEquals(rawPin, currentPIN) else {
                failedPinAttempts += 1
                if failedPinAttempts >= Self.maxFailedAttempts {
                    lockoutUntil = now.addingTimeInterval(lockoutDuration)
                    failedPinAttempts = 0
                    _ = regeneratePIN(now: now)
                    return .failure(
                        reason: "Demasiados intentos fallidos. Bloqueado por \(Int(lockoutDuration))s y PIN rotado.",
                        shouldDisconnect: true
                    )
                }
                let remaining = Self.maxFailedAttempts - failedPinAttempts
                return .failure(
                    reason: "PIN incorrecto (\(remaining) intento(s) restante(s)).",
                    shouldDisconnect: false
                )
            }

            failedPinAttempts = 0
            lockoutUntil = nil

            let newToken = Self.generateSecureToken()
            let device = PairedDevice(
                id: UUID().uuidString,
                token: newToken,
                deviceName: sanitizedName.isEmpty ? "iPhone" : sanitizedName,
                pairedAt: now
            )
            pairedDevices.append(device)
            if pairedDevices.count > 10 {
                pairedDevices.removeFirst(pairedDevices.count - 10)
            }
            persist()
            _ = regeneratePIN(now: now)
            return .success(token: newToken, deviceName: device.deviceName)
        }

        return .failure(
            reason: "Se requiere un PIN de 6 dígitos o un token válido.",
            shouldDisconnect: false
        )
    }

    // MARK: - Keychain & Secure File Persistence

    private func persist() {
        let payload = PersistedAuthData(
            devices: pairedDevices,
            serverIdentityPrivateKeyBase64: serverIdentityKey.rawRepresentation.base64EncodedString()
        )
        Self.savePersistedAuth(
            payload,
            useKeychain: useKeychain,
            service: keychainService,
            account: keychainAccount,
            fallbackFileURL: fileURL
        )
    }

    private static func savePersistedAuth(
        _ payload: PersistedAuthData,
        useKeychain: Bool,
        service: String,
        account: String,
        fallbackFileURL: URL?
    ) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }

        if useKeychain && saveToKeychain(data: data, service: service, account: account) {
            if let fallbackFileURL, FileManager.default.fileExists(atPath: fallbackFileURL.path) {
                try? FileManager.default.removeItem(at: fallbackFileURL)
            }
            return
        }

        guard let fallbackFileURL else { return }
        writeSecureFile(data: data, to: fallbackFileURL)
    }

    private static func loadPersistedAuth(
        useKeychain: Bool,
        service: String,
        account: String,
        fallbackFileURL: URL?
    ) -> PersistedAuthData {
        if useKeychain,
           let keychainData = readFromKeychain(service: service, account: account),
           let decoded = try? JSONDecoder().decode(PersistedAuthData.self, from: keychainData) {
            return decoded
        }

        if let fallbackFileURL,
           let fileData = try? Data(contentsOf: fallbackFileURL),
           let decoded = try? JSONDecoder().decode(PersistedAuthData.self, from: fileData) {
            if useKeychain && saveToKeychain(data: fileData, service: service, account: account) {
                try? FileManager.default.removeItem(at: fallbackFileURL)
            }
            return decoded
        }

        return PersistedAuthData(devices: [], serverIdentityPrivateKeyBase64: nil)
    }

    private static func saveToKeychain(data: Data, service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return addStatus == errSecSuccess
        }

        return false
    }

    private static func readFromKeychain(service: String, account: String) -> Data? {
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

    private static func writeSecureFile(data: Data, to targetURL: URL) {
        let tempURL = targetURL.deletingLastPathComponent().appendingPathComponent(".auth.\(UUID().uuidString).tmp")
        let created = FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else { return }
        do {
            _ = try FileManager.default.replaceItemAt(targetURL, withItemAt: tempURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            fputs("[AuthStore] Failed to persist secure auth file: \(error)\n", stderr)
        }
    }

    // MARK: - Cryptographic Helpers

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var diff = a.count ^ b.count
        let maxCount = max(a.count, b.count)
        for i in 0..<maxCount {
            let byteA: UInt8 = i < a.count ? a[i] : 0
            let byteB: UInt8 = i < b.count ? b[i] : 0
            diff |= Int(byteA ^ byteB)
        }
        return diff == 0
    }

    static func generateRandomPIN() -> String {
        let range: UInt32 = 1_000_000
        let limit: UInt32 = UInt32.max - (UInt32.max % range)
        while true {
            var candidate: UInt32 = 0
            let status = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &candidate)
            if status == errSecSuccess {
                if candidate < limit {
                    return String(format: "%06d", candidate % range)
                }
            } else {
                var gen = SystemRandomNumberGenerator()
                let value = UInt32.random(in: 0..<range, using: &gen)
                return String(format: "%06d", value)
            }
        }
    }

    static func generateSecureToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var gen = SystemRandomNumberGenerator()
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255, using: &gen)
            }
        }
        return "id_" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitizeDeviceName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(48))
    }
}
