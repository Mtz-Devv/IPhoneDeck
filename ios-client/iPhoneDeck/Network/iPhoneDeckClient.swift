import Foundation
import Network
import UIKit

enum ConnectionStatus: Equatable, Sendable {
    case disconnected
    case searching
    case connecting
    case awaitingPin(serverName: String, errorMessage: String?)
    case connected(serverName: String)
    case securityError(message: String)
}

struct ClientSnapshotUpdate: Sendable {
    var status: ConnectionStatus?
    var deckConfig: DeckConfigPayload?
    var metrics: SystemMetricsPayload?
    var mediaState: MediaStatePayload?
    var addedNotification: MacNotificationPayload?
    var dismissedNotificationId: String?
    var actionAck: ActionAckPayload?
}

/// Encrypted WebSocket client powered natively by `Network.framework` (`NWConnection` + `NWProtocolWebSocket`).
/// Connects directly to Bonjour `NWEndpoint.service` or manual `host:port`, performs ECDH P-256 + ECDSA TOFU
/// handshake, and wraps all application traffic in AES-256-GCM.
final class iPhoneDeckClient: @unchecked Sendable {
    private static let heartbeatInterval: TimeInterval = 5.0
    private static let staleConnectionTimeout: TimeInterval = 15.0
    private static let backoffSchedule: [TimeInterval] = [1, 2, 4, 8, 10]

    private let queue = DispatchQueue(label: "dev.iphonedeck.ws.client", qos: .userInitiated)
    private let keychain: KeychainStore
    private let deviceDisplayName: String
    private let onUpdate: @Sendable (ClientSnapshotUpdate) -> Void

    private var connection: NWConnection?
    private var currentEndpoint: NWEndpoint?
    private var currentTargetLabel: String = "Mac"
    private var cipherSession: ClientCipherSession?
    private var pendingServerFingerprint: String?
    private var isAuthenticated = false
    private var isManuallyStopped = false
    private var lastInboundAt = Date()
    private var reconnectAttempt = 0

    private var heartbeatTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?

    private var cachedArtworkId: String?
    private var cachedArtworkBase64: String?

    init(
        keychain: KeychainStore,
        deviceDisplayName: String,
        onUpdate: @escaping @Sendable (ClientSnapshotUpdate) -> Void
    ) {
        self.keychain = keychain
        self.deviceDisplayName = deviceDisplayName
        self.onUpdate = onUpdate
    }

    func connect(to server: DiscoveredMacServer) {
        queue.async { [weak self] in
            guard let self else { return }
            self.keychain.lastServiceName = server.serviceName
            self.startConnection(to: server.endpoint, label: server.hostDisplayName)
        }
    }

    func connectManual(host: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.keychain.lastHost = trimmed
            self.keychain.lastPort = port
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(trimmed), port: nwPort)
            self.startConnection(to: endpoint, label: "\(trimmed):\(port)")
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isManuallyStopped = true
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            self.onUpdate(ClientSnapshotUpdate(status: .disconnected))
        }
    }

    func submitPIN(_ pin: String) {
        let cleaned = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 6 else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let req = AuthRequestPayload(pin: cleaned, token: nil, deviceName: self.deviceDisplayName)
            self.sendEncrypted(type: .authRequest, payload: req)
        }
    }

    func executeAction(buttonId: String) {
        queue.async { [weak self] in
            guard let self, self.isAuthenticated else { return }
            self.sendEncrypted(type: .executeAction, payload: ExecuteActionPayload(buttonId: buttonId))
        }
    }

    func sendMediaCommand(_ command: MediaCommandType) {
        queue.async { [weak self] in
            guard let self, self.isAuthenticated else { return }
            self.sendEncrypted(type: .mediaCommand, payload: MediaCommandPayload(command: command))
        }
    }

    func dismissNotification(id: String) {
        queue.async { [weak self] in
            guard let self, self.isAuthenticated else { return }
            self.sendEncrypted(type: .dismissNotification, payload: DismissNotificationPayload(notificationId: id))
        }
    }

    func resetTrustAndReconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.keychain.clearPairing()
            if let endpoint = self.currentEndpoint {
                self.startConnection(to: endpoint, label: self.currentTargetLabel)
            } else {
                self.onUpdate(ClientSnapshotUpdate(status: .searching))
            }
        }
    }

    // MARK: - Internal Connection Lifecycle

    private func startConnection(to endpoint: NWEndpoint, label: String) {
        isManuallyStopped = false
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        teardownConnection()

        currentEndpoint = endpoint
        currentTargetLabel = label
        onUpdate(ClientSnapshotUpdate(status: .connecting))

        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 256 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        let conn = NWConnection(to: endpoint, using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self, self.connection === conn else { return }
            switch state {
            case .ready:
                self.lastInboundAt = Date()
                self.reconnectAttempt = 0
                self.receiveNextFrame(on: conn)
                self.startHeartbeatTimer()
            case .failed, .cancelled:
                self.handleConnectionDropped(expectedConnection: conn)
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func teardownConnection() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        cipherSession = nil
        pendingServerFingerprint = nil
        isAuthenticated = false
    }

    private func handleConnectionDropped(expectedConnection: NWConnection) {
        guard connection === expectedConnection else { return }
        teardownConnection()
        guard !isManuallyStopped else { return }
        onUpdate(ClientSnapshotUpdate(status: .connecting))
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !isManuallyStopped, let endpoint = currentEndpoint else { return }
        reconnectWorkItem?.cancel()
        let idx = min(reconnectAttempt, Self.backoffSchedule.count - 1)
        let delay = Self.backoffSchedule[idx]
        reconnectAttempt += 1

        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isManuallyStopped else { return }
            self.startConnection(to: endpoint, label: self.currentTargetLabel)
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func startHeartbeatTimer() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.heartbeatInterval, repeating: Self.heartbeatInterval)
        timer.setEventHandler { [weak self] in
            guard let self, let conn = self.connection else { return }
            if Date().timeIntervalSince(self.lastInboundAt) > Self.staleConnectionTimeout {
                self.handleConnectionDropped(expectedConnection: conn)
                return
            }
            if self.cipherSession != nil {
                self.sendEncrypted(type: .ping, payload: EmptyPayload())
            }
        }
        timer.resume()
        heartbeatTimer = timer
    }

    // MARK: - Frame Receive & Cryptographic Handling

    private func receiveNextFrame(on conn: NWConnection) {
        conn.receiveMessage { [weak self] content, context, isComplete, error in
            guard let self, self.connection === conn else { return }
            if error != nil {
                self.handleConnectionDropped(expectedConnection: conn)
                return
            }

            if let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch wsMeta.opcode {
                case .close:
                    self.handleConnectionDropped(expectedConnection: conn)
                    return
                case .text, .binary:
                    if let data = content, !data.isEmpty {
                        self.lastInboundAt = Date()
                        self.handleOuterFrame(data)
                    }
                case .ping, .pong:
                    self.lastInboundAt = Date()
                default:
                    break
                }
            } else if let data = content, !data.isEmpty {
                self.lastInboundAt = Date()
                self.handleOuterFrame(data)
            }

            if isComplete || error == nil {
                self.receiveNextFrame(on: conn)
            }
        }
    }

    private func handleOuterFrame(_ data: Data) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(InboundHeader.self, from: data) else { return }

        switch header.type {
        case .serverHello:
            guard let env = try? decoder.decode(WireEnvelope<ServerHelloPayload>.self, from: data) else { return }
            do {
                let result = try ClientCryptoHandshake.respond(
                    to: env.payload,
                    expectedFingerprint: keychain.pinnedServerFingerprint
                )
                self.cipherSession = result.session
                self.pendingServerFingerprint = result.serverFingerprint
                sendCleartext(type: .clientHello, payload: result.clientHello)

                if let savedToken = keychain.authToken, !savedToken.isEmpty {
                    let req = AuthRequestPayload(pin: nil, token: savedToken, deviceName: deviceDisplayName)
                    sendEncrypted(type: .authRequest, payload: req)
                } else {
                    onUpdate(ClientSnapshotUpdate(status: .awaitingPin(serverName: currentTargetLabel, errorMessage: nil)))
                }
            } catch ClientCryptoError.serverFingerprintMismatch(let expected, let actual) {
                isManuallyStopped = true
                teardownConnection()
                onUpdate(ClientSnapshotUpdate(status: .securityError(
                    message: "Huella ECDSA de la Mac cambió (esperada \(expected), recibida \(actual)). Posible MITM o reinstalación del agente."
                )))
            } catch {
                isManuallyStopped = true
                teardownConnection()
                onUpdate(ClientSnapshotUpdate(status: .securityError(
                    message: "Fallo al verificar la firma criptográfica del servidor Mac."
                )))
            }

        case .encrypted:
            guard let cipher = cipherSession,
                  let outer = try? decoder.decode(WireEnvelope<EncryptedEnvelopePayload>.self, from: data),
                  let innerData = try? cipher.open(outer.payload) else {
                if let conn = connection {
                    handleConnectionDropped(expectedConnection: conn)
                }
                return
            }
            handleInnerMessage(innerData)

        default:
            break
        }
    }

    private func handleInnerMessage(_ data: Data) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(InboundHeader.self, from: data) else { return }

        switch header.type {
        case .pong:
            break

        case .authResult:
            guard let env = try? decoder.decode(WireEnvelope<AuthResultPayload>.self, from: data) else { return }
            let res = env.payload
            if res.success {
                isAuthenticated = true
                if let token = res.token, !token.isEmpty {
                    keychain.authToken = token
                }
                if let fp = pendingServerFingerprint {
                    keychain.pinnedServerFingerprint = fp
                }
                currentTargetLabel = res.serverName
                onUpdate(ClientSnapshotUpdate(status: .connected(serverName: res.serverName)))
            } else {
                isAuthenticated = false
                keychain.authToken = nil
                onUpdate(ClientSnapshotUpdate(status: .awaitingPin(
                    serverName: res.serverName,
                    errorMessage: res.reason ?? "PIN incorrecto"
                )))
            }

        case .deckConfig:
            if let env = try? decoder.decode(WireEnvelope<DeckConfigPayload>.self, from: data) {
                onUpdate(ClientSnapshotUpdate(deckConfig: env.payload))
            }

        case .systemMetrics:
            if let env = try? decoder.decode(WireEnvelope<SystemMetricsPayload>.self, from: data) {
                onUpdate(ClientSnapshotUpdate(metrics: env.payload))
            }

        case .mediaState:
            if let env = try? decoder.decode(WireEnvelope<MediaStatePayload>.self, from: data) {
                var media = env.payload
                if let art = media.artworkBase64, !art.isEmpty {
                    cachedArtworkId = media.artworkId
                    cachedArtworkBase64 = art
                } else if let artId = media.artworkId, artId == cachedArtworkId, let cached = cachedArtworkBase64 {
                    media = media.withArtwork(cached)
                } else if media.artworkId == nil {
                    cachedArtworkId = nil
                    cachedArtworkBase64 = nil
                }
                onUpdate(ClientSnapshotUpdate(mediaState: media))
            }

        case .macNotification:
            if let env = try? decoder.decode(WireEnvelope<MacNotificationPayload>.self, from: data) {
                onUpdate(ClientSnapshotUpdate(addedNotification: env.payload))
            }

        case .notificationDismissed:
            if let env = try? decoder.decode(WireEnvelope<DismissNotificationPayload>.self, from: data) {
                onUpdate(ClientSnapshotUpdate(dismissedNotificationId: env.payload.notificationId))
            }

        case .actionAck:
            if let env = try? decoder.decode(WireEnvelope<ActionAckPayload>.self, from: data) {
                onUpdate(ClientSnapshotUpdate(actionAck: env.payload))
            }

        default:
            break
        }
    }

    // MARK: - Wire Send Helpers

    private func sendCleartext<P: Codable & Sendable>(type: MessageType, payload: P) {
        guard let conn = connection,
              let data = try? JSONEncoder().encode(WireEnvelope(type: type, payload: payload)) else { return }
        sendRaw(data, over: conn)
    }

    private func sendEncrypted<P: Codable & Sendable>(type: MessageType, payload: P) {
        guard let conn = connection,
              let cipher = cipherSession,
              let inner = try? JSONEncoder().encode(WireEnvelope(type: type, payload: payload)),
              let sealed = try? cipher.seal(inner),
              let outer = try? JSONEncoder().encode(WireEnvelope(type: .encrypted, payload: sealed)) else { return }
        sendRaw(outer, over: conn)
    }

    private func sendRaw(_ data: Data, over connection: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "iphonedeck-ws", metadata: [meta])
        connection.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }
}
