import SwiftUI
import AppKit

// The small live screen at the head of the working line while an agent uses a browser or the Mac (ScreenAtWork.swift). A click makes it
// as wide as the text, another one small again, and the arrow in its bar opens the page beside the chat. Until there is a picture a drawn
// page stands there, with a pointer that goes about on it. Several at once stand beside each other (ScreenCards.swift).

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
            ScreenFrame(seen: seen, watch: watch, size: size, open: open, still: still)
            VStack(alignment: .leading, spacing: 0) {
                line()
                if !open { Text(seen.words).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle) }
            }
        }
        .task(id: Look(key: seen.key, step: seen.step, open: open)) {
            watch.came(); defer { watch.left() }
            // At once when a step begins or ends. Where the page is large it is looked at every second, and never more than a fifth of the
            // time on a slow Mac.
            while !Task.isCancelled {
                let took = await watch.look(seen, pixels: open ? 1648 : 408)
                try? await Task.sleep(for: .seconds(watch.rest(seen, after: took)))
            }
        }
    }

    private struct Look: Hashable { var key: String, step: String, open: Bool }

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
    let open: Bool
    var still = false
    /// One of several: its bar says the site or the app, and who shows them decides which one is large.
    var site: String?
    /// With the site's own icon before it, which that site is asked for.
    var icon = false
    var turned: (() -> Void)?
    /// It waits for you: its edge says so.
    var asks = false
    @State private var hovering = false

    static let bar: CGFloat = 36, named: CGFloat = 22, thin: CGFloat = 11, pixels = 1600

    /// Height by width of what is shown.
    static func shape(_ seen: ScreenSeen, _ watch: ScreenWatch) -> CGFloat {
        if let i = watch.image { return CGFloat(i.height) / CGFloat(max(1, i.width)) }
        if let p = seen.picture, let s = Attachments.shape(p, key: Attachments.key(p, pixels)), s > 0 { return 1 / s }
        return 0.6
    }

    var body: some View {
        let top = open ? Self.bar : site == nil ? Self.thin : Self.named, corner: CGFloat = open ? 12 : site == nil ? 8 : 10
        VStack(spacing: 0) {
            Group { if open { wideBar } else if let site { siteBar(site) } else { smallBar } }.frame(height: top)
            Theme.line.frame(height: 0.5)
            page.frame(width: size.width, height: size.height - top - 0.5).clipped()
        }
        .frame(width: size.width, height: size.height)
        .background(Theme.solid)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(asks ? Theme.live : hovering && !open ? Theme.guide : Theme.line, lineWidth: asks ? 1.5 : 1))
        .overlay(alignment: .bottomTrailing) {
            if hovering, !open {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(.black.opacity(0.55))).padding(5).allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
    }

    private func turn() { withAnimation(LayerAnimView.still ? nil : .snappy(duration: 0.28)) { if let turned { turned() } else { watch.open.toggle() } } }

    private func siteBar(_ site: String) -> some View {
        HStack(spacing: 5) {
            if icon { BrowserPageIcon(page: OpenPage(url: seen.url)) } else { sign(10.5, 14) }
            Text(site).font(.system(size: 11)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .contentShape(Rectangle()).onTapGesture(perform: turn)
        .accessibilityHidden(true)
    }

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
            sign(13, 26, Theme.text2)
            Text(address).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            if watch.drawn {
                Text("without pictures").font(.system(size: 11.5)).foregroundStyle(Theme.text3).fixedSize()
                    .help("\(seen.name) isn't showing this tab, so the page is drawn here from its words")
            }
            // Small again with a click on the page.
            if seen.place == .panel || watch.link(seen) != nil { QuietIcon(symbol: "arrow.up.forward.app", size: 13, help: "Open it beside the chat") { watch.show(seen) } }
        }
        .padding(.horizontal, 6)
    }

    /// The app's own icon, or a sign for what it is in.
    @ViewBuilder private func sign(_ size: CGFloat, _ width: CGFloat, _ color: Color = Theme.text3) -> some View {
        if let i = Self.icon(seen.app) { Image(nsImage: i).resizable().interpolation(.high).frame(width: size + 3.5, height: size + 3.5).frame(width: width) }
        else { Image(systemName: symbol).font(.system(size: size)).foregroundStyle(color).frame(width: width) }
    }
    private static var icons = RecentCache<String, NSImage>(20)
    /// Of an app that runs, by the name its driver has for it too.
    static func icon(_ app: String) -> NSImage? {
        guard !app.isEmpty else { return nil }
        if let i = icons[app] { return i }
        guard let i = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == app })?.icon else { return nil }
        icons[app] = i
        return i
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
        if seen.place == .safari, let u = watch.link(seen), u.absoluteString != seen.url {
            return u.isFileURL ? u.lastPathComponent : (ToolStyle.site(u.absoluteString) + u.path).clipped(200)
        }
        guard !seen.url.isEmpty else { return seen.app.nilIfEmpty ?? seen.name }
        return seen.url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "/")).clipped(200)
    }

    private var page: some View {
        Button(action: turn) {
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
        .buttonStyle(.plain)
        .help(open ? "Click to make it small" : "What it sees. Click to make it large")
        .accessibilityLabel("The screen it works on: " + seen.words)
        .accessibilityValue(open ? "Large" : "Small")
    }

    /// Small, the page fills it from its top left, where pages begin; large, all of it is there.
    static func place(_ its: CGSize, in room: CGSize, whole: Bool) -> CGRect {
        let a = room.width / max(1, its.width), b = room.height / max(1, its.height), k = whole ? min(a, b) : max(a, b), w = its.width * k, h = its.height * k
        return CGRect(x: whole ? (room.width - w) / 2 : 0, y: whole ? (room.height - h) / 2 : 0, width: w, height: h)
    }

    /// The pointer stands where the agent pressed last.
    private func fit(_ image: Image, of its: CGSize, points: CGSize) -> some View {
        GeometryReader { g in
            let at = Self.place(its, in: g.size, whole: open), w = at.width, h = at.height, x = at.minX, y = at.minY
            ZStack(alignment: .topLeading) {
                image.resizable().interpolation(.high).frame(width: w, height: h).offset(x: x, y: y)
                if let p = seen.point ?? watch.press, points.width > 0, points.height > 0, p.x <= points.width, p.y <= points.height, p.x >= 0, p.y >= 0 {
                    ScreenPointer(size: open ? 18 : site == nil ? 11 : 13, press: seen.call)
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
