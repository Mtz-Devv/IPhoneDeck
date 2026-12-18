#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "Building iPhoneDeckAgent (release)..."
swift build -c release

APP_DIR="$SCRIPT_DIR/iPhoneDeckAgent.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$SCRIPT_DIR/.build/release/iPhoneDeckAgent" "$APP_DIR/Contents/MacOS/iPhoneDeckAgent"
cp "$SCRIPT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"

# Generate crisp native AppIcon.icns for Finder & System Settings permissions list
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT' 2>/dev/null || true
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]
let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    guard let rep = NSBitmapImageRep(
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
    ) else { continue }
    let s = CGFloat(px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.08
    let bgRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.22, yRadius: s * 0.22)
    NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0).setFill()
    bgPath.fill()

    NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.90).setStroke()
    bgPath.lineWidth = max(1.0, s * 0.025)
    bgPath.stroke()

    let cols = 3, rows = 2
    let gridW = s * 0.58
    let gridH = s * 0.38
    let gap = s * 0.045
    let cellW = (gridW - gap * CGFloat(cols - 1)) / CGFloat(cols)
    let cellH = (gridH - gap * CGFloat(rows - 1)) / CGFloat(rows)
    let startX = (s - gridW) / 2.0
    let startY = (s - gridH) / 2.0
    let colors: [NSColor] = [
        NSColor(calibratedRed: 0.04, green: 0.52, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 1.0),
        NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.04, alpha: 1.0),
        NSColor(calibratedRed: 0.75, green: 0.35, blue: 0.95, alpha: 1.0),
        NSColor(calibratedRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)
    ]
    for r in 0..<rows {
        for c in 0..<cols {
            let idx = r * cols + c
            let rect = NSRect(
                x: startX + CGFloat(c) * (cellW + gap),
                y: startY + CGFloat(rows - 1 - r) * (cellH + gap),
                width: cellW,
                height: cellH
            )
            let tile = NSBezierPath(roundedRect: rect, xRadius: s * 0.045, yRadius: s * 0.045)
            colors[idx % colors.count].setFill()
            tile.fill()
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
    }
}
SWIFT

if command -v iconutil >/dev/null 2>&1 && [ -f "$ICONSET_DIR/icon_128x128.png" ]; then
    iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns" 2>/dev/null || true
fi
rm -rf "$(dirname "$ICONSET_DIR")"

# Prefer a stable local Developer/Self-Signed identity (via IPHONEDECK_CODESIGN_IDENTITY) so TCC Accessibility permissions persist across rebuilds; fall back to ad-hoc with explicit identifier.
SIGN_IDENTITY="${IPHONEDECK_CODESIGN_IDENTITY:--}"
codesign --force --deep --identifier "dev.iphonedeck.macos-agent" --sign "$SIGN_IDENTITY" "$APP_DIR" 2>/dev/null || true

echo "Built $APP_DIR successfully."
echo "Run with: open \"$APP_DIR\""
