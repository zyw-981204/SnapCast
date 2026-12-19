import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit
import SnapCastCore
import SwiftUI

// MARK: - Click-Through Blue Border Frame Panel (Excluded from SCStream!)

@MainActor
private final class ScrollCaptureBorderPanel: NSPanel {
    init(captureRectGlobal: CGRect, screen: NSScreen) {
        let padding: CGFloat = 3.0
        let expanded = captureRectGlobal.insetBy(dx: -padding, dy: -padding)
        let clamped = expanded.intersection(screen.frame)
        let safeFrame = (clamped.isNull || clamped.width < 12 || clamped.height < 12)
            ? captureRectGlobal
            : clamped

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
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = ScrollCaptureBorderView(frame: CGRect(origin: .zero, size: safeFrame.size))
    }
}

@MainActor
private final class ScrollCaptureBorderView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let lineWidth: CGFloat = 2.0
        let strokeRect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        ctx.saveGState()
        ctx.setStrokeColor(SnapCastPalette.feishuBlue.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.stroke(strokeRect)
        ctx.restoreGState()
    }
}

// MARK: - Dark-Aqua Frosted Side HUD Panel (Excluded from SCStream!)

@MainActor
private final class ScrollCaptureHUDModel: ObservableObject {
    @Published var previewImage: NSImage?
    @Published var stitchedWidthPixels: Int = 0
    @Published var stitchedHeightPixels: Int = 0
    @Published var hitHeightLimit: Bool = false
    @Published var isFinalizing: Bool = false
}

@MainActor
private final class ScrollCaptureHUDPanel: NSPanel {
    var onFinishShortcut: (() -> Void)?
    var onCancelShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancelShortcut?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc
            onCancelShortcut?()
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            onFinishShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct ScrollHUDGlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct ScrollCaptureHUDView: View {
    @ObservedObject var model: ScrollCaptureHUDModel
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top Status Header
            HStack(spacing: 6) {
                Circle()
                    .fill(model.hitHeightLimit ? Color(red: 1.0, green: 0.62, blue: 0.04) : Color(red: 0.20, green: 0.44, blue: 1.0))
                    .frame(width: 8, height: 8)
                Text("滚动长截图")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                Spacer()
                if model.stitchedWidthPixels > 0 && model.stitchedHeightPixels > 0 {
                    Text("\(model.stitchedWidthPixels)×\(model.stitchedHeightPixels)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }

            // Live Stitched Thumbnail Preview (tail-focused)
            ZStack {
                Color.black.opacity(0.32)
                if let preview = model.previewImage {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 0) {
                                Image(nsImage: preview)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                Color.clear
                                    .frame(height: 1)
                                    .id("scrollPreviewTail")
                            }
                        }
                        .onChange(of: model.stitchedHeightPixels) { _, _ in
                            proxy.scrollTo("scrollPreviewTail", anchor: .bottom)
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("等待画面…")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 224)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )

            // Crisp 1-line guidance
            HStack(spacing: 5) {
                Image(systemName: model.hitHeightLimit ? "exclamationmark.triangle.fill" : "arrow.down.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        model.hitHeightLimit
                            ? Color(red: 1.0, green: 0.62, blue: 0.04)
                            : Color(red: 0.40, green: 0.62, blue: 1.0)
                    )
                Text(model.hitHeightLimit ? "已达高度上限，请点击完成" : "缓慢向下滚动页面")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }

            // Finish & Cancel Action Row
            HStack(spacing: 6) {
                Button(action: onFinish) {
                    HStack(spacing: 4) {
                        if model.isFinalizing {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text(model.isFinalizing ? "拼接中…" : "完成")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(red: 0.200, green: 0.439, blue: 1.0))
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.isFinalizing || model.stitchedHeightPixels == 0)
                .opacity((model.isFinalizing || model.stitchedHeightPixels == 0) ? 0.50 : 1.0)
                .help("完成拼接 (Enter)")

                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 52, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                }
                .buttonStyle(.plain)
                .disabled(model.isFinalizing)
                .help("取消滚动截图 (Esc)")
            }
        }
        .padding(12)
        .frame(width: 224)
        .background(
            ZStack {
                ScrollHUDGlassBackground()
                Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.28)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Thread-Safe SCStream Output Delegate for Scroll Stitching

private final class ScrollStreamProxy: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onSample: @Sendable (CMSampleBuffer) -> Void
    private let onError: @Sendable (Error) -> Void

    init(
        onSample: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        self.onSample = onSample
        self.onError = onError
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard outputType == .screen else { return }
        onSample(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(error)
    }
}

/// Queue-isolated frame processor converting `CMSampleBuffer` frames into `CGImage` and
/// feeding `ScrollStitcher` off the MainActor.
private final class ScrollFrameProcessor: @unchecked Sendable {
    let queue = DispatchQueue(label: "uno.zywcly.snapcast.scroll-capture", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stitcher: ScrollStitcher
    private var isStopped: Bool = false
    private var lastFrameCount: Int = 0
    private var onProgress: (@Sendable (Int, Int, CGImage?, Bool) -> Void)?

    init(
        maxHeightPixels: Int = 24_000,
        onProgress: @escaping @Sendable (Int, Int, CGImage?, Bool) -> Void
    ) {
        self.stitcher = ScrollStitcher(maxHeightPixels: maxHeightPixels)
        self.onProgress = onProgress
    }

    func process(sampleBuffer: CMSampleBuffer) {
        guard !isStopped,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              isCompleteFrame(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            return
        }

        let extent = CGRect(
            x: 0,
            y: 0,
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        guard extent.width >= 4, extent.height >= 4 else { return }

        let ciImage = CIImage(cvImageBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }

        let step = stitcher.appendFrame(cgImage)
        let shouldPublish = (lastFrameCount == 0) || !step.isDuplicate || step.hitHeightLimit
        if shouldPublish {
            lastFrameCount += 1
            let preview = stitcher.currentPreviewImage(maxWidth: 204)
            onProgress?(cgImage.width, step.totalHeightPixels, preview, step.hitHeightLimit)
        }
    }

    func finalizeOnQueue() -> CGImage? {
        queue.sync {
            isStopped = true
            onProgress = nil
            return stitcher.finalize()
        }
    }

    func cancelOnQueue() {
        queue.sync {
            isStopped = true
            onProgress = nil
            stitcher.reset()
        }
    }

    private func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let first = attachments.first,
              let rawStatus = first[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else {
            return false
        }
        return status == .complete
    }
}

// MARK: - ScrollCaptureCoordinator

/// Orchestrates zero-permission manual-scroll long screenshots using `SCStream` (~7fps)
/// feeding `SnapCastCore.ScrollStitcher`, with a click-through `#3370FF` capture border
/// and a dark-aqua live-preview floating HUD — both strictly excluded from `SCContentFilter`.
@MainActor
public final class ScrollCaptureCoordinator {
    private let onCompleted: @MainActor (CGImage) -> Void
    private let onCancelled: @MainActor () -> Void
    private let onFeedback: @MainActor (String) -> Void

    private var borderPanel: ScrollCaptureBorderPanel?
    private var hudPanel: ScrollCaptureHUDPanel?
    private var hudModel: ScrollCaptureHUDModel?
    private var stream: SCStream?
    private var proxy: ScrollStreamProxy?
    private var processor: ScrollFrameProcessor?
    private var startTask: Task<Void, Never>?
    private var isFinishing: Bool = false
    private var isActive: Bool = false

    public init(
        onCompleted: @escaping @MainActor (CGImage) -> Void,
        onCancelled: @escaping @MainActor () -> Void,
        onFeedback: @escaping @MainActor (String) -> Void
    ) {
        self.onCompleted = onCompleted
        self.onCancelled = onCancelled
        self.onFeedback = onFeedback
    }

    /// Starts live manual-scroll stitching over `captureRectGlobal` (AppKit global points) on `screen`.
    public func start(captureRectGlobal: CGRect, screen: NSScreen) {
        teardownSync()
        isActive = true
        isFinishing = false

        let sourceRect = ScreenCaptureFilterHelper.scSourceRect(
            fromAppKitGlobalRect: captureRectGlobal,
            screenFrame: screen.frame
        )
        guard sourceRect.width >= 16, sourceRect.height >= 16 else {
            isActive = false
            onFeedback("滚动截图区域过小")
            onCancelled()
            return
        }

        // 1. Present BOTH border frame and side HUD BEFORE constructing SCContentFilter
        // so both panels' windowNumbers exist in WindowServer and are excluded from capture!
        let border = ScrollCaptureBorderPanel(captureRectGlobal: captureRectGlobal, screen: screen)
        let model = ScrollCaptureHUDModel()
        let hud = makeHUDPanel(model: model, anchorGlobalRect: captureRectGlobal, screen: screen)

        border.orderFrontRegardless()
        hud.orderFrontRegardless()
        self.borderPanel = border
        self.hudPanel = hud
        self.hudModel = model

        var excludedWindowIDs = Set<CGWindowID>()
        if border.windowNumber > 0 {
            excludedWindowIDs.insert(CGWindowID(border.windowNumber))
        }
        if hud.windowNumber > 0 {
            excludedWindowIDs.insert(CGWindowID(hud.windowNumber))
        }

        let displayID = ScreenCaptureFilterHelper.displayID(for: screen)
        let backingScale = max(screen.backingScaleFactor, 1.0)
        let captureDims = CoordinateMapper.evenDimensions(for: sourceRect.size, scale: backingScale)

        let frameProcessor = ScrollFrameProcessor(maxHeightPixels: 24_000) { [weak self] widthPx, heightPx, previewCG, hitLimit in
            Task { @MainActor [weak self] in
                guard let self, self.isActive, !self.isFinishing, let model = self.hudModel else { return }
                model.stitchedWidthPixels = widthPx
                model.stitchedHeightPixels = heightPx
                model.hitHeightLimit = hitLimit
                if let previewCG {
                    model.previewImage = NSImage(
                        cgImage: previewCG,
                        size: CGSize(width: previewCG.width, height: previewCG.height)
                    )
                }
            }
        }
        self.processor = frameProcessor

        startTask = Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }
            do {
                let (_, filter) = try await ScreenCaptureFilterHelper.makeContentFilter(
                    displayID: displayID,
                    excludingWindowIDs: excludedWindowIDs
                )
                guard !Task.isCancelled, self.isActive else { return }

                let config = SCStreamConfiguration()
                config.sourceRect = sourceRect
                config.width = captureDims.width
                config.height = captureDims.height
                config.scalesToFit = true
                config.minimumFrameInterval = CMTime(value: 1, timescale: 7) // ~7fps responsive stitching
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 4
                config.showsCursor = false
                config.capturesAudio = false

                let streamProxy = ScrollStreamProxy(
                    onSample: { sampleBuffer in
                        frameProcessor.process(sampleBuffer: sampleBuffer)
                    },
                    onError: { [weak self] error in
                        Task { @MainActor [weak self] in
                            guard let self, self.isActive, !self.isFinishing else { return }
                            self.onFeedback("滚动截图中断：\(error.localizedDescription)")
                            self.cancel()
                        }
                    }
                )

                let captureStream = SCStream(filter: filter, configuration: config, delegate: streamProxy)
                try captureStream.addStreamOutput(streamProxy, type: .screen, sampleHandlerQueue: frameProcessor.queue)

                self.proxy = streamProxy
                self.stream = captureStream

                try await captureStream.startCapture()
                if Task.isCancelled || !self.isActive {
                    try? await captureStream.stopCapture()
                }
            } catch {
                guard !Task.isCancelled, self.isActive else { return }
                self.teardownSync()
                self.onFeedback("无法启动滚动截图：\(error.localizedDescription)")
                self.onCancelled()
            }
        }
    }

    /// Stops live capture, stitches all frames into a single Retina `CGImage`, and delivers it to `onCompleted`.
    public func finish() {
        guard isActive, !isFinishing else { return }
        isFinishing = true
        hudModel?.isFinalizing = true
        startTask?.cancel()
        startTask = nil

        let activeStream = stream
        let activeProcessor = processor
        self.stream = nil
        self.proxy = nil
        self.processor = nil

        Task { @MainActor [weak self] in
            if let activeStream {
                try? await activeStream.stopCapture()
            }
            let stitched: CGImage? = await Task.detached(priority: .userInitiated) {
                activeProcessor?.finalizeOnQueue()
            }.value

            guard let self else { return }
            self.closePanels()
            self.isActive = false
            self.isFinishing = false

            if let stitched {
                self.onCompleted(stitched)
            } else {
                self.onFeedback("未捕获到可拼接的滚动画面")
                self.onCancelled()
            }
        }
    }

    /// Immediately stops capture, discards buffered frames, closes overlays, and invokes `onCancelled`.
    public func cancel() {
        guard isActive else { return }
        let activeStream = stream
        teardownSync()

        if let activeStream {
            Task.detached(priority: .utility) {
                try? await activeStream.stopCapture()
            }
        }
        onCancelled()
    }

    // MARK: - Private Helpers

    private func teardownSync() {
        startTask?.cancel()
        startTask = nil
        isActive = false
        isFinishing = false

        let activeProcessor = processor
        processor = nil
        stream = nil
        proxy = nil
        activeProcessor?.cancelOnQueue()
        closePanels()
    }

    private func closePanels() {
        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil

        hudPanel?.orderOut(nil)
        hudPanel?.close()
        hudPanel = nil
        hudModel = nil
    }

    private func makeHUDPanel(
        model: ScrollCaptureHUDModel,
        anchorGlobalRect: CGRect,
        screen: NSScreen
    ) -> ScrollCaptureHUDPanel {
        let rootView = ScrollCaptureHUDView(
            model: model,
            onFinish: { [weak self] in self?.finish() },
            onCancel: { [weak self] in self?.cancel() }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layoutSubtreeIfNeeded()
        let size = CGSize(width: 224, height: max(336, ceil(hosting.fittingSize.height)))

        let frame = computeHUDFrame(size: size, anchorGlobalRect: anchorGlobalRect, screen: screen)
        let panel = ScrollCaptureHUDPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hosting
        panel.onFinishShortcut = { [weak self] in self?.finish() }
        panel.onCancelShortcut = { [weak self] in self?.cancel() }
        return panel
    }

    private func computeHUDFrame(size: CGSize, anchorGlobalRect: CGRect, screen: NSScreen) -> CGRect {
        let visible = screen.visibleFrame
        let margin: CGFloat = 12
        let gap: CGFloat = 12

        let alignedTopY = min(
            max(anchorGlobalRect.maxY - size.height, visible.minY + margin),
            visible.maxY - size.height - margin
        )

        // 1. Right of scroll region
        if anchorGlobalRect.maxX + gap + size.width <= visible.maxX - margin {
            return CGRect(x: (anchorGlobalRect.maxX + gap).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }
        // 2. Left of scroll region
        if anchorGlobalRect.minX - gap - size.width >= visible.minX + margin {
            return CGRect(x: (anchorGlobalRect.minX - gap - size.width).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }
        // 3. Top-right inside visible frame (excluded from SCStream so it won't contaminate frames!)
        return CGRect(
            x: (visible.maxX - size.width - margin).rounded(),
            y: (visible.maxY - size.height - margin).rounded(),
            width: size.width,
            height: size.height
        )
    }
}
