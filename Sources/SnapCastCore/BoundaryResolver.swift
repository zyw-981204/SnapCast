import CoreGraphics
import Foundation

/// Fuses Tier 1 (CGWindow), Tier 2 (Accessibility), Tier 3a (Real-time Visual Contours),
/// and Tier 3b (Async Vision Rectangles) into a deduplicated, strictly nested
/// `BoundaryHierarchy` ordered innermost -> outermost with anti-jitter velocity hysteresis.
public struct BoundaryResolver: Sendable {
    private var lastCursorLocal: CGPoint?
    private var lastTimestamp: TimeInterval = 0
    private var lastSelectedRect: CGRect?

    /// Pointer speed (pt/s) above which fast sweeps stick to stable window/screen levels.
    public var fastSweepVelocityThreshold: CGFloat = 900.0
    /// Cursor travel (pt) within which previous focus level is held for hysteresis stability.
    public var hysteresisDistanceThreshold: CGFloat = 6.0

    public init() {}

    /// Resets transient pointer hysteresis state (e.g. when starting a new session or switching displays).
    public mutating func resetHysteresis() {
        lastCursorLocal = nil
        lastTimestamp = 0
        lastSelectedRect = nil
    }

    /// Resolves all available tier inputs at `cursorLocal` into a monotonically nested `BoundaryHierarchy`.
    public mutating func resolve(
        cursorLocal: CGPoint,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        tier1Windows: [WindowInfo],
        tier2AX: [BoundaryCandidate],
        tier3Visual: [BoundaryCandidate],
        tier3Vision: [BoundaryCandidate],
        timestamp: TimeInterval = 0
    ) -> BoundaryHierarchy {
        let screenBounds = CGRect(origin: .zero, size: screenFrame.size)
        let visibleLocal = CoordinateMapper.clampRect(
            CoordinateMapper.appKitRectToScreenLocal(visibleFrame, screenFrame: screenFrame),
            to: screenBounds
        )

        let appKitPoint = CGPoint(
            x: screenFrame.origin.x + cursorLocal.x,
            y: screenFrame.origin.y + cursorLocal.y
        )
        let hitWindows = CoordinateMapper.overlappingWindows(
            at: appKitPoint,
            windows: tier1Windows,
            screenFrame: screenFrame
        )

        // 1. Tier 1 window candidates
        var windowCandidates: [BoundaryCandidate] = []
        windowCandidates.reserveCapacity(hitWindows.count)
        for win in hitWindows {
            let localRect = CoordinateMapper.clampRect(
                CoordinateMapper.appKitRectToScreenLocal(win.appKitFrame, screenFrame: screenFrame),
                to: screenBounds
            )
            guard localRect.width >= 16, localRect.height >= 16 else { continue }
            let label = win.ownerName.isEmpty ? "窗口" : (win.layer > 0 ? "浮窗" : "窗口")
            windowCandidates.append(
                BoundaryCandidate(
                    rectLocal: localRect,
                    source: .window,
                    roleLabel: label,
                    confidence: 1.0,
                    windowID: win.id
                )
            )
        }

        let frontmostWindowRect = windowCandidates.first?.rectLocal
        let frontmostWindowID = windowCandidates.first?.windowID

        // 2. Filter Tier 2 & Tier 3 sub-elements strictly inside cursor & frontmost window
        var subCandidates: [BoundaryCandidate] = []
        subCandidates.reserveCapacity(tier2AX.count + tier3Visual.count + tier3Vision.count)

        func acceptSub(_ cand: BoundaryCandidate) {
            let clipped = CoordinateMapper.clampRect(cand.rectLocal, to: screenBounds)
            guard clipped.width >= 16, clipped.height >= 16 else { return }
            guard clipped.insetBy(dx: -1.0, dy: -1.0).contains(cursorLocal) else { return }

            if let winRect = frontmostWindowRect {
                // Reject sub-elements leaking materially outside the frontmost window
                let expandedWin = winRect.insetBy(dx: -3.0, dy: -3.0)
                guard expandedWin.contains(clipped) else { return }
                let clampedToWin = CoordinateMapper.clampRect(clipped, to: winRect)
                guard clampedToWin.width >= 16, clampedToWin.height >= 16 else { return }
                subCandidates.append(
                    BoundaryCandidate(
                        rectLocal: clampedToWin,
                        source: cand.source,
                        roleLabel: cand.roleLabel,
                        confidence: cand.confidence,
                        windowID: cand.windowID ?? frontmostWindowID
                    )
                )
            } else {
                subCandidates.append(
                    BoundaryCandidate(
                        rectLocal: clipped,
                        source: cand.source,
                        roleLabel: cand.roleLabel,
                        confidence: cand.confidence,
                        windowID: cand.windowID
                    )
                )
            }
        }

        for c in tier2AX { acceptSub(c) }
        for c in tier3Visual { acceptSub(c) }
        for c in tier3Vision { acceptSub(c) }

        // 3. Fuse & deduplicate sub-elements + Tier 1 windows + workspace + full screen
        var pool: [BoundaryCandidate] = []
        pool.reserveCapacity(subCandidates.count + windowCandidates.count + 2)
        pool.append(contentsOf: subCandidates)
        pool.append(contentsOf: windowCandidates)

        // Add workspace (screen without menu bar / Dock) if distinct from full display
        if visibleLocal.width >= 64, visibleLocal.height >= 64,
           rectIoU(visibleLocal, screenBounds) < 0.96,
           visibleLocal.contains(cursorLocal)
        {
            pool.append(
                BoundaryCandidate(
                    rectLocal: visibleLocal,
                    source: .screen,
                    roleLabel: "工作区",
                    confidence: 0.95
                )
            )
        }

        // Always include full display as outermost fallback
        pool.append(
            BoundaryCandidate(
                rectLocal: screenBounds,
                source: .screen,
                roleLabel: "全屏",
                confidence: 1.0
            )
        )

        let merged = deduplicateAndMerge(pool)
        let ordered = buildMonotonicHierarchy(merged, frontmostWindowID: frontmostWindowID, screenBounds: screenBounds)

        // 4. Compute velocity & hysteresis-aware default focus
        let velocity: CGFloat
        if let prevPt = lastCursorLocal, timestamp > lastTimestamp {
            let dt = max(timestamp - lastTimestamp, 0.008)
            velocity = hypot(cursorLocal.x - prevPt.x, cursorLocal.y - prevPt.y) / CGFloat(dt)
        } else {
            velocity = 0
        }

        let defaultIdx = chooseDefaultIndex(
            candidates: ordered,
            cursorLocal: cursorLocal,
            frontmostWindowRect: frontmostWindowRect,
            frontmostWindowID: frontmostWindowID,
            velocity: velocity
        )

        lastCursorLocal = cursorLocal
        if timestamp > 0 { lastTimestamp = timestamp }
        if !ordered.isEmpty {
            lastSelectedRect = ordered[defaultIdx].rectLocal
        }

        return BoundaryHierarchy(
            candidates: ordered,
            defaultIndex: defaultIdx,
            activeIndex: defaultIdx,
            cursorLocal: cursorLocal
        )
    }

    // MARK: - Fusion, Dedup & Monotonic Nesting

    private func deduplicateAndMerge(_ input: [BoundaryCandidate]) -> [BoundaryCandidate] {
        guard !input.isEmpty else { return [] }

        // Sort higher priority first so merges keep authoritative metadata
        let prioritized = input.sorted { lhs, rhs in
            let lp = mergePriority(lhs)
            let rp = mergePriority(rhs)
            if lp != rp { return lp > rp }
            return lhs.confidence > rhs.confidence
        }

        var merged: [BoundaryCandidate] = []
        merged.reserveCapacity(prioritized.count)

        for cand in prioritized {
            if let existingIdx = merged.firstIndex(where: { isNearDuplicate($0, cand) }) {
                let existing = merged[existingIdx]
                merged[existingIdx] = combineDuplicate(existing, cand)
            } else {
                merged.append(cand)
            }
        }
        return merged
    }

    private func mergePriority(_ cand: BoundaryCandidate) -> Int {
        switch cand.source {
        case .window: return 5
        case .screen: return 4
        case .accessibility: return 3
        case .visualContour: return 2
        case .visionRect: return 1
        }
    }

    private func isNearDuplicate(_ lhs: BoundaryCandidate, _ rhs: BoundaryCandidate) -> Bool {
        let a = lhs.rectLocal
        let b = rhs.rectLocal
        // Preserve distinct Workspace ("工作区") vs Full Screen ("全屏") levels whenever Menu Bar / Dock inset exists.
        if lhs.source == .screen && rhs.source == .screen {
            return rectIoU(a, b) >= 0.96
                || (abs(a.minX - b.minX) <= 4.0
                    && abs(a.maxX - b.maxX) <= 4.0
                    && abs(a.minY - b.minY) <= 4.0
                    && abs(a.maxY - b.maxY) <= 4.0)
        }
        return isNearDuplicateRect(a, b)
    }

    private func isNearDuplicateRect(_ a: CGRect, _ b: CGRect) -> Bool {
        if rectIoU(a, b) >= 0.88 { return true }
        return abs(a.minX - b.minX) <= 3.0
            && abs(a.maxX - b.maxX) <= 3.0
            && abs(a.minY - b.minY) <= 3.0
            && abs(a.maxY - b.maxY) <= 3.0
    }

    private func combineDuplicate(_ primary: BoundaryCandidate, _ secondary: BoundaryCandidate) -> BoundaryCandidate {
        // Never downgrade a Window or Screen level into a sub-element
        if primary.source == .window || primary.source == .screen {
            return primary
        }
        if secondary.source == .window || secondary.source == .screen {
            return secondary
        }

        // Between AX and VisualContour: keep VisualContour's pixel-tight edge when confident and within ±4pt,
        // while inheriting AX's richer semantic role label!
        let axCand = primary.source == .accessibility ? primary : (secondary.source == .accessibility ? secondary : nil)
        let visCand = primary.source == .visualContour ? primary : (secondary.source == .visualContour ? secondary : nil)

        if let ax = axCand, let vis = visCand {
            let edgesTight = abs(ax.rectLocal.minX - vis.rectLocal.minX) <= 4.0
                && abs(ax.rectLocal.maxX - vis.rectLocal.maxX) <= 4.0
                && abs(ax.rectLocal.minY - vis.rectLocal.minY) <= 4.0
                && abs(ax.rectLocal.maxY - vis.rectLocal.maxY) <= 4.0
            let chosenRect = (vis.confidence >= 0.75 && edgesTight) ? vis.rectLocal : ax.rectLocal
            return BoundaryCandidate(
                rectLocal: chosenRect,
                source: .accessibility,
                roleLabel: ax.roleLabel,
                confidence: max(ax.confidence, vis.confidence),
                windowID: ax.windowID ?? vis.windowID
            )
        }

        return primary.confidence >= secondary.confidence ? primary : secondary
    }

    private func buildMonotonicHierarchy(
        _ candidates: [BoundaryCandidate],
        frontmostWindowID: CGWindowID?,
        screenBounds: CGRect
    ) -> [BoundaryCandidate] {
        // Ascending by area (innermost -> outermost)
        let sorted = candidates.sorted { lhs, rhs in
            if abs(lhs.area - rhs.area) > 4.0 {
                return lhs.area < rhs.area
            }
            return lhs.source < rhs.source
        }

        var kept: [BoundaryCandidate] = []
        kept.reserveCapacity(sorted.count)

        for cand in sorted {
            let isProtected = (cand.source == .window && cand.windowID == frontmostWindowID)
                || (cand.source == .screen && isNearDuplicateRect(cand.rectLocal, screenBounds))

            guard let prev = kept.last else {
                kept.append(cand)
                continue
            }

            let areaRatio = cand.area / max(prev.area, 1.0)
            let maxEdgeShift = max(
                max(abs(cand.rectLocal.minX - prev.rectLocal.minX), abs(cand.rectLocal.maxX - prev.rectLocal.maxX)),
                max(abs(cand.rectLocal.minY - prev.rectLocal.minY), abs(cand.rectLocal.maxY - prev.rectLocal.maxY))
            )

            if areaRatio >= 1.10 || maxEdgeShift >= 6.0 {
                kept.append(cand)
            } else if isProtected {
                // Replace the slightly smaller unprivileged candidate with the protected Window/Screen anchor
                kept[kept.count - 1] = cand
            }
        }

        return kept.enumerated().map { idx, cand in
            cand.withDepth(idx)
        }
    }

    private func chooseDefaultIndex(
        candidates: [BoundaryCandidate],
        cursorLocal: CGPoint,
        frontmostWindowRect: CGRect?,
        frontmostWindowID: CGWindowID?,
        velocity: CGFloat
    ) -> Int {
        guard !candidates.isEmpty else { return 0 }

        let frontWindowIndex = candidates.firstIndex {
            $0.source == .window && $0.windowID == frontmostWindowID
        }

        // Fast sweep across the screen -> hold stable window/screen level to avoid frantic flickering
        if velocity > fastSweepVelocityThreshold {
            return frontWindowIndex ?? (candidates.count - 1)
        }

        // Distance hysteresis -> if pointer barely moved, stay glued to previous candidate
        if let prevPt = lastCursorLocal,
           let prevRect = lastSelectedRect,
           hypot(cursorLocal.x - prevPt.x, cursorLocal.y - prevPt.y) < hysteresisDistanceThreshold,
           let stableIdx = candidates.firstIndex(where: { rectIoU($0.rectLocal, prevRect) >= 0.85 })
        {
            return stableIdx
        }

        // Score meaningful sub-elements inside the frontmost window
        let winArea = frontmostWindowRect.map { $0.width * $0.height } ?? CGFloat.greatestFiniteMagnitude
        var bestSubIdx: Int?
        var bestScore: Float = -1

        for (idx, cand) in candidates.enumerated() {
            guard cand.source == .accessibility || cand.source == .visualContour || cand.source == .visionRect else {
                continue
            }
            guard cand.rectLocal.width >= 28, cand.rectLocal.height >= 24 else { continue }
            guard cand.area <= winArea * 0.96 else { continue }

            let tierBonus: Float
            switch cand.source {
            case .accessibility: tierBonus = 1.06
            case .visualContour: tierBonus = 1.00
            case .visionRect: tierBonus = 0.92
            case .window, .screen: tierBonus = 0.80
            }

            // Slightly prefer tighter elements when similarly confident so hovering a button/card feels crisp
            let tightnessBonus: Float = max(0, 1.0 - Float(idx) * 0.04) * 0.08
            let score = cand.confidence * tierBonus + tightnessBonus
            if score > bestScore {
                bestScore = score
                bestSubIdx = idx
            }
        }

        if let sub = bestSubIdx {
            return sub
        }
        return frontWindowIndex ?? (candidates.count - 1)
    }
}
