import AppKit
import SwiftUI

/// ← and → page through several pictures, with no click on them first. The pictures heard the keys only while they had the keyboard,
/// and they never kept it: every click in the window gives it to the text box (FocusOnClick.swift), also the one that opened them
/// (30 Dec 2026). Whose the keys are now: the pictures' you clicked or opened last, until you type or click elsewhere. Else theirs
/// that stand in the side panel or over the page, unless the cursor is among words, or in a page, a film or the terminal.
@MainActor
enum PictureKeys {
    /// Lies behind a set of pictures, as large as it is, and turns it.
    final class Mark: NSView {
        var go: (Int) -> Void = { _ in }
        /// In the side panel or over the page, not in a reply.
        var viewer = false
        var several = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        /// The part of it that is in sight, in the window.
        var seen: NSRect { let r = visibleRect; return r.isEmpty ? .zero : convert(r, to: nil) }
    }

    private static let marks = NSHashTable<Mark>.weakObjects()
    /// The set clicked last, or that one was opened, with nothing typed or clicked since.
    private static weak var clicked: Mark?
    private static var opened = false
    private static var turned = 0.0
    private static var monitor: Any?

    static func add(_ m: Mark) { marks.add(m) }

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { e in
            MainActor.assumeIsolated { handle(e) ? nil : e }
        }
    }

    /// You opened a file in the side panel or over the page: with several pictures the keys are theirs, also over a message begun.
    static func shows(_ ref: ArtifactRef) { (clicked, opened) = (nil, ref.widget == .carousel) }

    /// -1 for ←, 1 for →, with nothing else held.
    nonisolated static func step(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> Int? {
        guard flags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        return keyCode == 123 ? -1 : keyCode == 124 ? 1 : nil
    }

    /// True: the key turned a picture and is used up.
    static func handle(_ e: NSEvent) -> Bool {
        guard let w = e.window else { return false }
        if e.type == .leftMouseDown {
            let here = there(w).filter { $0.seen.contains(e.locationInWindow) }
            (clicked, opened) = (here.first { $0.viewer } ?? here.first, false)
            return false
        }
        guard let step = step(e.keyCode, e.modifierFlags) else {
            if !e.modifierFlags.contains(.command) { (clicked, opened) = (nil, false) }
            return false
        }
        guard let m = target(w) else { return false }
        // Held down it goes on at a pace you can follow.
        if !e.isARepeat || e.timestamp - turned > 0.12 { turned = e.timestamp; m.go(step) }
        return true
    }

    private static func there(_ w: NSWindow) -> [Mark] { marks.allObjects.filter { $0.several && $0.window === w && !$0.isHiddenOrHasHiddenAncestor && !$0.seen.isEmpty } }

    private static func target(_ w: NSWindow) -> Mark? {
        let app = AppModel.shared
        guard w.attachedSheet == nil, NSApp.modalWindow == nil, !ShiftKey.isOpen, !app.showSearch, !app.quitConfirm, !BugReporter.shared.isOpen, !ScreenMiddle.shared.covers(w),
              (w.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        let all = there(w)
        if let c = clicked, all.contains(where: { $0 === c }) { return c }
        guard CloseKey.isMain(w), let v = viewer(all) else { return nil }
        return opened || !holds(w.firstResponder, beside: v.seen) ? v : nil
    }

    /// Over the page before the side panel, which stands at its right.
    private static func viewer(_ all: [Mark]) -> Mark? {
        let app = AppModel.shared, v = all.filter(\.viewer).sorted { $0.seen.minX < $1.seen.minX }
        if let f = app.fullArtifact { return f.widget == .carousel ? v.first : nil }
        return app.showDock && app.dockTab == .artifact ? v.last : nil
    }

    /// What has the keyboard needs ← and → itself: words, a web page, a film, the terminal. An empty box doesn't, nor what lies under
    /// the pictures.
    static func holds(_ r: NSResponder?, beside pictures: NSRect) -> Bool {
        guard let v = r as? NSView else { return false }
        let at = v.convert(v.visibleRect, to: nil)
        if pictures.contains(NSPoint(x: at.midX, y: at.midY)) { return false }
        if let t = v as? NSTextView { return t.isEditable && !t.string.isEmpty }
        return v is BrowserCanvas.CanvasView || v is NSControl && !(v is NSTableView) || FocusOnClick.skips(v)
    }

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        check("picture keys: the two arrows alone, not with another key held",
              step(123, arrow) == -1 && step(124, arrow) == 1 && step(125, arrow) == nil && step(124, arrow.union(.shift)) == nil && step(123, arrow.union(.command)) == nil, "")
        let box = NSTextView(frame: NSRect(x: 0, y: 0, width: 80, height: 20)), away = NSRect(x: 500, y: 0, width: 300, height: 300)
        let empty = holds(box, beside: away)
        box.string = "A message begun"
        let words = holds(box, beside: away), under = holds(box, beside: NSRect(x: -10, y: -10, width: 300, height: 300))
        box.isEditable = false
        check("picture keys: words you write keep them, an empty box, an answer and what the pictures cover don't", !empty && words && !under && !holds(box, beside: away) && !holds(nil, beside: away), "\(empty) \(words) \(under)")
    }
}

private struct PictureKeysMark: NSViewRepresentable {
    let viewer: Bool, several: Bool
    let go: (Int) -> Void

    func makeNSView(context: Context) -> PictureKeys.Mark { let v = PictureKeys.Mark(); set(v); PictureKeys.add(v); return v }
    func updateNSView(_ v: PictureKeys.Mark, context: Context) { set(v) }
    private func set(_ v: PictureKeys.Mark) { (v.viewer, v.several, v.go) = (viewer, several, go) }
}

extension View {
    /// ← and → turn these pictures (PictureKeys).
    func pictureKeys(viewer: Bool, several: Bool, _ go: @escaping (Int) -> Void) -> some View { background(PictureKeysMark(viewer: viewer, several: several, go: go)) }
}
