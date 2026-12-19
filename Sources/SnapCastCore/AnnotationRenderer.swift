import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Thread-safe wrapper for `CIContext` (Apple documents `CIContext` as thread-safe for concurrent renders).
private struct SendableCIContext: @unchecked Sendable {
    let context: CIContext
}

/// Renders Retina-resolution cropped screenshots with vector annotations and destructive pixel filters
/// (Core Image `CIPixellate` mosaic and `CIGaussianBlur` blur), plus pixel sampling and PNG encoding.
public enum AnnotationRenderer {

    private static let sharedCIContext: SendableCIContext = {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let options: [CIContextOption: Any] = [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .useSoftwareRenderer: false
        ]
        return SendableCIContext(context: CIContext(options: options))
    }()

    /// Crops `baseImage` to `cropRectLocal` (AppKit screen-local bottom-left points) and composites
    /// all `annotations` (in selection-local bottom-left points) at native Retina pixel resolution.
    public static func render(
        baseImage: CGImage,
        cropRectLocal: CGRect,
        screenSize: CGSize,
        backingScale: CGFloat,
        annotations: [AnnotationItem]
    ) -> CGImage? {
        let effectiveScale = backingScale > 0 ? backingScale : 1.0
        let imageBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let rawPixelCrop = CoordinateMapper.screenLocalToPixelRect(
            cropRectLocal,
            screenSize: screenSize,
            scale: effectiveScale
        )
        let pixelCropRect = CoordinateMapper.clampRect(rawPixelCrop, to: imageBounds)

        guard pixelCropRect.width >= 1, pixelCropRect.height >= 1 else {
            return nil
        }
        guard let cropped = baseImage.cropping(to: pixelCropRect) else {
            return nil
        }

        let outWidth = cropped.width
        let outHeight = cropped.height
        guard outWidth > 0, outHeight > 0 else {
            return nil
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: outWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)

        // Draw cropped Retina image filling the entire pixel canvas
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))

        let stdCrop = cropRectLocal.standardized
        let logicalWidth = stdCrop.width > 0 ? stdCrop.width : (CGFloat(outWidth) / effectiveScale)
        let logicalHeight = stdCrop.height > 0 ? stdCrop.height : (CGFloat(outHeight) / effectiveScale)
        let scaleX = CGFloat(outWidth) / max(logicalWidth, 1.0)
        let scaleY = CGFloat(outHeight) / max(logicalHeight, 1.0)
        let logicalCanvas = CGRect(x: 0, y: 0, width: logicalWidth, height: logicalHeight)

        for item in annotations {
            switch item.tool {
            case .select:
                continue
            case .mosaic:
                applyPixelEffect(
                    kind: .mosaic,
                    item: item,
                    in: ctx,
                    logicalCanvas: logicalCanvas,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            case .blur:
                applyPixelEffect(
                    kind: .blur,
                    item: item,
                    in: ctx,
                    logicalCanvas: logicalCanvas,
                    scaleX: scaleX,
                    scaleY: scaleY
                )
            case .rect, .ellipse, .arrow, .pen, .text, .stepNumber:
                ctx.saveGState()
                ctx.scaleBy(x: scaleX, y: scaleY)
                drawVectorAnnotation(item, in: ctx, logicalCanvas: logicalCanvas)
                ctx.restoreGState()
            }
        }

        return ctx.makeImage()
    }

    /// Samples the sRGB pixel color in `image` at `point` (AppKit screen-local bottom-left coordinates).
    public static func pixelColor(
        in image: CGImage,
        atLocalPoint point: CGPoint,
        screenSize: CGSize,
        backingScale: CGFloat
    ) -> RGBAColor? {
        guard image.width > 0,
              image.height > 0,
              screenSize.width > 0,
              screenSize.height > 0
        else {
            return nil
        }
        guard point.x >= 0,
              point.y >= 0,
              point.x < screenSize.width,
              point.y < screenSize.height
        else {
            return nil
        }

        let effectiveScale = backingScale > 0 ? backingScale : 1.0
        let px = min(image.width - 1, max(0, Int((point.x * effectiveScale).rounded(.down))))
        let rawPy = Int(((screenSize.height - point.y) * effectiveScale).rounded(.down))
        let py = min(image.height - 1, max(0, rawPy))

        guard let pixelImage = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }

        var rgba: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.draw(pixelImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let alpha = Double(rgba[3]) / 255.0
        if alpha > 0 {
            let r = min(1.0, (Double(rgba[0]) / 255.0) / alpha)
            let g = min(1.0, (Double(rgba[1]) / 255.0) / alpha)
            let b = min(1.0, (Double(rgba[2]) / 255.0) / alpha)
            return RGBAColor(r: r, g: g, b: b, a: alpha)
        } else {
            return RGBAColor(r: 0, g: 0, b: 0, a: 0)
        }
    }

    /// Encodes a `CGImage` as PNG data using native `ImageIO`.
    public static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    // MARK: - Destructive Pixel Effects (Mosaic & Blur)

    private enum PixelEffectKind {
        case mosaic
        case blur
    }

    private static func applyPixelEffect(
        kind: PixelEffectKind,
        item: AnnotationItem,
        in ctx: CGContext,
        logicalCanvas: CGRect,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) {
        let rect = item.effectiveRect
        let hasRect = rect.width >= 1 && rect.height >= 1
        let hasBrush = !item.points.isEmpty
        guard hasRect || hasBrush else { return }

        guard let snapshot = ctx.makeImage() else { return }
        let ciInput = CIImage(cgImage: snapshot)
        let extent = ciInput.extent
        let pixelScale = max(scaleX, scaleY)
        let filterStrength = max(4.0, item.mosaicScale * pixelScale)

        let filteredCI: CIImage?
        switch kind {
        case .mosaic:
            guard let filter = CIFilter(name: "CIPixellate") else { return }
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(filterStrength, forKey: kCIInputScaleKey)
            filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
            filteredCI = filter.outputImage?.cropped(to: extent)
        case .blur:
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return }
            filter.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(filterStrength, forKey: kCIInputRadiusKey)
            filteredCI = filter.outputImage?.cropped(to: extent)
        }

        guard let outputCI = filteredCI,
              let filteredCG = sharedCIContext.context.createCGImage(outputCI, from: extent)
        else {
            return
        }

        ctx.saveGState()
        ctx.scaleBy(x: scaleX, y: scaleY)

        if hasRect {
            ctx.clip(to: rect)
        } else if hasBrush {
            let brushWidth = max(item.lineWidth * 3.0, 18.0)
            let path = CGMutablePath()
            if item.points.count == 1 {
                let p = item.points[0]
                path.addEllipse(in: CGRect(
                    x: p.x - brushWidth / 2.0,
                    y: p.y - brushWidth / 2.0,
                    width: brushWidth,
                    height: brushWidth
                ))
                ctx.addPath(path)
                ctx.clip()
            } else {
                appendSmoothPath(points: item.points, to: path)
                let stroked = path.copy(
                    strokingWithWidth: brushWidth,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 2.0
                )
                ctx.addPath(stroked)
                ctx.clip()
            }
        }

        ctx.draw(filteredCG, in: logicalCanvas)
        ctx.restoreGState()
    }

    // MARK: - Vector Drawing

    private static func drawVectorAnnotation(
        _ item: AnnotationItem,
        in ctx: CGContext,
        logicalCanvas: CGRect
    ) {
        switch item.tool {
        case .rect:
            drawRect(item, in: ctx)
        case .ellipse:
            drawEllipse(item, in: ctx)
        case .arrow:
            drawArrow(item, in: ctx)
        case .pen:
            drawPen(item, in: ctx)
        case .text:
            drawText(item, in: ctx, logicalCanvas: logicalCanvas)
        case .stepNumber:
            drawStepNumber(item, in: ctx)
        case .select, .mosaic, .blur:
            break
        }
    }

    private static func drawRect(_ item: AnnotationItem, in ctx: CGContext) {
        let r = item.effectiveRect
        guard r.width > 0 || r.height > 0 else { return }
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(max(1.0, item.lineWidth))
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.stroke(r)
    }

    private static func drawEllipse(_ item: AnnotationItem, in ctx: CGContext) {
        let r = item.effectiveRect
        guard r.width > 0 && r.height > 0 else { return }
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(max(1.0, item.lineWidth))
        ctx.strokeEllipse(in: r)
    }

    private static func drawArrow(_ item: AnnotationItem, in ctx: CGContext) {
        let start: CGPoint
        let end: CGPoint
        if item.startPoint != .zero || item.endPoint != .zero {
            start = item.startPoint
            end = item.endPoint
        } else {
            let r = item.rect.standardized
            start = CGPoint(x: r.minX, y: r.minY)
            end = CGPoint(x: r.maxX, y: r.maxY)
        }

        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }

        let ux = dx / length
        let uy = dy / length
        let lineWidth = max(1.5, item.lineWidth)
        let headLength = max(12.0, min(length * 0.45, lineWidth * 4.0 + 6.0))
        let headHalfWidth = headLength * 0.42
        let notchLength = headLength * 0.74

        let shaftEnd = CGPoint(
            x: end.x - ux * notchLength,
            y: end.y - uy * notchLength
        )

        // Draw shaft
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        // Draw crisp filled arrowhead
        let baseCenter = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)
        let perpX = -uy
        let perpY = ux
        let leftWing = CGPoint(
            x: baseCenter.x + perpX * headHalfWidth,
            y: baseCenter.y + perpY * headHalfWidth
        )
        let rightWing = CGPoint(
            x: baseCenter.x - perpX * headHalfWidth,
            y: baseCenter.y - perpY * headHalfWidth
        )

        ctx.setFillColor(item.color.cgColor)
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: shaftEnd)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func drawPen(_ item: AnnotationItem, in ctx: CGContext) {
        guard !item.points.isEmpty else { return }
        let width = max(1.0, item.lineWidth)

        if item.points.count == 1 {
            let p = item.points[0]
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - width / 2.0, y: p.y - width / 2.0, width: width, height: width))
            return
        }

        let path = CGMutablePath()
        appendSmoothPath(points: item.points, to: path)
        ctx.setStrokeColor(item.color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawText(_ item: AnnotationItem, in ctx: CGContext, logicalCanvas: CGRect) {
        guard !item.text.isEmpty else { return }

        let fontSize = item.textFontSize
        let baseFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(baseFont, fontSize, nil, .boldTrait, .boldTrait) ?? baseFont

        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): item.color.cgColor
        ]
        let attrString = NSAttributedString(string: item.text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)

        let padX: CGFloat = 8.0
        let padY: CGFloat = 5.0
        let stdRect = item.rect.standardized
        let hasExplicitWidth = stdRect.width > 20.0
        let origin = (stdRect != .zero) ? stdRect.origin : item.startPoint

        let maxConstraintWidth: CGFloat
        if hasExplicitWidth {
            maxConstraintWidth = stdRect.width
        } else {
            let available = max(120.0, logicalCanvas.width - origin.x - padX * 2.0)
            maxConstraintWidth = available
        }

        let suggestedSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, attrString.length),
            nil,
            CGSize(width: maxConstraintWidth, height: CGFloat.greatestFiniteMagnitude),
            nil
        )

        let textWidth = ceil(max(suggestedSize.width, 8.0))
        let textHeight = ceil(max(suggestedSize.height, fontSize * 1.25))

        let bgRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: textWidth + padX * 2.0,
            height: textHeight + padY * 2.0
        )

        // High-contrast rounded pill backdrop so text remains legible on both light & dark UIs
        let backdropColor: CGColor
        if item.color.relativeLuminance < 0.35 {
            backdropColor = CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.88)
        } else {
            backdropColor = CGColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.76)
        }

        let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(backdropColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        let textRect = CGRect(
            x: bgRect.minX + padX,
            y: bgRect.minY + padY,
            width: textWidth + 2.0,
            height: textHeight + 2.0
        )
        let textPath = CGPath(rect: textRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrString.length), textPath, nil)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    private static func drawStepNumber(_ item: AnnotationItem, in ctx: CGContext) {
        let center = item.effectiveStepCenter
        let radius = item.stepBadgeRadius
        let circleRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )

        ctx.saveGState()

        // Badge fill with subtle drop shadow
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.0),
            blur: 3.0,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35)
        )
        ctx.setFillColor(item.color.cgColor)
        ctx.fillEllipse(in: circleRect)

        // Crisp white outer ring
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
        ctx.setLineWidth(1.75)
        ctx.strokeEllipse(in: circleRect.insetBy(dx: 0.5, dy: 0.5))

        // Centered bold numeral
        let label = "\(item.stepNumber)"
        let fontSize = radius * (label.count > 1 ? 0.95 : 1.15)
        let baseFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(baseFont, fontSize, nil, .boldTrait, .boldTrait) ?? baseFont

        let textColor: CGColor = item.color.relativeLuminance > 0.75
            ? CGColor(srgbRed: 0.12, green: 0.14, blue: 0.16, alpha: 1.0)
            : CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor
        ]
        let attrString = NSAttributedString(string: label, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attrString)
        let opticalBounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let drawX = center.x - opticalBounds.midX
        let drawY = center.y - opticalBounds.midY

        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: drawX, y: drawY)
        CTLineDraw(line, ctx)

        ctx.restoreGState()
    }

    private static func appendSmoothPath(points: [CGPoint], to path: CGMutablePath) {
        guard let first = points.first else { return }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
            return
        }
        for i in 1..<(points.count - 1) {
            let current = points[i]
            let next = points[i + 1]
            let midpoint = CGPoint(x: (current.x + next.x) * 0.5, y: (current.y + next.y) * 0.5)
            path.addQuadCurve(to: midpoint, control: current)
        }
        if let last = points.last {
            path.addLine(to: last)
        }
    }
}
