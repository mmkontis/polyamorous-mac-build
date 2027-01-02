import AppKit

/// The first run's pages without a window (--units).
extension FirstRunPages {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func up(_ c: Card, calm: Bool = false) -> FirstRunPages {
            let p = FirstRunPages()
            p.calm = calm
            p.paint(dark: false, scale: 2)
            p.show(c)
            return p
        }
        for m in Moment.allCases {
            let p = up(Card(moment: m, name: "Alex", face: YouFace.all[0].id)), r = p.place
            check("pages: at \(m) all three are in sight, left of what is asked", r.minX > 20 && r.maxX < OnboardingView.left && r.minY > 40 && r.maxY < Onboarding.windowSize.height - 40, "\(r)")
        }
        let hello = up(Card(hello: true, name: "Alex"))
        check("pages: before anything is asked they look as on the app's icon", hello.isPlain && hello.here && hello.moving == 1, "\(hello.moving)")
        hello.show(Card(name: "Alex"))
        check("pages: then the front one is your card, with your name on it and no face yet", !hello.isPlain && hello.writesName && !hello.hasFace, "")
        let c = up(Card())
        check("pages: no name yet, only the caret blinks", !c.writesName && c.moving == 1, "\(c.moving)")
        c.show(Card(moment: .face, name: "Alex", face: YouFace.all[2].id))
        check("pages: the face you pick stands on it", c.hasFace && c.moving == 0, "\(c.moving)")
        c.show(Card(moment: .agents, name: "Alex", face: YouFace.all[2].id, connected: [false, true, false], waiting: true))
        check("pages: an agent that is connected has its line lit, the others wait", c.lit == [false, true, false] && c.moving == 2, "\(c.lit) \(c.moving)")
        let all = up(Card(moment: .face, name: "Alex")), missing = YouFace.all.filter { f in all.show(Card(moment: .face, name: "Alex", face: f.id)); return !all.hasFace }
        check("pages: every face can stand there", missing.isEmpty, missing.map(\.id).joined(separator: ", "))
        let room = page.width - 2 * 26
        for n in ["Alex", "Konstantina-Maria Papadopoulou", "W", String(repeating: "wide ", count: 12)] {
            let f = fit(n)
            check("pages: the name fits on the card: \(n.prefix(12))", f.wide <= room && (n.count > 20 || f.words == n), "\(f.words) \(f.wide)")
        }
        let quiet = up(Card(hello: true), calm: true)
        quiet.show(Card(hello: true, woken: true))
        check("pages: nothing moves with Reduce Motion", quiet.moving == 0 && quiet.root.animationKeys()?.isEmpty != false, "\(quiet.moving)")
        c.leave()
        check("pages: they go before the app comes", !c.here && c.moving == 0, "")
        c.stop()
        c.show(Card(name: "Kim"))
        check("pages: and come up again with the next window", c.here && !c.root.isHidden && c.writesName, "")
    }
}
