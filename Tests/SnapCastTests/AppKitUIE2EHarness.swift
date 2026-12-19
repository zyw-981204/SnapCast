import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SnapCastApp
@testable import SnapCastCore

/// Shared real-event AppKit UI E2E harness for `ScreenshotUIE2ETests` and `RecordingAndAppUIE2ETests`.
/// Drives genuine `NSWindow.sendEvent(_:)` / `NSView.hitTest(_:)` / `cacheDisplay` flows with zero mocking
/// of AppKit event routing.
@MainActor
enum AppKitUIE2EHarness {
    static let standardCanvasSize = CGSize(width: 800, height: 600)
    static let standardCanvasFrame = CGRect(origin: .zero, size: standardCanvasSize)
    static let standardBackingScale: CGFloat = 2.0

    /// Ensures `NSApplication.shared` is initialized in accessory mode and returns an online `NSScreen`.
    @discardableResult
    static func ensureAppAndScreen() throws -> NSScreen {
        let app = NSApplication.shared
        if app.activationPolicy() != .accessory {
            app.setActivationPolicy(.accessory)
        }
        return try #require(
            NSScreen.main ?? NSScreen.screens.first,
            "An active NSScreen is required to run AppKit UI E2E tests"
        )
    }

    /// Pumps the main RunLoop briefly so AppKit layout/CATransaction/async callbacks settle.
    static func pumpRunLoop(milliseconds: Int = 25) {
        let deadline = Date().addingTimeInterval(Double(milliseconds) / 1000.0)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: deadline)
        }
    }

    // MARK: - Real NSEvent Factories

    static func makeMouseEvent(
        type: NSEvent.EventType,
        windowPoint: CGPoint,
        windowNumber: Int,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: Int.random(in: 1...1_000_000),
                clickCount: clickCount,
                pressure: type == .leftMouseUp ? 0.0 : 1.0
            ),
            "Failed to construct NSEvent mouse event \(type)"
        )
    }

    static func makeKeyEvent(
        keyCode: UInt16,
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifierFlags: NSEvent.ModifierFlags = [],
        windowNumber: Int
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
                isARepeat: false,
                keyCode: keyCode
            ),
            "Failed to construct NSEvent keyDown event keyCode=\(keyCode)"
        )
    }

    static func makeScrollWheelEvent(deltaY: Int32) throws -> NSEvent {
        let cgEvent = try #require(
            CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 1,
                wheel1: deltaY,
                wheel2: 0,
                wheel3: 0
            ),
            "Failed to construct CGEvent scrollWheel event"
        )
        return try #require(
            NSEvent(cgEvent: cgEvent),
            "Failed to bridge scrollWheel CGEvent to NSEvent"
        )
    }

    // MARK: - Real Window Hit-Test & Event Dispatch

    /// Computes a view's center in its window's contentView coordinate space.
    static func centerInContentView(of view: NSView, in window: NSWindow) throws -> CGPoint {
        let contentView = try #require(window.contentView)
        contentView.layoutSubtreeIfNeeded()
        let localCenter = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        return contentView.convert(localCenter, from: view)
    }

    /// Verifies that `window.contentView?.hitTest(pt)` hits `expectedControl` directly (not swallowed
    /// by an overlay or glass container) and accepts first-mouse events.
    @discardableResult
    static func assertHitTestHitsControl(
        _ expectedControl: NSControl,
        in window: NSWindow,
        label: String = ""
    ) throws -> CGPoint {
        let contentView = try #require(window.contentView)
        contentView.layoutSubtreeIfNeeded()

        let windowPoint = try centerInContentView(of: expectedControl, in: window)
        #expect(
            contentView.bounds.contains(windowPoint),
            "Control \(label.isEmpty ? expectedControl.accessibilityIdentifier() : label) center \(windowPoint) falls outside contentView bounds \(contentView.bounds)"
        )

        let hit = contentView.hitTest(windowPoint)
        #expect(
            hit != nil,
            "hitTest returned nil for control \(label.isEmpty ? expectedControl.accessibilityIdentifier() : label) at \(windowPoint)"
        )
        #expect(
            hit === expectedControl,
            "hitTest at \(windowPoint) hit \(String(describing: hit)) instead of expected NSControl \(expectedControl.accessibilityIdentifier())"
        )

        let probeDown = try makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: windowPoint,
            windowNumber: window.windowNumber
        )
        #expect(
            expectedControl.acceptsFirstMouse(for: probeDown),
            "Control \(expectedControl.accessibilityIdentifier()) must accept first mouse inside .nonactivatingPanel"
        )
        return windowPoint
    }

    /// Hit-tests `control` in `window` and clicks its real center via `window.sendEvent(...)`.
    static func realClickControl(
        _ control: NSControl,
        in window: NSWindow,
        label: String = ""
    ) throws {
        let windowPoint = try assertHitTestHitsControl(control, in: window, label: label)
        try realClick(at: windowPoint, in: window)
    }

    /// Sends real `leftMouseDown` + `leftMouseUp` through `window.sendEvent(_:)`.
    static func realClick(
        at windowPoint: CGPoint,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) throws {
        let down = try makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: windowPoint,
            windowNumber: window.windowNumber,
            clickCount: clickCount,
            modifierFlags: modifierFlags
        )
        let up = try makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: windowPoint,
            windowNumber: window.windowNumber,
            clickCount: clickCount,
            modifierFlags: modifierFlags
        )
        window.sendEvent(down)
        window.sendEvent(up)
    }

    /// Sends real `leftMouseDown` -> interpolated `leftMouseDragged` -> `leftMouseUp` through `window.sendEvent(_:)`.
    static func realDrag(
        from start: CGPoint,
        to end: CGPoint,
        steps: Int = 6,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) throws {
        let down = try makeMouseEvent(
            type: .leftMouseDown,
            windowPoint: start,
            windowNumber: window.windowNumber,
            modifierFlags: modifierFlags
        )
        window.sendEvent(down)

        let totalSteps = max(steps, 1)
        for step in 1...totalSteps {
            let t = CGFloat(step) / CGFloat(totalSteps)
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            let drag = try makeMouseEvent(
                type: .leftMouseDragged,
                windowPoint: pt,
                windowNumber: window.windowNumber,
                modifierFlags: modifierFlags
            )
            window.sendEvent(drag)
        }

        let up = try makeMouseEvent(
            type: .leftMouseUp,
            windowPoint: end,
            windowNumber: window.windowNumber,
            modifierFlags: modifierFlags
        )
        window.sendEvent(up)
    }

    /// Sends a real `keyDown` event through `window.sendEvent(_:)`.
    static func realKeyDown(
        keyCode: UInt16,
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifierFlags: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) throws {
        let event = try makeKeyEvent(
            keyCode: keyCode,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            modifierFlags: modifierFlags,
            windowNumber: window.windowNumber
        )
        window.sendEvent(event)
    }

    // MARK: - View Snapshot & Pixel Inspection

    /// Renders an `NSView` hierarchy via AppKit's real `bitmapImageRepForCachingDisplay` + `cacheDisplay`.
    static func captureViewImage(_ view: NSView) throws -> CGImage {
        view.layoutSubtreeIfNeeded()
        let rep = try #require(
            view.bitmapImageRepForCachingDisplay(in: view.bounds),
            "bitmapImageRepForCachingDisplay returned nil"
        )
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.cgImage, "Failed to extract CGImage from NSBitmapImageRep")
    }

    /// Normalizes any `CGImage` into a deterministic top-left RGBA8 sRGB byte buffer for pixel assertions.
    struct PixelBuffer {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(cgImage: CGImage) throws {
            let w = cgImage.width
            let h = cgImage.height
            self.width = w
            self.height = h
            let bytesPerRow = w * 4
            var data = [UInt8](repeating: 0, count: bytesPerRow * h)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

            let ok = data.withUnsafeMutableBytes { rawPtr -> Bool in
                guard let base = rawPtr.baseAddress,
                      let ctx = CGContext(
                          data: base,
                          width: w,
                          height: h,
                          bitsPerComponent: 8,
                          bytesPerRow: bytesPerRow,
                          space: colorSpace,
                          bitmapInfo: bitmapInfo
                      )
                else {
                    return false
                }
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            try #require(ok, "Failed to rasterize CGImage into RGBA8 pixel buffer")
            self.bytes = data
        }

        /// Reads sRGB `(r, g, b, a)` in `[0, 1]` using AppKit bottom-left logical coordinates.
        func rgba(atLogicalPoint pt: CGPoint, logicalSize: CGSize) -> (r: Double, g: Double, b: Double, a: Double) {
            let scaleX = CGFloat(width) / max(logicalSize.width, 1)
            let scaleY = CGFloat(height) / max(logicalSize.height, 1)
            let px = min(max(Int((pt.x * scaleX).rounded(.down)), 0), width - 1)
            let pyFromBottom = min(max(Int((pt.y * scaleY).rounded(.down)), 0), height - 1)
            let row = (height - 1) - pyFromBottom
            let offset = (row * width + px) * 4
            return (
                r: Double(bytes[offset]) / 255.0,
                g: Double(bytes[offset + 1]) / 255.0,
                b: Double(bytes[offset + 2]) / 255.0,
                a: Double(bytes[offset + 3]) / 255.0
            )
        }

        /// Counts pixels inside `logicalRect` (bottom-left AppKit coords) matching `predicate`.
        func countMatching(
            inLogicalRect rect: CGRect,
            logicalSize: CGSize,
            predicate: (_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> Bool
        ) -> Int {
            let scaleX = CGFloat(width) / max(logicalSize.width, 1)
            let scaleY = CGFloat(height) / max(logicalSize.height, 1)

            let minX = min(max(Int((rect.minX * scaleX).rounded(.down)), 0), width - 1)
            let maxX = min(max(Int((rect.maxX * scaleX).rounded(.up)), 0), width - 1)
            let minYBottom = min(max(Int((rect.minY * scaleY).rounded(.down)), 0), height - 1)
            let maxYBottom = min(max(Int((rect.maxY * scaleY).rounded(.up)), 0), height - 1)
            guard minX <= maxX, minYBottom <= maxYBottom else { return 0 }

            var count = 0
            for pyBottom in minYBottom...maxYBottom {
                let row = (height - 1) - pyBottom
                let rowOffset = row * width * 4
                for px in minX...maxX {
                    let offset = rowOffset + px * 4
                    let r = Double(bytes[offset]) / 255.0
                    let g = Double(bytes[offset + 1]) / 255.0
                    let b = Double(bytes[offset + 2]) / 255.0
                    let a = Double(bytes[offset + 3]) / 255.0
                    if predicate(r, g, b, a) {
                        count += 1
                    }
                }
            }
            return count
        }
    }

    static func isStrongRed(r: Double, g: Double, b: Double, a: Double) -> Bool {
        a > 0.7 && r > 0.7 && g < 0.35 && b < 0.35
    }

    /// Computes mean absolute RGB channel delta (`0...255`) inside a bottom-left logical rect between two images.
    static func meanAbsoluteRGBDiff(
        between lhs: CGImage,
        and rhs: CGImage,
        inLogicalRect rect: CGRect,
        logicalSize: CGSize
    ) throws -> Double {
        let bufA = try PixelBuffer(cgImage: lhs)
        let bufB = try PixelBuffer(cgImage: rhs)
        #expect(bufA.width == bufB.width && bufA.height == bufB.height)

        let scaleX = CGFloat(bufA.width) / max(logicalSize.width, 1)
        let scaleY = CGFloat(bufA.height) / max(logicalSize.height, 1)

        let minX = min(max(Int((rect.minX * scaleX).rounded(.down)), 0), bufA.width - 1)
        let maxX = min(max(Int((rect.maxX * scaleX).rounded(.up)), 0), bufA.width - 1)
        let minYBottom = min(max(Int((rect.minY * scaleY).rounded(.down)), 0), bufA.height - 1)
        let maxYBottom = min(max(Int((rect.maxY * scaleY).rounded(.up)), 0), bufA.height - 1)
        guard minX <= maxX, minYBottom <= maxYBottom else { return 0 }

        var sum: Double = 0
        var samples = 0
        for pyBottom in minYBottom...maxYBottom {
            let row = (bufA.height - 1) - pyBottom
            let rowOffset = row * bufA.width * 4
            for px in minX...maxX {
                let offset = rowOffset + px * 4
                let dr = abs(Double(bufA.bytes[offset]) - Double(bufB.bytes[offset]))
                let dg = abs(Double(bufA.bytes[offset + 1]) - Double(bufB.bytes[offset + 1]))
                let db = abs(Double(bufA.bytes[offset + 2]) - Double(bufB.bytes[offset + 2]))
                sum += (dr + dg + db) / 3.0
                samples += 1
            }
        }
        return samples > 0 ? sum / Double(samples) : 0
    }

    // MARK: - Synthetic Retina Fixtures

    /// Renders a synthetic Retina `CGImage` at `logicalSize * scale` using AppKit bottom-left coordinates.
    static func makeRetinaImage(
        logicalSize: CGSize = standardCanvasSize,
        scale: CGFloat = standardBackingScale,
        draw: (CGContext, CGSize) -> Void
    ) throws -> CGImage {
        let pxW = Int((logicalSize.width * scale).rounded())
        let pxH = Int((logicalSize.height * scale).rounded())
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(
            CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: pxW * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        draw(ctx, logicalSize)
        return try #require(ctx.makeImage())
    }

    /// Clean mock desktop UI fixture with neutral gray canvas, crisp white cards,
    /// high-contrast striped detail block (for mosaic/blur pixel mutation tests), and clear geometric edges.
    static func makeDesktopUIFixture(
        logicalSize: CGSize = standardCanvasSize,
        scale: CGFloat = standardBackingScale
    ) throws -> CGImage {
        try makeRetinaImage(logicalSize: logicalSize, scale: scale) { ctx, size in
            // Soft neutral desktop canvas (#ECEFF4 — explicitly non-red so red-rect pixel tests have zero false positives)
            ctx.setFillColor(CGColor(srgbRed: 0.925, green: 0.937, blue: 0.957, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))

            // Subtle top window header bar
            ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.87, blue: 0.91, alpha: 1))
            ctx.fill(CGRect(x: 80, y: size.height - 86, width: size.width - 160, height: 34))

            // Main clean white card
            let cardRect = CGRect(x: 80, y: 120, width: size.width - 160, height: size.height - 206)
            ctx.setFillColor(CGColor(srgbRed: 0.985, green: 0.990, blue: 0.996, alpha: 1))
            ctx.fill(cardRect)
            ctx.setStrokeColor(CGColor(srgbRed: 0.72, green: 0.76, blue: 0.82, alpha: 1))
            ctx.setLineWidth(1.5)
            ctx.stroke(cardRect)

            // Left crisp slate UI widget box (good target for Red Rect + Pixel Ruler)
            let leftCard = CGRect(x: 130, y: 290, width: 230, height: 150)
            ctx.setFillColor(CGColor(srgbRed: 0.91, green: 0.94, blue: 0.98, alpha: 1))
            ctx.fill(leftCard)
            ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.42, blue: 0.72, alpha: 1))
            ctx.setLineWidth(2.0)
            ctx.stroke(leftCard)

            // Right high-contrast checkerboard strip (proves Mosaic & Blur genuinely mutate pixels)
            let checkerOrigin = CGPoint(x: 420, y: 210)
            let tile: CGFloat = 10
            for row in 0..<18 {
                for col in 0..<24 {
                    let isDark = (row + col).isMultiple(of: 2)
                    if isDark {
                        ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.18, blue: 0.28, alpha: 1))
                    } else {
                        ctx.setFillColor(CGColor(srgbRed: 0.86, green: 0.92, blue: 0.98, alpha: 1))
                    }
                    ctx.fill(CGRect(
                        x: checkerOrigin.x + CGFloat(col) * tile,
                        y: checkerOrigin.y + CGFloat(row) * tile,
                        width: tile,
                        height: tile
                    ))
                }
            }

            // Crisp text lines inside left card
            let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 15, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.14, green: 0.18, blue: 0.25, alpha: 1)
            ]
            let lines = ["SnapCast E2E Canvas", "Vector & Privacy Suite"]
            for (idx, text) in lines.enumerated() {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                ctx.textPosition = CGPoint(x: leftCard.minX + 18, y: leftCard.maxY - 46 - CGFloat(idx) * 28)
                CTLineDraw(line, ctx)
            }
        }
    }

    /// Synthetic Retina fixture with crisp high-contrast fake credentials for `D` Smart Redact E2E.
    static func makeSensitiveCredentialsFixture(
        logicalSize: CGSize = standardCanvasSize,
        scale: CGFloat = standardBackingScale
    ) throws -> CGImage {
        try makeRetinaImage(logicalSize: logicalSize, scale: scale) { ctx, size in
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))

            let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 22, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.04, green: 0.05, blue: 0.07, alpha: 1)
            ]

            let lines = [
                "Token: ghp_MockGitHubToken1234567890abcdef",
                "Email: mock.user@example.com",
                "Key: sk-proj-9876543210ABCDEF123456"
            ]
            var y: CGFloat = 410
            for lineText in lines {
                let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: lineText, attributes: attrs))
                ctx.textPosition = CGPoint(x: 120, y: y)
                CTLineDraw(ctLine, ctx)
                y -= 66
            }
        }
    }

    /// Synthetic Retina fixture with uniform light margin around a crisp dark-blue card for Auto-Trim (`T`) E2E.
    static func makeAutoTrimFixture(
        innerCardRect: CGRect,
        logicalSize: CGSize = standardCanvasSize,
        scale: CGFloat = standardBackingScale
    ) throws -> CGImage {
        try makeRetinaImage(logicalSize: logicalSize, scale: scale) { ctx, size in
            ctx.setAllowsAntialiasing(false)
            ctx.setFillColor(CGColor(srgbRed: 245.0 / 255.0, green: 246.0 / 255.0, blue: 247.0 / 255.0, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))

            ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.35, blue: 0.88, alpha: 1))
            ctx.fill(innerCardRect)
        }
    }

    // MARK: - Screenshot Overlay Builder & Spy Delegate

    @MainActor
    final class SpyScreenshotDelegate: ScreenshotOverlayViewDelegate {
        var hoverActivatedCount = 0
        var lockCount = 0
        var clearSelectionCount = 0
        var cancelCount = 0
        var copiedRect: CGRect?
        var copiedAnnotations: [AnnotationItem] = []
        var savedRect: CGRect?
        var pinnedRect: CGRect?
        var ocrRect: CGRect?
        var beautifiedCopiedImage: CGImage?
        var beautifiedSavedImage: CGImage?
        var beautifiedPinnedImage: CGImage?
        var copiedColorHex: String?

        func overlayViewDidActivateHover(_ view: ScreenshotOverlayView) { hoverActivatedCount += 1 }
        func overlayViewDidLockSelection(_ view: ScreenshotOverlayView) { lockCount += 1 }
        func overlayViewDidClearSelection(_ view: ScreenshotOverlayView) { clearSelectionCount += 1 }
        func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String) { copiedColorHex = hex }
        func overlayView(_ view: ScreenshotOverlayView, didRequestCopy selectionRect: CGRect, annotations: [AnnotationItem]) {
            copiedRect = selectionRect
            copiedAnnotations = annotations
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestSave selectionRect: CGRect, annotations: [AnnotationItem]) {
            savedRect = selectionRect
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestSaveAndCopyPath selectionRect: CGRect, annotations: [AnnotationItem]) {}
        func overlayView(_ view: ScreenshotOverlayView, didRequestCopyBase64 selectionRect: CGRect, annotations: [AnnotationItem]) {}
        func overlayView(_ view: ScreenshotOverlayView, didRequestPin selectionRect: CGRect, annotations: [AnnotationItem]) {
            pinnedRect = selectionRect
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestOCR selectionRect: CGRect, annotations: [AnnotationItem]) {
            ocrRect = selectionRect
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect) {}
        func overlayView(_ view: ScreenshotOverlayView, didRequestScrollCapture selectionRect: CGRect) {}
        func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedCopy image: CGImage, annotations: [AnnotationItem]) {
            beautifiedCopiedImage = image
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedSave image: CGImage, annotations: [AnnotationItem]) {
            beautifiedSavedImage = image
        }
        func overlayView(_ view: ScreenshotOverlayView, didRequestBeautifiedPin image: CGImage, selectionRect: CGRect, annotations: [AnnotationItem]) {
            beautifiedPinnedImage = image
        }
        func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView) {
            cancelCount += 1
        }
    }

    struct OverlayFixture {
        let panel: ScreenshotOverlayPanel
        let view: ScreenshotOverlayView
        let engine: BoundarySessionEngine
        let delegate: SpyScreenshotDelegate

        @MainActor
        func teardown() {
            view.cancelPendingTasks()
            view.delegate = nil
            panel.onEscapePressed = nil
            panel.orderOut(nil)
            panel.close()
            engine.teardown()
        }
    }

    static func makeOverlayFixture(
        image: CGImage,
        canvasSize: CGSize = standardCanvasSize,
        scale: CGFloat = standardBackingScale
    ) throws -> OverlayFixture {
        let screen = try ensureAppAndScreen()
        let displayID = ScreenFreezeCapture.displayID(for: screen) ?? CGMainDisplayID()
        let canvasFrame = CGRect(origin: screen.frame.origin, size: canvasSize)

        let capture = FrozenDisplayCapture(
            displayID: displayID,
            screen: screen,
            scDisplay: nil,
            image: image,
            backingScaleFactor: scale,
            screenFrame: canvasFrame
        )
        let engine = BoundarySessionEngine(
            screenFrame: canvasFrame,
            visibleFrame: canvasFrame,
            primaryScreenHeight: screen.frame.height,
            backingScale: scale,
            frozenImage: image,
            windows: []
        )
        let panel = ScreenshotOverlayPanel(
            screen: screen,
            displayID: displayID,
            contentRect: canvasFrame
        )
        let view = ScreenshotOverlayView(
            capture: capture,
            boundaryEngine: engine,
            showMagnifierOnHover: false
        )
        let spy = SpyScreenshotDelegate()
        view.delegate = spy
        panel.contentView = view
        panel.onEscapePressed = { [weak view] in
            view?.handleEscapeKey()
        }

        // Present cleanly in window server so firstResponder, field editor, and cacheDisplay are 100% live.
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view)
        view.layoutSubtreeIfNeeded()

        return OverlayFixture(panel: panel, view: view, engine: engine, delegate: spy)
    }
}
