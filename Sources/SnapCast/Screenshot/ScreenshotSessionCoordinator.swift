import AppKit
import CoreGraphics
import SnapCastCore
import UniformTypeIdentifiers

/// Orchestrates the full screenshot & re-annotation lifecycle:
/// display freezing, multi-display overlays, 3-tier smart boundary detection,
/// sub-30ms instant clipboard copy, PNG export, dev path / Base64 export,
/// Instant Beautify export, Pin-to-Screen (with Re-Annotate loop), anchored Vision OCR,
/// background `CaptureHistoryStore` recording, and seamless handoff to screen recording.
@MainActor
public final class ScreenshotSessionCoordinator {
    private let settingsProvider: @MainActor () -> SnapCastSettings
    private let historyStore: CaptureHistoryStore
    private let onSwitchToRecord: @MainActor (CGRect, NSScreen) -> Void
    private let onExportCompleted: @MainActor (URL?, String) -> Void

    private var activePanels: [CGDirectDisplayID: ScreenshotOverlayPanel] = [:]
    private var activeViews: [CGDirectDisplayID: ScreenshotOverlayView] = [:]
    private var activeBoundaryEngines: [CGDirectDisplayID: BoundarySessionEngine] = [:]
    private var scrollCaptureCoordinator: ScrollCaptureCoordinator?
    private var captureTask: Task<Void, Never>?
    internal private(set) var isSessionActive: Bool = false

    internal var activeOverlayPanels: [CGDirectDisplayID: ScreenshotOverlayPanel] { activePanels }
    internal var activeOverlayViews: [CGDirectDisplayID: ScreenshotOverlayView] { activeViews }

    public init(
        settingsProvider: @escaping @MainActor () -> SnapCastSettings,
        historyStore: CaptureHistoryStore = .shared,
        onSwitchToRecord: @escaping @MainActor (CGRect, NSScreen) -> Void,
        onExportCompleted: @escaping @MainActor (URL?, String) -> Void
    ) {
        self.settingsProvider = settingsProvider
        self.historyStore = historyStore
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

    /// Launches a crisp floating single-image Re-Annotate overlay on the active screen for a pinned
    /// or history image with the full Feishu toolbar (annotate, Smart Redact `D`, Beautify `B`, Pin `P`, OCR `O`).
    public func startReannotateSession(image: CGImage) {
        if isSessionActive {
            cancelSession()
        }
        captureTask?.cancel()
        isSessionActive = true

        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else {
            isSessionActive = false
            return
        }

        let displayID = ScreenFreezeCapture.displayID(for: screen) ?? CGMainDisplayID()
        let scale = max(screen.backingScaleFactor, 1.0)
        let naturalSize = CGSize(
            width: max(CGFloat(image.width) / scale, 60),
            height: max(CGFloat(image.height) / scale, 60)
        )

        // Fit comfortably inside 78% of visible area while leaving room for the 38pt toolbar below.
        let visibleLocal = CoordinateMapper.appKitRectToScreenLocal(screen.visibleFrame, screenFrame: screen.frame)
        let maxW = max(visibleLocal.width * 0.80, 240)
        let maxH = max(visibleLocal.height * 0.74, 180)
        let fitScale = min(1.0, maxW / naturalSize.width, maxH / naturalSize.height)
        let displaySize = CGSize(
            width: max((naturalSize.width * fitScale).rounded(), 60),
            height: max((naturalSize.height * fitScale).rounded(), 60)
        )
        let lockedLocalRect = CGRect(
            x: (visibleLocal.midX - displaySize.width / 2).rounded(),
            y: (visibleLocal.midY - displaySize.height / 2 + 16).rounded(),
            width: displaySize.width,
            height: displaySize.height
        )

        let panel = ScreenshotOverlayPanel(screen: screen, displayID: displayID)
        let overlayView = ScreenshotOverlayView(
            reannotateImage: image,
            screen: screen,
            displayID: displayID,
            initialLockedRect: lockedLocalRect
        )
        overlayView.delegate = self
        panel.contentView = overlayView
        panel.onEscapePressed = { [weak overlayView] in
            overlayView?.handleEscapeKey()
        }

        activePanels[displayID] = panel
        activeViews[displayID] = overlayView

        NSApp.activate()
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(overlayView)
    }

    /// Cancels any in-flight capture or dismisses all active screenshot overlay panels and boundary engines.
    /// Idempotent so duplicate cancel signals across keyDown / cancelOperation / multi-screen panels are safe.
    public func cancelSession() {
        guard isSessionActive || !activePanels.isEmpty || captureTask != nil || scrollCaptureCoordinator != nil else {
            return
        }
        isSessionActive = false
        captureTask?.cancel()
        captureTask = nil
        scrollCaptureCoordinator?.cancel()
        scrollCaptureCoordinator = nil
        dismissAllOverlays()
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
            onReannotate: { [weak self] pinnedImage in
                self?.startReannotateSession(image: pinnedImage)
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
        for view in activeViews.values {
            view.cancelPendingTasks()
            view.delegate = nil
        }
        for panel in activePanels.values {
            panel.onEscapePressed = nil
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

    // MARK: - Export & History Helpers

    private func recordInHistory(image: CGImage, savedURL: URL?, annotations: [AnnotationItem]) {
        let store = historyStore
        let storedAnnotations: [AnnotationItem]? = annotations.isEmpty ? nil : annotations
        Task.detached(priority: .utility) {
            _ = try? await store.recordScreenshot(
                image: image,
                savedURL: savedURL,
                annotations: storedAnnotations
            )
        }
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

    private func saveImageToConfiguredDirectory(_ image: CGImage, annotations: [AnnotationItem]) {
        guard let pngData = AnnotationRenderer.pngData(from: image) else {
            onExportCompleted(nil, "截图 PNG 编码失败")
            return
        }

        let settings = settingsProvider()
        do {
            let outputURL = try settings.makeOutputURL(prefix: "SnapCast", ext: "png")
            try pngData.write(to: outputURL, options: .atomic)
            recordInHistory(image: image, savedURL: outputURL, annotations: annotations)
            onExportCompleted(outputURL, "已保存 \(outputURL.lastPathComponent)")
        } catch {
            presentSavePanelFallback(pngData: pngData, image: image, annotations: annotations, settings: settings)
        }
    }

    private func presentSavePanelFallback(
        pngData: Data,
        image: CGImage,
        annotations: [AnnotationItem],
        settings: SnapCastSettings
    ) {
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
                self.recordInHistory(image: image, savedURL: url, annotations: annotations)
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
        let activeID = view.displayID
        for (dispID, otherView) in activeViews where dispID != activeID {
            otherView.clearHoverState()
        }
    }

    public func overlayViewDidLockSelection(_ view: ScreenshotOverlayView) {
        let activeID = view.displayID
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
        // Capture immutable snapshot and dismiss overlays FIRST for <30ms perceived finish!
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        let scale = view.backingScaleFactor
        cancelSession()

        guard let rendered = snapshot?.render() else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        copyImageToPasteboard(rendered, backingScale: scale)
        playSubtleShutterIfEnabled()
        recordInHistory(image: rendered, savedURL: nil, annotations: annotations)
        onExportCompleted(nil, "已复制截图")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestSave selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        cancelSession()

        guard let rendered = snapshot?.render() else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        playSubtleShutterIfEnabled()
        saveImageToConfiguredDirectory(rendered, annotations: annotations)
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestSaveAndCopyPath selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        cancelSession()

        guard let rendered = snapshot?.render() else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }

        let settings = settingsProvider()
        do {
            let url = try DevExportHelper.saveAndCopyPath(image: rendered, settings: settings)
            playSubtleShutterIfEnabled()
            recordInHistory(image: rendered, savedURL: url, annotations: annotations)
            onExportCompleted(url, "已保存并复制路径")
        } catch {
            onExportCompleted(nil, "导出路径失败: \(error.localizedDescription)")
        }
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestCopyBase64 selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        cancelSession()

        guard let rendered = snapshot?.render() else {
            onExportCompleted(nil, "截图渲染失败")
            return
        }
        let ok = DevExportHelper.copyAsBase64DataURI(image: rendered)
        if ok {
            playSubtleShutterIfEnabled()
            recordInHistory(image: rendered, savedURL: nil, annotations: annotations)
            onExportCompleted(nil, "已复制 Base64")
        } else {
            onExportCompleted(nil, "复制 Base64 失败")
        }
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestPin selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: view.logicalScreenFrame
        )
        cancelSession()

        guard let rendered = snapshot?.render() else {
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
        let snapshot = view.makeExportSnapshot(selectionRect: selectionRect, annotations: annotations)
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: view.logicalScreenFrame
        )
        cancelSession()

        guard let rendered = snapshot?.render() else {
            onExportCompleted(nil, "OCR 渲染失败")
            return
        }
        showOCRPanel(for: rendered, anchorRect: globalRect)
    }

    public func overlayView(_ view: ScreenshotOverlayView, didRequestSwitchToRecord selectionRect: CGRect) {
        let screen = view.targetScreen
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: view.logicalScreenFrame
        )
        cancelSession()
        onSwitchToRecord(globalRect, screen)
    }

    public func overlayView(_ view: ScreenshotOverlayView, didRequestScrollCapture selectionRect: CGRect) {
        let screen = view.targetScreen
        let globalRect = CoordinateMapper.screenLocalRectToAppKit(
            selectionRect,
            screenFrame: view.logicalScreenFrame
        )
        // Dismiss freeze overlays first so the user can freely scroll the live window underneath.
        cancelSession()

        let coordinator = ScrollCaptureCoordinator(
            onCompleted: { [weak self] stitchedImage in
                guard let self else { return }
                self.scrollCaptureCoordinator = nil
                self.startReannotateSession(image: stitchedImage)
            },
            onCancelled: { [weak self] in
                self?.scrollCaptureCoordinator = nil
            },
            onFeedback: { [weak self] message in
                self?.onExportCompleted(nil, message)
            }
        )
        self.scrollCaptureCoordinator = coordinator
        coordinator.start(captureRectGlobal: globalRect, screen: screen)
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestBeautifiedCopy image: CGImage,
        annotations: [AnnotationItem]
    ) {
        let scale = view.backingScaleFactor
        cancelSession()

        copyImageToPasteboard(image, backingScale: scale)
        playSubtleShutterIfEnabled()
        recordInHistory(image: image, savedURL: nil, annotations: annotations)
        onExportCompleted(nil, "已复制美化图")
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestBeautifiedSave image: CGImage,
        annotations: [AnnotationItem]
    ) {
        cancelSession()
        playSubtleShutterIfEnabled()
        saveImageToConfiguredDirectory(image, annotations: annotations)
    }

    public func overlayView(
        _ view: ScreenshotOverlayView,
        didRequestBeautifiedPin image: CGImage,
        selectionRect: CGRect,
        annotations: [AnnotationItem]
    ) {
        cancelSession()
        showPinnedImage(image, initialRect: nil)
        recordInHistory(image: image, savedURL: nil, annotations: annotations)
        onExportCompleted(nil, "已贴图美化图")
    }

    public func overlayViewDidRequestCancel(_ view: ScreenshotOverlayView) {
        cancelSession()
    }
}
