import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    let code: Int
    let modifiers: Int
    let label: String
    static let initial = Shortcut(code: kVK_ANSI_X, modifiers: cmdKey | shiftKey, label: "X")
    static let markup = Shortcut(code: kVK_ANSI_C, modifiers: cmdKey | shiftKey, label: "C")
    func matches(_ other: Shortcut) -> Bool { code == other.code && modifiers == other.modifiers }

    static let mask = cmdKey | optionKey | controlKey | shiftKey
    static let functions = [kVK_F1,kVK_F2,kVK_F3,kVK_F4,kVK_F5,kVK_F6,kVK_F7,kVK_F8,kVK_F9,kVK_F10,
                            kVK_F11,kVK_F12,kVK_F13,kVK_F14,kVK_F15,kVK_F16,kVK_F17,kVK_F18,kVK_F19,kVK_F20]

    var valid: Bool {
        guard (0...126).contains(code), !(54...63).contains(code), code != kVK_Escape,
              modifiers & ~Self.mask == 0, !label.isEmpty else { return false }
        return Self.functions.contains(code) || modifiers & (cmdKey | optionKey | controlKey) != 0
    }

    var title: String {
        [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")]
            .compactMap { modifiers & $0.0 != 0 ? $0.1 : nil }.joined() + label
    }

    static func from(_ event: NSEvent) -> Self {
        var bits = 0
        for (flag, bit) in [(NSEvent.ModifierFlags.command,cmdKey), (.shift,shiftKey),
                            (.control,controlKey), (.option,optionKey)] where event.modifierFlags.contains(flag) {
            bits |= bit
        }
        let key = Int(event.keyCode)
        let names = [kVK_Space:"Пробел", kVK_Return:"↩", kVK_Tab:"⇥", kVK_Delete:"⌫",
                     kVK_LeftArrow:"←", kVK_RightArrow:"→", kVK_UpArrow:"↑", kVK_DownArrow:"↓"]
        let name = functions.firstIndex(of: key).map { "F\($0 + 1)" }
            ?? names[key] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        return Self(code: key, modifiers: bits, label: name)
    }

    func reserved(in entries: [[String: Any]]) -> Bool {
        entries.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? Bool) == true &&
            ($0[kHISymbolicHotKeyCode as String] as? Int) == code &&
            (($0[kHISymbolicHotKeyModifiers as String] as? Int) ?? 0) & Self.mask == modifiers
        }
    }

    // Keep the old binding live until the OS has accepted the replacement.
    func install<T>(reserved: Bool, current: inout T?, register: () -> T?, release: (T) -> Void) -> Bool {
        guard valid, !reserved, let next = register() else { return false }
        if let previous = current { release(previous) }
        current = next
        return true
    }
}

enum CaptureState {
    case idle, selecting, marking, recording(voice: Bool), finishing
}

struct Trigger {
    enum MarkupAction { case begin, copy, ignore }

    mutating func markupPress(in state: CaptureState) -> MarkupAction {
        // Consume the press even during selection. Holding it across mouse-up must not copy.
        guard press() else { return .ignore }
        switch state {
        case .idle: return .begin
        case .marking: return .copy
        case .selecting, .recording, .finishing: return .ignore
        }
    }

    enum Mode { case snapshot, silent, voice }
    private(set) var held = false
    mutating func press() -> Bool {
        guard !held else { return false }
        held = true
        return true
    }
    mutating func release() { held = false }
    func mode(secondPress: Bool) -> Mode {
        secondPress ? .silent : (held ? .voice : .snapshot)
    }
}
