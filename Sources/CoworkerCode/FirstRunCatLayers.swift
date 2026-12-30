import AppKit

/// How the first run's kitten is drawn: Core Animation shapes and gradients, moved to where FirstRunCat's numbers are.
/// Every number is the drawing's own (docs/quiet/SPEC.md, First run), in units of 3.6 points from the middle between the
/// eyes. Head and body lie in the window's room; the paws lie in a panel over its lower edge.
final class FirstRunCatLayers {
    /// The shadow it throws on the wall, and the kitten; `breath` inside it rises and falls.
    let root = CALayer(), breath = CALayer()
    /// Arms and paws, in the window's points.
    let paws = CALayer()

    private static let unit = FirstRunCat.unit
    private typealias L = CAGradientLayer

    private let cast = CALayer()
    private let body = CALayer(), tail = L(), tailLine = CAShapeLayer(), tailLight = (0..<8).map { _ in CAShapeLayer() }, back = CAShapeLayer()
    private let head = CALayer(), ruff = L(), ruffShape = CAShapeLayer()
    /// All that the head's outline cuts: the fur, the hollows of the ears, what it wears, the light from the right.
    private let coat = CALayer(), outline = CAShapeLayer(), fur = L(), hollows = [L(), L()], hollowShapes = [CAShapeLayer(), CAShapeLayer()], brow = L()
    private let patch = L(), chin = L(), stripes = CAShapeLayer(), low = L(), light = L(), rims = (0..<13).map { _ in CAShapeLayer() }, lightMask = CALayer()
    private let flaps = [Flap(), Flap()], eyes = [Eye(), Eye()]
    private let face = CALayer(), nose = CAShapeLayer(), mouth = CAShapeLayer(), oh = CAShapeLayer(), whiskers = CAShapeLayer()
    private let glasses = CALayer(), frames = CAShapeLayer(), framesShade = CAShapeLayer()
    private let arms = [Arm(), Arm()], hands = [Hand(), Hand()], room = CAShapeLayer()

    /// The shadow's picture: its shape with room around it for the blur, from the middle between the eyes.
    static let shadowBox = CGRect(x: -290, y: -300, width: 580, height: 640)

    init() {
        cast.bounds = CGRect(origin: .zero, size: Self.shadowBox.size)
        cast.anchorPoint = CGPoint(x: 290.0 / 580, y: 320.0 / 640)      // it turns about its own middle
        root.addSublayer(cast); root.addSublayer(breath)
        breath.addSublayer(body); breath.addSublayer(head)

        // The tail, lit along its right side, and the back.
        Self.lay(tail, CGRect(x: -75, y: -72, width: 70, height: 270))
        tail.startPoint = CGPoint(x: 19.0 / 70, y: 0.5); tail.endPoint = CGPoint(x: 41.0 / 70, y: 0.5)
        Self.line(tailLine, 10.5); tailLine.strokeColor = .black
        tail.mask = tailLine
        body.addSublayer(tail)
        for (l, w) in zip(tailLight, [6.6, 5.4, 4.6, 3.9, 3.2, 2.6, 2, 1.2] as [CGFloat]) { Self.line(l, w); body.addSublayer(l) }
        back.path = Self.path("M-55 100C-55 62 -50 36 -26 26H26C50 36 55 62 55 100Z")
        body.addSublayer(back)

        // The head, from the back.
        for g in [ruff, fur] { Self.skin(g) }
        ruffShape.path = Self.path("M-7 -28L-5.4 -35.4L-1.6 -32.6L2 -37.4L4.6 -32.6L8.6 -34.6L9 -28L45 -3Q51.675 0.3 52.5 6Q52.735 6.3 47 9Q54.59 13.3 56 20Q55.12 19.8 48 22Q54.06 26.8 54 34Q46.64 36.8 34 42L-34 42Q-46.64 36.8 -54 34Q-54.06 26.8 -48 22Q-55.12 19.8 -56 20Q-54.59 13.3 -47 9Q-52.735 6.3 -52.5 6Q-51.675 0.3 -45 -3Z")
        Self.line(ruffShape, 3); ruffShape.fillColor = .black; ruffShape.strokeColor = .black; ruffShape.lineJoin = .round
        ruff.mask = ruffShape
        coat.mask = outline
        coat.addSublayer(fur)
        for (g, m) in zip(hollows, hollowShapes) {
            Self.lay(g, CGRect(x: -45, y: -60, width: 90, height: 42))
            g.startPoint = CGPoint(x: 0.5, y: 16.0 / 42); g.endPoint = CGPoint(x: 0.5, y: 40.0 / 42)
            g.mask = m
            coat.addSublayer(g)
        }
        brow.type = .radial
        Self.lay(brow, CGRect(x: -13, y: -40, width: 60, height: 30))
        (brow.startPoint, brow.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
        coat.addSublayer(brow)
        for (g, d) in [(patch, "M3 -60H72V10C62 18 48 28 32 25C12 22 .5 9 1.5 -8C2 -18 5.5 -26 3 -36Z"),
                       (chin, "M-4.6 -16C-4.6 -18.54 -2.54 -20.6 0 -20.6C2.54 -20.6 4.6 -18.54 4.6 -16C4.6 -2 11 7.4 22.5 9.6C29.5 11 31.4 15.6 29 21C22 36 14 52 0 52C-14 52 -22 36 -29 21C-31.4 15.6 -29.5 11 -22.5 9.6C-11 7.4 -4.6 -2 -4.6 -16Z")] {
            Self.lay(g, CGRect(x: -60, y: -60, width: 132, height: 112))
            (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 20.0 / 112), CGPoint(x: 0.5, y: 100.0 / 112))
            let m = CAShapeLayer()
            m.path = Self.path(d)
            g.mask = m
            coat.addSublayer(g)
        }
        stripes.path = Self.path("M0 -34V-17M-9.6 -34V-22M9.6 -34V-22M-52 10L-34 12M-52 22L-33 21M52 10L34 12M52 22L33 21")
        Self.line(stripes, 4)
        coat.addSublayer(stripes)
        Self.lay(low, CGRect(x: -60, y: 4, width: 120, height: 50))
        (low.startPoint, low.endPoint) = (CGPoint(x: 0.5, y: 4.0 / 50), CGPoint(x: 0.5, y: 46.0 / 50))
        coat.addSublayer(low)
        // The light from the right: a thin line on the edge and a soft one inside it, made of a few on each other.
        Self.lay(light, CGRect(x: -70, y: -70, width: 140, height: 140))
        (light.startPoint, light.endPoint) = (CGPoint(x: 26.0 / 140, y: 74.0 / 140), CGPoint(x: 110.0 / 140, y: 40.0 / 140))
        for (i, l) in rims.enumerated() {
            Self.line(l, i == 0 ? 1.5 : [2, 3.6, 4.9, 5.9, 6.8, 7.6, 8.5, 9.4, 10.4, 11.6, 13.2, 15.6][i - 1])
            l.strokeColor = CGColor(gray: 1, alpha: i == 0 ? 0.62 : 0.023)
            l.lineJoin = .round
            lightMask.addSublayer(l)
        }
        light.mask = lightMask
        coat.addSublayer(light)

        nose.path = Self.path("M-3.1 -1.5C-3.1 -2.6 3.1 -2.6 3.1 -1.5C3.1 0 1 2 0 2C-1 2 -3.1 0 -3.1 -1.5Z")
        mouth.path = Self.path("M-5.4 4.6C-4.4 7.4 -.6 7.2 0 4.4C.6 7.2 4.4 7.4 5.4 4.6M0 1.6V4.6")
        Self.line(mouth, 1)
        oh.path = Self.scaled(CGPath(ellipseIn: CGRect(x: -2.9, y: 3.8, width: 5.8, height: 7.2), transform: nil))
        Self.line(whiskers, 0.46)
        for l in [nose, mouth, oh] { face.addSublayer(l) }
        for l in [framesShade, frames] { Self.line(l, 2.3); glasses.addSublayer(l) }
        framesShade.strokeColor = CGColor(gray: 0, alpha: 0.34)
        framesShade.position = CGPoint(x: -0.7 * Self.unit, y: 1.8 * Self.unit)

        head.addSublayer(ruff); head.addSublayer(coat)
        for f in flaps { coat.addSublayer(f.under); head.addSublayer(f.skin); head.addSublayer(f.edge) }
        for e in eyes { head.addSublayer(e.well); head.addSublayer(e.clip); head.addSublayer(e.lash) }
        for l in [face, whiskers, glasses] as [CALayer] { head.addSublayer(l) }

        // The arms stay inside the window; a paw does once it is over the edge.
        let inside = CALayer()
        room.path = CGPath(roundedRect: CGRect(x: 0, y: -40, width: 880, height: FirstRunCat.edge + 40), cornerWidth: 12, cornerHeight: 12, transform: nil)
        inside.mask = room
        paws.addSublayer(inside)
        for a in arms { inside.addSublayer(a.root) }
        for h in hands { paws.addSublayer(h.cut); paws.addSublayer(h.root) }

        for l in [ruff, patch, chin, stripes, oh, glasses] as [CALayer] { l.opacity = 0 }
    }

    // MARK: helpers

    private static func lay(_ l: CALayer, _ r: CGRect) {
        let q = r.applying(CGAffineTransform(scaleX: unit, y: unit))
        (l.anchorPoint, l.bounds, l.position) = (.zero, q, q.origin)      // so what is in it keeps the kitten's own places
    }
    private static func skin(_ g: CAGradientLayer) {
        g.type = .radial
        lay(g, CGRect(x: -84, y: -140, width: 208, height: 208))
        (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
    }
    private static func line(_ l: CAShapeLayer, _ w: CGFloat) { l.fillColor = nil; l.lineWidth = w * unit; l.lineCap = .round }
    private static func scaled(_ p: CGPath) -> CGPath { var t = CGAffineTransform(scaleX: unit, y: unit); return p.copy(using: &t) ?? p }

    /// A drawing's path, in units: M L H V C Q Z with absolute places.
    static func path(_ d: String) -> CGPath {
        let p = CGMutablePath()
        var nums: [CGFloat] = [], word = "", op: Character = "M"
        func number() { if let v = Double(word) { nums.append(CGFloat(v)) }; word = "" }
        func draw() {
            var i = 0
            func pt() -> CGPoint { i += 2; return CGPoint(x: nums[i - 2], y: nums[i - 1]) }
            switch op {
            case "M": p.move(to: pt())
            case "L": while i + 1 < nums.count { p.addLine(to: pt()) }
            case "H": p.addLine(to: CGPoint(x: nums[0], y: p.currentPoint.y))
            case "V": p.addLine(to: CGPoint(x: p.currentPoint.x, y: nums[0]))
            case "Q": while i + 3 < nums.count { let c = pt(); p.addQuadCurve(to: pt(), control: c) }
            case "C": while i + 5 < nums.count { let a = pt(), b = pt(); p.addCurve(to: pt(), control1: a, control2: b) }
            default: p.closeSubpath()
            }
            nums = []
        }
        var begun = false
        for c in d {
            if c.isLetter { number(); if begun { draw() }; op = c; begun = true }
            else if c == " " { number() }
            else if c == "-" { number(); word = "-" }
            else { word.append(c) }
        }
        number(); draw()
        return scaled(p)
    }

    /// A line to the corner `p` between `a` and `b`, rounded with a true arc.
    private static func round(_ out: CGMutablePath, _ a: CGPoint, _ p: CGPoint, _ b: CGPoint, _ r: CGFloat) {
        let la = max(0.001, hypot(a.x - p.x, a.y - p.y)), lb = max(0.001, hypot(b.x - p.x, b.y - p.y))
        let u = CGPoint(x: (a.x - p.x) / la, y: (a.y - p.y) / la), v = CGPoint(x: (b.x - p.x) / lb, y: (b.y - p.y) / lb)
        let half = acos(min(1, max(-1, u.x * v.x + u.y * v.y))) / 2, d = min(r / tan(half), la * 0.62, lb * 0.62)
        let from = CGPoint(x: p.x + u.x * d, y: p.y + u.y * d)
        if out.isEmpty { out.move(to: from) } else { out.addLine(to: from) }
        out.addArc(tangent1End: p, tangent2End: b, radius: d * tan(half))
    }
    private static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: mix(a.x, b.x, t), y: mix(a.y, b.y, t)) }
    private static func held(_ v: CGFloat, _ a: CGFloat = 0, _ b: CGFloat = 1) -> CGFloat { min(b, max(a, v)) }

    // MARK: colors

    struct Colors {
        var fur: [CGColor], paw: [CGColor], hollow: CGColor, hollowEnd: CGColor, lit: CGFloat, soft: CGFloat, low: CGFloat, nose: CGColor, hair: CGColor
        var lash: CGColor, stripe: CGColor, pearl: [CGColor], frame: CGColor, well: CGColor, pawLine: CGColor, pawCast: CGFloat, cast: Float
        static func of(dark: Bool) -> Colors {
            let g = FirstRunSceneView.gray
            return dark
                ? Colors(fur: [g(0xB3B3B9, 1), g(0x8A8A90, 1), g(0x66666C, 1), g(0x424247, 1)], paw: [g(0xB9B9BF, 1), g(0x85858B, 1), g(0x5A5A60, 1)], hollow: g(0x5B5B61, 1), hollowEnd: g(0x808086, 0),
                         lit: 0.8, soft: 0.2, low: 0.42, nose: g(0x3B3B40, 1), hair: g(0xFFFFFF, 0.6), lash: g(0xFAFAFA, 1), stripe: g(0x46464B, 1), pearl: [g(0xFFFFFF, 1), g(0xC9C9CE, 1)],
                         frame: g(0x1A1A1B, 1), well: g(0, 0.42), pawLine: g(0, 0.42), pawCast: 0.6, cast: 0.8)
                : Colors(fur: [g(0x4E4E51, 1), g(0x363639, 1), g(0x222224, 1), g(0x121213, 1)], paw: [g(0x58585C, 1), g(0x2B2B2D, 1), g(0x151516, 1)], hollow: g(0x77777C, 1), hollowEnd: g(0x3A3A3D, 0),
                         lit: 0.6, soft: 0.13, low: 0.5, nose: g(0x6A6A6F, 1), hair: g(0xFFFFFF, 0.5), lash: g(0xF4F4F5, 1), stripe: g(0x68686D, 1), pearl: [g(0xFFFFFF, 1), g(0xCFCFD3, 1)],
                         frame: g(0xF0F0F1, 1), well: g(0, 0.55), pawLine: g(0, 0.6), pawCast: 0.4, cast: 0.34)
        }
    }
    private var colors = Colors.of(dark: false)
    private var worn: FirstRunCat.Wear?

    func paint(dark: Bool, shadow: CGImage?) {
        let c = Colors.of(dark: dark), white = { CGColor(gray: 1, alpha: $0) }, black = { CGColor(gray: 0, alpha: $0) }
        colors = c
        cast.contents = shadow
        cast.opacity = c.cast
        for g in [fur, ruff] + eyes.map(\.lid) { g.colors = c.fur; g.locations = [0, 0.26, 0.62, 1] }
        tail.colors = [c.fur[3], c.fur[2], c.fur[1]]; tail.locations = [0, 0.55, 1]
        for l in tailLight { l.strokeColor = white(c.lit * 0.025) }
        back.fillColor = c.fur[3]
        for g in hollows { g.colors = [c.hollow, c.hollowEnd] }
        brow.colors = [white(c.soft), white(0)]
        for g in [patch, chin] { g.colors = c.pearl }
        stripes.strokeColor = c.stripe
        low.colors = [black(0), black(c.low)]
        light.colors = [white(0), white(0.12), white(c.lit)]; light.locations = [0, 0.45, 1]
        for f in flaps { f.skin.colors = [c.fur[0], c.fur[1]]; f.edge.strokeColor = white(c.lit * 0.28) }
        for l in [nose, oh] { l.fillColor = c.nose }
        mouth.strokeColor = c.nose
        whiskers.strokeColor = c.hair
        frames.strokeColor = c.frame
        for e in eyes { e.well.fillColor = c.well; e.lash.strokeColor = c.lash }
        for a in arms { a.paint(c) }
        for h in hands { h.paint(c) }
        rightEye()
    }

    /// On the pearl patch the right eye has a pearl lid and a dark line.
    private func rightEye() {
        let on = worn == .patch
        eyes[1].lid.colors = on ? [CGColor](repeating: colors.pearl[1], count: 4) : colors.fur
        eyes[1].lash.strokeColor = on ? colors.fur[3] : colors.lash
    }

    // MARK: moving

    /// Everything to where the kitten is now. Called inside a transaction without animations.
    func draw(_ cat: FirstRunCat) {
        let u = Self.unit, x = cat.x.at, y = cat.y.at, yaw = cat.yaw.at, pit = cat.pitch.at, roll = (cat.tilt.at + yaw * 2.4) * .pi / 180
        let turn = CGAffineTransform(rotationAngle: roll)
        head.position = CGPoint(x: x, y: y)
        head.setAffineTransform(CGAffineTransform(scaleX: 1 + cat.ruff.at * 0.03, y: 1).concatenating(turn))
        body.position = CGPoint(x: x - yaw * 5, y: y + 4)
        cast.position = CGPoint(x: x - 40, y: y + 54)
        cast.setAffineTransform(turn)

        // The outline: chin, cheek, ear, forehead, ear, cheek.
        struct Ear { var k: CGFloat, turn: CGFloat, fold: CGFloat, top: CGPoint, tip: CGPoint, r: CGFloat, a: CGPoint, b: CGPoint }
        let ears = [0, 1].map { i -> Ear in
            let k: CGFloat = i == 0 ? -1 : 1, t = cat.ears[i].at + yaw * 0.32, f = cat.folds[i].at
            let top = CGPoint(x: k * 30 + t * 6.5, y: -52 - cat.perk.at * 4.2 + abs(t) * 1.4 + pit * 1.6)
            return Ear(k: k, turn: t, fold: f, top: top, tip: Self.mix(top, CGPoint(x: k * 27 + t * 2, y: -40), Self.held(f, 0, 1.15)), r: Self.mix(5, 9, Self.held(f)),
                       a: CGPoint(x: k * 33.5 + t * 1.6, y: -25), b: CGPoint(x: k * 9.5 + t * 2.2 + yaw * 1.2, y: -31 - pit * 0.8))
        }
        let l = ears[0], r = ears[1], cl = -47 + yaw * 1.6, cr = 47 + yaw * 1.6, cx = yaw * 4
        func lead(_ e: Ear) -> CGPoint {
            let d = max(0.001, hypot(e.tip.x - e.a.x, e.tip.y - e.a.y))
            return CGPoint(x: e.a.x - (e.tip.x - e.a.x) / d * 11, y: e.a.y - (e.tip.y - e.a.y) / d * 11)
        }
        let o = CGMutablePath()
        o.move(to: CGPoint(x: cx, y: 46))
        o.addCurve(to: CGPoint(x: cl, y: 13), control1: CGPoint(x: cx - 25, y: 46), control2: CGPoint(x: cl, y: 36))
        o.addCurve(to: l.a, control1: CGPoint(x: cl, y: 1), control2: lead(l))
        Self.round(o, l.a, l.tip, l.b, l.r); Self.round(o, l.tip, l.b, r.b, 15); Self.round(o, l.b, r.b, r.tip, 15); Self.round(o, r.b, r.tip, r.a, r.r)
        o.addLine(to: r.a)
        o.addCurve(to: CGPoint(x: cr, y: 13), control1: lead(r), control2: CGPoint(x: cr, y: 1))
        o.addCurve(to: CGPoint(x: cx, y: 46), control1: CGPoint(x: cr, y: 36), control2: CGPoint(x: cx + 25, y: 46))
        o.closeSubpath()
        let edge = Self.scaled(o)
        outline.path = edge
        for s in rims { s.path = edge }

        for (i, e) in ears.enumerated() {
            // The hollow of the ear slides against the way the ear turns.
            let g = CGPoint(x: (e.tip.x + e.a.x + e.b.x) / 3 - e.turn * 1.2 - e.k * 0.8, y: -32)
            let p0 = CGPoint(x: Self.mix(Self.mix(e.a, g, 0.36).x, g.x, 0.05), y: -20), p1 = CGPoint(x: Self.mix(Self.mix(e.b, g, 0.36).x, g.x, 0.05), y: -20)
            let h = CGMutablePath()
            h.move(to: p0); Self.round(h, p0, Self.mix(e.tip, g, 0.3), p1, 2.6); h.addLine(to: p1); h.closeSubpath()
            hollowShapes[i].path = Self.scaled(h)
            hollows[i].opacity = Float(Self.held(1 - e.fold * 1.6))
            hollows[i].isHidden = e.fold > 0.62

            let f = Self.held(e.fold, 0, 1.12), gone = f <= 0.02
            for s in [flaps[i].under, flaps[i].skin, flaps[i].edge] as [CALayer] { s.isHidden = gone; s.opacity = Float(Self.held(f * 2.4)) }
            guard !gone else { continue }
            // The tip hangs over the fold: along the fold it has no line, there it is one with the ear.
            let a = CGPoint(x: e.k * 32.4 + e.turn, y: -32.5), b = CGPoint(x: e.k * 16.5 + e.turn * 1.6, y: -35.6), t = Self.mix(e.top, CGPoint(x: e.k * 31.5 + e.turn * 3, y: -14.5), f)
            let line = CGMutablePath()
            line.move(to: a); Self.round(line, a, t, b, 3.4); line.addLine(to: b)
            guard let p = line.mutableCopy() else { continue }
            p.addCurve(to: a, control1: CGPoint(x: e.k * 21 + e.turn * 1.4, y: -40.5), control2: CGPoint(x: e.k * 30.5 + e.turn, y: -40.5))
            p.closeSubpath()
            flaps[i].shape(Self.scaled(p), line: Self.scaled(line))
        }

        for (i, e) in eyes.enumerated() { e.draw(cat, i) }

        // What it wears comes and goes softly.
        if worn != cat.wearing {
            worn = cat.wearing
            CATransaction.begin()
            CATransaction.setDisableActions(cat.calm)
            CATransaction.setAnimationDuration(0.22)
            for (l, w) in [(ruff, .ruff), (patch, .patch), (chin, .chin), (stripes, .stripes), (oh, .surprise), (glasses, .glasses)] as [(CALayer, FirstRunCat.Wear)] { l.opacity = worn == w ? 1 : 0 }
            mouth.opacity = worn == .surprise ? 0 : 1
            CATransaction.commit()
            rightEye()
        }
        glasses.position = CGPoint(x: 0, y: (pit * 4 + cat.glasses.at) * u)
        glasses.isHidden = cat.glasses.at < -33.9
        if !glasses.isHidden {
            let p = CGMutablePath()
            for i in 0...1 { p.addEllipse(in: CGRect(x: Eye.middle(yaw, i) - 14.9, y: -14.9, width: 29.8, height: 29.8)) }
            for s in [frames, framesShade] { s.path = Self.scaled(p) }
        }
        ruff.isHidden = cat.ruff.at < 0.005 && worn != .ruff
        ruffShape.setAffineTransform(CGAffineTransform(scaleX: Self.mix(0.86, 1, cat.ruff.at), y: Self.mix(0.86, 1, cat.ruff.at)))

        let nx = yaw * 9, ny = 16.5 + pit * 5, lift = cat.perk.at * 2 - pit * 2, wag = cat.yaw.speed * -0.9
        face.position = CGPoint(x: nx * u, y: ny * u)
        let w = CGMutablePath()
        for k in [-1, 1] as [CGFloat] {
            for (i, q) in [1, 4.4].enumerated() {
                let n = CGFloat(i)
                w.move(to: CGPoint(x: nx + k * 13, y: ny + q))
                w.addQuadCurve(to: CGPoint(x: k * 50 + wag, y: ny - 1 + n * 12 - lift * 1.5), control: CGPoint(x: nx * 0.7 + k * 30, y: ny - 3 + n * 5 - lift))
            }
        }
        whiskers.path = Self.scaled(w)

        // The tail stands up behind the back and hooks over.
        let T = cat.tail.at, s = cat.sway.at, X = Self.mix(-38, -50.5, Self.held(T * 1.4)), Y = Self.mix(78, -42, T)
        let hidden = T < 0.01
        for l in [tail] + tailLight as [CALayer] { l.isHidden = hidden }
        if !hidden {
            let t = CGMutablePath()
            t.move(to: CGPoint(x: -30, y: Y + 110))
            t.addCurve(to: CGPoint(x: X - 1 + s, y: Y + 30), control1: CGPoint(x: -40, y: Y + 90), control2: CGPoint(x: X - 1, y: Y + 62))
            t.addCurve(to: CGPoint(x: X - 0.4 + s * 3, y: Y + 4), control1: CGPoint(x: X - 1 + s * 1.6, y: Y + 20), control2: CGPoint(x: X - 0.6 + s * 2.4, y: Y + 12))
            t.addCurve(to: CGPoint(x: X + 10.6 + s * 5, y: Y + 0.5), control1: CGPoint(x: X + s * 4, y: Y - 7), control2: CGPoint(x: X + 10 + s * 5, y: Y - 8))
            tailLine.path = Self.scaled(t)
            var by = CGAffineTransform(translationX: 1.7 * u, y: -0.6 * u)
            let lit = tailLine.path?.copy(using: &by)
            for l in tailLight { l.path = lit }
        }

        for i in 0...1 {
            let p = cat.paws[i], at = CGPoint(x: p.x.at, y: FirstRunCat.edge + p.y.at)
            hands[i].draw(at: at, tilt: p.tilt.at, out: p.isOut, room: room.path)
            arms[i].draw(from: CGPoint(x: x + (i == 0 ? -78 : 78), y: 640), to: CGPoint(x: at.x, y: at.y - 4), shown: abs(p.y.at) > 20 && p.y.at < 60)
        }
    }

    // MARK: - An ear that hangs

    private final class Flap {
        let under = CAShapeLayer(), skin = CAGradientLayer(), edge = CAShapeLayer(), cut = CAShapeLayer()
        init() {
            lay(skin, CGRect(x: -50, y: -60, width: 100, height: 60))
            (skin.startPoint, skin.endPoint) = (CGPoint(x: 0.5, y: 20.0 / 60), CGPoint(x: 0.5, y: 48.0 / 60))
            skin.mask = cut
            line(edge, 0.7)
            under.fillColor = CGColor(gray: 0, alpha: 0.3)
            under.position = CGPoint(x: -1.2 * unit, y: 2.2 * unit)
        }
        func shape(_ p: CGPath, line: CGPath) { under.path = p; cut.path = p; edge.path = line }
    }

    // MARK: - An eye

    private final class Eye {
        /// The dark ring around it, what its round shape cuts, and the line of a shut one.
        let well = CAShapeLayer(), clip = CALayer(), lash = CAShapeLayer(), lid = CAGradientLayer()
        private let cut = CAShapeLayer(), iris = CAGradientLayer(), pupil = CALayer(), shade = CAGradientLayer(), glint = CALayer(), glow = CALayer(), lidShape = CAShapeLayer()

        init() {
            let g = FirstRunSceneView.gray
            clip.mask = cut
            iris.type = .radial
            (iris.startPoint, iris.endPoint) = (CGPoint(x: 0.5, y: 0.62), CGPoint(x: 1.06, y: 1.18))
            iris.colors = [g(0xFFD07A, 1), g(0xFFC04D, 1), g(0xF3A72E, 1), g(0xC97F16, 1)]
            iris.locations = [0, 0.62, 0.9, 1]
            shade.colors = [g(0x3A1F00, 0.5), g(0x3A1F00, 0)]
            shade.locations = [0, 0.38]
            pupil.backgroundColor = g(0x141415, 1)
            for (l, r, a) in [(glint, 2.5, 1), (glow, 1.1, 0.45)] as [(CALayer, CGFloat, CGFloat)] {
                l.bounds = CGRect(x: 0, y: 0, width: r * 2 * unit, height: r * 2 * unit)
                l.cornerRadius = r * unit
                l.backgroundColor = CGColor(gray: 1, alpha: a)
            }
            skin(lid)
            lid.mask = lidShape
            line(lash, 2.8)
            for l in [iris, pupil, shade, glint, glow, lid] as [CALayer] { clip.addSublayer(l) }
        }

        static func middle(_ yaw: CGFloat, _ i: Int) -> CGFloat {
            let k: CGFloat = i == 0 ? -1 : 1
            return k * 16.5 + yaw * 6.4 - (k * yaw > 0 ? yaw * 1.2 : 0)
        }

        func draw(_ cat: FirstRunCat, _ i: Int) {
            let u = unit, yaw = cat.yaw.at, k: CGFloat = i == 0 ? -1 : 1, R = 12.5 * cat.size.at
            let rx = R * (1 - 0.13 * max(0, k * yaw)), cx = Eye.middle(yaw, i), cy = cat.pitch.at * 4
            func ellipse(_ a: CGFloat, _ b: CGFloat, _ dy: CGFloat = 0) -> CGRect { CGRect(x: (cx - a) * u, y: (cy + dy - b) * u, width: a * 2 * u, height: b * 2 * u) }
            let c = cat.shut(i), ball = ellipse(rx, R)
            well.path = CGPath(ellipseIn: ellipse(rx + 1.1, R + 1.2, 0.3), transform: nil)
            well.opacity = Float(1 - FirstRunCat.ease((c - 0.5) / 0.5))
            cut.path = CGPath(ellipseIn: ball, transform: nil)
            iris.frame = ball; shade.frame = ball
            let ex = cat.eyeX.at, ey = cat.eyeY.at, w = 13.2 * cat.wide.at * (rx / R), h = 18 * mix(1, cat.wide.at, 0.4) * cat.size.at
            pupil.bounds = CGRect(x: 0, y: 0, width: w * u, height: h * u)
            pupil.cornerRadius = w * u / 2
            pupil.position = CGPoint(x: (cx + ex * 3.7) * u, y: (cy + ey * 3.4) * u)
            glint.position = CGPoint(x: (cx + 3 + ex * 2.6) * u, y: (cy - 4.4 + ey * 2.2) * u)
            glow.position = CGPoint(x: (cx - 3.6 + ex * 2.6) * u, y: (cy + 5.4 + ey * 2.2) * u)

            // Two lids of its own fur meet a little under the middle and leave one line.
            for l in [iris, pupil, shade, glint, glow] as [CALayer] { l.isHidden = c > 0.882 }
            lid.isHidden = c < 0.001
            lash.isHidden = c < 0.8
            guard c >= 0.001 else { return }
            let bend = cat.bend[i], meet = cy + (bend > 0 ? 1 : 3.4), sag = 5.4 * bend, m = min(1, c / 0.88), l = cx - rx - 1, r = cx + rx + 1
            let upper = mix(cy - R - 5, meet, m), lower = mix(cy + R + 7, meet, FirstRunCat.ease((m - 0.12) / 0.88)), q = mix(-8.5, sag, pow(m, 2.2)) * 2, Q = mix(3, sag, m) * 2
            let p = CGMutablePath()
            for (y0, y1, d) in [(cy - R - 2, upper, q), (cy + R + 2, lower, Q)] {
                p.move(to: CGPoint(x: l, y: y0)); p.addLine(to: CGPoint(x: r, y: y0)); p.addLine(to: CGPoint(x: r, y: y1))
                p.addQuadCurve(to: CGPoint(x: l, y: y1), control: CGPoint(x: cx, y: y1 + d)); p.closeSubpath()
            }
            lidShape.path = scaled(p)
            let z = FirstRunCat.ease((c - 0.8) / 0.2), a = 9.5 * (0.7 + 0.3 * z) * (rx / R), s = CGMutablePath()
            s.move(to: CGPoint(x: cx - a, y: meet)); s.addQuadCurve(to: CGPoint(x: cx + a, y: meet), control: CGPoint(x: cx, y: meet + sag * 2))
            lash.path = scaled(s)
            lash.lineWidth = 2.8 * z * u
            lash.opacity = Float(z)
        }
    }

    // MARK: - A paw, and the arm behind it while it is up

    private final class Hand {
        let root = CALayer(), cut = CALayer()
        private let shadow = CAGradientLayer(), skin = CAGradientLayer(), light = CAShapeLayer(), toes = CAShapeLayer()
        private var out: Bool?

        init() {
            shadow.type = .radial
            lay(shadow, CGRect(x: -19.4, y: -13, width: 34, height: 28))
            (shadow.startPoint, shadow.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
            lay(skin, CGRect(x: -20, y: -20, width: 40, height: 40))
            (skin.startPoint, skin.endPoint) = (CGPoint(x: 0.6, y: 0.2), CGPoint(x: 0.45, y: 0.725))
            let m = CAShapeLayer()
            m.path = path("M-11 -3C-11 -9.6 -7 -12 0 -12C7 -12 11 -9.6 11 -3V1.6C11.9 7.6 5.6 9.6 3.8 6.6C3.4 10.2 -3.4 10.2 -3.8 6.6C-5.6 9.6 -11.9 7.6 -11 1.6Z")
            skin.mask = m
            light.path = path("M-9.4 -6C-8 -10.4 -3 -11.4 0 -11.4C4 -11.4 9 -10 10.2 -4.4")
            line(light, 0.8)
            toes.path = path("M3.8 6.6C4.1 5 4 3.2 3.6 1.8M-3.8 6.6C-4.1 5 -4 3.2 -3.6 1.8")
            line(toes, 1.1)
            for l in [shadow, skin, light, toes] as [CALayer] { root.addSublayer(l) }
        }
        func paint(_ c: Colors) {
            shadow.colors = [CGColor(gray: 0, alpha: c.pawCast), CGColor(gray: 0, alpha: c.pawCast * 0.5), CGColor(gray: 0, alpha: 0)]
            shadow.locations = [0, 0.5, 1]
            skin.colors = c.paw
            skin.locations = [0, 0.42, 1]
            light.strokeColor = CGColor(gray: 1, alpha: c.lit * 0.36)
            toes.strokeColor = c.pawLine
        }
        /// Behind the edge the window cuts it; over it, nothing does.
        func draw(at p: CGPoint, tilt: CGFloat, out now: Bool, room: CGPath?) {
            if out != now {
                out = now
                if now { cut.mask = nil; cut.superlayer?.insertSublayer(root, above: cut) } else {
                    let m = CAShapeLayer()
                    m.path = room
                    cut.mask = m
                    cut.addSublayer(root)
                }
            }
            root.position = p
            root.setAffineTransform(CGAffineTransform(rotationAngle: tilt * .pi / 180))
        }
    }

    private final class Arm {
        let root = CALayer()
        private let dim = (0..<4).map { _ in CAShapeLayer() }, skin = CAShapeLayer(), lit = (0..<4).map { _ in CAShapeLayer() }
        init() {
            for (l, w) in zip(dim, [84, 72, 60, 50] as [CGFloat]) { l.lineWidth = w; l.strokeColor = CGColor(gray: 0, alpha: 0.13); l.position = CGPoint(x: -6, y: 3) }
            skin.lineWidth = 60
            for (l, w) in zip(lit, [38, 26, 18, 8] as [CGFloat]) { l.lineWidth = w; l.position = CGPoint(x: 9, y: 0) }
            for l in dim + [skin] + lit { l.fillColor = nil; l.lineCap = .round; root.addSublayer(l) }
        }
        func paint(_ c: Colors) {
            skin.strokeColor = c.fur[2]
            for l in lit { l.strokeColor = c.paw[0].copy(alpha: 0.2) }
        }
        func draw(from a: CGPoint, to b: CGPoint, shown: Bool) {
            root.isHidden = !shown
            guard shown else { return }
            let p = CGMutablePath()
            p.move(to: a)
            p.addQuadCurve(to: b, control: CGPoint(x: mix(a.x, b.x, 0.35), y: mix(600, b.y, 0.55)))
            for l in dim + [skin] + lit { l.path = p }
        }
    }
}
