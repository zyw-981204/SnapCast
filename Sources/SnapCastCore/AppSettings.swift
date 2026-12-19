import Foundation

/// Output container format for screen recordings.
public enum RecordingFormat: String, CaseIterable, Sendable, Codable {
    case mp4
    case gif
}

/// Persistent user configuration for SnapCast screenshots and screen recordings.
public struct SnapCastSettings: Sendable, Equatable, Codable {
    private static let storageKey = "uno.zywcly.snapcast.settings.v1"

    public static var defaultSaveDirectoryPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("SnapCast", isDirectory: true)
            .path
    }

    public var saveDirectoryPath: String
    public var defaultRecordingFormat: RecordingFormat
    public var mp4FPS: Int
    public var gifFPS: Int
    public var recordSystemAudio: Bool
    public var recordMicrophone: Bool
    public var showCursor: Bool
    public var countdownEnabled: Bool

    public init(
        saveDirectoryPath: String = SnapCastSettings.defaultSaveDirectoryPath,
        defaultRecordingFormat: RecordingFormat = .mp4,
        mp4FPS: Int = 30,
        gifFPS: Int = 12,
        recordSystemAudio: Bool = true,
        recordMicrophone: Bool = false,
        showCursor: Bool = true,
        countdownEnabled: Bool = true
    ) {
        self.saveDirectoryPath = saveDirectoryPath
        self.defaultRecordingFormat = defaultRecordingFormat
        self.mp4FPS = max(1, mp4FPS)
        self.gifFPS = max(1, gifFPS)
        self.recordSystemAudio = recordSystemAudio
        self.recordMicrophone = recordMicrophone
        self.showCursor = showCursor
        self.countdownEnabled = countdownEnabled
    }

    /// Loads persisted settings from `UserDefaults.standard`, returning defaults if absent or invalid.
    public static func load() -> SnapCastSettings {
        load(from: .standard)
    }

    /// Loads persisted settings from the specified `UserDefaults` store.
    public static func load(from defaults: UserDefaults) -> SnapCastSettings {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(SnapCastSettings.self, from: data)
        else {
            return SnapCastSettings()
        }
        return decoded
    }

    /// Persists settings to `UserDefaults.standard`.
    public func save() {
        save(to: .standard)
    }

    /// Persists settings to the specified `UserDefaults` store.
    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// Resolves `saveDirectoryPath` (expanding `~` if present), creates the directory if missing,
    /// and returns its file URL.
    public func ensureSaveDirectoryURL() throws -> URL {
        let trimmed = saveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = trimmed.isEmpty ? Self.defaultSaveDirectoryPath : trimmed
        let expandedPath = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Generates a timestamped, collision-free output URL inside the ensured save directory.
    public func makeOutputURL(prefix: String, ext: String) throws -> URL {
        let directory = try ensureSaveDirectoryURL()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())

        let cleanPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "SnapCast"
            : prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))

        let fileManager = FileManager.default
        let baseName = "\(cleanPrefix)_\(timestamp)"
        var candidate = directory.appendingPathComponent(
            cleanExt.isEmpty ? baseName : "\(baseName).\(cleanExt)",
            isDirectory: false
        )

        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            let indexedName = "\(baseName)-\(suffix)"
            candidate = directory.appendingPathComponent(
                cleanExt.isEmpty ? indexedName : "\(indexedName).\(cleanExt)",
                isDirectory: false
            )
            suffix += 1
        }
        return candidate
    }
}
