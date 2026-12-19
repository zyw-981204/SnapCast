import AppKit
import Carbon
import CoreGraphics
import Foundation
import Testing
@testable import SnapCastApp
@testable import SnapCastCore

@Suite("Recording & App Interactive UI E2E Tests", .serialized)
@MainActor
struct RecordingAndAppUIE2ETests {

    // MARK: - Test 1: RecordingOverlayPanel Drag, Single-Press Esc & Gear Popover

    @Test("RecordingOverlayPanel — region drag, exact single-press Esc, and gear popover 2-step Esc")
    func recordingOverlayDragSingleEscAndGearPopover() throws {
        let screen = try AppKitUIE2EHarness.ensureAppAndScreen()
        let canvasFrame = CGRect(origin: screen.frame.origin, size: CGSize(width: 800, height: 600))
        let baseOptions = RecordingSelectionOptions(from: SnapCastSettings())

        // 1A. Idle (no selection) + 1 Esc -> cancelCount == 1 (idempotent against duplicate cancelOperation)
        do {
            let panel = RecordingOverlayPanel(
                screen: screen,
                windows: [],
                initialGlobalRect: nil,
                initialOptions: baseOptions,
                contentRect: canvasFrame
            )
            defer {
                panel.orderOut(nil)
                panel.close()
            }

            var cancelCount = 0
            panel.onCancel = { cancelCount += 1 }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)

            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: panel)
            panel.cancelOperation(nil)
            panel.handleEscape()

            #expect(cancelCount == 1, "Idle RecordingOverlayPanel must fire onCancel exactly ONCE (got \(cancelCount))")
        }

        // 1B. Real region drag -> selection active -> single-press Esc exits immediately (cancelCount == 1, NOT 2!)
        do {
            let panel = RecordingOverlayPanel(
                screen: screen,
                windows: [],
                initialGlobalRect: nil,
                initialOptions: baseOptions,
                contentRect: canvasFrame
            )
            defer {
                panel.orderOut(nil)
                panel.close()
            }

            var cancelCount = 0
            panel.onCancel = { cancelCount += 1 }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 150, y: 180),
                to: CGPoint(x: 570, y: 460),
                steps: 6,
                in: panel
            )

            #expect(panel.hasSelection)
            let rect = try #require(panel.selectionRect)
            #expect(abs(rect.minX - 150) <= 3.0)
            #expect(abs(rect.minY - 180) <= 3.0)
            #expect(abs(rect.width - 420) <= 3.0)
            #expect(abs(rect.height - 280) <= 3.0)
            #expect(panel.isConfigBarVisible, "Pre-record config bar must appear once selection is locked")

            // Verify config bar accepts first mouse & is hit-testable inside the overlay
            let configBar = try #require(panel.configBarView)
            panel.contentView?.layoutSubtreeIfNeeded()
            let barCenter = try AppKitUIE2EHarness.centerInContentView(of: configBar, in: panel)
            let barHit = panel.contentView?.hitTest(barCenter)
            #expect(barHit != nil && (barHit === configBar || barHit!.isDescendant(of: configBar)))
            let probeClick = try AppKitUIE2EHarness.makeMouseEvent(
                type: .leftMouseDown,
                windowPoint: barCenter,
                windowNumber: panel.windowNumber
            )
            #expect(configBar.acceptsFirstMouse(for: probeClick))

            // Single Esc MUST exit immediately (no multi-Esc trap!) and never double-fire
            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: panel)
            panel.cancelOperation(nil)
            #expect(cancelCount == 1, "Confirmed selection + 1 Esc must exit in ONE press with cancelCount == 1 (got \(cancelCount))")
        }

        // 1C. Gear popover toggle -> 1st Esc closes popover ONLY (0), 2nd Esc exits (1)
        do {
            let panel = RecordingOverlayPanel(
                screen: screen,
                windows: [],
                initialGlobalRect: nil,
                initialOptions: baseOptions,
                contentRect: canvasFrame
            )
            defer {
                panel.orderOut(nil)
                panel.close()
            }

            var cancelCount = 0
            panel.onCancel = { cancelCount += 1 }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 160, y: 200),
                to: CGPoint(x: 560, y: 460),
                steps: 5,
                in: panel
            )
            #expect(panel.hasSelection)
            #expect(!panel.isSettingsPopoverOpen)

            // Open gear popover and confirm hit-testing reaches popover subviews cleanly
            panel.toggleSettingsPopover()
            #expect(panel.isSettingsPopoverOpen)
            let popoverView = try #require(panel.settingsPopoverView)
            #expect(!popoverView.isHidden)

            panel.contentView?.layoutSubtreeIfNeeded()
            let popoverCenter = try AppKitUIE2EHarness.centerInContentView(of: popoverView, in: panel)
            let popoverHit = panel.contentView?.hitTest(popoverCenter)
            #expect(
                popoverHit != nil && (popoverHit === popoverView || popoverHit!.isDescendant(of: popoverView)),
                "Gear popover must receive hitTest directly rather than being swallowed by canvas"
            )

            // 1st Esc closes gear popover ONLY
            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: panel)
            #expect(!panel.isSettingsPopoverOpen)
            #expect(popoverView.isHidden)
            #expect(cancelCount == 0, "1st Esc while gear popover is open must close popover ONLY")
            #expect(panel.hasSelection)

            // 2nd Esc exits recording overlay cleanly once
            try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: panel)
            panel.cancelOperation(nil)
            #expect(cancelCount == 1, "2nd Esc after closing popover must exit exactly once (got \(cancelCount))")
        }

        // 1D. Confirm Return starts recording with matching global rect and options
        do {
            let panel = RecordingOverlayPanel(
                screen: screen,
                windows: [],
                initialGlobalRect: nil,
                initialOptions: baseOptions,
                contentRect: canvasFrame
            )
            defer {
                panel.orderOut(nil)
                panel.close()
            }

            var startedRect: CGRect?
            panel.onStartRecording = { globalRect, _, _ in
                startedRect = globalRect
            }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)

            try AppKitUIE2EHarness.realDrag(
                from: CGPoint(x: 180, y: 190),
                to: CGPoint(x: 540, y: 450),
                steps: 5,
                in: panel
            )
            try AppKitUIE2EHarness.realKeyDown(keyCode: 36, characters: "\r", in: panel)
            let recorded = try #require(startedRect, "Return with active selection must trigger onStartRecording")
            #expect(abs(recorded.width - 360) <= 3.0 && abs(recorded.height - 260) <= 3.0)
        }
    }

    // MARK: - Test 2: PinWindowController Zoom Bounds, Ghost Mode + Un-Ghost Pill, and Esc Close

    @Test("PinWindowController — instantiation, scroll zoom bounds (25%–400%), Ghost Mode + Un-Ghost pill click, and Esc close")
    func pinWindowZoomGhostModeUnghostPillAndEscClose() throws {
        let screen = try AppKitUIE2EHarness.ensureAppAndScreen()
        let beforeCount = PinWindowController.activeCount

        let pinImage = try AppKitUIE2EHarness.makeDesktopUIFixture(
            logicalSize: CGSize(width: 240, height: 160),
            scale: 2.0
        )
        let initialRect = CGRect(
            x: screen.visibleFrame.minX + 120,
            y: screen.visibleFrame.minY + 120,
            width: 240,
            height: 160
        )
        let controller = PinWindowController(
            image: pinImage,
            initialRect: initialRect
        )
        defer { controller.closePin() }

        controller.showPin()
        let pinWindow = try #require(controller.window)
        #expect(PinWindowController.activeCount == beforeCount + 1)
        #expect(abs(controller.zoomScale - 1.0) < 0.001)
        #expect(abs(pinWindow.frame.width - 240) <= 2.0)

        // 1. Scroll-wheel zoom bounds: zoom aggressively UP -> clamped at 400% (4.0)
        for _ in 0..<45 {
            let zoomUpEvent = try AppKitUIE2EHarness.makeScrollWheelEvent(deltaY: 8)
            controller.pinContentView.scrollWheel(with: zoomUpEvent)
        }
        #expect(abs(controller.zoomScale - 4.0) < 0.001, "Scroll zoom upper bound must clamp cleanly at 400% (got \(controller.zoomScale))")
        #expect(abs(pinWindow.frame.width - 960) <= 4.0)

        // 2. Scroll-wheel zoom aggressively DOWN -> clamped at 25% (0.25)
        for _ in 0..<80 {
            let zoomDownEvent = try AppKitUIE2EHarness.makeScrollWheelEvent(deltaY: -8)
            controller.pinContentView.scrollWheel(with: zoomDownEvent)
        }
        #expect(abs(controller.zoomScale - 0.25) < 0.001, "Scroll zoom lower bound must clamp cleanly at 25% (got \(controller.zoomScale))")
        #expect(abs(pinWindow.frame.width - 60) <= 4.0)

        // Reset zoom via real `0` key (keyCode 29)
        try AppKitUIE2EHarness.realKeyDown(keyCode: 29, characters: "0", in: pinWindow)
        #expect(abs(controller.zoomScale - 1.0) < 0.001)

        // 3. Ghost Mode (`G`, keyCode 5): sets ignoresMouseEvents = true + spawns clickable Un-Ghost pill
        try AppKitUIE2EHarness.realKeyDown(keyCode: 5, characters: "g", in: pinWindow)
        #expect(controller.isGhostMode)
        #expect(pinWindow.ignoresMouseEvents, "Ghost Mode must set ignoresMouseEvents = true on pin panel")

        let unghostPanel = try #require(controller.unghostPanel, "Ghost Mode must spawn clickable Un-Ghost pill panel")
        #expect(!unghostPanel.ignoresMouseEvents)
        let pillContent = try #require(unghostPanel.contentView)
        pillContent.layoutSubtreeIfNeeded()

        // Hit-test center of Un-Ghost pill -> must resolve to an NSControl that accepts first mouse
        let pillCenter = CGPoint(x: pillContent.bounds.midX, y: pillContent.bounds.midY)
        let hitView = try #require(pillContent.hitTest(pillCenter), "Un-Ghost pill center must pass hitTest")
        let unghostControl = try #require(hitView as? NSControl, "Un-Ghost pill hit view must be an NSControl (got \(type(of: hitView)))")
        try AppKitUIE2EHarness.realClickControl(unghostControl, in: unghostPanel, label: "pin.unghost")

        // Clicking Un-Ghost pill restores normal interactivity and removes pill
        #expect(!controller.isGhostMode, "Clicking Un-Ghost pill must exit Ghost Mode")
        #expect(!pinWindow.ignoresMouseEvents, "Exiting Ghost Mode must restore ignoresMouseEvents = false")
        #expect(controller.unghostPanel == nil, "Un-Ghost pill panel must dismiss after exiting Ghost Mode")

        // 4. Real `Esc` (keyCode 53) closes the Pin window cleanly
        try AppKitUIE2EHarness.realKeyDown(keyCode: 53, characters: "\u{1b}", in: pinWindow)
        #expect(!pinWindow.isVisible, "Esc must close PinWindowController window")
        #expect(PinWindowController.activeCount == beforeCount)
    }

    // MARK: - Test 3: PreferencesViewModel Hotkey Recording, Unchanged-Combo Resume & Conflict Handling

    @Test("PreferencesViewModel — hotkey recording, unchanged-combo resume, and conflict state handling")
    func preferencesViewModelHotkeyRecordingUnchangedResumeAndConflicts() throws {
        _ = try AppKitUIE2EHarness.ensureAppAndScreen()

        // Preserve user's live persisted SnapCastSettings so tests never clobber real preferences
        let originalPersistedSettings = SnapCastSettings.load()
        defer { originalPersistedSettings.save() }

        let hotKeyManager = HotKeyManager()
        defer { hotKeyManager.unregisterAll() }

        // Use distinctive safe combos unlikely to clash with system apps during unit test runs
        let initialScreenshot = HotKeyCombo(
            keyCode: 101, // F9
            carbonModifiers: HotKeyCombo.carbonControlKey | HotKeyCombo.carbonOptionKey,
            displayString: "⌃⌥F9"
        )
        let initialRecording = HotKeyCombo(
            keyCode: 109, // F10
            carbonModifiers: HotKeyCombo.carbonControlKey | HotKeyCombo.carbonOptionKey,
            displayString: "⌃⌥F10"
        )

        var testSettings = originalPersistedSettings
        testSettings.screenshotHotKey = initialScreenshot
        testSettings.recordingHotKey = initialRecording

        let initialRegResult = hotKeyManager.reregister(
            screenshot: initialScreenshot,
            recording: initialRecording
        ) { _ in }
        #expect(!hotKeyManager.isSuspended)

        var latestSettings: SnapCastSettings = testSettings
        var vmRef: PreferencesViewModel?
        let vm = PreferencesViewModel(
            settings: testSettings,
            hotKeyResult: initialRegResult,
            onSettingsChanged: { updated in
                let hotKeysChanged = updated.screenshotHotKey != latestSettings.screenshotHotKey
                    || updated.recordingHotKey != latestSettings.recordingHotKey
                latestSettings = updated
                if hotKeysChanged || hotKeyManager.isSuspended {
                    let result = hotKeyManager.reregister(
                        screenshot: updated.screenshotHotKey,
                        recording: updated.recordingHotKey
                    )
                    vmRef?.syncHotKeyResult(result)
                }
            },
            onHotKeyRecordingChanged: { isRecording in
                if isRecording {
                    hotKeyManager.suspendTemporarily()
                } else {
                    let result = hotKeyManager.resumeIfSuspended()
                    vmRef?.syncHotKeyResult(result)
                }
            }
        )
        vmRef = vm

        // 1. Start recording -> suspends HotKeyManager cleanly
        vm.startRecording(for: .screenshot)
        #expect(vm.recordingSlot == .screenshot)
        #expect(hotKeyManager.isSuspended, "Starting hotkey recording must suspend global hotkeys")

        // 2. Unmodified regular key (`a`, keyCode 0) is rejected with hint, recording stays active
        let bareA = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 0,
            characters: "a",
            modifierFlags: [],
            windowNumber: 0
        )
        let consumedBare = vm.handleRecorderKeyEvent(bareA)
        #expect(consumedBare == nil)
        #expect(vm.recordingSlot == .screenshot)
        #expect(vm.recorderHint != nil)
        #expect(hotKeyManager.isSuspended)

        // 3. Entering the UNCHANGED combo resumes HotKeyManager (isSuspended == false!) without mutating settings
        let sameComboEvent = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 101, // F9
            characters: "",
            modifierFlags: [.control, .option],
            windowNumber: 0
        )
        _ = vm.handleRecorderKeyEvent(sameComboEvent)
        #expect(vm.recordingSlot == nil)
        #expect(vm.settings.screenshotHotKey == initialScreenshot)
        #expect(
            !hotKeyManager.isSuspended,
            "Entering the unchanged hotkey combo MUST resume HotKeyManager (isSuspended == false)"
        )

        // 4. Duplicate combo matching the OTHER slot (.recording) is rejected with warning hint
        vm.startRecording(for: .screenshot)
        #expect(hotKeyManager.isSuspended)
        let duplicateEvent = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 109, // F10 (recording slot's combo)
            characters: "",
            modifierFlags: [.control, .option],
            windowNumber: 0
        )
        _ = vm.handleRecorderKeyEvent(duplicateEvent)
        #expect(vm.recordingSlot == .screenshot, "Duplicate combo with other slot must stay in recording mode")
        #expect(vm.recorderHint?.contains("相同") == true)
        #expect(vm.settings.screenshotHotKey == initialScreenshot)

        // 5. Pressing Esc cancels recording and resumes HotKeyManager cleanly
        let escEvent = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 53,
            characters: "\u{1b}",
            modifierFlags: [],
            windowNumber: 0
        )
        _ = vm.handleRecorderKeyEvent(escEvent)
        #expect(vm.recordingSlot == nil)
        #expect(!hotKeyManager.isSuspended, "Esc while recording must resume HotKeyManager")

        // 6. Recording a brand-new valid combo (⌃⌥⇧K, keyCode 40) updates settings & resumes HotKeyManager
        vm.startRecording(for: .screenshot)
        #expect(hotKeyManager.isSuspended)
        let newComboEvent = try AppKitUIE2EHarness.makeKeyEvent(
            keyCode: 40, // kVK_ANSI_K
            characters: "K",
            charactersIgnoringModifiers: "k",
            modifierFlags: [.control, .option, .shift],
            windowNumber: 0
        )
        _ = vm.handleRecorderKeyEvent(newComboEvent)
        #expect(vm.recordingSlot == nil)
        #expect(vm.settings.screenshotHotKey.keyCode == 40)
        #expect(vm.settings.screenshotHotKey.displayString == "⌃⌥⇧K")
        #expect(!hotKeyManager.isSuspended, "Committing new hotkey combo must re-register and leave isSuspended == false")

        // 7. Conflict state handling:
        //    (a) HotKeyManager detects identical screenshot/recording combo conflict cleanly
        let duplicateReg = hotKeyManager.reregister(
            screenshot: initialScreenshot,
            recording: initialScreenshot
        )
        #expect(duplicateReg.recordingConflict)
        #expect(duplicateReg.hasAnyConflict)
        #expect(duplicateReg.recordingStatus == OSStatus(eventHotKeyExistsErr))

        //    (b) PreferencesViewModel surfaces external conflict state (e.g., Feishu holding ⌘⇧A)
        let simulatedExternalConflict = HotKeyRegistrationResult(
            screenshotConflict: true,
            recordingConflict: false,
            screenshotStatus: OSStatus(eventHotKeyExistsErr),
            recordingStatus: noErr
        )
        vm.syncHotKeyResult(simulatedExternalConflict)
        #expect(vm.hotKeyResult.hasAnyConflict)
        #expect(vm.hotKeyResult.screenshotConflict)
        #expect(!vm.hotKeyResult.recordingConflict)

        //    (c) Applying a preset that collides with the other slot auto-reassigns the other slot & keeps hotkeys active
        vm.settings.recordingHotKey = .altOptionScreenshot
        vm.startRecording(for: .screenshot)
        vm.applyScreenshotPreset(.altOptionScreenshot)
        #expect(vm.recordingSlot == nil)
        #expect(vm.settings.screenshotHotKey == .altOptionScreenshot)
        #expect(vm.settings.recordingHotKey == .altControlRecording, "Colliding recording slot must auto-reassign")
        #expect(!hotKeyManager.isSuspended)

        //    (d) Applying an unchanged preset while recording MUST also resume HotKeyManager (regression guard!)
        vm.startRecording(for: .screenshot)
        #expect(hotKeyManager.isSuspended)
        vm.applyScreenshotPreset(.altOptionScreenshot)
        #expect(vm.recordingSlot == nil)
        #expect(!hotKeyManager.isSuspended, "Applying unchanged preset while recording must resume HotKeyManager")
    }
}
