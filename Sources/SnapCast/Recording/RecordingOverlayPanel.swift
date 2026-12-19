import AppKit
import CoreGraphics
import SnapCastCore
import SwiftUI

// MARK: - Passthrough Recording Glass Material

@MainActor
private final class PassthroughTintView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class PassthroughRecordingEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct RecordingVisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PassthroughRecordingEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true

        let tint = PassthroughTintView(frame: view.bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(srgbRed: 0.09, green: 0.10, blue: 0.13, alpha: 0.26).cgColor
        view.addSubview(tint)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.appearance = NSAppearance(named: .darkAqua)
    }
}

private enum RecordingPalette {
    static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)    // #3370FF
    static let recordRed = Color(red: 0.96, green: 0.29, blue: 0.27)    // #F54A45
    static let pausedAmber = Color(red: 1.0, green: 0.62, blue: 0.04)   // #FF9F0A

    static let nsAccentBlue = NSColor(calibratedRed: 0.20, green: 0.44, blue: 1.0, alpha: 1.0)
    static let nsRecordRed = NSColor(calibratedRed: 0.96, green: 0.29, blue: 0.27, alpha: 1.0)
    static let nsPausedAmber = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.04, alpha: 0.96)
    static let scrimAlpha: CGFloat = 0.36
}

// MARK: - Selection Options & Observable State

public struct RecordingSelectionOptions: Sendable, Equatable {
    public var format: RecordingFormat
    public var mp4FPS: Int
    public var gifFPS: Int
    public var recordSystemAudio: Bool
    public var recordMicrophone: Bool
    public var showCursor: Bool
    public var countdownEnabled: Bool
    public var showClickRipple: Bool
    public var showKeystrokeHUD: Bool
    public var showWebcamPiP: Bool

    public var activeFPS: Int {
        format == .mp4 ? mp4FPS : gifFPS
    }

    public init(from settings: SnapCastSettings) {
        self.format = settings.defaultRecordingFormat
        self.mp4FPS = settings.mp4FPS
        self.gifFPS = settings.gifFPS
        self.recordSystemAudio = settings.recordSystemAudio
        self.recordMicrophone = settings.recordMicrophone
        self.showCursor = settings.showCursor
        self.countdownEnabled = settings.countdownEnabled
        self.showClickRipple = settings.showClickRipple
        self.showKeystrokeHUD = settings.showKeystrokeHUD
        self.showWebcamPiP = settings.showWebcamPiP
    }
}

@MainActor
final class RecordingConfigBarState: ObservableObject {
    @Published var options: RecordingSelectionOptions
    @Published var isFullScreen: Bool = false
    @Published var isSettingsPopoverOpen: Bool = false

    init(options: RecordingSelectionOptions) {
        self.options = options
    }
}

// MARK: - Pre-Record Selection Overlay Panel

@MainActor
public final class RecordingOverlayPanel: NSPanel {
    public let targetScreen: NSScreen
    private let panelOriginFrame: CGRect
    private let configState: RecordingConfigBarState
    private let canvasView: RecordingSelectionCanvasView

    public var onStartRecording: ((CGRect, NSScreen, RecordingSelectionOptions) -> Void)?
    public var onCancel: (() -> Void)?
    public var onSelectionBegan: ((RecordingOverlayPanel) -> Void)?

    public init(
        screen: NSScreen,
        windows: [WindowInfo],
        initialGlobalRect: CGRect?,
        initialOptions: RecordingSelectionOptions,
        contentRect: CGRect? = nil
    ) {
        let resolvedFrame = contentRect ?? screen.frame
        self.targetScreen = screen
        self.panelOriginFrame = resolvedFrame
        self.configState = RecordingConfigBarState(options: initialOptions)
        self.canvasView = RecordingSelectionCanvasView(
            frame: CGRect(origin: .zero, size: resolvedFrame.size),
            screen: screen,
            panelGlobalFrame: resolvedFrame,
            windows: windows,
            configState: configState
        )

        super.init(
            contentRect: resolvedFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = canvasView

        canvasView.onStart = { [weak self] localRect in
            guard let self else { return }
            let globalRect = CGRect(
                x: self.panelOriginFrame.origin.x + localRect.origin.x,
                y: self.panelOriginFrame.origin.y + localRect.origin.y,
                width: localRect.width,
                height: localRect.height
            )
            self.onStartRecording?(globalRect, self.targetScreen, self.configState.options)
        }
        canvasView.onCancel = { [weak self] in
            self?.onCancel?()
        }
        canvasView.onSelectionBegan = { [weak self] in
            guard let self else { return }
            self.onSelectionBegan?(self)
        }

        if let initialGlobalRect {
            let local = CoordinateMapper.appKitRectToScreenLocal(
                initialGlobalRect,
                screenFrame: resolvedFrame
            )
            let clamped = CoordinateMapper.clampRect(
                local,
                to: CGRect(origin: .zero, size: resolvedFrame.size)
            )
            if clamped.width >= 16, clamped.height >= 16 {
                canvasView.setSelection(clamped)
            }
        }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func cancelOperation(_ sender: Any?) {
        canvasView.handleEscape()
    }

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc: close popover if open, else exit in ONE press
            canvasView.handleEscape()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if canvasView.hasSelection {
                canvasView.confirmStart()
                return
            }
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc: close popover if open, else exit in ONE press
            canvasView.handleEscape()
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if canvasView.hasSelection {
                canvasView.confirmStart()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public func clearSelection() {
        canvasView.clearSelection()
    }

    // MARK: - Internal Testability Accessors

    internal var selectionRect: CGRect? {
        canvasView.selectionRect
    }

    internal var hasSelection: Bool {
        canvasView.hasSelection
    }

    internal var isSettingsPopoverOpen: Bool {
        configState.isSettingsPopoverOpen
    }

    internal var isConfigBarVisible: Bool {
        !(canvasView.configBarHost?.isHidden ?? true)
    }

    internal var configBarView: NSView? {
        canvasView.configBarHost
    }

    internal var settingsPopoverView: NSView? {
        canvasView.settingsPopoverHost
    }

    internal func toggleSettingsPopover() {
        canvasView.toggleSettingsPopover()
    }

    internal func setSelection(_ rect: CGRect) {
        canvasView.setSelection(rect)
    }

    internal func handleEscape() {
        canvasView.handleEscape()
    }
}

// MARK: - Selection Canvas View

@MainActor
private final class RecordingSelectionCanvasView: NSView {
    private enum DragMode {
        case none
        case creating(origin: CGPoint)
        case moving(startPoint: CGPoint, initialRect: CGRect)
        case resizing(handle: ResizeHandle, initialRect: CGRect)
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, topCenter, topRight
        case middleLeft, middleRight
        case bottomLeft, bottomCenter, bottomRight
    }

    private let screen: NSScreen
    private let panelGlobalFrame: CGRect
    private let windows: [WindowInfo]
    private let configState: RecordingConfigBarState

    private var hoveredWindowLocalRect: CGRect?
    private(set) var selectionRect: CGRect?
    private var dragMode: DragMode = .none
    private var trackingAreaRef: NSTrackingArea?
    private var didFinishSession: Bool = false

    private(set) var configBarHost: FirstMouseHostingView<RecordingFloatingConfigBar>?
    private(set) var settingsPopoverHost: FirstMouseHostingView<RecordingGearPopoverView>?

    var onStart: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onSelectionBegan: (() -> Void)?

    init(
        frame: NSRect,
        screen: NSScreen,
        panelGlobalFrame: CGRect,
        windows: [WindowInfo],
        configState: RecordingConfigBarState
    ) {
        self.screen = screen
        self.panelGlobalFrame = panelGlobalFrame
        self.windows = windows
        self.configState = configState
        super.init(frame: frame)
        wantsLayer = true
        setupSubViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    var hasSelection: Bool {
        guard let rect = selectionRect else { return false }
        return rect.width >= 8 && rect.height >= 8
    }

    func confirmStart() {
        triggerStart()
    }

    /// Single-press Escape: closes the gear popover if open, otherwise exits recording selection in ONE press.
    /// Guarded idempotently so duplicate keyDown / cancelOperation / multi-panel calls never double-fire `onCancel`.
    func handleEscape() {
        if configState.isSettingsPopoverOpen {
            closeSettingsPopover()
            return
        }
        triggerCancelOnce()
    }

    /// Right-click shortcut: closes popover if open, resets active selection if present, or exits cleanly.
    func handleRightClick() {
        if configState.isSettingsPopoverOpen {
            closeSettingsPopover()
            return
        }
        if hasSelection {
            clearSelection()
            return
        }
        triggerCancelOnce()
    }

    private func triggerCancelOnce() {
        guard !didFinishSession else { return }
        didFinishSession = true
        closeSettingsPopover()
        onCancel?()
    }

    func setSelection(_ rect: CGRect) {
        selectionRect = rect
        hoveredWindowLocalRect = nil
        configState.isFullScreen = abs(rect.width - bounds.width) < 2 && abs(rect.height - bounds.height) < 2
        updateFloatingControls()
        needsDisplay = true
    }

    func clearSelection() {
        selectionRect = nil
        dragMode = .none
        configState.isFullScreen = false
        closeSettingsPopover()
        updateFloatingControls()
        needsDisplay = true
    }

    private func closeSettingsPopover() {
        configState.isSettingsPopoverOpen = false
        settingsPopoverHost?.isHidden = true
    }

    func toggleSettingsPopover() {
        configState.isSettingsPopoverOpen.toggle()
        updateSettingsPopoverLayout()
    }

    private func setupSubViews() {
        let bar = FirstMouseHostingView(
            rootView: RecordingFloatingConfigBar(
                state: configState,
                onRequestMicrophone: { [weak self] in
                    self?.handleMicrophoneToggleRequest()
                },
                onToggleSettings: { [weak self] in
                    self?.toggleSettingsPopover()
                },
                onStart: { [weak self] in
                    self?.triggerStart()
                },
                onCancel: { [weak self] in
                    self?.triggerCancelOnce()
                }
            )
        )
        bar.isHidden = true
        addSubview(bar)
        self.configBarHost = bar

        let popover = FirstMouseHostingView(
            rootView: RecordingGearPopoverView(
                state: configState,
                onToggleFullScreen: { [weak self] in
                    guard let self else { return }
                    if self.configState.isFullScreen {
                        self.clearSelection()
                    } else {
                        self.onSelectionBegan?()
                        self.setSelection(self.bounds)
                        self.closeSettingsPopover()
                    }
                }
            )
        )
        popover.isHidden = true
        addSubview(popover)
        self.settingsPopoverHost = popover
    }

    private func handleMicrophoneToggleRequest() {
        if configState.options.recordMicrophone {
            configState.options.recordMicrophone = false
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await PermissionManager.requestMicrophonePermission()
            if granted {
                self.configState.options.recordMicrophone = true
            } else {
                self.configState.options.recordMicrophone = false
                ToastHUD.shared.show("未获得麦克风权限，请在系统设置中允许访问", style: .warning, duration: 2.2)
                PermissionManager.openMicrophoneSettings()
            }
        }
    }

    private func triggerStart() {
        guard !didFinishSession else { return }
        guard let rect = selectionRect, rect.width >= 8, rect.height >= 8 else { return }
        didFinishSession = true
        closeSettingsPopover()
        onStart?(rect)
    }

    private func updateFloatingControls() {
        guard let bar = configBarHost else { return }
        guard let rect = selectionRect, rect.width >= 12, rect.height >= 12 else {
            bar.isHidden = true
            closeSettingsPopover()
            return
        }

        bar.isHidden = false
        bar.layoutSubtreeIfNeeded()
        let barSize = bar.fittingSize
        let margin: CGFloat = 12

        var x = rect.midX - barSize.width / 2
        x = max(margin, min(x, bounds.width - barSize.width - margin))

        var y = rect.minY - barSize.height - 8
        if y < margin {
            let aboveY = rect.maxY + 8
            if aboveY + barSize.height + margin <= bounds.height {
                y = aboveY
            } else {
                y = max(margin, rect.minY + 14)
            }
        }

        bar.frame = CGRect(origin: CGPoint(x: x, y: y), size: barSize)
        updateSettingsPopoverLayout()
    }

    private func updateSettingsPopoverLayout() {
        guard let popover = settingsPopoverHost, let bar = configBarHost else { return }
        guard configState.isSettingsPopoverOpen, !bar.isHidden else {
            popover.isHidden = true
            return
        }

        popover.isHidden = false
        popover.layoutSubtreeIfNeeded()
        let popSize = popover.fittingSize
        let margin: CGFloat = 12

        // Anchor horizontally near the gear button (roughly 58% across the 36pt bar).
        let anchorX = bar.frame.minX + bar.frame.width * 0.58
        var x = anchorX - popSize.width / 2
        x = max(margin, min(x, bounds.width - popSize.width - margin))

        // Prefer opening below the bar; flip above if tight near screen bottom.
        var y = bar.frame.minY - popSize.height - 4
        if y < margin {
            y = min(bounds.height - popSize.height - margin, bar.frame.maxY + 4)
        }

        popover.frame = CGRect(origin: CGPoint(x: x, y: y), size: popSize)
    }

    // MARK: - Keyboard & Mouse Events

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Single-press Esc (closes popover if open, else exits immediately)
            handleEscape()
        case 36, 76: // Return / Enter
            if hasSelection {
                triggerStart()
            } else {
                onSelectionBegan?()
                setSelection(bounds)
            }
        case 49: // Space -> quick select full screen if nothing selected, or start
            if !hasSelection {
                onSelectionBegan?()
                setSelection(bounds)
            } else {
                triggerStart()
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        handleRightClick()
    }

    override func mouseMoved(with event: NSEvent) {
        guard selectionRect == nil else {
            updateCursor(at: convert(event.locationInWindow, from: nil))
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)
        let globalPt = CGPoint(
            x: panelGlobalFrame.origin.x + localPt.x,
            y: panelGlobalFrame.origin.y + localPt.y
        )

        if let snapped = CoordinateMapper.snapWindow(
            at: globalPt,
            windows: windows,
            screenFrame: panelGlobalFrame
        ) {
            let local = CoordinateMapper.appKitRectToScreenLocal(
                snapped.appKitFrame,
                screenFrame: panelGlobalFrame
            )
            hoveredWindowLocalRect = CoordinateMapper.clampRect(local, to: bounds)
        } else {
            hoveredWindowLocalRect = nil
        }
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if let popover = settingsPopoverHost, !popover.isHidden, popover.frame.contains(point) {
            return
        }
        if let bar = configBarHost, !bar.isHidden, bar.frame.contains(point) {
            return
        }

        if configState.isSettingsPopoverOpen {
            closeSettingsPopover()
        }

        onSelectionBegan?()

        if let current = selectionRect {
            if let handle = hitTestHandle(at: point, for: current) {
                dragMode = .resizing(handle: handle, initialRect: current)
                return
            }
            if current.contains(point) {
                dragMode = .moving(startPoint: point, initialRect: current)
                NSCursor.closedHand.set()
                return
            }
        }

        dragMode = .creating(origin: point)
        selectionRect = CGRect(origin: point, size: .zero)
        configBarHost?.isHidden = true
        closeSettingsPopover()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clampPoint(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .none:
            break
        case .creating(let origin):
            let raw = CGRect(
                x: min(origin.x, point.x),
                y: min(origin.y, point.y),
                width: abs(point.x - origin.x),
                height: abs(point.y - origin.y)
            )
            selectionRect = CoordinateMapper.clampRect(raw, to: bounds)
            configState.isFullScreen = false
            needsDisplay = true
        case .moving(let startPoint, let initialRect):
            let dx = point.x - startPoint.x
            let dy = point.y - startPoint.y
            var moved = initialRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(0, min(moved.origin.x, bounds.width - moved.width))
            moved.origin.y = max(0, min(moved.origin.y, bounds.height - moved.height))
            selectionRect = moved
            updateFloatingControls()
            needsDisplay = true
        case .resizing(let handle, let initialRect):
            selectionRect = resizedRect(from: initialRect, handle: handle, to: point)
            configState.isFullScreen = false
            updateFloatingControls()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragMode = .none
            updateCursor(at: convert(event.locationInWindow, from: nil))
        }

        if case .creating = dragMode {
            if let rect = selectionRect, rect.width >= 16, rect.height >= 16 {
                setSelection(rect)
            } else if let hovered = hoveredWindowLocalRect, hovered.width >= 16, hovered.height >= 16 {
                setSelection(hovered)
            } else {
                clearSelection()
            }
        } else {
            updateFloatingControls()
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let activeRect = selectionRect ?? hoveredWindowLocalRect

        // Clean light scrim matching Feishu screenshot overlay.
        ctx.saveGState()
        let scrimPath = CGMutablePath()
        scrimPath.addRect(bounds)
        if let cutout = activeRect, cutout.width > 1, cutout.height > 1 {
            scrimPath.addRect(cutout)
        }
        ctx.addPath(scrimPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(RecordingPalette.scrimAlpha).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        if let rect = selectionRect, rect.width > 1, rect.height > 1 {
            drawSelectionBorder(rect, in: ctx, isConfirmed: true)
            drawResizeHandles(for: rect, in: ctx)
            drawDimensionBadge(for: rect, in: ctx)
        } else if let hoverRect = hoveredWindowLocalRect, hoverRect.width > 1, hoverRect.height > 1 {
            drawSelectionBorder(hoverRect, in: ctx, isConfirmed: false)
            drawDimensionBadge(for: hoverRect, in: ctx)
        }
    }

    private func drawSelectionBorder(_ rect: CGRect, in ctx: CGContext, isConfirmed: Bool) {
        ctx.saveGState()
        let strokeColor = isConfirmed ? RecordingPalette.nsRecordRed : RecordingPalette.nsAccentBlue
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()
    }

    private func drawResizeHandles(for rect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        let handleRadius: CGFloat = 3.5
        for handle in ResizeHandle.allCases {
            let center = point(for: handle, in: rect)
            let handleRect = CGRect(
                x: center.x - handleRadius,
                y: center.y - handleRadius,
                width: handleRadius * 2,
                height: handleRadius * 2
            )
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: handleRect)
            ctx.setStrokeColor(RecordingPalette.nsRecordRed.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handleRect)
        }
        ctx.restoreGState()
    }

    private func drawDimensionBadge(for rect: CGRect, in ctx: CGContext) {
        let dims = CoordinateMapper.evenDimensions(for: rect.size, scale: screen.backingScaleFactor)
        let label = "\(dims.width) × \(dims.height)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95)
        ]
        let text = NSAttributedString(string: label, attributes: attrs)
        let textSize = text.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 3.5
        let badgeSize = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)

        var originX = rect.minX
        var originY = rect.maxY + 6
        if originY + badgeSize.height > bounds.height - 6 {
            originY = rect.maxY - badgeSize.height - 6
        }
        originX = max(6, min(originX, bounds.width - badgeSize.width - 6))

        let badgeRect = CGRect(origin: CGPoint(x: originX, y: originY), size: badgeSize)
        let path = NSBezierPath(roundedRect: badgeRect, xRadius: badgeSize.height / 2, yRadius: badgeSize.height / 2)
        NSColor(calibratedWhite: 0.12, alpha: 0.78).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.16).setStroke()
        path.lineWidth = 0.5
        path.stroke()

        text.draw(at: CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY))
    }

    // MARK: - Geometry Helpers

    private func clampPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(pt.x, bounds.width)),
            y: max(0, min(pt.y, bounds.height))
        )
    }

    private func point(for handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .topCenter: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .middleLeft: return CGPoint(x: rect.minX, y: rect.midY)
        case .middleRight: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottomCenter: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        }
    }

    private func hitTestHandle(at point: CGPoint, for rect: CGRect) -> ResizeHandle? {
        let tolerance: CGFloat = 9
        for handle in ResizeHandle.allCases {
            let center = self.point(for: handle, in: rect)
            if hypot(point.x - center.x, point.y - center.y) <= tolerance {
                return handle
            }
        }
        return nil
    }

    private func resizedRect(from initial: CGRect, handle: ResizeHandle, to pt: CGPoint) -> CGRect {
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY
        let minSide: CGFloat = 32

        switch handle {
        case .topLeft:
            minX = min(pt.x, maxX - minSide)
            maxY = max(pt.y, minY + minSide)
        case .topCenter:
            maxY = max(pt.y, minY + minSide)
        case .topRight:
            maxX = max(pt.x, minX + minSide)
            maxY = max(pt.y, minY + minSide)
        case .middleLeft:
            minX = min(pt.x, maxX - minSide)
        case .middleRight:
            maxX = max(pt.x, minX + minSide)
        case .bottomLeft:
            minX = min(pt.x, maxX - minSide)
            minY = min(pt.y, maxY - minSide)
        case .bottomCenter:
            minY = min(pt.y, maxY - minSide)
        case .bottomRight:
            maxX = max(pt.x, minX + minSide)
            minY = min(pt.y, maxY - minSide)
        }

        return CoordinateMapper.clampRect(
            CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            to: bounds
        )
    }

    private func updateCursor(at point: CGPoint) {
        if let popover = settingsPopoverHost, !popover.isHidden, popover.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if let bar = configBarHost, !bar.isHidden, bar.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        guard let rect = selectionRect else {
            NSCursor.crosshair.set()
            return
        }
        if let handle = hitTestHandle(at: point, for: rect) {
            switch handle {
            case .middleLeft, .middleRight:
                NSCursor.resizeLeftRight.set()
            case .topCenter, .bottomCenter:
                NSCursor.resizeUpDown.set()
            default:
                NSCursor.crosshair.set()
            }
        } else if rect.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
}

// MARK: - 36pt Icon-Only Glass Pre-Record Pill & Anchored Settings Popover

private struct RecordingFloatingConfigBar: View {
    @ObservedObject var state: RecordingConfigBarState
    let onRequestMicrophone: () -> Void
    let onToggleSettings: () -> Void
    let onStart: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            // Compact MP4 / GIF segmented pill
            HStack(spacing: 2) {
                ForEach(RecordingFormat.allCases, id: \.self) { fmt in
                    let selected = state.options.format == fmt
                    Button {
                        state.options.format = fmt
                    } label: {
                        Text(fmt == .mp4 ? "MP4" : "GIF")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(selected ? .white : .white.opacity(0.68))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(selected ? RecordingPalette.accentBlue : Color.clear)
                            )
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.10), in: Capsule(style: .continuous))

            pillDivider

            // System Audio icon toggle
            PillIconButton(
                symbol: state.options.recordSystemAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                isActive: state.options.format == .mp4 && state.options.recordSystemAudio,
                isDisabled: state.options.format != .mp4,
                helpText: state.options.format == .mp4 ? "系统声音" : "GIF 不包含音频"
            ) {
                state.options.recordSystemAudio.toggle()
            }

            // Microphone icon toggle
            PillIconButton(
                symbol: state.options.recordMicrophone ? "mic.fill" : "mic.slash.fill",
                isActive: state.options.format == .mp4 && state.options.recordMicrophone,
                isDisabled: state.options.format != .mp4,
                helpText: state.options.format == .mp4 ? "麦克风" : "GIF 不包含音频",
                action: onRequestMicrophone
            )

            // Settings Gear popover toggle (FPS / Cursor / Countdown / Fullscreen)
            PillIconButton(
                symbol: "gearshape",
                isActive: state.isSettingsPopoverOpen,
                isDisabled: false,
                helpText: "录屏选项（帧率 / 光标 / 倒计时）",
                action: onToggleSettings
            )

            pillDivider

            // Cancel icon
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("取消 (Esc)")

            // Compact Red Record pill
            Button(action: onStart) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(.white)
                        .frame(width: 8, height: 8)
                }
                .frame(width: 36, height: 26)
                .background(RecordingPalette.recordRed, in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help("开始录制 (Enter)")
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(
            RecordingVisualEffectBackground()
                .clipShape(Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 5)
        .padding(6)
        .environment(\.colorScheme, .dark)
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 16)
    }
}

private struct PillIconButton: View {
    let symbol: String
    let isActive: Bool
    let isDisabled: Bool
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(
                    isDisabled
                        ? Color.white.opacity(0.28)
                        : (isActive ? Color.white : Color.white.opacity(0.76))
                )
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(isActive && !isDisabled ? RecordingPalette.accentBlue.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
    }
}

private struct RecordingGearPopoverView: View {
    @ObservedObject var state: RecordingConfigBarState
    let onToggleFullScreen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // FPS selector
            HStack {
                Text("帧率")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                HStack(spacing: 3) {
                    if state.options.format == .mp4 {
                        fpsChip(label: "30", isSelected: state.options.mp4FPS == 30) {
                            state.options.mp4FPS = 30
                        }
                        fpsChip(label: "60", isSelected: state.options.mp4FPS == 60) {
                            state.options.mp4FPS = 60
                        }
                    } else {
                        fpsChip(label: "10", isSelected: state.options.gifFPS == 10) {
                            state.options.gifFPS = 10
                        }
                        fpsChip(label: "12", isSelected: state.options.gifFPS == 12) {
                            state.options.gifFPS = 12
                        }
                        fpsChip(label: "15", isSelected: state.options.gifFPS == 15) {
                            state.options.gifFPS = 15
                        }
                    }
                }
            }

            Divider()
                .background(Color.white.opacity(0.14))

            Toggle("显示鼠标光标", isOn: $state.options.showCursor)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))

            Toggle("3 秒倒计时", isOn: $state.options.countdownEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))

            Divider()
                .background(Color.white.opacity(0.14))

            Toggle("点击光圈", isOn: $state.options.showClickRipple)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))

            Toggle("按键浮显（密码框自动静默）", isOn: $state.options.showKeystrokeHUD)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))

            Toggle("摄像头画中画", isOn: $state.options.showWebcamPiP)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.92))

            Divider()
                .background(Color.white.opacity(0.14))

            Button(action: onToggleFullScreen) {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.inset.filled")
                        .font(.system(size: 11))
                    Text(state.isFullScreen ? "取消全屏选区" : "切换为全屏录制")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text("Space")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 236)
        .background(
            RecordingVisualEffectBackground()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 6)
        .padding(6)
        .environment(\.colorScheme, .dark)
    }

    private func fpsChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(label)fps")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? .white : .white.opacity(0.70))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? RecordingPalette.accentBlue : Color.white.opacity(0.10))
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 3-2-1 Countdown Overlay Panel

@MainActor
public final class RecordingCountdownPanel: NSPanel {
    private let countModel = CountdownModel()

    public var onCancel: (() -> Void)?

    public init(centerGlobalPoint: CGPoint) {
        let size = CGSize(width: 132, height: 132)
        let frame = CGRect(
            x: centerGlobalPoint.x - size.width / 2,
            y: centerGlobalPoint.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = NSHostingView(rootView: CountdownBadgeView(model: countModel))
    }

    public func updateCount(_ value: Int) {
        countModel.count = value
    }
}

@MainActor
private final class CountdownModel: ObservableObject {
    @Published var count: Int = 3
}

private struct CountdownBadgeView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        ZStack {
            RecordingVisualEffectBackground()
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(RecordingPalette.recordRed, lineWidth: 2.5)
                )
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 5)

            Text("\(model.count)")
                .font(.system(size: 50, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .frame(width: 132, height: 132)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Active Recording Border Frame Panel (Excluded from Capture!)

@MainActor
public final class RecordingBorderPanel: NSPanel {
    private let borderView: RecordingBorderFrameView

    public init(captureGlobalRect: CGRect, on screen: NSScreen) {
        let outwardPadding: CGFloat = 3
        let expanded = captureGlobalRect.insetBy(dx: -outwardPadding, dy: -outwardPadding)
        let frame = expanded.intersection(screen.frame)
        let safeFrame = frame.isNull || frame.width < 10 || frame.height < 10
            ? captureGlobalRect
            : frame

        self.borderView = RecordingBorderFrameView(frame: CGRect(origin: .zero, size: safeFrame.size))

        super.init(
            contentRect: safeFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = borderView
    }

    public func setPaused(_ paused: Bool) {
        borderView.isPaused = paused
    }
}

@MainActor
private final class RecordingBorderFrameView: NSView {
    var isPaused: Bool = false {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let strokeWidth: CGFloat = 2.0
        let insetRect = bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)

        ctx.saveGState()
        if isPaused {
            ctx.setStrokeColor(RecordingPalette.nsPausedAmber.cgColor)
            ctx.setLineDash(phase: 0, lengths: [7, 5])
        } else {
            ctx.setStrokeColor(RecordingPalette.nsRecordRed.cgColor)
        }
        ctx.setLineWidth(strokeWidth)
        ctx.stroke(insetRect)
        ctx.restoreGState()
    }
}

// MARK: - Active Recording 32pt Frosted Control Bar Panel (Excluded from Capture!)

@MainActor
final class RecordingControlBarModel: ObservableObject {
    @Published var isPaused: Bool = false
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var format: RecordingFormat = .mp4
    @Published var isStopping: Bool = false
    @Published var isHovering: Bool = false
}

/// AppKit hover tracker that reliably detects cursor entry even on a non-activating panel while another app is active.
@MainActor
private final class HoverTrackingContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

@MainActor
public final class RecordingControlBarPanel: NSPanel {
    private let model: RecordingControlBarModel

    public init(
        captureGlobalRect: CGRect,
        screen: NSScreen,
        format: RecordingFormat,
        onTogglePause: @escaping @MainActor () -> Void,
        onStop: @escaping @MainActor () -> Void,
        onDiscard: @escaping @MainActor () -> Void
    ) {
        let model = RecordingControlBarModel()
        model.format = format
        self.model = model

        // Reserve transparent horizontal room so hover-revealed Discard animates smoothly without clipping.
        let panelSize = CGSize(width: 248, height: 48)
        let visible = screen.visibleFrame
        let margin: CGFloat = 12
        var x = captureGlobalRect.midX - panelSize.width / 2
        x = max(visible.minX + margin, min(x, visible.maxX - panelSize.width - margin))

        var y = captureGlobalRect.minY - panelSize.height - 6
        if y < visible.minY + margin {
            let aboveY = captureGlobalRect.maxY + 6
            if aboveY + panelSize.height + margin <= visible.maxY {
                y = aboveY
            } else {
                y = visible.maxY - panelSize.height - 12
            }
        }

        let frame = CGRect(origin: CGPoint(x: x, y: y), size: panelSize)

        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = HoverTrackingContainerView(frame: CGRect(origin: .zero, size: panelSize))
        container.onHoverChanged = { [weak model] hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                model?.isHovering = hovering
            }
        }

        let hosting = FirstMouseHostingView(
            rootView: RecordingControlBarView(
                model: model,
                onTogglePause: onTogglePause,
                onStop: onStop,
                onDiscard: onDiscard
            )
        )
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
    }

    public func update(elapsedSeconds: TimeInterval, isPaused: Bool) {
        model.elapsedSeconds = elapsedSeconds
        model.isPaused = isPaused
    }

    public func setStopping(_ stopping: Bool) {
        model.isStopping = stopping
    }
}

private struct RecordingControlBarView: View {
    @ObservedObject var model: RecordingControlBarModel
    let onTogglePause: () -> Void
    let onStop: () -> Void
    let onDiscard: () -> Void

    @State private var pulseDimmed = false

    private var formattedTime: String {
        let total = max(0, Int(model.elapsedSeconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var body: some View {
        HStack(spacing: 7) {
            // Pulsing red recording indicator dot (steady amber when paused)
            Circle()
                .fill(model.isPaused ? RecordingPalette.pausedAmber : RecordingPalette.recordRed)
                .frame(width: 8, height: 8)
                .opacity(model.isPaused ? 1.0 : (pulseDimmed ? 0.35 : 1.0))
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                        pulseDimmed = true
                    }
                }

            // Monospaced elapsed timer
            Text(formattedTime)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.95))
                .fixedSize()

            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(width: 1, height: 14)

            // Pause / Resume icon button
            Button(action: onTogglePause) {
                Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(model.isPaused ? 0.24 : 0.12))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)
            .help(model.isPaused ? "继续录制" : "暂停录制")

            // Stop icon button
            Button(action: onStop) {
                ZStack {
                    Circle()
                        .fill(RecordingPalette.recordRed)
                        .frame(width: 22, height: 22)
                    if model.isStopping {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                            .fill(.white)
                            .frame(width: 7.5, height: 7.5)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)
            .help("停止录制")

            // Hover-revealed Discard action
            if model.isHovering && !model.isStopping {
                Button(action: onDiscard) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.10), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("放弃本次录制")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            RecordingVisualEffectBackground()
                .clipShape(Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.30), radius: 10, x: 0, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .environment(\.colorScheme, .dark)
    }
}
