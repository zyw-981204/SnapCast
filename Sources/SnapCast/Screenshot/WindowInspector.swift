import AppKit
import CoreGraphics
import SnapCastCore

/// Enumerates visible on-screen windows in front-to-back order using CoreGraphics,
/// converting bounds to AppKit global coordinates via `CoordinateMapper`.
public enum WindowInspector {
    /// Returns the primary display height used as the Y-axis reference between
    /// CoreGraphics top-left coordinates and AppKit bottom-left coordinates.
    @MainActor
    public static func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        if mainBounds.height > 0 {
            return mainBounds.height
        }
        return NSScreen.screens.first?.frame.height ?? 0
    }

    /// Returns visible on-screen windows in front-to-back order, excluding SnapCast's own process.
    @MainActor
    public static func visibleWindows(
        excludingOwnProcess: Bool = true,
        minimumDimension: CGFloat = 24
    ) -> [WindowInfo] {
        let primaryHeight = primaryScreenHeight()
        guard primaryHeight > 0 else { return [] }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let maxOverlayLayer = Int(CGWindowLevelForKey(.screenSaverWindow))

        var results: [WindowInfo] = []
        results.reserveCapacity(rawList.count)

        for entry in rawList {
            guard
                let windowNumber = entry[kCGWindowNumber as String] as? NSNumber,
                let ownerPIDNumber = entry[kCGWindowOwnerPID as String] as? NSNumber,
                let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary
            else {
                continue
            }

            let ownerPID = pid_t(ownerPIDNumber.int32Value)
            if excludingOwnProcess && ownerPID == ownPID {
                continue
            }

            if let isOnscreen = entry[kCGWindowIsOnscreen as String] as? NSNumber, !isOnscreen.boolValue {
                continue
            }

            if let alpha = entry[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue <= 0.01 {
                continue
            }

            if let layer = entry[kCGWindowLayer as String] as? NSNumber {
                let layerInt = layer.intValue
                // Exclude desktop/wallpaper layers (< 0) and screen-saver/overlay layers.
                if layerInt < 0 || layerInt >= maxOverlayLayer {
                    continue
                }
            }

            var cgRect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &cgRect) else {
                continue
            }

            guard cgRect.width >= minimumDimension, cgRect.height >= minimumDimension else {
                continue
            }

            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (entry[kCGWindowName as String] as? String) ?? ""

            // Skip invisible system helper windows that have no title and occupy full-screen status surfaces.
            if ownerName == "Window Server" || (ownerName == "Dock" && title.isEmpty && cgRect.height > 200) {
                continue
            }

            let appKitFrame = CoordinateMapper.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

            results.append(
                WindowInfo(
                    id: CGWindowID(windowNumber.uint32Value),
                    ownerName: ownerName,
                    title: title,
                    appKitFrame: appKitFrame,
                    ownerPID: ownerPID
                )
            )
        }

        return results
    }
}
