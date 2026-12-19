import Accelerate
import CoreGraphics
import Foundation

/// Immutable, 1x-logical-point visual edge & color map built once per display freeze.
/// Enables `< 1ms` zero-permission sub-element contour detection (4-way edge raycast +
/// bounded flood-box + gutter expansion) and magnetic structural line extraction on both
/// Apple Silicon and Intel Macs.
public struct VisualBoundaryMap: Sendable {
    public let width: Int
    public let height: Int
    public let screenSize: CGSize

    /// 1x logical-point 4-byte pixels (`width * height * 4`). Color channels live in bytes `0, 1, 2`
    /// (either `[R, G, B, A]` or `[B, G, R, A]` — channel order does not affect max-channel diffs).
    private let pixels: [UInt8]
    /// Horizontal backward-difference max-channel edge magnitude (`width * height`): detects vertical borders.
    private let edgeX: [UInt8]
    /// Vertical backward-difference max-channel edge magnitude (`width * height`): detects horizontal borders.
    private let edgeY: [UInt8]
    /// Column-major prefix sum of binary strong vertical edge pixels: `colEdgePrefix[x * (height + 1) + y]`.
    private let colEdgePrefix: [UInt16]
    /// Row-major prefix sum of binary strong horizontal edge pixels: `rowEdgePrefix[y * (width + 1) + x]`.
    private let rowEdgePrefix: [UInt16]

    private static let strongEdgeThreshold: UInt8 = 12
    private static let weakEdgeThreshold: UInt8 = 8

    /// Builds a `VisualBoundaryMap` from a frozen Retina `CGImage` and its logical `screenSize`.
    /// Uses zero-copy `Accelerate/vImage` scaling when the source pixel format is 32-bit RGBA/BGRA,
    /// with a universal `CGContext` fallback for any HDR/P3/non-32bpp display formats.
    public static func build(from cgImage: CGImage, screenSize: CGSize) -> VisualBoundaryMap? {
        let targetW = max(1, Int(screenSize.width.rounded()))
        let targetH = max(1, Int(screenSize.height.rounded()))
        guard targetW >= 8, targetH >= 8, cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }

        guard let pixels = extract1xPixels(from: cgImage, targetW: targetW, targetH: targetH) else {
            return nil
        }

        let pixelCount = targetW * targetH
        var edgeX = [UInt8](repeating: 0, count: pixelCount)
        var edgeY = [UInt8](repeating: 0, count: pixelCount)
        var rowEdgePrefix = [UInt16](repeating: 0, count: targetH * (targetW + 1))
        var colEdgePrefix = [UInt16](repeating: 0, count: targetW * (targetH + 1))

        let strongT = strongEdgeThreshold
        let strideBytes = targetW * 4

        pixels.withUnsafeBufferPointer { pxBuf in
            guard let px = pxBuf.baseAddress else { return }
            edgeX.withUnsafeMutableBufferPointer { exBuf in
                edgeY.withUnsafeMutableBufferPointer { eyBuf in
                    rowEdgePrefix.withUnsafeMutableBufferPointer { rpBuf in
                        guard let ex = exBuf.baseAddress,
                              let ey = eyBuf.baseAddress,
                              let rp = rpBuf.baseAddress
                        else { return }

                        for y in 0..<targetH {
                            let rowPixelOffset = y * targetW
                            let rowByteOffset = y * strideBytes
                            let prevRowByteOffset = (y > 0 ? (y - 1) * strideBytes : 0)
                            let rpRowBase = y * (targetW + 1)
                            var rowAccum: UInt16 = 0
                            rp[rpRowBase] = 0

                            for x in 0..<targetW {
                                let pIdx = rowByteOffset + x * 4
                                let c0 = Int(px[pIdx])
                                let c1 = Int(px[pIdx + 1])
                                let c2 = Int(px[pIdx + 2])

                                if x > 0 {
                                    let lIdx = pIdx - 4
                                    let d0 = abs(c0 - Int(px[lIdx]))
                                    let d1 = abs(c1 - Int(px[lIdx + 1]))
                                    let d2 = abs(c2 - Int(px[lIdx + 2]))
                                    let maxDX = max(d0, max(d1, d2))
                                    ex[rowPixelOffset + x] = UInt8(clamping: maxDX)
                                }

                                var strongY: UInt16 = 0
                                if y > 0 {
                                    let uIdx = prevRowByteOffset + x * 4
                                    let d0 = abs(c0 - Int(px[uIdx]))
                                    let d1 = abs(c1 - Int(px[uIdx + 1]))
                                    let d2 = abs(c2 - Int(px[uIdx + 2]))
                                    let maxDY = max(d0, max(d1, d2))
                                    let clamped = UInt8(clamping: maxDY)
                                    ey[rowPixelOffset + x] = clamped
                                    if clamped >= strongT {
                                        strongY = 1
                                    }
                                }

                                rowAccum &+= strongY
                                rp[rpRowBase + x + 1] = rowAccum
                            }
                        }
                    }
                }
            }
        }

        // Build column-major vertical edge prefix sums in a tight sequential pass per column.
        edgeX.withUnsafeBufferPointer { exBuf in
            colEdgePrefix.withUnsafeMutableBufferPointer { cpBuf in
                guard let ex = exBuf.baseAddress, let cp = cpBuf.baseAddress else { return }
                let colStride = targetH + 1
                for x in 0..<targetW {
                    let cpColBase = x * colStride
                    var colAccum: UInt16 = 0
                    cp[cpColBase] = 0
                    var idx = x
                    for y in 0..<targetH {
                        if ex[idx] >= strongT {
                            colAccum &+= 1
                        }
                        cp[cpColBase + y + 1] = colAccum
                        idx += targetW
                    }
                }
            }
        }

        return VisualBoundaryMap(
            width: targetW,
            height: targetH,
            screenSize: screenSize,
            pixels: pixels,
            edgeX: edgeX,
            edgeY: edgeY,
            colEdgePrefix: colEdgePrefix,
            rowEdgePrefix: rowEdgePrefix
        )
    }

    /// Detects nested visual UI contours (buttons, cards, panels, sidebars, images) containing
    /// `localPoint` (screen-local AppKit bottom-left points) clipped to `withinWindowLocal`.
    public func detectContours(
        atLocalPoint localPoint: CGPoint,
        withinWindowLocal: CGRect,
        windowID: CGWindowID? = nil
    ) -> [BoundaryCandidate] {
        guard width >= 8, height >= 8 else { return [] }

        let roiLocal = CoordinateMapper.clampRect(
            withinWindowLocal,
            to: CGRect(x: 0, y: 0, width: screenSize.width, height: screenSize.height)
        )
        guard roiLocal.width >= 20, roiLocal.height >= 20 else { return [] }

        let cx = min(max(Int(localPoint.x.rounded(.down)), 0), width - 1)
        let cy = min(max(Int((screenSize.height - localPoint.y).rounded(.down)), 0), height - 1)

        let roiMinX = min(max(Int(roiLocal.minX.rounded(.down)), 0), width - 1)
        let roiMaxX = min(max(Int(roiLocal.maxX.rounded(.up)), roiMinX + 1), width)
        let roiMinY = min(max(Int((screenSize.height - roiLocal.maxY).rounded(.down)), 0), height - 1)
        let roiMaxY = min(max(Int((screenSize.height - roiLocal.minY).rounded(.up)), roiMinY + 1), height)

        guard cx >= roiMinX, cx < roiMaxX, cy >= roiMinY, cy < roiMaxY else {
            return []
        }

        let roiWidth = roiMaxX - roiMinX
        let roiHeight = roiMaxY - roiMinY

        // 1. 4-Way continuity-verified edge raycast -> concentric structural walls
        let leftWalls = castHorizontalWalls(
            startX: cx, y: cy, step: -1, limit: roiMinX,
            roiMinY: roiMinY, roiMaxY: roiMaxY, maxWalls: 5
        )
        let rightWalls = castHorizontalWalls(
            startX: cx + 1, y: cy, step: 1, limit: roiMaxX,
            roiMinY: roiMinY, roiMaxY: roiMaxY, maxWalls: 5
        )
        let topWalls = castVerticalWalls(
            x: cx, startY: cy, step: -1, limit: roiMinY,
            roiMinX: roiMinX, roiMaxX: roiMaxX, maxWalls: 5
        )
        let bottomWalls = castVerticalWalls(
            x: cx, startY: cy + 1, step: 1, limit: roiMaxY,
            roiMinX: roiMinX, roiMaxX: roiMaxX, maxWalls: 5
        )

        var rawCandidates: [BoundaryCandidate] = []
        rawCandidates.reserveCapacity(12)

        // 2. Assemble concentric rectangles from mutually consistent opposite walls
        var assembledCount = 0
        for lw in leftWalls {
            for rw in rightWalls {
                let boxW = rw.coord - lw.coord
                guard boxW >= 20, boxW <= roiWidth else { continue }
                for tw in topWalls {
                    // Reject early if left/right wall spans don't plausibly reach top edge
                    let cornerTol = min(14, max(6, boxW / 6))
                    if !lw.isBoundary && lw.spanStart > tw.coord + cornerTol { continue }
                    if !rw.isBoundary && rw.spanStart > tw.coord + cornerTol { continue }

                    for bw in bottomWalls {
                        let boxH = bw.coord - tw.coord
                        guard boxH >= 20, boxH <= roiHeight else { continue }
                        // Skip exact enclosing window rect (already provided by Tier 1)
                        if boxW >= roiWidth - 2 && boxH >= roiHeight - 2 { continue }

                        let vTol = min(14, max(6, boxH / 6))
                        if !lw.isBoundary && lw.spanEnd < bw.coord - vTol { continue }
                        if !rw.isBoundary && rw.spanEnd < bw.coord - vTol { continue }
                        if !tw.isBoundary && (tw.spanStart > lw.coord + cornerTol || tw.spanEnd < rw.coord - cornerTol) { continue }
                        if !bw.isBoundary && (bw.spanStart > lw.coord + cornerTol || bw.spanEnd < rw.coord - cornerTol) { continue }

                        let score = scoreRectangle(
                            x1: lw.coord, y1: tw.coord, x2: rw.coord, y2: bw.coord,
                            leftIsBoundary: lw.isBoundary, rightIsBoundary: rw.isBoundary,
                            topIsBoundary: tw.isBoundary, bottomIsBoundary: bw.isBoundary
                        )
                        guard score >= 0.62 else { continue }

                        let localRect = topLeftRectToLocal(x1: lw.coord, y1: tw.coord, x2: rw.coord, y2: bw.coord)
                        let label = inferVisualRoleLabel(
                            rect: localRect,
                            windowRect: roiLocal
                        )
                        rawCandidates.append(
                            BoundaryCandidate(
                                rectLocal: localRect,
                                source: .visualContour,
                                roleLabel: label,
                                confidence: score,
                                windowID: windowID
                            )
                        )
                        assembledCount += 1
                        if assembledCount >= 24 { break }
                    }
                    if assembledCount >= 24 { break }
                }
                if assembledCount >= 24 { break }
            }
            if assembledCount >= 24 { break }
        }

        // 3. Uniform-surface bounded flood-box fallback (catches borderless pills, soft-shadow cards)
        let hasTightMatch = rawCandidates.contains {
            $0.rectLocal.width < roiLocal.width * 0.7 && $0.rectLocal.height < roiLocal.height * 0.7 && $0.confidence >= 0.78
        }
        if !hasTightMatch, isUniformPatch(cx: cx, cy: cy) {
            if let floodRect = boundedFloodBox(
                seedX: cx, seedY: cy,
                roiMinX: roiMinX, roiMaxX: roiMaxX,
                roiMinY: roiMinY, roiMaxY: roiMaxY
            ) {
                let localRect = topLeftRectToLocal(
                    x1: floodRect.minX, y1: floodRect.minY,
                    x2: floodRect.maxX, y2: floodRect.maxY
                )
                let label = inferVisualRoleLabel(rect: localRect, windowRect: roiLocal)
                rawCandidates.append(
                    BoundaryCandidate(
                        rectLocal: localRect,
                        source: .visualContour,
                        roleLabel: label,
                        confidence: floodRect.confidence,
                        windowID: windowID
                    )
                )
            }
        } else if rawCandidates.isEmpty {
            // 4. Content-on-canvas gutter expansion (photo/code block/chart sitting on uniform background)
            if let gutterRect = expandContentGutterBox(
                seedX: cx, seedY: cy,
                roiMinX: roiMinX, roiMaxX: roiMaxX,
                roiMinY: roiMinY, roiMaxY: roiMaxY
            ) {
                let localRect = topLeftRectToLocal(
                    x1: gutterRect.minX, y1: gutterRect.minY,
                    x2: gutterRect.maxX, y2: gutterRect.maxY
                )
                let label = inferVisualRoleLabel(rect: localRect, windowRect: roiLocal)
                rawCandidates.append(
                    BoundaryCandidate(
                        rectLocal: localRect,
                        source: .visualContour,
                        roleLabel: label,
                        confidence: 0.72,
                        windowID: windowID
                    )
                )
            }
        }

        // Light internal dedup before returning to BoundaryResolver
        return deduplicateLocalCandidates(rawCandidates)
    }

    /// Extracts strong vertical X and horizontal Y structural divider coordinates inside `roiLocal`
    /// for `MagneticSnapEngine` in O(W + H) time using the precomputed edge prefix sums.
    public func structuralEdgeLines(
        in roiLocal: CGRect,
        minCoverage: Float = 0.55,
        maxLinesPerAxis: Int = 24
    ) -> (verticalX: [CGFloat], horizontalY: [CGFloat]) {
        guard width >= 8, height >= 8 else { return ([], []) }

        let clamped = CoordinateMapper.clampRect(
            roiLocal,
            to: CGRect(x: 0, y: 0, width: screenSize.width, height: screenSize.height)
        )
        let x0 = min(max(Int(clamped.minX.rounded(.down)), 1), width - 1)
        let x1 = min(max(Int(clamped.maxX.rounded(.up)), x0 + 1), width)
        let y0 = min(max(Int((screenSize.height - clamped.maxY).rounded(.down)), 1), height - 1)
        let y1 = min(max(Int((screenSize.height - clamped.minY).rounded(.up)), y0 + 1), height)

        let spanH = y1 - y0
        let spanW = x1 - x0
        guard spanW >= 16, spanH >= 16 else { return ([], []) }

        var scoredX: [(coord: Int, cov: Float)] = []
        scoredX.reserveCapacity(32)
        for x in x0..<x1 {
            let cov = verticalCoverage(x: x, yStart: y0, yEnd: y1)
            if cov >= minCoverage {
                scoredX.append((x, cov))
            }
        }
        let pickedX = nonMaxSuppressLines(scoredX, minGap: 6, limit: maxLinesPerAxis)
            .map { CGFloat($0) }

        var scoredY: [(coord: Int, cov: Float)] = []
        scoredY.reserveCapacity(32)
        for y in y0..<y1 {
            let cov = horizontalCoverage(y: y, xStart: x0, xEnd: x1)
            if cov >= minCoverage {
                scoredY.append((y, cov))
            }
        }
        let pickedY = nonMaxSuppressLines(scoredY, minGap: 6, limit: maxLinesPerAxis)
            .map { screenSize.height - CGFloat($0) }

        return (verticalX: pickedX, horizontalY: pickedY)
    }

    // MARK: - Internal Accessors for PixelRulerEngine

    @inline(__always)
    internal func horizontalEdgeMagnitude(x: Int, y: Int) -> UInt8 {
        edgeX[y * width + x]
    }

    @inline(__always)
    internal func verticalEdgeMagnitude(x: Int, y: Int) -> UInt8 {
        edgeY[y * width + x]
    }

    @inline(__always)
    internal func rawColorChannels(x: Int, y: Int) -> (Int, Int, Int) {
        let idx = (y * width + x) * 4
        return (Int(pixels[idx]), Int(pixels[idx + 1]), Int(pixels[idx + 2]))
    }

    // MARK: - Raycasting & Edge Support Helpers

    private struct StructuralWall {
        let coord: Int
        let spanStart: Int
        let spanEnd: Int
        let isBoundary: Bool
    }

    private func castHorizontalWalls(
        startX: Int,
        y: Int,
        step: Int,
        limit: Int,
        roiMinY: Int,
        roiMaxY: Int,
        maxWalls: Int
    ) -> [StructuralWall] {
        var walls: [StructuralWall] = []
        walls.reserveCapacity(maxWalls + 1)

        var x = startX
        let rowOffset = y * width
        let strongT = Self.strongEdgeThreshold

        while (step < 0 ? x > limit : x < limit) {
            if x > 0 && x < width && edgeX[rowOffset + x] >= strongT {
                // Cluster adjacent edge pixels (2-3px strokes / AA transitions) and pick peak
                var peakX = x
                var peakVal = edgeX[rowOffset + x]
                var probe = x + step
                var clusterSteps = 0
                while clusterSteps < 3 && (step < 0 ? probe > limit : probe < limit) {
                    if probe > 0 && probe < width && edgeX[rowOffset + probe] >= strongT {
                        if edgeX[rowOffset + probe] > peakVal {
                            peakVal = edgeX[rowOffset + probe]
                            peakX = probe
                        }
                        x = probe
                        probe += step
                        clusterSteps += 1
                    } else {
                        break
                    }
                }

                let (sStart, sEnd) = traceVerticalSpan(x: peakX, seedY: y, minY: roiMinY, maxY: roiMaxY)
                let spanLen = sEnd - sStart
                if spanLen >= 18 {
                    let cov = max(
                        verticalCoverage(x: peakX, yStart: sStart, yEnd: sEnd),
                        peakX > 0 ? verticalCoverage(x: peakX - 1, yStart: sStart, yEnd: sEnd) : 0
                    )
                    if cov >= 0.65 {
                        if let last = walls.last, abs(last.coord - peakX) < 6 {
                            // Too close to previous wall; keep the first crisp wall
                        } else {
                            walls.append(StructuralWall(coord: peakX, spanStart: sStart, spanEnd: sEnd, isBoundary: false))
                            if walls.count >= maxWalls { break }
                        }
                    }
                }
            }
            x += step
        }

        // Always append the ROI boundary itself so split-view sidebars touching the window edge match.
        walls.append(StructuralWall(coord: limit, spanStart: roiMinY, spanEnd: roiMaxY, isBoundary: true))
        return walls
    }

    private func castVerticalWalls(
        x: Int,
        startY: Int,
        step: Int,
        limit: Int,
        roiMinX: Int,
        roiMaxX: Int,
        maxWalls: Int
    ) -> [StructuralWall] {
        var walls: [StructuralWall] = []
        walls.reserveCapacity(maxWalls + 1)

        var y = startY
        let strongT = Self.strongEdgeThreshold

        while (step < 0 ? y > limit : y < limit) {
            if y > 0 && y < height && edgeY[y * width + x] >= strongT {
                var peakY = y
                var peakVal = edgeY[y * width + x]
                var probe = y + step
                var clusterSteps = 0
                while clusterSteps < 3 && (step < 0 ? probe > limit : probe < limit) {
                    if probe > 0 && probe < height && edgeY[probe * width + x] >= strongT {
                        if edgeY[probe * width + x] > peakVal {
                            peakVal = edgeY[probe * width + x]
                            peakY = probe
                        }
                        y = probe
                        probe += step
                        clusterSteps += 1
                    } else {
                        break
                    }
                }

                let (sStart, sEnd) = traceHorizontalSpan(y: peakY, seedX: x, minX: roiMinX, maxX: roiMaxX)
                let spanLen = sEnd - sStart
                if spanLen >= 18 {
                    let cov = max(
                        horizontalCoverage(y: peakY, xStart: sStart, xEnd: sEnd),
                        peakY > 0 ? horizontalCoverage(y: peakY - 1, xStart: sStart, xEnd: sEnd) : 0
                    )
                    if cov >= 0.65 {
                        if let last = walls.last, abs(last.coord - peakY) < 6 {
                            // skip duplicate adjacent wall
                        } else {
                            walls.append(StructuralWall(coord: peakY, spanStart: sStart, spanEnd: sEnd, isBoundary: false))
                            if walls.count >= maxWalls { break }
                        }
                    }
                }
            }
            y += step
        }

        walls.append(StructuralWall(coord: limit, spanStart: roiMinX, spanEnd: roiMaxX, isBoundary: true))
        return walls
    }

    private func traceVerticalSpan(x: Int, seedY: Int, minY: Int, maxY: Int) -> (Int, Int) {
        let weakT = Self.weakEdgeThreshold
        let maxGap = 4

        var topY = seedY
        var gap = 0
        var y = seedY - 1
        while y >= minY {
            if hasVerticalEdgeNear(x: x, y: y, threshold: weakT) {
                topY = y
                gap = 0
            } else {
                gap += 1
                if gap > maxGap { break }
            }
            y -= 1
        }

        var botY = seedY + 1
        gap = 0
        y = seedY + 1
        while y < maxY {
            if hasVerticalEdgeNear(x: x, y: y, threshold: weakT) {
                botY = y + 1
                gap = 0
            } else {
                gap += 1
                if gap > maxGap { break }
            }
            y += 1
        }

        return (topY, botY)
    }

    private func traceHorizontalSpan(y: Int, seedX: Int, minX: Int, maxX: Int) -> (Int, Int) {
        let weakT = Self.weakEdgeThreshold
        let maxGap = 4

        var leftX = seedX
        var gap = 0
        var x = seedX - 1
        while x >= minX {
            if hasHorizontalEdgeNear(x: x, y: y, threshold: weakT) {
                leftX = x
                gap = 0
            } else {
                gap += 1
                if gap > maxGap { break }
            }
            x -= 1
        }

        var rightX = seedX + 1
        gap = 0
        x = seedX + 1
        while x < maxX {
            if hasHorizontalEdgeNear(x: x, y: y, threshold: weakT) {
                rightX = x + 1
                gap = 0
            } else {
                gap += 1
                if gap > maxGap { break }
            }
            x += 1
        }

        return (leftX, rightX)
    }

    @inline(__always)
    private func hasVerticalEdgeNear(x: Int, y: Int, threshold: UInt8) -> Bool {
        let row = y * width
        if edgeX[row + x] >= threshold { return true }
        if x > 0 && edgeX[row + x - 1] >= threshold { return true }
        if x + 1 < width && edgeX[row + x + 1] >= threshold { return true }
        return false
    }

    @inline(__always)
    private func hasHorizontalEdgeNear(x: Int, y: Int, threshold: UInt8) -> Bool {
        if edgeY[y * width + x] >= threshold { return true }
        if y > 0 && edgeY[(y - 1) * width + x] >= threshold { return true }
        if y + 1 < height && edgeY[(y + 1) * width + x] >= threshold { return true }
        return false
    }

    @inline(__always)
    private func verticalCoverage(x: Int, yStart: Int, yEnd: Int) -> Float {
        let clampedX = min(max(x, 0), width - 1)
        let s = min(max(yStart, 0), height)
        let e = min(max(yEnd, s), height)
        let len = e - s
        guard len > 0 else { return 0 }
        let base = clampedX * (height + 1)
        let hits = colEdgePrefix[base + e] &- colEdgePrefix[base + s]
        return Float(hits) / Float(len)
    }

    @inline(__always)
    private func horizontalCoverage(y: Int, xStart: Int, xEnd: Int) -> Float {
        let clampedY = min(max(y, 0), height - 1)
        let s = min(max(xStart, 0), width)
        let e = min(max(xEnd, s), width)
        let len = e - s
        guard len > 0 else { return 0 }
        let base = clampedY * (width + 1)
        let hits = rowEdgePrefix[base + e] &- rowEdgePrefix[base + s]
        return Float(hits) / Float(len)
    }

    private func scoreRectangle(
        x1: Int, y1: Int, x2: Int, y2: Int,
        leftIsBoundary: Bool, rightIsBoundary: Bool,
        topIsBoundary: Bool, bottomIsBoundary: Bool
    ) -> Float {
        let w = x2 - x1
        let h = y2 - y1
        guard w >= 20, h >= 20 else { return 0 }

        // Exclude rounded corners (`cornerRadius = 8..12pt`) when computing O(1) perimeter support.
        let cornerInsetX = min(12, w / 4)
        let cornerInsetY = min(12, h / 4)

        let hs = x1 + cornerInsetX
        let he = x2 - cornerInsetX
        let vs = y1 + cornerInsetY
        let ve = y2 - cornerInsetY

        let leftCov: Float = leftIsBoundary
            ? 0.85
            : max(verticalCoverage(x: x1, yStart: vs, yEnd: ve),
                  x1 + 1 < width ? verticalCoverage(x: x1 + 1, yStart: vs, yEnd: ve) : 0)
        let rightCov: Float = rightIsBoundary
            ? 0.85
            : max(verticalCoverage(x: x2, yStart: vs, yEnd: ve),
                  x2 > 0 ? verticalCoverage(x: x2 - 1, yStart: vs, yEnd: ve) : 0)
        let topCov: Float = topIsBoundary
            ? 0.85
            : max(horizontalCoverage(y: y1, xStart: hs, xEnd: he),
                  y1 + 1 < height ? horizontalCoverage(y: y1 + 1, xStart: hs, xEnd: he) : 0)
        let bottomCov: Float = bottomIsBoundary
            ? 0.85
            : max(horizontalCoverage(y: y2, xStart: hs, xEnd: he),
                  y2 > 0 ? horizontalCoverage(y: y2 - 1, xStart: hs, xEnd: he) : 0)

        // Require at least 3 edges to have real structural support
        let realBoundaryCount = (leftIsBoundary ? 0 : 1) + (rightIsBoundary ? 0 : 1)
            + (topIsBoundary ? 0 : 1) + (bottomIsBoundary ? 0 : 1)
        if realBoundaryCount == 0 { return 0 }

        let minCov = min(min(leftCov, rightCov), min(topCov, bottomCov))
        if minCov < 0.35 { return 0 }

        var score = (leftCov + rightCov + topCov + bottomCov) * 0.25

        // Bonus for clear color step across the border (inner 3px vs outer 3px)
        let midX = (x1 + x2) / 2
        let midY = (y1 + y2) / 2
        var contrastSides = 0
        if !leftIsBoundary && x1 >= 3 && x1 + 3 < width && pixelDiff(x1 - 3, midY, x1 + 3, midY) >= 10 {
            contrastSides += 1
        }
        if !rightIsBoundary && x2 >= 3 && x2 + 3 < width && pixelDiff(x2 - 3, midY, x2 + 3, midY) >= 10 {
            contrastSides += 1
        }
        if !topIsBoundary && y1 >= 3 && y1 + 3 < height && pixelDiff(midX, y1 - 3, midX, y1 + 3) >= 10 {
            contrastSides += 1
        }
        if !bottomIsBoundary && y2 >= 3 && y2 + 3 < height && pixelDiff(midX, y2 - 3, midX, y2 + 3) >= 10 {
            contrastSides += 1
        }
        score += Float(contrastSides) * 0.03

        return min(score, 1.0)
    }

    // MARK: - Uniform Surface Bounded Flood-Box Fallback

    private struct PixelBox {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int
        let confidence: Float
    }

    private func isUniformPatch(cx: Int, cy: Int) -> Bool {
        let baseIdx = (cy * width + cx) * 4
        let s0 = Int(pixels[baseIdx])
        let s1 = Int(pixels[baseIdx + 1])
        let s2 = Int(pixels[baseIdx + 2])

        let yStart = max(0, cy - 2)
        let yEnd = min(height - 1, cy + 2)
        let xStart = max(0, cx - 2)
        let xEnd = min(width - 1, cx + 2)

        for y in yStart...yEnd {
            for x in xStart...xEnd {
                let idx = (y * width + x) * 4
                let diff = max(
                    abs(Int(pixels[idx]) - s0),
                    max(abs(Int(pixels[idx + 1]) - s1), abs(Int(pixels[idx + 2]) - s2))
                )
                if diff > 10 { return false }
            }
        }
        return true
    }

    private func boundedFloodBox(
        seedX: Int,
        seedY: Int,
        roiMinX: Int,
        roiMaxX: Int,
        roiMinY: Int,
        roiMaxY: Int
    ) -> PixelBox? {
        let step = 2
        let gridW = max(1, (roiMaxX - roiMinX + step - 1) / step)
        let gridH = max(1, (roiMaxY - roiMinY + step - 1) / step)
        let maxVisited = 28_000

        let seedIdx = (seedY * width + seedX) * 4
        let s0 = Int(pixels[seedIdx])
        let s1 = Int(pixels[seedIdx + 1])
        let s2 = Int(pixels[seedIdx + 2])

        let startGX = min(max((seedX - roiMinX) / step, 0), gridW - 1)
        let startGY = min(max((seedY - roiMinY) / step, 0), gridH - 1)

        var visited = [UInt8](repeating: 0, count: gridW * gridH)
        var queue = [Int]()
        queue.reserveCapacity(1024)

        let startCell = startGY * gridW + startGX
        visited[startCell] = 1
        queue.append(startCell)

        var head = 0
        var minGX = startGX
        var maxGX = startGX
        var minGY = startGY
        var maxGY = startGY
        let tol = 10

        while head < queue.count {
            if queue.count > maxVisited {
                return nil // Unbounded window background — abort fast
            }
            let cell = queue[head]
            head += 1
            let gx = cell % gridW
            let gy = cell / gridW

            if gx < minGX { minGX = gx }
            if gx > maxGX { maxGX = gx }
            if gy < minGY { minGY = gy }
            if gy > maxGY { maxGY = gy }

            let neighbors: [(Int, Int)] = [(gx - 1, gy), (gx + 1, gy), (gx, gy - 1), (gx, gy + 1)]
            for (nx, ny) in neighbors {
                guard nx >= 0, nx < gridW, ny >= 0, ny < gridH else { continue }
                let nCell = ny * gridW + nx
                if visited[nCell] != 0 { continue }

                let px = min(roiMinX + nx * step, width - 1)
                let py = min(roiMinY + ny * step, height - 1)
                let idx = (py * width + px) * 4
                let diff = max(
                    abs(Int(pixels[idx]) - s0),
                    max(abs(Int(pixels[idx + 1]) - s1), abs(Int(pixels[idx + 2]) - s2))
                )
                if diff <= tol {
                    visited[nCell] = 1
                    queue.append(nCell)
                }
            }
        }

        let boxMinX = max(roiMinX, roiMinX + minGX * step)
        let boxMaxX = min(roiMaxX, roiMinX + (maxGX + 1) * step)
        let boxMinY = max(roiMinY, roiMinY + minGY * step)
        let boxMaxY = min(roiMaxY, roiMinY + (maxGY + 1) * step)

        let w = boxMaxX - boxMinX
        let h = boxMaxY - boxMinY
        guard w >= 20, h >= 20 else { return nil }
        if w >= (roiMaxX - roiMinX) - 4 && h >= (roiMaxY - roiMinY) - 4 { return nil }

        let bboxCells = max(1, (maxGX - minGX + 1) * (maxGY - minGY + 1))
        let fillRatio = Float(queue.count) / Float(bboxCells)
        guard fillRatio >= 0.56 else { return nil }

        // Refine exact 1px outer edges around the 2px-strided bbox
        let refinedMinX = refineFloodEdgeHorizontal(x: boxMinX, y1: boxMinY, y2: boxMaxY, dir: -1, limit: roiMinX, s0: s0, s1: s1, s2: s2, tol: tol)
        let refinedMaxX = refineFloodEdgeHorizontal(x: boxMaxX - 1, y1: boxMinY, y2: boxMaxY, dir: 1, limit: roiMaxX - 1, s0: s0, s1: s1, s2: s2, tol: tol) + 1
        let refinedMinY = refineFloodEdgeVertical(y: boxMinY, x1: boxMinX, x2: boxMaxX, dir: -1, limit: roiMinY, s0: s0, s1: s1, s2: s2, tol: tol)
        let refinedMaxY = refineFloodEdgeVertical(y: boxMaxY - 1, x1: boxMinX, x2: boxMaxX, dir: 1, limit: roiMaxY - 1, s0: s0, s1: s1, s2: s2, tol: tol) + 1

        let confidence = min(0.92, 0.55 + fillRatio * 0.35)
        return PixelBox(
            minX: refinedMinX, minY: refinedMinY,
            maxX: refinedMaxX, maxY: refinedMaxY,
            confidence: confidence
        )
    }

    private func refineFloodEdgeHorizontal(
        x: Int, y1: Int, y2: Int, dir: Int, limit: Int,
        s0: Int, s1: Int, s2: Int, tol: Int
    ) -> Int {
        var best = x
        let midY = (y1 + y2) / 2
        for delta in 1...2 {
            let nx = x + dir * delta
            guard (dir < 0 ? nx >= limit : nx <= limit) else { break }
            let idx = (midY * width + nx) * 4
            let diff = max(abs(Int(pixels[idx]) - s0), max(abs(Int(pixels[idx + 1]) - s1), abs(Int(pixels[idx + 2]) - s2)))
            if diff <= tol {
                best = nx
            } else {
                break
            }
        }
        return best
    }

    private func refineFloodEdgeVertical(
        y: Int, x1: Int, x2: Int, dir: Int, limit: Int,
        s0: Int, s1: Int, s2: Int, tol: Int
    ) -> Int {
        var best = y
        let midX = (x1 + x2) / 2
        for delta in 1...2 {
            let ny = y + dir * delta
            guard (dir < 0 ? ny >= limit : ny <= limit) else { break }
            let idx = (ny * width + midX) * 4
            let diff = max(abs(Int(pixels[idx]) - s0), max(abs(Int(pixels[idx + 1]) - s1), abs(Int(pixels[idx + 2]) - s2)))
            if diff <= tol {
                best = ny
            } else {
                break
            }
        }
        return best
    }

    // MARK: - Content-on-Canvas Gutter Expansion

    private func expandContentGutterBox(
        seedX: Int,
        seedY: Int,
        roiMinX: Int,
        roiMaxX: Int,
        roiMinY: Int,
        roiMaxY: Int
    ) -> PixelBox? {
        // Probe outward from textured content until finding quiet 4px vertical/horizontal gutters
        let maxSearch = 360
        let leftLimit = max(roiMinX, seedX - maxSearch)
        let rightLimit = min(roiMaxX, seedX + maxSearch)
        let topLimit = max(roiMinY, seedY - maxSearch)
        let botLimit = min(roiMaxY, seedY + maxSearch)

        let bandTop = max(roiMinY, seedY - 12)
        let bandBot = min(roiMaxY, seedY + 12)
        let bandLeft = max(roiMinX, seedX - 12)
        let bandRight = min(roiMaxX, seedX + 12)

        func isQuietCol(_ x: Int) -> Bool {
            verticalCoverage(x: x, yStart: bandTop, yEnd: bandBot) < 0.04
        }
        func isQuietRow(_ y: Int) -> Bool {
            horizontalCoverage(y: y, xStart: bandLeft, xEnd: bandRight) < 0.04
        }

        var x1 = seedX
        var quiet = 0
        var x = seedX - 1
        while x >= leftLimit {
            if isQuietCol(x) {
                quiet += 1
                if quiet >= 4 { x1 = x + quiet; break }
            } else {
                quiet = 0
            }
            x -= 1
        }
        if quiet < 4 { return nil }

        var x2 = seedX + 1
        quiet = 0
        x = seedX + 1
        while x < rightLimit {
            if isQuietCol(x) {
                quiet += 1
                if quiet >= 4 { x2 = x - quiet + 1; break }
            } else {
                quiet = 0
            }
            x += 1
        }
        if quiet < 4 { return nil }

        var y1 = seedY
        quiet = 0
        var y = seedY - 1
        while y >= topLimit {
            if isQuietRow(y) {
                quiet += 1
                if quiet >= 4 { y1 = y + quiet; break }
            } else {
                quiet = 0
            }
            y -= 1
        }
        if quiet < 4 { return nil }

        var y2 = seedY + 1
        quiet = 0
        y = seedY + 1
        while y < botLimit {
            if isQuietRow(y) {
                quiet += 1
                if quiet >= 4 { y2 = y - quiet + 1; break }
            } else {
                quiet = 0
            }
            y += 1
        }
        if quiet < 4 { return nil }

        let w = x2 - x1
        let h = y2 - y1
        guard w >= 24, h >= 20, (w < (roiMaxX - roiMinX) - 6 || h < (roiMaxY - roiMinY) - 6) else {
            return nil
        }
        return PixelBox(minX: x1, minY: y1, maxX: x2, maxY: y2, confidence: 0.70)
    }

    // MARK: - Helpers

    @inline(__always)
    private func pixelDiff(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int) -> Int {
        let i1 = (y1 * width + x1) * 4
        let i2 = (y2 * width + x2) * 4
        return max(
            abs(Int(pixels[i1]) - Int(pixels[i2])),
            max(abs(Int(pixels[i1 + 1]) - Int(pixels[i2 + 1])), abs(Int(pixels[i1 + 2]) - Int(pixels[i2 + 2])))
        )
    }

    private func topLeftRectToLocal(x1: Int, y1: Int, x2: Int, y2: Int) -> CGRect {
        let fx1 = CGFloat(x1)
        let fx2 = CGFloat(x2)
        let fy1 = CGFloat(y1)
        let fy2 = CGFloat(y2)
        return CGRect(
            x: fx1,
            y: screenSize.height - fy2,
            width: max(0, fx2 - fx1),
            height: max(0, fy2 - fy1)
        )
    }

    private func inferVisualRoleLabel(rect: CGRect, windowRect: CGRect) -> String {
        let w = rect.width
        let h = rect.height
        if w <= 190 && h <= 56 {
            return "控件"
        }
        if w < windowRect.width * 0.42 && h > windowRect.height * 0.62 {
            return "侧边栏"
        }
        if w > windowRect.width * 0.62 && h <= 110 && rect.maxY >= windowRect.maxY - 120 {
            return "工具栏"
        }
        if w * h < windowRect.width * windowRect.height * 0.45 {
            return "卡片"
        }
        return "面板"
    }

    private func deduplicateLocalCandidates(_ input: [BoundaryCandidate]) -> [BoundaryCandidate] {
        guard input.count > 1 else { return input }
        let sorted = input.sorted { lhs, rhs in
            if abs(lhs.confidence - rhs.confidence) > 0.01 {
                return lhs.confidence > rhs.confidence
            }
            return lhs.area < rhs.area
        }
        var kept: [BoundaryCandidate] = []
        kept.reserveCapacity(sorted.count)
        for cand in sorted {
            let duplicate = kept.contains { existing in
                rectIoU(existing.rectLocal, cand.rectLocal) >= 0.88
            }
            if !duplicate {
                kept.append(cand)
            }
        }
        return kept
    }

    private func nonMaxSuppressLines(_ scored: [(coord: Int, cov: Float)], minGap: Int, limit: Int) -> [Int] {
        let sorted = scored.sorted { $0.cov > $1.cov }
        var picked: [Int] = []
        picked.reserveCapacity(min(limit, sorted.count))
        for item in sorted {
            if picked.contains(where: { abs($0 - item.coord) < minGap }) {
                continue
            }
            picked.append(item.coord)
            if picked.count >= limit { break }
        }
        return picked.sorted()
    }

    private static func extract1xPixels(from cgImage: CGImage, targetW: Int, targetH: Int) -> [UInt8]? {
        let dstBytesPerRow = targetW * 4
        var output = [UInt8](repeating: 0, count: dstBytesPerRow * targetH)

        // Fast zero-copy path via Accelerate vImage for 32bpp 8bpc BGRA/RGBA (SCScreenshotManager output)
        let alphaInfo = cgImage.alphaInfo
        let byteOrder = cgImage.byteOrderInfo
        let isLittleBGRA = (alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst) && byteOrder == .order32Little
        let isStandardRGBA = (alphaInfo == .premultipliedLast || alphaInfo == .noneSkipLast) && (byteOrder == .orderDefault || byteOrder == .order32Big)

        if cgImage.bitsPerComponent == 8,
           cgImage.bitsPerPixel == 32,
           (isLittleBGRA || isStandardRGBA),
           let cfData = cgImage.dataProvider?.data,
           let srcPtr = CFDataGetBytePtr(cfData)
        {
            let expectedMinBytes = cgImage.bytesPerRow * cgImage.height
            if CFDataGetLength(cfData) >= expectedMinBytes {
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcPtr),
                    height: vImagePixelCount(cgImage.height),
                    width: vImagePixelCount(cgImage.width),
                    rowBytes: cgImage.bytesPerRow
                )
                let err: vImage_Error = output.withUnsafeMutableBytes { dstRaw in
                    var dstBuf = vImage_Buffer(
                        data: dstRaw.baseAddress,
                        height: vImagePixelCount(targetH),
                        width: vImagePixelCount(targetW),
                        rowBytes: dstBytesPerRow
                    )
                    return vImageScale_ARGB8888(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageNoFlags))
                }
                if err == kvImageNoError {
                    return output
                }
            }
        }

        // Universal fallback for HDR / Display P3 10-bit / grayscale / synthetic CGImage formats
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn: Bool = output.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: dstBytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            return true
        }
        return drawn ? output : nil
    }
}

/// Shared geometry helper computing Intersection-over-Union in `[0, 1]`.
@inline(__always)
internal func rectIoU(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let ra = a.standardized
    let rb = b.standardized
    let inter = ra.intersection(rb)
    guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
    let interArea = inter.width * inter.height
    let unionArea = ra.width * ra.height + rb.width * rb.height - interArea
    guard unionArea > 0 else { return 0 }
    return interArea / unionArea
}
