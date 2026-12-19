import CoreGraphics
import Foundation

/// Metadata describing an on-screen macOS window in AppKit global coordinates (bottom-left origin).
public struct WindowInfo: Sendable, Equatable, Identifiable {
    public let id: CGWindowID
    public let ownerName: String
    public let title: String
    public let appKitFrame: CGRect
    public let ownerPID: pid_t
    public let layer: Int
    public let cgFrame: CGRect
    public let bundleIdentifier: String?

    public var isNormalLayer: Bool { layer == 0 }

    public init(
        id: CGWindowID,
        ownerName: String,
        title: String,
        appKitFrame: CGRect,
        ownerPID: pid_t,
        layer: Int = 0,
        cgFrame: CGRect = .zero,
        bundleIdentifier: String? = nil
    ) {
        self.id = id
        self.ownerName = ownerName
        self.title = title
        self.appKitFrame = appKitFrame
        self.ownerPID = ownerPID
        self.layer = layer
        self.cgFrame = cgFrame
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Pure coordinate transformation, clamping, window snapping, and video dimension utilities
/// bridging Quartz (top-left primary-display origin), AppKit (bottom-left primary-display origin),
/// screen-local points, and Retina backing-store pixels.
public enum CoordinateMapper {

    /// Converts a CoreGraphics/Quartz global rect (top-left of primary screen, Y down)
    /// to AppKit global coordinates (bottom-left of primary screen, Y up).
    public static func cgRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let rect = cgRect.standardized
        return CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.size.height,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts an AppKit global rect (bottom-left of primary screen, Y up)
    /// to CoreGraphics/Quartz global coordinates (top-left of primary screen, Y down).
    public static func appKitRectToCG(_ appKitRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let rect = appKitRect.standardized
        return CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.size.height,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts an AppKit global rect into screen-local bottom-left coordinates relative to `screenFrame`.
    public static func appKitRectToScreenLocal(_ appKitRect: CGRect, screenFrame: CGRect) -> CGRect {
        let rect = appKitRect.standardized
        return CGRect(
            x: rect.origin.x - screenFrame.origin.x,
            y: rect.origin.y - screenFrame.origin.y,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts a screen-local bottom-left rect back to AppKit global coordinates relative to `screenFrame`.
    public static func screenLocalRectToAppKit(_ localRect: CGRect, screenFrame: CGRect) -> CGRect {
        let rect = localRect.standardized
        return CGRect(
            x: rect.origin.x + screenFrame.origin.x,
            y: rect.origin.y + screenFrame.origin.y,
            width: rect.size.width,
            height: rect.size.height
        )
    }

    /// Converts a screen-local AppKit rect (bottom-left origin, points) into a top-left origin
    /// pixel rect suitable for `CGImage.cropping(to:)`, clamped to `[0, imageWidth] x [0, imageHeight]`.
    public static func screenLocalToPixelRect(
        _ localRect: CGRect,
        screenSize: CGSize,
        scale: CGFloat
    ) -> CGRect {
        guard screenSize.width > 0, screenSize.height > 0 else {
            return .zero
        }
        let effectiveScale = scale > 0 ? scale : 1.0
        let rect = localRect.standardized

        let imageWidth = (screenSize.width * effectiveScale).rounded()
        let imageHeight = (screenSize.height * effectiveScale).rounded()

        let rawMinX = rect.minX * effectiveScale
        let rawMaxX = rect.maxX * effectiveScale
        let rawMinY = (screenSize.height - rect.maxY) * effectiveScale
        let rawMaxY = (screenSize.height - rect.minY) * effectiveScale

        let minX = min(max(rawMinX.rounded(), 0), imageWidth)
        let minY = min(max(rawMinY.rounded(), 0), imageHeight)
        let maxX = min(max(rawMaxX.rounded(), minX), imageWidth)
        let maxY = min(max(rawMaxY.rounded(), minY), imageHeight)

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Clamps `rect` to lie completely within `bounds` without ever returning `CGRect.null`.
    /// When `rect` and `bounds` intersect, this equals their intersection; when disjoint,
    /// the returned rect has zero width and/or height along the nearest boundary of `bounds`.
    public static func clampRect(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let r = rect.standardized
        let b = bounds.standardized

        let minX = min(max(r.minX, b.minX), b.maxX)
        let minY = min(max(r.minY, b.minY), b.maxY)
        let maxX = min(max(r.maxX, b.minX), b.maxX)
        let maxY = min(max(r.maxY, b.minY), b.maxY)

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Translates (and shrinks only if larger than `bounds`) `rect` so its entire area fits inside `bounds`.
    /// Useful for keeping floating toolbars or dragged selection rectangles inside a display.
    public static func fitRect(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
        let r = rect.standardized
        let b = bounds.standardized
        let width = min(r.width, b.width)
        let height = min(r.height, b.height)
        let x = min(max(r.minX, b.minX), b.maxX - width)
        let y = min(max(r.minY, b.minY), b.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Computes positive even pixel dimensions (`>= 2`) for H.264 / YUV 4:2:0 video encoders.
    public static func evenDimensions(for size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let effectiveScale = scale > 0 ? scale : 1.0
        let rawWidth = Int((max(0, size.width) * effectiveScale).rounded())
        let rawHeight = Int((max(0, size.height) * effectiveScale).rounded())

        let clampedWidth = max(2, rawWidth)
        let clampedHeight = max(2, rawHeight)

        let evenWidth = max(2, clampedWidth - (clampedWidth % 2))
        let evenHeight = max(2, clampedHeight - (clampedHeight % 2))

        return (width: evenWidth, height: evenHeight)
    }

    /// Finds the frontmost window from `windows` (assumed front-to-back z-order) whose visible portion
    /// on `screenFrame` contains `appKitPoint`. The returned `WindowInfo` has its `appKitFrame`
    /// clamped to `screenFrame`.
    public static func snapWindow(
        at appKitPoint: CGPoint,
        windows: [WindowInfo],
        screenFrame: CGRect
    ) -> WindowInfo? {
        overlappingWindows(at: appKitPoint, windows: windows, screenFrame: screenFrame).first
    }

    /// Returns all visible windows from `windows` (preserving front-to-back z-order) whose clipped
    /// intersection with `screenFrame` contains `appKitPoint`. Each returned `WindowInfo` has its
    /// `appKitFrame` clamped to `screenFrame`.
    public static func overlappingWindows(
        at appKitPoint: CGPoint,
        windows: [WindowInfo],
        screenFrame: CGRect
    ) -> [WindowInfo] {
        var matched: [WindowInfo] = []
        matched.reserveCapacity(4)
        for window in windows {
            let clipped = clampRect(window.appKitFrame, to: screenFrame)
            guard clipped.width >= 1, clipped.height >= 1 else {
                continue
            }
            if clipped.contains(appKitPoint) {
                matched.append(
                    WindowInfo(
                        id: window.id,
                        ownerName: window.ownerName,
                        title: window.title,
                        appKitFrame: clipped,
                        ownerPID: window.ownerPID,
                        layer: window.layer,
                        cgFrame: window.cgFrame,
                        bundleIdentifier: window.bundleIdentifier
                    )
                )
            }
        }
        return matched
    }
}
