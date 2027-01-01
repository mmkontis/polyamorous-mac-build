import SwiftUI
import AppKit

// The small live screen at the head of the working line while an agent uses a browser or the Mac (ScreenAtWork.swift). A click makes it
// as wide as the text, another one small again, and the sign in its bar shows it in the middle of the window (ScreenMiddle.swift). Until
// there is a picture a drawn page stands there, with a pointer that goes about on it.

/// The screen and the line with what it does: beside each other, and one under the other when it is large.
struct ScreenLine<Line: View>: View {
    let seen: ScreenSeen
    @ObservedObject var watch: ScreenWatch
    /// It waits for you: nothing moves.
    var still = false
    @ViewBuilder var line: () -> Line
    @Environment(\.readingWidth) private var width

    static var small: CGSize { CGSize(width: 136, height: 85) }
    static var most: CGFloat { 480 }

    var body: some View {
        let open = watch.open, size = open ? Self.large(width, shape: ScreenFrame.shape(seen, watch)) : Self.small
        let layout = open ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            ScreenFrame(seen: seen, watch: watch, size: size, still: still)
            VStack(alignment: .leading, spacing: 0) {
                line()
                if !open { Text(seen.words).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle) }
            }
        }
        .task(id: Look(key: seen.key, call: seen.call, open: open)) {
            // Where the page is large it is looked at every second, and never more than a fifth of the time on a slow Mac.
            while !Task.isCancelled {
                // In the middle of the window it is looked at from there.
                let took = ScreenMiddle.shared.isOf(watch.chat) ? 0 : await watch.look(seen, pixels: open ? 1648 : 408)
                try? await Task.sleep(for: .seconds(max(open ? 1 : 2, took * 5)))
            }
        }
        .onAppear { watch.inLine = true }
        .onDisappear { watch.inLine = false; watch.left() }
    }

    private struct Look: Hashable { var key: String, call: String, open: Bool }

    /// As wide as the text, and less where its height is all there is room for (a phone): the page fills it to its edges.
    static func large(_ width: CGFloat, shape: CGFloat) -> CGSize {
        let wide = max(220, min(width, 824)), s = max(0.2, shape), page = max(220, min(wide, most / s))
        return CGSize(width: page.rounded(), height: min(most, page * s).rounded() + ScreenFrame.bar)
    }
}

/// A window with its bar and the page in it.
struct ScreenFrame: View {
    let seen: ScreenSeen
    @ObservedObject var watch: ScreenWatch
    let size: CGSize
    var still = false
    /// The card in the middle of the window.
    var middle = false
    @State private var hovering = false

    static let bar: CGFloat = 36, thin: CGFloat = 11, pixels = 1600

    /// Height by width of what is shown.
    static func shape(_ seen: ScreenSeen, _ watch: ScreenWatch) -> CGFloat {
        if let i = watch.image { return CGFloat(i.height) / CGFloat(max(1, i.width)) }
        if let p = seen.picture, let s = Attachments.shape(p, key: Attachments.key(p, pixels)), s > 0 { return 1 / s }
        return 0.6
    }

    private var open: Bool { middle || watch.open }

    var body: some View {
        let top = open ? Self.bar : Self.thin
        VStack(spacing: 0) {
            Group { if open { wideBar } else { smallBar } }.frame(height: top)
            Theme.line.frame(height: 0.5)
            page.frame(width: size.width, height: size.height - top - 0.5).clipped()
        }
        .frame(width: size.width, height: size.height)
        .background(Theme.solid)
        .clipShape(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: open ? 12 : 8, style: .continuous).strokeBorder(hovering && !open ? Theme.guide : Theme.line))
        .overlay(alignment: .bottomTrailing) {
            if hovering, !open {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(.black.opacity(0.55))).padding(5).allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
    }

    private func turn() { withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.28)) { watch.open.toggle() } }

    private var smallBar: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.text3.opacity(0.45)).frame(width: 3.5, height: 3.5) }
            Capsule().fill(Theme.text3.opacity(0.18)).frame(height: 5).padding(.leading, 5).padding(.trailing, 18)
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle()).onTapGesture(perform: turn)
        .accessibilityHidden(true)
    }

    private var wideBar: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.text2).frame(width: 26)
            Text(address).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            if watch.drawn {
                Text("without pictures").font(.system(size: 11.5)).foregroundStyle(Theme.text3).fixedSize()
                    .help("\(seen.name) isn't showing this tab, so the page is drawn here from its words")
            }
            if seen.place == .panel { QuietIcon(symbol: "sidebar.right", size: 13, help: "Open it beside the chat") { ScreenMiddle.shared.close(); watch.show(seen) } }
            if middle {
                if hasMore { QuietIcon(symbol: "ellipsis", size: 12, help: "More") { FloatingMenu.shared.showAtPointer(more) }.rotationEffect(.degrees(90)) }
                QuietIcon(symbol: "xmark", size: 12, help: "Close (Esc)") { ScreenMiddle.shared.close() }
            } else {
                // It never leaves the app: a browser without a window has none to bring to the front.
                if seen.place != .panel {
                    QuietIcon(symbol: "arrow.up.left.and.arrow.down.right", size: 12, help: "Show it large, in the middle") {
                        ScreenMiddle.shared.show(watch.chat, seen, window: ChatWindows.shared.chat(of: NSApp.currentEvent?.window ?? NSApp.keyWindow))
                    }
                }
                QuietIcon(symbol: "arrow.down.right.and.arrow.up.left", size: 12, help: "Make it small", action: turn)
            }
        }
        .padding(.horizontal, 6)
    }

    private var isWeb: Bool { URL(string: seen.url).map(Browsers.isWeb) == true }
    private var hasMore: Bool { seen.place != .panel && (isWeb || seen.place == .safari && watch.canShow(seen)) }
    /// The page itself: here in the side panel, or in the browser it is open in.
    private var more: [MenuEntry] {
        var out: [MenuEntry] = []
        if isWeb, let u = URL(string: seen.url) {
            out.append(.item("Open beside the chat", "sidebar.right") { ScreenMiddle.shared.close(); Browsers.openBuiltIn(u) })
            out.append(.item("Copy address", "link") { Browsers.copy(u) })
        }
        if watch.canShow(seen) { out.append(.item("Show it in \(seen.name)", "arrow.up.forward.app") { watch.show(seen) }) }
        return out
    }

    private var symbol: String {
        switch seen.place {
        case .safari: return "safari"
        case .chrome, .panel: return "globe"
        case .other: return seen.name == "This Mac" ? "desktopcomputer" : seen.name.hasSuffix("phone") || seen.name.hasPrefix("iPhone") ? "iphone" : "globe"
        }
    }
    /// The address without what nobody reads.
    private var address: String {
        guard !seen.url.isEmpty else { return seen.name }
        return seen.url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "/")).clipped(200)
    }

    @ViewBuilder private var page: some View {
        if middle {
            sight.accessibilityElement(children: .ignore).accessibilityLabel("The screen it works on: " + seen.words)
        } else {
            Button(action: turn) { sight }
                .buttonStyle(.plain)
                .help(open ? "Click to make it small" : "What it sees. Click to make it large")
                .accessibilityLabel("The screen it works on: " + seen.words)
                .accessibilityValue(open ? "Large" : "Small")
        }
    }

    private var sight: some View {
        ZStack {
            if let i = watch.image {
                fit(Image(decorative: i, scale: 1), of: CGSize(width: i.width, height: i.height), points: watch.points)
            } else if let p = seen.picture, FileManager.default.fileExists(atPath: p) {
                ToolSight(path: p, open: open) { image in fit(Image(nsImage: image), of: image.size, points: ScreenSizes.of(p) ?? image.size) }
            } else {
                ScreenSketch(moving: !still)
            }
        }
        .contentShape(Rectangle())
    }

    /// Small, the top of the page fills it; large, all of it is there. The pointer stands where the agent pressed last.
    private func fit(_ image: Image, of its: CGSize, points: CGSize) -> some View {
        GeometryReader { g in
            let k = open ? min(g.size.width / max(1, its.width), g.size.height / max(1, its.height)) : max(g.size.width / max(1, its.width), g.size.height / max(1, its.height))
            let w = its.width * k, h = its.height * k, x = (g.size.width - w) / 2, y = open ? (g.size.height - h) / 2 : 0
            ZStack(alignment: .topLeading) {
                image.resizable().interpolation(.high).frame(width: w, height: h).offset(x: x, y: y)
                if let p = seen.point ?? watch.press, points.width > 0, points.height > 0, p.x <= points.width, p.y <= points.height, p.x >= 0, p.y >= 0 {
                    ScreenPointer(size: middle ? 24 : open ? 18 : 11, press: seen.call)
                        .offset(x: x + p.x / points.width * w, y: y + p.y / points.height * h)
                        .animation(LayerAnimView.still ? nil : .snappy(duration: 0.45), value: p)
                }
            }
        }
    }
}

/// The newest picture a tool gave. The one before stays until this one has been read.
private struct ToolSight<Shown: View>: View {
    let path: String
    let open: Bool
    @ViewBuilder var shown: (NSImage) -> Shown
    @State private var image: NSImage?

    var body: some View {
        let most = open ? ScreenFrame.pixels : PeekView.pixels, key = Attachments.key(path, most)
        ZStack {
            if let i = Attachments.ready(key) ?? image { shown(i) } else { Theme.solid }
        }
        .task(id: key) { if let i = await Attachments.load(path, maxPixel: most, key: key) { image = i } }
    }
}

/// A picture's own size, which its points are measured in: what is drawn may be smaller.
@MainActor
private enum ScreenSizes {
    private static var known = RecentCache<String, CGSize>(40)
    static func of(_ path: String) -> CGSize? {
        if let s = known[path] { return s }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue else { return nil }
        known[path] = CGSize(width: w, height: h)
        return known[path]
    }
}

/// An arrow with its tip at the place, and a ring that goes out from it with every press.
private struct ScreenPointer: View {
    let size: CGFloat
    let press: String
    @State private var rings = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle().strokeBorder(Theme.live, lineWidth: 2).frame(width: size * 2, height: size * 2)
                .scaleEffect(rings ? 1 : 0.2).opacity(rings ? 0 : 0.9).offset(x: -size, y: -size)
            Image(systemName: "cursorarrow").font(.system(size: size, weight: .semibold)).foregroundStyle(.black)
                .background(Image(systemName: "cursorarrow").font(.system(size: size, weight: .black)).foregroundStyle(.white).scaleEffect(1.18))
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                .offset(x: -size * 0.16, y: -size * 0.1)
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: press) {
            rings = false
            guard !LayerAnimView.still else { rings = true; return }
            try? await Task.sleep(for: .seconds(0.05))
            withAnimation(.easeOut(duration: 0.7)) { rings = true }
        }
    }
}

/// A page nobody can see yet: a heading, a picture, a few cards, and a pointer that goes from one to the next and presses.
struct ScreenSketch: NSViewRepresentable {
    var moving = true
    func makeNSView(context: Context) -> ScreenSketchView { ScreenSketchView(moving) }
    func updateNSView(_ v: ScreenSketchView, context: Context) { v.show(moving) }
}

/// Core Animation runs it in the render server, as LiveMark's pages: no frame of it reaches SwiftUI.
final class ScreenSketchView: NSView {
    private(set) var moves: Bool
    private var drawn: CGSize?

    init(_ m: Bool) {
        moves = m
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); if drawn != bounds.size { draw() } }
    override func viewDidChangeEffectiveAppearance() { draw() }
    func show(_ m: Bool) { guard m != moves else { return }; moves = m; draw() }

    /// Where the pointer rests, in parts of the page: the button, a card, the search field.
    static let stops = [CGPoint(x: 0.17, y: 0.44), CGPoint(x: 0.52, y: 0.8), CGPoint(x: 0.8, y: 0.12)]

    private func draw() {
        guard let root = layer, bounds.width > 0, bounds.height > 0 else { return }
        drawn = bounds.size
        var ink = NSColor.gray.cgColor, soft = ink, lit = ink, arrow = ink, rim = ink
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ink = NSColor(Theme.text3).withAlphaComponent(0.42).cgColor
            soft = NSColor(Theme.text3).withAlphaComponent(0.16).cgColor
            lit = NSColor(Theme.live).cgColor
            (arrow, rim) = (NSColor(Theme.text1).cgColor, NSColor(Theme.solid).cgColor)
        }
        let w = bounds.width, h = bounds.height, runs = moves && !LayerAnimView.still
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        root.sublayers?.forEach { $0.removeFromSuperlayer() }

        @discardableResult
        func block(_ x: CGFloat, _ y: CGFloat, _ wide: CGFloat, _ tall: CGFloat, _ color: CGColor, round: CGFloat? = nil) -> CALayer {
            let l = CALayer()
            l.frame = CGRect(x: x * w, y: y * h, width: wide * w, height: tall * h)
            l.cornerRadius = min(l.frame.height / 2, round ?? 99)
            l.cornerCurve = .continuous
            l.backgroundColor = color
            root.addSublayer(l)
            return l
        }
        let line = max(2.2, h * 0.035) / h, corner = max(2.5, w * 0.012)
        // The top of it: a name and a search field.
        block(0.07, 0.1, 0.14, line, lit)
        let field = block(0.66, 0.08, 0.27, max(5, h * 0.075) / h, soft)
        // A heading, a line and a button beside a picture.
        block(0.07, 0.25, 0.38, line * 1.3, ink)
        block(0.07, 0.34, 0.29, line, soft)
        let button = block(0.07, 0.42, 0.18, max(6, h * 0.085) / h, ink)
        block(0.55, 0.23, 0.38, 0.29, soft, round: corner)
        // Three cards.
        let cards = (0..<3).map { block(0.07 + CGFloat($0) * 0.3, 0.62, 0.26, 0.3, soft, round: corner) }

        func run(_ l: CALayer, _ path: String, _ values: [Any], _ times: [Double]) {
            guard runs else { return }
            let a = CAKeyframeAnimation(keyPath: path)
            (a.values, a.keyTimes) = (values, times.map { NSNumber(value: $0) })
            a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: values.count - 1)
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
            l.add(LayerAnimView.forever(a, 6), forKey: path)
        }
        // What is pressed lights up for a moment.
        for (l, at, rest) in [(button, 0.2, ink), (cards[1], 0.53, soft), (field, 0.86, soft)] {
            run(l, "backgroundColor", [rest, rest, lit.copy(alpha: 0.75) ?? lit, rest, rest], [0, at, at + 0.02, at + 0.12, 1])
        }
        let side = max(8, min(18, w * 0.075)), p = CGMutablePath()
        for (i, c) in [(0, 0), (0, 0.86), (0.2, 0.67), (0.33, 0.98), (0.47, 0.92), (0.34, 0.62), (0.61, 0.61)].enumerated() {
            let at = CGPoint(x: c.0 * side, y: c.1 * side)
            if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
        }
        p.closeSubpath()
        let ring = CAShapeLayer(), hand = CAShapeLayer(), stops = Self.stops.map { CGPoint(x: $0.x * w, y: $0.y * h) }
        ring.path = CGPath(ellipseIn: CGRect(x: -side * 0.8, y: -side * 0.8, width: side * 1.6, height: side * 1.6), transform: nil)
        (ring.fillColor, ring.strokeColor, ring.lineWidth, ring.opacity) = (nil, lit, max(1, side * 0.1), 0)
        (hand.path, hand.fillColor, hand.strokeColor, hand.lineWidth, hand.lineJoin) = (p, arrow, rim, max(0.8, side * 0.09), .round)
        for l in [ring, hand] {
            l.position = stops[0]
            root.addSublayer(l)
            run(l, "position", [stops[0], stops[0], stops[1], stops[1], stops[2], stops[2], stops[0]].map { NSValue(point: $0) }, [0, 0.28, 0.46, 0.62, 0.8, 0.94, 1])
        }
        let presses = [0.2, 0.53, 0.86]
        run(ring, "opacity", [0] + presses.flatMap { _ in [0, 0.9, 0] } + [0], [0] + presses.flatMap { [$0, $0 + 0.01, $0 + 0.09] } + [1])
        run(ring, "transform.scale", [0.2] + presses.flatMap { _ in [0.2, 0.3, 1] } + [0.2], [0] + presses.flatMap { [$0, $0 + 0.01, $0 + 0.09] } + [1])
    }
}
