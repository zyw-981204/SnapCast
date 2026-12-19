import AppKit
import CoreGraphics
import QuartzCore

/// Lock-protected holder so event monitors and overlay panel teardown stay safe across `stop()` and Swift 6 `deinit`.
private final class ClickRippleResourceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    func store(global: Any?, local: Any?) {
        lock.lock()
        globalMonitor = global
        localMonitor = local
        lock.unlock()
    }

    func takeMonitors() -> (global: Any?, local: Any?) {
        lock.lock()
        let result = (globalMonitor, localMonitor)
        globalMonitor = nil
        localMonitor = nil
        lock.unlock()
        return result
    }
}

/// Transparent full-screen layer-backed view animating expanding 60fps `CAShapeLayer` click ripples.
@MainActor
private final class ClickRippleCanvasView: NSView {
    private let screenFrame: CGRect
    private var activeLayers: [CALayer] = []
    private let maxConcurrentLayers = 24

    init(screenFrame: CGRect) {
        self.screenFrame = screenFrame
        super.init(frame: CGRect(origin: .zero, size: screenFrame.size))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    func emitRipple(atGlobalPoint globalPoint: CGPoint, isRightClick: Bool) {
        guard screenFrame.contains(globalPoint), let rootLayer = layer else { return }

        let localPoint = CGPoint(
            x: globalPoint.x - screenFrame.origin.x,
            y: globalPoint.y - screenFrame.origin.y
        )

        let ringColor: NSColor = isRightClick
            ? NSColor(srgbRed: 1.000, green: 0.584, blue: 0.000, alpha: 1.0) // #FF9500
            : NSColor(srgbRed: 0.200, green: 0.439, blue: 1.000, alpha: 1.0) // #3370FF

        // Trim oldest layers if clicking extremely fast.
        while activeLayers.count >= maxConcurrentLayers {
            let oldest = activeLayers.removeFirst()
            oldest.removeAllAnimations()
            oldest.removeFromSuperlayer()
        }

        let ringRadius: CGFloat = 24.0
        let ringBounds = CGRect(x: -ringRadius, y: -ringRadius, width: ringRadius * 2, height: ringRadius * 2)

        let ringLayer = CAShapeLayer()
        ringLayer.bounds = ringBounds
        ringLayer.position = localPoint
        ringLayer.path = CGPath(ellipseIn: ringBounds, transform: nil)
        ringLayer.fillColor = ringColor.withAlphaComponent(0.18).cgColor
        ringLayer.strokeColor = ringColor.withAlphaComponent(0.95).cgColor
        ringLayer.lineWidth = 2.6
        ringLayer.opacity = 0

        let dotRadius: CGFloat = 5.0
        let dotBounds = CGRect(x: -dotRadius, y: -dotRadius, width: dotRadius * 2, height: dotRadius * 2)
        let dotLayer = CAShapeLayer()
        dotLayer.bounds = dotBounds
        dotLayer.position = localPoint
        dotLayer.path = CGPath(ellipseIn: dotBounds, transform: nil)
        dotLayer.fillColor = ringColor.withAlphaComponent(0.82).cgColor
        dotLayer.opacity = 0

        rootLayer.addSublayer(ringLayer)
        rootLayer.addSublayer(dotLayer)
        activeLayers.append(ringLayer)
        activeLayers.append(dotLayer)

        let duration: CFTimeInterval = 0.35
        let timing = CAMediaTimingFunction(name: .easeOut)

        let ringScale = CABasicAnimation(keyPath: "transform.scale")
        ringScale.fromValue = 0.22
        ringScale.toValue = 1.28

        let ringOpacity = CABasicAnimation(keyPath: "opacity")
        ringOpacity.fromValue = 0.96
        ringOpacity.toValue = 0.0

        let ringLineWidth = CABasicAnimation(keyPath: "lineWidth")
        ringLineWidth.fromValue = 2.8
        ringLineWidth.toValue = 0.8

        let ringGroup = CAAnimationGroup()
        ringGroup.animations = [ringScale, ringOpacity, ringLineWidth]
        ringGroup.duration = duration
        ringGroup.timingFunction = timing
        ringGroup.fillMode = .forwards
        ringGroup.isRemovedOnCompletion = false

        let dotScale = CABasicAnimation(keyPath: "transform.scale")
        dotScale.fromValue = 0.85
        dotScale.toValue = 1.45

        let dotOpacity = CABasicAnimation(keyPath: "opacity")
        dotOpacity.fromValue = 0.85
        dotOpacity.toValue = 0.0

        let dotGroup = CAAnimationGroup()
        dotGroup.animations = [dotScale, dotOpacity]
        dotGroup.duration = 0.22
        dotGroup.timingFunction = timing
        dotGroup.fillMode = .forwards
        dotGroup.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.add(ringGroup, forKey: "clickRippleRing")
        dotLayer.add(dotGroup, forKey: "clickRippleDot")
        CATransaction.commit()

        Task { @MainActor [weak self, weak ringLayer, weak dotLayer] in
            try? await Task.sleep(for: .milliseconds(390))
            if let ringLayer {
                ringLayer.removeAllAnimations()
                ringLayer.removeFromSuperlayer()
                self?.activeLayers.removeAll { $0 === ringLayer }
            }
            if let dotLayer {
                dotLayer.removeAllAnimations()
                dotLayer.removeFromSuperlayer()
                self?.activeLayers.removeAll { $0 === dotLayer }
            }
        }
    }

    func clearAllRipples() {
        for sub in activeLayers {
            sub.removeAllAnimations()
            sub.removeFromSuperlayer()
        }
        activeLayers.removeAll()
    }
}

/// Renders click-through 60fps expanding mouse click rings (`#3370FF` left-click, `#FF9500` right-click)
/// directly on top of the recorded display. Intentionally NOT excluded from `SCContentFilter` so
/// `ScreenCaptureKit` natively composites the ripples into MP4/GIF recordings with zero extra TCC permissions.
@MainActor
public final class ClickRippleOverlayController {
    private let resources = ClickRippleResourceBox()
    private var panel: NSPanel?
    private var canvasView: ClickRippleCanvasView?
    private var isRunning: Bool = false

    public init() {}

    deinit {
        let (global, local) = resources.takeMonitors()
        if global != nil || local != nil {
            if Thread.isMainThread {
                if let global { NSEvent.removeMonitor(global) }
                if let local { NSEvent.removeMonitor(local) }
            } else {
                nonisolated(unsafe) let g = global
                nonisolated(unsafe) let l = local
                DispatchQueue.main.async {
                    if let g { NSEvent.removeMonitor(g) }
                    if let l { NSEvent.removeMonitor(l) }
                }
            }
        }
    }

    /// Starts monitoring left/right mouse clicks and animating click ripples across `screen`.
    public func start(on screen: NSScreen) {
        stop()

        let frame = screen.frame
        let overlayPanel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlayPanel.level = .screenSaver
        overlayPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        overlayPanel.ignoresMouseEvents = true
        overlayPanel.isOpaque = false
        overlayPanel.backgroundColor = .clear
        overlayPanel.hasShadow = false
        overlayPanel.hidesOnDeactivate = false
        overlayPanel.isReleasedWhenClosed = false

        let canvas = ClickRippleCanvasView(screenFrame: frame)
        canvas.autoresizingMask = [.width, .height]
        overlayPanel.contentView = canvas
        overlayPanel.orderFrontRegardless()

        self.panel = overlayPanel
        self.canvasView = canvas
        self.isRunning = true

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]

        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let isRight = event.type == .rightMouseDown
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleClick(atGlobalPoint: location, isRightClick: isRight)
            }
        }

        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let isRight = event.type == .rightMouseDown
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleClick(atGlobalPoint: location, isRightClick: isRight)
            }
            return event
        }

        resources.store(global: globalMonitor, local: localMonitor)
    }

    /// Immediately removes all event monitors, clears active animations, and closes the overlay panel.
    public func stop() {
        isRunning = false

        let (global, local) = resources.takeMonitors()
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }

        canvasView?.clearAllRipples()
        canvasView = nil

        if let existingPanel = panel {
            existingPanel.orderOut(nil)
            existingPanel.close()
            panel = nil
        }
    }

    private func handleClick(atGlobalPoint point: CGPoint, isRightClick: Bool) {
        guard isRunning else { return }
        canvasView?.emitRipple(atGlobalPoint: point, isRightClick: isRightClick)
    }
}
