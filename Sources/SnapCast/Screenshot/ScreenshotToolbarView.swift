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
    case save
    case cancel
    case finishCopy
}

/// Non-focus-stealing icon button with smooth hover and active pill states.
@MainActor
private final class ToolbarIconButton: NSView {
    private let symbolName: String
    private let tintAccent: NSColor?
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet { needsDisplay = true }
    }

    var isEnabled: Bool = true {
        didSet { needsDisplay = true }
    }

    private var isHovered: Bool = false {
        didSet { needsDisplay = true }
    }

    private var trackingAreaRef: NSTrackingArea?

    init(symbolName: String, tooltip: String, tintAccent: NSColor? = nil, action: @escaping () -> Void) {
        self.symbolName = symbolName
        self.tintAccent = tintAccent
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
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

        if isSelected {
            ctx.setFillColor(NSColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 0.92).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        } else if isHovered && isEnabled {
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        guard let baseImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
            .withSymbolConfiguration(symbolConfig)
        else {
            return
        }

        let iconColor: NSColor
        if !isEnabled {
            iconColor = NSColor.white.withAlphaComponent(0.28)
        } else if isSelected {
            iconColor = .white
        } else if let accent = tintAccent {
            iconColor = accent
        } else {
            iconColor = NSColor.white.withAlphaComponent(0.90)
        }

        let tinted = NSImage(size: baseImage.size, flipped: false) { rect in
            baseImage.draw(in: rect)
            iconColor.set()
            rect.fill(using: .sourceAtop)
            return true
        }

        let drawRect = CGRect(
            x: ((bounds.width - baseImage.size.width) / 2).rounded(),
            y: ((bounds.height - baseImage.size.height) / 2).rounded(),
            width: baseImage.size.width,
            height: baseImage.size.height
        )
        tinted.draw(in: drawRect)
    }
}

/// Primary Feishu-style blue "完成" (Copy & Done) pill button.
@MainActor
private final class PrimaryDoneButton: NSView {
    private let actionHandler: () -> Void
    private var isHovered: Bool = false {
        didSet { needsDisplay = true }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(tooltip: String, action: @escaping () -> Void) {
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 64, height: 28))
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

    override func mouseDown(with event: NSEvent) {
        actionHandler()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pillRect = bounds.insetBy(dx: 0.5, dy: 1)
        let path = CGPath(roundedRect: pillRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        let fillColor = isHovered
            ? NSColor(srgbRed: 0.27, green: 0.51, blue: 1.0, alpha: 1.0)
            : NSColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1.0)
        ctx.setFillColor(fillColor.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let label = NSAttributedString(string: "✓ 完成", attributes: attrs)
        let size = label.size()
        label.draw(at: NSPoint(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded()
        ))
    }
}

/// Stroke width selector dot button (2pt / 4pt / 7pt).
@MainActor
private final class StrokeWidthButton: NSView {
    let strokeWidth: CGFloat
    private let dotDiameter: CGFloat
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    private var isHovered: Bool = false {
        didSet { needsDisplay = true }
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
            let bgPath = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(NSColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 0.90).cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
        } else if isHovered {
            let bgPath = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.14).cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
        }

        let dotRect = CGRect(
            x: (bounds.width - dotDiameter) / 2,
            y: (bounds.height - dotDiameter) / 2,
            width: dotDiameter,
            height: dotDiameter
        )
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: dotRect)
    }
}

/// Circular color swatch button bound to an `RGBAColor` entry in `RGBAColor.palette`.
@MainActor
private final class ColorSwatchButton: NSView {
    let color: RGBAColor
    private let actionHandler: () -> Void

    var isSelected: Bool = false {
        didSet { needsDisplay = true }
    }
    private var isHovered: Bool = false {
        didSet { needsDisplay = true }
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
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 2, dy: 2))
        } else if isHovered {
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: bounds.insetBy(dx: 2, dy: 2))
        }

        let swatchRect = bounds.insetBy(dx: 4.5, dy: 4.5)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: swatchRect)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokeEllipse(in: swatchRect)
    }
}

/// Dark translucent floating capsule container used by both the main toolbar and the style sub-bar.
@MainActor
private final class ToolbarCapsuleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 0.93).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            s.shadowBlurRadius = 12
            s.shadowOffset = NSSize(width: 0, height: -4)
            return s
        }()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func mouseDown(with event: NSEvent) {
        // Consume background clicks so they never start a drag on the overlay canvas.
    }
}

/// Compact Feishu-inspired dark translucent floating toolbar anchored below (or above if near
/// bottom edge, clamped inside screen bounds) the screenshot selection rectangle.
@MainActor
public final class ScreenshotToolbarView: NSView {
    public var onAction: ((ScreenshotToolbarAction) -> Void)?

    private let mainCapsule = ToolbarCapsuleView(frame: .zero)
    private let styleCapsule = ToolbarCapsuleView(frame: .zero)

    private var toolButtons: [AnnotationTool: ToolbarIconButton] = [:]
    private var undoButton: ToolbarIconButton!
    private var redoButton: ToolbarIconButton!
    private var strokeButtons: [StrokeWidthButton] = []
    private var colorButtons: [ColorSwatchButton] = []

    private var activeTool: AnnotationTool = .select
    private var activeColor: RGBAColor = RGBAColor.palette.first ?? RGBAColor(r: 0.96, g: 0.26, b: 0.21)
    private var activeLineWidth: CGFloat = 4.0
    private var styleBarVisible: Bool = false

    private let mainBarHeight: CGFloat = 40
    private let styleBarHeight: CGFloat = 34
    private let barSpacing: CGFloat = 6
    private var mainBarWidth: CGFloat = 560
    private var styleBarWidth: CGFloat = 260

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(mainCapsule)
        addSubview(styleCapsule)
        buildMainBar()
        buildStyleBar()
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

    public override var acceptsFirstResponder: Bool { false }

    public override func mouseDown(with event: NSEvent) {
        // Absorb clicks on toolbar gaps so the overlay doesn't treat them as canvas drags.
    }

    public func updateState(
        tool: AnnotationTool,
        color: RGBAColor,
        lineWidth: CGFloat,
        canUndo: Bool,
        canRedo: Bool
    ) {
        activeTool = tool
        activeColor = color
        activeLineWidth = lineWidth

        for (candidate, button) in toolButtons {
            button.isSelected = (candidate == tool)
        }
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo

        for strokeBtn in strokeButtons {
            strokeBtn.isSelected = abs(strokeBtn.strokeWidth - lineWidth) < 0.5
        }
        for colorBtn in colorButtons {
            colorBtn.isSelected = (colorBtn.color == color)
        }

        styleBarVisible = (tool != .select)
        styleCapsule.isHidden = !styleBarVisible
    }

    /// Positions the toolbar cleanly below `selectionRect` (or above / inside when constrained),
    /// clamped within `containerBounds`.
    public func position(around selectionRect: CGRect, in containerBounds: CGRect) {
        let gap: CGFloat = 8
        let edgeMargin: CGFloat = 8

        let totalWidth = max(mainBarWidth, styleBarVisible ? styleBarWidth : 0)
        let totalHeight = styleBarVisible ? (mainBarHeight + barSpacing + styleBarHeight) : mainBarHeight

        enum Placement {
            case below
            case above
            case insideBottom
        }

        let placement: Placement
        if selectionRect.minY - gap - totalHeight >= containerBounds.minY + edgeMargin {
            placement = .below
        } else if selectionRect.maxY + gap + totalHeight <= containerBounds.maxY - edgeMargin {
            placement = .above
        } else {
            placement = .insideBottom
        }

        var originX = selectionRect.maxX - totalWidth
        if originX < containerBounds.minX + edgeMargin {
            originX = max(containerBounds.minX + edgeMargin, selectionRect.minX)
        }
        originX = min(originX, containerBounds.maxX - totalWidth - edgeMargin)
        originX = max(originX, containerBounds.minX + edgeMargin)

        let originY: CGFloat
        switch placement {
        case .below:
            originY = selectionRect.minY - gap - totalHeight
        case .above:
            originY = selectionRect.maxY + gap
        case .insideBottom:
            originY = max(containerBounds.minY + edgeMargin, selectionRect.minY + 12)
        }

        frame = CGRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: totalWidth.rounded(),
            height: totalHeight.rounded()
        )

        // Arrange mainCapsule closest to the selection edge and styleCapsule extending outward.
        let mainX = (totalWidth - mainBarWidth).rounded()
        let styleX: CGFloat = 0

        if !styleBarVisible {
            mainCapsule.frame = CGRect(x: mainX, y: 0, width: mainBarWidth, height: mainBarHeight)
        } else {
            switch placement {
            case .below:
                // Main bar on top (nearest selection), style bar underneath.
                mainCapsule.frame = CGRect(x: mainX, y: styleBarHeight + barSpacing, width: mainBarWidth, height: mainBarHeight)
                styleCapsule.frame = CGRect(x: styleX, y: 0, width: styleBarWidth, height: styleBarHeight)
            case .above, .insideBottom:
                // Main bar on bottom, style bar above.
                mainCapsule.frame = CGRect(x: mainX, y: 0, width: mainBarWidth, height: mainBarHeight)
                styleCapsule.frame = CGRect(x: styleX, y: mainBarHeight + barSpacing, width: styleBarWidth, height: styleBarHeight)
            }
        }
    }

    private func buildMainBar() {
        var cursorX: CGFloat = 8
        let yOffset: CGFloat = (mainBarHeight - 28) / 2
        let spacing: CGFloat = 2

        let toolSpecs: [(AnnotationTool, String, String)] = [
            (.select, "cursorarrow", "选择 / 移动标注"),
            (.rect, "rectangle", "矩形"),
            (.ellipse, "circle", "椭圆"),
            (.arrow, "arrow.up.right", "箭头"),
            (.pen, "pencil.tip", "画笔"),
            (.text, "textformat", "文字"),
            (.stepNumber, "1.circle", "序号标记 ①②③"),
            (.mosaic, "squareshape.split.3x3", "马赛克"),
            (.blur, "drop.halffull", "高斯模糊")
        ]

        for (tool, symbol, tip) in toolSpecs {
            let btn = ToolbarIconButton(symbolName: symbol, tooltip: tip) { [weak self] in
                self?.onAction?(.selectTool(tool))
            }
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
            mainCapsule.addSubview(btn)
            toolButtons[tool] = btn
            cursorX += 28 + spacing
        }

        cursorX = addDivider(to: mainCapsule, atX: cursorX + 4, height: 20, barHeight: mainBarHeight)

        undoButton = ToolbarIconButton(symbolName: "arrow.uturn.backward", tooltip: "撤销 (⌘Z)") { [weak self] in
            self?.onAction?(.undo)
        }
        undoButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addSubview(undoButton)
        cursorX += 28 + spacing

        redoButton = ToolbarIconButton(symbolName: "arrow.uturn.forward", tooltip: "重做 (⌘⇧Z)") { [weak self] in
            self?.onAction?(.redo)
        }
        redoButton.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
        mainCapsule.addSubview(redoButton)
        cursorX += 28 + spacing

        cursorX = addDivider(to: mainCapsule, atX: cursorX + 4, height: 20, barHeight: mainBarHeight)

        let actionSpecs: [(String, String, NSColor?, ScreenshotToolbarAction)] = [
            ("pin", "贴图到屏幕 (P)", nil, .pin),
            ("text.viewfinder", "离线提取文字 OCR (O)", nil, .ocr),
            ("record.circle", "切换为录屏此区域", NSColor(srgbRed: 1.0, green: 0.36, blue: 0.36, alpha: 1.0), .switchToRecord),
            ("square.and.arrow.down", "保存 PNG (⌘S)", nil, .save),
            ("xmark", "取消 (Esc)", NSColor.white.withAlphaComponent(0.75), .cancel)
        ]

        for (symbol, tip, tint, action) in actionSpecs {
            let btn = ToolbarIconButton(symbolName: symbol, tooltip: tip, tintAccent: tint) { [weak self] in
                self?.onAction?(action)
            }
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 28, height: 28)
            mainCapsule.addSubview(btn)
            cursorX += 28 + spacing
        }

        cursorX += 4
        let doneButton = PrimaryDoneButton(tooltip: "复制截图并完成 (Enter)") { [weak self] in
            self?.onAction?(.finishCopy)
        }
        doneButton.frame = CGRect(x: cursorX, y: yOffset, width: 64, height: 28)
        mainCapsule.addSubview(doneButton)
        cursorX += 64 + 8

        mainBarWidth = cursorX
        mainCapsule.frame = CGRect(x: 0, y: 0, width: mainBarWidth, height: mainBarHeight)
    }

    private func buildStyleBar() {
        var cursorX: CGFloat = 8
        let strokeY: CGFloat = (styleBarHeight - 24) / 2
        let swatchY: CGFloat = (styleBarHeight - 22) / 2

        let strokeSpecs: [(CGFloat, CGFloat, String)] = [
            (2.0, 5.0, "细 (2pt)"),
            (4.0, 8.0, "中 (4pt)"),
            (7.0, 11.5, "粗 (7pt)")
        ]

        for (width, dot, tip) in strokeSpecs {
            let btn = StrokeWidthButton(strokeWidth: width, dotDiameter: dot, tooltip: tip) { [weak self] in
                self?.onAction?(.selectLineWidth(width))
            }
            btn.frame = CGRect(x: cursorX, y: strokeY, width: 24, height: 24)
            styleCapsule.addSubview(btn)
            strokeButtons.append(btn)
            cursorX += 26
        }

        cursorX = addDivider(to: styleCapsule, atX: cursorX + 4, height: 16, barHeight: styleBarHeight)

        for swatchColor in RGBAColor.palette {
            let btn = ColorSwatchButton(color: swatchColor) { [weak self] in
                self?.onAction?(.selectColor(swatchColor))
            }
            btn.frame = CGRect(x: cursorX, y: swatchY, width: 22, height: 22)
            styleCapsule.addSubview(btn)
            colorButtons.append(btn)
            cursorX += 24
        }

        cursorX += 6
        styleBarWidth = cursorX
        styleCapsule.frame = CGRect(x: 0, y: 0, width: styleBarWidth, height: styleBarHeight)
    }

    private func addDivider(to container: NSView, atX x: CGFloat, height: CGFloat, barHeight: CGFloat) -> CGFloat {
        let divider = NSView(frame: CGRect(x: x, y: (barHeight - height) / 2, width: 1, height: height))
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        container.addSubview(divider)
        return x + 7
    }
}
