import CoreGraphics
import Foundation

/// Kind of capture stored in `CaptureHistoryStore`.
public enum CaptureHistoryKind: String, Sendable, Codable {
    case screenshot
    case recording
}

/// Persistent metadata record for a captured screenshot or screen recording.
public struct CaptureHistoryEntry: Sendable, Equatable, Identifiable, Codable {
    public let id: UUID
    public let kind: CaptureHistoryKind
    public let createdAt: Date
    public let filePath: String
    public let thumbnailPath: String?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let durationSeconds: Double?
    public let annotations: [AnnotationItem]?

    public var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    public var thumbnailURL: URL? {
        thumbnailPath.map { URL(fileURLWithPath: $0) }
    }

    public init(
        id: UUID = UUID(),
        kind: CaptureHistoryKind,
        createdAt: Date = Date(),
        filePath: String,
        thumbnailPath: String? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        durationSeconds: Double? = nil,
        annotations: [AnnotationItem]? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.filePath = filePath
        self.thumbnailPath = thumbnailPath
        self.pixelWidth = max(0, pixelWidth)
        self.pixelHeight = max(0, pixelHeight)
        self.durationSeconds = durationSeconds
        self.annotations = annotations
    }
}

public enum CaptureHistoryError: LocalizedError, Sendable {
    case pngEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .pngEncodingFailed:
            return "历史记录图片 PNG 编码失败"
        }
    }
}

/// Local 100%-offline ring-buffer store persisting the most recent `maxEntries` screenshots & recordings
/// with `<= 240px` PNG thumbnails and atomic JSON manifest updates.
public actor CaptureHistoryStore {
    public static let shared = CaptureHistoryStore()

    public let baseDirectory: URL
    public let maxEntries: Int

    private let manifestURL: URL
    private let itemsDirectory: URL
    private let thumbnailsDirectory: URL
    private var entriesCache: [CaptureHistoryEntry]?

    public init(baseDirectory: URL? = nil, maxEntries: Int = 30) {
        let resolvedBase: URL
        if let explicit = baseDirectory {
            resolvedBase = explicit
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library", isDirectory: true)
                    .appendingPathComponent("Application Support", isDirectory: true)
            resolvedBase = appSupport
                .appendingPathComponent("SnapCast", isDirectory: true)
                .appendingPathComponent("History", isDirectory: true)
        }
        self.baseDirectory = resolvedBase
        self.maxEntries = max(1, maxEntries)
        self.manifestURL = resolvedBase.appendingPathComponent("history.json", isDirectory: false)
        self.itemsDirectory = resolvedBase.appendingPathComponent("items", isDirectory: true)
        self.thumbnailsDirectory = resolvedBase.appendingPathComponent("thumbnails", isDirectory: true)
    }

    /// Loads persisted history entries sorted newest-first.
    public func loadEntries() -> [CaptureHistoryEntry] {
        if let cached = entriesCache {
            return cached
        }
        let decoded = readManifestFromDisk()
        entriesCache = decoded
        return decoded
    }

    /// Records a screenshot into history, saving a fallback PNG under `items/` if `savedURL == nil`,
    /// generating a crisp `<= 240px` thumbnail, and pruning entries exceeding `maxEntries`.
    @discardableResult
    public func recordScreenshot(
        image: CGImage,
        savedURL: URL?,
        annotations: [AnnotationItem]? = nil
    ) async throws -> CaptureHistoryEntry {
        try ensureDirectories()
        let entryID = UUID()

        let finalFileURL: URL
        if let provided = savedURL, FileManager.default.fileExists(atPath: provided.path) {
            finalFileURL = provided
        } else {
            guard let pngData = AnnotationRenderer.pngData(from: image) else {
                throw CaptureHistoryError.pngEncodingFailed
            }
            let fallbackURL = itemsDirectory.appendingPathComponent("\(entryID.uuidString).png", isDirectory: false)
            try pngData.write(to: fallbackURL, options: .atomic)
            finalFileURL = fallbackURL
        }

        let thumbPath = writeThumbnail(from: image, id: entryID)
        let entry = CaptureHistoryEntry(
            id: entryID,
            kind: .screenshot,
            createdAt: Date(),
            filePath: finalFileURL.path,
            thumbnailPath: thumbPath,
            pixelWidth: image.width,
            pixelHeight: image.height,
            durationSeconds: nil,
            annotations: (annotations?.isEmpty == false) ? annotations : nil
        )

        var current = loadEntries()
        current.insert(entry, at: 0)
        current = pruneExcessEntries(current)
        entriesCache = current
        try writeManifestToDisk(current)
        return entry
    }

    /// Records a completed MP4/GIF recording into history with optional cover thumbnail.
    @discardableResult
    public func recordRecording(
        url: URL,
        durationSeconds: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        thumbnail: CGImage? = nil
    ) async throws -> CaptureHistoryEntry {
        try ensureDirectories()
        let entryID = UUID()
        let thumbPath = thumbnail.flatMap { writeThumbnail(from: $0, id: entryID) }

        let entry = CaptureHistoryEntry(
            id: entryID,
            kind: .recording,
            createdAt: Date(),
            filePath: url.path,
            thumbnailPath: thumbPath,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            durationSeconds: max(0, durationSeconds),
            annotations: nil
        )

        var current = loadEntries()
        current.insert(entry, at: 0)
        current = pruneExcessEntries(current)
        entriesCache = current
        try writeManifestToDisk(current)
        return entry
    }

    /// Removes a single history entry and cleans up its store-owned thumbnail & internal fallback PNG
    /// (never deletes external user-saved files outside `items/`).
    public func delete(id: UUID) throws {
        var current = loadEntries()
        guard let idx = current.firstIndex(where: { $0.id == id }) else { return }
        let removed = current.remove(at: idx)
        cleanupStoreOwnedFiles(for: removed)
        entriesCache = current
        try ensureDirectories()
        try writeManifestToDisk(current)
    }

    /// Clears all entries and removes store-owned thumbnails and fallback PNGs.
    public func clearAll() throws {
        let current = loadEntries()
        for entry in current {
            cleanupStoreOwnedFiles(for: entry)
        }
        entriesCache = []
        try ensureDirectories()
        try writeManifestToDisk([])
    }

    // MARK: - Persistence & Thumbnail Helpers

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
    }

    private func readManifestFromDisk() -> [CaptureHistoryEntry] {
        guard let data = try? Data(contentsOf: manifestURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([CaptureHistoryEntry].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.createdAt > $1.createdAt }
    }

    private func writeManifestToDisk(_ entries: [CaptureHistoryEntry]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entries)
        try data.write(to: manifestURL, options: .atomic)
    }

    private func pruneExcessEntries(_ entries: [CaptureHistoryEntry]) -> [CaptureHistoryEntry] {
        guard entries.count > maxEntries else { return entries }
        let kept = Array(entries.prefix(maxEntries))
        let evicted = entries.dropFirst(maxEntries)
        for entry in evicted {
            cleanupStoreOwnedFiles(for: entry)
        }
        return kept
    }

    private func cleanupStoreOwnedFiles(for entry: CaptureHistoryEntry) {
        let fm = FileManager.default
        if let thumbPath = entry.thumbnailPath, isInside(path: thumbPath, directory: thumbnailsDirectory) {
            try? fm.removeItem(atPath: thumbPath)
        }
        if isInside(path: entry.filePath, directory: itemsDirectory) {
            try? fm.removeItem(atPath: entry.filePath)
        }
    }

    private func isInside(path: String, directory: URL) -> Bool {
        let standardizedDir = directory.standardizedFileURL.path
        let standardizedFile = URL(fileURLWithPath: path).standardizedFileURL.path
        return standardizedFile.hasPrefix(standardizedDir + "/")
    }

    private func writeThumbnail(from image: CGImage, id: UUID) -> String? {
        guard let thumbImage = makeThumbnailImage(from: image, maxDimension: 240),
              let pngData = AnnotationRenderer.pngData(from: thumbImage)
        else {
            return nil
        }
        let thumbURL = thumbnailsDirectory.appendingPathComponent("\(id.uuidString).png", isDirectory: false)
        do {
            try pngData.write(to: thumbURL, options: .atomic)
            return thumbURL.path
        } catch {
            return nil
        }
    }

    private func makeThumbnailImage(from image: CGImage, maxDimension: CGFloat) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let longest = max(w, h)
        let scale = longest > maxDimension ? (maxDimension / longest) : 1.0
        let dstW = max(1, Int((w * scale).rounded()))
        let dstH = max(1, Int((h * scale).rounded()))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        return ctx.makeImage()
    }
}
