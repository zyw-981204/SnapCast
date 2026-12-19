import AppKit
import CoreGraphics
import SnapCastCore
import UniformTypeIdentifiers

/// Borderless floating panel for Pin-to-Screen images that can accept keyboard shortcuts (`Esc`, `⌘C`, `⌘S`).
@MainActor
private final class PinFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Interactive image surface inside a pinned window supporting drag-anywhere,
/// smooth scroll-wheel zoom (25%–400%), opacity controls, double-click close, and context menu.
@MainActor
private final class PinImageContentView: NSView {
    let cgImage: CGImage
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onOCR: (() -> Void)?
    var onResetZoom: (() -> Void)?
    var onSelectOpacity: ((CGFloat) -> Void)?
    var onClose: (() -> Void)?
    var currentOpacityProvider: (() -> CGFloat)?

    private var lastMouseScreenLocation: NSPoint?
    private var didDrag: Bool = false
    private var hudText: String?
    private var hudHideTask: Task<Void, Never>?

    init(cgImage: CGImage, frame: NSRect) {
        self.cgImage = cgImage
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    func showTransientHUD(_ text: String) {
        hudHideTask?.cancel()
        hudText = text
        needsDisplay = true
        hudHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.hudText = nil
            self?.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)

        // Subtle crisp frame so bright screenshots remain distinguishable on white backgrounds.
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(bounds.insetBy(dx: 1.5, dy: 1.5))

        if let text = hudText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let textSize = attributed.size()
            let pillWidth = textSize.width + 20
            let pillHeight = textSize.height + 10
            let pillRect = CGRect(
                x: (bounds.width - pillWidth) / 2,
                y: (bounds.height - pillHeight) / 2,
                width: pillWidth,
                height: pillHeight
            )
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil)
            ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 0.80).cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
            attributed.draw(at: NSPoint(x: pillRect.minX + 10, y: pillRect.minY + 5))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        lastMouseScreenLocation = NSEvent.mouseLocation
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previous = lastMouseScreenLocation else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        if abs(dx) > 0.2 || abs(dy) > 0.2 {
            didDrag = true
            onDragDelta?(dx, dy)
            lastMouseScreenLocation = current
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseScreenLocation = nil
        didDrag = false
    }

    override func scrollWheel(with event: NSEvent) {
        let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.06
        guard abs(rawDelta) > 0.0001 else { return }
        onScrollZoom?(rawDelta)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            onClose?()
            return
        }
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c":
                onCopy?()
                return
            case "s":
                onSaveAs?()
                return
            case "w":
                onClose?()
                return
            default:
                break
            }
        }
        switch event.charactersIgnoringModifiers {
        case "0":
            onResetZoom?()
        case "+", "=":
            onScrollZoom?(0.15)
        case "-", "_":
            onScrollZoom?(-0.15)
        default:
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "贴图操作")

        let copyItem = NSMenuItem(title: "复制图片", action: #selector(handleCopy), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveAsItem = NSMenuItem(title: "另存为...", action: #selector(handleSaveAs), keyEquivalent: "s")
        saveAsItem.target = self
        menu.addItem(saveAsItem)

        let ocrItem = NSMenuItem(title: "提取文字 (OCR)", action: #selector(handleOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置 100%", action: #selector(handleResetZoom), keyEquivalent: "0")
        resetItem.target = self
        menu.addItem(resetItem)

        let opacityRoot = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu(title: "透明度")
        let currentOpacity = currentOpacityProvider?() ?? 1.0
        for percent in [100, 85, 70, 50, 30] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(handleOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            if abs(currentOpacity - CGFloat(percent) / 100.0) < 0.03 {
                item.state = .on
            }
            opacityMenu.addItem(item)
        }
        opacityRoot.submenu = opacityMenu
        menu.addItem(opacityRoot)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: "关闭", action: #selector(handleClose), keyEquivalent: "\u{1b}")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func handleCopy() { onCopy?() }
    @objc private func handleSaveAs() { onSaveAs?() }
    @objc private func handleOCR() { onOCR?() }
    @objc private func handleResetZoom() { onResetZoom?() }
    @objc private func handleClose() { onClose?() }

    @objc private func handleOpacity(_ sender: NSMenuItem) {
        let value = CGFloat(sender.tag) / 100.0
        onSelectOpacity?(value)
    }
}

/// Manages a borderless floating Pin-to-Screen window and retains all active pin controllers
/// until closed so windows never deallocate prematurely.
@MainActor
public final class PinWindowController: NSWindowController, NSWindowDelegate {
    private static var activeRegistry: [ObjectIdentifier: PinWindowController] = [:]

    private let image: CGImage
    private let baseLogicalSize: CGSize
    private var zoomScale: CGFloat = 1.0
    private var currentOpacity: CGFloat = 1.0
    private let contentViewRef: PinImageContentView

    private let settingsProvider: (@MainActor () -> SnapCastSettings)?
    private let onRequestOCR: (@MainActor (CGImage) -> Void)?
    private let onExportCompleted: (@MainActor (URL?, String) -> Void)?

    public static var activeCount: Int {
        activeRegistry.count
    }

    public static func closeAll() {
        let all = Array(activeRegistry.values)
        for controller in all {
            controller.closePin()
        }
    }

    public init(
        image: CGImage,
        initialRect: CGRect? = nil,
        settingsProvider: (@MainActor () -> SnapCastSettings)? = nil,
        onRequestOCR: (@MainActor (CGImage) -> Void)? = nil,
        onExportCompleted: (@MainActor (URL?, String) -> Void)? = nil
    ) {
        self.image = image
        self.settingsProvider = settingsProvider
        self.onRequestOCR = onRequestOCR
        self.onExportCompleted = onExportCompleted

        let referenceScreen = Self.targetScreen(for: initialRect)
        let scale = max(referenceScreen?.backingScaleFactor ?? 2.0, 1.0)
        let naturalSize = CGSize(
            width: max(CGFloat(image.width) / scale, 40),
            height: max(CGFloat(image.height) / scale, 40)
        )

        let resolvedRect: CGRect
        if let rect = initialRect, rect.width >= 20, rect.height >= 20 {
            self.baseLogicalSize = rect.size
            resolvedRect = rect
        } else {
            let maxArea = referenceScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let fitScale = min(1.0, (maxArea.width * 0.8) / naturalSize.width, (maxArea.height * 0.8) / naturalSize.height)
            let fittedSize = CGSize(
                width: max((naturalSize.width * fitScale).rounded(), 40),
                height: max((naturalSize.height * fitScale).rounded(), 40)
            )
            self.baseLogicalSize = fittedSize
            resolvedRect = CGRect(
                x: (maxArea.midX - fittedSize.width / 2).rounded(),
                y: (maxArea.midY - fittedSize.height / 2).rounded(),
                width: fittedSize.width,
                height: fittedSize.height
            )
        }

        let panel = PinFloatingPanel(
            contentRect: resolvedRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let view = PinImageContentView(cgImage: image, frame: CGRect(origin: .zero, size: resolvedRect.size))
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        self.contentViewRef = view

        super.init(window: panel)
        panel.delegate = self

        panel.onEscape = { [weak self] in
            self?.closePin()
        }
        wireContentCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Presents the floating pin window and retains this controller until it closes.
    public func showPin() {
        Self.activeRegistry[ObjectIdentifier(self)] = self
        guard let panel = window else { return }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(contentViewRef)
    }

    public func closePin() {
        window?.close()
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    public func windowWillClose(_ notification: Notification) {
        Self.activeRegistry.removeValue(forKey: ObjectIdentifier(self))
    }

    private func wireContentCallbacks() {
        contentViewRef.currentOpacityProvider = { [weak self] in
            self?.currentOpacity ?? 1.0
        }
        contentViewRef.onDragDelta = { [weak self] dx, dy in
            guard let self, let panel = self.window else { return }
            var origin = panel.frame.origin
            origin.x += dx
            origin.y += dy
            panel.setFrameOrigin(origin)
        }
        contentViewRef.onScrollZoom = { [weak self] delta in
            self?.adjustZoom(by: delta)
        }
        contentViewRef.onDoubleClick = { [weak self] in
            self?.closePin()
        }
        contentViewRef.onCopy = { [weak self] in
            self?.copyImageToPasteboard()
        }
        contentViewRef.onSaveAs = { [weak self] in
            self?.saveImageAs()
        }
        contentViewRef.onOCR = { [weak self] in
            guard let self else { return }
            self.onRequestOCR?(self.image)
        }
        contentViewRef.onResetZoom = { [weak self] in
            self?.setZoom(scale: 1.0)
        }
        contentViewRef.onSelectOpacity = { [weak self] alpha in
            self?.setOpacity(alpha)
        }
        contentViewRef.onClose = { [weak self] in
            self?.closePin()
        }
    }

    private func adjustZoom(by delta: CGFloat) {
        let factor = exp(delta)
        let target = min(max(zoomScale * factor, 0.25), 4.0)
        setZoom(scale: target)
    }

    private func setZoom(scale: CGFloat) {
        guard let panel = window else { return }
        let clamped = min(max(scale, 0.25), 4.0)
        zoomScale = clamped

        let oldFrame = panel.frame
        let newWidth = max((baseLogicalSize.width * clamped).rounded(), 32)
        let newHeight = max((baseLogicalSize.height * clamped).rounded(), 32)
        let newFrame = CGRect(
            x: (oldFrame.midX - newWidth / 2).rounded(),
            y: (oldFrame.midY - newHeight / 2).rounded(),
            width: newWidth,
            height: newHeight
        )
        panel.setFrame(newFrame, display: true, animate: false)
        contentViewRef.showTransientHUD("\(Int((clamped * 100).rounded()))%")
    }

    private func setOpacity(_ alpha: CGFloat) {
        let clamped = min(max(alpha, 0.2), 1.0)
        currentOpacity = clamped
        window?.alphaValue = clamped
        contentViewRef.showTransientHUD("透明度 \(Int((clamped * 100).rounded()))%")
    }

    private func copyImageToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let scale = max(window?.screen?.backingScaleFactor ?? 2.0, 1.0)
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

        contentViewRef.showTransientHUD("已复制图片")
        onExportCompleted?(nil, "已复制贴图到剪贴板")
    }

    private func saveImageAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = "保存贴图"

        if let settings = settingsProvider?() {
            if let dirURL = try? settings.ensureSaveDirectoryURL() {
                panel.directoryURL = dirURL
            }
            if let suggested = try? settings.makeOutputURL(prefix: "SnapCast_Pin", ext: "png") {
                panel.nameFieldStringValue = suggested.lastPathComponent
            } else {
                panel.nameFieldStringValue = "SnapCast_Pin.png"
            }
        } else {
            panel.nameFieldStringValue = "SnapCast_Pin.png"
        }

        NSApp.activate()
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard let pngData = AnnotationRenderer.pngData(from: self.image) else {
                self.contentViewRef.showTransientHUD("导出失败")
                return
            }
            do {
                try pngData.write(to: url, options: .atomic)
                self.contentViewRef.showTransientHUD("已保存")
                self.onExportCompleted?(url, "已保存贴图: \(url.lastPathComponent)")
            } catch {
                self.contentViewRef.showTransientHUD("保存失败")
                self.onExportCompleted?(nil, "保存贴图失败: \(error.localizedDescription)")
            }
        }
    }

    private static func targetScreen(for rect: CGRect?) -> NSScreen? {
        if let rect {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let match = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                return match
            }
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
    }
}
