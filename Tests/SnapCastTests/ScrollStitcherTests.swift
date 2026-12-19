import CoreGraphics
import Foundation
import Testing
@testable import SnapCastCore

@Suite("ScrollStitcher Tests")
struct ScrollStitcherTests {

    /// Renders a `viewportWidth x viewportHeight` frame showing:
    /// - Sticky dark-navy top header (`0 ..< headerH`, top-left coords)
    /// - Scrolling body slice from a tall deterministic striped document at `scrollOffset`
    /// - Sticky dark-slate bottom footer (`viewportHeight - footerH ..< viewportHeight`)
    private func renderViewportFrame(
        width: Int,
        viewportHeight: Int,
        headerH: Int,
        footerH: Int,
        scrollOffset: Int
    ) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: viewportHeight,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setAllowsAntialiasing(false)

        // Flip to top-left origin so drawing matches scroll coordinates intuitively
        ctx.translateBy(x: 0, y: CGFloat(viewportHeight))
        ctx.scaleBy(x: 1, y: -1)

        // Light page background
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: viewportHeight))

        // Draw scrolling body items in [headerH ..< viewportHeight - footerH]
        let bodyTop = headerH
        let bodyBottom = viewportHeight - footerH
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: bodyTop, width: width, height: bodyBottom - bodyTop))

        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.88, 0.26, 0.24),
            (0.18, 0.44, 0.95),
            (0.16, 0.72, 0.40),
            (0.95, 0.56, 0.12),
            (0.54, 0.28, 0.88),
            (0.12, 0.64, 0.78),
            (0.84, 0.24, 0.58)
        ]

        // 30 distinct non-repeating content cards every 52px down the tall document
        for cardIndex in 0..<30 {
            let docY = cardIndex * 52 + 8
            let viewY = bodyTop + docY - scrollOffset
            if viewY + 42 < bodyTop || viewY > bodyBottom { continue }

            let c = palette[cardIndex % palette.count]
            // Unique horizontal layout & bar width per card index so no two positions look identical
            let barX = 20 + ((cardIndex * 29) % 110)
            let barW = 120 + ((cardIndex * 37) % 140)
            ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fill(CGRect(x: barX, y: viewY, width: barW, height: 22))

            // Secondary unique accent strip
            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.22, blue: 0.26, alpha: 1))
            let subW = 60 + ((cardIndex * 53) % 180)
            ctx.fill(CGRect(x: 24, y: viewY + 26, width: subW, height: 8))
        }
        ctx.restoreGState()

        // Sticky top header: distinct deep navy RGB(16, 28, 64)
        ctx.setFillColor(CGColor(srgbRed: 16.0 / 255, green: 28.0 / 255, blue: 64.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: headerH))

        // Sticky bottom footer: distinct olive-charcoal RGB(34, 58, 42)
        ctx.setFillColor(CGColor(srgbRed: 34.0 / 255, green: 58.0 / 255, blue: 42.0 / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: bodyBottom, width: width, height: footerH))

        return ctx.makeImage()!
    }

    private func sampleTopLeftPixel(in image: CGImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        let px = min(max(x, 0), image.width - 1)
        let py = min(max(y, 0), image.height - 1)
        guard let crop = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return (0, 0, 0)
        }
        var rgba: [UInt8] = [0, 0, 0, 0]
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }

    @Test("Stitches scrolled frames cleanly without duplicating sticky header or sticky footer and rejects duplicates")
    func stitchesScrolledFramesAndSuppressesStickyChrome() throws {
        let width = 400
        let viewportH = 400
        let headerH = 50
        let footerH = 40
        let stepDelta = 140

        let f0 = renderViewportFrame(width: width, viewportHeight: viewportH, headerH: headerH, footerH: footerH, scrollOffset: 0)
        let f1 = renderViewportFrame(width: width, viewportHeight: viewportH, headerH: headerH, footerH: footerH, scrollOffset: stepDelta)
        let f2 = renderViewportFrame(width: width, viewportHeight: viewportH, headerH: headerH, footerH: footerH, scrollOffset: stepDelta * 2)
        let f3 = renderViewportFrame(width: width, viewportHeight: viewportH, headerH: headerH, footerH: footerH, scrollOffset: stepDelta * 3)

        let stitcher = ScrollStitcher(maxHeightPixels: 24_000)

        let r0 = stitcher.appendFrame(f0)
        #expect(!r0.isDuplicate)
        #expect(r0.addedPixels == viewportH)
        #expect(r0.totalHeightPixels == viewportH)

        // Exact duplicate frame must be rejected cleanly
        let dup = stitcher.appendFrame(f0)
        #expect(dup.isDuplicate)
        #expect(dup.addedPixels == 0)
        #expect(dup.totalHeightPixels == viewportH)

        for frame in [f1, f2, f3] {
            let step = stitcher.appendFrame(frame)
            #expect(!step.isDuplicate)
            #expect(abs(step.addedPixels - stepDelta) <= 4, "Expected ~\(stepDelta)px added, got \(step.addedPixels)")
            #expect(!step.hitHeightLimit)
        }

        let preview = try #require(stitcher.currentPreviewImage(maxWidth: 220))
        #expect(preview.width <= 220 && preview.height > preview.width)

        let finalImage = try #require(stitcher.finalize())
        #expect(finalImage.width == width)
        let expectedTotalH = viewportH + stepDelta * 3 // 820px
        #expect(abs(finalImage.height - expectedTotalH) <= 10, "Expected ~\(expectedTotalH)px, got \(finalImage.height)")

        // Sticky navy header RGB(16, 28, 64) present at very top
        let topPx = sampleTopLeftPixel(in: finalImage, x: 200, y: 20)
        #expect(abs(topPx.r - 16) <= 4 && abs(topPx.g - 28) <= 4 && abs(topPx.b - 64) <= 4)

        // Sticky olive footer RGB(34, 58, 42) present at very bottom
        let botPx = sampleTopLeftPixel(in: finalImage, x: 200, y: finalImage.height - 15)
        #expect(abs(botPx.r - 34) <= 4 && abs(botPx.g - 58) <= 4 && abs(botPx.b - 42) <= 4)

        // Verify sticky header/footer colors do NOT reappear at the old viewport seam positions inside the body
        for seamY in [375, 420, 515, 560] {
            let midPx = sampleTopLeftPixel(in: finalImage, x: 10, y: seamY)
            let isNavyHeader = abs(midPx.r - 16) <= 5 && abs(midPx.g - 28) <= 5 && abs(midPx.b - 64) <= 5
            let isOliveFooter = abs(midPx.r - 34) <= 5 && abs(midPx.g - 58) <= 5 && abs(midPx.b - 42) <= 5
            #expect(!isNavyHeader, "Sticky header must NOT be duplicated at y=\(seamY)")
            #expect(!isOliveFooter, "Sticky footer must NOT be duplicated at y=\(seamY)")
        }
    }

    @Test("Enforces maxHeightPixels RAM safety cap")
    func enforcesMaxHeightLimit() throws {
        let stitcher = ScrollStitcher(maxHeightPixels: 500)
        let f0 = renderViewportFrame(width: 320, viewportHeight: 400, headerH: 40, footerH: 40, scrollOffset: 0)
        let f1 = renderViewportFrame(width: 320, viewportHeight: 400, headerH: 40, footerH: 40, scrollOffset: 150)
        let f2 = renderViewportFrame(width: 320, viewportHeight: 400, headerH: 40, footerH: 40, scrollOffset: 300)

        _ = stitcher.appendFrame(f0)
        let r1 = stitcher.appendFrame(f1)
        #expect(r1.hitHeightLimit)
        #expect(r1.totalHeightPixels == 500)

        let r2 = stitcher.appendFrame(f2)
        #expect(r2.hitHeightLimit)
        #expect(r2.addedPixels == 0)

        let finalImage = try #require(stitcher.finalize())
        #expect(finalImage.height == 500)
    }
}
