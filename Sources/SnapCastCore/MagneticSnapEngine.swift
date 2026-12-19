import CoreGraphics
import Foundation

/// Magnetic edge snapping engine for selection creation, move, and 8-handle resize.
/// Captures edges within `captureThreshold` (6pt) and holds sticky alignment until pointer
/// exceeds `releaseThreshold` (7.5pt), emitting crisp `SnapGuide` hairlines.
public struct MagneticSnapEngine: Sendable {
    public struct SnapLine: Sendable, Equatable {
        public let position: CGFloat
        public let spanStart: CGFloat
        public let spanEnd: CGFloat
        public let source: BoundarySource

        public init(position: CGFloat, spanStart: CGFloat, spanEnd: CGFloat, source: BoundarySource) {
            self.position = position
            self.spanStart = min(spanStart, spanEnd)
            self.spanEnd = max(spanStart, spanEnd)
            self.source = source
        }
    }

    public let screenBounds: CGRect
    public let captureThreshold: CGFloat
    public let releaseThreshold: CGFloat
    public let minimumDimension: CGFloat

    public private(set) var verticalLines: [SnapLine]
    public private(set) var horizontalLines: [SnapLine]

    // Sticky hysteresis state to prevent edge oscillation while dragging near threshold
    private var stickyXPosition: CGFloat?
    private var stickyYPosition: CGFloat?

    public init(
        screenBounds: CGRect,
        visibleBoundsLocal: CGRect? = nil,
        windowRectsLocal: [CGRect] = [],
        structuralVerticalX: [CGFloat] = [],
        structuralHorizontalY: [CGFloat] = [],
        captureThreshold: CGFloat = 6.0,
        releaseThreshold: CGFloat = 7.5,
        minimumDimension: CGFloat = 12.0
    ) {
        let stdBounds = screenBounds.standardized
        self.screenBounds = stdBounds
        self.captureThreshold = max(1.0, captureThreshold)
        self.releaseThreshold = max(self.captureThreshold, releaseThreshold)
        self.minimumDimension = max(2.0, minimumDimension)
        self.verticalLines = []
        self.horizontalLines = []
        rebuildTargets(
            visibleBoundsLocal: visibleBoundsLocal,
            windowRectsLocal: windowRectsLocal,
            structuralVerticalX: structuralVerticalX,
            structuralHorizontalY: structuralHorizontalY
        )
    }

    /// Rebuilds the snap line pool from screen bounds, visible workspace, windows, and structural edges.
    public mutating func rebuildTargets(
        visibleBoundsLocal: CGRect? = nil,
        windowRectsLocal: [CGRect] = [],
        structuralVerticalX: [CGFloat] = [],
        structuralHorizontalY: [CGFloat] = []
    ) {
        var vLines: [SnapLine] = []
        var hLines: [SnapLine] = []
        vLines.reserveCapacity(16 + windowRectsLocal.count * 2 + structuralVerticalX.count)
        hLines.reserveCapacity(16 + windowRectsLocal.count * 2 + structuralHorizontalY.count)

        let b = screenBounds
        // 1. Display outer edges + centerlines
        vLines.append(SnapLine(position: b.minX, spanStart: b.minY, spanEnd: b.maxY, source: .screen))
        vLines.append(SnapLine(position: b.midX, spanStart: b.minY, spanEnd: b.maxY, source: .screen))
        vLines.append(SnapLine(position: b.maxX, spanStart: b.minY, spanEnd: b.maxY, source: .screen))

        hLines.append(SnapLine(position: b.minY, spanStart: b.minX, spanEnd: b.maxX, source: .screen))
        hLines.append(SnapLine(position: b.midY, spanStart: b.minX, spanEnd: b.maxX, source: .screen))
        hLines.append(SnapLine(position: b.maxY, spanStart: b.minX, spanEnd: b.maxX, source: .screen))

        // 2. Visible workspace (Menu Bar / Dock edges)
        if let vis = visibleBoundsLocal {
            let clamped = CoordinateMapper.clampRect(vis, to: b)
            if clamped.width >= 16, clamped.height >= 16 {
                vLines.append(SnapLine(position: clamped.minX, spanStart: clamped.minY, spanEnd: clamped.maxY, source: .screen))
                vLines.append(SnapLine(position: clamped.maxX, spanStart: clamped.minY, spanEnd: clamped.maxY, source: .screen))
                hLines.append(SnapLine(position: clamped.minY, spanStart: clamped.minX, spanEnd: clamped.maxX, source: .screen))
                hLines.append(SnapLine(position: clamped.maxY, spanStart: clamped.minX, spanEnd: clamped.maxX, source: .screen))
            }
        }

        // 3. Visible Tier-1 window edges
        for win in windowRectsLocal {
            let clipped = CoordinateMapper.clampRect(win, to: b)
            guard clipped.width >= 16, clipped.height >= 16 else { continue }
            vLines.append(SnapLine(position: clipped.minX, spanStart: clipped.minY, spanEnd: clipped.maxY, source: .window))
            vLines.append(SnapLine(position: clipped.maxX, spanStart: clipped.minY, spanEnd: clipped.maxY, source: .window))
            hLines.append(SnapLine(position: clipped.minY, spanStart: clipped.minX, spanEnd: clipped.maxX, source: .window))
            hLines.append(SnapLine(position: clipped.maxY, spanStart: clipped.minX, spanEnd: clipped.maxX, source: .window))
        }

        // 4. Visual structural divider lines (from VisualBoundaryMap / Tier 2-3)
        for x in structuralVerticalX where x > b.minX + 1 && x < b.maxX - 1 {
            vLines.append(SnapLine(position: x, spanStart: b.minY, spanEnd: b.maxY, source: .visualContour))
        }
        for y in structuralHorizontalY where y > b.minY + 1 && y < b.maxY - 1 {
            hLines.append(SnapLine(position: y, spanStart: b.minX, spanEnd: b.maxX, source: .visualContour))
        }

        self.verticalLines = deduplicateLines(vLines)
        self.horizontalLines = deduplicateLines(hLines)
    }

    /// Clears sticky hysteresis state (call on `mouseUp` / new drag start).
    public mutating func resetStickyState() {
        stickyXPosition = nil
        stickyYPosition = nil
    }

    /// Snaps the moving corner edges opposite `anchorPoint` during a new selection drag.
    public mutating func snapDrawRect(
        _ rawRect: CGRect,
        anchorPoint: CGPoint,
        bypass: Bool
    ) -> MagneticSnapResult {
        let clamped = CoordinateMapper.clampRect(rawRect, to: screenBounds)
        if bypass {
            resetStickyState()
            return MagneticSnapResult(rect: clamped)
        }

        var activeEdges = Set<RectEdge>()
        let eps: CGFloat = 0.5
        if abs(clamped.minX - anchorPoint.x) > eps || clamped.maxX <= anchorPoint.x + eps {
            if abs(clamped.minX - anchorPoint.x) >= abs(clamped.maxX - anchorPoint.x) {
                activeEdges.insert(.left)
            } else {
                activeEdges.insert(.right)
            }
        } else {
            activeEdges.insert(.right)
        }

        if abs(clamped.minY - anchorPoint.y) > eps || clamped.maxY <= anchorPoint.y + eps {
            if abs(clamped.minY - anchorPoint.y) >= abs(clamped.maxY - anchorPoint.y) {
                activeEdges.insert(.bottom)
            } else {
                activeEdges.insert(.top)
            }
        } else {
            activeEdges.insert(.top)
        }

        return snapResizeRect(clamped, activeEdges: activeEdges, bypass: false, enforceMinDim: false)
    }

    /// Snaps a moved selection rectangle while strictly preserving its width and height.
    public mutating func snapMoveRect(
        _ rawRect: CGRect,
        bypass: Bool
    ) -> MagneticSnapResult {
        let fitted = CoordinateMapper.fitRect(rawRect, inside: screenBounds)
        if bypass {
            resetStickyState()
            return MagneticSnapResult(rect: fitted)
        }

        var result = fitted
        var guides: [SnapGuide] = []
        var snappedX = false
        var snappedY = false

        // Test left, right, and center X for smallest snap delta
        let xProbes: [(value: CGFloat, isCenter: Bool)] = [
            (fitted.minX, false),
            (fitted.maxX, false),
            (fitted.midX, true)
        ]
        if let bestX = findBestAxisSnap(probes: xProbes, lines: verticalLines, stickyPos: stickyXPosition) {
            let shiftedX = fitted.origin.x + bestX.delta
            if shiftedX >= screenBounds.minX - 0.5 && shiftedX + fitted.width <= screenBounds.maxX + 0.5 {
                result.origin.x = min(max(shiftedX, screenBounds.minX), screenBounds.maxX - fitted.width)
                snappedX = true
                stickyXPosition = bestX.line.position
                guides.append(
                    SnapGuide(
                        orientation: .vertical,
                        position: bestX.line.position,
                        spanStart: min(result.minY, bestX.line.spanStart),
                        spanEnd: max(result.maxY, bestX.line.spanEnd),
                        source: bestX.line.source
                    )
                )
            }
        } else {
            stickyXPosition = nil
        }

        // Test bottom, top, and center Y for smallest snap delta
        let yProbes: [(value: CGFloat, isCenter: Bool)] = [
            (fitted.minY, false),
            (fitted.maxY, false),
            (fitted.midY, true)
        ]
        if let bestY = findBestAxisSnap(probes: yProbes, lines: horizontalLines, stickyPos: stickyYPosition) {
            let shiftedY = fitted.origin.y + bestY.delta
            if shiftedY >= screenBounds.minY - 0.5 && shiftedY + fitted.height <= screenBounds.maxY + 0.5 {
                result.origin.y = min(max(shiftedY, screenBounds.minY), screenBounds.maxY - fitted.height)
                snappedY = true
                stickyYPosition = bestY.line.position
                guides.append(
                    SnapGuide(
                        orientation: .horizontal,
                        position: bestY.line.position,
                        spanStart: min(result.minX, bestY.line.spanStart),
                        spanEnd: max(result.maxX, bestY.line.spanEnd),
                        source: bestY.line.source
                    )
                )
            }
        } else {
            stickyYPosition = nil
        }

        return MagneticSnapResult(rect: result, guides: guides, snappedX: snappedX, snappedY: snappedY)
    }

    /// Snaps ONLY the edges specified in `activeEdges` during an 8-handle resize.
    public mutating func snapResizeRect(
        _ rawRect: CGRect,
        activeEdges: Set<RectEdge>,
        bypass: Bool
    ) -> MagneticSnapResult {
        snapResizeRect(rawRect, activeEdges: activeEdges, bypass: bypass, enforceMinDim: true)
    }

    // MARK: - Internal Helpers

    private mutating func snapResizeRect(
        _ rawRect: CGRect,
        activeEdges: Set<RectEdge>,
        bypass: Bool,
        enforceMinDim: Bool
    ) -> MagneticSnapResult {
        let clamped = CoordinateMapper.clampRect(rawRect, to: screenBounds)
        if bypass || activeEdges.isEmpty {
            resetStickyState()
            return MagneticSnapResult(rect: clamped)
        }

        var minX = clamped.minX
        var maxX = clamped.maxX
        var minY = clamped.minY
        var maxY = clamped.maxY
        let minDim: CGFloat = enforceMinDim ? minimumDimension : 1.0

        var guides: [SnapGuide] = []
        var snappedX = false
        var snappedY = false

        if activeEdges.contains(.left) {
            if let match = findBestSingleEdgeSnap(value: minX, lines: verticalLines, stickyPos: stickyXPosition),
               maxX - match.position >= minDim
            {
                minX = match.position
                snappedX = true
                stickyXPosition = match.position
                guides.append(
                    SnapGuide(
                        orientation: .vertical,
                        position: match.position,
                        spanStart: min(minY, match.spanStart),
                        spanEnd: max(maxY, match.spanEnd),
                        source: match.source
                    )
                )
            } else {
                stickyXPosition = nil
            }
        } else if activeEdges.contains(.right) {
            if let match = findBestSingleEdgeSnap(value: maxX, lines: verticalLines, stickyPos: stickyXPosition),
               match.position - minX >= minDim
            {
                maxX = match.position
                snappedX = true
                stickyXPosition = match.position
                guides.append(
                    SnapGuide(
                        orientation: .vertical,
                        position: match.position,
                        spanStart: min(minY, match.spanStart),
                        spanEnd: max(maxY, match.spanEnd),
                        source: match.source
                    )
                )
            } else {
                stickyXPosition = nil
            }
        }

        if activeEdges.contains(.bottom) {
            if let match = findBestSingleEdgeSnap(value: minY, lines: horizontalLines, stickyPos: stickyYPosition),
               maxY - match.position >= minDim
            {
                minY = match.position
                snappedY = true
                stickyYPosition = match.position
                guides.append(
                    SnapGuide(
                        orientation: .horizontal,
                        position: match.position,
                        spanStart: min(minX, match.spanStart),
                        spanEnd: max(maxX, match.spanEnd),
                        source: match.source
                    )
                )
            } else {
                stickyYPosition = nil
            }
        } else if activeEdges.contains(.top) {
            if let match = findBestSingleEdgeSnap(value: maxY, lines: horizontalLines, stickyPos: stickyYPosition),
               match.position - minY >= minDim
            {
                maxY = match.position
                snappedY = true
                stickyYPosition = match.position
                guides.append(
                    SnapGuide(
                        orientation: .horizontal,
                        position: match.position,
                        spanStart: min(minX, match.spanStart),
                        spanEnd: max(maxX, match.spanEnd),
                        source: match.source
                    )
                )
            } else {
                stickyYPosition = nil
            }
        }

        let updated = CoordinateMapper.clampRect(
            CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)),
            to: screenBounds
        )
        return MagneticSnapResult(rect: updated, guides: guides, snappedX: snappedX, snappedY: snappedY)
    }

    private func findBestSingleEdgeSnap(
        value: CGFloat,
        lines: [SnapLine],
        stickyPos: CGFloat?
    ) -> SnapLine? {
        var best: SnapLine?
        var bestDist = CGFloat.greatestFiniteMagnitude

        for line in lines {
            let isSticky = stickyPos.map { abs($0 - line.position) < 0.5 } ?? false
            let threshold = isSticky ? releaseThreshold : captureThreshold
            let dist = abs(line.position - value)
            guard dist <= threshold else { continue }

            // Slightly favor window/screen edges on exact ties
            let effectiveDist = dist - (line.source == .window ? 0.15 : (line.source == .screen ? 0.10 : 0.0))
            if effectiveDist < bestDist {
                bestDist = effectiveDist
                best = line
            }
        }
        return best
    }

    private func findBestAxisSnap(
        probes: [(value: CGFloat, isCenter: Bool)],
        lines: [SnapLine],
        stickyPos: CGFloat?
    ) -> (delta: CGFloat, line: SnapLine)? {
        var best: (delta: CGFloat, line: SnapLine)?
        var bestScore = CGFloat.greatestFiniteMagnitude

        for probe in probes {
            for line in lines {
                let isSticky = stickyPos.map { abs($0 - line.position) < 0.5 } ?? false
                let threshold = isSticky ? releaseThreshold : captureThreshold
                let delta = line.position - probe.value
                let dist = abs(delta)
                guard dist <= threshold else { continue }

                // Prefer direct edges over centerlines on near-ties
                let score = dist + (probe.isCenter ? 0.4 : 0.0)
                if score < bestScore {
                    bestScore = score
                    best = (delta, line)
                }
            }
        }
        return best
    }

    private func deduplicateLines(_ lines: [SnapLine]) -> [SnapLine] {
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.position - rhs.position) > 0.5 {
                return lhs.position < rhs.position
            }
            return lhs.source.rawValue > rhs.source.rawValue
        }

        var merged: [SnapLine] = []
        merged.reserveCapacity(sorted.count)
        for line in sorted {
            if let last = merged.last, abs(last.position - line.position) <= 1.0 {
                // Keep higher-authority source (window/screen > visualContour) and union span
                let chosenSource = last.source.rawValue >= line.source.rawValue ? last.source : line.source
                merged[merged.count - 1] = SnapLine(
                    position: last.position,
                    spanStart: min(last.spanStart, line.spanStart),
                    spanEnd: max(last.spanEnd, line.spanEnd),
                    source: chosenSource
                )
            } else {
                merged.append(line)
            }
        }
        return merged
    }
}
