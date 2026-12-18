import CryptoKit
import SwiftUI
import UIKit

enum OledTheme {
    static let background = Color.black
    static let cardSurface = Color(red: 0.055, green: 0.06, blue: 0.075)
    static let cardElevated = Color(red: 0.085, green: 0.095, blue: 0.12)
    static let borderSubtle = Color.white.opacity(0.08)
    static let borderAccent = Color.white.opacity(0.16)

    static let accentBlue = Color(hex: "#0A84FF")
    static let accentCyan = Color(hex: "#5AC8FA")
    static let accentGreen = Color(hex: "#30D158")
    static let accentAmber = Color(hex: "#FF9F0A")
    static let accentRed = Color(hex: "#FF453A")
    static let accentPurple = Color(hex: "#BF5AF2")
    static let nightCrimson = Color(hex: "#FF3B30")
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.04; g = 0.52; b = 1.0
        }
        self.init(red: r, green: g, blue: b)
    }
}

/// Thread-safe Base64 -> `UIImage` decoder backed by SHA-256 keyed `NSCache` for smooth 120Hz ProMotion scrolling.
@MainActor
enum Base64ImageCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 80
        return c
    }()

    static func image(forBase64 base64: String?) -> UIImage? {
        guard let base64, !base64.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(base64.utf8))
        let key = digest.prefix(8).map { String(format: "%02x", $0) }.joined() as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let data = Data(base64Encoded: base64),
              let img = UIImage(data: data) else {
            return nil
        }
        cache.setObject(img, forKey: key)
        return img
    }
}

/// Subtle periodic pixel-shift (±3 pt every 60 seconds) to protect iPhone 15 Pro Super Retina XDR OLED pixels during StandBy dock use.
struct OledPixelShiftModifier: ViewModifier {
    let enabled: Bool
    @State private var step: Int = 0
    private let offsets: [(CGFloat, CGFloat)] = [
        (0, 0), (2, 1), (3, -1), (1, -2), (-2, -2), (-3, 0), (-2, 2), (1, 2)
    ]

    func body(content: Content) -> some View {
        let current = enabled ? offsets[step % offsets.count] : (0, 0)
        content
            .offset(x: current.0, y: current.1)
            .animation(.easeInOut(duration: 1.2), value: step)
            .task(id: enabled) {
                guard enabled else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                    step += 1
                }
            }
    }
}

extension View {
    func oledPixelShift(enabled: Bool = true) -> some View {
        modifier(OledPixelShiftModifier(enabled: enabled))
    }
}
