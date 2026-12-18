import Foundation

// MARK: - Message Types

enum MessageType: String, Codable, Sendable {
    case serverHello = "SERVER_HELLO"
    case clientHello = "CLIENT_HELLO"
    case encrypted = "ENCRYPTED"

    // iPhone -> Mac
    case authRequest = "AUTH_REQUEST"
    case executeAction = "EXECUTE_ACTION"
    case mediaCommand = "MEDIA_COMMAND"
    case dismissNotification = "DISMISS_NOTIFICATION"
    case ping = "PING"

    // Mac -> iPhone
    case authResult = "AUTH_RESULT"
    case pong = "PONG"
    case deckConfig = "DECK_CONFIG"
    case systemMetrics = "SYSTEM_METRICS"
    case mediaState = "MEDIA_STATE"
    case macNotification = "MAC_NOTIFICATION"
    case notificationDismissed = "NOTIFICATION_DISMISSED"
    case actionAck = "ACTION_ACK"
}

// MARK: - Wire Envelopes

struct WireEnvelope<Payload: Codable & Sendable>: Codable, Sendable {
    let type: MessageType
    let timestamp: Int64
    let payload: Payload

    init(type: MessageType, payload: Payload, timestamp: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.type = type
        self.timestamp = timestamp
        self.payload = payload
    }
}

struct InboundHeader: Decodable, Sendable {
    let type: MessageType
    let timestamp: Int64?
}

struct EmptyPayload: Codable, Sendable {}

// MARK: - Handshake & Encryption

struct ServerHelloPayload: Codable, Sendable {
    let ephemeralPublicKey: String
    let identityPublicKey: String
    let serverNonce: String
    let signature: String
}

struct ClientHelloPayload: Codable, Sendable {
    let ephemeralPublicKey: String
    let clientNonce: String
}

struct EncryptedEnvelopePayload: Codable, Sendable {
    let iv: String
    let ct: String
}

// MARK: - iPhone -> Mac Payloads

struct AuthRequestPayload: Codable, Sendable {
    let pin: String?
    let token: String?
    let deviceName: String
}

struct ExecuteActionPayload: Codable, Sendable {
    let buttonId: String
}

enum MediaCommandType: String, Codable, CaseIterable, Sendable {
    case playPause = "PLAY_PAUSE"
    case next = "NEXT"
    case previous = "PREVIOUS"
    case volUp = "VOL_UP"
    case volDown = "VOL_DOWN"
    case muteMic = "MUTE_MIC"
}

struct MediaCommandPayload: Codable, Sendable {
    let command: MediaCommandType
}

struct DismissNotificationPayload: Codable, Sendable {
    let notificationId: String
}

// MARK: - Mac -> iPhone Payloads

struct AuthResultPayload: Codable, Sendable {
    let success: Bool
    let token: String?
    let serverName: String
    let reason: String?
}

struct SystemMetricsPayload: Codable, Sendable, Equatable {
    let cpuPercent: Double
    let ramUsedGb: Double
    let ramTotalGb: Double
    let tempCelsius: Double
    let outputVolume: Int
    let isMicMuted: Bool
    let batteryPercent: Int?
    let isCharging: Bool?
    let netRxKBps: Double
    let netTxKBps: Double

    static let zero = SystemMetricsPayload(
        cpuPercent: 0,
        ramUsedGb: 0,
        ramTotalGb: 0,
        tempCelsius: 0,
        outputVolume: 50,
        isMicMuted: false,
        batteryPercent: nil,
        isCharging: nil,
        netRxKBps: 0,
        netTxKBps: 0
    )
}

struct MediaStatePayload: Codable, Sendable, Equatable {
    let isPlaying: Bool
    let track: String
    let artist: String
    let album: String
    let durationMs: Int64
    let progressMs: Int64
    let artworkId: String?
    let artworkBase64: String?

    static let idle = MediaStatePayload(
        isPlaying: false,
        track: "",
        artist: "",
        album: "",
        durationMs: 0,
        progressMs: 0,
        artworkId: nil,
        artworkBase64: nil
    )

    func withArtwork(_ base64: String?) -> MediaStatePayload {
        MediaStatePayload(
            isPlaying: isPlaying,
            track: track,
            artist: artist,
            album: album,
            durationMs: durationMs,
            progressMs: progressMs,
            artworkId: artworkId,
            artworkBase64: base64
        )
    }
}

struct MacNotificationPayload: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let appName: String
    let bundleId: String
    let title: String
    let body: String
    let appIconBase64: String?
}

struct ActionAckPayload: Codable, Sendable, Equatable {
    let buttonId: String
    let success: Bool
    let message: String?
}

// MARK: - Deck Models

enum DeckIconType: String, Codable, Sendable {
    case sfSymbol = "SF_SYMBOL"
    case appIcon = "APP_ICON"
}

enum DeckActionType: String, Codable, Sendable {
    case launchApp = "LAUNCH_APP"
    case runScript = "RUN_SCRIPT"
    case mediaCommand = "MEDIA_COMMAND"
}

struct DeckAction: Codable, Sendable, Equatable {
    let type: DeckActionType
    let appPath: String?
    let workingDirectory: String?
    let command: String?
    let mediaCommand: MediaCommandType?
}

struct DeckButton: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let slotIndex: Int
    let label: String
    let accentColor: String
    let iconType: DeckIconType
    let iconName: String?
    let iconBase64: String?
    let action: DeckAction
}

struct DeckPage: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    let buttons: [DeckButton]

    func button(at slotIndex: Int) -> DeckButton? {
        buttons.first { $0.slotIndex == slotIndex }
    }
}

struct DeckConfigPayload: Codable, Sendable, Equatable {
    let pages: [DeckPage]

    static let empty = DeckConfigPayload(pages: [])
}
