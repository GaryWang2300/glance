import AppKit
import Carbon.HIToolbox

enum Keys {
    static let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    static let names: [Int: String] = [
        49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 53: "Esc",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
        123: "←", 124: "→", 125: "↓", 126: "↑", 0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I",
        38: "J", 40: "K", 37: "L", 46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V",
        13: "W", 7: "X", 16: "Y", 6: "Z", 29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8",
        25: "9", 50: "`", 27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/",
    ]
    static let functionKeys: Set<Int> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80]

    static func title(_ s: Shortcut) -> String {
        let f = NSEvent.ModifierFlags(rawValue: s.modifiers)
        return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
            + (names[s.keyCode] ?? "Key \(s.keyCode)")
    }
    static func carbon(_ raw: UInt) -> UInt32 {
        let f = NSEvent.ModifierFlags(rawValue: raw)
        return UInt32((f.contains(.command) ? cmdKey : 0) | (f.contains(.option) ? optionKey : 0) | (f.contains(.control) ? controlKey : 0) | (f.contains(.shift) ? shiftKey : 0))
    }
    /// Plain letters would make normal typing impossible.
    static func usable(_ key: Int, _ flags: UInt) -> Bool {
        functionKeys.contains(key) || !NSEvent.ModifierFlags(rawValue: flags).intersection([.command, .option, .control]).isEmpty
    }
}

/// System-wide shortcuts. This kind only hears its own keys and needs no Accessibility permission.
@MainActor final class Hotkeys: ObservableObject {
    @Published private(set) var taken: Set<UInt32> = []
    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: (Bool) -> Void] = [:]
    private var current: [(UInt32, Shortcut, (Bool) -> Void)] = []
    private var installed = false

    /// Each action gets true when the keys go down and false when they come up.
    func set(_ list: [(UInt32, Shortcut, (Bool) -> Void)]) { current = list; register() }
    func pause(_ on: Bool) { on ? clear() : register() }

    private func clear() { refs.forEach { UnregisterEventHotKey($0) }; refs = []; actions = [:] }

    private func register() {
        clear()
        if !installed {
            installed = true
            var types = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
            InstallEventHandler(GetApplicationEventTarget(), { _, event, me in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let keys = Unmanaged<Hotkeys>.fromOpaque(me!).takeUnretainedValue(), n = id.id, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                DispatchQueue.main.async { MainActor.assumeIsolated { keys.actions[n]?(down) } }
                return noErr
            }, 2, &types, Unmanaged.passUnretained(self).toOpaque(), nil)
        }
        var bad: Set<UInt32> = []
        for (id, s, run) in current where s.enabled {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(s.keyCode), Keys.carbon(s.modifiers), EventHotKeyID(signature: 0x474C4E43, id: id), GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref); actions[id] = run } else { bad.insert(id) }
        }
        if taken != bad { taken = bad }
    }
}
