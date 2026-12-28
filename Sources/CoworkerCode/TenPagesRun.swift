import AppKit
import WebKit

/// `--ten-pages` (COWORKER_CODE_SUPPORT an empty folder): a chat with ten web pages in it, as an agent makes them. Watches,
/// frame by frame, that the chat stays at its end while they load, that what is being read stays still, that a chat opened
/// again has its height from the start, and that only the pages near the screen have a web view.
@MainActor
enum TenPages {
    private static var failed = 0
    private static func check(_ name: String, _ ok: Bool, _ more: String = "") {
        if !ok { failed += 1 }
        print((ok ? "PASS  " : "FAIL  ") + name + (more.isEmpty ? "" : ": " + more))
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in await go(); print(failed == 0 ? "ALL PASS" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1) }
    }

    /// The transcript as it is now: how far from its end, how tall it is, where each text is on the screen, and which one is
    /// being read (the nearest to the line ScrollFollow holds still).
    private struct Seen { var end: CGFloat, tall: CGFloat, at: [ObjectIdentifier: CGFloat], line: ObjectIdentifier? }
    private static func look() -> Seen? {
        guard let sv = ScrollFollow.current?.transcriptScrollView(), let doc = sv.documentView else { return nil }
        let b = sv.contentView.bounds
        var at: [ObjectIdentifier: CGFloat] = [:], line: (ObjectIdentifier, CGFloat)?
        func walk(_ v: NSView) {
            if let t = v as? FittingTextView {
                let r = t.convert(t.bounds, to: doc).offsetBy(dx: 0, dy: -b.minY), id = ObjectIdentifier(t)
                at[id] = r.minY
                if r.maxY > 0, r.minY < b.height {
                    let off = r.minY <= 90 && r.maxY >= 90 ? 0 : min(abs(r.minY - 90), abs(r.maxY - 90))
                    if line == nil || off < line!.1 { line = (id, off) }
                }
            }
            v.subviews.forEach(walk)
        }
        walk(doc)
        return Seen(end: doc.frame.height - b.maxY, tall: doc.frame.height, at: at, line: line?.0)
    }

    /// Looks every frame for so long: the farthest it was from the end, the least and most height, and how far the
    /// text being read moved while nobody scrolled.
    private static func watch(_ seconds: Double) async -> (end: CGFloat, low: CGFloat, high: CGFloat, moved: CGFloat, last: CGFloat) {
        var out: (end: CGFloat, low: CGFloat, high: CGFloat, moved: CGFloat, last: CGFloat) = (0, .infinity, 0, 0, 0), first: (ObjectIdentifier, CGFloat)?
        let until = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < until {
            if let s = look() {
                out.end = max(out.end, abs(s.end)); out.low = min(out.low, s.tall); out.high = max(out.high, s.tall)
                if let f = first, let y = s.at[f.0] { out.last = abs(y - f.1); out.moved = max(out.moved, out.last) } else if let id = s.line { first = (id, s.at[id]!) }
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
        return out
    }

    /// Web views alive, and what they and the app hold.
    private static func weight() -> (live: Int, mb: Double, app: Double) {
        var pids: Set<Int32> = []
        for p in LivePages.shared.everyone { if let w = p.web, let id = w.value(forKey: "_webProcessIdentifier") as? NSNumber { pids.insert(id.int32Value) } }
        var sum = 0.0
        for pid in pids where pid > 0 {
            var ri = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &ri) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
            if ok == 0 { sum += Double(ri.ri_phys_footprint) / 1_048_576 }
        }
        return (LivePages.shared.live, sum, WeightBench.footprint())
    }

    private static func scroll(by d: CGFloat) {
        guard let sv = ScrollFollow.current?.transcriptScrollView() else { return }
        ScrollFollow.current?.userScrolledUp()
        let c = sv.contentView
        c.scroll(to: c.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: c.bounds.minY + d), size: c.bounds.size)).origin)
        sv.reflectScrolledClipView(c)
    }

    private static func go() async {
        LookShots.offline = true
        try? await Task.sleep(for: .seconds(1.5))
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
        LookDemo.make()
        let model = AppModel.shared
        model.showDock = false
        Look.shared.files = .page
        w.setContentSize(NSSize(width: 1240, height: 860))
        let s = make(), other: AgentSession = LookDemo.calendar

        model.selection = .session(s.id)
        try? await Task.sleep(for: .seconds(1.2))
        var m = await watch(3)
        check("opened the first time: stays at its end while the pages say how tall they are", m.end < 3, String(format: "%.0f points off at most, %.0f to %.0f tall", m.end, m.low, m.high))

        // Read upwards, a screen or less at a time, waiting at each stop as a reader does.
        var worst: CGFloat = 0, live = 0, heavy = 0.0, stops = 0
        for _ in 0..<60 {
            guard let sv = ScrollFollow.current?.transcriptScrollView(), sv.contentView.bounds.minY > 1 else { break }
            for _ in 0..<12 { scroll(by: -40); try? await Task.sleep(for: .milliseconds(16)) }
            stops += 1
            m = await watch(0.7)
            if m.moved > 2 { print(String(format: "      stop %d: %.0f points, %.0f in the end, height %.0f to %.0f", stops, m.moved, m.last, m.low, m.high)) }
            worst = max(worst, m.moved)
            let g = weight()
            live = max(live, g.live); heavy = max(heavy, g.mb)
        }
        check("read from its end to its top: what is in view stays still", worst <= 2, String(format: "%.0f points at most, %d stops", worst, stops))
        check("never more than a few web views on the way", live <= 8, "\(live) of 10 at most, \(Int(heavy)) MB in them")
        print("      waiting \(Int(LivePages.rest) + 4) s for the ones out of sight to go")
        try? await Task.sleep(for: .seconds(LivePages.rest + 4))
        let near = weight()
        check("at rest only the pages near the screen have a web view", near.live <= 3, "\(near.live) alive, \(Int(near.mb)) MB in them, the app \(Int(near.app)) MB")

        // Back down in one go, over pages that are pictures by now.
        for _ in 0..<400 {
            guard let l = look(), l.end > 0.5 else { break }
            scroll(by: 120)
            try? await Task.sleep(for: .milliseconds(12))
        }
        m = await watch(2)
        check("flicked back down: nothing jumps when they come back", m.moved <= 2 && m.high - m.low < 3, String(format: "%.0f points, height %.0f to %.0f", m.moved, m.low, m.high))

        model.selection = .session(other.id)
        try? await Task.sleep(for: .seconds(1.5))
        model.selection = .session(s.id)
        try? await Task.sleep(for: .milliseconds(250))
        m = await watch(2.5)
        check("opened again: its height is right from the start", m.moved <= 2 && m.end < 3, String(format: "%.0f points moved, %.0f off its end", m.moved, m.end))

        // The window made narrower and back: every page has another height.
        for x in [1000.0, 860, 1240] {
            w.setContentSize(NSSize(width: x, height: 860))
            try? await Task.sleep(for: .seconds(1.2))
            m = await watch(0.8)
            check("a window \(Int(x)) wide: still at its end", m.end < 3, String(format: "%.0f points off", m.end))
        }
        model.selection = .session(other.id)
        let left = CACurrentMediaTime()
        while LivePages.shared.live > 0, CACurrentMediaTime() - left < LivePages.rest + 12 { try? await Task.sleep(for: .milliseconds(100)) }
        let gone = weight(), took = CACurrentMediaTime() - left
        check("another chat open: soon no web view is left", gone.live == 0, String(format: "%d alive after %.1f s, the app %.0f MB", gone.live, took, gone.app))
        try? await Task.sleep(for: .seconds(1))
        let kept = LivePages.shared.everyone.filter { $0.place.chat == s.id }
        check("each page left a picture for when you come back", kept.allSatisfy { $0.still != nil }, "\(kept.filter { $0.still != nil }.count) of \(kept.count), \(kept.reduce(0) { $0 + ($1.still?.image.count ?? 0) } / 1024) KB; without: \(kept.filter { $0.still == nil }.map { $0.url.lastPathComponent })")
    }

    private static func make() -> AgentSession {
        let out = LookDemo.root.appendingPathComponent("ten", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let s = AppModel.shared.sessions.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "Ten pages")
        s.engineId = "demo-" + s.id.uuidString
        var items: [TItem] = []
        for i in 0..<10 {
            // Short and tall ones; every third says late how tall it is, one fills its window, one is taller than is shown.
            let rows = [6, 14, 3, 22, 9, 60, 11, 5, 17, 8][i], late = i % 3 == 1, fills = i == 7
            let body = fills ? "<div style='height:100vh;background:linear-gradient(#ccd,#89a)'></div>"
                : (0..<rows).map { "<p>Row \($0 + 1) of page \(i + 1), with some words that wrap when the chat is narrow and stay on one line when it is wide enough for them.</p>" }.joined()
            let grow = late ? "<script>setTimeout(function(){var d=document.createElement('div');d.style.cssText='height:180px;background:rgba(128,128,128,.2)';document.body.insertBefore(d,document.body.firstChild)},700)</script>" : ""
            let u = out.appendingPathComponent("page-\(i + 1).html")
            try? "<!doctype html><meta charset=utf-8><style>:root{color-scheme:light dark}body{margin:0;font:14px/1.5 -apple-system}p{margin:0;padding:6px 0}</style>\(body)\(grow)".write(to: u, atomically: true, encoding: .utf8)
            items += [TItem(kind: .user, text: "And number \(i + 1)?"),
                      TItem(kind: .assistant, text: "Here is number \(i + 1), with a line before it.\n\n<artifact path=\"\(u.path)\" title=\"Page \(i + 1)\"/>\n\nAnd a line after it that says what to look at.\n\nThen one more paragraph, long enough to be read: the first column has the day, the second has what was booked, and the third says how many people came."),
                      TItem(kind: .result)]
        }
        s.items = items
        return s
    }
}
