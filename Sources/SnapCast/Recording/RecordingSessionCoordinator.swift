import AppKit
import CoreGraphics
import Foundation
import SnapCastCore

@MainActor
public final class RecordingSessionCoordinator {
    private enum ActiveEngine {
        case mp4(MP4ScreenRecorder)
        case gif(GifScreenRecorder)

        var format: RecordingFormat {
            switch self {
            case .mp4: return .mp4
            case .gif: return .gif
            }
        }

        func pause() {
            switch self {
            case .mp4(let r): r.pause()
            case .gif(let r): r.pause()
            }
        }

        func resume() {
            switch self {
            case .mp4(let r): r.resume()
            case .gif(let r): r.resume()
            }
        }

        var isPaused: Bool {
            switch self {
            case .mp4(let r): return r.isPaused
            case .gif(let r): return r.isPaused
            }
        }

        func currentElapsedSeconds() -> TimeInterval {
            switch self {
            case .mp4(let r): return r.currentElapsedSeconds()
            case .gif(let r): return r.currentElapsedSeconds()
            }
        }

        func stop() async throws -> RecordingResult {
            switch self {
            case .mp4(let r): return try await r.stop()
            case .gif(let r): return try await r.stop()
            }
        }

        func discard() async {
            switch self {
            case .mp4(let r): await r.discard()
            case .gif(let r): await r.discard()
            }
        }
    }

    private let settingsProvider: @MainActor () -> SnapCastSettings
    private let settingsUpdater: @MainActor (SnapCastSettings) -> Void
    private let onExportCompleted: @MainActor (URL?, String) -> Void
    private let onFileDeleted: @MainActor (URL) -> Void
    private let onShowToast: @MainActor (String, ToastStyle) -> Void
    private let onRecordingStateChanged: @MainActor (Bool) -> Void

    private var selectionPanels: [RecordingOverlayPanel] = []
    private var countdownPanel: RecordingCountdownPanel?
    private var countdownTask: Task<Void, Never>?
    private var countdownKeyMonitor: Any?

    private var borderPanel: RecordingBorderPanel?
    private var controlBarPanel: RecordingControlBarPanel?
    private var clickRippleController: ClickRippleOverlayController?
    private var keystrokeHUDController: KeystrokeHUDController?
    private var webcamPiPController: WebcamPiPWindowController?
    private var activeEngine: ActiveEngine?
    private var activeRecordingScreen: NSScreen?
    private var startCaptureTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var isStopping: Bool = false

    public var isRecording: Bool {
        activeEngine != nil
    }

    public var isInSelectionOrCountdown: Bool {
        !selectionPanels.isEmpty || countdownTask != nil || startCaptureTask != nil
    }

    public init(
        settingsProvider: @escaping @MainActor () -> SnapCastSettings,
        settingsUpdater: @escaping @MainActor (SnapCastSettings) -> Void,
        onExportCompleted: @escaping @MainActor (URL?, String) -> Void,
        onFileDeleted: @escaping @MainActor (URL) -> Void = { _ in },
        onShowToast: @escaping @MainActor (String, ToastStyle) -> Void,
        onRecordingStateChanged: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.settingsProvider = settingsProvider
        self.settingsUpdater = settingsUpdater
        self.onExportCompleted = onExportCompleted
        self.onFileDeleted = onFileDeleted
        self.onShowToast = onShowToast
        self.onRecordingStateChanged = onRecordingStateChanged
    }

    public func startRecordingSelection(
        initialRect: CGRect? = nil,
        initialScreen: NSScreen? = nil
    ) {
        // If actively recording, hotkey acts as a convenient stop toggle.
        if activeEngine != nil {
            stopActiveRecording()
            return
        }

        // If already showing selection or countdown, cancel it cleanly.
        if isInSelectionOrCountdown {
            cancelSession()
            return
        }

        if !PermissionManager.hasScreenCapturePermission() {
            PermissionManager.requestScreenCapturePermission()
            onShowToast("请先授予屏幕录制权限，授权后重新触发录屏", .warning)
            PermissionManager.openScreenCaptureSettings()
            return
        }

        let settings = settingsProvider()
        let initialOptions = RecordingSelectionOptions(from: settings)
        let windows = WindowInspector.visibleWindows()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        var panels: [RecordingOverlayPanel] = []
        let activeScreen = initialScreen ?? screenForCursor() ?? NSScreen.main ?? screens.first

        for screen in screens {
            let rectForScreen: CGRect? = (initialRect != nil && screen == activeScreen)
                ? initialRect
                : nil

            let panel = RecordingOverlayPanel(
                screen: screen,
                windows: windows,
                initialGlobalRect: rectForScreen,
                initialOptions: initialOptions
            )
            panel.onSelectionBegan = { [weak self] activePanel in
                self?.clearSelectionsExcept(activePanel)
            }
            panel.onCancel = { [weak self] in
                self?.cancelSession()
            }
            panel.onStartRecording = { [weak self] globalRect, targetScreen, options in
                self?.beginRecordingFlow(
                    globalRect: globalRect,
                    screen: targetScreen,
                    options: options
                )
            }
            panels.append(panel)
        }

        selectionPanels = panels
        NSApp.activate(ignoringOtherApps: true)
        for panel in panels {
            panel.orderFrontRegardless()
        }
        if let focusPanel = panels.first(where: { $0.targetScreen == activeScreen }) ?? panels.first {
            focusPanel.makeKeyAndOrderFront(nil)
        }
    }

    public func cancelSession() {
        guard isInSelectionOrCountdown else { return }
        dismissSelectionPanels()
        cancelCountdown()
        if let pending = startCaptureTask {
            pending.cancel()
            startCaptureTask = nil
            teardownActiveRecordingUI()
            activeRecordingScreen = nil
            onRecordingStateChanged(false)
        }
    }

    public func stopActiveRecording() {
        if activeEngine == nil, startCaptureTask != nil {
            cancelSession()
            return
        }
        guard let engine = activeEngine, !isStopping else { return }
        isStopping = true
        controlBarPanel?.setStopping(true)
        stopElapsedTimer()

        let recordingScreen = activeRecordingScreen ?? screenForCursor() ?? NSScreen.main

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.teardownActiveRecordingUI()
                self.activeEngine = nil
                self.activeRecordingScreen = nil
                self.isStopping = false
                self.onRecordingStateChanged(false)
            }

            do {
                let result = try await engine.stop()
                let settings = self.settingsProvider()
                var copiedToPasteboard = false
                if settings.autoCopyRecording {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copiedToPasteboard = pasteboard.writeObjects([result.url as NSURL])
                }

                let toastMsg = copiedToPasteboard
                    ? "录屏已保存并复制：\(result.url.lastPathComponent)"
                    : "录屏已保存：\(result.url.lastPathComponent)"
                self.onExportCompleted(result.url, toastMsg)

                // Record completed recording into local CaptureHistoryStore off MainActor.
                let recordedURL = result.url
                let recordedFormat = result.format
                let recordedDuration = result.duration
                let recordedPixelSize = result.pixelSize
                Task.detached(priority: .utility) {
                    let thumb = await RecordingThumbnailLoader.loadThumbnail(
                        url: recordedURL,
                        format: recordedFormat,
                        maxPixels: 320
                    )
                    _ = try? await CaptureHistoryStore.shared.recordRecording(
                        url: recordedURL,
                        durationSeconds: recordedDuration,
                        pixelWidth: Int(recordedPixelSize.width),
                        pixelHeight: Int(recordedPixelSize.height),
                        thumbnail: thumb
                    )
                }

                let quickCard = RecordingQuickOverlayController(
                    result: result,
                    screen: recordingScreen,
                    autoCopied: copiedToPasteboard,
                    onExpandPreview: { [weak self] in
                        let preview = RecordingPreviewWindowController(
                            result: result,
                            onFileDeleted: { [weak self] deletedURL in
                                self?.onFileDeleted(deletedURL)
                            },
                            onShowToast: { [weak self] msg, style in
                                self?.onShowToast(msg, style)
                            },
                            onExportCreated: { [weak self] exportedURL, _ in
                                self?.onExportCompleted(exportedURL, "")
                            }
                        )
                        preview.present()
                    },
                    onFileDeleted: { [weak self] deletedURL in
                        self?.onFileDeleted(deletedURL)
                    },
                    onShowToast: { [weak self] msg, style in
                        self?.onShowToast(msg, style)
                    }
                )
                quickCard.present()
            } catch {
                self.onShowToast("结束录屏失败：\(error.localizedDescription)", .error)
            }
        }
    }

    public func discardActiveRecording() {
        if activeEngine == nil, startCaptureTask != nil {
            cancelSession()
            onShowToast("已放弃本次录制", .info)
            return
        }
        guard let engine = activeEngine, !isStopping else { return }
        isStopping = true
        controlBarPanel?.setStopping(true)
        stopElapsedTimer()

        Task { @MainActor [weak self] in
            guard let self else { return }
            await engine.discard()
            self.teardownActiveRecordingUI()
            self.activeEngine = nil
            self.activeRecordingScreen = nil
            self.isStopping = false
            self.onRecordingStateChanged(false)
            self.onShowToast("已放弃本次录制", .info)
        }
    }

    // MARK: - Internal Flow

    private func beginRecordingFlow(
        globalRect: CGRect,
        screen: NSScreen,
        options: RecordingSelectionOptions
    ) {
        dismissSelectionPanels()

        // Persist user's chosen recording preferences.
        var updated = settingsProvider()
        updated.defaultRecordingFormat = options.format
        updated.mp4FPS = options.mp4FPS
        updated.gifFPS = options.gifFPS
        updated.recordSystemAudio = options.recordSystemAudio
        updated.recordMicrophone = options.recordMicrophone
        updated.showCursor = options.showCursor
        updated.countdownEnabled = options.countdownEnabled
        updated.showClickRipple = options.showClickRipple
        updated.showKeystrokeHUD = options.showKeystrokeHUD
        updated.showWebcamPiP = options.showWebcamPiP
        updated.save()
        settingsUpdater(updated)

        if options.countdownEnabled {
            runCountdown(globalRect: globalRect, screen: screen, options: options)
        } else {
            startActualCapture(globalRect: globalRect, screen: screen, options: options)
        }
    }

    private func runCountdown(
        globalRect: CGRect,
        screen: NSScreen,
        options: RecordingSelectionOptions
    ) {
        cancelCountdown()

        let center = CGPoint(x: globalRect.midX, y: globalRect.midY)
        let panel = RecordingCountdownPanel(centerGlobalPoint: center)
        self.countdownPanel = panel
        panel.orderFrontRegardless()

        countdownKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Esc aborts countdown
                self?.cancelCountdown()
                self?.onShowToast("已取消倒计时", .info)
                return nil
            }
            return event
        }

        countdownTask = Task { @MainActor [weak self] in
            for count in [3, 2, 1] {
                guard let self, !Task.isCancelled else { return }
                self.countdownPanel?.updateCount(count)
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.cancelCountdown()
            self.startActualCapture(globalRect: globalRect, screen: screen, options: options)
        }
    }

    private func cancelCountdown() {
        guard countdownTask != nil || countdownKeyMonitor != nil || countdownPanel != nil else { return }
        countdownTask?.cancel()
        countdownTask = nil
        if let monitor = countdownKeyMonitor {
            NSEvent.removeMonitor(monitor)
            countdownKeyMonitor = nil
        }
        countdownPanel?.orderOut(nil)
        countdownPanel = nil
    }

    private func startActualCapture(
        globalRect: CGRect,
        screen: NSScreen,
        options: RecordingSelectionOptions
    ) {
        let settings = settingsProvider()
        let ext = options.format == .mp4 ? "mp4" : "gif"
        let outputURL: URL
        do {
            outputURL = try settings.makeOutputURL(prefix: "SnapCast", ext: ext)
        } catch {
            onShowToast("无法创建保存目录：\(error.localizedDescription)", .error)
            return
        }

        // Show BOTH the active border frame and floating control bar BEFORE creating SCContentFilter
        // so both panels' windowNumbers are registered in WindowServer and matched in SCShareableContent.windows.
        let border = RecordingBorderPanel(captureGlobalRect: globalRect, on: screen)
        let controlBar = RecordingControlBarPanel(
            captureGlobalRect: globalRect,
            screen: screen,
            format: options.format,
            onTogglePause: { [weak self] in self?.togglePause() },
            onStop: { [weak self] in self?.stopActiveRecording() },
            onDiscard: { [weak self] in self?.discardActiveRecording() }
        )

        border.orderFrontRegardless()
        controlBar.orderFrontRegardless()
        self.borderPanel = border
        self.controlBarPanel = controlBar
        self.activeRecordingScreen = screen

        var excludedIDs = Set<CGWindowID>()
        if border.windowNumber > 0 {
            excludedIDs.insert(CGWindowID(border.windowNumber))
        }
        if controlBar.windowNumber > 0 {
            excludedIDs.insert(CGWindowID(controlBar.windowNumber))
        }

        let displayID = ScreenCaptureFilterHelper.displayID(for: screen)
        let screenFrame = screen.frame
        let backingScale = screen.backingScaleFactor

        startCaptureTask?.cancel()
        startCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.startCaptureTask = nil }

            // Start opt-in Mini Screen Studio overlays (intentionally NOT added to excludedIDs
            // so ScreenCaptureKit natively composites them into the recording).
            if options.showWebcamPiP {
                let webcam = WebcamPiPWindowController()
                self.webcamPiPController = webcam
                let started = await webcam.start(insideRectAppKit: globalRect, on: screen)
                if Task.isCancelled {
                    self.teardownActiveRecordingUI()
                    self.activeRecordingScreen = nil
                    return
                }
                if !started {
                    webcam.stop()
                    if self.webcamPiPController === webcam {
                        self.webcamPiPController = nil
                    }
                    self.onShowToast("未检测到摄像头或未授权，已继续录屏", .info)
                }
            }

            guard !Task.isCancelled else {
                self.teardownActiveRecordingUI()
                self.activeRecordingScreen = nil
                return
            }

            if options.showClickRipple {
                let ripple = ClickRippleOverlayController()
                ripple.start(on: screen)
                self.clickRippleController = ripple
            }

            if options.showKeystrokeHUD {
                let hud = KeystrokeHUDController()
                hud.start(anchorRectAppKit: globalRect, on: screen)
                self.keystrokeHUDController = hud
            }

            do {
                switch options.format {
                case .mp4:
                    let mp4Config = MP4RecordingConfiguration(
                        outputURL: outputURL,
                        displayID: displayID,
                        screenFrame: screenFrame,
                        captureGlobalRect: globalRect,
                        backingScale: backingScale,
                        fps: options.mp4FPS,
                        recordSystemAudio: options.recordSystemAudio,
                        recordMicrophone: options.recordMicrophone,
                        showCursor: options.showCursor,
                        excludedWindowIDs: excludedIDs
                    )
                    let recorder = MP4ScreenRecorder(configuration: mp4Config)
                    recorder.onStreamError = { [weak self] error in
                        Task { @MainActor in
                            self?.handleUnexpectedStreamError(error)
                        }
                    }
                    try await recorder.start()
                    if Task.isCancelled {
                        await recorder.discard()
                        self.teardownActiveRecordingUI()
                        self.activeRecordingScreen = nil
                        return
                    }
                    self.activeEngine = .mp4(recorder)

                case .gif:
                    let gifConfig = GifRecordingConfiguration(
                        outputURL: outputURL,
                        displayID: displayID,
                        screenFrame: screenFrame,
                        captureGlobalRect: globalRect,
                        backingScale: backingScale,
                        fps: Double(options.gifFPS),
                        maxWidth: 960,
                        showCursor: options.showCursor,
                        excludedWindowIDs: excludedIDs
                    )
                    let recorder = GifScreenRecorder(configuration: gifConfig)
                    recorder.onStreamError = { [weak self] error in
                        Task { @MainActor in
                            self?.handleUnexpectedStreamError(error)
                        }
                    }
                    try await recorder.start()
                    if Task.isCancelled {
                        await recorder.discard()
                        self.teardownActiveRecordingUI()
                        self.activeRecordingScreen = nil
                        return
                    }
                    self.activeEngine = .gif(recorder)
                }

                self.onRecordingStateChanged(true)
                self.startElapsedTimer()
            } catch {
                self.teardownActiveRecordingUI()
                self.activeEngine = nil
                self.activeRecordingScreen = nil
                self.onRecordingStateChanged(false)
                if !Task.isCancelled {
                    self.onShowToast("启动录屏失败：\(error.localizedDescription)", .error)
                }
            }
        }
    }

    private func togglePause() {
        guard let engine = activeEngine, !isStopping else { return }
        if engine.isPaused {
            engine.resume()
            borderPanel?.setPaused(false)
            controlBarPanel?.update(elapsedSeconds: engine.currentElapsedSeconds(), isPaused: false)
        } else {
            engine.pause()
            borderPanel?.setPaused(true)
            controlBarPanel?.update(elapsedSeconds: engine.currentElapsedSeconds(), isPaused: true)
        }
    }

    private func handleUnexpectedStreamError(_ error: Error) {
        guard activeEngine != nil, !isStopping else { return }
        onShowToast("录屏流异常中断：\(error.localizedDescription)", .error)
        stopActiveRecording()
    }

    private func startElapsedTimer() {
        stopElapsedTimer()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let engine = self.activeEngine else { break }
                self.controlBarPanel?.update(
                    elapsedSeconds: engine.currentElapsedSeconds(),
                    isPaused: engine.isPaused
                )
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func stopElapsedTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func teardownActiveRecordingUI() {
        stopElapsedTimer()
        clickRippleController?.stop()
        clickRippleController = nil
        keystrokeHUDController?.stop()
        keystrokeHUDController = nil
        webcamPiPController?.stop()
        webcamPiPController = nil
        borderPanel?.orderOut(nil)
        borderPanel = nil
        controlBarPanel?.orderOut(nil)
        controlBarPanel = nil
    }

    private func dismissSelectionPanels() {
        let panels = selectionPanels
        selectionPanels.removeAll()
        for panel in panels {
            panel.onCancel = nil
            panel.onStartRecording = nil
            panel.onSelectionBegan = nil
            panel.orderOut(nil)
        }
    }

    private func clearSelectionsExcept(_ activePanel: RecordingOverlayPanel) {
        for panel in selectionPanels where panel !== activePanel {
            panel.clearSelection()
        }
    }

    private func screenForCursor() -> NSScreen? {
        let pt = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pt) }
    }
}
