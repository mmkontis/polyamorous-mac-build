import Foundation

/// How the first run's kitten moves and what it does (docs/quiet/SPEC.md, First run). No layers here: numbers on springs
/// and things to do later, on a clock of its own that whoever draws it moves on (FirstRunSceneView). Standing still costs
/// nothing: `advance` says when nothing moves, and `next` when something is due.
///
/// It is drawn in units: 0, 0 is the middle between its eyes, one unit is 3.6 points. Places are in the window's points
/// from its top left.
final class FirstRunCat {
    /// What is asked beside it. Each has its own way to sit there.
    enum Moment: Int, CaseIterable { case name, kitten, agents, ready, agree }

    static let unit: CGFloat = 3.6
    /// The window's lower edge, which its paws hold.
    static let edge: CGFloat = 560
    /// So far down that nothing of it shows.
    static let below: CGFloat = 800

    /// The middle between the eyes, the tilt in degrees, the paws left and right of it, whether the tail stands up, and
    /// what it looks at when left alone.
    struct Pose { var x: CGFloat, y: CGFloat, tilt: CGFloat, paws: (CGFloat, CGFloat), tail: CGFloat, looksAt: CGPoint }

    static func pose(_ m: Moment) -> Pose {
        switch m {
        case .name: return Pose(x: 232, y: 428, tilt: -3, paws: (-98, 92), tail: 0, looksAt: CGPoint(x: 560, y: 292))
        case .kitten: return Pose(x: 224, y: 402, tilt: 4, paws: (-90, 96), tail: 0, looksAt: CGPoint(x: 600, y: 290))
        case .agents: return Pose(x: 238, y: 410, tilt: -5, paws: (-96, 90), tail: 1, looksAt: CGPoint(x: 640, y: 300))
        case .ready: return Pose(x: 226, y: 384, tilt: 2.5, paws: (-92, 92), tail: 1, looksAt: CGPoint(x: 300, y: 392))
        case .agree: return Pose(x: 232, y: 420, tilt: -3, paws: (-98, 92), tail: 0, looksAt: CGPoint(x: 560, y: 260))
        }
    }

    // MARK: springs

    /// One number that follows another: `takes` and `holds` are SwiftUI's response and damping fraction.
    struct Spring {
        var at: CGFloat = 0, aim: CGFloat = 0, speed: CGFloat = 0
        let takes: CGFloat, holds: CGFloat
        init(_ takes: CGFloat, _ holds: CGFloat, at: CGFloat = 0) { (self.takes, self.holds, self.at, aim) = (takes, holds, at, at) }
        var rests: Bool { abs(at - aim) <= 0.0015 && abs(speed) <= 0.012 }
        mutating func settle() { at = aim; speed = 0 }
        mutating func step(_ dt: CGFloat, takes t: CGFloat? = nil) {
            let w = 2 * .pi / (t ?? takes), n = max(1, Int((dt / 0.004).rounded())), h = dt / CGFloat(n)
            for _ in 0..<n { speed += (-w * w * (at - aim) - 2 * holds * w * speed) * h; at += speed * h }
            if rests { settle() }
        }
    }

    var x = Spring(0.86, 0.74), y = Spring(0.72, 0.68), tilt = Spring(0.9, 0.6)
    /// The head's turn, and the pupils: these are quicker, the head comes after them.
    var yaw = Spring(0.56, 0.8), pitch = Spring(0.56, 0.8), eyeX = Spring(0.24, 0.88), eyeY = Spring(0.24, 0.88)
    /// Two of a thing: the left one, then the right one.
    var lids = [Spring(0.26, 0.92), Spring(0.26, 0.92)], ears = [Spring(0.4, 0.52), Spring(0.4, 0.52)], folds = [Spring(0.5, 0.55), Spring(0.5, 0.55)]
    var size = Spring(0.36, 0.52, at: 1), wide = Spring(0.5, 0.8, at: 1), perk = Spring(0.38, 0.5)
    var tail = Spring(0.95, 0.62), sway = Spring(0.9, 0.34), glasses = Spring(0.5, 0.55, at: -34), ruff = Spring(0.46, 0.5)

    struct Paw {
        /// Behind the window's edge, on its way over it, holding it, or letting go.
        enum Stage { case away, coming, on, going }
        var stage = Stage.away
        /// Over the edge, so the window no longer cuts it.
        var isOut: Bool { stage == .on || stage == .going }
        var x = Spring(0.34, 0.66), y = Spring(0.34, 0.66, at: 130), tilt = Spring(0.36, 0.6)
    }
    var paws = [Paw(), Paw()]

    private static let all: [ReferenceWritableKeyPath<FirstRunCat, Spring>] = [\.x, \.y, \.tilt, \.yaw, \.pitch, \.eyeX, \.eyeY, \.size, \.wide, \.perk, \.tail, \.sway, \.glasses, \.ruff]
        + [0, 1].flatMap { i -> [ReferenceWritableKeyPath<FirstRunCat, Spring>] in [\.lids[i], \.ears[i], \.folds[i], \.paws[i].x, \.paws[i].y, \.paws[i].tilt] }

    // MARK: its state

    private(set) var moment = Moment.name
    private var bound = Moment.name      // where it is going, while the words change
    /// It has come up and sits there; what it does by itself starts then.
    private(set) var isUp = false
    private(set) var isGone = true
    /// Nobody was there for a while: it sleeps, and the room stands still.
    private(set) var isAsleep = false
    private(set) var hasPatted = false
    /// The kitten it tries on: a place in FirstRunKitten.all.
    private(set) var worn: Int?
    /// The line of a shut eye: 1 hangs down, -1 is the wink's, turned up.
    private(set) var bend: [CGFloat] = [1, 1]
    /// With Reduce Motion it is simply there, and nothing moves by itself.
    var calm = false

    /// What its eyes are on: nothing, the pointer, the text cursor, a logo, or the browser it waits for.
    private enum Gaze { case pose, pointer, caret, tile, away }
    private var gaze = Gaze.pose, look: CGPoint?, pointer: CGPoint?
    private var heavy = false       // its lids fall slowly
    private var waits = false

    /// From 0 to 1, for what should not look regular. The checks give their own.
    var dice: () -> Double = { .random(in: 0...1) }

    // MARK: its clock

    private(set) var time = 0.0
    private struct Job { let at: Double, key: String?, run: () -> Void }
    private var jobs: [Job] = []
    /// When something is due, while nothing moves.
    var next: Double? { jobs.map(\.at).min() }

    /// In milliseconds. A second one of the same name takes the first one's place.
    private func later(_ ms: Double, _ key: String? = nil, _ run: @escaping () -> Void) {
        if let key { drop(key) }
        jobs.append(Job(at: time + ms / 1000, key: key, run: run))
    }
    /// The window is gone: nothing more to do, and out of sight for the next time.
    func stop() {
        jobs = []
        (isGone, isUp, isAsleep, heavy, waits, blinking) = (true, false, false, false, false, nil)
        paws = [Paw(), Paw()]
        y.aim = Self.below
        settle()
        wear(nil, hop: false)
    }
    private func drop(_ keys: String...) { jobs.removeAll { $0.key.map(keys.contains) ?? false } }

    /// Moves its clock on. False once nothing moves any more.
    @discardableResult
    func advance(_ dt: Double) -> Bool {
        time += dt
        while let i = jobs.indices.min(by: { jobs[$0].at < jobs[$1].at }), jobs[i].at <= time { jobs.remove(at: i).run() }
        aim()
        guard !calm else { settle(); return false }
        var moves = false
        for k in Self.all where !self[keyPath: k].rests {
            moves = true
            self[keyPath: k].step(CGFloat(min(dt, 0.034)), takes: heavy && (k == \.lids[0] || k == \.lids[1]) ? 1.5 : nil)
        }
        for i in 0...1 where paws[i].y.at < -36 {
            if paws[i].stage == .coming { paws[i].stage = .on; paws[i].y.aim = 0; moves = true }
            if paws[i].stage == .going { paws[i].stage = .away; paws[i].y.aim = 130; moves = true }
        }
        if let b = blinking { if time - b.from > b.down + b.shut + b.up { blinking = nil }; moves = true }
        return moves
    }

    /// Everything where it was going, at once.
    func settle() {
        for _ in 0..<2 {
            aim()
            for k in Self.all { self[keyPath: k].settle() }
        }
        for i in 0...1 {
            if paws[i].stage == .coming { paws[i].stage = .on; paws[i].y.aim = 0 }
            if paws[i].stage == .going { paws[i].stage = .away; paws[i].y.aim = 130 }
            paws[i].y.settle()
        }
        blinking = nil
    }

    /// The pupils go first, the head turns after them, the ears stay with the head.
    private func aim() {
        let p = isAsleep ? CGPoint(x: x.aim + 40, y: y.aim + 120) : look ?? Self.pose(moment).looksAt
        let dx = p.x - x.aim, dy = p.y - y.aim, d = max(1, hypot(dx, dy)), far = min(1, d / 170)
        eyeX.aim = dx / d * far; eyeY.aim = dy / d * far
        yaw.aim = min(1, max(-0.8, dx / 480)); pitch.aim = min(0.6, max(-1, dy / 380))
    }

    // MARK: blinks

    private struct Blink { let from: Double, down: Double, shut: Double, up: Double }
    private var blinking: Blink?

    /// Down, shut and up, in milliseconds.
    private func blink(_ down: Double = 80, _ shut: Double = 45, _ up: Double = 190) {
        if !calm { blinking = Blink(from: time, down: down / 1000, shut: shut / 1000, up: up / 1000) }
    }
    static func ease(_ v: CGFloat) -> CGFloat { let t = min(1, max(0, v)); return t * t * (3 - 2 * t) }

    /// How far each eye is shut now, from 0 to 1.
    func shut(_ i: Int) -> CGFloat {
        var by: CGFloat = 0
        if let b = blinking {
            let t = time - b.from
            if t < b.down { let v = CGFloat(t / b.down); by = b.down > 0.2 ? Self.ease(v) : 1 - (1 - v) * (1 - v) }
            else { by = t < b.down + b.shut ? 1 : 1 - Self.ease(CGFloat((t - b.down - b.shut) / b.up)) }
        }
        return min(1, max(0, lids[i].at, by))
    }

    /// Now and then, while it is left alone: a blink, an ear, a look at you and back.
    private func blinkLater() {
        later(3200 + dice() * 3800, "blink") { [self] in
            if blinking == nil { blink() }
            let c = dice()
            if c < 0.36, isUp { later(240) { [self] in ears[c < 0.18 ? 1 : 0].speed += c < 0.18 ? 7 : -7 } }
            else if gaze == .pose, look == nil, dice() < 0.5 {
                let you = CGPoint(x: x.aim + 30, y: y.aim + 4)
                look = you
                later(1500) { [self] in if look == you { look = nil } }
            }
            blinkLater()
        }
    }

    /// Someone is there. Left alone, its eyes get heavy, then it sleeps and nothing moves; any move wakes it, ears first.
    func stir(stop: Bool = false) {
        drop("doze", "sleep")
        if isAsleep {
            (isAsleep, heavy) = (false, false)
            let p = Self.pose(moment)
            (y.aim, tilt.aim, perk.aim) = (p.y, p.tilt, 1)
            later(150) { [self] in openEyes(); perk.aim = 0 }
            blinkLater()
        } else if heavy { heavy = false; openEyes() }
        guard !stop, !calm, isUp else { return }
        later(26_000, "doze") { [self] in
            guard !waits else { return }
            (heavy, bend) = (true, [1, 1])
            for i in 0...1 { lids[i].aim = 0.62 }
        }
        later(31_000, "sleep") { [self] in
            guard !waits else { return }
            drop("blink")
            isAsleep = true
            for i in 0...1 { lids[i].aim = 1 }
            y.aim += 20; tilt.aim += 3; perk.aim = -0.7
        }
    }
    private func openEyes() { for i in 0...1 { lids[i].aim = 0 } }

    // MARK: small moves

    /// One ear turns towards what happens.
    func hear(_ ear: Int = 1, _ to: CGFloat = 0.6, _ ms: Double = 500) {
        guard !calm, !isGone else { return }
        ears[ear].aim = to
        later(ms, "ear\(ear)") { [self] in ears[ear].aim = 0 }
    }
    func perkUp(_ ms: Double = 700) {
        guard !calm else { return }
        perk.aim = 1
        later(ms, "perk") { [self] in perk.aim = waits ? 1 : 0 }
    }
    private func close(_ l: CGFloat, _ r: CGFloat, for ms: Double) {
        (lids[0].aim, lids[1].aim) = (l, r)
        later(ms, "lids") { [self] in openEyes(); later(260, "bend") { [self] in bend = [1, 1] } }
    }
    private func pawOn(_ i: Int) { paws[i].stage = .coming; paws[i].y.aim = -52 }
    private func pawOff(_ i: Int) {
        guard paws[i].stage == .on || paws[i].stage == .coming else { return }
        paws[i].stage = .going; paws[i].y.aim = -46; paws[i].tilt.aim = 0
    }
    /// It lets go of the window while a sheet is over it.
    func hold(_ on: Bool) {
        guard isUp else { return }
        for i in 0...1 { if on { if !paws[i].isOut { pawOn(i) } } else { pawOff(i) } }
        if calm { settle() }
    }

    /// An account is connected: both eyes close for a moment, the chin comes up, the tail gives one slow wave.
    private func content() {
        bend = [1, 1]
        if calm { close(1, 1, for: 900); return }
        blink(240, 760, 480)
        y.speed -= 60; tilt.speed -= 14; sway.speed += 9; ears[0].speed -= 5; ears[1].speed += 5
    }

    /// Once, and only once, it cannot help it and pats the pointer.
    private func pat(_ p: CGPoint) {
        guard !hasPatted, isUp, !calm, !isAsleep, paws.allSatisfy({ $0.stage == .on }) else { return }
        let i = p.x < x.aim ? 0 : 1, home = paws[i].x.aim, tx = min(home + 110, max(home - 80, p.x)), ty = min(-60, max(-210, p.y - Self.edge))
        hasPatted = true
        wide.aim = 1.3
        perkUp(900)
        paws[i].x.aim = home + (tx - home) * 0.7; paws[i].y.aim = ty - 46; paws[i].tilt.aim = (tx - home) * 0.12
        later(300) { [self] in guard paws[i].stage == .on else { return }; paws[i].x.aim = tx; paws[i].y.aim = ty; paws[i].tilt.aim = (tx - home) * 0.2 }
        later(560) { [self] in
            wide.aim = 1
            guard paws[i].stage == .on else { return }
            paws[i].x.aim = x.aim + (i == 0 ? Self.pose(moment).paws.0 : Self.pose(moment).paws.1); paws[i].y.aim = 0; paws[i].tilt.aim = 0
        }
        later(900) { [self] in blink() }
    }

    // MARK: coming, going on, leaving

    private func sit(_ m: Moment) {
        (moment, bound) = (m, m)
        let p = Self.pose(m)
        (x.aim, y.aim, tilt.aim, tail.aim) = (p.x, p.y, p.tilt, p.tail)
        (paws[0].x.aim, paws[1].x.aim) = (p.x + p.paws.0, p.x + p.paws.1)
    }

    /// First two ears, then the eyes, then one paw and the other.
    func rise(_ m: Moment) {
        jobs = []
        (isGone, isUp, isAsleep, heavy, waits, gaze, look, blinking) = (false, false, false, false, false, .pose, nil, nil)
        paws = [Paw(), Paw()]
        sit(m)
        openEyes()
        (perk.aim, size.aim, wide.aim, ears[0].aim, ears[1].aim) = (0, 1, 1, 0, 0)
        if calm {
            for i in 0...1 { pawOn(i) }
            isUp = true
            settle()
            return
        }
        (y.aim, tilt.aim, tail.aim) = (Self.below, -6, 0)
        settle()
        let p = Self.pose(m)
        later(420) { [self] in y.aim = 646 }
        later(900) { [self] in hear(1, 1, 520) }
        later(1180) { [self] in hear(0, -1, 380) }
        later(1720) { [self] in (y.aim, tilt.aim, tail.aim, wide.aim) = (p.y, p.tilt, p.tail, 1.18) }
        later(2140) { [self] in pawOn(0) }
        later(2300) { [self] in pawOn(1) }
        later(2900) { [self] in wide.aim = 1; blink(); isUp = true; blinkLater(); stir(); arrive() }
    }

    /// Someone went on before it was up: it hurries.
    private func land() {
        jobs = []
        isUp = true
        (perk.aim, ears[0].aim, ears[1].aim, wide.aim) = (0, 0, 0, 1)
        for i in 0...1 where paws[i].stage == .away { pawOn(i) }
        blinkLater()
    }

    /// To the next thing asked, `ms` after it was: the words go first.
    func go(_ m: Moment, wearing kitten: Int? = nil, after ms: Double = 160) {
        if isGone { rise(m); return }
        guard m != bound else { return }
        bound = m
        if !isUp { land() }
        if waits { (waits, perk.aim) = (false, 0) }
        stir()
        func now() {
            drop("lie", "lids", "bend")
            sit(m)
            (gaze, look) = (.pose, nil)
            wear(kitten, hop: false)
            if calm { settle(); return }
            for i in 0...1 where paws[i].stage == .on && abs(paws[i].x.aim - paws[i].x.at) > 3 { later(Double(i) * 90) { [self] in paws[i].y.speed = -330 } }
            blink()
            if m == .agents { sway.speed += 6 }
            arrive()
        }
        if calm { now() } else { later(ms, "go") { now() } }
    }

    /// What it does by itself at the end: one slow blink.
    private func arrive() {
        guard moment == .ready, !calm else { return }
        later(900, "arrive") { [self] in if moment == .ready, isUp, !isGone { bend = [1, 1]; blink(420, 460, 640) } }
    }

    /// Open: it shuts its eyes, lets go with one paw and then the other, and slips away.
    func leave() {
        guard !isGone else { return }
        jobs = []
        (isGone, isUp, waits) = (true, false, false)
        stir(stop: true)
        if calm { y.aim = Self.below; for i in 0...1 { pawOff(i) }; settle(); return }
        (perk.aim, wide.aim) = (-1, 1)
        blink(200, 900, 200)
        pawOff(1)
        later(90) { [self] in pawOff(0) }
        later(170) { [self] in (y.aim, tilt.aim, tail.aim) = (Self.below, -7, 0) }
    }

    // MARK: what happens beside it

    private func look(at p: CGPoint?) {
        let was = look
        look = p
        // A long way for the eyes: it blinks on the way, as one does.
        if let p, let was, isUp, blinking == nil, hypot(p.x - was.x, p.y - was.y) > 420 { blink() }
    }

    func point(_ p: CGPoint) {
        guard !isGone, !calm else { return }
        if isUp { stir() }
        guard gaze != .away, gaze != .tile else { return }
        // A hand resting on the mouse while you type doesn't take the eyes away from the words.
        if gaze == .caret, let was = pointer, hypot(p.x - was.x, p.y - was.y) < 12 { return }
        pointer = p
        gaze = .pointer
        if isUp { look(at: p) }
        if !hasPatted, p.x > 70, p.x < 430, p.y > 300, p.y < 510 { later(90, "pat") { [self] in if pointer == p { pat(p) } } } else { drop("pat") }
    }
    func pointerLeft() {
        drop("pat")
        if gaze == .pointer { gaze = .pose; look = nil }
    }
    /// The text cursor moved: it reads along.
    func read(_ p: CGPoint) {
        guard isUp, !calm, gaze != .away else { return }
        gaze = .caret
        stir()
        hear(1, 0.8, 900)
        look(at: p)
    }
    /// A logo is under the pointer.
    func see(_ p: CGPoint?) {
        guard isUp, !calm, gaze != .away else { return }
        guard let p else { if gaze == .tile { gaze = .pointer }; return }
        gaze = .tile
        stir()
        hear(1, 0.9, 700)
        look(at: p)
    }
    /// The browser is open for a sign-in: it looks up, ears high, and waits.
    func wait(_ on: Bool) {
        guard on != waits, !isGone else { return }
        if on, !isUp { land() }
        waits = on
        stir()
        perk.aim = on ? 1 : 0
        gaze = on ? .away : .pose
        look(at: on ? CGPoint(x: 720, y: -220) : nil)
        if calm { settle() }
    }
    /// An account came: a look at its logo, then it is content.
    func connected(at p: CGPoint) {
        guard isUp else { return }
        wait(false)
        stir()
        if !calm { gaze = .tile; look(at: p) }
        later(260, "content") { [self] in content() }
    }

    // MARK: the kitten you pick

    enum Wear: Int, CaseIterable { case stripes, patch, chin, ruff, glasses, surprise }
    var wearing: Wear? { worn.flatMap { [5: .stripes, 6: .patch, 7: .chin, 8: .ruff, 9: .glasses, 10: .surprise][$0] } }

    /// It tries on the one you pick, by its place in the grid: ears up, wink, sleepy, bent ear, folded ears, tabby, patch,
    /// white chin, long fur, glasses, surprised, lying down.
    func wear(_ i: Int?, hop: Bool = true) {
        drop("lids", "bend", "lie")
        worn = i
        folds[0].aim = i == 4 ? 1 : 0; folds[1].aim = i == 3 || i == 4 ? 1 : 0
        (size.aim, glasses.aim, ruff.aim) = (i == 10 ? 1.16 : 1, i == 9 ? 0 : -34, i == 8 ? 1 : 0)
        bend = [1, i == 1 ? -1 : 1]
        if i == 1 { close(0, 1, for: 1300) } else if i == 2 { close(1, 1, for: 1300) } else { openEyes() }
        let home = Self.pose(moment).y
        if i == 0 || i == 10 { perkUp() }
        if i == 0, hop { later(260, "wearblink") { [self] in blink() } }
        if i == 11 { y.aim = home + 62; later(1400, "lie") { [self] in if isUp { y.aim = home } } }
        else if i != nil { y.aim = home; if hop, !calm { y.speed -= 90 } }
        if calm { settle() }
    }
    func pick(_ i: Int) { guard !isGone else { return }; if !isUp { land() }; stir(); wear(i) }
}
