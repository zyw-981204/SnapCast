import AppKit
import CoreGraphics
import SnapCastCore

/// Actions triggered by `ScreenshotOverlayView` and handled by `ScreenshotSessionCoordinator`.
@MainActor
public protocol ScreenshotOverlayViewDelegate: AnyObject {
    func overlayViewDidActivateHover(_ view: ScreenshotOverlayView)
    func overlayViewDidLockSelection(_ view: ScreenshotOverlayView)
    func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String)
    func overlayView(_ view: ScreenshotOverlayView, didRequestCopy selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSave selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestPin selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestOCR selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect)
    func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView)
}

/// Interactive full-screen canvas for Feishu-style screenshot capture, window auto-snapping,
/// freeform selection, 8-handle resizing, pixel magnifier loupe, vector annotations,
/// inline text editing, mosaic/blur, and keyboard shortcuts.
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
    }

    public let capture: FrozenDisplayCapture
    public weak var delegate: ScreenshotOverlayViewDelegate?

    private let windows: [WindowInfo]
    private var mode: InteractionMode = .hovering
    private var isSelectionLockedElsewhere: Bool = false

    private var hoveredWindow: WindowInfo?
    private var hoveredRectLocal: CGRect?
    private var selectionRect: CGRect = .zero
    private var currentMouseLocal: CGPoint?

    // Annotation state
    private var document = AnnotationDocument()
    private var activeTool: AnnotationTool = .select
    private var activeColor: RGBAColor = RGBAColor.palette.first ?? RGBAColor(r: 0.96, g: 0.26, b: 0.21)
    private var activeLineWidth: CGFloat = 4.0
    private var selectedAnnotationID: UUID?
    private var draftAnnotation: AnnotationItem?
    private var cachedDraftFilterImage: CGImage?
    private var lastLiveFilterRenderTime: CFAbsoluteTime = 0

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

    private let feishuBlue = NSColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1.0)
    private let handleSize: CGFloat = 8.0
    private let handleHitRadius: CGFloat = 10.0

    public init(capture: FrozenDisplayCapture, windows: [WindowInfo]) {
        self.capture = capture
        self.windows = windows
        let viewBounds = CGRect(origin: .zero, size: capture.screen.frame.size)
        self.magnifierView = MagnifierView(
            sourceImage: capture.image,
            screenSize: capture.screen.frame.size,
            backingScale: capture.backingScaleFactor
        )
        self.toolbarView = ScreenshotToolbarView(frame: .zero)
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
    public override var isOpaque: Bool { true }

    // MARK: - Multi-display coordination

    /// Clears hover highlight & magnifier when cursor moves onto another display.
    public func clearHoverState() {
        if case .hovering = mode {
            hoveredWindow = nil
            hoveredRectLocal = nil
            magnifierView.isHidden = true
            needsDisplay = true
        }
    }

    /// Marks whether another display currently owns the locked selection.
    public func setPassiveLockedElsewhere(_ passive: Bool) {
        isSelectionLockedElsewhere = passive
        if passive {
            hoveredWindow = nil
            hoveredRectLocal = nil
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
        updateHover(at: localPoint)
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

    // MARK: - Mouse Events

    public override func mouseMoved(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint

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
            updateCursorForSelectedMode(at: localPoint)

        default:
            break
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if case .hovering = mode {
            hoveredWindow = nil
            hoveredRectLocal = nil
            magnifierView.isHidden = true
            needsDisplay = true
        }
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint

        // Ignore clicks on the floating toolbar (handled directly by toolbar subviews).
        if !toolbarView.isHidden && toolbarView.frame.contains(localPoint) {
            return
        }

        // If an inline text field is active and user clicked outside it, commit it first.
        if let textField = activeTextField {
            if !textField.frame.contains(localPoint) {
                commitActiveTextFieldIfNeeded()
                window?.makeFirstResponder(self)
                // If still in text mode and clicked inside selection, immediately open a new text input.
                if activeTool == .text, selectionRect.contains(localPoint) {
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
            magnifierView.isHidden = false
            magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds)
            needsDisplay = true

        case .selected:
            // 1. Check 8 resize handles first (available regardless of active annotation tool).
            if let handle = hitTestResizeHandle(at: localPoint) {
                selectedAnnotationID = nil
                mode = .resizingSelection(handle: handle, startMouse: localPoint, initialRect: selectionRect)
                magnifierView.isHidden = false
                magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds)
                toolbarView.isHidden = true
                needsDisplay = true
                return
            }

            guard selectionRect.contains(localPoint) else {
                // Clicking outside selection deselects any selected annotation.
                if selectedAnnotationID != nil {
                    selectedAnnotationID = nil
                    needsDisplay = true
                }
                return
            }

            let selPoint = viewToSelectionPoint(localPoint)

            // 2. Double-click inside selection in `.select` mode copies & finishes!
            if event.clickCount == 2 && activeTool == .select {
                triggerCopyAndFinish()
                return
            }

            // 3. Tool-specific interaction inside selection.
            switch activeTool {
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

        switch mode {
        case .draggingNewSelection(let anchor):
            let rect = normalizedRect(from: anchor, to: localPoint)
            selectionRect = CoordinateMapper.clampRect(rect, to: bounds)
            magnifierView.isHidden = false
            magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds)
            needsDisplay = true

        case .movingSelection(let startMouse, let initialRect):
            let dx = localPoint.x - startMouse.x
            let dy = localPoint.y - startMouse.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = min(max(moved.origin.x, bounds.minX), bounds.maxX - moved.width)
            moved.origin.y = min(max(moved.origin.y, bounds.minY), bounds.maxY - moved.height)
            selectionRect = moved
            invalidateRenderCache()
            needsDisplay = true

        case .resizingSelection(let handle, let startMouse, let initialRect):
            let updated = resizedRect(from: initialRect, handle: handle, deltaX: localPoint.x - startMouse.x, deltaY: localPoint.y - startMouse.y)
            selectionRect = CoordinateMapper.clampRect(updated, to: bounds)
            magnifierView.isHidden = false
            magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds)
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

        switch mode {
        case .draggingNewSelection(let anchor):
            let draggedRect = normalizedRect(from: anchor, to: localPoint)
            if draggedRect.width >= 6 && draggedRect.height >= 6 {
                lockSelection(CoordinateMapper.clampRect(draggedRect, to: bounds))
            } else if let snapped = hoveredRectLocal, snapped.width >= 6, snapped.height >= 6 {
                lockSelection(CoordinateMapper.clampRect(snapped, to: bounds))
            } else {
                // Fall back to full screen selection on single click over empty desktop.
                lockSelection(bounds)
            }

        case .movingSelection:
            mode = .selected
            invalidateRenderCache()
            showAndPositionToolbar()
            NSCursor.openHand.set()
            needsDisplay = true

        case .resizingSelection(_, _, let initialRect):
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
            showAndPositionToolbar()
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
        // When inline NSTextField is focused, let it handle key events directly.
        if activeTextField != nil {
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Esc -> cancel
        if keyCode == 53 {
            delegate?.overlayViewDidRequestCancel(self)
            return
        }

        // Return / Numpad Enter -> Copy & Finish
        if keyCode == 36 || keyCode == 76 {
            if hasActiveSelectionOrHover() {
                triggerCopyAndFinish()
            }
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

        // Single-key shortcuts (no Command/Control/Option modifiers)
        let hasModifier = !flags.intersection([.command, .control, .option]).isEmpty
        if !hasModifier {
            switch chars {
            case "c":
                copyHexUnderCursor()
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
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Inline Text Editing

    private func beginInlineTextInput(atViewPoint viewPoint: CGPoint) {
        commitActiveTextFieldIfNeeded()

        let fontSize = textFontSize(for: activeLineWidth)
        let fieldHeight = (fontSize * 1.55 + 10).rounded()
        let availableWidth = max(80, selectionRect.maxX - viewPoint.x - 6)
        let initialWidth = min(180, availableWidth)
        let fieldX = min(max(viewPoint.x, selectionRect.minX + 4), max(selectionRect.minX + 4, selectionRect.maxX - initialWidth - 4))
        let fieldY = min(max(viewPoint.y - fieldHeight / 2, selectionRect.minY + 4), max(selectionRect.minY + 4, selectionRect.maxY - fieldHeight - 4))

        let field = NSTextField(frame: CGRect(x: fieldX, y: fieldY, width: initialWidth, height: fieldHeight))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = true
        field.backgroundColor = activeColor.relativeLuminance < 0.35
            ? NSColor.white.withAlphaComponent(0.88)
            : NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.78)
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        field.textColor = NSColor(cgColor: activeColor.cgColor) ?? .systemRed
        let placeholderColor: NSColor = activeColor.relativeLuminance < 0.35
            ? NSColor.black.withAlphaComponent(0.45)
            : NSColor.white.withAlphaComponent(0.55)
        field.placeholderAttributedString = NSAttributedString(
            string: "输入文字 (Enter 确认)",
            attributes: [
                .font: NSFont.systemFont(ofSize: max(12, fontSize - 3), weight: .regular),
                .foregroundColor: placeholderColor
            ]
        )
        field.wantsLayer = true
        field.layer?.cornerRadius = 4
        field.layer?.borderWidth = 1.2
        field.layer?.borderColor = feishuBlue.cgColor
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
        let font = field.font ?? NSFont.systemFont(ofSize: textFontSize(for: activeLineWidth), weight: .semibold)
        let measured = (field.stringValue as NSString).size(withAttributes: [.font: font])
        let maxAllowedWidth = max(100, selectionRect.maxX - field.frame.minX - 6)
        let targetWidth = min(max(140, measured.width + 24), maxAllowedWidth)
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
            if tool != .select {
                selectedAnnotationID = nil
            }
            syncToolbarState()
            toolbarView.position(around: selectionRect, in: bounds)
            if let mouse = currentMouseLocal {
                updateCursorForSelectedMode(at: mouse)
            }
            needsDisplay = true

        case .selectColor(let color):
            activeColor = color
            if let field = activeTextField {
                field.textColor = NSColor(cgColor: color.cgColor) ?? .systemRed
                field.backgroundColor = color.relativeLuminance < 0.35
                    ? NSColor.white.withAlphaComponent(0.88)
                    : NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.78)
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
            commitActiveTextFieldIfNeeded()
            let rect = effectiveSelectionRect()
            guard rect.width >= 4, rect.height >= 4 else { return }
            delegate?.overlayView(self, didRequestSwitchToRecord: rect)

        case .save:
            triggerSave()

        case .cancel:
            cancelActiveTextField()
            delegate?.overlayViewDidRequestCancel(self)

        case .finishCopy:
            triggerCopyAndFinish()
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

    private func copyHexUnderCursor() {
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
        let hex = color.hexString
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hex, forType: .string)
        magnifierView.flashCopiedFeedback(hex)
        delegate?.overlayView(self, didCopyColorHex: hex)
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

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. Frozen Retina screenshot fills the display.
        ctx.interpolationQuality = .none
        ctx.draw(capture.image, in: bounds)

        let activeRect = currentHighlightRect()

        // 2. Dark scrim outside selection (or full screen if passive/no highlight).
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.46).cgColor)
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

            // If dragging an existing annotation in `.select` mode, draw its live translated preview.
            if case .movingAnnotation(let id, _, let offset) = mode,
               let item = document.items.first(where: { $0.id == id })
            {
                let previewItem = offsetAnnotationItem(item, by: offset)
                drawLiveAnnotationPreview(previewItem, in: ctx, selectionOrigin: rect.origin, clipRect: rect)
            }

            // If drawing a new draft annotation, draw its live preview smoothly.
            if let draft = draftAnnotation {
                drawLiveAnnotationPreview(draft, in: ctx, selectionOrigin: rect.origin, clipRect: rect)
            }

            // Highlight currently selected annotation in `.select` mode so user knows what Delete/drag affects.
            if activeTool == .select,
               let selectedID = selectedAnnotationID,
               let selectedItem = document.items.first(where: { $0.id == selectedID })
            {
                var visualItem = selectedItem
                if case .movingAnnotation(let movingID, _, let offset) = mode, movingID == selectedID {
                    visualItem = offsetAnnotationItem(selectedItem, by: offset)
                }
                let itemBox = selectionBoundingBox(for: visualItem).offsetBy(dx: rect.origin.x, dy: rect.origin.y).insetBy(dx: -4, dy: -4)
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.setStrokeColor(feishuBlue.cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(itemBox)
                ctx.restoreGState()
            }
        }

        // 4. Crisp glowing Feishu-blue selection border.
        ctx.saveGState()
        ctx.setShadow(
            offset: .zero,
            blur: 5,
            color: feishuBlue.withAlphaComponent(0.55).cgColor
        )
        ctx.setStrokeColor(feishuBlue.cgColor)
        ctx.setLineWidth(1.8)
        ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(rect.insetBy(dx: 0.75, dy: 0.75))

        // 5. 8 resize handles once selection is locked.
        if case .selected = mode {
            drawResizeHandles(in: ctx, for: rect)
        } else if case .resizingSelection = mode {
            drawResizeHandles(in: ctx, for: rect)
        }

        // 6. Crisp pixel dimension badge (`W × H` + snapped window name when hovering).
        drawDimensionBadge(in: ctx, for: rect)
    }

    private func drawResizeHandles(in ctx: CGContext, for rect: CGRect) {
        for handle in ResizeHandle.allCases {
            let center = handleCenter(handle, in: rect)
            let handleRect = CGRect(
                x: center.x - handleSize / 2,
                y: center.y - handleSize / 2,
                width: handleSize,
                height: handleSize
            )
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(feishuBlue.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handleRect)
        }
    }

    private func drawDimensionBadge(in ctx: CGContext, for rect: CGRect) {
        let pxWidth = max(Int((rect.width * capture.backingScaleFactor).rounded()), 1)
        let pxHeight = max(Int((rect.height * capture.backingScaleFactor).rounded()), 1)

        var text = "\(pxWidth) × \(pxHeight)"
        if case .hovering = mode, let win = hoveredWindow {
            let label = win.title.isEmpty ? win.ownerName : "\(win.ownerName) · \(win.title)"
            if !label.isEmpty {
                let truncated = label.count > 26 ? String(label.prefix(26)) + "…" : label
                text += "  \(truncated)"
            }
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.96)
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let textSize = attributed.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let badgeSize = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)

        var badgeX = rect.minX
        var badgeY = rect.maxY + 6
        if badgeY + badgeSize.height > bounds.maxY - 6 {
            badgeY = max(bounds.minY + 6, rect.maxY - badgeSize.height - 6)
            badgeX = rect.minX + 6
        }
        badgeX = min(max(badgeX, bounds.minX + 6), bounds.maxX - badgeSize.width - 6)

        let badgeRect = CGRect(x: badgeX.rounded(), y: badgeY.rounded(), width: badgeSize.width.rounded(), height: badgeSize.height.rounded())
        let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 0.86).cgColor)
        ctx.addPath(badgePath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(badgePath)
        ctx.strokePath()
        ctx.restoreGState()

        attributed.draw(at: NSPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY))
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
            let origin = CGPoint(x: item.rect.origin.x + ox, y: item.rect.origin.y + oy)
            let font = NSFont.systemFont(ofSize: item.textFontSize, weight: .bold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(cgColor: item.color.cgColor) ?? .white
            ]
            let box = item.rect.offsetBy(dx: ox, dy: oy)
            let bgPath = CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil)
            let bgColor = item.color.relativeLuminance < 0.35
                ? NSColor.white.withAlphaComponent(0.88).cgColor
                : NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 0.76).cgColor
            ctx.setFillColor(bgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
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
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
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

    // MARK: - Helpers

    private func updateHover(at localPoint: CGPoint) {
        let appKitPoint = CGPoint(
            x: capture.screen.frame.origin.x + localPoint.x,
            y: capture.screen.frame.origin.y + localPoint.y
        )
        let snapped = CoordinateMapper.snapWindow(
            at: appKitPoint,
            windows: windows,
            screenFrame: capture.screen.frame
        )
        hoveredWindow = snapped
        if let win = snapped {
            let localRect = CoordinateMapper.appKitRectToScreenLocal(win.appKitFrame, screenFrame: capture.screen.frame)
            hoveredRectLocal = CoordinateMapper.clampRect(localRect, to: bounds)
        } else {
            hoveredRectLocal = bounds
        }
        magnifierView.isHidden = false
        magnifierView.update(cursorLocalPoint: localPoint, containerBounds: bounds)
        needsDisplay = true
    }

    private func lockSelection(_ rect: CGRect) {
        selectionRect = rect
        mode = .selected
        hoveredWindow = nil
        hoveredRectLocal = nil
        magnifierView.isHidden = true
        invalidateRenderCache()
        syncToolbarState()
        showAndPositionToolbar()
        delegate?.overlayViewDidLockSelection(self)
        needsDisplay = true
    }

    private func showAndPositionToolbar() {
        toolbarView.isHidden = false
        toolbarView.position(around: selectionRect, in: bounds)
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
        // When dragging an annotation, keep the pre-filtered cache so the moving item isn't drawn twice.
        if case .movingAnnotation = mode {
            return
        }
        if document.items.isEmpty {
            cachedSelectionImage = nil
            cachedSelectionItems = []
            cachedSelectionRect = selectionRect
            return
        }
        if cachedSelectionImage != nil,
           cachedSelectionRect == selectionRect,
           cachedSelectionItems == effectiveItemsForRender()
        {
            return
        }
        let renderItems = effectiveItemsForRender()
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
        case .rect, .ellipse, .mosaic, .blur:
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
            let r = normalizedRect(from: start, to: current)
            draftAnnotation = AnnotationItem(
                id: existing.id,
                tool: .arrow,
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

    private func offsetAnnotationItem(_ item: AnnotationItem, by delta: CGSize) -> AnnotationItem {
        item.translated(dx: delta.width, dy: delta.height)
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
        if !toolbarView.isHidden && toolbarView.frame.contains(localPoint) {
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
        switch activeTool {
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
