import AppKit

/// The first run's scene (docs/quiet/SPEC.md, First run): a wall in the brand's colors with the light of a window on it, and the brand's
/// three pages in front of it (FirstRunPages). All of it is Core Animation layers: the drifting light and the breathing run in the
/// render server, and everything stops when nobody can see the window.
final class FirstRunSceneView: NSView {
    /// Set while pictures are taken: their window lies under the desktop's icons, where the system calls it unseen.
    static var alwaysSeen = false

    let pages = FirstRunPages()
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
        for l in [field, lamp, panes, shade, pages.root, grain] { root.addSublayer(l) }
        calm()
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

    /// The colors of light or dark. The window's light is a picture, made once.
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
            pages.paint(dark: now, scale: window?.backingScaleFactor ?? 2)
        }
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

    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    // MARK: what happens beside it

    private var wanted: FirstRunPages.Card?      // asked for before the window can be seen

    func show(_ c: FirstRunPages.Card) {
        guard awake else {
            wanted = c
            // The same window opened again: nothing here was moved, and word that it can be seen may come later or not at all.
            if window?.isVisible == true { sight() }
            return
        }
        pages.show(c)
    }
    func leave() { wanted = nil; pages.leave() }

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
        for (name, what) in [(NSWindow.didChangeOcclusionStateNotification, #selector(sight)), (NSWindow.didBecomeKeyNotification, #selector(sight)), (NSWindow.willCloseNotification, #selector(gone))] {
            c.addObserver(self, selector: what, name: name, object: w)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(calmed), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        closed = false
        paint()
        sight()
    }

    @objc private func sight() {
        guard isSeen else { sleep(); return }
        closed = false
        paint()
        guard !awake else { return }
        awake = true
        drift()
        if let w = wanted { wanted = nil; pages.show(w) }
        pages.alive()
    }
    private func sleep() {
        awake = false
        still()
    }
    /// The window closes: nothing goes on.
    @objc private func gone() {
        sleep()
        wanted = nil
        pages.stop()
        // SwiftUI keeps a closed window's views, and the ground is 6 MB. Not at once: the window is still to be seen while it goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, !self.awake else { return }
            // Nor back when the Mac turns dark in the evening: the closed window's views hear of that too.
            self.closed = true
            quietly { self.field.contents = nil }
            self.dark = nil
        }
    }

    private func calm() { pages.calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    @objc private func calmed() {
        calm()
        still()
        if awake { drift(); pages.alive() }
    }

    // MARK: what drifts by itself

    private func still() { for l in [field, lamp, panes, shade, pages.breath] { l.removeAllAnimations() }; pages.still() }

    private func drift() {
        guard !pages.calm else { return }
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
        run(pages.breath, "position.y", -2.5, 3.5, 3.4, "breath")
    }
}
