import CoreGraphics
import Foundation

/// 4-way visual pixel ruler measurement (Shottr-style) in screen-local AppKit bottom-left points.
public struct PixelRulerMeasurement: Sendable, Equatable {
    public let origin: CGPoint
    public let leftHit: CGPoint
    public let rightHit: CGPoint
    public let topHit: CGPoint
    public let bottomHit: CGPoint
    public let leftDistance: CGFloat
    public let rightDistance: CGFloat
    public let topDistance: CGFloat
    public let bottomDistance: CGFloat
    public let horizontalSpan: CGFloat
    public let verticalSpan: CGFloat

    public init(
        origin: CGPoint,
        leftHit: CGPoint,
        rightHit: CGPoint,
        topHit: CGPoint,
        bottomHit: CGPoint,
        leftDistance: CGFloat,
        rightDistance: CGFloat,
        topDistance: CGFloat,
        bottomDistance: CGFloat,
        horizontalSpan: CGFloat,
        verticalSpan: CGFloat
    ) {
        self.origin = origin
        self.leftHit = leftHit
        self.rightHit = rightHit
        self.topHit = topHit
        self.bottomHit = bottomHit
        self.leftDistance = leftDistance
        self.rightDistance = rightDistance
        self.topDistance = topDistance
        self.bottomDistance = bottomDistance
        self.horizontalSpan = horizontalSpan
        self.verticalSpan = verticalSpan
    }
}

/// Instant 4-way visual distance measurement engine operating directly on `VisualBoundaryMap`'s
/// precomputed 1x logical-point edge & color buffers in `< 0.1ms` with zero extra allocations.
public enum PixelRulerEngine {
    private static let edgeThreshold: UInt8 = 14
    private static let seedColorThreshold: Int = 18

    /// Casts 4 rays (Left, Right, Up, Down) from `localPoint` (screen-local AppKit bottom-left points)
    /// until hitting crisp visual edges or display bounds, returning exact distances & hit coordinates.
    public static func measure(
        at localPoint: CGPoint,
        in map: VisualBoundaryMap
    ) -> PixelRulerMeasurement? {
        guard map.width >= 4, map.height >= 4,
              map.screenSize.width > 0, map.screenSize.height > 0
        else {
            return nil
        }

        let clampedX = min(max(localPoint.x, 0), map.screenSize.width)
        let clampedY = min(max(localPoint.y, 0), map.screenSize.height)
        let origin = CGPoint(x: clampedX, y: clampedY)

        // Map screen-local AppKit bottom-left point -> 1x top-left pixel index
        let cx = min(max(Int(clampedX.rounded(.down)), 0), map.width - 1)
        let cy = min(max(Int((map.screenSize.height - clampedY).rounded(.down)), 0), map.height - 1)
        let (s0, s1, s2) = map.rawColorChannels(x: cx, y: cy)

        @inline(__always)
        func colorDiffFromSeed(x: Int, y: Int) -> Int {
            let (c0, c1, c2) = map.rawColorChannels(x: x, y: y)
            return max(abs(c0 - s0), max(abs(c1 - s1), abs(c2 - s2)))
        }

        // 1. Scan Left (decreasing x)
        // Because `edgeX[x, y] = diff(x, x-1)`, hitting an edge at pixel `x` means the vertical boundary sits at `x`.
        var leftEdgeX: CGFloat = 0
        if cx > 0 {
            var x = cx
            while x > 0 {
                if map.horizontalEdgeMagnitude(x: x, y: cy) >= edgeThreshold
                    || colorDiffFromSeed(x: x - 1, y: cy) >= seedColorThreshold
                {
                    leftEdgeX = CGFloat(x)
                    break
                }
                x -= 1
            }
        }

        // 2. Scan Right (increasing x)
        var rightEdgeX: CGFloat = CGFloat(map.width)
        if cx + 1 < map.width {
            var x = cx + 1
            while x < map.width {
                if map.horizontalEdgeMagnitude(x: x, y: cy) >= edgeThreshold
                    || colorDiffFromSeed(x: x, y: cy) >= seedColorThreshold
                {
                    rightEdgeX = CGFloat(x)
                    break
                }
                x += 1
            }
        }

        // 3. Scan Up in AppKit (decreasing top-left y)
        // `edgeY[x, y] = diff(y, y-1)`: hitting an edge at top-left `y` means the horizontal boundary sits at `y`.
        var topLeftTopY: CGFloat = 0
        if cy > 0 {
            var y = cy
            while y > 0 {
                if map.verticalEdgeMagnitude(x: cx, y: y) >= edgeThreshold
                    || colorDiffFromSeed(x: cx, y: y - 1) >= seedColorThreshold
                {
                    topLeftTopY = CGFloat(y)
                    break
                }
                y -= 1
            }
        }

        // 4. Scan Down in AppKit (increasing top-left y)
        var topLeftBottomY: CGFloat = CGFloat(map.height)
        if cy + 1 < map.height {
            var y = cy + 1
            while y < map.height {
                if map.verticalEdgeMagnitude(x: cx, y: y) >= edgeThreshold
                    || colorDiffFromSeed(x: cx, y: y) >= seedColorThreshold
                {
                    topLeftBottomY = CGFloat(y)
                    break
                }
                y += 1
            }
        }

        // Convert horizontal boundaries back to AppKit bottom-left Y coordinates
        let appKitTopY = min(max(map.screenSize.height - topLeftTopY, clampedY), map.screenSize.height)
        let appKitBottomY = min(max(map.screenSize.height - topLeftBottomY, 0), clampedY)
        let appKitLeftX = min(max(leftEdgeX, 0), clampedX)
        let appKitRightX = min(max(rightEdgeX, clampedX), map.screenSize.width)

        let leftHit = CGPoint(x: appKitLeftX, y: clampedY)
        let rightHit = CGPoint(x: appKitRightX, y: clampedY)
        let topHit = CGPoint(x: clampedX, y: appKitTopY)
        let bottomHit = CGPoint(x: clampedX, y: appKitBottomY)

        let leftDistance = max(0, clampedX - appKitLeftX)
        let rightDistance = max(0, appKitRightX - clampedX)
        let topDistance = max(0, appKitTopY - clampedY)
        let bottomDistance = max(0, clampedY - appKitBottomY)

        return PixelRulerMeasurement(
            origin: origin,
            leftHit: leftHit,
            rightHit: rightHit,
            topHit: topHit,
            bottomHit: bottomHit,
            leftDistance: leftDistance,
            rightDistance: rightDistance,
            topDistance: topDistance,
            bottomDistance: bottomDistance,
            horizontalSpan: max(0, appKitRightX - appKitLeftX),
            verticalSpan: max(0, appKitTopY - appKitBottomY)
        )
    }
}
