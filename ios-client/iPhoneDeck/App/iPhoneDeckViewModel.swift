import Combine
import Foundation
import SwiftUI
import UIKit

enum DeckTab: String, CaseIterable, Identifiable {
    case standBy = "StandBy"
    case streamDeck = "Deck"
    case mediaNotif = "Media"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .standBy: return "gauge.with.dots.needle.33percent"
        case .streamDeck: return "square.grid.3x3.fill"
        case .mediaNotif: return "bell.badge.fill"
        }
    }
}

@MainActor
final class iPhoneDeckViewModel: ObservableObject {
    // Connection & Discovery
    @Published var connectionStatus: ConnectionStatus = .searching
    @Published var discoveredServers: [DiscoveredMacServer] = []
    @Published var showPairingSheet: Bool = false

    // Live Data from Mac
    @Published var deckConfig: DeckConfigPayload = .empty
    @Published var metrics: SystemMetricsPayload = .zero
    @Published var mediaState: MediaStatePayload = .idle
    @Published var notifications: [MacNotificationPayload] = []
    @Published var lastActionAck: ActionAckPayload?
    @Published var activeFlashingButtons: Set<String> = []
    @Published var errorBannerMessage: String?

    // Rolling Sparkline Histories (max 24 samples)
    @Published var cpuHistory: [Double] = []
    @Published var ramHistory: [Double] = []
    @Published var netRxHistory: [Double] = []
    @Published var netTxHistory: [Double] = []

    // External Public Feeds (Weather + Crypto)
    @Published var weather: WeatherSnapshot = .placeholder
    @Published var marketQuotes: [MarketQuote] = []

    // UI State & Dock Controls
    @Published var selectedTab: DeckTab = .standBy
    @Published var isNightModeManual: Bool = false
    @Published var autoNightScheduleEnabled: Bool
    @Published var oledPixelShiftEnabled: Bool = true

    // Pomodoro Focus Timer (25:00 default)
    @Published var pomodoroRemainingSeconds: Int = 25 * 60
    @Published var pomodoroRunning: Bool = false
    @Published var pomodoroTotalSeconds: Int = 25 * 60

    // iPhone Battery Status
    @Published var iphoneBatteryPercent: Int = 100
    @Published var iphoneIsCharging: Bool = false

    let keychain = KeychainStore()
    private let weatherService = WeatherService()
    private let marketService = MarketTickerService()
    private var bonjourBrowser: BonjourBrowser?
    private var client: iPhoneDeckClient?

    private var pomodoroTask: Task<Void, Never>?
    private var feedsTask: Task<Void, Never>?
    private var batteryObservers: [NSObjectProtocol] = []

    var isNightModeActive: Bool {
        if isNightModeManual { return true }
        guard autoNightScheduleEnabled else { return false }
        let hour = Calendar.current.component(.hour, from: Date())
        return hour >= 22 || hour < 7
    }

    var isConnected: Bool {
        if case .connected = connectionStatus { return true }
        return false
    }

    init() {
        self.autoNightScheduleEnabled = keychain.autoNightScheduleEnabled
        _ = keychain.getOrCreateClientIdentityKey()
        setupBatteryMonitoring()
        setupNetworkStack()
    }

    func onAppActive() {
        UIApplication.shared.isIdleTimerDisabled = true
        updateBatterySnapshot()
        if !isConnected {
            bonjourBrowser?.start()
        }
        startBackgroundFeedsIfNeeded()
    }

    func onAppBackground() {
        UIApplication.shared.isIdleTimerDisabled = false
        bonjourBrowser?.stop()
    }

    // MARK: - Connection Controls

    func connect(to server: DiscoveredMacServer) {
        client?.connect(to: server)
    }

    func connectManual(host: String, portString: String) {
        let port = UInt16(portString.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8766
        client?.connectManual(host: host, port: port)
    }

    func submitPIN(_ pin: String) {
        client?.submitPIN(pin)
    }

    func disconnectAndForgetPairing() {
        keychain.clearPairing()
        client?.disconnect()
        bonjourBrowser?.start()
        showPairingSheet = true
    }

    func trustNewServerAndReconnect() {
        client?.resetTrustAndReconnect()
    }

    // MARK: - Actions & Commands

    func executeDeckButton(_ button: DeckButton) {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        client?.executeAction(buttonId: button.id)
    }

    func sendMediaCommand(_ command: MediaCommandType) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        client?.sendMediaCommand(command)
    }

    func dismissNotification(id: String) {
        notifications.removeAll { $0.id == id }
        client?.dismissNotification(id: id)
    }

    func dismissAllNotifications() {
        let ids = notifications.map(\.id)
        notifications.removeAll()
        for id in ids {
            client?.dismissNotification(id: id)
        }
    }

    // MARK: - Night Mode & Pomodoro

    func toggleNightMode() {
        isNightModeManual.toggle()
    }

    func setAutoNightSchedule(_ enabled: Bool) {
        autoNightScheduleEnabled = enabled
        keychain.autoNightScheduleEnabled = enabled
    }

    func togglePomodoro() {
        if pomodoroRunning {
            pomodoroRunning = false
            pomodoroTask?.cancel()
            pomodoroTask = nil
        } else {
            if pomodoroRemainingSeconds <= 0 {
                pomodoroRemainingSeconds = pomodoroTotalSeconds
            }
            pomodoroRunning = true
            pomodoroTask?.cancel()
            pomodoroTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.pomodoroRunning else { break }
                    if self.pomodoroRemainingSeconds > 0 {
                        self.pomodoroRemainingSeconds -= 1
                    } else {
                        self.pomodoroRunning = false
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        break
                    }
                }
            }
        }
    }

    func resetPomodoro(minutes: Int = 25) {
        pomodoroRunning = false
        pomodoroTask?.cancel()
        pomodoroTask = nil
        pomodoroTotalSeconds = minutes * 60
        pomodoroRemainingSeconds = minutes * 60
    }

    // MARK: - Private Setup

    private func setupNetworkStack() {
        let deviceName = UIDevice.current.name
        let wsClient = iPhoneDeckClient(
            keychain: keychain,
            deviceDisplayName: deviceName
        ) { [weak self] update in
            Task { @MainActor in
                self?.applyClientUpdate(update)
            }
        }
        self.client = wsClient

        let browser = BonjourBrowser { [weak self] servers in
            Task { @MainActor in
                guard let self else { return }
                self.discoveredServers = servers
                // Auto-connect to the last paired Mac (or the only Mac on LAN) if not connected
                if case .searching = self.connectionStatus, let autoTarget = self.pickAutoConnectServer(from: servers) {
                    self.connect(to: autoTarget)
                }
            }
        }
        self.bonjourBrowser = browser
        browser.start()
    }

    private func pickAutoConnectServer(from servers: [DiscoveredMacServer]) -> DiscoveredMacServer? {
        if let lastName = keychain.lastServiceName,
           let matched = servers.first(where: { $0.serviceName == lastName }) {
            return matched
        }
        if servers.count == 1 {
            return servers.first
        }
        return nil
    }

    private func applyClientUpdate(_ update: ClientSnapshotUpdate) {
        if let status = update.status {
            connectionStatus = status
            switch status {
            case .connected:
                // Pause Bonjour scanning while connected to save battery
                bonjourBrowser?.stop()
                showPairingSheet = false
            case .awaitingPin, .securityError:
                showPairingSheet = true
            case .disconnected, .searching:
                bonjourBrowser?.start()
            case .connecting:
                break
            }
        }

        if let config = update.deckConfig {
            deckConfig = config
        }

        if let m = update.metrics {
            metrics = m
            appendSample(m.cpuPercent, to: &cpuHistory)
            let ramPct = m.ramTotalGb > 0 ? (m.ramUsedGb / m.ramTotalGb) * 100.0 : 0
            appendSample(ramPct, to: &ramHistory)
            appendSample(m.netRxKBps, to: &netRxHistory)
            appendSample(m.netTxKBps, to: &netTxHistory)
        }

        if let media = update.mediaState {
            mediaState = media
        }

        if let notif = update.addedNotification {
            notifications.removeAll { $0.id == notif.id }
            notifications.insert(notif, at: 0)
            if notifications.count > 25 {
                notifications = Array(notifications.prefix(25))
            }
        }

        if let dismissedId = update.dismissedNotificationId {
            notifications.removeAll { $0.id == dismissedId }
        }

        if let ack = update.actionAck {
            lastActionAck = ack
            if ack.success {
                activeFlashingButtons.insert(ack.buttonId)
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    self?.activeFlashingButtons.remove(ack.buttonId)
                }
            } else {
                errorBannerMessage = ack.message ?? "Error ejecutando acción"
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if self?.errorBannerMessage == (ack.message ?? "Error ejecutando acción") {
                        self?.errorBannerMessage = nil
                    }
                }
            }
        }
    }

    private func appendSample(_ value: Double, to buffer: inout [Double]) {
        buffer.append(value)
        if buffer.count > 24 {
            buffer.removeFirst(buffer.count - 24)
        }
    }

    private func startBackgroundFeedsIfNeeded() {
        guard feedsTask == nil else { return }
        feedsTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                async let w = self.weatherService.fetchWeather()
                async let q = self.marketService.fetchQuotes()
                if let fetchedWeather = await w {
                    self.weather = fetchedWeather
                }
                let fetchedQuotes = await q
                if !fetchedQuotes.isEmpty {
                    self.marketQuotes = fetchedQuotes
                }
                try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
            }
        }
    }

    private func setupBatteryMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        updateBatterySnapshot()
        let nc = NotificationCenter.default
        let lvlObs = nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateBatterySnapshot() }
        }
        let stateObs = nc.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateBatterySnapshot() }
        }
        batteryObservers = [lvlObs, stateObs]
    }

    private func updateBatterySnapshot() {
        let level = UIDevice.current.batteryLevel
        if level >= 0 {
            iphoneBatteryPercent = Int((level * 100.0).rounded())
        }
        let state = UIDevice.current.batteryState
        iphoneIsCharging = (state == .charging || state == .full)
    }
}
