import AppKit
import CoreGraphics
import SnapCastCore

/// Actions triggered by `ScreenshotOverlayView` and handled by `ScreenshotSessionCoordinator`.
@MainActor
public protocol ScreenshotOverlayViewDelegate: AnyObject {
    func overlayViewDidActivateHover(_ view: ScreenshotOverlayView)
    func overlayViewDidLockSelection(_ view: ScreenshotOverlayView)
    func overlayViewDidClearSelection(_ view: ScreenshotOverlayView)
    func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String)
    func overlayView(_ view: ScreenshotOverlayView, didRequestCopy selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSave selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestPin selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestOCR selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect)
    func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView)
}

/// Interactive full-screen canvas for Feishu-grade minimalist screenshot capture,
/// 3-tier smart boundary snapping, hierarchy cycling (`Tab` / Scroll), magnetic alignment guides,
/// auto-trim, compact precision magnifier, vector annotations, and 3-stage `Esc` ergonomics.
@MainActor
public final class ScreenshotOverlayView: NSView, NSTextFieldDelegate {
    private enum InteractionMode {
        case hovering
        case draggingNewSelection(anchor: CGPoint)
        case selected
        case movingSelection(startMouse: CGPoint, initialRect: CGRect)
        case resizingSelection(handle: ResizeHandle, startMouse: CGPoint, initialRect: CGRect)
        case drawingAnnotation(startInSelection: CGPoint)
        case movingAnnotation(id: UUID, startInSelection: CGPoint, offset: CGSize)
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight
        case left, right
        case bottomLeft, bottom, bottomRight

        var activeEdges: Set<RectEdge> {
            switch self {
            case .topLeft: return [.left, .top]
            case .top: return [.top]
            case .topRight: return [.right, .top]
            case .left: return [.left]
            case .right: return [.right]
            case .bottomLeft: return [.left, .bottom]
            case .bottom: return [.bottom]
            case .bottomRight: return [.right, .bottom]
            }
        }

        var isCorner: Bool {
            switch self {
            case .topLeft, .topRight, .bottomLeft, .bottomRight: return true
            case .top, .left, .right, .bottom: return false
            }
        }
    }

    public let capture: FrozenDisplayCapture
    public weak var delegate: ScreenshotOverlayViewDelegate?

    private let boundaryEngine: BoundarySessionEngine
    private let showMagnifierOnHover: Bool

    private var mode: InteractionMode = .hovering
    private var isSelectionLockedElsewhere: Bool = false

    // Hover / boundary hierarchy state
    private var hoveredHierarchy: BoundaryHierarchy?
    private var hoveredRectLocal: CGRect?
    private var isFullScreenHoverOverride: Bool = false
    private var previousNonFullSelectionRect: CGRect?
    private var selectionRect: CGRect = .zero
    private var currentMouseLocal: CGPoint?
    private var hoveredHandle: ResizeHandle?
    private var activeSnapGuides: [SnapGuide] = []
    private var lastDimensionBadgeRect: CGRect = .zero

    // Transient secondary pill text (e.g., "窗口 · 2/4", "已裁边") shown briefly on cycle/trim
    private var transientStatusBadge: String?
    private var transientStatusClearTask: Task<Void, Never>?

    // Scroll-wheel accumulator for smooth trackpad level stepping
    private var scrollWheelAccumulator: CGFloat = 0

    // Live modifier tracking
    private var isOptionHeld: Bool = false
    private var isShiftHeld: Bool = false
    private var isCommandHeld: Bool = false

    // Annotation state
    private var document = AnnotationDocument()
    private var activeTool: AnnotationTool = .select
    private var lastPrivacyTool: AnnotationTool = .mosaic
    private var activeColor: RGBAColor = SnapCastPalette.curatedColors[0]
    private var activeLineWidth: CGFloat = 4.0
    private var selectedAnnotationID: UUID?
    private var draftAnnotation: AnnotationItem?
    private var cachedDraftFilterImage: CGImage?
    private var lastLiveFilterRenderTime: CFAbsoluteTime = 0

    // Double-click safeguard for single-click stepNumber tool
    private var lastStepClickTime: CFAbsoluteTime = 0
    private var lastStepClickPoint: CGPoint = .zero
    private var lastStepCreatedID: UUID?

    // Cached WYSIWYG rendered crop image (produced by SnapCastCore's AnnotationRenderer)
    private var cachedSelectionImage: CGImage?
    private var cachedSelectionRect: CGRect = .zero
    private var cachedSelectionItems: [AnnotationItem] = []

    // Subviews
    private let magnifierView: MagnifierView
    private let toolbarView: ScreenshotToolbarView
    private var activeTextField: NSTextField?
    private var activeTextOriginInSelection: CGPoint?
    private var trackingAreaRef: NSTrackingArea?

    private let handleSize: CGFloat = 7.0
    private let hoveredHandleSize: CGFloat = 8.5
    private let handleHitRadius: CGFloat = 10.0

    public init(
        capture: FrozenDisplayCapture,
        boundaryEngine: BoundarySessionEngine,
        showMagnifierOnHover: Bool = false
    ) {
        self.capture = capture
        self.boundaryEngine = boundaryEngine
        self.showMagnifierOnHover = showMagnifierOnHover
        let viewBounds = CGRect(origin: .zero, size: capture.screen.frame.size)
        self.magnifierView = MagnifierView(
            sourceImage: capture.image,
            screenSize: capture.screen.frame.size,
            backingScale: capture.backingScaleFactor
        )
        self.toolbarView = ScreenshotToolbarView(frame: viewBounds)
        super.init(frame: viewBounds)

        wantsLayer = true
        addSubview(magnifierView)
        addSubview(toolbarView)

        toolbarView.onAction = { [weak self] action in
            self?.handleToolbarAction(action)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { false }

    // MARK: - Multi-display coordination

    /// Clears hover highlight & magnifier when cursor moves onto another display.
    public func clearHoverState() {
        if case .hovering = mode {
            hoveredHierarchy = nil
            hoveredRectLocal = nil
            isFullScreenHoverOverride = false
            magnifierView.isHidden = true
            needsDisplay = true
        }
    }

    /// Marks whether another display currently owns the locked selection.
    public func setPassiveLockedElsewhere(_ passive: Bool) {
        isSelectionLockedElsewhere = passive
        if passive {
            hoveredHierarchy = nil
            hoveredRectLocal = nil
            activeSnapGuides = []
            magnifierView.isHidden = true
            toolbarView.isHidden = true
            needsDisplay = true
        }
    }

    /// Initializes hover highlight immediately if the pointer is already over this display on launch.
    public func syncInitialPointerLocation(_ globalMousePoint: CGPoint) {
        guard capture.screen.frame.contains(globalMousePoint) else { return }
        let localPoint = CGPoint(
            x: globalMousePoint.x - capture.screen.frame.origin.x,
            y: globalMousePoint.y - capture.screen.frame.origin.y
        )
        currentMouseLocal = localPoint
        updateHover(at: localPoint)
    }

    // MARK: - 3-Stage Escape Entry Point

    /// Shared 3-stage `Esc` state machine called by both `keyDown` and `ScreenshotOverlayPanel.cancelOperation`:
    /// 1) Cancel active inline text / dismiss open quick-actions popover
    /// 2) Active drawing tool -> deselect back to `.select` (hides detached style popover)
    /// 3) Confirmed selection -> clear back to idle hover (enabling instant re-capture)
    /// 4) Idle hover -> cancel session cleanly
    public func handleEscapeKey() {
        if activeTextField != nil {
            cancelActiveTextField()
            return
        }
        if toolbarView.dismissTransientPopovers() {
            return
        }
        if case .selected = mode, activeTool != .select {
            activeTool = .select
            selectedAnnotationID = nil
            syncToolbarState()
            if let mouse = currentMouseLocal {
                updateCursorForSelectedMode(at: mouse)
            }
            needsDisplay = true
            return
        }
        if isSelectionActive() {
            resetToHoverMode()
            return
        }
        delegate?.overlayViewDidRequestCancel(self)
    }

    // MARK: - Tracking Areas

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - Modifier Key Handling

    public override func flagsChanged(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let newOption = flags.contains(.option)
        let newShift = flags.contains(.shift)
        let newCommand = flags.contains(.command)

        let shiftJustPressed = newShift && !isShiftHeld
        isOptionHeld = newOption
        isShiftHeld = newShift
        isCommandHeld = newCommand

        // Pressing Shift while magnifier is visible in hover mode toggles HEX ↔ RGB cleanly.
        if shiftJustPressed, case .hovering = mode, !magnifierView.isHidden {
            magnifierView.toggleColorFormat()
        }

        // Holding/releasing Option during idle hover toggles the precision magnifier on demand.
        if case .hovering = mode, !isSelectionLockedElsewhere, let mouse = currentMouseLocal {
            syncHoverMagnifierVisibility(at: mouse)
        }

        // Releasing/holding Option during active drag/move/resize refreshes magnetic guides immediately.
        if isOptionHeld && !activeSnapGuides.isEmpty {
            activeSnapGuides = []
            needsDisplay = true
        }

        if case .selected = mode, let mouse = currentMouseLocal {
            updateCursorForSelectedMode(at: mouse)
        }

        super.flagsChanged(with: event)
    }

    // MARK: - Mouse & Scroll Events

    public override func scrollWheel(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        guard case .hovering = mode else { return }

        if event.hasPreciseScrollingDeltas {
            scrollWheelAccumulator += event.scrollingDeltaY
            let threshold: CGFloat = 18.0
            if abs(scrollWheelAccumulator) >= threshold {
                let delta = scrollWheelAccumulator > 0 ? 1 : -1
                scrollWheelAccumulator = 0
                stepBoundaryLevel(delta: delta)
            }
        } else if abs(event.scrollingDeltaY) > 0.1 {
            let delta = event.scrollingDeltaY > 0 ? 1 : -1
            stepBoundaryLevel(delta: delta)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint
        syncModifiers(from: event)

        if isSelectionLockedElsewhere {
            NSCursor.arrow.set()
            return
        }

        switch mode {
        case .hovering:
            window?.makeKey()
            window?.makeFirstResponder(self)
            delegate?.overlayViewDidActivateHover(self)
            updateHover(at: localPoint)
            NSCursor.crosshair.set()

        case .selected:
            let newHoveredHandle = hitTestResizeHandle(at: localPoint)
            if newHoveredHandle != hoveredHandle {
                hoveredHandle = newHoveredHandle
                needsDisplay = true
            }
            updateCursorForSelectedMode(at: localPoint)

        default:
            break
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if case .hovering = mode {
            hoveredHierarchy = nil
            hoveredRectLocal = nil
            magnifierView.isHidden = true
            needsDisplay = true
        } else if hoveredHandle != nil {
            hoveredHandle = nil
            needsDisplay = true
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint

        if activeTextField != nil {
            commitActiveTextFieldIfNeeded()
            window?.makeFirstResponder(self)
            return
        }
        if toolbarView.dismissTransientPopovers() {
            return
        }

        if isSelectionActive() {
            // Right-clicking inside selection while a drawing tool is active returns to select mode;
            // right-clicking outside or in select mode resets cleanly back to hover!
            if selectionRect.contains(localPoint) && activeTool != .select {
                activeTool = .select
                selectedAnnotationID = nil
                syncToolbarState()
                updateCursorForSelectedMode(at: localPoint)
                needsDisplay = true
            } else {
                resetToHoverMode()
            }
            return
        }

        // Right-click during idle hover exits immediately.
        delegate?.overlayViewDidRequestCancel(self)
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint
        syncModifiers(from: event)

        // Ignore clicks on visible toolbar or detached popover capsules.
        if toolbarView.containsInteractivePoint(localPoint) {
            return
        }

        // Dismiss open quick-actions popover if user clicks outside it on the canvas.
        if toolbarView.dismissTransientPopovers() {
            return
        }

        // If an inline text field is active and user clicked outside it, commit it first.
        if let textField = activeTextField {
            if !textField.frame.contains(localPoint) {
                commitActiveTextFieldIfNeeded()
                window?.makeFirstResponder(self)
                if activeTool == .text, selectionRect.contains(localPoint), event.clickCount == 1 {
                    beginInlineTextInput(atViewPoint: localPoint)
                }
                return
            }
            return
        }

        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        switch mode {
        case .hovering:
            mode = .draggingNewSelection(anchor: localPoint)
            selectionRect = CGRect(origin: localPoint, size: .zero)
            activeSnapGuides = []
            showPrecisionMagnifier(at: localPoint)
            needsDisplay = true

        case .selected:
            // 1. Check 8 resize handles first (available regardless of active annotation tool).
            if let handle = hitTestResizeHandle(at: localPoint) {
                selectedAnnotationID = nil
                mode = .resizingSelection(handle: handle, startMouse: localPoint, initialRect: selectionRect)
                activeSnapGuides = []
                toolbarView.isHidden = true
                showPrecisionMagnifier(at: localPoint)
                needsDisplay = true
                return
            }

            guard selectionRect.contains(localPoint) else {
                if selectedAnnotationID != nil {
                    selectedAnnotationID = nil
                    needsDisplay = true
                }
                return
            }

            let selPoint = viewToSelectionPoint(localPoint)

            // 2. Double-click inside selection copies & finishes cleanly regardless of active tool
            // (inline text editing is already returned early above).
            if event.clickCount == 2 {
                // Undo accidental single-click step badge created moments earlier by click 1.
                if activeTool == .stepNumber,
                   let recentID = lastStepCreatedID,
                   CFAbsoluteTimeGetCurrent() - lastStepClickTime < 0.45,
                   hypot(selPoint.x - lastStepClickPoint.x, selPoint.y - lastStepClickPoint.y) < 8.0,
                   document.items.last?.id == recentID
                {
                    document.undo()
                    lastStepCreatedID = nil
                    invalidateRenderCache()
                }
                triggerCopyAndFinish()
                return
            }

            // 3. Command-hold temporarily allows dragging existing annotations even while a drawing tool is active.
            let effectiveTool: AnnotationTool = isCommandHeld ? .select : activeTool

            switch effectiveTool {
            case .select:
                if let hitID = document.hitTest(point: selPoint, tolerance: 8.0) {
                    selectedAnnotationID = hitID
                    cachedDraftFilterImage = nil
                    lastLiveFilterRenderTime = 0
                    mode = .movingAnnotation(id: hitID, startInSelection: selPoint, offset: .zero)
                    invalidateRenderCache(excludingAnnotationID: hitID)
                    NSCursor.closedHand.set()
                    needsDisplay = true
                } else {
                    selectedAnnotationID = nil
                    mode = .movingSelection(startMouse: localPoint, initialRect: selectionRect)
                    activeSnapGuides = []
                    toolbarView.isHidden = true
                    NSCursor.closedHand.set()
                    needsDisplay = true
                }

            case .stepNumber:
                let nextNum = document.nextStepNumber()
                let probe = AnnotationItem(tool: .stepNumber, lineWidth: activeLineWidth)
                let radius = probe.stepBadgeRadius
                let itemRect = CGRect(
                    x: selPoint.x - radius,
                    y: selPoint.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                let item = AnnotationItem(
                    tool: .stepNumber,
                    rect: itemRect,
                    startPoint: selPoint,
                    endPoint: selPoint,
                    points: [],
                    color: activeColor,
                    lineWidth: activeLineWidth,
                    text: "\(nextNum)",
                    stepNumber: nextNum,
                    mosaicScale: defaultMosaicScale()
                )
                document.add(item)
                selectedAnnotationID = item.id
                lastStepClickTime = CFAbsoluteTimeGetCurrent()
                lastStepClickPoint = selPoint
                lastStepCreatedID = item.id
                invalidateRenderCache()
                syncToolbarState()
                needsDisplay = true

            case .text:
                beginInlineTextInput(atViewPoint: localPoint)

            case .rect, .ellipse, .arrow, .pen, .mosaic, .blur:
                selectedAnnotationID = nil
                cachedDraftFilterImage = nil
                lastLiveFilterRenderTime = 0
                mode = .drawingAnnotation(startInSelection: selPoint)
                let initialPoints = activeTool == .pen ? [selPoint] : []
                draftAnnotation = AnnotationItem(
                    tool: activeTool,
                    rect: CGRect(origin: selPoint, size: .zero),
                    startPoint: selPoint,
                    endPoint: selPoint,
                    points: initialPoints,
                    color: activeColor,
                    lineWidth: activeLineWidth,
                    text: "",
                    stepNumber: 0,
                    mosaicScale: defaultMosaicScale()
                )
                needsDisplay = true
            }

        default:
            break
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let rawPoint = convert(event.locationInWindow, from: nil)
        let localPoint = clampPoint(rawPoint, to: bounds)
        currentMouseLocal = localPoint
        syncModifiers(from: event)

        switch mode {
        case .draggingNewSelection(let anchor):
            var rawRect = normalizedRect(from: anchor, to: localPoint)
            if isShiftHeld {
                rawRect = squareConstrainedRect(anchor: anchor, current: localPoint)
            }
            let snap = boundaryEngine.snapDrawRect(
                rawRect,
                anchorPoint: anchor,
                bypass: isOptionHeld || isShiftHeld
            )
            selectionRect = CoordinateMapper.clampRect(snap.rect, to: bounds)
            activeSnapGuides = snap.guides
            showPrecisionMagnifier(at: localPoint)
            needsDisplay = true

        case .movingSelection(let startMouse, let initialRect):
            let dx = localPoint.x - startMouse.x
            let dy = localPoint.y - startMouse.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = min(max(moved.origin.x, bounds.minX), bounds.maxX - moved.width)
            moved.origin.y = min(max(moved.origin.y, bounds.minY), bounds.maxY - moved.height)
            let snap = boundaryEngine.snapMoveRect(moved, bypass: isOptionHeld)
            var snapped = snap.rect
            snapped.origin.x = min(max(snapped.origin.x, bounds.minX), bounds.maxX - snapped.width)
            snapped.origin.y = min(max(snapped.origin.y, bounds.minY), bounds.maxY - snapped.height)
            selectionRect = snapped
            activeSnapGuides = snap.guides
            invalidateRenderCache()
            needsDisplay = true

        case .resizingSelection(let handle, let startMouse, let initialRect):
            var updated = resizedRect(
                from: initialRect,
                handle: handle,
                deltaX: localPoint.x - startMouse.x,
                deltaY: localPoint.y - startMouse.y
            )
            if isShiftHeld && handle.isCorner {
                updated = aspectConstrainedResize(initialRect: initialRect, candidate: updated, handle: handle)
            }
            let snap = boundaryEngine.snapResizeRect(
                updated,
                activeEdges: handle.activeEdges,
                bypass: isOptionHeld || isShiftHeld
            )
            selectionRect = CoordinateMapper.clampRect(snap.rect, to: bounds)
            activeSnapGuides = snap.guides
            showPrecisionMagnifier(at: localPoint)
            invalidateRenderCache()
            needsDisplay = true

        case .drawingAnnotation(let startInSelection):
            let clampedViewPoint = clampPoint(localPoint, to: selectionRect)
            let currentInSelection = viewToSelectionPoint(clampedViewPoint)
            updateDraftAnnotation(start: startInSelection, current: currentInSelection)
            needsDisplay = true

        case .movingAnnotation(let id, let startInSelection, _):
            let currentInSelection = viewToSelectionPoint(localPoint)
            let offset = CGSize(
                width: currentInSelection.x - startInSelection.x,
                height: currentInSelection.y - startInSelection.y
            )
            mode = .movingAnnotation(id: id, startInSelection: startInSelection, offset: offset)
            needsDisplay = true

        default:
            break
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let rawPoint = convert(event.locationInWindow, from: nil)
        let localPoint = clampPoint(rawPoint, to: bounds)
        currentMouseLocal = localPoint
        syncModifiers(from: event)

        switch mode {
        case .draggingNewSelection(let anchor):
            activeSnapGuides = []
            boundaryEngine.resetMagneticStickyState()
            let draggedRect = normalizedRect(from: anchor, to: localPoint)
            if draggedRect.width >= 6 && draggedRect.height >= 6 {
                let finalRect = selectionRect.width >= 6 && selectionRect.height >= 6
                    ? selectionRect
                    : CoordinateMapper.clampRect(draggedRect, to: bounds)
                lockSelection(finalRect)
            } else if let snapped = hoveredRectLocal, snapped.width >= 6, snapped.height >= 6 {
                lockSelection(CoordinateMapper.clampRect(snapped, to: bounds))
            } else {
                lockSelection(bounds)
            }

        case .movingSelection:
            activeSnapGuides = []
            boundaryEngine.resetMagneticStickyState()
            mode = .selected
            invalidateRenderCache()
            showAndPositionToolbar(animated: false)
            NSCursor.openHand.set()
            needsDisplay = true

        case .resizingSelection(_, _, let initialRect):
            activeSnapGuides = []
            boundaryEngine.resetMagneticStickyState()
            mode = .selected
            magnifierView.isHidden = true
            let netOriginShift = CGSize(
                width: initialRect.origin.x - selectionRect.origin.x,
                height: initialRect.origin.y - selectionRect.origin.y
            )
            if (abs(netOriginShift.width) > 0.5 || abs(netOriginShift.height) > 0.5), !document.items.isEmpty {
                for item in document.items {
                    document.update(item.translated(dx: netOriginShift.width, dy: netOriginShift.height))
                }
                syncToolbarState()
            }
            invalidateRenderCache()
            showAndPositionToolbar(animated: false)
            updateCursorForSelectedMode(at: localPoint)
            needsDisplay = true

        case .drawingAnnotation:
            mode = .selected
            cachedDraftFilterImage = nil
            lastLiveFilterRenderTime = 0
            if let draft = draftAnnotation, isValidAnnotation(draft) {
                document.add(draft)
                selectedAnnotationID = draft.id
                draftAnnotation = nil
                invalidateRenderCache()
                syncToolbarState()
            } else {
                draftAnnotation = nil
            }
            needsDisplay = true

        case .movingAnnotation(let id, _, let offset):
            mode = .selected
            cachedDraftFilterImage = nil
            lastLiveFilterRenderTime = 0
            if hypot(offset.width, offset.height) > 0.5 {
                document.move(id: id, delta: offset)
                syncToolbarState()
            }
            invalidateRenderCache()
            updateCursorForSelectedMode(at: localPoint)
            needsDisplay = true

        default:
            break
        }
    }

    // MARK: - Keyboard Shortcuts

    public override func keyDown(with event: NSEvent) {
        if activeTextField != nil {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // 3-Stage Esc
        if keyCode == 53 {
            handleEscapeKey()
            return
        }

        // Return / Numpad Enter -> Instant Copy & Finish
        if keyCode == 36 || keyCode == 76 {
            if hasActiveSelectionOrHover() {
                triggerCopyAndFinish()
            }
            return
        }

        // Tab / Shift+Tab -> cycle nested boundary levels in hover mode
        if keyCode == 48 {
            if case .hovering = mode, !isSelectionLockedElsewhere {
                stepBoundaryLevel(delta: flags.contains(.shift) ? -1 : 1)
            }
            return
        }

        // Space -> toggle Full Screen <-> Snapped region
        if keyCode == 49 {
            toggleFullScreenSelection()
            return
        }

        // Delete / Forward Delete -> delete selected annotation
        if keyCode == 51 || keyCode == 117 {
            if let selectedID = selectedAnnotationID {
                document.delete(id: selectedID)
                selectedAnnotationID = nil
                invalidateRenderCache()
                syncToolbarState()
                needsDisplay = true
            }
            return
        }

        // Command shortcuts
        if flags.contains(.command) {
            if chars == "z" {
                if flags.contains(.shift) {
                    performRedo()
                } else {
                    performUndo()
                }
                return
            }
            if chars == "s" {
                if hasActiveSelectionOrHover() {
                    triggerSave()
                }
                return
            }
            if chars == "c" {
                if hasActiveSelectionOrHover() {
                    triggerCopyAndFinish()
                }
                return
            }
        }

        // Single-key shortcuts (no Command / Control / Option)
        let hasPrimaryModifier = !flags.intersection([.command, .control, .option]).isEmpty
        if !hasPrimaryModifier {
            switch chars {
            case "1": toggleToolShortcut(.rect); return
            case "2": toggleToolShortcut(.ellipse); return
            case "3": toggleToolShortcut(.arrow); return
            case "4": toggleToolShortcut(.pen); return
            case "5": toggleToolShortcut(.text); return
            case "6": toggleToolShortcut(.stepNumber); return
            case "7": togglePrivacyShortcut(); return
            case "c":
                copyColorUnderCursor()
                return
            case "p":
                if hasActiveSelectionOrHover() {
                    triggerPin()
                }
                return
            case "o":
                if hasActiveSelectionOrHover() {
                    triggerOCR()
                }
                return
            case "v":
                if hasActiveSelectionOrHover() {
                    triggerSwitchToRecord()
                }
                return
            case "t":
                if hasActiveSelectionOrHover() {
                    performAutoTrim(mode: flags.contains(.shift) ? .smartPadded : .tight)
                }
                return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Inline Text Editing (Clean Frameless Shadow-Backed Typography)

    private func beginInlineTextInput(atViewPoint viewPoint: CGPoint) {
        commitActiveTextFieldIfNeeded()

        let fontSize = textFontSize(for: activeLineWidth)
        let fieldHeight = (fontSize * 1.45 + 8).rounded()
        let availableWidth = max(90, selectionRect.maxX - viewPoint.x - 6)
        let initialWidth = min(180, availableWidth)
        let fieldX = min(max(viewPoint.x, selectionRect.minX + 4), max(selectionRect.minX + 4, selectionRect.maxX - initialWidth - 4))
        let fieldY = min(max(viewPoint.y - fieldHeight / 2, selectionRect.minY + 4), max(selectionRect.minY + 4, selectionRect.maxY - fieldHeight - 4))

        let field = NSTextField(frame: CGRect(x: fieldX, y: fieldY, width: initialWidth, height: fieldHeight))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        field.textColor = NSColor(cgColor: activeColor.cgColor) ?? SnapCastPalette.dangerRed

        let placeholderColor: NSColor = activeColor.relativeLuminance < 0.35
            ? NSColor.black.withAlphaComponent(0.45)
            : NSColor.white.withAlphaComponent(0.62)
        field.placeholderAttributedString = NSAttributedString(
            string: "输入文字",
            attributes: [
                .font: NSFont.systemFont(ofSize: max(12, fontSize - 2), weight: .medium),
                .foregroundColor: placeholderColor
            ]
        )

        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.14).cgColor
        field.layer?.borderWidth = 1.0
        field.layer?.borderColor = SnapCastPalette.feishuBlue.withAlphaComponent(0.75).cgColor
        field.layer?.shadowColor = NSColor.black.cgColor
        field.layer?.shadowOpacity = 0.55
        field.layer?.shadowRadius = 2.5
        field.layer?.shadowOffset = CGSize(width: 0, height: -1)
        field.delegate = self

        addSubview(field)
        activeTextField = field
        activeTextOriginInSelection = CGPoint(
            x: fieldX - selectionRect.origin.x,
            y: fieldY - selectionRect.origin.y
        )

        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    private func commitActiveTextFieldIfNeeded() {
        guard let field = activeTextField else { return }
        let rawText = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let fieldFrame = field.frame

        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        activeTextOriginInSelection = nil

        guard !rawText.isEmpty else { return }

        let font = NSFont.systemFont(ofSize: textFontSize(for: activeLineWidth), weight: .bold)
        let textSize = (rawText as NSString).size(withAttributes: [.font: font])
        let selOrigin = CGPoint(
            x: fieldFrame.origin.x - selectionRect.origin.x,
            y: fieldFrame.origin.y - selectionRect.origin.y
        )
        let itemRect = CGRect(
            x: selOrigin.x,
            y: selOrigin.y,
            width: max(ceil(textSize.width) + 20, 28),
            height: max(ceil(textSize.height) + 12, 24)
        )
        let item = AnnotationItem(
            tool: .text,
            rect: itemRect,
            startPoint: selOrigin,
            endPoint: CGPoint(x: itemRect.maxX, y: itemRect.maxY),
            points: [],
            color: activeColor,
            lineWidth: activeLineWidth,
            text: rawText,
            stepNumber: 0,
            mosaicScale: defaultMosaicScale()
        )
        document.add(item)
        selectedAnnotationID = item.id
        invalidateRenderCache()
        syncToolbarState()
        needsDisplay = true
    }

    private func cancelActiveTextField() {
        guard let field = activeTextField else { return }
        field.delegate = nil
        field.removeFromSuperview()
        activeTextField = nil
        activeTextOriginInSelection = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let field = activeTextField else { return }
        let font = field.font ?? NSFont.systemFont(ofSize: textFontSize(for: activeLineWidth), weight: .bold)
        let measured = (field.stringValue as NSString).size(withAttributes: [.font: font])
        let maxAllowedWidth = max(100, selectionRect.maxX - field.frame.minX - 6)
        let targetWidth = min(max(120, measured.width + 24), maxAllowedWidth)
        if abs(targetWidth - field.frame.width) > 2 {
            var f = field.frame
            f.size.width = targetWidth
            field.frame = f
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveTextFieldIfNeeded()
            window?.makeFirstResponder(self)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelActiveTextField()
            return true
        }
        return false
    }

    // MARK: - Toolbar Actions

    private func handleToolbarAction(_ action: ScreenshotToolbarAction) {
        switch action {
        case .selectTool(let tool):
            commitActiveTextFieldIfNeeded()
            activeTool = tool
            if tool == .mosaic || tool == .blur {
                lastPrivacyTool = tool
            }
            if tool != .select {
                selectedAnnotationID = nil
            }
            syncToolbarState()
            if let mouse = currentMouseLocal {
                updateCursorForSelectedMode(at: mouse)
            }
            needsDisplay = true

        case .selectColor(let color):
            activeColor = color
            if let field = activeTextField {
                field.textColor = NSColor(cgColor: color.cgColor) ?? SnapCastPalette.dangerRed
            }
            syncToolbarState()

        case .selectLineWidth(let width):
            activeLineWidth = width
            if let field = activeTextField {
                field.font = NSFont.systemFont(ofSize: textFontSize(for: width), weight: .bold)
            }
            syncToolbarState()

        case .undo:
            performUndo()

        case .redo:
            performRedo()

        case .pin:
            triggerPin()

        case .ocr:
            triggerOCR()

        case .switchToRecord:
            triggerSwitchToRecord()

        case .autoTrimTight:
            performAutoTrim(mode: .tight)

        case .autoTrimPadded:
            performAutoTrim(mode: .smartPadded)

        case .save:
            triggerSave()

        case .cancel:
            cancelActiveTextField()
            delegate?.overlayViewDidRequestCancel(self)

        case .finishCopy:
            triggerCopyAndFinish()
        }
    }

    private func toggleToolShortcut(_ tool: AnnotationTool) {
        guard isSelectionActive() else { return }
        let target: AnnotationTool = (activeTool == tool) ? .select : tool
        handleToolbarAction(.selectTool(target))
    }

    private func togglePrivacyShortcut() {
        guard isSelectionActive() else { return }
        if activeTool == .mosaic || activeTool == .blur {
            handleToolbarAction(.selectTool(.select))
        } else {
            handleToolbarAction(.selectTool(lastPrivacyTool))
        }
    }

    private func performUndo() {
        commitActiveTextFieldIfNeeded()
        guard document.canUndo else { return }
        document.undo()
        if let selected = selectedAnnotationID, !document.items.contains(where: { $0.id == selected }) {
            selectedAnnotationID = nil
        }
        invalidateRenderCache()
        syncToolbarState()
        needsDisplay = true
    }

    private func performRedo() {
        commitActiveTextFieldIfNeeded()
        guard document.canRedo else { return }
        document.redo()
        invalidateRenderCache()
        syncToolbarState()
        needsDisplay = true
    }

    private func copyColorUnderCursor() {
        let localPoint = currentMouseLocal ?? {
            let mouse = NSEvent.mouseLocation
            return CGPoint(
                x: mouse.x - capture.screen.frame.origin.x,
                y: mouse.y - capture.screen.frame.origin.y
            )
        }()
        guard bounds.contains(localPoint) else { return }
        let samplePoint = CGPoint(
            x: min(max(localPoint.x, 0), max(0, capture.screen.frame.size.width - 0.5)),
            y: min(max(localPoint.y, 0), max(0, capture.screen.frame.size.height - 0.5))
        )
        guard let color = AnnotationRenderer.pixelColor(
            in: capture.image,
            atLocalPoint: samplePoint,
            screenSize: capture.screen.frame.size,
            backingScale: capture.backingScaleFactor
        ) else {
            return
        }

        let formatted: String
        if magnifierView.showRGBFormat {
            let r = Int((color.r * 255).rounded())
            let g = Int((color.g * 255).rounded())
            let b = Int((color.b * 255).rounded())
            formatted = "rgb(\(r), \(g), \(b))"
        } else {
            formatted = color.hexString
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(formatted, forType: .string)
        magnifierView.flashCopiedFeedback(formatted)
        flashTransientStatus("已复制 \(formatted)", durationMs: 1000)
        delegate?.overlayView(self, didCopyColorHex: formatted)
    }

    private func performAutoTrim(mode trimMode: AutoTrimMode) {
        commitActiveTextFieldIfNeeded()
        if case .hovering = mode {
            let target = effectiveSelectionRect()
            guard target.width >= 8, target.height >= 8 else { return }
            lockSelection(target)
        }

        guard isSelectionActive() else { return }
        let original = selectionRect
        guard let trimmed = boundaryEngine.autoTrim(selectionLocal: original, mode: trimMode) else {
            flashTransientStatus("已是紧凑边界", durationMs: 950)
            return
        }

        let clamped = CoordinateMapper.clampRect(trimmed, to: bounds)
        guard clamped.width >= 8, clamped.height >= 8 else {
            flashTransientStatus("已是紧凑边界", durationMs: 950)
            return
        }

        let dx = original.origin.x - clamped.origin.x
        let dy = original.origin.y - clamped.origin.y
        if (abs(dx) > 0.5 || abs(dy) > 0.5), !document.items.isEmpty {
            for item in document.items {
                document.update(item.translated(dx: dx, dy: dy))
            }
            syncToolbarState()
        }

        selectionRect = clamped
        invalidateRenderCache()
        showAndPositionToolbar(animated: false)
        switch trimMode {
        case .tight:
            flashTransientStatus("已裁白边", durationMs: 1100)
        case .padded(let margin):
            flashTransientStatus("留白 +\(Int(margin.rounded()))pt", durationMs: 1100)
        }
        needsDisplay = true
    }

    private func toggleFullScreenSelection() {
        if case .hovering = mode {
            isFullScreenHoverOverride.toggle()
            if isFullScreenHoverOverride {
                hoveredRectLocal = bounds
                flashTransientStatus("全屏", durationMs: 1100)
            } else {
                hoveredRectLocal = hoveredHierarchy?.activeCandidate?.rectLocal ?? bounds
                if let label = hoveredHierarchy?.levelDisplayText {
                    flashTransientStatus(label, durationMs: 1100)
                }
            }
            needsDisplay = true
            return
        }

        guard isSelectionActive() else { return }
        let isAlreadyFull = abs(selectionRect.width - bounds.width) < 2 && abs(selectionRect.height - bounds.height) < 2
        if isAlreadyFull, let previous = previousNonFullSelectionRect, previous.width >= 8, previous.height >= 8 {
            selectionRect = previous
            flashTransientStatus("还原选区", durationMs: 900)
        } else {
            previousNonFullSelectionRect = selectionRect
            selectionRect = bounds
            flashTransientStatus("全屏", durationMs: 900)
        }
        invalidateRenderCache()
        showAndPositionToolbar(animated: false)
        needsDisplay = true
    }

    private func triggerCopyAndFinish() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestCopy: rect, annotations: document.items)
    }

    private func triggerSave() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestSave: rect, annotations: document.items)
    }

    private func triggerPin() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestPin: rect, annotations: document.items)
    }

    private func triggerOCR() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestOCR: rect, annotations: document.items)
    }

    private func triggerSwitchToRecord() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestSwitchToRecord: rect)
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. Frozen Retina screenshot fills the display.
        ctx.interpolationQuality = .none
        ctx.draw(capture.image, in: bounds)

        let activeRect = currentHighlightRect()

        // 2. Airy 36% dim scrim outside selection (or full screen when passive).
        ctx.saveGState()
        ctx.setFillColor(SnapCastPalette.scrimColor.cgColor)
        if let rect = activeRect, rect.width >= 1, rect.height >= 1 {
            let scrimPath = CGMutablePath()
            scrimPath.addRect(bounds)
            scrimPath.addRect(rect)
            ctx.addPath(scrimPath)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        guard let rect = activeRect, rect.width >= 1, rect.height >= 1 else {
            lastDimensionBadgeRect = .zero
            return
        }

        // 3. Render committed annotations inside selection via SnapCastCore's AnnotationRenderer (WYSIWYG).
        if isSelectionActive() {
            ensureRenderedSelectionImage()
            if let rendered = cachedSelectionImage {
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.interpolationQuality = .high
                ctx.draw(rendered, in: rect)
                ctx.restoreGState()
            }

            if case .movingAnnotation(let id, _, let offset) = mode,
               let item = document.items.first(where: { $0.id == id })
            {
                let previewItem = item.translated(dx: offset.width, dy: offset.height)
                drawLiveAnnotationPreview(previewItem, in: ctx, selectionOrigin: rect.origin, clipRect: rect)
            }

            if let draft = draftAnnotation {
                drawLiveAnnotationPreview(draft, in: ctx, selectionOrigin: rect.origin, clipRect: rect)
            }

            if activeTool == .select,
               let selectedID = selectedAnnotationID,
               let selectedItem = document.items.first(where: { $0.id == selectedID })
            {
                var visualItem = selectedItem
                if case .movingAnnotation(let movingID, _, let offset) = mode, movingID == selectedID {
                    visualItem = selectedItem.translated(dx: offset.width, dy: offset.height)
                }
                let itemBox = selectionBoundingBox(for: visualItem)
                    .offsetBy(dx: rect.origin.x, dy: rect.origin.y)
                    .insetBy(dx: -4, dy: -4)
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.setStrokeColor(SnapCastPalette.feishuBlue.cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(itemBox)
                ctx.restoreGState()
            }
        }

        // 4. Crisp 1pt Feishu-blue magnetic alignment hairlines during active drag/move/resize.
        if !activeSnapGuides.isEmpty {
            drawSnapGuides(in: ctx)
        }

        // 5. Crisp solid 2px Feishu-blue selection frame (zero neon glow blur, zero double hairline).
        ctx.saveGState()
        ctx.setStrokeColor(SnapCastPalette.feishuBlue.cgColor)
        ctx.setLineWidth(SnapCastPalette.selectionBorderWidth)
        ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()

        // 6. Clean circular 8 resize handles once selection is locked.
        if case .selected = mode {
            drawResizeHandles(in: ctx, for: rect)
        } else if case .resizingSelection = mode {
            drawResizeHandles(in: ctx, for: rect)
        }

        // 7. Minimalist `W × H` pill (plus brief secondary status ONLY when cycling levels / trimming).
        let pxWidth = max(Int((rect.width * capture.backingScaleFactor).rounded()), 1)
        let pxHeight = max(Int((rect.height * capture.backingScaleFactor).rounded()), 1)
        lastDimensionBadgeRect = CompactPillBadge.draw(
            primary: "\(pxWidth) × \(pxHeight)",
            secondary: transientStatusBadge,
            around: rect,
            in: bounds,
            context: ctx
        )
    }

    private func drawSnapGuides(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.88).cgColor)
        ctx.setLineWidth(SnapCastPalette.guideLineWidth)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        for guide in activeSnapGuides {
            ctx.move(to: guide.startPoint)
            ctx.addLine(to: guide.endPoint)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawResizeHandles(in ctx: CGContext, for rect: CGRect) {
        for handle in ResizeHandle.allCases {
            let center = handleCenter(handle, in: rect)
            let diameter = (hoveredHandle == handle) ? hoveredHandleSize : handleSize
            let handleRect = CGRect(
                x: center.x - diameter / 2,
                y: center.y - diameter / 2,
                width: diameter,
                height: diameter
            )
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(SnapCastPalette.feishuBlue.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handleRect)
        }
    }

    private func drawLiveAnnotationPreview(
        _ item: AnnotationItem,
        in ctx: CGContext,
        selectionOrigin: CGPoint,
        clipRect: CGRect
    ) {
        ctx.saveGState()
        ctx.clip(to: clipRect)
        defer { ctx.restoreGState() }

        let ox = selectionOrigin.x
        let oy = selectionOrigin.y

        switch item.tool {
        case .rect:
            let r = item.rect.offsetBy(dx: ox, dy: oy)
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineJoin(.round)
            ctx.stroke(r)

        case .ellipse:
            let r = item.rect.offsetBy(dx: ox, dy: oy)
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: r)

        case .arrow:
            let start = CGPoint(x: item.startPoint.x + ox, y: item.startPoint.y + oy)
            let end = CGPoint(x: item.endPoint.x + ox, y: item.endPoint.y + oy)
            drawArrowPreview(from: start, to: end, color: item.color.cgColor, lineWidth: item.lineWidth, in: ctx)

        case .pen:
            guard item.points.count >= 2 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            let first = item.points[0]
            ctx.move(to: CGPoint(x: first.x + ox, y: first.y + oy))
            for pt in item.points.dropFirst() {
                ctx.addLine(to: CGPoint(x: pt.x + ox, y: pt.y + oy))
            }
            ctx.strokePath()

        case .text:
            // Clean shadow-backed typography (no opaque box clutter during drag preview)
            let origin = CGPoint(x: item.rect.origin.x + ox, y: item.rect.origin.y + oy)
            let font = NSFont.systemFont(ofSize: item.textFontSize, weight: .bold)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
            shadow.shadowBlurRadius = 3.0
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(cgColor: item.color.cgColor) ?? .white,
                .shadow: shadow
            ]
            (item.text as NSString).draw(at: NSPoint(x: origin.x + 8, y: origin.y + 5), withAttributes: attrs)

        case .stepNumber:
            let r = item.rect.offsetBy(dx: ox, dy: oy)
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: r)
            let label = "\(item.stepNumber)"
            let font = NSFont.systemFont(ofSize: max(11, r.height * 0.52), weight: .bold)
            let attributed = NSAttributedString(
                string: label,
                attributes: [.font: font, .foregroundColor: NSColor.white]
            )
            let sz = attributed.size()
            attributed.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))

        case .mosaic, .blur:
            let r = item.rect.offsetBy(dx: ox, dy: oy)
            guard r.width >= 2, r.height >= 2 else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if cachedDraftFilterImage == nil || (now - lastLiveFilterRenderTime >= 0.04) {
                lastLiveFilterRenderTime = now
                let baseItems = document.items.filter { $0.id != item.id }
                cachedDraftFilterImage = AnnotationRenderer.render(
                    baseImage: capture.image,
                    cropRectLocal: selectionRect,
                    screenSize: capture.screen.frame.size,
                    backingScale: capture.backingScaleFactor,
                    annotations: baseItems + [item]
                )
            }
            if let liveImg = cachedDraftFilterImage {
                ctx.interpolationQuality = .high
                ctx.draw(liveImg, in: selectionRect)
            } else {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.24).cgColor)
                ctx.fill(r)
            }
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(r)

        case .select:
            break
        }
    }

    private func drawArrowPreview(
        from start: CGPoint,
        to end: CGPoint,
        color: CGColor,
        lineWidth: CGFloat,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(12.0, lineWidth * 3.8)
        let headAngle: CGFloat = .pi / 6.5

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let rightWing = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )

        ctx.setFillColor(color)
        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
    }

    // MARK: - Boundary Engine & Mode Helpers

    private func updateHover(at localPoint: CGPoint) {
        let hierarchy = boundaryEngine.updateHover(localPoint: localPoint) { [weak self] refined in
            guard let self else { return }
            guard case .hovering = self.mode, !self.isSelectionLockedElsewhere, !self.isFullScreenHoverOverride else {
                return
            }
            self.hoveredHierarchy = refined
            if let candidate = refined.activeCandidate {
                self.hoveredRectLocal = CoordinateMapper.clampRect(candidate.rectLocal, to: self.bounds)
            }
            self.needsDisplay = true
        }

        hoveredHierarchy = hierarchy
        if isFullScreenHoverOverride {
            hoveredRectLocal = bounds
        } else if let candidate = hierarchy.activeCandidate {
            hoveredRectLocal = CoordinateMapper.clampRect(candidate.rectLocal, to: bounds)
        } else {
            hoveredRectLocal = bounds
        }

        syncHoverMagnifierVisibility(at: localPoint)
        needsDisplay = true
    }

    private func stepBoundaryLevel(delta: Int) {
        isFullScreenHoverOverride = false
        guard let candidate = boundaryEngine.stepLevel(delta: delta) else { return }
        hoveredHierarchy = boundaryEngine.currentHierarchy
        hoveredRectLocal = CoordinateMapper.clampRect(candidate.rectLocal, to: bounds)
        if let label = hoveredHierarchy?.levelDisplayText {
            flashTransientStatus(label, durationMs: 1400)
        }
        needsDisplay = true
    }

    private func syncHoverMagnifierVisibility(at localPoint: CGPoint) {
        if showMagnifierOnHover || isOptionHeld {
            showPrecisionMagnifier(at: localPoint)
        } else {
            magnifierView.isHidden = true
        }
    }

    private func showPrecisionMagnifier(at localPoint: CGPoint) {
        magnifierView.isHidden = false
        var avoid: [CGRect] = []
        if let rect = currentHighlightRect(), rect.width >= 1, rect.height >= 1 {
            let pxWidth = max(Int((rect.width * capture.backingScaleFactor).rounded()), 1)
            let pxHeight = max(Int((rect.height * capture.backingScaleFactor).rounded()), 1)
            let badgeRect = CompactPillBadge.layoutRect(
                primary: "\(pxWidth) × \(pxHeight)",
                secondary: transientStatusBadge,
                around: rect,
                in: bounds
            )
            avoid.append(badgeRect)
        } else if !lastDimensionBadgeRect.isEmpty {
            avoid.append(lastDimensionBadgeRect)
        }
        magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds, avoidRects: avoid)
    }

    private func flashTransientStatus(_ text: String, durationMs: Int) {
        transientStatusClearTask?.cancel()
        transientStatusBadge = text
        needsDisplay = true
        transientStatusClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(durationMs))
            guard !Task.isCancelled else { return }
            self?.transientStatusBadge = nil
            self?.needsDisplay = true
        }
    }

    private func lockSelection(_ rect: CGRect) {
        selectionRect = rect
        mode = .selected
        hoveredHierarchy = nil
        hoveredRectLocal = nil
        isFullScreenHoverOverride = false
        activeSnapGuides = []
        magnifierView.isHidden = true
        invalidateRenderCache()
        syncToolbarState()
        showAndPositionToolbar(animated: true)
        delegate?.overlayViewDidLockSelection(self)
        needsDisplay = true
    }

    private func resetToHoverMode() {
        cancelActiveTextField()
        _ = toolbarView.dismissTransientPopovers()
        mode = .hovering
        selectionRect = .zero
        previousNonFullSelectionRect = nil
        document = AnnotationDocument()
        activeTool = .select
        selectedAnnotationID = nil
        draftAnnotation = nil
        hoveredHandle = nil
        activeSnapGuides = []
        boundaryEngine.resetMagneticStickyState()
        cachedSelectionImage = nil
        cachedSelectionItems = []
        cachedDraftFilterImage = nil
        toolbarView.isHidden = true
        magnifierView.isHidden = true
        delegate?.overlayViewDidClearSelection(self)

        let localMouse = currentMouseLocal ?? {
            let pt = NSEvent.mouseLocation
            return CGPoint(x: pt.x - capture.screen.frame.origin.x, y: pt.y - capture.screen.frame.origin.y)
        }()
        if bounds.contains(localMouse) {
            updateHover(at: localMouse)
        }
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    private func showAndPositionToolbar(animated: Bool) {
        toolbarView.position(around: selectionRect, in: bounds)
        if animated {
            toolbarView.revealAnimated()
        } else {
            toolbarView.isHidden = false
            toolbarView.alphaValue = 1
        }
    }

    private func syncToolbarState() {
        toolbarView.updateState(
            tool: activeTool,
            color: activeColor,
            lineWidth: activeLineWidth,
            canUndo: document.canUndo,
            canRedo: document.canRedo
        )
    }

    private func syncModifiers(from event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        isOptionHeld = flags.contains(.option)
        isShiftHeld = flags.contains(.shift)
        isCommandHeld = flags.contains(.command)
    }

    private func invalidateRenderCache(excludingAnnotationID: UUID? = nil) {
        cachedSelectionImage = nil
        if let excludedID = excludingAnnotationID, isSelectionActive() {
            let filtered = document.items.filter { $0.id != excludedID }
            cachedSelectionRect = selectionRect
            cachedSelectionItems = filtered
            if !filtered.isEmpty {
                cachedSelectionImage = AnnotationRenderer.render(
                    baseImage: capture.image,
                    cropRectLocal: selectionRect,
                    screenSize: capture.screen.frame.size,
                    backingScale: capture.backingScaleFactor,
                    annotations: filtered
                )
            }
        }
    }

    private func ensureRenderedSelectionImage() {
        guard isSelectionActive(), selectionRect.width >= 1, selectionRect.height >= 1 else {
            cachedSelectionImage = nil
            return
        }
        if case .movingAnnotation = mode {
            return
        }
        if document.items.isEmpty {
            cachedSelectionImage = nil
            cachedSelectionItems = []
            cachedSelectionRect = selectionRect
            return
        }
        let renderItems = effectiveItemsForRender()
        if cachedSelectionImage != nil,
           cachedSelectionRect == selectionRect,
           cachedSelectionItems == renderItems
        {
            return
        }
        cachedSelectionRect = selectionRect
        cachedSelectionItems = renderItems
        cachedSelectionImage = AnnotationRenderer.render(
            baseImage: capture.image,
            cropRectLocal: selectionRect,
            screenSize: capture.screen.frame.size,
            backingScale: capture.backingScaleFactor,
            annotations: renderItems
        )
    }

    private func effectiveItemsForRender() -> [AnnotationItem] {
        if case .resizingSelection(_, _, let initialRect) = mode {
            let dx = initialRect.origin.x - selectionRect.origin.x
            let dy = initialRect.origin.y - selectionRect.origin.y
            if abs(dx) > 0.01 || abs(dy) > 0.01 {
                return document.items.map { $0.translated(dx: dx, dy: dy) }
            }
        }
        return document.items
    }

    private func isSelectionActive() -> Bool {
        switch mode {
        case .selected, .movingSelection, .resizingSelection, .drawingAnnotation, .movingAnnotation:
            return selectionRect.width >= 1 && selectionRect.height >= 1
        case .hovering, .draggingNewSelection:
            return false
        }
    }

    private func hasActiveSelectionOrHover() -> Bool {
        if isSelectionActive() { return true }
        if case .hovering = mode, let hovered = hoveredRectLocal, hovered.width >= 4, hovered.height >= 4 {
            return true
        }
        return false
    }

    private func effectiveSelectionRect() -> CGRect {
        if isSelectionActive() {
            return selectionRect
        }
        if let hovered = hoveredRectLocal, hovered.width >= 4, hovered.height >= 4 {
            return hovered
        }
        return bounds
    }

    private func currentHighlightRect() -> CGRect? {
        if isSelectionLockedElsewhere { return nil }
        switch mode {
        case .hovering:
            return hoveredRectLocal
        case .draggingNewSelection, .selected, .movingSelection, .resizingSelection, .drawingAnnotation, .movingAnnotation:
            return selectionRect
        }
    }

    private func viewToSelectionPoint(_ viewPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: viewPoint.x - selectionRect.origin.x,
            y: viewPoint.y - selectionRect.origin.y
        )
    }

    private func updateDraftAnnotation(start: CGPoint, current: CGPoint) {
        guard let existing = draftAnnotation else { return }
        switch existing.tool {
        case .rect, .ellipse:
            let r = isShiftHeld
                ? squareConstrainedRect(anchor: start, current: current)
                : normalizedRect(from: start, to: current)
            draftAnnotation = AnnotationItem(
                id: existing.id,
                tool: existing.tool,
                rect: r,
                startPoint: start,
                endPoint: CGPoint(x: r.maxX, y: r.maxY),
                points: [],
                color: existing.color,
                lineWidth: existing.lineWidth,
                text: "",
                stepNumber: 0,
                mosaicScale: existing.mosaicScale
            )

        case .mosaic, .blur:
            let r = normalizedRect(from: start, to: current)
            draftAnnotation = AnnotationItem(
                id: existing.id,
                tool: existing.tool,
                rect: r,
                startPoint: start,
                endPoint: current,
                points: [],
                color: existing.color,
                lineWidth: existing.lineWidth,
                text: "",
                stepNumber: 0,
                mosaicScale: existing.mosaicScale
            )

        case .arrow:
            let constrainedEnd = isShiftHeld ? snap45DegreeEndpoint(from: start, to: current) : current
            let r = normalizedRect(from: start, to: constrainedEnd)
            draftAnnotation = AnnotationItem(
                id: existing.id,
                tool: .arrow,
                rect: r,
                startPoint: start,
                endPoint: constrainedEnd,
                points: [],
                color: existing.color,
                lineWidth: existing.lineWidth,
                text: "",
                stepNumber: 0,
                mosaicScale: existing.mosaicScale
            )

        case .pen:
            var pts = existing.points
            if let last = pts.last {
                if hypot(current.x - last.x, current.y - last.y) >= 1.5 {
                    pts.append(current)
                }
            } else {
                pts.append(current)
            }
            let box = boundingBox(of: pts)
            draftAnnotation = AnnotationItem(
                id: existing.id,
                tool: .pen,
                rect: box,
                startPoint: pts.first ?? start,
                endPoint: pts.last ?? current,
                points: pts,
                color: existing.color,
                lineWidth: existing.lineWidth,
                text: "",
                stepNumber: 0,
                mosaicScale: existing.mosaicScale
            )

        default:
            break
        }
    }

    private func squareConstrainedRect(anchor: CGPoint, current: CGPoint) -> CGRect {
        let dx = current.x - anchor.x
        let dy = current.y - anchor.y
        let side = max(abs(dx), abs(dy))
        let endX = anchor.x + (dx >= 0 ? side : -side)
        let endY = anchor.y + (dy >= 0 ? side : -side)
        return normalizedRect(from: anchor, to: CGPoint(x: endX, y: endY))
    }

    private func snap45DegreeEndpoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let dist = hypot(dx, dy)
        guard dist > 1 else { return end }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4.0
        let snappedAngle = (angle / step).rounded() * step
        return CGPoint(
            x: start.x + cos(snappedAngle) * dist,
            y: start.y + sin(snappedAngle) * dist
        )
    }

    private func aspectConstrainedResize(initialRect: CGRect, candidate: CGRect, handle: ResizeHandle) -> CGRect {
        let aspect = max(initialRect.width, 1) / max(initialRect.height, 1)
        let targetW = max(candidate.width, candidate.height * aspect)
        let targetH = targetW / aspect
        var result = candidate
        switch handle {
        case .topLeft:
            result.origin.x = initialRect.maxX - targetW
            result.origin.y = initialRect.minY
        case .topRight:
            result.origin.x = initialRect.minX
            result.origin.y = initialRect.minY
        case .bottomLeft:
            result.origin.x = initialRect.maxX - targetW
            result.origin.y = initialRect.maxY - targetH
        case .bottomRight:
            result.origin.x = initialRect.minX
            result.origin.y = initialRect.maxY - targetH
        default:
            return candidate
        }
        result.size = CGSize(width: targetW, height: targetH)
        return result
    }

    private func isValidAnnotation(_ item: AnnotationItem) -> Bool {
        switch item.tool {
        case .rect, .ellipse, .mosaic, .blur:
            return item.rect.width >= 3 && item.rect.height >= 3
        case .arrow:
            return hypot(item.endPoint.x - item.startPoint.x, item.endPoint.y - item.startPoint.y) >= 6
        case .pen:
            return item.points.count >= 2
        case .text:
            return !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .stepNumber:
            return true
        case .select:
            return false
        }
    }

    private func selectionBoundingBox(for item: AnnotationItem) -> CGRect {
        switch item.tool {
        case .pen:
            return boundingBox(of: item.points)
        case .arrow:
            return normalizedRect(from: item.startPoint, to: item.endPoint)
        default:
            return item.rect
        }
    }

    private func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
    }

    private func normalizedRect(from p1: CGPoint, to p2: CGPoint) -> CGRect {
        CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private func clampPoint(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, rect.minX), rect.maxX),
            y: min(max(point.y, rect.minY), rect.maxY)
        )
    }

    private func handleCenter(_ handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        }
    }

    private func hitTestResizeHandle(at point: CGPoint) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let center = handleCenter(handle, in: selectionRect)
            if hypot(point.x - center.x, point.y - center.y) <= handleHitRadius {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(from initial: CGRect, handle: ResizeHandle, deltaX: CGFloat, deltaY: CGFloat) -> CGRect {
        let minDim: CGFloat = 12
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .topLeft:
            minX = min(initial.minX + deltaX, maxX - minDim)
            maxY = max(initial.maxY + deltaY, minY + minDim)
        case .top:
            maxY = max(initial.maxY + deltaY, minY + minDim)
        case .topRight:
            maxX = max(initial.maxX + deltaX, minX + minDim)
            maxY = max(initial.maxY + deltaY, minY + minDim)
        case .left:
            minX = min(initial.minX + deltaX, maxX - minDim)
        case .right:
            maxX = max(initial.maxX + deltaX, minX + minDim)
        case .bottomLeft:
            minX = min(initial.minX + deltaX, maxX - minDim)
            minY = min(initial.minY + deltaY, maxY - minDim)
        case .bottom:
            minY = min(initial.minY + deltaY, maxY - minDim)
        case .bottomRight:
            maxX = max(initial.maxX + deltaX, minX + minDim)
            minY = min(initial.minY + deltaY, maxY - minDim)
        }

        return CGRect(x: minX, y: minY, width: max(maxX - minX, minDim), height: max(maxY - minY, minDim))
    }

    private func updateCursorForSelectedMode(at localPoint: CGPoint) {
        if toolbarView.containsInteractivePoint(localPoint) {
            NSCursor.arrow.set()
            return
        }
        if let handle = hitTestResizeHandle(at: localPoint) {
            switch handle {
            case .left, .right:
                NSCursor.resizeLeftRight.set()
            case .top, .bottom:
                NSCursor.resizeUpDown.set()
            default:
                NSCursor.crosshair.set()
            }
            return
        }
        guard selectionRect.contains(localPoint) else {
            NSCursor.arrow.set()
            return
        }
        let effectiveTool: AnnotationTool = isCommandHeld ? .select : activeTool
        switch effectiveTool {
        case .select:
            let selPoint = viewToSelectionPoint(localPoint)
            if document.hitTest(point: selPoint, tolerance: 8.0) != nil {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.openHand.set()
            }
        case .text:
            NSCursor.iBeam.set()
        default:
            NSCursor.crosshair.set()
        }
    }

    private func textFontSize(for lineWidth: CGFloat) -> CGFloat {
        max(14.0, lineWidth * 4.0 + 6.0)
    }

    private func defaultMosaicScale() -> CGFloat {
        if activeLineWidth <= 2.5 { return 10.0 }
        if activeLineWidth <= 5.0 { return 16.0 }
        return 24.0
    }
}
