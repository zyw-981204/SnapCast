import CoreGraphics
import Foundation
import Testing
@testable import SnapCastCore

@Suite("VisualBoundaryMap Tests")
struct VisualBoundaryMapTests {

    /// Renders a synthetic Retina 2x `CGImage` using AppKit-style bottom-left drawing coordinates
    /// (logical points `0..<width`, `0..<height`) for deterministic visual contour testing.
    private func makeSyntheticUIImage(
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

    @Test("Detects dark-mode 1px hairline card and nested inner button")
    func detectsDarkModeHairlineCardAndNestedButton() {
        let size = CGSize(width: 800, height: 600)
        let cardRect = CGRect(x: 120, y: 120, width: 420, height: 320)
        let buttonRect = CGRect(x: 160, y: 160, width: 140, height: 44)

        let image = makeSyntheticUIImage(logicalSize: size) { ctx, sz in
            // Dark mode window canvas #1E2025
            ctx.setFillColor(CGColor(srgbRed: 30.0 / 255, green: 32.0 / 255, blue: 37.0 / 255, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))

            // Slightly elevated dark card #23262E with subtle 1px hairline #383D4A
            ctx.setFillColor(CGColor(srgbRed: 35.0 / 255, green: 38.0 / 255, blue: 46.0 / 255, alpha: 1))
            ctx.fill(cardRect)
            ctx.setStrokeColor(CGColor(srgbRed: 56.0 / 255, green: 61.0 / 255, blue: 74.0 / 255, alpha: 1))
            ctx.setLineWidth(1.0)
            ctx.stroke(cardRect.insetBy(dx: 0.5, dy: 0.5))

            // Feishu blue inner button #3370FF
            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1))
            ctx.fill(buttonRect)
        }

        let map = VisualBoundaryMap.build(from: image, screenSize: size)
        #expect(map != nil)

        let windowROI = CGRect(origin: .zero, size: size)

        // Hover inside nested button -> finds button AND enclosing card
        let buttonHits = map!.detectContours(atLocalPoint: CGPoint(x: 230, y: 182), withinWindowLocal: windowROI)
        let matchedButton = buttonHits.first {
            abs($0.rectLocal.minX - buttonRect.minX) <= 3
                && abs($0.rectLocal.maxX - buttonRect.maxX) <= 3
                && abs($0.rectLocal.minY - buttonRect.minY) <= 3
                && abs($0.rectLocal.maxY - buttonRect.maxY) <= 3
        }
        #expect(matchedButton != nil, "Expected button \(buttonRect) in \(buttonHits.map(\.rectLocal))")

        let matchedCardFromButton = buttonHits.first {
            abs($0.rectLocal.minX - cardRect.minX) <= 4
                && abs($0.rectLocal.maxX - cardRect.maxX) <= 4
                && abs($0.rectLocal.minY - cardRect.minY) <= 4
                && abs($0.rectLocal.maxY - cardRect.maxY) <= 4
        }
        #expect(matchedCardFromButton != nil, "Expected enclosing card \(cardRect) in \(buttonHits.map(\.rectLocal))")

        // Hover inside card outside button -> finds card cleanly
        let cardHits = map!.detectContours(atLocalPoint: CGPoint(x: 420, y: 320), withinWindowLocal: windowROI)
        let matchedCard = cardHits.first {
            abs($0.rectLocal.minX - cardRect.minX) <= 4
                && abs($0.rectLocal.maxX - cardRect.maxX) <= 4
                && abs($0.rectLocal.minY - cardRect.minY) <= 4
                && abs($0.rectLocal.maxY - cardRect.maxY) <= 4
        }
        #expect(matchedCard != nil, "Expected card \(cardRect) in \(cardHits.map(\.rectLocal))")
    }

    @Test("Detects isoluminant borderless colored button on gray surface via max-channel edges")
    func detectsIsoluminantColoredButton() {
        let size = CGSize(width: 600, height: 400)
        // Neutral gray luminance ~0.48 vs blue #3370FF luminance ~0.43 (very close luma, strong B/R chroma diff)
        let pillRect = CGRect(x: 200, y: 160, width: 150, height: 46)

        let image = makeSyntheticUIImage(logicalSize: size) { ctx, sz in
            ctx.setFillColor(CGColor(srgbRed: 0.48, green: 0.48, blue: 0.48, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))

            ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.44, blue: 0.98, alpha: 1))
            ctx.fill(pillRect)
        }

        let map = VisualBoundaryMap.build(from: image, screenSize: size)!
        let hits = map.detectContours(
            atLocalPoint: CGPoint(x: 275, y: 183),
            withinWindowLocal: CGRect(origin: .zero, size: size)
        )

        let matched = hits.first {
            abs($0.rectLocal.minX - pillRect.minX) <= 3
                && abs($0.rectLocal.maxX - pillRect.maxX) <= 3
                && abs($0.rectLocal.minY - pillRect.minY) <= 3
                && abs($0.rectLocal.maxY - pillRect.maxY) <= 3
        }
        #expect(matched != nil, "Expected isoluminant pill \(pillRect) in \(hits.map(\.rectLocal))")
    }

    @Test("Detects split-view sidebar touching three window edges and extracts magnetic divider lines")
    func detectsSidebarAndStructuralLines() {
        let size = CGSize(width: 900, height: 600)
        let windowROI = CGRect(origin: .zero, size: size)

        let image = makeSyntheticUIImage(logicalSize: size) { ctx, sz in
            // Right main pane (white)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: sz))

            // Left sidebar x: 0..<240 (light slate #ECEEF2)
            ctx.setFillColor(CGColor(srgbRed: 236.0 / 255, green: 238.0 / 255, blue: 242.0 / 255, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 600))

            // Top toolbar across full window y: 540..<600 (#F4F5F7 + divider)
            ctx.setFillColor(CGColor(srgbRed: 244.0 / 255, green: 245.0 / 255, blue: 247.0 / 255, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 540, width: 900, height: 60))

            // 1px crisp structural dividers at x=240 and y=540
            ctx.setFillColor(CGColor(srgbRed: 200.0 / 255, green: 204.0 / 255, blue: 212.0 / 255, alpha: 1))
            ctx.fill(CGRect(x: 240, y: 0, width: 1, height: 600))
            ctx.fill(CGRect(x: 0, y: 540, width: 900, height: 1))
        }

        let map = VisualBoundaryMap.build(from: image, screenSize: size)!

        // Hover inside sidebar below toolbar -> detects (0, 0, 240, 540)
        let hits = map.detectContours(atLocalPoint: CGPoint(x: 120, y: 260), withinWindowLocal: windowROI)
        let matchedSidebar = hits.first {
            abs($0.rectLocal.minX - 0) <= 3
                && abs($0.rectLocal.maxX - 240) <= 3
                && abs($0.rectLocal.minY - 0) <= 3
                && abs($0.rectLocal.maxY - 540) <= 3
        }
        #expect(matchedSidebar != nil, "Expected sidebar (0,0,240,540) in \(hits.map(\.rectLocal))")

        // Verify magnetic structural line extraction picks up x=240 and y=540
        let lines = map.structuralEdgeLines(in: windowROI, minCoverage: 0.60)
        #expect(lines.verticalX.contains { abs($0 - 240) <= 2 }, "Expected vertical line ~240 in \(lines.verticalX)")
        #expect(lines.horizontalY.contains { abs($0 - 540) <= 2 }, "Expected horizontal line ~540 in \(lines.horizontalY)")
    }
}
