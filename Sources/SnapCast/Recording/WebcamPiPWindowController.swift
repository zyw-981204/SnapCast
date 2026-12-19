@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import QuartzCore

/// Thread-safe holder managing `AVCaptureSession` start/stop strictly on a dedicated background serial queue
/// so starting never stalls `@MainActor` and stopping immediately turns off the hardware camera LED.
private final class WebcamSessionRunner: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "uno.zywcly.snapcast.webcam-session",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var activeSession: AVCaptureSession?

    func startSession() async -> AVCaptureSession? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                guard let device = AVCaptureDevice.default(for: .video) else {
                    continuation.resume(returning: nil)
                    return
                }

                let session = AVCaptureSession()
                session.beginConfiguration()
                if session.canSetSessionPreset(.hd1280x720) {
                    session.sessionPreset = .hd1280x720
                } else if session.canSetSessionPreset(.medium) {
                    session.sessionPreset = .medium
                }

                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    guard session.canAddInput(input) else {
                        session.commitConfiguration()
                        continuation.resume(returning: nil)
                        return
                    }
                    session.addInput(input)
                } catch {
                    session.commitConfiguration()
                    continuation.resume(returning: nil)
                    return
                }

                session.commitConfiguration()
                session.startRunning()

                self.lock.lock()
                let previous = self.activeSession
                self.activeSession = session
                self.lock.unlock()

                if let previous {
                    Self.teardown(previous)
                }

                continuation.resume(returning: session)
            }
        }
    }

    func stopSession() {
        lock.lock()
        let session = activeSession
        activeSession = nil
        lock.unlock()

        guard let session else { return }
        queue.async {
            Self.teardown(session)
        }
    }

    func stopSpecificSession(_ session: AVCaptureSession) {
        lock.lock()
        if activeSession === session {
            activeSession = nil
        }
        lock.unlock()

        queue.async {
            Self.teardown(session)
        }
    }

    private static func teardown(_ session: AVCaptureSession) {
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()
    }
}

/// Interactive circular webcam preview surface supporting drag-anywhere, scroll-wheel resize (`96–220pt`),
/// double-click preset cycling, and right-click size/close menu.
@MainActor
private final class WebcamCircleView: NSView {
    private let shadowPadding: CGFloat
    private let shadowHostLayer = CALayer()
    private let circleMaskLayer = CALayer()
    private let previewLayer: AVCaptureVideoPreviewLayer

    private var lastMouseGlobalLocation: NSPoint?

    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onScrollResize: ((CGFloat) -> Void)?
    var onSetPresetDiameter: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onClose: (() -> Void)?

    init(frame: NSRect, shadowPadding: CGFloat, session: AVCaptureSession) {
        self.shadowPadding = shadowPadding
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frame)

        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor

        shadowHostLayer.masksToBounds = false
        shadowHostLayer.shadowColor = NSColor.black.cgColor
        shadowHostLayer.shadowOpacity = 0.36
        shadowHostLayer.shadowRadius = 10
        shadowHostLayer.shadowOffset = CGSize(width: 0, height: -4)

        circleMaskLayer.masksToBounds = true
        circleMaskLayer.backgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).cgColor
        circleMaskLayer.borderWidth = 2.0
        circleMaskLayer.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor

        previewLayer.videoGravity = .resizeAspectFill
        configureMirroring()

        circleMaskLayer.addSublayer(previewLayer)
        shadowHostLayer.addSublayer(circleMaskLayer)
        layer?.addSublayer(shadowHostLayer)

        layoutCircleLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func detachSession() {
        previewLayer.session = nil
    }

    override func layout() {
        super.layout()
        layoutCircleLayers()
        configureMirroring()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureMirroring()
    }

    private func layoutCircleLayers() {
        let circleRect = bounds.insetBy(dx: shadowPadding, dy: shadowPadding)
        let diameter = max(1, min(circleRect.width, circleRect.height))
        let centeredRect = CGRect(
            x: ((bounds.width - diameter) / 2).rounded(),
            y: ((bounds.height - diameter) / 2).rounded(),
            width: diameter,
            height: diameter
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowHostLayer.frame = centeredRect
        shadowHostLayer.shadowPath = CGPath(ellipseIn: CGRect(origin: .zero, size: centeredRect.size), transform: nil)

        circleMaskLayer.frame = CGRect(origin: .zero, size: centeredRect.size)
        circleMaskLayer.cornerRadius = diameter / 2.0

        previewLayer.frame = circleMaskLayer.bounds
        CATransaction.commit()
    }

    private func configureMirroring() {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
    }

    // MARK: - Hit Testing & Pointer Interaction

    private func isInsideCircle(_ localPoint: CGPoint) -> Bool {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(1, (min(bounds.width, bounds.height) - shadowPadding * 2) / 2.0)
        return hypot(localPoint.x - center.x, localPoint.y - center.y) <= radius + 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return isInsideCircle(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        lastMouseGlobalLocation = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previous = lastMouseGlobalLocation else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        if abs(dx) > 0.2 || abs(dy) > 0.2 {
            onDragDelta?(dx, dy)
            lastMouseGlobalLocation = current
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseGlobalLocation = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.45 : event.scrollingDeltaY * 4.5
        guard abs(delta) > 0.05 else { return }
        onScrollResize?(delta)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "摄像头画中画")

        for (label, diameter) in [("小 (108px)", 108), ("中 (144px)", 144), ("大 (192px)", 192)] {
            let item = NSMenuItem(title: label, action: #selector(handlePresetSize(_:)), keyEquivalent: "")
            item.target = self
            item.tag = diameter
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭摄像头画中画", action: #selector(handleClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func handlePresetSize(_ sender: NSMenuItem) {
        onSetPresetDiameter?(CGFloat(sender.tag))
    }

    @objc private func handleClose() {
        onClose?()
    }
}

/// Manages a borderless draggable circular webcam PiP floating panel during screen recordings.
/// Intentionally NOT excluded from `SCContentFilter` so `ScreenCaptureKit` captures it natively
/// at 60fps with zero manual pixel-buffer compositing overhead.
@MainActor
public final class WebcamPiPWindowController {
    private let minDiameter: CGFloat = 96
    private let maxDiameter: CGFloat = 220
    private let defaultDiameter: CGFloat = 144
    private let shadowPadding: CGFloat = 14

    private let sessionRunner = WebcamSessionRunner()
    private var panel: NSPanel?
    private var circleView: WebcamCircleView?
    private var currentDiameter: CGFloat = 144
    private var sessionToken: UInt64 = 0

    public init() {}

    deinit {
        sessionRunner.stopSession()
    }

    /// Lazily checks/requests camera authorization and starts a circular webcam PiP panel anchored
    /// inside `insideRectAppKit`. Returns `false` cleanly if no camera exists or access is denied.
    public func start(insideRectAppKit: CGRect, on screen: NSScreen) async -> Bool {
        stop()

        sessionToken &+= 1
        let activeToken = sessionToken

        // Fail fast before requesting TCC camera access if this Mac (e.g., Mac mini) has no camera attached.
        guard AVCaptureDevice.default(for: .video) != nil else {
            return false
        }

        // Check authorization lazily only when the user opts into Webcam PiP.
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard granted, sessionToken == activeToken else { return false }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }

        guard let session = await sessionRunner.startSession() else {
            return false
        }

        // If `stop()` or a newer `start()` ran while hardware was waking up, turn off LED immediately.
        guard sessionToken == activeToken else {
            sessionRunner.stopSpecificSession(session)
            return false
        }

        presentPanel(
            with: session,
            insideRectAppKit: insideRectAppKit,
            screen: screen
        )
        return true
    }

    /// Immediately detaches preview, closes the circular PiP panel, and stops `AVCaptureSession`
    /// on the background serial queue so the camera LED extinguishes immediately.
    public func stop() {
        sessionToken &+= 1

        circleView?.detachSession()
        circleView = nil

        if let existingPanel = panel {
            existingPanel.orderOut(nil)
            existingPanel.close()
            panel = nil
        }

        sessionRunner.stopSession()
    }

    // MARK: - Panel Setup & Interactions

    private func presentPanel(
        with session: AVCaptureSession,
        insideRectAppKit rect: CGRect,
        screen: NSScreen
    ) {
        let fitCap = min(rect.width, rect.height) * 0.45
        let initialDiameter = min(max(min(defaultDiameter, fitCap), minDiameter), maxDiameter).rounded()
        currentDiameter = initialDiameter

        let panelDimension = initialDiameter + shadowPadding * 2
        let inset: CGFloat = 16
        let visible = screen.visibleFrame

        // Anchor neatly in the bottom-right corner of the recording region (clamped inside screen visible frame).
        let rawX = rect.maxX - initialDiameter - inset - shadowPadding
        let rawY = rect.minY + inset - shadowPadding
        let clampedX = min(max(rawX, visible.minX - shadowPadding + 4), visible.maxX - panelDimension + shadowPadding - 4)
        let clampedY = min(max(rawY, visible.minY - shadowPadding + 4), visible.maxY - panelDimension + shadowPadding - 4)

        let frame = CGRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: panelDimension,
            height: panelDimension
        )

        let pipPanel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pipPanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        pipPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pipPanel.isOpaque = false
        pipPanel.backgroundColor = .clear
        pipPanel.hasShadow = false
        pipPanel.isMovable = false
        pipPanel.hidesOnDeactivate = false
        pipPanel.isReleasedWhenClosed = false

        let view = WebcamCircleView(
            frame: CGRect(origin: .zero, size: frame.size),
            shadowPadding: shadowPadding,
            session: session
        )
        view.autoresizingMask = [.width, .height]
        view.onDragDelta = { [weak self] dx, dy in
            guard let self, let panel = self.panel else { return }
            var origin = panel.frame.origin
            origin.x += dx
            origin.y += dy
            panel.setFrameOrigin(origin)
        }
        view.onScrollResize = { [weak self] delta in
            guard let self else { return }
            self.setDiameter(self.currentDiameter + delta)
        }
        view.onSetPresetDiameter = { [weak self] diameter in
            self?.setDiameter(diameter)
        }
        view.onDoubleClick = { [weak self] in
            self?.cyclePresetDiameter()
        }
        view.onClose = { [weak self] in
            self?.stop()
        }

        pipPanel.contentView = view
        pipPanel.orderFrontRegardless()

        self.panel = pipPanel
        self.circleView = view
    }

    private func cyclePresetDiameter() {
        let next: CGFloat
        if currentDiameter < 126 {
            next = 144
        } else if currentDiameter < 170 {
            next = 192
        } else {
            next = 108
        }
        setDiameter(next)
    }

    private func setDiameter(_ target: CGFloat) {
        guard let panel else { return }
        let clamped = min(max(target, minDiameter), maxDiameter).rounded()
        guard abs(clamped - currentDiameter) >= 0.5 else { return }
        currentDiameter = clamped

        let oldFrame = panel.frame
        let newSide = clamped + shadowPadding * 2
        let newFrame = CGRect(
            x: (oldFrame.midX - newSide / 2).rounded(),
            y: (oldFrame.midY - newSide / 2).rounded(),
            width: newSide,
            height: newSide
        )
        panel.setFrame(newFrame, display: true, animate: false)
    }
}
