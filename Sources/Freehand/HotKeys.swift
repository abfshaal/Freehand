import Carbon.HIToolbox
import Foundation

/// Global hotkeys with press and release. Needs no extra permission.
@MainActor final class HotKeys {
    static let shared = HotKeys()
    private var handlers: [UInt32: (Bool) -> Void] = [:], installed = false

    /// Control + Option + the key. Returns false if another app already owns it.
    @discardableResult func add(_ key: Int, _ handler: @escaping (_ down: Bool) -> Void) -> Bool {
        if !installed {
            installed = true
            var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                         EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
                var id = EventHotKeyID()
                GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let down = GetEventKind(e) == UInt32(kEventHotKeyPressed), key = id.id
                MainActor.assumeIsolated { HotKeys.shared.handlers[key]?(down) }
                return noErr
            }, 2, &types, nil, nil)
        }
        var ref: EventHotKeyRef?; let id = UInt32(handlers.count + 1)
        handlers[id] = handler
        return RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x46524844, id: id), GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
