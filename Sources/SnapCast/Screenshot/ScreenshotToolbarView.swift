import AppKit
import SnapCastCore

/// Actions emitted by `ScreenshotToolbarView`.
public enum ScreenshotToolbarAction: Sendable {
    case selectTool(AnnotationTool)
    case selectColor(RGBAColor)
    case selectLineWidth(CGFloat)
    case undo
    case redo
    case pin
    case ocr
    case switchToRecord
    case smartRedact
    case beautify
    case scrollCapture
    case pixelRuler
    case autoTrimTight
    case autoTrimPadded
    case saveAndCopyPath
    case copyBase64
    case save
    case cancel
    case finishCopy
}

/// Non-focus-stealing crisp SF Symbol icon button with subtle Feishu hover and active tint states.
@MainActor
private final class ToolbarIconButton: NSView {
    private var symbolName: String
    private let hoverTintAccent: NSColor?
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected { needsDisplay = true }
        }
    }

    var isEnabled: Bool = true {
        didSet {
            if oldValue != isEnabled { needsDisplay = true }
        }
    }

    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }

    private var trackingAreaRef: NSTrackingArea?

    init(
        symbolName: String,
        tooltip: String,
        hoverTintAccent: NSColor? = nil,
        action: @escaping () -> Void
    ) {
        self.symbolName = symbolName
        self.hoverTintAccent = hoverTintAccent
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

    func updateSymbol(_ newSymbol: String, tooltip: String? = nil) {
        if symbolName != newSymbol {
            symbolName = newSymbol
            needsDisplay = true
        }
        if let tooltip {
            self.toolTip = tooltip
        }
    }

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
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        actionHandler()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pillRect = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)

        if isSelected {
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        } else if isHovered && isEnabled {
            ctx.setFillColor(SnapCastPalette.hoverPillFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let iconColor: NSColor
        if !isEnabled {
            iconColor = SnapCastPalette.iconDisabled
        } else if isSelected {
            iconColor = SnapCastPalette.feishuBlueActiveIcon
        } else if isHovered, let accent = hoverTintAccent {
            iconColor = accent
        } else {
            iconColor = SnapCastPalette.iconPrimary
        }

        guard let tinted = SnapCastPalette.tintedSymbol(
            symbolName,
            pointSize: 13.5,
            weight: isSelected ? .semibold : .medium,
            color: iconColor,
            accessibilityDescription: toolTip
        ) else {
            return
        }

        let drawRect = CGRect(
            x: ((bounds.width - tinted.size.width) / 2).rounded(),
            y: ((bounds.height - tinted.size.height) / 2).rounded(),
            width: tinted.size.width,
            height: tinted.size.height
        )
        tinted.draw(in: drawRect)
    }
}

/// Primary Feishu-blue icon-only Checkmark pill button (`34×28pt`, zero verbose text).
@MainActor
private final class PrimaryCheckButton: NSView {
    private let actionHandler: () -> Void
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(tooltip: String, action: @escaping () -> Void) {
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 34, height: 28))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pillRect = bounds.insetBy(dx: 0.5, dy: 1)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        let fill = isHovered ? SnapCastPalette.feishuBlueHover : SnapCastPalette.feishuBlue
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        guard let check = SnapCastPalette.tintedSymbol(
            "checkmark",
            pointSize: 13.5,
            weight: .bold,
            color: .white,
            accessibilityDescription: toolTip
        ) else {
            return
        }
        let drawRect = CGRect(
            x: ((bounds.width - check.size.width) / 2).rounded(),
            y: ((bounds.height - check.size.height) / 2).rounded(),
            width: check.size.width,
            height: check.size.height
        )
        check.draw(in: drawRect)
    }
}

/// Stroke / size / intensity selector dot button (`2pt` / `4pt` / `7pt`).
@MainActor
private final class StrokeDotButton: NSView {
    let strokeWidth: CGFloat
    private let dotDiameter: CGFloat
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected { needsDisplay = true }
        }
    }
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(strokeWidth: CGFloat, dotDiameter: CGFloat, tooltip: String, action: @escaping () -> Void) {
        self.strokeWidth = strokeWidth
        self.dotDiameter = dotDiameter
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isSelected {
            let bgPath = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
        } else if isHovered {
            let bgPath = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.setFillColor(SnapCastPalette.hoverPillFill.cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
        }

        let dotRect = CGRect(
            x: (bounds.width - dotDiameter) / 2,
            y: (bounds.height - dotDiameter) / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        let dotColor = isSelected ? SnapCastPalette.feishuBlueActiveIcon : NSColor.white.withAlphaComponent(0.88)
        ctx.setFillColor(dotColor.cgColor)
        ctx.fillEllipse(in: dotRect)
    }
}

/// Circular swatch button bound to one of the curated 6 Feishu annotation colors.
@MainActor
private final class ColorSwatchButton: NSView {
    let color: RGBAColor
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected { needsDisplay = true }
        }
    }
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(color: RGBAColor, action: @escaping () -> Void) {
        self.color = color
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        self.toolTip = color.hexString
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if isSelected {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 2, dy: 2))
        } else if isHovered {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.50).cgColor)
            ctx.setLineWidth(1.1)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 2, dy: 2))
        }

        let swatchRect = bounds.insetBy(dx: 4.5, dy: 4.5)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: swatchRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(color.relativeLuminance < 0.25 ? 0.35 : 0.12).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokeEllipse(in: swatchRect)
    }
}

/// Compact pill segment button used inside the Privacy Brush (`马赛克 | 模糊`) popover.
@MainActor
private final class PrivacyModeChip: NSView {
    private let title: String
    private let symbolName: String
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected { needsDisplay = true }
        }
    }
    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, symbolName: String, tooltip: String, width: CGFloat, action: @escaping () -> Void) {
        self.title = title
        self.symbolName = symbolName
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 24))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pillRect = bounds.insetBy(dx: 0.5, dy: 1)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)

        if isSelected {
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        } else if isHovered {
            ctx.setFillColor(SnapCastPalette.hoverPillFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let color = isSelected ? SnapCastPalette.feishuBlueActiveIcon : SnapCastPalette.iconPrimary
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: isSelected ? .semibold : .medium),
            .foregroundColor: color
        ]
        let label = NSAttributedString(string: title, attributes: attrs)
        let textSize = label.size()

        if let icon = SnapCastPalette.tintedSymbol(symbolName, pointSize: 11, weight: .medium, color: color) {
            let totalWidth = icon.size.width + 4 + textSize.width
            let startX = ((bounds.width - totalWidth) / 2).rounded()
            let iconY = ((bounds.height - icon.size.height) / 2).rounded()
            let textY = ((bounds.height - textSize.height) / 2).rounded()
            icon.draw(in: CGRect(x: startX, y: iconY, width: icon.size.width, height: icon.size.height))
            label.draw(at: NSPoint(x: startX + icon.size.width + 4, y: textY))
        } else {
            label.draw(at: NSPoint(
                x: ((bounds.width - textSize.width) / 2).rounded(),
                y: ((bounds.height - textSize.height) / 2).rounded()
            ))
        }
    }
}

/// Hoverable row inside the `wand.and.stars` Quick-Actions progressive-disclosure popover.
@MainActor
private final class QuickActionMenuRow: NSView {
    private let symbolName: String
    private let title: String
    private let shortcutLabel: String
    private let actionHandler: () -> Void

    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(
        symbolName: String,
        title: String,
        shortcutLabel: String,
        width: CGFloat,
        action: @escaping () -> Void
    ) {
        self.symbolName = symbolName
        self.title = title
        self.shortcutLabel = shortcutLabel
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 30))
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isHovered {
            let path = CGPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let iconColor = isHovered ? SnapCastPalette.feishuBlueActiveIcon : SnapCastPalette.iconPrimary
        if let icon = SnapCastPalette.tintedSymbol(symbolName, pointSize: 12.5, weight: .medium, color: iconColor) {
            let iconY = ((bounds.height - icon.size.height) / 2).rounded()
            icon.draw(in: CGRect(x: 12, y: iconY, width: icon.size.width, height: icon.size.height))
        }

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94)
        ]
        let titleAttr = NSAttributedString(string: title, attributes: titleAttrs)
        let titleSize = titleAttr.size()
        titleAttr.draw(at: NSPoint(x: 34, y: ((bounds.height - titleSize.height) / 2).rounded()))

        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.45)
        ]
        let keyAttr = NSAttributedString(string: shortcutLabel, attributes: keyAttrs)
        let keySize = keyAttr.size()
        keyAttr.draw(at: NSPoint(
            x: bounds.width - keySize.width - 12,
            y: ((bounds.height - keySize.height) / 2).rounded()
        ))
    }
}

/// Subtle pointer triangle connecting a detached floating popover back to its anchor tool button.
@MainActor
private final class PopoverCaretView: NSView {
    var pointsUp: Bool = true {
        didSet {
            if oldValue != pointsUp { needsDisplay = true }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let path = CGMutablePath()
        if pointsUp {
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: bounds.midX, y: bounds.maxY))
            path.addLine(to: CGPoint(x: bounds.maxX, y: 0))
        } else {
            path.move(to: CGPoint(x: 0, y: bounds.maxY))
            path.addLine(to: CGPoint(x: bounds.midX, y: 0))
            path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
        }
        path.closeSubpath()
        ctx.setFillColor(SnapCastPalette.badgeSurface.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// Feishu-faithful icon-only frosted glass toolbar (`38pt` tall) with detached, tool-anchored
/// contextual style popover (`32pt` tall, zero main-bar jitter) and progressive-disclosure
/// `wand.and.stars` quick-actions popover.
///
/// Covers its parent overlay bounds transparently and only intercepts hits inside visible
/// floating capsules so popovers can anchor freely without ever resizing or shifting the main bar.
@MainActor
public final class ScreenshotToolbarView: NSView {
    public var onAction: ((ScreenshotToolbarAction) -> Void)?

    private let mainCapsule = GlassCapsuleView(cornerRadius: 10)
    private let drawStyleCapsule = GlassCapsuleView(cornerRadius: 9)
    private let privacyStyleCapsule = GlassCapsuleView(cornerRadius: 9)
    private let magicMenuCapsule = GlassCapsuleView(cornerRadius: 10)
    private let caretView = PopoverCaretView(frame: CGRect(x: 0, y: 0, width: 10, height: 5))

    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var privacyToolButton: ToolbarIconButton!
    private var undoButton: ToolbarIconButton!
    private var redoButton: ToolbarIconButton!
    private var magicButton: ToolbarIconButton!

    private var drawStrokeButtons: [StrokeDotButton] = []
    private var drawColorButtons: [ColorSwatchButton] = []
    private var privacyStrokeButtons: [StrokeDotButton] = []
    private var mosaicModeChip: PrivacyModeChip!
    private var blurModeChip: PrivacyModeChip!

    private var activeTool: AnnotationTool = .select
    private var lastPrivacyTool: AnnotationTool = .mosaic
    private var activeColor: RGBAColor = SnapCastPalette.curatedColors[0]
    private var activeLineWidth: CGFloat = 4.0
    private var isMagicMenuOpen: Bool = false

    private var lastSelectionRect: CGRect = .zero
    private var lastContainerBounds: CGRect = .zero

    private let mainBarHeight: CGFloat = 38
    private let styleBarHeight: CGFloat = 32
    private let popoverGap: CGFloat = 6

    private var mainBarWidth: CGFloat = 526
    private var drawStyleWidth: CGFloat = 236
    private var privacyStyleWidth: CGFloat = 236
    private let magicMenuWidth: CGFloat = 224
    private let magicMenuHeight: CGFloat = 270

    /// Current frame of the primary `38pt` glass toolbar pill in overlay coordinates.
    public var mainBarFrameInOverlay: CGRect {
        mainCapsule.frame
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        addSubview(mainCapsule)
        addSubview(drawStyleCapsule)
        addSubview(privacyStyleCapsule)
        addSubview(magicMenuCapsule)
        addSubview(caretView)

        buildMainBar()
        buildDrawStyleBar()
        buildPrivacyStyleBar()
        buildMagicMenu()

        drawStyleCapsule.isHidden = true
        privacyStyleCapsule.isHidden = true
        magicMenuCapsule.isHidden = true
        caretView.isHidden = true

        updateState(
            tool: .select,
            color: activeColor,
            lineWidth: activeLineWidth,
            canUndo: false,
            canRedo: false
        )
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }
    public override var acceptsFirstResponder: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        for candidate in [magicMenuCapsule, drawStyleCapsule, privacyStyleCapsule, mainCapsule] {
            guard !candidate.isHidden, candidate.frame.contains(point) else { continue }
            let local = candidate.convert(point, from: self)
            if let hit = candidate.hitTest(local) {
                return hit
            }
            return candidate
        }
        return nil
    }

    /// Returns `true` when `pointInOverlay` lies inside any visible toolbar or popover capsule.
    public func containsInteractivePoint(_ pointInOverlay: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let local = convert(pointInOverlay, from: superview)
        for candidate in [mainCapsule, drawStyleCapsule, privacyStyleCapsule, magicMenuCapsule] {
            if !candidate.isHidden && candidate.frame.contains(local) {
                return true
            }
        }
        return false
    }

    /// Closes the transient `wand.and.stars` popover if open. Returns `true` if it was open.
    @discardableResult
    public func dismissTransientPopovers() -> Bool {
        guard isMagicMenuOpen else { return false }
        isMagicMenuOpen = false
        magicButton.isSelected = false
        magicMenuCapsule.isHidden = true
        repositionDetachedPopover()
        return true
    }

    public func updateState(
        tool: AnnotationTool,
        color: RGBAColor,
        lineWidth: CGFloat,
        canUndo: Bool,
        canRedo: Bool
    ) {
        activeTool = tool
        if tool == .mosaic || tool == .blur {
            lastPrivacyTool = tool
        }
        activeColor = color
        activeLineWidth = lineWidth

        for (candidate, button) in toolButtons {
            button.isSelected = (candidate == tool)
        }

        let privacyActive = (tool == .mosaic || tool == .blur)
        privacyToolButton.isSelected = privacyActive
        privacyToolButton.updateSymbol(
            lastPrivacyTool == .blur ? "drop.halffull" : "squareshape.split.3x3",
            tooltip: lastPrivacyTool == .blur ? "高斯模糊 / 马赛克 (7)" : "马赛克 / 高斯模糊 (7)"
        )

        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo

        for strokeBtn in drawStrokeButtons {
            strokeBtn.isSelected = abs(strokeBtn.strokeWidth - lineWidth) < 0.5
        }
        for strokeBtn in privacyStrokeButtons {
            strokeBtn.isSelected = abs(strokeBtn.strokeWidth - lineWidth) < 0.5
        }
        for colorBtn in drawColorButtons {
            colorBtn.isSelected = (colorBtn.color == color)
        }

        mosaicModeChip.isSelected = (tool == .mosaic || (tool != .blur && lastPrivacyTool == .mosaic))
        blurModeChip.isSelected = (tool == .blur)

        if tool != .select && isMagicMenuOpen {
            isMagicMenuOpen = false
            magicButton.isSelected = false
        }

        syncPopoverVisibility()
        if !lastContainerBounds.isEmpty {
            repositionDetachedPopover()
        }
    }

    /// Anchors the main glass pill cleanly below (or above / inside bottom of) `selectionRect`,
    /// keeping `mainCapsule` completely stationary whenever style/quick popovers open or close.
    public func position(around selectionRect: CGRect, in containerBounds: CGRect) {
        lastSelectionRect = selectionRect
        lastContainerBounds = containerBounds
        frame = containerBounds

        let gap: CGFloat = 8
        let edgeMargin: CGFloat = 10

        var mainX = selectionRect.maxX - mainBarWidth
        if mainX < containerBounds.minX + edgeMargin {
            mainX = max(containerBounds.minX + edgeMargin, selectionRect.minX)
        }
        mainX = min(mainX, containerBounds.maxX - mainBarWidth - edgeMargin)
        mainX = max(mainX, containerBounds.minX + edgeMargin)

        let mainY: CGFloat
        if selectionRect.minY - gap - mainBarHeight >= containerBounds.minY + edgeMargin {
            mainY = selectionRect.minY - gap - mainBarHeight
        } else if selectionRect.maxY + gap + mainBarHeight <= containerBounds.maxY - edgeMargin {
            mainY = selectionRect.maxY + gap
        } else {
            mainY = max(containerBounds.minY + 14, selectionRect.minY + 14)
        }

        mainCapsule.frame = CGRect(
            x: mainX.rounded(),
            y: mainY.rounded(),
            width: mainBarWidth,
            height: mainBarHeight
        )
        repositionDetachedPopover()
    }

    /// Gently fades the toolbar in when selection locks.
    public func revealAnimated() {
        isHidden = false
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }
    }

    // MARK: - Detached Popover Positioning

    private func syncPopoverVisibility() {
        let showPrivacy = !isMagicMenuOpen && (activeTool == .mosaic || activeTool == .blur)
        let showDrawStyle = !isMagicMenuOpen && (activeTool != .select && !showPrivacy)

        drawStyleCapsule.isHidden = !showDrawStyle
        privacyStyleCapsule.isHidden = !showPrivacy
        magicMenuCapsule.isHidden = !isMagicMenuOpen
    }

    private func repositionDetachedPopover() {
        syncPopoverVisibility()

        let activePopover: GlassCapsuleView?
        let anchorButton: NSView?
        let popoverSize: CGSize

        if isMagicMenuOpen {
            activePopover = magicMenuCapsule
            anchorButton = magicButton
            popoverSize = CGSize(width: magicMenuWidth, height: magicMenuHeight)
        } else if activeTool == .mosaic || activeTool == .blur {
            activePopover = privacyStyleCapsule
            anchorButton = privacyToolButton
            popoverSize = CGSize(width: privacyStyleWidth, height: styleBarHeight)
        } else if activeTool != .select {
            activePopover = drawStyleCapsule
            anchorButton = toolButtons[activeTool]
            popoverSize = CGSize(width: drawStyleWidth, height: styleBarHeight)
        } else {
            activePopover = nil
            anchorButton = nil
            popoverSize = .zero
        }

        guard let popover = activePopover, let anchor = anchorButton else {
            caretView.isHidden = true
            return
        }

        let edgeMargin: CGFloat = 10
        let anchorCenterInMain = anchor.frame.midX
        let anchorMidX = mainCapsule.frame.minX + anchorCenterInMain

        var popX = anchorMidX - popoverSize.width / 2
        popX = min(popX, lastContainerBounds.maxX - popoverSize.width - edgeMargin)
        popX = max(popX, lastContainerBounds.minX + edgeMargin)

        let mainFrame = mainCapsule.frame
        let belowY = mainFrame.minY - popoverGap - popoverSize.height
        let aboveY = mainFrame.maxY + popoverGap

        let placeBelow: Bool
        if belowY >= lastContainerBounds.minY + edgeMargin {
            placeBelow = true
        } else if aboveY + popoverSize.height <= lastContainerBounds.maxY - edgeMargin {
            placeBelow = false
        } else {
            placeBelow = (mainFrame.minY - lastContainerBounds.minY) >= (lastContainerBounds.maxY - mainFrame.maxY)
        }

        let popY = placeBelow ? belowY : aboveY
        popover.frame = CGRect(
            x: popX.rounded(),
            y: popY.rounded(),
            width: popoverSize.width,
            height: popoverSize.height
        )

        // Position pointer caret cleanly centered on the anchor button inside popover horizontal bounds.
        let caretW: CGFloat = 10
        let caretH: CGFloat = 5
        let clampedCaretMidX = min(max(anchorMidX, popover.frame.minX + 12), popover.frame.maxX - 12)
        caretView.pointsUp = placeBelow
        caretView.frame = CGRect(
            x: (clampedCaretMidX - caretW / 2).rounded(),
            y: placeBelow ? popover.frame.maxY : (popover.frame.minY - caretH),
            width: caretW,
            height: caretH
        )
        caretView.isHidden = false
    }

    // MARK: - Bar Construction

    private func buildMainBar() {
        var cursorX: CGFloat = 6
        let yOffset: CGFloat = (mainBarHeight - 28) / 2
        let spacing: CGFloat = 2

        // Group 1: 6 vector drawing tools + 1 unified privacy brush (no redundant .select button!)
        let vectorTools: [(AnnotationTool, String, String)] = [
            (.rect, "rectangle", "矩形 (1)"),
            (.ellipse, "circle", "椭圆 (2)"),
            (.arrow, "arrow.up.right", "箭头 (3)"),
            (.pen, "pencil.tip", "画笔 (4)"),
            (.text, "textformat", "文字 (5)"),
            (.stepNumber, "1.circle", "序号标记 (6)")
        ]

        for (tool, symbol, tip) in vectorTools {
            let btn = ToolbarIconButton(symbolName: symbol, tooltip: tip) { [weak self] in
                guard let self else { return }
                let targetTool: AnnotationTool = (self.activeTool == tool) ? .select : tool
                self.onAction?(.selectTool(targetTool))
            }
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
            mainCapsule.addContentSubview(btn)
            toolButtons[tool] = btn
            cursorX += 28 + spacing
        }

        privacyToolButton = ToolbarIconButton(
            symbolName: "squareshape.split.3x3",
            tooltip: "马赛克 / 高斯模糊 (7)"
        ) { [weak self] in
            guard let self else { return }
            if self.activeTool == .mosaic || self.activeTool == .blur {
                self.onAction?(.selectTool(.select))
            } else {
                self.onAction?(.selectTool(self.lastPrivacyTool))
            }
        }
        privacyToolButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(privacyToolButton)
        cursorX += 28

        // Group 2: Undo / Redo
        cursorX = addDivider(to: mainCapsule, atX: cursorX + 5, height: 18, barHeight: mainBarHeight)

        undoButton = ToolbarIconButton(symbolName: "arrow.uturn.backward", tooltip: "撤销 (⌘Z)") { [weak self] in
            self?.onAction?(.undo)
        }
        undoButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(undoButton)
        cursorX += 28 + spacing

        redoButton = ToolbarIconButton(symbolName: "arrow.uturn.forward", tooltip: "重做 (⌘⇧Z)") { [weak self] in
            self?.onAction?(.redo)
        }
        redoButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(redoButton)
        cursorX += 28

        // Group 3: Pin, OCR, Record-This-Area, Beyond-Feishu Quick Actions (✨)
        cursorX = addDivider(to: mainCapsule, atX: cursorX + 5, height: 18, barHeight: mainBarHeight)

        let superActions: [(String, String, NSColor?, ScreenshotToolbarAction)] = [
            ("pin", "贴图到屏幕 (P)", nil, .pin),
            ("text.viewfinder", "识别文字 OCR (O)", nil, .ocr),
            ("record.circle", "录制此区域 (V)", SnapCastPalette.dangerRed, .switchToRecord)
        ]

        for (symbol, tip, hoverTint, action) in superActions {
            let btn = ToolbarIconButton(symbolName: symbol, tooltip: tip, hoverTintAccent: hoverTint) { [weak self] in
                self?.onAction?(action)
            }
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
            mainCapsule.addContentSubview(btn)
            cursorX += 28 + spacing
        }

        magicButton = ToolbarIconButton(
            symbolName: "wand.and.stars",
            tooltip: "智能工具 · 脱敏 (D) / 美化 (B) / 长截图 (L) / 测距 (R)",
            hoverTintAccent: SnapCastPalette.feishuBlueActiveIcon
        ) { [weak self] in
            guard let self else { return }
            self.isMagicMenuOpen.toggle()
            self.magicButton.isSelected = self.isMagicMenuOpen
            self.repositionDetachedPopover()
        }
        magicButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(magicButton)
        cursorX += 28

        // Group 4: Save, Cancel, Primary Check-Copy
        cursorX = addDivider(to: mainCapsule, atX: cursorX + 5, height: 18, barHeight: mainBarHeight)

        let saveBtn = ToolbarIconButton(symbolName: "square.and.arrow.down", tooltip: "保存 PNG (⌘S)") { [weak self] in
            self?.onAction?(.save)
        }
        saveBtn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(saveBtn)
        cursorX += 28 + spacing

        let cancelBtn = ToolbarIconButton(
            symbolName: "xmark",
            tooltip: "取消 (Esc)",
            hoverTintAccent: SnapCastPalette.dangerRed
        ) { [weak self] in
            self?.onAction?(.cancel)
        }
        cancelBtn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addContentSubview(cancelBtn)
        cursorX += 28 + 5

        let doneBtn = PrimaryCheckButton(tooltip: "复制并完成 (Enter / 双击)") { [weak self] in
            self?.onAction?(.finishCopy)
        }
        doneBtn.frame = CGRect(x: cursorX, y: yOffset, width: 34, height: 28)
        mainCapsule.addContentSubview(doneBtn)
        cursorX += 34 + 6

        mainBarWidth = cursorX
        mainCapsule.frame = CGRect(x: 0, y: 0, width: mainBarWidth, height: mainBarHeight)
    }

    private func buildDrawStyleBar() {
        var cursorX: CGFloat = 6
        let strokeY: CGFloat = (styleBarHeight - 24) / 2
        let swatchY: CGFloat = (styleBarHeight - 22) / 2

        let strokeSpecs: [(CGFloat, CGFloat, String)] = [
            (2.0, 5.0, "细 (2pt)"),
            (4.0, 8.0, "中 (4pt)"),
            (7.0, 11.5, "粗 (7pt)")
        ]

        for (width, dot, tip) in strokeSpecs {
            let btn = StrokeDotButton(strokeWidth: width, dotDiameter: dot, tooltip: tip) { [weak self] in
                self?.onAction?(.selectLineWidth(width))
            }
            btn.frame = CGRect(x: cursorX, y: strokeY, width: 24, height: 24)
            drawStyleCapsule.addContentSubview(btn)
            drawStrokeButtons.append(btn)
            cursorX += 25
        }

        cursorX = addDivider(to: drawStyleCapsule, atX: cursorX + 4, height: 15, barHeight: styleBarHeight)

        for swatchColor in SnapCastPalette.curatedColors {
            let btn = ColorSwatchButton(color: swatchColor) { [weak self] in
                self?.onAction?(.selectColor(swatchColor))
            }
            btn.frame = CGRect(x: cursorX, y: swatchY, width: 22, height: 22)
            drawStyleCapsule.addContentSubview(btn)
            drawColorButtons.append(btn)
            cursorX += 23
        }

        cursorX += 5
        drawStyleWidth = cursorX
        drawStyleCapsule.frame = CGRect(x: 0, y: 0, width: drawStyleWidth, height: styleBarHeight)
    }

    private func buildPrivacyStyleBar() {
        var cursorX: CGFloat = 6
        let itemY: CGFloat = (styleBarHeight - 24) / 2

        mosaicModeChip = PrivacyModeChip(
            title: "马赛克",
            symbolName: "squareshape.split.3x3",
            tooltip: "像素马赛克",
            width: 66
        ) { [weak self] in
            self?.lastPrivacyTool = .mosaic
            self?.onAction?(.selectTool(.mosaic))
        }
        mosaicModeChip.frame = CGRect(x: cursorX, y: itemY, width: 66, height: 24)
        privacyStyleCapsule.addContentSubview(mosaicModeChip)
        cursorX += 68

        blurModeChip = PrivacyModeChip(
            title: "模糊",
            symbolName: "drop.halffull",
            tooltip: "高斯模糊",
            width: 56
        ) { [weak self] in
            self?.lastPrivacyTool = .blur
            self?.onAction?(.selectTool(.blur))
        }
        blurModeChip.frame = CGRect(x: cursorX, y: itemY, width: 56, height: 24)
        privacyStyleCapsule.addContentSubview(blurModeChip)
        cursorX += 56

        cursorX = addDivider(to: privacyStyleCapsule, atX: cursorX + 5, height: 15, barHeight: styleBarHeight)

        let intensitySpecs: [(CGFloat, CGFloat, String)] = [
            (2.0, 5.0, "轻度"),
            (4.0, 8.0, "中度"),
            (7.0, 11.5, "重度")
        ]

        for (width, dot, tip) in intensitySpecs {
            let btn = StrokeDotButton(strokeWidth: width, dotDiameter: dot, tooltip: tip) { [weak self] in
                self?.onAction?(.selectLineWidth(width))
            }
            btn.frame = CGRect(x: cursorX, y: itemY, width: 24, height: 24)
            privacyStyleCapsule.addContentSubview(btn)
            privacyStrokeButtons.append(btn)
            cursorX += 25
        }

        cursorX += 5
        privacyStyleWidth = cursorX
        privacyStyleCapsule.frame = CGRect(x: 0, y: 0, width: privacyStyleWidth, height: styleBarHeight)
    }

    private func buildMagicMenu() {
        // AppKit coordinates: y grows upward from bottom (6pt) to top.
        var cursorY: CGFloat = 6

        let copyBase64Row = QuickActionMenuRow(
            symbolName: "chevron.left.forwardslash.chevron.right",
            title: "复制 Base64",
            shortcutLabel: "",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.copyBase64)
        }
        copyBase64Row.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(copyBase64Row)
        cursorY += 30

        let copyPathRow = QuickActionMenuRow(
            symbolName: "link",
            title: "保存并复制路径",
            shortcutLabel: "⇧↩",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.saveAndCopyPath)
        }
        copyPathRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(copyPathRow)
        cursorY += 30

        cursorY = addHorizontalDivider(to: magicMenuCapsule, atY: cursorY, width: magicMenuWidth)

        let paddedRow = QuickActionMenuRow(
            symbolName: "square.dashed",
            title: "均等留白 (+16pt)",
            shortcutLabel: "⇧T",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.autoTrimPadded)
        }
        paddedRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(paddedRow)
        cursorY += 30

        let tightRow = QuickActionMenuRow(
            symbolName: "crop",
            title: "自动裁白边",
            shortcutLabel: "T",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.autoTrimTight)
        }
        tightRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(tightRow)
        cursorY += 30

        cursorY = addHorizontalDivider(to: magicMenuCapsule, atY: cursorY, width: magicMenuWidth)

        let pixelRulerRow = QuickActionMenuRow(
            symbolName: "ruler",
            title: "像素测距",
            shortcutLabel: "R",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.pixelRuler)
        }
        pixelRulerRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(pixelRulerRow)
        cursorY += 30

        let scrollCaptureRow = QuickActionMenuRow(
            symbolName: "arrow.up.and.down.text.horizontal",
            title: "滚动长截图",
            shortcutLabel: "L",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.scrollCapture)
        }
        scrollCaptureRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(scrollCaptureRow)
        cursorY += 30

        let beautifyRow = QuickActionMenuRow(
            symbolName: "sparkles.rectangle.stack",
            title: "美化背景",
            shortcutLabel: "B",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.beautify)
        }
        beautifyRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(beautifyRow)
        cursorY += 30

        let smartRedactRow = QuickActionMenuRow(
            symbolName: "shield.lefthalf.filled",
            title: "智能脱敏",
            shortcutLabel: "D",
            width: magicMenuWidth
        ) { [weak self] in
            self?.dismissTransientPopovers()
            self?.onAction?(.smartRedact)
        }
        smartRedactRow.frame = CGRect(x: 0, y: cursorY, width: magicMenuWidth, height: 30)
        magicMenuCapsule.addContentSubview(smartRedactRow)
        cursorY += 30 + 6

        magicMenuCapsule.frame = CGRect(x: 0, y: 0, width: magicMenuWidth, height: cursorY)
    }

    private func addHorizontalDivider(to container: GlassCapsuleView, atY y: CGFloat, width: CGFloat) -> CGFloat {
        let divider = NSView(frame: CGRect(x: 10, y: y + 4, width: width - 20, height: 1))
        divider.wantsLayer = true
        divider.layer?.backgroundColor = SnapCastPalette.dividerColor.cgColor
        container.addContentSubview(divider)
        return y + 9
    }

    private func addDivider(to container: GlassCapsuleView, atX x: CGFloat, height: CGFloat, barHeight: CGFloat) -> CGFloat {
        let divider = NSView(frame: CGRect(x: x, y: (barHeight - height) / 2, width: 1, height: height))
        divider.wantsLayer = true
        divider.layer?.backgroundColor = SnapCastPalette.dividerColor.cgColor
        container.addContentSubview(divider)
        return x + 6
    }
}
