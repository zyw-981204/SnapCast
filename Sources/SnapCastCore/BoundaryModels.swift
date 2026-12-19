import CoreGraphics
import Foundation

/// Origin tier that produced a detected boundary candidate.
public enum BoundarySource: Int, Sendable, Equatable, Hashable, Codable, Comparable {
    /// Tier 3a: Real-time 1x pixel edge raycast / bounded flood-box on frozen display image.
    case visualContour = 0
    /// Tier 3b: Async Vision rectangle / clustered text-block structural proposals.
    case visionRect = 1
    /// Tier 2: macOS Accessibility (`AXUIElement`) native sub-element tree.
    case accessibility = 2
    /// Tier 1: Zero-permission `CGWindowListCopyWindowInfo` window bounds.
    case window = 3
    /// Outermost display fallback (`visibleFrame` workspace or full `bounds`).
    case screen = 4

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A single candidate rectangle in screen-local AppKit coordinates (bottom-left origin, points).
public struct BoundaryCandidate: Sendable, Equatable, Identifiable {
    public let id: String
    public let rectLocal: CGRect
    public let source: BoundarySource
    public let roleLabel: String
    public let confidence: Float
    public let windowID: CGWindowID?
    public let depth: Int

    public var area: CGFloat {
        let r = rectLocal.standardized
        return max(0, r.width) * max(0, r.height)
    }

    public init(
        id: String? = nil,
        rectLocal: CGRect,
        source: BoundarySource,
        roleLabel: String,
        confidence: Float = 1.0,
        windowID: CGWindowID? = nil,
        depth: Int = 0
    ) {
        let std = rectLocal.standardized
        self.rectLocal = std
        self.source = source
        self.roleLabel = roleLabel
        self.confidence = min(max(confidence, 0.0), 1.0)
        self.windowID = windowID
        self.depth = depth
        if let explicitID = id {
            self.id = explicitID
        } else {
            let rx = Int((std.minX / 2.0).rounded())
            let ry = Int((std.minY / 2.0).rounded())
            let rw = Int((std.width / 2.0).rounded())
            let rh = Int((std.height / 2.0).rounded())
            self.id = "\(source.rawValue):\(windowID ?? 0):\(rx),\(ry),\(rw),\(rh)"
        }
    }

    /// Returns a copy with an updated depth index.
    public func withDepth(_ newDepth: Int) -> BoundaryCandidate {
        BoundaryCandidate(
            id: id,
            rectLocal: rectLocal,
            source: source,
            roleLabel: roleLabel,
            confidence: confidence,
            windowID: windowID,
            depth: newDepth
        )
    }
}

/// Ordered hierarchy of nested boundary candidates under a cursor point, sorted strictly
/// from innermost (smallest area, index 0) to outermost (largest area / full screen).
public struct BoundaryHierarchy: Sendable, Equatable {
    public let candidates: [BoundaryCandidate]
    public let defaultIndex: Int
    public let activeIndex: Int
    public let cursorLocal: CGPoint

    public var count: Int { candidates.count }
    public var isEmpty: Bool { candidates.isEmpty }

    public var activeCandidate: BoundaryCandidate? {
        guard !candidates.isEmpty else { return nil }
        let idx = min(max(activeIndex, 0), candidates.count - 1)
        return candidates[idx]
    }

    public var defaultCandidate: BoundaryCandidate? {
        guard !candidates.isEmpty else { return nil }
        let idx = min(max(defaultIndex, 0), candidates.count - 1)
        return candidates[idx]
    }

    /// Compact level indicator label for minimal HUD pills (e.g. `"卡片 · 2/4"`).
    public var levelDisplayText: String? {
        guard let active = activeCandidate, candidates.count > 1 else {
            return activeCandidate?.roleLabel
        }
        let clampedIdx = min(max(activeIndex, 0), candidates.count - 1)
        return "\(active.roleLabel) · \(clampedIdx + 1)/\(candidates.count)"
    }

    public init(
        candidates: [BoundaryCandidate],
        defaultIndex: Int,
        activeIndex: Int? = nil,
        cursorLocal: CGPoint
    ) {
        self.candidates = candidates
        if candidates.isEmpty {
            self.defaultIndex = 0
            self.activeIndex = 0
        } else {
            let clampedDefault = min(max(defaultIndex, 0), candidates.count - 1)
            self.defaultIndex = clampedDefault
            let rawActive = activeIndex ?? clampedDefault
            self.activeIndex = min(max(rawActive, 0), candidates.count - 1)
        }
        self.cursorLocal = cursorLocal
    }

    /// Returns a copy with `activeIndex` clamped to `[0, candidates.count - 1]`.
    public func withActiveIndex(_ index: Int) -> BoundaryHierarchy {
        BoundaryHierarchy(
            candidates: candidates,
            defaultIndex: defaultIndex,
            activeIndex: index,
            cursorLocal: cursorLocal
        )
    }
}

/// Identifies one of the four edges of a rectangle in screen-local AppKit coordinates
/// (`left == minX`, `right == maxX`, `bottom == minY`, `top == maxY`).
public enum RectEdge: String, CaseIterable, Hashable, Sendable, Codable {
    case left
    case right
    case bottom
    case top

    public static let minX: RectEdge = .left
    public static let maxX: RectEdge = .right
    public static let minY: RectEdge = .bottom
    public static let maxY: RectEdge = .top
}

/// Orientation of a magnetic snap alignment guide hairline.
public enum SnapGuideOrientation: String, Sendable, Equatable, Codable {
    case vertical
    case horizontal
}

/// Visual alignment guide line emitted by `MagneticSnapEngine` when an edge snaps.
public struct SnapGuide: Sendable, Equatable {
    public let orientation: SnapGuideOrientation
    /// X coordinate for `.vertical`, Y coordinate for `.horizontal` (screen-local AppKit points).
    public let position: CGFloat
    /// Start extent along the perpendicular axis (minY for `.vertical`, minX for `.horizontal`).
    public let spanStart: CGFloat
    /// End extent along the perpendicular axis (maxY for `.vertical`, maxX for `.horizontal`).
    public let spanEnd: CGFloat
    public let source: BoundarySource

    public var startPoint: CGPoint {
        switch orientation {
        case .vertical:
            return CGPoint(x: position, y: spanStart)
        case .horizontal:
            return CGPoint(x: spanStart, y: position)
        }
    }

    public var endPoint: CGPoint {
        switch orientation {
        case .vertical:
            return CGPoint(x: position, y: spanEnd)
        case .horizontal:
            return CGPoint(x: spanEnd, y: position)
        }
    }

    public init(
        orientation: SnapGuideOrientation,
        position: CGFloat,
        spanStart: CGFloat,
        spanEnd: CGFloat,
        source: BoundarySource
    ) {
        self.orientation = orientation
        self.position = position
        self.spanStart = min(spanStart, spanEnd)
        self.spanEnd = max(spanStart, spanEnd)
        self.source = source
    }
}

/// Output of `MagneticSnapEngine` containing the snapped rect and visual guide hairlines.
public struct MagneticSnapResult: Sendable, Equatable {
    public let rect: CGRect
    public let guides: [SnapGuide]
    public let snappedX: Bool
    public let snappedY: Bool

    public var didSnap: Bool { snappedX || snappedY }

    public init(
        rect: CGRect,
        guides: [SnapGuide] = [],
        snappedX: Bool = false,
        snappedY: Bool = false
    ) {
        self.rect = rect.standardized
        self.guides = guides
        self.snappedX = snappedX
        self.snappedY = snappedY
    }
}

/// Auto-trim crop refinement mode applied to an active selection rectangle.
public enum AutoTrimMode: Sendable, Equatable {
    /// Trims razor-tight to the detected foreground content bounding box (0pt margin).
    case tight
    /// Expands the tight content bounding box symmetrically by `margin` points on all 4 sides,
    /// clamped cleanly within the display bounds.
    case padded(CGFloat)

    /// Balanced default breathing margin (+16pt).
    public static let smartPadded: AutoTrimMode = .padded(16.0)
}
