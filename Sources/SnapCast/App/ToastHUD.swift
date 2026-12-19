import AppKit
import SwiftUI

public enum ToastStyle: Sendable {
    case success
    case info
    case warning
    case error

    var symbolName: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .success: return Color(red: 0.22, green: 0.84, blue: 0.48)
        case .info: return Color(red: 0.32, green: 0.68, blue: 1.0)
        case .warning: return Color(red: 1.0, green: 0.72, blue: 0.22)
        case .error: return Color(red: 1.0, green: 0.36, blue: 0.36)
        }
    }
}

private struct ToastBannerView: View {
    let message: String
    let style: ToastStyle

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: style.symbolName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(style.accentColor)

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.92)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.32), radius: 12, x: 0, y: 6)
        .padding(12)
    }
}

@MainActor
public final class ToastHUD {
    public static let shared = ToastHUD()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    public func show(
        _ message: String,
        style: ToastStyle = .success,
        duration: TimeInterval = 2.2
    ) {
        dismissTask?.cancel()
        dismissTask = nil

        let contentView = NSHostingView(rootView: ToastBannerView(message: message, style: style))
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize

        let targetScreen = screenForCursor() ?? NSScreen.main ?? NSScreen.screens.first
        let screenFrame = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        let originX = screenFrame.midX - size.width / 2
        let originY = screenFrame.maxY - size.height - 28
        let frame = CGRect(origin: CGPoint(x: originX, y: originY), size: size)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = contentView
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }

        let holdNanos = UInt64(max(0.5, duration) * 1_000_000_000)
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: holdNanos)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                panel.orderOut(nil)
            }
        })
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }

    private func screenForCursor() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
    }
}
