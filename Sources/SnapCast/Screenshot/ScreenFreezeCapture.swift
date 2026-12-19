import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Frozen Retina capture snapshot for a single online display.
@MainActor
public struct FrozenDisplayCapture {
    public let displayID: CGDirectDisplayID
    public let screen: NSScreen
    public let scDisplay: SCDisplay?
    public let image: CGImage
    public let backingScaleFactor: CGFloat
    /// Logical display frame in AppKit global coordinates (defaults to `screen.frame`,
    /// overridable for synthetic fixture canvases in automated UI tests).
    public let screenFrame: CGRect

    public init(
        displayID: CGDirectDisplayID,
        screen: NSScreen,
        scDisplay: SCDisplay? = nil,
        image: CGImage,
        backingScaleFactor: CGFloat,
        screenFrame: CGRect? = nil
    ) {
        self.displayID = displayID
        self.screen = screen
        self.scDisplay = scDisplay
        self.image = image
        self.backingScaleFactor = backingScaleFactor
        self.screenFrame = screenFrame ?? screen.frame
    }
}

public enum ScreenFreezeError: LocalizedError, Sendable {
    case noDisplaysFound
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplaysFound:
            return "未检测到可捕获的显示器，请检查屏幕录制权限。"
        case .captureFailed(let detail):
            return "屏幕画面冻结失败：\(detail)"
        }
    }
}

/// Captures all online `NSScreen` displays at native Retina pixel resolution using ScreenCaptureKit.
@MainActor
public enum ScreenFreezeCapture {
    /// Returns the `CGDirectDisplayID` backing an `NSScreen`, if available.
    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    /// Freezes all online displays via `SCShareableContent` + `SCScreenshotManager`.
    /// - Parameter excludedWindowNumbers: Optional AppKit `NSWindow.windowNumber` values to exclude from capture.
    /// - Returns: Per-display map keyed by `CGDirectDisplayID`, plus ordered array matching `NSScreen.screens`.
    public static func captureAllDisplays(
        excludedWindowNumbers: Set<Int> = []
    ) async throws -> (byDisplayID: [CGDirectDisplayID: FrozenDisplayCapture], ordered: [FrozenDisplayCapture]) {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenFreezeError.captureFailed(error.localizedDescription)
        }

        let scDisplaysByID: [CGDirectDisplayID: SCDisplay] = Dictionary(
            uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) }
        )

        let excludedSCWindows: [SCWindow]
        if excludedWindowNumbers.isEmpty {
            excludedSCWindows = []
        } else {
            excludedSCWindows = content.windows.filter { excludedWindowNumbers.contains(Int($0.windowID)) }
        }

        var map: [CGDirectDisplayID: FrozenDisplayCapture] = [:]
        var ordered: [FrozenDisplayCapture] = []

        for screen in NSScreen.screens {
            guard let dispID = displayID(for: screen),
                  let scDisplay = scDisplaysByID[dispID]
            else {
                continue
            }

            let scale = max(screen.backingScaleFactor, 1.0)
            let pixelWidth = max(Int((screen.frame.width * scale).rounded()), 1)
            let pixelHeight = max(Int((screen.frame.height * scale).rounded()), 1)

            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
            let config = SCStreamConfiguration()
            config.width = pixelWidth
            config.height = pixelHeight
            config.scalesToFit = true
            config.showsCursor = false
            config.captureResolution = .best
            config.pixelFormat = kCVPixelFormatType_32BGRA

            do {
                let cgImage = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )
                let capture = FrozenDisplayCapture(
                    displayID: dispID,
                    screen: screen,
                    scDisplay: scDisplay,
                    image: cgImage,
                    backingScaleFactor: scale
                )
                map[dispID] = capture
                ordered.append(capture)
            } catch {
                throw ScreenFreezeError.captureFailed(error.localizedDescription)
            }
        }

        guard !ordered.isEmpty else {
            throw ScreenFreezeError.noDisplaysFound
        }

        return (map, ordered)
    }
}
