import CryptoKit
import Foundation
import Security

enum ClientCryptoError: Error, Equatable {
    case malformedServerHello
    case invalidServerSignature
    case serverFingerprintMismatch(expected: String, actual: String)
    case invalidCiphertext
}

struct ClientHandshakeResult: Sendable {
    let clientHello: ClientHelloPayload
    let session: ClientCipherSession
    let serverFingerprint: String
}

/// iOS counterpart to macOS `ServerCryptoHandshake`:
/// 1. Verifies the Mac's ECDSA P-256 signature over `ephemeralPublicKeyDER || serverNonce`.
/// 2. Enforces TOFU server fingerprint pinning (blocks MITM attacks).
/// 3. Computes ephemeral ECDH P-256 shared secret and derives AES-256-GCM key via HKDF-SHA256.
enum ClientCryptoHandshake {
    static let hkdfInfo = Data("iPhoneDeck-v1-AES256GCM".utf8)

    static func respond(
        to serverHello: ServerHelloPayload,
        expectedFingerprint: String?
    ) throws -> ClientHandshakeResult {
        guard let serverEphemeralDER = Data(base64Encoded: serverHello.ephemeralPublicKey),
              let serverIdentityDER = Data(base64Encoded: serverHello.identityPublicKey),
              let serverNonce = Data(base64Encoded: serverHello.serverNonce),
              serverNonce.count >= 16,
              let signatureDER = Data(base64Encoded: serverHello.signature) else {
            throw ClientCryptoError.malformedServerHello
        }

        // 1. Verify Mac identity ECDSA P-256 signature
        let identityKey = try P256.Signing.PublicKey(derRepresentation: serverIdentityDER)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: signatureDER)

        var transcript = Data()
        transcript.append(serverEphemeralDER)
        transcript.append(serverNonce)

        guard identityKey.isValidSignature(signature, for: transcript) else {
            throw ClientCryptoError.invalidServerSignature
        }

        // 2. TOFU server fingerprint verification (constant-time)
        let fingerprint = fingerprintHex(forIdentityDER: serverIdentityDER)
        if let expectedFingerprint, !expectedFingerprint.isEmpty {
            guard constantTimeEquals(expectedFingerprint, fingerprint) else {
                throw ClientCryptoError.serverFingerprintMismatch(expected: expectedFingerprint, actual: fingerprint)
            }
        }

        // 3. Ephemeral ECDH P-256 + HKDF-SHA256
        let serverEphemeralPub = try P256.KeyAgreement.PublicKey(derRepresentation: serverEphemeralDER)
        let clientEphemeral = P256.KeyAgreement.PrivateKey()
        let sharedSecret = try clientEphemeral.sharedSecretFromKeyAgreement(with: serverEphemeralPub)

        var clientNonceBytes = [UInt8](repeating: 0, count: 16)
        let rngStatus = SecRandomCopyBytes(kSecRandomDefault, clientNonceBytes.count, &clientNonceBytes)
        if rngStatus != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for idx in clientNonceBytes.indices {
                clientNonceBytes[idx] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        let clientNonce = Data(clientNonceBytes)

        var salt = Data()
        salt.append(serverNonce)
        salt.append(clientNonce)

        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: hkdfInfo,
            outputByteCount: 32
        )

        let clientHello = ClientHelloPayload(
            ephemeralPublicKey: clientEphemeral.publicKey.derRepresentation.base64EncodedString(),
            clientNonce: clientNonce.base64EncodedString()
        )

        return ClientHandshakeResult(
            clientHello: clientHello,
            session: ClientCipherSession(key: symmetricKey),
            serverFingerprint: fingerprint
        )
    }

    static func fingerprintHex(forIdentityDER der: Data) -> String {
        let digest = SHA256.hash(data: der)
        return digest.prefix(8).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var diff = a.count ^ b.count
        let count = max(a.count, b.count)
        for i in 0..<count {
            let ba: UInt8 = i < a.count ? a[i] : 0
            let bb: UInt8 = i < b.count ? b[i] : 0
            diff |= Int(ba ^ bb)
        }
        return diff == 0
    }
}

struct ClientCipherSession: Sendable {
    private let key: SymmetricKey

    init(key: SymmetricKey) {
        self.key = key
    }

    func seal(_ plaintext: Data) throws -> EncryptedEnvelopePayload {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var combined = Data(sealed.ciphertext)
        combined.append(sealed.tag)
        return EncryptedEnvelopePayload(
            iv: Data(nonce).base64EncodedString(),
            ct: combined.base64EncodedString()
        )
    }

    func open(_ payload: EncryptedEnvelopePayload) throws -> Data {
        guard let ivData = Data(base64Encoded: payload.iv),
              ivData.count == 12,
              let ctAndTag = Data(base64Encoded: payload.ct),
              ctAndTag.count >= 16 else {
            throw ClientCryptoError.invalidCiphertext
        }
        let nonce = try AES.GCM.Nonce(data: ivData)
        let ciphertext = ctAndTag.prefix(ctAndTag.count - 16)
        let tag = ctAndTag.suffix(16)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: key)
    }
}
