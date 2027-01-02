import AppKit
import SwiftUI

// ⇧ twice opens the panel with the thinking level of the message box that has the keyboard, and ⇧ twice shuts it again (31 Dec 2026),
// with the level it had all along. One ⇧ in the open panel is the next level, once no second one has come, after the last one the first again (Minas, 27 Dec 2026). Persistent
// stays as it is on the way (Persistent.next). Return or Esc shuts the panel too; so does typing, and the letter lands in the box.
// The arrows work in it too (28 Dec 2026): ← and → a level down or up, as far as it goes, ↑ and ↓ the model above or below in the
// list. A model is only marked on the way, since one of another CLI takes the chat there: it counts once the panel shuts, not with Esc.

/// Tells a tap of ⇧ (down and up again, quickly and with nothing else) from a ⇧ held for a capital, a selection or a shortcut.
struct ShiftTaps {
    enum Tap { case one, two }
    /// The longest a tap is held, and the longest rest between the two of a double one.
    static let hold = 0.35, gap = 0.4
    private var held: NSEvent.ModifierFlags = []
    private var down: TimeInterval?, up: TimeInterval?
    /// A ⇧ is down that may still be a tap.
    var isDown: Bool { down != nil }

    /// The keys held now changed. Answers when a tap has just ended.
    mutating func flags(_ f: NSEvent.ModifierFlags, at t: TimeInterval) -> Tap? {
        let now = f.intersection([.shift, .control, .option, .command, .function]), was = held
        held = now
        if was.isEmpty, now == .shift { down = t; return nil }
        // Another key with it, or the other ⇧ too: no tap.
        guard now.isEmpty, was == .shift, let d = down, t - d <= Self.hold else { spoil(); return nil }
        down = nil
        if let u = up, d - u <= Self.gap { up = nil; return .two }
        up = t
        return .one
    }

    /// A key or a click came in between.
    mutating func spoil() { (down, up) = (nil, nil) }
}

@MainActor
enum ShiftKey {
    enum Arrow: UInt16 {
        case left = 123, right = 124, down = 125, up = 126
        /// A level or a model on, or back.
        var by: Int { self == .right || self == .down ? 1 : -1 }
        var level: Bool { self == .left || self == .right }
    }

    private static var monitor: Any?
    private static var taps = ShiftTaps()
    /// The words under the boxes that open such a panel.
    private static let spots = NSHashTable<ShiftSpot>.weakObjects()
    /// The panel ⇧ opened: only that one goes away when you type. One you opened with the mouse stays, as ever.
    private static weak var mine: ShiftSpot?
    /// One ⇧ in the open panel waits this long for a second one before the level moves: two of them shut it, and on the way the level
    /// went on and back again, for all to see (31 Dec 2026). Two taps are rarely further apart than half of this.
    static let wait = 0.3
    /// The level that waits, and its clock.
    private static var step: (() -> Void)?, clock: DispatchWorkItem?
    /// Takes the last ⇧'s level back: for two slow ones, further apart than `wait` and still a double one.
    private static var back: (() -> Void)?

    private static func later(_ s: ShiftSpot) {
        step = { [weak s] in if let s, s.isOpen() { back = s.next() } }
        let c = DispatchWorkItem { MainActor.assumeIsolated { goOn() } }
        clock = c
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: c)
    }
    /// The level that waits moves now: nothing came, or something other than a second ⇧ did.
    private static func goOn() { let s = step; forget(); s?() }
    private static func forget() { clock?.cancel(); (step, clock) = (nil, nil) }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { e in
            MainActor.assumeIsolated { take(e) }
        }
    }

    fileprivate static func add(_ s: ShiftSpot) { spots.add(s) }
    fileprivate static func remove(_ s: ShiftSpot) { spots.remove(s) }

    private static func take(_ e: NSEvent) -> NSEvent? {
        switch e.type {
        case .flagsChanged:
            guard let tap = taps.flags(e.modifierFlags, at: e.timestamp) else {
                // A second ⇧ is down: what it was shows when it comes up. Any other key held ends the wait.
                if taps.isDown { clock?.cancel() } else { goOn() }
                return e
            }
            if tap == .one { goOn() }
            let undo = back
            back = nil
            if let s = open {
                if tap == .one { later(s) } else { forget(); undo?(); mine = nil; s.show(false) }
            } else if tap == .two, let s = spot(in: e.window ?? NSApp.keyWindow) { mine = s; s.show(true) }
            return e
        case .keyDown:
            taps.spoil()
            goOn()      // ⇧ and Return at once: the level it moved to is the one that is taken
            if let s = open, let w = s.window, e.window === w || e.window?.parent === w {
                if let a = Arrow(rawValue: e.keyCode), e.modifierFlags.isDisjoint(with: [.command, .control, .option]) { s.move(a); return nil }
                if e.keyCode == 53 { s.leave() }
            }
            return typed(e)
        case .scrollWheel:
            // The page may still be rolling from before; with ⇧ held it goes sideways, and that ⇧ is no tap.
            if e.modifierFlags.contains(.shift) { taps.spoil(); goOn() }
            return e
        default:
            taps.spoil()
            goOn()
            return e
        }
    }

    /// Such a panel is there: ← → ↑ ↓ are its own (PictureKeys).
    static var isOpen: Bool { open != nil }
    private static var open: ShiftSpot? { spots.allObjects.first { $0.window != nil && $0.isOpen() } }

    /// A key while the panel ⇧ opened is there.
    private static func typed(_ e: NSEvent) -> NSEvent? {
        guard let s = mine, let w = s.window, s.isOpen() else { mine = nil; return e }
        // A shortcut does what it always does. Tab goes through the panel: from there on it is one like any other.
        guard e.modifierFlags.isDisjoint(with: [.command, .control]) else { return e }
        mine = nil
        if e.keyCode == 48 { return e }
        s.show(false)
        // Return takes the level and Esc leaves it: neither sends the message nor stops the turn.
        if [36, 76, 53].contains(e.keyCode) { return nil }
        guard e.window !== w else { return e }
        // The panel had the keyboard: the letter goes to the box behind it.
        w.makeKey()
        guard let same = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: e.modifierFlags, timestamp: e.timestamp, windowNumber: w.windowNumber, context: nil,
                                          characters: e.characters ?? "", charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "", isARepeat: e.isARepeat, keyCode: e.keyCode) else { return e }
        w.sendEvent(same)
        return nil
    }

    /// The word nearest to what has the keyboard: a side chat's under its box, else the page's.
    static func spot(in w: NSWindow?) -> ShiftSpot? {
        // In a web page ⇧ is the page's: a game runs with it.
        guard let w, FocusOnClick.page(containing: w.firstResponder) == nil, w.attachedSheet == nil, NSApp.modalWindow == nil, AppModel.shared.fullArtifact == nil || !CloseKey.isMain(w) else { return nil }
        let here = spots.allObjects.filter { $0.window === w && !$0.isHiddenOrHasHiddenAncestor }
        guard let r = w.firstResponder as? NSView, r.window === w else { return here.first { $0.page } ?? here.first }
        let at = r.convert(r.visibleRect, to: nil)
        func far(_ s: ShiftSpot) -> CGFloat { away(s.convert(s.bounds, to: nil), at) }
        return here.min { (far($0), $0.page ? 0 : 1) < (far($1), $1.page ? 0 : 1) }
    }

    /// The gap between two rectangles, 0 where they touch.
    nonisolated static func away(_ a: NSRect, _ b: NSRect) -> CGFloat {
        hypot(max(0, a.minX - b.maxX, b.minX - a.maxX), max(0, a.minY - b.maxY, b.minY - a.maxY))
    }
}

/// Where such a word stands in its window, and what ⇧ does there.
final class ShiftSpot: NSView {
    /// Under the page's own box, not in the side panel.
    var page = false
    var isOpen: () -> Bool = { false }
    var show: (Bool) -> Void = { _ in }
    /// A level on. What it answers takes that back.
    var next: () -> () -> Void = { {} }
    var move: (ShiftKey.Arrow) -> Void = { _ in }
    /// Esc: before the panel goes.
    var leave: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated { if window == nil { ShiftKey.remove(self) } else { ShiftKey.add(self) } }
    }
}

private struct ShiftSpotView: NSViewRepresentable {
    let page: Bool
    @Binding var open: Bool
    let next: () -> () -> Void
    let move: (ShiftKey.Arrow) -> Void
    let leave: () -> Void

    func makeNSView(context: Context) -> ShiftSpot { let v = ShiftSpot(); set(v); return v }
    func updateNSView(_ v: ShiftSpot, context: Context) { set(v) }
    private func set(_ v: ShiftSpot) {
        v.page = page
        v.isOpen = { open }
        v.show = { open = $0 }
        v.next = next
        v.move = move
        v.leave = leave
    }
}

extension View {
    /// ⇧ twice opens this word's panel and shuts it again, one ⇧ in it does `next`, an arrow `move`, and Esc `leave` first.
    func shiftOpens(_ open: Binding<Bool>, page: Bool = true, next: @escaping () -> () -> Void, move: @escaping (ShiftKey.Arrow) -> Void, leave: @escaping () -> Void = {}) -> some View {
        background(ShiftSpotView(page: page, open: open, next: next, move: move, leave: leave).accessibilityHidden(true))
    }
}
