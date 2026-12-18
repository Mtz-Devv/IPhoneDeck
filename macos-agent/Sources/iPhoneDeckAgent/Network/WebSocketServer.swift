import CryptoKit
import Foundation
import Network

struct ConnectedClientInfo: Sendable, Equatable, Identifiable {
    let id: UUID
    let deviceName: String
    let endpointDescription: String
    let connectedAt: Date
    let lastHeartbeatAt: Date
}

enum ServerInboundEvent: Sendable {
    case authRequest(clientId: UUID, payload: AuthRequestPayload)
    case executeAction(clientId: UUID, payload: ExecuteActionPayload)
    case mediaCommand(clientId: UUID, payload: MediaCommandPayload)
    case dismissNotification(clientId: UUID, payload: DismissNotificationPayload)
    case clientDisconnected(clientId: UUID)
}

final class WebSocketServer: @unchecked Sendable {
    static let maxInboundFrameBytes = 64 * 1024 // 64 KB cap against DoS
    static let maxConcurrentSessions = 8
    static let unauthenticatedMaxLifetime: TimeInterval = 90.0
    static let authenticatedIdleTimeout: TimeInterval = 20.0

    private let queue = DispatchQueue(label: "dev.iphonedeck.websocket.server", qos: .userInitiated)
    private var listener: NWListener?
    private var sessions: [UUID: ClientSession] = [:]
    private var pruneTimer: DispatchSourceTimer?

    private let preferredPort: UInt16
    private let serviceType = "_iphonedeck._tcp"
    private let serverDisplayName: String
    private let identityKey: P256.Signing.PrivateKey

    private let onListenerStateChange: @Sendable (Bool, UInt16, String?) -> Void
    private let onClientsChanged: @Sendable ([ConnectedClientInfo]) -> Void
    private let onInboundEvent: @Sendable (ServerInboundEvent) -> Void

    init(
        preferredPort: UInt16 = 8766,
        identityKey: P256.Signing.PrivateKey,
        onListenerStateChange: @escaping @Sendable (Bool, UInt16, String?) -> Void,
        onClientsChanged: @escaping @Sendable ([ConnectedClientInfo]) -> Void,
        onInboundEvent: @escaping @Sendable (ServerInboundEvent) -> Void
    ) {
        self.preferredPort = preferredPort
        self.identityKey = identityKey
        self.serverDisplayName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        self.onListenerStateChange = onListenerStateChange
        self.onClientsChanged = onClientsChanged
        self.onInboundEvent = onInboundEvent
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.startListener(port: NWEndpoint.Port(rawValue: self.preferredPort))
            self.startPruneTimer()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pruneTimer?.cancel()
            self.pruneTimer = nil
            self.listener?.cancel()
            self.listener = nil
            for session in self.sessions.values {
                session.connection.cancel()
            }
            self.sessions.removeAll()
            self.notifyClientsChanged()
            self.onListenerStateChange(false, 0, nil)
        }
    }

    func markAuthenticated(clientId: UUID, deviceName: String) {
        queue.async { [weak self] in
            guard let self, let session = self.sessions[clientId] else { return }
            session.isAuthenticated = true
            session.deviceName = deviceName
            session.lastActivity = Date()
            self.notifyClientsChanged()
        }
    }

    func disconnectClient(clientId: UUID, afterDelay delay: TimeInterval = 0.2) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.removeSession(id: clientId)
        }
    }

    func disconnectAllAuthenticated() {
        queue.async { [weak self] in
            guard let self else { return }
            let toRemove = self.sessions.values.filter { $0.isAuthenticated }
            for session in toRemove {
                session.connection.cancel()
                self.sessions.removeValue(forKey: session.id)
            }
            self.notifyClientsChanged()
        }
    }

    func send<P: Codable & Sendable>(to clientId: UUID, type: MessageType, payload: P) {
        let envelope = WireEnvelope(type: type, payload: payload)
        guard let innerData = try? JSONEncoder().encode(envelope) else { return }
        queue.async { [weak self] in
            guard let self, let session = self.sessions[clientId] else { return }
            self.sendSessionData(innerData, to: session)
        }
    }

    func broadcast<P: Codable & Sendable>(type: MessageType, payload: P) {
        let envelope = WireEnvelope(type: type, payload: payload)
        guard let innerData = try? JSONEncoder().encode(envelope) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.sessions.values where session.isAuthenticated {
                self.sendSessionData(innerData, to: session)
            }
        }
    }

    // MARK: - Private Listener Setup

    private func startListener(port: NWEndpoint.Port?) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.includePeerToPeer = false // Restrict strictly to trusted local LAN, never AWDL peer-to-peer

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = Self.maxInboundFrameBytes
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        do {
            let newListener: NWListener
            if let port {
                newListener = try NWListener(using: parameters, on: port)
            } else {
                newListener = try NWListener(using: parameters)
            }

            let sanitizedName = "iPhoneDeck-\(serverDisplayName)"
            var txtRecord = NWTXTRecord()
            txtRecord["version"] = "1.0"
            txtRecord["host"] = serverDisplayName

            newListener.service = NWListener.Service(
                name: sanitizedName,
                type: serviceType,
                domain: nil,
                txtRecord: txtRecord
            )

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let actualPort = newListener.port?.rawValue ?? self.preferredPort
                    self.onListenerStateChange(true, actualPort, nil)
                case .failed(let error):
                    if port != nil {
                        newListener.cancel()
                        self.startListener(port: nil)
                    } else {
                        self.onListenerStateChange(false, 0, error.localizedDescription)
                    }
                case .cancelled:
                    self.onListenerStateChange(false, 0, nil)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            if port != nil {
                startListener(port: nil)
            } else {
                onListenerStateChange(false, 0, error.localizedDescription)
            }
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        if sessions.count >= Self.maxConcurrentSessions {
            if let oldestUnauth = sessions.values
                .filter({ !$0.isAuthenticated })
                .min(by: { $0.connectedAt < $1.connectedAt }) {
                removeSession(id: oldestUnauth.id)
            } else {
                connection.cancel()
                return
            }
        }

        guard let handshake = try? ServerCryptoHandshake(identityKey: identityKey) else {
            connection.cancel()
            return
        }

        let session = ClientSession(connection: connection, pendingHandshake: handshake)
        let sessionId = session.id
        sessions[sessionId] = session

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendCleartextServerHello(handshake.serverHello, over: connection)
                self.receiveNextMessage(for: sessionId)
            case .failed, .cancelled:
                self.removeSession(id: sessionId)
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func sendCleartextServerHello(_ hello: ServerHelloPayload, over connection: NWConnection) {
        let envelope = WireEnvelope(type: .serverHello, payload: hello)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        sendRaw(data, over: connection)
    }

    private func sendSessionData(_ innerData: Data, to session: ClientSession) {
        guard let cipher = session.cipherSession else {
            return
        }
        guard let encryptedPayload = try? cipher.seal(innerData),
              let outerData = try? JSONEncoder().encode(WireEnvelope(type: .encrypted, payload: encryptedPayload)) else {
            return
        }
        sendRaw(outerData, over: session.connection)
    }

    private func receiveNextMessage(for clientId: UUID) {
        guard let session = sessions[clientId] else { return }
        session.connection.receiveMessage { [weak self] content, context, isComplete, error in
            guard let self else { return }

            if let error {
                fputs("[WebSocketServer] Receive error for \(clientId): \(error)\n", stderr)
                self.removeSession(id: clientId)
                return
            }

            if let wsMetadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch wsMetadata.opcode {
                case .close:
                    self.removeSession(id: clientId)
                    return
                case .ping, .pong:
                    self.touchSession(clientId)
                case .text, .binary:
                    if let data = content, !data.isEmpty {
                        self.handleOuterFrame(data, from: clientId)
                    }
                default:
                    break
                }
            } else if let data = content, !data.isEmpty {
                self.handleOuterFrame(data, from: clientId)
            }

            if isComplete || error == nil {
                self.receiveNextMessage(for: clientId)
            }
        }
    }

    private func handleOuterFrame(_ data: Data, from clientId: UUID) {
        guard data.count <= Self.maxInboundFrameBytes,
              let session = sessions[clientId] else { return }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(InboundHeader.self, from: data) else {
            return
        }

        switch header.type {
        case .clientHello:
            guard session.cipherSession == nil,
                  let handshake = session.pendingHandshake,
                  let envelope = try? decoder.decode(WireEnvelope<ClientHelloPayload>.self, from: data),
                  let establishedCipher = try? handshake.complete(clientHello: envelope.payload) else {
                removeSession(id: clientId)
                return
            }
            session.cipherSession = establishedCipher
            session.pendingHandshake = nil
            session.lastActivity = Date()

        case .encrypted:
            guard let cipher = session.cipherSession,
                  let outer = try? decoder.decode(WireEnvelope<EncryptedEnvelopePayload>.self, from: data),
                  let innerData = try? cipher.open(outer.payload) else {
                removeSession(id: clientId)
                return
            }
            handleDecryptedData(innerData, from: clientId, session: session)

        default:
            // Reject any unencrypted application frame to enforce mandatory E2EE
            removeSession(id: clientId)
        }
    }

    private func handleDecryptedData(_ data: Data, from clientId: UUID, session: ClientSession) {
        if session.isAuthenticated {
            session.lastActivity = Date()
        }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(InboundHeader.self, from: data) else {
            return
        }

        switch header.type {
        case .ping:
            send(to: clientId, type: .pong, payload: EmptyPayload())
            if session.isAuthenticated {
                notifyClientsChanged()
            }

        case .authRequest:
            if let envelope = try? decoder.decode(WireEnvelope<AuthRequestPayload>.self, from: data) {
                onInboundEvent(.authRequest(clientId: clientId, payload: envelope.payload))
            }

        case .executeAction:
            guard session.isAuthenticated else { return }
            if let envelope = try? decoder.decode(WireEnvelope<ExecuteActionPayload>.self, from: data) {
                onInboundEvent(.executeAction(clientId: clientId, payload: envelope.payload))
            }

        case .mediaCommand:
            guard session.isAuthenticated else { return }
            if let envelope = try? decoder.decode(WireEnvelope<MediaCommandPayload>.self, from: data) {
                onInboundEvent(.mediaCommand(clientId: clientId, payload: envelope.payload))
            }

        case .dismissNotification:
            guard session.isAuthenticated else { return }
            if let envelope = try? decoder.decode(WireEnvelope<DismissNotificationPayload>.self, from: data) {
                onInboundEvent(.dismissNotification(clientId: clientId, payload: envelope.payload))
            }

        default:
            break
        }
    }

    private func sendRaw(_ data: Data, over connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(
            identifier: "iphonedeck-json",
            metadata: [metadata]
        )
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            if let error {
                fputs("[WebSocketServer] Send error: \(error)\n", stderr)
            }
        })
    }

    private func touchSession(_ clientId: UUID) {
        guard let session = sessions[clientId], session.isAuthenticated else { return }
        session.lastActivity = Date()
    }

    private func removeSession(id: UUID) {
        guard let removed = sessions.removeValue(forKey: id) else { return }
        removed.connection.cancel()
        notifyClientsChanged()
        onInboundEvent(.clientDisconnected(clientId: id))
    }

    private func startPruneTimer() {
        pruneTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            let staleIds = self.sessions.values
                .filter { session in
                    if session.isAuthenticated {
                        return now.timeIntervalSince(session.lastActivity) > Self.authenticatedIdleTimeout
                    } else {
                        return now.timeIntervalSince(session.connectedAt) > Self.unauthenticatedMaxLifetime
                    }
                }
                .map(\.id)
            for id in staleIds {
                self.removeSession(id: id)
            }
        }
        timer.resume()
        pruneTimer = timer
    }

    private func notifyClientsChanged() {
        let infos = sessions.values
            .filter { $0.isAuthenticated }
            .sorted { $0.connectedAt < $1.connectedAt }
            .map { session in
                ConnectedClientInfo(
                    id: session.id,
                    deviceName: session.deviceName,
                    endpointDescription: Self.formatEndpoint(session.connection.endpoint),
                    connectedAt: session.connectedAt,
                    lastHeartbeatAt: session.lastActivity
                )
            }
        onClientsChanged(infos)
    }

    private static func formatEndpoint(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, let port):
            return "\(host):\(port)"
        default:
            return endpoint.debugDescription
        }
    }
}

private final class ClientSession {
    let id = UUID()
    let connection: NWConnection
    let connectedAt = Date()
    var lastActivity = Date()
    var isAuthenticated = false
    var deviceName = "iPhone"
    var pendingHandshake: ServerCryptoHandshake?
    var cipherSession: SymmetricCipherSession?

    init(connection: NWConnection, pendingHandshake: ServerCryptoHandshake) {
        self.connection = connection
        self.pendingHandshake = pendingHandshake
    }
}
