import AppKit
import SwiftUI

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.04; g = 0.52; b = 1.0
        }
        self.init(red: r, green: g, blue: b)
    }

    func toHex() -> String {
        let nsColor = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.systemBlue
        let r = Int((nsColor.redComponent * 255.0).rounded())
        let g = Int((nsColor.greenComponent * 255.0).rounded())
        let b = Int((nsColor.blueComponent * 255.0).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

enum DeckPresets {
    static let accentColors: [(name: String, hex: String)] = [
        ("Azul iOS", "#0A84FF"),
        ("Cian", "#5AC8FA"),
        ("Verde", "#30D158"),
        ("Ámbar", "#FF9F0A"),
        ("Rojo", "#FF453A"),
        ("Rosa", "#FF375F"),
        ("Púrpura", "#BF5AF2"),
        ("Índigo", "#5E5CE6"),
        ("Menta", "#66D4CF"),
        ("Blanco", "#F2F2F7")
    ]

    static let curatedSymbols: [String] = [
        "terminal.fill",
        "safari.fill",
        "music.note",
        "playpause.fill",
        "forward.end.fill",
        "backward.end.fill",
        "speaker.wave.3.fill",
        "speaker.wave.1.fill",
        "mic.slash.fill",
        "mic.fill",
        "cpu.fill",
        "bolt.fill",
        "flame.fill",
        "hammer.fill",
        "wrench.and.screwdriver.fill",
        "chevron.left.forwardslash.chevron.right",
        "arrow.triangle.branch",
        "shippingbox.fill",
        "folder.fill",
        "doc.text.fill",
        "globe",
        "message.fill",
        "envelope.fill",
        "calendar",
        "camera.fill",
        "video.fill",
        "moon.stars.fill",
        "sun.max.fill",
        "lock.fill",
        "power"
    ]
}

extension NSImage {
    static func fromBase64(_ base64: String?) -> NSImage? {
        guard let base64, let data = Data(base64Encoded: base64) else { return nil }
        return NSImage(data: data)
    }
}
