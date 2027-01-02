import AppKit
import WebKit

/// A plain click anywhere in the window (the page's background, a message's text, a tool line) puts the cursor in
/// the text box of the chat it landed in, silently. Not when the click selected text (a drag, a double click, a selection left
/// behind), landed in another text field, opened a menu or a sheet, or hit a web page, a player or the terminal.
@MainActor
enum FocusOnClick {
    private static var monitor: Any?
    private static var downAt: NSPoint = .zero
    private static var downInPage = false
    /// The box of the side chat on screen, and through it where that chat is.
    static weak var side: ImageTray?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown]) { e in
            MainActor.assumeIsolated {
                if e.type == .keyDown {
                    // The app menu can take a shortcut before SwiftUI asks the embedded view.
                    if e.modifierFlags.contains(.command), let view = page(containing: e.window?.firstResponder),
                       BrowserEditing.shortcut(e, in: view) { return nil }
                    // Esc is the page's while it has the keyboard (a game's menu, a dialog): the chat behind it would stop its work.
                    if e.keyCode == 53, e.modifierFlags.isDisjoint(with: [.command, .option, .control]), !covered,
                       let canvas = page(containing: e.window?.firstResponder) as? BrowserCanvas.CanvasView {
                        canvas.keyDown(with: e)
                        return nil
                    }
                } else {
                    handle(e)
                }
                return e
            }
        }
    }

    /// Something lies over the page that Esc puts away first.
    private static var covered: Bool {
        let m = AppModel.shared
        return m.fullArtifact != nil || m.showSearch || m.quitConfirm || BugReporter.shared.isOpen
    }

    private static func handle(_ e: NSEvent) {
        if e.type == .leftMouseDown {
            downAt = e.locationInWindow
            BoxCursor.stop()
            // Clicking can change the page or replace the view before the button comes up.
            downInPage = page(containing: hit(e)) != nil
            return
        }
        guard !downInPage else { return }
        guard e.clickCount == 1, let w = e.window, !(w is NSPanel), w.attachedSheet == nil,
              hypot(e.locationInWindow.x - downAt.x, e.locationInWindow.y - downAt.y) < 4 else { return }
        let at = e.locationInWindow
        if let v = hit(e), skips(v) { return }
        // After the click has done its own work (a button, a field taking focus, a menu opening).
        DispatchQueue.main.async {
            guard NSApp.keyWindow === w, NSApp.modalWindow == nil, w.attachedSheet == nil else { return }
            if TerminalStore.shared.takes(w, at) { return }
            if let v = page(containing: w.firstResponder), v.visibleRect.contains(v.convert(at, from: nil)) { return }
            if let tv = w.firstResponder as? NSTextView {
                if tv.isEditable { return }                       // the composer already, or another field
                if tv.selectedRange().length > 0 { return }        // text was selected
            }
            guard let id = target(w, at) else { return }
            ComposerBus.shared.focus(id)
        }
    }

    private static func hit(_ e: NSEvent) -> NSView? {
        guard let content = e.window?.contentView else { return nil }
        // hitTest expects the point in the superview's coordinates.
        return content.hitTest(content.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow)
    }

    static func page(containing responder: NSResponder?) -> NSView? {
        var view = responder as? NSView
        while let v = view {
            if v is BrowserCanvas.CanvasView || v is WKWebView { return v }
            view = v.superview
        }
        return nil
    }

    /// The chat a click at `at` is for: the one with this window to itself, the side chat when it landed beside the page, else the page's.
    /// It was always the page's: a click in a side chat took the cursor out of that chat's box (25 Dec 2026).
    static func target(_ w: NSWindow, _ at: NSPoint) -> UUID? {
        if let own = ChatWindows.shared.chat(of: w) { return own }
        let model = AppModel.shared
        if model.showDock, case .chat(let id)? = model.dockTab, let v = side?.anchor, v.window === w,
           at.x >= v.convert(v.bounds, to: nil).minX - PanelInset.edge { return id }
        return model.selectedSession?.id
    }

    /// Views a click means something in: the terminal, web pages, players, editable text, text with a selection.
    static func skips(_ v: NSView) -> Bool {
        if page(containing: v) != nil { return true }
        var x: NSView? = v
        while let c = x {
            // Its click gave it the keyboard: taken away again, nothing could be typed in it (29 Dec 2026).
            if c is CoworkerTerminalView { return true }
            let name = String(describing: type(of: c))
            if name.contains("AVPlayerView") || name.contains("PDFView") { return true }
            if let t = c as? NSTextView, t.isEditable || t.selectedRange().length > 0 { return true }
            if c is NSTextField, (c as! NSTextField).isEditable { return true }
            x = c.superview
        }
        return false
    }
}

/// Puts the cursor in a message box and sees that it stays. SwiftUI's own `focused = true` isn't enough there: it does
/// nothing while SwiftUI believes the box still has the cursor (text marked in the page takes it without telling), and a
/// menu or the popup gives the cursor back to where it was as it closes. Your next click ends it.
@MainActor
enum BoxCursor {
    private static var turn = 0

    static func stop() { turn += 1 }

    static func put(in tray: ImageTray) {
        turn += 1
        look(tray, turn, tries: 30, held: 0)
    }

    /// Once, for a click: it may have been meant for something else a moment later.
    static func give(_ tray: ImageTray) {
        guard let w = tray.anchor?.window, let root = w.contentView, let box = words(in: root, tray), w.firstResponder !== box else { return }
        w.makeFirstResponder(box)
    }

    /// Every 0.05 s, until the box has had the cursor for 0.3 s; for 1.5 s at most.
    private static func look(_ tray: ImageTray, _ mine: Int, tries: Int, held: Int) {
        guard mine == turn, tries > 0, held < 6 else { return }
        var n = 0
        if let w = tray.anchor?.window, w.attachedSheet == nil, let root = w.contentView, let box = words(in: root, tray) {
            if w.firstResponder === box { n = held + 1 } else { w.makeFirstResponder(box) }
            // Words marked in a floating file or in another chat's own window: that window has the keyboard, and would keep it.
            if !w.isKeyWindow, ChatWindows.shared.haveKeyboard || FloatingFiles.shared.open.values.contains(where: \.isKeyWindow) { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { look(tray, mine, tries: tries - 1, held: n) }
    }

    /// The text view of a box that is on a window.
    static func box(_ tray: ImageTray) -> NSTextView? { (tray.anchor?.window?.contentView).flatMap { words(in: $0, tray) } }

    /// The text view the box's words are typed in.
    private static func words(in v: NSView, _ tray: ImageTray) -> NSTextView? {
        if let t = v as? NSTextView { return t.isEditable && !t.isFieldEditor && tray.holds(t) ? t : nil }
        for x in v.subviews { if let t = words(in: x, tray) { return t } }
        return nil
    }
}
