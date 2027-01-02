import SwiftUI
import AppKit
import JavaScriptCore

/// Several live screens in one chat (ScreenLanes.swift, ScreenCards.swift): which there are, what stands under each, and their pictures.
@MainActor
enum LaneTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        helpers(check)
        own(check)
        chats(check)
        names(check)
        tabs(check)
        sizes(check)
    }

    private static func call(_ name: String, _ input: JSON = [:], out: String? = "ok", status: String = "done", ago: Double = 5, by: String? = nil) -> TItem { AgentShots.call(nil, name, input, out: out, status: status, ago: ago, parent: by) }
    private static func helper(_ id: String, _ name: String, _ status: String = "running", ago: Double = 60) -> TItem {
        var t = AgentShots.call(id, "Agent", ["description": name, "prompt": name + "."], out: "Done.", status: status, ago: ago)
        t.meta["agent"] = "general-purpose"; t.meta["background"] = "1"
        if status != "running" { t.meta["took"] = "41" }
        return t
    }
    private static func opened(_ tab: Int, _ site: String, ago: Double = 30, by: String? = nil, tool: String = "mcp__safari-browser__open") -> TItem {
        call(tool, ["url": "https://\(site)/join"], out: "Opened in w334:\(tab): https://\(site)/join\n\nURL: https://\(site)/join\nTitle: Join \(site.prefix { $0 != "." }.capitalized)\nSafari · scroll 0 of 950, viewport 1728x950", ago: ago, by: by)
    }
    private static func session(_ items: [TItem]) -> AgentSession {
        let s = AgentSession(provider: .claude, title: "s", accountId: "", cwd: "/tmp")
        s.state = .running
        s.items = [TItem(kind: .user, text: "go")] + items
        return s
    }
    private static func ids(_ l: [ScreenLane]) -> String { l.map(\.id).joined(separator: " ") }
    private static func titles(_ l: [ScreenLane]) -> String { l.map(\.title).joined(separator: ", ") }
    private static func words(_ l: [ScreenLane]) -> String { l.map(\.words).joined(separator: ", ") }
    private static func hosts(_ l: [ScreenLane]) -> String { l.map(\.site).joined(separator: ", ") }
    private static func places(_ l: [ScreenLane]) -> String { l.map { "\($0.seen.window):\($0.seen.tab)" }.joined(separator: " ") }
    private static func said(_ l: [ScreenLane]) -> String { l.map { "\($0.id) \($0.title) w\($0.seen.window):\($0.seen.tab)\($0.seen.spot) “\($0.words)”" }.joined(separator: " | ") }

    // MARK: helpers

    private static func helpers(_ check: (String, Bool, String) -> Void) {
        let three = [helper("g", "Join at Northwind"), helper("m", "Join at Fjord"), helper("l", "Join at Tern")]
        let pages = [opened(3, "northwind.example", by: "g"), opened(4, "fjord.example", by: "m"), opened(5, "tern.example", by: "l")]
        let press = call("mcp__safari-browser__click", ["text": "Next", "tab": "w334:4"], out: nil, status: "running", ago: 1, by: "m")
        let s = session(three + pages + [press, call("mcp__safari-browser__click", ["text": "Agree", "tab": "w334:3"], ago: 2, by: "g")])
        let a = ScreenAtWork.all(s)
        check("lanes: three helpers in three tabs of one window are three screens, each with its own tab", ids(a) == "g m l" && places(a) == "334:3 334:4 334:5", said(a))
        check("lanes: under each stand its site's name and what it does there", titles(a) == "Northwind, Fjord, Tern" && words(a) == "Clicked “Agree”, Clicking “Next”, Opened tern.example", said(a))
        guard a.count == 3 else { return }
        check("lanes: each with its own clock, and its name whole for who can't see it", a.allSatisfy { $0.since != nil && $0.ended == nil } && a[0].name == "Join at Northwind", "")
        check("lanes: each has a picture of its own", ScreenWatch.of(s.id, a[0]) !== ScreenWatch.of(s.id, a[1]) && ScreenWatch.of(s.id, a[0]) === ScreenWatch.of(s.id, a[0]), "")
        // The turn is over and they go on: they are background work then.
        s.state = .idle; s.background = 3
        check("lanes: they stay while the chat waits for them", ScreenAtWork.all(s).count == 3, said(ScreenAtWork.all(s)))
        s.background = 0
        check("lanes: none once nothing works", ScreenAtWork.all(s).isEmpty, said(ScreenAtWork.all(s)))

        var over = three; over[2] = helper("l", "Join at Tern", "done")
        let b = ScreenAtWork.all(session(over + pages))
        check("lanes: one that is done stays beside the others, with how long it took", b.count == 3 && b[2].ended == .done && b[2].took == 41 && b[2].words == "Done" && b[1].ended == nil, said(b))
        let all = ScreenAtWork.all(session([helper("g", "a", "done"), helper("m", "b", "done")] + pages.prefix(2)))
        check("lanes: and goes with the last of them", all.isEmpty, said(all))
        // The one still at work reads files: what is over doesn't stand there alone.
        let reads = ScreenAtWork.all(session([helper("g", "a", "done"), helper("m", "b")] + [pages[0], call("Grep", ["pattern": "x"], by: "m")]))
        check("lanes: nor does it stay beside one without a page", reads.isEmpty, said(reads))
        let long = ScreenAtWork.all(session([helper("g", "a", "done", ago: 60 + ScreenAtWork.together + 5), helper("m", "b"), pages[0], pages[1]]))
        check("lanes: one of an earlier round isn't among them", ids(long) == "m", said(long))
        let mixed = ScreenAtWork.all(session([helper("g", "a"), helper("m", "b"), pages[0], call("Grep", ["pattern": "x"], by: "m"), opened(7, "harbor.example")]))
        check("lanes: the chat's own page stands beside a helper's; one that only reads files has none", ids(mixed) == "own g" && mixed[0].seen.tab == 7 && mixed[0].since == nil, said(mixed))

        // Codex has names of its own for its helpers and its tools.
        let codex = [("g", "join northwind"), ("m", "join fjord")].map { p -> TItem in
            var t = TItem(id: p.0, kind: .tool, text: p.1)
            (t.toolName, t.status) = ("Agent", "running")
            t.meta = ["agent": "agent", "thread": "t-" + p.0, "background": "1"]
            return t
        }
        let theirs = [opened(3, "northwind.example", by: "g", tool: "safari-browser.open"), opened(4, "fjord.example", by: "m", tool: "safari-browser.open")]
        let cx = ScreenAtWork.all(session(codex + theirs))
        check("lanes: Codex's helpers have theirs too", ids(cx) == "g m" && titles(cx) == "Northwind, Fjord" && hosts(cx) == "northwind.example, fjord.example", said(cx))

        // A password window that one of them has open.
        var ask = call("mcp__driver__fill_password", ["label": "Fjord", "tab": "w334:4"], out: nil, status: "running", ago: 1, by: "m")
        ask.meta["server"] = "1"
        let waits = session(three + pages + [ask])
        waits.asksLater = [ask.id]
        let w = ScreenAtWork.all(waits)
        check("lanes: the one that waits for a password says so, the others work on", w.filter(\.asks).map(\.id) == ["m"] && w.count == 3 && w.first(where: \.asks)?.words == ScreenAtWork.needs, said(w))

        // The list of them over the screens.
        var told = three[1]
        told.meta["progress"] = "Join at Fjord"
        let does = AgentRun.now(told, [press])
        told.meta["progress"] = "Reading notes.md"
        check("lanes: their list says what each does, not its name again", does == "Safari · clicking “Next”" && AgentRun.now(told, [press]) == "Reading notes.md", does ?? "nothing")
        let early = ScreenAtWork.all(session(three + pages.prefix(2)))
        check("lanes: no name changes when the next one gets to its page", titles(early) == "Northwind, Fjord" && titles(ScreenAtWork.all(session(three + pages.prefix(1)))) == "Northwind", said(early))

        // The line under them.
        let line = Activity.describe(session(three + pages), elapsed: 70), one = Activity.describe(session([three[0], pages[0]]), elapsed: 70)
        check("lanes: the line under them says how many there are, and since when", line.words == "3 agents at work" && line.since.map { abs($0.timeIntervalSince(three[0].at)) < 0.1 } == true && one.words == "Join at Northwind", "\(line.words) | \(one.words)")
        s.background = 3
        let left = Activity.describe(s, elapsed: 70).words
        s.background = 4
        let more = Activity.describe(s, elapsed: 70).words
        check("lanes: also once the turn is over, and only agents are called so", left == "3 agents at work" && more == "4 running in the background", "\(left) | \(more)")
        s.background = 0
    }

    // MARK: its own tabs

    private static func own(_ check: (String, Bool, String) -> Void) {
        func at(_ tab: Int, _ ago: Double) -> TItem { call("mcp__safari-browser__click", ["ref": "e1", "tab": "w334:\(tab)"], ago: ago) }
        func seen(_ items: [TItem]) -> [ScreenLane] { ScreenAtWork.all(session(items)) }
        let a = opened(3, "northwind.example", ago: 60), b = opened(4, "fjord.example", ago: 50)
        let fro = seen([a, b, at(3, 40), at(4, 30)])
        check("lanes: an agent that goes to and fro between two tabs has both on show, each in its place", ids(fro) == "w334:3 w334:4" && hosts(fro) == "northwind.example, fjord.example", said(fro))
        let turned = seen([a, b, at(3, 40), at(4, 30), at(3, 20)])
        check("lanes: also once it is at the other one again, with its name while it clicks there", ids(turned) == "w334:3 w334:4" && titles(turned) == "Join Northwind, Join Fjord", said(turned))
        let once = seen([a, b, at(3, 40)])
        check("lanes: a tab it only looked at isn't one of them", ids(once) == "own" && once[0].seen.tab == 3, said(once))
        let moved = seen([a, at(3, 40), b, at(4, 30)])
        check("lanes: nor is one it has left", ids(moved) == "own" && moved[0].seen.tab == 4, said(moved))
        func begun(_ x: Double, _ y: Double) -> [TItem] { var p = [a, b]; p[0].at = Date().addingTimeInterval(-x); p[1].at = Date().addingTimeInterval(-y); return p }
        let old = seen(begun(430, 400) + [at(3, 40 + ScreenAtWork.fro), at(4, 30)]), waits = seen(begun(400.4, 400) + [at(4, 300), at(4, 30)])
        check("lanes: nor one it hasn't been in for some minutes, unless it began both at once", old.count == 1 && ids(waits) == "w334:3 w334:4", "\(said(old)) || \(said(waits))")
        // A large model takes longer to write them.
        let slow = begun(33, 30)
        let apart = seen(slow + [at(4, 20)])
        for t in slow { ScreenAtWork.message[t.id] = "msg-lanes" }
        let same = seen(slow + [at(4, 20)])
        check("lanes: what one message begins is at once, however slowly it was written", ids(apart) == "own" && ids(same) == "w334:3 w334:4", "\(said(apart)) || \(said(same))")
        for t in slow { ScreenAtWork.message[t.id] = nil }
        let both = seen([a, b, call("mcp__safari-browser__click", ["ref": "e1", "tab": "w334:3"], out: nil, status: "running", ago: 0.4), call("mcp__safari-browser__click", ["ref": "e2", "tab": "w334:4"], out: nil, status: "running", ago: 0.2)])
        check("lanes: two steps begun at once in two tabs are two screens", ids(both) == "w334:3 w334:4", said(both))
        // The app's own browser knows itself in which tab each call was.
        func panel(_ id: String, _ tab: String, _ tool: String, _ input: JSON, _ page: String, _ ago: Double, _ status: String = "done") -> TItem {
            BrowserHands.places["lanes-" + id] = tab
            return AgentShots.call("lanes-" + id, "mcp__coworker-code__" + tool, input, out: "Browser mode: headless\nOpened, and the user sees it beside this chat.\n\(page)\nTabs: 1 “a” (this one), 2 “b”", status: status, ago: ago)
        }
        let opens = [panel("1", "AAA", "browser_open", ["url": "https://a.example/form"], "“Web form” · https://a.example/form", 20.8), panel("2", "BBB", "browser_open", ["url": "https://b.example", "new_tab": true], "“” · https://b.example/", 20.4),
                     panel("3", "CCC", "browser_open", ["url": "https://c.example", "new_tab": true], "“Inputs” · https://www.c.example/in", 20)]
        let typed: JSON = ["steps": [["do": "type", "ref": 3, "text": "42"]] as [JSON]]
        let here = session(opens + [panel("4", "CCC", "browser_act", typed, "“Inputs” · https://www.c.example/in", 10), panel("5", "BBB", "browser_act", typed, "", 1, "running")]), panels = ScreenAtWork.all(here)
        let spots = panels.map(\.seen.spot).joined(separator: " "), names = titles(panels), sites = hosts(panels)
        check("lanes: three tabs of the app's own browser are three screens", ids(panels) == "AAA BBB CCC" && spots == ids(panels) && names == "Web form, b.example, Inputs" && sites == "a.example, b.example, c.example", said(panels))
        check("lanes: each says what was done there last", words(panels) == "Opened a.example, Typing on the page, Typed on the page", words(panels))
        let under = Activity.describe(here, elapsed: 5).at(panels).words, alone = Activity.describe(here, elapsed: 5).at([panels[1]]).words
        check("lanes: and the line under them how many there are", under == "Working in 3 tabs" && alone == "Typing on the page", "\(under) | \(alone)")
        // One after the other, each beside the last: it means to keep them. In Safari every page it opens is a tab of its own, so that says nothing.
        let later = session([panel("6", "AAA", "browser_open", ["url": "https://a.example/form"], "“Web form” · https://a.example/form", 60), panel("7", "AAA", "browser_act", typed, "“Web form” · https://a.example/form", 50),
                             panel("8", "BBB", "browser_open", ["url": "https://b.example", "new_tab": true], "“” · https://b.example/", 30), panel("9", "BBB", "browser_act", typed, "“” · https://b.example/", 20)])
        let kept = ScreenAtWork.all(later)
        check("lanes: also those it opens one after the other, each beside the last", ids(kept) == "AAA BBB" && titles(kept) == "Web form, b.example" && words(kept) == "Typed on the page, Typed on the page", said(kept))
        // Chrome: its extension and the driver name a tab in their own ways.
        func chrome(_ id: Int, _ ago: Double) -> TItem { call("mcp__claude-in-chrome__computer", ["action": "screenshot", "tabId": id], out: "ok\nTab Context:\n- Executed on tabId: \(id)\n- Available tabs:\n  • tabId 5: \"Mail\" (https://mail.example/)\n  • tabId 7: \"Harbor\" (https://harbor.example/a)", ago: ago) }
        let ext = seen([chrome(5, 40), chrome(7, 30), chrome(5, 20), chrome(7, 10)])
        check("lanes: two tabs of Chrome's extension", ids(ext) == "5 7" && titles(ext) == "Mail, Harbor", said(ext))
        func driver(_ t: String, _ site: String, _ ago: Double) -> TItem { call("mcp__driver__open", ["browser": "chrome", "url": "https://\(site)/"], out: "Opened in \(t): https://\(site)/\n\nURL: https://\(site)/\nTitle: \(site)\nChrome (temp)", ago: ago) }
        func acts(_ t: String, _ ago: Double) -> TItem { call("mcp__driver__click", ["browser": "chrome", "tab": t, "ref": "e1"], ago: ago) }
        // Its Chrome has no window. It is looked for when only helpers are in it, too, and may be one that another chat began.
        func by(_ h: String, _ t: TItem) -> TItem { var t = t; t.parent = h; return t }
        let hidden = session([helper("g", "a"), helper("m", "b"), by("g", driver("c4f2a1", "a.example", 20)), by("m", driver("c09bd3", "b.example", 10))]), none = session([helper("g", "a"), opened(3, "a.example", by: "g")])
        check("lanes: the driver's Chrome is looked for when helpers are in it", ScreenAtWork.inChrome(hidden) && !ScreenAtWork.inChrome(none) && ScreenAtWork.all(hidden).map { $0.seen.spot }.joined(separator: " ") == "c4f2a1 c09bd3", said(ScreenAtWork.all(hidden)))
        let home = NSTemporaryDirectory() + "lanes-" + UUID().uuidString, fm = FileManager.default
        for f in ["kept", "none", "other"] {
            try? fm.createDirectory(atPath: home + "/" + f, withIntermediateDirectories: true)
            if f != "none" { fm.createFile(atPath: home + "/" + f + "/DevToolsActivePort", contents: Data("1".utf8)) }
        }
        func found(_ known: String) -> String { ScreenPort.folders(known, in: home).map { ($0 as NSString).lastPathComponent }.joined(separator: " ") }
        let mine = found(home + "/other"), any = found("")
        check("lanes: the chat's own Chrome first, then those of other chats", mine == "other kept" && any == "kept other", "\(mine) | \(any)")
        try? fm.removeItem(atPath: home)
        check("lanes: a driver's name for a tab is told from other names", ScreenPort.names("c22488b") && !["", "c", "123456", "w12:3", "chrome"].contains(where: ScreenPort.names), "")
        let own = seen([driver("c4f2a1", "a.example", 50), driver("c09bd3", "b.example", 40), acts("c4f2a1", 30), acts("c09bd3", 20)])
        check("lanes: and two of the driver's Chrome", ids(own) == "c4f2a1 c09bd3" && hosts(own) == "a.example, b.example", said(own))
    }

    // MARK: the chats under it

    private static func chats(_ check: (String, Bool, String) -> Void) {
        let store = AppModel.shared.sessions, top = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: three sites")
        let kids = ["Join at Northwind", "Join at Fjord"].map { store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: top, kind: .sub, title: $0) }
        defer { for s in kids + [top] { store.delete(s) } }
        for (i, k) in kids.enumerated() {
            k.startedByAgent = true
            k.items = [TItem(kind: .user, text: "go"), opened(i + 3, i == 0 ? "northwind.example" : "fjord.example")]
            (k.state, k.turnStart) = (.running, Date().addingTimeInterval(-30))
        }
        let a = ScreenAtWork.all(top)
        check("lanes: chats its agent started show their screens in it, also while it rests", a.count == 2 && kids.allSatisfy { k in a.contains { $0.chat == k.id && $0.since != nil } } && a.map(\.title).sorted().joined(separator: " ") == "Fjord Northwind", said(a))
        kids[0].startedByAgent = false
        kids[1].state = .idle
        check("lanes: not one you started yourself, nor one that is done", ScreenAtWork.all(top).isEmpty && ScreenAtWork.under(top).isEmpty, said(ScreenAtWork.all(top)))
    }

    // MARK: words

    private static func names(_ check: (String, Bool, String) -> Void) {
        func s(_ n: String...) -> String { ScreenLane.short(n).joined(separator: ", ") }
        let three = s("Sign up at Google", "Sign up at Microsoft", "Sign up at LinkedIn"), before = s("Google sign-up", "LinkedIn sign-up")
        let inside = s("Register harbor.example at Google", "Register harbor.example with Bing")
        check("lanes: names lose what all of them say", three == "Google, Microsoft, LinkedIn" && before == "Google, LinkedIn" && inside == "Google, Bing", "\(three) | \(before) | \(inside)")
        let nothing = s("Sign up", "Sign up at Google"), same = s("Look", "Look"), other = s("Read mail", "Book a table"), one = s("Sign up at Google")
        check("lanes: and stay whole where nothing would be left, or nothing is shared", nothing == "Sign up, Sign up at Google" && same == "Look, Look" && other == "Read mail, Book a table" && one == "Sign up at Google" && ScreenLane.short([]).isEmpty,
              "\(nothing) | \(same) | \(other) | \(one)")
        let twice = ScreenLane.short(["Try the page", "Try the page the page"])
        check("lanes: a name that is the shared words twice is not cut to nothing", twice.allSatisfy { !$0.isEmpty }, twice.joined(separator: " | "))
    }

    // MARK: whose tab

    private static func tabs(_ check: (String, Bool, String) -> Void) {
        let chat = UUID(), a = Helper.id(chat, "call-1")
        check("lanes: a helper's tab in the app's own browser is always the same one, and its own", a == Helper.id(chat, "call-1") && a != Helper.id(chat, "call-2") && a != Helper.id(UUID(), "call-1") && a != chat, "")
        check("lanes: and is known as its chat's", Helper.known(a) && Helper.chat(a) == chat && !Helper.known(chat) && Helper.chat(chat) == chat, "")
        let claude: JSON = ["name": "browser_open", "_meta": ["claudecode/toolUseId": "toolu_1"] as JSON]
        let codex: JSON = ["name": "browser_open", "_meta": ["callId": "call_1", "itemId": "fc_1", "threadId": "t"] as JSON]
        let other: JSON = ["name": "browser_open"]
        let named = [claude, codex, other].map { CoworkerMCP.caller($0) ?? "nobody" }.joined(separator: " ")
        check("lanes: Claude Code and Codex both say which call it is", named == "toolu_1 call_1 nobody", named)
        // Which of Safari's tabs is its page (ScreenWords.choose), as Safari would run it.
        guard let js = JSContext() else { check("lanes: the script that finds a tab runs", false, ""); return }
        js.evaluateScript(ScreenWords.choose + "\nvar pick = (urls, want, i, id, marks) => choose(urls, want, i, id, n => marks[n - 1] || [])")
        func pick(_ urls: [String], _ want: String, _ i: Int, _ id: String, _ marks: [[String]] = []) -> Int { Int(js.evaluateScript("pick")?.call(withArguments: [urls, want, i, id, marks])?.toInt32() ?? -1) }
        let A = "https://a.example/1", B = "https://b.example/", A2 = "https://www.a.example/2"
        let moved = pick([B, A, B], A, 1, "w3:1"), placed = pick([B, A], "", 2, "w3:2"), nowhere = pick([B, A], A, 0, "")
        check("lanes: a tab is found by its address wherever it stands, else by its place", moved == 2 && placed == 2 && nowhere == 2, "\(moved) \(placed) \(nowhere) \(js.exception?.toString() ?? "")")
        let marked = pick([A, A, B], A, 1, "w3:9", [["w3:1"], ["w3:9"]]), plain = pick([A, A, B], A, 2, "w3:2")
        check("lanes: of two with one address the one its driver marked, else the one in its place", marked == 2 && plain == 2, "\(marked) \(plain)")
        let went = pick([B, A2], A, 1, "w3:1"), left = pick([A2, A2], A, 7, "w3:7", [[], ["w3:8"]]), others = pick([A2, B], A, 7, "w3:7", [["w3:8"]]), none = pick([B, B], A, 1, "w3:1")
        check("lanes: one that went on by itself is the only one left on that site, never another helper's", went == 2 && left == 1 && others == 0 && none == 0, "\(went) \(left) \(others) \(none)")
    }

    // MARK: sizes

    private static func sizes(_ check: (String, Bool, String) -> Void) {
        func fits(_ w: CGFloat, _ n: Int) -> Int { Int((w + ScreenCards.gap) / (ScreenCards.small(w, n).width + ScreenCards.gap)) }
        check("lanes: three stand side by side in the width of the text, two aren't wider for it", fits(824, 3) == 3 && fits(600, 3) == 3 && ScreenCards.small(824, 2).width == ScreenCards.widest, "\(ScreenCards.small(824, 3)) \(ScreenCards.small(600, 3))")
        check("lanes: beside a panel they go on below, none too small to read", fits(370, 3) == 2 && ScreenCards.small(370, 3).width >= 140, "\(ScreenCards.small(370, 3))")
        check("lanes: five are three and two, eight are four and four", fits(824, 5) == 3 && fits(824, 8) == 4, "\(ScreenCards.small(824, 5)) \(ScreenCards.small(824, 8))")
        check("lanes: never wider than there is room", stride(from: CGFloat(200), through: 824, by: 31).allSatisfy { w in (1...8).allSatisfy { ScreenCards.small(w, $0).width <= w } }, "")
    }

    // MARK: in a window (--window-test)

    /// Real clicks: a picture becomes the large one and small again, and a click on a name opens that helper's work.
    static func clicks(_ click: (NSWindow, NSPoint) async -> Void, _ rest: (Double) async -> Void, _ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, s = m.sessions.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: three sites")
        fill(s, "screen-three")
        let lanes = ScreenAtWork.all(s), stage = ScreenStage.of(s.id), kept = (m.selection, m.dockTabs, m.dockTab, m.showDock)
        defer { (m.selection, m.dockTabs, m.dockTab, m.showDock) = kept; m.sessions.delete(s) }
        guard lanes.count == 3 else { check("lanes: three to click on", false, said(lanes)); return }
        m.selection = .session(s.id)
        let host = NSHostingView(rootView: AnyView(ScreenCards(lanes: lanes, session: s).environment(\.readingWidth, 700).padding(10).frame(width: 720, height: 860, alignment: .topLeading)))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 860), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = host; w.orderBack(nil)
        await rest(0.6)
        let small = ScreenCards.small(700, 3), second = 10 + small.width + ScreenCards.gap + small.width / 2
        await click(w, NSPoint(x: second, y: 10 + small.height / 2)); await rest(0.8)
        let large = stage.large
        // The large one stands first, over the others.
        await click(w, NSPoint(x: 300, y: 250)); await rest(0.8)
        check("lanes: a click on one of three makes it large, another one small again", large == lanes[1].id && stage.large == nil, "\(large ?? "none") \(stage.large ?? "none")")
        (m.dockTabs, m.dockTab, m.showDock) = ([], nil, false)
        await click(w, NSPoint(x: second, y: 10 + small.height + 16)); await rest(0.6)
        check("lanes: a click on its name opens its work beside the chat", m.showDock && m.dockTab == .agent(s.id, lanes[1].id), "\(m.showDock) \(String(describing: m.dockTab))")
        w.close()
    }

    /// Three helpers of one chat at once in the app's own browser (BrowserHandsTests.window), asked as Claude Code asks: each in its own tab,
    /// seen in the chat, and the panel stays as you left it.
    static func browser(_ s: AgentSession, folder: String, _ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, b = m.browsers.headless, before = (s.items, s.state, b.active, m.showDock, m.dockTab)
        defer { (s.items, s.state) = (before.0, before.1) }
        let sites = ["north", "fjord", "tern"]
        for n in sites { try? "<!doctype html><title>\(n)</title><body style='margin:0;background:#cde'><div style='height:60vh;background:#246;color:#fff'><h1>Join \(n)</h1></div><button onclick=\"document.querySelector('h1').textContent='Joined \(n)'\">Join</button>".write(toFile: folder + "/\(n).html", atomically: true, encoding: .utf8) }
        s.state = .running
        s.items += sites.map { helper($0, "Join at " + $0) }
        let began = Date()
        var at = sites.map { n in Task { await ask(s, "browser_open", ["url": folder + "/\(n).html"], by: n, 1) } }, first: [String] = []
        for t in at { first.append(await t.value) }
        print("      lanes: three pages opened at once in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        let own = sites.compactMap { b.hands.tabs[Helper.id(s.id, $0)] }
        check("lanes: three helpers open three pages at once, each in a tab of its own", zip(sites, first).allSatisfy { $1.contains("Join \($0)") } && Set(own).count == 3 && !own.contains(b.hands.tabs[s.id] ?? ""), first.map { $0.clipped(160) }.joined(separator: " | "))
        check("lanes: and the side panel stays on what you look at", b.active == before.2 && m.showDock == before.3 && m.dockTab == before.4, "\(b.address)")
        let press: JSON = ["steps": [["do": "click", "ref": 1]] as [JSON]]
        at = sites.map { n in Task { await ask(s, n == "tern" ? "browser_read" : "browser_act", n == "tern" ? [:] : press, by: n, 2) } }
        var next: [String] = []
        for t in at { next.append(await t.value) }
        check("lanes: each goes on in its own", next[0].contains("Joined north") && next[1].contains("Joined fjord") && next[2].contains("Join tern"), next.map { $0.clipped(200) }.joined(separator: " | "))
        let lanes = ScreenAtWork.all(s)
        check("lanes: the chat has a screen for each of them", sites.allSatisfy { n in lanes.contains { $0.id == n && $0.seen.place == .panel } }, said(lanes))
        func pictures(_ l: [ScreenLane]) async -> String {
            var said: [String] = []
            for l in l { let w = ScreenWatch.of(s.id, l); _ = await w.look(l.seen, pixels: 540, beside: true); said.append(w.image.map { ScreenWindow.empty($0) ? "empty" : "there" } ?? "none") }
            return said.joined(separator: " ")
        }
        let shown = await pictures(lanes.filter { sites.contains($0.id) })
        check("lanes: with a live picture of each", shown == "there there there", shown)
        // As the driver names a tab of its Chrome: that one's picture, or none.
        if let id = own.first {
            let name = "c" + id.prefix(6).lowercased()
            let there = await ScreenPort.picture(b.profileDir, page: "", tab: name), gone = await ScreenPort.picture(b.profileDir, page: "", tab: "c0000000")
            check("lanes: a tab its driver names is that one or none", there != nil && gone == nil, "\(name) \(there != nil) \(gone == nil)")
        }
        let read = await ask(s, "browser_read", [:], by: nil, 3)
        check("lanes: the chat's own page is still its own, and it is told whose the others are", !read.contains("\nJoined") && read.contains("(a helper's)"), read.clipped(300))
        s.items.append(helper("idle", "Read along"))
        let along = await ask(s, "browser_read", [:], by: "idle", 4)
        check("lanes: a helper that opened nothing reads the chat's page", along.contains("“") && !along.contains("No page for this chat"), along.clipped(200))
        for id in own { await b.closeTab(id) }

        // A turn later: two tabs of its own at once, of which the side panel can show only one. Those of the turn before aren't among them.
        s.items = [TItem(kind: .user, text: "Now these two.")]
        at = [Task { await ask(s, "browser_open", ["url": folder + "/north.html", "new_tab": true, "show": false], by: nil, 5) }, Task { await ask(s, "browser_open", ["url": folder + "/fjord.html", "new_tab": true, "show": false], by: nil, 6) }]
        for t in at { _ = await t.value }
        /// By the numbers the answers give: "Tabs: 1 “north”, 2 “fjord” (this one)".
        func number(_ said: String, _ name: String) -> Int {
            let line = said.components(separatedBy: "\n").first { $0.hasPrefix("Tabs: ") }?.dropFirst(6) ?? ""
            return line.components(separatedBy: ", ").first { $0.contains("“\(name)”") }.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        }
        let now = await ask(s, "browser_read", ["show": false], by: nil, 7)
        var pressed: [String] = []
        for (i, n) in ["north", "fjord"].enumerated() { pressed.append(await ask(s, "browser_act", ["tab": number(now, n), "show": false, "steps": [["do": "click", "ref": 1]] as [JSON]], by: nil, 8 + i)) }
        check("lanes: a step says in which tab", pressed[0].contains("Joined north") && pressed[1].contains("Joined fjord"), pressed.map { $0.clipped(240) }.joined(separator: " | "))
        let two = ScreenAtWork.all(s), both = await pictures(two)
        check("lanes: two tabs of the chat's own are two screens, each with its picture", titles(two) == "north, fjord" && both == "there there" && Set(two.map(\.seen.spot)).count == 2, "\(said(two)) \(both)")
        if let first = two.first {
            await b.closeTab(first.seen.spot)
            // Chrome says so a moment later.
            _ = await AgentsTest.until(3) { !b.tabs.contains { $0.id == first.seen.spot } }
            let left = ScreenAtWork.all(s)
            check("lanes: one you close is gone from the chat", left.count <= 1 && !left.contains { $0.seen.spot == first.seen.spot }, said(left))
        }
        for l in two.dropFirst() { await b.closeTab(l.seen.spot) }
    }

    /// One call of a tool of the browser, by the chat's own agent or a helper of it, over the files it comes and goes in.
    private static func ask(_ s: AgentSession, _ tool: String, _ a: JSON, by: String?, _ n: Int) async -> String {
        var row = AgentShots.call("\(tool)-\(by ?? "own")-\(n)", "mcp__coworker-code__" + tool, a, status: "running", ago: 0, parent: by)
        row.meta = [:]
        s.items.append(row)
        var r = SessionRequest(op: "browser", id: s.id, title: tool, prompt: JSONText.encode(a))
        r.call = row.id
        let file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
        AppModel.shared.subs.apply(r)
        let end = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: file.path), Date() < end { try? await Task.sleep(for: .milliseconds(30)) }
        let said = (try? String(contentsOf: file, encoding: .utf8)).flatMap { JSONText.decode($0) }?.s("text") ?? "no answer"
        try? FileManager.default.removeItem(at: file)
        if let i = s.items.firstIndex(where: { $0.id == row.id }) { s.items[i].status = "done"; s.items[i].toolOutput = said }
        return said
    }

    // MARK: for real (--lanes-live DIR PROFILE [MODEL])

    /// The real Claude Code is asked for three practice forms, and nobody tells it to use helpers. DIR gets pictures of the chat while they
    /// are at it. LANES_ASK=<words> asks for something else.
    static func live(_ a: [String]) async {
        let m = AppModel.shared, dir = a[0]
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        SessionNamer.hook = { _ in }
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 } }
        for _ in 0..<80 where window() == nil { try? await Task.sleep(for: .seconds(0.25)) }
        await m.accounts.refresh()
        guard let w = window(), let who = m.accounts.accounts.first(where: { $0.provider == .claude && $0.host == nil && $0.home.hasSuffix("/" + a[1]) }) else {
            SelfTest.log("no window, or no such profile; there are: " + m.accounts.accounts.map { ($0.home as NSString).lastPathComponent }.joined(separator: ", "))
            exit(2)
        }
        let s = m.sessions.create(provider: .claude, cwd: dir, accountId: who.id, title: "Three practice forms")
        s.config.model = a.count > 2 ? a[2] : "claude-sonnet-5-6"
        s.config.effort = "low"
        w.setContentSize(NSSize(width: 1240, height: 940))
        m.showDock = false
        m.selection = .session(s.id)
        let ask = ProcessInfo.processInfo.environment["LANES_ASK"] ?? "Fill in these three practice forms in the browser with made-up details for a restaurant called Harbor, and send none of them: https://www.selenium.dev/selenium/web/web-form.html, https://httpbin.org/forms/post and https://the-internet.herokuapp.com/inputs. Then tell me in one line for each what you filled in."
        let began = Date()
        func after() -> String { String(format: "%5.1f s  ", Date().timeIntervalSince(began)) }
        Task { await m.sessions.send(s, ask) }
        _ = await AgentsTest.until(30) { s.state.busy }
        var most = 0, taken = 0, last = Date.distantPast, before = ""
        while s.state.busy || s.background > 0, Date().timeIntervalSince(began) < 480 {
            let l = ScreenAtWork.all(s), ready = l.filter { ScreenWatch.of(s.id, $0).image != nil }.count
            most = max(most, l.filter { $0.ended == nil }.count)
            let line = "\(l.count) screens, \(ready) with a picture: " + said(l)
            if line != before { before = line; SelfTest.log(after() + line.clipped(600)) }
            if l.count > 1, ready == l.count, Date().timeIntervalSince(last) > 6, taken < 8 { taken += 1; last = Date(); Shots.capture(w, "\(dir)/live-\(taken).png") }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Shots.capture(w, "\(dir)/live-end.png")
        SelfTest.log(after() + "over, \(most) at once, \(taken) pictures")
        for t in s.items where t.kind == .tool || t.kind == .assistant || t.kind == .error {
            var what = t.text
            if t.kind == .tool { what = "\(t.toolName ?? "") \(t.toolInput ?? "")" }
            what = what.replacingOccurrences(of: "\n", with: " ").clipped(230)
            let at = String(format: "%6.1f", t.at.timeIntervalSince(began)), by = t.parent.map { String($0.suffix(5)) } ?? "  -  "
            SelfTest.log("\(at) \(by) \(t.kind.rawValue) \(t.status ?? "") \(what)")
        }
        m.sessions.stopAll()
        m.browsers.stopAll()
        exit(most >= 3 ? 0 : 1)
    }

    // MARK: the pictures (--look-shots DIR agents, LOOK_ONLY=screen)

    static let pictures = ["screen-three", "screen-three-large", "screen-three-narrow", "screen-five", "screen-tabs", "screen-chats"]

    private struct Site { var id: String, name: String, host: String, tint: Color, head: String, fields: [(String, String)], button: String }
    private static let guides: [Site] = [
        Site(id: "north", name: "Northwind", host: "northwind.example", tint: Color(red: 0.16, green: 0.38, blue: 0.92), head: "Add your restaurant", fields: [("Name", "Harbor"), ("Website", "harbor.example"), ("City", "Piraeus")], button: "Next"),
        Site(id: "fjord", name: "Fjord", host: "fjord.example", tint: Color(red: 0.05, green: 0.45, blue: 0.42), head: "Sign in to your page", fields: [("Email", "hello@harbor.example"), ("Password", "")], button: "Sign in"),
        Site(id: "tern", name: "Tern", host: "tern.example", tint: Color(red: 0.72, green: 0.27, blue: 0.16), head: "Where are you?", fields: [("Street", "3 Quay Street"), ("Opens at", "12:00"), ("Closes at", "23:00")], button: "Save"),
        Site(id: "lark", name: "Lark", host: "lark.example", tint: Color(red: 0.42, green: 0.25, blue: 0.68), head: "Check your details", fields: [("Name", "Harbor"), ("Kitchen", "Fish")], button: "Publish"),
        Site(id: "gull", name: "Gull", host: "gull.example", tint: Color(red: 0.2, green: 0.24, blue: 0.3), head: "Tell guests about you", fields: [("Short text", "Fish from the harbor, grilled")], button: "Send"),
    ]

    static func fill(_ s: AgentSession, _ name: String) {
        s.state = .running
        s.turnStart = Date().addingTimeInterval(-96)
        let n = name == "screen-five" ? 5 : name == "screen-tabs" ? 2 : 3, its = Array(guides.prefix(n))
        let go = TItem(kind: .user, text: n == 5 ? "Put Harbor on all five guides." : "Put Harbor on \(its.dropLast().map(\.name).joined(separator: ", ")) and \(its.last!.name).")
        if name == "screen-tabs" {
            let a = opened(3, its[0].host, ago: 60), b = opened(4, its[1].host, ago: 50)
            s.items = [go, TItem(kind: .assistant, text: "Both ask for the same details, so I fill them in side by side."), a, b, call("mcp__safari-browser__click", ["text": "Next", "tab": "w334:3"], ago: 20),
                       call("mcp__safari-browser__fill", ["ref": "e4", "value": "hello@harbor.example", "tab": "w334:4", "description": "Fill in the address"], out: nil, status: "running", ago: 2)]
        } else if name == "screen-chats" {
            let store = AppModel.shared.sessions
            s.state = .idle
            s.items = [go, TItem(kind: .assistant, text: "Three sub-sessions are at it, one for each guide. I'll tell you here when they are done.")]
            for (i, x) in its.enumerated() {
                let k = store.create(provider: .claude, cwd: s.cwd, accountId: "", parent: s, kind: .sub, title: "Put Harbor on " + x.name)
                k.startedByAgent = true
                k.engineId = "demo-\(name)-\(x.id)"
                k.items = [TItem(kind: .user, text: "go"), opened(i + 3, x.host), call("mcp__safari-browser__click", ["text": x.button], out: nil, status: "running", ago: 3)]
                (k.state, k.turnStart) = (.running, Date().addingTimeInterval(-Double(70 - i * 4)))
            }
        } else {
            s.items = [go, TItem(kind: .assistant, text: "One agent for each guide, all at once, each in a tab of its own.")]
            s.items += its.enumerated().map { i, x in helper(x.id, "Put Harbor on " + x.name, i == 3 ? "done" : i == 4 ? "failed" : "running", ago: 84 - Double(i)) }
            s.items += its.enumerated().map { i, x in opened(i + 3, x.host, ago: 60 - Double(i), by: x.id) }
            var ask = call("mcp__driver__fill_password", ["label": "Fjord", "tab": "w334:4"], out: nil, status: "running", ago: 9, by: "fjord")
            ask.meta["server"] = "1"
            s.items += [call("mcp__safari-browser__click", ["text": "Next", "tab": "w334:3", "ref": "e9"], out: nil, status: "running", ago: 2, by: "north"), ask,
                        call("mcp__safari-browser__fill", ["ref": "e4", "value": "3 Quay Street", "tab": "w334:5", "description": "Fill in the street"], ago: 4, by: "tern")]
            s.asksLater = [ask.id]
        }
        for l in ScreenAtWork.all(s) {
            guard let x = its.first(where: { l.seen.url.contains($0.host) }) else { continue }
            let large = name.hasSuffix("large") && x.id == "tern"
            if large { ScreenStage.of(s.id).large = l.id }
            ScreenWatch.of(s.id, l).pretend(page(x), open: large, drawn: x.id == "tern", press: x.id == "north" ? CGPoint(x: 372, y: 676) : nil)
        }
    }

    /// A made-up page with a form.
    private static func page(_ x: Site) -> CGImage? {
        let size = CGSize(width: 1440, height: 900)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 900, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        let view = VStack(spacing: 0) {
            HStack { Text(x.name).font(.system(size: 30, weight: .bold)).foregroundColor(.white); Spacer(); Text("Help").font(.system(size: 20)).foregroundColor(.white.opacity(0.85)) }.padding(.horizontal, 56).frame(height: 92).background(x.tint)
            VStack(alignment: .leading, spacing: 30) {
                Text(x.head).font(.system(size: 50, weight: .bold))
                ForEach(Array(x.fields.enumerated()), id: \.offset) { _, f in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(f.0).font(.system(size: 22)).foregroundColor(.gray)
                        HStack { Text(f.1.isEmpty ? " " : f.1).font(.system(size: 26)); Spacer() }.padding(.horizontal, 20).frame(height: 66)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.gray.opacity(0.4), lineWidth: 2))
                    }
                }
                Text(x.button).font(.system(size: 26, weight: .semibold)).foregroundColor(.white).padding(.horizontal, 44).frame(height: 68).background(RoundedRectangle(cornerRadius: 14).fill(x.tint))
                Spacer()
            }
            .frame(width: 860, alignment: .leading).padding(.top, 54)
        }
        .foregroundColor(.black).frame(width: size.width, height: size.height, alignment: .top).background(Color(white: 0.965)).environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }
}
