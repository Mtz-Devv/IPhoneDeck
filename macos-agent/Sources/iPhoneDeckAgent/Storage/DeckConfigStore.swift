import AppKit
import Foundation

enum IconRenderer {
    /// Extracts a macOS application bundle's icon and encodes it as a 96x96 PNG Base64 string.
    @MainActor
    static func appIconBase64(forAppPath path: String, size: CGFloat = 96) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expanded) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: expanded)
        return pngBase64(from: icon, size: size)
    }

    @MainActor
    static func pngBase64(from image: NSImage, size: CGFloat) -> String? {
        let px = Int(size)
        let targetSize = NSSize(width: size, height: size)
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
        ) else {
            return nil
        }
        bitmap.size = targetSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: targetSize), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }
        return pngData.base64EncodedString()
    }
}

@MainActor
final class DeckConfigStore {
    private let fileURL: URL

    init(storageDirectory: URL? = nil) {
        let dir: URL
        if let storageDirectory {
            dir = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = appSupport.appendingPathComponent("iPhoneDeck", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("deck_config.json")
    }

    func load() -> DeckConfigPayload {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(DeckConfigPayload.self, from: data),
           !decoded.pages.isEmpty {
            return hydrateIcons(decoded)
        }
        let defaults = hydrateIcons(DeckConfigPayload.defaultConfig())
        writeHydrated(defaults)
        return defaults
    }

    @discardableResult
    func save(_ config: DeckConfigPayload) -> DeckConfigPayload {
        let hydrated = hydrateIcons(config)
        writeHydrated(hydrated)
        return hydrated
    }

    private func writeHydrated(_ hydrated: DeckConfigPayload) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(hydrated)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            fputs("[DeckConfigStore] Failed to save config: \(error)\n", stderr)
        }
    }

    /// Populates `iconBase64` only for `.appIcon` buttons (macOS `.app` icons).
    /// `.sfSymbol` buttons render natively on iOS via `Image(systemName:)` without PNG round-tripping.
    func hydrateIcons(_ config: DeckConfigPayload) -> DeckConfigPayload {
        var copy = config
        for pIdx in copy.pages.indices {
            for bIdx in copy.pages[pIdx].buttons.indices {
                var button = copy.pages[pIdx].buttons[bIdx]
                switch button.iconType {
                case .appIcon:
                    if let appPath = button.action.appPath, !appPath.isEmpty {
                        let needsRefresh = (button.iconBase64 == nil) || (button.iconSourcePath != appPath)
                        if needsRefresh, let rendered = IconRenderer.appIconBase64(forAppPath: appPath) {
                            button.iconBase64 = rendered
                            button.iconSourcePath = appPath
                        }
                    }
                case .sfSymbol:
                    button.iconBase64 = nil
                    button.iconSourcePath = button.iconName.map { "sf:\($0)" }
                }
                copy.pages[pIdx].buttons[bIdx] = button
            }
        }
        return copy
    }
}
