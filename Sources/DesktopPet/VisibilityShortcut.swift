import Carbon.HIToolbox
import Foundation

struct VisibilityShortcut: Equatable {
    let keyCode: UInt32
    let modifiers: UInt32

    static let standard = VisibilityShortcut(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(controlKey | optionKey))
    static let modifierChoices: [(symbol: String, mask: UInt32)] = [
        ("⌃", UInt32(controlKey)), ("⌥", UInt32(optionKey)), ("⇧", UInt32(shiftKey)), ("⌘", UInt32(cmdKey))
    ]
    static let keys: [(label: String, code: Int)] = [
        ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C),
        ("D", kVK_ANSI_D), ("E", kVK_ANSI_E), ("F", kVK_ANSI_F),
        ("G", kVK_ANSI_G), ("H", kVK_ANSI_H), ("I", kVK_ANSI_I),
        ("J", kVK_ANSI_J), ("K", kVK_ANSI_K), ("L", kVK_ANSI_L),
        ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O),
        ("P", kVK_ANSI_P), ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R),
        ("S", kVK_ANSI_S), ("T", kVK_ANSI_T), ("U", kVK_ANSI_U),
        ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X),
        ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z), ("0", kVK_ANSI_0),
        ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
        ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6),
        ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
        ("F1", kVK_F1), ("F2", kVK_F2), ("F3", kVK_F3),
        ("F4", kVK_F4), ("F5", kVK_F5), ("F6", kVK_F6),
        ("F7", kVK_F7), ("F8", kVK_F8), ("F9", kVK_F9),
        ("F10", kVK_F10), ("F11", kVK_F11), ("F12", kVK_F12)
    ]

    var isValid: Bool {
        let allowed = Self.modifierChoices.reduce(UInt32(0)) { $0 | $1.mask }
        return Self.keys.contains { $0.code == keyCode }
            && modifiers != 0 && modifiers & ~allowed == 0
            && !(keyCode == kVK_ANSI_C && modifiers == UInt32(controlKey | optionKey))
    }

    var title: String {
        let prefix = Self.modifierChoices.filter { modifiers & $0.mask != 0 }.map(\.symbol).joined()
        return prefix + (Self.keys.first { $0.code == keyCode }?.label ?? "?")
    }

    private static let preference = "petVisibilityShortcut"

    static func load(from defaults: UserDefaults = .standard) -> Self? {
        guard let value = defaults.dictionary(forKey: preference) else { return .standard }
        guard let code = value["keyCode"] as? UInt32, let mask = value["modifiers"] as? UInt32 else { return nil }
        let shortcut = Self(keyCode: code, modifiers: mask)
        return shortcut.isValid ? shortcut : nil
    }

    static func save(_ shortcut: Self?, to defaults: UserDefaults = .standard) {
        defaults.set(shortcut.map { ["keyCode": $0.keyCode, "modifiers": $0.modifiers] } ?? [:], forKey: preference)
    }
}
