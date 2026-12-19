import Carbon
import Foundation
import SnapCastCore

public enum GlobalHotKeyAction: UInt32, Sendable {
    case screenshot = 1
    case record = 2
}

/// Result of registering the user's configured screenshot and recording global hotkeys.
public struct HotKeyRegistrationResult: Sendable, Equatable {
    public let screenshotConflict: Bool
    public let recordingConflict: Bool
    public let screenshotStatus: OSStatus
    public let recordingStatus: OSStatus

    public init(
        screenshotConflict: Bool,
        recordingConflict: Bool,
        screenshotStatus: OSStatus,
        recordingStatus: OSStatus
    ) {
        self.screenshotConflict = screenshotConflict
        self.recordingConflict = recordingConflict
        self.screenshotStatus = screenshotStatus
        self.recordingStatus = recordingStatus
    }

    public var hasAnyConflict: Bool {
        screenshotConflict || recordingConflict
    }

    public static let clean = HotKeyRegistrationResult(
        screenshotConflict: false,
        recordingConflict: false,
        screenshotStatus: noErr,
        recordingStatus: noErr
    )
}

private let snapCastHotKeySignature: OSType = 0x534E4150 // 'SNAP'

private func snapCastHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    guard hotKeyID.signature == snapCastHotKeySignature else {
        return OSStatus(eventNotHandledErr)
    }

    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    let actionID = hotKeyID.id
    Task { @MainActor in
        manager.handleHotKey(id: actionID)
    }
    return noErr
}

@MainActor
public final class HotKeyManager {
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var onHotKey: (@MainActor (GlobalHotKeyAction) -> Void)?

    private var currentScreenshot: HotKeyCombo = .defaultScreenshot
    private var currentRecording: HotKeyCombo = .defaultRecording
    public private(set) var isSuspended: Bool = false

    public private(set) var lastRegistrationResult: HotKeyRegistrationResult = .clean

    public init() {}

    /// Registers the default screenshot and recording hotkeys.
    @discardableResult
    public func registerDefaultHotKeys(
        handler: @escaping @MainActor (GlobalHotKeyAction) -> Void
    ) -> HotKeyRegistrationResult {
        reregister(
            screenshot: .defaultScreenshot,
            recording: .defaultRecording,
            handler: handler
        )
    }

    /// Live re-registers global Carbon hotkeys without restarting the application.
    /// Uses `kEventHotKeyExclusive` and system symbolic hotkey lookup to surface conflicts immediately.
    @discardableResult
    public func reregister(
        screenshot: HotKeyCombo,
        recording: HotKeyCombo,
        handler: (@MainActor (GlobalHotKeyAction) -> Void)? = nil
    ) -> HotKeyRegistrationResult {
        if let handler {
            self.onHotKey = handler
        }
        self.currentScreenshot = screenshot
        self.currentRecording = recording
        self.isSuspended = false

        unregisterHotKeysOnly()
        let installStatus = ensureEventHandlerInstalled()
        guard installStatus == noErr else {
            let failed = HotKeyRegistrationResult(
                screenshotConflict: true,
                recordingConflict: true,
                screenshotStatus: installStatus,
                recordingStatus: installStatus
            )
            lastRegistrationResult = failed
            return failed
        }

        let screenshotOutcome = registerSingleHotKey(action: .screenshot, combo: screenshot)
        let recordingOutcome: (conflict: Bool, status: OSStatus)
        if recording.keyCode == screenshot.keyCode && recording.carbonModifiers == screenshot.carbonModifiers {
            recordingOutcome = (true, OSStatus(eventHotKeyExistsErr))
        } else {
            recordingOutcome = registerSingleHotKey(action: .record, combo: recording)
        }

        let result = HotKeyRegistrationResult(
            screenshotConflict: screenshotOutcome.conflict,
            recordingConflict: recordingOutcome.conflict,
            screenshotStatus: screenshotOutcome.status,
            recordingStatus: recordingOutcome.status
        )
        lastRegistrationResult = result
        return result
    }

    /// Temporarily unregisters global hotkeys while the Settings Hotkey Recorder is capturing keystrokes.
    public func suspendTemporarily() {
        guard !isSuspended else { return }
        isSuspended = true
        unregisterHotKeysOnly()
    }

    /// Restores global hotkeys after the Settings Hotkey Recorder finishes or cancels.
    @discardableResult
    public func resumeIfSuspended() -> HotKeyRegistrationResult {
        guard isSuspended else { return lastRegistrationResult }
        return reregister(screenshot: currentScreenshot, recording: currentRecording)
    }

    public func unregisterAll() {
        isSuspended = false
        unregisterHotKeysOnly()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    // MARK: - Private

    private func unregisterHotKeysOnly() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func ensureEventHandlerInstalled() -> OSStatus {
        if eventHandlerRef != nil {
            return noErr
        }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        return InstallEventHandler(
            GetApplicationEventTarget(),
            snapCastHotKeyCallback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func registerSingleHotKey(
        action: GlobalHotKeyAction,
        combo: HotKeyCombo
    ) -> (conflict: Bool, status: OSStatus) {
        let hotKeyID = EventHotKeyID(
            signature: snapCastHotKeySignature,
            id: action.rawValue
        )
        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &hotKeyRef
        )

        if status != noErr {
            return (conflict: true, status: status)
        }

        if isSystemSymbolicHotKeyActive(combo) {
            if let ref = hotKeyRef {
                UnregisterEventHotKey(ref)
            }
            return (conflict: true, status: OSStatus(eventHotKeyExistsErr))
        }

        if let ref = hotKeyRef {
            hotKeyRefs[action.rawValue] = ref
        }

        return (conflict: false, status: noErr)
    }

    private func isSystemSymbolicHotKeyActive(_ combo: HotKeyCombo) -> Bool {
        var cfArray: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&cfArray)
        guard status == noErr,
              let list = cfArray?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }

        let relevantCarbonMask = Int(cmdKey | shiftKey | optionKey | controlKey)
        let targetCode = Int(combo.keyCode)
        let targetMods = Int(combo.carbonModifiers) & relevantCarbonMask

        for entry in list {
            let enabled = (entry["kHISymbolicHotKeyEnabled"] as? Bool)
                ?? ((entry["kHISymbolicHotKeyEnabled"] as? NSNumber)?.boolValue ?? false)
            guard enabled else { continue }
            guard let code = entry["kHISymbolicHotKeyCode"] as? Int,
                  let rawMods = entry["kHISymbolicHotKeyModifiers"] as? Int else {
                continue
            }
            let mods = rawMods & relevantCarbonMask
            if code == targetCode && mods == targetMods {
                return true
            }
        }
        return false
    }

    fileprivate func handleHotKey(id: UInt32) {
        guard !isSuspended else { return }
        guard let action = GlobalHotKeyAction(rawValue: id) else { return }
        onHotKey?(action)
    }
}
