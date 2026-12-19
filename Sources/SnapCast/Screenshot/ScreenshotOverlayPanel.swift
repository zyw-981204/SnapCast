import AppKit

/// Full-screen borderless non-activating `NSPanel` covering a single online `NSScreen`
/// during an active screenshot capture session.
///
/// Uses `.screenSaver` level and `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`
/// so the overlay appears cleanly over fullscreen Spaces without stealing Space focus or
/// requiring Accessibility permissions.
@MainActor
public final class ScreenshotOverlayPanel: NSPanel {
    public let displayID: CGDirectDisplayID
    public var onEscapePressed: (() -> Void)?

    public init(screen: NSScreen, displayID: CGDirectDisplayID, contentRect: CGRect? = nil) {
        let targetFrame = contentRect ?? screen.frame
        self.displayID = displayID
        super.init(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .screenSaver
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.acceptsMouseMovedEvents = true
        self.ignoresMouseEvents = false
        self.isReleasedWhenClosed = false
        self.setFrame(targetFrame, display: true)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func cancelOperation(_ sender: Any?) {
        if let onEscapePressed {
            onEscapePressed()
        } else if let overlayView = contentView as? ScreenshotOverlayView {
            overlayView.handleEscapeKey()
        }
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
            return
        }
        super.keyDown(with: event)
    }
}
