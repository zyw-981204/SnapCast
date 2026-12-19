import AppKit
import CoreGraphics
import SnapCastCore
import SwiftUI

/// Borderless frosted glass floating panel for instant offline OCR results (`Esc` dismisses, `⌘C` copies).
@MainActor
private final class OCRPopoverPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onCopyAllShortcut: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 { // Esc always dismisses cleanly, even when text editor is focused.
            onEscape?()
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "c" {
            // If user explicitly highlighted a partial substring in NSTextView, let native copy run;
            // otherwise Copy All seamlessly!
            if let textView = firstResponder as? NSTextView, textView.selectedRange().length > 0 {
                return super.performKeyEquivalent(with: event)
            }
            onCopyAllShortcut?()
            return true
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopyAllShortcut?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class OCRResultViewModel: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var recognizedText: String = ""
    @Published var lineCount: Int = 0
    @Published var errorMessage: String?
    @Published var copiedFlash: Bool = false

    private let sourceCGImage: CGImage
    private var recognitionTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?

    init(cgImage: CGImage) {
        self.sourceCGImage = cgImage
    }

    func startRecognition() {
        recognitionTask?.cancel()
        isLoading = true
        errorMessage = nil

        let image = sourceCGImage
        recognitionTask = Task { @MainActor [weak self] in
            do {
                let result = try await VisionOCRService.recognizeText(in: image)
                guard !Task.isCancelled, let self else { return }
                self.recognizedText = result.fullText
                self.lineCount = result.lines.count
                self.isLoading = false
                if result.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.errorMessage = "未检测到文字"
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                self.errorMessage = "识别失败：\(error.localizedDescription)"
            }
        }
    }

    func cancel() {
        recognitionTask?.cancel()
        copyResetTask?.cancel()
    }

    @discardableResult
    func copyAll() -> Bool {
        guard !recognizedText.isEmpty else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(recognizedText, forType: .string)

        copiedFlash = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.copiedFlash = false
        }
        return true
    }
}

/// Native `.hudWindow` frosted backdrop wrapper for SwiftUI inside `OCRPopoverPanel`.
private struct OCRGlassBackground: NSViewRepresentable {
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

private struct OCRPopoverContentView: View {
    @ObservedObject var viewModel: OCRResultViewModel
    let onCopyAll: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Minimal 36pt draggable header: line count + Copy All ⌘C + ×
            HStack(spacing: 8) {
                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                    Text("识别中…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                } else if viewModel.lineCount > 0 {
                    Text("\(viewModel.lineCount) 行")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                } else {
                    Text("文字识别")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                }

                Spacer()

                Button(action: onCopyAll) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.copiedFlash ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(viewModel.copiedFlash ? "已复制" : "复制全部 ⌘C")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                viewModel.copiedFlash
                                    ? Color(red: 0.204, green: 0.780, blue: 0.349)
                                    : Color(red: 0.200, green: 0.439, blue: 1.000)
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isLoading || viewModel.recognizedText.isEmpty)
                .opacity((viewModel.isLoading || viewModel.recognizedText.isEmpty) ? 0.45 : 1.0)

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)

            // Clean selectable text area
            Group {
                if viewModel.isLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.recognizedText.isEmpty, let error = viewModel.errorMessage {
                    VStack(spacing: 6) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.45))
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $viewModel.recognizedText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.94))
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 300, minHeight: 200)
        .background(
            ZStack {
                OCRGlassBackground()
                Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.28)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
        .preferredColorScheme(.dark)
    }
}

/// Sleek frameless `.hudWindow` floating OCR popover (`360×260pt`) anchored right beside the
/// captured selection, with immediate keyboard focus (`⌘C` Copy All, `Esc` dismiss).
@MainActor
public final class OCRResultWindowController: NSWindowController, NSWindowDelegate {
    private static var activeRegistry: [ObjectIdentifier: OCRResultWindowController] = [:]

    private let viewModel: OCRResultViewModel
    private let onExportCompleted: (@MainActor (URL?, String) -> Void)?
    private var isClosed: Bool = false

    public init(
        image: CGImage,
        anchorRect: CGRect? = nil,
        onExportCompleted: (@MainActor (URL?, String) -> Void)? = nil
    ) {
        self.viewModel = OCRResultViewModel(cgImage: image)
        self.onExportCompleted = onExportCompleted

        let popoverSize = CGSize(width: 360, height: 260)
        let resolvedFrame = Self.anchoredFrame(size: popoverSize, anchorRect: anchorRect)

        let panel = OCRPopoverPanel(
            contentRect: resolvedFrame,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 300, height: 200)

        super.init(window: panel)
        panel.delegate = self

        let triggerCopyAll: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.viewModel.copyAll() {
                self.onExportCompleted?(nil, "已复制识别文字")
            }
        }

        panel.onEscape = { [weak self] in
            self?.closeWindow()
        }
        panel.onCopyAllShortcut = triggerCopyAll

        let rootView = OCRPopoverContentView(
            viewModel: viewModel,
            onCopyAll: triggerCopyAll,
            onClose: { [weak self] in
                self?.closeWindow()
            }
        )
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showAndRecognize() {
        isClosed = false
        Self.activeRegistry[ObjectIdentifier(self)] = self
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        viewModel.startRecognition()
    }

    public func closeWindow() {
        guard !isClosed else { return }
        isClosed = true
        viewModel.cancel()
        window?.close()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    public func windowWillClose(_ notification: Notification) {
        isClosed = true
        viewModel.cancel()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    /// Anchors the popover right next to `anchorRect` (right → left → below → above → centered),
    /// cleanly clamped inside the target screen's visible frame.
    private static func anchoredFrame(size: CGSize, anchorRect: CGRect?) -> CGRect {
        let targetScreen: NSScreen? = {
            if let anchorRect {
                let center = CGPoint(x: anchorRect.midX, y: anchorRect.midY)
                if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                    return match
                }
            }
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        }()

        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let margin: CGFloat = 12
        let gap: CGFloat = 10

        guard let anchor = anchorRect, anchor.width >= 10, anchor.height >= 10 else {
            return CGRect(
                x: (visible.midX - size.width / 2).rounded(),
                y: (visible.midY - size.height / 2).rounded(),
                width: size.width,
                height: size.height
            )
        }

        let alignedTopY = min(
            max(anchor.maxY - size.height, visible.minY + margin),
            visible.maxY - size.height - margin
        )

        // 1. Right of selection
        if anchor.maxX + gap + size.width <= visible.maxX - margin {
            return CGRect(x: (anchor.maxX + gap).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }
        // 2. Left of selection
        if anchor.minX - gap - size.width >= visible.minX + margin {
            return CGRect(x: (anchor.minX - gap - size.width).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }
        // 3. Below selection
        let alignedX = min(max(anchor.midX - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
        if anchor.minY - gap - size.height >= visible.minY + margin {
            return CGRect(x: alignedX.rounded(), y: (anchor.minY - gap - size.height).rounded(), width: size.width, height: size.height)
        }
        // 4. Above selection
        if anchor.maxY + gap + size.height <= visible.maxY - margin {
            return CGRect(x: alignedX.rounded(), y: (anchor.maxY + gap).rounded(), width: size.width, height: size.height)
        }
        // 5. Centered inside visible frame
        return CGRect(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.midY - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }
}
