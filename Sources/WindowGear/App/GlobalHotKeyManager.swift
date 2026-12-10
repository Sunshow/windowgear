import AppKit
import Carbon

/// Registers system-wide global hotkeys via Carbon RegisterEventHotKey (requires zero Input Monitoring TCC permissions).
final class GlobalHotKeyManager {
    enum Action: UInt32 {
        case captureFocusedWindow = 1  // Ctrl + Option + Cmd + G
        case releaseActiveWindow  = 2  // Ctrl + Option + Cmd + R
        case previousTab          = 3  // Ctrl + Option + Cmd + [
        case nextTab              = 4  // Ctrl + Option + Cmd + ]
    }

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private let onTrigger: @MainActor (Action) -> Void

    init(onTrigger: @escaping @MainActor (Action) -> Void) {
        self.onTrigger = onTrigger
        installEventHandler()
        registerDefaultHotKeys()
    }

    deinit {
        unregisterAll()
    }

    private func installEventHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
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
                guard status == noErr,
                      let action = Action(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.onTrigger(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func registerDefaultHotKeys() {
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        register(action: .captureFocusedWindow, keyCode: UInt32(kVK_ANSI_G), modifiers: modifiers)
        register(action: .releaseActiveWindow, keyCode: UInt32(kVK_ANSI_R), modifiers: modifiers)
        register(action: .previousTab, keyCode: UInt32(kVK_ANSI_LeftBracket), modifiers: modifiers)
        register(action: .nextTab, keyCode: UInt32(kVK_ANSI_RightBracket), modifiers: modifiers)
    }

    private func register(action: Action, keyCode: UInt32, modifiers: UInt32) {
        let signature = OSType(0x5747_484B) // 'WGHK'
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRefs.append(ref)
        }
    }

    private func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
