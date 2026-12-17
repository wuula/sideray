import AppKit
import Carbon.HIToolbox

/// A global hotkey like "ctrl+option+p". Parsed from config strings, registered via Carbon
/// `RegisterEventHotKey` (no Accessibility permission needed).
struct KeyCombo: Equatable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    /// Character for NSMenuItem.keyEquivalent display ("p", " ", …).
    let keyEquivalent: String
    let modifierFlags: NSEvent.ModifierFlags

    static func parse(_ raw: String) -> KeyCombo? {
        let parts = raw.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, !keyName.isEmpty else { return nil }
        var carbon: UInt32 = 0
        var flags: NSEvent.ModifierFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command", "⌘": carbon |= UInt32(cmdKey); flags.insert(.command)
            case "option", "opt", "alt", "⌥": carbon |= UInt32(optionKey); flags.insert(.option)
            case "ctrl", "control", "⌃": carbon |= UInt32(controlKey); flags.insert(.control)
            case "shift", "⇧": carbon |= UInt32(shiftKey); flags.insert(.shift)
            default: return nil
            }
        }
        guard let (code, equiv) = keyTable[keyName] else { return nil }
        return KeyCombo(keyCode: code, carbonModifiers: carbon, keyEquivalent: equiv, modifierFlags: flags)
    }

    /// Config string for a pressed key + modifiers ("ctrl+option+p"), or nil if the key has no name.
    static func string(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> String? {
        guard let name = reverseKeyTable[UInt32(keyCode)] else { return nil }
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("option") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        return (parts + [name]).joined(separator: "+")
    }

    /// Human form for the UI: "⌃⌥P", "⌥Space".
    static func display(_ raw: String) -> String {
        let parts = raw.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return raw }
        let sym: [String: String] = ["ctrl": "⌃", "control": "⌃", "option": "⌥", "opt": "⌥", "alt": "⌥",
                                     "shift": "⇧", "cmd": "⌘", "command": "⌘"]
        let keyName: [String: String] = ["space": "Space", "return": "↩", "enter": "↩", "tab": "⇥", "escape": "⎋",
                                         "esc": "⎋", "delete": "⌫", "left": "←", "right": "→", "up": "↑", "down": "↓"]
        let mods = ["ctrl", "control", "option", "opt", "alt", "shift", "cmd", "command"]
            .filter { parts.dropLast().contains($0) }.compactMap { sym[$0] }
        var seen = Set<String>()
        return mods.filter { seen.insert($0).inserted }.joined() + (keyName[key] ?? key.uppercased())
    }

    private static let reverseKeyTable: [UInt32: String] = {
        // Prefer canonical names when several map to one code ("return" over "enter", "escape" over "esc").
        let aliases: Set<String> = ["enter", "backspace", "esc"]
        var r: [UInt32: String] = [:]
        for (name, v) in keyTable where !aliases.contains(name) { r[v.0] = name }
        return r
    }()

    private static let keyTable: [String: (UInt32, String)] = {
        var t: [String: (UInt32, String)] = [:]
        let letters: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
            ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
            ("/", kVK_ANSI_Slash), (".", kVK_ANSI_Period), (",", kVK_ANSI_Comma), (";", kVK_ANSI_Semicolon),
            ("`", kVK_ANSI_Grave), ("-", kVK_ANSI_Minus), ("=", kVK_ANSI_Equal),
        ]
        for (k, v) in letters { t[k] = (UInt32(v), k) }
        t["space"] = (UInt32(kVK_Space), " ")
        t["return"] = (UInt32(kVK_Return), "\r")
        t["enter"] = t["return"]
        t["tab"] = (UInt32(kVK_Tab), "\t")
        t["escape"] = (UInt32(kVK_Escape), "\u{1b}")
        t["delete"] = (UInt32(kVK_Delete), "\u{8}")
        t["backspace"] = t["delete"]
        t["forwarddelete"] = (UInt32(kVK_ForwardDelete), "\u{7f}")
        t["left"] = (UInt32(kVK_LeftArrow), "\u{F702}")
        t["right"] = (UInt32(kVK_RightArrow), "\u{F703}")
        t["up"] = (UInt32(kVK_UpArrow), "\u{F700}")
        t["down"] = (UInt32(kVK_DownArrow), "\u{F701}")
        t["home"] = (UInt32(kVK_Home), "\u{F729}")
        t["end"] = (UInt32(kVK_End), "\u{F72B}")
        t["pageup"] = (UInt32(kVK_PageUp), "\u{F72C}")
        t["pagedown"] = (UInt32(kVK_PageDown), "\u{F72D}")
        t["["] = (UInt32(kVK_ANSI_LeftBracket), "[")
        t["]"] = (UInt32(kVK_ANSI_RightBracket), "]")
        t["'"] = (UInt32(kVK_ANSI_Quote), "'")
        t["\\"] = (UInt32(kVK_ANSI_Backslash), "\\")
        t["esc"] = t["escape"]
        let fkeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, code) in fkeys.enumerated() {
            let scalar = Unicode.Scalar(UInt32(NSF1FunctionKey + i))!
            t["f\(i + 1)"] = (UInt32(code), String(Character(scalar)))
        }
        return t
    }()
}

@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: @MainActor () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    private static let signature: OSType = 0x53526179 // 'SRay'

    @discardableResult
    func register(_ combo: KeyCombo, action: @escaping @MainActor () -> Void) -> Bool {
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Log.app.error("RegisterEventHotKey failed (\(status)) — combo may be taken by another app")
            return false
        }
        refs[id] = ref
        actions[id] = action
        return true
    }

    func unregisterAll() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        actions.removeAll()
    }

    fileprivate func fire(_ id: UInt32) { actions[id]?() }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard err == noErr else { return err }
            let id = hk.id
            // Carbon delivers application-target events on the main thread.
            MainActor.assumeIsolated { HotkeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
