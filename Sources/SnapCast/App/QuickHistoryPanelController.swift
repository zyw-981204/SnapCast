import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SnapCastCore
import SwiftUI

/// Borderless dark-aqua floating panel for the Quick History Drawer (`Esc` closes cleanly).
@MainActor
private final class QuickHistoryFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc closes drawer cleanly
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private enum HistoryFilterKind: String, CaseIterable, Identifiable {
    case all = "全部"
    case screenshot = "截图"
    case recording = "录屏"

    var id: String { rawValue }
}

@MainActor
private final class QuickHistoryViewModel: ObservableObject {
    @Published var entries: [CaptureHistoryEntry] = []
    @Published var filter: HistoryFilterKind = .all
    @Published var searchQuery: String = ""
    @Published var thumbnails: [UUID: NSImage] = [:]
    @Published var isConfirmingClear: Bool = false

    private let store: CaptureHistoryStore
    private let onPinImage: @MainActor (CGImage) -> Void
    private let onOCRImage: @MainActor (CGImage) -> Void
    private let onReannotateImage: @MainActor (CGImage) -> Void
    private let onOpenRecording: @MainActor (URL) -> Void
    private let onFeedback: @MainActor (String) -> Void
    var onRequestClose: (@MainActor () -> Void)?

    private var refreshTask: Task<Void, Never>?
    private var thumbnailTasks: [UUID: Task<Void, Never>] = [:]

    init(
        store: CaptureHistoryStore,
        onPinImage: @escaping @MainActor (CGImage) -> Void,
        onOCRImage: @escaping @MainActor (CGImage) -> Void,
        onReannotateImage: @escaping @MainActor (CGImage) -> Void,
        onOpenRecording: @escaping @MainActor (URL) -> Void,
        onFeedback: @escaping @MainActor (String) -> Void
    ) {
        self.store = store
        self.onPinImage = onPinImage
        self.onOCRImage = onOCRImage
        self.onReannotateImage = onReannotateImage
        self.onOpenRecording = onOpenRecording
        self.onFeedback = onFeedback
    }

    var filteredEntries: [CaptureHistoryEntry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            switch filter {
            case .all:
                break
            case .screenshot:
                guard entry.kind == .screenshot else { return false }
            case .recording:
                guard entry.kind == .recording else { return false }
            }

            guard !query.isEmpty else { return true }
            let fileName = entry.fileURL.lastPathComponent.lowercased()
            let sizeText = "\(entry.pixelWidth)x\(entry.pixelHeight)"
            let kindLabel = entry.kind == .screenshot ? "截图 screenshot png" : "录屏 recording mp4 gif"
            return fileName.contains(query) || sizeText.contains(query) || kindLabel.contains(query)
        }
    }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let loaded = await self.store.loadEntries()
            guard !Task.isCancelled else { return }
            self.entries = loaded

            let validIDs = Set(loaded.map(\.id))
            for key in Array(self.thumbnails.keys) where !validIDs.contains(key) {
                self.thumbnails.removeValue(forKey: key)
            }
            for (key, task) in self.thumbnailTasks where !validIDs.contains(key) {
                task.cancel()
                self.thumbnailTasks.removeValue(forKey: key)
            }

            for entry in loaded {
                self.loadThumbnailIfNeeded(for: entry)
            }
        }
    }

    func closeDrawer() {
        isConfirmingClear = false
        onRequestClose?()
    }

    func copyPrimary(_ entry: CaptureHistoryEntry) {
        if entry.kind == .screenshot {
            guard let cgImage = loadFullCGImage(for: entry) else {
                onFeedback("源文件已不存在")
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let scale = max(NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)
            let logicalSize = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
            let nsImage = NSImage(cgImage: cgImage, size: logicalSize)
            var wrote = false
            if let pngData = AnnotationRenderer.pngData(from: cgImage) {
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
            onFeedback("已复制图片")
        } else {
            let url = entry.fileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                onFeedback("录屏文件已不存在")
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let ok = pasteboard.writeObjects([url as NSURL])
            onFeedback(ok ? "已复制录屏文件" : "复制文件失败")
        }
    }

    func copyPath(_ entry: CaptureHistoryEntry) {
        DevExportHelper.copyFilePath(entry.fileURL)
        onFeedback("已复制文件路径")
    }

    func pinOrPreview(_ entry: CaptureHistoryEntry) {
        if entry.kind == .screenshot {
            guard let cgImage = loadFullCGImage(for: entry) else {
                onFeedback("截图文件已不存在")
                return
            }
            onPinImage(cgImage)
        } else {
            let url = entry.fileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                onFeedback("录屏文件已不存在")
                return
            }
            onOpenRecording(url)
        }
    }

    func reannotate(_ entry: CaptureHistoryEntry) {
        guard entry.kind == .screenshot else { return }
        guard let cgImage = loadFullCGImage(for: entry) else {
            onFeedback("截图文件已不存在")
            return
        }
        closeDrawer()
        onReannotateImage(cgImage)
    }

    func ocr(_ entry: CaptureHistoryEntry) {
        guard entry.kind == .screenshot else { return }
        guard let cgImage = loadFullCGImage(for: entry) else {
            onFeedback("截图文件已不存在")
            return
        }
        onOCRImage(cgImage)
    }

    func revealInFinder(_ entry: CaptureHistoryEntry) {
        let url = entry.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            onFeedback("文件已不存在")
        }
    }

    func deleteEntry(_ entry: CaptureHistoryEntry) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.delete(id: entry.id)
                self.thumbnails.removeValue(forKey: entry.id)
                self.entries.removeAll { $0.id == entry.id }
                self.onFeedback("已删除记录")
            } catch {
                self.onFeedback("删除失败：\(error.localizedDescription)")
            }
        }
    }

    func clearAllEntries() {
        isConfirmingClear = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.store.clearAll()
                for task in self.thumbnailTasks.values {
                    task.cancel()
                }
                self.thumbnailTasks.removeAll()
                self.thumbnails.removeAll()
                self.entries.removeAll()
                self.onFeedback("已清空历史记录")
            } catch {
                self.onFeedback("清空失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Image Loading

    private func loadFullCGImage(for entry: CaptureHistoryEntry) -> CGImage? {
        let url = entry.fileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        return cgImage
    }

    private func loadThumbnailIfNeeded(for entry: CaptureHistoryEntry) {
        guard thumbnails[entry.id] == nil, thumbnailTasks[entry.id] == nil else { return }

        let thumbURL = entry.thumbnailURL
        let fileURL = entry.fileURL
        let kind = entry.kind
        let entryID = entry.id

        thumbnailTasks[entryID] = Task { @MainActor [weak self] in
            let loadedCG = await Task.detached(priority: .utility) {
                Self.decodeThumbnailCGImage(thumbURL: thumbURL, fileURL: fileURL, kind: kind)
            }.value

            guard !Task.isCancelled, let self else { return }
            self.thumbnailTasks.removeValue(forKey: entryID)
            if let cg = loadedCG {
                let scale = max(NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)
                self.thumbnails[entryID] = NSImage(
                    cgImage: cg,
                    size: CGSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
                )
            }
        }
    }

    private nonisolated static func decodeThumbnailCGImage(
        thumbURL: URL?,
        fileURL: URL,
        kind: CaptureHistoryKind
    ) -> CGImage? {
        let candidateURL: URL?
        if let thumbURL, FileManager.default.fileExists(atPath: thumbURL.path) {
            candidateURL = thumbURL
        } else if kind == .screenshot, FileManager.default.fileExists(atPath: fileURL.path) {
            candidateURL = fileURL
        } else {
            candidateURL = nil
        }

        guard let url = candidateURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

// MARK: - SwiftUI Drawer Views

@MainActor
private final class PassthroughDrawerEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct DrawerVisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PassthroughDrawerEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .hudWindow
        nsView.blendingMode = .behindWindow
        nsView.state = .active
        nsView.appearance = NSAppearance(named: .darkAqua)
    }
}

private struct QuickHistoryDrawerView: View {
    @ObservedObject var viewModel: QuickHistoryViewModel

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            filterAndSearchBar
            Divider().overlay(Color.white.opacity(0.10))
            contentArea
        }
        .frame(width: 360, height: 480)
        .background(
            ZStack {
                DrawerVisualEffectView()
                Color(red: 0.085, green: 0.095, blue: 0.125).opacity(0.36)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(red: 0.35, green: 0.58, blue: 1.0))

            Text("历史记录")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))

            Text("\(viewModel.entries.count)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.70))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.white.opacity(0.10), in: Capsule())

            Spacer()

            if viewModel.isConfirmingClear {
                HStack(spacing: 5) {
                    Button("确认清空") {
                        viewModel.clearAllEntries()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color(red: 0.96, green: 0.29, blue: 0.27), in: Capsule())

                    Button("取消") {
                        viewModel.isConfirmingClear = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
            } else {
                Button {
                    if !viewModel.entries.isEmpty {
                        viewModel.isConfirmingClear = true
                    }
                } label: {
                    Text("清空")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(viewModel.entries.isEmpty ? .white.opacity(0.28) : .white.opacity(0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.entries.isEmpty)
                .help("清空本地历史记录")
            }

            Button {
                viewModel.closeDrawer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.70))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var filterAndSearchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(HistoryFilterKind.allCases) { kind in
                    let active = viewModel.filter == kind
                    Button {
                        viewModel.filter = kind
                    } label: {
                        Text(kind.rawValue)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .white.opacity(0.70))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                active
                                    ? Color(red: 0.20, green: 0.44, blue: 1.0)
                                    : Color.white.opacity(0.08),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.45))

                    TextField("搜索", text: $viewModel.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.92))

                    if !viewModel.searchQuery.isEmpty {
                        Button {
                            viewModel.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(width: 144)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var contentArea: some View {
        let items = viewModel.filteredEntries
        if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: viewModel.entries.isEmpty ? "photo.on.rectangle.angled" : "magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.white.opacity(0.32))
                Text(viewModel.entries.isEmpty ? "暂无历史记录" : "无匹配记录")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                Text(viewModel.entries.isEmpty ? "截图或录屏后将自动保留最近 30 条（100% 本地存储）" : "换个关键词或切换筛选分类试试")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.42))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(items) { entry in
                        HistoryEntryRowView(
                            entry: entry,
                            thumbnail: viewModel.thumbnails[entry.id],
                            relativeTimeText: relativeTime(for: entry.createdAt),
                            onCopy: { viewModel.copyPrimary(entry) },
                            onCopyPath: { viewModel.copyPath(entry) },
                            onPinOrPreview: { viewModel.pinOrPreview(entry) },
                            onReannotate: { viewModel.reannotate(entry) },
                            onOCR: { viewModel.ocr(entry) },
                            onReveal: { viewModel.revealInFinder(entry) },
                            onDelete: { viewModel.deleteEntry(entry) }
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
        }
    }

    private func relativeTime(for date: Date) -> String {
        let delta = Date().timeIntervalSince(date)
        if delta < 45 {
            return "刚刚"
        }
        return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

private struct HistoryEntryRowView: View {
    let entry: CaptureHistoryEntry
    let thumbnail: NSImage?
    let relativeTimeText: String
    let onCopy: () -> Void
    let onCopyPath: () -> Void
    let onPinOrPreview: () -> Void
    let onReannotate: () -> Void
    let onOCR: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void

    @State private var isHovered: Bool = false

    private var dimensionsAndDuration: String {
        let dims = "\(entry.pixelWidth) × \(entry.pixelHeight)"
        if entry.kind == .recording, let duration = entry.durationSeconds {
            let mins = Int(max(0, duration)) / 60
            let secs = max(0, duration) - Double(mins * 60)
            return String(format: "%@ · %02d:%04.1f", dims, mins, secs)
        }
        return dims
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                thumbnailBox

                VStack(alignment: .leading, spacing: 3.5) {
                    HStack(spacing: 6) {
                        Text(entry.kind == .screenshot ? "截图" : "录屏")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                entry.kind == .screenshot
                                    ? Color(red: 0.20, green: 0.44, blue: 1.0)
                                    : Color(red: 0.96, green: 0.29, blue: 0.27),
                                in: Capsule()
                            )

                        Text(relativeTimeText)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))

                        Spacer()
                    }

                    Text(dimensionsAndDuration)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)

                    Text(entry.fileURL.lastPathComponent)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if isHovered {
                HStack(spacing: 5) {
                    HoverActionChip(icon: "doc.on.doc", label: "复制", action: onCopy)
                    HoverActionChip(icon: "link", label: "路径", action: onCopyPath)
                    HoverActionChip(
                        icon: entry.kind == .screenshot ? "pin" : "play.fill",
                        label: entry.kind == .screenshot ? "贴图" : "预览",
                        action: onPinOrPreview
                    )
                    if entry.kind == .screenshot {
                        HoverActionChip(icon: "pencil", label: "标注", action: onReannotate)
                    }
                    Spacer(minLength: 2)
                    HoverIconButton(icon: "folder", tooltip: "在访达中显示", tint: .white.opacity(0.78), action: onReveal)
                    HoverIconButton(
                        icon: "trash",
                        tooltip: "删除",
                        tint: Color(red: 0.96, green: 0.36, blue: 0.34),
                        action: onDelete
                    )
                }
                .transition(.opacity)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHovered ? Color.white.opacity(0.18) : Color.white.opacity(0.07), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .onTapGesture(count: 2) {
            onPinOrPreview()
        }
        .contextMenu {
            Button("复制") { onCopy() }
            Button("复制文件路径") { onCopyPath() }
            Divider()
            if entry.kind == .screenshot {
                Button("贴图到屏幕") { onPinOrPreview() }
                Button("重新标注") { onReannotate() }
                Button("识别文字 (OCR)") { onOCR() }
            } else {
                Button("打开预览与裁剪") { onPinOrPreview() }
            }
            Divider()
            Button("在访达中显示") { onReveal() }
            Button("删除", role: .destructive) { onDelete() }
        }
    }

    private var thumbnailBox: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.38))

            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Image(systemName: entry.kind == .screenshot ? "photo" : "film")
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.42))
            }
        }
        .frame(width: 64, height: 46)
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }
}

private struct HoverActionChip: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct HoverIconButton: View {
    let icon: String
    let tooltip: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 22)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}

// MARK: - Window Controller

/// Manages the sleek dark-aqua `.hudWindow` Quick History Shelf floating drawer (`360×480pt`).
@MainActor
public final class QuickHistoryPanelController: NSObject, NSWindowDelegate {
    private let panelSize = CGSize(width: 360, height: 480)
    private let viewModel: QuickHistoryViewModel
    private var panel: QuickHistoryFloatingPanel?

    public init(
        store: CaptureHistoryStore = .shared,
        onPinImage: @escaping @MainActor (CGImage) -> Void,
        onOCRImage: @escaping @MainActor (CGImage) -> Void,
        onReannotateImage: @escaping @MainActor (CGImage) -> Void,
        onOpenRecording: @escaping @MainActor (URL) -> Void,
        onFeedback: @escaping @MainActor (String) -> Void
    ) {
        self.viewModel = QuickHistoryViewModel(
            store: store,
            onPinImage: onPinImage,
            onOCRImage: onOCRImage,
            onReannotateImage: onReannotateImage,
            onOpenRecording: onOpenRecording,
            onFeedback: onFeedback
        )
        super.init()
        self.viewModel.onRequestClose = { [weak self] in
            self?.hide()
        }
    }

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        let drawer = ensurePanel()
        positionNearTopRight(drawer)
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        drawer.orderFrontRegardless()
        drawer.makeKeyAndOrderFront(nil)
    }

    public func hide() {
        viewModel.isConfirmingClear = false
        panel?.orderOut(nil)
    }

    public func refresh() {
        viewModel.refresh()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        refresh()
    }

    private func ensurePanel() -> QuickHistoryFloatingPanel {
        if let existing = panel {
            return existing
        }

        let created = QuickHistoryFloatingPanel(
            contentRect: CGRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.delegate = self
        created.onEscape = { [weak self] in
            self?.hide()
        }

        let hosting = FirstMouseHostingView(rootView: QuickHistoryDrawerView(viewModel: viewModel))
        hosting.frame = CGRect(origin: .zero, size: panelSize)
        hosting.autoresizingMask = [.width, .height]
        created.contentView = hosting

        self.panel = created
        return created
    }

    private func positionNearTopRight(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let margin: CGFloat = 14
        let originX = max(visible.minX + margin, visible.maxX - panelSize.width - margin)
        let originY = max(visible.minY + margin, visible.maxY - panelSize.height - margin)
        panel.setFrame(
            CGRect(x: originX.rounded(), y: originY.rounded(), width: panelSize.width, height: panelSize.height),
            display: true
        )
    }
}
