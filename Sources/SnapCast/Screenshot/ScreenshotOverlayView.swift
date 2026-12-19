import AppKit
import CoreGraphics
import SnapCastCore

/// Immutable render descriptor allowing `ScreenshotSessionCoordinator` to dismiss overlays in `<5ms`
/// and render final Retina PNGs cleanly in both screen-capture and single-image re-annotate modes.
public struct ScreenshotExportSnapshot: Sendable {
    public let baseImage: CGImage
    public let cropRectLocal: CGRect
    public let screenSize: CGSize
    public let backingScale: CGFloat
    public let selectionRectInView: CGRect
    public let annotations: [AnnotationItem]

    public func render() -> CGImage? {
        AnnotationRenderer.render(
            baseImage: baseImage,
            cropRectLocal: cropRectLocal,
            screenSize: screenSize,
            backingScale: backingScale,
            annotations: annotations
        )
    }
}

/// Actions triggered by `ScreenshotOverlayView` and handled by `ScreenshotSessionCoordinator`.
@MainActor
public protocol ScreenshotOverlayViewDelegate: AnyObject {
    func overlayViewDidActivateHover(_ view: ScreenshotOverlayView)
    func overlayViewDidLockSelection(_ view: ScreenshotOverlayView)
    func overlayViewDidClearSelection(_ view: ScreenshotOverlayView)
    func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String)
    func overlayView(_ view: ScreenshotOverlayView, didRequestCopy selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSave selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSaveAndCopyPath selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestCopyBase64 selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestPin selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestOCR selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect)
    func overlayView(_ view: ScreenshotOverlayView, didRequestScrollCapture selectionRect: CGRect)
    func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedCopy image: CGImage, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedSave image: CGImage, annotations: [AnnotationItem])
    func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedPin image: CGImage, selectionRect: CGRect, annotations: [AnnotationItem])
    func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView)
}

/// Compact `36pt` frosted floating review pill shown after `D` Smart Privacy Redact finds sensitive hits:
/// `[shield · 已发现 N 处 | 一键打码 (↩) | 取消 (Esc)]`.
@MainActor
private final class PrivacyReviewBarView: NSView {
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    private let capsule = GlassCapsuleView(cornerRadius: 10)
    private let summaryLabel = NSTextField(labelWithString: "")
    let confirmButton: PrivacyPillButton
    let cancelButton: PrivacyPillButton
    private let dividerView = NSView()
    private let shieldView = NSImageView()

    private let barHeight: CGFloat = 36

    override init(frame frameRect: NSRect) {
        self.confirmButton = PrivacyPillButton(
            title: "一键打码 (↩)",
            isPrimary: true,
            width: 102
        )
        self.cancelButton = PrivacyPillButton(
            title: "取消",
            isPrimary: false,
            width: 48
        )
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        shieldView.image = SnapCastPalette.tintedSymbol(
            "shield.lefthalf.filled",
            pointSize: 13,
            weight: .semibold,
            color: SnapCastPalette.dangerRed
        )
        shieldView.frame = CGRect(x: 11, y: (barHeight - 16) / 2, width: 16, height: 16)
        capsule.addContentSubview(shieldView)

        summaryLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        summaryLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        summaryLabel.lineBreakMode = .byTruncatingTail
        capsule.addContentSubview(summaryLabel)

        dividerView.wantsLayer = true
        dividerView.layer?.backgroundColor = SnapCastPalette.dividerColor.cgColor
        capsule.addContentSubview(dividerView)

        confirmButton.onClick = { [weak self] in self?.onConfirm?() }
        cancelButton.onClick = { [weak self] in self?.onCancel?() }
        capsule.addContentSubview(confirmButton)
        capsule.addContentSubview(cancelButton)

        addSubview(capsule)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let localPoint = superview != nil ? convert(point, from: superview) : point
        guard capsule.frame.contains(localPoint) else { return nil }
        return capsule.hitTest(localPoint) ?? capsule
    }

    func containsInteractivePoint(_ pointInOverlay: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let local = superview != nil ? convert(pointInOverlay, from: superview) : pointInOverlay
        return capsule.frame.contains(local)
    }

    func update(totalCount: Int, selectedCount: Int, around selectionRect: CGRect, in containerBounds: CGRect) {
        frame = containerBounds

        let summaryText = selectedCount == totalCount
            ? "已发现 \(totalCount) 处敏感信息"
            : "已选 \(selectedCount)/\(totalCount) 处"
        summaryLabel.stringValue = summaryText
        summaryLabel.sizeToFit()
        let labelW = ceil(summaryLabel.frame.width)

        confirmButton.title = selectedCount > 0 ? "一键打码 (\(selectedCount))" : "一键打码"
        confirmButton.isEnabled = selectedCount > 0

        let padLeft: CGFloat = 33
        let dividerX = padLeft + labelW + 10
        let confirmX = dividerX + 9
        let confirmW: CGFloat = 104
        let cancelX = confirmX + confirmW + 6
        let cancelW: CGFloat = 48
        let totalWidth = cancelX + cancelW + 8

        summaryLabel.frame = CGRect(
            x: padLeft,
            y: ((barHeight - summaryLabel.frame.height) / 2).rounded(),
            width: labelW,
            height: ceil(summaryLabel.frame.height)
        )
        dividerView.frame = CGRect(x: dividerX, y: (barHeight - 16) / 2, width: 1, height: 16)
        confirmButton.frame = CGRect(x: confirmX, y: (barHeight - 26) / 2, width: confirmW, height: 26)
        cancelButton.frame = CGRect(x: cancelX, y: (barHeight - 26) / 2, width: cancelW, height: 26)

        let gap: CGFloat = 8
        let margin: CGFloat = 10
        var barX = selectionRect.midX - totalWidth / 2
        barX = min(max(barX, containerBounds.minX + margin), containerBounds.maxX - totalWidth - margin)

        let barY: CGFloat
        if selectionRect.minY - gap - barHeight >= containerBounds.minY + margin {
            barY = selectionRect.minY - gap - barHeight
        } else if selectionRect.maxY + gap + barHeight <= containerBounds.maxY - margin {
            barY = selectionRect.maxY + gap
        } else {
            barY = max(containerBounds.minY + 14, selectionRect.minY + 14)
        }

        capsule.frame = CGRect(x: barX.rounded(), y: barY.rounded(), width: totalWidth.rounded(), height: barHeight)
        isHidden = false
    }
}

@MainActor
private final class PrivacyPillButton: NSControl {
    var title: String {
        didSet {
            if oldValue != title { needsDisplay = true }
        }
    }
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
    var onClick: (() -> Void)?

    private let isPrimary: Bool
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, isPrimary: Bool, width: CGFloat) {
        self.title = title
        self.isPrimary = isPrimary
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 26))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }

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

    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        onClick?()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        onClick?()
    }

    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)

        if isPrimary {
            let fill: NSColor
            if !isEnabled {
                fill = SnapCastPalette.dangerRed.withAlphaComponent(0.32)
            } else if isHovered {
                fill = NSColor(srgbRed: 1.0, green: 0.36, blue: 0.34, alpha: 1.0)
            } else {
                fill = SnapCastPalette.dangerRed
            }
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        } else {
            let fill = isHovered ? SnapCastPalette.hoverPillFill : NSColor.white.withAlphaComponent(0.07)
            ctx.setFillColor(fill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: isPrimary ? .semibold : .medium),
            .foregroundColor: isEnabled ? NSColor.white.withAlphaComponent(isPrimary ? 1.0 : 0.86) : NSColor.white.withAlphaComponent(0.45)
        ]
        let attr = NSAttributedString(string: title, attributes: attrs)
        let size = attr.size()
        attr.draw(at: NSPoint(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded()
        ))
    }
}

/// Unobtrusive `30pt` dark-aqua `.hudWindow` pill shown beside the selection ONLY when a QR code
/// is detected asynchronously inside the cropped region (`二维码 · 复制内容`, plus `打开链接` if URL).
@MainActor
private final class QRDecodePillView: NSView {
    var onCopyPayload: ((String) -> Void)?
    var onOpenURL: ((URL) -> Void)?

    private let capsule = GlassCapsuleView(cornerRadius: 8)
    private let qrIconView = NSImageView()
    private let copyButton = PrivacyPillButton(title: "复制内容", isPrimary: false, width: 64)
    private let dividerView = NSView()
    private let openURLButton = PrivacyPillButton(title: "打开链接", isPrimary: false, width: 64)

    private var currentResult: QRDetectionResult?
    private let pillHeight: CGFloat = 30

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        qrIconView.image = SnapCastPalette.tintedSymbol(
            "qrcode",
            pointSize: 12.5,
            weight: .semibold,
            color: SnapCastPalette.feishuBlueActiveIcon
        )
        qrIconView.frame = CGRect(x: 9, y: (pillHeight - 15) / 2, width: 15, height: 15)
        capsule.addContentSubview(qrIconView)

        copyButton.onClick = { [weak self] in
            guard let payload = self?.currentResult?.payload else { return }
            self?.onCopyPayload?(payload)
        }
        capsule.addContentSubview(copyButton)

        dividerView.wantsLayer = true
        dividerView.layer?.backgroundColor = SnapCastPalette.dividerColor.cgColor
        capsule.addContentSubview(dividerView)

        openURLButton.onClick = { [weak self] in
            guard let payload = self?.currentResult?.payload,
                  let comps = URLComponents(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = comps.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let url = comps.url
            else {
                return
            }
            self?.onOpenURL?(url)
        }
        capsule.addContentSubview(openURLButton)

        addSubview(capsule)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let localPoint = superview != nil ? convert(point, from: superview) : point
        guard capsule.frame.contains(localPoint) else { return nil }
        return capsule.hitTest(localPoint) ?? capsule
    }

    func containsInteractivePoint(_ pointInOverlay: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let local = superview != nil ? convert(pointInOverlay, from: superview) : pointInOverlay
        return capsule.frame.contains(local)
    }

    func show(result: QRDetectionResult, around selectionRect: CGRect, avoidRect: CGRect, in containerBounds: CGRect) {
        currentResult = result
        frame = containerBounds

        let showURL = result.isURL && hasSafeWebURL(result.payload)
        var cursorX: CGFloat = 29
        copyButton.frame = CGRect(x: cursorX, y: (pillHeight - 22) / 2, width: 64, height: 22)
        cursorX += 64

        if showURL {
            dividerView.isHidden = false
            openURLButton.isHidden = false
            dividerView.frame = CGRect(x: cursorX + 4, y: (pillHeight - 14) / 2, width: 1, height: 14)
            cursorX += 9
            openURLButton.frame = CGRect(x: cursorX, y: (pillHeight - 22) / 2, width: 64, height: 22)
            cursorX += 64
        } else {
            dividerView.isHidden = true
            openURLButton.isHidden = true
        }

        let totalW = cursorX + 6
        let margin: CGFloat = 8

        // Anchor neatly above top-right of selection (mirroring the `W × H` pill at top-left).
        var x = selectionRect.maxX - totalW
        var y = selectionRect.maxY + 6
        if y + pillHeight > containerBounds.maxY - margin {
            y = max(containerBounds.minY + margin, selectionRect.maxY - pillHeight - 6)
            x = selectionRect.maxX - totalW - 6
        }
        x = min(max(x, containerBounds.minX + margin), containerBounds.maxX - totalW - margin)

        var candidate = CGRect(x: x.rounded(), y: y.rounded(), width: totalW.rounded(), height: pillHeight)
        if !avoidRect.isEmpty && candidate.insetBy(dx: -4, dy: -2).intersects(avoidRect) {
            let shiftedX = avoidRect.maxX + 8
            if shiftedX + totalW <= containerBounds.maxX - margin {
                candidate.origin.x = shiftedX.rounded()
            } else {
                candidate.origin.y = max(containerBounds.minY + margin, avoidRect.minY - pillHeight - 6).rounded()
            }
        }

        capsule.frame = candidate
        isHidden = false
    }

    func hide() {
        currentResult = nil
        isHidden = true
    }

    private func hasSafeWebURL(_ raw: String) -> Bool {
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return false
        }
        return comps.url != nil
    }
}

/// Inline `NSTextField` accepting first-mouse clicks inside `.nonactivatingPanel` screenshot overlays.
@MainActor
private final class InlineAnnotationTextField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Interactive full-screen canvas for Feishu-grade minimalist screenshot capture,
/// 3-tier smart boundary snapping, hierarchy cycling (`Tab` / Scroll), magnetic alignment guides,
/// auto-trim (`T`), smart privacy redact (`D`), instant beautify (`B`), dev path export (`⇧Enter`),
/// compact precision magnifier, vector annotations, single-image Pin re-annotation, and clean single-press `Esc`.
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

    public let capture: FrozenDisplayCapture?
    public let displayID: CGDirectDisplayID
    public let targetScreen: NSScreen
    public let backingScaleFactor: CGFloat
    public let isReannotateMode: Bool
    public weak var delegate: ScreenshotOverlayViewDelegate?

    private let reannotateSourceImage: CGImage?
    private let boundaryEngine: BoundarySessionEngine?
    private let showMagnifierOnHover: Bool

    private var mode: InteractionMode = .hovering
    private var isSelectionLockedElsewhere: Bool = false

    // Hover / boundary hierarchy state
    private var hoveredHierarchy: BoundaryHierarchy?
    private var hoveredRectLocal: CGRect?
    private var isFullScreenHoverOverride: Bool = false
    private var previousNonFullSelectionRect: CGRect?
    internal private(set) var selectionRect: CGRect = .zero
    private var currentMouseLocal: CGPoint?
    private var hoveredHandle: ResizeHandle?
    private var activeSnapGuides: [SnapGuide] = []
    private var lastDimensionBadgeRect: CGRect = .zero

    // Transient secondary pill text (e.g., "窗口 · 2/4", "已裁边", "正在识别敏感信息...")
    private var transientStatusBadge: String?
    private var transientStatusClearTask: Task<Void, Never>?

    // Scroll-wheel accumulator for smooth trackpad level stepping
    private var scrollWheelAccumulator: CGFloat = 0

    // Live modifier tracking
    private var isOptionHeld: Bool = false
    private var isShiftHeld: Bool = false
    private var isCommandHeld: Bool = false

    // Annotation state
    internal private(set) var document = AnnotationDocument()
    internal private(set) var activeTool: AnnotationTool = .select
    private var lastPrivacyTool: AnnotationTool = .mosaic
    internal private(set) var activeColor: RGBAColor = SnapCastPalette.curatedColors[0]
    internal private(set) var activeLineWidth: CGFloat = 4.0
    internal private(set) var selectedAnnotationID: UUID?
    private var draftAnnotation: AnnotationItem?
    private var cachedDraftFilterImage: CGImage?
    private var lastLiveFilterRenderTime: CFAbsoluteTime = 0

    // Wave 2: Smart Privacy Redact (`D`) interactive review state
    internal private(set) var isScanningPrivacy: Bool = false
    private var privacyScanTask: Task<Void, Never>?
    internal private(set) var pendingPrivacyHits: [PrivacyHit] = []
    private var hoveredPrivacyHitID: UUID?

    // Wave 3: Instant Pixel Ruler (`R`) & Auto QR Decode Pill state
    internal private(set) var isRulerModeActive: Bool = false
    internal private(set) var currentRulerMeasurement: PixelRulerMeasurement?
    private var qrDetectTask: Task<Void, Never>?
    private var detectedQRResult: QRDetectionResult?

    // Idempotent cancel guard preventing duplicate exit invocations across keyDown / cancelOperation / multi-display panels.
    internal private(set) var hasRequestedCancel: Bool = false

    // Double-click safeguard for single-click stepNumber tool
    private var lastStepClickTime: CFAbsoluteTime = 0
    private var lastStepClickPoint: CGPoint = .zero
    private var lastStepCreatedID: UUID?

    // Cached WYSIWYG rendered crop image (produced by SnapCastCore's AnnotationRenderer)
    private var cachedSelectionImage: CGImage?
    private var cachedSelectionRect: CGRect = .zero
    private var cachedSelectionItems: [AnnotationItem] = []

    // Subviews
    private let magnifierView: MagnifierView?
    internal let toolbarView: ScreenshotToolbarView
    private let privacyReviewBar: PrivacyReviewBarView
    internal let beautifyPopover: BeautifyPopoverView
    private let qrPillView: QRDecodePillView
    internal private(set) var activeTextField: NSTextField?
    private var activeTextOriginInSelection: CGPoint?
    private var trackingAreaRef: NSTrackingArea?

    private let handleSize: CGFloat = 7.0
    private let hoveredHandleSize: CGFloat = 8.5
    private let handleHitRadius: CGFloat = 10.0

    /// Logical screen frame covered by this overlay (defaults to `targetScreen.frame`,
    /// or `capture.screenFrame` when a synthetic test canvas size is supplied).
    public var logicalScreenFrame: CGRect {
        capture?.screenFrame ?? targetScreen.frame
    }

    internal var isPrivacyReviewBarVisible: Bool { !privacyReviewBar.isHidden }
    internal var privacyReviewConfirmControl: NSControl { privacyReviewBar.confirmButton }
    internal var privacyReviewCancelControl: NSControl { privacyReviewBar.cancelButton }
    internal var isQRPillVisible: Bool { !qrPillView.isHidden }

    /// Standard multi-display frozen screenshot capture initializer.
    public init(
        capture: FrozenDisplayCapture,
        boundaryEngine: BoundarySessionEngine,
        showMagnifierOnHover: Bool = false
    ) {
        self.capture = capture
        self.displayID = capture.displayID
        self.targetScreen = capture.screen
        self.backingScaleFactor = capture.backingScaleFactor
        self.isReannotateMode = false
        self.reannotateSourceImage = nil
        self.boundaryEngine = boundaryEngine
        self.showMagnifierOnHover = showMagnifierOnHover

        let viewBounds = CGRect(origin: .zero, size: capture.screenFrame.size)
        self.magnifierView = MagnifierView(
            sourceImage: capture.image,
            screenSize: capture.screenFrame.size,
            backingScale: capture.backingScaleFactor
        )
        self.toolbarView = ScreenshotToolbarView(frame: viewBounds)
        self.privacyReviewBar = PrivacyReviewBarView(frame: viewBounds)
        self.beautifyPopover = BeautifyPopoverView(frame: viewBounds)
        self.qrPillView = QRDecodePillView(frame: viewBounds)
        super.init(frame: viewBounds)

        commonSetup()
    }

    /// Single-image Pin Re-Annotate initializer: presents a centered floating image over a soft dim
    /// scrim with the full Feishu toolbar immediately locked and ready for annotations, `D`, `B`, `P`, `O`, `Enter`.
    public init(
        reannotateImage: CGImage,
        screen: NSScreen,
        displayID: CGDirectDisplayID,
        initialLockedRect: CGRect
    ) {
        self.capture = nil
        self.displayID = displayID
        self.targetScreen = screen
        self.backingScaleFactor = max(screen.backingScaleFactor, 1.0)
        self.isReannotateMode = true
        self.reannotateSourceImage = reannotateImage
        self.boundaryEngine = nil
        self.showMagnifierOnHover = false

        let viewBounds = CGRect(origin: .zero, size: screen.frame.size)
        self.magnifierView = nil
        self.toolbarView = ScreenshotToolbarView(frame: viewBounds)
        self.privacyReviewBar = PrivacyReviewBarView(frame: viewBounds)
        self.beautifyPopover = BeautifyPopoverView(frame: viewBounds)
        self.qrPillView = QRDecodePillView(frame: viewBounds)
        super.init(frame: viewBounds)

        commonSetup()

        // Immediately enter locked editing state centered on the pinned image.
        let clamped = CoordinateMapper.clampRect(initialLockedRect, to: viewBounds)
        self.selectionRect = clamped
        self.mode = .selected
        syncToolbarState()
        showAndPositionToolbar(animated: true)
        scheduleAutoQRScan()
    }

    private func commonSetup() {
        wantsLayer = true
        if let magnifierView {
            addSubview(magnifierView)
        }
        addSubview(toolbarView)
        addSubview(qrPillView)
        addSubview(privacyReviewBar)
        addSubview(beautifyPopover)

        qrPillView.onCopyPayload = { [weak self] payload in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(payload, forType: .string)
            self?.flashTransientStatus("已复制二维码内容", durationMs: 1200)
        }
        qrPillView.onOpenURL = { [weak self] url in
            guard let self else { return }
            NSWorkspace.shared.open(url)
            self.requestCancelOnce()
        }

        toolbarView.onAction = { [weak self] action in
            self?.handleToolbarAction(action)
        }
        privacyReviewBar.onConfirm = { [weak self] in
            self?.confirmPendingPrivacyRedaction()
        }
        privacyReviewBar.onCancel = { [weak self] in
            self?.cancelPendingPrivacyReview()
        }
        beautifyPopover.onCopy = { [weak self] beautified in
            guard let self else { return }
            self.beautifyPopover.dismiss()
            self.delegate?.overlayView(self, didRequestBeautifiedCopy: beautified, annotations: self.document.items)
        }
        beautifyPopover.onSave = { [weak self] beautified in
            guard let self else { return }
            self.beautifyPopover.dismiss()
            self.delegate?.overlayView(self, didRequestBeautifiedSave: beautified, annotations: self.document.items)
        }
        beautifyPopover.onPin = { [weak self] beautified in
            guard let self else { return }
            self.beautifyPopover.dismiss()
            self.delegate?.overlayView(
                self,
                didRequestBeautifiedPin: beautified,
                selectionRect: self.selectionRect,
                annotations: self.document.items
            )
        }
        beautifyPopover.onClose = { [weak self] in
            self?.window?.makeFirstResponder(self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Builds an immutable export snapshot covering either normal screen capture or re-annotate mode.
    public func makeExportSnapshot(
        selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) -> ScreenshotExportSnapshot? {
        if let reannotate = reannotateSourceImage {
            let logicalSize = CGSize(
                width: max(selectionRect.width, 1),
                height: max(selectionRect.height, 1)
            )
            let effectiveScale = CGFloat(reannotate.width) / logicalSize.width
            return ScreenshotExportSnapshot(
                baseImage: reannotate,
                cropRectLocal: CGRect(origin: .zero, size: logicalSize),
                screenSize: logicalSize,
                backingScale: effectiveScale,
                selectionRectInView: selectionRect,
                annotations: annotations
            )
        }
        guard let capture else { return nil }
        return ScreenshotExportSnapshot(
            baseImage: capture.image,
            cropRectLocal: selectionRect,
            screenSize: capture.screenFrame.size,
            backingScale: capture.backingScaleFactor,
            selectionRectInView: selectionRect,
            annotations: annotations
        )
    }

    /// Cancels all async scan/badge tasks and closes transient popovers prior to panel teardown.
    public func cancelPendingTasks() {
        privacyScanTask?.cancel()
        privacyScanTask = nil
        isScanningPrivacy = false
        qrDetectTask?.cancel()
        qrDetectTask = nil
        detectedQRResult = nil
        qrPillView.hide()
        isRulerModeActive = false
        currentRulerMeasurement = nil
        transientStatusClearTask?.cancel()
        transientStatusClearTask = nil
        beautifyPopover.dismiss()
    }

    // MARK: - Multi-display coordination

    /// Clears hover highlight & magnifier when cursor moves onto another display.
    public func clearHoverState() {
        if case .hovering = mode {
            hoveredHierarchy = nil
            hoveredRectLocal = nil
            isFullScreenHoverOverride = false
            magnifierView?.isHidden = true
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
            magnifierView?.isHidden = true
            toolbarView.isHidden = true
            qrPillView.hide()
            privacyReviewBar.isHidden = true
            beautifyPopover.dismiss()
            isRulerModeActive = false
            currentRulerMeasurement = nil
            needsDisplay = true
        }
    }

    /// Initializes hover highlight immediately if the pointer is already over this display on launch.
    public func syncInitialPointerLocation(_ globalMousePoint: CGPoint) {
        let frame = logicalScreenFrame
        guard !isReannotateMode, frame.contains(globalMousePoint) else { return }
        let localPoint = CGPoint(
            x: globalMousePoint.x - frame.origin.x,
            y: globalMousePoint.y - frame.origin.y
        )
        currentMouseLocal = localPoint
        updateHover(at: localPoint)
    }

    // MARK: - Single-Exit Escape Entry Point (Idempotent)

    private func requestCancelOnce() {
        guard !hasRequestedCancel else { return }
        hasRequestedCancel = true
        cancelActiveTextField()
        cancelPendingTasks()
        draftAnnotation = nil
        delegate?.overlayViewDidRequestCancel(self)
    }

    /// Clean, deterministic single-exit `Esc` handler:
    /// 1. If a temporary sub-overlay is open (Pixel Ruler, inline Text editor, Privacy scan/review,
    ///    Beautify popover, or `✨` quick-actions menu), closes ONLY that sub-overlay.
    /// 2. Otherwise (normal screenshot overlay, whether hovering OR with a selection / drawing tool active),
    ///    exits the entire screenshot session in ONE single press — firing `overlayViewDidRequestCancel`
    ///    at most once (idempotent against duplicate `keyDown`, `cancelOperation`, and multi-screen signals).
    public func handleEscapeKey() {
        guard !hasRequestedCancel else { return }

        if isRulerModeActive {
            exitRulerMode()
            return
        }
        if activeTextField != nil {
            cancelActiveTextField()
            return
        }
        if isScanningPrivacy {
            privacyScanTask?.cancel()
            privacyScanTask = nil
            isScanningPrivacy = false
            transientStatusBadge = nil
            needsDisplay = true
            return
        }
        if !pendingPrivacyHits.isEmpty {
            cancelPendingPrivacyReview()
            return
        }
        if !beautifyPopover.isHidden {
            beautifyPopover.dismiss()
            window?.makeFirstResponder(self)
            needsDisplay = true
            return
        }
        if toolbarView.dismissTransientPopovers() {
            return
        }

        requestCancelOnce()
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

        if shiftJustPressed, case .hovering = mode, let mag = magnifierView, !mag.isHidden {
            mag.toggleColorFormat()
        }

        if case .hovering = mode, !isSelectionLockedElsewhere, let mouse = currentMouseLocal {
            syncHoverMagnifierVisibility(at: mouse)
        }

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
        guard !isSelectionLockedElsewhere, !isReannotateMode else { return }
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

        // Instant Pixel Ruler (`R`) live 4-way edge measurement
        if isRulerModeActive {
            window?.makeKey()
            window?.makeFirstResponder(self)
            updateRulerMeasurement(at: localPoint)
            NSCursor.crosshair.set()
            return
        }

        // Handle cursor while Beautify popover is open
        if !beautifyPopover.isHidden {
            NSCursor.arrow.set()
            return
        }

        // Handle cursor & hover highlight during Smart Privacy Redact review
        if !pendingPrivacyHits.isEmpty {
            if privacyReviewBar.containsInteractivePoint(localPoint) {
                NSCursor.arrow.set()
                return
            }
            let hitIndex = hitTestPrivacyHitIndex(atViewPoint: localPoint)
            let newID = hitIndex.map { pendingPrivacyHits[$0].id }
            if newID != hoveredPrivacyHitID {
                hoveredPrivacyHitID = newID
                needsDisplay = true
            }
            if newID != nil {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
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
            let newHoveredHandle = isReannotateMode ? nil : hitTestResizeHandle(at: localPoint)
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
            magnifierView?.isHidden = true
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

        if isRulerModeActive {
            exitRulerMode()
            return
        }

        if activeTextField != nil {
            commitActiveTextFieldIfNeeded()
            window?.makeFirstResponder(self)
            return
        }
        if !pendingPrivacyHits.isEmpty {
            cancelPendingPrivacyReview()
            return
        }
        if !beautifyPopover.isHidden {
            beautifyPopover.dismiss()
            window?.makeFirstResponder(self)
            return
        }
        if toolbarView.dismissTransientPopovers() {
            return
        }

        if isSelectionActive() {
            if selectionRect.contains(localPoint) && activeTool != .select {
                activeTool = .select
                selectedAnnotationID = nil
                syncToolbarState()
                updateCursorForSelectedMode(at: localPoint)
                needsDisplay = true
            } else if isReannotateMode {
                requestCancelOnce()
            } else {
                resetToHoverMode()
            }
            return
        }

        requestCancelOnce()
    }

    public override func mouseDown(with event: NSEvent) {
        guard !isSelectionLockedElsewhere else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        currentMouseLocal = localPoint
        syncModifiers(from: event)

        // 0. Instant Pixel Ruler (`R`): click copies measured `W × H` gap to clipboard!
        if isRulerModeActive {
            updateRulerMeasurement(at: localPoint)
            copyCurrentRulerMeasurement()
            return
        }

        // 1. Beautify popover active: let it handle inside clicks; clicking outside closes it cleanly.
        if !beautifyPopover.isHidden {
            if beautifyPopover.containsInteractivePoint(localPoint) {
                return
            }
            beautifyPopover.dismiss()
            window?.makeFirstResponder(self)
            if !toolbarView.containsInteractivePoint(localPoint) {
                return
            }
        }

        // 2. Smart Privacy Redact interactive review mode: click any hit box/tag to toggle it ON/OFF!
        if !pendingPrivacyHits.isEmpty {
            if privacyReviewBar.containsInteractivePoint(localPoint) {
                return
            }
            if let hitIdx = hitTestPrivacyHitIndex(atViewPoint: localPoint) {
                pendingPrivacyHits[hitIdx].isSelected.toggle()
                updatePrivacyReviewBar()
                needsDisplay = true
                return
            }
            return
        }

        // 3. Ignore clicks on visible toolbar, QR pill, or detached popover capsules.
        if toolbarView.containsInteractivePoint(localPoint) || qrPillView.containsInteractivePoint(localPoint) {
            return
        }

        // 4. Dismiss open quick-actions popover if user clicks outside it on the canvas.
        if toolbarView.dismissTransientPopovers() {
            return
        }

        // 5. Commit active inline text field when clicking outside it.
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
            guard !isReannotateMode else { return }
            mode = .draggingNewSelection(anchor: localPoint)
            selectionRect = CGRect(origin: localPoint, size: .zero)
            activeSnapGuides = []
            showPrecisionMagnifier(at: localPoint)
            needsDisplay = true

        case .selected:
            // Resize handles (disabled in single-image Re-Annotate mode to preserve 1:1 image crop)
            if !isReannotateMode, let handle = hitTestResizeHandle(at: localPoint) {
                selectedAnnotationID = nil
                mode = .resizingSelection(handle: handle, startMouse: localPoint, initialRect: selectionRect)
                activeSnapGuides = []
                toolbarView.isHidden = true
                clearAutoQRState()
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

            // Double-click inside selection copies & finishes cleanly regardless of active tool.
            if event.clickCount == 2 {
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

            // Command-hold temporarily allows moving existing annotations even while a drawing tool is active.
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
                } else if !isReannotateMode {
                    selectedAnnotationID = nil
                    mode = .movingSelection(startMouse: localPoint, initialRect: selectionRect)
                    activeSnapGuides = []
                    toolbarView.isHidden = true
                    clearAutoQRState()
                    NSCursor.closedHand.set()
                    needsDisplay = true
                } else {
                    selectedAnnotationID = nil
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
            if let engine = boundaryEngine {
                let snap = engine.snapDrawRect(
                    rawRect,
                    anchorPoint: anchor,
                    bypass: isOptionHeld || isShiftHeld
                )
                selectionRect = CoordinateMapper.clampRect(snap.rect, to: bounds)
                activeSnapGuides = snap.guides
            } else {
                selectionRect = CoordinateMapper.clampRect(rawRect, to: bounds)
            }
            showPrecisionMagnifier(at: localPoint)
            needsDisplay = true

        case .movingSelection(let startMouse, let initialRect):
            let dx = localPoint.x - startMouse.x
            let dy = localPoint.y - startMouse.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = min(max(moved.origin.x, bounds.minX), bounds.maxX - moved.width)
            moved.origin.y = min(max(moved.origin.y, bounds.minY), bounds.maxY - moved.height)
            if let engine = boundaryEngine {
                let snap = engine.snapMoveRect(moved, bypass: isOptionHeld)
                var snapped = snap.rect
                snapped.origin.x = min(max(snapped.origin.x, bounds.minX), bounds.maxX - snapped.width)
                snapped.origin.y = min(max(snapped.origin.y, bounds.minY), bounds.maxY - snapped.height)
                selectionRect = snapped
                activeSnapGuides = snap.guides
            } else {
                selectionRect = moved
            }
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
            if let engine = boundaryEngine {
                let snap = engine.snapResizeRect(
                    updated,
                    activeEdges: handle.activeEdges,
                    bypass: isOptionHeld || isShiftHeld
                )
                selectionRect = CoordinateMapper.clampRect(snap.rect, to: bounds)
                activeSnapGuides = snap.guides
            } else {
                selectionRect = CoordinateMapper.clampRect(updated, to: bounds)
            }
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
            boundaryEngine?.resetMagneticStickyState()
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
            boundaryEngine?.resetMagneticStickyState()
            mode = .selected
            invalidateRenderCache()
            showAndPositionToolbar(animated: false)
            scheduleAutoQRScan()
            NSCursor.openHand.set()
            needsDisplay = true

        case .resizingSelection(_, _, let initialRect):
            activeSnapGuides = []
            boundaryEngine?.resetMagneticStickyState()
            mode = .selected
            magnifierView?.isHidden = true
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
            scheduleAutoQRScan()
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
            if event.keyCode == 53 {
                cancelActiveTextField()
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                commitActiveTextFieldIfNeeded()
                window?.makeFirstResponder(self)
                return
            }
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Progressive Esc
        if keyCode == 53 {
            handleEscapeKey()
            return
        }

        // Ruler mode toggle (`R` exits cleanly; `Enter` copies current measurement)
        if isRulerModeActive {
            let hasPrimaryMod = !flags.intersection([.command, .control, .option]).isEmpty
            if !hasPrimaryMod && chars == "r" {
                exitRulerMode()
                return
            }
            if keyCode == 36 || keyCode == 76 {
                copyCurrentRulerMeasurement()
                return
            }
            return
        }

        // Return / Numpad Enter
        if keyCode == 36 || keyCode == 76 {
            if !beautifyPopover.isHidden {
                beautifyPopover.triggerPrimaryCopy()
                return
            }
            if !pendingPrivacyHits.isEmpty {
                confirmPendingPrivacyRedaction()
                return
            }
            if flags.contains(.shift) {
                if hasActiveSelectionOrHover() {
                    triggerSaveAndCopyPath()
                }
                return
            }
            if hasActiveSelectionOrHover() {
                triggerCopyAndFinish()
            }
            return
        }

        // While reviewing privacy hits or Beautify popover, block unrelated canvas shortcuts.
        if !pendingPrivacyHits.isEmpty {
            return
        }
        if !beautifyPopover.isHidden {
            if flags.contains(.command), chars == "c" {
                beautifyPopover.triggerPrimaryCopy()
            }
            return
        }

        // Tab / Shift+Tab -> cycle nested boundary levels in hover mode
        if keyCode == 48 {
            if case .hovering = mode, !isSelectionLockedElsewhere, !isReannotateMode {
                stepBoundaryLevel(delta: flags.contains(.shift) ? -1 : 1)
            }
            return
        }

        // Space -> toggle Full Screen <-> Snapped region
        if keyCode == 49 {
            if !isReannotateMode {
                toggleFullScreenSelection()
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
            case "d":
                if hasActiveSelectionOrHover() {
                    triggerSmartPrivacyRedact()
                }
                return
            case "b":
                if hasActiveSelectionOrHover() {
                    triggerBeautifyPopover()
                }
                return
            case "r":
                if !isReannotateMode {
                    togglePixelRulerMode()
                }
                return
            case "l":
                if !isReannotateMode, hasActiveSelectionOrHover() {
                    triggerScrollCapture()
                }
                return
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
                if !isReannotateMode, hasActiveSelectionOrHover() {
                    triggerSwitchToRecord()
                }
                return
            case "t":
                if !isReannotateMode, hasActiveSelectionOrHover() {
                    performAutoTrim(mode: flags.contains(.shift) ? .smartPadded : .tight)
                }
                return
            default:
                break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Wave 2: Smart Privacy Redact (`D`)

    private func triggerSmartPrivacyRedact() {
        commitActiveTextFieldIfNeeded()
        beautifyPopover.dismiss()
        _ = toolbarView.dismissTransientPopovers()

        if case .hovering = mode {
            let target = effectiveSelectionRect()
            guard target.width >= 8, target.height >= 8 else { return }
            lockSelection(target)
        }
        guard isSelectionActive() else { return }

        guard let snapshot = makeExportSnapshot(selectionRect: selectionRect, annotations: document.items),
              let renderedCrop = snapshot.render()
        else {
            flashTransientStatus("无法扫描当前选区", durationMs: 1100)
            return
        }

        privacyScanTask?.cancel()
        isScanningPrivacy = true
        pendingPrivacyHits = []
        privacyReviewBar.isHidden = true
        setPersistentStatus("正在识别敏感信息...")

        let targetSelectionSize = selectionRect.size
        privacyScanTask = Task { @MainActor [weak self] in
            do {
                let hits = try await PrivacyBoundaryDetector.detect(
                    in: renderedCrop,
                    selectionSizeLocal: targetSelectionSize
                )
                guard !Task.isCancelled, let self else { return }
                self.isScanningPrivacy = false
                if hits.isEmpty {
                    self.flashTransientStatus("未发现敏感信息", durationMs: 1300)
                } else {
                    self.transientStatusBadge = nil
                    self.pendingPrivacyHits = hits
                    self.activeTool = .select
                    self.selectedAnnotationID = nil
                    self.syncToolbarState()
                    self.toolbarView.isHidden = true
                    self.qrPillView.hide()
                    self.updatePrivacyReviewBar()
                    self.needsDisplay = true
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isScanningPrivacy = false
                self.flashTransientStatus("敏感信息识别失败", durationMs: 1200)
            }
        }
    }

    private func updatePrivacyReviewBar() {
        let total = pendingPrivacyHits.count
        let selected = pendingPrivacyHits.filter(\.isSelected).count
        privacyReviewBar.update(
            totalCount: total,
            selectedCount: selected,
            around: selectionRect,
            in: bounds
        )
    }

    private func confirmPendingPrivacyRedaction() {
        guard !pendingPrivacyHits.isEmpty else { return }
        let items = PrivacyBoundaryDetector.makeRedactionAnnotations(
            from: pendingPrivacyHits,
            tool: .mosaic,
            mosaicScale: 14.0
        )
        pendingPrivacyHits = []
        hoveredPrivacyHitID = nil
        privacyReviewBar.isHidden = true
        showAndPositionToolbar(animated: false)
        if let qr = detectedQRResult {
            qrPillView.show(result: qr, around: selectionRect, avoidRect: lastDimensionBadgeRect, in: bounds)
        }

        if !items.isEmpty {
            document.addBatch(items)
            selectedAnnotationID = nil
            invalidateRenderCache()
            syncToolbarState()
            flashTransientStatus("已打码 \(items.count) 处 (⌘Z 撤销)", durationMs: 1400)
        }
        needsDisplay = true
    }

    private func cancelPendingPrivacyReview() {
        pendingPrivacyHits = []
        hoveredPrivacyHitID = nil
        privacyReviewBar.isHidden = true
        showAndPositionToolbar(animated: false)
        if let qr = detectedQRResult {
            qrPillView.show(result: qr, around: selectionRect, avoidRect: lastDimensionBadgeRect, in: bounds)
        }
        needsDisplay = true
    }

    private func hitTestPrivacyHitIndex(atViewPoint viewPoint: CGPoint) -> Int? {
        for (idx, hit) in pendingPrivacyHits.enumerated().reversed() {
            let boxInView = hit.localRect.offsetBy(dx: selectionRect.origin.x, dy: selectionRect.origin.y)
            let tagRect = privacyTagRect(for: hit, boxInView: boxInView)
            if boxInView.insetBy(dx: -3, dy: -3).contains(viewPoint) || tagRect.contains(viewPoint) {
                return idx
            }
        }
        return nil
    }

    private func privacyTagRect(for hit: PrivacyHit, boxInView: CGRect) -> CGRect {
        let label = hit.category.displayName
        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let textSize = (label as NSString).size(withAttributes: [.font: font])
        let w = ceil(textSize.width) + 10
        let h: CGFloat = 16
        var y = boxInView.maxY + 2
        if y + h > selectionRect.maxY - 2 {
            y = max(selectionRect.minY + 2, boxInView.maxY - h - 2)
        }
        let x = min(max(boxInView.minX, selectionRect.minX + 2), max(selectionRect.minX + 2, selectionRect.maxX - w - 2))
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }

    // MARK: - Wave 2: Instant Beautify (`B`)

    private func triggerBeautifyPopover() {
        commitActiveTextFieldIfNeeded()
        _ = toolbarView.dismissTransientPopovers()
        if !pendingPrivacyHits.isEmpty {
            cancelPendingPrivacyReview()
        }

        if case .hovering = mode {
            let target = effectiveSelectionRect()
            guard target.width >= 8, target.height >= 8 else { return }
            lockSelection(target)
        }
        guard isSelectionActive() else { return }

        guard let snapshot = makeExportSnapshot(selectionRect: selectionRect, annotations: document.items),
              let rendered = snapshot.render()
        else {
            flashTransientStatus("无法生成美化预览", durationMs: 1000)
            return
        }

        beautifyPopover.present(
            sourceImage: rendered,
            backingScale: snapshot.backingScale,
            selectionRect: selectionRect,
            toolbarRect: toolbarView.mainBarFrameInOverlay,
            in: bounds
        )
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

        let field = InlineAnnotationTextField(frame: CGRect(x: fieldX, y: fieldY, width: initialWidth, height: fieldHeight))
        field.isEditable = true
        field.isSelectable = true
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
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

        addSubview(field, positioned: .below, relativeTo: toolbarView)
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
            beautifyPopover.dismiss()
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
            if !isReannotateMode {
                triggerSwitchToRecord()
            }

        case .smartRedact:
            triggerSmartPrivacyRedact()

        case .beautify:
            triggerBeautifyPopover()

        case .scrollCapture:
            if !isReannotateMode {
                triggerScrollCapture()
            }

        case .pixelRuler:
            if !isReannotateMode {
                togglePixelRulerMode()
            }

        case .autoTrimTight:
            if !isReannotateMode {
                performAutoTrim(mode: .tight)
            }

        case .autoTrimPadded:
            if !isReannotateMode {
                performAutoTrim(mode: .smartPadded)
            }

        case .saveAndCopyPath:
            triggerSaveAndCopyPath()

        case .copyBase64:
            triggerCopyBase64()

        case .save:
            triggerSave()

        case .cancel:
            requestCancelOnce()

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
        guard let capture else { return }
        let frame = capture.screenFrame
        let localPoint = currentMouseLocal ?? {
            let mouse = NSEvent.mouseLocation
            return CGPoint(
                x: mouse.x - frame.origin.x,
                y: mouse.y - frame.origin.y
            )
        }()
        guard bounds.contains(localPoint) else { return }
        let samplePoint = CGPoint(
            x: min(max(localPoint.x, 0), max(0, frame.size.width - 0.5)),
            y: min(max(localPoint.y, 0), max(0, frame.size.height - 0.5))
        )
        guard let color = AnnotationRenderer.pixelColor(
            in: capture.image,
            atLocalPoint: samplePoint,
            screenSize: frame.size,
            backingScale: capture.backingScaleFactor
        ) else {
            return
        }

        let formatted: String
        if magnifierView?.showRGBFormat == true {
            formatted = ColorHistoryStore.rgbString(for: color)
        } else {
            formatted = color.hexString
        }

        ColorHistoryStore.shared.record(color)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(formatted, forType: .string)
        magnifierView?.flashCopiedFeedback(formatted)
        flashTransientStatus("已复制 \(formatted)", durationMs: 1000)
        delegate?.overlayView(self, didCopyColorHex: formatted)
    }

    // MARK: - Wave 3: Instant Pixel Ruler (`R`), Auto QR Decode Pill & Scroll Capture (`L`)

    private func togglePixelRulerMode() {
        if isRulerModeActive {
            exitRulerMode()
            return
        }
        guard !isReannotateMode, boundaryEngine != nil else { return }
        commitActiveTextFieldIfNeeded()
        beautifyPopover.dismiss()
        _ = toolbarView.dismissTransientPopovers()
        if !pendingPrivacyHits.isEmpty {
            cancelPendingPrivacyReview()
        }

        isRulerModeActive = true
        toolbarView.isHidden = true
        qrPillView.hide()
        magnifierView?.isHidden = true

        let frame = logicalScreenFrame
        let rawLocalMouse = currentMouseLocal ?? {
            let pt = NSEvent.mouseLocation
            return CGPoint(x: pt.x - frame.origin.x, y: pt.y - frame.origin.y)
        }()
        let samplePoint: CGPoint
        if bounds.contains(rawLocalMouse) {
            samplePoint = rawLocalMouse
        } else if isSelectionActive() {
            samplePoint = CGPoint(x: selectionRect.midX, y: selectionRect.midY)
        } else {
            samplePoint = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        updateRulerMeasurement(at: samplePoint)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    private func exitRulerMode() {
        guard isRulerModeActive else { return }
        isRulerModeActive = false
        currentRulerMeasurement = nil
        if isSelectionActive() {
            showAndPositionToolbar(animated: false)
            if let qr = detectedQRResult {
                qrPillView.show(result: qr, around: selectionRect, avoidRect: lastDimensionBadgeRect, in: bounds)
            }
            if let mouse = currentMouseLocal {
                updateCursorForSelectedMode(at: mouse)
            }
        } else {
            NSCursor.crosshair.set()
        }
        needsDisplay = true
    }

    private func updateRulerMeasurement(at localPoint: CGPoint) {
        currentRulerMeasurement = boundaryEngine?.measureRuler(at: localPoint)
        needsDisplay = true
    }

    private func copyCurrentRulerMeasurement() {
        guard let m = currentRulerMeasurement else { return }
        let w = Int(m.horizontalSpan.rounded())
        let h = Int(m.verticalSpan.rounded())
        let text = "\(w) × \(h)"
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        flashTransientStatus("已复制间距 \(text)", durationMs: 1100)
    }

    private func triggerScrollCapture() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 16, rect.height >= 16 else { return }
        delegate?.overlayView(self, didRequestScrollCapture: rect)
    }

    private func clearAutoQRState() {
        qrDetectTask?.cancel()
        qrDetectTask = nil
        detectedQRResult = nil
        qrPillView.hide()
    }

    private func scheduleAutoQRScan() {
        clearAutoQRState()
        guard isSelectionActive(),
              selectionRect.width >= 24,
              selectionRect.height >= 24,
              let snapshot = makeExportSnapshot(selectionRect: selectionRect, annotations: []),
              let cropImage = snapshot.render()
        else {
            return
        }

        let capturedSelection = selectionRect
        qrDetectTask = Task { @MainActor [weak self] in
            guard let results = try? await QRCodeDetector.detect(in: cropImage),
                  let first = results.first,
                  !Task.isCancelled,
                  let self,
                  self.isSelectionActive(),
                  self.selectionRect == capturedSelection,
                  !self.isRulerModeActive
            else {
                return
            }
            self.detectedQRResult = first
            let avoidBadge = CompactPillBadge.layoutRect(
                primary: "\(Int((capturedSelection.width * self.backingScaleFactor).rounded())) × \(Int((capturedSelection.height * self.backingScaleFactor).rounded()))",
                secondary: self.transientStatusBadge,
                around: capturedSelection,
                in: self.bounds
            )
            self.qrPillView.show(
                result: first,
                around: capturedSelection,
                avoidRect: avoidBadge,
                in: self.bounds
            )
        }
    }

    private func performAutoTrim(mode trimMode: AutoTrimMode) {
        guard let boundaryEngine else { return }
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
        scheduleAutoQRScan()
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
        scheduleAutoQRScan()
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

    private func triggerSaveAndCopyPath() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestSaveAndCopyPath: rect, annotations: document.items)
    }

    private func triggerCopyBase64() {
        commitActiveTextFieldIfNeeded()
        let rect = effectiveSelectionRect()
        guard rect.width >= 4, rect.height >= 4 else { return }
        delegate?.overlayView(self, didRequestCopyBase64: rect, annotations: document.items)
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

        // 0. Shottr-style Instant Pixel Ruler (`R`) overlay on clean frozen display.
        if isRulerModeActive, let capture {
            ctx.interpolationQuality = .none
            ctx.draw(capture.image, in: bounds)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.12).cgColor)
            ctx.fill(bounds)
            drawPixelRulerOverlay(in: ctx)
            return
        }

        let activeRect = currentHighlightRect()

        // 1. Background image (normal frozen Retina screen vs translucent dimmed desk for Re-Annotate)
        if let capture {
            ctx.interpolationQuality = .none
            ctx.draw(capture.image, in: bounds)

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
        } else if let reannotate = reannotateSourceImage {
            ctx.saveGState()
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.52).cgColor)
            ctx.fill(bounds)
            ctx.restoreGState()

            if let rect = activeRect, rect.width >= 1, rect.height >= 1 {
                ctx.saveGState()
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -8),
                    blur: 26,
                    color: NSColor.black.withAlphaComponent(0.55).cgColor
                )
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fill(rect)
                ctx.restoreGState()

                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.interpolationQuality = .high
                ctx.draw(reannotate, in: rect)
                ctx.restoreGState()
            }
        }

        guard let rect = activeRect, rect.width >= 1, rect.height >= 1 else {
            lastDimensionBadgeRect = .zero
            return
        }

        // 2. Render committed annotations inside selection via SnapCastCore's AnnotationRenderer (WYSIWYG).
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

        // 3. Smart Privacy Redact interactive hit review overlay boxes & clickable category tags.
        if !pendingPrivacyHits.isEmpty {
            drawPendingPrivacyHits(in: ctx, selectionRect: rect)
        }

        // 4. Crisp 1pt Feishu-blue magnetic alignment hairlines during active drag/move/resize.
        if !activeSnapGuides.isEmpty {
            drawSnapGuides(in: ctx)
        }

        // 5. Crisp solid 2px Feishu-blue selection frame.
        ctx.saveGState()
        ctx.setStrokeColor(SnapCastPalette.feishuBlue.cgColor)
        ctx.setLineWidth(SnapCastPalette.selectionBorderWidth)
        ctx.stroke(rect.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()

        // 6. Clean circular 8 resize handles once selection is locked (hidden in Re-Annotate / privacy review).
        if !isReannotateMode && pendingPrivacyHits.isEmpty {
            if case .selected = mode {
                drawResizeHandles(in: ctx, for: rect)
            } else if case .resizingSelection = mode {
                drawResizeHandles(in: ctx, for: rect)
            }
        }

        // 7. Minimalist `W × H` pill (+ brief status badge for cycling, trimming, or privacy scanning).
        let (pxWidth, pxHeight): (Int, Int)
        if let reannotate = reannotateSourceImage {
            pxWidth = reannotate.width
            pxHeight = reannotate.height
        } else {
            pxWidth = max(Int((rect.width * backingScaleFactor).rounded()), 1)
            pxHeight = max(Int((rect.height * backingScaleFactor).rounded()), 1)
        }

        lastDimensionBadgeRect = CompactPillBadge.draw(
            primary: "\(pxWidth) × \(pxHeight)",
            secondary: transientStatusBadge,
            around: rect,
            in: bounds,
            context: ctx
        )
    }

    private func drawPendingPrivacyHits(in ctx: CGContext, selectionRect rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        defer { ctx.restoreGState() }

        let tagFont = NSFont.systemFont(ofSize: 9.5, weight: .semibold)

        for hit in pendingPrivacyHits {
            let box = hit.localRect.offsetBy(dx: rect.origin.x, dy: rect.origin.y)
            let isHovered = (hoveredPrivacyHitID == hit.id)
            let boxPath = CGPath(roundedRect: box, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)

            if hit.isSelected {
                ctx.setFillColor(SnapCastPalette.dangerRed.withAlphaComponent(isHovered ? 0.34 : 0.24).cgColor)
                ctx.addPath(boxPath)
                ctx.fillPath()

                ctx.setStrokeColor(SnapCastPalette.dangerRed.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(isHovered ? 2.0 : 1.5)
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.addPath(boxPath)
                ctx.strokePath()
            } else {
                ctx.setFillColor(NSColor.black.withAlphaComponent(isHovered ? 0.16 : 0.08).cgColor)
                ctx.addPath(boxPath)
                ctx.fillPath()

                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
                ctx.setLineWidth(1.1)
                ctx.setLineDash(phase: 0, lengths: [3.5, 2.5])
                ctx.addPath(boxPath)
                ctx.strokePath()
            }

            // Tiny clickable category chip (`密钥` / `手机号` / `邮箱` / `内网IP` / `二维码`)
            let tagRect = privacyTagRect(for: hit, boxInView: box)
            let tagPath = CGPath(roundedRect: tagRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            let chipFill = hit.isSelected
                ? SnapCastPalette.dangerRed.withAlphaComponent(0.94)
                : NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.78)
            ctx.setFillColor(chipFill.cgColor)
            ctx.addPath(tagPath)
            ctx.fillPath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: tagFont,
                .foregroundColor: NSColor.white.withAlphaComponent(hit.isSelected ? 1.0 : 0.65)
            ]
            let attr = NSAttributedString(string: hit.category.displayName, attributes: attrs)
            let textSize = attr.size()
            attr.draw(at: NSPoint(
                x: tagRect.minX + ((tagRect.width - textSize.width) / 2).rounded(),
                y: tagRect.minY + ((tagRect.height - textSize.height) / 2).rounded()
            ))
        }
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

    private func drawPixelRulerOverlay(in ctx: CGContext) {
        // Subtle top-center mode hint pill
        let hintText = transientStatusBadge ?? "像素测距 · 点击复制尺寸 · R / Esc 退出"
        drawRulerPill(
            text: hintText,
            centeredAt: CGPoint(x: bounds.midX, y: bounds.maxY - 26),
            fill: SnapCastPalette.badgeSurface,
            in: ctx
        )

        guard let m = currentRulerMeasurement else { return }

        let roseRed = NSColor(srgbRed: 1.0, green: 0.176, blue: 0.333, alpha: 0.95)
        let blue = SnapCastPalette.feishuBlue
        let capHalf: CGFloat = 4.5

        ctx.saveGState()

        // Horizontal measurement ray (leftHit <-> rightHit)
        ctx.setStrokeColor(roseRed.cgColor)
        ctx.setLineWidth(1.2)
        ctx.move(to: m.leftHit)
        ctx.addLine(to: m.rightHit)
        // Perpendicular end caps
        ctx.move(to: CGPoint(x: m.leftHit.x, y: m.leftHit.y - capHalf))
        ctx.addLine(to: CGPoint(x: m.leftHit.x, y: m.leftHit.y + capHalf))
        ctx.move(to: CGPoint(x: m.rightHit.x, y: m.rightHit.y - capHalf))
        ctx.addLine(to: CGPoint(x: m.rightHit.x, y: m.rightHit.y + capHalf))
        ctx.strokePath()

        // Vertical measurement ray (bottomHit <-> topHit)
        ctx.setStrokeColor(blue.cgColor)
        ctx.setLineWidth(1.2)
        ctx.move(to: m.bottomHit)
        ctx.addLine(to: m.topHit)
        ctx.move(to: CGPoint(x: m.bottomHit.x - capHalf, y: m.bottomHit.y))
        ctx.addLine(to: CGPoint(x: m.bottomHit.x + capHalf, y: m.bottomHit.y))
        ctx.move(to: CGPoint(x: m.topHit.x - capHalf, y: m.topHit.y))
        ctx.addLine(to: CGPoint(x: m.topHit.x + capHalf, y: m.topHit.y))
        ctx.strokePath()

        // Center origin dot
        let dotRect = CGRect(x: m.origin.x - 2.5, y: m.origin.y - 2.5, width: 5, height: 5)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: dotRect)
        ctx.setStrokeColor(roseRed.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: dotRect)

        ctx.restoreGState()

        // Individual directional distance pills (shown when segment >= 26pt so labels stay clean)
        if m.leftDistance >= 26 {
            drawRulerPill(
                text: "\(Int(m.leftDistance.rounded()))",
                centeredAt: CGPoint(x: (m.leftHit.x + m.origin.x) / 2, y: m.origin.y + 13),
                fill: roseRed.withAlphaComponent(0.92),
                in: ctx
            )
        }
        if m.rightDistance >= 26 {
            drawRulerPill(
                text: "\(Int(m.rightDistance.rounded()))",
                centeredAt: CGPoint(x: (m.rightHit.x + m.origin.x) / 2, y: m.origin.y + 13),
                fill: roseRed.withAlphaComponent(0.92),
                in: ctx
            )
        }
        if m.topDistance >= 26 {
            drawRulerPill(
                text: "\(Int(m.topDistance.rounded()))",
                centeredAt: CGPoint(x: m.origin.x + 22, y: (m.topHit.y + m.origin.y) / 2),
                fill: blue.withAlphaComponent(0.92),
                in: ctx
            )
        }
        if m.bottomDistance >= 26 {
            drawRulerPill(
                text: "\(Int(m.bottomDistance.rounded()))",
                centeredAt: CGPoint(x: m.origin.x + 22, y: (m.bottomHit.y + m.origin.y) / 2),
                fill: blue.withAlphaComponent(0.92),
                in: ctx
            )
        }

        // Combined gap span pill offset cleanly bottom-right (or flipped near screen edge)
        let spanText = "\(Int(m.horizontalSpan.rounded())) × \(Int(m.verticalSpan.rounded()))"
        var pillCenter = CGPoint(x: m.origin.x + 54, y: m.origin.y - 22)
        if pillCenter.x > bounds.maxX - 56 { pillCenter.x = m.origin.x - 54 }
        if pillCenter.y < bounds.minY + 24 { pillCenter.y = m.origin.y + 26 }
        drawRulerPill(
            text: spanText,
            centeredAt: pillCenter,
            fill: SnapCastPalette.badgeSurface,
            in: ctx
        )
    }

    private func drawRulerPill(text: String, centeredAt center: CGPoint, fill: NSColor, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attr.size()
        let padX: CGFloat = 6.5
        let padY: CGFloat = 2.5
        let w = ceil(textSize.width + padX * 2)
        let h = ceil(textSize.height + padY * 2)
        let clampedX = min(max(center.x - w / 2, bounds.minX + 6), bounds.maxX - w - 6)
        let clampedY = min(max(center.y - h / 2, bounds.minY + 6), bounds.maxY - h - 6)
        let pillRect = CGRect(x: clampedX.rounded(), y: clampedY.rounded(), width: w, height: h)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil)

        ctx.saveGState()
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(SnapCastPalette.hairlineBorder.cgColor)
        ctx.setLineWidth(0.5)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        attr.draw(at: NSPoint(x: pillRect.minX + padX, y: pillRect.minY + padY))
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
            let origin = CGPoint(x: item.rect.origin.x + ox, y: item.rect.origin.y + oy)
            let font = NSFont.systemFont(ofSize: item.textFontSize, weight: .bold)
            let shadow = NSShadow()
            shadow.shadowColor = item.color.relativeLuminance < 0.35
                ? NSColor.white.withAlphaComponent(0.75)
                : NSColor.black.withAlphaComponent(0.65)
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
                cachedDraftFilterImage = makeExportSnapshot(
                    selectionRect: selectionRect,
                    annotations: baseItems + [item]
                )?.render()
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
        guard let boundaryEngine else { return }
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
        guard let boundaryEngine else { return }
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
            magnifierView?.isHidden = true
        }
    }

    private func showPrecisionMagnifier(at localPoint: CGPoint) {
        guard let magnifierView else { return }
        magnifierView.isHidden = false
        var avoid: [CGRect] = []
        if let rect = currentHighlightRect(), rect.width >= 1, rect.height >= 1 {
            let pxWidth = max(Int((rect.width * backingScaleFactor).rounded()), 1)
            let pxHeight = max(Int((rect.height * backingScaleFactor).rounded()), 1)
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

    private func setPersistentStatus(_ text: String) {
        transientStatusClearTask?.cancel()
        transientStatusBadge = text
        needsDisplay = true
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
        magnifierView?.isHidden = true
        invalidateRenderCache()
        syncToolbarState()
        showAndPositionToolbar(animated: true)
        scheduleAutoQRScan()
        delegate?.overlayViewDidLockSelection(self)
        needsDisplay = true
    }

    private func resetToHoverMode() {
        cancelActiveTextField()
        cancelPendingTasks()
        pendingPrivacyHits = []
        hoveredPrivacyHitID = nil
        privacyReviewBar.isHidden = true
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
        boundaryEngine?.resetMagneticStickyState()
        cachedSelectionImage = nil
        cachedSelectionItems = []
        cachedDraftFilterImage = nil
        toolbarView.isHidden = true
        magnifierView?.isHidden = true
        delegate?.overlayViewDidClearSelection(self)

        let frame = logicalScreenFrame
        let localMouse = currentMouseLocal ?? {
            let pt = NSEvent.mouseLocation
            return CGPoint(x: pt.x - frame.origin.x, y: pt.y - frame.origin.y)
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
                cachedSelectionImage = makeExportSnapshot(
                    selectionRect: selectionRect,
                    annotations: filtered
                )?.render()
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
        cachedSelectionImage = makeExportSnapshot(
            selectionRect: selectionRect,
            annotations: renderItems
        )?.render()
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
        if toolbarView.containsInteractivePoint(localPoint) || qrPillView.containsInteractivePoint(localPoint) {
            NSCursor.arrow.set()
            return
        }
        if !isReannotateMode, let handle = hitTestResizeHandle(at: localPoint) {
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
            } else if !isReannotateMode {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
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
