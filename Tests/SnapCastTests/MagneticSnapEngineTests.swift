import CoreGraphics
import Testing
@testable import SnapCastCore

@Suite("MagneticSnapEngine Tests")
struct MagneticSnapEngineTests {

    @Test("Captures within 6pt, holds sticky until 7.5pt, releases past threshold, and respects Option bypass")
    func captureHysteresisReleaseAndBypass() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var engine = MagneticSnapEngine(
            screenBounds: bounds,
            structuralVerticalX: [300],
            structuralHorizontalY: [400],
            captureThreshold: 6.0,
            releaseThreshold: 7.5
        )

        // Within 6pt capture (295 -> snaps to 300)
        let r1 = engine.snapResizeRect(
            CGRect(x: 100, y: 100, width: 195, height: 200),
            activeEdges: [.right],
            bypass: false
        )
        #expect(r1.snappedX)
        #expect(!r1.snappedY)
        #expect(r1.rect.maxX == 300)
        #expect(r1.rect.minX == 100) // Non-active edge never moves
        #expect(r1.guides.count == 1)
        #expect(r1.guides[0].orientation == .vertical)
        #expect(r1.guides[0].position == 300)

        // Sticky hold at 307 (7pt away > 6pt capture, <= 7.5pt release)
        let r2 = engine.snapResizeRect(
            CGRect(x: 100, y: 100, width: 207, height: 200),
            activeEdges: [.right],
            bypass: false
        )
        #expect(r2.snappedX)
        #expect(r2.rect.maxX == 300)

        // Release at 309 (9pt away > 7.5pt release)
        let r3 = engine.snapResizeRect(
            CGRect(x: 100, y: 100, width: 209, height: 200),
            activeEdges: [.right],
            bypass: false
        )
        #expect(!r3.snappedX)
        #expect(r3.rect.maxX == 309)
        #expect(r3.guides.isEmpty)

        // Option bypass disables snap even when 1pt away from 300
        let bypassed = engine.snapResizeRect(
            CGRect(x: 100, y: 100, width: 199, height: 200),
            activeEdges: [.right],
            bypass: true
        )
        #expect(!bypassed.didSnap)
        #expect(bypassed.rect.maxX == 299)
        #expect(bypassed.guides.isEmpty)
    }

    @Test("snapMoveRect preserves exact dimensions while snapping edges to windows and structural dividers")
    func snapMovePreservesSize() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let winRect = CGRect(x: 400, y: 200, width: 500, height: 400)
        var engine = MagneticSnapEngine(
            screenBounds: bounds,
            windowRectsLocal: [winRect]
        )

        // Dragging a 200x150 box so its right edge is at 396 (4pt from window minX=400)
        // and its bottom edge is at 203 (3pt from window minY=200)
        let moved = engine.snapMoveRect(
            CGRect(x: 196, y: 203, width: 200, height: 150),
            bypass: false
        )
        #expect(moved.snappedX)
        #expect(moved.snappedY)
        #expect(moved.rect.width == 200)
        #expect(moved.rect.height == 150)
        #expect(moved.rect.maxX == 400)
        #expect(moved.rect.minY == 200)
        #expect(moved.guides.count == 2)
    }

    @Test("snapDrawRect snaps only moving corner opposite anchorPoint")
    func snapDrawSnapsMovingCornerOnly() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var engine = MagneticSnapEngine(
            screenBounds: bounds,
            structuralVerticalX: [102, 500],
            structuralHorizontalY: [102, 400]
        )

        // Anchor at (100, 100), dragging up-right toward (497, 396):
        // Moving corner (497, 396) snaps to (500, 400), anchor (100, 100) stays fixed (NOT pulled to 102!)
        let drawn = engine.snapDrawRect(
            CGRect(x: 100, y: 100, width: 397, height: 296),
            anchorPoint: CGPoint(x: 100, y: 100),
            bypass: false
        )
        #expect(drawn.rect == CGRect(x: 100, y: 100, width: 400, height: 300))
        #expect(drawn.snappedX)
        #expect(drawn.snappedY)
    }
}
