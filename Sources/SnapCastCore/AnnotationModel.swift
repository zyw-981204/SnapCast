import CoreGraphics
import Foundation

/// Interactive annotation tools available in the screenshot editor.
public enum AnnotationTool: String, CaseIterable, Sendable, Codable {
    case select
    case rect
    case ellipse
    case arrow
    case pen
    case text
    case stepNumber
    case mosaic
    case blur
}

/// Platform-neutral sRGB color value safe for `Sendable` models and `Codable` persistence.
public struct RGBAColor: Sendable, Equatable, Codable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(max(r, 0.0), 1.0)
        self.g = min(max(g, 0.0), 1.0)
        self.b = min(max(b, 0.0), 1.0)
        self.a = min(max(a, 0.0), 1.0)
    }

    /// Curated Feishu-inspired high-contrast annotation color swatches.
    public static let palette: [RGBAColor] = [
        RGBAColor(r: 0.961, g: 0.290, b: 0.271), // #F54A45 Red
        RGBAColor(r: 1.000, g: 0.533, b: 0.000), // #FF8800 Orange
        RGBAColor(r: 1.000, g: 0.776, b: 0.039), // #FFC60A Yellow
        RGBAColor(r: 0.204, g: 0.780, b: 0.349), // #34C759 Green
        RGBAColor(r: 0.200, g: 0.439, b: 1.000), // #3370FF Feishu Blue
        RGBAColor(r: 0.498, g: 0.231, b: 0.961), // #7F3BF5 Purple
        RGBAColor(r: 1.000, g: 1.000, b: 1.000), // #FFFFFF White
        RGBAColor(r: 0.122, g: 0.137, b: 0.161)  // #1F2329 Ink Black
    ]

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var hexString: String {
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    /// Perceived relative luminance (0 = dark, 1 = light), useful for choosing contrasting backdrops.
    public var relativeLuminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

/// A single vector or pixel-effect annotation stored in selection-local bottom-left coordinates (points).
public struct AnnotationItem: Sendable, Equatable, Identifiable, Codable {
    public let id: UUID
    public var tool: AnnotationTool
    public var rect: CGRect
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var color: RGBAColor
    public var lineWidth: CGFloat
    public var text: String
    public var stepNumber: Int
    public var mosaicScale: CGFloat

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        rect: CGRect = .zero,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        color: RGBAColor = RGBAColor.palette[0],
        lineWidth: CGFloat = 4.0,
        text: String = "",
        stepNumber: Int = 1,
        mosaicScale: CGFloat = 12.0
    ) {
        self.id = id
        self.tool = tool
        self.rect = rect
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.color = color
        self.lineWidth = lineWidth
        self.text = text
        self.stepNumber = stepNumber
        self.mosaicScale = mosaicScale
    }

    /// Returns the effective standardized rectangle for rect-based tools, falling back to
    /// `startPoint` / `endPoint` if `rect` is empty.
    public var effectiveRect: CGRect {
        let std = rect.standardized
        if std.width > 0 || std.height > 0 {
            return std
        }
        if startPoint != endPoint {
            return CGRect(
                x: min(startPoint.x, endPoint.x),
                y: min(startPoint.y, endPoint.y),
                width: abs(endPoint.x - startPoint.x),
                height: abs(endPoint.y - startPoint.y)
            )
        }
        return std
    }

    /// Returns the center point for `.stepNumber` badges, supporting either `startPoint` or `rect`.
    public var effectiveStepCenter: CGPoint {
        if startPoint != .zero || rect == .zero {
            return startPoint
        }
        let std = rect.standardized
        return CGPoint(x: std.midX, y: std.midY)
    }

    /// Returns the badge radius for `.stepNumber`.
    public var stepBadgeRadius: CGFloat {
        max(13.0, lineWidth * 2.5 + 6.0)
    }

    /// Returns the font size used for `.text` annotations based on `lineWidth`.
    public var textFontSize: CGFloat {
        max(14.0, lineWidth * 4.0 + 6.0)
    }

    /// Returns a copy of this annotation translated by `(dx, dy)`.
    public func translated(dx: CGFloat, dy: CGFloat) -> AnnotationItem {
        var copy = self
        switch tool {
        case .rect, .ellipse, .mosaic, .blur:
            if copy.rect != .zero || (copy.startPoint == .zero && copy.endPoint == .zero && copy.points.isEmpty) {
                copy.rect.origin.x += dx
                copy.rect.origin.y += dy
            }
            if copy.startPoint != .zero || copy.endPoint != .zero {
                copy.startPoint.x += dx
                copy.startPoint.y += dy
                copy.endPoint.x += dx
                copy.endPoint.y += dy
            }
            if !copy.points.isEmpty {
                copy.points = copy.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            }
        case .arrow:
            copy.startPoint.x += dx
            copy.startPoint.y += dy
            copy.endPoint.x += dx
            copy.endPoint.y += dy
            if copy.rect != .zero {
                copy.rect.origin.x += dx
                copy.rect.origin.y += dy
            }
        case .pen:
            copy.points = copy.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            if copy.rect != .zero {
                copy.rect.origin.x += dx
                copy.rect.origin.y += dy
            }
        case .text:
            let hasRect = copy.rect != .zero
            let hasStart = copy.startPoint != .zero
            if hasRect || !hasStart {
                copy.rect.origin.x += dx
                copy.rect.origin.y += dy
            }
            if hasStart || !hasRect {
                copy.startPoint.x += dx
                copy.startPoint.y += dy
            }
        case .stepNumber:
            let hasRect = copy.rect != .zero
            let hasStart = copy.startPoint != .zero
            if hasStart || !hasRect {
                copy.startPoint.x += dx
                copy.startPoint.y += dy
            }
            if hasRect {
                copy.rect.origin.x += dx
                copy.rect.origin.y += dy
            }
        case .select:
            break
        }
        return copy
    }
}

/// Immutable-history value-type document managing annotations with Undo/Redo and hit-testing.
public struct AnnotationDocument: Sendable, Equatable {
    public private(set) var items: [AnnotationItem]
    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public init(items: [AnnotationItem] = []) {
        self.items = items
    }

    public mutating func add(_ item: AnnotationItem) {
        recordUndoSnapshot()
        items.append(item)
    }

    /// Appends multiple annotations under a single undo snapshot so one `⌘Z` reverts the entire batch
    /// (used by one-click Smart Privacy Redact).
    public mutating func addBatch(_ newItems: [AnnotationItem]) {
        guard !newItems.isEmpty else { return }
        recordUndoSnapshot()
        items.append(contentsOf: newItems)
    }

    public mutating func update(_ item: AnnotationItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            return
        }
        guard items[index] != item else {
            return
        }
        recordUndoSnapshot()
        items[index] = item
    }

    /// Translates the annotation identified by `id` by `(delta.x, delta.y)`.
    public mutating func move(id: UUID, delta: CGPoint) {
        moveBy(id: id, dx: delta.x, dy: delta.y)
    }

    /// Translates the annotation identified by `id` by `(delta.dx, delta.dy)`.
    public mutating func move(id: UUID, delta: CGVector) {
        moveBy(id: id, dx: delta.dx, dy: delta.dy)
    }

    /// Translates the annotation identified by `id` by `(delta.width, delta.height)`.
    public mutating func move(id: UUID, delta: CGSize) {
        moveBy(id: id, dx: delta.width, dy: delta.height)
    }

    public mutating func delete(id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        recordUndoSnapshot()
        items.remove(at: index)
    }

    public mutating func undo() {
        guard let previous = undoStack.popLast() else {
            return
        }
        redoStack.append(items)
        items = previous
    }

    public mutating func redo() {
        guard let next = redoStack.popLast() else {
            return
        }
        undoStack.append(items)
        items = next
    }

    public mutating func clear() {
        guard !items.isEmpty else {
            return
        }
        recordUndoSnapshot()
        items.removeAll()
    }

    public func nextStepNumber() -> Int {
        let maxStep = items
            .filter { $0.tool == .stepNumber }
            .map(\.stepNumber)
            .max() ?? 0
        return maxStep + 1
    }

    /// Hit-tests annotations top-to-bottom at `point` (selection-local bottom-left coordinates).
    /// First prioritizes direct strokes, badges, text, and filled mosaic/blur regions; if none match,
    /// falls back to the interior of rectangles/ellipses so dragging hollow shapes feels effortless.
    public func hitTest(point: CGPoint, tolerance: CGFloat = 8.0) -> UUID? {
        let tol = max(tolerance, 1.0)

        // Pass 1: exact strokes, arrows, pens, badges, text, and mosaic/blur areas
        for item in items.reversed() {
            if primaryHitTest(item: item, point: point, tolerance: tol) {
                return item.id
            }
        }

        // Pass 2: interior fallback for hollow shapes (rect / ellipse)
        for item in items.reversed() {
            switch item.tool {
            case .rect:
                let r = item.effectiveRect.insetBy(dx: -tol, dy: -tol)
                if r.contains(point) {
                    return item.id
                }
            case .ellipse:
                let r = item.effectiveRect
                if r.width > 0, r.height > 0 {
                    let rx = r.width / 2.0 + tol
                    let ry = r.height / 2.0 + tol
                    let dx = (point.x - r.midX) / rx
                    let dy = (point.y - r.midY) / ry
                    if dx * dx + dy * dy <= 1.0 {
                        return item.id
                    }
                }
            default:
                break
            }
        }

        return nil
    }

    // MARK: - Private Helpers

    private mutating func recordUndoSnapshot() {
        undoStack.append(items)
        redoStack.removeAll()
    }

    private mutating func moveBy(id: UUID, dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else {
            return
        }
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return
        }
        recordUndoSnapshot()
        items[index] = items[index].translated(dx: dx, dy: dy)
    }

    private func primaryHitTest(item: AnnotationItem, point: CGPoint, tolerance: CGFloat) -> Bool {
        let strokePad = max(tolerance, item.lineWidth / 2.0 + 4.0)

        switch item.tool {
        case .select:
            return false

        case .rect:
            let r = item.effectiveRect
            guard r.width > 0 || r.height > 0 else { return false }
            let outer = r.insetBy(dx: -strokePad, dy: -strokePad)
            guard outer.contains(point) else { return false }
            let inner = r.insetBy(dx: strokePad, dy: strokePad)
            if inner.width > 0 && inner.height > 0 && inner.contains(point) {
                return false
            }
            return true

        case .ellipse:
            let r = item.effectiveRect
            guard r.width > 0, r.height > 0 else { return false }
            let rx = r.width / 2.0
            let ry = r.height / 2.0
            let outerRx = rx + strokePad
            let outerRy = ry + strokePad
            let oDx = (point.x - r.midX) / outerRx
            let oDy = (point.y - r.midY) / outerRy
            guard oDx * oDx + oDy * oDy <= 1.0 else { return false }

            let innerRx = rx - strokePad
            let innerRy = ry - strokePad
            if innerRx > 0, innerRy > 0 {
                let iDx = (point.x - r.midX) / innerRx
                let iDy = (point.y - r.midY) / innerRy
                if iDx * iDx + iDy * iDy < 1.0 {
                    return false
                }
            }
            return true

        case .arrow:
            let (start, end) = arrowEndpoints(for: item)
            return distanceFromPoint(point, toSegmentStart: start, end: end) <= strokePad

        case .pen:
            guard !item.points.isEmpty else { return false }
            if item.points.count == 1 {
                return hypot(point.x - item.points[0].x, point.y - item.points[0].y) <= strokePad
            }
            for i in 0..<(item.points.count - 1) {
                if distanceFromPoint(point, toSegmentStart: item.points[i], end: item.points[i + 1]) <= strokePad {
                    return true
                }
            }
            return false

        case .text:
            let box = estimatedTextRect(for: item).insetBy(dx: -tolerance, dy: -tolerance)
            return box.contains(point)

        case .stepNumber:
            let center = item.effectiveStepCenter
            return hypot(point.x - center.x, point.y - center.y) <= (item.stepBadgeRadius + tolerance)

        case .mosaic, .blur:
            let r = item.effectiveRect
            if r.width > 0 && r.height > 0 {
                return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
            }
            if !item.points.isEmpty {
                let brushPad = max(tolerance, max(item.lineWidth * 1.5, 9.0))
                if item.points.count == 1 {
                    return hypot(point.x - item.points[0].x, point.y - item.points[0].y) <= brushPad
                }
                for i in 0..<(item.points.count - 1) {
                    if distanceFromPoint(point, toSegmentStart: item.points[i], end: item.points[i + 1]) <= brushPad {
                        return true
                    }
                }
            }
            return false
        }
    }

    private func arrowEndpoints(for item: AnnotationItem) -> (CGPoint, CGPoint) {
        if item.startPoint != .zero || item.endPoint != .zero {
            return (item.startPoint, item.endPoint)
        }
        let r = item.rect.standardized
        return (CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY))
    }

    private func estimatedTextRect(for item: AnnotationItem) -> CGRect {
        let std = item.rect.standardized
        if std.width > 4 && std.height > 4 {
            return std
        }
        let origin = (std.origin != .zero) ? std.origin : item.startPoint
        let fontSize = item.textFontSize
        let lines = item.text.split(separator: "\n", omittingEmptySubsequences: false)
        let maxChars = max(1, lines.map(\.count).max() ?? 1)
        let width = max(std.width, CGFloat(maxChars) * fontSize * 0.65 + 16.0)
        let height = max(std.height, CGFloat(max(1, lines.count)) * (fontSize * 1.35) + 8.0)
        return CGRect(x: origin.x, y: origin.y, width: width, height: height)
    }

    private func distanceFromPoint(_ p: CGPoint, toSegmentStart a: CGPoint, end b: CGPoint) -> CGFloat {
        let abX = b.x - a.x
        let abY = b.y - a.y
        let lenSq = abX * abX + abY * abY
        if lenSq <= 1e-6 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * abX + (p.y - a.y) * abY) / lenSq))
        let projX = a.x + t * abX
        let projY = a.y + t * abY
        return hypot(p.x - projX, p.y - projY)
    }
}
