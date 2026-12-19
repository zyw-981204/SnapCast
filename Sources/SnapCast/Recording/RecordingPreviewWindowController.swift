import AVFoundation
import AVKit
import AppKit
import SnapCastCore
import SwiftUI
import UniformTypeIdentifiers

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
            onShowToast?("已复制文件到剪贴板，可直接粘贴到飞书 / 微信 / 访达", .success)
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
            // Media Preview Area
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

            // Metadata & Actions Bar
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    Text(result.format == .mp4 ? "MP4 视频" : "GIF 动图")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            result.format == .mp4
                                ? Color(red: 0.20, green: 0.50, blue: 0.96)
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
                        Label("一键复制文件", systemImage: "doc.on.doc.fill")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button(action: onRevealInFinder) {
                        Label("在访达中显示", systemImage: "folder")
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
