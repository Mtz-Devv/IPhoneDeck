import Foundation

// MARK: - Message Types

enum MessageType: String, Codable, Sendable {
    // Cryptographic Handshake & Transport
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

// MARK: - Envelopes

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

// MARK: - Handshake & Encryption Payloads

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

enum MediaCommandType: String, Codable, CaseIterable, Sendable, Identifiable {
    case playPause = "PLAY_PAUSE"
    case next = "NEXT"
    case previous = "PREVIOUS"
    case volUp = "VOL_UP"
    case volDown = "VOL_DOWN"
    case muteMic = "MUTE_MIC"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .playPause: return "Reproducir / Pausar"
        case .next: return "Siguiente pista"
        case .previous: return "Pista anterior"
        case .volUp: return "Subir volumen"
        case .volDown: return "Bajar volumen"
        case .muteMic: return "Silenciar micrófono"
        }
    }

    var defaultSymbol: String {
        switch self {
        case .playPause: return "playpause.fill"
        case .next: return "forward.end.fill"
        case .previous: return "backward.end.fill"
        case .volUp: return "speaker.wave.3.fill"
        case .volDown: return "speaker.wave.1.fill"
        case .muteMic: return "mic.slash.fill"
        }
    }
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

    init(
        cpuPercent: Double,
        ramUsedGb: Double,
        ramTotalGb: Double,
        tempCelsius: Double,
        outputVolume: Int = 50,
        isMicMuted: Bool = false,
        batteryPercent: Int? = nil,
        isCharging: Bool? = nil,
        netRxKBps: Double = 0.0,
        netTxKBps: Double = 0.0
    ) {
        self.cpuPercent = cpuPercent
        self.ramUsedGb = ramUsedGb
        self.ramTotalGb = ramTotalGb
        self.tempCelsius = tempCelsius
        self.outputVolume = outputVolume
        self.isMicMuted = isMicMuted
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.netRxKBps = netRxKBps
        self.netTxKBps = netTxKBps
    }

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

    init(
        isPlaying: Bool,
        track: String,
        artist: String,
        album: String,
        durationMs: Int64,
        progressMs: Int64,
        artworkId: String? = nil,
        artworkBase64: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.track = track
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.progressMs = progressMs
        self.artworkId = artworkId
        self.artworkBase64 = artworkBase64
    }

    func withoutInlineArtwork() -> MediaStatePayload {
        MediaStatePayload(
            isPlaying: isPlaying,
            track: track,
            artist: artist,
            album: album,
            durationMs: durationMs,
            progressMs: progressMs,
            artworkId: artworkId,
            artworkBase64: nil
        )
    }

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
}

struct MacNotificationPayload: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let appName: String
    let bundleId: String
    let title: String
    let body: String
    let appIconBase64: String?
}

struct ActionAckPayload: Codable, Sendable {
    let buttonId: String
    let success: Bool
    let message: String?
}
