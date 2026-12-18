import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import iPhoneDeckAgent

@Suite("iPhoneDeck Agent — Protocol, Auth & E2EE Crypto")
struct iPhoneDeckAgentTests {
    @Test("PIN is 6 digits, expires after TTL, and locks out after 5 failed attempts")
    func pinExpirationAndBruteForceLockout() async {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("iphonedeck-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AuthStore(storageDirectory: tempDir, useKeychain: false, pinTTL: 300, lockoutDuration: 60)
        let pin = await store.getPIN()
        #expect(pin.count == 6)
        #expect(pin.allSatisfy { $0.isNumber })

        // 4 failed attempts do not lock out yet
        let now = Date()
        for _ in 1...4 {
            let outcome = await store.authenticate(
                request: AuthRequestPayload(pin: "000000" == pin ? "999999" : "000000", token: nil, deviceName: "iPhone 15 Pro"),
                now: now
            )
            guard case .failure(_, let shouldDisconnect) = outcome else {
                Issue.record("Expected failure on wrong PIN")
                return
            }
            #expect(shouldDisconnect == false)
        }

        // 5th failed attempt triggers 60s lockout + PIN rotation
        let fifth = await store.authenticate(
            request: AuthRequestPayload(pin: "000000" == pin ? "999999" : "000000", token: nil, deviceName: "iPhone 15 Pro"),
            now: now
        )
        guard case .failure(_, let disconnect) = fifth else {
            Issue.record("Expected lockout failure on 5th attempt")
            return
        }
        #expect(disconnect == true)
        #expect(await store.remainingLockoutSeconds(now: now) > 0)

        // After lockout elapses, valid PIN issues an `id_` token and supports silent reconnect
        let afterLockout = now.addingTimeInterval(65)
        let freshPin = await store.getPIN(refreshIfExpired: true, now: afterLockout)
        let authOK = await store.authenticate(
            request: AuthRequestPayload(pin: freshPin, token: nil, deviceName: "iPhone 15 Pro"),
            now: afterLockout
        )
        guard case .success(let token, let name) = authOK else {
            Issue.record("Expected valid PIN auth after lockout")
            return
        }
        #expect(token.hasPrefix("id_"))
        #expect(name == "iPhone 15 Pro")

        let silentReconnect = await store.authenticate(
            request: AuthRequestPayload(pin: nil, token: token, deviceName: "iPhone 15 Pro"),
            now: afterLockout.addingTimeInterval(120)
        )
        guard case .success(let reconnToken, _) = silentReconnect else {
            Issue.record("Expected silent token reconnection to succeed")
            return
        }
        #expect(reconnToken == token)

        // Expired PIN fails cleanly
        let expiredTime = afterLockout.addingTimeInterval(400)
        let currentPinBeforeExpiry = await store.getPIN(refreshIfExpired: false, now: afterLockout)
        let expiredAttempt = await store.authenticate(
            request: AuthRequestPayload(pin: currentPinBeforeExpiry, token: nil, deviceName: "iPhone 15 Pro"),
            now: expiredTime
        )
        guard case .failure(let reason, _) = expiredAttempt else {
            Issue.record("Expected expired PIN failure")
            return
        }
        #expect(reason.contains("expiró"))
    }

    @Test("ECDH P-256 + ECDSA signature + HKDF-SHA256 + AES-256-GCM round-trip & tamper rejection")
    func e2eeHandshakeAndEncryptionRoundTrip() throws {
        let serverIdentity = P256.Signing.PrivateKey()
        let serverHandshake = try ServerCryptoHandshake(identityKey: serverIdentity)
        let hello = serverHandshake.serverHello

        // Simulate iPhone client verifying ECDSA signature over ephemeralPublicKeyDER || serverNonce
        let serverEphemeralDER = try #require(Data(base64Encoded: hello.ephemeralPublicKey))
        let serverIdentityDER = try #require(Data(base64Encoded: hello.identityPublicKey))
        let serverNonce = try #require(Data(base64Encoded: hello.serverNonce))
        let signatureDER = try #require(Data(base64Encoded: hello.signature))

        let serverIdentityPub = try P256.Signing.PublicKey(derRepresentation: serverIdentityDER)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: signatureDER)
        var transcript = Data()
        transcript.append(serverEphemeralDER)
        transcript.append(serverNonce)
        #expect(serverIdentityPub.isValidSignature(signature, for: transcript))

        // Client ephemeral key + nonce
        let clientEphemeral = P256.KeyAgreement.PrivateKey()
        let clientNonce = Data((0..<16).map { UInt8($0 + 7) })
        let clientHello = ClientHelloPayload(
            ephemeralPublicKey: clientEphemeral.publicKey.derRepresentation.base64EncodedString(),
            clientNonce: clientNonce.base64EncodedString()
        )

        // Both derive identical AES-256-GCM session keys
        let serverCipher = try serverHandshake.complete(clientHello: clientHello)
        let serverEphemeralPub = try P256.KeyAgreement.PublicKey(derRepresentation: serverEphemeralDER)
        let clientShared = try clientEphemeral.sharedSecretFromKeyAgreement(with: serverEphemeralPub)
        var salt = Data()
        salt.append(serverNonce)
        salt.append(clientNonce)
        let clientKey = clientShared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: ServerCryptoHandshake.hkdfInfo,
            outputByteCount: 32
        )
        let clientCipher = SymmetricCipherSession(key: clientKey)

        // Bidirectional round-trip
        let original = Data("{\"type\":\"PING\",\"timestamp\":1733640000000,\"payload\":{}}".utf8)
        let sealedByServer = try serverCipher.seal(original)
        let openedByClient = try clientCipher.open(sealedByServer)
        #expect(openedByClient == original)

        // Tampered ciphertext MUST throw
        var tamperedBytes = try #require(Data(base64Encoded: sealedByServer.ct))
        tamperedBytes[0] ^= 0xFF
        let tamperedPayload = EncryptedEnvelopePayload(iv: sealedByServer.iv, ct: tamperedBytes.base64EncodedString())
        #expect(throws: (any Error).self) {
            _ = try clientCipher.open(tamperedPayload)
        }
    }

    @Test("Protocol envelopes encode/decode cleanly and SF Symbols omit Base64")
    @MainActor
    func protocolAndDeckConfigInvariants() throws {
        let metrics = SystemMetricsPayload(
            cpuPercent: 24.5,
            ramUsedGb: 12.25,
            ramTotalGb: 32.0,
            tempCelsius: 48.0,
            outputVolume: 62,
            isMicMuted: true,
            batteryPercent: 88,
            isCharging: true,
            netRxKBps: 512.4,
            netTxKBps: 64.2
        )
        let envelope = WireEnvelope(type: .systemMetrics, payload: metrics, timestamp: 1733640000000)
        let encoded = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(WireEnvelope<SystemMetricsPayload>.self, from: encoded)
        #expect(decoded.type == .systemMetrics)
        #expect(decoded.payload == metrics)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("iphonedeck-cfg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DeckConfigStore(storageDirectory: tempDir)
        let loaded = store.load()
        #expect(!loaded.pages.isEmpty)
        for page in loaded.pages {
            for btn in page.buttons where btn.iconType == .sfSymbol {
                #expect(btn.iconBase64 == nil)
                #expect(btn.iconName != nil)
            }
        }
    }

    @Test("Color hex parser round-trips 6-digit hex strings")
    func colorHexRoundTrip() {
        let color = Color(hex: "#0A84FF")
        #expect(color.toHex() == "#0A84FF")
    }
}
