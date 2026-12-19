import Carbon
import Foundation

public enum GlobalHotKeyAction: UInt32, Sendable {
    case screenshot = 1 // ⌘⇧A
    case record = 2     // ⌥⇧R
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
    private var onHotKey: ((GlobalHotKeyAction) -> Void)?

    public init() {}

    public func registerDefaultHotKeys(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) {
        unregisterAll()
        self.onHotKey = handler

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            snapCastHotKeyCallback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        guard installStatus == noErr else { return }

        // ⌘⇧A -> Screenshot (Carbon global hotkey, requires zero Accessibility permission)
        registerHotKey(
            action: .screenshot,
            keyCode: UInt32(kVK_ANSI_A),
            modifiers: UInt32(cmdKey | shiftKey)
        )

        // ⌥⇧R -> Screen Recording
        registerHotKey(
            action: .record,
            keyCode: UInt32(kVK_ANSI_R),
            modifiers: UInt32(optionKey | shiftKey)
        )
    }

    public func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()

        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    private func registerHotKey(
        action: GlobalHotKeyAction,
        keyCode: UInt32,
        modifiers: UInt32
    ) {
        let hotKeyID = EventHotKeyID(
            signature: snapCastHotKeySignature,
            id: action.rawValue
        )
        var hotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let ref = hotKeyRef {
            hotKeyRefs[action.rawValue] = ref
        }
    }

    fileprivate func handleHotKey(id: UInt32) {
        guard let action = GlobalHotKeyAction(rawValue: id) else { return }
        onHotKey?(action)
    }
}
