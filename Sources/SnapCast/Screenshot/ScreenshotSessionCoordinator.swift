import AppKit
import CoreGraphics
import SnapCastCore
import UniformTypeIdentifiers

/// Orchestrates the full screenshot lifecycle:
/// display freezing, multi-display overlays, 3-tier smart boundary detection,
/// sub-30ms instant clipboard copy, PNG export, Pin-to-Screen, anchored offline Vision OCR,
/// and seamless handoff to screen recording.
@MainActor
public final class ScreenshotSessionCoordinator {
    private let settingsProvider: @MainActor () -> SnapCastSettings
    private let onSwitchToRecord: @MainActor (CGRect, NSScreen) -> Void
    private let onExportCompleted: @MainActor (URL?, String) -> Void

    private var activePanels: [CGDirectDisplayID: ScreenshotOverlayPanel] = [:]
    private var activeViews: [CGDirectDisplayID: ScreenshotOverlayView] = [:]
    private var activeBoundaryEngines: [CGDirectDisplayID: BoundarySessionEngine] = [:]
    private var captureTask: Task<Void, Never>?
    private var isSessionActive: Bool = false

    public init(
        settingsProvider: @escaping @MainActor () -> SnapCastSettings,
        onSwitchToRecord: @escaping @MainActor (CGRect, NSScreen) -> Void,
        onExportCompleted: @escaping @MainActor (URL?, String) -> Void
    ) {
        self.settingsProvider = settingsProvider
        self.onSwitchToRecord = onSwitchToRecord
        self.onExportCompleted = onExportCompleted
    }

    /// Freezes all online displays via ScreenCaptureKit and launches the minimalist Feishu-style overlay.
    public func startScreenshotSession() {
        if isSessionActive {
            cancelSession()
        }
        captureTask?.cancel()
        isSessionActive = true

        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let windows = WindowInspector.visibleWindows()
                let (_, captures) = try await ScreenFreezeCapture.captureAllDisplays()
                guard !Task.isCancelled, self.isSessionActive else { return }
                self.presentOverlays(captures: captures, windows: windows)
            } catch {
                guard !Task.isCancelled else { return }
                self.isSessionActive = false
                self.onExportCompleted(nil, error.localizedDescription)
            }
        }
    }

    /// Cancels any in-flight capture or dismisses all active screenshot overlay panels and boundary engines.
    public func cancelSession() {
        captureTask?.cancel()
        captureTask = nil
        dismissAllOverlays()
        isSessionActive = false
        NSCursor.arrow.set()
    }

    /// Presents a borderless floating Pin-to-Screen window for the provided `CGImage`.
    public func showPinnedImage(_ image: CGImage, initialRect: CGRect?) {
        let controller = PinWindowController(
            image: image,
            initialRect: initialRect,
            settingsProvider: settingsProvider,
            onRequestOCR: { [weak self] pinnedImage in
                self?.showOCRPanel(for: pinnedImage, anchorRect: initialRect)
            },
            onExportCompleted: onExportCompleted
        )
        controller.showPin()
    }

    /// Presents the sleek frameless `.hudWindow` offline Vision OCR popover anchored beside `anchorRect`.
    public func showOCRPanel(for image: CGImage, anchorRect: CGRect? = nil) {
        let controller = OCRResultWindowController(
            image: image,
            anchorRect: anchorRect,
            onExportCompleted: onExportCompleted
        )
        controller.showAndRecognize()
    }

    // MARK: - Overlay Presentation

    private func presentOverlays(captures: [FrozenDisplayCapture], windows: [WindowInfo]) {
        dismissAllOverlays()

        let settings = settingsProvider()
        let primaryHeight = WindowInspector.primaryScreenHeight()
        let mouseLocation = NSEvent.mouseLocation
        var primaryPanel: ScreenshotOverlayPanel?

        for capture in captures {
            let engine = BoundarySessionEngine(
                screenFrame: capture.screen.frame,
                visibleFrame: capture.screen.visibleFrame,
                primaryScreenHeight: primaryHeight,
                backingScale: capture.backingScaleFactor,
                frozenImage: capture.image,
                windows: windows
            )
            engine.prepareAsync()

            let panel = ScreenshotOverlayPanel(screen: capture.screen, displayID: capture.displayID)
            let overlayView = ScreenshotOverlayView(
                capture: capture,
                boundaryEngine: engine,
                showMagnifierOnHover: settings.showMagnifierOnHover
            )
            overlayView.delegate = self
            panel.contentView = overlayView
            panel.onEscapePressed = { [weak overlayView] in
                overlayView?.handleEscapeKey()
            }

            activeBoundaryEngines[capture.displayID] = engine
            activePanels[capture.displayID] = panel
            activeViews[capture.displayID] = overlayView

            if capture.screen.frame.contains(mouseLocation) {
                primaryPanel = panel
            }
        }

        for panel in activePanels.values where panel !== primaryPanel {
            panel.orderFrontRegardless()
        }

        if let keyPanel = primaryPanel ?? activePanels.values.first {
            NSApp.activate()
            keyPanel.orderFrontRegardless()
            keyPanel.makeKeyAndOrderFront(nil)
            if let view = activeViews[keyPanel.displayID] {
                keyPanel.makeFirstResponder(view)
                view.syncInitialPointerLocation(mouseLocation)
            }
        }
    }

    private func dismissAllOverlays() {
        for panel in activePanels.values {
            panel.orderOut(nil)
            panel.close()
        }
        activePanels.removeAll()
        activeViews.removeAll()

        for engine in activeBoundaryEngines.values {
            engine.teardown()
        }
        activeBoundaryEngines.removeAll()
    }

    // MARK: - Export Helpers

    private func renderFinalImage(
        baseImage: CGImage,
        screenSize: CGSize,
        backingScale: CGFloat,
        selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) -> CGImage? {
        AnnotationRenderer.render(
            baseImage: baseImage,
            cropRectLocal: selectionRect,
            screenSize: screenSize,
            backingScale: backingScale,
            annotations: annotations
        )
    }

    private func copyImageToPasteboard(_ image: CGImage, backingScale: CGFloat) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let scale = max(backingScale, 1.0)
        let logicalSize = CGSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        let nsImage = NSImage(cgImage: image, size: logicalSize)

        var wrote = false
        if let pngData = AnnotationRenderer.pngData(from: image) {
            pasteboard.setData(pngData, forType: .png)
            wrote = true
        }
        if let tiffData = nsImage.tiffRepresentation {
            pasteboard.setData(tiffData, forType: .tiff)
            wrote = true
        }
        if !wrote {
            pasteboard.writeObjects([nsImage])
        }
    }

    private func saveImageToConfiguredDirectory(_ image: CGImage) {
        guard let pngData = AnnotationRenderer.pngData(from: image) else {
            onExportCompleted(nil, "截图 PNG 编码失败")
            return
        }

        let settings = settingsProvider()
        do {
            let outputURL = try settings.makeOutputURL(prefix: "SnapCast", ext: "png")
            try pngData.write(to: outputURL, options: .atomic)
            onExportCompleted(outputURL, "已保存 \(outputURL.lastPathComponent)")
        } catch {
            presentSavePanelFallback(pngData: pngData, settings: settings)
        }
    }

    private func presentSavePanelFallback(pngData: Data, settings: SnapCastSettings) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.canCreateDirectories = true
        savePanel.title = "保存截图"
        savePanel.nameFieldStringValue = "SnapCast.png"
        if let dirURL = try? settings.ensureSaveDirectoryURL() {
            savePanel.directoryURL = dirURL
        }

        NSApp.activate()
        savePanel.begin { [weak self] response in
            guard let self, response == .OK, let url = savePanel.url else { return }
            do {
                try pngData.write(to: url, options: .atomic)
                self.onExportCompleted(url, "已保存 \(url.lastPathComponent)")
            } catch {
                self.onExportCompleted(nil, "保存失败: \(error.localizedDescription)")
            }
        }
    }

    private func playSubtleShutterIfEnabled() {
        guard settingsProvider().soundEffectsEnabled else { return }
        NSSound(named: NSSound.Name("Tink"))?.play()
    }
}

// MARK: - ScreenshotOverlayViewDelegate

extension ScreenshotSessionCoordinator: ScreenshotOverlayViewDelegate {
    public func overlayViewDidActivateHover(_ view: ScreenshotOverlayView) {
        let activeID = view.capture.displayID
        for (dispID, otherView) in activeViews where dispID != activeID {
            otherView.clearHoverState()
        }
    }

    public func overlayViewDidLockSelection(_ view: ScreenshotOverlayView) {
        let activeID = view.capture.displayID
        for (dispID, otherView) in activeViews where dispID != activeID {
            otherView.setPassiveLockedElsewhere(true)
        }
    }

    public func overlayViewDidClearSelection(_ view: ScreenshotOverlayView) {
        for otherView in activeViews.values {
            otherView.setPassiveLockedElsewhere(false)
        }
    }

    public func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String) {
        onExportCompleted(nil, "已复制 \(hex)")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestCopy selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        // Capture immutable values and order out overlays FIRST for <30ms perceived finish!
        let baseImage = view.capture.image
        let screenSize = view.capture.screen.frame.size
        let scale = view.capture.backingScaleFactor
        cancelSession()

        guard let rendered = renderFinalImage(
            baseImage: baseImage,
            screenSize: screenSize,
            backingScale: scale,
            selectionRect: selectionRect,
            annotations: annotations
        ) else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        copyImageToPasteboard(rendered, backingScale: scale)
        playSubtleShutterIfEnabled()
        onExportCompleted(nil, "已复制截图")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestSave selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let baseImage = view.capture.image
        let screenSize = view.capture.screen.frame.size
        let scale = view.capture.backingScaleFactor
        cancelSession()

        guard let rendered = renderFinalImage(
            baseImage: baseImage,
            screenSize: screenSize,
            backingScale: scale,
            selectionRect: selectionRect,
            annotations: annotations
        ) else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        playSubtleShutterIfEnabled()
        saveImageToConfiguredDirectory(rendered)
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestPin selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let baseImage = view.capture.image
        let screenFrame = view.capture.screen.frame
        let scale = view.capture.backingScaleFactor
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: screenFrame
        )
        cancelSession()

        guard let rendered = renderFinalImage(
            baseImage: baseImage,
            screenSize: screenFrame.size,
            backingScale: scale,
            selectionRect: selectionRect,
            annotations: annotations
        ) else {
            onExportCompleted(nil, "贴图渲染失败")
            return
        }
        showPinnedImage(rendered, initialRect: globalRect)
        onExportCompleted(nil, "已贴图")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestOCR selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let baseImage = view.capture.image
        let screenFrame = view.capture.screen.frame
        let scale = view.capture.backingScaleFactor
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: screenFrame
        )
        cancelSession()

        guard let rendered = renderFinalImage(
            baseImage: baseImage,
            screenSize: screenFrame.size,
            backingScale: scale,
            selectionRect: selectionRect,
            annotations: annotations
        ) else {
            onExportCompleted(nil, "OCR 渲染失败")
            return
        }
        showOCRPanel(for: rendered, anchorRect: globalRect)
    }

    public func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect) {
        let screen = view.capture.screen
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: screen.frame
        )
        cancelSession()
        onSwitchToRecord(globalRect, screen)
    }

    public func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView) {
        cancelSession()
    }
}
