import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import SnapCastCore

@Suite("VisionOCRService Tests")
struct VisionOCRTests {

    @Test("Recognizes programmatically rendered text from CGImage")
    func recognizeProgrammaticallyRenderedText() async throws {
        let image = makeTextImage(text: "SnapCast OCR 2026", width: 800, height: 220)
        let result = try await VisionOCRService.recognizeText(in: image)

        #expect(!result.lines.isEmpty, "Vision OCR should detect at least one line of text")
        let normalized = result.fullText.lowercased()
        #expect(
            normalized.contains("snapcast") && normalized.contains("2026"),
            "Expected recognized text to contain 'SnapCast' and '2026', got: '\(result.fullText)'"
        )
    }

    @Test("Blank image returns empty OCRResult")
    func recognizeBlankImageReturnsEmpty() async throws {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: 200,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 200 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let blank = try #require(ctx.makeImage())

        let result = try await VisionOCRService.recognizeText(in: blank)
        #expect(result.fullText.isEmpty)
        #expect(result.lines.isEmpty)
    }

    private func makeTextImage(text: String, width: Int, height: Int) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 56, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        ]
        let attrString = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: (CGFloat(width) - bounds.width) / 2.0 - bounds.minX,
            y: (CGFloat(height) - bounds.height) / 2.0 - bounds.minY
        )
        CTLineDraw(line, ctx)
        return ctx.makeImage()!
    }
}
