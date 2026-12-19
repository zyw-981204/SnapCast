import AppKit
import CoreGraphics
import SnapCastCore
import SwiftUI

@MainActor
private final class OCRResultViewModel: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var recognizedText: String = ""
    @Published var lineCount: Int = 0
    @Published var errorMessage: String?
    @Published var copiedToast: Bool = false

    let previewImage: NSImage
    private let sourceCGImage: CGImage
    private var recognitionTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?

    init(cgImage: CGImage) {
        self.sourceCGImage = cgImage
        self.previewImage = NSImage(
            cgImage: cgImage,
            size: CGSize(width: cgImage.width, height: cgImage.height)
        )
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
                    self.errorMessage = "未检测到可识别的文字内容"
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isLoading = false
                self.errorMessage = "文字识别失败：\(error.localizedDescription)"
            }
        }
    }

    func cancel() {
        recognitionTask?.cancel()
        copyResetTask?.cancel()
    }

    func copyAll() {
        guard !recognizedText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(recognizedText, forType: .string)

        copiedToast = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.copiedToast = false
        }
    }
}

private struct OCRResultView: View {
    @ObservedObject var viewModel: OCRResultViewModel
    let onCopyCompleted: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Compact top header with thumbnail preview + status badge
            HStack(spacing: 12) {
                Image(nsImage: viewModel.previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 68, height: 42)
                    .background(Color.black.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("离线文字识别 (Vision OCR)")
                        .font(.system(size: 13, weight: .semibold))
                    if viewModel.isLoading {
                        Text("正在本地识别中，无需联网...")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else if let error = viewModel.errorMessage, viewModel.recognizedText.isEmpty {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    } else {
                        Text("共识别 \(viewModel.lineCount) 行 · \(viewModel.recognizedText.count) 字符")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if !viewModel.isLoading {
                    Button {
                        viewModel.startRecognition()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderless)
                    .help("重新识别")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            // Main content area
            Group {
                if viewModel.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在识别文字...")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.recognizedText.isEmpty, let error = viewModel.errorMessage {
                    VStack(spacing: 10) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text(error)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $viewModel.recognizedText)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            Divider()

            // Footer controls
            HStack(spacing: 10) {
                if viewModel.copiedToast {
                    Label("已复制到剪贴板", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)
                }

                Spacer()

                Button("关闭") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    viewModel.copyAll()
                    onCopyCompleted()
                } label: {
                    Label(viewModel.copiedToast ? "已复制" : "复制全部", systemImage: viewModel.copiedToast ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isLoading || viewModel.recognizedText.isEmpty)
                .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 420, minHeight: 300)
    }
}

/// Floating SwiftUI window running offline `VisionOCRService.recognizeText(in:)`
/// with loading state, selectable text output, Copy All button, and Close button.
@MainActor
public final class OCRResultWindowController: NSWindowController, NSWindowDelegate {
    private static var activeRegistry: [ObjectIdentifier: OCRResultWindowController] = [:]

    private let viewModel: OCRResultViewModel
    private let onExportCompleted: (@MainActor (URL?, String) -> Void)?

    public init(
        image: CGImage,
        onExportCompleted: (@MainActor (URL?, String) -> Void)? = nil
    ) {
        self.viewModel = OCRResultViewModel(cgImage: image)
        self.onExportCompleted = onExportCompleted

        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 480, height: 360),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "文字识别 (OCR)"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 400, height: 280)

        super.init(window: panel)
        panel.delegate = self

        let rootView = OCRResultView(
            viewModel: viewModel,
            onCopyCompleted: { [weak self] in
                self?.onExportCompleted?(nil, "已复制识别文字到剪贴板")
            },
            onClose: { [weak self] in
                self?.closeWindow()
            }
        )
        panel.contentView = NSHostingView(rootView: rootView)
        panel.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showAndRecognize() {
        Self.activeRegistry[ObjectIdentifier(self)] = self
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        viewModel.startRecognition()
    }

    public func closeWindow() {
        viewModel.cancel()
        window?.close()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    public func windowWillClose(_ notification: Notification) {
        viewModel.cancel()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }
}
