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
        #expect(initial.countdownEnabled)
        #expect(initial.saveDirectoryPath.hasSuffix("Pictures/SnapCast"))

        var modified = initial
        modified.defaultRecordingFormat = .gif
        modified.mp4FPS = 60
        modified.gifFPS = 15
        modified.recordSystemAudio = false
        modified.recordMicrophone = true
        modified.showCursor = false
        modified.countdownEnabled = false
        modified.saveDirectoryPath = "/tmp/SnapCastCustom"
        modified.save(to: defaults)

        let reloaded = SnapCastSettings.load(from: defaults)
        #expect(reloaded == modified)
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
