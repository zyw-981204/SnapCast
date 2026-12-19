import CoreGraphics
import CoreImage
import Foundation

/// Curated studio backdrop presets for Instant Beautify / Presentation Mode.
public enum BeautifyBackdropPreset: String, CaseIterable, Sendable, Codable {
    case ocean
    case sunset
    case aurora
    case midnight
    case paper
    case autoDominant
    case transparent

    public var displayName: String {
        switch self {
        case .ocean: return "蔚蓝"
        case .sunset: return "晚霞"
        case .aurora: return "极光"
        case .midnight: return "午夜"
        case .paper: return "素纸"
        case .autoDominant: return "智能取色"
        case .transparent: return "透明"
        }
    }

    /// Preview gradient stop colors used by preset swatch chips in the Beautify popover UI.
    public var previewColors: [RGBAColor] {
        switch self {
        case .ocean:
            return [
                RGBAColor(r: 0.14, g: 0.36, b: 0.96),
                RGBAColor(r: 0.08, g: 0.68, b: 0.88),
                RGBAColor(r: 0.34, g: 0.85, b: 0.94)
            ]
        case .sunset:
            return [
                RGBAColor(r: 0.98, g: 0.43, b: 0.36),
                RGBAColor(r: 0.96, g: 0.29, b: 0.54),
                RGBAColor(r: 0.56, g: 0.28, b: 0.92)
            ]
        case .aurora:
            return [
                RGBAColor(r: 0.10, g: 0.78, b: 0.64),
                RGBAColor(r: 0.24, g: 0.48, b: 0.96),
                RGBAColor(r: 0.60, g: 0.32, b: 0.95)
            ]
        case .midnight:
            return [
                RGBAColor(r: 0.08, g: 0.10, b: 0.16),
                RGBAColor(r: 0.14, g: 0.18, b: 0.29),
                RGBAColor(r: 0.22, g: 0.26, b: 0.42)
            ]
        case .paper:
            return [
                RGBAColor(r: 0.95, g: 0.96, b: 0.98),
                RGBAColor(r: 0.91, g: 0.93, b: 0.96),
                RGBAColor(r: 0.86, g: 0.89, b: 0.94)
            ]
        case .autoDominant:
            return [
                RGBAColor(r: 0.20, g: 0.44, b: 1.0),
                RGBAColor(r: 0.60, g: 0.34, b: 0.96),
                RGBAColor(r: 0.96, g: 0.56, b: 0.30)
            ]
        case .transparent:
            return [
                RGBAColor(r: 0.85, g: 0.85, b: 0.85),
                RGBAColor(r: 0.65, g: 0.65, b: 0.65)
            ]
        }
    }
}

/// Output canvas framing ratio for `BeautifyRenderer`.
public enum BeautifyAspectRatio: String, CaseIterable, Sendable, Codable {
    case auto
    case ratio16x9
    case ratio4x3
    case square

    public var displayName: String {
        switch self {
        case .auto: return "自动"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .square: return "1:1"
        }
    }

    public var targetWidthOverHeight: CGFloat? {
        switch self {
        case .auto: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .square: return 1.0
        }
    }
}

/// Configuration for CleanShot-grade procedural presentation beautification.
public struct BeautifyConfig: Sendable, Equatable, Codable {
    public var preset: BeautifyBackdropPreset
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public var shadowIntensity: CGFloat
    public var aspectRatio: BeautifyAspectRatio
    public var showWindowChrome: Bool

    public init(
        preset: BeautifyBackdropPreset = .ocean,
        padding: CGFloat = 44,
        cornerRadius: CGFloat = 14,
        shadowIntensity: CGFloat = 0.38,
        aspectRatio: BeautifyAspectRatio = .auto,
        showWindowChrome: Bool = false
    ) {
        self.preset = preset
        self.padding = max(0, padding)
        self.cornerRadius = max(0, cornerRadius)
        self.shadowIntensity = min(max(shadowIntensity, 0.0), 1.0)
        self.aspectRatio = aspectRatio
        self.showWindowChrome = showWindowChrome
    }
}

private struct SendableBeautifyCIContext: @unchecked Sendable {
    let context: CIContext
}

/// Procedural CoreGraphics + CoreImage presentation renderer (zero bundled assets, `< 25ms`).
/// Adds curated gradients (or `CIAreaAverage` auto-dominant harmonization), rounded corners,
/// realistic multi-layer drop shadows, 1px glass inner rim, and optional synthetic macOS traffic-light chrome.
public enum BeautifyRenderer {
    private static let sharedCIContext: SendableBeautifyCIContext = {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return SendableBeautifyCIContext(
            context: CIContext(options: [
                .workingColorSpace: colorSpace,
                .outputColorSpace: colorSpace,
                .useSoftwareRenderer: false
            ])
        )
    }()

    /// Renders `image` onto a beautified studio canvas using `config`.
    public static func render(image: CGImage, config: BeautifyConfig) -> CGImage? {
        render(image: image, config: config, scale: 1.0)
    }

    /// Renders `image` onto a beautified studio canvas scaling padding/radius/chrome by `scale`.
    public static func render(image: CGImage, config: BeautifyConfig, scale: CGFloat) -> CGImage? {
        guard image.width >= 2, image.height >= 2 else { return nil }
        let s = max(scale, 0.5)

        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let chromeHeight: CGFloat = config.showWindowChrome ? (28.0 * s).rounded() : 0.0
        let cardW = imgW
        let cardH = imgH + chromeHeight
        let pad = (max(0, config.padding) * s).rounded()

        var canvasW = cardW + pad * 2.0
        var canvasH = cardH + pad * 2.0

        // Expand shorter axis to honor requested aspect ratio without cropping the screenshot
        if let targetRatio = config.aspectRatio.targetWidthOverHeight {
            let currentRatio = canvasW / max(canvasH, 1.0)
            if currentRatio < targetRatio {
                canvasW = (canvasH * targetRatio).rounded(.up)
            } else if currentRatio > targetRatio {
                canvasH = (canvasW / targetRatio).rounded(.up)
            }
        }

        let outW = max(2, Int(canvasW.rounded()))
        let outH = max(2, Int(canvasH.rounded()))
        let canvasRect = CGRect(x: 0, y: 0, width: outW, height: outH)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // 1. Draw backdrop gradient (or leave alpha-0 for `.transparent`)
        if config.preset != .transparent {
            let stops: [RGBAColor]
            if config.preset == .autoDominant {
                stops = harmonizedDominantGradient(from: image)
            } else {
                stops = config.preset.previewColors
            }
            drawStudioBackdrop(stops: stops, in: canvasRect, colorSpace: colorSpace, ctx: ctx)
        }

        // 2. Centered card rect
        let cardOriginX = ((CGFloat(outW) - cardW) * 0.5).rounded()
        let cardOriginY = ((CGFloat(outH) - cardH) * 0.5).rounded()
        let cardRect = CGRect(x: cardOriginX, y: cardOriginY, width: cardW, height: cardH)

        let maxRadius = min(cardW, cardH) * 0.45
        let radius = min(max(0, config.cornerRadius * s), maxRadius)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // 3. Multi-layer realistic macOS drop shadow
        let shadowAmt = min(max(config.shadowIntensity, 0.0), 1.0)
        if shadowAmt > 0.01 {
            // Layer A: soft ambient spread shadow
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -12.0 * s),
                blur: 32.0 * s,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: Double(shadowAmt) * 0.85)
            )
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0))
            ctx.addPath(cardPath)
            ctx.fillPath()
            ctx.restoreGState()

            // Layer B: tighter contact grounding shadow
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -3.0 * s),
                blur: 9.0 * s,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: Double(shadowAmt) * 0.65)
            )
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0))
            ctx.addPath(cardPath)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 4. Clipped screenshot + optional synthetic macOS titlebar chrome
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        let imageDrawRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: imgW, height: imgH)
        ctx.draw(image, in: imageDrawRect)

        if config.showWindowChrome && chromeHeight > 0 {
            let chromeRect = CGRect(
                x: cardRect.minX,
                y: cardRect.maxY - chromeHeight,
                width: cardW,
                height: chromeHeight
            )
            drawSyntheticWindowChrome(in: chromeRect, image: image, scale: s, ctx: ctx)
        }
        ctx.restoreGState()

        // 5. Crisp 1px subtle glass inner rim
        ctx.saveGState()
        let rimInset = 0.5 * s
        let rimRect = cardRect.insetBy(dx: rimInset, dy: rimInset)
        let rimRadius = max(0, radius - rimInset)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: rimRadius, cornerHeight: rimRadius, transform: nil)
        let rimAlpha = (config.preset == .paper) ? 0.14 : 0.24
        let rimColor = (config.preset == .paper)
            ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: rimAlpha)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: rimAlpha)
        ctx.setStrokeColor(rimColor)
        ctx.setLineWidth(1.0 * s)
        ctx.addPath(rimPath)
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage()
    }

    // MARK: - Backdrop & Chrome Helpers

    private static func drawStudioBackdrop(
        stops: [RGBAColor],
        in rect: CGRect,
        colorSpace: CGColorSpace,
        ctx: CGContext
    ) {
        guard !stops.isEmpty else { return }
        let cgColors = stops.map(\.cgColor) as CFArray
        let locations: [CGFloat]
        if stops.count == 1 {
            locations = [0.0]
        } else {
            let denom = CGFloat(stops.count - 1)
            locations = (0..<stops.count).map { CGFloat($0) / denom }
        }

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: locations) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.minX, y: rect.maxY),
                end: CGPoint(x: rect.maxX, y: rect.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Subtle soft radial ambient bloom in upper-left for studio depth
        let bloomColors = [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.16),
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0)
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: bloomColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: rect.minX + rect.width * 0.22, y: rect.minY + rect.height * 0.78)
            let maxR = hypot(rect.width, rect.height) * 0.65
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: maxR,
                options: []
            )
        }
    }

    /// Computes a rich 3-stop studio gradient harmonized from the input image's `CIAreaAverage` color.
    private static func harmonizedDominantGradient(from image: CGImage) -> [RGBAColor] {
        let ciImage = CIImage(cgImage: image)
        let extent = ciImage.extent
        var avgR: Double = 0.22
        var avgG: Double = 0.44
        var avgB: Double = 0.90

        if let filter = CIFilter(name: "CIAreaAverage") {
            filter.setValue(ciImage, forKey: kCIInputImageKey)
            filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
            if let output = filter.outputImage {
                var pixel: [UInt8] = [0, 0, 0, 0]
                let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                sharedCIContext.context.render(
                    output,
                    toBitmap: &pixel,
                    rowBytes: 4,
                    bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                    format: .RGBA8,
                    colorSpace: cs
                )
                avgR = Double(pixel[0]) / 255.0
                avgG = Double(pixel[1]) / 255.0
                avgB = Double(pixel[2]) / 255.0
            }
        }

        // Convert to HSB so even monochrome/white/black screenshots get an elegant, balanced backdrop
        let (h, sat, bri) = rgbToHSB(r: avgR, g: avgG, b: avgB)
        let effectiveHue = sat < 0.08 ? 0.61 : h // fallback subtle indigo-blue for pure gray/white screenshots
        let effectiveSat = min(max(sat * 1.15, 0.28), 0.78)
        let midBri = min(max(bri, 0.36), 0.72)

        let stop1 = hsbToRGB(
            h: (effectiveHue - 0.05).truncatingRemainder(dividingBy: 1.0) + (effectiveHue < 0.05 ? 1.0 : 0.0),
            s: min(effectiveSat + 0.12, 0.85),
            b: max(midBri - 0.14, 0.18)
        )
        let stop2 = hsbToRGB(h: effectiveHue, s: effectiveSat, b: midBri)
        let stop3 = hsbToRGB(
            h: (effectiveHue + 0.07).truncatingRemainder(dividingBy: 1.0),
            s: max(effectiveSat - 0.08, 0.20),
            b: min(midBri + 0.18, 0.92)
        )
        return [stop1, stop2, stop3]
    }

    private static func drawSyntheticWindowChrome(
        in rect: CGRect,
        image: CGImage,
        scale: CGFloat,
        ctx: CGContext
    ) {
        // Choose dark or light titlebar tone matching the screenshot's top luminance
        let isDarkSource = sampleIsDark(image: image)
        let barFill = isDarkSource
            ? CGColor(srgbRed: 0.15, green: 0.16, blue: 0.19, alpha: 1.0)
            : CGColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1.0)
        let dividerColor = isDarkSource
            ? CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09)
            : CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.08)

        ctx.setFillColor(barFill)
        ctx.fill(rect)

        ctx.setFillColor(dividerColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(1.0, 1.0 * scale)))

        // Classic macOS traffic-light dots
        let dotDiameter = 11.0 * scale
        let dotSpacing = 19.0 * scale
        let startX = rect.minX + 14.0 * scale
        let centerY = rect.midY
        let dotColors: [CGColor] = [
            CGColor(srgbRed: 1.000, green: 0.373, blue: 0.337, alpha: 1.0), // #FF5F56
            CGColor(srgbRed: 1.000, green: 0.741, blue: 0.180, alpha: 1.0), // #FFBD2E
            CGColor(srgbRed: 0.153, green: 0.788, blue: 0.247, alpha: 1.0)  // #27C93F
        ]
        for (idx, color) in dotColors.enumerated() {
            let cx = startX + CGFloat(idx) * dotSpacing
            let dotRect = CGRect(
                x: cx - dotDiameter * 0.5,
                y: centerY - dotDiameter * 0.5,
                width: dotDiameter,
                height: dotDiameter
            )
            ctx.setFillColor(color)
            ctx.fillEllipse(in: dotRect)
        }
    }

    private static func sampleIsDark(image: CGImage) -> Bool {
        guard let color = AnnotationRenderer.pixelColor(
            in: image,
            atLocalPoint: CGPoint(x: CGFloat(image.width) * 0.5, y: max(0, CGFloat(image.height) - 2.0)),
            screenSize: CGSize(width: CGFloat(image.width), height: CGFloat(image.height)),
            backingScale: 1.0
        ) else {
            return true
        }
        return color.relativeLuminance < 0.45
    }

    private static func rgbToHSB(r: Double, g: Double, b: Double) -> (h: Double, s: Double, b: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        let bri = maxC
        let sat = maxC > 0.0001 ? (delta / maxC) : 0.0
        var hue = 0.0
        if delta > 0.0001 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == g {
                hue = (b - r) / delta + 2.0
            } else {
                hue = (r - g) / delta + 4.0
            }
            hue /= 6.0
            if hue < 0 { hue += 1.0 }
        }
        return (hue, sat, bri)
    }

    private static func hsbToRGB(h: Double, s: Double, b: Double) -> RGBAColor {
        let hh = ((h.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0) * 6.0
        let sector = Int(floor(hh)) % 6
        let f = hh - floor(hh)
        let p = b * (1.0 - s)
        let q = b * (1.0 - f * s)
        let t = b * (1.0 - (1.0 - f) * s)
        switch sector {
        case 0: return RGBAColor(r: b, g: t, b: p)
        case 1: return RGBAColor(r: q, g: b, b: p)
        case 2: return RGBAColor(r: p, g: b, b: t)
        case 3: return RGBAColor(r: p, g: q, b: b)
        case 4: return RGBAColor(r: t, g: p, b: b)
        default: return RGBAColor(r: b, g: p, b: q)
        }
    }
}
