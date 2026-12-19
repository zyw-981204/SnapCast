import AppKit
import CoreGraphics
import SnapCastCore
import UniformTypeIdentifiers

/// Borderless floating panel for Pin-to-Screen images that supports keyboard shortcuts (`Esc`, `⌘C`, `⌘S`, `⌘W`).
@MainActor
private final class PinFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Compact `22×20pt` icon button inside the hover-only Pin micro-toolbar.
@MainActor
private final class PinMicroButton: NSView {
    private let symbolName: String
    private let hoverAccent: NSColor?
    private let actionHandler: () -> Void

    private var isHovered: Bool = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(symbolName: String, tooltip: String, hoverAccent: NSColor? = nil, action: @escaping () -> Void) {
        self.symbolName = symbolName
        self.hoverAccent = hoverAccent
        self.actionHandler = action
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 20))
        self.toolTip = tooltip
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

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

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { actionHandler() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isHovered {
            let path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
            ctx.setFillColor(SnapCastPalette.hoverPillFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
        }

        let iconColor = isHovered ? (hoverAccent ?? .white) : SnapCastPalette.iconPrimary
        guard let img = SnapCastPalette.tintedSymbol(symbolName, pointSize: 10.5, weight: .semibold, color: iconColor) else {
            return
        }
        img.draw(in: CGRect(
            x: ((bounds.width - img.size.width) / 2).rounded(),
            y: ((bounds.height - img.size.height) / 2).rounded(),
            width: img.size.width,
            height: img.size.height
        ))
    }
}

/// Interactive image surface inside a pinned window supporting drag-anywhere,
/// smooth scroll-wheel zoom (25%–400%), opacity cycling, hover-only frosted micro-toolbar,
/// and right-click context menu.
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
    var onCycleOpacity: (() -> Void)?
    var onSelectOpacity: ((CGFloat) -> Void)?
    var onClose: (() -> Void)?
    var currentOpacityProvider: (() -> CGFloat)?

    private let microToolbar = GlassCapsuleView(cornerRadius: 7)
    private let microToolbarSize = CGSize(width: 102, height: 24)
    private var hoverTrackingArea: NSTrackingArea?

    private var lastMouseScreenLocation: NSPoint?
    private var hudText: String?
    private var hudHideTask: Task<Void, Never>?

    init(cgImage: CGImage, frame: NSRect) {
        self.cgImage = cgImage
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.black.withAlphaComponent(0.22).cgColor

        setupMicroToolbar()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    private func setupMicroToolbar() {
        var cursorX: CGFloat = 4
        let yOffset: CGFloat = 2
        let specs: [(String, String, NSColor?, () -> Void)] = [
            ("doc.on.doc", "复制图片 (⌘C)", SnapCastPalette.feishuBlueActiveIcon, { [weak self] in self?.onCopy?() }),
            ("text.viewfinder", "识别文字 OCR", SnapCastPalette.feishuBlueActiveIcon, { [weak self] in self?.onOCR?() }),
            ("circle.lefthalf.filled", "切换透明度", nil, { [weak self] in self?.onCycleOpacity?() }),
            ("xmark", "关闭贴图 (Esc)", SnapCastPalette.dangerRed, { [weak self] in self?.onClose?() })
        ]
        for (symbol, tip, accent, action) in specs {
            let btn = PinMicroButton(symbolName: symbol, tooltip: tip, hoverAccent: accent, action: action)
            btn.frame = CGRect(x: cursorX, y: yOffset, width: 22, height: 20)
            microToolbar.addContentSubview(btn)
            cursorX += 24
        }

        microToolbar.alphaValue = 0
        microToolbar.isHidden = true
        addSubview(microToolbar)
        layoutMicroToolbar()
    }

    override func layout() {
        super.layout()
        layoutMicroToolbar()
    }

    private func layoutMicroToolbar() {
        let margin: CGFloat = 6
        let canFit = bounds.width >= microToolbarSize.width + margin * 2 && bounds.height >= microToolbarSize.height + margin * 2
        if !canFit {
            microToolbar.isHidden = true
            return
        }
        microToolbar.frame = CGRect(
            x: (bounds.width - microToolbarSize.width - margin).rounded(),
            y: (bounds.height - microToolbarSize.height - margin).rounded(),
            width: microToolbarSize.width,
            height: microToolbarSize.height
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        setMicroToolbarVisible(true)
    }

    override func mouseExited(with event: NSEvent) {
        setMicroToolbarVisible(false)
    }

    private func setMicroToolbarVisible(_ visible: Bool) {
        let margin: CGFloat = 6
        let canFit = bounds.width >= microToolbarSize.width + margin * 2 && bounds.height >= microToolbarSize.height + margin * 2
        guard canFit else {
            microToolbar.isHidden = true
            return
        }

        if visible {
            microToolbar.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                microToolbar.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                microToolbar.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    if self?.microToolbar.alphaValue == 0 {
                        self?.microToolbar.isHidden = true
                    }
                }
            })
        }
    }

    func showTransientHUD(_ text: String) {
        hudHideTask?.cancel()
        hudText = text
        needsDisplay = true
        hudHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled else { return }
            self?.hudText = nil
            self?.needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Edge-to-edge pure image pixels — no opaque inner stroke chewing border pixels.
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: bounds)

        if let text = hudText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let textSize = attributed.size()
            let pillWidth = textSize.width + 18
            let pillHeight = textSize.height + 9
            let pillRect = CGRect(
                x: ((bounds.width - pillWidth) / 2).rounded(),
                y: ((bounds.height - pillHeight) / 2).rounded(),
                width: pillWidth.rounded(),
                height: pillHeight.rounded()
            )
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillHeight / 2,
                cornerHeight: pillHeight / 2,
                transform: nil
            )
            ctx.setFillColor(SnapCastPalette.badgeSurface.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
            ctx.setStrokeColor(SnapCastPalette.hairlineBorder.cgColor)
            ctx.setLineWidth(0.5)
            ctx.addPath(pillPath)
            ctx.strokePath()
            attributed.draw(at: NSPoint(x: pillRect.minX + 9, y: pillRect.minY + 4.5))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !microToolbar.isHidden && microToolbar.frame.contains(local) {
            return
        }

        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)

        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        lastMouseScreenLocation = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let previous = lastMouseScreenLocation else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        if abs(dx) > 0.2 || abs(dy) > 0.2 {
            onDragDelta?(dx, dy)
            lastMouseScreenLocation = current
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseScreenLocation = nil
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

        let closeItem = NSMenuItem(title: "关闭贴图", action: #selector(handleClose), keyEquivalent: "\u{1b}")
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
        // Safeguard against accidental pin loss: double-click resets zoom (if zoomed) or copies image.
        // Closing requires intentional Esc, ⌘W, hover ×, or right-click Close.
        contentViewRef.onDoubleClick = { [weak self] in
            guard let self else { return }
            if abs(self.zoomScale - 1.0) > 0.05 {
                self.setZoom(scale: 1.0)
            } else {
                self.copyImageToPasteboard()
            }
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
        contentViewRef.onCycleOpacity = { [weak self] in
            self?.cycleOpacityPreset()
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

    private func cycleOpacityPreset() {
        let presets: [CGFloat] = [1.0, 0.70, 0.45]
        let next: CGFloat
        if currentOpacity > 0.85 {
            next = presets[1]
        } else if currentOpacity > 0.55 {
            next = presets[2]
        } else {
            next = presets[0]
        }
        setOpacity(next)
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

        contentViewRef.showTransientHUD("已复制")
        onExportCompleted?(nil, "已复制贴图")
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
