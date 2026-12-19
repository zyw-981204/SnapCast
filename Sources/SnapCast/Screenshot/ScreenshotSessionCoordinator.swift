import AppKit
import CoreGraphics
import SnapCastCore
import UniformTypeIdentifiers

/// Orchestrates the full M1 screenshot lifecycle:
/// display freezing, multi-display overlay panels, window snapping, vector annotation rendering,
/// clipboard copy, PNG export, Pin-to-Screen floating windows, offline Vision OCR, and handoff to Recording.
@MainActor
public final class ScreenshotSessionCoordinator {
    private let settingsProvider: @MainActor () -> SnapCastSettings
    private let onSwitchToRecord: @MainActor (CGRect, NSScreen) -> Void
    private let onExportCompleted: @MainActor (URL?, String) -> Void

    private var activePanels: [CGDirectDisplayID: ScreenshotOverlayPanel] = [:]
    private var activeViews: [CGDirectDisplayID: ScreenshotOverlayView] = [:]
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

    /// Freezes all online displays via ScreenCaptureKit and launches the Feishu-style screenshot overlay.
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

    /// Cancels any in-flight capture or dismisses all active screenshot overlay panels.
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
                self?.showOCRPanel(for: pinnedImage)
            },
            onExportCompleted: onExportCompleted
        )
        controller.showPin()
    }

    /// Presents the floating offline Vision OCR result window for the provided `CGImage`.
    public func showOCRPanel(for image: CGImage) {
        let controller = OCRResultWindowController(
            image: image,
            onExportCompleted: onExportCompleted
        )
        controller.showAndRecognize()
    }

    // MARK: - Overlay Presentation

    private func presentOverlays(captures: [FrozenDisplayCapture], windows: [WindowInfo]) {
        dismissAllOverlays()

        let mouseLocation = NSEvent.mouseLocation
        var primaryPanel: ScreenshotOverlayPanel?

        for capture in captures {
            let panel = ScreenshotOverlayPanel(screen: capture.screen, displayID: capture.displayID)
            let overlayView = ScreenshotOverlayView(capture: capture, windows: windows)
            overlayView.delegate = self
            panel.contentView = overlayView
            panel.onEscapePressed = { [weak self] in
                self?.cancelSession()
            }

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
    }

    // MARK: - Export Helpers

    private func renderFinalImage(
        from view: ScreenshotOverlayView,
        selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) -> CGImage? {
        AnnotationRenderer.render(
            baseImage: view.capture.image,
            cropRectLocal: selectionRect,
            screenSize: view.capture.screen.frame.size,
            backingScale: view.capture.backingScaleFactor,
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
            onExportCompleted(outputURL, "已保存截图: \(outputURL.lastPathComponent)")
        } catch {
            // Fall back to NSSavePanel so the user never loses their annotated screenshot.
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
                self.onExportCompleted(url, "已保存截图: \(url.lastPathComponent)")
            } catch {
                self.onExportCompleted(nil, "保存截图失败: \(error.localizedDescription)")
            }
        }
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

    public func overlayView(_ view: ScreenshotOverlayView, didCopyColorHex hex: String) {
        onExportCompleted(nil, "已复制色值 \(hex)")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestCopy selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let rendered = renderFinalImage(from: view, selectionRect: selectionRect, annotations: annotations)
        let scale = view.capture.backingScaleFactor
        cancelSession()

        guard let image = rendered else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        copyImageToPasteboard(image, backingScale: scale)
        onExportCompleted(nil, "已复制截图到剪贴板")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestSave selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let rendered = renderFinalImage(from: view, selectionRect: selectionRect, annotations: annotations)
        cancelSession()

        guard let image = rendered else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        saveImageToConfiguredDirectory(image)
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestPin selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let rendered = renderFinalImage(from: view, selectionRect: selectionRect, annotations: annotations)
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: view.capture.screen.frame
        )
        cancelSession()

        guard let image = rendered else {
            onExportCompleted(nil, "贴图渲染失败")
            return
        }
        showPinnedImage(image, initialRect: globalRect)
        onExportCompleted(nil, "已贴图到屏幕")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestOCR selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let rendered = renderFinalImage(from: view, selectionRect: selectionRect, annotations: annotations)
        cancelSession()

        guard let image = rendered else {
            onExportCompleted(nil, "OCR 区域渲染失败")
            return
        }
        showOCRPanel(for: image)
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
