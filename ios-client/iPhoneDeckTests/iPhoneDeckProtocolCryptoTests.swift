import CryptoKit
import XCTest
@testable import iPhoneDeck

final class iPhoneDeckProtocolCryptoTests: XCTestCase {
    func testClientCryptoHandshakeRoundTripAndTOFU() throws {
        // Simulate macOS ServerCryptoHandshake
        let serverIdentity = P256.Signing.PrivateKey()
        let serverEphemeral = P256.KeyAgreement.PrivateKey()
        let serverNonce = Data((0..<16).map { UInt8($0 + 1) })

        var transcript = Data()
        transcript.append(serverEphemeral.publicKey.derRepresentation)
        transcript.append(serverNonce)
        let signature = try serverIdentity.signature(for: transcript)

        let serverHello = ServerHelloPayload(
            ephemeralPublicKey: serverEphemeral.publicKey.derRepresentation.base64EncodedString(),
            identityPublicKey: serverIdentity.publicKey.derRepresentation.base64EncodedString(),
            serverNonce: serverNonce.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )

        // 1. Initial TOFU handshake (no pinned fingerprint yet)
        let result = try ClientCryptoHandshake.respond(to: serverHello, expectedFingerprint: nil)
        let expectedFP = ClientCryptoHandshake.fingerprintHex(forIdentityDER: serverIdentity.publicKey.derRepresentation)
        XCTAssertEqual(result.serverFingerprint, expectedFP)

        // 2. Subsequent handshake with pinned fingerprint succeeds
        let pinnedResult = try ClientCryptoHandshake.respond(to: serverHello, expectedFingerprint: expectedFP)
        XCTAssertEqual(pinnedResult.serverFingerprint, expectedFP)

        // 3. Simulated MITM with a different server identity MUST fail with serverFingerprintMismatch
        let attackerIdentity = P256.Signing.PrivateKey()
        let attackerSig = try attackerIdentity.signature(for: transcript)
        let mitmHello = ServerHelloPayload(
            ephemeralPublicKey: serverHello.ephemeralPublicKey,
            identityPublicKey: attackerIdentity.publicKey.derRepresentation.base64EncodedString(),
            serverNonce: serverHello.serverNonce,
            signature: attackerSig.derRepresentation.base64EncodedString()
        )
        XCTAssertThrowsError(try ClientCryptoHandshake.respond(to: mitmHello, expectedFingerprint: expectedFP)) { error in
            guard case ClientCryptoError.serverFingerprintMismatch = error else {
                XCTFail("Expected serverFingerprintMismatch, got \(error)")
                return
            }
        }

        // 4. Server derives identical AES-256-GCM key & decrypts client frame
        let clientPubDER = try XCTUnwrap(Data(base64Encoded: result.clientHello.ephemeralPublicKey))
        let clientNonce = try XCTUnwrap(Data(base64Encoded: result.clientHello.clientNonce))
        let clientPub = try P256.KeyAgreement.PublicKey(derRepresentation: clientPubDER)
        let serverShared = try serverEphemeral.sharedSecretFromKeyAgreement(with: clientPub)

        var salt = Data()
        salt.append(serverNonce)
        salt.append(clientNonce)
        let serverKey = serverShared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: ClientCryptoHandshake.hkdfInfo,
            outputByteCount: 32
        )
        let serverSession = ClientCipherSession(key: serverKey)

        let plaintext = Data("{\"type\":\"AUTH_REQUEST\",\"timestamp\":1733640000000,\"payload\":{\"pin\":\"123456\",\"deviceName\":\"iPhone 15 Pro\"}}".utf8)
        let encrypted = try result.session.seal(plaintext)
        let decrypted = try serverSession.open(encrypted)
        XCTAssertEqual(decrypted, plaintext)
    }

    func testProtocolEnvelopeJSONContract() throws {
        let auth = AuthRequestPayload(pin: "482915", token: nil, deviceName: "iPhone 15 Pro")
        let env = WireEnvelope(type: .authRequest, payload: auth, timestamp: 1733640000000)
        let encoded = try JSONEncoder().encode(env)
        let decoded = try JSONDecoder().decode(WireEnvelope<AuthRequestPayload>.self, from: encoded)
        XCTAssertEqual(decoded.type, .authRequest)
        XCTAssertEqual(decoded.payload.pin, "482915")
        XCTAssertEqual(decoded.payload.deviceName, "iPhone 15 Pro")
    }
}
