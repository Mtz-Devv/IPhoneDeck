import CryptoKit
import Foundation
import Security

/// Handles ephemeral ECDH P-256 key agreement, ECDSA server identity signing, and AES-256-GCM session encryption.
final class ServerCryptoHandshake: Sendable {
    static let hkdfInfo = Data("iPhoneDeck-v1-AES256GCM".utf8)

    private let ephemeralPrivateKey: P256.KeyAgreement.PrivateKey
    private let serverNonce: Data
    let serverHello: ServerHelloPayload

    init(identityKey: P256.Signing.PrivateKey) throws {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        var nonceBytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, nonceBytes.count, &nonceBytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for idx in nonceBytes.indices {
                nonceBytes[idx] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        let nonceData = Data(nonceBytes)
        let ephemeralDER = ephemeral.publicKey.derRepresentation
        let identityDER = identityKey.publicKey.derRepresentation

        var signedTranscript = Data()
        signedTranscript.append(ephemeralDER)
        signedTranscript.append(nonceData)
        let signature = try identityKey.signature(for: signedTranscript)

        self.ephemeralPrivateKey = ephemeral
        self.serverNonce = nonceData
        self.serverHello = ServerHelloPayload(
            ephemeralPublicKey: ephemeralDER.base64EncodedString(),
            identityPublicKey: identityDER.base64EncodedString(),
            serverNonce: nonceData.base64EncodedString(),
            signature: signature.derRepresentation.base64EncodedString()
        )
    }

    func complete(clientHello: ClientHelloPayload) throws -> SymmetricCipherSession {
        guard let clientPubDER = Data(base64Encoded: clientHello.ephemeralPublicKey),
              let clientNonce = Data(base64Encoded: clientHello.clientNonce),
              clientNonce.count >= 16, clientNonce.count <= 64 else {
            throw CryptoSessionError.invalidClientHello
        }

        let clientPublicKey = try P256.KeyAgreement.PublicKey(derRepresentation: clientPubDER)
        let sharedSecret = try ephemeralPrivateKey.sharedSecretFromKeyAgreement(with: clientPublicKey)

        var salt = Data()
        salt.append(serverNonce)
        salt.append(clientNonce)

        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: Self.hkdfInfo,
            outputByteCount: 32
        )
        return SymmetricCipherSession(key: symmetricKey)
    }

    static func fingerprintHex(ofIdentityKey identityKey: P256.Signing.PrivateKey) -> String {
        let digest = SHA256.hash(data: identityKey.publicKey.derRepresentation)
        return digest.prefix(8).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

struct SymmetricCipherSession: Sendable {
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
            throw CryptoSessionError.invalidCiphertext
        }

        let nonce = try AES.GCM.Nonce(data: ivData)
        let ciphertext = ctAndTag.prefix(ctAndTag.count - 16)
        let tag = ctAndTag.suffix(16)
        let sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(sealedBox, using: key)
    }
}

enum CryptoSessionError: Error {
    case invalidClientHello
    case invalidCiphertext
}
