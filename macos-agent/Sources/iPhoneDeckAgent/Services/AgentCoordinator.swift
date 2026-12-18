import AppKit
import Combine
import Darwin
import Foundation
import ServiceManagement

@MainActor
final class AgentCoordinator: ObservableObject {
    @Published var isServerRunning: Bool = false
    @Published var serverPort: UInt16 = 8766
    @Published var serverError: String?
    @Published var localIPAddress: String = "127.0.0.1"
    @Published var pairingPIN: String = "------"
    @Published var pinExpiresAt: Date = Date().addingTimeInterval(300)
    @Published var serverFingerprint: String = ""
    @Published var connectedClients: [ConnectedClientInfo] = []
    @Published var pairedDevices: [PairedDevice] = []
    @Published var launchAtLoginEnabled: Bool = false

    @Published var metrics: SystemMetricsPayload = .zero
    @Published var mediaState: MediaStatePayload = .idle
    @Published var hasAccessibilityPermission: Bool = false
    @Published var lastActionStatus: String?

    @Published var deckConfig: DeckConfigPayload
    @Published var hasUnsavedEditorChanges: Bool = false
    @Published var editorSyncRevision: Int = 0
    var commitPendingEditorChanges: (() -> Void)?

    private var isPopoverVisible: Bool = false

    private let authStore = AuthStore()
    private let configStore = DeckConfigStore()
    private let audioService = SystemAudioService()
    private var server: WebSocketServer?
    private var telemetryService: SystemTelemetryService?
    private var spotifyService: SpotifyService?
    private var notificationService: NotificationMonitorService?
    private var actionExecutor: ActionExecutor?

    private let serverName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    init() {
        self.deckConfig = configStore.load()
        self.localIPAddress = Self.detectLocalIPv4() ?? "127.0.0.1"
        self.serverFingerprint = ServerCryptoHandshake.fingerprintHex(
            ofIdentityKey: authStore.getServerIdentityPrivateKey()
        )
        self.launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    func start() {
        Task {
            await refreshAuthSnapshot(refreshExpiredPIN: true)
        }

        let telemetry = SystemTelemetryService(audioService: audioService) { [weak self] newMetrics in
            Task { @MainActor in
                guard let self else { return }
                self.metrics = newMetrics
                self.server?.broadcast(type: .systemMetrics, payload: newMetrics)
            }
        }
        self.telemetryService = telemetry
        telemetry.start(intervalSeconds: 2.0)

        let spotify = SpotifyService(
            audioService: audioService,
            onStateUpdate: { [weak self] outboundState in
                guard let self else { return }
                self.mediaState = self.spotifyService?.fullStateSnapshot() ?? outboundState
                self.server?.broadcast(type: .mediaState, payload: outboundState)
            },
            onAudioMetricsChanged: { [weak self] in
                self?.telemetryService?.refreshAudioNow()
            }
        )
        self.spotifyService = spotify
        self.actionExecutor = ActionExecutor(spotifyService: spotify)
        spotify.start()

        let wsServer = WebSocketServer(
            preferredPort: 8766,
            identityKey: authStore.getServerIdentityPrivateKey(),
            onListenerStateChange: { [weak self] running, port, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.isServerRunning = running
                    if port > 0 { self.serverPort = port }
                    self.serverError = error
                    self.localIPAddress = Self.detectLocalIPv4() ?? self.localIPAddress
                }
            },
            onClientsChanged: { [weak self] clients in
                Task { @MainActor in
                    guard let self else { return }
                    self.connectedClients = clients
                    self.updateServicesActivityState()
                }
            },
            onInboundEvent: { [weak self] event in
                Task { @MainActor in
                    await self?.handleInboundEvent(event)
                }
            }
        )
        self.server = wsServer
        wsServer.start()

        let notifMonitor = NotificationMonitorService(
            onNewNotification: { [weak self] payload in
                self?.server?.broadcast(type: .macNotification, payload: payload)
            },
            onNotificationDismissed: { [weak self] notifId in
                self?.server?.broadcast(
                    type: .notificationDismissed,
                    payload: DismissNotificationPayload(notificationId: notifId)
                )
            },
            onPermissionChanged: { [weak self] trusted in
                self?.hasAccessibilityPermission = trusted
            }
        )
        self.notificationService = notifMonitor
        self.hasAccessibilityPermission = notifMonitor.isTrusted
        notifMonitor.start()

        updateServicesActivityState()
    }

    func stop() {
        notificationService?.stop()
        spotifyService?.stop()
        telemetryService?.stop()
        server?.stop()
    }

    func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        updateServicesActivityState()
        if visible {
            Task {
                await refreshAuthSnapshot(refreshExpiredPIN: true)
            }
        }
    }

    private func updateServicesActivityState() {
        let shouldBeActive = isPopoverVisible || !connectedClients.isEmpty
        telemetryService?.setActive(shouldBeActive)
        spotifyService?.setActive(shouldBeActive)
    }

    private func refreshAuthSnapshot(refreshExpiredPIN: Bool) async {
        pairingPIN = await authStore.getPIN(refreshIfExpired: refreshExpiredPIN)
        pinExpiresAt = await authStore.getPINExpiresAt()
        pairedDevices = await authStore.getPairedDevices()
    }

    // MARK: - Actions from UI

    func regeneratePIN() {
        Task {
            pairingPIN = await authStore.regeneratePIN()
            pinExpiresAt = await authStore.getPINExpiresAt()
        }
    }

    func revokePairedDevice(id: String) {
        Task {
            await authStore.revokeDevice(id: id)
            await refreshAuthSnapshot(refreshExpiredPIN: false)
            server?.disconnectAllAuthenticated()
            lastActionStatus = "Dispositivo desvinculado"
        }
    }

    func revokeAllPairedDevices() {
        Task {
            await authStore.revokeAllDevices()
            _ = await authStore.regeneratePIN()
            await refreshAuthSnapshot(refreshExpiredPIN: false)
            server?.disconnectAllAuthenticated()
            lastActionStatus = "Todos los tokens vinculados fueron revocados"
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            lastActionStatus = "Inicio automático requiere ejecutar iPhoneDeckAgent.app"
        }
    }

    func requestAccessibilityPermission() {
        notificationService?.requestAccessibilityPermission()
    }

    func saveAndSyncDeckConfig(_ newConfig: DeckConfigPayload) {
        let hydrated = configStore.save(newConfig)
        deckConfig = hydrated
        hasUnsavedEditorChanges = false
        editorSyncRevision &+= 1
        server?.broadcast(type: .deckConfig, payload: hydrated)
        lastActionStatus = "Configuración guardada y sincronizada"
    }

    func discardEditorChanges() {
        hasUnsavedEditorChanges = false
        editorSyncRevision &+= 1
    }

    func testExecuteButton(_ button: DeckButton) {
        guard let actionExecutor else { return }
        Task {
            let ack = await actionExecutor.execute(button: button)
            lastActionStatus = ack.message ?? (ack.success ? "Acción ejecutada" : "Error ejecutando acción")
        }
    }

    // MARK: - Inbound WebSocket Handling

    private func handleInboundEvent(_ event: ServerInboundEvent) async {
        switch event {
        case .authRequest(let clientId, let request):
            let outcome = await authStore.authenticate(request: request)
            switch outcome {
            case .success(let token, let deviceName):
                server?.markAuthenticated(clientId: clientId, deviceName: deviceName)
                await refreshAuthSnapshot(refreshExpiredPIN: false)

                let result = AuthResultPayload(
                    success: true,
                    token: token,
                    serverName: serverName,
                    reason: nil
                )
                server?.send(to: clientId, type: .authResult, payload: result)

                telemetryService?.setActive(true)
                spotifyService?.setActive(true)

                let freshMetrics = telemetryService?.sampleNow() ?? metrics
                metrics = freshMetrics
                let fullMedia = spotifyService?.fullStateSnapshot() ?? mediaState

                server?.send(to: clientId, type: .deckConfig, payload: deckConfig)
                server?.send(to: clientId, type: .systemMetrics, payload: freshMetrics)
                server?.send(to: clientId, type: .mediaState, payload: fullMedia)
                if let notifications = notificationService?.currentActiveNotifications() {
                    for notif in notifications {
                        server?.send(to: clientId, type: .macNotification, payload: notif)
                    }
                }

            case .failure(let reason, let shouldDisconnect):
                await refreshAuthSnapshot(refreshExpiredPIN: false)
                let result = AuthResultPayload(
                    success: false,
                    token: nil,
                    serverName: serverName,
                    reason: reason
                )
                server?.send(to: clientId, type: .authResult, payload: result)
                if shouldDisconnect {
                    server?.disconnectClient(clientId: clientId, afterDelay: 0.25)
                }
            }

        case .executeAction(let clientId, let payload):
            guard let button = deckConfig.findButton(byId: payload.buttonId) else {
                let ack = ActionAckPayload(buttonId: payload.buttonId, success: false, message: "Botón no encontrado")
                server?.send(to: clientId, type: .actionAck, payload: ack)
                return
            }
            guard let actionExecutor else { return }
            let ack = await actionExecutor.execute(button: button)
            lastActionStatus = "\(button.label): \(ack.message ?? (ack.success ? "OK" : "Error"))"
            server?.send(to: clientId, type: .actionAck, payload: ack)

        case .mediaCommand(_, let payload):
            guard let spotifyService else { return }
            let (_, msg) = await spotifyService.executeCommand(payload.command)
            lastActionStatus = msg

        case .dismissNotification(_, let payload):
            notificationService?.dismissNotification(id: payload.notificationId)

        case .clientDisconnected:
            updateServicesActivityState()
        }
    }

    private static func detectLocalIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            if let ifaAddr = interface.ifa_addr {
                let addrFamily = ifaAddr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" || name == "en1" || name.hasPrefix("en") {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        let result = getnameinfo(
                            ifaAddr,
                            socklen_t(ifaAddr.pointee.sa_len),
                            &hostname,
                            socklen_t(hostname.count),
                            nil,
                            0,
                            NI_NUMERICHOST
                        )
                        if result == 0 {
                            let ip = hostname.withUnsafeBufferPointer { buf in
                                String(cString: buf.baseAddress!)
                            }
                            if name == "en0" {
                                return ip
                            }
                            address = ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return address
    }
}
