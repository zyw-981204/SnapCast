import AppKit
import CoreGraphics
import CoreMedia
import CoreText
import Foundation
import ImageIO
import SnapCastCore
import UniformTypeIdentifiers

// MARK: - Headless Smoke Test Runner

enum SmokeTestError: LocalizedError {
    case checkFailed(String)

    var errorDescription: String? {
        switch self {
        case .checkFailed(let detail):
            return detail
        }
    }
}

private func runSmokeTests() async throws {
    // 1. SnapCastSettings + CoordinateMapper
    let settings = SnapCastSettings()
    guard !settings.saveDirectoryPath.isEmpty,
          settings.defaultRecordingFormat == .mp4,
          settings.mp4FPS == 30,
          settings.gifFPS == 12 else {
        throw SmokeTestError.checkFailed("SnapCastSettings default validation failed")
    }
    let dims = CoordinateMapper.evenDimensions(for: CGSize(width: 333.3, height: 199.7), scale: 2.0)
    guard dims.width >= 2, dims.height >= 2, dims.width % 2 == 0, dims.height % 2 == 0 else {
        throw SmokeTestError.checkFailed("CoordinateMapper.evenDimensions returned odd/invalid size: \(dims)")
    }
    print("[PASS] SnapCastSettings & CoordinateMapper (evenDimensions=\(dims.width)x\(dims.height))")

    // 2. AnnotationRenderer (shapes + pixel-destroying mosaic)
    let baseImage = try makeSplitColorImage(width: 240, height: 160)
    let cropRect = CGRect(x: 0, y: 0, width: 240, height: 160)
    let mosaicItem = AnnotationItem(
        tool: .mosaic,
        rect: CGRect(x: 80, y: 40, width: 80, height: 80),
        mosaicScale: 16
    )
    let rectItem = AnnotationItem(
        tool: .rect,
        rect: CGRect(x: 16, y: 16, width: 60, height: 40),
        color: RGBAColor(r: 1, g: 0.2, b: 0.2),
        lineWidth: 3
    )
    let stepItem = AnnotationItem(
        tool: .stepNumber,
        rect: CGRect(x: 180, y: 100, width: 28, height: 28),
        color: RGBAColor(r: 0.2, g: 0.5, b: 1.0),
        stepNumber: 1
    )

    guard let rendered = AnnotationRenderer.render(
        baseImage: baseImage,
        cropRectLocal: cropRect,
        screenSize: CGSize(width: 240, height: 160),
        backingScale: 1.0,
        annotations: [mosaicItem, rectItem, stepItem]
    ) else {
        throw SmokeTestError.checkFailed("AnnotationRenderer.render returned nil")
    }

    guard rendered.width == 240, rendered.height == 160 else {
        throw SmokeTestError.checkFailed("Unexpected rendered dimensions: \(rendered.width)x\(rendered.height)")
    }

    let beforeBytes = try extractRGBABytes(from: baseImage)
    let afterBytes = try extractRGBABytes(from: rendered)
    var changedPixelsInMosaic = 0
    for y in 44..<116 {
        for x in 84..<156 {
            let idx = (y * 240 + x) * 4
            if beforeBytes[idx] != afterBytes[idx]
                || beforeBytes[idx + 1] != afterBytes[idx + 1]
                || beforeBytes[idx + 2] != afterBytes[idx + 2] {
                changedPixelsInMosaic += 1
            }
        }
    }
    guard changedPixelsInMosaic > 100 else {
        throw SmokeTestError.checkFailed("Mosaic did not mutate enough pixels (\(changedPixelsInMosaic))")
    }
    print("[PASS] AnnotationRenderer (240x160, mosaic mutated \(changedPixelsInMosaic) pixels)")

    // 3. PauseTimeline (pause/resume PTS monotonicity)
    var timeline = PauseTimeline()
    let t0 = CMTime(seconds: 100.0, preferredTimescale: 600)
    let t1 = CMTime(seconds: 101.5, preferredTimescale: 600)
    let tPause = CMTime(seconds: 102.0, preferredTimescale: 600)
    let tDuringPause = CMTime(seconds: 104.0, preferredTimescale: 600)
    let tResume = CMTime(seconds: 107.0, preferredTimescale: 600)
    let tAfterResume = CMTime(seconds: 108.5, preferredTimescale: 600)

    guard let adj0 = timeline.adjust(sampleTime: t0), abs(CMTimeGetSeconds(adj0) - 0.0) < 0.001,
          let adj1 = timeline.adjust(sampleTime: t1), abs(CMTimeGetSeconds(adj1) - 1.5) < 0.001 else {
        throw SmokeTestError.checkFailed("PauseTimeline pre-pause adjustment mismatch")
    }
    timeline.pause(at: tPause)
    guard timeline.isPaused, timeline.adjust(sampleTime: tDuringPause) == nil else {
        throw SmokeTestError.checkFailed("PauseTimeline failed to drop sample during pause")
    }
    timeline.resume(at: tResume)
    guard !timeline.isPaused,
          let adj2 = timeline.adjust(sampleTime: tAfterResume),
          abs(CMTimeGetSeconds(adj2) - 3.5) < 0.01,
          CMTimeCompare(adj2, adj1) > 0 else {
        throw SmokeTestError.checkFailed("PauseTimeline post-resume PTS mismatch")
    }
    let elapsed = timeline.elapsedSeconds(at: tAfterResume)
    guard abs(elapsed - 3.5) < 0.02 else {
        throw SmokeTestError.checkFailed("PauseTimeline elapsedSeconds expected ~3.5, got \(elapsed)")
    }
    print(String(format: "[PASS] PauseTimeline (adjusted post-resume PTS=%.2fs, elapsed=%.2fs)", CMTimeGetSeconds(adj2), elapsed))

    // 4. GifFrameEncoder (2-frame native ImageIO GIF)
    let tempGifURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("snapcast-smoke-\(UUID().uuidString).gif")
    defer { try? FileManager.default.removeItem(at: tempGifURL) }

    let gifEncoder = GifFrameEncoder(outputURL: tempGifURL, fps: 12, maxWidth: 960)
    let frame1 = try makeSolidImage(width: 160, height: 120, r: 0.9, g: 0.2, b: 0.2)
    let frame2 = try makeSolidImage(width: 160, height: 120, r: 0.1, g: 0.7, b: 0.4)
    try gifEncoder.appendFrame(frame1)
    try gifEncoder.appendFrame(frame2)
    let finalizedURL = try gifEncoder.finalize()

    guard let gifSource = CGImageSourceCreateWithURL(finalizedURL as CFURL, nil) else {
        throw SmokeTestError.checkFailed("CGImageSource could not open generated GIF")
    }
    let gifFrameCount = CGImageSourceGetCount(gifSource)
    let gifType = CGImageSourceGetType(gifSource) as String?
    guard gifFrameCount == 2, gifType == UTType.gif.identifier else {
        throw SmokeTestError.checkFailed("Invalid GIF output: frames=\(gifFrameCount), type=\(gifType ?? "nil")")
    }
    print("[PASS] GifFrameEncoder (2-frame native ImageIO GIF verified: \(finalizedURL.lastPathComponent))")

    // 5. VisionOCRService (render crisp text into CGImage and run Vision OCR)
    let textImage = try makeOCRTestImage(text: "SNAPCAST 2026", width: 640, height: 200)
    let ocrResult = try await VisionOCRService.recognizeText(in: textImage)
    let normalized = ocrResult.fullText.uppercased()
    guard normalized.contains("SNAPCAST") || normalized.contains("2026") else {
        throw SmokeTestError.checkFailed("VisionOCRService did not recognize expected text; got: '\(ocrResult.fullText)'")
    }
    print("[PASS] VisionOCRService (recognized: \"\(ocrResult.fullText.replacingOccurrences(of: "\n", with: " "))\")")
    print("[PASS] All SnapCast smoke tests succeeded.")
}

private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw SmokeTestError.checkFailed("Failed to create CGContext")
    }
    ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = ctx.makeImage() else {
        throw SmokeTestError.checkFailed("Failed to make solid CGImage")
    }
    return image
}

private func makeSplitColorImage(width: Int, height: Int) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw SmokeTestError.checkFailed("Failed to create split CGContext")
    }
    // Checkerboard pattern guarantees CIPixellate alters pixels inside the mosaic region.
    let tile = 4
    for y in stride(from: 0, to: height, by: tile) {
        for x in stride(from: 0, to: width, by: tile) {
            let isEven = ((x / tile) + (y / tile)) % 2 == 0
            if isEven {
                ctx.setFillColor(red: 0.95, green: 0.15, blue: 0.15, alpha: 1.0)
            } else {
                ctx.setFillColor(red: 0.10, green: 0.25, blue: 0.92, alpha: 1.0)
            }
            ctx.fill(CGRect(x: x, y: y, width: tile, height: tile))
        }
    }
    guard let image = ctx.makeImage() else {
        throw SmokeTestError.checkFailed("Failed to make split CGImage")
    }
    return image
}

private func extractRGBABytes(from image: CGImage) throws -> [UInt8] {
    let width = image.width
    let height = image.height
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &buffer,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw SmokeTestError.checkFailed("Failed to extract RGBA bytes")
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
}

private func makeOCRTestImage(text: String, width: Int, height: Int) throws -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw SmokeTestError.checkFailed("Failed to create OCR CGContext")
    }
    ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 64, nil)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    ]
    let attrString = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrString)
    let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

    ctx.textMatrix = .identity
    let x = max(24, (CGFloat(width) - bounds.width) / 2)
    let y = max(24, (CGFloat(height) - bounds.height) / 2)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)

    guard let image = ctx.makeImage() else {
        throw SmokeTestError.checkFailed("Failed to create OCR test CGImage")
    }
    return image
}

// MARK: - Main Entrypoint

if CommandLine.arguments.contains("--smoke-test") {
    let done = DispatchSemaphore(value: 0)
    final class ExitBox: @unchecked Sendable {
        var code: Int32 = 0
    }
    let exitBox = ExitBox()

    Task.detached {
        do {
            try await runSmokeTests()
            exitBox.code = 0
        } catch {
            fputs("[FAIL] \(error.localizedDescription)\n", stderr)
            exitBox.code = 1
        }
        done.signal()
    }

    done.wait()
    exit(exitBox.code)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
