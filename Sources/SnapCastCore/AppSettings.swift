import AppKit
import Foundation

/// Output container format for screen recordings.
public enum RecordingFormat: String, CaseIterable, Sendable, Codable {
    case mp4
    case gif
}

/// Serializable representation of a Carbon global hotkey combination.
public struct HotKeyCombo: Sendable, Equatable, Codable, Hashable {
    // ABI-stable Carbon EventModifiers bit masks (from HIToolbox/Events.h).
    public static let carbonCommandKey: UInt32 = 1 << 8  // 256 (cmdKey)
    public static let carbonShiftKey: UInt32   = 1 << 9  // 512 (shiftKey)
    public static let carbonOptionKey: UInt32  = 1 << 11 // 2048 (optionKey)
    public static let carbonControlKey: UInt32 = 1 << 12 // 4096 (controlKey)

    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var displayString: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.displayString = displayString
    }

    // MARK: - Built-in Presets

    /// `⌘⇧A` — Default screenshot shortcut.
    public static let defaultScreenshot = HotKeyCombo(
        keyCode: 0, // kVK_ANSI_A
        carbonModifiers: carbonCommandKey | carbonShiftKey,
        displayString: "⌘⇧A"
    )

    /// `⌥⇧A` — Alternative screenshot shortcut (Feishu/Lark friendly).
    public static let altOptionScreenshot = HotKeyCombo(
        keyCode: 0, // kVK_ANSI_A
        carbonModifiers: carbonOptionKey | carbonShiftKey,
        displayString: "⌥⇧A"
    )

    /// `⌃⇧A` — Alternative screenshot shortcut (Control + Shift).
    public static let altControlScreenshot = HotKeyCombo(
        keyCode: 0, // kVK_ANSI_A
        carbonModifiers: carbonControlKey | carbonShiftKey,
        displayString: "⌃⇧A"
    )

    /// `⌥⇧R` — Default recording shortcut.
    public static let defaultRecording = HotKeyCombo(
        keyCode: 15, // kVK_ANSI_R
        carbonModifiers: carbonOptionKey | carbonShiftKey,
        displayString: "⌥⇧R"
    )

    /// `⌃⇧R` — Alternative recording shortcut (Control + Shift).
    public static let altControlRecording = HotKeyCombo(
        keyCode: 15, // kVK_ANSI_R
        carbonModifiers: carbonControlKey | carbonShiftKey,
        displayString: "⌃⇧R"
    )

    // MARK: - Conversion Helpers

    /// Builds a validated `HotKeyCombo` from an AppKit keyDown `keyCode` and `modifierFlags`.
    /// Returns `nil` for bare modifier keys, Escape, or non-function keys without Cmd/Opt/Ctrl.
    public static func from(
        keyCode: UInt16,
        cocoaModifiers: NSEvent.ModifierFlags
    ) -> HotKeyCombo? {
        // Reject Escape and standalone modifier keys (Cmd, Shift, CapsLock, Option, Control, Fn).
        let rejectedKeyCodes: Set<UInt16> = [53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        guard !rejectedKeyCodes.contains(keyCode) else { return nil }

        let relevant = cocoaModifiers.intersection([.control, .option, .command, .shift])
        let isFunctionKey = Self.functionKeyLabels[keyCode] != nil
        let hasPrimaryModifier = relevant.contains(.command)
            || relevant.contains(.option)
            || relevant.contains(.control)

        // Require at least one primary modifier for regular keys so normal typing is never hijacked.
        guard hasPrimaryModifier || isFunctionKey else { return nil }
        guard let keyLabel = Self.keyDisplayName(for: keyCode) else { return nil }

        var carbonMods: UInt32 = 0
        var symbols = ""
        if relevant.contains(.control) {
            carbonMods |= carbonControlKey
            symbols.append("⌃")
        }
        if relevant.contains(.option) {
            carbonMods |= carbonOptionKey
            symbols.append("⌥")
        }
        if relevant.contains(.command) {
            carbonMods |= carbonCommandKey
            symbols.append("⌘")
        }
        if relevant.contains(.shift) {
            carbonMods |= carbonShiftKey
            symbols.append("⇧")
        }

        return HotKeyCombo(
            keyCode: UInt32(keyCode),
            carbonModifiers: carbonMods,
            displayString: symbols + keyLabel
        )
    }

    /// Converts Carbon modifier flags back to AppKit `NSEvent.ModifierFlags` for `NSMenuItem`.
    public var cocoaModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if (carbonModifiers & Self.carbonControlKey) != 0 { flags.insert(.control) }
        if (carbonModifiers & Self.carbonOptionKey) != 0 { flags.insert(.option) }
        if (carbonModifiers & Self.carbonCommandKey) != 0 { flags.insert(.command) }
        if (carbonModifiers & Self.carbonShiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    /// Lowercase key equivalent suitable for `NSMenuItem.keyEquivalent`.
    public var menuKeyEquivalent: String {
        Self.menuEquivalent(for: UInt16(truncatingIfNeeded: keyCode))
    }

    // MARK: - Key Code Tables

    private static let functionKeyLabels: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]

    private static let ansiKeyLabels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
        44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`",
        51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑"
    ]

    private static func keyDisplayName(for keyCode: UInt16) -> String? {
        functionKeyLabels[keyCode] ?? ansiKeyLabels[keyCode]
    }

    private static func menuEquivalent(for keyCode: UInt16) -> String {
        switch keyCode {
        case 36: return "\r"
        case 48: return "\t"
        case 49: return " "
        case 51: return "\u{08}"
        case 117: return String(UnicodeScalar(NSDeleteFunctionKey)!)
        case 122: return String(UnicodeScalar(NSF1FunctionKey)!)
        case 120: return String(UnicodeScalar(NSF2FunctionKey)!)
        case 99: return String(UnicodeScalar(NSF3FunctionKey)!)
        case 118: return String(UnicodeScalar(NSF4FunctionKey)!)
        case 96: return String(UnicodeScalar(NSF5FunctionKey)!)
        case 97: return String(UnicodeScalar(NSF6FunctionKey)!)
        case 98: return String(UnicodeScalar(NSF7FunctionKey)!)
        case 100: return String(UnicodeScalar(NSF8FunctionKey)!)
        case 101: return String(UnicodeScalar(NSF9FunctionKey)!)
        case 109: return String(UnicodeScalar(NSF10FunctionKey)!)
        case 103: return String(UnicodeScalar(NSF11FunctionKey)!)
        case 111: return String(UnicodeScalar(NSF12FunctionKey)!)
        case 123: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case 124: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case 125: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case 126: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        default:
            if let label = ansiKeyLabels[keyCode] {
                return label.lowercased()
            }
            return ""
        }
    }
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
    public var screenshotHotKey: HotKeyCombo
    public var recordingHotKey: HotKeyCombo
    public var showMagnifierOnHover: Bool
    public var autoCopyRecording: Bool
    public var soundEffectsEnabled: Bool
    public var showClickRipple: Bool
    public var showKeystrokeHUD: Bool
    public var showWebcamPiP: Bool

    private enum CodingKeys: String, CodingKey {
        case saveDirectoryPath
        case defaultRecordingFormat
        case mp4FPS
        case gifFPS
        case recordSystemAudio
        case recordMicrophone
        case showCursor
        case countdownEnabled
        case screenshotHotKey
        case recordingHotKey
        case showMagnifierOnHover
        case autoCopyRecording
        case soundEffectsEnabled
        case showClickRipple
        case showKeystrokeHUD
        case showWebcamPiP
    }

    public init(
        saveDirectoryPath: String = SnapCastSettings.defaultSaveDirectoryPath,
        defaultRecordingFormat: RecordingFormat = .mp4,
        mp4FPS: Int = 30,
        gifFPS: Int = 12,
        recordSystemAudio: Bool = true,
        recordMicrophone: Bool = false,
        showCursor: Bool = true,
        countdownEnabled: Bool = false,
        screenshotHotKey: HotKeyCombo = .defaultScreenshot,
        recordingHotKey: HotKeyCombo = .defaultRecording,
        showMagnifierOnHover: Bool = false,
        autoCopyRecording: Bool = true,
        soundEffectsEnabled: Bool = false,
        showClickRipple: Bool = false,
        showKeystrokeHUD: Bool = false,
        showWebcamPiP: Bool = false
    ) {
        self.saveDirectoryPath = saveDirectoryPath
        self.defaultRecordingFormat = defaultRecordingFormat
        self.mp4FPS = max(1, mp4FPS)
        self.gifFPS = max(1, gifFPS)
        self.recordSystemAudio = recordSystemAudio
        self.recordMicrophone = recordMicrophone
        self.showCursor = showCursor
        self.countdownEnabled = countdownEnabled
        self.screenshotHotKey = screenshotHotKey
        self.recordingHotKey = recordingHotKey
        self.showMagnifierOnHover = showMagnifierOnHover
        self.autoCopyRecording = autoCopyRecording
        self.soundEffectsEnabled = soundEffectsEnabled
        self.showClickRipple = showClickRipple
        self.showKeystrokeHUD = showKeystrokeHUD
        self.showWebcamPiP = showWebcamPiP
    }

    /// Backward-compatible decoder so existing v1/v2.0/v2.1 UserDefaults JSON upgrades cleanly.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.saveDirectoryPath = try container.decodeIfPresent(String.self, forKey: .saveDirectoryPath)
            ?? Self.defaultSaveDirectoryPath
        self.defaultRecordingFormat = try container.decodeIfPresent(RecordingFormat.self, forKey: .defaultRecordingFormat)
            ?? .mp4
        let decodedMP4FPS = try container.decodeIfPresent(Int.self, forKey: .mp4FPS) ?? 30
        let decodedGIFFPS = try container.decodeIfPresent(Int.self, forKey: .gifFPS) ?? 12
        self.mp4FPS = max(1, decodedMP4FPS)
        self.gifFPS = max(1, decodedGIFFPS)
        self.recordSystemAudio = try container.decodeIfPresent(Bool.self, forKey: .recordSystemAudio) ?? true
        self.recordMicrophone = try container.decodeIfPresent(Bool.self, forKey: .recordMicrophone) ?? false
        self.showCursor = try container.decodeIfPresent(Bool.self, forKey: .showCursor) ?? true
        self.countdownEnabled = try container.decodeIfPresent(Bool.self, forKey: .countdownEnabled) ?? false
        self.screenshotHotKey = try container.decodeIfPresent(HotKeyCombo.self, forKey: .screenshotHotKey)
            ?? .defaultScreenshot
        self.recordingHotKey = try container.decodeIfPresent(HotKeyCombo.self, forKey: .recordingHotKey)
            ?? .defaultRecording
        self.showMagnifierOnHover = try container.decodeIfPresent(Bool.self, forKey: .showMagnifierOnHover) ?? false
        self.autoCopyRecording = try container.decodeIfPresent(Bool.self, forKey: .autoCopyRecording) ?? true
        self.soundEffectsEnabled = try container.decodeIfPresent(Bool.self, forKey: .soundEffectsEnabled) ?? false
        self.showClickRipple = try container.decodeIfPresent(Bool.self, forKey: .showClickRipple) ?? false
        self.showKeystrokeHUD = try container.decodeIfPresent(Bool.self, forKey: .showKeystrokeHUD) ?? false
        self.showWebcamPiP = try container.decodeIfPresent(Bool.self, forKey: .showWebcamPiP) ?? false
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
