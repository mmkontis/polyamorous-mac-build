import AppKit
import SwiftUI

/// The keys that hide and show the two sides of the window. Left (the list): ⌃B, and ⌃⌘S too. Right (the side panel): ⌃⇧B, and
/// ⌥⌘I too. The menu shows the first of each. They are caught before the menu, so that they work on a Greek keyboard, and so that ⌃B
/// stays with the terminal while the keyboard is in it: tmux and the agents' own CLIs use it.
@MainActor
enum SideKeys {
    enum Side { case left, right }
    private static var monitor: Any?

    nonisolated static func side(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, characters: String?) -> Side? {
        let mods = flags.intersection([.control, .command, .option, .shift])
        switch letter(keyCode, characters) {
        case "b": return mods == .control ? .left : mods == [.control, .shift] ? .right : nil
        case "s": return mods == [.control, .command] ? .left : nil
        case "i": return mods == [.option, .command] ? .right : nil
        default: return nil
        }
    }

    /// The Latin letter typed; with a Greek or another alphabet the one printed on that key.
    nonisolated private static func letter(_ keyCode: UInt16, _ characters: String?) -> String? { latin(characters) ?? printed[keyCode] }

    /// The Latin letter a key means with Command held, on any keyboard. Without Command the Greek one has "ψ" on C and ";" on Q, so
    /// ⌘C over several messages and ⌘Q were taken for other keys (26 Dec 2026); `characters` is what the menu goes by.
    nonisolated static func letter(_ e: NSEvent) -> String? { latin(e.characters) ?? latin(e.charactersIgnoringModifiers) ?? printed[e.keyCode] }

    nonisolated private static let printed: [UInt16: String] = [11: "b", 1: "s", 34: "i", 8: "c", 9: "v", 12: "q", 0: "a"]
    nonisolated private static func latin(_ characters: String?) -> String? {
        let c = characters?.lowercased() ?? ""
        guard c.count == 1, let u = c.unicodeScalars.first, u.isASCII, u.properties.isAlphabetic else { return nil }
        return c
    }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let side = side(e.modifierFlags, keyCode: e.keyCode, characters: e.charactersIgnoringModifiers) else { return e }
            return MainActor.assumeIsolated {
                if let t = e.window?.firstResponder as? CoworkerTerminalView, e.modifierFlags.intersection([.control, .command, .option, .shift]) == .control {
                    // Handed over here: passed on, the menu would take it.
                    t.keyDown(with: e)
                } else if !e.isARepeat { toggle(side) }
                return nil
            }
        }
    }

    static func toggle(_ side: Side) {
        let m = AppModel.shared
        withAnimation(.snappy(duration: 0.2)) { if side == .left { m.showSidebar.toggle() } else { m.toggleDock() } }
        guard side == .right, !m.showDock, let s = m.selectedSession else { return }
        // The keyboard was in the panel that went: back to the chat with it.
        let w = NSApp.keyWindow
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if let w, !m.showDock, w.firstResponder === w { ComposerBus.shared.focus(s.id) }
        }
    }
}
