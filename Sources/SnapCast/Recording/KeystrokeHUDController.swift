import AppKit
import Carbon
import CoreGraphics
import QuartzCore

/// Lock-protected holder so event monitor teardown stays clean across `stop()` and Swift 6 `deinit`.
private final class KeystrokeMonitorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    func store(global: Any?, local: Any?) {
        lock.lock()
        globalMonitor = global
        localMonitor = local
        lock.unlock()
    }

    func takeMonitors() -> (global: Any?, local: Any?) {
        lock.lock()
        let result = (globalMonitor, localMonitor)
        globalMonitor = nil
        localMonitor = nil
        lock.unlock()
        return result
    }
}

/// Renders crisp keycap tokens (`⌘`, `⇧`, `A`, `⌥`, `Space`, `×2`) inside a dark-aqua vibrancy capsule.
@MainActor
private final class KeystrokeCapsuleContentView: NSView {
    private var tokens: [String] = []
    private var repeatCount: Int = 1

    private let capFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    private let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
    private let padX: CGFloat = 12
    private let padY: CGFloat = 8
    private let capSpacing: CGFloat = 5
    private let capHeight: CGFloat = 28

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    func update(tokens: [String], repeatCount: Int) -> CGSize {
        self.tokens = tokens
        self.repeatCount = repeatCount
        let size = computePreferredSize()
        needsDisplay = true
        return size
    }

    private func computePreferredSize() -> CGSize {
        guard !tokens.isEmpty else {
            return CGSize(width: 48, height: capHeight + padY * 2)
        }
        var totalWidth: CGFloat = padX * 2
        for (index, token) in tokens.enumerated() {
            totalWidth += keycapWidth(for: token)
            if index < tokens.count - 1 {
                totalWidth += capSpacing
            }
        }
        if repeatCount > 1 {
            let badgeText = "×\(repeatCount)" as NSString
            let badgeSize = badgeText.size(withAttributes: [.font: countFont])
            totalWidth += 7 + ceil(badgeSize.width) + 10
        }
        return CGSize(width: ceil(totalWidth), height: ceil(capHeight + padY * 2))
    }

    private func keycapWidth(for token: String) -> CGFloat {
        let size = (token as NSString).size(withAttributes: [.font: capFont])
        let minWidth: CGFloat = token.count == 1 ? 28 : 34
        return max(minWidth, ceil(size.width) + 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !tokens.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        var cursorX = padX
        let capY = ((bounds.height - capHeight) / 2).rounded()

        for token in tokens {
            let width = keycapWidth(for: token)
            let capRect = CGRect(x: cursorX, y: capY, width: width, height: capHeight)
            let path = CGPath(roundedRect: capRect, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)

            // Crisp translucent keycap surface with subtle key rim
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.13).cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(path)
            ctx.strokePath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: capFont,
                .foregroundColor: NSColor.white.withAlphaComponent(0.96)
            ]
            let attrStr = NSAttributedString(string: token, attributes: attrs)
            let textSize = attrStr.size()
            let textOrigin = NSPoint(
                x: (capRect.minX + (capRect.width - textSize.width) / 2).rounded(),
                y: (capRect.minY + (capRect.height - textSize.height) / 2).rounded()
            )
            attrStr.draw(at: textOrigin)

            cursorX += width + capSpacing
        }

        if repeatCount > 1 {
            let badgeString = "×\(repeatCount)"
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: countFont,
                .foregroundColor: SnapCastPalette.feishuBlueActiveIcon
            ]
            let attrBadge = NSAttributedString(string: badgeString, attributes: badgeAttrs)
            let badgeTextSize = attrBadge.size()
            let pillWidth = ceil(badgeTextSize.width) + 10
            let pillHeight: CGFloat = 20
            let pillRect = CGRect(
                x: cursorX + 2,
                y: ((bounds.height - pillHeight) / 2).rounded(),
                width: pillWidth,
                height: pillHeight
            )
            let pillPath = CGPath(
                roundedRect: pillRect,
                cornerWidth: pillHeight / 2,
                cornerHeight: pillHeight / 2,
                transform: nil
            )
            ctx.setFillColor(SnapCastPalette.feishuBlueSubtleFill.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()

            attrBadge.draw(at: NSPoint(
                x: (pillRect.minX + (pillRect.width - badgeTextSize.width) / 2).rounded(),
                y: (pillRect.minY + (pillRect.height - badgeTextSize.height) / 2).rounded()
            ))
        }
    }
}

/// Sleek dark-aqua `.hudWindow` keystroke overlay anchored near bottom-center of the recording area.
/// Intentionally NOT excluded from `SCContentFilter` so keystrokes composite cleanly into recordings.
///
/// Security & TCC guarantees:
/// - **MANDATORY**: Checks Carbon `IsSecureEventInputEnabled()` before displaying ANY event; drops
///   events immediately and hides HUD whenever secure/password input is active.
/// - Gracefully silent (never crashes or prompts) when Input Monitoring permission is not granted.
@MainActor
public final class KeystrokeHUDController {
    private let monitorBox = KeystrokeMonitorBox()
    private var panel: NSPanel?
    private var rootContainer: NSView?
    private var glassCapsule: GlassCapsuleView?
    private var contentView: KeystrokeCapsuleContentView?

    private var anchorRectAppKit: CGRect = .zero
    private var screenVisibleFrame: CGRect = .zero
    private var isRunning: Bool = false

    private var lastTokens: [String] = []
    private var lastTimestamp: TimeInterval = 0
    private var repeatCount: Int = 1
    private var presentationToken: UInt64 = 0
    private var fadeTask: Task<Void, Never>?

    public init() {}

    deinit {
        let (global, local) = monitorBox.takeMonitors()
        if global != nil || local != nil {
            if Thread.isMainThread {
                if let global { NSEvent.removeMonitor(global) }
                if let local { NSEvent.removeMonitor(local) }
            } else {
                nonisolated(unsafe) let g = global
                nonisolated(unsafe) let l = local
                DispatchQueue.main.async {
                    if let g { NSEvent.removeMonitor(g) }
                    if let l { NSEvent.removeMonitor(l) }
                }
            }
        }
    }

    /// Starts monitoring keystrokes and presenting them in a dark-aqua glass HUD inside `anchorRectAppKit`.
    public func start(anchorRectAppKit: CGRect, on screen: NSScreen) {
        stop()

        self.anchorRectAppKit = anchorRectAppKit
        self.screenVisibleFrame = screen.visibleFrame
        self.isRunning = true
        self.lastTokens = []
        self.repeatCount = 1
        self.lastTimestamp = 0

        let hudPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 120, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .screenSaver
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hudPanel.ignoresMouseEvents = true
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = false
        hudPanel.hidesOnDeactivate = false
        hudPanel.isReleasedWhenClosed = false
        hudPanel.alphaValue = 0

        let container = NSView(frame: CGRect(x: 0, y: 0, width: 152, height: 76))
        container.wantsLayer = true
        container.autoresizingMask = [.width, .height]

        let capsule = GlassCapsuleView(frame: CGRect(x: 16, y: 16, width: 120, height: 44), cornerRadius: 12)
        capsule.consumesMouseDown = false

        let innerView = KeystrokeCapsuleContentView(frame: capsule.bounds)
        innerView.autoresizingMask = [.width, .height]
        capsule.addContentSubview(innerView)

        container.addSubview(capsule)
        hudPanel.contentView = container
        self.panel = hudPanel
        self.rootContainer = container
        self.glassCapsule = capsule
        self.contentView = innerView

        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            // Check secure input on event delivery immediately before extracting any key info.
            guard !IsSecureEventInputEnabled() else {
                Task { @MainActor [weak self] in
                    self?.hideImmediatelyForSecureInput()
                }
                return
            }
            let tokens = Self.formatKeyTokens(from: event)
            guard !tokens.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.presentKeystroke(tokens: tokens)
            }
        }

        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard !IsSecureEventInputEnabled() else {
                Task { @MainActor [weak self] in
                    self?.hideImmediatelyForSecureInput()
                }
                return event
            }
            let tokens = Self.formatKeyTokens(from: event)
            if !tokens.isEmpty {
                Task { @MainActor [weak self] in
                    self?.presentKeystroke(tokens: tokens)
                }
            }
            return event
        }

        monitorBox.store(global: globalMonitor, local: localMonitor)
    }

    /// Immediately removes monitors, cancels timers, and closes the HUD panel.
    public func stop() {
        isRunning = false
        fadeTask?.cancel()
        fadeTask = nil
        presentationToken &+= 1

        let (global, local) = monitorBox.takeMonitors()
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }

        if let existingPanel = panel {
            existingPanel.orderOut(nil)
            existingPanel.close()
            panel = nil
        }
        rootContainer = nil
        glassCapsule = nil
        contentView = nil
        lastTokens = []
        repeatCount = 1
    }

    // MARK: - Presentation

    private func hideImmediatelyForSecureInput() {
        fadeTask?.cancel()
        fadeTask = nil
        presentationToken &+= 1
        lastTokens = []
        repeatCount = 1
        panel?.alphaValue = 0
        panel?.orderOut(nil)
    }

    private func presentKeystroke(tokens: [String]) {
        guard isRunning, !IsSecureEventInputEnabled() else {
            hideImmediatelyForSecureInput()
            return
        }
        guard let panel, let contentView else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if tokens == lastTokens && (now - lastTimestamp) < 0.85 {
            repeatCount = min(repeatCount + 1, 99)
        } else {
            lastTokens = tokens
            repeatCount = 1
        }
        lastTimestamp = now

        let contentSize = contentView.update(tokens: tokens, repeatCount: repeatCount)
        let shadowPad: CGFloat = 16
        let panelSize = CGSize(width: contentSize.width + shadowPad * 2, height: contentSize.height + shadowPad * 2)

        // Position centered horizontally near the bottom inside `anchorRectAppKit`, clamped to screen visible frame.
        let desiredCenterX = anchorRectAppKit.midX
        let desiredBottomY = anchorRectAppKit.minY + 22 - shadowPad

        let clampedX = min(
            max(desiredCenterX - panelSize.width / 2, screenVisibleFrame.minX + 6),
            screenVisibleFrame.maxX - panelSize.width - 6
        )
        let clampedY = min(
            max(desiredBottomY, screenVisibleFrame.minY + 6),
            screenVisibleFrame.maxY - panelSize.height - 6
        )

        let panelFrame = CGRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: panelSize.width.rounded(),
            height: panelSize.height.rounded()
        )
        panel.setFrame(panelFrame, display: true)
        rootContainer?.frame = CGRect(origin: .zero, size: panelFrame.size)
        glassCapsule?.frame = CGRect(
            x: shadowPad,
            y: shadowPad,
            width: contentSize.width,
            height: contentSize.height
        )
        contentView.frame = CGRect(origin: .zero, size: contentSize)

        fadeTask?.cancel()
        presentationToken &+= 1
        let activeToken = presentationToken

        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.10
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }

        fadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled, let self, self.presentationToken == activeToken else { return }
            self.fadeOut(expectedToken: activeToken)
        }
    }

    private func fadeOut(expectedToken: UInt64) {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationToken == expectedToken else { return }
                self.panel?.orderOut(nil)
                self.lastTokens = []
                self.repeatCount = 1
            }
        })
    }

    // MARK: - Key Formatting

    private static func formatKeyTokens(from event: NSEvent) -> [String] {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasPrimaryModifier = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)

        var tokens: [String] = []
        if flags.contains(.control) { tokens.append("⌃") }
        if flags.contains(.option) { tokens.append("⌥") }
        if flags.contains(.shift) {
            // Show ⇧ explicitly when paired with a primary modifier or a special key (not plain uppercase letters like 'A' unless needed).
            if hasPrimaryModifier || specialKeyLabel(for: event.keyCode) != nil {
                tokens.append("⇧")
            }
        }
        if flags.contains(.command) { tokens.append("⌘") }

        if let special = specialKeyLabel(for: event.keyCode) {
            tokens.append(special)
            return tokens
        }

        // For primary-modifier combos (e.g. ⌥⇧R, ⌘K), map hardware ANSI keyCodes first so Option diacritics never leak.
        if hasPrimaryModifier, let ansiLabel = ansiKeyLabel(for: event.keyCode) {
            tokens.append(ansiLabel)
            return tokens
        }

        if let chars = (hasPrimaryModifier ? event.charactersIgnoringModifiers : event.characters),
           !chars.isEmpty {
            let cleaned = chars
                .trimmingCharacters(in: .controlCharacters)
                .uppercased()
            if !cleaned.isEmpty {
                tokens.append(String(cleaned.prefix(2)))
                return tokens
            }
        }

        if let ansiLabel = ansiKeyLabel(for: event.keyCode) {
            tokens.append(ansiLabel)
            return tokens
        }

        return []
    }

    private static func specialKeyLabel(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_Return: return "↩"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "Space"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return nil
        }
    }

    private static func ansiKeyLabel(for keyCode: UInt16) -> String? {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        default: return nil
        }
    }
}
