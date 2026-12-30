import AppKit
import SwiftUI

/// `--render-torture` on a copy of the data folder: real agent streams (recorded with `claude -p --output-format
/// stream-json --include-partial-messages` into RT_DIR, default /tmp/cc-rec: long.jsonl, tools.jsonl, cards.jsonl) are
/// replayed through the real engine into four chats at once (the open one, two side chats, one in the background),
/// over 300 rows of real history, while the page is scrolled, chats and tabs switched, the window resized, panels and
/// the text size changed. Every 250 ms what is on screen is checked:
/// - text cut off or with space under it (each text view against its text laid out at its own width),
/// - text views overlapping, rows overlapping or with a gap between them,
/// - a blank transcript (from the window's pixels), and main-thread hitches.
/// The first few of each kind get a screenshot in /tmp/cc-rt. RT_SPEED, RT_ROUNDS, RT_SEED tune it.
@MainActor
enum RenderTorture {
    static var counts: [String: Int] = [:]
    static var details: [String: [String]] = [:]
    static var start = Date()
    static var lastAction = "start"
    static var hitches = 0, maxHitch = 0.0, maxAudit = 0.0, lateTime = 0.0
    private static var lastTick = Date()
    private static var measured: [Int: (ver: Int, w: CGFloat, need: CGFloat)] = [:]
    /// Each kind's stretches of time: flags less than 1.2 s apart are one stretch.
    static var episodes: [String: [(from: Double, to: Double, after: String)]] = [:]
    static var auditSpent = 0.0, hitchActions: [String] = []
    private static var lastInk = Date.distantPast
    static var out = "/tmp/cc-rt"
    static var activity: NSObjectProtocol?
    /// While reading (scrolled up, not following): the row at the top and where it was, to catch the page moving
    /// under the reader with no scroll of theirs.
    static var reading: (row: String, y: CGFloat, at: Date)?
    static var settling: (row: String, y: CGFloat, at: Date)?

    /// A copy of the history with new ids (and parents pointing at them), so two chats never share row ids.
    static func fresh(_ items: [TItem]) -> [TItem] {
        var map: [String: String] = [:]
        for i in items { map[i.id] = UUID().uuidString }
        return items.map { i in
            var c = i
            c.id = map[i.id] ?? UUID().uuidString
            if let p = i.parent { c.parent = map[p] ?? p }
            return c
        }
    }

    struct Rand { var s: UInt64; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }

    static func run() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            w.setContentSize(NSSize(width: 1320, height: 880))
            let model = AppModel.shared
            let env = ProcessInfo.processInfo.environment
            // Runs side by side each get their own place on the screen, offset so none is fully covered.
            if let slot = Int(env["RT_SLOT"] ?? ""), let screen = NSScreen.main?.visibleFrame {
                w.setFrameTopLeftPoint(NSPoint(x: screen.minX + CGFloat(slot) * 130, y: screen.maxY - CGFloat(slot) * 70))
            }
            let dir = env["RT_DIR"] ?? "/tmp/cc-rec"
            func load(_ n: String) -> [String] {
                ((try? String(contentsOfFile: "\(dir)/\(n).jsonl", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            }
            let long = load("long"), tools = load("tools"), cards = load("cards")
            guard env["RT_SHOTS"] == "only" || (!long.isEmpty && !tools.isEmpty && !cards.isEmpty) else { print("no recordings in \(dir)"); exit(1) }
            let speed = Double(env["RT_SPEED"] ?? "") ?? 1.5
            let rounds = Int(env["RT_ROUNDS"] ?? "") ?? 2
            var rng = Rand(s: UInt64(env["RT_SEED"] ?? "") ?? 0x9E3779B97F4A7C15)
            out = env["RT_OUT"] ?? "/tmp/cc-rt"
            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            // Several runs side by side: none of them throttled as a hidden app.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "render torture")
            let keep = Int(env["RT_HISTORY"] ?? "") ?? 0

            // Real history to draw under the streams (copied in, never sent: these engines never start a CLI).
            let wanted = env["RT_BASE"]
            guard let base = (wanted.flatMap { w in model.sessions.sessions.first { $0.title == w } })
                    ?? model.sessions.sessions.filter({ !$0.side && $0.kind != .fan }).max(by: { $0.items.count < $1.items.count }) else {
                print("no history"); exit(1)
            }
            let own = base.items.filter { $0.meta["inherited"] != "1" }
            let history = Array(keep > 0 ? Array(own.suffix(keep)) : own).map { var i = $0; i.live = false; return i }
            @MainActor func root(_ title: String) -> AgentSession {
                let s = model.sessions.create(provider: .claude, cwd: NSTemporaryDirectory(), title: title)
                s.items = fresh(history)
                return s
            }
            let a = root("Torture A"), b = root("Torture B")
            var sides: [AgentSession] = []
            for i in 1...3 {
                let c = model.sessions.create(provider: .claude, cwd: a.cwd, parent: a, kind: .fork, title: "btw: side \(i)")
                c.side = true
                c.items = fresh(Array(history.suffix(40))).map { var x = $0; x.meta["inherited"] = "1"; return x }
                c.append(.note("Side chat on the conversation so far"))
                sides.append(c)
            }
            // More chats streaming at once, in the background (the sidebar shows them working): the load of a dozen
            // sub-sessions running together, which froze the app.
            let extra = Int(env["RT_STREAMS"] ?? "") ?? 0
            var loads: [AgentSession] = []
            for i in 0..<extra {
                let s = model.sessions.create(provider: .claude, cwd: NSTemporaryDirectory(), title: "Load \(i + 1)")
                s.items = fresh(Array(history.suffix(200)))
                loads.append(s)
            }
            model.selection = .session(a.id)
            for c in sides.reversed() { model.openDock(.chat(c.id)) }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            print("history \(history.count) items from \(base.title); stack \(TranscriptView.lazyStack ? "lazy" : "eager"); streams long \(long.count), tools \(tools.count), cards \(cards.count) lines; speed \(speed)")

            // RT_SHOTS: compact chat and find, captured before the streams start.
            if env["RT_SHOTS"] != nil {
                UserDefaults.standard.set(true, forKey: "compactChat")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let sv = Stress.transcriptScroll(w), let doc = sv.documentView {
                    ScrollFollow.current?.userScrolledUp()
                    sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - sv.contentView.bounds.height - 1400)))
                    sv.reflectScrolledClipView(sv.contentView)
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                Shots.capture(w, out + "/compact.png")
                UserDefaults.standard.set(false, forKey: "compactChat")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                FindBus.shared.open(env["RT_FIND"] ?? "layout")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                Shots.capture(w, out + "/find.png")
                FindBus.shared.previous()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Shots.capture(w, out + "/find-prev.png")
                // A selection across the transcript: from inside one text view to inside one three views further down.
                FindBus.shared.open(""); try? await Task.sleep(nanoseconds: 300_000_000)
                if let sv = Stress.transcriptScroll(w), let content = w.contentView {
                    var tvs: [(NSRect)] = []
                    func walk(_ v: NSView) {
                        if let t = v as? FittingTextView, !t.visibleRect.isEmpty {
                            let r = t.convert(t.bounds, to: nil)
                            if r.height > 20 && sv.convert(sv.bounds, to: nil).insetBy(dx: 0, dy: 90).intersects(r) { tvs.append(r) }
                        }
                        v.subviews.forEach(walk)
                    }
                    walk(content)
                    tvs.sort { $0.maxY > $1.maxY }      // window coordinates: top first
                    if tvs.count >= 3 {
                        let a = NSPoint(x: tvs[0].minX + 30, y: tvs[0].maxY - 8), b = NSPoint(x: tvs[2].minX + 60, y: tvs[2].minY + 6)
                        let text = CrossSelect.shared.simulate(from: a, to: b, in: w)
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        Shots.capture(w, out + "/select.png")
                        print("cross selection: \(tvs.count) text views in view, copied \(text.count) characters, \(text.components(separatedBy: "\n\n").count) pieces")
                        print("copied starts: " + String(text.prefix(80)).replacingOccurrences(of: "\n", with: " / "))
                        print("copied ends: " + String(text.suffix(80)).replacingOccurrences(of: "\n", with: " / "))
                        CrossSelect.shared.clear()
                    } else {
                        print("cross selection: only \(tvs.count) text views in view")
                    }
                }
                print("shots: compact.png, find.png, find-prev.png, select.png")
                if env["RT_SHOTS"] == "only" { exit(0) }
            }
            start = Date()
            startHitchWatch()
            // The app's own freeze watch (and its loop breaker), as in the installed app.
            Diagnostics.start(watchOnly: true)
            for round in 1...rounds {
                lastAction = "round \(round) starts"
                var jobs: [(AgentSession, [String], String)] = [
                    (a, long, "Explain how SwiftUI lays out views, in depth."),
                    (sides[0], tools, "Review the Swift files in this folder."),
                    (sides[1], cards, "Write the report with the artifacts."),
                    (b, long, "Explain how SwiftUI lays out views, in depth."),
                ]
                for (i, s) in loads.enumerated() { jobs.append((s, [long, tools, cards][i % 3], "Background load \(i + 1).")) }
                if round == 1, extra > 0 {
                    // A profile of the main thread under that load.
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    p.arguments = [String(getpid()), "6", "-mayDie", "-file", out + "/load-sample.txt"]
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { try? p.run() }
                }
                var running = jobs.count
                for (s, lines, prompt) in jobs {
                    Task { @MainActor in await replay(lines, into: s, prompt: prompt, speed: speed); running -= 1 }
                }
                var ticks = 0
                while running > 0 && ticks < 2400 {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    ticks += 1
                    audit(w, main: a)
                    if ticks % 6 == 0 { act(&rng, w, a: a, b: b, sides: sides) }
                }
                for _ in 0..<12 { try? await Task.sleep(nanoseconds: 250_000_000); audit(w, main: a) }
                print("round \(round) done at \(Int(Date().timeIntervalSince(start))) s")
            }
            report()
        }
    }

    /// One recorded turn through the real engine, paced like the CLI (a word delta every ~14 ms, other events slower).
    static func replay(_ lines: [String], into s: AgentSession, prompt: String, speed: Double) async {
        let e = ClaudeEngine(session: s)
        s.engine = e
        s.upNext = []
        s.append(TItem(kind: .user, text: prompt))
        s.state = .running
        s.turnStart = Date()
        for line in lines where line.contains("\"type\"") {
            let wait = (line.contains("content_block_delta") ? 14.0 : 70.0) / speed
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000))
            e.replay(line)
        }
        if s.state.busy { s.state = .idle }
    }

    // MARK: actions

    /// The row at the top of chat A while reading it (not following), or nil.
    static func topRow(_ w: NSWindow, _ a: AgentSession) -> String? {
        guard AppModel.shared.selection == .session(a.id), let f = ScrollFollow.current, !f.follow, let spans = RowSpanDebug.spans[a.id] else { return nil }
        let h = Stress.transcriptScroll(w)?.frame.height ?? 800
        return spans.filter { $0.maxY > SessionHeader.height + 4 && $0.minY < h }.sorted { $0.minY < $1.minY }.first?.id
    }
    static var aPlace: String?
    static var placeChecks = 0

    /// After a panel toggle, a text size change or coming back to chat A: the row that was at the top is there again.
    static func checkPlace(_ before: String?, _ what: String, _ w: NSWindow, _ a: AgentSession) {
        guard let before else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard let now = topRow(w, a) else { return }
            placeChecks += 1
            if now != before, let spans = RowSpanDebug.spans[a.id], let row = spans.first(where: { $0.id == before }),
               row.minY < SessionHeader.height - 80 || row.minY > (Stress.transcriptScroll(w)?.frame.height ?? 800) {
                flag("lost place", String(format: "%@: the row you were reading moved to %.0f pt", what, row.minY), w)
            } else if now != before, RowSpanDebug.spans[a.id]?.contains(where: { $0.id == before }) == false {
                flag("lost place", "\(what): the row you were reading is no longer near the view", w)
            }
        }
    }

    static func act(_ r: inout Rand, _ w: NSWindow, a: AgentSession, b: AgentSession, sides: [AgentSession]) {
        let model = AppModel.shared
        reading = nil
        settling = nil
        let before = topRow(w, a)
        defer {
            if lastAction.contains("side panel") || lastAction.contains("sidebar") || lastAction.hasPrefix("opened side chat") || lastAction.hasPrefix("text size") {
                checkPlace(before, lastAction, w, a)
            }
            if lastAction == "switched to B" { aPlace = before }
            if lastAction == "switched to A" { checkPlace(aPlace, "came back to A", w, a); aPlace = nil }
        }
        switch r.next() % 10 {
        case 0:
            // The wheel, up or down, in a burst like a flick.
            if let sv = Stress.transcriptScroll(w) {
                let up = r.next() % 3 != 0
                let n = 4 + Int(r.next() % 10)
                let dys: [Int32] = (0..<n).map { _ in Int32(20 + r.next() % 140) * (up ? 1 : -1) }
                wheel(dys, over: sv, in: w)
                lastAction = "wheel \(up ? "up" : "down") \(dys.reduce(0, +).magnitude) pt"
            }
        case 1:
            if let sv = Stress.transcriptScroll(w), let doc = sv.documentView {
                ScrollFollow.current?.userScrolledUp()
                let y = CGFloat(r.next() % UInt64(max(1, Int(doc.frame.height - sv.contentView.bounds.height))))
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
                lastAction = "scrolled the chat to \(Int(y))"
            }
        case 2:
            if let sv = Stress.transcriptScroll(w), let doc = sv.documentView {
                sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - sv.contentView.bounds.height)))
                sv.reflectScrolledClipView(sv.contentView)
                lastAction = "scrolled the chat to the end"
            }
        case 3:
            let width = 980 + CGFloat(r.next() % 700)
            w.setContentSize(NSSize(width: width, height: 880))
            lastAction = "resized the window to \(Int(width))"
        case 4:
            withAnimation(.snappy(duration: 0.2)) { model.showSidebar.toggle() }
            lastAction = model.showSidebar ? "showed the sidebar" : "hid the sidebar"
        case 5:
            withAnimation(.snappy(duration: 0.2)) { model.showDock.toggle() }
            lastAction = model.showDock ? "showed the side panel" : "hid the side panel"
        case 6:
            let c = sides[Int(r.next() % UInt64(sides.count))]
            model.showDock = true
            model.openDock(.chat(c.id))
            lastAction = "opened side chat \(c.title)"
        case 7:
            model.selection = .session(model.selection == .session(a.id) ? b.id : a.id)
            lastAction = "switched to \(model.selection == .session(a.id) ? "A" : "B")"
        case 8:
            let size = [13.0, 15.0, 17.0][Int(r.next() % 3)]
            UserDefaults.standard.set(size, forKey: Prefs.textSize)
            lastAction = "text size \(Int(size))"
        default:
            // A side chat's own scroll.
            let main = Stress.transcriptScroll(w)
            var others: [NSScrollView] = []
            func walk(_ v: NSView) {
                if let sv = v as? NSScrollView, sv !== main, let doc = sv.documentView, doc.frame.height > sv.contentView.bounds.height + 200,
                   sv.frame.width > 250, !(doc is NSTextView) { others.append(sv) }
                v.subviews.forEach(walk)
            }
            if let c = w.contentView { walk(c) }
            let mainX = main.map { $0.convert($0.bounds, to: nil).maxX } ?? 0
            if let sv = others.first(where: { $0.convert($0.bounds, to: nil).minX >= mainX - 1 }), let doc = sv.documentView {
                let y = CGFloat(r.next() % UInt64(max(1, Int(doc.frame.height - sv.contentView.bounds.height))))
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
                lastAction = "scrolled a side chat to \(Int(y))"
            }
        }
    }

    // MARK: checks

    static func audit(_ w: NSWindow, main: AgentSession) {
        let t0 = Date()
        defer { let d = Date().timeIntervalSince(t0); maxAudit = max(maxAudit, d); auditSpent += d }
        guard let content = w.contentView else { return }
        var views: [(FittingTextView, NSRect)] = []
        func walk(_ v: NSView) {
            if let tv = v as? FittingTextView, !tv.isHiddenOrHasHiddenAncestor, !tv.visibleRect.isEmpty {
                views.append((tv, tv.convert(tv.bounds, to: nil)))
            }
            v.subviews.forEach(walk)
        }
        // As it will be drawn: words that just came in are laid out first.
        content.layoutSubtreeIfNeeded()
        walk(content)
        // Text cut off, or space left under it: the view's height against its text laid out at the view's width.
        for (tv, _) in views {
            guard let ts = tv.textStorage, ts.length > 0, tv.bounds.width > 20 else { continue }
            let key = tv.serial
            var need: CGFloat
            if let m = measured[key], m.ver == tv.textVersion, m.w == tv.bounds.width { need = m.need }
            else { need = FittingTextView.measure(ts, width: tv.bounds.width) }
            measured[key] = (tv.textVersion, tv.bounds.width, need)
            let diff = tv.bounds.height - need
            let what = String(ts.string.prefix(50)).replacingOccurrences(of: "\n", with: " ")
            if diff < -3 { flag("text cut off", String(format: "%.0f wide: shows %.0f of %.0f pt, \"%@\"", tv.bounds.width, tv.bounds.height, need, what), w) }
            else if diff > 40 { flag("space under text", String(format: "%.0f wide: %.0f pt tall for %.0f pt of text, \"%@\"", tv.bounds.width, tv.bounds.height, need, what), w) }
        }
        // Text views overlapping each other in the same scroll view.
        let groups = Dictionary(grouping: views) { ObjectIdentifier($0.0.enclosingScrollView ?? content) }
        for (_, g) in groups where g.count > 1 {
            for i in 0..<(g.count - 1) {
                for j in (i + 1)..<g.count {
                    let x = g[i].1.intersection(g[j].1)
                    if x.height > 3 && x.width > 20 {
                        flag("text over text", String(format: "%.0f pt overlap: \"%@\" and \"%@\"", x.height,
                                                      String((g[i].0.textStorage?.string ?? "").prefix(30)), String((g[j].0.textStorage?.string ?? "").prefix(30))), w)
                    }
                }
            }
        }
        // Rows of the open chat: overlapping, or a gap bigger than the row spacing.
        if AppModel.shared.selection == .session(main.id), let spans = RowSpanDebug.spans[main.id] {
            let shown = spans.filter { $0.maxY - $0.minY >= 1 }.sorted { $0.minY < $1.minY }
            for (p, n) in zip(shown, shown.dropFirst()) {
                let gap = n.minY - p.maxY
                if gap < -3 { flag("row over row", String(format: "rows overlap by %.0f pt (%@, %@)", -gap, String(p.id.prefix(8)), String(n.id.prefix(8))), w) }
                else if gap > 14 + 50 {
                    let empties = spans.filter { $0.maxY - $0.minY < 1 && $0.minY > p.maxY - 1 && $0.minY < n.minY + 1 }.count
                    flag("gap between rows", String(format: "%.0f pt gap, %d empty rows in it (%@ to %@)", gap, empties, String(p.id.prefix(8)), String(n.id.prefix(8))), w)
                }
            }
        }
        // The page moving under the reader: scrolled up (not following), the top row must stay where it is while
        // the streams go on, until the next scroll, resize, text size or chat switch.
        if AppModel.shared.selection == .session(main.id), let follow = ScrollFollow.current, !follow.follow,
           let spans = RowSpanDebug.spans[main.id], lastAction.hasPrefix("wheel up") || lastAction.hasPrefix("scrolled the chat to") && !lastAction.hasSuffix("end") {
            let inView = spans.filter { $0.maxY > SessionHeader.height && $0.minY < (Stress.transcriptScroll(w)?.frame.height ?? 800) }.sorted { $0.minY < $1.minY }
            if let r = reading, let now = spans.first(where: { $0.id == r.row }) {
                if abs(now.minY - r.y) > 30 {
                    flag("moved while reading", String(format: "the row at the top moved %.0f pt with no scroll", now.minY - r.y), w)
                    reading = (r.row, now.minY, Date())
                }
            } else if let first = inView.first {
                // The mark is set once the page has stood still for one check (the scroll itself is over).
                if let p = settling, p.row == first.id, abs(p.y - first.minY) < 2 { reading = (first.id, first.minY, Date()); settling = nil }
                else { settling = (first.id, first.minY, Date()) }
            }
        } else {
            reading = nil
        }
        if let sv = Stress.transcriptScroll(w), let h = sv.documentView?.frame.height { maxDoc = max(maxDoc, h) }
        // A blank transcript, from the pixels (once a second: a window image costs a few milliseconds).
        if Date().timeIntervalSince(lastInk) > 1, let sv = Stress.transcriptScroll(w), sv.window != nil {
            lastInk = Date()
            let ink = LiveScroll.inkShown(w, in: sv)
            if ink < 0.003 {
                if windowInk(w) < 0.003 { captureFails += 1 }
                else { flag("blank page", String(format: "ink %.4f in the open chat; ", ink) + blankDump(sv), w) }
            }
        }
    }

    static var captureFails = 0
    static var maxDoc: CGFloat = 0

    /// Ink anywhere in the window: none at all means the window image itself failed (a covered window, mid-switch).
    static func windowInk(_ w: NSWindow) -> Double {
        guard let img = Shots.windowImage(w) else { return 0 }
        let rep = NSBitmapImageRep(cgImage: img)
        let bg = rep.colorAt(x: 4, y: rep.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
        var ink = 0, total = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 12) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 12) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let b = bg else { continue }
                total += 1
                if abs(c.redComponent - b.redComponent) + abs(c.greenComponent - b.greenComponent) + abs(c.blueComponent - b.blueComponent) > 0.35 { ink += 1 }
            }
        }
        return total == 0 ? 0 : Double(ink) / Double(total)
    }

    /// What the scroll view, its text views and SwiftUI's row positions say while the page is blank.
    static func blankDump(_ sv: NSScrollView) -> String {
        let clip = sv.contentView.bounds
        let doc = sv.documentView
        var tvs = 0, tvIn = 0, lo = CGFloat.infinity, hi = -CGFloat.infinity
        func walk(_ v: NSView) {
            if let tv = v as? FittingTextView {
                tvs += 1
                let r = tv.convert(tv.bounds, to: sv.contentView)
                if r.intersects(clip) { tvIn += 1 }
                lo = min(lo, r.minY); hi = max(hi, r.maxY)
            }
            v.subviews.forEach(walk)
        }
        if let d = doc { walk(d) }
        var rows = "no rows"
        if case .session(let id) = AppModel.shared.selection, let spans = RowSpanDebug.spans[id], !spans.isEmpty {
            let h = sv.frame.height
            rows = String(format: "rows %d, %d in view, from %.0f to %.0f (view 0 to %.0f)", spans.count,
                          spans.filter { $0.maxY > 0 && $0.minY < h }.count, spans.map(\.minY).min() ?? 0, spans.map(\.maxY).max() ?? 0, h)
        }
        return String(format: "%@ clip y %.0f to %.0f, %@ %.0f tall; text views %d, %d in view, from %.0f to %.0f; %@; following %@",
                      String(describing: type(of: sv)), clip.minY, clip.maxY, doc.map { String(describing: type(of: $0)) } ?? "no document",
                      doc?.frame.height ?? -1, tvs, tvIn, lo, hi, rows, (ScrollFollow.current?.follow ?? false) ? "yes" : "no")
    }

    /// A wheel flick: what the app's wheel monitor does on a turn upward (stop following), then the page moved in
    /// steps a frame apart, as a trackpad moves it. (Synthesized wheel events reached no window.)
    static func wheel(_ dys: [Int32], over sv: NSScrollView, in w: NSWindow) {
        if dys.contains(where: { $0 > 0 }) { ScrollFollow.current?.userScrolledUp() }
        for (i, dy) in dys.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.016) {
                guard let doc = sv.documentView else { return }
                let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
                let y = min(maxY, max(0, sv.contentView.bounds.minY - CGFloat(dy)))
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }
    static var wheelChecked = false

    static func flag(_ kind: String, _ detail: String, _ w: NSWindow) {
        counts[kind, default: 0] += 1
        let t = Date().timeIntervalSince(start)
        var eps = episodes[kind, default: []]
        if let last = eps.last, t - last.to < 1.2 { eps[eps.count - 1].to = t } else { eps.append((t, t, lastAction)) }
        episodes[kind] = eps
        var list = details[kind, default: []]
        if list.count < 6 {
            let n = list.count + 1
            let shot = "\(out)/\(kind.replacingOccurrences(of: " ", with: "-"))-\(n).png"
            if n <= 3 { Shots.capture(w, shot) }
            list.append(String(format: "%.1f s, after \"%@\": %@%@", Date().timeIntervalSince(start), lastAction, detail, n <= 3 ? " [\(shot)]" : ""))
            details[kind] = list
        }
    }

    static func startHitchWatch() {
        lastTick = Date()
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated {
                // The checks' own time doesn't count: only what the app spent.
                let gap = Date().timeIntervalSince(lastTick) - auditSpent
                lastTick = Date()
                auditSpent = 0
                if gap > 0.1 { lateTime += gap - 0.05 }
                if gap > 0.25 {
                    hitches += 1
                    if gap > maxHitch { maxHitch = gap }
                    if hitchActions.count < 8 { hitchActions.append(String(format: "%.0f ms at %.1f s after \"%@\"", gap * 1000, Date().timeIntervalSince(start), lastAction)) }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    static func report() {
        let ran = Date().timeIntervalSince(start)
        print(String(format: "ran %.0f s; main-thread hitches over 250 ms: %d (worst %.0f ms); slowest check %.0f ms; main thread late %.0f%% of the time",
                     ran, hitches, maxHitch * 1000, maxAudit * 1000, lateTime / max(1, ran) * 100))
        for h in hitchActions { print("  hitch " + h) }
        if captureFails > 0 { print("  window captures that failed (not counted): \(captureFails)") }
        if !LoopBreaker.shared.tripped.isEmpty { print("  loop breaker tripped for \(LoopBreaker.shared.tripped.count) chat(s)") }
        print("  place checks after panels, text size and switching back: \(placeChecks)")
        print("  text sizes asked: \(RenderProbe.total), at a narrow width \(RenderProbe.narrow), at no width \(RenderProbe.unspecified); document tallest \(Int(maxDoc)) pt")
        try? RenderProbe.stacks.joined(separator: "\n\n").write(toFile: out + "/narrow-stacks.txt", atomically: true, encoding: .utf8)
        if counts.isEmpty { print("RENDER PASS"); exit(0) }
        print("RENDER FAIL")
        for (k, n) in counts.sorted(by: { $0.value > $1.value }) {
            let eps = episodes[k] ?? []
            print("  \(k): \(n), in \(eps.count) stretches: " + eps.prefix(8).map { String(format: "%.1f-%.1f s (after \"%@\")", $0.from, $0.to, $0.after) }.joined(separator: ", "))
            for d in details[k] ?? [] { print("     " + d) }
        }
        exit(1)
    }
}

/// The open chat's row positions (TranscriptView reports them), for the torture checks.
@MainActor
enum RowSpanDebug {
    static var spans: [UUID: [RowSpan]] = [:]
}
