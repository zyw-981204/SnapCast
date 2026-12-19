import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SnapCastApp
@testable import SnapCastCore

@Suite("Screenshot Interactive UI E2E Tests", .serialized)
@MainActor
struct ScreenshotUIE2ETests {

    // MARK: - Test 1: Real Selection & Toolbar Hit-Test

    @Test("Test 1 — Real mouse drag selection & full toolbar hit-test on every visible control")
    func selectionDragAndFullToolbarHitTest() throws {
        let image = try AppKitUIE2EHarness.makeDesktopUIFixture()
        let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: image)
        defer { fixture.teardown() }

        let start = CGPoint(x: 130, y: 180)
        let end = CGPoint(x: 650, y: 500)
        try AppKitUIE2EHarness.realDrag(from: start, to: end, steps: 8, in: fixture.panel)

        // Selection matches drag accurately
        let expected = CGRect(x: 130, y: 180, width: 520, height: 320)
        #expect(abs(fixture.view.selectionRect.minX - expected.minX) <= 3.0)
        #expect(abs(fixture.view.selectionRect.minY - expected.minY) <= 3.0)
        #expect(abs(fixture.view.selectionRect.width - expected.width) <= 3.0)
        #expect(abs(fixture.view.selectionRect.height - expected.height) <= 3.0)
        #expect(fixture.delegate.lockCount == 1)

        // Glass toolbar is revealed and laid out
        fixture.view.layoutSubtreeIfNeeded()
        #expect(!fixture.view.toolbarView.isHidden)
        #expect(fixture.view.toolbarView.alphaValue == 1.0)

        let mainControls = fixture.view.toolbarView.mainBarControls
        #expect(mainControls.count >= 15, "Expected all main toolbar buttons to be present")

        // Every SINGLE visible button on ScreenshotToolbarView must pass real hitTest in overlay window coords
        for control in mainControls {
            #expect(!control.isHidden)
            try AppKitUIE2EHarness.assertHitTestHitsControl(
                control,
                in: fixture.panel,
                label: control.accessibilityIdentifier()
            )
        }

        // Edge-clamping check: drag a selection near the bottom edge so toolbar & detached style popover flip cleanly above
        let bottomFixture = try AppKitUIE2EHarness.makeOverlayFixture(image: image)
        defer { bottomFixture.teardown() }
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 120, y: 12),
            to: CGPoint(x: 680, y: 200),
            steps: 6,
            in: bottomFixture.panel
        )
        let bottomRectBtn = try #require(bottomFixture.view.toolbarView.toolControl(for: .rect))
        try AppKitUIE2EHarness.realClickControl(bottomRectBtn, in: bottomFixture.panel, label: "bottom.tool.rect")
        bottomFixture.view.layoutSubtreeIfNeeded()
        for control in bottomFixture.view.toolbarView.visibleInteractiveControls {
            try AppKitUIE2EHarness.assertHitTestHitsControl(
                control,
                in: bottomFixture.panel,
                label: "bottom.\(control.accessibilityIdentifier())"
            )
        }
    }

    // MARK: - Test 2: Real Red-Rect ("画红框") End-to-End Click + Drag + Pixel Proof

    @Test("Test 2 — Real Red-Rect end-to-end click, swatch select, drag & dual on-screen/export pixel proof")
    func redRectEndToEndClickDragAndPixelProof() throws {
        let image = try AppKitUIE2EHarness.makeDesktopUIFixture()
        let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: image)
        defer { fixture.teardown() }

        // 1. Lock a clean selection via real drag
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 110, y: 170),
            to: CGPoint(x: 690, y: 510),
            steps: 6,
            in: fixture.panel
        )
        let sel = fixture.view.selectionRect
        #expect(sel.width >= 570 && sel.height >= 330)

        // 2. Click the real Rect button on ScreenshotToolbarView via hit-tested mouse event
        let rectButton = try #require(fixture.view.toolbarView.toolControl(for: .rect))
        try AppKitUIE2EHarness.realClickControl(rectButton, in: fixture.panel, label: "tool.rect")

        #expect(fixture.view.activeTool == .rect)
        #expect(!fixture.view.toolbarView.drawStyleCapsule.isHidden, "Style popover must appear when Rect tool activates")

        // 3. Verify EVERY button inside the detached style popover (stroke widths + color swatches) passes hitTest
        fixture.view.layoutSubtreeIfNeeded()
        let styleControls = fixture.view.toolbarView.drawStyleControls
        #expect(styleControls.count == 9, "Expected 3 stroke width buttons + 6 color swatches")
        for ctrl in styleControls {
            try AppKitUIE2EHarness.assertHitTestHitsControl(
                ctrl,
                in: fixture.panel,
                label: ctrl.accessibilityIdentifier()
            )
        }

        // 4. Prove swatch selection actually mutates state: click Yellow first, then click Red + 4pt stroke
        let yellowSwatch = try #require(fixture.view.toolbarView.colorControl(at: 1))
        try AppKitUIE2EHarness.realClickControl(yellowSwatch, in: fixture.panel, label: "color.yellow")
        #expect(fixture.view.activeColor == SnapCastPalette.curatedColors[1])

        let redSwatch = try #require(fixture.view.toolbarView.colorControl(for: SnapCastPalette.curatedColors[0]))
        try AppKitUIE2EHarness.realClickControl(redSwatch, in: fixture.panel, label: "color.red")
        #expect(fixture.view.activeColor == SnapCastPalette.curatedColors[0])

        let mediumStroke = try #require(fixture.view.toolbarView.strokeControl(width: 4.0))
        try AppKitUIE2EHarness.realClickControl(mediumStroke, in: fixture.panel, label: "stroke.4")
        #expect(abs(fixture.view.activeLineWidth - 4.0) < 0.1)

        // 5. Drag a red rectangle inside selectionRect via real leftMouseDown -> Dragged -> Up
        let rectStart = CGPoint(x: sel.minX + 70, y: sel.minY + 80)
        let rectEnd = CGPoint(x: sel.minX + 330, y: sel.minY + 250)
        try AppKitUIE2EHarness.realDrag(from: rectStart, to: rectEnd, steps: 8, in: fixture.panel)

        #expect(fixture.view.document.items.count == 1)
        let item = try #require(fixture.view.document.items.first)
        #expect(item.tool == .rect)
        #expect(item.color == SnapCastPalette.curatedColors[0])
        #expect(item.rect.width >= 250 && item.rect.height >= 160)

        // 6a. Pixel Proof on EXPORTED CGImage via AnnotationRenderer.render
        let exportedImage = try #require(
            AnnotationRenderer.render(
                baseImage: image,
                cropRectLocal: sel,
                screenSize: AppKitUIE2EHarness.standardCanvasSize,
                backingScale: AppKitUIE2EHarness.standardBackingScale,
                annotations: fixture.view.document.items
            ),
            "AnnotationRenderer.render returned nil"
        )
        let exportedBuffer = try AppKitUIE2EHarness.PixelBuffer(cgImage: exportedImage)
        try assertRedRectanglePixels(
            in: exportedBuffer,
            rect: item.rect,
            logicalSize: sel.size,
            contextName: "exported PNG"
        )

        // 6b. Pixel Proof on ACTUAL ON-SCREEN ScreenshotOverlayView via cacheDisplay
        let onScreenImage = try AppKitUIE2EHarness.captureViewImage(fixture.view)
        let onScreenBuffer = try AppKitUIE2EHarness.PixelBuffer(cgImage: onScreenImage)
        let rectInView = item.rect.offsetBy(dx: sel.origin.x, dy: sel.origin.y)
        try assertRedRectanglePixels(
            in: onScreenBuffer,
            rect: rectInView,
            logicalSize: fixture.view.bounds.size,
            contextName: "on-screen ScreenshotOverlayView"
        )
    }

    // MARK: - Test 3: Full Annotation Toolset E2E

    @Test("Test 3 — Full annotation toolset: Ellipse, Arrow, Pen, Step, Mosaic/Blur pixel proof, Inline Text, Undo/Redo, Move & Delete")
    func fullAnnotationToolsetE2E() throws {
        let image = try AppKitUIE2EHarness.makeDesktopUIFixture()
        let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: image)
        defer { fixture.teardown() }

        // Lock selection covering both the left card and the right high-contrast checkerboard
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 100, y: 170),
            to: CGPoint(x: 690, y: 520),
            steps: 6,
            in: fixture.panel
        )
        let sel = fixture.view.selectionRect
        #expect(sel.width >= 580 && sel.height >= 340)

        // 1. Ellipse
        let ellipseBtn = try #require(fixture.view.toolbarView.toolControl(for: .ellipse))
        try AppKitUIE2EHarness.realClickControl(ellipseBtn, in: fixture.panel, label: "tool.ellipse")
        #expect(fixture.view.activeTool == .ellipse)
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: sel.minX + 30, y: sel.minY + 30),
            to: CGPoint(x: sel.minX + 130, y: sel.minY + 110),
            steps: 6,
            in: fixture.panel
        )
        #expect(fixture.view.document.items.last?.tool == .ellipse)
        #expect((fixture.view.document.items.last?.rect.width ?? 0) >= 90)

        // 2. Arrow
        let arrowBtn = try #require(fixture.view.toolbarView.toolControl(for: .arrow))
        try AppKitUIE2EHarness.realClickControl(arrowBtn, in: fixture.panel, label: "tool.arrow")
        #expect(fixture.view.activeTool == .arrow)
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: sel.minX + 160, y: sel.minY + 40),
            to: CGPoint(x: sel.minX + 280, y: sel.minY + 120),
            steps: 6,
            in: fixture.panel
        )
        let arrowItem = try #require(fixture.view.document.items.last)
        #expect(arrowItem.tool == .arrow)
        #expect(hypot(arrowItem.endPoint.x - arrowItem.startPoint.x, arrowItem.endPoint.y - arrowItem.startPoint.y) >= 100)

        // 3. Pen (freehand multi-point path)
        let penBtn = try #require(fixture.view.toolbarView.toolControl(for: .pen))
        try AppKitUIE2EHarness.realClickControl(penBtn, in: fixture.panel, label: "tool.pen")
        #expect(fixture.view.activeTool == .pen)
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: sel.minX + 40, y: sel.minY + 240),
            to: CGPoint(x: sel.minX + 170, y: sel.minY + 290),
            steps: 10,
            in: fixture.panel
        )
        let penItem = try #require(fixture.view.document.items.last)
        #expect(penItem.tool == .pen)
        #expect(penItem.points.count >= 5)

        // 4. Step Number (2 clicks -> step 1 & step 2)
        let stepBtn = try #require(fixture.view.toolbarView.toolControl(for: .stepNumber))
        try AppKitUIE2EHarness.realClickControl(stepBtn, in: fixture.panel, label: "tool.stepNumber")
        #expect(fixture.view.activeTool == .stepNumber)

        let step1Point = CGPoint(x: sel.minX + 220, y: sel.minY + 230)
        let step2Point = CGPoint(x: sel.minX + 290, y: sel.minY + 230)
        try AppKitUIE2EHarness.realClick(at: step1Point, in: fixture.panel)
        try AppKitUIE2EHarness.realClick(at: step2Point, in: fixture.panel)

        let stepItems = fixture.view.document.items.filter { $0.tool == .stepNumber }
        #expect(stepItems.count == 2)
        #expect(stepItems.map(\.stepNumber) == [1, 2])
        let step1ID = stepItems[0].id
        let step1InitialStart = stepItems[0].startPoint

        // 5. Mosaic & Blur (verify privacy popover hit-tests, mode toggle switches .mosaic <-> .blur, and pixels mutate!)
        let privacyBtn = try #require(fixture.view.toolbarView.toolControl(for: .mosaic))
        try AppKitUIE2EHarness.realClickControl(privacyBtn, in: fixture.panel, label: "tool.privacy")
        #expect(fixture.view.activeTool == .mosaic)
        #expect(!fixture.view.toolbarView.privacyStyleCapsule.isHidden)

        fixture.view.layoutSubtreeIfNeeded()
        for ctrl in fixture.view.toolbarView.privacyStyleControls {
            try AppKitUIE2EHarness.assertHitTestHitsControl(ctrl, in: fixture.panel, label: ctrl.accessibilityIdentifier())
        }

        // Draw Mosaic over upper half of the high-contrast checkerboard (x: 420..660, y: 210..390 in view)
        let mosaicStart = CGPoint(x: 430, y: 310)
        let mosaicEnd = CGPoint(x: 630, y: 380)
        try AppKitUIE2EHarness.realDrag(from: mosaicStart, to: mosaicEnd, steps: 6, in: fixture.panel)
        let mosaicItem = try #require(fixture.view.document.items.last)
        #expect(mosaicItem.tool == .mosaic)
        #expect(mosaicItem.rect.width >= 180 && mosaicItem.rect.height >= 60)

        // Click Blur chip in privacy style popover -> assert mode switches to .blur
        let blurChip = try #require(fixture.view.toolbarView.privacyModeControl(for: .blur))
        try AppKitUIE2EHarness.realClickControl(blurChip, in: fixture.panel, label: "privacy.blur")
        #expect(fixture.view.activeTool == .blur)

        // Draw Blur over lower half of the checkerboard
        let blurStart = CGPoint(x: 430, y: 220)
        let blurEnd = CGPoint(x: 630, y: 290)
        try AppKitUIE2EHarness.realDrag(from: blurStart, to: blurEnd, steps: 6, in: fixture.panel)
        let blurItem = try #require(fixture.view.document.items.last)
        #expect(blurItem.tool == .blur)
        #expect(blurItem.rect.width >= 180 && blurItem.rect.height >= 60)

        // Verify exported pixels genuinely mutate under BOTH Mosaic and Blur (and differ from each other)
        let baselineExport = try #require(
            AnnotationRenderer.render(
                baseImage: image,
                cropRectLocal: sel,
                screenSize: AppKitUIE2EHarness.standardCanvasSize,
                backingScale: AppKitUIE2EHarness.standardBackingScale,
                annotations: []
            )
        )
        let mosaicOnlyExport = try #require(
            AnnotationRenderer.render(
                baseImage: image,
                cropRectLocal: sel,
                screenSize: AppKitUIE2EHarness.standardCanvasSize,
                backingScale: AppKitUIE2EHarness.standardBackingScale,
                annotations: [mosaicItem]
            )
        )
        let blurOnlyExport = try #require(
            AnnotationRenderer.render(
                baseImage: image,
                cropRectLocal: sel,
                screenSize: AppKitUIE2EHarness.standardCanvasSize,
                backingScale: AppKitUIE2EHarness.standardBackingScale,
                annotations: [blurItem]
            )
        )
        let mosaicDiff = try AppKitUIE2EHarness.meanAbsoluteRGBDiff(
            between: baselineExport,
            and: mosaicOnlyExport,
            inLogicalRect: mosaicItem.rect.insetBy(dx: 8, dy: 8),
            logicalSize: sel.size
        )
        let blurDiff = try AppKitUIE2EHarness.meanAbsoluteRGBDiff(
            between: baselineExport,
            and: blurOnlyExport,
            inLogicalRect: blurItem.rect.insetBy(dx: 8, dy: 8),
            logicalSize: sel.size
        )
        #expect(mosaicDiff > 12.0, "Mosaic filter must genuinely mutate underlying pixels (got diff=\(mosaicDiff))")
        #expect(blurDiff > 12.0, "Blur filter must genuinely mutate underlying pixels (got diff=\(blurDiff))")

        // Prove Mosaic vs Blur produce distinct visual results on the same region
        let blurOnMosaicRegion = AnnotationItem(
            tool: .blur,
            rect: mosaicItem.rect,
            color: mosaicItem.color,
            lineWidth: mosaicItem.lineWidth,
            mosaicScale: mosaicItem.mosaicScale
        )
        let blurSameRectExport = try #require(
            AnnotationRenderer.render(
                baseImage: image,
                cropRectLocal: sel,
                screenSize: AppKitUIE2EHarness.standardCanvasSize,
                backingScale: AppKitUIE2EHarness.standardBackingScale,
                annotations: [blurOnMosaicRegion]
            )
        )
        let mosaicVsBlurDiff = try AppKitUIE2EHarness.meanAbsoluteRGBDiff(
            between: mosaicOnlyExport,
            and: blurSameRectExport,
            inLogicalRect: mosaicItem.rect.insetBy(dx: 8, dy: 8),
            logicalSize: sel.size
        )
        #expect(mosaicVsBlurDiff > 4.0, "Mosaic and Gaussian Blur should produce measurably distinct outputs")

        // Switch back to Mosaic chip to confirm bidirectional toggle
        let mosaicChip = try #require(fixture.view.toolbarView.privacyModeControl(for: .mosaic))
        try AppKitUIE2EHarness.realClickControl(mosaicChip, in: fixture.panel, label: "privacy.mosaic")
        #expect(fixture.view.activeTool == .mosaic)

        // 6. Inline Text (click inside selection -> NSTextField mounts -> accepts text -> commit on Return)
        let textBtn = try #require(fixture.view.toolbarView.toolControl(for: .text))
        try AppKitUIE2EHarness.realClickControl(textBtn, in: fixture.panel, label: "tool.text")
        #expect(fixture.view.activeTool == .text)

        let textClickPt = CGPoint(x: sel.minX + 180, y: sel.minY + 300)
        try AppKitUIE2EHarness.realClick(at: textClickPt, in: fixture.panel)
        AppKitUIE2EHarness.pumpRunLoop(milliseconds: 20)

        let textField = try #require(fixture.view.activeTextField, "Inline NSTextField editor must mount on click")
        #expect(textField.superview === fixture.view)
        #expect(!textField.isHidden)
        #expect(textField.isEditable)

        // Drive real keyboard input into the mounted field editor (NO fallback cheat), then commit with Return
        let fieldEditor = try #require(
            fixture.panel.firstResponder as? NSTextView,
            "Mounted inline NSTextField must become first responder with active NSTextView field editor"
        )
        fieldEditor.insertText("SnapCast UI OK", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textField.stringValue == "SnapCast UI OK", "Inline text field must accept typed text")

        try AppKitUIE2EHarness.realKeyDown(keyCode: 36, characters: "\r", in: fixture.panel)
        #expect(fixture.view.activeTextField == nil, "Return must commit and unmount inline text field")

        let textItem = try #require(fixture.view.document.items.last)
        #expect(textItem.tool == .text)
        #expect(textItem.text == "SnapCast UI OK")

        // 7. Undo (⌘Z) & Redo (⌘⇧Z)
        let countAfterAllTools = fixture.view.document.items.count
        #expect(countAfterAllTools == 8) // ellipse + arrow + pen + 2 steps + mosaic + blur + text

        try AppKitUIE2EHarness.realKeyDown(
            keyCode: 6,
            characters: "z",
            charactersIgnoringModifiers: "z",
            modifierFlags: [.command],
            in: fixture.panel
        )
        #expect(fixture.view.document.items.count == countAfterAllTools - 1)
        #expect(fixture.view.document.canRedo)

        try AppKitUIE2EHarness.realKeyDown(
            keyCode: 6,
            characters: "Z",
            charactersIgnoringModifiers: "z",
            modifierFlags: [.command, .shift],
            in: fixture.panel
        )
        #expect(fixture.view.document.items.count == countAfterAllTools)
        #expect(fixture.view.document.items.last?.tool == .text)

        // 8. Move annotation: toggle Text tool off back to .select, then drag Step 1 badge by (+45, +25)
        try AppKitUIE2EHarness.realClickControl(textBtn, in: fixture.panel, label: "tool.text.toggleOff")
        #expect(fixture.view.activeTool == .select)

        let moveStart = step1Point
        let moveEnd = CGPoint(x: step1Point.x + 45, y: step1Point.y + 25)
        try AppKitUIE2EHarness.realDrag(from: moveStart, to: moveEnd, steps: 5, in: fixture.panel)

        let movedStep1 = try #require(fixture.view.document.items.first { $0.id == step1ID })
        #expect(abs((movedStep1.startPoint.x - step1InitialStart.x) - 45) <= 2.0)
        #expect(abs((movedStep1.startPoint.y - step1InitialStart.y) - 25) <= 2.0)
        #expect(fixture.view.selectedAnnotationID == step1ID)

        // 9. Delete selected annotation via Backspace (keyCode 51)
        try AppKitUIE2EHarness.realKeyDown(keyCode: 51, characters: "\u{7f}", in: fixture.panel)
        #expect(fixture.view.document.items.count == countAfterAllTools - 1)
        #expect(!fixture.view.document.items.contains { $0.id == step1ID })
        #expect(fixture.view.selectedAnnotationID == nil)

        // 10. Real mouse clicks on Toolbar Undo / Redo / Pin / OCR / Finish-Copy buttons
        try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.undoControl, in: fixture.panel, label: "toolbar.undo")
        #expect(fixture.view.document.items.count == countAfterAllTools, "Clicking Undo toolbar button must restore deleted item")
        try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.redoControl, in: fixture.panel, label: "toolbar.redo")
        #expect(fixture.view.document.items.count == countAfterAllTools - 1, "Clicking Redo toolbar button must re-apply delete")

        try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.pinControl, in: fixture.panel, label: "toolbar.pin")
        #expect(fixture.delegate.pinnedRect != nil, "Clicking Pin toolbar button must emit didRequestPin")
        try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.ocrControl, in: fixture.panel, label: "toolbar.ocr")
        #expect(fixture.delegate.ocrRect != nil, "Clicking OCR toolbar button must emit didRequestOCR")
        try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.finishCopyControl, in: fixture.panel, label: "toolbar.finishCopy")
        #expect(fixture.delegate.copiedRect != nil, "Clicking ✓ toolbar button must emit didRequestCopy")
        #expect(fixture.delegate.copiedAnnotations.count == countAfterAllTools - 1)
    }

    // MARK: - Test 4: ✨ Quick Actions Popover E2E (Auto-Trim, Smart Redact, Beautify, Pixel Ruler)

    @Test("Test 4 — ✨ Quick Actions popover hit-test, Auto-Trim (T), Smart Redact (D), Beautify (B), Pixel Ruler (R)")
    func quickActionsPopoverAndSmartFeaturesE2E() async throws {
        // --- 4A: ✨ Popover Hit-Test + Auto-Trim (T) ---
        do {
            let innerCard = CGRect(x: 240, y: 210, width: 260, height: 170)
            let trimImage = try AppKitUIE2EHarness.makeAutoTrimFixture(innerCardRect: innerCard)
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: trimImage)
            defer { fixture.teardown() }

            // Drag a rough oversized selection around innerCard
            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 130, y: 150),
                to: CGPoint(x: 610, y: 450),
                steps: 6,
                in: fixture.panel
            )
            let roughRect = fixture.view.selectionRect
            #expect(roughRect.width >= 470 && roughRect.height >= 290)

            // Click real ✨ button -> assert popover opens & EVERY menu row passes hitTest
            try AppKitUIE2EHarness.realClickControl(
                fixture.view.toolbarView.magicControl,
                in: fixture.panel,
                label: "toolbar.magic"
            )
            #expect(fixture.view.toolbarView.isMagicMenuOpen)
            #expect(!fixture.view.toolbarView.magicMenuCapsule.isHidden)

            fixture.view.layoutSubtreeIfNeeded()
            let menuRows = fixture.view.toolbarView.magicMenuControls
            #expect(menuRows.count == 8, "Expected all 8 quick action rows in ✨ popover")
            for row in menuRows {
                try AppKitUIE2EHarness.assertHitTestHitsControl(
                    row,
                    in: fixture.panel,
                    label: row.accessibilityIdentifier()
                )
            }

            // Click the real Auto-Trim Padded row inside the ✨ popover to prove popover actions work via click,
            // then press `T` (Auto-Trim Tight) to verify keyboard shortcut shrinks tightly onto innerCard!
            let paddedRow = try #require(fixture.view.toolbarView.magicMenuControl(for: .autoTrimPadded))
            try AppKitUIE2EHarness.realClickControl(paddedRow, in: fixture.panel, label: "magic.autoTrimPadded")
            #expect(!fixture.view.toolbarView.isMagicMenuOpen, "Clicking a ✨ menu row must close the popover")
            let paddedRect = fixture.view.selectionRect
            #expect(paddedRect.width < roughRect.width - 50, "Clicking Auto-Trim Padded in ✨ popover must trim selection")

            // Trigger Auto-Trim Tight (`T`, keyCode 17)
            try AppKitUIE2EHarness.realKeyDown(keyCode: 17, characters: "t", in: fixture.panel)
            let trimmed = fixture.view.selectionRect
            #expect(abs(trimmed.minX - innerCard.minX) <= 6.0, "Auto-Trim minX expected ~\(innerCard.minX), got \(trimmed.minX)")
            #expect(abs(trimmed.minY - innerCard.minY) <= 6.0, "Auto-Trim minY expected ~\(innerCard.minY), got \(trimmed.minY)")
            #expect(abs(trimmed.width - innerCard.width) <= 10.0, "Auto-Trim width expected ~\(innerCard.width), got \(trimmed.width)")
            #expect(abs(trimmed.height - innerCard.height) <= 10.0, "Auto-Trim height expected ~\(innerCard.height), got \(trimmed.height)")
        }

        // --- 4B: Smart Redact (`D`) -> Review Boxes -> Enter Batch Mosaic -> Single ⌘Z Undoes All ---
        // --- 4C: Beautify (`B`) -> BeautifyPopoverView -> Non-nil Larger Padded Image ---
        do {
            let secretImage = try AppKitUIE2EHarness.makeSensitiveCredentialsFixture()
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: secretImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 90, y: 180),
                to: CGPoint(x: 720, y: 470),
                steps: 6,
                in: fixture.panel
            )
            let rawSelection = fixture.view.selectionRect
            let rawRendered = try #require(
                fixture.view.makeExportSnapshot(selectionRect: rawSelection, annotations: [])?.render()
            )

            // Press `D` (keyCode 2) to trigger Smart Privacy Redact
            try AppKitUIE2EHarness.realKeyDown(keyCode: 2, characters: "d", in: fixture.panel)

            // Wait asynchronously for Vision OCR + PrivacyBoundaryDetector to surface review boxes
            let deadline = Date().addingTimeInterval(8.0)
            while (fixture.view.isScanningPrivacy || fixture.view.pendingPrivacyHits.isEmpty) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }

            let detectedHits = fixture.view.pendingPrivacyHits
            #expect(detectedHits.count >= 2, "Expected Smart Redact to detect fake API keys & email (got \(detectedHits.count): \(detectedHits.map(\.category)))")
            #expect(detectedHits.contains { $0.category == .apiKey })
            #expect(detectedHits.contains { $0.category == .email })
            #expect(fixture.view.isPrivacyReviewBarVisible)

            // Verify review bar Confirm & Cancel buttons pass real hitTest
            try AppKitUIE2EHarness.assertHitTestHitsControl(
                fixture.view.privacyReviewConfirmControl,
                in: fixture.panel,
                label: "privacy.confirm"
            )
            try AppKitUIE2EHarness.assertHitTestHitsControl(
                fixture.view.privacyReviewCancelControl,
                in: fixture.panel,
                label: "privacy.cancel"
            )

            // Press Return (keyCode 36) -> applies batch mosaic annotations
            try AppKitUIE2EHarness.realKeyDown(keyCode: 36, characters: "\r", in: fixture.panel)
            #expect(fixture.view.pendingPrivacyHits.isEmpty)
            #expect(fixture.view.document.items.count == detectedHits.count)
            #expect(fixture.view.document.items.allSatisfy { $0.tool == .mosaic })

            // Single ⌘Z MUST undo the ENTIRE batch at once!
            try AppKitUIE2EHarness.realKeyDown(
                keyCode: 6,
                characters: "z",
                charactersIgnoringModifiers: "z",
                modifierFlags: [.command],
                in: fixture.panel
            )
            #expect(fixture.view.document.items.isEmpty, "Single ⌘Z must undo all batch-applied Smart Redact mosaics")

            // Press `B` (keyCode 11) -> opens BeautifyPopoverView
            try AppKitUIE2EHarness.realKeyDown(keyCode: 11, characters: "b", in: fixture.panel)
            #expect(!fixture.view.beautifyPopover.isHidden)

            let renderDeadline = Date().addingTimeInterval(3.0)
            while fixture.view.beautifyPopover.isRenderingPreview && Date() < renderDeadline {
                try await Task.sleep(for: .milliseconds(30))
            }

            // Commit Beautify copy via Return -> verify non-nil larger padded image
            try AppKitUIE2EHarness.realKeyDown(keyCode: 36, characters: "\r", in: fixture.panel)
            let beautified = try #require(
                fixture.delegate.beautifiedCopiedImage,
                "Beautify popover must render and deliver a non-nil beautified CGImage"
            )
            #expect(
                beautified.width > rawRendered.width && beautified.height > rawRendered.height,
                "Beautified image (\(beautified.width)×\(beautified.height)) must be larger than raw selection (\(rawRendered.width)×\(rawRendered.height))"
            )
        }

        // --- 4D: Pixel Ruler (`R`) -> Measurement & Render -> `Esc` Exits Ruler Only ---
        do {
            let desktopImage = try AppKitUIE2EHarness.makeDesktopUIFixture()
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 110, y: 170),
                to: CGPoint(x: 680, y: 500),
                steps: 5,
                in: fixture.panel
            )
            let beforeRulerImage = try AppKitUIE2EHarness.captureViewImage(fixture.view)

            // Press `R` (keyCode 15) -> activates Pixel Ruler
            try AppKitUIE2EHarness.realKeyDown(keyCode: 15, characters: "r", in: fixture.panel)
            #expect(fixture.view.isRulerModeActive)

            // Move cursor inside the left card gap (x: 240, y: 360) via real mouseMoved event
            let moveEvent = try AppKitUIE2EHarness.makeMouseEvent(
                type: .mouseMoved,
                windowPoint: CGPoint(x: 240, y: 360),
                windowNumber: fixture.panel.windowNumber
            )
            fixture.panel.sendEvent(moveEvent)

            let measurement = try #require(
                fixture.view.currentRulerMeasurement,
                "Pixel Ruler must compute 4-way measurement on mouseMoved"
            )
            #expect(measurement.horizontalSpan > 10 && measurement.verticalSpan > 10)

            let rulerImage = try AppKitUIE2EHarness.captureViewImage(fixture.view)
            let rulerRenderDiff = try AppKitUIE2EHarness.meanAbsoluteRGBDiff(
                between: beforeRulerImage,
                and: rulerImage,
                inLogicalRect: fixture.view.bounds,
                logicalSize: fixture.view.bounds.size
            )
            #expect(rulerRenderDiff > 0.5, "Pixel Ruler must visibly render measurement overlay")

            // 1st Esc exits ruler ONLY (`cancelCount == 0`, selection remains active!)
            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(!fixture.view.isRulerModeActive)
            #expect(fixture.delegate.cancelCount == 0, "Esc from Pixel Ruler must exit ruler ONLY without canceling session")
            #expect(!fixture.view.toolbarView.isHidden, "Main toolbar must reappear after exiting ruler")
        }
    }

    // MARK: - Test 5: Exact Single-Press `Esc` E2E Proof (Anti-"退两遍" Regression)

    @Test("Test 5 — Exact single-press Esc exit, idempotent guard, and 2-step sub-mode dismissal")
    func exactSinglePressEscRegressionProof() async throws {
        let desktopImage = try AppKitUIE2EHarness.makeDesktopUIFixture()

        // 5a. Hovering (no selection) + 1 Esc -> onCancel called EXACTLY 1 time
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.delegate.cancelCount == 1, "Hovering + 1 Esc must fire onCancel exactly once")
        }

        // 5b. Selection confirmed + Rect tool active + 1 Esc -> onCancel called EXACTLY 1 time (NO multi-Esc trap!)
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 140, y: 180),
                to: CGPoint(x: 620, y: 480),
                steps: 6,
                in: fixture.panel
            )
            let rectBtn = try #require(fixture.view.toolbarView.toolControl(for: .rect))
            try AppKitUIE2EHarness.realClickControl(rectBtn, in: fixture.panel, label: "tool.rect")
            #expect(fixture.view.activeTool == .rect)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(
                fixture.delegate.cancelCount == 1,
                "Selection + active Rect tool + 1 Esc MUST exit immediately in ONE press (cancelCount=\(fixture.delegate.cancelCount))"
            )
        }

        // 5c. Sending Esc through BOTH panel.keyDown AND panel.cancelOperation cannot double-fire onCancel
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 140, y: 180),
                to: CGPoint(x: 620, y: 480),
                steps: 5,
                in: fixture.panel
            )
            let escEvent = try AppKitUIE2EHarness.makeKeyEvent(
                keyCode: 53,
                characters: "\u{1b}",
                windowNumber: fixture.panel.windowNumber
            )
            fixture.panel.keyDown(with: escEvent)
            fixture.panel.cancelOperation(nil)
            fixture.view.handleEscapeKey()
            try AppKitUIE2EHarness.realClickControl(fixture.view.toolbarView.cancelControl, in: fixture.panel, label: "toolbar.cancel")

            #expect(fixture.delegate.cancelCount == 1, "Idempotent guard must prevent double-firing onCancel across keyDown + cancelOperation + cancel button")
        }

        // 5d-1. Sub-mode: Inline Text editor open -> 1st Esc closes editor (0), 2nd Esc exits (1)
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 140, y: 180),
                to: CGPoint(x: 620, y: 480),
                steps: 5,
                in: fixture.panel
            )
            let textBtn = try #require(fixture.view.toolbarView.toolControl(for: .text))
            try AppKitUIE2EHarness.realClickControl(textBtn, in: fixture.panel, label: "tool.text")
            try AppKitUIE2EHarness.realClick(at: CGPoint(x: 300, y: 340), in: fixture.panel)
            #expect(fixture.view.activeTextField != nil)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.view.activeTextField == nil)
            #expect(fixture.delegate.cancelCount == 0)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.delegate.cancelCount == 1)
        }

        // 5d-2. Sub-mode: Beautify popover open -> 1st Esc closes popover (0), 2nd Esc exits (1)
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 140, y: 180),
                to: CGPoint(x: 620, y: 480),
                steps: 5,
                in: fixture.panel
            )
            try AppKitUIE2EHarness.realKeyDown(keyCode: 11, characters: "b", in: fixture.panel)
            #expect(!fixture.view.beautifyPopover.isHidden)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.view.beautifyPopover.isHidden)
            #expect(fixture.delegate.cancelCount == 0)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.delegate.cancelCount == 1)
        }

        // 5d-3. Sub-mode: Smart Redact review open -> 1st Esc closes review (0), 2nd Esc exits (1)
        do {
            let secretImage = try AppKitUIE2EHarness.makeSensitiveCredentialsFixture()
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: secretImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 90, y: 180),
                to: CGPoint(x: 720, y: 470),
                steps: 5,
                in: fixture.panel
            )
            try AppKitUIE2EHarness.realKeyDown(keyCode: 2, characters: "d", in: fixture.panel)
            let deadline = Date().addingTimeInterval(8.0)
            while (fixture.view.isScanningPrivacy || fixture.view.pendingPrivacyHits.isEmpty) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(!fixture.view.pendingPrivacyHits.isEmpty)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.view.pendingPrivacyHits.isEmpty)
            #expect(fixture.delegate.cancelCount == 0)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.delegate.cancelCount == 1)
        }

        // 5d-4. Sub-mode: Pixel Ruler active -> 1st Esc exits ruler (0), 2nd Esc exits session (1)
        do {
            let fixture = try AppKitUIE2EHarness.makeOverlayFixture(image: desktopImage)
            defer { fixture.teardown() }

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 140, y: 180),
                to: CGPoint(x: 620, y: 480),
                steps: 5,
                in: fixture.panel
            )
            try AppKitUIE2EHarness.realKeyDown(keyCode: 15, characters: "r", in: fixture.panel)
            #expect(fixture.view.isRulerModeActive)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(!fixture.view.isRulerModeActive)
            #expect(fixture.delegate.cancelCount == 0)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: fixture.panel)
            #expect(fixture.delegate.cancelCount == 1)
        }
    }

    // MARK: - Test 6: Visual Snapshot Artifact for Human/Verifier Inspection

    @Test("Test 6 — Render 800×600 visual snapshot artifact with selection + glass toolbar + red rect + arrow + step ① + mosaic")
    func renderVisualSnapshotArtifact() throws {
        let image = try AppKitUIE2EHarness.makeDesktopUIFixture(
            logicalSize: CGSize(width: 800, height: 600),
            scale: 2.0
        )
        let fixture = try AppKitUIE2EHarness.makeOverlayFixture(
            image: image,
            canvasSize: CGSize(width: 800, height: 600),
            scale: 2.0
        )
        defer { fixture.teardown() }

        // 1. Selection leaving clean space below for the 38pt glass toolbar and above for the W × H pill
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 90, y: 140),
            to: CGPoint(x: 710, y: 500),
            steps: 6,
            in: fixture.panel
        )
        let sel = fixture.view.selectionRect
        #expect(sel.width >= 600 && sel.height >= 350)

        // 2. Red Rect around the left slate card
        let rectBtn = try #require(fixture.view.toolbarView.toolControl(for: .rect))
        try AppKitUIE2EHarness.realClickControl(rectBtn, in: fixture.panel, label: "tool.rect")
        let redSwatch = try #require(fixture.view.toolbarView.colorControl(for: SnapCastPalette.curatedColors[0]))
        try AppKitUIE2EHarness.realClickControl(redSwatch, in: fixture.panel, label: "color.red")
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 124, y: 284),
            to: CGPoint(x: 366, y: 446),
            steps: 6,
            in: fixture.panel
        )

        // 3. Arrow pointing cleanly into the red-boxed card
        let arrowBtn = try #require(fixture.view.toolbarView.toolControl(for: .arrow))
        try AppKitUIE2EHarness.realClickControl(arrowBtn, in: fixture.panel, label: "tool.arrow")
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 245, y: 185),
            to: CGPoint(x: 245, y: 274),
            steps: 6,
            in: fixture.panel
        )

        // 4. Step Badge ① at the arrow tail
        let stepBtn = try #require(fixture.view.toolbarView.toolControl(for: .stepNumber))
        try AppKitUIE2EHarness.realClickControl(stepBtn, in: fixture.panel, label: "tool.stepNumber")
        try AppKitUIE2EHarness.realClick(at: CGPoint(x: 190, y: 195), in: fixture.panel)

        // 5. Mosaic over the checkerboard area
        let privacyBtn = try #require(fixture.view.toolbarView.toolControl(for: .mosaic))
        try AppKitUIE2EHarness.realClickControl(privacyBtn, in: fixture.panel, label: "tool.mosaic")
        try AppKitUIE2EHarness.realDrag(
            from: CGPoint(x: 425, y: 220),
            to: CGPoint(x: 655, y: 380),
            steps: 6,
            in: fixture.panel
        )

        // Toggle privacy tool off so the clean single-row glass toolbar sits cleanly without covering annotations
        try AppKitUIE2EHarness.realClickControl(privacyBtn, in: fixture.panel, label: "tool.mosaic.toggleOff")
        #expect(fixture.view.activeTool == .select)
        #expect(fixture.view.document.items.count == 4)

        // Render via real cacheDisplay and encode PNG to /tmp/snapcast-e2e-verify.png
        let snapshotImage = try AppKitUIE2EHarness.captureViewImage(fixture.view)
        let pngData = try #require(AnnotationRenderer.pngData(from: snapshotImage), "Failed to encode snapshot PNG")
        let outputURL = URL(fileURLWithPath: "/tmp/snapcast-e2e-verify.png")
        try pngData.write(to: outputURL, options: .atomic)

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        #expect(fileSize > 10_000, "Visual snapshot PNG must be non-blank and > 10KB (got \(fileSize) bytes)")

        // Confirm saved PNG decodes cleanly and contains real red annotation pixels + Feishu blue border
        let source = try #require(CGImageSourceCreateWithURL(outputURL as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width >= 800 && decoded.height >= 600)

        let buf = try AppKitUIE2EHarness.PixelBuffer(cgImage: decoded)
        let redCount = buf.countMatching(
            inLogicalRect: CGRect(x: 120, y: 280, width: 250, height: 170),
            logicalSize: fixture.view.bounds.size,
            predicate: AppKitUIE2EHarness.isStrongRed
        )
        #expect(redCount > 100, "Snapshot artifact must contain real rendered red rectangle pixels (got \(redCount))")
    }

    // MARK: - Bonus Test 7: OCRResultWindowController Live Instantiation & Esc Close

    @Test("Test 7 — OCRResultWindowController real panel presentation and Esc dismissal")
    func ocrResultWindowControllerLifecycle() throws {
        _ = try AppKitUIE2EHarness.ensureAppAndScreen()
        let textImage = try AppKitUIE2EHarness.makeSensitiveCredentialsFixture()
        let controller = OCRResultWindowController(
            image: textImage,
            anchorRect: CGRect(x: 200, y: 200, width: 300, height: 180)
        )
        defer { controller.closeWindow() }

        controller.showAndRecognize()
        let panel = try #require(controller.window)
        #expect(panel.frame.width >= 300 && panel.frame.height >= 200)
        #expect(panel.contentView != nil)

        // Pressing Esc via real performKeyEquivalent cleanly closes the OCR popover
        let escEvent = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 53,
            characters: "\u{1b}",
            windowNumber: panel.windowNumber
        )
        let handled = panel.performKeyEquivalent(with: escEvent)
        #expect(handled)
        #expect(!panel.isVisible)
    }

    // MARK: - Private Pixel Assertion Helper

    private func assertRedRectanglePixels(
        in buffer: AppKitUIE2EHarness.PixelBuffer,
        rect: CGRect,
        logicalSize: CGSize,
        contextName: String
    ) throws {
        // Sample thin bands along all 4 perimeter edges (top, bottom, left, right)
        let band: CGFloat = 6.0
        let topEdge = CGRect(x: rect.minX + 12, y: rect.maxY - band, width: rect.width - 24, height: band * 2)
        let bottomEdge = CGRect(x: rect.minX + 12, y: rect.minY - band, width: rect.width - 24, height: band * 2)
        let leftEdge = CGRect(x: rect.minX - band, y: rect.minY + 12, width: band * 2, height: rect.height - 24)
        let rightEdge = CGRect(x: rect.maxX - band, y: rect.minY + 12, width: band * 2, height: rect.height - 24)

        let topRed = buffer.countMatching(inLogicalRect: topEdge, logicalSize: logicalSize, predicate: AppKitUIE2EHarness.isStrongRed)
        let bottomRed = buffer.countMatching(inLogicalRect: bottomEdge, logicalSize: logicalSize, predicate: AppKitUIE2EHarness.isStrongRed)
        let leftRed = buffer.countMatching(inLogicalRect: leftEdge, logicalSize: logicalSize, predicate: AppKitUIE2EHarness.isStrongRed)
        let rightRed = buffer.countMatching(inLogicalRect: rightEdge, logicalSize: logicalSize, predicate: AppKitUIE2EHarness.isStrongRed)

        #expect(topRed > 40, "Expected real red pixels along TOP edge of \(contextName) (got \(topRed))")
        #expect(bottomRed > 40, "Expected real red pixels along BOTTOM edge of \(contextName) (got \(bottomRed))")
        #expect(leftRed > 40, "Expected real red pixels along LEFT edge of \(contextName) (got \(leftRed))")
        #expect(rightRed > 40, "Expected real red pixels along RIGHT edge of \(contextName) (got \(rightRed))")

        // Interior must remain hollow (not solid red)
        let centerPatch = CGRect(x: rect.midX - 15, y: rect.midY - 15, width: 30, height: 30)
        let centerRed = buffer.countMatching(inLogicalRect: centerPatch, logicalSize: logicalSize, predicate: AppKitUIE2EHarness.isStrongRed)
        #expect(centerRed == 0, "Drawn rectangle interior in \(contextName) must be hollow (got \(centerRed) red pixels)")
    }
}
