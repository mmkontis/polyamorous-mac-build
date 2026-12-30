import AppKit
import SwiftUI

/// Checks for Finished (Finished.swift), run with --units: which chats stand in it, in what order, and what the list shows of them.
@MainActor
enum FinishedTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, order = SidebarOrder.shared, done = FinishedChats.shared, d = UserDefaults.standard
        let sel = m.selection, look = Look.shared, bar = look.bar, folded = done.folded, list = m.showSidebar, page = m.railPage
        // The real pointer may be over this run's hidden window.
        order.setHovering(false)
        let kept = done.here
        if folded { done.toggle() }
        if kept { done.toggleHere() }
        done.forget()
        look.bar = .column
        m.selection = .accounts
        let base = NSTemporaryDirectory() + "cc-done-" + UUID().uuidString.prefix(6)
        let one = m.workspaces.add(base + "/one", name: "One"), two = m.workspaces.add(base + "/two", name: "Two")
        var made: [AgentSession] = []
        defer {
            order.setHovering(false)
            for s in made.reversed() { store.delete(s) }
            m.workspaces.remove(one.id); m.workspaces.remove(two.id)
            done.forget()
            if done.folded != folded { done.toggle() }
            if done.here != kept { done.toggleHere() }
            (m.selection, look.bar, m.showSidebar, m.railPage) = (sel, bar, list, page)
        }

        // Which, and in what order.
        typealias F = FinishedChats
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func row(_ ago: Double, unread: Bool = false, open: Bool = false, waits: Bool = false) -> F.Row { F.Row(id: UUID(), ended: now.addingTimeInterval(-ago), unread: unread, open: open, waits: waits) }
        let new = row(60, unread: true), read = row(30), old = row(90_000), oldUnread = row(900_000, unread: true), oldOpen = row(90_000, open: true)
        check("finished: the last to finish is first, read or not", F.pick([oldUnread, new, read], now: now) == [read.id, new.id, oldUnread.id], "")
        check("finished: one you have read goes after a day, not while it is open; one you haven't stays", F.pick([old, oldUnread], now: now) == [oldUnread.id] && F.pick([oldOpen], now: now) == [oldOpen.id], "")
        let news = (1...6).map { row(Double($0) * 10_000, unread: true) }, reads = [row(5), row(6), row(7)]
        check("finished: with more than seven, read ones make room, the oldest first", F.pick(reads + news, now: now) == [reads[0].id] + news.map(\.id), "")
        check("finished: none you haven't read is dropped", F.pick((1...12).map { row(Double($0), unread: true) } + reads, now: now).count == 12, "")

        // Of the chats there are.
        func chat(_ title: String, _ w: Workspace, ago: Double, under p: AgentSession? = nil, unread: Bool = true) -> AgentSession {
            let s = store.create(provider: .claude, cwd: w.path, accountId: "", parent: p, kind: p == nil ? .root : .sub, title: title)
            s.items = [TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: "Done."), TItem(kind: .result)]
            s.lastWorked = Date().addingTimeInterval(600 - ago)
            if !unread { NeedsYouIndex.shared.markSeen(s.id, at: Date().addingTimeInterval(1200)) }
            made.append(s)
            return s
        }
        let a = chat("a", one, ago: 30), b = chat("b", two, ago: 20), kid = chat("kid", one, ago: 10, under: a), c = chat("c", one, ago: 40, unread: false)
        let asked = store.create(provider: .claude, cwd: one.path, accountId: "", title: "asked")
        asked.items = [TItem(kind: .user, text: "go")]
        made.append(asked)
        func rows(_ focus: Workspace? = nil) -> [SlimEntry] {
            order.forgetUnread()
            let mine = { (w: Workspace) in store.roots.filter { m.workspaces.workspace(for: $0.cwd)?.id == w.id && !$0.pinned && $0.archivedAt == nil } }
            return SlimListing(sessions: store, workspaces: m.workspaces, order: order, focus: focus).rows(roots: mine, other: [], under: SidebarLines(store, order))
        }
        func says(_ e: [SlimEntry]) -> [String] {
            e.compactMap {
                switch $0 {
                case .finished(let open, let n, _, _): return open ? "[Finished]" : "[Finished] \(n)"
                case .finishedMore(let n, _): return "more \(n)"
                case .name(let n): return "[" + n + "]"
                case .project(let w, _): return "(" + w.name + ")"
                case .chat(let l): return (l.done ? "*" : "") + String(repeating: ">", count: l.depth) + (l.session?.title ?? "fan")
                default: return nil
                }
            }.filter { ["[", "(One", "(Two", "*", ">", "more"].contains(where: $0.hasPrefix) || made.map(\.title).contains($0) }
        }
        let every = says(rows())
        check("finished: chats of every project stand over the projects, each once, a sub-chat under its own",
              every == ["[Finished]", "*b", "*a", "*>kid", "*c", "[Projects]", "(One)", "asked", "(Two)"], "\(every)")
        check("finished: no two rows share a name of their own", Set(rows().map(\.id)).count == rows().count, "")
        let alone = says(rows(two))
        check("finished: with one project shown they are all there still, and it isn't taken for an empty one", alone == ["[Finished]", "*b", "*a", "*>kid", "*c"], "\(alone)")
        func ids(_ w: Workspace) -> [String] { rows(w).map(\.id) }
        let under = ids(two).firstIndex(of: "gap")
        check("finished: with one project shown there is room between them and what has no name over it", under.map { ids(two)[$0 + 1].hasPrefix("h:") && ids(two)[$0 - 1] == c.id.uuidString } == true && !rows().contains(.gap), "\(ids(two))")

        // Kept to the project shown (a click on All beside its name).
        func choice(_ w: Workspace?) -> String {
            for e in rows(w) { if case .finished(_, _, _, let only) = e { return only.map { $0 ? "project" : "all" } ?? "none" } }
            return "no name"
        }
        check("finished: with one project shown it can keep to that one, with all of them there is nothing to choose", choice(two) == "all" && choice(nil) == "none", "\(choice(two)) \(choice(nil))")
        done.toggleHere()
        let mine = says(rows(two))
        var own: [SidebarLine] = []
        for e in rows(two) { if case .chat(let l) = e, l.done { own.append(l) } }
        check("finished: kept to it only its chats stand there, without the project's sign", mine == ["[Finished]", "*b"] && own.allSatisfy { $0.own && $0.inset == 0 } && choice(two) == "project", "\(mine)")
        check("finished: another project has its own there, a sub-chat under its chat", says(rows(one)).filter { $0.contains("*") } == ["*a", "*>kid", "*c"], "\(says(rows(one)))")
        check("finished: all projects shown, all of them are there as before", says(rows()) == every, "\(says(rows()))")
        check("finished: that is kept for the next launch as well", FinishedChats(d).here, "")
        order.setHovering(true)
        _ = rows(one)
        check("finished: under the pointer another project's chats come at once", says(rows(two)) == ["[Finished]", "*b"], "\(says(rows(two)))")
        order.setHovering(false)
        (m.showSidebar, m.railPage) = (true, .chats)
        let shows = m.projectFocus
        m.projectFocus = two.id
        check("finished: one of another project gets the card, it isn't in sight", done.tells(b) && !done.tells(a), "")
        m.projectFocus = nil
        check("finished: with all of them shown it needs none", done.tells(a), "")
        m.projectFocus = shows
        NeedsYouIndex.shared.markSeen(b.id, at: Date().addingTimeInterval(1200))
        _ = rows(two)
        done.clear()
        let none = says(rows(two))
        check("finished: Clear takes only its own, and with none left the way back to all of them stays", none.first == "[Finished]" && !none.contains { $0.hasPrefix("*") } && done.away[c.id] == nil && done.away[b.id] != nil, "\(none)")
        done.toggleHere()
        check("finished: back to every project's", says(rows(two)).filter { $0.hasPrefix("*") } == ["*a", "*>kid", "*c"] && !FinishedChats(d).here, "\(says(rows(two)))")
        done.forgetAway(b)

        // A cloud before the title.
        let cloud = CloudHandoff.shared
        for s in [a, kid] {
            let before = cloud.works(s)
            cloud.putForTests(s.id, CloudHandoff.Record(session: s.id, sid: "s", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date()))
            let there = cloud.works(s)
            cloud.putForTests(s.id, nil)
            check("cloud sign: \(s === a ? "a chat" : "a sub-chat") has it while it works there, and not before or after", !before && there && !cloud.works(s), "")
        }

        // What takes one away, and brings it back.
        a.state = .running
        let busy = says(rows())
        check("finished: at work again it is under its project", busy.contains("a") && !busy.contains("*a"), "\(busy)")
        a.state = .idle; a.background = 1
        let left = says(rows()); a.background = 0
        a.held = HeldMessage(text: "go on", until: Date().addingTimeInterval(600), say: "At 17:00.")
        let held = says(rows()); a.held = nil
        kid.state = .running
        let below = says(rows()); kid.state = .idle
        store.togglePin(a)
        let pinned = says(rows()); store.togglePin(a)
        check("finished: not with work left running, at a limit, or with a sub-chat at work", ![left, held, below].contains { $0.contains("*a") }, "\(left) \(held) \(below)")
        check("finished: a pinned chat keeps its place, under Finished", !pinned.contains("*a") && pinned.firstIndex(of: "[Pinned]").map { pinned[$0 + 1] == "a" && $0 > 0 } == true, "\(pinned)")
        a.lastWorked = Date().addingTimeInterval(570); kid.lastWorked = Date().addingTimeInterval(590)
        done.putAway(a)
        let gone = says(rows())
        check("finished: put away it is back under its project, and read", !gone.contains("*a") && gone.contains("a") && !Unread.isUnread(a), "\(gone)")
        check("finished: that is kept for the next launch", FinishedChats(d).away[a.id] != nil, "")
        a.lastWorked = Date().addingTimeInterval(700)
        check("finished: until its next turn ends", says(rows()).prefix(2) == ["[Finished]", "*a"], "\(says(rows()))")

        // Under the pointer.
        order.setHovering(true)
        _ = rows()
        let e = chat("e", two, ago: -300)
        let still = says(rows())
        check("finished: under the pointer no row moves; a new one waits under its project", !still.contains("*e") && still.contains("e") && still.contains("*a"), "\(still)")
        done.putAway(b)
        check("finished: but × works at once", !says(rows()).contains("*b"), "\(says(rows()))")
        order.setHovering(false)
        check("finished: and it comes in when the pointer leaves, blue for a moment", says(rows()).contains("*e") && done.isNew(e.id) && !done.isNew(c.id), "\(says(rows()))")

        // Clear: all you have read, and only those.
        func clears() -> Int? { rows().compactMap { if case .finished(_, _, let n, _) = $0 { return n }; return nil }.first }
        let seen = (1...9).map { chat("r\($0)", $0 % 2 == 0 ? one : two, ago: 100 + Double($0), unread: false) }
        let full = says(rows())
        check("finished: Clear counts the read ones that stand here", clears() == full.filter { $0.hasPrefix("*r") || $0 == "*c" }.count && (clears() ?? 0) > 0, "\(String(describing: clears())) \(full)")
        NeedsYouIndex.shared.markSeen(a.id, at: Date().addingTimeInterval(1200))
        check("finished: a read chat with an unread one under it isn't counted", !Unread.isUnread(a) && !FinishedChats.isRead(a), "")
        order.setHovering(true)
        done.clear()
        let cleared = says(rows())
        check("finished: Clear puts them all away at once, also those that had no room, and none comes up for them",
              !cleared.contains { $0.hasPrefix("*r") || $0 == "*c" } && seen.allSatisfy { s in cleared.contains(s.title) } && cleared.contains("c"), "\(cleared)")
        check("finished: what you haven't read stays, and a chat with an unread one under it", cleared.contains("*e") && cleared.contains("*a") && cleared.contains("*>kid"), "\(cleared)")
        order.setHovering(false)
        check("finished: with nothing read left there is no Clear", clears() == 0 && says(rows()).contains("*e"), "\(String(describing: clears())) \(says(rows()))")
        check("finished: that is kept for the next launch too", seen.allSatisfy { FinishedChats(d).away[$0.id] != nil }, "")
        for s in seen { store.delete(s); made.removeAll { $0 === s } }
        NeedsYouIndex.shared.markSeen(a.id, at: Date().addingTimeInterval(600))

        // What waits for you: over the others, with its pill, until you answer.
        let w1 = row(50, waits: true), w2 = row(80_000, waits: true), late = row(90_000, waits: true), card = row(900_000, unread: true, waits: true)
        check("finished: what waits for you is first, and isn't dropped for room", F.pick([new, w2] + reads + news + [w1], now: now).prefix(2) == [w1.id, w2.id], "")
        check("finished: a question you have read goes after a day too, one that holds up the work never does", F.pick([late, card, read], now: now) == [card.id, read.id], "")
        func need(_ s: AgentSession) -> Needs? { FinishedChats.needs(s) }
        let ask = chat("ask", two, ago: 500)
        ask.items = [TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: "Both work. Which one shall I ship?"), TItem(kind: .result)]
        let asks = says(rows())
        check("finished: one that ends with a question is over the ones that are done", asks.prefix(2) == ["[Finished]", "*ask"] && need(ask) == .answer, "\(asks)")
        NeedsYouIndex.shared.markSeen(ask.id, at: Date().addingTimeInterval(1200))
        check("finished: it still says so when you have looked, there only, and Clear leaves it",
              need(ask) == .answer && Needs.of(ask, unread: Unread.isUnread(ask)) == nil && !FinishedChats.isRead(ask) && { done.clear(); return says(rows()).contains("*ask") }(), "\(says(rows()))")
        ask.items[1].text = "It is ready.\n\nNeeds you: Plug in the charger."
        check("finished: what you have to do is no question", need(ask) == .you, "\(String(describing: need(ask)))")
        ask.items[1].text = "It is ready.\n\nNeeds you: nothing."
        check("finished: one that needs nothing has no pill", need(ask) == nil && FinishedChats.isRead(ask), "\(String(describing: need(ask)))")

        // It reached its goal: green, whatever its report ends with, and it waits for nothing.
        ask.items = [TItem(kind: .user, text: "go"), TItem(kind: .assistant, text: "It is live. Want me to add a dark one?"), TItem(kind: .result)]
        let offer = need(ask)
        ask.goal = Goal(text: "The page is live", state: .reached, ended: Date().addingTimeInterval(60))
        func pill(_ unread: Bool, _ finished: Bool, below: Int = 0) -> Needs? { Needs.reached(ask, sign: RowSign.of(ask, below: below, unread: unread, unreadBelow: 0), unread: unread, finished: finished) }
        check("finished: a reached goal is no question any more, also when its report ends with an offer", offer == .answer && need(ask) == nil && Needs.of(ask, unread: true) == nil && FinishedChats.isRead(ask), "\(String(describing: offer)) \(String(describing: need(ask)))")
        check("finished: its pill says Goal done, here also when it is read, under its project until then", pill(true, true) == .done && pill(false, true) == .done && pill(true, false) == .done && pill(false, false) == nil && Needs.done.rawValue == "Goal done", "")
        check("finished: not while a chat under it works, nor for one that works for a program", pill(true, false, below: 1) == nil && { ask.quiet = true; defer { ask.quiet = false }; return pill(true, true) == nil }(), "")
        ask.items[1].text = "It is ready.\n\nNeeds you: Plug in the charger."
        check("finished: nor does it need you by a line in that report", need(ask) == nil && RowSign.of(ask, below: 0, unread: true, unreadBelow: 0) == .unread, "\(String(describing: need(ask)))")
        ask.goal?.ended = Date().addingTimeInterval(-60)
        check("finished: nor by what it says after that, woken by work of its own", need(ask) == nil && pill(true, true) == .done, "\(String(describing: need(ask)))")
        ask.goal?.state = .blocked
        check("finished: a goal that is stuck still needs you", need(ask) == .you && pill(true, true) == nil, "\(String(describing: need(ask)))")
        ask.goal = nil
        ask.items[1].text = "It is ready.\n\nNeeds you: nothing."

        done.forgetAway(c)
        c.state = .running
        let works = says(rows())
        var card1 = TItem(kind: .permission, text: "Bash"); card1.status = "pending"; c.items.append(card1)
        c.state = .waiting
        let stops = says(rows())
        check("finished: one that stops for your OK comes up from under its project, first", works.contains("c") && stops.prefix(2) == ["[Finished]", "*c"] && need(c) == .ok, "\(works) \(stops)")
        done.putAway(c)
        let hid = says(rows())
        c.state = .running; c.state = .waiting
        check("finished: put away it is under its project, and here again when it asks the next time", hid.contains("c") && !hid.contains("*c") && says(rows()).contains("*c"), "\(hid) \(says(rows()))")
        c.quiet = true
        check("finished: not one that works for a program", !says(rows()).contains("*c") && need(c) == nil, "\(says(rows()))")
        c.quiet = false
        c.state = .running
        check("finished: answered, it is at work under its project", !says(rows()).contains("*c") && need(c) == nil, "\(says(rows()))")
        c.items.removeLast(); c.state = .idle
        NeedsYouIndex.shared.markSeen(c.id, at: Date().addingTimeInterval(1200))

        a.lastWorked = Date().addingTimeInterval(-100)
        done.putAway(a)
        kid.state = .waiting
        let deep = says(rows())
        check("finished: a sub-chat that stops brings its chat up, which says so while it is folded", deep.prefix(3) == ["[Finished]", "*a", "*>kid"] && need(a) == .you && FinishedChats.needs(a, folded: false) == nil && need(kid) == .ok, "\(deep)")
        a.state = .running
        check("finished: not while the chat over it works on", !says(rows()).contains("*a"), "\(says(rows()))")
        a.state = .idle; kid.state = .idle
        store.delete(ask); made.removeAll { $0 === ask }
        a.lastWorked = Date().addingTimeInterval(700); kid.lastWorked = Date().addingTimeInterval(590)
        NeedsYouIndex.shared.markSeen(a.id, at: Date().addingTimeInterval(600))
        done.putAway(c)
        done.forgetAway(a)

        // More than fit, and folded.
        let many = (1...8).map { chat("m\($0)", two, ago: -400 - Double($0)) }
        let some = says(rows())
        check("finished: seven stand here, and the rest under their projects", some.filter { $0.hasPrefix("*m") }.count == 7 && some.contains("more 3") && some.contains("m1") && some.contains("a"), "\(some)")
        done.toggleAll()
        let whole = says(rows())
        check("finished: Show more shows them all, and can be taken back", whole.contains("*m1") && whole.contains("*a") && whole.contains("more 0"), "\(whole)")
        done.toggleAll()
        done.toggle()
        let shut = says(rows())
        check("finished: folded, its name says how many are unread and every chat is under its project", shut.first?.hasPrefix("[Finished] ") == true && !shut.contains { $0.hasPrefix("*") } && many.allSatisfy { s in rows(two).contains { $0.id == s.id.uuidString } }, "\(shut)")
        check("finished: that is kept too", FinishedChats(d).folded, "")

        // The card at the top right.
        (m.showSidebar, m.railPage) = (true, .chats)
        check("finished: folded, the card says it as before", !done.tells(a), "")
        done.toggle()
        check("finished: with the list there no card has to; for a pinned chat, a sub-chat or without the list it does",
              done.tells(a) && !done.tells(kid) && { m.showSidebar = false; defer { m.showSidebar = true }; return !done.tells(a) }() && { store.togglePin(a); defer { store.togglePin(a) }; return !done.tells(a) }(), "")
        let cards = DoneToasts.shared
        cards.clear(); cards.done(a, card: false)
        check("finished: then none is made", cards.items.isEmpty, "\(cards.items)")
        _ = c
    }
}
