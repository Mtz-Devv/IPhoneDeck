import AppKit
import CryptoKit
import Foundation

/// Event-driven & demand-paused media controller for Spotify and Apple Music, paired with native CoreAudio volume/mic control.
@MainActor
final class SpotifyService {
    private let audioService: SystemAudioService
    private let onStateUpdate: (MediaStatePayload) -> Void
    private let onAudioMetricsChanged: () -> Void

    private var progressSyncTimer: Timer?
    private var distributedObservers: [NSObjectProtocol] = []
    private var isActive = false

    private var cachedArtworkURL: String = ""
    private var cachedArtworkId: String?
    private var cachedArtworkBase64: String?
    private var lastBroadcastArtworkId: String?
    private var lastFullState: MediaStatePayload = .idle

    private lazy var spotifyPollScript: NSAppleScript? = Self.compile("""
    if application "Spotify" is running then
        tell application "Spotify"
            try
                set pState to player state as string
                if pState is "stopped" then
                    return {"STOPPED"}
                end if
                set tName to name of current track as string
                set tArtist to artist of current track as string
                set tAlbum to album of current track as string
                set tDuration to (duration of current track) as real
                set tPos to (player position) as real
                set tArt to artwork url of current track as string
                return {pState, tName, tArtist, tAlbum, tDuration, tPos, tArt}
            on error
                return {"STOPPED"}
            end try
        end tell
    else
        return {"NOT_RUNNING"}
    end if
    """)

    private lazy var appleMusicPollScript: NSAppleScript? = Self.compile("""
    if application "Music" is running then
        tell application "Music"
            try
                set pState to player state as string
                if pState is "stopped" then
                    return {"STOPPED"}
                end if
                set tName to name of current track as string
                set tArtist to artist of current track as string
                set tAlbum to album of current track as string
                set tDurationSec to (duration of current track) as real
                set tPos to (player position) as real
                return {pState, tName, tArtist, tAlbum, tDurationSec * 1000.0, tPos, ""}
            on error
                return {"STOPPED"}
            end try
        end tell
    else
        return {"NOT_RUNNING"}
    end if
    """)

    init(
        audioService: SystemAudioService,
        onStateUpdate: @escaping (MediaStatePayload) -> Void,
        onAudioMetricsChanged: @escaping () -> Void = {}
    ) {
        self.audioService = audioService
        self.onStateUpdate = onStateUpdate
        self.onAudioMetricsChanged = onAudioMetricsChanged
    }

    func start() {
        registerDistributedNotificationObservers()
        if isActive {
            pollMediaState(forceIncludeArtwork: true)
            updateProgressTimer()
        }
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            pollMediaState(forceIncludeArtwork: true)
            updateProgressTimer()
        } else {
            progressSyncTimer?.invalidate()
            progressSyncTimer = nil
        }
    }

    func stop() {
        isActive = false
        progressSyncTimer?.invalidate()
        progressSyncTimer = nil
        let dnc = DistributedNotificationCenter.default()
        for token in distributedObservers {
            dnc.removeObserver(token)
        }
        distributedObservers.removeAll()
    }

    func fullStateSnapshot() -> MediaStatePayload {
        lastFullState
    }

    func executeCommand(_ command: MediaCommandType) async -> (Bool, String) {
        switch command {
        case .volUp:
            let result = await audioService.adjustOutputVolume(deltaPercent: 6)
            onAudioMetricsChanged()
            return result

        case .volDown:
            let result = await audioService.adjustOutputVolume(deltaPercent: -6)
            onAudioMetricsChanged()
            return result

        case .muteMic:
            let result = await audioService.toggleMicMute()
            onAudioMetricsChanged()
            return result

        case .playPause:
            let ok = executePlaybackScript(spotifyCmd: "playpause", musicCmd: "playpause", launchSpotifyIfClosed: true)
            scheduleImmediateRefresh()
            return (ok, ok ? "Reproducir / Pausar" : "Error controlando reproducción")

        case .next:
            let ok = executePlaybackScript(spotifyCmd: "next track", musicCmd: "next track", launchSpotifyIfClosed: false)
            scheduleImmediateRefresh()
            return (ok, ok ? "Siguiente pista" : "No hay reproductor activo")

        case .previous:
            let ok = executePlaybackScript(spotifyCmd: "previous track", musicCmd: "previous track", launchSpotifyIfClosed: false)
            scheduleImmediateRefresh()
            return (ok, ok ? "Pista anterior" : "No hay reproductor activo")
        }
    }

    private func registerDistributedNotificationObservers() {
        guard distributedObservers.isEmpty else { return }
        let dnc = DistributedNotificationCenter.default()

        let spotifyToken = dnc.addObserver(
            forName: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.pollMediaState(forceIncludeArtwork: false)
                self.updateProgressTimer()
            }
        }

        let musicToken = dnc.addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.pollMediaState(forceIncludeArtwork: false)
                self.updateProgressTimer()
            }
        }

        distributedObservers = [spotifyToken, musicToken]
    }

    private func updateProgressTimer() {
        progressSyncTimer?.invalidate()
        progressSyncTimer = nil
        guard isActive && lastFullState.isPlaying else { return }
        progressSyncTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollMediaState(forceIncludeArtwork: false)
            }
        }
    }

    private func scheduleImmediateRefresh() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self else { return }
            self.pollMediaState(forceIncludeArtwork: false)
            self.updateProgressTimer()
        }
    }

    private func pollMediaState(forceIncludeArtwork: Bool) {
        let parsed = readPlayerDescriptor(spotifyPollScript) ?? readPlayerDescriptor(appleMusicPollScript)

        guard let parsed else {
            if lastFullState != .idle {
                lastFullState = .idle
                lastBroadcastArtworkId = nil
                onStateUpdate(.idle)
                updateProgressTimer()
            }
            return
        }

        let artworkURL = parsed.artworkURL
        if artworkURL != cachedArtworkURL {
            cachedArtworkURL = artworkURL
            cachedArtworkBase64 = nil
            cachedArtworkId = artworkURL.isEmpty ? nil : Self.artworkIdentifier(for: artworkURL)
            if !artworkURL.isEmpty {
                fetchArtworkAsync(urlString: artworkURL, expectedId: cachedArtworkId)
            }
        }

        let fullState = MediaStatePayload(
            isPlaying: parsed.isPlaying,
            track: parsed.track,
            artist: parsed.artist,
            album: parsed.album,
            durationMs: max(0, parsed.durationMs),
            progressMs: max(0, parsed.progressMs),
            artworkId: cachedArtworkId,
            artworkBase64: cachedArtworkBase64
        )

        let prev = lastFullState
        let metadataChanged =
            prev.isPlaying != fullState.isPlaying ||
            prev.track != fullState.track ||
            prev.artist != fullState.artist ||
            prev.album != fullState.album ||
            prev.artworkId != fullState.artworkId ||
            abs(prev.progressMs - fullState.progressMs) >= 1500

        let newlyResolvedArtwork = (cachedArtworkBase64 != nil) && (lastBroadcastArtworkId != cachedArtworkId)

        guard forceIncludeArtwork || metadataChanged || newlyResolvedArtwork else {
            return
        }

        lastFullState = fullState

        let outbound: MediaStatePayload
        if forceIncludeArtwork || newlyResolvedArtwork {
            if cachedArtworkBase64 != nil {
                lastBroadcastArtworkId = cachedArtworkId
            }
            outbound = fullState
        } else {
            outbound = fullState.withoutInlineArtwork()
        }

        onStateUpdate(outbound)
    }

    private struct RawTrackInfo {
        let isPlaying: Bool
        let track: String
        let artist: String
        let album: String
        let durationMs: Int64
        let progressMs: Int64
        let artworkURL: String
    }

    private func readPlayerDescriptor(_ script: NSAppleScript?) -> RawTrackInfo? {
        guard let script else { return nil }
        var errorDict: NSDictionary?
        let desc = script.executeAndReturnError(&errorDict)
        guard errorDict == nil, desc.numberOfItems >= 1 else { return nil }

        let status = desc.atIndex(1)?.stringValue ?? "NOT_RUNNING"
        if status == "NOT_RUNNING" || status == "STOPPED" || desc.numberOfItems < 7 {
            return nil
        }

        let isPlaying = status.lowercased() == "playing"
        let track = desc.atIndex(2)?.stringValue ?? ""
        let artist = desc.atIndex(3)?.stringValue ?? ""
        let album = desc.atIndex(4)?.stringValue ?? ""
        let durationMs = Int64(desc.atIndex(5)?.doubleValue ?? 0.0)
        let posSeconds = desc.atIndex(6)?.doubleValue ?? 0.0
        let artworkURL = desc.atIndex(7)?.stringValue ?? ""

        return RawTrackInfo(
            isPlaying: isPlaying,
            track: track,
            artist: artist,
            album: album,
            durationMs: durationMs,
            progressMs: Int64(posSeconds * 1000.0),
            artworkURL: artworkURL
        )
    }

    private func executePlaybackScript(spotifyCmd: String, musicCmd: String, launchSpotifyIfClosed: Bool) -> Bool {
        let spotifyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty
        let musicRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty

        let source: String
        if spotifyRunning {
            source = "tell application \"Spotify\" to \(spotifyCmd)"
        } else if musicRunning {
            source = "tell application \"Music\" to \(musicCmd)"
        } else if launchSpotifyIfClosed {
            source = "tell application \"Spotify\" to activate"
        } else {
            return false
        }

        var errorDict: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&errorDict)
        return errorDict == nil
    }

    private func fetchArtworkAsync(urlString: String, expectedId: String?) {
        guard let url = URL(string: urlString) else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count <= 4 * 1024 * 1024,
                  let resized = Self.resizeToJPEGBase64(data: data, maxDimension: 240) else {
                return
            }

            await MainActor.run {
                guard let self, self.cachedArtworkURL == urlString else { return }
                self.cachedArtworkBase64 = resized
                self.lastBroadcastArtworkId = expectedId
                let updated = MediaStatePayload(
                    isPlaying: self.lastFullState.isPlaying,
                    track: self.lastFullState.track,
                    artist: self.lastFullState.artist,
                    album: self.lastFullState.album,
                    durationMs: self.lastFullState.durationMs,
                    progressMs: self.lastFullState.progressMs,
                    artworkId: expectedId,
                    artworkBase64: resized
                )
                self.lastFullState = updated
                self.onStateUpdate(updated)
            }
        }
    }

    private static func compile(_ source: String) -> NSAppleScript? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var err: NSDictionary?
        script.compileAndReturnError(&err)
        return err == nil ? script : nil
    }

    private static func artworkIdentifier(for url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return "art_" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func resizeToJPEGBase64(data: Data, maxDimension: CGFloat) -> String? {
        guard let image = NSImage(data: data) else { return nil }
        let px = Int(maxDimension)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        let targetSize = NSSize(width: maxDimension, height: maxDimension)
        bitmap.size = targetSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            return nil
        }
        return jpeg.base64EncodedString()
    }
}
