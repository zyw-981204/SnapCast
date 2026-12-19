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
        case .success: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .info: return Color(red: 0.20, green: 0.44, blue: 1.0) // #3370FF
        case .warning: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .error: return Color(red: 0.96, green: 0.29, blue: 0.27) // #F54A45
        }
    }
}

private struct HUDVisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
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

private struct ToastBannerView: View {
    let message: String
    let style: ToastStyle

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: style.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(style.accentColor)

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            ZStack {
                HUDVisualEffectView()
                Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.26)
            }
            .clipShape(Capsule(style: .continuous))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.24), radius: 10, x: 0, y: 4)
        .padding(10)
        .environment(\.colorScheme, .dark)
    }
}

@MainActor
public final class ToastHUD {
    public static let shared = ToastHUD()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?
    private var presentationToken: UInt64 = 0

    private init() {}

    public func show(
        _ message: String,
        style: ToastStyle = .success,
        duration: TimeInterval = 0.9
    ) {
        dismissTask?.cancel()
        dismissTask = nil
        presentationToken &+= 1
        let activeToken = presentationToken

        let contentView = NSHostingView(rootView: ToastBannerView(message: message, style: style))
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize

        let targetScreen = screenForCursor() ?? NSScreen.main ?? NSScreen.screens.first
        let screenFrame = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)

        // Bottom-center floating glass capsule that never covers browser tabs or top toolbars.
        let originX = screenFrame.midX - size.width / 2
        let originY = screenFrame.minY + 42
        let frame = CGRect(origin: CGPoint(x: originX, y: originY), size: size)

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = contentView
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        let holdNanos = UInt64(max(0.45, duration) * 1_000_000_000)
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: holdNanos)
            guard !Task.isCancelled, let self, self.presentationToken == activeToken else { return }
            self.dismiss(expectedToken: activeToken)
        }
    }

    public func dismiss() {
        presentationToken &+= 1
        dismiss(expectedToken: presentationToken)
    }

    private func dismiss(expectedToken: UInt64) {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.presentationToken == expectedToken else { return }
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
