import Accelerate
import CoreGraphics
import Foundation

/// Outcome of appending a single captured frame into `ScrollStitcher`.
public struct ScrollStitchStepResult: Sendable, Equatable {
    /// Number of newly stitched vertical pixels appended from this frame (`0` if duplicate or skipped).
    public let addedPixels: Int
    /// Current total stitched image height in full-resolution pixels (including header & footer).
    public let totalHeightPixels: Int
    /// `true` when the frame showed no meaningful scroll delta relative to the previous frame.
    public let isDuplicate: Bool
    /// `true` when the stitcher reached `maxHeightPixels` and stopped extending further.
    public let hitHeightLimit: Bool

    public init(
        addedPixels: Int,
        totalHeightPixels: Int,
        isDuplicate: Bool,
        hitHeightLimit: Bool
    ) {
        self.addedPixels = addedPixels
        self.totalHeightPixels = totalHeightPixels
        self.isDuplicate = isDuplicate
        self.hitHeightLimit = hitHeightLimit
    }
}

/// Zero-permission manual-scroll vertical image stitcher with automatic sticky-header and
/// sticky-footer detection, texture-aware template matching, duplicate suppression, and RAM-safe
/// height capping (tested for both Apple Silicon and 2019 Intel MacBook Pro).
public final class ScrollStitcher: @unchecked Sendable {
    private struct DownsampledStrip {
        let cols: Int
        let rows: Int
        let yStep: Int
        let luma: [UInt8] // row-major `rows * cols`
    }

    private let lock = NSLock()
    public let maxHeightPixels: Int

    private var frameWidth: Int = 0
    private var frameHeight: Int = 0
    private var firstFrame: CGImage?
    private var latestFrame: CGImage?
    private var prevStrip: DownsampledStrip?

    /// Detected sticky header height in full-resolution pixels (kept once at very top).
    private var stickyTopPixels: Int = 0
    /// Detected sticky footer height in full-resolution pixels (kept once at very bottom).
    private var stickyBottomPixels: Int = 0
    private var stickyInitialized: Bool = false

    /// Cropped body-only strips appended sequentially after `firstFrame`'s body.
    private var bodySlices: [CGImage] = []
    private var appendedBodyHeight: Int = 0
    private var reachedHeightLimit: Bool = false

    public init(maxHeightPixels: Int = 24_000) {
        self.maxHeightPixels = max(256, maxHeightPixels)
    }

    /// Clears all accumulated frames and resets sticky-region estimates.
    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        frameWidth = 0
        frameHeight = 0
        firstFrame = nil
        latestFrame = nil
        prevStrip = nil
        stickyTopPixels = 0
        stickyBottomPixels = 0
        stickyInitialized = false
        bodySlices.removeAll()
        appendedBodyHeight = 0
        reachedHeightLimit = false
    }

    /// Appends a newly captured viewport frame, detecting sticky headers/footers and vertical scroll delta.
    public func appendFrame(_ frame: CGImage) -> ScrollStitchStepResult {
        lock.lock()
        defer { lock.unlock() }

        guard frame.width >= 16, frame.height >= 16 else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: reachedHeightLimit
            )
        }

        // First frame seeds the stitch buffer
        guard let prev = prevStrip, firstFrame != nil else {
            guard let strip = buildStrip(from: frame) else {
                return ScrollStitchStepResult(addedPixels: 0, totalHeightPixels: 0, isDuplicate: true, hitHeightLimit: false)
            }
            frameWidth = frame.width
            frameHeight = frame.height
            firstFrame = frame
            latestFrame = frame
            prevStrip = strip
            stickyTopPixels = 0
            stickyBottomPixels = 0
            stickyInitialized = false
            bodySlices.removeAll()
            appendedBodyHeight = 0
            reachedHeightLimit = frame.height >= maxHeightPixels
            return ScrollStitchStepResult(
                addedPixels: frame.height,
                totalHeightPixels: frame.height,
                isDuplicate: false,
                hitHeightLimit: reachedHeightLimit
            )
        }

        if reachedHeightLimit {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: false,
                hitHeightLimit: true
            )
        }

        // Ignore mismatched frame dimensions
        guard frame.width == frameWidth, frame.height == frameHeight,
              let curr = buildStrip(from: frame)
        else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        // 1. Duplicate / non-moving frame rejection
        let overallMAD = computeRegionMAD(prev, curr, rowStart: 0, rowEnd: curr.rows)
        if overallMAD < 1.8 {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        // 2. Detect & refine sticky top header and sticky bottom footer rows (unchanged across scrolled frames)
        let (detectedTopRows, detectedBottomRows) = detectStickyMargins(prev: prev, curr: curr)
        let detectedTopPx = min(detectedTopRows * curr.yStep, Int(Double(frameHeight) * 0.38))
        let detectedBottomPx = min(detectedBottomRows * curr.yStep, Int(Double(frameHeight) * 0.32))

        if !stickyInitialized {
            stickyTopPixels = detectedTopPx
            stickyBottomPixels = detectedBottomPx
            stickyInitialized = true
        } else {
            // Shrink conservatively if subsequent motion reveals rows that were only coincidentally identical
            stickyTopPixels = min(stickyTopPixels, detectedTopPx)
            stickyBottomPixels = min(stickyBottomPixels, detectedBottomPx)
        }

        let bodyTopRow = stickyTopPixels / curr.yStep
        let bodyBottomRow = max(bodyTopRow + 8, curr.rows - (stickyBottomPixels / curr.yStep))
        guard bodyBottomRow - bodyTopRow >= 16 else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        // 3. Find vertical scroll delta inside the scrolling body `[bodyTopRow ..< bodyBottomRow]`
        guard let deltaRows = estimateDownwardScrollDelta(
            prev: prev,
            curr: curr,
            bodyTopRow: bodyTopRow,
            bodyBottomRow: bodyBottomRow
        ) else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        let rawDeltaPixels = deltaRows * curr.yStep
        let bodyHeightPixels = frameHeight - stickyTopPixels - stickyBottomPixels
        guard rawDeltaPixels >= 4, rawDeltaPixels < bodyHeightPixels else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotalHeightLocked(),
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        // 4. Cap remaining budget against `maxHeightPixels`
        let currentTotal = currentTotalHeightLocked()
        let remainingBudget = maxHeightPixels - currentTotal
        if remainingBudget <= 0 {
            reachedHeightLimit = true
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotal,
                isDuplicate: false,
                hitHeightLimit: true
            )
        }

        let allowedDelta = min(rawDeltaPixels, remainingBudget)
        let hitLimit = (allowedDelta < rawDeltaPixels) || (currentTotal + allowedDelta >= maxHeightPixels)

        // Crop ONLY the newly revealed body slice from `frame` (strictly above `stickyBottomPixels`,
        // strictly below `stickyTopPixels` — zero duplicated headers or footers!)
        let cropY = (frameHeight - stickyBottomPixels) - rawDeltaPixels
        let clampedCropY = max(stickyTopPixels, min(cropY, frameHeight - stickyBottomPixels - allowedDelta))
        let cropRect = CGRect(x: 0, y: clampedCropY, width: frameWidth, height: allowedDelta)

        guard let slice = frame.cropping(to: cropRect) else {
            return ScrollStitchStepResult(
                addedPixels: 0,
                totalHeightPixels: currentTotal,
                isDuplicate: true,
                hitHeightLimit: false
            )
        }

        bodySlices.append(slice)
        appendedBodyHeight += slice.height
        latestFrame = frame
        prevStrip = curr
        reachedHeightLimit = hitLimit

        return ScrollStitchStepResult(
            addedPixels: slice.height,
            totalHeightPixels: currentTotalHeightLocked(),
            isDuplicate: false,
            hitHeightLimit: hitLimit
        )
    }

    /// Generates a lightweight scaled live preview thumbnail (`<= maxWidth` px wide) for the Scroll HUD.
    public func currentPreviewImage(maxWidth: Int = 220) -> CGImage? {
        lock.lock()
        let snapshotFirst = firstFrame
        let snapshotLatest = latestFrame
        let snapshotSlices = bodySlices
        let width = frameWidth
        let height = frameHeight
        let footerH = stickyBottomPixels
        let totalH = currentTotalHeightLocked()
        lock.unlock()

        guard let first = snapshotFirst, width > 0, height > 0, totalH > 0 else {
            return nil
        }

        let targetW = max(24, min(maxWidth, width))
        let scale = CGFloat(targetW) / CGFloat(width)
        // Cap preview height to avoid oversized HUD textures during ultra-long scrolls
        let rawTargetH = max(24, Int((CGFloat(totalH) * scale).rounded()))
        let targetH = min(rawTargetH, 1600)
        let effScale = CGFloat(targetH) / CGFloat(totalH)
        let effW = max(24, Int((CGFloat(width) * effScale).rounded()))

        return composite(
            firstFrame: first,
            latestFrame: snapshotLatest,
            bodySlices: snapshotSlices,
            frameWidth: width,
            frameHeight: height,
            stickyBottomPixels: footerH,
            outputWidth: effW,
            outputHeight: targetH
        )
    }

    /// Composites the full-resolution Retina stitched `CGImage` (sticky header once at top, seamless
    /// scrolled body slices, sticky footer once at bottom).
    public func finalize() -> CGImage? {
        lock.lock()
        let snapshotFirst = firstFrame
        let snapshotLatest = latestFrame
        let snapshotSlices = bodySlices
        let width = frameWidth
        let height = frameHeight
        let footerH = stickyBottomPixels
        let totalH = currentTotalHeightLocked()
        lock.unlock()

        guard let first = snapshotFirst, width > 0, height > 0, totalH > 0 else {
            return nil
        }

        return composite(
            firstFrame: first,
            latestFrame: snapshotLatest,
            bodySlices: snapshotSlices,
            frameWidth: width,
            frameHeight: height,
            stickyBottomPixels: footerH,
            outputWidth: width,
            outputHeight: totalH
        )
    }

    // MARK: - Private Composite & Matching Algorithms

    private func currentTotalHeightLocked() -> Int {
        guard firstFrame != nil else { return 0 }
        return min(maxHeightPixels, frameHeight + appendedBodyHeight)
    }

    private func composite(
        firstFrame: CGImage,
        latestFrame: CGImage?,
        bodySlices: [CGImage],
        frameWidth: Int,
        frameHeight: Int,
        stickyBottomPixels: Int,
        outputWidth: Int,
        outputHeight: Int
    ) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: outputWidth,
            height: outputHeight,
            bitsPerComponent: 8,
            bytesPerRow: outputWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = (outputWidth == frameWidth) ? .none : .medium

        let footerH = bodySlices.isEmpty ? 0 : min(stickyBottomPixels, frameHeight / 2)
        let firstTopH = frameHeight - footerH
        let totalSourceH = firstTopH + bodySlices.reduce(0) { $0 + $1.height } + footerH
        guard totalSourceH > 0 else { return nil }

        let scaleX = CGFloat(outputWidth) / CGFloat(frameWidth)
        let scaleY = CGFloat(outputHeight) / CGFloat(totalSourceH)

        // CGContext origin is bottom-left; draw top-to-bottom tracking `cursorTop` from `outputHeight` down to 0.
        var cursorTop = CGFloat(outputHeight)

        // 1. Sticky header + initial body from `firstFrame`
        if let firstCrop = (footerH > 0)
            ? firstFrame.cropping(to: CGRect(x: 0, y: 0, width: frameWidth, height: firstTopH))
            : firstFrame
        {
            let drawH = CGFloat(firstCrop.height) * scaleY
            cursorTop -= drawH
            ctx.draw(firstCrop, in: CGRect(x: 0, y: cursorTop, width: CGFloat(frameWidth) * scaleX, height: drawH))
        }

        // 2. Appended scrolling body slices (header-free and footer-free)
        for slice in bodySlices {
            let drawH = CGFloat(slice.height) * scaleY
            cursorTop -= drawH
            ctx.draw(slice, in: CGRect(x: 0, y: cursorTop, width: CGFloat(frameWidth) * scaleX, height: drawH))
        }

        // 3. Sticky bottom footer ONCE at the very bottom (from latestFrame)
        if footerH > 0,
           let latest = latestFrame,
           let footerCrop = latest.cropping(
               to: CGRect(x: 0, y: frameHeight - footerH, width: frameWidth, height: footerH)
           )
        {
            let drawH = CGFloat(footerCrop.height) * scaleY
            cursorTop -= drawH
            ctx.draw(footerCrop, in: CGRect(x: 0, y: max(0, cursorTop), width: CGFloat(frameWidth) * scaleX, height: drawH))
        }

        return ctx.makeImage()
    }

    /// Builds a compact grayscale strip ignoring the rightmost scrollbar margin so moving scrollbars
    /// never pollute sticky-edge or scroll-delta correlation.
    private func buildStrip(from image: CGImage) -> DownsampledStrip? {
        let yStep = image.height > 900 ? 2 : 1
        let rows = max(8, image.height / yStep)

        // Exclude rightmost ~7% (8..24px) where macOS overlay scrollbars live, and tiny 2% left bezel
        let leftSkip = min(12, max(0, image.width / 40))
        let rightSkip = min(24, max(8, image.width / 14))
        let usableW = max(16, image.width - leftSkip - rightSkip)
        let cols = min(96, usableW)

        let cropRect = CGRect(x: leftSkip, y: 0, width: usableW, height: image.height)
        guard let bodySource = image.cropping(to: cropRect) else { return nil }

        var gray = [UInt8](repeating: 0, count: cols * rows)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = gray.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: cols,
                    height: rows,
                    bitsPerComponent: 8,
                    bytesPerRow: cols,
                    space: graySpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(bodySource, in: CGRect(x: 0, y: 0, width: cols, height: rows))
            return true
        }
        guard rendered else { return nil }

        return DownsampledStrip(cols: cols, rows: rows, yStep: yStep, luma: gray)
    }

    private func computeRegionMAD(
        _ a: DownsampledStrip,
        _ b: DownsampledStrip,
        rowStart: Int,
        rowEnd: Int
    ) -> Double {
        let s = max(0, rowStart)
        let e = min(min(a.rows, b.rows), rowEnd)
        guard e > s, a.cols == b.cols else { return 255.0 }
        let cols = a.cols
        let startIdx = s * cols
        let count = (e - s) * cols
        var sum = 0
        for i in startIdx..<(startIdx + count) {
            sum += abs(Int(a.luma[i]) - Int(b.luma[i]))
        }
        return Double(sum) / Double(count)
    }

    private func rowMAD(_ a: DownsampledStrip, rowA: Int, _ b: DownsampledStrip, rowB: Int) -> Double {
        let cols = a.cols
        let baseA = rowA * cols
        let baseB = rowB * cols
        var sum = 0
        for c in 0..<cols {
            sum += abs(Int(a.luma[baseA + c]) - Int(b.luma[baseB + c]))
        }
        return Double(sum) / Double(cols)
    }

    /// Scans inward from top and bottom to identify contiguous unchanged sticky header/footer rows.
    private func detectStickyMargins(prev: DownsampledStrip, curr: DownsampledStrip) -> (topRows: Int, bottomRows: Int) {
        let maxTop = Int(Double(curr.rows) * 0.36)
        let maxBottom = Int(Double(curr.rows) * 0.30)
        let threshold = 3.2

        var topRows = 0
        while topRows < maxTop {
            if rowMAD(prev, rowA: topRows, curr, rowB: topRows) <= threshold {
                topRows += 1
            } else {
                break
            }
        }

        var bottomRows = 0
        while bottomRows < maxBottom {
            let r = curr.rows - 1 - bottomRows
            if r <= topRows + 16 { break }
            if rowMAD(prev, rowA: r, curr, rowB: r) <= threshold {
                bottomRows += 1
            } else {
                break
            }
        }

        // Ignore tiny 1-2 row accidental border matches (not a real sticky bar)
        if topRows < 4 { topRows = 0 }
        if bottomRows < 4 { bottomRows = 0 }

        return (topRows, bottomRows)
    }

    /// Estimates the exact downward scroll offset (in downsampled rows) via high-variance anchor band
    /// matching + full-overlap cross-verification.
    private func estimateDownwardScrollDelta(
        prev: DownsampledStrip,
        curr: DownsampledStrip,
        bodyTopRow: Int,
        bodyBottomRow: Int
    ) -> Int? {
        let bodyH = bodyBottomRow - bodyTopRow
        guard bodyH >= 24 else { return nil }

        let minDelta = max(2, 4 / curr.yStep)
        let maxDelta = max(minDelta + 1, Int(Double(bodyH) * 0.86))

        // Choose a textured anchor band in the lower half of `prev`'s body so blank whitespace never mismatches
        let bandH = min(48, max(14, bodyH / 4))
        let searchAnchorMin = bodyTopRow + max(minDelta, bodyH / 5)
        let searchAnchorMax = bodyBottomRow - bandH
        guard searchAnchorMax >= searchAnchorMin else { return nil }

        var anchorStart = searchAnchorMax
        var bestAnchorScore = -1.0
        var y = searchAnchorMax
        while y >= searchAnchorMin {
            let variance = bandVarianceScore(prev, startRow: y, height: bandH)
            // Prefer closer-to-bottom bands once texture is strong (maximizes detectable scroll jump)
            let bottomProximityBonus = Double(y - searchAnchorMin) / Double(max(1, searchAnchorMax - searchAnchorMin))
            let combined = min(variance, 45.0) + bottomProximityBonus * 14.0
            if combined > bestAnchorScore {
                bestAnchorScore = combined
                anchorStart = y
            }
            y -= max(2, bandH / 4)
        }

        // Slide anchor upward in `curr` (`matchY = anchorStart - delta`) to find lowest SAD
        let maxSearchDelta = min(maxDelta, anchorStart - bodyTopRow)
        guard maxSearchDelta >= minDelta else { return nil }

        var bestDelta = -1
        var bestBandMAD = Double.greatestFiniteMagnitude
        var secondBestBandMAD = Double.greatestFiniteMagnitude

        for delta in minDelta...maxSearchDelta {
            let matchStart = anchorStart - delta
            let mad = bandMAD(prev, rowA: anchorStart, curr, rowB: matchStart, height: bandH)
            if mad < bestBandMAD {
                if bestDelta < 0 || abs(delta - bestDelta) > 4 {
                    secondBestBandMAD = bestBandMAD
                }
                bestBandMAD = mad
                bestDelta = delta
            } else if abs(delta - bestDelta) > 4 && mad < secondBestBandMAD {
                secondBestBandMAD = mad
            }
        }

        guard bestDelta >= minDelta, bestBandMAD <= 14.0 else {
            return nil
        }

        // Cross-verify across the ENTIRE overlapping scrolling body region to eliminate false harmonics
        let overlapHeight = bodyH - bestDelta
        guard overlapHeight >= 10 else { return nil }

        let fullOverlapMAD = bandMAD(
            prev,
            rowA: bodyTopRow + bestDelta,
            curr,
            rowB: bodyTopRow,
            height: overlapHeight
        )
        let zeroShiftMAD = computeRegionMAD(prev, curr, rowStart: bodyTopRow, rowEnd: bodyBottomRow)

        guard fullOverlapMAD <= 14.5, fullOverlapMAD < zeroShiftMAD * 0.85 else {
            return nil
        }

        // If the match is completely ambiguous on a featureless solid canvas, reject conservatively
        if bestBandMAD > 2.0 && secondBestBandMAD < bestBandMAD * 1.03 && fullOverlapMAD > 6.0 {
            return nil
        }

        return bestDelta
    }

    private func bandMAD(
        _ a: DownsampledStrip,
        rowA: Int,
        _ b: DownsampledStrip,
        rowB: Int,
        height: Int
    ) -> Double {
        let cols = a.cols
        let count = height * cols
        guard count > 0 else { return 255.0 }
        var baseA = rowA * cols
        var baseB = rowB * cols
        var sum = 0

        a.luma.withUnsafeBufferPointer { aBuf in
            b.luma.withUnsafeBufferPointer { bBuf in
                guard let ap = aBuf.baseAddress, let bp = bBuf.baseAddress else { return }
                for _ in 0..<height {
                    for c in 0..<cols {
                        sum += abs(Int(ap[baseA + c]) - Int(bp[baseB + c]))
                    }
                    baseA += cols
                    baseB += cols
                }
            }
        }
        return Double(sum) / Double(count)
    }

    /// Measures combined horizontal + vertical visual detail inside a candidate template band.
    private func bandVarianceScore(_ strip: DownsampledStrip, startRow: Int, height: Int) -> Double {
        let cols = strip.cols
        guard height >= 2, cols >= 2 else { return 0 }
        var gradSum = 0
        var samples = 0
        for r in startRow..<(startRow + height - 1) {
            let rowBase = r * cols
            let nextBase = (r + 1) * cols
            for c in stride(from: 0, to: cols - 1, by: 2) {
                let v = Int(strip.luma[rowBase + c])
                let gx = abs(v - Int(strip.luma[rowBase + c + 1]))
                let gy = abs(v - Int(strip.luma[nextBase + c]))
                gradSum += gx + gy
                samples += 1
            }
        }
        return samples > 0 ? Double(gradSum) / Double(samples) : 0
    }
}
