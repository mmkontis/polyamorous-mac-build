import AppKit
import SwiftUI

/// Checks for the row's three colors, Unread First and the card of a chat that is done (DoneToasts.swift), run with --units.
@MainActor
enum DoneToastTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, d = UserDefaults.standard, sel = m.selection, sort = d.string(forKey: SidebarSort.key), on = d.object(forKey: DoneToasts.key)
        var made: [AgentSession] = []
        let toasts = DoneToasts.shared
        defer {
            toasts.hold(false); toasts.clear()
            m.selection = sel
            for s in made { store.delete(s) }
            d.set(sort, forKey: SidebarSort.key); d.set(on, forKey: DoneToasts.key)
            SidebarOrder.shared.forgetUnread()
        }
        func chat(_ title: String, _ answer: String = "Done.", under p: AgentSession? = nil) -> AgentSession {
            let s = store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: p, kind: p == nil ? .root : .sub, title: title)
            s.items = [TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: answer), TItem(kind: .result)]
            made.append(s)
            return s
        }

        // Orange: it stands still and isn't done.
        func sign(_ s: AgentSession, unread: Bool = false) -> RowSign? { RowSign.of(s, below: 0, unread: unread, unreadBelow: 0) }
        let a = chat("Limit")
        a.held = HeldMessage(text: "go on", until: Date().addingTimeInterval(600), say: "It goes on at 17:00."); a.banner = "It goes on at 17:00."
        check("dots: a chat at its limit is orange and says when it goes on", sign(a) == .stopped && RowSign.stopped.words(a, below: 0, unreadBelow: 0) == "It goes on at 17:00.", "\(String(describing: sign(a)))")
        a.held = nil; a.banner = nil; a.netPaused = true
        check("dots: without a network it is orange", sign(a) == .stopped, "")
        a.netPaused = false; a.upNext = [QueuedMessage(text: "next")]; a.upNextPaused = true
        check("dots: with a paused queue it is orange, and not with one that runs", sign(a) == .stopped && { a.upNextPaused = false; return sign(a) == nil }(), "")
        a.upNext = []
        let e = chat("Error")
        e.items = [TItem(kind: .user, text: "go"), .error("API Error: 500"), TItem(kind: .result)]
        check("dots: a turn that ended in an error is orange until you have looked", sign(e, unread: true) == .stopped && sign(e) == nil, "\(String(describing: sign(e, unread: true)))")
        e.state = .running
        check("dots: at work again it is white, whatever went wrong before", sign(e, unread: true) == .working, "")
        e.state = .idle; e.quiet = true
        check("dots: one that works for a program never turns orange", sign(e, unread: true) != .stopped, "")
        check("dots: what asks you comes before what stopped, that before unread",
              RowSign.pick(asks: true, failed: false, stopped: true, working: false, below: false, unread: true, later: false, pr: nil) == .asks
              && RowSign.pick(asks: false, failed: false, stopped: true, working: false, below: true, unread: true, later: true, pr: nil) == .stopped, "")
        let q = chat("Question", "Two ways are open.\n\n**Shall I ship it?**\n<suggest>Ship it</suggest>")
        check("dots: an answer that ends with a question to you is orange until you have looked, and says what it asks",
              sign(q, unread: true) == .asks && sign(q) == nil && RowSign.asks.words(q, below: 0, unreadBelow: 0) == "Asks you: Shall I ship it?", "\(String(describing: sign(q, unread: true))) \(RowSign.asks.words(q, below: 0, unreadBelow: 0))")
        let key = chat("Key", "**Built.**\n\n**Needs you:** Plug in the charger."), none = chat("No key", "**Built.**\n\n**Needs you:** Nothing.")
        check("dots: so is one with a line that says what it needs, and not one that needs nothing",
              sign(key, unread: true) == .asks && RowSign.asks.words(key, below: 0, unreadBelow: 0) == "Asks you: Plug in the charger." && sign(none, unread: true) == .unread, "\(String(describing: sign(key, unread: true))) \(String(describing: sign(none, unread: true)))")
        let steps = chat("Steps", "All done.\n<suggest>Add tests</suggest>")
        check("dots: next steps alone are no question: blue", sign(steps, unread: true) == .unread, "")
        q.startedByAgent = true
        check("dots: an agent's own sub-chat asks that agent, not you", sign(q, unread: true) == .unread, "")
        q.startedByAgent = false
        // The project switcher's sort line: every word of it in one line.
        let line = NSHostingController(rootView: SlimSort().environmentObject(m).fixedSize(horizontal: true, vertical: false)).sizeThatFits(in: NSSize(width: 2000, height: 400)).width
        check("sort: its words fit in the project switcher", line > 150 && line <= ProjectSwitcher.slimWidth - 16, "\(line) in \(ProjectSwitcher.slimWidth - 16)")
        colors(check)

        // Unread First.
        typealias S = SidebarSort
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        func row(_ worked: Double, busy: Bool = false, unread: Bool = false) -> S.Row { S.Row(id: UUID(), busy: busy, lastWorked: t.addingTimeInterval(worked), created: t, unread: unread) }
        let old = row(10, unread: true), new = row(50, unread: true), run = row(5, busy: true), read = row(90)
        check("sort: Unread First has the unread ones on top, the last to finish first, then Recent Activity's order",
              S.arrange([read, run, old, new], .unread) == [new.id, old.id, run.id, read.id], "")
        check("sort: Recent Activity doesn't look at that", S.arrange([read, run, old, new], .activity) == [run.id, read.id, new.id, old.id], "")
        let order = SidebarOrder.shared, one = chat("One"), two = chat("Two"), sub = chat("Under two", under: two)
        for s in [one, two, sub] { NeedsYouIndex.shared.markSeen(s.id) }
        m.selection = nil
        d.set(S.unread.rawValue, forKey: S.key)
        sub.lastWorked = Date().addingTimeInterval(30)
        order.forgetUnread()
        check("unread part: a chat with an unread one under it is in it", order.unread([one, two], key: "t") == [two.id] && order.arrange([one, two], key: "t").first === two, "")
        order.setHovering(true)
        _ = order.unread([one, two], key: "t")
        sub.lastWorked = Date().addingTimeInterval(-900)
        order.forgetUnread()
        check("unread part: one you just opened stays under the pointer", order.unread([one, two], key: "t") == [two.id], "")
        order.setHovering(false)
        check("unread part: and goes when the pointer leaves", order.unread([one, two], key: "t").isEmpty, "")
        d.set(S.activity.rawValue, forKey: S.key)
        sub.lastWorked = Date().addingTimeInterval(30)
        order.forgetUnread()
        check("unread part: only with Unread First", order.unread([one, two], key: "t").isEmpty, "")

        // The card.
        check("toast: the first line that says something, without its marks",
              DoneToasts.line("<goal>x</goal>\n\n**All 48 tests pass.**\n\n1. Added") == "All 48 tests pass." && DoneToasts.line("## `make` works") == "make works" && DoneToasts.line("```\nx") == "x" && DoneToasts.line("") == "",
              DoneToasts.line("<goal>x</goal>\n\n**All 48 tests pass.**"))
        check("toast: a link shows its words, and a table's head or the words before a list are no news",
              DoneToasts.line("The [page with both maps](/Users/alex/map (1)/compare.html) is [live](https://harbor.example).") == "The page with both maps is live."
              && DoneToasts.line("| Size | ms |\n|---|---|\n| a | 1 |\n\nThe small one is faster.") == "The small one is faster." && DoneToasts.line("Three ways:\n- By train") == "By train" && DoneToasts.line("Three ways:") == "Three ways:",
              DoneToasts.line("The [page with both maps](/Users/alex/map (1)/compare.html) is [live](https://harbor.example)."))
        toasts.clear()
        d.set(true, forKey: DoneToasts.key)
        m.selection = .session(one.id)
        news(check) { chat($0, $1, under: $2) }
        let c = chat("Booking calendar", "**The calendar is live.**\nMore.")
        toasts.done(c); toasts.done(one)
        check("toast: a chat that is done says so, the one you look at doesn't", toasts.items.map(\.title) == ["Booking calendar"] && toasts.items.first?.line == "The calendar is live." && toasts.items.first?.stopped == false, "\(toasts.items)")
        let dir = NSTemporaryDirectory() + "cc-toast-" + UUID().uuidString.prefix(6)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let place = m.workspaces.add(dir, name: "Toast project")
        let inside = chat("In a project"); inside.project = place.id
        toasts.done(inside)
        check("toast: it knows its chat's project, whose icon it shows", toasts.items.first?.project?.id == place.id && toasts.items.last?.project?.id != place.id, "\(toasts.items.map { $0.project?.name ?? "-" })")
        m.workspaces.remove(place.id)
        try? FileManager.default.removeItem(atPath: dir)
        toasts.items.filter { $0.chat == inside.id }.forEach { toasts.drop($0.id) }
        toasts.done(c)
        check("toast: one card for a chat", toasts.items.count == 1, "\(toasts.items.count)")
        let bg = chat("Still at it"); bg.background = 1
        let agents = chat("By an agent", under: one); agents.startedByAgent = true
        let quiet = chat("Quiet"); quiet.quiet = true
        for s in [bg, agents, quiet] { toasts.done(s) }
        check("toast: not with work left running, for an agent's own sub-chat or a program's", toasts.items.count == 1, "\(toasts.items.map(\.title))")
        bg.background = 0
        e.quiet = false
        toasts.done(e)
        check("toast: one that ended in an error says that", toasts.items.first?.stopped == true && toasts.items.first?.line == "API Error: 500", "\(toasts.items)")
        toasts.done(q)
        check("toast: one that asks is orange and shows the question", toasts.items.first?.orange == true && toasts.items.first?.stopped == false && toasts.items.first?.line == "Shall I ship it?" && toasts.items.last?.orange == false, "\(toasts.items.map(\.line))")
        q.goal = Goal(text: "It is shipped", state: .reached, ended: Date().addingTimeInterval(60))
        toasts.done(q)
        check("toast: one that reached its goal is green and says so, whatever its report ends with", toasts.items.first?.goal == true && toasts.items.first?.orange == false && toasts.items.first?.word == "Goal done" && toasts.items.first?.line == "Two ways are open.", "\(toasts.items)")
        check("dots: a reached goal is no question", sign(q, unread: true) == .unread && sign(q) == nil && RowSign.unread.words(q, below: 0, unreadBelow: 0) == "Goal done since you last looked", "\(String(describing: sign(q, unread: true)))")
        let green = NoteRow.words("Goal reached: All: done", done: true), gray = NoteRow.words("Goal reached: All: done", done: false)
        check("goal: its line in the chat begins in green, up to the colon", green.runs.map { String(green[$0.range].characters) } == ["Goal reached", ": All: done"] && gray.runs.count == 1, "\(green)")
        q.goal = nil
        store.enqueue(agents, "from a program", program: true)
        toasts.done(agents)
        let before = toasts.items.contains { $0.chat == agents.id }
        store.enqueue(agents, "from you")
        agents.upNext = []
        toasts.done(agents)
        check("toast: an agent's sub-chat has one once you wrote in it, not after a program's message, and that is saved", !before && toasts.items.first?.chat == agents.id && AgentSession(record: agents.record).yours, "\(before) \(toasts.items.map(\.title))")
        // A goal was checked after the report.
        func checked(_ title: String, _ words: String) -> AgentSession {
            let s = chat(title, "**Nine of ten ship.**\n\nThe tenth is next.")
            var n = TItem.note("Checks that the goal is reached")
            n.meta["goal"] = "check"
            s.items += [n, TItem(kind: .assistant, text: words), TItem(kind: .result)]
            return s
        }
        let holds = checked("Holds", "It all holds.")
        toasts.done(holds)
        let report = toasts.items.first?.line
        toasts.done(checked("Corrected", "**Eight of ten ship: one price was wrong.**"))
        check("toast: after a check that only confirms it shows the report, else what the check corrected", report == "Nine of ten ship." && toasts.items.first?.line == "Eight of ten ship: one price was wrong.", "\(report ?? "-") \(toasts.items.first?.line ?? "-")")
        let fold = TurnFold.make(id: "f", question: holds.items[0], rows: holds.items.dropFirst().map { TranscriptRow.item($0) })
        check("compact: such a turn folds to its report too", fold.lead?.hasPrefix("Nine of ten ship") == true, "\(fold)")
        for i in 1...4 { toasts.done(chat("More \(i)")) }
        check("toast: three at once, the newest on top", toasts.items.map(\.title) == ["More 4", "More 3", "More 2"], "\(toasts.items.map(\.title))")
        if let top = toasts.items.first {
            toasts.open(top)
            check("toast: a click opens its chat and the card goes", m.selection == top.chat.map { .session($0) } && !toasts.items.contains(top) && toasts.items.count == 2, "")
        }
        if let next = toasts.items.first {
            m.selection = next.chat.map { .session($0) }
            RowMarks.shared.select(m.selection, in: store)
            check("toast: opened from the list, its card goes too", !toasts.items.contains(next), "")
        }
        toasts.clear()
        d.set(false, forKey: DoneToasts.key)
        toasts.done(c)
        check("toast: turned off, none comes", toasts.items.isEmpty, "")
        d.set(true, forKey: DoneToasts.key)

        // What the app itself says: the same cards.
        toasts.say("Harbor site", "Archived. ⌥⌘T brings it back", symbol: "archivebox", chat: c.id)
        toasts.say("Report saved, not sent", "No network", symbol: "exclamationmark.triangle.fill", went: false)
        let notes = toasts.items
        check("toast: what the app says is a card with them, longer when it went wrong", notes.map(\.title) == ["Report saved, not sent", "Harbor site"] && notes.map(\.stay) == [DoneToasts.long, DoneToasts.short]
              && notes.first?.orange == true && notes.last?.orange == false && notes.allSatisfy { $0.until != nil && $0.window == nil }, "\(notes)")
        toasts.say("Report saved, not sent", "No network", symbol: "exclamationmark.triangle.fill", went: false)
        check("toast: said twice, it stands once", toasts.items.count == 2, "\(toasts.items.map(\.title))")
        toasts.done(c)
        check("toast: a chat's newest card takes the place of the one before, whoever said it", toasts.items.map(\.title) == ["Booking calendar", "Report saved, not sent"], "\(toasts.items.map(\.title))")
        toasts.hold(true)
        check("toast: under the pointer their time stands still", toasts.items.allSatisfy { $0.until == nil }, "")
        toasts.hold(false)
        check("toast: and begins anew when it leaves", toasts.items.allSatisfy { i in i.until.map { abs($0.timeIntervalSinceNow - i.stay) < 0.5 } ?? false }, "\(toasts.items.map { $0.until?.timeIntervalSinceNow ?? -1 })")
        toasts.clear()
        check("toast: they stand twice as long as they did", DoneToasts.stay == 12 && DoneToasts.short == 4.4 && DoneToasts.long == 7, "\(DoneToasts.stay)")
        let now = Date()
        check("toast: its line runs from full to nothing", RunDown.Line.left(now.addingTimeInterval(12), 12, now) == 1 && RunDown.Line.left(now.addingTimeInterval(3), 12, now) == 0.25 && RunDown.Line.left(now.addingTimeInterval(-1), 12, now) == 0
              && RunDown.Line.left(nil, 12, now) == 1, "")
        // Both kinds are drawn as one: as wide, with one line under the title as high.
        func size(_ i: DoneToasts.Item) -> NSSize { NSHostingController(rootView: DoneToastCard(item: i)).sizeThatFits(in: NSSize(width: 600, height: 400)) }
        let done = size(.init(chat: c.id, title: "Booking calendar", line: "It is live.")), note = size(.init(title: "Booking calendar", line: "Archived.", symbol: "archivebox"))
        check("toast: a chat's and the app's are of one size", done == note && done.width == DoneToastCard.width, "\(done) \(note)")
    }

    /// When a chat says that it is done: once for a message of yours, and not while something of it goes on.
    private static func news(_ check: (String, Bool, String) -> Void, _ chat: (String, String, AgentSession?) -> AgentSession) {
        DoneNews.forget()
        defer { DoneNews.forget() }
        func says(_ s: AgentSession) -> Bool { DoneNews.isOver(s) && DoneNews.isNew(s) }
        func turn(_ s: AgentSession, _ words: String, calls: Int = 0, ask: String? = nil) {
            if let ask { s.append(TItem(kind: .user, text: ask)) }
            for _ in 0..<calls { s.append(TItem(kind: .tool, text: "Bash")) }
            s.append(TItem(kind: .assistant, text: words)); s.append(TItem(kind: .result))
        }
        let s = chat("News", "The build runs.", nil)
        s.background = 1
        check("news: none while it has work running that wakes it", !says(s), "")
        s.background = 0
        s.upNext = [QueuedMessage(text: "next")]
        check("news: none with a message on its way", !says(s), "")
        s.upNext = []
        s.goal = Goal(text: "It is out", state: .working)
        check("news: none on the way to its goal", !Goals.on(s) || !says(s), "")
        s.goal = nil
        let helper = chat("Helper", "", s); helper.startedByAgent = true; helper.state = .running
        check("news: none while a chat its agent started works", !says(s), "")
        helper.state = .idle
        check("news: then it says so", says(s), "")
        turn(s, "Nothing has changed.")
        check("news: once for a message of yours, not each time it wakes", !says(s), "")
        turn(s, "Shall I ship it?")
        check("news: but when it asks you, yes, and that once too", says(s) && !says(s), "")
        turn(s, "It is out.", calls: DoneNews.work)
        check("news: and after real work", says(s), "")
        turn(s, "The colors are done.", ask: "Now the colors")
        check("news: a new message of yours, a new word from it", says(s) && !says(s), "")
        s.goal = Goal(text: "It is out", state: .reached, ended: Date())
        check("news: its goal reached since is news", !Goals.on(s) || says(s) && !says(s), "")
    }

    /// The dots as they are drawn, in light and dark.
    private static func colors(_ check: (String, Bool, String) -> Void) {
        func color(_ sign: RowSign, _ dark: Bool) -> NSColor? {
            let v = NSHostingView(rootView: RowSignView(sign: sign).frame(width: 12, height: 12).background(dark ? Color.black : Color.white))
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = NSRect(x: 0, y: 0, width: 12, height: 12)
            v.layoutSubtreeIfNeeded()
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: r)
            return r.colorAt(x: r.pixelsWide / 2, y: r.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        }
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            for s in [RowSign.asks, .failed, .stopped] {
                let c = color(s, dark)
                check("dots: \(s) is orange in \(mode)", c.map { $0.redComponent > 0.8 && $0.greenComponent > 0.4 && $0.greenComponent < 0.75 && $0.blueComponent < 0.45 } ?? false, "\(String(describing: c))")
            }
            let v = LayerAnimView(kind: .dot, tint: NSColor(Theme.text1))
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = NSRect(x: 0, y: 0, width: 7, height: 7)
            v.layoutSubtreeIfNeeded()
            let dot = v.layer?.sublayers?.first as? CAShapeLayer, ink = dot?.fillColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB)
            check("dots: work is \(dark ? "white" : "near black") in \(mode), and pulses slowly", ink.map { dark ? $0.redComponent > 0.9 : $0.redComponent < 0.2 } ?? false
                  && (LayerAnimView.still || (dot?.animation(forKey: "pulse")?.duration ?? 0) > 2), "\(String(describing: ink)) \(dot?.animation(forKey: "pulse")?.duration ?? 0)")
            let u = color(.unread, dark)
            check("dots: unread is blue in \(mode)", u.map { $0.blueComponent > 0.85 && $0.redComponent < 0.25 } ?? false, "\(String(describing: u))")
        }
    }
}
