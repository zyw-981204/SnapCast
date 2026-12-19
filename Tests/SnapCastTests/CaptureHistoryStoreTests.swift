import CoreGraphics
import Foundation
import Testing
@testable import SnapCastCore

@Suite("CaptureHistoryStore Tests")
struct CaptureHistoryStoreTests {

    private func makeTestImage(width: Int = 480, height: Int = 300) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 0.20, green: 0.44, blue: 1.0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    @Test("Records screenshots with fallback PNG + thumbnails, reloads from disk, and prunes ring buffer safely")
    func recordReloadAndPruneRingBuffer() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCastHistoryTest-\(UUID().uuidString)", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("ExternalUserSaves", isDirectory: true)
        let historyDir = tempRoot.appendingPathComponent("History", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = CaptureHistoryStore(baseDirectory: historyDir, maxEntries: 3)
        let img = makeTestImage(width: 480, height: 300)

        // Entry 1: external user-saved file (must NEVER be deleted when pruned from history!)
        let externalFile = externalDir.appendingPathComponent("user_saved.png")
        let png = try #require(AnnotationRenderer.pngData(from: img))
        try png.write(to: externalFile)

        let e1 = try await store.recordScreenshot(image: img, savedURL: externalFile, annotations: nil)
        #expect(e1.filePath == externalFile.path)
        let thumb1Path = try #require(e1.thumbnailPath)
        #expect(FileManager.default.fileExists(atPath: thumb1Path))

        // Entries 2, 3, 4: copied-only screenshots (savedURL == nil -> fallback PNG inside items/)
        let ann = [AnnotationItem(tool: .rect, rect: CGRect(x: 10, y: 10, width: 50, height: 40))]
        let e2 = try await store.recordScreenshot(image: img, savedURL: nil, annotations: ann)
        let e3 = try await store.recordScreenshot(image: img, savedURL: nil, annotations: nil)
        let e4 = try await store.recordScreenshot(image: img, savedURL: nil, annotations: nil)

        // Ring buffer capped at 3: newest [e4, e3, e2] kept; e1 pruned!
        let current = await store.loadEntries()
        #expect(current.count == 3)
        #expect(current.map(\.id) == [e4.id, e3.id, e2.id])

        // Pruned e1's thumbnail cleaned up, while external user-saved file remains untouched!
        #expect(!FileManager.default.fileExists(atPath: thumb1Path))
        #expect(FileManager.default.fileExists(atPath: externalFile.path))

        // Internal fallback PNG for e2 exists on disk and preserves annotations across reload
        #expect(FileManager.default.fileExists(atPath: e2.filePath))

        let reloadedStore = CaptureHistoryStore(baseDirectory: historyDir, maxEntries: 3)
        let reloaded = await reloadedStore.loadEntries()
        #expect(reloaded.count == 3)
        #expect(reloaded.first?.id == e4.id)
        #expect(reloaded.last?.annotations?.count == 1)
    }

    @Test("Records recordings, deletes single entry, and clears all store-owned files cleanly")
    func recordRecordingDeleteAndClearAll() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapCastHistoryRecTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = CaptureHistoryStore(baseDirectory: tempDir, maxEntries: 10)
        let fakeVideoURL = tempDir.appendingPathComponent("clip.mp4")
        try Data("mock".utf8).write(to: fakeVideoURL)

        let rec = try await store.recordRecording(
            url: fakeVideoURL,
            durationSeconds: 12.4,
            pixelWidth: 1280,
            pixelHeight: 720,
            thumbnail: makeTestImage(width: 320, height: 180)
        )
        #expect(rec.kind == .recording)
        #expect(rec.durationSeconds == 12.4)
        let recThumb = try #require(rec.thumbnailPath)
        #expect(FileManager.default.fileExists(atPath: recThumb))

        let shot = try await store.recordScreenshot(image: makeTestImage(), savedURL: nil, annotations: nil)
        #expect((await store.loadEntries()).count == 2)

        try await store.delete(id: rec.id)
        #expect((await store.loadEntries()).count == 1)
        #expect(!FileManager.default.fileExists(atPath: recThumb))
        #expect(FileManager.default.fileExists(atPath: fakeVideoURL.path))

        try await store.clearAll()
        #expect((await store.loadEntries()).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: shot.filePath))
    }
}
