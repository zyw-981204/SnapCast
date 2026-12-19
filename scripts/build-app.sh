#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="SnapCast"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SIGN_IDENTITY="${SNAPCAST_SIGN_IDENTITY:--}"
UNIVERSAL=false

for arg in "$@"; do
  case "$arg" in
    --universal)
      UNIVERSAL=true
      ;;
    -h|--help)
      echo "Usage: $0 [--universal]"
      echo "  --universal  Build arm64 + x86_64 release binaries and combine with lipo"
      echo "Env:"
      echo "  SNAPCAST_SIGN_IDENTITY  Code signing identity (default: '-' ad-hoc)"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/snapcast-build.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cd "$ROOT_DIR"

echo "==> Preparing bundle directory: $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

if [[ "$UNIVERSAL" == true ]]; then
  echo "==> Building release binary for arm64..."
  swift build -c release --arch arm64
  ARM64_BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
  ARM64_BIN="$ARM64_BIN_DIR/$APP_NAME"

  echo "==> Building release binary for x86_64..."
  swift build -c release --arch x86_64
  X86_BIN_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"
  X86_BIN="$X86_BIN_DIR/$APP_NAME"

  echo "==> Combining arm64 + x86_64 via lipo..."
  lipo -create "$ARM64_BIN" "$X86_BIN" -output "$MACOS_DIR/$APP_NAME"
else
  echo "==> Building native release binary..."
  swift build -c release
  NATIVE_BIN_DIR="$(swift build -c release --show-bin-path)"
  cp "$NATIVE_BIN_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
fi

chmod +x "$MACOS_DIR/$APP_NAME"
echo "==> Binary architecture info:"
lipo -info "$MACOS_DIR/$APP_NAME"

echo "==> Generating AppIcon.icns..."
ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

ICON_GENERATOR="$TMP_DIR/generate_icon.swift"
cat > "$ICON_GENERATOR" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let iconsetPath = CommandLine.arguments[1]
let specs: [(name: String, size: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // Outer macOS icon inset + rounded squircle background
    let inset = s * 0.08
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.225
    let cardPath = CGPath(
        roundedRect: cardRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    // Deep sapphire-to-electric-indigo gradient
    let gradientColors = [
        CGColor(red: 0.08, green: 0.14, blue: 0.30, alpha: 1.0),
        CGColor(red: 0.14, green: 0.31, blue: 0.68, alpha: 1.0),
        CGColor(red: 0.12, green: 0.56, blue: 0.84, alpha: 1.0),
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.58, 1.0]
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: locations) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: cardRect.minX, y: cardRect.minY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
            options: []
        )
    }

    // Subtle radial top highlight
    let glowColors = [
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24),
        CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: s * 0.32, y: s * 0.78),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.32, y: s * 0.78),
            endRadius: s * 0.55,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle inner rim highlight
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp white viewfinder corner brackets
    let vfMargin = s * 0.255
    let vfRect = CGRect(x: vfMargin, y: vfMargin, width: s - vfMargin * 2, height: s - vfMargin * 2)
    let arm = vfRect.width * 0.27
    let strokeW = max(1.4, s * 0.056)

    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.setLineWidth(strokeW)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Bottom-left bracket
    ctx.move(to: CGPoint(x: vfRect.minX, y: vfRect.minY + arm))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.minX + arm, y: vfRect.minY))

    // Bottom-right bracket
    ctx.move(to: CGPoint(x: vfRect.maxX - arm, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.minY + arm))

    // Top-left bracket
    ctx.move(to: CGPoint(x: vfRect.minX, y: vfRect.maxY - arm))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.minX + arm, y: vfRect.maxY))

    // Top-right bracket
    ctx.move(to: CGPoint(x: vfRect.maxX - arm, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY - arm))
    ctx.strokePath()
    ctx.restoreGState()

    // Central lens ring
    let ringRadius = s * 0.135
    let ringRect = CGRect(
        x: s * 0.5 - ringRadius,
        y: s * 0.5 - ringRadius,
        width: ringRadius * 2,
        height: ringRadius * 2
    )
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.88))
    ctx.setLineWidth(max(1.2, s * 0.04))
    ctx.strokeEllipse(in: ringRect)
    ctx.restoreGState()

    // Coral-crimson recording dot in center
    let dotRadius = s * 0.068
    let dotRect = CGRect(
        x: s * 0.5 - dotRadius,
        y: s * 0.5 - dotRadius,
        width: dotRadius * 2,
        height: dotRadius * 2
    )
    ctx.saveGState()
    ctx.setFillColor(CGColor(red: 0.98, green: 0.25, blue: 0.33, alpha: 1.0))
    ctx.fillEllipse(in: dotRect)
    ctx.restoreGState()

    return ctx.makeImage()
}

for spec in specs {
    guard let image = renderIcon(size: spec.size) else {
        fputs("Failed to render \(spec.name)\n", stderr)
        exit(1)
    }
    let outURL = URL(fileURLWithPath: iconsetPath).appendingPathComponent(spec.name)
    guard let dest = CGImageDestinationCreateWithURL(
        outURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fputs("Failed to create PNG destination for \(spec.name)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        fputs("Failed to finalize PNG for \(spec.name)\n", stderr)
        exit(1)
    }
}
SWIFT

swift "$ICON_GENERATOR" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

echo "==> Writing Contents/Info.plist..."
cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>SnapCast</string>
    <key>CFBundleExecutable</key>
    <string>SnapCast</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>uno.zywcly.snapcast</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SnapCast</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.2.0</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SnapCast 需要屏幕录制权限以进行区域截图、窗口吸附、离线文字识别（OCR）和高清录屏。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>SnapCast 需要麦克风权限以在 MP4 录屏时同步录入解说人声。</string>
    <key>NSCameraUsageDescription</key>
    <string>SnapCast 仅在你主动开启「摄像头画中画」录屏时访问摄像头，数据全程留在本地。</string>
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist"

echo "==> Signing $APP_DIR with identity: $SIGN_IDENTITY"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP_DIR"
else
  codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$APP_DIR"
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "==> Done! Packaged app at: $APP_DIR"
