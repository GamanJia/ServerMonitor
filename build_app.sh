#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ServerMonitor"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "[1/4] Compiling release binary (Apple Silicon native, zero third-party deps)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [ ! -f "$BIN_PATH" ]; then
  echo "Error: release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "[2/4] Generating native macOS app icon..."
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

func renderIcon(px: Int) -> Data? {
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
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let size = CGFloat(px)
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let radius = size * 0.22

    let path = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)
    let grad = NSGradient(
        starting: NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.24, alpha: 1.0),
        ending: NSColor(calibratedRed: 0.04, green: 0.29, blue: 0.36, alpha: 1.0)
    )
    grad?.draw(in: path, angle: -45)

    // Subtle border highlight
    NSColor.white.withAlphaComponent(0.18).setStroke()
    path.lineWidth = max(1, size * 0.015)
    path.stroke()

    // Draw 3 sleek server rack blades with status LEDs & telemetry bars
    let bladeW = size * 0.56
    let bladeH = size * 0.12
    let bladeX = (size - bladeW) / 2.0
    let ys: [CGFloat] = [size * 0.62, size * 0.44, size * 0.26]
    let fills: [CGFloat] = [0.72, 0.48, 0.88]
    let colors: [NSColor] = [
        NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.62, alpha: 1.0),
        NSColor(calibratedRed: 0.24, green: 0.72, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 0.98, green: 0.65, blue: 0.22, alpha: 1.0)
    ]

    for i in 0..<3 {
        let br = NSRect(x: bladeX, y: ys[i], width: bladeW, height: bladeH)
        let bp = NSBezierPath(roundedRect: br, xRadius: bladeH * 0.28, yRadius: bladeH * 0.28)
        NSColor.white.withAlphaComponent(0.12).setFill()
        bp.fill()

        // Status LED dot
        let ledSize = bladeH * 0.36
        let ledRect = NSRect(x: br.minX + bladeH * 0.32, y: br.midY - ledSize / 2.0, width: ledSize, height: ledSize)
        colors[i].setFill()
        NSBezierPath(ovalIn: ledRect).fill()

        // Telemetry bar
        let barX = ledRect.maxX + bladeH * 0.32
        let barMaxW = br.maxX - barX - bladeH * 0.32
        let barH = bladeH * 0.26
        let barTrack = NSRect(x: barX, y: br.midY - barH / 2.0, width: barMaxW, height: barH)
        NSColor.white.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: barTrack, xRadius: barH / 2, yRadius: barH / 2).fill()

        let barFill = NSRect(x: barX, y: br.midY - barH / 2.0, width: barMaxW * fills[i], height: barH)
        colors[i].setFill()
        NSBezierPath(roundedRect: barFill, xRadius: barH / 2, yRadius: barH / 2).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

for (px, filename) in sizes {
    if let png = renderIcon(px: px) {
        try? png.write(to: outDir.appendingPathComponent(filename))
    }
}
SWIFT

echo "[3/4] Assembling $APP_NAME.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true
fi
rm -rf "$(dirname "$ICONSET_DIR")"

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>ServerMonitor</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.gamanjia.ServerMonitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ServerMonitor</string>
    <key>CFBundleDisplayName</key>
    <string>ServerMonitor</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.2.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
PLIST

echo "[4/4] Ad-hoc signing $APP_NAME.app..."
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Done! Built: $APP_BUNDLE"
