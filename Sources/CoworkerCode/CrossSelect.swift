import SwiftUI
import AppKit

/// One selection across the whole transcript. Each run of paragraphs is its own text view, so a drag used to stop at
/// the edge of the block it started in. Here a drag that leaves its text view goes on: every text view it passes is
/// selected (the first from where the drag began, the last up to the pointer), and tool lines, messages, tables and
/// code in between are marked as selected too (their CopyMarker). ⌘C copies all of it, in order; a click elsewhere
/// or Esc ends it.
@MainActor
final class CrossSelect {
    static let shared = CrossSelect()
    private var monitor: Any?
    private weak var anchor: FittingTextView?
    private var anchorIndex = 0
    private weak var doc: NSView?
    private(set) var active = false
    private var touched: [Weak] = []

    final class Weak { weak var view: NSView?; init(_ v: NSView) { view = v } }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .keyDown]) { e in
            MainActor.assumeIsolated { CrossSelect.shared.handle(e) }
        }
    }

    private func handle(_ e: NSEvent) -> NSEvent? {
        switch e.type {
        case .leftMouseDown: down(e)
        case .leftMouseDragged: drag(e)
        case .keyDown:
            guard active, FocusOnClick.page(containing: e.window?.firstResponder) == nil else { return e }
            if e.modifierFlags.contains(.command), SideKeys.letter(e) == "c" { copy(); return nil }
            if e.keyCode == 53 { clear() }
        default: break
        }
        return e
    }

    private func down(_ e: NSEvent) {
        clear()
        anchor = nil
        guard e.clickCount == 1, let w = e.window, let content = w.contentView,
              let hit = content.hitTest(content.convert(e.locationInWindow, from: nil)) else { return }
        guard FocusOnClick.page(containing: hit) == nil else { return }
        var v: NSView? = hit
        while let x = v, !(x is FittingTextView) { v = x.superview }
        // Something drawn over the text took the hit: the text view under the pointer, if there is one.
        if v == nil {
            var found: FittingTextView?
            func walk(_ x: NSView) {
                if found != nil { return }
                if let t = x as? FittingTextView, !t.isHiddenOrHasHiddenAncestor, t.convert(t.bounds, to: nil).contains(e.locationInWindow) { found = t; return }
                x.subviews.forEach(walk)
            }
            walk(content)
            v = found
        }
        guard let tv = v as? FittingTextView, let sv = tv.enclosingScrollView, let d = sv.documentView else { return }
        anchor = tv
        anchorIndex = tv.characterIndexForInsertion(at: tv.convert(e.locationInWindow, from: nil))
        doc = d
    }

    /// Every text view and marker in the transcript, top to bottom.
    private func pieces(_ d: NSView) -> [(view: NSView, frame: NSRect)] {
        var out: [(NSView, NSRect)] = []
        func walk(_ v: NSView) {
            if v is FittingTextView || v is CopyMarkerView {
                if !v.isHiddenOrHasHiddenAncestor { out.append((v, v.convert(v.bounds, to: d))) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(d)
        // Top to bottom in the document's own direction (flipped or not), then left to right.
        let flipped = d.isFlipped
        return out.sorted { a, b in
            let ay = flipped ? a.1.minY : -a.1.maxY, by = flipped ? b.1.minY : -b.1.maxY
            return abs(ay - by) > 1 ? ay < by : a.1.minX < b.1.minX
        }
    }

    private func drag(_ e: NSEvent) {
        guard let tv = anchor, let d = doc, tv.window === e.window else { return }
        let p = d.convert(e.locationInWindow, from: nil)
        let list = pieces(d)
        guard let ai = list.firstIndex(where: { $0.view === tv }) else { return }
        // The piece under the pointer, or the nearest one in the drag's direction.
        let flipped = d.isFlipped
        func top(_ r: NSRect) -> CGFloat { flipped ? r.minY : -r.maxY }
        func bottom(_ r: NSRect) -> CGFloat { flipped ? r.maxY : -r.minY }
        let py = flipped ? p.y : -p.y
        var fi = list.firstIndex { top($0.frame) - 4 <= py && py <= bottom($0.frame) + 4 }
        if fi == nil { fi = py > bottom(list[ai].frame) ? list.lastIndex { top($0.frame) <= py } : list.firstIndex { bottom($0.frame) >= py } }
        guard let f = fi, f != ai else {
            if active { clearOthers(than: tv) }
            return
        }
        active = true
        let down = f > ai
        let range = down ? ai...f : f...ai
        var now: [NSView] = []
        for i in range {
            let v = list[i].view
            now.append(v)
            if let t = v as? FittingTextView {
                let len = t.textStorage?.length ?? 0
                if i == ai {
                    t.setSelectedRange(down ? NSRange(location: anchorIndex, length: max(0, len - anchorIndex)) : NSRange(location: 0, length: min(anchorIndex, len)))
                } else if i == f {
                    let k = min(len, t.characterIndexForInsertion(at: t.convert(e.locationInWindow, from: nil)))
                    t.setSelectedRange(down ? NSRange(location: 0, length: k) : NSRange(location: k, length: len - k))
                } else {
                    t.setSelectedRange(NSRange(location: 0, length: len))
                }
            } else if let m = v as? CopyMarkerView {
                m.selected = true
            }
        }
        for w in touched { if let v = w.view, !now.contains(where: { $0 === v }) { deselect(v) } }
        touched = now.map(Weak.init)
    }

    private func deselect(_ v: NSView) {
        if let t = v as? FittingTextView { t.setSelectedRange(NSRange(location: 0, length: 0)) }
        if let m = v as? CopyMarkerView { m.selected = false }
    }

    private func clearOthers(than keep: NSView) {
        for w in touched { if let v = w.view, v !== keep { deselect(v) } }
        touched = []
        active = false
    }

    func clear() {
        for w in touched { if let v = w.view { deselect(v) } }
        touched = []
        active = false
    }

    /// The render tests: a press at one point and a drag to another, as the mouse would do; returns what ⌘C would copy
    /// (without touching the clipboard). The selection stays up for a screenshot until `clear()`.
    func simulate(from a: NSPoint, to b: NSPoint, in w: NSWindow) -> String {
        func ev(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        if let d = ev(.leftMouseDown, a) { down(d) }
        if let m = ev(.leftMouseDragged, b) { drag(m) }
        return copiedText()
    }

    /// The selected text of every piece, in order, a blank line between pieces.
    func copy() {
        let text = copiedText()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func quote(from source: NSTextView) -> String? {
        guard active, touched.contains(where: { $0.view === source }) else { return nil }
        return copiedText(quoting: true)
    }

    func copiedText(quoting: Bool = false) -> String {
        guard let d = doc else { return "" }
        var parts: [String] = []
        for (v, _) in pieces(d) where touched.contains(where: { $0.view === v }) {
            if let t = v as? FittingTextView {
                if let part = quoting ? SelectionPopup.quotable(t) : SelectionPopup.selection(of: t) { parts.append(part) }
            } else if let m = v as? CopyMarkerView, m.selected, !m.text.isEmpty {
                parts.append(m.text)
            }
        }
        return parts.joined(separator: "\n\n")
    }
}

/// What a piece of the transcript that isn't a text view (a message bubble, a tool line, a table, code) gives to a
/// selection across the transcript: its text when copied, and a selection tint behind it while selected.
struct CopyMarker: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> CopyMarkerView { CopyMarkerView() }
    func updateNSView(_ v: CopyMarkerView, context: Context) { v.text = text }
}

final class CopyMarkerView: NSView {
    var text = ""
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        guard selected else { return }
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
