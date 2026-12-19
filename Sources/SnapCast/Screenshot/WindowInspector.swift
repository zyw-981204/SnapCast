import AppKit
import CoreGraphics
import SnapCastCore

/// Enumerates visible on-screen windows in front-to-back order using CoreGraphics,
/// applying hardened macOS 15 noise filtering (excluding transparent/system helper windows)
/// and converting bounds to AppKit global coordinates via `CoordinateMapper`.
public enum WindowInspector {
    /// System helper processes whose untitled/transparent overlay surfaces should never be snap targets.
    private static let ignoredSystemOwners: Set<String> = [
        "Window Server",
        "Wallpaper",
        "WindowManager",
        "TextInputMenuAgent",
        "CursorUIViewService",
        "UniversalControl",
        "PressAndHold",
        "OSDUIHelper",
        "talagent"
    ]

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

    /// Returns visible on-screen windows in front-to-back order, excluding SnapCast's own process
    /// and macOS 15 invisible/chrome helper windows.
    @MainActor
    public static func visibleWindows(
        excludingOwnProcess: Bool = true,
        minimumDimension: CGFloat = 16
    ) -> [WindowInfo] {
        let primaryHeight = primaryScreenHeight()
        guard primaryHeight > 0 else { return [] }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let maxOverlayLayer = Int(CGWindowLevelForKey(.screenSaverWindow))
        let screenSizes: [CGSize] = NSScreen.screens.map(\.frame.size)
        var bundleCache: [pid_t: String?] = [:]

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

            let layerInt = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            // Exclude desktop/wallpaper layers (< 0) and screen-saver/overlay layers.
            if layerInt < 0 || layerInt >= maxOverlayLayer {
                continue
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

            if shouldExcludeSystemHelper(
                ownerName: ownerName,
                title: title,
                layer: layerInt,
                cgRect: cgRect,
                screenSizes: screenSizes,
                primaryHeight: primaryHeight
            ) {
                continue
            }

            let bundleID: String?
            if let cached = bundleCache[ownerPID] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier
                bundleCache[ownerPID] = resolved
                bundleID = resolved
            }

            let appKitFrame = CoordinateMapper.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

            results.append(
                WindowInfo(
                    id: CGWindowID(windowNumber.uint32Value),
                    ownerName: ownerName,
                    title: title,
                    appKitFrame: appKitFrame,
                    ownerPID: ownerPID,
                    layer: layerInt,
                    cgFrame: cgRect,
                    bundleIdentifier: bundleID
                )
            )
        }

        return results
    }

    private static func shouldExcludeSystemHelper(
        ownerName: String,
        title: String,
        layer: Int,
        cgRect: CGRect,
        screenSizes: [CGSize],
        primaryHeight: CGFloat
    ) -> Bool {
        if ignoredSystemOwners.contains(ownerName) {
            return true
        }

        let matchesFullScreen = screenSizes.contains { size in
            cgRect.width >= size.width - 8 && cgRect.height >= size.height - 8
        }

        // Dock: keep only the compact visible Dock strip; discard full-screen Mission Control / desktop surfaces.
        if ownerName == "Dock" {
            if matchesFullScreen { return true }
            if title.isEmpty && cgRect.height > 180 && cgRect.width > 180 {
                return true
            }
            if layer == 0 && title.isEmpty {
                return true
            }
        }

        // Control Center / SystemUIServer: exclude invisible menu bar hit-strips while keeping open popovers.
        if ownerName == "Control Center" || ownerName == "SystemUIServer" {
            if title.isEmpty && cgRect.height <= 48 {
                return true
            }
            if title.isEmpty && cgRect.width > 500 && cgRect.minY <= 44 {
                return true
            }
        }

        // Notification Center: exclude transparent full-height/full-screen backing containers.
        if ownerName == "Notification Center" || ownerName == "NotificationCenter" {
            if matchesFullScreen { return true }
            if title.isEmpty && (cgRect.height >= primaryHeight - 60 || cgRect.width >= 700) {
                return true
            }
        }

        // Finder desktop window (layer 0 full-screen untitled surface if desktop elements leaked)
        if ownerName == "Finder" && title.isEmpty && matchesFullScreen && layer <= 0 {
            return true
        }

        return false
    }
}
