import AppKit
import CoreGraphics
import CoreText
import ImageIO
import SnapCastCore
import UniformTypeIdentifiers
#if canImport(VisionKit)
@preconcurrency import VisionKit
#endif

/// Borderless floating panel for Pin-to-Screen images that supports keyboard shortcuts
/// (`Esc`, `T`, `G`, `E`, arrow nudge, `⌘C`, `⌘S`, `⌘W`).
@MainActor
private final class PinFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }
}

/// Compact `22×20pt` icon button (`NSControl`) inside the hover-only Pin micro-toolbar.
@MainActor
private final class PinMicroButton: NSControl {
    private let symbolName: String
    private let hoverAccent: NSColor?
    private let actionHandler: () -> Void
    private var _isEnabled: Bool = true

    override var isEnabled: Bool {
        get { _isEnabled }
        set {
            if _isEnabled != newValue {
                _isEnabled = newValue
                needsDisplay = true
            }
        }
    }

    var isActive: Bool = false {
        didSet {
            if oldValue != isActive { needsDisplay = true }
        }
    }

    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(symbolName: String, tooltip: String, hoverAccent: NSColor? = nil, action: @escaping () -> Void) {
        self.symbolName = symbolName
        self.hoverAccent = hoverAccent
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 20))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { toolTip }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func performClick(_ sender: Any?) { guard isEnabled else { return }; actionHandler() }
    override func mouseDown(with event: NSEvent) { guard isEnabled else { return }; actionHandler() }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isActive {
            let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        } else if isHovered {
            let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ctx.setFillColor(SnapCastPalette.hoverPillFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let iconColor: NSColor
        if isActive {
            iconColor = SnapCastPalette.feishuBlueActiveIcon
        } else if isHovered {
            iconColor = hoverAccent ?? .white
        } else {
            iconColor = SnapCastPalette.iconPrimary
        }

        guard let img = SnapCastPalette.tintedSymbol(symbolName, pointSize: 10.5, weight: .semibold, color: iconColor) else {
            return
        }
        img.draw(in: CGRect(
            x: ((bounds.width - img.size.width) / 2).rounded(),
            y: ((bounds.height - img.size.height) / 2).rounded(),
            width: img.size.width,
            height: img.size.height
        ))
    }
}

/// Clickable icon surface (`NSControl`) rendered INSIDE `GlassCapsuleView` so the eye glyph stays crisp above the vibrancy layer.
@MainActor
private final class UnghostPillIconView: NSControl {
    private let onExitGhost: () -> Void
    private var _isEnabled: Bool = true
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    override var isEnabled: Bool {
        get { _isEnabled }
        set {
            if _isEnabled != newValue {
                _isEnabled = newValue
                needsDisplay = true
            }
        }
    }

    init(frame: NSRect, onExitGhost: @escaping () -> Void) {
        self.onExitGhost = onExitGhost
        super.init(frame: frame)
        wantsLayer = true
        toolTip = "退出幽灵穿透"
        setAccessibilityIdentifier("pin.unghost.button")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { toolTip }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
    }

    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        NSCursor.arrow.set()
        onExitGhost()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        NSCursor.arrow.set()
        onExitGhost()
    }

    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if isHovered {
            let path = CGPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let tint = isHovered ? NSColor.white : SnapCastPalette.feishuBlueActiveIcon
        if let img = SnapCastPalette.tintedSymbol("eye.fill", pointSize: 11, weight: .semibold, color: tint) {
            img.draw(in: CGRect(
                x: ((bounds.width - img.size.width) / 2).rounded(),
                y: ((bounds.height - img.size.height) / 2).rounded(),
                width: img.size.width,
                height: img.size.height
            ))
        }
    }
}

/// Clickable `32×24pt` frosted pill anchored beside a ghosted Pin so the user can always exit click-through in 1 click.
@MainActor
private final class UnghostPillView: NSView {
    private let glass = GlassCapsuleView(cornerRadius: 7)
    private let iconView: UnghostPillIconView

    init(frame: NSRect, onExitGhost: @escaping () -> Void) {
        self.iconView = UnghostPillIconView(frame: CGRect(origin: .zero, size: frame.size), onExitGhost: onExitGhost)
        super.init(frame: frame)
        wantsLayer = true
        toolTip = "退出幽灵穿透"

        glass.frame = bounds
        glass.autoresizingMask = [.width, .height]
        glass.consumesMouseDown = false
        iconView.autoresizingMask = [.width, .height]
        glass.addContentSubview(iconView)
        addSubview(glass)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Universal fallback inline OCR selection overlay backed by `SnapCastCore.VisionOCRService` (`OCRTextBox`).
/// Works identically on Intel (`x86_64`, where `VisionKit.ImageAnalyzer.isSupported == false`)
/// and Apple Silicon whenever VisionKit is unavailable.
@MainActor
private final class PinOCRSelectionOverlay: NSView {
    private var boxes: [OCRTextBox] = []
    private var selectedIDs: Set<UUID> = []
    private var hoveredID: UUID?
    private var dragOrigin: CGPoint?
    private var dragRect: CGRect?
    private var preDragSelection: Set<UUID> = []
    private var trackingAreaRef: NSTrackingArea?

    var shouldIgnoreHitAtPoint: ((CGPoint) -> Bool)?
    var onCopiedText: ((String) -> Void)?
    var onSelectionChanged: ((Int) -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    var onRequestExitTextMode: (() -> Void)?
    var onForwardKeyDown: ((NSEvent) -> Bool)?
    var onFallbackContextMenu: ((NSEvent) -> NSMenu?)?

    var hasActiveSelection: Bool { !selectedIDs.isEmpty }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func updateBoxes(_ newBoxes: [OCRTextBox]) {
        boxes = newBoxes
        selectedIDs.removeAll()
        hoveredID = nil
        dragOrigin = nil
        dragRect = nil
        needsDisplay = true
    }

    func clearSelection() {
        guard !selectedIDs.isEmpty else { return }
        selectedIDs.removeAll()
        onSelectionChanged?(0)
        needsDisplay = true
    }

    func selectAllBoxes() {
        selectedIDs = Set(boxes.map(\.id))
        onSelectionChanged?(selectedIDs.count)
        needsDisplay = true
    }

    @discardableResult
    func copySelectedText() -> Bool {
        let selected = boxes.filter { selectedIDs.contains($0.id) }
        guard !selected.isEmpty else { return false }
        let joined = Self.joinBoxesInReadingOrder(selected)
        guard !joined.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(joined, forType: .string)
        onCopiedText?(joined)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if shouldIgnoreHitAtPoint?(local) == true {
            return nil
        }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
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

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if shouldIgnoreHitAtPoint?(point) == true {
            if hoveredID != nil {
                hoveredID = nil
                needsDisplay = true
            }
            NSCursor.arrow.set()
            return
        }
        let hit = hitTestBox(at: point)?.id
        if hit != hoveredID {
            hoveredID = hit
            needsDisplay = true
        }
        if hit != nil {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredID != nil {
            hoveredID = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        let point = convert(event.locationInWindow, from: nil)
        let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)

        if event.clickCount == 2, let box = hitTestBox(at: point) {
            selectedIDs = [box.id]
            onSelectionChanged?(1)
            needsDisplay = true
            _ = copySelectedText()
            return
        }

        dragOrigin = point
        dragRect = nil
        preDragSelection = additive ? selectedIDs : []

        if let box = hitTestBox(at: point) {
            if additive {
                if selectedIDs.contains(box.id) {
                    selectedIDs.remove(box.id)
                } else {
                    selectedIDs.insert(box.id)
                }
            } else {
                selectedIDs = [box.id]
            }
            onSelectionChanged?(selectedIDs.count)
        } else if !additive {
            selectedIDs.removeAll()
            onSelectionChanged?(0)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let current = convert(event.locationInWindow, from: nil)
        let marquee = CGRect(
            x: min(origin.x, current.x),
            y: min(origin.y, current.y),
            width: abs(current.x - origin.x),
            height: abs(current.y - origin.y)
        )
        guard marquee.width >= 3 || marquee.height >= 3 else { return }
        dragRect = marquee

        var updated = preDragSelection
        for box in boxes {
            if viewRect(for: box).intersects(marquee) {
                updated.insert(box.id)
            }
        }
        if updated != selectedIDs {
            selectedIDs = updated
            onSelectionChanged?(selectedIDs.count)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        if dragRect != nil {
            dragRect = nil
            needsDisplay = true
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.06
        guard abs(rawDelta) > 0.0001 else { return }
        onScrollZoom?(rawDelta)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            if !selectedIDs.isEmpty {
                clearSelection()
            } else {
                onRequestExitTextMode?()
            }
            return
        }
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                if copySelectedText() {
                    return
                }
            case "a":
                selectAllBoxes()
                return
            default:
                break
            }
        }
        if onForwardKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "文字选择")
        if !selectedIDs.isEmpty {
            let copySel = NSMenuItem(title: "复制选中文字", action: #selector(handleCopySelection), keyEquivalent: "c")
            copySel.target = self
            menu.addItem(copySel)
        }
        if !boxes.isEmpty {
            let selAll = NSMenuItem(title: "全选识别文字", action: #selector(handleSelectAll), keyEquivalent: "a")
            selAll.target = self
            menu.addItem(selAll)
        }
        let exitItem = NSMenuItem(title: "退出文字选择", action: #selector(handleExitMode), keyEquivalent: "t")
        exitItem.keyEquivalentModifierMask = []
        exitItem.target = self
        menu.addItem(exitItem)

        if let fallback = onFallbackContextMenu?(event) {
            menu.addItem(.separator())
            for item in fallback.items {
                fallback.removeItem(item)
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func handleCopySelection() { _ = copySelectedText() }
    @objc private func handleSelectAll() { selectAllBoxes() }
    @objc private func handleExitMode() { onRequestExitTextMode?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        for box in boxes {
            let rect = viewRect(for: box).insetBy(dx: -1.5, dy: -1.0)
            let isSelected = selectedIDs.contains(box.id)
            let isHovered = hoveredID == box.id
            let radius = min(3.5, rect.height * 0.25)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

            if isSelected {
                ctx.setFillColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.36).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.25)
                ctx.addPath(path)
                ctx.strokePath()
            } else if isHovered {
                ctx.setFillColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.24).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(SnapCastPalette.feishuBlueActiveIcon.withAlphaComponent(0.80).cgColor)
                ctx.setLineWidth(1.0)
                ctx.addPath(path)
                ctx.strokePath()
            } else {
                ctx.setFillColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.11).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.setStrokeColor(SnapCastPalette.feishuBlueActiveIcon.withAlphaComponent(0.34).cgColor)
                ctx.setLineWidth(0.75)
                ctx.addPath(path)
                ctx.strokePath()
            }
        }

        if let marquee = dragRect {
            let path = CGPath(roundedRect: marquee, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.setFillColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.16).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    private func viewRect(for box: OCRTextBox) -> CGRect {
        // Vision normalized coordinates share bottom-left origin with non-flipped AppKit NSView.
        CGRect(
            x: box.normalizedRect.origin.x * bounds.width,
            y: box.normalizedRect.origin.y * bounds.height,
            width: box.normalizedRect.width * bounds.width,
            height: box.normalizedRect.height * bounds.height
        )
    }

    private func hitTestBox(at point: CGPoint) -> OCRTextBox? {
        // Prefer smaller (more specific word-level) boxes when line & word boxes overlap.
        let hits = boxes.filter { viewRect(for: $0).insetBy(dx: -2, dy: -2).contains(point) }
        return hits.min { lhs, rhs in
            (lhs.normalizedRect.width * lhs.normalizedRect.height) < (rhs.normalizedRect.width * rhs.normalizedRect.height)
        }
    }

    private static func joinBoxesInReadingOrder(_ items: [OCRTextBox]) -> String {
        guard !items.isEmpty else { return "" }
        // Deduplicate if both a full line box and sub-word boxes were captured together.
        let sorted = items.sorted { lhs, rhs in
            let lineTolerance = max(lhs.normalizedRect.height, rhs.normalizedRect.height) * 0.55
            if abs(lhs.normalizedRect.midY - rhs.normalizedRect.midY) > lineTolerance {
                return lhs.normalizedRect.midY > rhs.normalizedRect.midY
            }
            return lhs.normalizedRect.minX < rhs.normalizedRect.minX
        }

        var lines: [[OCRTextBox]] = []
        for box in sorted {
            if var lastLine = lines.last,
               let anchor = lastLine.first,
               abs(box.normalizedRect.midY - anchor.normalizedRect.midY)
                   <= max(box.normalizedRect.height, anchor.normalizedRect.height) * 0.55 {
                lastLine.append(box)
                lines[lines.count - 1] = lastLine
            } else {
                lines.append([box])
            }
        }

        return lines
            .map { line in
                line
                    .sorted { $0.normalizedRect.minX < $1.normalizedRect.minX }
                    .map(\.text)
                    .joined(separator: " ")
            }
            .joined(separator: "\n")
    }
}

#if canImport(VisionKit)
/// Delegate adapter integrating macOS VisionKit `ImageAnalysisOverlayView` cleanly with Pin shortcuts & hover toolbar.
@MainActor
private final class PinVisionKitBridge: NSObject, ImageAnalysisOverlayViewDelegate {
    var shouldIgnorePoint: ((CGPoint) -> Bool)?
    var onShouldLetPinHandleKey: ((NSEvent) -> Bool)?

    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        shouldBeginAt point: CGPoint,
        forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes
    ) -> Bool {
        if shouldIgnorePoint?(point) == true {
            return false
        }
        return true
    }

    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldHandleKeyDownEvent event: NSEvent) -> Bool {
        if onShouldLetPinHandleKey?(event) == true {
            return false
        }
        return true
    }
}
#endif

/// Interactive image surface inside a pinned window supporting drag-anywhere,
/// smooth scroll-wheel zoom (25%–400%), inline text selection (VisionKit on Apple Silicon +
/// `VisionOCRService` universal fallback on Intel), Ghost Click-Through styling, arrow-key pixel nudge,
/// Re-Annotate, opacity cycling, hover-only frosted micro-toolbar, and context menu.
@MainActor
private final class PinImageContentView: NSView {
    let cgImage: CGImage
    private let supportsReannotate: Bool

    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onNudgeDelta: ((CGFloat, CGFloat) -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onOCR: (() -> Void)?
    var onReannotate: (() -> Void)?
    var onToggleTextSelection: (() -> Void)?
    var onToggleGhostMode: (() -> Void)?
    var onResetZoom: (() -> Void)?
    var onCycleOpacity: (() -> Void)?
    var onSelectOpacity: ((CGFloat) -> Void)?
    var onClose: (() -> Void)?
    var currentOpacityProvider: (() -> CGFloat)?
    var isGhostModeProvider: (() -> Bool)?

    private let microToolbar = GlassCapsuleView(cornerRadius: 7)
    private var microToolbarSize: CGSize = .zero
    private var textSelectButton: PinMicroButton?
    private var ghostButton: PinMicroButton?
    private var hoverTrackingArea: NSTrackingArea?

    private var lastMouseScreenLocation: NSPoint?
    private var hudText: String?
    private var hudHideTask: Task<Void, Never>?

    private(set) var isInlineTextModeActive: Bool = false
    private(set) var isGhostVisualActive: Bool = false
    private var fallbackOCROverlay: PinOCRSelectionOverlay?
    private var cachedDetailedOCR: DetailedOCRResult?
    private var inlineTextTask: Task<Void, Never>?

    #if canImport(VisionKit)
    private var visionKitOverlay: ImageAnalysisOverlayView?
    private var visionKitBridge: PinVisionKitBridge?
    private var cachedVisionKitAnalysis: ImageAnalysis?
    #endif

    init(cgImage: CGImage, frame: NSRect, supportsReannotate: Bool) {
        self.cgImage = cgImage
        self.supportsReannotate = supportsReannotate
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.22).cgColor

        setupMicroToolbar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func cancelBackgroundTasks() {
        inlineTextTask?.cancel()
        inlineTextTask = nil
        hudHideTask?.cancel()
        hudHideTask = nil
    }

    func setGhostVisualActive(_ active: Bool) {
        isGhostVisualActive = active
        ghostButton?.isActive = active
        if active {
            microToolbar.alphaValue = 0
            microToolbar.isHidden = true
            setInlineTextMode(false)
        }
        needsDisplay = true
    }

    func toggleInlineTextMode() {
        setInlineTextMode(!isInlineTextModeActive)
    }

    func setInlineTextMode(_ enabled: Bool) {
        inlineTextTask?.cancel()
        inlineTextTask = nil

        isInlineTextModeActive = enabled
        textSelectButton?.isActive = enabled

        if !enabled {
            teardownInlineTextOverlays()
            window?.makeFirstResponder(self)
            return
        }

        #if canImport(VisionKit)
        if ImageAnalyzer.isSupported {
            activateVisionKitInlineText()
            return
        }
        #endif
        activateFallbackOCRInlineText()
    }

    /// Handles `Esc` smartly: clears text selection first, then exits text mode, and only closes Pin when idle.
    func handleEscapeAction() {
        if isInlineTextModeActive {
            #if canImport(VisionKit)
            if let vkOverlay = visionKitOverlay, vkOverlay.hasActiveTextSelection {
                vkOverlay.resetSelection()
                return
            }
            #endif
            if let fallback = fallbackOCROverlay, fallback.hasActiveSelection {
                fallback.clearSelection()
                return
            }
            setInlineTextMode(false)
            showTransientHUD("已退出文字选择")
            return
        }
        onClose?()
    }

    private func setupMicroToolbar() {
        struct MicroSpec {
            let id: String
            let symbol: String
            let tip: String
            let accent: NSColor?
            let action: @MainActor () -> Void
        }

        var specs: [MicroSpec] = [
            MicroSpec(id: "copy", symbol: "doc.on.doc", tip: "复制图片 (⌘C)", accent: SnapCastPalette.feishuBlueActiveIcon) { [weak self] in
                self?.onCopy?()
            },
            MicroSpec(id: "text", symbol: "text.viewfinder", tip: "文字选择 (T)", accent: SnapCastPalette.feishuBlueActiveIcon) { [weak self] in
                self?.onToggleTextSelection?()
            }
        ]
        if supportsReannotate {
            specs.append(
                MicroSpec(id: "edit", symbol: "pencil", tip: "重新标注 (E)", accent: SnapCastPalette.feishuBlueActiveIcon) { [weak self] in
                    self?.onReannotate?()
                }
            )
        }
        specs.append(contentsOf: [
            MicroSpec(id: "ghost", symbol: "eye.slash", tip: "幽灵穿透 (G)", accent: SnapCastPalette.feishuBlueActiveIcon) { [weak self] in
                self?.onToggleGhostMode?()
            },
            MicroSpec(id: "opacity", symbol: "circle.lefthalf.filled", tip: "切换透明度", accent: nil) { [weak self] in
                self?.onCycleOpacity?()
            },
            MicroSpec(id: "close", symbol: "xmark", tip: "关闭贴图 (Esc)", accent: SnapCastPalette.dangerRed) { [weak self] in
                self?.onClose?()
            }
        ])

        var cursorX: CGFloat = 4
        let yOffset: CGFloat = 2
        for spec in specs {
            let btn = PinMicroButton(symbolName: spec.symbol, tooltip: spec.tip, hoverAccent: spec.accent, action: spec.action)
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 22, height: 20)
            microToolbar.addContentSubview(btn)
            if spec.id == "text" {
                textSelectButton = btn
            } else if spec.id == "ghost" {
                ghostButton = btn
            }
            cursorX += 24
        }

        let totalWidth = cursorX + 2
        microToolbarSize = CGSize(width: totalWidth, height: 24)
        microToolbar.alphaValue = 0
        microToolbar.isHidden = true
        addSubview(microToolbar)
        layoutMicroToolbar()
    }

    override func layout() {
        super.layout()
        #if canImport(VisionKit)
        if let vkOverlay = visionKitOverlay {
            vkOverlay.frame = bounds
            vkOverlay.setContentsRectNeedsUpdate()
        }
        #endif
        fallbackOCROverlay?.frame = bounds
        layoutMicroToolbar()
    }

    private func layoutMicroToolbar() {
        let margin: CGFloat = 6
        let canFit = bounds.width >= microToolbarSize.width + margin * 2
            && bounds.height >= microToolbarSize.height + margin * 2
        if !canFit || isGhostVisualActive {
            microToolbar.isHidden = true
            return
        }
        microToolbar.frame = CGRect(
            x: (bounds.width - microToolbarSize.width - margin).rounded(),
            y: (bounds.height - microToolbarSize.height - margin).rounded(),
            width: microToolbarSize.width,
            height: microToolbarSize.height
        )
    }

    private func ensureMicroToolbarOnTop() {
        guard microToolbar.superview === self else { return }
        microToolbar.removeFromSuperviewWithoutNeedingDisplay()
        addSubview(microToolbar, positioned: .above, relativeTo: nil)
        layoutMicroToolbar()
    }

    private func isPointInsideMicroToolbar(_ localPoint: CGPoint) -> Bool {
        !microToolbar.isHidden && microToolbar.frame.contains(localPoint)
    }

    // MARK: - Inline Live Text Engines (Apple Silicon VisionKit + Intel Universal OCR Overlay)

    #if canImport(VisionKit)
    private func activateVisionKitInlineText() {
        if let cached = cachedVisionKitAnalysis {
            mountVisionKitOverlay(with: cached)
            return
        }

        showTransientHUD("识别文字中...")
        let targetImage = cgImage
        inlineTextTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let analyzer = ImageAnalyzer()
                var config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
                config.locales = ["zh-Hans", "zh-Hant", "en-US"]
                let analysis = try await analyzer.analyze(targetImage, orientation: .up, configuration: config)
                guard !Task.isCancelled, self.isInlineTextModeActive else { return }

                if analysis.hasResults(for: .text) || analysis.hasResults(for: .machineReadableCode) {
                    self.cachedVisionKitAnalysis = analysis
                    self.mountVisionKitOverlay(with: analysis)
                } else {
                    // Fallback to VisionOCRService if VisionKit reports no selectable spans.
                    self.activateFallbackOCRInlineText()
                }
            } catch {
                guard !Task.isCancelled, self.isInlineTextModeActive else { return }
                self.activateFallbackOCRInlineText()
            }
        }
    }

    private func mountVisionKitOverlay(with analysis: ImageAnalysis) {
        teardownInlineTextOverlays()

        let bridge = PinVisionKitBridge()
        bridge.shouldIgnorePoint = { [weak self] point in
            self?.isPointInsideMicroToolbar(point) == true
        }
        bridge.onShouldLetPinHandleKey = { [weak self] event in
            guard let self else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 { return true } // Esc handled by Pin
            if [123, 124, 125, 126].contains(event.keyCode) { return true } // Arrow nudge
            if flags.contains(.command) {
                let key = event.charactersIgnoringModifiers?.lowercased()
                if key == "c" {
                    // Let VisionKit copy when text is actively selected; otherwise copy Pin image.
                    return !(self.visionKitOverlay?.hasActiveTextSelection ?? false)
                }
                if key == "s" || key == "w" { return true }
            }
            if flags.isEmpty {
                let key = event.charactersIgnoringModifiers?.lowercased()
                if key == "t" || key == "g" || key == "e" { return true }
            }
            return false
        }
        self.visionKitBridge = bridge

        let overlay = ImageAnalysisOverlayView(frame: bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.delegate = bridge
        overlay.preferredInteractionTypes = [.textSelection, .dataDetectors]
        overlay.isSupplementaryInterfaceHidden = true
        overlay.selectableItemsHighlighted = true
        overlay.analysis = analysis

        addSubview(overlay)
        self.visionKitOverlay = overlay
        ensureMicroToolbarOnTop()
        showTransientHUD("可直接划词复制 (T 退出)")
    }
    #endif

    private func activateFallbackOCRInlineText() {
        if let cached = cachedDetailedOCR {
            mountFallbackOCROverlay(with: cached)
            return
        }

        showTransientHUD("识别文字中...")
        let targetImage = cgImage
        inlineTextTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let detailed = try await VisionOCRService.recognizeDetailed(
                    in: targetImage,
                    usesLanguageCorrection: true
                )
                guard !Task.isCancelled, self.isInlineTextModeActive else { return }
                self.cachedDetailedOCR = detailed
                self.mountFallbackOCROverlay(with: detailed)
            } catch {
                guard !Task.isCancelled, self.isInlineTextModeActive else { return }
                self.setInlineTextMode(false)
                self.showTransientHUD("文字识别失败")
            }
        }
    }

    private func mountFallbackOCROverlay(with detailed: DetailedOCRResult) {
        teardownInlineTextOverlays()

        let selectableBoxes = detailed.wordBoxes.isEmpty ? detailed.boxes : detailed.wordBoxes
        guard !selectableBoxes.isEmpty else {
            isInlineTextModeActive = false
            textSelectButton?.isActive = false
            showTransientHUD("未检测到文字")
            return
        }

        let overlay = PinOCRSelectionOverlay(frame: bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.shouldIgnoreHitAtPoint = { [weak self] point in
            self?.isPointInsideMicroToolbar(point) == true
        }
        overlay.onCopiedText = { [weak self] _ in
            self?.showTransientHUD("已复制文字")
        }
        overlay.onSelectionChanged = { [weak self] count in
            if count > 0 {
                self?.showTransientHUD("已选 \(count) 项 · ⌘C 复制")
            }
        }
        overlay.onScrollZoom = { [weak self] delta in
            self?.onScrollZoom?(delta)
        }
        overlay.onRequestExitTextMode = { [weak self] in
            self?.setInlineTextMode(false)
            self?.showTransientHUD("已退出文字选择")
        }
        overlay.onForwardKeyDown = { [weak self] event in
            guard let self else { return false }
            return self.handlePinShortcutEvent(event)
        }
        overlay.onFallbackContextMenu = { [weak self] event in
            self?.menu(for: event)
        }
        overlay.updateBoxes(selectableBoxes)

        addSubview(overlay)
        self.fallbackOCROverlay = overlay
        ensureMicroToolbarOnTop()
        window?.makeFirstResponder(overlay)
        showTransientHUD("点击/框选文字 · ⌘C 复制")
    }

    private func teardownInlineTextOverlays() {
        #if canImport(VisionKit)
        if let vkOverlay = visionKitOverlay {
            vkOverlay.resetSelection()
            vkOverlay.delegate = nil
            vkOverlay.removeFromSuperview()
            visionKitOverlay = nil
        }
        visionKitBridge = nil
        #endif

        if let fallback = fallbackOCROverlay {
            fallback.removeFromSuperview()
            fallbackOCROverlay = nil
        }
        NSCursor.arrow.set()
    }

    // MARK: - Tracking & Micro-Toolbar

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isGhostVisualActive else { return }
        setMicroToolbarVisible(true)
    }

    override func mouseExited(with event: NSEvent) {
        setMicroToolbarVisible(false)
    }

    private func setMicroToolbarVisible(_ visible: Bool) {
        let margin: CGFloat = 6
        let canFit = bounds.width >= microToolbarSize.width + margin * 2
            && bounds.height >= microToolbarSize.height + margin * 2
        guard canFit, !isGhostVisualActive else {
            microToolbar.isHidden = true
            return
        }

        if visible {
            microToolbar.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                microToolbar.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                microToolbar.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    if self?.microToolbar.alphaValue == 0 {
                        self?.microToolbar.isHidden = true
                    }
                }
            })
        }
    }

    func showTransientHUD(_ text: String) {
        hudHideTask?.cancel()
        hudText = text
        needsDisplay = true
        hudHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1050))
            guard !Task.isCancelled else { return }
            self?.hudText = nil
            self?.needsDisplay = true
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Edge-to-edge pure image pixels — no opaque inner stroke chewing border pixels.
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)

        if isGhostVisualActive {
            let borderRect = bounds.insetBy(dx: 1.0, dy: 1.0)
            let path = CGPath(roundedRect: borderRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setStrokeColor(SnapCastPalette.feishuBlue.withAlphaComponent(0.90).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 3])
            ctx.addPath(path)
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }

        if let text = hudText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let textSize = attributed.size()
            let pillWidth = textSize.width + 18
            let pillHeight = textSize.height + 9
            let pillRect = CGRect(
                x: ((bounds.width - pillWidth) / 2).rounded(),
                y: ((bounds.height - pillHeight) / 2).rounded(),
                width: pillWidth.rounded(),
                height: pillHeight.rounded()
            )
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillHeight / 2,
                cornerHeight: pillHeight / 2,
                transform: nil
            )
            ctx.setFillColor(SnapCastPalette.badgeSurface.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
            ctx.setStrokeColor(SnapCastPalette.hairlineBorder.cgColor)
            ctx.setLineWidth(0.5)
            ctx.addPath(pillPath)
            ctx.strokePath()
            attributed.draw(at: NSPoint(x: pillRect.minX + 9, y: pillRect.minY + 4.5))
        }
    }

    // MARK: - Pointer & Keyboard

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if isPointInsideMicroToolbar(local) {
            return
        }

        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        lastMouseScreenLocation = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previous = lastMouseScreenLocation else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        if abs(dx) > 0.2 || abs(dy) > 0.2 {
            onDragDelta?(dx, dy)
            lastMouseScreenLocation = current
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseScreenLocation = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.06
        guard abs(rawDelta) > 0.0001 else { return }
        onScrollZoom?(rawDelta)
    }

    override func keyDown(with event: NSEvent) {
        if handlePinShortcutEvent(event) {
            return
        }
        super.keyDown(with: event)
    }

    @discardableResult
    private func handlePinShortcutEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Escape
            handleEscapeAction()
            return true
        }

        // Arrow-key 1pt / 10pt pixel nudging for pixel-perfect UI design alignment (when not in ghost mode)
        if !isGhostVisualActive && !flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control) {
            let step: CGFloat = flags.contains(.shift) ? 10.0 : 1.0
            switch event.keyCode {
            case 123: // Left
                onNudgeDelta?(-step, 0)
                return true
            case 124: // Right
                onNudgeDelta?(step, 0)
                return true
            case 125: // Down
                onNudgeDelta?(0, -step)
                return true
            case 126: // Up
                onNudgeDelta?(0, step)
                return true
            default:
                break
            }
        }

        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                #if canImport(VisionKit)
                if let vkOverlay = visionKitOverlay, vkOverlay.hasActiveTextSelection {
                    let selected = vkOverlay.selectedText
                    if !selected.isEmpty {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(selected, forType: .string)
                        showTransientHUD("已复制文字")
                        return true
                    }
                }
                #endif
                if let fallback = fallbackOCROverlay, fallback.copySelectedText() {
                    return true
                }
                onCopy?()
                return true
            case "s":
                onSaveAs?()
                return true
            case "w":
                onClose?()
                return true
            default:
                break
            }
        }

        let noModifierOrShift = flags.isEmpty || flags == .shift
        if noModifierOrShift {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "t":
                onToggleTextSelection?()
                return true
            case "g":
                onToggleGhostMode?()
                return true
            case "e":
                if supportsReannotate {
                    onReannotate?()
                    return true
                }
            case "o":
                onOCR?()
                return true
            case "0":
                onResetZoom?()
                return true
            case "+", "=":
                onScrollZoom?(0.15)
                return true
            case "-", "_":
                onScrollZoom?(-0.15)
                return true
            default:
                break
            }
        }
        return false
    }

    // MARK: - Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "贴图操作")

        let copyItem = NSMenuItem(title: "复制图片", action: #selector(handleCopy), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveAsItem = NSMenuItem(title: "另存为...", action: #selector(handleSaveAs), keyEquivalent: "s")
        saveAsItem.target = self
        menu.addItem(saveAsItem)

        menu.addItem(.separator())

        let inlineTextItem = NSMenuItem(title: "文字选择 (T)", action: #selector(handleToggleTextSelection), keyEquivalent: "")
        inlineTextItem.target = self
        inlineTextItem.state = isInlineTextModeActive ? .on : .off
        menu.addItem(inlineTextItem)

        let ocrItem = NSMenuItem(title: "提取文字弹窗 (O)", action: #selector(handleOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        if supportsReannotate {
            let editItem = NSMenuItem(title: "重新标注 (E)", action: #selector(handleReannotate), keyEquivalent: "")
            editItem.target = self
            menu.addItem(editItem)
        }

        let ghostItem = NSMenuItem(title: "幽灵穿透 (G)", action: #selector(handleToggleGhost), keyEquivalent: "")
        ghostItem.target = self
        ghostItem.state = (isGhostModeProvider?() ?? false) ? .on : .off
        menu.addItem(ghostItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置 100%", action: #selector(handleResetZoom), keyEquivalent: "0")
        resetItem.target = self
        menu.addItem(resetItem)

        let opacityRoot = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu(title: "透明度")
        let currentOpacity = currentOpacityProvider?() ?? 1.0
        for percent in [100, 85, 70, 50, 30] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(handleOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            if abs(currentOpacity - CGFloat(percent) / 100.0) < 0.03 {
                item.state = .on
            }
            opacityMenu.addItem(item)
        }
        opacityRoot.submenu = opacityMenu
        menu.addItem(opacityRoot)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭贴图", action: #selector(handleClose), keyEquivalent: "\u{1b}")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleSaveAs() { onSaveAs?() }
    @objc private func handleToggleTextSelection() { onToggleTextSelection?() }
    @objc private func handleOCR() { onOCR?() }
    @objc private func handleReannotate() { onReannotate?() }
    @objc private func handleToggleGhost() { onToggleGhostMode?() }
    @objc private func handleResetZoom() { onResetZoom?() }
    @objc private func handleClose() { onClose?() }

    @objc private func handleOpacity(_ sender: NSMenuItem) {
        let value = CGFloat(sender.tag) / 100.0
        onSelectOpacity?(value)
    }
}

/// Manages a borderless floating Supercharged Pin-to-Screen window and retains all active pin controllers
/// until closed so windows never deallocate prematurely.
@MainActor
public final class PinWindowController: NSWindowController, NSWindowDelegate {
    private static var activeRegistry: [ObjectIdentifier: PinWindowController] = [:]

    private let image: CGImage
    private let baseLogicalSize: CGSize
    internal private(set) var zoomScale: CGFloat = 1.0
    private var currentOpacity: CGFloat = 1.0
    private var preGhostOpacity: CGFloat = 1.0
    internal private(set) var isGhostMode: Bool = false
    private let contentViewRef: PinImageContentView
    internal private(set) var unghostPanel: NSPanel?
    private var isClosed: Bool = false

    internal var pinContentView: NSView { contentViewRef }

    private let settingsProvider: (@MainActor () -> SnapCastSettings)?
    private let onRequestOCR: (@MainActor (CGImage) -> Void)?
    private let onReannotate: (@MainActor (CGImage) -> Void)?
    private let onExportCompleted: (@MainActor (URL?, String) -> Void)?

    public static var activeCount: Int {
        activeRegistry.count
    }

    public static func closeAll() {
        let all = Array(activeRegistry.values)
        for controller in all {
            controller.closePin()
        }
    }

    public static func exitAllGhostModes() {
        for controller in activeRegistry.values where controller.isGhostMode {
            controller.setGhostMode(false)
        }
    }

    /// Reads an image (raw PNG/TIFF, image file URL, or `NSImage`) from `NSPasteboard.general`,
    /// or renders clipboard plain text into a sleek dark-aqua card `CGImage`, and pins it to screen.
    @discardableResult
    public static func pinFromClipboard(
        settingsProvider: @escaping @MainActor () -> SnapCastSettings,
        onOCR: @escaping @MainActor (CGImage) -> Void,
        onReannotate: (@MainActor (CGImage) -> Void)? = nil,
        onFeedback: @escaping @MainActor (String) -> Void
    ) -> Bool {
        let pasteboard = NSPasteboard.general

        if let clipboardImage = extractClipboardCGImage(from: pasteboard) {
            let controller = PinWindowController(
                image: clipboardImage,
                initialRect: nil,
                settingsProvider: settingsProvider,
                onRequestOCR: onOCR,
                onReannotate: onReannotate,
                onExportCompleted: { _, message in onFeedback(message) }
            )
            controller.showPin()
            onFeedback("已贴图剪贴板图片")
            return true
        }

        if let rawText = pasteboard.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let cardImage = renderClipboardTextCard(trimmed) {
                let controller = PinWindowController(
                    image: cardImage,
                    initialRect: nil,
                    settingsProvider: settingsProvider,
                    onRequestOCR: onOCR,
                    onReannotate: onReannotate,
                    onExportCompleted: { _, message in onFeedback(message) }
                )
                controller.showPin()
                onFeedback("已贴图剪贴板文字")
                return true
            }
        }

        onFeedback("剪贴板暂无可贴图的图片或文字")
        return false
    }

    public init(
        image: CGImage,
        initialRect: CGRect? = nil,
        settingsProvider: (@MainActor () -> SnapCastSettings)? = nil,
        onRequestOCR: (@MainActor (CGImage) -> Void)? = nil,
        onReannotate: (@MainActor (CGImage) -> Void)? = nil,
        onExportCompleted: (@MainActor (URL?, String) -> Void)? = nil
    ) {
        self.image = image
        self.settingsProvider = settingsProvider
        self.onRequestOCR = onRequestOCR
        self.onReannotate = onReannotate
        self.onExportCompleted = onExportCompleted

        let referenceScreen = Self.targetScreen(for: initialRect)
        let scale = max(referenceScreen?.backingScaleFactor ?? 2.0, 1.0)
        let naturalSize = CGSize(
            width: max(CGFloat(image.width) / scale, 40),
            height: max(CGFloat(image.height) / scale, 40)
        )

        let resolvedRect: CGRect
        if let rect = initialRect, rect.width >= 20, rect.height >= 20 {
            self.baseLogicalSize = rect.size
            resolvedRect = rect
        } else {
            let maxArea = referenceScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let fitScale = min(1.0, (maxArea.width * 0.8) / naturalSize.width, (maxArea.height * 0.8) / naturalSize.height)
            let fittedSize = CGSize(
                width: max((naturalSize.width * fitScale).rounded(), 40),
                height: max((naturalSize.height * fitScale).rounded(), 40)
            )
            self.baseLogicalSize = fittedSize
            resolvedRect = CGRect(
                x: (maxArea.midX - fittedSize.width / 2).rounded(),
                y: (maxArea.midY - fittedSize.height / 2).rounded(),
                width: fittedSize.width,
                height: fittedSize.height
            )
        }

        let panel = PinFloatingPanel(
            contentRect: resolvedRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let view = PinImageContentView(
            cgImage: image,
            frame: CGRect(origin: .zero, size: resolvedRect.size),
            supportsReannotate: onReannotate != nil
        )
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        self.contentViewRef = view

        super.init(window: panel)
        panel.delegate = self

        panel.onEscape = { [weak self] in
            self?.contentViewRef.handleEscapeAction()
        }
        wireContentCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Presents the floating pin window and retains this controller until it closes.
    public func showPin() {
        isClosed = false
        Self.activeRegistry[ObjectIdentifier(self)] = self
        guard let panel = window else { return }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(contentViewRef)
    }

    public func closePin() {
        guard !isClosed else { return }
        isClosed = true
        dismissUnghostPill()
        contentViewRef.cancelBackgroundTasks()
        window?.close()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    public func windowWillClose(_ notification: Notification) {
        isClosed = true
        dismissUnghostPill()
        contentViewRef.cancelBackgroundTasks()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    // MARK: - Ghost Click-Through Mode

    public func setGhostMode(_ enabled: Bool) {
        guard let panel = window, enabled != isGhostMode else { return }
        isGhostMode = enabled

        if enabled {
            preGhostOpacity = currentOpacity
            contentViewRef.setGhostVisualActive(true)
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0.45
            presentUnghostPill(for: panel)
            onExportCompleted?(nil, "已进入幽灵穿透模式（点右上角眼睛退出）")
        } else {
            dismissUnghostPill()
            panel.ignoresMouseEvents = false
            currentOpacity = preGhostOpacity
            panel.alphaValue = preGhostOpacity
            contentViewRef.setGhostVisualActive(false)
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(contentViewRef)
            contentViewRef.showTransientHUD("已退出幽灵穿透")
        }
    }

    private func presentUnghostPill(for pinPanel: NSWindow) {
        dismissUnghostPill()

        let pillSize = CGSize(width: 32, height: 24)
        let pillFrame = unghostPillFrame(for: pinPanel.frame, screen: pinPanel.screen, pillSize: pillSize)
        let pillPanel = NSPanel(
            contentRect: pillFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pillPanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pillPanel.isOpaque = false
        pillPanel.backgroundColor = .clear
        pillPanel.hasShadow = true
        pillPanel.ignoresMouseEvents = false
        pillPanel.hidesOnDeactivate = false
        pillPanel.isReleasedWhenClosed = false

        let pillView = UnghostPillView(frame: CGRect(origin: .zero, size: pillSize)) { [weak self] in
            self?.setGhostMode(false)
        }
        pillPanel.contentView = pillView
        pillPanel.orderFrontRegardless()
        self.unghostPanel = pillPanel
    }

    private func dismissUnghostPill() {
        guard let pill = unghostPanel else { return }
        pill.orderOut(nil)
        pill.close()
        unghostPanel = nil
    }

    private func unghostPillFrame(for pinFrame: CGRect, screen: NSScreen?, pillSize: CGSize) -> CGRect {
        var x = pinFrame.maxX - pillSize.width
        var y = pinFrame.maxY + 4

        let targetScreen = screen ?? Self.targetScreen(for: pinFrame)
        if let visible = targetScreen?.visibleFrame {
            if y + pillSize.height > visible.maxY - 2 {
                // Anchor inside top-right if pin touches the menu bar so un-ghost button stays reachable.
                y = min(pinFrame.maxY - pillSize.height - 4, visible.maxY - pillSize.height - 2)
            }
            x = min(max(x, visible.minX + 2), visible.maxX - pillSize.width - 2)
            y = max(y, visible.minY + 2)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: pillSize.width, height: pillSize.height)
    }

    // MARK: - Wiring

    private func wireContentCallbacks() {
        contentViewRef.currentOpacityProvider = { [weak self] in
            self?.currentOpacity ?? 1.0
        }
        contentViewRef.isGhostModeProvider = { [weak self] in
            self?.isGhostMode ?? false
        }
        contentViewRef.onDragDelta = { [weak self] dx, dy in
            guard let self, let panel = self.window else { return }
            var origin = panel.frame.origin
            origin.x += dx
            origin.y += dy
            panel.setFrameOrigin(origin)
        }
        contentViewRef.onNudgeDelta = { [weak self] dx, dy in
            guard let self, !self.isGhostMode, let panel = self.window else { return }
            var origin = panel.frame.origin
            origin.x = (origin.x + dx).rounded()
            origin.y = (origin.y + dy).rounded()
            panel.setFrameOrigin(origin)
        }
        contentViewRef.onScrollZoom = { [weak self] delta in
            self?.adjustZoom(by: delta)
        }
        // Safeguard against accidental pin loss: double-click resets zoom (if zoomed) or copies image.
        contentViewRef.onDoubleClick = { [weak self] in
            guard let self else { return }
            if abs(self.zoomScale - 1.0) > 0.05 {
                self.setZoom(scale: 1.0)
            } else {
                self.copyImageToPasteboard()
            }
        }
        contentViewRef.onCopy = { [weak self] in
            self?.copyImageToPasteboard()
        }
        contentViewRef.onSaveAs = { [weak self] in
            self?.saveImageAs()
        }
        contentViewRef.onOCR = { [weak self] in
            guard let self else { return }
            self.onRequestOCR?(self.image)
        }
        contentViewRef.onReannotate = { [weak self] in
            guard let self else { return }
            self.onReannotate?(self.image)
        }
        contentViewRef.onToggleTextSelection = { [weak self] in
            self?.contentViewRef.toggleInlineTextMode()
        }
        contentViewRef.onToggleGhostMode = { [weak self] in
            guard let self else { return }
            self.setGhostMode(!self.isGhostMode)
        }
        contentViewRef.onResetZoom = { [weak self] in
            self?.setZoom(scale: 1.0)
        }
        contentViewRef.onCycleOpacity = { [weak self] in
            self?.cycleOpacityPreset()
        }
        contentViewRef.onSelectOpacity = { [weak self] alpha in
            self?.setOpacity(alpha)
        }
        contentViewRef.onClose = { [weak self] in
            self?.closePin()
        }
    }

    internal func adjustZoom(by delta: CGFloat) {
        let factor = exp(delta)
        let target = min(max(zoomScale * factor, 0.25), 4.0)
        setZoom(scale: target)
    }

    internal func setZoom(scale: CGFloat) {
        guard let panel = window else { return }
        let clamped = min(max(scale, 0.25), 4.0)
        zoomScale = clamped

        let oldFrame = panel.frame
        let newWidth = max((baseLogicalSize.width * clamped).rounded(), 32)
        let newHeight = max((baseLogicalSize.height * clamped).rounded(), 32)
        let newFrame = CGRect(
            x: (oldFrame.midX - newWidth / 2).rounded(),
            y: (oldFrame.midY - newHeight / 2).rounded(),
            width: newWidth,
            height: newHeight
        )
        panel.setFrame(newFrame, display: true, animate: false)
        contentViewRef.showTransientHUD("\(Int((clamped * 100).rounded()))%")
    }

    private func cycleOpacityPreset() {
        let presets: [CGFloat] = [1.0, 0.70, 0.45]
        let next: CGFloat
        if currentOpacity > 0.85 {
            next = presets[1]
        } else if currentOpacity > 0.55 {
            next = presets[2]
        } else {
            next = presets[0]
        }
        setOpacity(next)
    }

    private func setOpacity(_ alpha: CGFloat) {
        let clamped = min(max(alpha, 0.2), 1.0)
        currentOpacity = clamped
        if !isGhostMode {
            window?.alphaValue = clamped
        } else {
            preGhostOpacity = clamped
        }
        contentViewRef.showTransientHUD("透明度 \(Int((clamped * 100).rounded()))%")
    }

    private func copyImageToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let scale = max(window?.screen?.backingScaleFactor ?? 2.0, 1.0)
        let logicalSize = CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        let nsImage = NSImage(cgImage: image, size: logicalSize)

        var wrote = false
        if let pngData = AnnotationRenderer.pngData(from: image) {
            pasteboard.setData(pngData, forType: .png)
            wrote = true
        }
        if let tiffData = nsImage.tiffRepresentation {
            pasteboard.setData(tiffData, forType: .tiff)
            wrote = true
        }
        if !wrote {
            pasteboard.writeObjects([nsImage])
        }

        contentViewRef.showTransientHUD("已复制")
        onExportCompleted?(nil, "已复制贴图")
    }

    private func saveImageAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = "保存贴图"

        if let settings = settingsProvider?() {
            if let dirURL = try? settings.ensureSaveDirectoryURL() {
                panel.directoryURL = dirURL
            }
            if let suggested = try? settings.makeOutputURL(prefix: "SnapCast_Pin", ext: "png") {
                panel.nameFieldStringValue = suggested.lastPathComponent
            } else {
                panel.nameFieldStringValue = "SnapCast_Pin.png"
            }
        } else {
            panel.nameFieldStringValue = "SnapCast_Pin.png"
        }

        NSApp.activate()
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard let pngData = AnnotationRenderer.pngData(from: self.image) else {
                self.contentViewRef.showTransientHUD("导出失败")
                return
            }
            do {
                try pngData.write(to: url, options: .atomic)
                self.contentViewRef.showTransientHUD("已保存")
                self.onExportCompleted?(url, "已保存贴图: \(url.lastPathComponent)")
            } catch {
                self.contentViewRef.showTransientHUD("保存失败")
                self.onExportCompleted?(nil, "保存贴图失败: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Clipboard Extraction & Text Card Rendering

    private static func extractClipboardCGImage(from pasteboard: NSPasteboard) -> CGImage? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return cgImage
            }
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "webp", "bmp", "gif"]
            for url in urls where imageExts.contains(url.pathExtension.lowercased()) {
                if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    return cgImage
                }
            }
        }

        if let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage],
           let first = images.first {
            var rect = NSRect(origin: .zero, size: first.size)
            if let cgImage = first.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                return cgImage
            }
        }

        return nil
    }

    private static func renderClipboardTextCard(_ rawText: String) -> CGImage? {
        let clampedText = rawText.count > 2400 ? String(rawText.prefix(2400)) + "…" : rawText
        let looksLikeCode = clampedText.contains("{") || clampedText.contains("=>")
            || clampedText.contains("func ") || clampedText.contains("const ")
            || clampedText.contains("import ") || clampedText.contains("\n    ")

        let fontSize: CGFloat = looksLikeCode ? 13.0 : 14.0
        let font: NSFont = looksLikeCode
            ? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            : NSFont.systemFont(ofSize: fontSize, weight: .regular)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4.5
        paragraph.lineBreakMode = .byWordWrapping

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.98, alpha: 1.0),
            .paragraphStyle: paragraph
        ]
        let attrString = NSAttributedString(string: clampedText, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)

        let padX: CGFloat = 18
        let padY: CGFloat = 15
        let minCardWidth: CGFloat = 240
        let maxTextWidth: CGFloat = 520
        let maxTextHeight: CGFloat = 560

        let measured = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, attrString.length),
            nil,
            CGSize(width: maxTextWidth, height: maxTextHeight),
            nil
        )

        let textWidth = min(maxTextWidth, max(minCardWidth - padX * 2, ceil(measured.width) + 2))
        let textHeight = min(maxTextHeight, max(fontSize * 1.5, ceil(measured.height) + 2))
        let logicalWidth = ceil(textWidth + padX * 2)
        let logicalHeight = ceil(textHeight + padY * 2)

        let scale: CGFloat = 2.0
        let pixelWidth = Int((logicalWidth * scale).rounded())
        let pixelHeight = Int((logicalHeight * scale).rounded())
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)

        let cardRect = CGRect(x: 0, y: 0, width: logicalWidth, height: logicalHeight)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil)

        // Rich dark-aqua slate card gradient matching SnapCast v2 visual language
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()
        let bgColors = [
            CGColor(srgbRed: 0.105, green: 0.118, blue: 0.152, alpha: 1.0),
            CGColor(srgbRed: 0.075, green: 0.086, blue: 0.112, alpha: 1.0)
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: logicalHeight),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }
        ctx.restoreGState()

        // Crisp hairline inner rim
        let rimPath = CGPath(roundedRect: cardRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 9.5, cornerHeight: 9.5, transform: nil)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
        ctx.setLineWidth(1.0)
        ctx.addPath(rimPath)
        ctx.strokePath()

        // CoreText draw
        let textRect = CGRect(x: padX, y: padY, width: textWidth, height: textHeight)
        let textPath = CGPath(rect: textRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, attrString.length), textPath, nil)
        ctx.textMatrix = .identity
        CTFrameDraw(ctFrame, ctx)

        return ctx.makeImage()
    }

    private static func targetScreen(for rect: CGRect?) -> NSScreen? {
        if let rect {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                return match
            }
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
    }
}
