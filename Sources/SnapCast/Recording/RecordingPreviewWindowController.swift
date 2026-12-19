@preconcurrency import AVFoundation
import AVKit
import AppKit
import ImageIO
import SnapCastCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Dual File-Promise + File-URL Dragging Provider (Finder + Feishu/Electron Compatible)

private final class RecordingDragFilePromiseProvider: NSFilePromiseProvider {
    let sourceFileURL: URL

    init(fileURL: URL, fileType: String, delegate: any NSFilePromiseProviderDelegate) {
        self.sourceFileURL = fileURL
        super.init(fileType: fileType, delegate: delegate)
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if !types.contains(.fileURL) {
            types.append(.fileURL)
        }
        return types
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL {
            return (sourceFileURL as NSURL).pasteboardPropertyList(forType: type)
        }
        return super.pasteboardPropertyList(forType: type)
    }
}

// MARK: - Bottom-Right Quick-Overlay Card (260×170pt Frosted Glass)

@MainActor
private final class QuickOverlayCardModel: ObservableObject {
    @Published var thumbnail: NSImage?
    @Published var isHovering: Bool = false
    @Published var isDragging: Bool = false
    @Published var autoCopied: Bool

    init(autoCopied: Bool) {
        self.autoCopied = autoCopied
    }
}

@MainActor
private final class QuickOverlayDragHostView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    let fileURL: URL
    let format: RecordingFormat
    var thumbnailImage: NSImage?

    var onDragStateChanged: ((Bool) -> Void)?
    var onClickThumbnail: (() -> Void)?

    private var mouseDownPoint: CGPoint?
    private var didStartDrag: Bool = false
    private let filePromiseQueue = OperationQueue()

    init(frame: NSRect, fileURL: URL, format: RecordingFormat) {
        self.fileURL = fileURL
        self.format = format
        super.init(frame: frame)
        filePromiseQueue.name = "uno.zywcly.snapcast.drag-promise"
        filePromiseQueue.qualityOfService = .userInitiated
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }

        didStartDrag = true
        onDragStateChanged?(true)

        let utType = format == .mp4 ? UTType.mpeg4Movie.identifier : UTType.gif.identifier
        let provider = RecordingDragFilePromiseProvider(
            fileURL: fileURL,
            fileType: utType,
            delegate: self
        )
        let draggingItem = NSDraggingItem(pasteboardWriter: provider)
        let dragImage = thumbnailImage ?? NSWorkspace.shared.icon(forFile: fileURL.path)
        let dragSize = CGSize(width: 140, height: 88)
        let dragFrame = CGRect(
            x: current.x - dragSize.width / 2,
            y: current.y - dragSize.height / 2,
            width: dragSize.width,
            height: dragSize.height
        )
        draggingItem.setDraggingFrame(dragFrame, contents: dragImage)

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            didStartDrag = false
        }
        guard !didStartDrag else { return }
        onClickThumbnail?()
    }

    // MARK: - NSDraggingSource

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        onDragStateChanged?(false)
    }

    // MARK: - NSFilePromiseProviderDelegate

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        fileNameForType fileType: String
    ) -> String {
        fileURL.lastPathComponent
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        filePromiseQueue
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            let sourceCanonical = fileURL.resolvingSymlinksInPath().standardizedFileURL
            let destCanonical = url.resolvingSymlinksInPath().standardizedFileURL
            if sourceCanonical != destCanonical {
                let fm = FileManager.default
                if fm.fileExists(atPath: url.path) {
                    try fm.removeItem(at: url)
                }
                try fm.copyItem(at: fileURL, to: url)
            }
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}

@MainActor
public final class RecordingQuickOverlayController {
    private static var activeController: RecordingQuickOverlayController?

    private let result: RecordingResult
    private let model: QuickOverlayCardModel
    private let panel: NSPanel
    private weak var dragHost: QuickOverlayDragHostView?

    private let onExpandPreview: () -> Void
    private let onFileDeleted: ((URL) -> Void)?
    private let onShowToast: ((String, ToastStyle) -> Void)?

    private var autoDismissTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var isDismissed: Bool = false

    public init(
        result: RecordingResult,
        screen: NSScreen?,
        autoCopied: Bool,
        onExpandPreview: @escaping @MainActor () -> Void,
        onFileDeleted: ((URL) -> Void)? = nil,
        onShowToast: ((String, ToastStyle) -> Void)? = nil
    ) {
        self.result = result
        self.model = QuickOverlayCardModel(autoCopied: autoCopied)
        self.onExpandPreview = onExpandPreview
        self.onFileDeleted = onFileDeleted
        self.onShowToast = onShowToast

        // Card is 260×170pt inside a 284×194pt transparent panel for drop shadow room.
        let panelSize = CGSize(width: 284, height: 194)
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let frame = CGRect(
            x: visible.maxX - panelSize.width - 12,
            y: visible.minY + 12,
            width: panelSize.width,
            height: panelSize.height
        )

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        setupContentView(panelSize: panelSize)
    }

    public func present() {
        Self.activeController?.dismiss(animated: false)
        Self.activeController = self

        loadThumbnailAsync()

        let finalFrame = panel.frame
        var startFrame = finalFrame
        startFrame.origin.y -= 14
        panel.setFrame(startFrame, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(finalFrame, display: true)
        }

        scheduleAutoDismiss()
    }

    public func dismiss(animated: Bool = true) {
        guard !isDismissed else { return }
        isDismissed = true
        autoDismissTask?.cancel()
        autoDismissTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil

        if Self.activeController === self {
            Self.activeController = nil
        }

        if !animated {
            panel.orderOut(nil)
            return
        }

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in
            Task { @MainActor in
                panel.orderOut(nil)
            }
        })
    }

    private func setupContentView(panelSize: CGSize) {
        // Single hover source of truth covering the full 260×170pt card (excluding shadow margin)
        // so moving between thumbnail, close button, and bottom action buttons never flickers hover off.
        let rootContainer = FullCardHoverTrackerView(frame: CGRect(origin: .zero, size: panelSize))
        rootContainer.wantsLayer = true
        rootContainer.onHoverChanged = { [weak self] inside in
            self?.updateHover(inside)
        }

        let hosting = FirstMouseHostingView(
            rootView: QuickOverlayCardView(
                result: result,
                model: model,
                onCopy: { [weak self] in self?.copyFile() },
                onExpand: { [weak self] in self?.expandToFullPreview() },
                onReveal: { [weak self] in self?.revealInFinder() },
                onDelete: { [weak self] in self?.deleteFile() },
                onClose: { [weak self] in self?.dismiss(animated: true) }
            )
        )
        hosting.frame = rootContainer.bounds
        hosting.autoresizingMask = [.width, .height]
        rootContainer.addSubview(hosting)

        // Overlay a transparent drag/click receiver over the thumbnail zone (top 122pt of 260×170 card)
        // leaving the top-right close button (34pt) and bottom 48pt action strip unobstructed for clicks.
        let cardInset: CGFloat = 12
        let dragOverlay = QuickOverlayDragHostView(
            frame: CGRect(x: cardInset, y: cardInset + 48, width: 226, height: 122),
            fileURL: result.url,
            format: result.format
        )
        dragOverlay.onDragStateChanged = { [weak self] dragging in
            guard let self else { return }
            self.model.isDragging = dragging
            if dragging {
                self.autoDismissTask?.cancel()
            } else {
                self.scheduleAutoDismiss()
            }
        }
        dragOverlay.onClickThumbnail = { [weak self] in
            self?.expandToFullPreview()
        }
        self.dragHost = dragOverlay
        rootContainer.addSubview(dragOverlay)

        panel.contentView = rootContainer
    }

    private func updateHover(_ inside: Bool) {
        withAnimation(.easeOut(duration: 0.16)) {
            model.isHovering = inside
        }
        if inside {
            autoDismissTask?.cancel()
        } else if !model.isDragging {
            scheduleAutoDismiss()
        }
    }

    private func scheduleAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, !self.model.isHovering, !self.model.isDragging else { return }
            self.dismiss(animated: true)
        }
    }

    private func loadThumbnailAsync() {
        let url = result.url
        let format = result.format
        thumbnailTask = Task.detached(priority: .userInitiated) { [weak self] in
            let cgThumb = await RecordingThumbnailLoader.loadThumbnail(url: url, format: format, maxPixels: 520)
            guard !Task.isCancelled, let cgThumb else { return }
            let image = NSImage(
                cgImage: cgThumb,
                size: NSSize(width: cgThumb.width / 2, height: cgThumb.height / 2)
            )
            await MainActor.run { [weak self] in
                self?.model.thumbnail = image
                self?.dragHost?.thumbnailImage = image
            }
        }
    }

    private func copyFile() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.writeObjects([result.url as NSURL])
        if ok {
            model.autoCopied = true
            onShowToast?("已复制文件到剪贴板", .success)
        } else {
            onShowToast?("复制文件失败", .error)
        }
    }

    private func expandToFullPreview() {
        dismiss(animated: false)
        onExpandPreview()
    }

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([result.url])
        dismiss(animated: true)
    }

    private func deleteFile() {
        do {
            try FileManager.default.trashItem(at: result.url, resultingItemURL: nil)
        } catch {
            try? FileManager.default.removeItem(at: result.url)
        }
        onFileDeleted?(result.url)
        onShowToast?("已删除录制文件", .info)
        dismiss(animated: true)
    }
}

/// Shared helper to extract a clean first-frame CGImage thumbnail from MP4 or GIF recordings.
enum RecordingThumbnailLoader {
    static func loadThumbnail(
        url: URL,
        format: RecordingFormat,
        maxPixels: Int = 480
    ) async -> CGImage? {
        switch format {
        case .mp4:
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
            return try? await generator.image(at: .zero).image
        case .gif:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

@MainActor
private final class FullCardHoverTrackerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: 12, dy: 12),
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

private struct QuickOverlayCardView: View {
    let result: RecordingResult
    @ObservedObject var model: QuickOverlayCardModel
    let onCopy: () -> Void
    let onExpand: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)
    private static let dangerRed = Color(red: 0.96, green: 0.29, blue: 0.27)

    private var formattedDuration: String {
        let total = max(0, result.duration)
        let mins = Int(total) / 60
        let secs = total - Double(mins * 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: result.fileSize, countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.45)

                if let image = model.thumbnail {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 260, height: 122)
                        .clipped()
                } else {
                    Image(systemName: result.format == .mp4 ? "film" : "sparkles.rectangle.stack")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.white.opacity(0.45))
                }

                if model.isHovering {
                    Circle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: 34, height: 34)
                        .overlay(
                            Image(systemName: "play.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.white)
                                .offset(x: 1)
                        )
                        .transition(.opacity)
                }

                VStack {
                    HStack {
                        Text(result.format == .mp4 ? "MP4" : "GIF")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (result.format == .mp4 ? Self.accentBlue : Color.purple).opacity(0.9),
                                in: Capsule()
                            )

                        if model.autoCopied && !model.isHovering {
                            Text("已复制")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.58), in: Capsule())
                        }

                        Spacer()

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 20, height: 20)
                                .background(Color.black.opacity(0.58), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .opacity(model.isHovering ? 1 : 0.65)
                        .help("关闭")
                    }
                    .padding(7)
                    Spacer()
                }
            }
            .frame(width: 260, height: 122)
            .clipped()

            Divider()
                .background(Color.white.opacity(0.14))

            ZStack {
                if model.isHovering {
                    HStack(spacing: 6) {
                        QuickCardActionButton(
                            icon: "doc.on.doc",
                            label: "复制",
                            tint: Self.accentBlue,
                            action: onCopy
                        )
                        QuickCardActionButton(
                            icon: "arrow.up.left.and.arrow.down.right",
                            label: "展开",
                            tint: .white.opacity(0.88),
                            action: onExpand
                        )
                        QuickCardActionButton(
                            icon: "folder",
                            label: "访达",
                            tint: .white.opacity(0.88),
                            action: onReveal
                        )
                        QuickCardActionButton(
                            icon: "trash",
                            label: "删除",
                            tint: Self.dangerRed,
                            action: onDelete
                        )
                    }
                    .padding(.horizontal, 8)
                    .transition(.opacity)
                } else {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(formattedDuration) · \(formattedSize)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                            Text("拖拽画面可分享到飞书 / 访达")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.62))
                        }
                        Spacer()
                        Image(systemName: "hand.draw")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 11)
                    .transition(.opacity)
                }
            }
            .frame(width: 260, height: 47.5)
        }
        .frame(width: 260, height: 170)
        .background(
            RecordingVisualEffectBackground()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.36), radius: 14, x: 0, y: 6)
        .padding(12)
        .environment(\.colorScheme, .dark)
    }
}

private struct QuickCardActionButton: View {
    let icon: String
    let label: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Full Recording Preview Window Controller (Lossless Trim + <10MB + MP4→GIF Presets)

@MainActor
fileprivate final class RecordingPreviewViewModel: ObservableObject {
    let result: RecordingResult
    @Published var trimStartFraction: Double = 0.0
    @Published var trimEndFraction: Double = 1.0
    @Published var playbackFraction: Double = 0.0
    @Published var scrubbedGIFFrame: NSImage?
    @Published var isExporting: Bool = false
    @Published var exportBusyLabel: String = ""
    @Published var lastExportedURL: URL?

    fileprivate var gifFrames: [CGImage] = []

    var totalDuration: Double {
        max(0.2, result.duration)
    }

    var minimumSpanFraction: Double {
        min(0.95, max(0.02, 0.25 / totalDuration))
    }

    var isTrimmed: Bool {
        trimStartFraction > 0.005 || trimEndFraction < 0.995
    }

    var startSeconds: Double {
        trimStartFraction * totalDuration
    }

    var endSeconds: Double {
        trimEndFraction * totalDuration
    }

    var trimmedDuration: Double {
        max(0.2, endSeconds - startSeconds)
    }

    init(result: RecordingResult) {
        self.result = result
    }

    func resetTrim() {
        trimStartFraction = 0.0
        trimEndFraction = 1.0
        scrubbedGIFFrame = nil
    }

    func updateGIFFramePreview(for fraction: Double?) {
        guard let fraction, !gifFrames.isEmpty else {
            scrubbedGIFFrame = nil
            return
        }
        let clamped = max(0.0, min(1.0, fraction))
        let idx = min(gifFrames.count - 1, max(0, Int((clamped * Double(gifFrames.count - 1)).rounded())))
        let cg = gifFrames[idx]
        scrubbedGIFFrame = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

@MainActor
public final class RecordingPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static var activeControllers: Set<RecordingPreviewWindowController> = []

    private let result: RecordingResult
    private let viewModel: RecordingPreviewViewModel
    private let player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var timeObserverToken: Any?
    private var exportTask: Task<Void, Never>?
    private var gifLoadTask: Task<Void, Never>?

    private let onFileDeleted: ((URL) -> Void)?
    private let onShowToast: ((String, ToastStyle) -> Void)?
    private let onExportCreated: ((URL, String) -> Void)?

    public init(
        result: RecordingResult,
        onFileDeleted: ((URL) -> Void)? = nil,
        onShowToast: ((String, ToastStyle) -> Void)? = nil,
        onExportCreated: ((URL, String) -> Void)? = nil
    ) {
        self.result = result
        let vm = RecordingPreviewViewModel(result: result)
        self.viewModel = vm
        self.onFileDeleted = onFileDeleted
        self.onShowToast = onShowToast
        self.onExportCreated = onExportCreated

        if result.format == .mp4 {
            let avPlayer = AVPlayer(url: result.url)
            avPlayer.actionAtItemEnd = .none
            self.player = avPlayer
        } else {
            self.player = nil
        }

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 760, height: 590),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "录制预览与导出 · \(result.url.lastPathComponent)"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 620, height: 460)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self

        let rootView = RecordingPreviewView(
            viewModel: vm,
            player: player,
            onScrubFraction: { [weak self] fraction, isDragging in
                self?.handleTimelineScrub(fraction: fraction, isDragging: isDragging)
            },
            onTrimAndSave: { [weak self] in self?.performTrimAndSave() },
            onCompressUnder10MB: { [weak self] in self?.performCompressUnder10MB() },
            onConvertToGIF: { [weak self] in self?.performConvertToGIF() },
            onCopyFile: { [weak self] in self?.copyFileToPasteboard(self?.result.url) },
            onCopyPath: { [weak self] in self?.copyPathToPasteboard() },
            onRevealInFinder: { [weak self] in self?.revealInFinder(self?.result.url) },
            onRevealLastExport: { [weak self] in self?.revealInFinder(self?.viewModel.lastExportedURL) },
            onDelete: { [weak self] in self?.deleteRecording() }
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.center()

        setupPlaybackObservers()
        if result.format == .gif {
            loadGIFFramesForScrubbing()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Opens any saved MP4 or GIF recording URL (e.g. from Quick History) in the full trim/export preview window.
    public static func openRecordingFile(
        url: URL,
        onFileDeleted: ((URL) -> Void)? = nil,
        onShowToast: ((String, ToastStyle) -> Void)? = nil,
        onExportCreated: ((URL, String) -> Void)? = nil
    ) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            onShowToast?("录制文件已不存在：\(url.lastPathComponent)", .warning)
            return
        }
        let format: RecordingFormat = url.pathExtension.lowercased() == "gif" ? .gif : .mp4
        Task { @MainActor in
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            var duration: TimeInterval = 1.0
            var pixelSize = CGSize(width: 1280, height: 720)

            if format == .mp4 {
                let asset = AVURLAsset(url: url)
                if let d = try? await asset.load(.duration) {
                    let secs = CMTimeGetSeconds(d)
                    if secs.isFinite && secs > 0 { duration = secs }
                }
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let nat = try? await track.load(.naturalSize) {
                    pixelSize = CGSize(width: abs(nat.width), height: abs(nat.height))
                }
            } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let count = CGImageSourceGetCount(source)
                duration = max(0.3, Double(count) / 12.0)
                if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
                   let h = props[kCGImagePropertyPixelHeight] as? CGFloat {
                    pixelSize = CGSize(width: w, height: h)
                }
            }

            let loaded = RecordingResult(
                url: url,
                format: format,
                duration: duration,
                pixelSize: pixelSize,
                fileSize: fileSize
            )
            let controller = RecordingPreviewWindowController(
                result: loaded,
                onFileDeleted: onFileDeleted,
                onShowToast: onShowToast,
                onExportCreated: onExportCreated
            )
            controller.present()
        }
    }

    public func present() {
        Self.activeControllers.insert(self)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        exportTask?.cancel()
        exportTask = nil
        gifLoadTask?.cancel()
        gifLoadTask = nil
        player?.pause()
        if let token = timeObserverToken, let player {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        Self.activeControllers.remove(self)
    }

    // MARK: - Playback & Scrub Observers

    private func setupPlaybackObservers() {
        guard let player else { return }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                let start = CMTime(seconds: self.viewModel.startSeconds, preferredTimescale: 600)
                await player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
        }

        let interval = CMTime(seconds: 0.06, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let currentSec = CMTimeGetSeconds(time)
                guard currentSec.isFinite else { return }
                let total = self.viewModel.totalDuration
                self.viewModel.playbackFraction = max(0, min(1, currentSec / total))

                // Loop smoothly inside active trim window while playing
                if self.viewModel.isTrimmed,
                   let p = self.player,
                   p.rate > 0,
                   currentSec >= self.viewModel.endSeconds - 0.03 {
                    let loopStart = CMTime(seconds: self.viewModel.startSeconds, preferredTimescale: 600)
                    p.seek(to: loopStart, toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        }

        player.play()
    }

    private func loadGIFFramesForScrubbing() {
        let url = result.url
        gifLoadTask = Task.detached(priority: .utility) { [weak self] in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let count = CGImageSourceGetCount(source)
            guard count > 0 else { return }
            // Cap decoded preview cache to 90 evenly spaced frames to stay lean in RAM.
            let step = max(1, count / 90)
            var frames: [CGImage] = []
            frames.reserveCapacity(min(count, 90))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 960,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            for idx in stride(from: 0, to: count, by: step) {
                if Task.isCancelled { return }
                if let img = CGImageSourceCreateThumbnailAtIndex(source, idx, options as CFDictionary) {
                    frames.append(img)
                }
            }
            let captured = frames
            await MainActor.run { [weak self] in
                self?.viewModel.gifFrames = captured
            }
        }
    }

    private func handleTimelineScrub(fraction: Double, isDragging: Bool) {
        if let player {
            let targetSec = max(0, min(viewModel.totalDuration, fraction * viewModel.totalDuration))
            let targetTime = CMTime(seconds: targetSec, preferredTimescale: 600)
            if isDragging {
                player.pause()
                player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
                viewModel.playbackFraction = fraction
            } else {
                let startTime = CMTime(seconds: viewModel.startSeconds, preferredTimescale: 600)
                player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero)
                player.play()
            }
        } else {
            viewModel.updateGIFFramePreview(for: isDragging ? fraction : nil)
        }
    }

    // MARK: - Trim & Export Presets

    private func makeSiblingExportURL(suffix: String, ext: String) -> URL {
        let dir = result.url.deletingLastPathComponent()
        let stem = result.url.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(stem)_\(suffix).\(ext)")
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_\(suffix)-\(index).\(ext)")
            index += 1
        }
        return candidate
    }

    private func performTrimAndSave() {
        guard !viewModel.isExporting else { return }

        if !viewModel.isTrimmed {
            saveAsCopy()
            return
        }

        let sourceURL = result.url
        let format = result.format
        let startSec = viewModel.startSeconds
        let endSec = viewModel.endSeconds
        let startFrac = viewModel.trimStartFraction
        let endFrac = viewModel.trimEndFraction
        let outURL = makeSiblingExportURL(suffix: "trim", ext: format == .mp4 ? "mp4" : "gif")

        viewModel.isExporting = true
        viewModel.exportBusyLabel = format == .mp4 ? "无损裁剪中..." : "裁剪 GIF 中..."

        exportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.viewModel.isExporting = false
                self.viewModel.exportBusyLabel = ""
            }
            do {
                let finalURL: URL
                if format == .mp4 {
                    finalURL = try await RecordingExporter.trimMP4Lossless(
                        sourceURL: sourceURL,
                        startTime: startSec,
                        endTime: endSec,
                        outputURL: outURL
                    )
                } else {
                    finalURL = try await RecordingExporter.trimGIF(
                        sourceURL: sourceURL,
                        startFraction: startFrac,
                        endFraction: endFrac,
                        outputURL: outURL
                    )
                }
                self.finishExportPreset(url: finalURL, label: "已裁剪保存并复制")
            } catch {
                self.onShowToast?("裁剪失败：\(error.localizedDescription)", .error)
            }
        }
    }

    private func performCompressUnder10MB() {
        guard !viewModel.isExporting, result.format == .mp4 else { return }

        let sourceURL = result.url
        let startTime: Double? = viewModel.isTrimmed ? viewModel.startSeconds : nil
        let endTime: Double? = viewModel.isTrimmed ? viewModel.endSeconds : nil
        let outURL = makeSiblingExportURL(suffix: "compact", ext: "mp4")

        viewModel.isExporting = true
        viewModel.exportBusyLabel = "压缩 <10MB 中..."

        exportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.viewModel.isExporting = false
                self.viewModel.exportBusyLabel = ""
            }
            do {
                let finalURL = try await RecordingExporter.exportCompressedMP4(
                    sourceURL: sourceURL,
                    startTime: startTime,
                    endTime: endTime,
                    targetMaxMB: 9.5,
                    outputURL: outURL
                )
                let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let sizeStr = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
                self.finishExportPreset(url: finalURL, label: "已压缩至 \(sizeStr) 并复制")
            } catch {
                self.onShowToast?("压缩失败：\(error.localizedDescription)", .error)
            }
        }
    }

    private func performConvertToGIF() {
        guard !viewModel.isExporting, result.format == .mp4 else { return }

        let sourceURL = result.url
        let startTime: Double? = viewModel.isTrimmed ? viewModel.startSeconds : nil
        let endTime: Double? = viewModel.isTrimmed ? viewModel.endSeconds : nil
        let outURL = makeSiblingExportURL(suffix: "gif", ext: "gif")

        viewModel.isExporting = true
        viewModel.exportBusyLabel = "转换高清 GIF 中..."

        exportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.viewModel.isExporting = false
                self.viewModel.exportBusyLabel = ""
            }
            do {
                let finalURL = try await RecordingExporter.convertMP4ToGIF(
                    sourceURL: sourceURL,
                    startTime: startTime,
                    endTime: endTime,
                    fps: 12,
                    maxWidth: 800,
                    outputURL: outURL
                )
                let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let sizeStr = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
                self.finishExportPreset(url: finalURL, label: "已转 GIF（\(sizeStr)）并复制")
            } catch {
                self.onShowToast?("转 GIF 失败：\(error.localizedDescription)", .error)
            }
        }
    }

    private func finishExportPreset(url: URL, label: String) {
        viewModel.lastExportedURL = url
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        _ = pasteboard.writeObjects([url as NSURL])
        let msg = "\(label)：\(url.lastPathComponent)"
        onExportCreated?(url, msg)
        onShowToast?(msg, .success)
    }

    // MARK: - Basic File Actions

    private func copyFileToPasteboard(_ url: URL?) {
        guard let url else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.writeObjects([url as NSURL])
        if ok {
            onShowToast?("已复制文件到剪贴板，可直接粘贴到飞书 / 访达", .success)
        } else {
            onShowToast?("复制文件失败", .error)
        }
    }

    private func copyPathToPasteboard() {
        let target = viewModel.lastExportedURL ?? result.url
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(target.path, forType: .string)
        onShowToast?("已复制路径：\(target.lastPathComponent)", .success)
    }

    private func revealInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func saveAsCopy() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = result.url.lastPathComponent
        panel.allowedContentTypes = result.format == .mp4 ? [.mpeg4Movie] : [.gif]
        panel.canCreateDirectories = true

        guard let targetWindow = window else { return }
        panel.beginSheetModal(for: targetWindow) { [weak self] response in
            guard let self, response == .OK, let destination = panel.url else { return }
            let sourceCanonical = self.result.url.resolvingSymlinksInPath().standardizedFileURL
            let destCanonical = destination.resolvingSymlinksInPath().standardizedFileURL
            if destCanonical == sourceCanonical {
                self.onShowToast?("目标路径与原录制文件相同，已保留原文件", .info)
                return
            }

            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: destination.path) {
                    let tempCopy = destination
                        .deletingLastPathComponent()
                        .appendingPathComponent(".snapcast-save-\(UUID().uuidString)-\(destination.lastPathComponent)")
                    try fm.copyItem(at: self.result.url, to: tempCopy)
                    do {
                        _ = try fm.replaceItemAt(destination, withItemAt: tempCopy)
                    } catch {
                        try? fm.removeItem(at: tempCopy)
                        throw error
                    }
                } else {
                    try fm.copyItem(at: self.result.url, to: destination)
                }
                self.viewModel.lastExportedURL = destination
                self.onExportCreated?(destination, "已另存为 \(destination.lastPathComponent)")
                self.onShowToast?("已另存为 \(destination.lastPathComponent)", .success)
            } catch {
                self.onShowToast?("另存为失败：\(error.localizedDescription)", .error)
            }
        }
    }

    private func deleteRecording() {
        player?.pause()
        do {
            try FileManager.default.trashItem(at: result.url, resultingItemURL: nil)
        } catch {
            try? FileManager.default.removeItem(at: result.url)
        }
        onFileDeleted?(result.url)
        onShowToast?("已删除录制文件", .info)
        close()
    }
}

// MARK: - SwiftUI Preview Content + Dual-Handle Trim Bar + Export Presets

private struct RecordingPreviewView: View {
    @ObservedObject var viewModel: RecordingPreviewViewModel
    let player: AVPlayer?
    let onScrubFraction: (Double, Bool) -> Void
    let onTrimAndSave: () -> Void
    let onCompressUnder10MB: () -> Void
    let onConvertToGIF: () -> Void
    let onCopyFile: () -> Void
    let onCopyPath: () -> Void
    let onRevealInFinder: () -> Void
    let onRevealLastExport: () -> Void
    let onDelete: () -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)
    private static let dangerRed = Color(red: 0.96, green: 0.29, blue: 0.27)

    private var formattedDuration: String {
        Self.formatTime(viewModel.result.duration)
    }

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: viewModel.result.fileSize, countStyle: .file)
    }

    private var formattedResolution: String {
        "\(Int(viewModel.result.pixelSize.width)) × \(Int(viewModel.result.pixelSize.height))"
    }

    static func formatTime(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let mins = Int(total) / 60
        let secs = total - Double(mins * 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Media Preview Area
            ZStack {
                Color.black
                if viewModel.result.format == .mp4, let player {
                    AVPlayerRepresentableView(player: player)
                } else if let scrubbed = viewModel.scrubbedGIFFrame {
                    Image(nsImage: scrubbed)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                } else {
                    AnimatedGifRepresentableView(url: viewModel.result.url)
                        .padding(8)
                }

                if viewModel.isExporting {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text(viewModel.exportBusyLabel)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RecordingVisualEffectBackground()
                            .clipShape(Capsule(style: .continuous))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    )
                    .environment(\.colorScheme, .dark)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Trim Timeline + Dark-Aqua 1-Click Presets + Actions Footer
            VStack(spacing: 11) {
                // Row 1: Metadata
                HStack(spacing: 12) {
                    Text(viewModel.result.format == .mp4 ? "MP4 视频" : "GIF 动图")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            viewModel.result.format == .mp4
                                ? Self.accentBlue
                                : Color(red: 0.56, green: 0.34, blue: 0.92),
                            in: Capsule()
                        )

                    MetadataChip(icon: "clock", text: formattedDuration)
                    MetadataChip(icon: "aspectratio", text: formattedResolution)
                    MetadataChip(icon: "doc", text: formattedSize)

                    Spacer()

                    if let exportedURL = viewModel.lastExportedURL {
                        Button(action: onRevealLastExport) {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color(red: 0.20, green: 0.78, blue: 0.35))
                                Text("查看导出：\(exportedURL.lastPathComponent)")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(viewModel.result.url.lastPathComponent)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                // Row 2: Dual-Handle Timeline Trim Bar
                RecordingTrimTimelineBar(
                    viewModel: viewModel,
                    onScrub: onScrubFraction
                )

                // Row 3: Compact Dark-Aqua 1-Click Export Presets Bar
                HStack(spacing: 8) {
                    PresetExportPillButton(
                        icon: "scissors",
                        title: viewModel.isTrimmed ? "裁剪并保存" : "裁剪 / 另存",
                        accent: Self.accentBlue,
                        isPrimary: viewModel.isTrimmed,
                        isDisabled: viewModel.isExporting,
                        action: onTrimAndSave
                    )

                    if viewModel.result.format == .mp4 {
                        PresetExportPillButton(
                            icon: "arrow.down.right.and.arrow.up.left",
                            title: "压缩 <10MB",
                            accent: Color(red: 0.20, green: 0.78, blue: 0.35),
                            isPrimary: false,
                            isDisabled: viewModel.isExporting,
                            action: onCompressUnder10MB
                        )

                        PresetExportPillButton(
                            icon: "sparkles.rectangle.stack",
                            title: "转高清 GIF",
                            accent: Color(red: 0.64, green: 0.42, blue: 0.96),
                            isPrimary: false,
                            isDisabled: viewModel.isExporting,
                            action: onConvertToGIF
                        )
                    }

                    Spacer()

                    if viewModel.isTrimmed {
                        Button("重置区间") {
                            viewModel.resetTrim()
                            onScrubFraction(0.0, false)
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RecordingVisualEffectBackground()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .environment(\.colorScheme, .dark)

                // Row 4: Standard Quick Actions
                HStack(spacing: 8) {
                    Button(action: onCopyFile) {
                        Label("一键复制文件", systemImage: "doc.on.doc.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.accentBlue)
                    .controlSize(.regular)

                    Button(action: onCopyPath) {
                        Label("复制路径", systemImage: "link")
                    }
                    .controlSize(.regular)

                    Button(action: onRevealInFinder) {
                        Label("访达显示", systemImage: "folder")
                    }
                    .controlSize(.regular)

                    Spacer()

                    Button(role: .destructive, action: onDelete) {
                        Label("删除", systemImage: "trash")
                    }
                    .controlSize(.regular)
                    .disabled(viewModel.isExporting)
                }
            }
            .padding(14)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

private struct RecordingTrimTimelineBar: View {
    @ObservedObject var viewModel: RecordingPreviewViewModel
    let onScrub: (Double, Bool) -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)
    private let handleWidth: CGFloat = 12

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Label("时间轴裁剪", systemImage: "timeline.selection")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(
                    "\(RecordingPreviewView.formatTime(viewModel.startSeconds)) — \(RecordingPreviewView.formatTime(viewModel.endSeconds))  (\(String(format: "%.1fs", viewModel.trimmedDuration)))"
                )
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(viewModel.isTrimmed ? Self.accentBlue : .secondary)
            }

            GeometryReader { geo in
                let totalW = max(1, geo.size.width)
                let usableW = max(1, totalW - handleWidth * 2)
                let startX = handleWidth + CGFloat(viewModel.trimStartFraction) * usableW
                let endX = handleWidth + CGFloat(viewModel.trimEndFraction) * usableW
                let playX = handleWidth + CGFloat(viewModel.playbackFraction) * usableW

                ZStack(alignment: .leading) {
                    // Base timeline track with subtle ruler ticks
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay(
                            HStack(spacing: 0) {
                                ForEach(0..<28, id: \.self) { idx in
                                    Spacer(minLength: 0)
                                    Rectangle()
                                        .fill(Color.secondary.opacity(idx % 4 == 0 ? 0.30 : 0.14))
                                        .frame(width: 1, height: idx % 4 == 0 ? 14 : 8)
                                }
                                Spacer(minLength: 0)
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 0.5)
                        )

                    // Dimmed excluded regions outside [start, end]
                    if startX > 0 {
                        Rectangle()
                            .fill(Color.black.opacity(0.32))
                            .frame(width: max(0, startX), height: geo.size.height)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    if endX < totalW {
                        Rectangle()
                            .fill(Color.black.opacity(0.32))
                            .frame(width: max(0, totalW - endX), height: geo.size.height)
                            .offset(x: endX)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }

                    // Active kept region highlight + top/bottom rails
                    Rectangle()
                        .fill(Self.accentBlue.opacity(0.16))
                        .frame(width: max(2, endX - startX), height: geo.size.height)
                        .overlay(
                            VStack {
                                Rectangle().fill(Self.accentBlue).frame(height: 2)
                                Spacer()
                                Rectangle().fill(Self.accentBlue).frame(height: 2)
                            }
                        )
                        .offset(x: startX)

                    // Playback indicator hairline
                    Rectangle()
                        .fill(Color.white.opacity(0.88))
                        .frame(width: 1.5, height: geo.size.height - 4)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .offset(x: max(handleWidth, min(totalW - handleWidth, playX)))

                    // Left Trim Handle
                    TrimHandleGrip(isLeading: true)
                        .frame(width: handleWidth, height: geo.size.height)
                        .offset(x: startX - handleWidth)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                                .onChanged { value in
                                    let rawFrac = Double((value.location.x - handleWidth * 0.5) / usableW)
                                    let maxAllowed = viewModel.trimEndFraction - viewModel.minimumSpanFraction
                                    let clamped = max(0.0, min(maxAllowed, rawFrac))
                                    viewModel.trimStartFraction = clamped
                                    onScrub(clamped, true)
                                }
                                .onEnded { _ in
                                    onScrub(viewModel.trimStartFraction, false)
                                }
                        )

                    // Right Trim Handle
                    TrimHandleGrip(isLeading: false)
                        .frame(width: handleWidth, height: geo.size.height)
                        .offset(x: endX)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTimeline"))
                                .onChanged { value in
                                    let rawFrac = Double((value.location.x - handleWidth * 1.5) / usableW)
                                    let minAllowed = viewModel.trimStartFraction + viewModel.minimumSpanFraction
                                    let clamped = max(minAllowed, min(1.0, rawFrac))
                                    viewModel.trimEndFraction = clamped
                                    onScrub(clamped, true)
                                }
                                .onEnded { _ in
                                    onScrub(viewModel.trimEndFraction, false)
                                }
                        )
                }
                .coordinateSpace(name: "trimTimeline")
                .allowsHitTesting(!viewModel.isExporting)
            }
            .frame(height: 30)
        }
    }
}

private struct TrimHandleGrip: View {
    let isLeading: Bool
    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)

    var body: some View {
        ZStack {
            UnevenRoundedRectangle(
                topLeadingRadius: isLeading ? 5 : 1,
                bottomLeadingRadius: isLeading ? 5 : 1,
                bottomTrailingRadius: isLeading ? 1 : 5,
                topTrailingRadius: isLeading ? 1 : 5
            )
            .fill(Self.accentBlue)

            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.92))
                .frame(width: 2, height: 12)
        }
        .contentShape(Rectangle())
    }
}

private struct PresetExportPillButton: View {
    let icon: String
    let title: String
    let accent: Color
    let isPrimary: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isPrimary ? .white : accent)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(isDisabled ? 0.45 : 0.94))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                Capsule(style: .continuous)
                    .fill(isPrimary ? accent : Color.white.opacity(0.10))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isPrimary ? accent.opacity(0.9) : Color.white.opacity(0.14),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

private struct MetadataChip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
        }
    }
}

private struct AVPlayerRepresentableView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

private struct AnimatedGifRepresentableView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyDown
        imageView.animates = true
        imageView.canDrawSubviewsIntoLayer = true
        imageView.image = NSImage(contentsOf: url)
        return imageView
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        nsView.animates = true
    }
}
