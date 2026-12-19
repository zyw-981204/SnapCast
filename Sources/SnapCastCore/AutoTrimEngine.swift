import CoreGraphics
import Foundation

/// Zero-permission pixel-level auto-trim and symmetric smart padding engine.
/// Inspects the outer border of a selection rectangle in the frozen `CGImage`; if a uniform
/// background margin is present, trims cleanly to foreground content bounds or applies equal padding.
public enum AutoTrimEngine {

    /// Computes a refined selection rect in screen-local AppKit coordinates (bottom-left origin).
    /// Returns `nil` when the selection has no uniform border background (e.g. a full-bleed photo),
    /// is completely empty/flat, or cannot be meaningfully adjusted.
    public static func trim(
        selectionLocal: CGRect,
        in cgImage: CGImage,
        screenSize: CGSize,
        backingScale: CGFloat,
        mode: AutoTrimMode
    ) -> CGRect? {
        let screenBounds = CGRect(origin: .zero, size: screenSize)
        let selection = CoordinateMapper.clampRect(selectionLocal, to: screenBounds)
        guard selection.width >= 16, selection.height >= 16 else { return nil }

        let effectiveScale = backingScale > 0 ? backingScale : 1.0
        let pixelRect = CoordinateMapper.screenLocalToPixelRect(
            selection,
            screenSize: screenSize,
            scale: effectiveScale
        )
        guard pixelRect.width >= 8, pixelRect.height >= 8,
              let cropped = cgImage.cropping(to: pixelRect)
        else {
            return nil
        }

        // Cap working buffer to <= 1600px on longest edge so even 5K selections finish in < 2ms
        let maxSide = max(cropped.width, cropped.height)
        let downsample: CGFloat = maxSide > 1600 ? (1600.0 / CGFloat(maxSide)) : 1.0
        let bufW = max(8, Int((CGFloat(cropped.width) * downsample).rounded()))
        let bufH = max(8, Int((CGFloat(cropped.height) * downsample).rounded()))

        var rgba = [UInt8](repeating: 0, count: bufW * bufH * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        let rendered: Bool = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: bufW,
                    height: bufH,
                    bitsPerComponent: 8,
                    bytesPerRow: bufW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: bufW, height: bufH))
            return true
        }
        guard rendered else { return nil }

        // 1. Determine dominant background color from 2px outer border strip via 5-bit quantized histogram
        guard let bg = detectUniformBorderColor(rgba: rgba, width: bufW, height: bufH) else {
            return nil
        }

        // 2. Scan inward from top, bottom, left, right to find tight foreground ink bounds
        let tol = 14
        let minFgPixelsRow = bufW >= 24 ? 2 : 1
        let minFgPixelsCol = bufH >= 24 ? 2 : 1

        @inline(__always)
        func isForeground(x: Int, y: Int) -> Bool {
            let idx = (y * bufW + x) * 4
            let dr = abs(Int(rgba[idx]) - bg.r)
            let dg = abs(Int(rgba[idx + 1]) - bg.g)
            let db = abs(Int(rgba[idx + 2]) - bg.b)
            return max(dr, max(dg, db)) > tol
        }

        var topY = 0
        while topY < bufH {
            var count = 0
            for x in 0..<bufW {
                if isForeground(x: x, y: topY) {
                    count += 1
                    if count >= minFgPixelsRow { break }
                }
            }
            if count >= minFgPixelsRow { break }
            topY += 1
        }
        if topY >= bufH { return nil } // Entire crop is uniform background

        var bottomY = bufH - 1
        while bottomY >= topY {
            var count = 0
            for x in 0..<bufW {
                if isForeground(x: x, y: bottomY) {
                    count += 1
                    if count >= minFgPixelsRow { break }
                }
            }
            if count >= minFgPixelsRow { break }
            bottomY -= 1
        }

        var leftX = 0
        while leftX < bufW {
            var count = 0
            for y in topY...bottomY {
                if isForeground(x: leftX, y: y) {
                    count += 1
                    if count >= minFgPixelsCol { break }
                }
            }
            if count >= minFgPixelsCol { break }
            leftX += 1
        }

        var rightX = bufW - 1
        while rightX >= leftX {
            var count = 0
            for y in topY...bottomY {
                if isForeground(x: rightX, y: y) {
                    count += 1
                    if count >= minFgPixelsCol { break }
                }
            }
            if count >= minFgPixelsCol { break }
            rightX -= 1
        }

        guard rightX >= leftX, bottomY >= topY else { return nil }

        // Convert top-left buffer coordinates back into screen-local AppKit bottom-left points
        let ptsPerBufX = selection.width / CGFloat(bufW)
        let ptsPerBufY = selection.height / CGFloat(bufH)

        let tightMinX = selection.minX + CGFloat(leftX) * ptsPerBufX
        let tightMaxX = selection.minX + CGFloat(rightX + 1) * ptsPerBufX
        // Buffer y=0 is top of selection (selection.maxY in AppKit)
        let tightMaxY = selection.maxY - CGFloat(topY) * ptsPerBufY
        let tightMinY = selection.maxY - CGFloat(bottomY + 1) * ptsPerBufY

        let tightRect = CGRect(
            x: tightMinX.rounded(.down),
            y: tightMinY.rounded(.down),
            width: max(8, (tightMaxX - tightMinX).rounded(.up)),
            height: max(8, (tightMaxY - tightMinY).rounded(.up))
        )

        let refined: CGRect
        switch mode {
        case .tight:
            refined = CoordinateMapper.clampRect(tightRect, to: screenBounds)
        case .padded(let requestedPad):
            let pad = max(0, requestedPad)
            let expanded = tightRect.insetBy(dx: -pad, dy: -pad)
            refined = CoordinateMapper.clampRect(expanded, to: screenBounds)
        }

        guard refined.width >= 8, refined.height >= 8 else { return nil }
        return refined
    }

    // MARK: - Border Uniformity Analysis

    private struct RGBMean {
        let r: Int
        let g: Int
        let b: Int
    }

    private static func detectUniformBorderColor(rgba: [UInt8], width: Int, height: Int) -> RGBMean? {
        var buckets: [Int: Int] = [:]
        buckets.reserveCapacity(64)
        var totalSamples = 0

        @inline(__always)
        func sample(x: Int, y: Int) {
            let idx = (y * width + x) * 4
            let key = (Int(rgba[idx] >> 3) << 10) | (Int(rgba[idx + 1] >> 3) << 5) | Int(rgba[idx + 2] >> 3)
            buckets[key, default: 0] += 1
            totalSamples += 1
        }

        let borderThickness = min(2, min(width, height) / 4)
        guard borderThickness >= 1 else { return nil }

        for t in 0..<borderThickness {
            for x in 0..<width {
                sample(x: x, y: t)
                sample(x: x, y: height - 1 - t)
            }
            if height > borderThickness * 2 {
                for y in borderThickness..<(height - borderThickness) {
                    sample(x: t, y: y)
                    sample(x: width - 1 - t, y: y)
                }
            }
        }

        guard totalSamples > 0, let (dominantKey, _) = buckets.max(by: { $0.value < $1.value }) else {
            return nil
        }

        let domR = ((dominantKey >> 10) & 0x1F) * 8 + 4
        let domG = ((dominantKey >> 5) & 0x1F) * 8 + 4
        let domB = (dominantKey & 0x1F) * 8 + 4

        // Recompute exact mean & uniformity ratio using tolerance 16 around dominant bucket center
        var sumR = 0
        var sumG = 0
        var sumB = 0
        var matching = 0

        @inline(__always)
        func accumulate(x: Int, y: Int) {
            let idx = (y * width + x) * 4
            let r = Int(rgba[idx])
            let g = Int(rgba[idx + 1])
            let b = Int(rgba[idx + 2])
            if max(abs(r - domR), max(abs(g - domG), abs(b - domB))) <= 16 {
                sumR += r
                sumG += g
                sumB += b
                matching += 1
            }
        }

        for t in 0..<borderThickness {
            for x in 0..<width {
                accumulate(x: x, y: t)
                accumulate(x: x, y: height - 1 - t)
            }
            if height > borderThickness * 2 {
                for y in borderThickness..<(height - borderThickness) {
                    accumulate(x: t, y: y)
                    accumulate(x: width - 1 - t, y: y)
                }
            }
        }

        let uniformity = Double(matching) / Double(totalSamples)
        guard uniformity >= 0.72, matching > 0 else {
            return nil
        }

        return RGBMean(r: sumR / matching, g: sumG / matching, b: sumB / matching)
    }
}
