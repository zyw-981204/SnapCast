import CoreGraphics
import Foundation
import Testing
@testable import SnapCastCore

@Suite("BoundaryResolver Tests")
struct BoundaryResolverTests {

    @Test("Fuses 3 tiers into strictly monotonic innermost-to-outermost hierarchy and merges AX + Visual duplicates")
    func fusesAndDeduplicatesMonotonicHierarchy() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = CGRect(x: 0, y: 48, width: 1440, height: 828)
        let winRect = CGRect(x: 100, y: 100, width: 900, height: 650)

        let window = WindowInfo(
            id: 42,
            ownerName: "MockApp",
            title: "Main",
            appKitFrame: winRect,
            ownerPID: 999
        )

        let cursor = CGPoint(x: 260, y: 240)

        // AX button has 2pt outer focus padding; visual contour is pixel-tight inside it
        let axButton = BoundaryCandidate(
            rectLocal: CGRect(x: 198, y: 218, width: 124, height: 44),
            source: .accessibility,
            roleLabel: "按钮",
            confidence: 0.94,
            windowID: 42
        )
        let visualButton = BoundaryCandidate(
            rectLocal: CGRect(x: 200, y: 220, width: 120, height: 40),
            source: .visualContour,
            roleLabel: "控件",
            confidence: 0.88,
            windowID: 42
        )
        let visualCard = BoundaryCandidate(
            rectLocal: CGRect(x: 160, y: 160, width: 380, height: 280),
            source: .visualContour,
            roleLabel: "卡片",
            confidence: 0.86,
            windowID: 42
        )
        // Out-of-window leaking candidate MUST be rejected
        let leakingVision = BoundaryCandidate(
            rectLocal: CGRect(x: 20, y: 160, width: 400, height: 280),
            source: .visionRect,
            roleLabel: "图像区域",
            confidence: 0.90
        )

        var resolver = BoundaryResolver()
        let hierarchy = resolver.resolve(
            cursorLocal: cursor,
            screenFrame: screen,
            visibleFrame: visible,
            tier1Windows: [window],
            tier2AX: [axButton],
            tier3Visual: [visualButton, visualCard],
            tier3Vision: [leakingVision],
            timestamp: 1.0
        )

        // Expected levels: [Merged Button, Visual Card, Window, Workspace, Full Screen]
        #expect(hierarchy.count == 5)

        // Strictly ascending area and sequential depth 0..<count
        for idx in 0..<hierarchy.count {
            #expect(hierarchy.candidates[idx].depth == idx)
            if idx > 0 {
                #expect(hierarchy.candidates[idx].area > hierarchy.candidates[idx - 1].area)
            }
        }

        // Merged innermost button inherits AX's semantic roleLabel "按钮" AND Visual's tight rect!
        let mergedButton = hierarchy.candidates[0]
        #expect(mergedButton.roleLabel == "按钮")
        #expect(mergedButton.rectLocal == visualButton.rectLocal)

        // Leaking candidate was rejected (no candidate starts at x == 20)
        #expect(!hierarchy.candidates.contains { abs($0.rectLocal.minX - 20) < 1 })

        // Outermost candidate is always full screen
        #expect(hierarchy.candidates.last?.rectLocal == screen)
        #expect(hierarchy.candidates.last?.roleLabel == "全屏")
        #expect(hierarchy.levelDisplayText != nil)
    }

    @Test("Fast pointer sweep holds stable window level instead of flickering onto inner controls")
    func fastSweepVelocityHysteresisSelectsWindow() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let winRect = CGRect(x: 100, y: 100, width: 1000, height: 700)
        let window = WindowInfo(id: 7, ownerName: "MockApp", title: "W", appKitFrame: winRect, ownerPID: 500)

        let button = BoundaryCandidate(
            rectLocal: CGRect(x: 500, y: 400, width: 120, height: 40),
            source: .visualContour,
            roleLabel: "控件",
            confidence: 0.92,
            windowID: 7
        )

        var resolver = BoundaryResolver()

        // First sample at (200, 420) at t=1.000
        _ = resolver.resolve(
            cursorLocal: CGPoint(x: 200, y: 420),
            screenFrame: screen,
            visibleFrame: screen,
            tier1Windows: [window],
            tier2AX: [],
            tier3Visual: [],
            tier3Vision: [],
            timestamp: 1.000
        )

        // Fast sweep 350pt in 0.05s = 7000 pt/s (> 900 pt/s) -> should stick to enclosing window!
        let fastHierarchy = resolver.resolve(
            cursorLocal: CGPoint(x: 550, y: 420),
            screenFrame: screen,
            visibleFrame: screen,
            tier1Windows: [window],
            tier2AX: [],
            tier3Visual: [button],
            tier3Vision: [],
            timestamp: 1.050
        )
        #expect(fastHierarchy.activeCandidate?.source == .window)

        // Slow settle 8pt over 0.30s = 26 pt/s -> should snap cleanly to inner button!
        let slowHierarchy = resolver.resolve(
            cursorLocal: CGPoint(x: 558, y: 420),
            screenFrame: screen,
            visibleFrame: screen,
            tier1Windows: [window],
            tier2AX: [],
            tier3Visual: [button],
            tier3Vision: [],
            timestamp: 1.350
        )
        #expect(slowHierarchy.activeCandidate?.rectLocal == button.rectLocal)
    }
}
