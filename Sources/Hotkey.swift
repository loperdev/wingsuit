import AppKit
import Carbon.HIToolbox

// A system-wide shortcut (Carbon RegisterEventHotKey: no Accessibility permission needed) that
// reports both press and release, so it can be held to talk or tapped.
final class Hotkey {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    private var ref: EventHotKeyRef?
    private static var all: [UInt32: Hotkey] = [:]
    private static var installed = false

    // ⌃⌥Space by default: ⌥Space is ChatGPT's, ⌘Space Spotlight's, ⌃Space the input switcher's.
    // Each registered shortcut has its own id, so several can coexist (talk, point at something…).
    func register(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(controlKey | optionKey), id: UInt32 = 1) -> Bool {
        Hotkey.all[id] = self
        if !Hotkey.installed {
            Hotkey.installed = true
            var types = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                let kind = GetEventKind(event)
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                DispatchQueue.main.async {
                    guard let h = Hotkey.all[id] else { return }
                    if kind == UInt32(kEventHotKeyPressed) { h.onPress() } else { h.onRelease() }
                }
                return noErr
            }, 2, &types, nil, nil)
        }
        let hid = EventHotKeyID(signature: OSType(0x414C5645), id: id) // 'ALVE'
        return RegisterEventHotKey(keyCode, modifiers, hid, GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
