import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SnapCastCore

@Suite("GifFrameEncoder Tests")
struct GifEncoderTests {

    @Test("Multi-frame GIF encoding, proportional downscaling, and CGImageSource validation")
    func multiFrameGifEncodingAndDownscaling() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCastGifTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outputURL = tempDir.appendingPathComponent("demo.gif")
        let encoder = GifFrameEncoder(outputURL: outputURL, fps: 10, maxWidth: 320)

        let colors: [(CGFloat, CGFloat, CGFloat)] = [
            (1.0, 0.2, 0.2),
            (0.2, 0.8, 0.2),
            (0.2, 0.4, 1.0),
            (1.0, 0.8, 0.1)
        ]

        for (index, rgb) in colors.enumerated() {
            let frame = makeSolidFrame(width: 640, height: 320, r: rgb.0, g: rgb.1, b: rgb.2)
            try encoder.appendFrame(frame)
            #expect(encoder.frameCount == index + 1)
        }

        let finalizedURL = try encoder.finalize()
        #expect(finalizedURL == outputURL)
        #expect(encoder.frameCount == 4)
        #expect(FileManager.default.fileExists(atPath: finalizedURL.path))

        let source = try #require(CGImageSourceCreateWithURL(finalizedURL as CFURL, nil))
        #expect((CGImageSourceGetType(source) as String?) == UTType.gif.identifier)
        #expect(CGImageSourceGetCount(source) == 4)

        let fileProps = try #require(CGImageSourceCopyProperties(source, nil) as? [String: Any])
        let gifDict = try #require(fileProps[kCGImagePropertyGIFDictionary as String] as? [String: Any])
        #expect((gifDict[kCGImagePropertyGIFLoopCount as String] as? Int) == 0)

        let firstFrame = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(firstFrame.width == 320)
        #expect(firstFrame.height == 160)

        #expect(throws: GifEncoderError.self) {
            try encoder.appendFrame(makeSolidFrame(width: 10, height: 10, r: 0, g: 0, b: 0))
        }
        #expect(throws: GifEncoderError.self) {
            _ = try encoder.finalize()
        }
    }

    @Test("Finalizing with zero frames throws noFramesAppended")
    func finalizeWithZeroFramesThrows() {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString).gif")
        let encoder = GifFrameEncoder(outputURL: outputURL, fps: 12, maxWidth: 960)
        #expect(throws: GifEncoderError.self) {
            _ = try encoder.finalize()
        }
    }

    private func makeSolidFrame(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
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
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
