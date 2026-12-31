import AppKit

/// The brand's three pages, large, at the left of the first run (docs/quiet/SPEC.md, First run). Before anything is asked they look as on the
/// app's icon. Then the front one becomes your card: your name is written on it as you type, your face stands on it, and it has a line for
/// each agent that works with you. All of it is Core Animation; what moves by itself runs in the render server.
@MainActor
final class FirstRunPages {
    enum Moment: Int, CaseIterable { case name, face, agents, ready, agree }

    /// What stands on them.
    struct Card: Equatable {
        var moment = Moment.name
        /// Before anything is asked.
        var hello = false
        /// The button was pressed there: every page is written once more.
        var woken = false
        var name = "", face: String?
        var connected = [false, false, false]
        /// A sign-in is open in the browser.
        var waiting = false
        /// They look as on the icon, not as your card.
        var plain: Bool { hello || moment == .agree }
    }

    static let page = CGSize(width: 196, height: 240)
    /// The foot of the pages, about which they fan out.
    static let foot = CGPoint(x: 226, y: 406)
    private static let inset: CGFloat = 26

    let root = CALayer(), breath = CALayer()
    private let back = [CAGradientLayer(), CAGradientLayer()], front = CAGradientLayer()
    private let mark = CALayer(), card = CALayer()
    private let disc = CALayer(), face = CALayer(), words = CALayer(), caret = CALayer()
    private var bars: [CALayer] = [], rows: [CALayer] = [], behind: [[CALayer]] = []
    private(set) var shown: Card?
    private(set) var here = false
    private var dark = false, scale: CGFloat = 2
    var calm = false

    init() {
        root.addSublayer(breath)
        for p in back + [front] {
            p.bounds = CGRect(origin: .zero, size: Self.page)
            p.anchorPoint = CGPoint(x: 0.5, y: 1)
            p.position = Self.foot
            (p.cornerRadius, p.cornerCurve) = (34, .continuous)
            (p.startPoint, p.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
            p.shadowPath = CGPath(roundedRect: p.bounds, cornerWidth: 34, cornerHeight: 34, transform: nil)
            (p.shadowRadius, p.shadowOffset) = (17, CGSize(width: 0, height: 11))
            breath.addSublayer(p)
        }
        func bar(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ tall: CGFloat, in l: CALayer) -> CALayer {
            let b = CALayer()
            b.anchorPoint = CGPoint(x: 0, y: 0.5)
            b.bounds = CGRect(x: 0, y: 0, width: wide, height: tall)
            b.position = CGPoint(x: x, y: y)
            b.cornerRadius = tall / 2
            l.addSublayer(b)
            return b
        }
        for p in back { behind.append([(53, 130), (95, 91), (137, 110)].map { bar(33, CGFloat($0.0), CGFloat($0.1), 19, in: p) }) }
        for g in [mark, card] { g.frame = front.bounds; front.addSublayer(g) }
        bars = [(53, 130), (95, 91), (137, 110), (179, 62)].map { bar(33, CGFloat($0.0), CGFloat($0.1), 19, in: mark) }
        disc.frame = CGRect(x: Self.inset, y: Self.inset, width: 76, height: 76)
        disc.cornerRadius = 38
        face.frame = disc.bounds.insetBy(dx: 7, dy: 7)
        disc.addSublayer(face)
        words.anchorPoint = .zero
        words.position = CGPoint(x: Self.inset, y: 116)
        caret.bounds = CGRect(x: 0, y: 0, width: 3, height: 26)
        caret.cornerRadius = 1.5
        for l in [disc, words, caret] { card.addSublayer(l) }
        rows = [(176, 118), (194, 84), (212, 102)].map { bar(Self.inset, CGFloat($0.0), CGFloat($0.1), 9, in: card) }
        root.isHidden = true
    }

    // MARK: colors

    private static func color(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { FirstRunSceneView.gray(h, a) }
    private var cream: CGColor { Self.color(0xFFF1E1) }
    private var amber: CGColor { Self.color(0xFFB63D) }

    func paint(dark: Bool, scale: CGFloat) {
        (self.dark, self.scale) = (dark, scale)
        back[0].colors = [Self.color(0xFFF9F0), Self.color(0xFFE0C2)]
        back[1].colors = [Self.color(0xFF9A54), Self.color(0xEC6B35)]
        front.colors = dark ? [Self.color(0x57384A), Self.color(0x2E1A26)] : [Self.color(0x3B252C), Self.color(0x1F1115)]
        for p in back + [front] {
            (p.shadowColor, p.shadowOpacity) = (dark ? CGColor(gray: 0, alpha: 1) : Self.color(0x4A1026), dark ? 0.5 : 0.3)
        }
        (front.borderColor, front.borderWidth) = (CGColor(gray: 1, alpha: dark ? 0.14 : 0.06), 1)
        for (page, ink) in zip(behind, [Self.color(0xB0704F, 0.5), Self.color(0x7A2A12, 0.5)]) { page.forEach { $0.backgroundColor = ink } }
        caret.backgroundColor = amber
        if let shown { fill(shown) }
    }

    // MARK: what stands on them

    /// The name as it fits on the card, and how wide it is.
    static func fit(_ name: String) -> (font: NSFont, words: String, wide: CGFloat) {
        let room = page.width - 2 * inset - 6
        func wide(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }
        for size in stride(from: 26 as CGFloat, through: 16, by: -2) {
            let f = NSFont.systemFont(ofSize: size, weight: .semibold), w = wide(name, f)
            if w <= room { return (f, name, w) }
        }
        let f = NSFont.systemFont(ofSize: 16, weight: .semibold)
        var s = name
        while !s.isEmpty, wide(s + "…", f) > room { s.removeLast() }
        s = s.trimmed + "…"
        return (f, s, wide(s, f))
    }

    private func fill(_ c: Card) {
        mark.opacity = c.plain ? 1 : 0
        card.opacity = c.plain ? 0 : 1
        for (i, b) in bars.enumerated() { b.backgroundColor = i == bars.count - 1 ? amber : cream.copy(alpha: 0.92) }
        // Your face, from the moment it is asked for.
        let faced = c.moment.rawValue >= Moment.face.rawValue ? c.face : nil
        disc.backgroundColor = faced == nil ? cream.copy(alpha: 0.12) : cream
        face.contents = faced.flatMap(YouFace.named).flatMap { Self.drawn($0, scale: scale) }
        face.contentsScale = scale
        // Your name, and the caret after it while it is typed.
        let n = Self.fit(c.name.trimmed), tall = ceil(n.font.ascender - n.font.descender), ink = NSColor(cgColor: cream) ?? .white
        words.bounds = CGRect(x: 0, y: 0, width: max(1, n.wide), height: tall)
        words.position = CGPoint(x: Self.inset, y: 133 - tall / 2)
        words.contentsScale = scale
        words.contents = n.words.isEmpty || n.words == "…" ? nil : NSImage(size: words.bounds.size, flipped: true) { r in
            (n.words as NSString).draw(in: r, withAttributes: [.font: n.font, .foregroundColor: ink])
            return true
        }.layerContents(forContentsScale: scale)
        caret.position = CGPoint(x: Self.inset + (c.name.trimmed.isEmpty ? 1.5 : n.wide + 5), y: 133)
        caret.opacity = c.moment == .name ? 1 : 0
        for (i, r) in rows.enumerated() {
            let on = c.moment == .ready || c.connected.indices.contains(i) && c.connected[i]
            r.backgroundColor = on ? (c.moment == .ready && i < rows.count - 1 ? cream.copy(alpha: 0.85) : amber) : cream.copy(alpha: 0.2)
        }
    }

    private static func drawn(_ f: YouFace, scale: CGFloat) -> Any? {
        guard let i = f.image else { return nil }
        return NSImage(size: NSSize(width: 62, height: 62), flipped: false) { r in
            i.draw(in: r)
            Brand.ink.set()
            r.fill(using: .sourceAtop)
            return true
        }.layerContents(forContentsScale: scale)
    }

    /// How far the pages behind stand out at each side: further when it is about who works with you.
    static func fan(_ c: Card) -> (turn: CGFloat, out: CGFloat) { c.plain ? (13, 47) : c.moment == .agents ? (14.5, 48) : c.moment == .ready ? (14, 50) : (10, 38) }

    private func spread(_ c: Card) {
        let f = Self.fan(c)
        for (i, p) in back.enumerated() {
            let side: CGFloat = i == 0 ? -1 : 1
            p.transform = CATransform3DRotate(CATransform3DMakeTranslation(side * f.out, 3, 0), side * f.turn * .pi / 180, 0, 0, 1)
        }
    }

    // MARK: from one thing to the next

    func show(_ c: Card) {
        let was = shown
        shown = c
        guard c != was || !here else { return }
        quietly { fill(c); if was == nil { spread(c) } }
        if !here { come() }
        guard let was else { return }
        if Self.fan(c) != Self.fan(was) { moved(0.55) { spread(c) } }
        guard !calm else { return }
        if c.woken, !was.woken { write(bars, each: 0.14); behind.forEach { write($0, each: 0.17) } }
        if c.plain != was.plain { for g in [mark, card] { fade(g) } }
        if c.face != was.face || c.moment != was.moment, c.moment == .face { pop(disc) }
        if c.moment == .ready, was.moment != .ready { write(rows, each: 0.16); behind.forEach { write($0, each: 0.2) } }
        else { for (i, r) in rows.enumerated() where c.connected[i] && !was.connected[i] { write([r], each: 0) } }
        alive()
    }

    /// What goes on by itself while it can be seen: the caret, the line being written, and a sign-in that is waited for.
    func alive() {
        for l in [caret, bars[3]] + rows { l.removeAnimation(forKey: "alive") }
        guard here, !calm, let c = shown else { return }
        func blink(_ l: CALayer, _ secs: Double, _ low: CGFloat) {
            let a = CAKeyframeAnimation(keyPath: "opacity")
            (a.values, a.keyTimes, a.duration, a.repeatCount) = ([1, 1, low, low, 1], [0, 0.42, 0.52, 0.9, 1], secs, .infinity)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            l.add(a, forKey: "alive")
        }
        if c.plain { blink(bars[3], 1.7, 0.35) }
        else if c.moment == .name { blink(caret, 1.1, 0) }
        else if c.waiting { for (i, r) in rows.enumerated() where !c.connected[i] { blink(r, 1.4, 0.3) } }
    }
    func still() { for l in [caret, bars[3]] + rows { l.removeAnimation(forKey: "alive") } }

    private func come() {
        here = true
        root.removeAnimation(forKey: "leave")
        quietly { root.isHidden = false; root.opacity = 1 }
        defer { alive() }
        guard !calm else { return }
        let a = CASpringAnimation(keyPath: "transform.translation.y")
        (a.fromValue, a.toValue, a.mass, a.stiffness, a.damping) = (460, 0, 1, 120, 17)
        a.duration = a.settlingDuration
        root.add(a, forKey: "come")
    }

    /// Down behind the window's edge, before the app comes.
    func leave() {
        guard here else { return }
        here = false
        still()
        guard !calm else { quietly { root.opacity = 0 }; return }
        let a = CABasicAnimation(keyPath: "transform.translation.y")
        (a.toValue, a.duration, a.fillMode, a.isRemovedOnCompletion) = (520, 0.4, .forwards, false)
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.6)
        root.add(a, forKey: "leave")
    }
    /// The window is gone: the next time it opens they come up again.
    func stop() {
        still()
        root.removeAllAnimations()
        quietly { root.isHidden = true }
        (here, shown) = (false, nil)
    }

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
    private func moved(_ secs: Double, _ change: () -> Void) {
        guard !calm else { quietly(change); return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(secs)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 1.3, 0.32, 1))
        change()
        CATransaction.commit()
    }
    private func fade(_ l: CALayer) {
        let a = CABasicAnimation(keyPath: "opacity")
        (a.fromValue, a.toValue, a.duration) = (1 - l.opacity, l.opacity, 0.3)
        l.add(a, forKey: "fade")
    }
    private func pop(_ l: CALayer) {
        let a = CASpringAnimation(keyPath: "transform.scale")
        (a.fromValue, a.toValue, a.mass, a.stiffness, a.damping) = (0.72, 1, 1, 260, 13)
        a.duration = a.settlingDuration
        l.add(a, forKey: "pop")
    }
    /// Lines written one after another, from their left end.
    private func write(_ lines: [CALayer], each: Double) {
        for (i, l) in lines.enumerated() {
            let a = CAKeyframeAnimation(keyPath: "bounds.size.width"), wide = l.bounds.width, whole = Double(i) * each + 0.34
            (a.values, a.duration) = ([0 as CGFloat, 0 as CGFloat, wide], whole)
            a.keyTimes = [0, NSNumber(value: Double(i) * each / whole), 1]
            a.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(controlPoints: 0.3, 0.8, 0.4, 1)]
            l.add(a, forKey: "write")
        }
    }

    // MARK: for the checks

    /// Where all three stand, turned as they are.
    var place: CGRect { (back + [front]).map { $0.convert($0.bounds, to: root) }.reduce(.null) { $0.union($1) } }
    var writesName: Bool { words.contents != nil }
    var hasFace: Bool { face.contents != nil }
    var lit: [Bool] { rows.map { $0.backgroundColor == amber } }
    var isPlain: Bool { mark.opacity == 1 && card.opacity == 0 }
    var moving: Int { ([caret, bars[3]] + rows).filter { $0.animation(forKey: "alive") != nil }.count }
}
