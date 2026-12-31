import AppKit
import SwiftUI

/// Self-test checks (--units) for the slim bar (SlimRail.swift, SlimList.swift), your icon (You.swift) and a new chat's
/// page (NewChat.swift).
@MainActor
enum SlimTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // The lists as they come, whatever sort an earlier run of a test left in the settings all of them share.
        let sort = UserDefaults.standard.string(forKey: SidebarSort.key)
        UserDefaults.standard.removeObject(forKey: SidebarSort.key)
        defer { UserDefaults.standard.set(sort, forKey: SidebarSort.key) }
        placesChecks(check)
        projectChecks(check)
        markChecks(check)
        signChecks(check)
        DoneToastTests.unitChecks(check)
        FinishedTests.unitChecks(check)
        listChecks(check)
        pointerChecks(check)
        youChecks(check)
        pageChecks(check)
        tabChecks(check)
    }

    // MARK: the row under the pointer

    /// A row that never heard that the pointer left it gives way to the next one, and so do all when the pointer leaves the list.
    static func pointerChecks(_ check: (String, Bool, String) -> Void) {
        final class Row { var on = true }
        let rows = [Row(), Row()]
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 60, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                Color.clear.frame(width: 40, height: 20).modifier(SlimHover(on: Binding(get: { rows[i].on }, set: { rows[i].on = $0 })))
            }
        })
        w.orderFront(nil)
        func rest() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
        rest()
        SlimPointer.entered.send(UUID()); rest()
        let next = rows.map(\.on)
        for r in rows { r.on = true }
        SlimPointer.entered.send(nil); rest()
        let left = rows.map(\.on)
        w.orderOut(nil); w.contentView = nil
        check("list: only one row is under the pointer, and none once it has left the list", next == [false, false] && left == [false, false], "\(next) \(left)")
    }

    // MARK: the side panel's tabs

    static func tabChecks(_ check: (String, Bool, String) -> Void) {
        typealias R = TabRow
        let four = ["Side chat", "Files", "Browser", "Tasks"].map(R.name), panel = 392 - (PanelInset.edge - R.lead) - R.end - R.plus
        check("tabs: the four usual ones fit the panel as it comes, with their names in full", R.names(four, room: panel - R.around * 4) == four && four.reduce(R.around * 4, +) <= panel, "\(four) in \(panel)")
        let long = R.name("Which weeks are read ahead?"), room = R.widths([long, long, 60], signs: [true, false, false], room: 340), tight = R.widths([long, 60, 60, 60], signs: [true, false, false, false], room: 330)
        check("tabs: a sign takes its room from its own name, not from the others", room[0] == room[1] && room[2] == 60 + R.around && tight[0] == 72 + R.around && R.widths([long], signs: [true], room: 900)[0] == long + R.sign + R.around, "\(room) \(tight)")
        check("tabs: too many give way from the longest down", R.names([200, 100, 50], room: 250) == [100, 100, 50] && R.names([200, 100, 50], room: 200) == [75, 75, 50], "\(R.names([200, 100, 50], room: 200))")
        check("tabs: none is cut under 72, a short one never", R.names([200, 100, 50], room: 100) == [72, 72, 50] && R.names([90, 90], room: 0) == [72, 72], "")
        check("tabs: one very long name stops at 240, and none at all is fine", R.names([900], room: 2000) == [240] && R.names([], room: 100) == [], "")
        let w: [CGFloat] = [100, 60, 140, 80]
        let L = { (from: Int, dx: CGFloat) in R.landing(w, from: from, dx: dx) }
        check("tabs: one lands past a neighbor once its edge is over that one's middle", L(0, 29) == 0 && L(0, 31) == 1 && L(3, -69) == 3 && L(3, -71) == 2 && L(1, 71) == 2 && L(2, -31) == 1, "")
        check("tabs: pulled far out it is first or last", L(2, -900) == 0 && L(0, 900) == 3 && L(3, 900) == 3 && L(0, -900) == 0 && R.landing([], from: 0, dx: 5) == 0, "")
        // What you see before it is let go is what you get after: every tab stands where the new order puts it.
        for from in w.indices {
            for dx in stride(from: -400 as CGFloat, through: 400, by: 7) {
                let to = L(from, dx)
                var order = Array(w.indices); order.remove(at: from); order.insert(from, at: to)
                let was = { (i: Int) in w[..<i].reduce(0, +) }, will = { (i: Int) in order[..<order.firstIndex(of: i)!].map { w[$0] }.reduce(0, +) }
                let same = w.indices.allSatisfy { $0 == from || was($0) + R.shift($0, w, from: from, to: to, dx: dx) == will($0) }
                if !same { check("tabs: the others stand where the new order puts them", false, "\(from) by \(dx)"); return }
            }
        }
        check("tabs: the others stand where the new order puts them", true, "")
        check("tabs: the pulled one follows the pointer, eight points past the ends at most", R.shift(1, w, from: 1, to: 1, dx: 12) == 12 && R.shift(1, w, from: 1, to: 0, dx: -900) == -108 && R.shift(1, w, from: 1, to: 3, dx: 900) == 228, "")
    }

    // MARK: where the pages are

    static func placesChecks(_ check: (String, Bool, String) -> Void) {
        typealias P = SlimPlaces
        let p = P("")
        check("slim rail: All over the projects; the Assistant, Needs you, Jobs and Library at its foot; Activity waits in your icon's menu",
              p.foot == [.assistant, .needsYou, .jobs, .library] && p.rail.first == .chats && p.list.isEmpty && p.off == [.activity], "\(p)")
        let moved = P("", nav: "jobs,chats,needsYou,library,activity")
        check("slim rail: pages moved on the full rail keep their order", moved.rail == [.chats, .jobs, .assistant, .needsYou, .library], "\(moved.rail)")
        let placed = P("", nav: "chats,needsYou,assistantOnRail,jobs,library,activity")
        check("slim rail: an Assistant put on the full rail stays where it was put", placed.rail == [.chats, .needsYou, .assistant, .jobs, .library], "\(placed.rail)")
        let kept = P("", nav: "", list: "assistantOnRail,jobs", unpinned: "library")
        check("slim rail: a page kept in the list stays there, an unpinned one stays off",
              kept.list == [.jobs] && kept.rail == [.chats, .assistant, .needsYou] && kept.off == [.library, .activity], "\(kept)")
        let q = p.toRail(.activity, by: .jobs, after: false)
        check("slim rail: a page dropped above another", q.rail == [.chats, .assistant, .needsYou, .activity, .jobs, .library] && q.off.isEmpty, "\(q.rail)")
        let l = p.toList(.jobs).toList(.assistant, by: .jobs, after: false)
        check("slim rail: into the list, above another", l.list == [.assistant, .jobs] && l.rail == [.chats, .needsYou, .library], "\(l)")
        check("slim rail: back onto the rail, below another", l.toRail(.jobs, by: .chats).rail == [.chats, .jobs, .needsYou, .library] && l.toRail(.jobs).list == [.assistant], "")
        check("slim rail: dropped on itself, nothing changes", p.toRail(.jobs, by: .jobs) == p && l.toList(.jobs, by: .jobs) == l, "")
        check("slim rail: Chats never leaves it", p.toList(.chats) == p && p.unpin(.chats) == p && p.toRail(.chats, by: .jobs) == p && P("jobs|chats").rail == [.chats, .jobs] && P("jobs|chats").list.isEmpty, "")
        check("slim rail: unpinned, then pinned at the end", p.unpin(.jobs).off == [.jobs, .activity] && p.unpin(.jobs).toRail(.jobs).rail.last == .jobs, "")
        check("slim rail: up and down, stopping at the ends",
              p.step(.jobs, -1).rail == [.chats, .assistant, .jobs, .needsYou, .library] && p.step(.assistant, -1) == p && p.step(.library, 1) == p, "")
        check("slim rail: saved and read back, whatever the full rail does after", P(l.raw, nav: "library,chats", list: "needsYou", unpinned: "jobs") == l, l.raw)
        check("slim rail: names it doesn't know and repeats are dropped", P("chats,nonsense,jobs,jobs|jobs,needsYou") == P(rail: [.chats, .jobs], list: [.needsYou]), "")
    }

    // MARK: the projects on the rail

    static func projectChecks(_ check: (String, Bool, String) -> Void) {
        let now = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
        let w = "ABCDEFG".map { Workspace(name: String($0), path: "/tmp/\($0)") }
        func split(_ days: [Double], must: Set<Int> = []) -> (String, String) {
            let r = RailProjects.split(Array(w.prefix(days.count)), now: now) { p in
                let i = w.firstIndex { $0.id == p.id }!
                return (now.addingTimeInterval(-days[i] * day), must.contains(i))
            }
            return (r.shown.map(\.name).joined(), r.rest.map(\.name).joined())
        }
        let a = split([1, 40, 2, 30, 13, 15, 3])
        check("rail projects: used in the last 14 days stand, the rest fold, each in their order", a == ("ACEG", "BDF"), "\(a)")
        let b = split([1, 40, 2, 30, 13, 15, 3], must: [3])
        check("rail projects: an open, working, unread or waiting one stands whatever its age", b == ("ACDEG", "BF"), "\(b)")
        check("rail projects: one alone isn't folded", split([1, 40, 2, 3]) == ("ABCD", ""), "")
        let c = split([90, 40, 50, 30, 99])
        check("rail projects: after a long break the three used last still stand", c == ("BCD", "AE"), "\(c)")
        check("rail projects: none, and a few old ones", split([]) == ("", "") && split([90, 80]) == ("AB", ""), "")
        let L = { (from: Int, dy: CGFloat, count: Int, first: Int) in RailProjects.landing(from: from, dy: dy, count: count, slot: 36, first: first) }
        check("rail projects: a drag lands among its own, the lately used or the rest", L(0, 80, 4, 0) == 2 && L(1, 900, 4, 0) == 3 && L(5, -900, 7, 4) == 4 && L(5, 900, 7, 4) == 6, "")
    }

    // MARK: a project's picture in one color

    /// How much of a picture has ink, 0 to 1.
    static func ink(_ i: CGImage) -> Double? {
        let n = 40
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        return bytes.withUnsafeMutableBytes { b -> Double? in
            guard let c = CGContext(data: b.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n))
            return Double((0..<(n * n)).reduce(0) { $0 + Int(b[$1 * 4 + 3]) }) / Double(n * n * 255)
        }
    }

    static func markChecks(_ check: (String, Bool, String) -> Void) {
        let n: CGFloat = 128, all = CGRect(x: 0, y: 0, width: n, height: n)
        func picture(_ draw: () -> Void) -> CGImage {
            let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            draw()
            NSGraphicsContext.restoreGraphicsState()
            return c.makeImage()!
        }
        func word(_ s: String, _ size: CGFloat, _ color: NSColor) {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color], z = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: (n - z.width) / 2, y: (n - z.height) / 2), withAttributes: a)
        }
        func fill(_ c: NSColor, _ p: NSBezierPath) { c.setFill(); p.fill() }
        let tile = NSBezierPath(roundedRect: all, xRadius: 28, yRadius: 28), disc = NSBezierPath(ovalIn: all)
        func covers(_ i: CGImage) -> Double? { OneColor.mask(i).flatMap(ink) }
        let glyph = covers(picture { fill(.systemBlue, tile); fill(.white, NSBezierPath(rect: CGRect(x: 44, y: 34, width: 40, height: 60))) })
        // The glyph alone, as tall as the mark's room (0.72 for a dense one): 0.72 * 0.72 * 40 / 60.
        check("one color: a white glyph on a filled square is the glyph", glyph.map { abs($0 - 0.35) < 0.04 } == true, "\(String(describing: glyph))")
        let letter = covers(picture { fill(.systemOrange, disc); word("R", 80, .white) })
        check("one color: a letter on a filled circle is the letter", letter.map { $0 > 0.15 && $0 < 0.5 } == true, "\(String(describing: letter))")
        let clear = covers(picture { fill(.systemPurple, NSBezierPath(rect: CGRect(x: 30, y: 60, width: 68, height: 8))); fill(.systemPurple, NSBezierPath(rect: CGRect(x: 60, y: 30, width: 8, height: 68))) })
        check("one color: a glyph on nothing keeps its shape", clear.map { $0 > 0.12 && $0 < 0.3 } == true, "\(String(describing: clear))")
        let slope = covers(picture { NSGradient(colors: [.systemPink, .systemOrange])?.draw(in: tile, angle: 45); word("S", 90, .white) })
        check("one color: a ground that runs from one color to another is still the ground", slope.map { $0 > 0.12 && $0 < 0.5 } == true, "\(String(describing: slope))")
        check("one color: a line of words is too small to read: letters", covers(picture { fill(.black, NSBezierPath(rect: all)); word("harbor", 32, .white) }) == nil, "")
        check("one color: a plain blot says nothing in gray: letters", covers(picture { fill(.systemRed, disc) }) == nil, "")
        let photo = picture {
            NSGradient(colors: [.systemTeal, .white, .brown])?.draw(in: all, angle: 80)
            for i in 0..<14 { fill(NSColor(hue: CGFloat(i * 7 % 100) / 300, saturation: 0.4, brightness: 0.3 + CGFloat(i * 13 % 50) / 80, alpha: 0.6), NSBezierPath(ovalIn: CGRect(x: CGFloat(i * 37 % 128) - 20, y: CGFloat(i * 91 % 128) - 20, width: 44, height: 40))) }
        }
        check("one color: a photo gives letters", covers(photo) == nil, "")

        // The tiles: a color of its own for a project without a logo, a logo found where web projects keep it, and the dot's place.
        check("tile: a project's own color is by its name, however it is written, and there is one for every name",
              ProjectColor.place("Paper Trail") == ProjectColor.place("paper TRAIL") && ["", "Ω", "a", String(repeating: "long ", count: 90)].allSatisfy { (0..<9).contains(ProjectColor.place($0)) }
                && Set("abcdefghijklmnopqrstuvwxyz".map { ProjectColor.place(String($0)) }).count == 9, "")
        /// How well white is read on a color (WCAG): small letters need 4.5.
        func white(on v: UInt32) -> Double {
            let c = [16, 8, 0].map { s -> Double in let x = Double(v >> s & 255) / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 1.05 / (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] + 0.05)
        }
        check("tile: two small white letters are read well on each of its own colors", ProjectColor.tones.count == 9 && ProjectColor.tones.allSatisfy { white(on: $0) >= 4.5 },
              ProjectColor.tones.map { String(format: "%.2f", white(on: $0)) }.joined(separator: " "))
        let room = { (h: CGFloat?) in RailProjects.RailRoom.height(h, projects: 378, tail: 30, slot: 42) }
        check("tile: the rail is as tall as its projects, and in a window too low for them it ends in the middle of one",
              room(nil) == 408 && room(.infinity) == 408 && room(388) == 388 && room(378) == 378 && room(377) == 357 && room(357) == 357 && room(356) == 315 && room(10) == 0 && room(0) == 0, "\(room(388)) \(room(377)) \(room(10))")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tile-" + UUID().uuidString), site = folder.appendingPathComponent("site/public")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        check("tile: a folder without a logo gives none", ProjectIcons.localIcon(in: folder.path) == nil, "")
        try? Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" fill="rgb(221,0,34)"/></svg>"#.utf8).write(to: site.appendingPathComponent("icon.svg"))
        // Before it stands one that AppKit draws empty (v0's starter icon: its colors are in light and dark rules).
        let app = folder.appendingPathComponent("site/app")
        try? FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try? Data(#"<svg width="180" height="180" viewBox="0 0 180 180" fill="none" xmlns="http://www.w3.org/2000/svg"><style>@media (prefers-color-scheme: light) { .a { fill: black; } } @media (prefers-color-scheme: dark) { .a { fill: white; } }</style><rect class="a" width="180" height="180" rx="37"/></svg>"#.utf8).write(to: app.appendingPathComponent("icon.svg"))
        let found = ProjectIcons.localIcon(in: folder.path).flatMap(NSBitmapImageRep.init(data:))
        let middle = found.flatMap { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
        check("tile: a drawn logo (icon.svg) of the site in the project's folder is found, drawn sharp, and not an empty one",
              found.map { $0.pixelsWide >= 64 } == true && middle.map { $0.redComponent > 0.6 && $0.greenComponent < 0.3 && $0.alphaComponent > 0.99 } == true, "\(String(describing: found?.pixelsWide)) \(String(describing: middle))")
        let whole = CGRect(x: 0, y: 0, width: RailProjects.tile, height: RailProjects.tile)
        func shows(_ open: Bool, _ p: CGPoint) -> Bool { TileBite(open: open).path(in: whole).cgPath.contains(p, using: .evenOdd) }
        check("tile: only a tile with a dot has a bite out of its corner, all around the dot",
              shows(false, TileBite.dot) && !shows(true, TileBite.dot) && !shows(true, CGPoint(x: TileBite.dot.x - 6, y: TileBite.dot.y)) && shows(true, CGPoint(x: TileBite.dot.x - 7, y: TileBite.dot.y))
                && shows(true, CGPoint(x: 17, y: 17)), "")
    }

    // MARK: the one mark

    static func signChecks(_ check: (String, Bool, String) -> Void) {
        func pick(asks: Bool = false, failed: Bool = false, working: Bool = false, below: Bool = false, unread: Bool = false, later: Bool = false, pr: PRInfo? = nil) -> RowSign? {
            RowSign.pick(asks: asks, failed: failed, working: working, below: below, unread: unread, later: later, pr: pr)
        }
        func pr(_ state: String, draft: Bool = false) -> PRInfo { PRInfo(number: 7, state: state, isDraft: draft, url: "u", title: "t") }
        let open = pr("OPEN")
        check("row mark: what needs you comes first, then what failed, then work",
              pick(asks: true, failed: true, working: true, unread: true, pr: open) == .asks && pick(failed: true, working: true, unread: true) == .failed
                && pick(working: true, below: true, unread: true, pr: open) == .working && pick(below: true, unread: true) == .below, "")
        check("row mark: unread before a pull request, and only an open one shows",
              pick(unread: true, pr: open) == .unread && pick(pr: open) == .pull(open) && pick(pr: pr("OPEN", draft: true)) != nil
                && pick(pr: pr("MERGED")) == nil && pick(pr: pr("CLOSED")) == nil && pick() == nil, "")
        check("row mark: a chat that goes on by itself says so instead of unread", pick(unread: true, later: true) == .later, "")
        func chat(_ f: (AgentSession) -> Void) -> AgentSession {
            let s = AgentSession(provider: .claude, title: "mark check", accountId: "", cwd: "/tmp/no-such-folder")
            s.items = [TItem(kind: .user, text: "go")]
            f(s)
            return s
        }
        func of(_ s: AgentSession, below: Int = 0, unread: Bool = false) -> RowSign? { RowSign.of(s, below: below, unread: unread, unreadBelow: 0) }
        check("row mark: a chat's state", of(chat { $0.state = .waiting }) == .asks && of(chat { $0.state = .failed("x") }) == .failed && of(chat { $0.state = .running }) == .working
              && of(chat { _ in }) == nil && of(chat { _ in }, unread: true) == .unread && of(chat { _ in }, below: 2) == .below, "")
        check("row mark: work left in the background is work", of(chat { $0.background = 2 }) == .working, "")
        check("row mark: cut off by a quit, or blocked on the way to its goal, it needs you",
              of(chat { $0.wasInterrupted = true }) == .asks && of(chat { $0.persistent = true; $0.goal = Goal(text: "g", state: .blocked) }) == .asks, "")
        func quiet(_ f: (AgentSession) -> Void) -> RowSign? { of(chat { f($0); $0.quiet = true }) }
        check("row mark: nothing about a quiet chat asks for you, and its work still shows", quiet { $0.state = .waiting } == nil && quiet { $0.state = .failed("x") } == nil
              && quiet { $0.wasInterrupted = true } == nil && quiet { $0.persistent = true; $0.goal = Goal(text: "g", state: .blocked) } == nil && quiet { $0.state = .running } == .working, "")
        check("row mark: a goal that waits for its hour goes on later", of(chat { $0.persistent = true; $0.goal = Goal(text: "g", state: .waiting) }) == .later, "")
        let ran = chat { $0.state = .running }, asks = chat { $0.state = .waiting }, rests = chat { _ in }
        check("row mark: a list of what runs is orange when one waits for you, and pulses only for work", RowSign.busy([ran, asks]) == .asks && RowSign.busy([ran, rests]) == .working && RowSign.busy([rests]) == nil
              && RowSign.busy([rests], or: true) == .working && RowSign.busy([asks], or: true) == .asks, "")
        let s = chat { $0.background = 1 }
        check("row mark: in words for the tooltip", RowSign.working.words(s, below: 2, unreadBelow: 0) == "1 task runs in the background, 2 sub-chats working"
              && RowSign.unread.words(s, below: 0, unreadBelow: 0) == "Finished since you last looked", RowSign.working.words(s, below: 2, unreadBelow: 0))
    }

    // MARK: the list's rows

    /// The same list as one column (Column.swift).
    private static func columnRows(_ check: (String, Bool, String) -> Void, _ one: Workspace, _ two: Workspace, _ chat: (String, Workspace, AgentSession?) -> AgentSession,
                                   _ says: (Workspace?) -> [String], _ rows: (Workspace?) -> [SlimEntry]) {
        let store = AppModel.shared.sessions
        Look.shared.bar = .column
        // Folded, whatever is kept on this Mac: open, Finished takes the one that waits out of its project.
        let finished = FinishedChats.shared, open = !finished.folded
        if open { finished.toggle() }
        defer { if open { finished.toggle() } }
        func part(_ e: [String]) -> [String] { Array(e.drop { $0 != "(One)" }.prefix { $0 != "(Two)" }) }
        let first = says(nil)
        check("column: a new chat is the first row, and the projects have a name over them", first.prefix(2) == ["top", "new"] && first.firstIndex(of: "[Projects]").map { i in first.firstIndex(of: "(One)").map { i < $0 } ?? false } ?? false, "\(first)")
        check("column: a few chats show whole, under the way to an employee", Set(part(first)) == ["(One)", "hire One", "a", ">kid", "b"] && part(first).prefix(2) == ["(One)", "hire One"], "\(part(first))")
        let more = (1...7).map { chat("m\($0)", one, nil) }
        defer { for s in more { store.delete(s) }; ColumnFold.shared.open = [] }
        // As the list hands them over, whatever their order: nine in all, five of them shown.
        let few = part(says(nil)), kids = few.filter { $0.hasPrefix(">") }.count
        check("column: of many the first five, and Show more with how many are left", few.count == 2 + 5 + kids + 1 && few.last == "more One 4", "\(few)")
        let hidden = more.first { !few.contains($0.title) }!
        hidden.state = .waiting
        let asks = part(says(nil))
        check("column: one that waits for you shows all the same", asks.contains(hidden.title) && asks.last == "more One 3", "\(asks)")
        hidden.state = .idle
        ColumnFold.shared.open = [one.id]
        let all = part(says(nil))
        check("column: Show more shows all of them, and then Show less", all.filter { $0.hasPrefix("m") && !$0.hasPrefix("more") }.count == 7 && all.last == "more One 0", "\(all)")
        func signs(_ w: Workspace?) -> Set<Bool> { Set(rows(w).compactMap { if case .chat(let l) = $0, l.depth == 0 { return l.sign }; return nil }) }
        check("column: a chat has a sign of its own only where no folder is over it", signs(nil) == [false] && signs(one) == [true], "\(signs(nil)) \(signs(one))")
        check("column: no two rows share a name of their own", Set(rows(nil).map(\.id)).count == rows(nil).count, "")
    }

    /// Recent as a toggle: what it hides, what stays, one project at a time, and that it is kept. `b` works, `a` with `kid` under it doesn't.
    private static func recentChecks(_ check: (String, Bool, String) -> Void, _ one: Workspace, _ two: Workspace, _ a: AgentSession, _ kid: AgentSession, _ b: AgentSession,
                                     _ says: (Workspace?) -> [String], _ rows: (Workspace?) -> [SlimEntry]) {
        let m = AppModel.shared, fold = ColumnFold.shared, was = m.selection, worked = (a.lastWorked, kid.lastWorked)
        defer { fold.hideRecent(one.id, false); a.state = .idle; b.state = .running; (a.lastWorked, kid.lastWorked) = worked; m.selection = was }
        func unread() -> Bool? { for case .recent(_, _, _, let u) in rows(one) { return u }; return nil }
        m.selection = .accounts
        fold.hideRecent(one.id, true)
        let hidden = says(one)
        check("recent: hidden, its name stays and says how many, and what works still shows", hidden == ["top", "hire One", "[Recent] hides 1", "b"], "\(hidden)")
        check("recent: kept for the next launch", ColumnFold.readRecent() == [one.id], "\(ColumnFold.readRecent())")
        check("recent: another project and the list of all of them are as they were", says(two).contains("c") && says(nil).contains("a"), "\(says(two))")
        m.selection = .session(kid.id)
        let open = says(one)
        check("recent: the chat that is open shows all the same, under its chat", open == ["top", "hire One", "[Recent] hides 0", "b", "a", ">kid"], "\(open)")
        m.selection = .accounts
        a.state = .waiting
        check("recent: and so does one that waits for you", says(one).contains("a"), "\(says(one))")
        a.state = .idle
        (a.lastWorked, kid.lastWorked) = (.distantPast, .distantPast)
        SidebarOrder.shared.forgetUnread()
        let calm = unread()
        a.lastWorked = Date().addingTimeInterval(60)
        SidebarOrder.shared.forgetUnread()
        check("recent: a dot when a hidden one is unread", calm == false && unread() == true, "\(String(describing: calm)) \(String(describing: unread()))")
        b.state = .idle
        let rest = says(one)
        check("recent: with nothing at work its name stays, or they could not be shown again", rest == ["top", "hire One", "[Recent] hides 2"], "\(rest)")
        fold.hideRecent(one.id, false)
        let back = says(one)
        check("recent: shown again, all are there, and nothing is saved", Set(back) == ["top", "hire One", "a", ">kid", "b"] && UserDefaults.standard.object(forKey: ColumnFold.recentKey) == nil, "\(back)")
    }

    static func listChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, order = SidebarOrder.shared
        // The real pointer may be over this run's hidden window, and the lists hold still under a pointer.
        order.setHovering(false)
        let base = NSTemporaryDirectory() + "cc-slim-\(UUID().uuidString.prefix(6))"
        let one = m.workspaces.add(base + "/one", name: "One"), two = m.workspaces.add(base + "/two", name: "Two")
        func chat(_ title: String, _ w: Workspace, under: AgentSession? = nil) -> AgentSession {
            let s = store.create(provider: .claude, cwd: w.path, parent: under, kind: under == nil ? .root : .sub, title: title)
            s.items = [TItem(kind: .user, text: "go")]
            return s
        }
        let a = chat("a", one), b = chat("b", one), kid = chat("kid", one, under: a), c = chat("c", two)
        defer {
            for s in [kid, a, b, c] { store.delete(s) }
            m.workspaces.remove(one.id); m.workspaces.remove(two.id)
        }
        func rows(_ focus: Workspace?, _ set: (inout SlimListing) -> Void = { _ in }) -> [SlimEntry] {
            var l = SlimListing(sessions: store, workspaces: m.workspaces, order: order, focus: focus)
            set(&l)
            let mine = { (w: Workspace) in store.roots.filter { m.workspaces.workspace(for: $0.cwd)?.id == w.id && !$0.pinned && $0.archivedAt == nil } }
            return l.rows(roots: mine, other: [], under: SidebarLines(store, order))
        }
        func says(_ e: [SlimEntry]) -> [String] {
            e.map {
                switch $0 {
                case .name(let n): return "[" + n + "]"
                case .project(let w, let logo): return (logo ? "logo " : "") + "(" + w.name + ")"
                case .chat(let l): return String(repeating: ">", count: l.depth) + (l.session?.title ?? "fan")
                case .starter(let i, _): return "start\(i)"
                case .roadmap(let w): return "roadmap " + w.name
                case .archived(let n, let open): return "archived\(n)" + (open ? "open" : "")
                case .recent(_, let open, let n, _): return open ? "[Recent]" : "[Recent] hides \(n)"
                case .page(let p, _): return "page:" + p.rawValue
                case .more(let w, let n): return "more \(w.name) \(n)"
                case .hire(let w): return "hire " + w.name
                case .finished(let open, let n, _, _): return "[Finished]" + (open ? "" : " hides \(n)")
                case .finishedMore(let n, _): return "finished more \(n)"
                case .top, .archivedProject, .drop, .add, .new, .gap: return $0.id
                }
            }
        }
        let look = Look.shared, bar = look.bar
        defer { look.bar = bar }
        columnRows(check, one, two, chat, { says(rows($0)) }, { rows($0) })
        look.bar = .slim
        let alone = says(rows(one))
        check("slim list: a project alone is its chats with no name over them", alone.first == "top" && !alone.contains { $0.hasPrefix("[") } && Set(alone) == ["top", "hire One", "a", ">kid", "b"], "\(alone)")
        do {
            var r = Roadmap(id: one.id)
            r.items = [RoadItem(id: 1, title: "x")]
            RoadmapStore.shared.demo(r, for: one.id)
            defer { RoadmapStore.shared.demo(nil, for: one.id) }
            let slim = says(rows(one)), every = says(rows(nil))
            look.bar = .column
            let column = says(rows(one))
            look.bar = .slim
            check("slim list: a project's roadmap is its first line, under New chat, and under its name among all projects", slim.prefix(2) == ["top", "roadmap One"] && column.prefix(3) == ["top", "new", "roadmap One"] && column.filter { $0 == "roadmap One" }.count == 1
                  && every.firstIndex(of: "(One)").map { every[$0 + 1] == "roadmap One" } == true, "\(slim) \(column.prefix(4)) \(every)")
        }
        b.state = .running
        let working = says(rows(one))
        check("slim list: one at work stands first in Recent, with no part of its own", working == ["top", "hire One", "[Recent]", "b", "a", ">kid"], "\(working)")
        b.state = .idle; a.state = .running
        let other = says(rows(one))
        check("slim list: whichever works is the first, with the chats under it", other == ["top", "hire One", "[Recent]", "a", ">kid", "b"], "\(other)")
        a.state = .idle; b.state = .running
        recentChecks(check, one, two, a, kid, b, { says(rows($0)) }, { rows($0) })
        b.state = .idle
        let every = rows(nil), all = says(every)
        check("slim list: every project has its name over its chats", all.firstIndex(of: "(One)").map { i in all.firstIndex(of: "(Two)").map { i < $0 } ?? false } ?? false && all.contains("c"), "\(all)")
        check("slim list: no two rows share a name of their own", Set(every.map(\.id)).count == every.count, "")
        check("slim list: + for a project only while the rail is hidden", !all.contains("add") && says(rows(nil) { $0.rail = false }).last == "add", "")
        let named = { (rail: Bool) in says(rows(nil) { $0.rail = rail }).filter { $0.contains("(") } }
        check("slim list: a project's logo stands before its name only while the projects are hidden",
              named(false).contains("logo (One)") && named(false).allSatisfy { $0.hasPrefix("logo ") } && !named(true).contains { $0.hasPrefix("logo ") }, "\(named(false)) \(named(true))")
        check("slim list: pages kept in the list come first", says(rows(nil) { $0.places = SlimPlaces().toList(.jobs) }).prefix(2) == ["top", "page:jobs"], "")
        store.setArchived(b, true)
        check("slim list: archived chats are one closed row at the foot, opened by a click",
              says(rows(one)).last == "archived1" && says(rows(one) { $0.showArchived = true }).suffix(2) == ["archived1open", "b"], "\(says(rows(one)))")
        store.setArchived(b, false)
        store.togglePin(b)
        let pinned = says(rows(one))
        check("slim list: a pinned chat stands over the rest under its name", pinned.prefix(5) == ["top", "[Pinned]", "b", "hire One", "[Recent]"], "\(pinned)")
        store.togglePin(b)
        let empty = m.workspaces.add(base + "/three", name: "Three")
        check("slim list: a project with no chats offers three ways to start", says(rows(empty)) == ["top", "hire Three", "[Start with]", "start0", "start1", "start2"], "\(says(rows(empty)))")
        m.workspaces.remove(empty.id)
    }

    // MARK: your icon

    static func youChecks(_ check: (String, Bool, String) -> Void) {
        check("your icon: the first letters of the first and last name", You.initials("Alex") == "A" && You.initials("Minas Marios Kontis") == "MK" && You.initials("  maria  papadaki ") == "MP"
              && You.initials("Ελένη Νίκου") == "ΕΝ" && You.initials("") == "" && You.initials("(Jo) Lee") == "JL", You.initials("Minas Marios Kontis"))
        func account(_ id: String, _ p: Provider) -> Account { Account(id: id, provider: p, home: "/tmp/" + id, name: id, email: id + "@example.com") }
        func look(_ id: String, _ state: OutlookState, _ p: Provider = .claude, left: Double? = nil, free: Date? = nil, reason: String = "") -> Outlook {
            Outlook(account: account(id, p), snapshot: nil, state: state, usable: state != .limited, ok: true, headroom: left ?? 0,
                    binding: left.map { LimitWindow(key: "5h", label: "5h", used: 100 - $0, resetsAt: nil, minutes: 300) }, burn: nil, runsOutAt: nil, freesAt: free, rank: 0, reason: reason)
        }
        let r = AccountRoom.work([look("a", .best, left: 50), look("b", .limited, left: 2), look("c", .ready, .codex, left: 100), look("d", .signedOut), look("e", .off, reason: "Same account as a, so it shares those limits")])
        check("your ring: the room left, averaged; a full account counts as none, a second profile and a signed-out one not at all",
              abs(r.left - 0.5) < 0.001 && r.note == "2 of 3 ready" && r.level == .fine && r.parts == [.init(provider: .claude, ready: 1, count: 2), .init(provider: .codex, ready: 1, count: 1)], "\(r)")
        check("your ring: orange under 20 percent", AccountRoom.work([look("a", .low, left: 12)]).level == .low && AccountRoom.work([look("a", .low, left: 20)]).level == .fine, "")
        let out = AccountRoom.work([look("a", .limited, left: 0, free: Date().addingTimeInterval(3600)), look("b", .limited, left: 0, free: Date().addingTimeInterval(600))])
        check("your ring: red when none can run, and when the first is free again", out.level == .out && out.words.hasPrefix("All your accounts are at the limit. Free again at") && out.free.map { $0.timeIntervalSinceNow < 700 } == true, out.words)
        check("your ring: no accounts yet", AccountRoom.work([]).level == .none && AccountRoom.work([]).note == "None yet", "")
        check("your ring: in words, a line for each provider", r.words == "50% left on your accounts\nClaude Code: 1 of 2 ready\nCodex: 1 of 1 ready", r.words)
        var known = r
        known.known = true
        check("new chat: says when no account can run it, once the accounts have been looked at",
              r.missing(.antigravity) == nil && known.missing(.claude) == nil && known.missing(.antigravity) == "No Antigravity account is signed in", "\(known.missing(.antigravity) ?? "-")")
        check("your icon: every face has a name of its own", Set(YouFace.all.map(\.title)).count == YouFace.all.count && Set(YouFace.all.map(\.id)).count == YouFace.all.count
              && YouFace.named(You.initialsStyle) == nil && YouFace.named(You.pictureStyle) == nil, "")
        let empty = YouFace.all.filter { ($0.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)).flatMap(ink).map { $0 < 0.03 || $0 > 0.9 } ?? true }
        check("your icon: one of the old drawings becomes a face, everything else stays", YouFace.today("kitten-02") == "face-03" && YouFace.today("kitten-07") == You.start && YouFace.named(You.start) != nil
              && YouFace.today("face-08") == "face-08" && YouFace.today("picture") == "picture" && YouFace.today(nil) == nil, "")
        check("your icon: every face draws", empty.isEmpty, empty.map(\.id).joined(separator: ","))
    }

    // MARK: a new chat's page

    static func pageChecks(_ check: (String, Bool, String) -> Void) {
        func at(_ page: CGFloat, box: CGFloat = 114, below: CGFloat = 84) -> NewChat.Place { NewChat.place(page: page, question: 28, box: box, below: below) }
        let p = at(790)
        check("new chat: the box's middle is a little over the page's", p.box + 42 > 790 * 0.4 && p.box + 42 < 790 * 0.46, "\(p)")
        check("new chat: the question right over it, the steps right under it", p.question + 28 + NewChat.overBox == p.box && p.below == p.box + 114 + NewChat.underBox, "\(p)")
        check("new chat: it grows downward as you type, and stays put when the steps come", at(790, box: 180).box == p.box && at(790, below: 0).box == p.box, "")
        let full = at(560, box: 300)
        check("new chat: a tall one moves up before anything runs off the page", full.box < at(560).box && full.below + 84 <= 560, "\(full)")
        check("new chat: never under the chat's top line", at(420, box: 380).question >= 44, "\(at(420, box: 380))")
        let s = AgentSession(provider: .claude, title: "New session", accountId: "", cwd: "/tmp")
        let new = NewChat.inMiddle(s)
        s.side = true
        let side = NewChat.inMiddle(s)
        s.side = false
        s.items = [TItem(kind: .user, text: "go")]
        check("new chat: called that, also when a file from before says New session", AgentSession(provider: .claude, title: "New session", accountId: "", cwd: "/tmp").title == "New chat", "")
        check("new chat: in the middle until something is sent; a side chat's box stays at the foot", new && !side && !NewChat.inMiddle(s), "")
    }
}
