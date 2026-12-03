import UIKit

/// X11 keysyms for what an iPad's keyboards send (Nightdrive #4363), as VNC's key events carry them: the computer's
/// wayvnc finds each in its keymap. A hardware key that isn't a character (arrows, Escape, F-keys, the modifiers) by its
/// HID usage; a character by its Unicode (Latin-1 as itself, the rest as 0x01000000 + its code point, X11's rule).
enum DesktopKeys {
    static let backspace: UInt32 = 0xff08
    static let tab: UInt32 = 0xff09
    static let `return`: UInt32 = 0xff0d
    static let escape: UInt32 = 0xff1b
    static let left: UInt32 = 0xff51
    static let up: UInt32 = 0xff52
    static let right: UInt32 = 0xff53
    static let down: UInt32 = 0xff54
    static let shift: UInt32 = 0xffe1
    static let control: UInt32 = 0xffe3
    static let alt: UInt32 = 0xffe9
    static let `super`: UInt32 = 0xffeb       // ⌘: Hyprland's main modifier

    /// Keys that aren't characters, by HID usage
    static let special: [UIKeyboardHIDUsage: UInt32] = {
        var map: [UIKeyboardHIDUsage: UInt32] = [
            .keyboardReturnOrEnter: `return`, .keypadEnter: 0xff8d, .keyboardEscape: escape,
            .keyboardDeleteOrBackspace: backspace, .keyboardTab: tab, .keyboardDeleteForward: 0xffff,
            .keyboardLeftArrow: left, .keyboardUpArrow: up, .keyboardRightArrow: right, .keyboardDownArrow: down,
            .keyboardHome: 0xff50, .keyboardEnd: 0xff57, .keyboardPageUp: 0xff55, .keyboardPageDown: 0xff56,
            .keyboardInsert: 0xff63, .keyboardCapsLock: 0xffe5,
            .keyboardLeftShift: shift, .keyboardRightShift: 0xffe2,
            .keyboardLeftControl: control, .keyboardRightControl: 0xffe4,
            .keyboardLeftAlt: alt, .keyboardRightAlt: 0xfe03,        // right ⌥: AltGr, for the layout's third level
            .keyboardLeftGUI: `super`, .keyboardRightGUI: 0xffec,
            .keyboardPrintScreen: 0xff61,
        ]
        let fkeys: [UIKeyboardHIDUsage] = [.keyboardF1, .keyboardF2, .keyboardF3, .keyboardF4, .keyboardF5, .keyboardF6,
                                           .keyboardF7, .keyboardF8, .keyboardF9, .keyboardF10, .keyboardF11, .keyboardF12]
        for (i, f) in fkeys.enumerated() { map[f] = 0xffbe + UInt32(i) }
        return map
    }()

    /// A character's keysym; a newline is Return
    static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 0x0a, 0x0d: return `return`
        case 0x09: return tab
        case 0x08, 0x7f: return backspace
        case 0x1b: return escape
        case 0x20...0x7e, 0xa0...0xff: return scalar.value
        case 0x100...: return 0x0100_0000 + scalar.value
        default: return nil
        }
    }

    /// A hardware key press's keysym. With ⌃, ⌥ or ⌘ held the key's own character (⌃C is c with Control, which the
    /// computer holds down too); with ⇧ alone, the shifted one, which the computer's keymap finds on its level.
    static func keysym(for key: UIKey) -> UInt32? {
        if let k = special[key.keyCode] { return k }
        let chord = !key.modifierFlags.intersection([.control, .alternate, .command]).isEmpty
        let text = chord ? key.charactersIgnoringModifiers.lowercased() : key.characters
        guard text.unicodeScalars.count == 1, let s = text.unicodeScalars.first else { return nil }
        return keysym(for: s)
    }
}
