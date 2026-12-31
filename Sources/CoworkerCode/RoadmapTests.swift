import AppKit

/// Checks of the roadmap (Roadmap.swift, RoadmapTools.swift) and of what reviewers find (PRReviews.swift), with --units. No agent is started and
/// nothing is read from GitHub.
@MainActor
enum RoadmapTests {
    typealias Check = (String, Bool, String) -> Void

    static func unitChecks(_ check: Check) {
        mapChecks(check)
        toolChecks(check)
        reviewChecks(check)
        if Lifecycle.ownsData { storeChecks(check); placeChecks(check) }
    }

    private static func item(_ n: Int, after: [Int] = [], _ f: (inout RoadItem) -> Void = { _ in }) -> RoadItem { var i = RoadItem(id: n, title: "Item \(n)"); i.after = after; f(&i); return i }
    private static func map(_ items: [RoadItem], runs: Bool = true, atOnce: Int = 3) -> Roadmap { var m = Roadmap(id: UUID()); (m.items, m.runs, m.atOnce, m.next) = (items, runs, atOnce, items.count + 1); return m }
    private static func ids(_ l: [RoadItem]) -> [Int] { l.map(\.id) }

    private static func mapChecks(_ check: Check) {
        let m = map([item(1) { $0.state = .done }, item(2, after: [1]), item(3, after: [2]), item(4) { $0.ask = "Which plan?" }, item(5), item(6), item(7)])
        check("roadmap: what starts by itself has its earlier items done and asks nothing of you, a few at once, in order", ids(m.toStart()) == [2, 5, 6], "\(ids(m.toStart()))")
        check("roadmap: with that off nothing does", map(m.items, runs: false).toStart().isEmpty, "")
        let busy = map([item(1) { $0.state = .working }, item(2) { $0.state = .working }, item(3), item(4)])
        check("roadmap: those at work take their room", ids(busy.toStart()) == [3], "\(ids(busy.toStart()))")
        let live = map([item(1) { $0.live = true }, item(2) { $0.live = true }, item(3)])
        check("roadmap: never two at once that change what is live", ids(live.toStart()) == [1, 3], "\(ids(live.toStart()))")
        check("roadmap: nor one beside one at work", ids(map([item(1) { $0.live = true; $0.state = .working }, item(2) { $0.live = true }, item(3)]).toStart()) == [3], "")
        check("roadmap: one dropped, or gone, holds nothing up", ids(map([item(1) { $0.state = .dropped }, item(2, after: [1, 99])]).toStart()) == [2], "")
        let g = m.groups()
        check("roadmap: in groups, what waits for you among what needs you", g.map(\.0) == [.you, .next, .later, .done] && ids(g[0].1) == [4] && ids(g[1].1) == [2, 5, 6, 7] && ids(g[2].1) == [3], "\(g.map { ($0.0.rawValue, ids($0.1)) })")
        check("roadmap: a circle is found", map([item(1, after: [3]), item(2, after: [1]), item(3, after: [2])]).circle(from: 1) && !m.circle(from: 3), "")

        let w = item(1) { $0.state = .working; $0.chat = UUID() }
        let done = Roadmap.follow(w, .reached("Ran it")), stuck = Roadmap.follow(w, .stuck("Which plan?")), gone = Roadmap.follow(w, .gone)
        check("roadmap: an item follows its chat", done.state == .done && done.word == "Ran it" && done.finished != nil && stuck.state == .needsYou && stuck.word == "Which plan?" && gone.state == .needsYou && gone.chat == nil, "")
        check("roadmap: answered, it goes on", Roadmap.follow(stuck, .working).state == .working && Roadmap.follow(done, .working).state == .done, "")
        check("roadmap: one with no chat is left alone", Roadmap.follow(item(2), .reached("x")) == item(2), "")

        var b = map([item(1) { $0.state = .done; $0.word = "Merged in #12" }, item(2, after: [1]) { $0.doneWhen = "A new email can sign up"; $0.live = true; $0.place = "lib/auth" }, item(3) { $0.state = .working; $0.place = "app/jobs" }])
        b.rules = "Ask Codex for a review."
        let t = b.brief(b[2]!, project: "Harbor")
        check("roadmap: a chat is told its item, what it builds on, who works beside it and the rules", ["#2 of Harbor", "A new email can sign up", "lib/auth", "Merged in #12", "#3 Item 3 [app/jobs]", "Ask Codex", "know the way back"].allSatisfy(t.contains), t)

        b.items[1].ask = "Which day?"
        check("roadmap: started by you, it knows what it had waited for", b.brief(b[2]!, project: "Harbor").contains("needed this from the user: Which day?") && !t.contains("needed this"), "")

        let old = try? JSONDecoder.iso.decode(Roadmap.self, from: Data(#"{"id":"\#(UUID().uuidString)","atOnce":40,"items":[{"id":7,"title":"A","state":"someday","new":1}]}"#.utf8))
        check("roadmap: one of another version still loads, and no number comes twice", old?.items.first?.state == .planned && old?.next == 8 && old?.atOnce == Roadmap.most, "\(String(describing: old))")
        let round = (try? JSONEncoder.iso.encode(m)).flatMap { try? JSONDecoder.iso.decode(Roadmap.self, from: $0) }
        check("roadmap: read back as it was written", round == m, "")
        let page = UUID()
        check("roadmap: its page is remembered, and its tab", SidebarItem(key: SidebarItem.roadmap(page).key) == .roadmap(page) && DockTab(key: DockTab.roadmap(page).key) == .roadmap(page) && DockTab(key: "roadmap:no") == nil, "")
    }

    private static func toolChecks(_ check: Check) {
        let empty = Roadmap(id: UUID())
        let a = RoadmapTools.apply(["goal": "Out in January", "add": [["title": "Bring it back", "done_when": "It answers", "part": "Platform", "live": true], ["title": "Move out", "done_when": "It is off", "after": ["bring it back"], "size": "l"]]], to: empty)
        check("roadmap tool: items are added, and one can come after another of the same call by its title", !a.failed && a.map.items.map(\.id) == [1, 2] && a.map[2]?.after == [1] && a.map[2]?.size == "L" && a.map[1]?.live == true && a.map.goal == "Out in January", a.said)
        func no(_ c: JSON, _ word: String) -> Bool { let r = RoadmapTools.apply(c, to: a.map); return r.failed && r.map == a.map && r.said.contains(word) }
        check("roadmap tool: a mistake changes nothing and is said", no(["add": [["title": "X", "done_when": "y"], ["title": "Z", "after": ["Nope"]]]], "Nope") && no(["change": [["id": 9]]], "#9") && no(["add": [["title": "move OUT"]]], "#2") && no(["start": [2]], "waits for #1") && no(["change": [["id": 1, "after": [2]]]], "itself") && no([:], "nothing to change"), RoadmapTools.apply(["change": [["id": 1, "after": [2]]]], to: a.map).said)
        let c = RoadmapTools.apply(["change": [["id": 1, "state": "done", "note": "Checked it"], ["id": 2, "needs_user": "Which day?"]], "order": [2, 1], "run": true, "at_once": 9], to: a.map)
        check("roadmap tool: items change, stand in the order given, and it can be set running", !c.failed && c.map.items.map(\.id) == [2, 1] && c.map[1]?.state == .done && c.map[1]?.word == "Checked it" && c.map[2]?.ask == "Which day?" && c.map.runs && c.map.atOnce == Roadmap.most, c.said)
        check("roadmap tool: needs_user empty takes it away", RoadmapTools.apply(["change": [["id": 2, "needs_user": ""]]], to: c.map).map[2]?.ask == nil, "")
        check("roadmap tool: what an agent can't set by hand", { let r = RoadmapTools.apply(["change": [["id": 2, "state": "working"]]], to: a.map); return r.failed && r.said.contains("follow") }(), "")
        let d = RoadmapTools.describe(c.map, name: "Harbor", all: true)
        check("roadmap tool: read out with what waits for what", d.contains("1 of 2 done") && d.contains("#2 Move out") && d.contains("needs the user: Which day?") && d.contains("done when: It is off"), d)
        check("roadmap tool: agents have both", RoadmapTools.names.isSubset(of: Set(CoworkerMCP.tools.compactMap { $0.s("name") })), "")
        let words = RoadmapStore.plan + d + CoworkerMCP.tools.compactMap { $0.s("description") }.joined() + a.map.brief(a.map[2]!, project: "Harbor")
        check("roadmap: no long dashes in what it says", !words.contains("\u{2014}") && !words.contains("\u{2013}"), "")
    }

    private static func reviewChecks(_ check: Check) {
        func thread(_ id: String, _ login: String, _ type: String = "Bot", resolved: Bool = false, outdated: Bool = false, _ body: String = "Real bug") -> JSON {
            ["id": id, "isResolved": resolved, "isOutdated": outdated, "path": "a.ts", "line": 12, "comments": ["nodes": [["body": body, "author": ["__typename": type, "login": login]] as JSON]] as JSON]
        }
        func pr(_ state: String, _ t: [JSON]) -> String { JSONText.encode(["data": ["repository": ["pullRequest": ["state": state, "reviewThreads": ["nodes": t]] as JSON] as JSON] as JSON]) }
        let codex = "chatgpt-codex-connector"
        let l = PRReviews.parse(pr("OPEN", [thread("1", codex), thread("2", codex, resolved: true), thread("3", codex, outdated: true), thread("4", "a-stranger", "User"), thread("5", "claude", "User"), thread("6", "some-bot")]))
        check("reviews: only open findings of reviewers known by name, and never a person's words", l.map(\.id) == ["1"] && l.first?.by == "Codex" && l.first?.line == 12, "\(l)")
        check("reviews: a pull request that is closed has none", PRReviews.parse(pr("MERGED", [thread("1", codex)])).isEmpty && PRReviews.parse("nonsense").isEmpty, "")
        let body = "**<sub><sub>![P2 Badge](https://img.shields.io/badge/P2-yellow?style=flat)</sub></sub>  Check it for expiry**\n\nThe branch returns it.<!-- x -->\n\nUseful? React with 👍 / 👎."
        check("reviews: read without badges and thanks", PRReviews.plain(body) == "**P2 Badge  Check it for expiry**\n\nThe branch returns it.", PRReviews.plain(body))
        let i = PRInfo(number: 12, state: "OPEN", isDraft: false, url: "https://github.com/a/b/pull/12", title: "T")
        let first = PRReviews.message(i, l, last: false), last = PRReviews.message(i, l, last: true)
        check("reviews: the chat is told what and where, not to merge, and asks for one more look but the last time", first.contains("a.ts:12") && first.contains("#12") && first.contains("Don't merge") && first.contains("@codex review") && !last.contains("@codex review") && !first.contains("\u{2014}"), first)
    }

    /// A roadmap from its first item to its last, with chats that no agent runs in.
    private static func storeChecks(_ check: Check) {
        let m = AppModel.shared, fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cc-road-" + UUID().uuidString.prefix(8), isDirectory: true), place = root.appendingPathComponent("Harbor").path
        try? fm.createDirectory(atPath: place, withIntermediateDirectories: true)
        let w = m.workspaces.add(place, name: "Harbor road"), was = Set(m.sessions.sessions.map(\.id))
        defer { for s in m.sessions.sessions where !was.contains(s.id) { m.sessions.delete(s) }; m.workspaces.remove(w.id); try? fm.removeItem(at: root) }
        let store = RoadmapStore(root)
        store.hands = { _, i in let s = m.sessions.create(provider: .claude, cwd: place, title: i.title); s.goal = Goal(text: i.doneWhen); return s.id }
        store.change(w.id) { $0.items = [item(1), item(2, after: [1]), item(3)]; $0.next = 4; $0.atOnce = 1 }
        store.tick()
        check("roadmap store: nothing starts until you say so", store.maps[w.id]!.working.isEmpty, "")
        store.change(w.id) { $0.runs = true }
        store.tick()
        func now(_ n: Int) -> RoadItem { store.maps[w.id]![n]! }
        check("roadmap store: then the first one does, in a chat of its own", now(1).state == .working && now(1).chat != nil && now(3).state == .planned && store.item(of: now(1).chat!)?.item.id == 1, "\(now(1))")
        let s = m.sessions.session(now(1).chat)!
        s.goal?.state = .blocked; s.goal?.word = "Which plan?"
        store.tick()
        check("roadmap store: blocked, it needs you, and the next goes on beside it", now(1).state == .needsYou && now(1).word == "Which plan?" && now(3).state == .working && now(2).state == .planned, "")
        s.goal?.state = .reached; s.goal?.word = "Ran it"
        m.sessions.session(now(3).chat)!.goal?.state = .reached
        store.tick()
        check("roadmap store: reached, it is done, and what waited for it starts", now(1).state == .done && now(1).word == "Ran it" && now(3).state == .done && now(2).state == .working, "\(store.maps[w.id]!.items.map(\.state))")
        // Taken over by hand, with "keeps going by itself" off: its goal says working, and nothing moves it on.
        store.change(w.id) { $0.items.append(item(9) { $0.state = .working; $0.chat = s.id }) }
        (s.goal, s.persistent) = (Goal(text: "It is there"), true)
        store.tick()
        check("roadmap store: a chat that goes on by itself is at work between two turns", now(9).state == .working, "\(now(9))")
        s.persistent = false
        store.tick(now: Date()); store.tick(now: Date().addingTimeInterval(130))
        check("roadmap store: one that doesn't, and has ended, needs you and gives its place back", now(9).state == .needsYou && now(9).word.contains("mark it done"), "\(now(9))")
        store.change(w.id) { $0.items.removeAll { $0.id == 9 } }
        let again = RoadmapStore(root)
        check("roadmap store: kept for the next launch", again.maps[w.id]?.items.map(\.state) == store.maps[w.id]?.items.map(\.state), "")
        m.sessions.delete(m.sessions.session(now(2).chat)!)
        store.tick()
        check("roadmap store: with its chat deleted it needs you, and doesn't start over by itself", now(2).state == .needsYou && now(2).chat == nil, "\(now(2))")
        // As the server hands it in: a file in the inbox, taken, answered and gone.
        let r = RoadmapRequest(project: w.id, change: JSONText.encode(["add": [["title": "From a chat", "done_when": "It is here"]]] as JSON)), bad = RoadmapRequest(project: w.id, change: JSONText.encode(["change": [["id": 99]]] as JSON))
        try? fm.createDirectory(at: RoadmapTools.inbox, withIntermediateDirectories: true)
        for (n, x) in [("1", r), ("2", bad)] { try? JSONEncoder.iso.encode(x).write(to: RoadmapTools.inbox.appendingPathComponent(n + ".json")) }
        RoadmapTools.take(store)
        func said(_ x: RoadmapRequest) -> [String: String] { (try? Data(contentsOf: Paths.support.appendingPathComponent("session-replies/\(x.req).json"))).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] } ?? [:] }
        check("roadmap tool: what a chat asks for is done by the app and answered, and a mistake too", store.maps[w.id]?.items.last?.title == "From a chat" && said(r)["said"]?.contains("From a chat") == true && said(r)["failed"] == nil && said(bad)["failed"] != nil && ((try? fm.contentsOfDirectory(atPath: RoadmapTools.inbox.path)) ?? ["x"]).isEmpty, "\(said(r)) \(said(bad))")
        for x in [r, bad] { try? fm.removeItem(at: Paths.support.appendingPathComponent("session-replies/\(x.req).json")) }
        try? Data("{ nonsense".utf8).write(to: root.appendingPathComponent("roadmaps.json"))
        let broken = RoadmapStore(root)
        check("roadmap store: a list that can't be read is set aside, not written over", broken.maps.isEmpty && broken.broken.map { fm.fileExists(atPath: $0.path) } == true, "")
    }

    /// In the side panel first, the whole page by its button, and back beside the chat it came from.
    private static func placeChecks(_ check: Check) {
        let m = AppModel.shared, was = (m.selection, m.dockTabs, m.dockTab, m.showDock, m.lastChat), place = FileManager.default.temporaryDirectory.appendingPathComponent("cc-road-" + UUID().uuidString.prefix(8)).path
        try? FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        let w = m.workspaces.add(place, name: "Harbor place")
        func chat(_ t: String) -> AgentSession { let s = m.sessions.create(provider: .claude, cwd: place, title: t); s.append(TItem(kind: .user, text: t)); return s }
        let a = chat("First"), b = chat("Second")
        defer {
            m.selection = was.0
            for s in [a, b] { m.sessions.delete(s) }
            m.workspaces.remove(w.id); try? FileManager.default.removeItem(atPath: place)
            (m.dockTabs, m.dockTab, m.showDock, m.lastChat) = (was.1, was.2, was.3, was.4)
        }
        let tab = DockTab.roadmap(w.id), page = SidebarItem.roadmap(w.id)
        m.selection = .session(b.id); m.selection = .session(a.id)
        RoadmapView.show(w.id)
        check("roadmap: it opens in the side panel, and the chat stays", m.selection == .session(a.id) && m.showDock && m.dockTab == tab, "\(String(describing: m.dockTab))")
        RoadmapView.show(w.id)
        check("roadmap: once, however often it is opened", m.dockTabs.filter { $0 == tab }.count == 1, "")
        RoadmapView.full(w.id)
        check("roadmap: Full page gives it the page, and the panel lets it go", m.selection == page && !m.dockTabs.contains(tab), "\(m.dockTabs)")
        RoadmapView.show(w.id)
        check("roadmap: on its own page it isn't opened a second time beside itself", m.selection == page && !m.dockTabs.contains(tab), "")
        RoadmapView.beside(w.id)
        check("roadmap: and back beside the chat it came from", m.selection == .session(a.id) && m.dockTab == tab && m.showDock, "")
        RoadmapView.full(w.id)
        m.lastChat[w.id.uuidString] = b.id.uuidString
        m.sessions.delete(a)
        RoadmapView.beside(w.id)
        check("roadmap: with that chat deleted, beside the project's last one", m.selection == .session(b.id) && m.dockTab == tab, "")
    }

    // MARK: pictures (--look-shots DIR roadmap)

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared, store = RoadmapStore.shared
        func demo(_ runs: Bool = true) {
            var r = Roadmap(id: LookDemo.harbor.id)
            r.goal = "The new calendar is out for every harbor by the end of January."
            (r.runs, r.atOnce) = (runs, 3)
            func add(_ t: String, _ part: String, _ size: String = "M", after: [Int] = [], _ f: (inout RoadItem) -> Void = { _ in }) { var i = RoadItem(id: r.next, title: t); (i.part, i.size, i.after) = (part, size, after); f(&i); r.items.append(i); r.next += 1 }
            add("Move the bookings to the new database", "Platform", "L") { $0.state = .done; $0.finished = Date(); $0.word = "All 41,200 bookings compared, none missing" }
            add("Fix time zones for bookings from abroad", "Calendar") { $0.state = .working; $0.chat = m.sessions.sessions.first { $0.title == "Fix time zones" }?.id }
            add("Export invoices as PDF", "Billing", "S") { $0.state = .done; $0.finished = Date().addingTimeInterval(-9000); $0.word = "One invoice and a whole month at once" }
            add("Switch payments to live", "Billing") { $0.live = true; $0.ask = "Sign in to Stripe and approve the switch"; $0.why = "Production has test keys only, so nobody can pay."; $0.doneWhen = "One real purchase gives the right plan, and its refund works."; $0.place = "server/billing" }
            add("Week view on the phone", "Calendar", "L", after: [2])
            add("Reminders by email the day before", "Calendar", "S")
            add("Check every page on a slow connection", "Platform", "S") { $0.live = true }
            add("Import from the old calendar", "Platform", "M", after: [1])
            add("Yearly plan with a discount", "Billing", "S", after: [4])
            store.demo(r, for: r.id)
        }
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 800), _ show: @escaping () -> Void) -> Page {
            Page(name: name, size: size, wait: 1.4) { (RoadmapView.showOpen, RoadmapView.showVersion, RoadmapView.showFolds) = (nil, nil, []); m.selection = .accounts; m.railPage = .chats; m.projectFocus = LookDemo.harbor.id; store.demo(nil, for: LookDemo.harbor.id); show(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { m.selection = .roadmap(LookDemo.harbor.id) } }
        }
        /// Beside a chat, as a click in the sidebar opens it.
        func panel(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 800), _ open: Int? = nil) -> Page {
            Page(name: name, size: size, wait: 1.8) {
                (RoadmapView.showOpen, m.railPage, m.projectFocus) = (open, .chats, LookDemo.harbor.id)
                demo()
                m.selection = .session(LookDemo.calendar.id)
                m.showDock = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { m.dockTabs = []; RoadmapView.show(LookDemo.harbor.id) }
            }
        }
        return [
            panel("panel"),
            panel("panel-open", NSSize(width: 1240, height: 800), 4),
            panel("panel-narrow", NSSize(width: 960, height: 760)),
            page("page") { demo() },
            page("open") { demo(false); RoadmapView.showOpen = 4 },
            page("held") { demo(); store.demo(store.maps[LookDemo.harbor.id], for: LookDemo.harbor.id, held: "Waits for disk space: 3.1 GB free") },
            page("empty") {},
            page("narrow", NSSize(width: 860, height: 760)) { demo() },
        ] + RoadmapVersionTests.pages({ name, size, show in
            Page(name: name, size: size, wait: 1.8) {
                (RoadmapView.showOpen, m.railPage, m.projectFocus) = (nil, .chats, LookDemo.harbor.id)
                show()
                m.selection = .session(LookDemo.calendar.id)
                m.showDock = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { m.dockTabs = []; RoadmapView.show(LookDemo.harbor.id) }
            }
        }, { name, size, show in page(name, size, show) })
    }
}
