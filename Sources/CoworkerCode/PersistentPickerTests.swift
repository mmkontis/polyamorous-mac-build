import SwiftUI
import AppKit

/// The picker's slider with real presses handed to its view, as WindowClicks does its own (it runs this): the knob dragged from XHigh onto
/// ∞ lands on Persistent and keeps XHigh, dragged back it answers once at the step it is let go on, a click on a dot
/// takes that step, and the bots button turns Agents on.
@MainActor
enum PersistentDrag {
    static func run(_ check: (String, Bool, String) -> Void) async {
        let s = AgentSession(provider: .claude, title: "Drag", accountId: "", cwd: "/tmp")
        s.config.effort = "xhigh"
        s.persistent = false
        // The card as the model panel holds it: 300 wide with 14 around.
        let card = EffortCard(session: s, models: .constant(false)).padding(14).frame(width: 300, alignment: .topLeading)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSApp.appearance
        w.contentView = NSHostingView(rootView: card)
        w.makeKeyAndOrderFront(nil)
        defer { w.orderOut(nil) }
        await rest(0.6)

        // Where things are, from the sizes the card uses: the slider row starts 51 + 4 down, 8 in; its track is the
        // row's width less ∞ and the gap (36); the dots stand 13 in from its ends; ∞'s middle is 22 past the track.
        let left: CGFloat = 14 + 8, mid: CGFloat = 14 + 51 + 4 + 14
        let track = 300 - 28 - 16 - 36 as CGFloat
        func stop(_ i: Int) -> CGFloat { i >= 5 ? left + track + 22 : left + 13 + (track - 26) * CGFloat(i) / 4 }

        // Pressed on the knob at XHigh and pulled onto ∞: nothing changes until it is let go.
        let from = stop(3), to = stop(5)
        let v = view(w, from, mid)
        v?.mouseDown(with: event(w, .leftMouseDown, from, mid))
        for k in 1...8 { await rest(0.03); v?.mouseDragged(with: event(w, .leftMouseDragged, from + (to - from) * CGFloat(k) / 8, mid)) }
        await rest(0.2)
        check("picker: while the knob is dragged the chat stays as it was", v != nil && !Goals.on(s) && s.config.effort == "xhigh", "\(s.config.effort) \(Goals.on(s)) \(v.map { "\(type(of: $0))" } ?? "no view")")
        v?.mouseUp(with: event(w, .leftMouseUp, to, mid))
        await rest(0.5)
        check("picker: dragged from XHigh onto ∞ it is Persistent and keeps XHigh", Goals.on(s) && s.persistent == true && s.config.effort == "xhigh",
              "on \(Goals.on(s)), effort \(s.config.effort)")

        // From ∞ back, let go near High.
        await pull(w, from: stop(5), to: stop(2) + 6, y: mid)
        check("picker: dragged back from ∞ it answers once, at the step it was let go on", !Goals.on(s) && s.config.effort == "high", "on \(Goals.on(s)), effort \(s.config.effort)")

        // A click on a dot is that step.
        await pull(w, from: stop(0), to: stop(0), y: mid)
        check("picker: a click on the first dot is Low", s.config.effort == "low" && !Goals.on(s), s.config.effort)
        await pull(w, from: stop(5), to: stop(5), y: mid)
        check("picker: a click on ∞ is Persistent at Low", Goals.on(s) && s.config.effort == "low", "on \(Goals.on(s)), effort \(s.config.effort)")

        // On Persistent the purple ends at the level, and goes there as the knob does: not at once, and it was all purple before 28 Dec 2026.
        /// How far the purple goes, from the track's start.
        func purple() -> CGFloat {
            guard let c = w.contentView, let r = c.bitmapImageRepForCachingDisplay(in: c.bounds) else { return -1 }
            c.cacheDisplay(in: c.bounds, to: r)
            let k = CGFloat(r.pixelsWide) / c.bounds.width
            var end: CGFloat = 0
            for x in stride(from: 4, to: track - 4, by: 2) {
                if let p = r.colorAt(x: Int((left + x) * k), y: Int((mid - 7) * k))?.usingColorSpace(.deviceRGB), p.blueComponent - p.greenComponent > 0.2 { end = x }
            }
            return end
        }
        let atLow = purple()
        EffortCard.pace = 12
        s.config.effort = "max"
        var way: [CGFloat] = []
        for _ in 0..<12 { await rest(0.05); way.append(purple()) }
        await rest(3)
        EffortCard.pace = 1
        let atMax = purple()
        s.config.effort = "medium"; await rest(0.6)
        let atMedium = purple()
        check("picker: on Persistent the purple ends at the level", atLow > 10 && atLow < 30 && abs(atMedium - (track - 26) / 4 - 26) < 10 && atMax > track - 14, "\(atLow) \(atMedium) \(atMax) of \(track)")
        check("picker: and it moves there", way.contains { $0 > atLow + 6 && $0 < atMax - 6 }, "\(way)")

        // The bots button, top left: 26 by 32, 3 in from the card's edge.
        await pull(w, from: 14 + 3 + 13, to: 14 + 3 + 13, y: 14 + 16)
        check("picker: the bots button turns Agents on", s.config.agents == true, String(describing: s.config.agents))
        await pull(w, from: 14 + 3 + 13, to: 14 + 3 + 13, y: 14 + 16)
        check("picker: and off again", s.config.agents == nil, String(describing: s.config.agents))
    }

    /// Pressed at one place, moved to another in steps, let go there: handed to the view under the press, as WindowClicks
    /// does (a window of the test's own is never the key one, so the queue would give its presses to another).
    private static func pull(_ w: NSWindow, from: CGFloat, to: CGFloat, y: CGFloat) async {
        guard let v = view(w, from, y) else { return }
        v.mouseDown(with: event(w, .leftMouseDown, from, y))
        if from != to { for k in 1...8 { await rest(0.03); v.mouseDragged(with: event(w, .leftMouseDragged, from + (to - from) * CGFloat(k) / 8, y)) } }
        await rest(0.1)
        v.mouseUp(with: event(w, .leftMouseUp, to, y))
        await rest(0.5)
    }

    /// The view the window hands a press at `x`, `y` (from its top left) to.
    private static func view(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) -> NSView? {
        guard let c = w.contentView, let frame = c.superview else { return nil }
        return frame.hitTest(frame.convert(NSPoint(x: x, y: c.bounds.height - y), from: nil))
    }

    private static func event(_ w: NSWindow, _ t: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
        let h = w.contentView?.bounds.height ?? 0
        return NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: h - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
    }

    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
}
