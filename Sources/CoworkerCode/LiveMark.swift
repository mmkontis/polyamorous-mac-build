import SwiftUI
import AppKit

// The brand's live page, the size of a word: a sheet on which something goes on. It stands at the head of the working line when there is
// nothing of the agent's own to show there (Peek.swift), in the pill under the page, and small where a chat hands its work to another.
// One line of it is amber, as on the app's icon: the one being written.

/// What goes on on it.
enum PageWork: String, CaseIterable {
    /// Lines are written, one after another.
    case writing
    /// A line is read, then the next.
    case search
    /// A prompt, what is typed after it, and what comes back.
    case command
    /// A page with a picture, which moves up and down.
    case web
    /// Three pages, each at its own line.
    case agents
    /// Three dots, one after another.
    case thinking
    /// It stands still with an amber dot: it waits for you.
    case waiting
    /// It stands still and no line is lit.
    case resting
    /// It stands still, its last line lit, as on the app's icon.
    case lit

    static func of(_ verb: String) -> LivePage {
        switch verb {
        case "Running": return .command
        case "Searching": return .search
        case "Browsing": return .web
        case "Delegating", "Working in the background": return .agents
        case "Thinking": return .thinking
        case "Waiting for you": return .waiting
        default: return verb.hasSuffix("running in the background") ? .agents : .writing
        }
    }
}

struct LiveMark: NSViewRepresentable {
    var page: LivePage
    /// As the sheet of what it looks at, so nothing moves when one takes the other's place.
    var size = CGSize(width: 34, height: PeekView.tall)

    static let small = CGSize(width: 20, height: 16)

    func makeNSView(context: Context) -> LiveMarkView { LiveMarkView(page) }
    func updateNSView(_ v: LiveMarkView, context: Context) { v.show(page) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: LiveMarkView, context: Context) -> CGSize? { size }
}

/// Core Animation runs it in the render server: no frame of it reaches SwiftUI. Layers are made again only for another page, size or appearance.
final class LiveMarkView: NSView {
    private(set) var page: LivePage
    private var drawn: CGSize?

    init(_ page: LivePage) {
        self.page = page
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); if drawn != bounds.size { draw() } }
    override func viewDidChangeEffectiveAppearance() { draw() }

    func show(_ p: LivePage) {
        guard p != page else { return }
        page = p
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.25
        if drawn != nil, !LayerAnimView.still { layer?.add(fade, forKey: "change") }
        draw()
    }

    /// How many of its layers move, for the checks.
    var moving: Int {
        func count(_ l: CALayer) -> Int { (l.animationKeys()?.isEmpty == false ? 1 : 0) + (l.sublayers ?? []).map(count).reduce(0, +) }
        return (layer?.sublayers ?? []).map(count).reduce(0, +)
    }

    private func draw() {
        guard let root = layer, bounds.width > 0, bounds.height > 0 else { return }
        drawn = bounds.size
        var paper = NSColor.white.cgColor, edge = paper, ink = paper, soft = paper, lit = paper
        effectiveAppearance.performAsCurrentDrawingAppearance {
            (paper, edge, lit) = (NSColor(Theme.solid).cgColor, NSColor(Theme.guide).cgColor, NSColor(Theme.live).cgColor)
            ink = NSColor(Theme.text3).withAlphaComponent(0.6).cgColor
            soft = NSColor(Theme.text3).withAlphaComponent(0.28).cgColor
        }
        let w = bounds.width, h = bounds.height, small = w < 26, moves = !LayerAnimView.still
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        root.cornerRadius = small ? 3 : 4
        root.backgroundColor = page == .agents ? nil : paper
        root.borderColor = edge
        root.borderWidth = page == .agents ? 0 : 0.5

        /// A line of the page, which grows from its left end.
        @discardableResult
        func line(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ color: CGColor, tall: CGFloat = small ? 1.6 : 1.7, in l: CALayer? = nil) -> CALayer {
            let b = CALayer()
            b.anchorPoint = CGPoint(x: 0, y: 0.5)
            b.bounds = CGRect(x: 0, y: 0, width: wide, height: tall)
            b.position = CGPoint(x: x, y: y)
            b.cornerRadius = tall / 2
            b.backgroundColor = color
            (l ?? root).addSublayer(b)
            return b
        }
        func dot(_ at: CGPoint, _ r: CGFloat, _ color: CGColor, in l: CALayer? = nil) -> CALayer {
            let d = CALayer()
            d.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
            d.position = at
            d.cornerRadius = r
            d.backgroundColor = color
            (l ?? root).addSublayer(d)
            return d
        }
        func run(_ l: CALayer, _ key: String, _ values: [Any], _ times: [Double], _ secs: Double, late: Double = 0, steps: Bool = false) {
            guard moves else { return }
            let a = CAKeyframeAnimation(keyPath: key)
            (a.values, a.keyTimes) = (values.map { ($0 as? Int).map { CGFloat($0) as Any } ?? $0 }, times.map { NSNumber(value: $0) })
            if steps { a.calculationMode = .discrete } else { a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1) }
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            l.add(LayerAnimView.forever(a, secs, late: late), forKey: key)
        }
        /// Lines written one after another; the one being written is amber. Then the page is turned.
        func written(_ rows: [(x: CGFloat, y: CGFloat, wide: CGFloat)], in l: CALayer? = nil, secs: Double, late: Double = 0) {
            let n = Double(rows.count), part = 0.84 / n
            for (i, r) in rows.enumerated() {
                let from = Double(i) * part, to = from + part * 0.86, last = i == rows.count - 1
                let b = line(r.x, r.y, r.wide, last && !moves ? lit : ink, in: l)
                run(b, "bounds.size.width", [0, 0, r.wide, r.wide, 0], [0, from, to, 0.985, 1], secs, late: late)
                run(b, "opacity", [0, 0, 1, 1, 0], [0, from, from + 0.015, 0.94, 1], secs, late: late)
                run(b, "backgroundColor", [lit, lit, ink, ink], [0, to, min(0.93, to + 0.05), 1], secs, late: late)
            }
        }

        let left: CGFloat = small ? 3.5 : 5
        let rows: [(x: CGFloat, y: CGFloat, wide: CGFloat)] = small
            ? [(left, 4.6, 12.5), (left, 8, 8), (left, 11.4, 10.5)]
            : [(left, 6.5, 23), (left, 11.5, 15), (left, 16.5, 20), (left, 21.5, 11)]
        switch page {
        case .writing:
            written(rows, secs: 4)
        case .search:
            for r in rows { line(r.x, r.y, r.wide, ink) }
            // The light stands on a line, then on the next.
            let band = line(rows[0].x - 1.5, rows[0].y, w - 2 * rows[0].x + 3, lit.copy(alpha: 0.5) ?? lit, tall: small ? 3.4 : 4.6), n = rows.count
            band.cornerRadius = 1.5
            var ys: [Any] = [], at: [Double] = []
            for (i, r) in rows.enumerated() { ys += [r.y, r.y]; at += [Double(i) / Double(n), (Double(i) + 0.72) / Double(n)] }
            run(band, "position.y", ys + [rows[0].y], at + [1], 3.4)
        case .command:
            let sign = CAShapeLayer(), p = CGMutablePath(), y = rows[0].y, s: CGFloat = small ? 1.7 : 2.3
            p.move(to: CGPoint(x: left, y: y - s)); p.addLine(to: CGPoint(x: left + s * 1.1, y: y)); p.addLine(to: CGPoint(x: left, y: y + s))
            sign.path = p
            sign.fillColor = nil
            sign.strokeColor = lit
            sign.lineWidth = small ? 1.3 : 1.5
            (sign.lineCap, sign.lineJoin) = (.round, .round)
            root.addSublayer(sign)
            let x = left + s * 1.1 + 3, long = (small ? 7 : 15) as CGFloat, typed = line(x, y, long, ink), caret = line(x + long + 1.5, y, small ? 1.4 : 1.6, lit, tall: s * 2)
            caret.cornerRadius = 0.4
            run(typed, "bounds.size.width", [0, 0, long, long, 0], [0, 0.06, 0.34, 0.97, 1], 3.6)
            run(caret, "position.x", [x, x, x + long + 1.5, x + long + 1.5, x], [0, 0.06, 0.34, 0.97, 1], 3.6)
            // What comes back, a line at a time.
            for (i, r) in rows.dropFirst().enumerated() {
                let b = line(r.x, r.y, r.wide, ink), from = 0.46 + Double(i) * 0.11
                run(b, "opacity", [0, 1, 0], [0, from, 0.96, 1], 3.6, steps: true)
            }
        case .web:
            let all = CALayer()
            (all.anchorPoint, all.position, all.bounds) = (.zero, .zero, CGRect(x: 0, y: 0, width: w, height: h * 1.7))
            root.addSublayer(all)
            let picture = CALayer()
            picture.frame = CGRect(x: left, y: h * 0.36, width: w - 2 * left, height: h * 0.46)
            (picture.cornerRadius, picture.backgroundColor) = (1.8, soft)
            all.addSublayer(picture)
            line(left, h * 0.2, (w - 2 * left) * 0.62, lit, in: all)
            for (i, part) in [0.96, 0.7, 0.86].enumerated() { line(left, h * (1.0 + 0.19 * CGFloat(i)), (w - 2 * left) * part, ink, in: all) }
            run(all, "position.y", [0, 0, -h * 0.62, -h * 0.62, 0], [0, 0.16, 0.5, 0.66, 1], 5)
        case .agents:
            let gap: CGFloat = small ? 1.5 : 2, wide = (w - 2 * gap) / 3
            for i in 0..<3 {
                let s = CALayer()
                s.frame = CGRect(x: CGFloat(i) * (wide + gap), y: h * 0.14, width: wide, height: h * 0.72)
                (s.cornerRadius, s.cornerCurve, s.backgroundColor, s.borderColor, s.borderWidth) = (small ? 1.8 : 2.4, .continuous, paper, edge, 0.5)
                root.addSublayer(s)
                let n = small ? 2 : 3, inset: CGFloat = small ? 1.4 : 2, step = s.bounds.height / CGFloat(n + 1)
                written((1...n).map { (inset, step * CGFloat($0), (wide - 2 * inset) * ($0 % 2 == i % 2 ? 0.62 : 1)) }, in: s, secs: 3.2, late: Double(i) * 0.9)
            }
        case .thinking:
            let r: CGFloat = small ? 1.3 : 1.9, apart = r * 3.4
            for i in 0..<3 {
                let d = dot(CGPoint(x: w / 2 + CGFloat(i - 1) * apart, y: h / 2), r, i == 1 && !moves ? lit : ink)
                run(d, "backgroundColor", [ink, lit, ink, ink], [0, 0.18, 0.44, 1], 1.6, late: Double(i) * 0.24)
                run(d, "transform.scale", [1, 1.28, 1, 1], [0, 0.18, 0.44, 1], 1.6, late: Double(i) * 0.24)
            }
        case .waiting:
            for r in rows { line(r.x, r.y, r.y > h * 0.55 ? min(r.wide, w * 0.42) : r.wide, ink) }
            _ = dot(CGPoint(x: w - (small ? 5 : 8), y: h - (small ? 4.8 : 8)), small ? 2.2 : 3.4, lit)
        case .resting:
            for r in rows { line(r.x, r.y, r.wide, soft) }
        case .lit:
            for (i, r) in rows.enumerated() { line(r.x, r.y, r.wide, i == rows.count - 1 ? lit : ink) }
        }
    }
}

extension Theme {
    /// The line being written: the brand's amber, a shade deeper on white.
    static let live = adaptive(light: hex(0xE9961E), dark: hex(0xFFC04D))
}

@MainActor
enum LiveMarkTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let said: [(String, LivePage)] = [("Running", .command), ("Searching", .search), ("Browsing", .web), ("Delegating", .agents), ("3 running in the background", .agents), ("Thinking", .thinking), ("Waiting for you", .waiting), ("Editing", .writing), ("Working", .writing)]
        let wrong = said.filter { LivePage.of($0.0) != $0.1 }
        check("live page: each kind of work has a page of its own", wrong.isEmpty, wrong.map(\.0).joined(separator: ", "))
        for size in [CGSize(width: 34, height: PeekView.tall), LiveMark.small] {
            var none: [String] = [], loud: [String] = []
            for p in LivePage.allCases {
                let v = LiveMarkView(p)
                v.frame = CGRect(origin: .zero, size: size)
                v.layoutSubtreeIfNeeded()
                if v.layer?.sublayers?.isEmpty != false { none.append(p.rawValue) }
                let rests = [.waiting, .resting, .lit].contains(p) || LayerAnimView.still
                if (v.moving == 0) != rests { loud.append("\(p.rawValue) \(v.moving)") }
            }
            check("live page: something is drawn on every one, \(Int(size.width)) wide", none.isEmpty, none.joined(separator: ", "))
            check("live page: it stands still only while it waits for you or rests, \(Int(size.width)) wide", loud.isEmpty, loud.joined(separator: ", "))
        }
        let v = LiveMarkView(.writing)
        v.frame = CGRect(x: 0, y: 0, width: 34, height: PeekView.tall)
        v.layoutSubtreeIfNeeded()
        let first = v.layer?.sublayers?.first
        v.show(.writing)
        check("live page: said again, nothing is drawn again", first != nil && v.layer?.sublayers?.first === first, "")
        v.show(.waiting)
        check("live page: another one takes its place", v.page == .waiting && v.moving == 0, "\(v.moving)")
    }
}
