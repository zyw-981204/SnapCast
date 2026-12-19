import CoreGraphics
import ImageIO
import Testing
@testable import SnapCastCore

@Suite("Annotation Model & Renderer Tests")
struct AnnotationTests {

    @Test("RGBAColor hex formatting and component clamping")
    func rgbaColorHexAndClamping() {
        let red = RGBAColor(r: 1.0, g: 0.0, b: 0.0)
        #expect(red.hexString == "#FF0000")

        let clamped = RGBAColor(r: 1.5, g: -0.2, b: 0.5, a: 2.0)
        #expect(clamped.r == 1.0)
        #expect(clamped.g == 0.0)
        #expect(clamped.b == 0.5)
        #expect(clamped.a == 1.0)
        #expect(clamped.hexString == "#FF0080")
        #expect(RGBAColor.palette.count >= 6)
    }

    @Test("AnnotationDocument undo, redo, move, delete, clear, and step numbering")
    func documentUndoRedoMoveDeleteAndStepNumber() {
        var doc = AnnotationDocument()
        #expect(!doc.canUndo)
        #expect(!doc.canRedo)
        #expect(doc.nextStepNumber() == 1)

        let rectItem = AnnotationItem(
            tool: .rect,
            rect: CGRect(x: 20, y: 30, width: 100, height: 60),
            color: RGBAColor.palette[0],
            lineWidth: 4
        )
        doc.add(rectItem)
        #expect(doc.items.count == 1)
        #expect(doc.canUndo)
        #expect(!doc.canRedo)

        // Move using CGPoint overload
        doc.move(id: rectItem.id, delta: CGPoint(x: 15, y: -10))
        #expect(doc.items[0].rect == CGRect(x: 35, y: 20, width: 100, height: 60))

        // Move using CGVector overload
        doc.move(id: rectItem.id, delta: CGVector(dx: 5, dy: 10))
        #expect(doc.items[0].rect == CGRect(x: 40, y: 30, width: 100, height: 60))

        // Move using CGSize overload
        doc.move(id: rectItem.id, delta: CGSize(width: -10, height: 5))
        #expect(doc.items[0].rect == CGRect(x: 30, y: 35, width: 100, height: 60))

        // Undo reverts third move
        doc.undo()
        #expect(doc.items[0].rect == CGRect(x: 40, y: 30, width: 100, height: 60))
        #expect(doc.canRedo)

        // Redo reapplies third move
        doc.redo()
        #expect(doc.items[0].rect == CGRect(x: 30, y: 35, width: 100, height: 60))
        #expect(!doc.canRedo)

        // Step numbers auto-increment
        let step1 = AnnotationItem(tool: .stepNumber, startPoint: CGPoint(x: 50, y: 50), stepNumber: doc.nextStepNumber())
        doc.add(step1)
        #expect(step1.stepNumber == 1)
        #expect(doc.nextStepNumber() == 2)

        let step2 = AnnotationItem(tool: .stepNumber, startPoint: CGPoint(x: 90, y: 90), stepNumber: doc.nextStepNumber())
        doc.add(step2)
        #expect(step2.stepNumber == 2)
        #expect(doc.nextStepNumber() == 3)

        // Delete & undo restore
        doc.delete(id: step2.id)
        #expect(doc.items.count == 2)
        #expect(doc.nextStepNumber() == 2)

        doc.undo()
        #expect(doc.items.count == 3)

        // Clear & undo restore
        doc.clear()
        #expect(doc.items.isEmpty)
        doc.undo()
        #expect(doc.items.count == 3)
    }

    @Test("AnnotationDocument hitTest across all tools and priority order")
    func hitTestAllToolsAndPriority() {
        var doc = AnnotationDocument()

        let outerRect = AnnotationItem(
            tool: .rect,
            rect: CGRect(x: 10, y: 10, width: 200, height: 200),
            lineWidth: 4
        )
        let innerArrow = AnnotationItem(
            tool: .arrow,
            startPoint: CGPoint(x: 50, y: 50),
            endPoint: CGPoint(x: 150, y: 50),
            lineWidth: 4
        )
        let badge = AnnotationItem(
            tool: .stepNumber,
            startPoint: CGPoint(x: 100, y: 120),
            stepNumber: 1
        )
        let pen = AnnotationItem(
            tool: .pen,
            points: [CGPoint(x: 250, y: 20), CGPoint(x: 270, y: 40), CGPoint(x: 300, y: 40)],
            lineWidth: 4
        )
        let mosaic = AnnotationItem(
            tool: .mosaic,
            rect: CGRect(x: 320, y: 10, width: 60, height: 60)
        )

        // Add inner items BEFORE outerRect to verify primary hit-test prefers inner stroke/badge over hollow interior
        doc.add(innerArrow)
        doc.add(badge)
        doc.add(outerRect)
        doc.add(pen)
        doc.add(mosaic)

        #expect(doc.hitTest(point: CGPoint(x: 100, y: 50), tolerance: 8) == innerArrow.id)
        #expect(doc.hitTest(point: CGPoint(x: 105, y: 122), tolerance: 8) == badge.id)
        #expect(doc.hitTest(point: CGPoint(x: 10, y: 100), tolerance: 8) == outerRect.id)
        #expect(doc.hitTest(point: CGPoint(x: 180, y: 180), tolerance: 8) == outerRect.id)
        #expect(doc.hitTest(point: CGPoint(x: 285, y: 42), tolerance: 8) == pen.id)
        #expect(doc.hitTest(point: CGPoint(x: 350, y: 40), tolerance: 8) == mosaic.id)
        #expect(doc.hitTest(point: CGPoint(x: 500, y: 500), tolerance: 8) == nil)
    }

    @Test("Pixel color sampling and PNG encoding round-trip")
    func pixelColorSamplingAndPNGData() throws {
        let image = makeQuadrantImage(width: 200, height: 200)
        let screenSize = CGSize(width: 100, height: 100)

        let bottomLeft = try #require(
            AnnotationRenderer.pixelColor(in: image, atLocalPoint: CGPoint(x: 10, y: 10), screenSize: screenSize, backingScale: 2.0)
        )
        #expect(bottomLeft.hexString == "#FF0000")

        let topRight = try #require(
            AnnotationRenderer.pixelColor(in: image, atLocalPoint: CGPoint(x: 90, y: 90), screenSize: screenSize, backingScale: 2.0)
        )
        #expect(topRight.hexString == "#0000FF")

        #expect(
            AnnotationRenderer.pixelColor(in: image, atLocalPoint: CGPoint(x: -5, y: 10), screenSize: screenSize, backingScale: 2.0) == nil
        )

        let png = try #require(AnnotationRenderer.pngData(from: image))
        #expect(png.count > 32)
        #expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])

        let src = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(decoded.width == 200)
        #expect(decoded.height == 200)
    }

    @Test("CIPixellate mosaic genuinely mutates pixels inside region and preserves pixels outside")
    func mosaicGenuinelyDestroysPixelsInsideRegionAndPreservesOutside() throws {
        let width = 200
        let height = 100
        let baseImage = makeStripeImage(width: width, height: height, stripeWidth: 4)
        let screenSize = CGSize(width: CGFloat(width), height: CGFloat(height))
        let fullCrop = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))

        let mosaicItem = AnnotationItem(
            tool: .mosaic,
            rect: CGRect(x: 10, y: 10, width: 80, height: 80),
            mosaicScale: 16.0
        )

        let rendered = try #require(
            AnnotationRenderer.render(
                baseImage: baseImage,
                cropRectLocal: fullCrop,
                screenSize: screenSize,
                backingScale: 1.0,
                annotations: [mosaicItem]
            )
        )
        #expect(rendered.width == width)
        #expect(rendered.height == height)

        let originalBytes = extractRGBABytes(from: baseImage)
        let renderedBytes = extractRGBABytes(from: rendered)
        #expect(originalBytes.count == renderedBytes.count)

        var insideDiffCount = 0
        for y in 20..<80 {
            for x in 20..<80 {
                let idx = (y * width + x) * 4
                let diff = abs(Int(renderedBytes[idx]) - Int(originalBytes[idx]))
                if diff > 20 {
                    insideDiffCount += 1
                }
            }
        }
        #expect(insideDiffCount > 500, "CIPixellate mosaic must genuinely mutate underlying pixels")

        var outsideDiffCount = 0
        for y in 20..<80 {
            for x in 120..<180 {
                let idx = (y * width + x) * 4
                if renderedBytes[idx] != originalBytes[idx]
                    || renderedBytes[idx + 1] != originalBytes[idx + 1]
                    || renderedBytes[idx + 2] != originalBytes[idx + 2]
                {
                    outsideDiffCount += 1
                }
            }
        }
        #expect(outsideDiffCount == 0, "Pixels outside mosaic region must remain untouched")
    }

    @Test("Blur and all vector annotation tools render cleanly onto canvas")
    func blurAndAllVectorAnnotationsRenderOntoCanvas() throws {
        let width = 300
        let height = 200
        let baseImage = makeStripeImage(width: width, height: height, stripeWidth: 6)
        let screenSize = CGSize(width: CGFloat(width), height: CGFloat(height))
        let crop = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))

        let red = RGBAColor(r: 1.0, g: 0.0, b: 0.0)
        let annotations: [AnnotationItem] = [
            AnnotationItem(tool: .blur, rect: CGRect(x: 10, y: 10, width: 70, height: 70), mosaicScale: 10),
            AnnotationItem(tool: .rect, rect: CGRect(x: 100, y: 20, width: 60, height: 40), color: red, lineWidth: 4),
            AnnotationItem(tool: .ellipse, rect: CGRect(x: 180, y: 20, width: 60, height: 40), color: red, lineWidth: 4),
            AnnotationItem(tool: .arrow, startPoint: CGPoint(x: 100, y: 100), endPoint: CGPoint(x: 180, y: 140), color: red, lineWidth: 4),
            AnnotationItem(tool: .pen, points: [CGPoint(x: 20, y: 120), CGPoint(x: 50, y: 150), CGPoint(x: 80, y: 130)], color: red, lineWidth: 4),
            AnnotationItem(tool: .text, rect: CGRect(x: 100, y: 150, width: 120, height: 30), color: red, lineWidth: 3, text: "Hello 飞书"),
            AnnotationItem(tool: .stepNumber, startPoint: CGPoint(x: 260, y: 150), color: red, lineWidth: 4, stepNumber: 1)
        ]

        let rendered = try #require(
            AnnotationRenderer.render(
                baseImage: baseImage,
                cropRectLocal: crop,
                screenSize: screenSize,
                backingScale: 1.0,
                annotations: annotations
            )
        )

        let blurSample = try #require(
            AnnotationRenderer.pixelColor(in: rendered, atLocalPoint: CGPoint(x: 45, y: 45), screenSize: screenSize, backingScale: 1.0)
        )
        #expect(blurSample.r > 0.15)
        #expect(blurSample.r < 0.85, "Gaussian blur over B/W stripes should average to mid-gray")

        let rectEdge = try #require(
            AnnotationRenderer.pixelColor(in: rendered, atLocalPoint: CGPoint(x: 130, y: 20), screenSize: screenSize, backingScale: 1.0)
        )
        #expect(rectEdge.r > 0.8)
        #expect(rectEdge.g < 0.2)
    }

    // MARK: - Helpers

    private func makeQuadrantImage(width: Int, height: Int) -> CGImage {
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
        let halfW = CGFloat(width / 2)
        let halfH = CGFloat(height / 2)

        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: halfW, height: halfH))
        ctx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: halfW, y: 0, width: halfW, height: halfH))
        ctx.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: halfH, width: halfW, height: halfH))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: halfW, y: halfH, width: halfW, height: halfH))

        return ctx.makeImage()!
    }

    private func makeStripeImage(width: Int, height: Int, stripeWidth: Int) -> CGImage {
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
        var x = 0
        var isWhite = false
        while x < width {
            let color: CGFloat = isWhite ? 1.0 : 0.0
            ctx.setFillColor(red: color, green: color, blue: color, alpha: 1.0)
            ctx.fill(CGRect(x: x, y: 0, width: min(stripeWidth, width - x), height: height))
            x += stripeWidth
            isWhite.toggle()
        }
        return ctx.makeImage()!
    }

    private func extractRGBABytes(from image: CGImage) -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }
}
