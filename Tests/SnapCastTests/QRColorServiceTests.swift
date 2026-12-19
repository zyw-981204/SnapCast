import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import SnapCastCore

@Suite("QRCodeDetector & ColorHistoryStore Tests")
struct QRColorServiceTests {

    private func makeSyntheticQRImage(payload: String, size: Int = 320) throws -> CGImage {
        let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let qrCI = try #require(filter.outputImage)

        let scale = max(1, CGFloat(size - 64) / max(qrCI.extent.width, 1))
        let scaled = qrCI.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ciCtx = CIContext()
        let qrCG = try #require(ciCtx.createCGImage(scaled, from: scaled.extent))

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        let drawRect = CGRect(
            x: (CGFloat(size) - CGFloat(qrCG.width)) * 0.5,
            y: (CGFloat(size) - CGFloat(qrCG.height)) * 0.5,
            width: CGFloat(qrCG.width),
            height: CGFloat(qrCG.height)
        )
        ctx.interpolationQuality = .none
        ctx.draw(qrCG, in: drawRect)
        return try #require(ctx.makeImage())
    }

    @Test("Detects synthetic URL QR code and flags isURL == true")
    func detectsUrlQRCode() async throws {
        let expectedURL = "https://github.com/zyw-981204/SnapCast"
        let qrImage = try makeSyntheticQRImage(payload: expectedURL)

        let results = try await QRCodeDetector.detect(in: qrImage)
        #expect(results.count == 1)
        #expect(results[0].payload == expectedURL)
        #expect(results[0].isURL == true)
        #expect(results[0].normalizedRect.width > 0.3 && results[0].normalizedRect.height > 0.3)
    }

    @Test("Detects synthetic plain-text QR code and flags isURL == false")
    func detectsPlainTextQRCode() async throws {
        let expectedText = "SnapCast-Local-QR-Check-42"
        let qrImage = try makeSyntheticQRImage(payload: expectedText)

        let results = try await QRCodeDetector.detect(in: qrImage)
        #expect(results.count == 1)
        #expect(results[0].payload == expectedText)
        #expect(results[0].isURL == false)
    }

    @Test("ColorHistoryStore deduplicates by hex, caps at 12 entries, formats rgb(), and clears cleanly")
    func colorHistoryDedupCapAndFormat() throws {
        let suiteName = "uno.zywcly.snapcast.tests.colorhistory.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ColorHistoryStore(defaults: defaults, key: "TestColors", maxEntries: 12)
        #expect(store.load().isEmpty)

        // Record 15 distinct colors -> capped at newest 12
        var colors: [RGBAColor] = []
        for i in 0..<15 {
            let c = RGBAColor(r: Double(i * 17) / 255.0, g: Double((255 - i * 15)) / 255.0, b: 0.5)
            colors.append(c)
            store.record(c)
        }

        let afterCap = store.load()
        #expect(afterCap.count == 12)
        #expect(afterCap.first?.hexString == colors[14].hexString)
        #expect(afterCap.last?.hexString == colors[3].hexString)

        // Re-recording an existing color deduplicates and promotes it to index 0
        let promoted = colors[5]
        store.record(promoted)
        let afterPromote = store.load()
        #expect(afterPromote.count == 12)
        #expect(afterPromote.first?.hexString == promoted.hexString)
        let occurrences = afterPromote.filter { $0.hexString == promoted.hexString }.count
        #expect(occurrences == 1)

        // CSS rgb() formatter check
        let feishuBlue = RGBAColor(r: 51.0 / 255.0, g: 112.0 / 255.0, b: 1.0)
        #expect(ColorHistoryStore.rgbString(for: feishuBlue) == "rgb(51, 112, 255)")

        // Clear removes all persisted colors
        store.clear()
        #expect(store.load().isEmpty)
    }
}
