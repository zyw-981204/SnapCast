import CoreGraphics
import Testing
@testable import SnapCastCore

@Suite("PixelRulerEngine Tests")
struct PixelRulerEngineTests {

    private func makeSyntheticUIImage(
        logicalSize: CGSize,
        scale: CGFloat = 2.0,
        draw: (CGContext, CGSize) -> Void
    ) -> CGImage {
        let pxW = Int((logicalSize.width * scale).rounded())
        let pxH = Int((logicalSize.height * scale).rounded())
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setAllowsAntialiasing(false)
        ctx.scaleBy(x: scale, y: scale)
        draw(ctx, logicalSize)
        return ctx.makeImage()!
    }

    @Test("Measures exact 4-way horizontal and vertical gap distances between spaced UI blocks")
    func measuresExactGapDistancesBetweenRectangles() throws {
        let size = CGSize(width: 600, height: 400)
        let image = makeSyntheticUIImage(logicalSize: size, scale: 2.0) { ctx, sz in
            // White background
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))

            // Left block: x 60..<180, y 120..<280
            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1))
            ctx.fill(CGRect(x: 60, y: 120, width: 120, height: 160))

            // Right block: x 320..<460, y 120..<280 -> horizontal gap is 180..320 = 140pt
            ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.29, blue: 0.27, alpha: 1))
            ctx.fill(CGRect(x: 320, y: 120, width: 140, height: 160))

            // Bottom block: x 180..<320, y 20..<110
            ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.72, blue: 0.36, alpha: 1))
            ctx.fill(CGRect(x: 180, y: 20, width: 140, height: 90))

            // Top block: x 180..<320, y 290..<370 -> vertical gap is 110..290 = 180pt
            ctx.setFillColor(CGColor(srgbRed: 0.14, green: 0.16, blue: 0.20, alpha: 1))
            ctx.fill(CGRect(x: 180, y: 290, width: 140, height: 80))
        }

        let map = try #require(VisualBoundaryMap.build(from: image, screenSize: size))
        let probe = CGPoint(x: 240, y: 200)
        let m = try #require(PixelRulerEngine.measure(at: probe, in: map))

        #expect(abs(m.leftHit.x - 180) <= 2)
        #expect(abs(m.rightHit.x - 320) <= 2)
        #expect(abs(m.bottomHit.y - 110) <= 2)
        #expect(abs(m.topHit.y - 290) <= 2)

        #expect(abs(m.leftDistance - 60) <= 2)
        #expect(abs(m.rightDistance - 80) <= 2)
        #expect(abs(m.bottomDistance - 90) <= 2)
        #expect(abs(m.topDistance - 90) <= 2)
        #expect(abs(m.horizontalSpan - 140) <= 2)
        #expect(abs(m.verticalSpan - 180) <= 2)
    }

    @Test("Measures exact interior width and height when cursor sits inside a solid card")
    func measuresInteriorDimensionsOfCard() throws {
        let size = CGSize(width: 500, height: 300)
        let card = CGRect(x: 100, y: 70, width: 260, height: 150)

        let image = makeSyntheticUIImage(logicalSize: size, scale: 2.0) { ctx, sz in
            ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))
            ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.20, blue: 0.25, alpha: 1))
            ctx.fill(card)
        }

        let map = try #require(VisualBoundaryMap.build(from: image, screenSize: size))
        let m = try #require(PixelRulerEngine.measure(at: CGPoint(x: 220, y: 140), in: map))

        #expect(abs(m.horizontalSpan - card.width) <= 2)
        #expect(abs(m.verticalSpan - card.height) <= 2)
    }
}
