import AppKit

/// The first run's scene (docs/quiet/SPEC.md, First run): a wall in the brand's colors with the light of a window on it, and a kitten that
/// looks over the window's lower edge (FirstRunCat moves it, FirstRunCatLayers draws it). All of it is Core Animation
/// layers: the drifting light and the breathing run in the render server, a display link runs only while the kitten
/// moves, one timer waits for its next blink, and everything stops when nobody can see the window.
final class FirstRunSceneView: NSView {
    typealias Moment = FirstRunCat.Moment

    /// Set while pictures are taken: their window lies under the desktop's icons, where the system calls it unseen.
    /// The clock then only moves with `run`.
    static var alwaysSeen = false
    /// Everything at its end at once, as with Reduce Motion: for a still picture.
    static var still = false

    let cat = FirstRunCat()
    private let drawn = FirstRunCatLayers()
    private let field = CALayer(), lamp = CAGradientLayer(), panes = CALayer(), shade = CAGradientLayer(), grain = CALayer()
    private var dark: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = true
        // The brand's soft colors, their light side on the right, where the words are. Wider than the window: it drifts.
        field.frame = CGRect(x: -50, y: -40, width: 980, height: 640)
        field.contentsGravity = .resizeAspectFill
        field.transform = CATransform3DMakeScale(-1, 1, 1)
        for (l, r) in [(lamp, CGRect(x: 330, y: -330, width: 900, height: 760)), (shade, CGRect(x: -260, y: 170, width: 1000, height: 700))] {
            l.type = .radial
            (l.startPoint, l.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
            l.frame = r
        }
        panes.frame = Self.panesFrame
        grain.frame = CGRect(x: 0, y: 0, width: 880, height: 560)
        for l in [field, lamp, panes, shade, drawn.root, grain] { root.addSublayer(l) }
        calm()
        draw()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); dark = nil; paint() }

    // MARK: the room

    static func gray(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    /// The colors of light or dark. The window's light and the kitten's shadow are pictures, made once.
    private func paint() {
        let now = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard now != dark, window != nil, !closed else { return }
        dark = now
        quietly {
            field.contents = Brand.picture(now ? .meshNight : .meshDay)
            lamp.colors = (now ? [0.08, 0.03, 0] : [0.42, 0.18, 0]).map { CGColor(gray: 1, alpha: $0) }
            lamp.locations = [0, 0.46, 1]
            shade.colors = (now ? [0.42, 0.2, 0] : [0.15, 0.07, 0]).map { CGColor(gray: 0, alpha: $0) }
            shade.locations = [0, 0.5, 1]
            panes.contents = Self.windowLight
            panes.opacity = now ? 0.05 : 0.3
            grain.backgroundColor = Self.grain(window?.backingScaleFactor ?? 2, dark: now).map { NSColor(patternImage: $0).cgColor }
            drawn.paint(dark: now, shadow: Self.shadow)
        }
        draw()
    }

    private static let panesFrame = CGRect(x: -40, y: -60, width: 960, height: 660)

    /// A picture at half the size, which is plenty for what is blurred. `blur` as SVG has it, in points.
    private static func blurred(_ box: CGRect, _ shapes: [CGPath], blur: CGFloat, falls: Bool) -> CGImage? {
        let s: CGFloat = 0.5, far: CGFloat = 4000
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: Int(box.width * s), height: Int(box.height * s), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 0, y: box.height * s)
        c.scaleBy(x: s, y: -s)
        c.translateBy(x: -box.minX, y: -box.minY)
        let ink = CGColor(gray: falls ? 1 : 0, alpha: 1)
        for p in shapes {
            c.saveGState()
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.saveGState()
            // Only its shadow is in the picture: the shape itself is far beside it.
            c.setShadow(offset: CGSize(width: far * s, height: 0), blur: blur * 2 * s, color: ink)
            c.translateBy(x: -far, y: 0)
            c.setFillColor(ink)
            c.addPath(p)
            c.fillPath()
            c.restoreGState()
            if falls, let g = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.25)] as CFArray, locations: nil) {
                let b = p.boundingBox
                c.setBlendMode(.destinationIn)
                c.drawLinearGradient(g, start: CGPoint(x: b.maxX, y: b.minY), end: CGPoint(x: b.minX, y: b.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            c.endTransparencyLayer()
            c.restoreGState()
        }
        return c.makeImage()
    }

    /// The light of a window with six panes, aslant on the wall.
    private static let windowLight = blurred(panesFrame, [
        [596, -20, 738, -20, 676, 122, 534, 152], [764, -20, 906, -20, 844, 86, 702, 116], [524, 176, 666, 146, 588, 326, 446, 356],
        [692, 140, 834, 110, 756, 290, 614, 320], [436, 380, 578, 350, 500, 530, 358, 560], [604, 344, 746, 314, 668, 494, 526, 524],
    ].map { (q: [CGFloat]) in
        let p = CGMutablePath()
        p.addLines(between: stride(from: 0, to: 8, by: 2).map { CGPoint(x: q[$0], y: q[$0 + 1]) })
        p.closeSubpath()
        return p
    }, blur: 7, falls: true)

    /// The kitten's shadow: its shape on the wall, very soft.
    private static let shadow: CGImage? = {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 200)); p.addLine(to: CGPoint(x: -170, y: 200))
        p.addCurve(to: CGPoint(x: -165, y: 20), control1: CGPoint(x: -172, y: 120), control2: CGPoint(x: -176, y: 60))
        p.addCurve(to: CGPoint(x: -118, y: -90), control1: CGPoint(x: -150, y: -20), control2: CGPoint(x: -124, y: -60))
        for q in [(-108, -176), (-34, -112), (34, -112), (108, -176), (118, -90)] as [(CGFloat, CGFloat)] { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
        p.addCurve(to: CGPoint(x: 165, y: 20), control1: CGPoint(x: 124, y: -60), control2: CGPoint(x: 150, y: -20))
        p.addCurve(to: CGPoint(x: 170, y: 200), control1: CGPoint(x: 176, y: 60), control2: CGPoint(x: 172, y: 120))
        p.closeSubpath()
        return blurred(FirstRunCatLayers.shadowBox, [p], blur: 30, falls: false)
    }()

    /// Fine grain over it all: a small square of noise, laid out again and again.
    private static func grain(_ scale: CGFloat, dark: Bool) -> NSImage? {
        let n = 256
        var px = [UInt8](repeating: 0, count: n * n * 2), s: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<(n * n) {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            // Black or white, seen through a little: gray, and how much of it.
            let v = Float(s >> 40 & 0xFFFF) / 65535 - 0.5, a = UInt8(abs(v) * 2 * (dark ? 9 : 11))
            px[i * 2] = v > 0 ? a : 0
            px[i * 2 + 1] = a
        }
        guard let data = CGDataProvider(data: Data(px) as CFData), let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let c = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: n * 2, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: c, size: NSSize(width: CGFloat(n) / scale, height: CGFloat(n) / scale))
    }

    // MARK: the paws, over the window's edge

    /// They hang outside the window, so they lie in a clear panel of their own that goes where the window goes and lets
    /// every click through.
    private(set) var pawPanel: NSPanel?
    var drawnPaws: CALayer { drawn.paws }      // for pictures without a window
    private static let pawFrame = CGRect(x: -40, y: 226, width: 580, height: 400)

    private final class PawView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    private func showPaws() {
        guard pawPanel == nil, let w = window, w.isVisible else { return }
        let f = Self.pawFrame
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: f.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isExcludedFromWindowsMenu = true
        p.animationBehavior = .none
        p.setAccessibilityElement(false)
        let v = PawView(frame: CGRect(origin: .zero, size: f.size))
        v.wantsLayer = true
        v.layerContentsRedrawPolicy = .never
        drawn.paws.position = CGPoint(x: -f.minX, y: -f.minY)
        v.layer?.addSublayer(drawn.paws)
        p.contentView = v
        pawPanel = p
        placePaws()
        w.addChildWindow(p, ordered: .above)
    }
    private func placePaws() {
        guard let w = window, let p = pawPanel else { return }
        let f = Self.pawFrame, at = convert(CGPoint(x: f.minX, y: f.maxY), to: nil)
        p.setFrameOrigin(w.convertPoint(toScreen: at))
    }
    private func dropPaws() {
        guard let p = pawPanel else { return }
        pawPanel = nil
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
    }

    // MARK: its clock

    private var link: CADisplayLink?, due: Timer?
    private var last: CFTimeInterval?

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
    private func draw() { quietly { drawn.draw(cat) } }

    /// The kitten's clock up to now, before anything is told to it.
    private func sync() {
        guard awake, !Self.alwaysSeen, link == nil else { return }
        let now = CACurrentMediaTime()
        if let last { cat.advance(now - last) }
        last = now
    }
    /// Something changed: moves while there is something to move, then waits for the next thing to do.
    private func wake() {
        guard awake, !Self.alwaysSeen, link == nil else { if Self.alwaysSeen { draw() }; return }
        due?.invalidate(); due = nil
        if last == nil { last = CACurrentMediaTime() }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime(), moves = cat.advance(now - (last ?? now))
        last = now
        draw()
        doze()
        if !moves { rest() }
    }
    private func rest() {
        link?.invalidate(); link = nil
        due?.invalidate(); due = nil
        guard awake, let next = cat.next else { return }
        let t = Timer(timeInterval: max(0.01, next - cat.time), repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.wake() } }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        due = t
    }
    var isMoving: Bool { link != nil }

    /// For pictures and checks: this much later, frame by frame, at once.
    func run(_ seconds: Double) {
        sight()
        for _ in 0..<max(1, Int(seconds * 60)) { cat.advance(1.0 / 60) }
        draw()
        layer?.layoutIfNeeded()
    }

    private func tell(_ what: () -> Void) { sync(); what(); wake() }

    // MARK: what happens beside it

    private var wanted: (m: Moment, kitten: Int?)?      // asked for before the window can be seen

    /// The heap is there: the kitten and its paws aren't drawn until it is asked for. It has no place yet, so it stood in the corner.
    func hide() { quietly { drawn.root.isHidden = true; drawn.paws.isHidden = true } }
    var isHiding: Bool { drawn.root.isHidden }

    /// Up at the window's edge, or to the next thing that is asked.
    func go(_ m: Moment, wearing kitten: Int?) {
        quietly { drawn.root.isHidden = false; drawn.paws.isHidden = false }
        guard awake else { wanted = (m, kitten); return }
        tell { cat.go(m, wearing: kitten) }
    }
    func leave() { tell { cat.leave() } }
    func pick(_ kitten: Int) { tell { cat.pick(kitten) } }
    func wait(_ on: Bool) { tell { cat.wait(on) } }
    func connected(_ tile: Int) { tell { cat.connected(at: Self.tile(tile)) } }
    /// The pointer is on a logo, or left it.
    func see(_ tile: Int?) { tell { cat.see(tile.map(Self.tile)) } }
    func hear() { tell { cat.hear() } }
    func perkUp() { tell { cat.perkUp() } }
    func point(_ p: CGPoint) { tell { cat.point(p) } }
    /// Where the logos are.
    static func tile(_ i: Int) -> CGPoint { CGPoint(x: 515 + CGFloat(i) * 129, y: 300) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { point(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { tell { cat.pointerLeft() } }

    /// The text cursor moved: it reads along.
    @objc private func typed(_ n: Notification) {
        guard let t = n.object as? NSTextView, let w = window, t.window === w else { return }
        let r = t.firstRect(forCharacterRange: NSRange(location: NSMaxRange(t.selectedRange()), length: 0), actualRange: nil)
        guard r.height > 0 else { return }
        let p = convert(w.convertPoint(fromScreen: NSPoint(x: r.minX, y: r.midY)), from: nil)
        tell { cat.read(p) }
    }

    // MARK: seen or not

    private var isSeen: Bool { window.map { Self.alwaysSeen || $0.occlusionState.contains(.visible) } ?? false }
    private(set) var awake = false
    private var closed = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let c = NotificationCenter.default
        c.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard let w = window else { gone(); return }
        for (name, what) in [(NSWindow.didChangeOcclusionStateNotification, #selector(sight)), (NSWindow.didBecomeKeyNotification, #selector(sight)), (NSWindow.willCloseNotification, #selector(gone)),
                             (NSWindow.didResizeNotification, #selector(moved)), (NSWindow.willBeginSheetNotification, #selector(sheet)), (NSWindow.didEndSheetNotification, #selector(noSheet))] {
            c.addObserver(self, selector: what, name: name, object: w)
        }
        c.addObserver(self, selector: #selector(typed), name: NSTextView.didChangeSelectionNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(calmed), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        closed = false
        paint()
        sight()
    }
    @objc private func moved() { placePaws() }
    /// It lets go while a sheet lies over the edge.
    @objc private func sheet() { tell { cat.hold(false) } }
    @objc private func noSheet() { tell { cat.hold(true) } }

    @objc private func sight() {
        guard isSeen else { sleep(); return }
        closed = false
        paint()
        showPaws()
        guard !awake else { return }
        awake = true
        drift()
        if let w = wanted { wanted = nil; cat.go(w.m, wearing: w.kitten) }
        wake()
    }
    private func sleep() {
        awake = false
        last = nil
        link?.invalidate(); link = nil
        due?.invalidate(); due = nil
        still()
    }
    /// The window closes: nothing goes on.
    @objc private func gone() {
        sleep()
        wanted = nil
        cat.stop()
        dropPaws()
        // SwiftUI keeps a closed window's views, and the ground is 6 MB. Not at once: the window is still to be seen while it goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.awake else { return }
            // Nor back when the Mac turns dark in the evening: the closed window's views hear of that too.
            self.closed = true
            quietly { self.field.contents = nil }
            self.dark = nil
        }
    }

    private func calm() { cat.calm = Self.still || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @objc private func calmed() {
        calm()
        still()
        if awake { drift() }
        tell {}
    }

    // MARK: what drifts by itself

    private var dozing = false
    private var drifting: [CALayer] { [field, lamp, panes, shade] }

    private func still() { for l in drifting + [drawn.breath] { l.removeAllAnimations() } }

    private func drift() {
        guard !cat.calm else { return }
        // Slow enough that a few frames a second do.
        func run(_ l: CALayer, _ key: String, _ from: Any, _ to: Any, _ secs: Double, _ name: String, times: Float = .infinity) {
            let a = CABasicAnimation(keyPath: key)
            (a.fromValue, a.toValue, a.duration, a.autoreverses, a.repeatCount) = (from, to, secs, true, times)
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            l.add(a, forKey: name)
        }
        func by(_ l: CALayer, _ a: CGSize, _ b: CGSize, _ secs: Double) {
            func at(_ d: CGSize) -> NSValue { NSValue(point: CGPoint(x: l.position.x + d.width, y: l.position.y + d.height)) }
            run(l, "position", at(a), at(b), secs, "drift")
        }
        by(field, CGSize(width: -34, height: -14), CGSize(width: 34, height: 16), 23)
        by(lamp, CGSize(width: -50, height: 10), CGSize(width: 70, height: 60), 27)
        by(shade, CGSize(width: 0, height: 20), CGSize(width: 110, height: -40), 34)
        by(panes, CGSize(width: 12, height: -10), CGSize(width: -20, height: 16), 41)
        run(drawn.breath, "position.y", -1.5, 2.5, 3.4, "breath")
    }

    /// Asleep, the room stands still and it breathes deeper, a few times more; then nothing moves at all.
    private func doze() {
        guard dozing != cat.isAsleep else { return }
        dozing = cat.isAsleep
        for l in drifting {
            if dozing { l.timeOffset = l.convertTime(CACurrentMediaTime(), from: nil); l.speed = 0 } else {
                let was = l.timeOffset
                (l.speed, l.timeOffset, l.beginTime) = (1, 0, 0)
                l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - was
            }
        }
        guard !cat.calm else { return }
        let b = drawn.breath, now = (b.presentation() ?? b).position.y
        func part(_ from: CGFloat, _ to: CGFloat, _ secs: Double, after: Double, times: Float) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: "position.y")
            (a.fromValue, a.toValue, a.duration, a.beginTime, a.fillMode) = (from, to, secs, b.convertTime(CACurrentMediaTime(), from: nil) + after, .backwards)
            (a.autoreverses, a.repeatCount) = (times != 0, times)
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            return a
        }
        b.removeAllAnimations()
        if dozing {
            b.add(part(0, 5, 2.6, after: 1.2, times: 6), forKey: "breath")
            b.add(part(now, 0, 1.2, after: 0, times: 0), forKey: "to")
        } else {
            b.add(part(-1.5, 2.5, 3.4, after: 0.8, times: .infinity), forKey: "breath")
            b.add(part(now, -1.5, 0.8, after: 0, times: 0), forKey: "to")
        }
    }
}
