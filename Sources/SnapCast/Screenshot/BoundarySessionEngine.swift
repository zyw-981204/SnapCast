import CoreGraphics
import Foundation
import SnapCastCore

/// Per-display `@MainActor` session facade orchestrating the 3-Tier Smart Boundary Detection Engine,
/// nested hierarchy cycling (`Tab` / `⇧Tab` / Scroll Wheel), magnetic edge snapping, and auto-trim.
@MainActor
public final class BoundarySessionEngine {
    private struct AXMirrorKey: Hashable {
        let windowID: CGWindowID
        let gx: Int
        let gy: Int
    }

    public let screenFrame: CGRect
    public let visibleFrame: CGRect
    public let primaryScreenHeight: CGFloat
    public let backingScale: CGFloat

    private let frozenImage: CGImage
    private let windows: [WindowInfo]
    private let screenBounds: CGRect
    private let visibleLocal: CGRect

    private let axProvider = AccessibilityBoundaryProvider()
    private var resolver = BoundaryResolver()
    private var magneticEngine: MagneticSnapEngine

    // Async Tier 3 products (populated off MainActor by `prepareAsync()`, freed in `teardown()`)
    private var visualMap: VisualBoundaryMap?
    private var visionCandidates: [BoundaryCandidate] = []
    private var axMirrorCache: [AXMirrorKey: [BoundaryCandidate]] = [:]

    // Active hover & stepping state
    public private(set) var currentHierarchy: BoundaryHierarchy?
    public var currentCandidate: BoundaryCandidate? {
        currentHierarchy?.activeCandidate
    }

    private var lastHoverPoint: CGPoint?
    private var lastHoverCallback: (@MainActor (BoundaryHierarchy) -> Void)?
    private var manualStepAnchorPoint: CGPoint?
    private var manualSteppedRect: CGRect?
    private var hoverGeneration: UInt64 = 0

    private var prepareVisualTask: Task<Void, Never>?
    private var prepareVisionTask: Task<Void, Never>?
    private var axHoverTask: Task<Void, Never>?
    private var isTornDown: Bool = false

    public init(
        screenFrame: CGRect,
        visibleFrame: CGRect,
        primaryScreenHeight: CGFloat,
        backingScale: CGFloat,
        frozenImage: CGImage,
        windows: [WindowInfo]
    ) {
        self.screenFrame = screenFrame
        self.visibleFrame = visibleFrame
        self.primaryScreenHeight = primaryScreenHeight
        self.backingScale = max(backingScale, 1.0)
        self.frozenImage = frozenImage
        self.windows = windows

        let bounds = CGRect(origin: .zero, size: screenFrame.size)
        self.screenBounds = bounds
        let visLocal = CoordinateMapper.clampRect(
            CoordinateMapper.appKitRectToScreenLocal(visibleFrame, screenFrame: screenFrame),
            to: bounds
        )
        self.visibleLocal = visLocal

        let windowLocalRects: [CGRect] = windows.compactMap { win in
            let local = CoordinateMapper.clampRect(
                CoordinateMapper.appKitRectToScreenLocal(win.appKitFrame, screenFrame: screenFrame),
                to: bounds
            )
            return (local.width >= 16 && local.height >= 16) ? local : nil
        }

        self.magneticEngine = MagneticSnapEngine(
            screenBounds: bounds,
            visibleBoundsLocal: visLocal,
            windowRectsLocal: windowLocalRects
        )
    }

    /// Launches asynchronous Tier 3a (`VisualBoundaryMap`) and Tier 3b (`VisionBoundaryScanner`)
    /// preprocessing off the MainActor. Safe to invoke `updateHover` immediately before completion.
    public func prepareAsync() {
        guard !isTornDown else { return }

        let image = frozenImage
        let size = screenFrame.size

        prepareVisualTask?.cancel()
        prepareVisualTask = Task.detached(priority: .userInitiated) { [weak self] in
            let builtMap = VisualBoundaryMap.build(from: image, screenSize: size)
            guard !Task.isCancelled else { return }

            let structuralLines: ([CGFloat], [CGFloat])
            if let map = builtMap {
                let extracted = map.structuralEdgeLines(
                    in: CGRect(origin: .zero, size: size),
                    minCoverage: 0.55,
                    maxLinesPerAxis: 28
                )
                structuralLines = (extracted.verticalX, extracted.horizontalY)
            } else {
                structuralLines = ([], [])
            }

            await MainActor.run { [weak self] in
                guard let self, !self.isTornDown else { return }
                self.visualMap = builtMap
                self.refreshMagneticLines(
                    verticalX: structuralLines.0,
                    horizontalY: structuralLines.1
                )
                self.notifyRefinedHoverIfApplicable()
            }
        }

        prepareVisionTask?.cancel()
        prepareVisionTask = Task.detached(priority: .utility) { [weak self] in
            let scanned = await VisionBoundaryScanner.scanStructuralRects(in: image, screenSize: size)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !self.isTornDown else { return }
                self.visionCandidates = scanned
                self.notifyRefinedHoverIfApplicable()
            }
        }
    }

    /// Synchronously resolves the immediate Tier 1 + Tier 3 + cached Tier 2 `BoundaryHierarchy` in `< 1ms`,
    /// and triggers a non-blocking async Tier 2 Accessibility refinement when authorized & uncached.
    @discardableResult
    public func updateHover(
        localPoint: CGPoint,
        onUpdate: @escaping @MainActor (BoundaryHierarchy) -> Void
    ) -> BoundaryHierarchy {
        lastHoverPoint = localPoint
        lastHoverCallback = onUpdate

        if let anchor = manualStepAnchorPoint,
           hypot(localPoint.x - anchor.x, localPoint.y - anchor.y) > 12.0
        {
            manualStepAnchorPoint = nil
            manualSteppedRect = nil
        }

        let appKitPoint = CGPoint(
            x: screenFrame.origin.x + localPoint.x,
            y: screenFrame.origin.y + localPoint.y
        )
        let frontWindow = CoordinateMapper.snapWindow(
            at: appKitPoint,
            windows: windows,
            screenFrame: screenFrame
        )

        let cgPoint = CGPoint(
            x: appKitPoint.x,
            y: primaryScreenHeight - appKitPoint.y
        )

        var cachedAX: [BoundaryCandidate] = []
        var needsAsyncAX = false
        var axKey: AXMirrorKey?

        if let win = frontWindow, AccessibilityBoundaryProvider.isAuthorized() {
            let key = AXMirrorKey(
                windowID: win.id,
                gx: Int((cgPoint.x / 4.0).rounded(.down)),
                gy: Int((cgPoint.y / 4.0).rounded(.down))
            )
            axKey = key
            if let hit = axMirrorCache[key] {
                cachedAX = hit
            } else {
                needsAsyncAX = true
            }
        }

        let immediate = resolveNow(
            localPoint: localPoint,
            frontWindow: frontWindow,
            tier2AX: cachedAX
        )
        currentHierarchy = immediate

        if needsAsyncAX, let win = frontWindow, let key = axKey, !isTornDown {
            hoverGeneration &+= 1
            let targetGen = hoverGeneration
            let provider = axProvider
            let sFrame = screenFrame
            let pHeight = primaryScreenHeight

            axHoverTask?.cancel()
            axHoverTask = Task { [weak self] in
                let axCandidates = await provider.query(
                    cgPoint: cgPoint,
                    targetWindow: win,
                    screenFrame: sFrame,
                    primaryScreenHeight: pHeight
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    self.axMirrorCache[key] = axCandidates
                    guard targetGen == self.hoverGeneration,
                          let currentPt = self.lastHoverPoint,
                          hypot(currentPt.x - localPoint.x, currentPt.y - localPoint.y) <= 4.0
                    else {
                        return
                    }
                    guard !axCandidates.isEmpty else { return }
                    let refined = self.resolveNow(
                        localPoint: currentPt,
                        frontWindow: win,
                        tier2AX: axCandidates
                    )
                    if refined != self.currentHierarchy {
                        self.currentHierarchy = refined
                        onUpdate(refined)
                    }
                }
            }
        }

        return immediate
    }

    /// Steps through the active nested `BoundaryHierarchy` (`delta > 0` expands outward toward window/screen;
    /// `delta < 0` drills inward toward tighter buttons/cards), clamped cleanly to `[0, count - 1]`.
    @discardableResult
    public func stepLevel(delta: Int) -> BoundaryCandidate? {
        guard let hierarchy = currentHierarchy, !hierarchy.isEmpty else {
            return nil
        }
        let targetIndex = min(max(hierarchy.activeIndex + delta, 0), hierarchy.count - 1)
        let updated = hierarchy.withActiveIndex(targetIndex)
        currentHierarchy = updated
        if let active = updated.activeCandidate {
            manualStepAnchorPoint = updated.cursorLocal
            manualSteppedRect = active.rectLocal
            return active
        }
        return nil
    }

    /// Snaps the moving corner edges during a new selection drag (`bypass = true` when `Option` is held).
    public func snapDrawRect(_ rawRect: CGRect, anchorPoint: CGPoint, bypass: Bool) -> MagneticSnapResult {
        magneticEngine.snapDrawRect(rawRect, anchorPoint: anchorPoint, bypass: bypass)
    }

    /// Snaps a moved selection rectangle while preserving width/height (`bypass = true` when `Option` is held).
    public func snapMoveRect(_ rawRect: CGRect, bypass: Bool) -> MagneticSnapResult {
        magneticEngine.snapMoveRect(rawRect, bypass: bypass)
    }

    /// Snaps only the actively dragged edges during an 8-handle resize (`bypass = true` when `Option` is held).
    public func snapResizeRect(
        _ rawRect: CGRect,
        activeEdges: Set<RectEdge>,
        bypass: Bool
    ) -> MagneticSnapResult {
        magneticEngine.snapResizeRect(rawRect, activeEdges: activeEdges, bypass: bypass)
    }

    /// Resets sticky magnetic snap hysteresis (optional convenience hook on `mouseUp`).
    public func resetMagneticStickyState() {
        magneticEngine.resetStickyState()
    }

    /// Refines `selectionLocal` using pixel-level uniform-border auto-trim or symmetric padding.
    public func autoTrim(selectionLocal: CGRect, mode: AutoTrimMode) -> CGRect? {
        AutoTrimEngine.trim(
            selectionLocal: selectionLocal,
            in: frozenImage,
            screenSize: screenFrame.size,
            backingScale: backingScale,
            mode: mode
        )
    }

    /// Measures 4-way visual pixel distances from `localPoint` (screen-local AppKit points)
    /// using the precomputed `VisualBoundaryMap` (building lazily if `prepareAsync()` hasn't completed yet).
    public func measureRuler(at localPoint: CGPoint) -> PixelRulerMeasurement? {
        guard !isTornDown else { return nil }
        if visualMap == nil {
            visualMap = VisualBoundaryMap.build(from: frozenImage, screenSize: screenFrame.size)
        }
        guard let map = visualMap else { return nil }
        return PixelRulerEngine.measure(at: localPoint, in: map)
    }

    /// Cancels all async preprocessing/AX tasks and immediately frees ~25MB visual map buffers.
    public func teardown() {
        isTornDown = true
        prepareVisualTask?.cancel()
        prepareVisualTask = nil
        prepareVisionTask?.cancel()
        prepareVisionTask = nil
        axHoverTask?.cancel()
        axHoverTask = nil

        visualMap = nil
        visionCandidates.removeAll()
        axMirrorCache.removeAll()
        currentHierarchy = nil
        lastHoverPoint = nil
        lastHoverCallback = nil
        manualStepAnchorPoint = nil
        manualSteppedRect = nil
        resolver.resetHysteresis()
        magneticEngine.resetStickyState()

        let provider = axProvider
        Task.detached(priority: .background) {
            await provider.clearCache()
        }
    }

    // MARK: - Internal Pipeline Helpers

    private func resolveNow(
        localPoint: CGPoint,
        frontWindow: WindowInfo?,
        tier2AX: [BoundaryCandidate]
    ) -> BoundaryHierarchy {
        let roiLocal: CGRect
        if let win = frontWindow {
            roiLocal = CoordinateMapper.clampRect(
                CoordinateMapper.appKitRectToScreenLocal(win.appKitFrame, screenFrame: screenFrame),
                to: screenBounds
            )
        } else {
            roiLocal = screenBounds
        }

        let tier3Visual = visualMap?.detectContours(
            atLocalPoint: localPoint,
            withinWindowLocal: roiLocal,
            windowID: frontWindow?.id
        ) ?? []

        var resolved = resolver.resolve(
            cursorLocal: localPoint,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            tier1Windows: windows,
            tier2AX: tier2AX,
            tier3Visual: tier3Visual,
            tier3Vision: visionCandidates,
            timestamp: CFAbsoluteTimeGetCurrent()
        )

        // Preserve user's explicit Tab/Scroll stepped level while cursor stays within 12pt
        if let steppedRect = manualSteppedRect,
           let matchedIdx = resolved.candidates.firstIndex(where: {
               abs($0.rectLocal.minX - steppedRect.minX) <= 4
                   && abs($0.rectLocal.maxX - steppedRect.maxX) <= 4
                   && abs($0.rectLocal.minY - steppedRect.minY) <= 4
                   && abs($0.rectLocal.maxY - steppedRect.maxY) <= 4
           })
        {
            resolved = resolved.withActiveIndex(matchedIdx)
        }

        return resolved
    }

    private func notifyRefinedHoverIfApplicable() {
        guard !isTornDown,
              let pt = lastHoverPoint,
              let callback = lastHoverCallback
        else {
            return
        }
        let appKitPoint = CGPoint(x: screenFrame.origin.x + pt.x, y: screenFrame.origin.y + pt.y)
        let frontWindow = CoordinateMapper.snapWindow(at: appKitPoint, windows: windows, screenFrame: screenFrame)
        let cgPoint = CGPoint(x: appKitPoint.x, y: primaryScreenHeight - appKitPoint.y)

        var cachedAX: [BoundaryCandidate] = []
        if let win = frontWindow {
            let key = AXMirrorKey(
                windowID: win.id,
                gx: Int((cgPoint.x / 4.0).rounded(.down)),
                gy: Int((cgPoint.y / 4.0).rounded(.down))
            )
            cachedAX = axMirrorCache[key] ?? []
        }

        let updated = resolveNow(localPoint: pt, frontWindow: frontWindow, tier2AX: cachedAX)
        if updated != currentHierarchy {
            currentHierarchy = updated
            callback(updated)
        }
    }

    private func refreshMagneticLines(verticalX: [CGFloat], horizontalY: [CGFloat]) {
        let windowLocalRects: [CGRect] = windows.compactMap { win in
            let local = CoordinateMapper.clampRect(
                CoordinateMapper.appKitRectToScreenLocal(win.appKitFrame, screenFrame: screenFrame),
                to: screenBounds
            )
            return (local.width >= 16 && local.height >= 16) ? local : nil
        }
        magneticEngine.rebuildTargets(
            visibleBoundsLocal: visibleLocal,
            windowRectsLocal: windowLocalRects,
            structuralVerticalX: verticalX,
            structuralHorizontalY: horizontalY
        )
    }
}
