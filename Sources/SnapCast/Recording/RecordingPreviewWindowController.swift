import AVFoundation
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

    var onHoverChanged: ((Bool) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var onClickThumbnail: (() -> Void)?

    private var trackingAreaRef: NSTrackingArea?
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
        let rootContainer = NSView(frame: CGRect(origin: .zero, size: panelSize))
        rootContainer.wantsLayer = true

        let hosting = NSHostingView(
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

        // Overlay a transparent drag/hover receiver over the thumbnail zone (top 122pt of 260×170 card)
        // leaving the top-right close button and bottom 48pt action strip unobstructed for direct button clicks.
        let cardInset: CGFloat = 12
        let dragRect = CGRect(
            x: cardInset,
            y: cardInset + 48,
            width: 260,
            height: 122
        )
        let dragOverlay = QuickOverlayDragHostView(
            frame: dragRect,
            fileURL: result.url,
            format: result.format
        )
        dragOverlay.onHoverChanged = { [weak self] inside in
            self?.updateHover(inside)
        }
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

        // Full-card hover tracker underneath hosting so hovering the bottom action strip keeps hover active too.
        let fullCardTracker = FullCardHoverTrackerView(frame: rootContainer.bounds)
        fullCardTracker.autoresizingMask = [.width, .height]
        fullCardTracker.onHoverChanged = { [weak self] inside in
            self?.updateHover(inside)
        }
        rootContainer.addSubview(fullCardTracker, positioned: .below, relativeTo: hosting)

        // Place drag overlay over thumbnail excluding top-right close button (30×30pt corner).
        dragOverlay.frame = CGRect(x: cardInset, y: cardInset + 48, width: 226, height: 122)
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
            let cgThumb: CGImage?
            switch format {
            case .mp4:
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 520, height: 320)
                cgThumb = try? await generator.image(at: .zero).image
            case .gif:
                if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 520,
                        kCGImageSourceCreateThumbnailWithTransform: true
                    ]
                    cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                } else {
                    cgThumb = nil
                }
            }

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

@MainActor
private final class FullCardHoverTrackerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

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
            // Thumbnail Preview Area (122pt tall, directly draggable)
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

                // Subtle center play/expand glyph on hover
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

                // Top badges overlay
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

            // Bottom Strip (48pt): Info by default, crisp 4-action bar on hover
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
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Full Recording Preview Window Controller

@MainActor
public final class RecordingPreviewWindowController: NSWindowController, NSWindowDelegate {
    private static var activeControllers: Set<RecordingPreviewWindowController> = []

    private let result: RecordingResult
    private let player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private let onFileDeleted: ((URL) -> Void)?
    private let onShowToast: ((String, ToastStyle) -> Void)?

    public init(
        result: RecordingResult,
        onFileDeleted: ((URL) -> Void)? = nil,
        onShowToast: ((String, ToastStyle) -> Void)? = nil
    ) {
        self.result = result
        self.onFileDeleted = onFileDeleted
        self.onShowToast = onShowToast

        if result.format == .mp4 {
            let avPlayer = AVPlayer(url: result.url)
            avPlayer.actionAtItemEnd = .none
            self.player = avPlayer
        } else {
            self.player = nil
        }

        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "录制完成 · \(result.url.lastPathComponent)"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 560, height: 380)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        super.init(window: window)
        window.delegate = self

        let rootView = RecordingPreviewView(
            result: result,
            player: player,
            onCopyFile: { [weak self] in self?.copyFileToPasteboard() },
            onRevealInFinder: { [weak self] in self?.revealInFinder() },
            onSaveAs: { [weak self] in self?.saveAsCopy() },
            onDelete: { [weak self] in self?.deleteRecording() }
        )
        window.contentView = NSHostingView(rootView: rootView)
        window.center()

        if let player = self.player {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: player.currentItem,
                queue: .main
            ) { [weak player] _ in
                Task { @MainActor in
                    player?.seek(to: .zero)
                    player?.play()
                }
            }
            player.play()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func present() {
        Self.activeControllers.insert(self)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        player?.pause()
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        Self.activeControllers.remove(self)
    }

    private func copyFileToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.writeObjects([result.url as NSURL])
        if ok {
            onShowToast?("已复制文件到剪贴板，可直接粘贴到飞书 / 访达", .success)
        } else {
            onShowToast?("复制文件失败", .error)
        }
    }

    private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([result.url])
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

// MARK: - SwiftUI Preview Content

private struct RecordingPreviewView: View {
    let result: RecordingResult
    let player: AVPlayer?
    let onCopyFile: () -> Void
    let onRevealInFinder: () -> Void
    let onSaveAs: () -> Void
    let onDelete: () -> Void

    private static let accentBlue = Color(red: 0.20, green: 0.44, blue: 1.0)

    private var formattedDuration: String {
        let total = max(0, result.duration)
        let mins = Int(total) / 60
        let secs = total - Double(mins * 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }

    private var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: result.fileSize, countStyle: .file)
    }

    private var formattedResolution: String {
        "\(Int(result.pixelSize.width)) × \(Int(result.pixelSize.height))"
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if result.format == .mp4, let player {
                    AVPlayerRepresentableView(player: player)
                } else {
                    AnimatedGifRepresentableView(url: result.url)
                        .padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    Text(result.format == .mp4 ? "MP4 视频" : "GIF 动图")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            result.format == .mp4
                                ? Self.accentBlue
                                : Color(red: 0.56, green: 0.34, blue: 0.92),
                            in: Capsule()
                        )

                    MetadataChip(icon: "clock", text: formattedDuration)
                    MetadataChip(icon: "aspectratio", text: formattedResolution)
                    MetadataChip(icon: "doc", text: formattedSize)

                    Spacer()

                    Text(result.url.lastPathComponent)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 10) {
                    Button(action: onCopyFile) {
                        Label("复制文件", systemImage: "doc.on.doc.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.accentBlue)
                    .controlSize(.large)

                    Button(action: onRevealInFinder) {
                        Label("访达显示", systemImage: "folder")
                    }
                    .controlSize(.large)

                    Button(action: onSaveAs) {
                        Label("另存为...", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.large)

                    Spacer()

                    Button(role: .destructive, action: onDelete) {
                        Label("删除", systemImage: "trash")
                    }
                    .controlSize(.large)
                }
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
        }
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
                .font(.system(size: 12, weight: .medium, design: .monospaced))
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
