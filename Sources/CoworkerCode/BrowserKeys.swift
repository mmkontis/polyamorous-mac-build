import AppKit

/// The keys of the Mac's keyboard as a web page knows them: by where a key is (`code`, which games go by) and by its number.
/// A page that only got the finished letters heard no key at all, so games, shortcuts and editors in it stood still (2 Jan 2027).
enum BrowserKeys {
    struct Place: Equatable { var code: String, vk: Int, name: String? = nil, location = 0 }

    /// The keys held with this one, as Chrome counts them: Option 1, Control 2, Command 4, Shift 8.
    static func held(_ f: NSEvent.ModifierFlags) -> Int {
        (f.contains(.option) ? 1 : 0) | (f.contains(.control) ? 2 : 0) | (f.contains(.command) ? 4 : 0) | (f.contains(.shift) ? 8 : 0)
    }

    static func flag(_ keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch keyCode {
        case 56, 60: return .shift
        case 59, 62: return .control
        case 58, 61: return .option
        default: return nil
        }
    }

    static func place(_ keyCode: UInt16) -> Place? { places[keyCode] }

    private static let places: [UInt16: Place] = {
        var p: [UInt16: Place] = [
            36: .init(code: "Enter", vk: 13, name: "Enter"), 76: .init(code: "NumpadEnter", vk: 13, name: "Enter", location: 3),
            51: .init(code: "Backspace", vk: 8, name: "Backspace"), 48: .init(code: "Tab", vk: 9, name: "Tab"),
            53: .init(code: "Escape", vk: 27, name: "Escape"), 117: .init(code: "Delete", vk: 46, name: "Delete"),
            123: .init(code: "ArrowLeft", vk: 37, name: "ArrowLeft"), 124: .init(code: "ArrowRight", vk: 39, name: "ArrowRight"),
            125: .init(code: "ArrowDown", vk: 40, name: "ArrowDown"), 126: .init(code: "ArrowUp", vk: 38, name: "ArrowUp"),
            115: .init(code: "Home", vk: 36, name: "Home"), 119: .init(code: "End", vk: 35, name: "End"),
            116: .init(code: "PageUp", vk: 33, name: "PageUp"), 121: .init(code: "PageDown", vk: 34, name: "PageDown"),
            56: .init(code: "ShiftLeft", vk: 16, name: "Shift", location: 1), 60: .init(code: "ShiftRight", vk: 16, name: "Shift", location: 2),
            59: .init(code: "ControlLeft", vk: 17, name: "Control", location: 1), 62: .init(code: "ControlRight", vk: 17, name: "Control", location: 2),
            58: .init(code: "AltLeft", vk: 18, name: "Alt", location: 1), 61: .init(code: "AltRight", vk: 18, name: "Alt", location: 2),
            49: .init(code: "Space", vk: 32), 24: .init(code: "Equal", vk: 187), 27: .init(code: "Minus", vk: 189),
            30: .init(code: "BracketRight", vk: 221), 33: .init(code: "BracketLeft", vk: 219), 39: .init(code: "Quote", vk: 222),
            41: .init(code: "Semicolon", vk: 186), 42: .init(code: "Backslash", vk: 220), 43: .init(code: "Comma", vk: 188),
            44: .init(code: "Slash", vk: 191), 47: .init(code: "Period", vk: 190), 50: .init(code: "Backquote", vk: 192),
            10: .init(code: "IntlBackslash", vk: 226),
            65: .init(code: "NumpadDecimal", vk: 110, location: 3), 67: .init(code: "NumpadMultiply", vk: 106, location: 3),
            69: .init(code: "NumpadAdd", vk: 107, location: 3), 75: .init(code: "NumpadDivide", vk: 111, location: 3),
            78: .init(code: "NumpadSubtract", vk: 109, location: 3), 81: .init(code: "NumpadEqual", vk: 187, location: 3),
        ]
        let letters: [(UInt16, String)] = [(0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"),
                                           (45, "N"), (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"), (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z")]
        for (k, l) in letters { p[k] = .init(code: "Key" + l, vk: Int(l.unicodeScalars.first!.value)) }
        for (n, k) in ([29, 18, 19, 20, 21, 23, 22, 26, 28, 25] as [UInt16]).enumerated() { p[k] = .init(code: "Digit\(n)", vk: 48 + n) }
        for (n, k) in ([82, 83, 84, 85, 86, 87, 88, 89, 91, 92] as [UInt16]).enumerated() { p[k] = .init(code: "Numpad\(n)", vk: 96 + n, location: 3) }
        for (n, k) in ([122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111] as [UInt16]).enumerated() { p[k] = .init(code: "F\(n + 1)", vk: 112 + n, name: "F\(n + 1)") }
        return p
    }()
}
