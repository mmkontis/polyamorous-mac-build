import SwiftUI
import AppKit
import Combine

// The app's icon in the Dock, by choice (View › Look…): the three kittens of the brand (docs/brand), one of four drawn before them
// (24 Dec 2026, docs/quiet), the first of those also with all colors behind it, or the helmet from the beginning.
// The kitten shows how it goes: its eyes are open while an agent works, it asks when one needs you, it is content for a moment when
// a goal is reached, and it sleeps when nothing has gone on for a while.

enum DockMark: String, CaseIterable, Identifiable {
    case heap, loaf, color, curl, holding, line, helmet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .heap: return "Three kittens"
        case .loaf: return "Loaf"
        case .color: return "Loaf in color"
        case .curl: return "Curl"
        case .holding: return "Holding on"
        case .line: return "One line"
        case .helmet: return "Helmet"
        }
    }

    enum Mood: String, CaseIterable { case icon, awake, asleep, asks, done }

    /// The three kittens are pictures: only their eyes change. One eye is open while an agent works and for a while after, all look at you
    /// when one asks, each winks when a goal is reached, and all sleep when nothing goes on (docs/brand/BRAND.md: sleep is the state).
    var art: [Mood: Brand.Art]? { self == .heap ? [.icon: .icon, .awake: .icon, .asks: .iconAsks, .done: .iconDone, .asleep: .iconAsleep] : nil }

    /// Nothing for the three kittens and the helmet: those are pictures.
    func svg(_ m: Mood = .icon) -> String? {
        switch self {
        case .loaf: return [.icon: KittenArt.loafIcon, .awake: KittenArt.loafAwake, .asleep: KittenArt.loafAsleep, .asks: KittenArt.loafAsks, .done: KittenArt.loafDone][m]
        case .color: return DockMark.loaf.svg(m).flatMap(KittenArt.inColor)
        case .curl: return [.icon: KittenArt.curlIcon, .awake: KittenArt.curlAwake, .asleep: KittenArt.curlAsleep, .asks: KittenArt.curlAsks, .done: KittenArt.curlDone][m]
        case .holding: return [.icon: KittenArt.holdingIcon, .awake: KittenArt.holdingAwake, .asleep: KittenArt.holdingAsleep, .asks: KittenArt.holdingAsks, .done: KittenArt.holdingDone][m]
        case .line: return [.icon: KittenArt.lineIcon, .awake: KittenArt.lineAwake, .asleep: KittenArt.lineAsleep, .asks: KittenArt.lineAsks, .done: KittenArt.lineDone][m]
        case .heap, .helmet: return nil
        }
    }

    /// As the Dock wants it, with the room around the tile that Mac icons have.
    @MainActor func picture(_ m: Mood = .icon, side: CGFloat = 512) -> NSImage? {
        guard let p = art?[m].flatMap(Brand.image) ?? svg(m).flatMap({ NSImage(data: Data($0.utf8)) }) else { return self == .helmet ? Self.helmetPicture(side) : nil }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { p.draw(in: $0); return true }
    }

    /// The tile alone, for a row of choices.
    @MainActor func tile(side: CGFloat) -> NSImage? {
        guard let p = picture(side: side * 1024 / 824) else { return nil }
        let m = side * 100 / 824
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { r in p.draw(in: r.insetBy(dx: -m, dy: -m)); return true }
    }

    @MainActor private static func helmetPicture(_ side: CGFloat) -> NSImage? {
        let r = ImageRenderer(content: HelmetMark(size: side * 824 / 1024).frame(width: side, height: side))
        r.scale = 2
        return r.nsImage
    }
}

/// Keeps the Dock's icon in step with the choice and with how it goes.
@MainActor
final class DockIcon: ObservableObject {
    static let shared = DockIcon()
    private static let key = "look.appIcon"
    /// This long with nothing going on, and it sleeps.
    static let drowsy: TimeInterval = 300

    @Published var mark: DockMark { didSet { UserDefaults.standard.set(mark.rawValue, forKey: Self.key); draw(force: true) } }
    private var shown: (DockMark, DockMark.Mood)?
    private var content = Date.distantPast      // until when it is content about a goal
    private var quiet = Date()                  // since when nothing works
    private var worked = false                  // something did when it was drawn last
    private var watch: Set<AnyCancellable> = []
    private var nap: DispatchWorkItem?

    private init() { mark = UserDefaults.standard.string(forKey: Self.key).flatMap(DockMark.init(rawValue:)) ?? .heap }

    /// From the app's launch on. Not in developer runs: they have no place in the Dock.
    func start() {
        guard watch.isEmpty else { return }
        SidebarOrder.shared.objectWillChange.map { _ in () }.merge(with: NeedsYouIndex.shared.objectWillChange.map { _ in () })
            .debounce(for: .seconds(0.6), scheduler: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.draw() } }
            .store(in: &watch)
        draw(force: true)
    }

    /// A goal was reached: content for a few seconds, also while other chats still work.
    func reached() {
        guard !watch.isEmpty, mark != .helmet else { return }
        content = Date().addingTimeInterval(8)
        draw()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.2) { [weak self] in self?.draw() }
    }

    nonisolated static func mood(waiting: Int, working: Int, content: Bool, quietFor: TimeInterval) -> DockMark.Mood {
        content ? .done : waiting > 0 ? .asks : working > 0 ? .awake : quietFor >= drowsy ? .asleep : .icon
    }

    nonisolated static func quietFrom(_ was: Date, working: Bool, worked: Bool, now: Date) -> Date { working || worked ? now : was }

    private func draw(force: Bool = false) {
        let working = AppModel.shared.sessions.workingSessions.count, now = Date()
        // Drawn when work starts and when it ends, not between: ten minutes of work were ten quiet minutes, and it fell asleep at once.
        quiet = Self.quietFrom(quiet, working: working > 0, worked: worked, now: now)
        worked = working > 0
        let mood = mark == .helmet ? .icon : Self.mood(waiting: NeedsYouIndex.shared.count, working: working, content: now < content, quietFor: now.timeIntervalSince(quiet))
        // Nothing will tell it when it has been quiet for long enough.
        nap?.cancel()
        if mood == .icon, mark != .helmet {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.draw() } }
            nap = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, Self.drowsy - now.timeIntervalSince(quiet) + 1), execute: w)
        }
        if !force, let shown, shown == (mark, mood) { return }
        shown = (mark, mood)
        // The three kittens at rest too, though the app's icon file has them: that file has a drawing of its own for small sizes, with
        // larger eyes, and the tile would jump with every change of mood.
        NSApp.applicationIconImage = mark.picture(mood)
    }

    /// The largest and the smallest of red, green and blue at each point, 0 to 255. For the checks.
    private static func colors(_ p: NSImage) -> [(max: Int, min: Int)]? {
        let w = Int(p.size.width), h = Int(p.size.height)
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let c = NSGraphicsContext(bitmapImageRep: r) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = c
        p.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let d = r.bitmapData else { return nil }
        return (0..<w * h).map { let o = $0 / w * r.bytesPerRow + $0 % w * 4, v = (0..<3).map { Int(d[o + $0]) }; return (v.max()!, v.min()!) }
    }

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let heap = DockMark.Mood.allCases.compactMap { DockMark.heap.art?[$0].flatMap(Brand.url).flatMap { try? Data(contentsOf: $0) } }
        check("app icon: the three kittens look different at work, asleep, asking and content", heap.count == 5 && Set(heap).count == 4, "\(heap.count) \(Set(heap).count)")
        // Only the eyes change: the corners of the tile, the ears and the ground are the same, point for point.
        let faces = DockMark.Mood.allCases.compactMap { DockMark.heap.picture($0, side: 128).flatMap(colors) }
        let moved = faces.dropFirst().map { f in zip(faces[0], f).enumerated().filter { abs($0.element.0.max - $0.element.1.max) > 24 && $0.offset / 128 < 40 }.count }
        check("app icon: only the kittens' eyes change", faces.count == 5 && moved.allSatisfy { $0 == 0 }, "\(moved)")
        for m in DockMark.allCases where m != .helmet && m != .heap {
            let all = DockMark.Mood.allCases.compactMap { m.svg($0) }
            check("app icon: \(m.title) is drawn in every mood", all.count == 5 && all.allSatisfy { NSImage(data: Data($0.utf8))?.isValid == true }, "\(all.count)")
            check("app icon: \(m.title) looks different awake, asleep, asking and content", Set([m.svg(.awake), m.svg(.asleep), m.svg(.asks), m.svg(.done)]).count == 4, "")
        }
        // The colors stand only where the white was: the kitten under them is the same, point for point.
        let plain = DockMark.loaf.picture(side: 128).flatMap(colors), mesh = DockMark.color.picture(side: 128).flatMap(colors)
        // Inside the tile's rim, which is lighter there on purpose.
        let sameKitten = zip(plain ?? [], mesh ?? []).enumerated().allSatisfy { i, p in
            !(20..<108).contains(i % 128) || !(24..<108).contains(i / 128) || p.0.max > 90 || abs(p.0.max - p.1.max) < 12
        }
        let colored = zip(plain ?? [], mesh ?? []).filter { a, b in a.min > 235 && b.max - b.min > 60 }.count
        check("app icon: Loaf in color has colors where Loaf has white, and the same kitten", plain?.count == mesh?.count && sameKitten && colored > 900, "\(colored) points in color")
        check("app icon: the helmet is still there", DockMark.helmet.picture(side: 128) != nil, "")
        check("app icon: a reached goal comes first, then what needs you, then what works",
              mood(waiting: 2, working: 2, content: true, quietFor: 0) == .done && mood(waiting: 1, working: 3, content: false, quietFor: 0) == .asks
              && mood(waiting: 0, working: 1, content: false, quietFor: 0) == .awake, "")
        let long = Date().addingTimeInterval(-600), now = Date()
        check("app icon: long work that has just ended is not a quiet while",
              quietFrom(long, working: false, worked: true, now: now) == now && quietFrom(long, working: false, worked: false, now: now) == long, "")
        check("app icon: it sleeps after a quiet while, not at once", mood(waiting: 0, working: 0, content: false, quietFor: 10) == .icon
              && mood(waiting: 0, working: 0, content: false, quietFor: drowsy) == .asleep, "")
    }
}

/// The marks to pick from, in the Look panel and Settings.
struct DockIconPick: View {
    @ObservedObject private var icon = DockIcon.shared
    var body: some View {
        HStack(spacing: 2) {
            ForEach(DockMark.allCases) { m in
                Button { icon.mark = m } label: {
                    Group { if let p = m.tile(side: 30) { Image(nsImage: p).resizable().interpolation(.high) } else { Color.clear } }
                        .frame(width: 30, height: 30)
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(icon.mark == m ? Theme.text1 : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(m == .helmet ? "Helmet, as before" : m.title + ". It shows when an agent works, needs you or is done.")
                .accessibilityLabel(m.title)
                .accessibilityAddTraits(icon.mark == m ? .isSelected : [])
            }
        }
    }
}

/// The app icon's mark, small: the helmet on its dark tile (Resources/make-icon-helmet.swift draws the same shapes).
struct HelmetMark: View {
    var size: CGFloat = 44

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
        HelmetGlyph()
            .fill(Color.white, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .background(shape.fill(LinearGradient(colors: [Color(nsColor: Theme.hex(0x262930)), Color(nsColor: Theme.hex(0x0C0D10))], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.15)))
            .accessibilityHidden(true)
    }
}

/// The helmet: a dome with a flat base, a visor cut out of it, and two block cursors for eyes. Drawn on the icon's
/// 120 point grid (the tile is its middle 108 points) and filled even-odd, so the visor is a hole and the eyes are solid.
struct HelmetGlyph: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 29, y: 82))
        p.addLine(to: CGPoint(x: 29, y: 61))
        p.addArc(center: CGPoint(x: 60, y: 61), radius: 31, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: 91, y: 82))
        p.addQuadCurve(to: CGPoint(x: 85, y: 88), control: CGPoint(x: 91, y: 88))
        p.addLine(to: CGPoint(x: 35, y: 88))
        p.addQuadCurve(to: CGPoint(x: 29, y: 82), control: CGPoint(x: 29, y: 88))
        p.closeSubpath()
        p.addRoundedRect(in: CGRect(x: 36, y: 51, width: 48, height: 26), cornerSize: CGSize(width: 13, height: 13), style: .circular)
        p.addRoundedRect(in: CGRect(x: 46.5, y: 57.5, width: 6.5, height: 13), cornerSize: CGSize(width: 2, height: 2), style: .circular)
        p.addRoundedRect(in: CGRect(x: 67, y: 57.5, width: 6.5, height: 13), cornerSize: CGSize(width: 2, height: 2), style: .circular)
        // The glyph sits 10% larger than its grid, about the middle, as on the icon.
        let s = r.width / 108 * 1.1
        let t = CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: s, y: s).translatedBy(x: -60, y: -60)
        return p.applying(t)
    }
}
