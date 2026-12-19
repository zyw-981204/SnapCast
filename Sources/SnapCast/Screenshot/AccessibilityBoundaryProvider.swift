import ApplicationServices
import CoreGraphics
import Foundation
import SnapCastCore

/// Tier 2 optional macOS Accessibility boundary provider.
///
/// Key design guarantees:
/// - **Strictly silent permission check** (`AXIsProcessTrustedWithOptions` with prompt = `false`).
///   Never prompts during a capture session; returns `[]` immediately if unauthorized.
/// - **PID-targeted `AXUIElementCreateApplication(pid)`** (NEVER `AXUIElementCreateSystemWide()`),
///   completely bypassing SnapCast's own `.screenSaver` overlay panel with zero flicker.
/// - **Batched IPC** via `AXUIElementCopyMultipleAttributeValues` (1 round-trip per ancestor level)
///   with a hard `12ms` timeout cap, `4pt` spatial grid cache, and per-PID circuit breaker.
public actor AccessibilityBoundaryProvider {
    private struct GridKey: Hashable {
        let windowID: CGWindowID
        let gx: Int
        let gy: Int
    }

    private var appElementsByPID: [pid_t: AXUIElement] = [:]
    private var gridCache: [GridKey: [BoundaryCandidate]] = [:]
    private var timeoutCountByPID: [pid_t: Int] = [:]
    private var blacklistedPIDs: Set<pid_t> = []

    private let ipcTimeoutSeconds: Float = 0.012
    private let maxWalkDepth: Int = 14
    private let maxTotalWalkSeconds: CFAbsoluteTime = 0.014

    private static let wrapperRoles: Set<String> = [
        "AXGroup",
        "AXScrollArea",
        "AXSplitGroup",
        "AXWebArea",
        "AXLayoutArea",
        "AXUnknown"
    ]

    public init() {}

    /// Silently checks Accessibility trust without ever displaying a system permission dialog.
    public static func isAuthorized() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanFalse!] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Queries the accessibility sub-element hierarchy of `targetWindow`'s owning process at
    /// `cgPoint` (Quartz global top-left coordinates), returning clamped screen-local AppKit candidates.
    public func query(
        cgPoint: CGPoint,
        targetWindow: WindowInfo,
        screenFrame: CGRect,
        primaryScreenHeight: CGFloat
    ) -> [BoundaryCandidate] {
        guard Self.isAuthorized() else { return [] }
        let pid = targetWindow.ownerPID
        guard pid > 0, !blacklistedPIDs.contains(pid) else { return [] }

        let key = GridKey(
            windowID: targetWindow.id,
            gx: Int((cgPoint.x / 4.0).rounded(.down)),
            gy: Int((cgPoint.y / 4.0).rounded(.down))
        )
        if let cached = gridCache[key] {
            return cached
        }

        let appElement: AXUIElement
        if let existing = appElementsByPID[pid] {
            appElement = existing
        } else {
            let created = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(created, ipcTimeoutSeconds)
            appElementsByPID[pid] = created
            appElement = created
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        var hitElement: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(
            appElement,
            Float(cgPoint.x),
            Float(cgPoint.y),
            &hitElement
        )

        let hitElapsed = CFAbsoluteTimeGetCurrent() - startTime
        if status == .cannotComplete || hitElapsed > Double(ipcTimeoutSeconds) * 1.5 {
            recordTimeout(for: pid)
            return []
        }

        guard status == .success, let startElement = hitElement else {
            gridCache[key] = []
            return []
        }

        let screenBounds = CGRect(origin: .zero, size: screenFrame.size)
        let windowLocal = CoordinateMapper.clampRect(
            CoordinateMapper.appKitRectToScreenLocal(targetWindow.appKitFrame, screenFrame: screenFrame),
            to: screenBounds
        )
        let windowArea = max(1.0, windowLocal.width * windowLocal.height)

        var collected: [(candidate: BoundaryCandidate, isWrapper: Bool)] = []
        collected.reserveCapacity(maxWalkDepth)

        var current: AXUIElement? = startElement
        var depth = 0

        let attributeNames: [CFString] = [
            kAXPositionAttribute as CFString,
            kAXSizeAttribute as CFString,
            kAXRoleAttribute as CFString,
            kAXSubroleAttribute as CFString,
            kAXTitleAttribute as CFString,
            kAXParentAttribute as CFString
        ]
        let attributesCF = attributeNames as CFArray

        while let element = current, depth < maxWalkDepth {
            if CFAbsoluteTimeGetCurrent() - startTime > maxTotalWalkSeconds {
                recordTimeout(for: pid)
                break
            }

            // Per HIServices/AXUIElement.h, messaging timeouts apply per handle — enforce 12ms on every walked node.
            AXUIElementSetMessagingTimeout(element, ipcTimeoutSeconds)

            var valuesRef: CFArray?
            let batchStatus = AXUIElementCopyMultipleAttributeValues(
                element,
                attributesCF,
                AXCopyMultipleAttributeOptions(rawValue: 0),
                &valuesRef
            )
            if batchStatus == .cannotComplete {
                recordTimeout(for: pid)
                break
            }
            guard batchStatus == .success,
                  let values = valuesRef as? [Any],
                  values.count == 6
            else {
                break
            }

            let role = (values[2] as? String) ?? ""
            let subrole = (values[3] as? String) ?? ""
            let parentElement: AXUIElement? = {
                let raw = values[5] as AnyObject
                guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
                return (raw as! AXUIElement)
            }()

            if role == "AXApplication" || role == "AXSystemWide" {
                break
            }

            if let cgRect = extractCGRect(positionValue: values[0], sizeValue: values[1]) {
                let appKitRect = CoordinateMapper.cgRectToAppKit(cgRect, primaryScreenHeight: primaryScreenHeight)
                let localRaw = CoordinateMapper.appKitRectToScreenLocal(appKitRect, screenFrame: screenFrame)
                let clampedToScreen = CoordinateMapper.clampRect(localRaw, to: screenBounds)

                // Ensure element belongs inside the target frontmost window (prevents same-PID background leak)
                if clampedToScreen.intersects(windowLocal) {
                    let clampedToWin = CoordinateMapper.clampRect(clampedToScreen, to: windowLocal)
                    let area = clampedToWin.width * clampedToWin.height
                    if clampedToWin.width >= 16, clampedToWin.height >= 16, area < windowArea * 0.985 {
                        let isWrapper = Self.wrapperRoles.contains(role)
                        let label = localizedRoleLabel(role: role, subrole: subrole)
                        let confidence: Float = isWrapper ? 0.80 : 0.94

                        let cand = BoundaryCandidate(
                            rectLocal: clampedToWin,
                            source: .accessibility,
                            roleLabel: label,
                            confidence: confidence,
                            windowID: targetWindow.id,
                            depth: depth
                        )
                        collected.append((cand, isWrapper))
                    }

                    if role == "AXWindow" || area >= windowArea * 0.985 {
                        break
                    }
                }
            }

            if role == "AXWindow" {
                break
            }

            current = parentElement
            depth += 1
        }

        let filtered = filterRedundantWrappers(collected)
        gridCache[key] = filtered
        return filtered
    }

    /// Releases cached AX references and spatial lookups at session teardown.
    public func clearCache() {
        gridCache.removeAll()
        appElementsByPID.removeAll()
        timeoutCountByPID.removeAll()
        blacklistedPIDs.removeAll()
    }

    // MARK: - Private Helpers

    private func recordTimeout(for pid: pid_t) {
        let count = (timeoutCountByPID[pid] ?? 0) + 1
        timeoutCountByPID[pid] = count
        if count >= 2 {
            blacklistedPIDs.insert(pid)
        }
    }

    private func extractCGRect(positionValue: Any, sizeValue: Any) -> CGRect? {
        let posObj = positionValue as AnyObject
        let sizeObj = sizeValue as AnyObject
        guard CFGetTypeID(posObj) == AXValueGetTypeID(),
              CFGetTypeID(sizeObj) == AXValueGetTypeID()
        else {
            return nil
        }

        let posAX = posObj as! AXValue
        let sizeAX = sizeObj as! AXValue

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetType(posAX) == .cgPoint,
              AXValueGetType(sizeAX) == .cgSize,
              AXValueGetValue(posAX, .cgPoint, &pt),
              AXValueGetValue(sizeAX, .cgSize, &sz),
              sz.width.isFinite, sz.height.isFinite,
              pt.x.isFinite, pt.y.isFinite,
              sz.width >= 1, sz.height >= 1
        else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private func filterRedundantWrappers(
        _ entries: [(candidate: BoundaryCandidate, isWrapper: Bool)]
    ) -> [BoundaryCandidate] {
        var kept: [(candidate: BoundaryCandidate, isWrapper: Bool)] = []
        kept.reserveCapacity(entries.count)

        for entry in entries {
            if let dupIdx = kept.firstIndex(where: { isTightMatch($0.candidate.rectLocal, entry.candidate.rectLocal) }) {
                let existing = kept[dupIdx]
                // Prefer semantic non-wrapper roles over generic AXGroup / AXScrollArea wrappers
                if existing.isWrapper && !entry.isWrapper {
                    kept[dupIdx] = entry
                }
            } else {
                kept.append(entry)
            }
        }
        return kept.map(\.candidate)
    }

    private func isTightMatch(_ a: CGRect, _ b: CGRect) -> Bool {
        if abs(a.minX - b.minX) <= 3.0 && abs(a.maxX - b.maxX) <= 3.0
            && abs(a.minY - b.minY) <= 3.0 && abs(a.maxY - b.maxY) <= 3.0
        {
            return true
        }
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
        let interArea = inter.width * inter.height
        let unionArea = a.width * a.height + b.width * b.height - interArea
        return unionArea > 0 && (interArea / unionArea) >= 0.94
    }

    private func localizedRoleLabel(role: String, subrole: String) -> String {
        switch role {
        case "AXButton", "AXPopUpButton", "AXMenuButton", "AXRadioButton", "AXCheckBox":
            return "按钮"
        case "AXImage":
            return "图片"
        case "AXToolbar":
            return "工具栏"
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
            return "输入框"
        case "AXStaticText", "AXLink":
            return "文字"
        case "AXTable", "AXOutline", "AXList":
            return "列表"
        case "AXRow", "AXCell":
            return "条目"
        case "AXTabGroup":
            return "标签页"
        case "AXSheet", "AXPopover", "AXDialog":
            return "弹窗"
        case "AXMenu", "AXMenuBar":
            return "菜单"
        case "AXSplitGroup":
            return "分栏"
        default:
            if subrole == "AXOutlineRow" || subrole == "AXTableRow" {
                return "条目"
            }
            if subrole == "AXDialog" || subrole == "AXSystemDialog" {
                return "弹窗"
            }
            return "区域"
        }
    }
}
