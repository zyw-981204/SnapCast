import AppKit
import Foundation
import Testing
@testable import SnapCastCore

@Suite("SnapCastSettings Tests")
struct AppSettingsTests {

    @Test("Default settings and UserDefaults persistence round-trip")
    func defaultsAndPersistenceRoundTrip() throws {
        let suiteName = "uno.zywcly.snapcast.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = SnapCastSettings.load(from: defaults)
        #expect(initial.defaultRecordingFormat == .mp4)
        #expect(initial.mp4FPS == 30)
        #expect(initial.gifFPS == 12)
        #expect(initial.recordSystemAudio)
        #expect(!initial.recordMicrophone)
        #expect(initial.showCursor)
        #expect(!initial.countdownEnabled)
        #expect(initial.screenshotHotKey == .defaultScreenshot)
        #expect(initial.recordingHotKey == .defaultRecording)
        #expect(!initial.showMagnifierOnHover)
        #expect(initial.autoCopyRecording)
        #expect(!initial.soundEffectsEnabled)
        #expect(!initial.showClickRipple)
        #expect(!initial.showKeystrokeHUD)
        #expect(!initial.showWebcamPiP)
        #expect(initial.saveDirectoryPath.hasSuffix("Pictures/SnapCast"))

        var modified = initial
        modified.defaultRecordingFormat = .gif
        modified.mp4FPS = 60
        modified.gifFPS = 15
        modified.recordSystemAudio = false
        modified.recordMicrophone = true
        modified.showCursor = false
        modified.countdownEnabled = true
        modified.screenshotHotKey = .altOptionScreenshot
        modified.recordingHotKey = .altControlRecording
        modified.showMagnifierOnHover = true
        modified.autoCopyRecording = false
        modified.soundEffectsEnabled = true
        modified.showClickRipple = true
        modified.showKeystrokeHUD = true
        modified.showWebcamPiP = true
        modified.saveDirectoryPath = "/tmp/SnapCastCustom"
        modified.save(to: defaults)

        let reloaded = SnapCastSettings.load(from: defaults)
        #expect(reloaded == modified)
    }

    @Test("Backward-compatible decoding of legacy v1 settings JSON")
    func legacyV1SettingsDecoding() throws {
        let legacyJSON = """
        {
            "saveDirectoryPath": "/tmp/LegacySnapCast",
            "defaultRecordingFormat": "gif",
            "mp4FPS": 60,
            "gifFPS": 15,
            "recordSystemAudio": false,
            "recordMicrophone": true,
            "showCursor": false,
            "countdownEnabled": true
        }
        """
        let data = try #require(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(SnapCastSettings.self, from: data)

        #expect(decoded.saveDirectoryPath == "/tmp/LegacySnapCast")
        #expect(decoded.defaultRecordingFormat == .gif)
        #expect(decoded.mp4FPS == 60)
        #expect(decoded.gifFPS == 15)
        #expect(!decoded.recordSystemAudio)
        #expect(decoded.recordMicrophone)
        #expect(!decoded.showCursor)
        #expect(decoded.countdownEnabled)

        // New v2.0 + v2.2 fields gracefully receive defaults.
        #expect(decoded.screenshotHotKey == .defaultScreenshot)
        #expect(decoded.recordingHotKey == .defaultRecording)
        #expect(!decoded.showMagnifierOnHover)
        #expect(decoded.autoCopyRecording)
        #expect(!decoded.soundEffectsEnabled)
        #expect(!decoded.showClickRipple)
        #expect(!decoded.showKeystrokeHUD)
        #expect(!decoded.showWebcamPiP)
    }

    @Test("HotKeyCombo presets, Cocoa conversion, and Codable round-trip")
    func hotKeyComboConversionAndCodable() throws {
        let fromCmdShiftA = try #require(HotKeyCombo.from(keyCode: 0, cocoaModifiers: [.command, .shift]))
        #expect(fromCmdShiftA == .defaultScreenshot)
        #expect(fromCmdShiftA.displayString == "⌘⇧A")
        #expect(fromCmdShiftA.menuKeyEquivalent == "a")
        #expect(fromCmdShiftA.cocoaModifierFlags == [.command, .shift])

        let fromOptShiftA = try #require(HotKeyCombo.from(keyCode: 0, cocoaModifiers: [.option, .shift]))
        #expect(fromOptShiftA == .altOptionScreenshot)
        #expect(fromOptShiftA.displayString == "⌥⇧A")

        let fromCtrlShiftA = try #require(HotKeyCombo.from(keyCode: 0, cocoaModifiers: [.control, .shift]))
        #expect(fromCtrlShiftA == .altControlScreenshot)
        #expect(fromCtrlShiftA.displayString == "⌃⇧A")

        let fromOptShiftR = try #require(HotKeyCombo.from(keyCode: 15, cocoaModifiers: [.option, .shift]))
        #expect(fromOptShiftR == .defaultRecording)
        #expect(fromOptShiftR.displayString == "⌥⇧R")
        #expect(fromOptShiftR.menuKeyEquivalent == "r")

        let fromCtrlShiftR = try #require(HotKeyCombo.from(keyCode: 15, cocoaModifiers: [.control, .shift]))
        #expect(fromCtrlShiftR == .altControlRecording)
        #expect(fromCtrlShiftR.displayString == "⌃⇧R")

        // Reject bare keys, Escape, and modifier-only keyCodes.
        #expect(HotKeyCombo.from(keyCode: 0, cocoaModifiers: []) == nil)
        #expect(HotKeyCombo.from(keyCode: 0, cocoaModifiers: [.shift]) == nil)
        #expect(HotKeyCombo.from(keyCode: 53, cocoaModifiers: [.command]) == nil)
        #expect(HotKeyCombo.from(keyCode: 55, cocoaModifiers: [.command]) == nil)

        // Allow function keys without primary modifiers.
        let f6 = try #require(HotKeyCombo.from(keyCode: 97, cocoaModifiers: []))
        #expect(f6.displayString == "F6")

        let encoded = try JSONEncoder().encode(fromOptShiftA)
        let decoded = try JSONDecoder().decode(HotKeyCombo.self, from: encoded)
        #expect(decoded == fromOptShiftA)
    }

    @Test("Save directory creation and collision-free output URL generation")
    func ensureSaveDirectoryAndCollisionFreeOutputURL() throws {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCastSettingsTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let nestedDir = tempBase.appendingPathComponent("Sub/Exports", isDirectory: true)
        let settings = SnapCastSettings(saveDirectoryPath: nestedDir.path)

        let ensured = try settings.ensureSaveDirectoryURL()
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: ensured.path, isDirectory: &isDir))
        #expect(isDir.boolValue)

        let first = try settings.makeOutputURL(prefix: "Screenshot", ext: ".png")
        #expect(first.pathExtension == "png")
        #expect(first.lastPathComponent.hasPrefix("Screenshot_"))
        try Data([0x00]).write(to: first)

        let second = try settings.makeOutputURL(prefix: "Screenshot", ext: "png")
        #expect(second != first)
        #expect(second.pathExtension == "png")
    }
}
