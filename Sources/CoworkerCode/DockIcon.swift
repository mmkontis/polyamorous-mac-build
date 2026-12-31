import SwiftUI
import AppKit
import Combine

// The app's icon in the Dock, by choice (View › Look…): the three pages of the brand (docs/brand), or the helmet from the beginning.
// The front page shows how it goes: a line of it is lit while an agent works and for a while after, an amber dot stands on it when one
// needs you, a tick for a moment when a goal is reached, and no line is lit when nothing has gone on for a while.

enum DockMark: String, CaseIterable, Identifiable {
    case pages, helmet
    var id: String { rawValue }
    var title: String { self == .pages ? "Three pages" : "Helmet" }

    enum Mood: String, CaseIterable { case icon, awake, asleep, asks, done }

    /// Pictures, made by docs/brand/tools/make-sheets.py: only the front page's lines change.
    var art: [Mood: Brand.Art]? { self == .pages ? [.icon: .icon, .awake: .icon, .asks: .iconAsks, .done: .iconDone, .asleep: .iconAsleep] : nil }

    /// As the Dock wants it, with the room around the tile that Mac icons have.
    @MainActor func picture(_ m: Mood = .icon, side: CGFloat = 512) -> NSImage? {
        guard let p = art?[m].flatMap(Brand.image) else { return self == .helmet ? Self.helmetPicture(side) : nil }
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

    private init() { mark = UserDefaults.standard.string(forKey: Self.key).flatMap(DockMark.init(rawValue:)) ?? .pages }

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
        // At rest too, though the app's icon file has the same: that file has a drawing of its own for small sizes, and the tile would
        // jump with every change of mood.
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
        let pages = DockMark.Mood.allCases.compactMap { DockMark.pages.art?[$0].flatMap(Brand.url).flatMap { try? Data(contentsOf: $0) } }
        check("app icon: the pages look different at work, at rest, asking and done", pages.count == 5 && Set(pages).count == 4, "\(pages.count) \(Set(pages).count)")
        // Only the front page changes: the ground and the pages behind it are the same, point for point.
        let faces = DockMark.Mood.allCases.compactMap { DockMark.pages.picture($0, side: 128).flatMap(colors) }
        let moved = faces.dropFirst().map { f in zip(faces[0], f).enumerated().filter { abs($0.element.0.max - $0.element.1.max) > 24 && !((38..<90).contains($0.offset % 128) && (32..<98).contains($0.offset / 128)) }.count }
        check("app icon: only the front page changes", faces.count == 5 && moved.allSatisfy { $0 == 0 }, "\(moved)")
        check("app icon: one picked before that is no longer there gives way to the pages", DockMark(rawValue: "loaf") == nil && DockMark(rawValue: "heap") == nil, "")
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
