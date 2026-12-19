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
    // 1. SnapCastSettings + CoordinateMapper + HotKeyCombo serialization
    let settings = SnapCastSettings()
    guard !settings.saveDirectoryPath.isEmpty,
          settings.defaultRecordingFormat == .mp4,
          settings.mp4FPS == 30,
          settings.gifFPS == 12,
          !settings.countdownEnabled,
          !settings.showMagnifierOnHover,
          settings.autoCopyRecording,
          !settings.soundEffectsEnabled,
          settings.screenshotHotKey == .defaultScreenshot,
          settings.recordingHotKey == .defaultRecording else {
        throw SmokeTestError.checkFailed("SnapCastSettings v2 default validation failed")
    }
    let dims = CoordinateMapper.evenDimensions(for: CGSize(width: 333.3, height: 199.7), scale: 2.0)
    guard dims.width >= 2, dims.height >= 2, dims.width % 2 == 0, dims.height % 2 == 0 else {
        throw SmokeTestError.checkFailed("CoordinateMapper.evenDimensions returned odd/invalid size: \(dims)")
    }

    guard let parsedCombo = HotKeyCombo.from(keyCode: 0, cocoaModifiers: [.option, .shift]),
          parsedCombo == .altOptionScreenshot,
          parsedCombo.displayString == "⌥⇧A" else {
        throw SmokeTestError.checkFailed("HotKeyCombo.from(keyCode:cocoaModifiers:) mismatch")
    }
    let encodedCombo = try JSONEncoder().encode(parsedCombo)
    let decodedCombo = try JSONDecoder().decode(HotKeyCombo.self, from: encodedCombo)
    guard decodedCombo == parsedCombo else {
        throw SmokeTestError.checkFailed("HotKeyCombo Codable round-trip mismatch")
    }
    let legacyJSON = Data("{\"mp4FPS\":60,\"countdownEnabled\":true}".utf8)
    let upgradedSettings = try JSONDecoder().decode(SnapCastSettings.self, from: legacyJSON)
    guard upgradedSettings.mp4FPS == 60,
          upgradedSettings.countdownEnabled == true,
          upgradedSettings.screenshotHotKey == .defaultScreenshot,
          upgradedSettings.recordingHotKey == .defaultRecording,
          upgradedSettings.autoCopyRecording == true else {
        throw SmokeTestError.checkFailed("SnapCastSettings legacy JSON backward-compatible decode failed")
    }
    print("[PASS] SnapCastSettings, HotKeyCombo & CoordinateMapper (evenDimensions=\(dims.width)x\(dims.height), hotkey=\(decodedCombo.displayString))")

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

    // 3. VisualBoundaryMap + AutoTrimEngine (synthetic card raycast/flood-box + tight/padded trim)
    let syntheticSize = CGSize(width: 400, height: 300)
    let expectedCard = CGRect(x: 100, y: 70, width: 200, height: 150)
    let cardImage = try makeSyntheticCardImage(size: syntheticSize, cardRect: expectedCard)

    guard let boundaryMap = VisualBoundaryMap.build(from: cardImage, screenSize: syntheticSize) else {
        throw SmokeTestError.checkFailed("VisualBoundaryMap.build returned nil")
    }
    let contours = boundaryMap.detectContours(
        atLocalPoint: CGPoint(x: expectedCard.midX, y: expectedCard.midY),
        withinWindowLocal: CGRect(origin: .zero, size: syntheticSize)
    )
    guard let matchedCard = contours.first(where: { cand in
        abs(cand.rectLocal.minX - expectedCard.minX) <= 6
            && abs(cand.rectLocal.minY - expectedCard.minY) <= 6
            && abs(cand.rectLocal.width - expectedCard.width) <= 8
            && abs(cand.rectLocal.height - expectedCard.height) <= 8
    }) else {
        throw SmokeTestError.checkFailed("VisualBoundaryMap did not detect synthetic card; got \(contours.map(\.rectLocal))")
    }
    print("[PASS] VisualBoundaryMap (detected synthetic card \(Int(matchedCard.rectLocal.width))x\(Int(matchedCard.rectLocal.height)), confidence=\(String(format: "%.2f", matchedCard.confidence)))")

    let looseSelection = CGRect(x: 40, y: 20, width: 320, height: 250)
    guard let tightRect = AutoTrimEngine.trim(
        selectionLocal: looseSelection,
        in: cardImage,
        screenSize: syntheticSize,
        backingScale: 1.0,
        mode: .tight
    ) else {
        throw SmokeTestError.checkFailed("AutoTrimEngine.trim(.tight) returned nil")
    }
    guard abs(tightRect.minX - expectedCard.minX) <= 5,
          abs(tightRect.minY - expectedCard.minY) <= 5,
          abs(tightRect.width - expectedCard.width) <= 8,
          abs(tightRect.height - expectedCard.height) <= 8 else {
        throw SmokeTestError.checkFailed("AutoTrimEngine.trim(.tight) mismatch: \(tightRect)")
    }
    guard let paddedRect = AutoTrimEngine.trim(
        selectionLocal: looseSelection,
        in: cardImage,
        screenSize: syntheticSize,
        backingScale: 1.0,
        mode: .padded(12)
    ), paddedRect.width > tightRect.width + 16, paddedRect.height > tightRect.height + 16 else {
        throw SmokeTestError.checkFailed("AutoTrimEngine.trim(.padded(12)) did not expand around tight bounds")
    }
    print("[PASS] AutoTrimEngine (tight=\(Int(tightRect.width))x\(Int(tightRect.height)), padded=\(Int(paddedRect.width))x\(Int(paddedRect.height)))")

    // 4. MagneticSnapEngine (edge capture + Option bypass)
    var snapEngine = MagneticSnapEngine(
        screenBounds: CGRect(x: 0, y: 0, width: 1200, height: 800),
        windowRectsLocal: [CGRect(x: 200, y: 150, width: 400, height: 300)]
    )
    let snapped = snapEngine.snapMoveRect(CGRect(x: 204, y: 147, width: 180, height: 120), bypass: false)
    guard snapped.snappedX, snapped.snappedY,
          abs(snapped.rect.minX - 200) < 0.5,
          abs(snapped.rect.minY - 150) < 0.5,
          snapped.guides.count == 2 else {
        throw SmokeTestError.checkFailed("MagneticSnapEngine did not snap move rect as expected: \(snapped)")
    }
    let bypassed = snapEngine.snapMoveRect(CGRect(x: 204, y: 147, width: 180, height: 120), bypass: true)
    guard !bypassed.didSnap, abs(bypassed.rect.minX - 204) < 0.5 else {
        throw SmokeTestError.checkFailed("MagneticSnapEngine bypass failed")
    }
    print("[PASS] MagneticSnapEngine (snapped to (200,150) with \(snapped.guides.count) guides; bypass verified)")

    // 5. PauseTimeline (pause/resume PTS monotonicity)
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

    // 6. GifFrameEncoder (2-frame native ImageIO GIF)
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

    // 7. VisionOCRService (render crisp text into CGImage and run Vision OCR)
    let textImage = try makeOCRTestImage(text: "SNAPCAST 2026", width: 640, height: 200)
    let ocrResult = try await VisionOCRService.recognizeText(in: textImage)
    let normalized = ocrResult.fullText.uppercased()
    guard normalized.contains("SNAPCAST") || normalized.contains("2026") else {
        throw SmokeTestError.checkFailed("VisionOCRService did not recognize expected text; got: '\(ocrResult.fullText)'")
    }
    print("[PASS] VisionOCRService (recognized: \"\(ocrResult.fullText.replacingOccurrences(of: "\n", with: " "))\")")

    // 8. PrivacyBoundaryDetector (synthetic mock patterns + URL value-only masking) + AnnotationDocument.addBatch
    let mockText = "key=sk-testmock0123456789abcdefABCDEF id=11010519491231002X mail=demo.user@example.test url=https://api.example.test/v1?token=mockTok_9876543210abc&page=1 ip=192.168.10.42"
    let sensitiveMatches = PrivacyBoundaryDetector.detectSensitiveRanges(in: mockText)
    let matchedCategories = Set(sensitiveMatches.map(\.category))
    let requiredCategories: Set<PrivacyCategory> = [.apiKey, .idCard, .email, .urlSecret, .privateIP]
    guard requiredCategories.isSubset(of: matchedCategories) else {
        throw SmokeTestError.checkFailed("PrivacyBoundaryDetector missing expected categories: got \(matchedCategories)")
    }
    guard let urlSecretMatch = sensitiveMatches.first(where: { $0.category == .urlSecret }) else {
        throw SmokeTestError.checkFailed("PrivacyBoundaryDetector missing .urlSecret match")
    }
    let urlSecretSlice = String(mockText[urlSecretMatch.range])
    guard urlSecretSlice == "mockTok_9876543210abc" else {
        throw SmokeTestError.checkFailed("PrivacyBoundaryDetector .urlSecret should mask value only, got '\(urlSecretSlice)'")
    }
    var batchDoc = AnnotationDocument()
    let batchHits = [
        PrivacyHit(category: .apiKey, localRect: CGRect(x: 10, y: 10, width: 80, height: 20)),
        PrivacyHit(category: .email, localRect: CGRect(x: 10, y: 40, width: 90, height: 20))
    ]
    let batchAnnotations = PrivacyBoundaryDetector.makeRedactionAnnotations(from: batchHits)
    batchDoc.addBatch(batchAnnotations)
    guard batchDoc.items.count == 2 else {
        throw SmokeTestError.checkFailed("AnnotationDocument.addBatch did not append 2 items")
    }
    batchDoc.undo()
    guard batchDoc.items.isEmpty else {
        throw SmokeTestError.checkFailed("AnnotationDocument.addBatch single-step undo failed")
    }
    print("[PASS] PrivacyBoundaryDetector & AnnotationDocument.addBatch (\(sensitiveMatches.count) synthetic matches, URL value-only & 1-step undo verified)")

    // 9. BeautifyRenderer (.ocean + .autoDominant with window chrome)
    let oceanConfig = BeautifyConfig(preset: .ocean, padding: 32, cornerRadius: 12)
    let autoConfig = BeautifyConfig(preset: .autoDominant, padding: 24, cornerRadius: 10, showWindowChrome: true)
    guard let oceanImg = BeautifyRenderer.render(image: cardImage, config: oceanConfig),
          oceanImg.width > cardImage.width,
          oceanImg.height > cardImage.height else {
        throw SmokeTestError.checkFailed("BeautifyRenderer.render(.ocean) returned nil or invalid dimensions")
    }
    guard let autoImg = BeautifyRenderer.render(image: cardImage, config: autoConfig),
          autoImg.width > cardImage.width,
          autoImg.height > cardImage.height else {
        throw SmokeTestError.checkFailed("BeautifyRenderer.render(.autoDominant) returned nil or invalid dimensions")
    }
    print("[PASS] BeautifyRenderer (.ocean=\(oceanImg.width)x\(oceanImg.height), .autoDominant+chrome=\(autoImg.width)x\(autoImg.height))")

    // 10. CaptureHistoryStore (temp-dir record + reload + maxEntries ring-buffer prune)
    let tempHistoryDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("snapcast-smoke-history-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempHistoryDir) }

    let historyStore = CaptureHistoryStore(baseDirectory: tempHistoryDir, maxEntries: 2)
    _ = try await historyStore.recordScreenshot(image: frame1, savedURL: nil, annotations: nil)
    _ = try await historyStore.recordScreenshot(image: frame2, savedURL: nil, annotations: nil)
    _ = try await historyStore.recordScreenshot(image: cardImage, savedURL: nil, annotations: nil)
    let afterPrune = await historyStore.loadEntries()
    guard afterPrune.count == 2 else {
        throw SmokeTestError.checkFailed("CaptureHistoryStore did not prune to maxEntries=2 (got \(afterPrune.count))")
    }
    let reloadedStore = CaptureHistoryStore(baseDirectory: tempHistoryDir, maxEntries: 2)
    let reloadedEntries = await reloadedStore.loadEntries()
    guard reloadedEntries.count == 2, reloadedEntries[0].pixelWidth == cardImage.width else {
        throw SmokeTestError.checkFailed("CaptureHistoryStore reload persistence verification failed")
    }
    print("[PASS] CaptureHistoryStore (recorded 3 -> pruned to \(reloadedEntries.count), disk reload verified)")

    print("[PASS] All SnapCast smoke tests succeeded.")
}

private func makeSyntheticCardImage(size: CGSize, cardRect: CGRect) throws -> CGImage {
    let width = Int(size.width)
    let height = Int(size.height)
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
        throw SmokeTestError.checkFailed("Failed to create synthetic card CGContext")
    }
    // Uniform soft canvas backdrop
    ctx.setFillColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
    ctx.fill(CGRect(origin: .zero, size: size))

    // Distinct card interior + crisp border
    ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    ctx.fill(cardRect)
    ctx.setStrokeColor(red: 0.25, green: 0.35, blue: 0.55, alpha: 1.0)
    ctx.setLineWidth(2.0)
    ctx.stroke(cardRect.insetBy(dx: 1, dy: 1))

    guard let image = ctx.makeImage() else {
        throw SmokeTestError.checkFailed("Failed to make synthetic card CGImage")
    }
    return image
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
