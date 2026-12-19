import AppKit
import CoreGraphics
import SnapCastCore
import SwiftUI

// MARK: - Selection Options & Observable State

public struct RecordingSelectionOptions: Sendable, Equatable {
    public var format: RecordingFormat
    public var mp4FPS: Int
    public var gifFPS: Int
    public var recordSystemAudio: Bool
    public var recordMicrophone: Bool
    public var showCursor: Bool
    public var countdownEnabled: Bool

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
    }
}

@MainActor
final class RecordingConfigBarState: ObservableObject {
    @Published var options: RecordingSelectionOptions
    @Published var isFullScreen: Bool = false

    init(options: RecordingSelectionOptions) {
        self.options = options
    }
}

// MARK: - Window Snapper (Self-Contained using SnapCastCore)

enum RecordingWindowSnapper {
    @MainActor
    static func visibleWindows() -> [WindowInfo] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var result: [WindowInfo] = []
        result.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
            guard layer == 0 else { continue }

            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            guard let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 32, cgRect.height >= 32 else {
                continue
            }

            let windowID = (entry[kCGWindowNumber as String] as? CGWindowID) ?? 0
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let appKitFrame = CoordinateMapper.cgRectToAppKit(
                cgRect,
                primaryScreenHeight: primaryHeight
            )

            result.append(
                WindowInfo(
                    id: windowID,
                    ownerName: ownerName,
                    title: title,
                    appKitFrame: appKitFrame,
                    ownerPID: pid
                )
            )
        }
        return result
    }
}

// MARK: - Pre-Record Selection Overlay Panel

@MainActor
public final class RecordingOverlayPanel: NSPanel {
    public let targetScreen: NSScreen
    private let configState: RecordingConfigBarState
    private let canvasView: RecordingSelectionCanvasView

    public var onStartRecording: ((CGRect, NSScreen, RecordingSelectionOptions) -> Void)?
    public var onCancel: (() -> Void)?
    public var onSelectionBegan: ((RecordingOverlayPanel) -> Void)?

    public init(
        screen: NSScreen,
        windows: [WindowInfo],
        initialGlobalRect: CGRect?,
        initialOptions: RecordingSelectionOptions
    ) {
        self.targetScreen = screen
        self.configState = RecordingConfigBarState(options: initialOptions)
        self.canvasView = RecordingSelectionCanvasView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            screen: screen,
            windows: windows,
            configState: configState
        )

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = canvasView

        canvasView.onStart = { [weak self] localRect in
            guard let self else { return }
            let globalRect = CGRect(
                x: self.targetScreen.frame.origin.x + localRect.origin.x,
                y: self.targetScreen.frame.origin.y + localRect.origin.y,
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
                screenFrame: screen.frame
            )
            let clamped = CoordinateMapper.clampRect(
                local,
                to: CGRect(origin: .zero, size: screen.frame.size)
            )
            if clamped.width >= 16, clamped.height >= 16 {
                canvasView.setSelection(clamped)
            }
        }
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc
            onCancel?()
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
    private let windows: [WindowInfo]
    private let configState: RecordingConfigBarState

    private var hoveredWindowLocalRect: CGRect?
    private var selectionRect: CGRect?
    private var dragMode: DragMode = .none
    private var trackingAreaRef: NSTrackingArea?

    private var configBarHost: NSHostingView<RecordingFloatingConfigBar>?
    private var hintBannerHost: NSHostingView<RecordingHintBanner>?

    var onStart: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    var onSelectionBegan: (() -> Void)?

    init(
        frame: NSRect,
        screen: NSScreen,
        windows: [WindowInfo],
        configState: RecordingConfigBarState
    ) {
        self.screen = screen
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
        updateFloatingControls()
        needsDisplay = true
    }

    private func setupSubViews() {
        let hint = NSHostingView(
            rootView: RecordingHintBanner(
                onSelectFullScreen: { [weak self] in
                    guard let self else { return }
                    self.onSelectionBegan?()
                    self.setSelection(self.bounds)
                },
                onCancel: { [weak self] in
                    self?.onCancel?()
                }
            )
        )
        hint.layoutSubtreeIfNeeded()
        let hintSize = hint.fittingSize
        hint.frame = CGRect(
            x: (bounds.width - hintSize.width) / 2,
            y: bounds.height - hintSize.height - 36,
            width: hintSize.width,
            height: hintSize.height
        )
        addSubview(hint)
        self.hintBannerHost = hint

        let bar = NSHostingView(
            rootView: RecordingFloatingConfigBar(
                state: configState,
                onSelectFullScreen: { [weak self] in
                    guard let self else { return }
                    self.setSelection(self.bounds)
                },
                onRequestMicrophone: { [weak self] in
                    self?.handleMicrophoneToggleRequest()
                },
                onStart: { [weak self] in
                    self?.triggerStart()
                },
                onCancel: { [weak self] in
                    self?.onCancel?()
                }
            )
        )
        bar.isHidden = true
        addSubview(bar)
        self.configBarHost = bar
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
                ToastHUD.shared.show("未获得麦克风权限，请在系统设置中允许 SnapCast 访问麦克风", style: .warning, duration: 3.2)
                PermissionManager.openMicrophoneSettings()
            }
        }
    }

    private func triggerStart() {
        guard let rect = selectionRect, rect.width >= 8, rect.height >= 8 else { return }
        onStart?(rect)
    }

    private func updateFloatingControls() {
        guard let bar = configBarHost, let hint = hintBannerHost else { return }
        guard let rect = selectionRect, rect.width >= 12, rect.height >= 12 else {
            bar.isHidden = true
            hint.isHidden = false
            return
        }

        hint.isHidden = true
        bar.isHidden = false
        bar.layoutSubtreeIfNeeded()
        let barSize = bar.fittingSize
        let margin: CGFloat = 12

        var x = rect.midX - barSize.width / 2
        x = max(margin, min(x, bounds.width - barSize.width - margin))

        var y = rect.minY - barSize.height - 10
        if y < margin {
            let aboveY = rect.maxY + 10
            if aboveY + barSize.height + margin <= bounds.height {
                y = aboveY
            } else {
                y = max(margin, rect.minY + 14)
            }
        }

        bar.frame = CGRect(origin: CGPoint(x: x, y: y), size: barSize)
    }

    // MARK: - Keyboard & Mouse Events

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Esc
            onCancel?()
        case 36, 76: // Return / Enter
            if selectionRect != nil {
                triggerStart()
            } else {
                setSelection(bounds)
            }
        case 49: // Space -> quick select full screen if nothing selected, or start
            if selectionRect == nil {
                onSelectionBegan?()
                setSelection(bounds)
            } else {
                triggerStart()
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard selectionRect == nil else {
            updateCursor(at: convert(event.locationInWindow, from: nil))
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)
        let globalPt = CGPoint(
            x: screen.frame.origin.x + localPt.x,
            y: screen.frame.origin.y + localPt.y
        )

        if let snapped = CoordinateMapper.snapWindow(
            at: globalPt,
            windows: windows,
            screenFrame: screen.frame
        ) {
            let local = CoordinateMapper.appKitRectToScreenLocal(
                snapped.appKitFrame,
                screenFrame: screen.frame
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

        if let bar = configBarHost, !bar.isHidden, bar.frame.contains(point) {
            return
        }
        if let hint = hintBannerHost, !hint.isHidden, hint.frame.contains(point) {
            return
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
        hintBannerHost?.isHidden = true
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

        // Dimmed backdrop with crisp cutout for the active selection/hover area.
        ctx.saveGState()
        let scrimPath = CGMutablePath()
        scrimPath.addRect(bounds)
        if let cutout = activeRect, cutout.width > 1, cutout.height > 1 {
            scrimPath.addRect(cutout)
        }
        ctx.addPath(scrimPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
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
        let strokeColor = isConfirmed
            ? NSColor(calibratedRed: 0.96, green: 0.28, blue: 0.34, alpha: 1.0)
            : NSColor(calibratedRed: 0.25, green: 0.62, blue: 1.0, alpha: 0.95)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(2.0)
        if !isConfirmed {
            ctx.setLineDash(phase: 0, lengths: [6, 4])
        }
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()
    }

    private func drawResizeHandles(for rect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        let handleRadius: CGFloat = 4.0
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
            ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.28, blue: 0.34, alpha: 1.0).cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: handleRect)
        }
        ctx.restoreGState()
    }

    private func drawDimensionBadge(for rect: CGRect, in ctx: CGContext) {
        let dims = CoordinateMapper.evenDimensions(for: rect.size, scale: screen.backingScaleFactor)
        let label = "\(dims.width) × \(dims.height)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: label, attributes: attrs)
        let textSize = text.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let badgeSize = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)

        var originX = rect.minX
        var originY = rect.maxY + 6
        if originY + badgeSize.height > bounds.height - 6 {
            originY = rect.maxY - badgeSize.height - 6
        }
        originX = max(6, min(originX, bounds.width - badgeSize.width - 6))

        let badgeRect = CGRect(origin: CGPoint(x: originX, y: originY), size: badgeSize)
        let path = NSBezierPath(roundedRect: badgeRect, xRadius: 5, yRadius: 5)
        NSColor(calibratedWhite: 0.10, alpha: 0.86).setFill()
        path.fill()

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

// MARK: - SwiftUI Floating Pre-Record Config Bar & Hint Banner

private struct RecordingHintBanner: View {
    let onSelectFullScreen: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(red: 0.96, green: 0.28, blue: 0.34))
                    .frame(width: 8, height: 8)
                Text("拖拽选择录屏区域，或点击窗口吸附")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
            }

            Divider()
                .frame(height: 14)
                .background(Color.white.opacity(0.2))

            Button("全屏录制") {
                onSelectFullScreen()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            Button("取消 (Esc)") {
                onCancel()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.92)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
        .padding(8)
    }
}

private struct RecordingFloatingConfigBar: View {
    @ObservedObject var state: RecordingConfigBarState
    let onSelectFullScreen: () -> Void
    let onRequestMicrophone: () -> Void
    let onStart: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Full screen quick action
            BarIconToggle(
                icon: "rectangle.inset.filled",
                label: "全屏",
                isOn: state.isFullScreen,
                isDisabled: false,
                action: onSelectFullScreen
            )

            divider

            // Format Switcher (MP4 / GIF)
            HStack(spacing: 2) {
                ForEach(RecordingFormat.allCases, id: \.self) { fmt in
                    let selected = state.options.format == fmt
                    Button {
                        state.options.format = fmt
                    } label: {
                        Text(fmt == .mp4 ? "MP4" : "GIF")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(selected ? .white : .white.opacity(0.68))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color(red: 0.23, green: 0.52, blue: 1.0) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            divider

            // System Audio Toggle
            BarIconToggle(
                icon: state.options.recordSystemAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                label: "系统声",
                isOn: state.options.format == .mp4 && state.options.recordSystemAudio,
                isDisabled: state.options.format != .mp4
            ) {
                state.options.recordSystemAudio.toggle()
            }

            // Microphone Toggle
            BarIconToggle(
                icon: state.options.recordMicrophone ? "mic.fill" : "mic.slash.fill",
                label: "麦克风",
                isOn: state.options.format == .mp4 && state.options.recordMicrophone,
                isDisabled: state.options.format != .mp4,
                action: onRequestMicrophone
            )

            // Cursor Toggle
            BarIconToggle(
                icon: "cursorarrow",
                label: "光标",
                isOn: state.options.showCursor,
                isDisabled: false
            ) {
                state.options.showCursor.toggle()
            }

            // FPS Selector
            Menu {
                if state.options.format == .mp4 {
                    Button("30 FPS（流畅省空间）") { state.options.mp4FPS = 30 }
                    Button("60 FPS（高帧率丝滑）") { state.options.mp4FPS = 60 }
                } else {
                    Button("10 FPS（更小体积）") { state.options.gifFPS = 10 }
                    Button("12 FPS（推荐平衡）") { state.options.gifFPS = 12 }
                    Button("15 FPS（更流畅）") { state.options.gifFPS = 15 }
                }
            } label: {
                HStack(spacing: 3) {
                    Text("\(state.options.activeFPS)fps")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // 3s Countdown Toggle
            BarIconToggle(
                icon: "timer",
                label: "3s",
                isOn: state.options.countdownEnabled,
                isDisabled: false
            ) {
                state.options.countdownEnabled.toggle()
            }

            divider

            // Cancel
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("取消 (Esc)")

            // Start Recording Primary CTA
            Button(action: onStart) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(.white)
                        .frame(width: 7, height: 7)
                    Text("开始录制")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Color(red: 0.93, green: 0.24, blue: 0.30),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help("开始录制 (Enter)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.94)))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.38), radius: 16, x: 0, y: 8)
        .padding(6)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 18)
    }
}

private struct BarIconToggle: View {
    let icon: String
    let label: String
    let isOn: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(
                isDisabled
                    ? .white.opacity(0.28)
                    : (isOn ? .white : .white.opacity(0.70))
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isOn && !isDisabled ? Color.white.opacity(0.18) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

// MARK: - 3-2-1 Countdown Overlay Panel

@MainActor
public final class RecordingCountdownPanel: NSPanel {
    private let countModel = CountdownModel()

    public var onCancel: (() -> Void)?

    public init(centerGlobalPoint: CGPoint) {
        let size = CGSize(width: 140, height: 140)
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
            Circle()
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 0.84)))
                .overlay(
                    Circle()
                        .strokeBorder(Color(red: 0.96, green: 0.28, blue: 0.34), lineWidth: 3)
                )
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 6)

            Text("\(model.count)")
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .frame(width: 140, height: 140)
    }
}

// MARK: - Active Recording Border Frame Panel (Excluded from Capture!)

@MainActor
public final class RecordingBorderPanel: NSPanel {
    private let borderView: RecordingBorderFrameView

    public init(captureGlobalRect: CGRect, on screen: NSScreen) {
        let outwardPadding: CGFloat = 4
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

        let strokeWidth: CGFloat = 2.5
        let insetRect = bounds.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)

        ctx.saveGState()
        if isPaused {
            ctx.setStrokeColor(NSColor(calibratedRed: 1.0, green: 0.70, blue: 0.16, alpha: 0.96).cgColor)
            ctx.setLineDash(phase: 0, lengths: [8, 5])
        } else {
            ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.25, blue: 0.30, alpha: 0.96).cgColor)
        }
        ctx.setLineWidth(strokeWidth)
        ctx.stroke(insetRect)
        ctx.restoreGState()
    }
}

// MARK: - Active Recording Floating Control Bar Panel (Excluded from Capture!)

@MainActor
final class RecordingControlBarModel: ObservableObject {
    @Published var isPaused: Bool = false
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var format: RecordingFormat = .mp4
    @Published var isStopping: Bool = false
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

        let hosting = NSHostingView(
            rootView: RecordingControlBarView(
                model: model,
                onTogglePause: onTogglePause,
                onStop: onStop,
                onDiscard: onDiscard
            )
        )
        hosting.layoutSubtreeIfNeeded()
        let barSize = hosting.fittingSize

        let visible = screen.visibleFrame
        let margin: CGFloat = 12
        var x = captureGlobalRect.midX - barSize.width / 2
        x = max(visible.minX + margin, min(x, visible.maxX - barSize.width - margin))

        var y = captureGlobalRect.minY - barSize.height - 10
        if y < visible.minY + margin {
            let aboveY = captureGlobalRect.maxY + 10
            if aboveY + barSize.height + margin <= visible.maxY {
                y = aboveY
            } else {
                y = visible.maxY - barSize.height - 14
            }
        }

        let frame = CGRect(origin: CGPoint(x: x, y: y), size: barSize)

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
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = hosting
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
        HStack(spacing: 10) {
            // Recording status indicator dot
            Circle()
                .fill(model.isPaused
                      ? Color(red: 1.0, green: 0.72, blue: 0.18)
                      : Color(red: 0.98, green: 0.24, blue: 0.30))
                .frame(width: 9, height: 9)
                .shadow(
                    color: (model.isPaused ? Color.orange : Color.red).opacity(0.65),
                    radius: 4
                )

            // Elapsed time
            Text(formattedTime)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 46, alignment: .leading)

            // Format badge
            Text(model.format == .mp4 ? "MP4" : "GIF")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.14), in: Capsule())

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(width: 1, height: 16)

            // Pause / Resume toggle
            Button(action: onTogglePause) {
                HStack(spacing: 4) {
                    Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(model.isPaused ? "继续" : "暂停")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Color.white.opacity(model.isPaused ? 0.24 : 0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)

            // Stop button
            Button(action: onStop) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(.white)
                        .frame(width: 9, height: 9)
                    Text(model.isStopping ? "保存中..." : "停止")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Color(red: 0.93, green: 0.24, blue: 0.30),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)

            // Discard button
            Button(action: onDiscard) {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)
            .help("放弃本次录制")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.94)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.42), radius: 14, x: 0, y: 6)
        .padding(8)
    }
}
