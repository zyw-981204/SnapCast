import AppKit
import CoreGraphics
import SnapCastCore

/// Compact `112×128pt` floating pixel magnifier loupe with 8× nearest-neighbor zoom,
/// frosted `.hudWindow` glass footer (`34pt`), two-line coordinate & color readout
/// (`Shift` toggles `#HEX` ↔ `RGB`, `C` copies), and smart screen/badge avoidance.
@MainActor
public final class MagnifierView: NSView {
    private let loupeWidth: CGFloat = 112.0
    private let loupeHeight: CGFloat = 128.0
    private let footerHeight: CGFloat = 34.0
    private let zoomFactor: CGFloat = 8.0
    private let gridCols: Int = 15
    private let gridRows: Int = 13

    private let sourceImage: CGImage
    private let screenSize: CGSize
    private let backingScale: CGFloat

    private let clippedContainer = NSView()
    private let pixelCanvasView: MagnifierPixelCanvasView
    private let footerGlassView = NSVisualEffectView()
    private let footerTintView = NSView()
    private let footerReadoutView: MagnifierFooterView

    private var cursorLocalPoint: CGPoint = .zero
    private var sampledColor: RGBAColor = RGBAColor(r: 0, g: 0, b: 0, a: 1)
    private var copiedFeedbackText: String?
    private var feedbackClearTask: Task<Void, Never>?

    /// Toggled by holding/pressing `Shift` to switch between `#RRGGBB` and `R, G, B`.
    public var showRGBFormat: Bool = false {
        didSet {
            if oldValue != showRGBFormat {
                syncFooter()
            }
        }
    }

    public var currentHexString: String {
        sampledColor.hexString
    }

    public var currentRGBString: String {
        let r = Int((sampledColor.r * 255).rounded())
        let g = Int((sampledColor.g * 255).rounded())
        let b = Int((sampledColor.b * 255).rounded())
        return "rgb(\(r), \(g), \(b))"
    }

    public var currentFormattedColorString: String {
        showRGBFormat ? currentRGBString : currentHexString
    }

    public var currentColor: RGBAColor {
        sampledColor
    }

    public var preferredSize: CGSize {
        CGSize(width: loupeWidth, height: loupeHeight)
    }

    public init(sourceImage: CGImage, screenSize: CGSize, backingScale: CGFloat) {
        self.sourceImage = sourceImage
        self.screenSize = screenSize
        self.backingScale = max(backingScale, 1.0)
        self.pixelCanvasView = MagnifierPixelCanvasView(
            sourceImage: sourceImage,
            screenSize: screenSize,
            backingScale: max(backingScale, 1.0),
            zoomFactor: zoomFactor,
            gridCols: gridCols,
            gridRows: gridRows
        )
        self.footerReadoutView = MagnifierFooterView()

        super.init(frame: CGRect(x: 0, y: 0, width: loupeWidth, height: loupeHeight))

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.34
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        clippedContainer.frame = bounds
        clippedContainer.autoresizingMask = [.width, .height]
        clippedContainer.wantsLayer = true
        clippedContainer.layer?.cornerRadius = 10
        clippedContainer.layer?.cornerCurve = .continuous
        clippedContainer.layer?.masksToBounds = true
        clippedContainer.layer?.borderWidth = 0.75
        clippedContainer.layer?.borderColor = SnapCastPalette.hairlineBorder.cgColor

        pixelCanvasView.frame = CGRect(
            x: 0,
            y: footerHeight,
            width: loupeWidth,
            height: loupeHeight - footerHeight
        )
        clippedContainer.addSubview(pixelCanvasView)

        footerGlassView.frame = CGRect(x: 0, y: 0, width: loupeWidth, height: footerHeight)
        footerGlassView.material = .hudWindow
        footerGlassView.blendingMode = .behindWindow
        footerGlassView.state = .active
        footerGlassView.appearance = NSAppearance(named: .darkAqua)
        footerGlassView.wantsLayer = true

        footerTintView.frame = footerGlassView.bounds
        footerTintView.autoresizingMask = [.width, .height]
        footerTintView.wantsLayer = true
        footerTintView.layer?.backgroundColor = SnapCastPalette.glassTint.cgColor
        footerGlassView.addSubview(footerTintView)

        footerReadoutView.frame = footerGlassView.bounds
        footerReadoutView.autoresizingMask = [.width, .height]
        footerGlassView.addSubview(footerReadoutView)

        clippedContainer.addSubview(footerGlassView)
        addSubview(clippedContainer)

        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: 10,
            cornerHeight: 10,
            transform: nil
        )
    }

    public func toggleColorFormat() {
        showRGBFormat.toggle()
    }

    /// Updates cursor sampling position and places the compact loupe cleanly away from both
    /// screen edges and any active UI rects (such as the `W × H` pill badge).
    public func update(
        cursorLocalPoint: CGPoint,
        containerBounds: CGRect,
        avoidRects: [CGRect] = []
    ) {
        self.cursorLocalPoint = cursorLocalPoint
        let samplePoint = CGPoint(
            x: min(max(cursorLocalPoint.x, 0), max(0, screenSize.width - 0.5)),
            y: min(max(cursorLocalPoint.y, 0), max(0, screenSize.height - 0.5))
        )
        if let color = AnnotationRenderer.pixelColor(
            in: sourceImage,
            atLocalPoint: samplePoint,
            screenSize: screenSize,
            backingScale: backingScale
        ) {
            self.sampledColor = color
        }

        let size = preferredSize
        let offset: CGFloat = 18
        let pad: CGFloat = 10
        let safeBounds = containerBounds.insetBy(dx: pad, dy: pad)

        // Preferred quadrant order: bottom-right, bottom-left, top-right, top-left.
        let candidates: [CGRect] = [
            CGRect(x: cursorLocalPoint.x + offset, y: cursorLocalPoint.y - size.height - offset, width: size.width, height: size.height),
            CGRect(x: cursorLocalPoint.x - size.width - offset, y: cursorLocalPoint.y - size.height - offset, width: size.width, height: size.height),
            CGRect(x: cursorLocalPoint.x + offset, y: cursorLocalPoint.y + offset, width: size.width, height: size.height),
            CGRect(x: cursorLocalPoint.x - size.width - offset, y: cursorLocalPoint.y + offset, width: size.width, height: size.height)
        ]

        var chosen: CGRect?
        for rect in candidates {
            guard safeBounds.contains(rect) else { continue }
            let overlapsAvoid = avoidRects.contains { !$0.isEmpty && rect.insetBy(dx: -4, dy: -4).intersects($0) }
            if !overlapsAvoid {
                chosen = rect
                break
            }
        }

        if chosen == nil {
            // Fall back to first in-bounds quadrant, or clamped bottom-right.
            if let inBounds = candidates.first(where: { safeBounds.contains($0) }) {
                chosen = inBounds
            } else {
                var fallback = candidates[0]
                fallback.origin.x = min(max(fallback.origin.x, safeBounds.minX), safeBounds.maxX - size.width)
                fallback.origin.y = min(max(fallback.origin.y, safeBounds.minY), safeBounds.maxY - size.height)
                chosen = fallback
            }
        }

        if let finalRect = chosen {
            frame = CGRect(
                x: finalRect.origin.x.rounded(),
                y: finalRect.origin.y.rounded(),
                width: size.width,
                height: size.height
            )
        }

        pixelCanvasView.cursorLocalPoint = cursorLocalPoint
        pixelCanvasView.needsDisplay = true
        syncFooter()
    }

    /// Shows brief inline confirmation when the user presses `C` to copy the sampled color.
    public func flashCopiedFeedback(_ text: String) {
        feedbackClearTask?.cancel()
        copiedFeedbackText = "已复制 \(text)"
        syncFooter()
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.copiedFeedbackText = nil
            self?.syncFooter()
        }
    }

    private func syncFooter() {
        let logicalX = Int(cursorLocalPoint.x.rounded())
        let logicalY = Int((screenSize.height - cursorLocalPoint.y).rounded())
        let rInt = Int((sampledColor.r * 255).rounded())
        let gInt = Int((sampledColor.g * 255).rounded())
        let bInt = Int((sampledColor.b * 255).rounded())

        footerReadoutView.coordText = "\(logicalX), \(logicalY)"
        footerReadoutView.colorText = showRGBFormat
            ? "\(rInt), \(gInt), \(bInt)"
            : sampledColor.hexString
        footerReadoutView.sampledColor = sampledColor
        footerReadoutView.copiedFeedbackText = copiedFeedbackText
        footerReadoutView.needsDisplay = true
    }
}

/// Top pixel-zoom preview canvas inside `MagnifierView`.
@MainActor
private final class MagnifierPixelCanvasView: NSView {
    private let sourceImage: CGImage
    private let screenSize: CGSize
    private let backingScale: CGFloat
    private let zoomFactor: CGFloat
    private let gridCols: Int
    private let gridRows: Int

    var cursorLocalPoint: CGPoint = .zero

    init(
        sourceImage: CGImage,
        screenSize: CGSize,
        backingScale: CGFloat,
        zoomFactor: CGFloat,
        gridCols: Int,
        gridRows: Int
    ) {
        self.sourceImage = sourceImage
        self.screenSize = screenSize
        self.backingScale = backingScale
        self.zoomFactor = zoomFactor
        self.gridCols = gridCols
        self.gridRows = gridRows
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let previewRect = bounds
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0).cgColor)
        ctx.fill(previewRect)

        let halfCols = gridCols / 2
        let halfRows = gridRows / 2
        let centerPx = Int(floor(cursorLocalPoint.x * backingScale))
        let centerPyFromTop = Int(floor((screenSize.height - cursorLocalPoint.y) * backingScale))

        // Center the exact target pixel cell at `previewRect.midX, previewRect.midY`.
        let centerCellOriginX = (previewRect.midX - zoomFactor / 2).rounded()
        let centerCellOriginY = (previewRect.midY - zoomFactor / 2).rounded()
        let gridOriginX = centerCellOriginX - CGFloat(halfCols) * zoomFactor
        let gridTopY = centerCellOriginY + CGFloat(halfRows + 1) * zoomFactor

        let patchRect = CGRect(
            x: CGFloat(centerPx - halfCols),
            y: CGFloat(centerPyFromTop - halfRows),
            width: CGFloat(gridCols),
            height: CGFloat(gridRows)
        )
        let imageBounds = CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height)
        let clipped = patchRect.intersection(imageBounds)

        if !clipped.isNull, clipped.width >= 1, clipped.height >= 1,
           let cropped = sourceImage.cropping(to: clipped)
        {
            let dxPixels = clipped.minX - patchRect.minX
            let dyPixelsFromTop = clipped.minY - patchRect.minY
            let destRect = CGRect(
                x: gridOriginX + dxPixels * zoomFactor,
                y: gridTopY - (dyPixelsFromTop + clipped.height) * zoomFactor,
                width: clipped.width * zoomFactor,
                height: clipped.height * zoomFactor
            )

            ctx.saveGState()
            ctx.clip(to: previewRect)
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: destRect)
            ctx.restoreGState()
        }

        // Whisper-subtle pixel grid
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(0.5)
        for col in 0...gridCols {
            let x = gridOriginX + CGFloat(col) * zoomFactor
            guard x > previewRect.minX && x < previewRect.maxX else { continue }
            ctx.move(to: CGPoint(x: x, y: previewRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: previewRect.maxY))
        }
        for row in 0...gridRows {
            let y = gridTopY - CGFloat(row) * zoomFactor
            guard y > previewRect.minY && y < previewRect.maxY else { continue }
            ctx.move(to: CGPoint(x: previewRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: previewRect.maxX, y: y))
        }
        ctx.strokePath()

        // Crisp Feishu-blue crosshair + center pixel frame
        let centerCell = CGRect(x: centerCellOriginX, y: centerCellOriginY, width: zoomFactor, height: zoomFactor)
        let crosshair = SnapCastPalette.feishuBlue.withAlphaComponent(0.88).cgColor
        ctx.setStrokeColor(crosshair)
        ctx.setLineWidth(1.25)
        ctx.move(to: CGPoint(x: previewRect.minX, y: centerCell.midY))
        ctx.addLine(to: CGPoint(x: centerCell.minX, y: centerCell.midY))
        ctx.move(to: CGPoint(x: centerCell.maxX, y: centerCell.midY))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: centerCell.midY))
        ctx.move(to: CGPoint(x: centerCell.midX, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: centerCell.midX, y: centerCell.minY))
        ctx.move(to: CGPoint(x: centerCell.midX, y: centerCell.maxY))
        ctx.addLine(to: CGPoint(x: centerCell.midX, y: previewRect.maxY))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.25)
        ctx.stroke(centerCell.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(crosshair)
        ctx.setLineWidth(0.9)
        ctx.stroke(centerCell.insetBy(dx: 0.5, dy: 0.5))
    }
}

/// Compact 2-line frosted readout footer inside `MagnifierView` (`34pt` tall).
@MainActor
private final class MagnifierFooterView: NSView {
    var coordText: String = "0, 0"
    var colorText: String = "#000000"
    var sampledColor: RGBAColor = RGBAColor(r: 0, g: 0, b: 0, a: 1)
    var copiedFeedbackText: String?

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Subtle top separator
        ctx.setStrokeColor(SnapCastPalette.hairlineBorder.cgColor)
        ctx.setLineWidth(0.5)
        ctx.move(to: CGPoint(x: 0, y: bounds.maxY - 0.25))
        ctx.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - 0.25))
        ctx.strokePath()

        let coordAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72)
        ]
        (coordText as NSString).draw(at: NSPoint(x: 8, y: 18), withAttributes: coordAttrs)

        if let feedback = copiedFeedbackText {
            let feedbackAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: SnapCastPalette.successGreen
            ]
            (feedback as NSString).draw(at: NSPoint(x: 8, y: 4.5), withAttributes: feedbackAttrs)
            return
        }

        // Color swatch chip + crisp HEX/RGB value
        let swatchRect = CGRect(x: 8, y: 5.5, width: 9.5, height: 9.5)
        let swatchPath = CGPath(roundedRect: swatchRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        ctx.setFillColor(sampledColor.cgColor)
        ctx.addPath(swatchPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.50).cgColor)
        ctx.setLineWidth(0.6)
        ctx.addPath(swatchPath)
        ctx.strokePath()

        let colorAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        (colorText as NSString).draw(at: NSPoint(x: 22, y: 4.5), withAttributes: colorAttrs)
    }
}
