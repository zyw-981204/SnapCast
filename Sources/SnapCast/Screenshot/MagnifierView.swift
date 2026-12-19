import AppKit
import CoreGraphics
import SnapCastCore

/// Floating pixel magnifier loupe that tracks the cursor during screenshot selection,
/// displaying 8x nearest-neighbor zoomed pixels, a center crosshair, logical coordinates,
/// and RGB / Hex color readouts.
@MainActor
public final class MagnifierView: NSView {
    private let gridCols: Int = 17
    private let gridRows: Int = 13
    private let zoomFactor: CGFloat = 8.0
    private let footerHeight: CGFloat = 58.0

    private let sourceImage: CGImage
    private let screenSize: CGSize
    private let backingScale: CGFloat

    private var cursorLocalPoint: CGPoint = .zero
    private var sampledColor: RGBAColor = RGBAColor(r: 0, g: 0, b: 0, a: 1)
    private var copiedFeedbackText: String?
    private var feedbackClearTask: Task<Void, Never>?

    public var currentHexString: String {
        sampledColor.hexString
    }

    public var currentColor: RGBAColor {
        sampledColor
    }

    public var preferredSize: CGSize {
        CGSize(
            width: CGFloat(gridCols) * zoomFactor,
            height: CGFloat(gridRows) * zoomFactor + footerHeight
        )
    }

    public init(sourceImage: CGImage, screenSize: CGSize, backingScale: CGFloat) {
        self.sourceImage = sourceImage
        self.screenSize = screenSize
        self.backingScale = max(backingScale, 1.0)
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: 136, height: 162)))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        // Never intercept mouse events from the underlying overlay view.
        return nil
    }

    /// Updates cursor sampling position and repositions the loupe inside `containerBounds`.
    public func update(cursorLocalPoint: CGPoint, containerBounds: CGRect) {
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
        let cursorOffset: CGFloat = 20
        let edgePadding: CGFloat = 10

        var originX = cursorLocalPoint.x + cursorOffset
        var originY = cursorLocalPoint.y - size.height - cursorOffset

        if originX + size.width > containerBounds.maxX - edgePadding {
            originX = cursorLocalPoint.x - size.width - cursorOffset
        }
        if originY < containerBounds.minY + edgePadding {
            originY = cursorLocalPoint.y + cursorOffset
        }

        originX = min(max(originX, containerBounds.minX + edgePadding), containerBounds.maxX - size.width - edgePadding)
        originY = min(max(originY, containerBounds.minY + edgePadding), containerBounds.maxY - size.height - edgePadding)

        frame = CGRect(x: originX.rounded(), y: originY.rounded(), width: size.width, height: size.height)
        needsDisplay = true
    }

    /// Shows brief visual confirmation when the user presses `C` to copy `#RRGGBB`.
    public func flashCopiedFeedback(_ hex: String) {
        feedbackClearTask?.cancel()
        copiedFeedbackText = "已复制 \(hex)"
        needsDisplay = true
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.copiedFeedbackText = nil
            self?.needsDisplay = true
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let boundsRect = bounds
        let previewRect = CGRect(
            x: 0,
            y: footerHeight,
            width: boundsRect.width,
            height: boundsRect.height - footerHeight
        )
        let footerRect = CGRect(
            x: 0,
            y: 0,
            width: boundsRect.width,
            height: footerHeight
        )

        // 1. Dark backdrop for out-of-bounds pixels around screen edges.
        ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 0.96).cgColor)
        ctx.fill(previewRect)

        // 2. 8x nearest-neighbor zoomed pixel patch centered on the pixel under cursor.
        let halfCols = gridCols / 2
        let halfRows = gridRows / 2
        let centerPx = Int(floor(cursorLocalPoint.x * backingScale))
        let centerPyFromTop = Int(floor((screenSize.height - cursorLocalPoint.y) * backingScale))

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
                x: previewRect.minX + dxPixels * zoomFactor,
                y: previewRect.maxY - (dyPixelsFromTop + clipped.height) * zoomFactor,
                width: clipped.width * zoomFactor,
                height: clipped.height * zoomFactor
            )

            ctx.saveGState()
            ctx.clip(to: previewRect)
            ctx.interpolationQuality = .none
            ctx.draw(cropped, in: destRect)
            ctx.restoreGState()
        }

        // 3. Subtle pixel grid lines.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.setLineWidth(0.5)
        for col in 1..<gridCols {
            let x = previewRect.minX + CGFloat(col) * zoomFactor
            ctx.move(to: CGPoint(x: x, y: previewRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: previewRect.maxY))
        }
        for row in 1..<gridRows {
            let y = previewRect.minY + CGFloat(row) * zoomFactor
            ctx.move(to: CGPoint(x: previewRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: previewRect.maxX, y: y))
        }
        ctx.strokePath()

        // 4. Center crosshair and center pixel focus box.
        let centerCellRect = CGRect(
            x: previewRect.minX + CGFloat(halfCols) * zoomFactor,
            y: previewRect.minY + CGFloat(halfRows) * zoomFactor,
            width: zoomFactor,
            height: zoomFactor
        )
        let crosshairColor = NSColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 0.85).cgColor
        ctx.setStrokeColor(crosshairColor)
        ctx.setLineWidth(1.5)
        // Left, Right, Bottom, Top segments stopping cleanly at center cell edges
        ctx.move(to: CGPoint(x: previewRect.minX, y: centerCellRect.midY))
        ctx.addLine(to: CGPoint(x: centerCellRect.minX, y: centerCellRect.midY))
        ctx.move(to: CGPoint(x: centerCellRect.maxX, y: centerCellRect.midY))
        ctx.addLine(to: CGPoint(x: previewRect.maxX, y: centerCellRect.midY))
        ctx.move(to: CGPoint(x: centerCellRect.midX, y: previewRect.minY))
        ctx.addLine(to: CGPoint(x: centerCellRect.midX, y: centerCellRect.minY))
        ctx.move(to: CGPoint(x: centerCellRect.midX, y: centerCellRect.maxY))
        ctx.addLine(to: CGPoint(x: centerCellRect.midX, y: previewRect.maxY))
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(centerCellRect.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(crosshairColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(centerCellRect.insetBy(dx: 0.5, dy: 0.5))

        // 5. Dark translucent info footer.
        ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 0.94).cgColor)
        ctx.fill(footerRect)

        // Subtle separator line between preview and footer.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: 0, y: footerHeight))
        ctx.addLine(to: CGPoint(x: boundsRect.width, y: footerHeight))
        ctx.strokePath()

        // Coordinates (top-left logical coordinates matching macOS screenshot convention).
        let logicalX = Int(cursorLocalPoint.x.rounded())
        let logicalY = Int((screenSize.height - cursorLocalPoint.y).rounded())
        let rInt = Int((sampledColor.r * 255).rounded())
        let gInt = Int((sampledColor.g * 255).rounded())
        let bInt = Int((sampledColor.b * 255).rounded())

        let monoFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        let hintFont = NSFont.systemFont(ofSize: 9.5, weight: .regular)

        let coordText = "POS: \(logicalX), \(logicalY)"
        let rgbText = "RGB: \(rInt), \(gInt), \(bInt)"
        let bottomText = copiedFeedbackText ?? "\(sampledColor.hexString)  [C 复制]"

        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        let secondaryAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.78)
        ]
        let bottomAttrs: [NSAttributedString.Key: Any] = [
            .font: copiedFeedbackText != nil ? NSFont.systemFont(ofSize: 10, weight: .semibold) : hintFont,
            .foregroundColor: copiedFeedbackText != nil
                ? NSColor(srgbRed: 0.35, green: 0.85, blue: 0.55, alpha: 1.0)
                : NSColor.white.withAlphaComponent(0.82)
        ]

        // Line 1: Coordinates
        (coordText as NSString).draw(at: NSPoint(x: 8, y: footerHeight - 17), withAttributes: primaryAttrs)
        // Line 2: RGB
        (rgbText as NSString).draw(at: NSPoint(x: 8, y: footerHeight - 33), withAttributes: secondaryAttrs)

        // Line 3: Color swatch + Hex / copy hint
        let swatchRect = CGRect(x: 8, y: 8, width: 11, height: 11)
        ctx.setFillColor(sampledColor.cgColor)
        ctx.fill(swatchRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(swatchRect)

        (bottomText as NSString).draw(at: NSPoint(x: 24, y: 7), withAttributes: bottomAttrs)
    }
}
