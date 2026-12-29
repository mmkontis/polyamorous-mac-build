import AppKit

/// The first run's kitten without a window (--units): it runs on its own clock, so a minute of it takes a moment.
extension FirstRunCat {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        /// `until`: stops as soon as it is so. Returns how long that took.
        @discardableResult
        func run(_ c: FirstRunCat, _ secs: Double, until: (() -> Bool)? = nil) -> Double {
            var t = 0.0
            while t < secs { c.advance(1.0 / 60); t += 1.0 / 60; if until?() == true { break } }
            return t
        }
        func up(_ m: Moment = .name) -> FirstRunCat {
            let c = FirstRunCat()
            c.dice = { 0.7 }
            c.go(m)
            run(c, 4)
            return c
        }

        let c = FirstRunCat()
        c.dice = { 0.7 }
        c.go(.name)
        run(c, 1.2)
        check("kitten: two ears first, no paw yet", c.y.at > 600 && c.y.at < 700 && !c.isUp && c.paws.allSatisfy { $0.stage == .away }, "\(c.y.at)")
        run(c, 1.3)
        check("kitten: then the eyes, and a paw on its way over the edge", c.y.at < 460 && c.paws[0].stage != .away, "\(c.y.at)")
        run(c, 1.5)
        check("kitten: up, with both paws on the window's edge", c.isUp && c.paws.allSatisfy { $0.stage == .on && abs($0.y.at) < 1 }, "\(c.paws.map(\.y.at))")

        for m in Moment.allCases {
            let k = up(m), p = pose(m)
            check("kitten: at \(m) its face is in sight, left of what is asked", k.x.at - 50 * unit > 20 && k.x.at + 50 * unit < 456 && k.y.at - 52 * unit > 40 && k.y.at + 14 * unit < edge && abs(k.x.at - p.x) < 1, "\(k.x.at) \(k.y.at)")
        }

        // Standing still costs nothing.
        let s = up()
        run(s, 3) { s.next != nil && !s.advance(0) }
        check("kitten: it comes to rest and only waits for the next blink", !s.advance(0) && s.next.map { $0 > s.time } == true, "\(s.next ?? 0) at \(s.time)")
        let far = up()
        far.point(CGPoint(x: 5000, y: -4000))
        run(far, 2)
        check("kitten: a pupil stays inside its eye", hypot(far.eyeX.at * 3.7, far.eyeY.at * 3.4) + 13.2 / 2 < 12.5, "\(far.eyeX.at) \(far.eyeY.at)")
        far.pointerLeft()
        run(far, 2)
        check("kitten: left alone, it looks at what is asked again", far.yaw.at > 0.5 && far.yaw.at < 0.8, "\(far.yaw.at)")

        let z = up()
        run(z, 26)
        check("kitten: after a while its eyes get heavy", z.lids[0].aim > 0.5 && !z.isAsleep, "\(z.lids[0].aim)")
        run(z, 8)
        check("kitten: then it sleeps, and nothing at all is left to do", z.isAsleep && !z.advance(0) && z.next == nil && z.shut(0) > 0.99, "\(z.next ?? 0)")
        z.point(CGPoint(x: 600, y: 200))
        run(z, 1.5)
        check("kitten: any move wakes it", !z.isAsleep && z.shut(0) < 0.05 && abs(z.y.at - pose(.name).y) < 2, "\(z.shut(0)) \(z.y.at)")

        let h = up()
        func rest(_ p: CGPoint) -> CGFloat { h.point(p); var top: CGFloat = 0; run(h, 1) { top = min(top, h.paws[1].y.at); return false }; return top }
        check("kitten: it pats a pointer that rests near its paws", rest(CGPoint(x: 360, y: 400)) < -120 && h.hasPatted, "")
        check("kitten: once, and never again", rest(CGPoint(x: 340, y: 420)) > -10 && h.paws[1].stage == .on, "")

        let w = up(.agents)
        w.wait(true)
        run(w, 1.5)
        check("kitten: it looks up, ears high, while the browser is open", w.eyeY.at < -0.6 && w.perk.at > 0.9, "\(w.eyeY.at) \(w.perk.at)")
        run(w, 60)
        check("kitten: and doesn't fall asleep over a sign-in", !w.isAsleep, "")
        w.connected(at: CGPoint(x: 515, y: 300))
        run(w, 0.8)
        check("kitten: an account is connected: both eyes close, content", w.shut(0) == 1 && w.shut(1) == 1 && w.perk.aim == 0, "\(w.shut(0))")

        let t = up(.kitten)
        t.pick(1)
        run(t, 0.7)
        check("kitten: it tries on the wink", t.shut(0) < 0.05 && t.shut(1) > 0.95 && t.bend[1] == -1, "\(t.shut(0)) \(t.shut(1))")
        t.pick(4)
        run(t, 1.5)
        check("kitten: and the folded ears", t.folds.allSatisfy { $0.at > 0.95 } && t.shut(1) < 0.05, "\(t.folds.map(\.at))")
        t.go(.agents); t.go(.kitten); t.go(.ready)
        run(t, 2)
        check("kitten: hurried on, it sits where the last one asks, as itself", t.moment == .ready && abs(t.y.at - pose(.ready).y) < 2 && t.worn == nil, "\(t.moment) \(t.y.at)")
        t.leave()
        let took = run(t, 3) { t.y.at - 60 * unit > edge && t.paws.allSatisfy { $0.y.at > 40 } }
        check("kitten: on Open it lets go and is out of sight in half a second", t.isGone && took < 0.6, "\(took) s")
        run(t, 3)
        check("kitten: gone, nothing is left to do", !t.advance(0) && t.next == nil, "")

        let r = FirstRunCat()
        r.calm = true
        r.go(.name)
        r.advance(0)
        check("kitten: with Reduce Motion it is there at once, with nothing to do", r.isUp && r.y.at == pose(.name).y && r.paws.allSatisfy { $0.isOut && $0.y.at == 0 } && r.next == nil, "\(r.y.at)")
        r.go(.agents)
        check("kitten: and at the next thing at once", r.moment == .agents && r.y.at == pose(.agents).y && r.tail.at == 1, "")

        // In a window, unseen: nothing runs until it is, and nothing after it closed.
        let win = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 880, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let v = FirstRunSceneView(frame: NSRect(x: 0, y: 0, width: 880, height: 560))
        win.contentView = v
        v.go(.name, wearing: nil)
        check("scene: a window nobody can see runs nothing", !v.awake && !v.isMoving && v.pawPanel == nil && v.cat.isGone, "")
        win.close()
        check("scene: nor does one that closed", !v.awake && !v.isMoving && v.cat.next == nil, "")
    }
}
