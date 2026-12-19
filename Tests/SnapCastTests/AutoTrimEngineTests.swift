import CoreGraphics
import Testing
@testable import SnapCastCore

@Suite("AutoTrimEngine Tests")
struct AutoTrimEngineTests {

    private func makeImage(
        logicalSize: CGSize,
        scale: CGFloat = 2.0,
        draw: (CGContext, CGSize) -> Void
    ) -> CGImage {
        let pxW = Int((logicalSize.width * scale).rounded())
        let pxH = Int((logicalSize.height * scale).rounded())
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setAllowsAntialiasing(false)
        ctx.scaleBy(x: scale, y: scale)
        draw(ctx, logicalSize)
        return ctx.makeImage()!
    }

    @Test("Trims uneven uniform margin tightly and applies symmetric padding cleanly")
    func trimsUnevenMarginAndPadsSymmetrically() {
        let size = CGSize(width: 600, height: 400)
        let contentRect = CGRect(x: 180, y: 130, width: 200, height: 120)
        let roughSelection = CGRect(x: 100, y: 60, width: 420, height: 280)

        let image = makeImage(logicalSize: size, scale: 2.0) { ctx, sz in
            // Uniform light gray canvas #F5F6F7
            ctx.setFillColor(CGColor(srgbRed: 245.0 / 255, green: 246.0 / 255, blue: 247.0 / 255, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))

            // Crisp content card inside
            ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.35, blue: 0.88, alpha: 1))
            ctx.fill(contentRect)
        }

        let tight = AutoTrimEngine.trim(
            selectionLocal: roughSelection,
            in: image,
            screenSize: size,
            backingScale: 2.0,
            mode: .tight
        )
        #expect(tight != nil)
        if let t = tight {
            #expect(abs(t.minX - contentRect.minX) <= 2)
            #expect(abs(t.maxX - contentRect.maxX) <= 2)
            #expect(abs(t.minY - contentRect.minY) <= 2)
            #expect(abs(t.maxY - contentRect.maxY) <= 2)
        }

        let padded = AutoTrimEngine.trim(
            selectionLocal: roughSelection,
            in: image,
            screenSize: size,
            backingScale: 2.0,
            mode: .padded(16)
        )
        #expect(padded != nil)
        if let p = padded {
            #expect(abs(p.minX - (contentRect.minX - 16)) <= 2)
            #expect(abs(p.maxX - (contentRect.maxX + 16)) <= 2)
            #expect(abs(p.minY - (contentRect.minY - 16)) <= 2)
            #expect(abs(p.maxY - (contentRect.maxY + 16)) <= 2)
        }
    }

    @Test("Returns nil on busy full-bleed multi-color image with non-uniform border")
    func skipsBusyFullBleedPhoto() {
        let size = CGSize(width: 300, height: 200)
        let image = makeImage(logicalSize: size, scale: 1.0) { ctx, sz in
            // Multi-colored stripes hitting all 4 edges -> low border uniformity
            let stripeColors: [(CGFloat, CGFloat, CGFloat)] = [
                (0.95, 0.20, 0.20),
                (0.20, 0.85, 0.30),
                (0.15, 0.40, 0.95),
                (0.95, 0.75, 0.10),
                (0.65, 0.20, 0.90)
            ]
            let tileSize: CGFloat = 20
            var idx = 0
            var y: CGFloat = 0
            while y < sz.height {
                var x: CGFloat = 0
                while x < sz.width {
                    let c = stripeColors[idx % stripeColors.count]
                    ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
                    ctx.fill(CGRect(x: x, y: y, width: tileSize, height: tileSize))
                    idx += 1
                    x += tileSize
                }
                y += tileSize
            }
        }

        let result = AutoTrimEngine.trim(
            selectionLocal: CGRect(x: 20, y: 20, width: 240, height: 160),
            in: image,
            screenSize: size,
            backingScale: 1.0,
            mode: .tight
        )
        #expect(result == nil)
    }

    @Test("Returns nil on completely flat uniform background")
    func returnsNilOnFlatBackground() {
        let size = CGSize(width: 200, height: 200)
        let image = makeImage(logicalSize: size, scale: 1.0) { ctx, sz in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))
        }
        let result = AutoTrimEngine.trim(
            selectionLocal: CGRect(x: 20, y: 20, width: 140, height: 140),
            in: image,
            screenSize: size,
            backingScale: 1.0,
            mode: .tight
        )
        #expect(result == nil)
    }
}
