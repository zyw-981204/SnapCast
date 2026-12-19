import CoreGraphics
import Testing
@testable import SnapCastCore

@Suite("CoordinateMapper Tests")
struct CoordinateMapperTests {

    @Test("CG rect to AppKit and round-trip on primary display")
    func cgRectToAppKitAndRoundTripPrimaryDisplay() {
        let primaryHeight: CGFloat = 1080
        let cgRect = CGRect(x: 100, y: 50, width: 800, height: 600)
        let appKit = CoordinateMapper.cgRectToAppKit(cgRect, primaryScreenHeight: primaryHeight)

        #expect(appKit == CGRect(x: 100, y: 430, width: 800, height: 600))

        let roundTrip = CoordinateMapper.appKitRectToCG(appKit, primaryScreenHeight: primaryHeight)
        #expect(roundTrip == cgRect)
    }

    @Test("CG rect to AppKit across multi-monitor layouts (above & right)")
    func cgRectToAppKitMultiMonitor() {
        let primaryHeight: CGFloat = 1080

        // Secondary display directly above primary (CG y is negative: -900, height 900)
        let aboveCG = CGRect(x: 0, y: -900, width: 1440, height: 900)
        let aboveAppKit = CoordinateMapper.cgRectToAppKit(aboveCG, primaryScreenHeight: primaryHeight)
        #expect(aboveAppKit == CGRect(x: 0, y: 1080, width: 1440, height: 900))
        #expect(CoordinateMapper.appKitRectToCG(aboveAppKit, primaryScreenHeight: primaryHeight) == aboveCG)

        // Secondary display to the right, bottom-aligned with primary, height 900 -> CG y = 1080 - 900 = 180
        let rightCG = CGRect(x: 1920, y: 180, width: 1440, height: 900)
        let rightAppKit = CoordinateMapper.cgRectToAppKit(rightCG, primaryScreenHeight: primaryHeight)
        #expect(rightAppKit == CGRect(x: 1920, y: 0, width: 1440, height: 900))
    }

    @Test("AppKit global to screen-local and back")
    func appKitRectToScreenLocal() {
        let secondaryScreen = CGRect(x: 1920, y: 100, width: 1440, height: 900)
        let globalRect = CGRect(x: 2020, y: 250, width: 400, height: 300)

        let local = CoordinateMapper.appKitRectToScreenLocal(globalRect, screenFrame: secondaryScreen)
        #expect(local == CGRect(x: 100, y: 150, width: 400, height: 300))

        let back = CoordinateMapper.screenLocalRectToAppKit(local, screenFrame: secondaryScreen)
        #expect(back == globalRect)
    }

    @Test("Screen-local bottom-left rect to top-left Retina pixel rect with clamping")
    func screenLocalToPixelRectRetinaAndClamping() {
        let screenSize = CGSize(width: 1440, height: 900)

        // Local bottom-left rect: x=100, y=200, w=300, h=400 => top edge at 600, top-left y = 900 - 600 = 300
        let local = CGRect(x: 100, y: 200, width: 300, height: 400)
        let pixel2x = CoordinateMapper.screenLocalToPixelRect(local, screenSize: screenSize, scale: 2.0)
        #expect(pixel2x == CGRect(x: 200, y: 600, width: 600, height: 800))

        let pixel1x = CoordinateMapper.screenLocalToPixelRect(local, screenSize: screenSize, scale: 1.0)
        #expect(pixel1x == CGRect(x: 100, y: 300, width: 300, height: 400))

        // Overflowing rect gets safely clamped to image bounds
        let overflow = CGRect(x: -50, y: 800, width: 200, height: 200)
        let clampedPixels = CoordinateMapper.screenLocalToPixelRect(overflow, screenSize: screenSize, scale: 2.0)
        #expect(clampedPixels == CGRect(x: 0, y: 0, width: 300, height: 200))
    }

    @Test("Clamp rect and fit rect stay finite inside bounds")
    func clampRectAndFitRect() {
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Partial overhang
        let overhang = CGRect(x: -100, y: 700, width: 400, height: 300)
        #expect(CoordinateMapper.clampRect(overhang, to: bounds) == CGRect(x: 0, y: 700, width: 300, height: 200))

        // Completely disjoint never returns CGRect.null
        let disjoint = CGRect(x: 2000, y: 1200, width: 100, height: 100)
        let clampedDisjoint = CoordinateMapper.clampRect(disjoint, to: bounds)
        #expect(!clampedDisjoint.isNull)
        #expect(clampedDisjoint.width == 0)
        #expect(clampedDisjoint.height == 0)

        // Fit rect shifts without shrinking when smaller than bounds
        let toolbar = CGRect(x: 1350, y: -20, width: 200, height: 44)
        let fitted = CoordinateMapper.fitRect(toolbar, inside: bounds)
        #expect(fitted == CGRect(x: 1240, y: 0, width: 200, height: 44))
    }

    @Test("Even dimensions always return positive even integers >= 2")
    func evenDimensionsAlwaysPositiveEvenAtLeastTwo() {
        let cases: [(CGSize, CGFloat, Int, Int)] = [
            (CGSize(width: 101, height: 203), 1.0, 100, 202),
            (CGSize(width: 100.5, height: 200.5), 2.0, 200, 400),
            (CGSize(width: 1440, height: 900), 2.0, 2880, 1800),
            (CGSize(width: 0, height: 0), 2.0, 2, 2),
            (CGSize(width: 0.4, height: 1.0), 1.0, 2, 2),
            (CGSize(width: -50, height: -30), 2.0, 2, 2)
        ]

        for (size, scale, expectedW, expectedH) in cases {
            let result = CoordinateMapper.evenDimensions(for: size, scale: scale)
            #expect(result.width >= 2)
            #expect(result.height >= 2)
            #expect(result.width % 2 == 0)
            #expect(result.height % 2 == 0)
            #expect(result.width == expectedW)
            #expect(result.height == expectedH)
        }
    }

    @Test("Window snapping respects z-order and clips overhanging windows to screen")
    func snapWindowRespectsZOrderAndClipsToScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let front = WindowInfo(
            id: 1,
            ownerName: "Safari",
            title: "Front",
            appKitFrame: CGRect(x: 200, y: 200, width: 500, height: 400),
            ownerPID: 101
        )
        let back = WindowInfo(
            id: 2,
            ownerName: "Xcode",
            title: "Back",
            appKitFrame: CGRect(x: 100, y: 100, width: 900, height: 700),
            ownerPID: 102
        )
        let overhanging = WindowInfo(
            id: 3,
            ownerName: "Finder",
            title: "Overhang",
            appKitFrame: CGRect(x: -100, y: 50, width: 250, height: 300),
            ownerPID: 103
        )
        let otherScreenWindow = WindowInfo(
            id: 4,
            ownerName: "Slack",
            title: "Other",
            appKitFrame: CGRect(x: 1600, y: 100, width: 400, height: 400),
            ownerPID: 104
        )
        let windows = [front, back, overhanging, otherScreenWindow]

        // Overlap region hits front window first
        let hitFront = CoordinateMapper.snapWindow(at: CGPoint(x: 300, y: 300), windows: windows, screenFrame: screen)
        #expect(hitFront?.id == 1)
        #expect(hitFront?.appKitFrame == front.appKitFrame)

        // Region only in back window hits back window
        let hitBack = CoordinateMapper.snapWindow(at: CGPoint(x: 800, y: 500), windows: windows, screenFrame: screen)
        #expect(hitBack?.id == 2)

        // Overhanging window gets clamped to screenFrame
        let hitOverhang = CoordinateMapper.snapWindow(at: CGPoint(x: 40, y: 150), windows: windows, screenFrame: screen)
        #expect(hitOverhang?.id == 3)
        #expect(hitOverhang?.appKitFrame == CGRect(x: 0, y: 50, width: 150, height: 300))

        // Point on another monitor returns nil for this screen
        #expect(CoordinateMapper.snapWindow(at: CGPoint(x: 1700, y: 200), windows: windows, screenFrame: screen) == nil)

        // Empty spot on screen returns nil
        #expect(CoordinateMapper.snapWindow(at: CGPoint(x: 1300, y: 850), windows: windows, screenFrame: screen) == nil)
    }
}
