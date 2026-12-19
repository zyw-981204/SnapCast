import AppKit
import CoreGraphics
import SnapCastCore
import SwiftUI

/// Centralized Feishu-grade minimalist visual tokens shared across SnapCast overlays and floating HUDs.
@MainActor
public enum SnapCastPalette {
    /// Feishu primary accent blue (`#3370FF`).
    public static let feishuBlue = NSColor(srgbRed: 0.200, green: 0.439, blue: 1.000, alpha: 1.0)
    /// Slightly lifted accent blue for primary button hover (`#4E83FD`).
    public static let feishuBlueHover = NSColor(srgbRed: 0.306, green: 0.514, blue: 0.992, alpha: 1.0)
    /// Calm translucent pill background for active drawing tools.
    public static let feishuBlueSubtleFill = NSColor(srgbRed: 0.200, green: 0.439, blue: 1.000, alpha: 0.24)
    /// Luminous blue tint for active SF Symbol icons inside dark vibrancy glass.
    public static let feishuBlueActiveIcon = NSColor(srgbRed: 0.400, green: 0.620, blue: 1.000, alpha: 1.0)

    /// Recording & destructive accent red (`#F54A45`).
    public static let dangerRed = NSColor(srgbRed: 0.961, green: 0.290, blue: 0.271, alpha: 1.0)
    /// Paused / warning amber (`#FF9F0A`).
    public static let warningAmber = NSColor(srgbRed: 1.000, green: 0.624, blue: 0.039, alpha: 1.0)
    /// Positive confirmation green (`#34C759`).
    public static let successGreen = NSColor(srgbRed: 0.204, green: 0.780, blue: 0.349, alpha: 1.0)

    /// Airier overlay scrim outside active selection (`36%` black).
    public static let scrimColor = NSColor.black.withAlphaComponent(0.36)
    /// Subtle glass tint reinforcing legibility on high-brightness backgrounds.
    public static let glassTint = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 0.34)
    /// Hairline glass edge (`0.5pt`).
    public static let hairlineBorder = NSColor.white.withAlphaComponent(0.16)
    /// Vertical group separator inside floating toolbars.
    public static let dividerColor = NSColor.white.withAlphaComponent(0.14)

    public static let iconPrimary = NSColor.white.withAlphaComponent(0.92)
    public static let iconSecondary = NSColor.white.withAlphaComponent(0.72)
    public static let iconDisabled = NSColor.white.withAlphaComponent(0.28)
    public static let hoverPillFill = NSColor.white.withAlphaComponent(0.13)

    /// Compact frosted-style dark pill surface used by canvas-drawn `W × H` and level badges.
    public static let badgeSurface = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 0.80)
    public static let badgeBorder = NSColor.white.withAlphaComponent(0.15)

    /// Crisp solid selection border width (points).
    public static let selectionBorderWidth: CGFloat = 2.0
    /// Magnetic alignment guide hairline width (points).
    public static let guideLineWidth: CGFloat = 1.0

    /// Curated 6-color Feishu annotation palette mapped directly to `SnapCastCore.RGBAColor.palette`.
    /// Covers semantic emphasis (Red, Yellow, Green, Blue) plus high-contrast Light/Dark (White, Ink).
    public static let curatedColors: [RGBAColor] = [
        RGBAColor(r: 0.961, g: 0.290, b: 0.271), // #F54A45 Red
        RGBAColor(r: 1.000, g: 0.776, b: 0.039), // #FFC60A Yellow
        RGBAColor(r: 0.204, g: 0.780, b: 0.349), // #34C759 Green
        RGBAColor(r: 0.200, g: 0.439, b: 1.000), // #3370FF Feishu Blue
        RGBAColor(r: 1.000, g: 1.000, b: 1.000), // #FFFFFF White
        RGBAColor(r: 0.122, g: 0.137, b: 0.161)  // #1F2329 Ink Black
    ]

    /// Renders an SF Symbol tinted cleanly with `color`.
    public static func tintedSymbol(
        _ symbolName: String,
        pointSize: CGFloat = 13.5,
        weight: NSFont.Weight = .medium,
        color: NSColor,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let base = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: accessibilityDescription
        )?.withSymbolConfiguration(config) else {
            return nil
        }
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

/// VisualEffectView accepting first-mouse clicks inside non-activating panels.
@MainActor
private final class FirstMouseVisualEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Non-interactive tint backing layer inside `GlassCapsuleView` that never intercepts pointer hits.
@MainActor
private final class NonInteractiveTintView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// SwiftUI hosting view that accepts first-mouse clicks immediately inside borderless `.nonactivatingPanel` overlays.
@MainActor
public final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Native macOS frosted glass floating capsule backed by `NSVisualEffectView` (`.hudWindow`),
/// continuous squircle corners, `0.5pt` hairline rim, and unclipped GPU drop shadow.
@MainActor
public final class GlassCapsuleView: NSView {
    public let visualEffectView: NSVisualEffectView
    private let tintView = NonInteractiveTintView()
    public let cornerRadius: CGFloat
    public var consumesMouseDown: Bool = true

    public init(
        frame frameRect: NSRect = .zero,
        cornerRadius: CGFloat = 10,
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.cornerRadius = cornerRadius
        self.visualEffectView = FirstMouseVisualEffectView(frame: CGRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.30
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        visualEffectView.material = material
        visualEffectView.blendingMode = blendingMode
        visualEffectView.state = .active
        visualEffectView.appearance = NSAppearance(named: .darkAqua)
        visualEffectView.autoresizingMask = [.width, .height]
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = cornerRadius
        visualEffectView.layer?.cornerCurve = .continuous
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 0.5
        visualEffectView.layer?.borderColor = SnapCastPalette.hairlineBorder.cgColor

        tintView.frame = visualEffectView.bounds
        tintView.autoresizingMask = [.width, .height]
        tintView.wantsLayer = true
        tintView.layer?.backgroundColor = SnapCastPalette.glassTint.cgColor
        visualEffectView.addSubview(tintView)

        super.addSubview(visualEffectView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }
    public override var acceptsFirstResponder: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Adds interactive controls inside the clipped vibrancy surface.
    public func addContentSubview(_ view: NSView) {
        visualEffectView.addSubview(view)
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        visualEffectView.frame = bounds
        tintView.frame = visualEffectView.bounds
    }

    public override func layout() {
        super.layout()
        visualEffectView.frame = bounds
        tintView.frame = visualEffectView.bounds
        let path = CGPath(
            roundedRect: bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        layer?.shadowPath = path
    }

    public override func mouseDown(with event: NSEvent) {
        if !consumesMouseDown {
            super.mouseDown(with: event)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        if !consumesMouseDown {
            super.mouseDragged(with: event)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if !consumesMouseDown {
            super.mouseUp(with: event)
        }
    }
}

/// CoreGraphics drawing helper for ultra-compact frosted-style floating pills on the capture canvas
/// (e.g., `1440 × 900` dimension badge and brief `窗口 · 2/4` hierarchy cycling badge).
@MainActor
public enum CompactPillBadge {
    /// Computes the bounding rect for a `primary` (+ optional `secondary`) badge anchored neatly
    /// above the top-left corner of `selectionRect`, falling inside top-left if near the screen top.
    public static func layoutRect(
        primary: String,
        secondary: String? = nil,
        around selectionRect: CGRect,
        in bounds: CGRect
    ) -> CGRect {
        let contentSize = measure(primary: primary, secondary: secondary)
        let padX: CGFloat = 8
        let padY: CGFloat = 3.5
        let size = CGSize(
            width: ceil(contentSize.width + padX * 2),
            height: ceil(contentSize.height + padY * 2)
        )

        var x = selectionRect.minX
        var y = selectionRect.maxY + 6
        if y + size.height > bounds.maxY - 6 {
            y = max(bounds.minY + 6, selectionRect.maxY - size.height - 6)
            x = selectionRect.minX + 6
        }
        x = min(max(x, bounds.minX + 6), bounds.maxX - size.width - 6)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// Draws the compact pill badge and returns its final frame so overlays (like the magnifier)
    /// can smoothly avoid overlapping it.
    @discardableResult
    public static func draw(
        primary: String,
        secondary: String? = nil,
        around selectionRect: CGRect,
        in bounds: CGRect,
        context ctx: CGContext
    ) -> CGRect {
        let badgeRect = layoutRect(primary: primary, secondary: secondary, around: selectionRect, in: bounds)
        let padX: CGFloat = 8

        let primaryAttr = NSAttributedString(string: primary, attributes: primaryAttributes)
        let primarySize = primaryAttr.size()

        ctx.saveGState()
        let cornerRadius: CGFloat = 6
        let path = CGPath(
            roundedRect: badgeRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        ctx.setShadow(
            offset: CGSize(width: 0, height: -2),
            blur: 6,
            color: NSColor.black.withAlphaComponent(0.28).cgColor
        )
        ctx.setFillColor(SnapCastPalette.badgeSurface.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(SnapCastPalette.badgeBorder.cgColor)
        ctx.setLineWidth(0.5)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        let textY = badgeRect.minY + ((badgeRect.height - primarySize.height) / 2).rounded()
        primaryAttr.draw(at: NSPoint(x: badgeRect.minX + padX, y: textY))

        if let secondary, !secondary.isEmpty {
            let dotAttr = NSAttributedString(string: "  ·  ", attributes: separatorAttributes)
            let secAttr = NSAttributedString(string: secondary, attributes: secondaryAttributes)
            let dotX = badgeRect.minX + padX + primarySize.width
            dotAttr.draw(at: NSPoint(x: dotX, y: textY))
            secAttr.draw(at: NSPoint(x: dotX + dotAttr.size().width, y: textY))
        }

        return badgeRect
    }

    private static var primaryAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
    }

    private static var separatorAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.42)
        ]
    }

    private static var secondaryAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: SnapCastPalette.feishuBlueActiveIcon
        ]
    }

    private static func measure(primary: String, secondary: String?) -> CGSize {
        let pSize = (primary as NSString).size(withAttributes: primaryAttributes)
        guard let secondary, !secondary.isEmpty else { return pSize }
        let sepSize = ("  ·  " as NSString).size(withAttributes: separatorAttributes)
        let sSize = (secondary as NSString).size(withAttributes: secondaryAttributes)
        return CGSize(
            width: pSize.width + sepSize.width + sSize.width,
            height: max(pSize.height, sSize.height)
        )
    }
}
