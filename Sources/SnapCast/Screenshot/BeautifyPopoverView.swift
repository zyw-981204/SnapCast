import AppKit
import CoreGraphics
import QuartzCore
import SnapCastCore
import SwiftUI

/// Live view-model driving the off-MainActor `BeautifyRenderer` preview & export state.
@MainActor
private final class BeautifyPopoverViewModel: ObservableObject {
    @Published var config: BeautifyConfig
    @Published var previewNSImage: NSImage?
    @Published var isRendering: Bool = false

    private var sourceImage: CGImage?
    private var backingScale: CGFloat = 2.0
    private var latestRenderedCGImage: CGImage?
    private var renderTask: Task<Void, Never>?

    init(config: BeautifyConfig = BeautifyConfig()) {
        self.config = config
    }

    func load(sourceImage: CGImage, backingScale: CGFloat, initialConfig: BeautifyConfig) {
        self.sourceImage = sourceImage
        self.backingScale = max(backingScale, 1.0)
        self.config = initialConfig
        self.latestRenderedCGImage = nil
        self.previewNSImage = NSImage(
            cgImage: sourceImage,
            size: CGSize(width: sourceImage.width, height: sourceImage.height)
        )
        scheduleRender(immediate: true)
    }

    func updateConfig(_ mutate: (inout BeautifyConfig) -> Void) {
        var next = config
        mutate(&next)
        guard next != config else { return }
        config = next
        scheduleRender(immediate: false)
    }

    func currentOutputImage() -> CGImage? {
        if let cached = latestRenderedCGImage {
            return cached
        }
        guard let source = sourceImage else { return nil }
        return BeautifyRenderer.render(image: source, config: config, scale: backingScale) ?? source
    }

    func cancel() {
        renderTask?.cancel()
        renderTask = nil
    }

    private func scheduleRender(immediate: Bool) {
        renderTask?.cancel()
        guard let source = sourceImage else { return }
        let targetConfig = config
        let scale = backingScale
        isRendering = true

        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled else { return }
            let rendered = BeautifyRenderer.render(image: source, config: targetConfig, scale: scale)
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self, self.config == targetConfig else { return }
                self.isRendering = false
                if let cg = rendered {
                    self.latestRenderedCGImage = cg
                    self.previewNSImage = NSImage(
                        cgImage: cg,
                        size: CGSize(width: cg.width, height: cg.height)
                    )
                }
            }
        }
    }
}

private struct BeautifyPopoverContent: View {
    @ObservedObject var viewModel: BeautifyPopoverViewModel
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void

    private let paddingOptions: [CGFloat] = [0, 24, 44, 68]
    private let radiusOptions: [CGFloat] = [0, 10, 16, 22]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(spacing: 6) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.400, green: 0.620, blue: 1.0))
                Text("美化背景")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))

                Spacer()

                if viewModel.isRendering {
                    ProgressView()
                        .controlSize(.mini)
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
            }

            // Live Scaled Preview
            ZStack {
                CheckerboardPatternView()
                    .opacity(viewModel.config.preset == .transparent ? 0.9 : 0.15)

                if let image = viewModel.previewNSImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
            .background(Color.black.opacity(0.28))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            )

            // 7 Compact Preset Swatch Circles
            HStack(spacing: 8) {
                ForEach(BeautifyBackdropPreset.allCases, id: \.self) { preset in
                    let isSelected = viewModel.config.preset == preset
                    Button {
                        viewModel.updateConfig { $0.preset = preset }
                    } label: {
                        presetSwatch(for: preset)
                            .frame(width: 26, height: 26)
                            .clipShape(Circle())
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isSelected ? Color.white : Color.white.opacity(0.22),
                                        lineWidth: isSelected ? 2.0 : 0.75
                                    )
                            )
                            .scaleEffect(isSelected ? 1.08 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .help(preset.displayName)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            // Padding (留白)
            controlRow(title: "留白") {
                HStack(spacing: 4) {
                    ForEach(paddingOptions, id: \.self) { value in
                        compactChoicePill(
                            label: "\(Int(value))",
                            isSelected: abs(viewModel.config.padding - value) < 1
                        ) {
                            viewModel.updateConfig { $0.padding = value }
                        }
                    }
                }
            }

            // Corner Radius (圆角)
            controlRow(title: "圆角") {
                HStack(spacing: 4) {
                    ForEach(radiusOptions, id: \.self) { value in
                        compactChoicePill(
                            label: "\(Int(value))",
                            isSelected: abs(viewModel.config.cornerRadius - value) < 1
                        ) {
                            viewModel.updateConfig { $0.cornerRadius = value }
                        }
                    }
                }
            }

            // Aspect Ratio (比例)
            controlRow(title: "比例") {
                HStack(spacing: 4) {
                    ForEach(BeautifyAspectRatio.allCases, id: \.self) { ratio in
                        compactChoicePill(
                            label: shortAspectLabel(ratio),
                            isSelected: viewModel.config.aspectRatio == ratio
                        ) {
                            viewModel.updateConfig { $0.aspectRatio = ratio }
                        }
                    }
                }
            }

            // Synthetic macOS Window Chrome Toggle
            HStack {
                Text("仿 macOS 标题栏")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { viewModel.config.showWindowChrome },
                    set: { enabled in
                        viewModel.updateConfig { $0.showWindowChrome = enabled }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)

            // Bottom Action Row
            HStack(spacing: 6) {
                Button(action: onCopy) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("复制美化图")
                            .font(.system(size: 11.5, weight: .semibold))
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
                .help("复制美化图并完成 (Enter)")

                iconActionButton(symbol: "square.and.arrow.down", tooltip: "保存美化图 PNG", action: onSave)
                iconActionButton(symbol: "pin", tooltip: "贴图美化图到屏幕", action: onPin)
            }
        }
        .padding(12)
        .frame(width: 288)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    private func controlRow<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.76))
                .frame(width: 30, alignment: .leading)
            Spacer(minLength: 4)
            content()
        }
    }

    private func compactChoicePill(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isSelected ? Color(red: 0.45, green: 0.66, blue: 1.0) : .white.opacity(0.76))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .fill(isSelected ? Color(red: 0.200, green: 0.439, blue: 1.0).opacity(0.24) : Color.white.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
    }

    private func iconActionButton(symbol: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 30, height: 28)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private func shortAspectLabel(_ ratio: BeautifyAspectRatio) -> String {
        switch ratio {
        case .auto: return "Auto"
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .square: return "1:1"
        }
    }

    @ViewBuilder
    private func presetSwatch(for preset: BeautifyBackdropPreset) -> some View {
        switch preset {
        case .autoDominant:
            ZStack {
                LinearGradient(
                    colors: preset.previewColors.map { Color(red: $0.r, green: $0.g, blue: $0.b) },
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2)
            }
        case .transparent:
            CheckerboardPatternView()
        default:
            LinearGradient(
                colors: preset.previewColors.map { Color(red: $0.r, green: $0.g, blue: $0.b) },
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

private struct CheckerboardPatternView: View {
    var body: some View {
        Canvas { ctx, size in
            let tile: CGFloat = 6
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0..<rows {
                for c in 0..<cols {
                    let isLight = (r + c).isMultiple(of: 2)
                    let color = isLight ? Color.white.opacity(0.28) : Color.white.opacity(0.10)
                    ctx.fill(
                        Path(CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)),
                        with: .color(color)
                    )
                }
            }
        }
    }
}

/// Sleek `288pt` dark-aqua `.hudWindow` floating popover for CleanShot-grade Instant Beautify (`B`).
/// Anchors beside the screenshot selection without ever enlarging the primary 38pt toolbar.
@MainActor
public final class BeautifyPopoverView: NSView {
    private static var rememberedConfig = BeautifyConfig()

    public var onCopy: ((CGImage) -> Void)?
    public var onSave: ((CGImage) -> Void)?
    public var onPin: ((CGImage) -> Void)?
    public var onClose: (() -> Void)?

    private let glassCapsule = GlassCapsuleView(cornerRadius: 12)
    private let viewModel = BeautifyPopoverViewModel()
    private var hostingView: FirstMouseHostingView<BeautifyPopoverContent>!

    private let popoverWidth: CGFloat = 288
    private let popoverHeight: CGFloat = 376

    internal var popoverFrameInOverlay: CGRect { glassCapsule.frame }
    internal var currentOutputImage: CGImage? { viewModel.currentOutputImage() }
    internal var currentConfig: BeautifyConfig { viewModel.config }
    internal var isRenderingPreview: Bool { viewModel.isRendering }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        let root = BeautifyPopoverContent(
            viewModel: viewModel,
            onCopy: { [weak self] in self?.triggerPrimaryCopy() },
            onSave: { [weak self] in self?.triggerSave() },
            onPin: { [weak self] in self?.triggerPin() },
            onClose: { [weak self] in
                self?.dismiss()
                self?.onClose?()
            }
        )
        let hosting = FirstMouseHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.hostingView = hosting

        glassCapsule.addContentSubview(hosting)
        addSubview(glassCapsule)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isOpaque: Bool { false }
    public override var acceptsFirstResponder: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let localPoint = superview != nil ? convert(point, from: superview) : point
        guard glassCapsule.frame.contains(localPoint) else { return nil }
        return glassCapsule.hitTest(localPoint) ?? glassCapsule
    }

    public func containsInteractivePoint(_ pointInOverlay: CGPoint) -> Bool {
        guard !isHidden else { return false }
        let local = superview != nil ? convert(pointInOverlay, from: superview) : pointInOverlay
        return glassCapsule.frame.contains(local)
    }

    public func present(
        sourceImage: CGImage,
        backingScale: CGFloat = 2.0,
        selectionRect: CGRect,
        toolbarRect: CGRect,
        in containerBounds: CGRect
    ) {
        frame = containerBounds
        viewModel.load(sourceImage: sourceImage, backingScale: backingScale, initialConfig: Self.rememberedConfig)

        hostingView.layoutSubtreeIfNeeded()
        let fitted = hostingView.fittingSize
        let size = CGSize(
            width: popoverWidth,
            height: max(popoverHeight, ceil(fitted.height))
        )

        let anchored = computePopoverFrame(
            size: size,
            selectionRect: selectionRect,
            toolbarRect: toolbarRect,
            in: containerBounds
        )
        glassCapsule.frame = anchored
        hostingView.frame = CGRect(origin: .zero, size: anchored.size)

        isHidden = false
        alphaValue = 1.0
        layer?.opacity = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.13
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "beautifyRevealOpacity")
    }

    public func dismiss() {
        Self.rememberedConfig = viewModel.config
        viewModel.cancel()
        isHidden = true
    }

    public func triggerPrimaryCopy() {
        Self.rememberedConfig = viewModel.config
        guard let output = viewModel.currentOutputImage() else { return }
        onCopy?(output)
    }

    private func triggerSave() {
        Self.rememberedConfig = viewModel.config
        guard let output = viewModel.currentOutputImage() else { return }
        onSave?(output)
    }

    private func triggerPin() {
        Self.rememberedConfig = viewModel.config
        guard let output = viewModel.currentOutputImage() else { return }
        onPin?(output)
    }

    private func computePopoverFrame(
        size: CGSize,
        selectionRect: CGRect,
        toolbarRect: CGRect,
        in bounds: CGRect
    ) -> CGRect {
        let margin: CGFloat = 12
        let gap: CGFloat = 10

        let alignedTopY = min(
            max(selectionRect.maxY - size.height, bounds.minY + margin),
            bounds.maxY - size.height - margin
        )

        // 1. Right of selection
        if selectionRect.maxX + gap + size.width <= bounds.maxX - margin {
            return CGRect(x: (selectionRect.maxX + gap).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }
        // 2. Left of selection
        if selectionRect.minX - gap - size.width >= bounds.minX + margin {
            return CGRect(x: (selectionRect.minX - gap - size.width).rounded(), y: alignedTopY.rounded(), width: size.width, height: size.height)
        }

        // 3. Inside selection on right side, shifted clear of the main toolbar
        let insideX = min(
            max(selectionRect.maxX - size.width - margin, bounds.minX + margin),
            bounds.maxX - size.width - margin
        )
        var insideY = alignedTopY
        let candidate = CGRect(x: insideX, y: insideY, width: size.width, height: size.height)
        if !toolbarRect.isEmpty && candidate.intersects(toolbarRect.insetBy(dx: -4, dy: -4)) {
            let aboveToolbarY = toolbarRect.maxY + 8
            if aboveToolbarY + size.height <= bounds.maxY - margin {
                insideY = aboveToolbarY
            } else {
                insideY = max(bounds.minY + margin, toolbarRect.minY - size.height - 8)
            }
        }
        return CGRect(x: insideX.rounded(), y: insideY.rounded(), width: size.width, height: size.height)
    }
}
