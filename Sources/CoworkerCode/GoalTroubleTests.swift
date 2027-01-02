import Foundation

/// Checks of what goes wrong around a chat that keeps going (Goals.swift; run with --units): agents that die, wait for
/// ever or reword their goal, the Mac asleep, the app reopened, a chat put away. An agent of paper answers (GoalTests);
/// no CLI starts, except this app's own MCP server.
@MainActor
enum GoalTroubleTests {
    typealias Check = (String, Bool, String) -> Void
    typealias Paper = GoalTests.Paper
    private static var store: SessionStore { AppModel.shared.sessions }
    private static let account = Account(id: "claude:" + NSTemporaryDirectory() + "cc-goal-trouble", provider: .claude, home: NSTemporaryDirectory() + "cc-goal-trouble",
                                         host: nil, name: "g", email: "g@test.example")
    private static var made: [AgentSession] = []

    static func unitChecks(_ report: @escaping (String, Bool, String) -> Void) {
        let accounts = AppModel.shared.accounts, saved = accounts.setForTests([account])
        Goals.pause = 0
        for part in [tags, deaths, waits, openQuestion, wakes, stuck, launch, quits, servers, away, yours, putAway, queue, queueErrors, unread, antigravity, bridge, toMain, beside, between, programs, judge, anything] as [(Check) -> Void] {
            part(report)
            for s in made { store.delete(s) }
            made = []
        }
        accounts.restoreForTests(saved)
        Goals.pause = 1
        server(report)
    }

    // MARK: pieces

    private static func chat(_ goal: Goal? = nil, title: String? = "Goal chat") -> (AgentSession, Paper) {
        let s = store.create(provider: .claude, cwd: "/tmp", accountId: account.id, title: title), e = Paper()
        s.engine = e
        s.engineId = "x"
        s.titleBy = "user"
        s.goal = goal
        s.briefed = goal != nil
        made.append(s)
        return (s, e)
    }
    private static func settle(_ seconds: Double = 0.06) { ChatFilesTests.settle(seconds) }
    private static func until(_ seconds: Double = 5, _ f: () -> Bool) { let end = Date().addingTimeInterval(seconds); while !f(), Date() < end { settle(0.01) } }
    private static func ask(_ s: AgentSession, _ t: String) { ChatFilesTests.wait { await store.send(s, t) } }
    private static func status(_ state: String, _ word: String = "x", minutes: Int? = nil) -> String {
        "<goal-status state=\"\(state)\"" + (minutes.map { " minutes=\"\($0)\"" } ?? "") + ">\(word)</goal-status>"
    }
    /// The turn that runs now: `calls` tools, the reply, the end.
    private static func turn(_ s: AgentSession, _ reply: String, calls: Int = 1) {
        if !s.state.busy { s.turnStart = Date(); s.state = .running }
        for _ in 0..<calls { var t = TItem(kind: .tool); t.toolName = "Bash"; t.status = "done"; s.append(t) }
        let it = TItem(kind: .assistant, text: reply)
        s.append(it)
        Goals.hear(s, it.id)
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s)
        settle()
    }
    private static func minutes(_ d: Date?) -> Double { (d?.timeIntervalSinceNow ?? -60) / 60 }
    private static func needs(_ s: AgentSession) -> [NeedsYouItem.Kind] { NeedsYouScan.entries(s, isJob: false, hidden: s.archivedAt != nil).map(\.kind) }

    // MARK: the tags

    private static func tags(_ check: Check) {
        func same(_ name: String, _ text: String, live: Bool = false) {
            let r = Goals.read(text, live: live)
            check("goal tags: " + name, r.text == text && r.goal == nil && r.said == nil, "\(r)")
        }
        same("a pom's own <goal> stays in its code block", "Add this:\n```xml\n<execution>\n<goal>shade</goal>\n</execution>\n```\nThen build.")
        same("and in an indented one", "Add this:\n\n    <goals>\n        <goal>shade</goal>\n    </goals>\n\nThen build.")
        same("and while it is being written", "Add this:\n```xml\n<goal>shade</goal>\n<goal", live: true)
        same("somebody's own <Goal/> and <goal-card/> are left alone", "<Goal title=\"Run 5 km\" />\n<goal-card name=\"a\"/>\ndraw it.")
        same("a sentence that names them stays whole", "The <goal> tag and its </goal> are cut out.\n\nThe last line is `<goal-status state=\"met\">how</goal-status>`.")
        same("so does one that ends with it", "It begins with `<goal>` and ends with <goal-status")
        let prose = Goals.read("The note asks for `<goal>` first and `<goal-status>` last. I changed three files.\n\n" + status("met", "ran the tests"))
        check("goal tags: a reply about them keeps its words, and its real status is read", prose.text == "The note asks for `<goal>` first and `<goal-status>` last. I changed three files."
              && prose.said == Goals.Said(state: "met", word: "ran the tests"), "\(prose)")
        let shown = Goals.read("```\n" + status("met", "how") + "\n```\nThat is how it looks.\n" + status("working", "half"))
        check("goal tags: an example of a status isn't the status", shown.said?.word == "half" && shown.text.contains("how</goal-status>\n```"), "\(shown)")
        let steps = Goals.read("Done. " + status("met", "ran it") + "\n<suggest>Add tests</suggest>\n<artifact path=\"/a.svg\"/>")
        check("goal tags: at the end of a sentence, with next steps after it", steps.said?.state == "met" && steps.text == "Done.\n<suggest>Add tests</suggest>\n<artifact path=\"/a.svg\"/>", "\(steps)")
        let list = Goals.read("Stuck.\n<goal-status state=\"blocked\">I need:\n\n- the `HOST` key\n</goal-status>")
        check("goal tags: a status over several lines, with code in it", list.said == Goals.Said(state: "blocked", word: "I need:  - the `HOST` key") && list.text == "Stuck.", "\(list)")
        let open = Goals.read("All parse.\n<goal-status state=\"working\">2 of 40 left")
        check("goal tags: a status the agent forgot to close is read", open.said?.word == "2 of 40 left" && open.text == "All parse.", "\(open)")
        check("goal tags: a goal over two lines isn't seen while it is written", Goals.hide("Hi.\n<goal>Every file\nparses with", live: true) == "Hi.", "")
        let t = Date()
        for s in ["<goal>" + String(repeating: "\n", count: 4000), "<goal>a" + String(repeating: " ", count: 20000), "<goal-status state=\"met\">a" + String(repeating: " ", count: 20000)] { _ = Goals.read(s) }
        check("goal tags: a long blank after one doesn't hold up the window", Date().timeIntervalSince(t) < 2, String(format: "%.2f s", Date().timeIntervalSince(t)))
        // In a chat: what is saved, and what the app works toward.
        let (s, e) = chat()
        ask(s, "How do I build a fat jar?")
        let pom = "Add the plugin:\n```xml\n<goal>shade</goal>\n```\nThen `mvn package`."
        turn(s, pom, calls: 0)
        check("goal: a reply with a pom in it sets no goal, and is saved as it was", s.goal == nil && e.sent.count == 1 && s.items.contains { $0.text == pom }, "\(String(describing: s.goal)) \(e.sent.count)")
        check("goal: and it is shown whole", NextSteps.split(pom).text == pom && AnswerFooter.plainReply(pom) == pom, "")
    }

    // MARK: agents that die

    private static func deaths(_ check: Check) {
        // Its folder is gone (a worktree that was removed): the CLI can't start, and won't in 20 seconds either.
        var (s, e) = chat()
        ask(s, "Fix it")
        s.cwd = "/tmp/cc-gone-" + UUID().uuidString
        e.alive = false
        turn(s, "<goal>It is fixed</goal>\n" + status("working", "half"))
        func errors() -> Int { s.items.filter { $0.kind == .error }.count }
        until { s.goal?.failures == 1 }
        check("goal: a CLI that can't start is a failed turn, tried again after a minute", s.goal?.failures == 1 && abs(minutes(s.goal?.nextAt) - 1) < 0.1 && errors() == 1 && s.state.isFailed,
              "\(String(describing: s.goal)) \(s.state)")
        check("a chat whose folder is gone says so, not that a file doesn't exist", s.items.last { $0.kind == .error }?.text == "This chat's folder is gone: \(Paths.tilde(s.cwd)). Put it back to go on here.", s.items.last { $0.kind == .error }?.text ?? "-")
        for sec in [20.0, 40, 55] { Goals.tick(now: Date().addingTimeInterval(sec)); settle() }
        check("goal: and not before", errors() == 1 && s.goal?.turns == 1, "\(errors())")
        var waits: [Int] = []
        for n in 2...4 {
            Goals.tick(now: (s.goal?.nextAt ?? Date()).addingTimeInterval(1))
            until { s.goal?.failures == n }
            waits.append(Int(minutes(s.goal?.nextAt).rounded()))
        }
        check("goal: then after five and fifteen, and the fourth ends it", errors() == 4 && Array(waits.prefix(2)) == [5, 15] && s.goal?.state == .paused && s.goal?.word.hasPrefix("Stopped after 4 failed turns: ") == true, "\(errors()) \(waits) \(s.goal?.word ?? "")")
        for h in 1...20 { Goals.tick(now: Date().addingTimeInterval(Double(h) * 3600)); settle(0.01) }
        check("goal: nobody starts it again, and it is among what needs you", errors() == 4 && needs(s) == [.goal], "\(errors()) \(needs(s))")

        // The process ends in the middle of a turn: with an error, or (killed) without a word. Noticed twice, it counts once.
        for (code, name) in [(Int32(9), "crashes"), (15, "is killed"), (0, "just leaves")] {
            let c = AgentSession(provider: .claude, title: "c", accountId: "", cwd: "/tmp"), ce = ClaudeEngine(session: c)
            c.engine = ce
            ce.attachForTests { _ in }
            c.goal = Goal(text: "It is live", turns: 3)
            c.upNext = [QueuedMessage(text: "and the docs")]
            c.turnStart = Date()
            c.resuming = true
            c.state = .running
            ce.replay(exit: code)
            store.turnDied(c)
            settle()
            check("goal: a CLI that \(name) in the middle of a turn: one failure, the next try in a minute", c.goal?.failures == 1 && c.goal?.turns == 3 && abs(minutes(c.goal?.nextAt) - 1) < 0.1 && !c.state.busy,
                  "\(String(describing: c.goal)) \(c.state)")
            check("goal: and a chat continued after a relaunch isn't held by it", !c.resuming && !c.wasInterrupted && c.upNextPaused && SessionStore.free(c), "")
        }
        let c = AgentSession(provider: .codex, title: "c", accountId: "", cwd: "/tmp"), ce = CodexEngine(session: c)
        c.engine = ce
        ce.attachForTests(CodexRPC.forTests { _ in }, thread: "main")
        c.goal = Goal(text: "It is live")
        c.turnStart = Date()
        c.state = .running
        ce.replay(exit: 1)
        check("goal: the same for Codex", c.goal?.failures == 1 && c.goal?.nextAt != nil && c.state.isFailed, "\(String(describing: c.goal))")

        // A failure that never reached the end of the turn, wherever it came from.
        (s, e) = chat(Goal(text: "It is live"))
        s.state = .running
        s.state = .failed("somewhere")
        s.updated = Date().addingTimeInterval(-60)
        Goals.tick(); settle()
        check("goal: a failure nobody told of is found, and counts", e.sent.isEmpty && s.goal?.failures == 1 && s.goal?.nextAt != nil, "\(e.sent.count) \(String(describing: s.goal))")

        // Nobody is signed in: no turn begins at all.
        (s, e) = chat(Goal(text: "It is live"))
        s.accountId = "gone"
        s.updated = Date().addingTimeInterval(-60)
        AppModel.shared.accounts.setForTests([])
        Goals.tick()
        until { errors() == 1 }
        let first = s.goal
        for sec in [16.0, 32, 48] { Goals.tick(now: Date().addingTimeInterval(sec)); settle() }
        AppModel.shared.accounts.setForTests([account])
        check("goal: no account to run on counts as a failed turn too", errors() == 1 && first?.failures == 1 && abs(minutes(first?.nextAt) - 1) < 0.1, "\(errors()) \(String(describing: first))")

        // Sixty turns: it stops wherever it was, and says so; you moving it on starts the count again.
        (s, e) = chat(Goal(text: "It is live", state: .checking, turns: Goals.maxTurns))
        s.updated = Date().addingTimeInterval(-60)
        Goals.tick(); settle()
        check("goal: sixty turns are the end, for a check too", e.sent.isEmpty && s.goal?.state == .paused && needs(s) == [.goal], "\(e.sent.count) \(String(describing: s.goal?.state))")
        ask(s, "Go on, it is nearly there")
        turn(s, "Yes.\n" + status("working"))
        check("goal: your message gives it sixty more", e.sent.count == 2 && s.goal?.state == .working && s.goal?.turns == 1, "\(e.sent.count) \(String(describing: s.goal))")
    }

    // MARK: waiting, and other words

    private static func waits(_ check: Check) {
        var (s, e) = chat()
        ask(s, "Merge it once it is reviewed")
        var waits: [Int] = []
        turn(s, "<goal>It is merged</goal>\n" + status("waiting", "the review of the PR", minutes: 10))
        while s.goal?.state == .waiting, waits.count < 200 {
            waits.append(Int(minutes(s.goal?.nextAt).rounded()))
            let n = e.sent.count
            Goals.tick(now: (s.goal?.nextAt ?? Date()).addingTimeInterval(1))
            until(1) { e.sent.count > n }
            turn(s, "Not yet.\n" + status("waiting", "the review of the PR", minutes: 10))
        }
        check("goal: a wait is as long as the agent says at first, then longer, two hours at most", Array(waits.prefix(4)) == [10, 10, 10, 10] && zip(waits, waits.dropFirst()).allSatisfy { $0 <= $1 } && waits.last == 120, "\(waits)")
        check("goal: a day of nothing else ends it, and you hear of it", waits.count < 30 && waits.reduce(0, +) >= 1440 && s.goal?.state == .paused && s.goal?.word == "It has waited a day for this: the review of the PR" && needs(s) == [.goal],
              "\(waits.count) \(waits.reduce(0, +)) \(s.goal?.word ?? "")")
        // Looking is not working: a long build doesn't use up the sixty turns.
        check("goal: looking at what it waits for isn't one of its sixty turns", s.goal?.turns == 0, "\(s.goal?.turns ?? -1)")
        ask(s, "It is approved")
        check("goal: your answer starts a wait from nothing", s.goal?.state == .working && s.goal?.waited == nil, "")
        turn(s, "Deploying.\n" + status("waiting", "the deploy", minutes: 180))
        check("goal: a longer wait the agent asks for is kept", abs(minutes(s.goal?.nextAt) - 180) < 1, "\(minutes(s.goal?.nextAt))")

        // The same goal in other words every time.
        (s, e) = chat()
        ask(s, "Speed it up")
        turn(s, "<goal>It is fast</goal>\n" + status("working"))
        var n = 0
        while s.goal?.state != .reached, n < 20 { n += 1; turn(s, "<goal>It is fast, version \(n)</goal>\n" + status("met", "measured")) }
        check("goal: a goal reworded with every claim is still checked once", n == 2 && s.goal?.state == .reached && s.goal?.text == "It is fast, version 2", "\(n) \(String(describing: s.goal?.state))")
    }

    /// Woken before a wait is over (its own background work, an update), and a check that has to wait.
    private static func wakes(_ check: Check) {
        var (s, e) = chat()
        ask(s, "Train it")
        turn(s, "<goal>It is trained</goal>\n" + status("waiting", "the training", minutes: 90))
        s.goal?.nextAt = Date().addingTimeInterval(85 * 60)
        turn(s, "Not yet.\n" + status("waiting", "the training", minutes: 20))
        check("goal: woken after 5 of 90 minutes, it has waited 5, and the next wait is as long as it asks", s.goal?.waited == 25 && abs(minutes(s.goal?.nextAt) - 20) < 1, "\(String(describing: s.goal))")
        for _ in 0..<8 { turn(s, "Not yet.\n" + status("waiting", "the training", minutes: 60)) }
        check("goal: eight wakes in a moment aren't eight hours of waiting", s.goal?.state == .waiting && s.goal?.waited == 65 && abs(minutes(s.goal?.nextAt) - 60) < 1 && e.sent.count == 1, "\(String(describing: s.goal)) \(e.sent.count)")
        s.goal?.waited = 1500
        s.goal?.nextAt = nil
        turn(s, "The first model is done.\n" + status("waiting", "the second one", minutes: 10), calls: 20)
        // A count from before build 74, of planned minutes.
        var old = s.record
        old.goal?.began = Date().addingTimeInterval(-900 * 60); old.updated = Date(); old.goal?.nextAt = nil; old.goal?.waited = 1554
        let clamped = AgentSession(record: old).goal?.waited ?? -1
        check("goal: an old count can't be longer than the goal is old", abs(clamped - 900) <= 1, "\(clamped)")
        check("goal: after a turn of real work a wait starts from nothing", s.goal?.state == .waiting && s.goal?.waited == 10, "\(String(describing: s.goal))")
        // With real work at every look the day never came, and none of them counted.
        s.goal?.turns = Goals.maxTurns - 1
        s.goal?.nextAt = nil
        turn(s, "The second one is done.\n" + status("waiting", "the third one", minutes: 10), calls: 12)
        check("goal: but a look with real work in it is one of its sixty turns", s.goal?.state == .paused && s.goal?.word == "\(Goals.maxTurns) turns so far" && e.sent.count == 1, "\(String(describing: s.goal)) \(e.sent.count)")
        s.goal = nil

        func checks() -> Int { s.items.filter { $0.meta["goal"] == "check" }.count }
        (s, e) = chat()
        ask(s, "Build it")
        turn(s, "<goal>It is built</goal>\n" + status("met", "built it"), calls: 12)
        let first = s.goal?.state
        turn(s, "The tests run.\n" + status("waiting", "the tests", minutes: 5))
        Goals.tick(now: Date().addingTimeInterval(6 * 60))
        until { e.sent.count == 3 }
        turn(s, "It all holds.\n" + status("met", "all pass"))
        check("goal: a check that has to wait for something is still the one check", first == .checking && s.goal?.state == .reached && e.sent.count == 3 && checks() == 1, "\(e.sent.count) \(checks()) \(String(describing: s.goal?.state))")

        // The app stood still for a moment, and two next turns came at once.
        (s, e) = chat(Goal(text: "It is live", state: .checking))
        let went = [Goals.goOn(s), Goals.goOn(s)]
        until { e.sent.count == 1 && s.goalStarting == nil }
        settle()
        check("goal: its next turn starts once, however often it is asked for", went == [true, false] && e.sent.count == 1 && checks() == 1 && s.goal?.turns == 1 && s.goalStarting == nil, "\(went) \(e.sent.count) \(checks())")
    }

    /// It stands still, and its agent speaks again without a message of yours.
    private static func stuck(_ check: Check) {
        let model = AppModel.shared
        var told: [String] = []
        model.postHook = { if $0.hasSuffix("needs you") || $0.hasSuffix("stopped") { told.append($0) } }
        defer { model.postHook = nil }
        var (s, e) = chat()
        ask(s, "Ship it")
        turn(s, "<goal>It is live</goal>\n" + status("blocked", "the key"))
        let was = needs(s)
        turn(s, "The key is in, and it is live.\n" + status("met", "opened it"), calls: 12)
        check("goal: stuck, and done after all: that counts, is checked as ever, and it needs you no more", was == [.goal] && s.goal?.state == .checking && e.sent.count == 2 && needs(s).isEmpty, "\(was) \(String(describing: s.goal)) \(e.sent.count)")

        (s, e) = chat(Goal(text: "It is live", state: .blocked, word: "the key"))
        told = []
        turn(s, "Still.\n" + status("blocked", "the key"))
        let again = told.count
        turn(s, "And now.\n" + status("blocked", "a password"))
        check("goal: stuck on the same thing you aren't told twice, on another you are", again == 0 && told == ["Goal chat needs you"] && s.goal?.word == "a password", "\(again) \(told)")
        turn(s, "The build ended.", calls: 2)
        check("goal: a turn that says nothing of the goal leaves it stuck", s.goal?.state == .blocked && s.goal?.word == "a password" && e.sent.isEmpty, "\(String(describing: s.goal))")

        (s, e) = chat(Goal(text: "It is live", state: .paused, word: "The agent stopped saying where it is"))
        turn(s, "Half.\n" + status("working", "half"))
        check("goal: one that paused by itself goes on too", s.goal?.state == .working && e.sent.count == 1, "\(String(describing: s.goal)) \(e.sent.count)")

        // Reached, and its own work wakes it: it stays reached, whatever it says once more, until it is stuck after all.
        (s, e) = chat(Goal(text: "It is live", state: .reached, ended: Date().addingTimeInterval(-60)))
        told = []
        turn(s, "The last check ended.\n\n**Needs you:** Install the update.\n" + status("met", "it holds"))
        check("goal: a reached one stays so when its own work wakes it", s.goal?.state == .reached && Goals.reached(s) && PlainQuestion.of(s) == nil && needs(s).isEmpty && e.sent.isEmpty, "\(String(describing: s.goal)) \(needs(s))")
        turn(s, "Still at it.\n" + status("working", "tidying"))
        check("goal: nor does it start again by itself", s.goal?.state == .reached && e.sent.isEmpty, "\(String(describing: s.goal)) \(e.sent.count)")
        turn(s, "The build it left running failed.\n" + status("blocked", "the key"))
        check("goal: one that is stuck after all needs you", s.goal?.state == .blocked && s.goal?.word == "the key" && s.goal?.ended == nil && needs(s) == [.goal] && told == ["Goal chat needs you"], "\(String(describing: s.goal)) \(needs(s)) \(told)")

        // What you did stays: Pause on a chat at rest, which has no words, Stop in that turn, the archive.
        (s, e) = chat(Goal(text: "It is live"))
        Goals.pause(s)
        turn(s, "Half.\n" + status("working", "half"))
        check("goal: paused by you it stays paused, whatever wakes its agent", s.goal?.state == .paused && e.sent.isEmpty, "\(String(describing: s.goal)) \(e.sent.count)")
        (s, e) = chat()
        ask(s, "Ship it")
        turn(s, "<goal>It is live</goal>\n" + status("blocked", "the key"))
        (s.turnStart, s.state) = (Date(), .running)
        store.stop(s)
        turn(s, "Half.\n" + status("working", "half"))
        check("goal: a turn you stopped doesn't move it on", s.goal?.state == .blocked && e.sent.count == 1, "\(String(describing: s.goal)) \(e.sent.count)")
        (s, e) = chat(Goal(text: "It is live", state: .blocked, word: "the charger"))
        s.archivedAt = Date()
        turn(s, "Half.\n" + status("working", "half"))
        check("goal: nor does one in a chat you put away", s.goal?.state == .blocked && e.sent.isEmpty, "\(String(describing: s.goal)) \(e.sent.count)")
    }

    // MARK: a launch, a second copy

    private static func launch(_ check: Check) {
        // This run is a developer's: it has the chats of whoever's data it was given.
        let (s, e) = chat(Goal(text: "It is live", state: .waiting, nextAt: Date().addingTimeInterval(-5))), (h, he) = chat()
        h.held = HeldMessage(text: "Later", until: Date().addingTimeInterval(-5))
        store.tenSeconds(); settle()
        check("launch: a developer run or a second copy never continues a goal or sends a held message", !Lifecycle.isPrimary && e.sent.isEmpty && s.goal?.turns == 0 && he.sent.isEmpty && h.held != nil, "\(e.sent.count) \(he.sent.count)")
        store.tenSeconds(primary: true)
        until { !he.sent.isEmpty && !e.sent.isEmpty }
        check("launch: the app people use does", e.sent.count == 1 && he.sent.first?.hasPrefix("Later") == true && h.held == nil, "\(e.sent.count) \(he.sent.count)")

        // Several are due at once.
        let due = (0..<3).map { _ in chat(Goal(text: "It is live", state: .waiting, nextAt: Date().addingTimeInterval(-5))) }
        var going: [Int] = []
        for _ in 0..<3 { Goals.tick(); settle(); going.append(due.filter { $0.1.sent.count == 1 }.count) }
        check("launch: goals that are due go on one after the other", going == [1, 2, 3], "\(going)")

        // Cut off by a quit.
        func cut(_ hours: Double, _ g: Goal? = Goal(text: "It is live", turns: 2), interrupted: Bool = true) -> (AgentSession, Paper) {
            let (c, p) = chat(g)
            c.wasInterrupted = interrupted
            c.updated = Date().addingTimeInterval(-hours * 3600)
            return (c, p)
        }
        let off = cut(1), offPlain = cut(1, nil), old = cut(50), away = cut(50, Goal(text: "x", state: .waiting, nextAt: Date().addingTimeInterval(-40 * 3600)), interrupted: false)
        let soon = cut(50, Goal(text: "x", state: .waiting, word: "The usage limit resets", nextAt: Date().addingTimeInterval(-3600)), interrupted: false)
        off.0.upNext = [QueuedMessage(text: "then the docs")]
        var list = store.cutOff(resume: false)
        check("launch: with continuing turned off, a chat that was cut off says so and its goal waits too", list.isEmpty && off.0.items.last?.text.contains("Send a message to continue") == true && off.0.goal?.state == .paused
              && offPlain.0.items.last?.text.contains("Send a message to continue") == true && needs(off.0).contains(.goal), "\(list.count) \(String(describing: off.0.goal))")
        check("launch: so does one left for days, whatever the setting", old.0.goal?.state == .paused && away.0.goal?.state == .paused && needs(old.0) == [.goal], "\(String(describing: old.0.goal?.state)) \(String(describing: away.0.goal?.state))")
        check("launch: one that waited for a time an hour ago goes on", soon.0.goal?.state == .waiting, "")
        for m in 1...30 { Goals.tick(now: Date().addingTimeInterval(Double(m) * 60)); settle(0.01) }
        check("launch: none of the ones on hold starts by itself", [off, old, away].allSatisfy { $0.1.sent.isEmpty } && soon.1.sent.count == 1, "\([off, old, away, soon].map { $0.1.sent.count })")
        off.0.wasInterrupted = false
        Goals.resume(off.0); settle()
        check("launch: Resume starts it, a queued message or not", off.1.sent.count == 1, "\(off.1.sent.count)")
        offPlain.0.wasInterrupted = false
        let on = cut(1), put = cut(1)
        put.0.archivedAt = Date()
        list = store.cutOff(resume: true)
        check("launch: with it turned on, the chat goes on, its goal as it was; an archived one stays put away", list.map(\.id) == [on.0.id] && on.0.goal?.state == .working && put.0.goal?.state == .paused, "\(list.count)")
    }

    // MARK: a page's server left running

    /// An agent whose program is a shell that runs a command in the background, in a group of its own as Claude Code does.
    private final class Host: Engine {
        let shell = Process()
        var isAlive: Bool { true }
        var pid: Int32? { shell.isRunning ? shell.processIdentifier : nil }
        init(_ command: String) {
            (shell.executableURL, shell.arguments) = (URL(fileURLWithPath: "/bin/bash"), ["-c", "set -m; \(command) & wait"])
            shell.standardInput = FileHandle.nullDevice; shell.standardOutput = FileHandle.nullDevice; shell.standardError = FileHandle.nullDevice
            try? shell.run()
        }
        func start(resume: String?, fork: Bool) async throws {}
        func send(_ text: String, images: [String]) {}
        func interrupt() {}
        func respond(permission itemId: String, allow: Bool, always: Bool) {}
        func answer(_ itemId: String, _ answers: [String: [String]]?) {}
        func setMode(_ mode: String) {}
        func stop() { if let pid { ProcStats.signalTree(pid, SIGTERM) } }
    }

    private static func servers(_ check: Check) {
        // What a command says about itself.
        let plain = ["cd /work/shop && lsof -nP -iTCP:4210 -sTCP:LISTEN || exec node web/serve.mjs 4210",
                     "curl -s -m 3 -o /dev/null http://localhost:4226/ && { echo \"already running\"; exit 0; }; cd ~/shop && exec env/bin/python live/serve.py",
                     "cd /work/shop && if lsof -tiTCP:6001 -sTCP:LISTEN >/dev/null; then echo \"already up\"; else exec pnpm dev; fi",
                     "(lsof -tiTCP:6001 -sTCP:LISTEN >/dev/null && echo \"already up\") || exec pnpm dev",
                     "cd /work/shop && sleep 5 && pnpm dev:site 5581 2>&1 | cut -c1-300",
                     "cd /work/shop && DB=postgres://me:x@127.0.0.1:55432/shop node scripts/dev.mjs > /tmp/dev.log 2>&1",
                     "exec npx vite preview shop --config shop/vite.config.ts --port 5298 --strictPort", "python3 -m http.server 8123 --bind 127.0.0.1"]
        let bad = plain.filter { ServerCommand.program($0) == nil || !ServerCommand.surelyServes($0) }
        check("servers: a command that only starts a page's server is known by its words", bad.isEmpty, "\(bad)")
        check("servers: and so is its port, never the one of a database", plain.map(ServerCommand.port) == [4210, nil, 6001, 6001, 5581, nil, 5298, 8123], "\(plain.map(ServerCommand.port))")
        let work = ["cd /work/shop && ./publish.sh after 12", "until [ -f done ]; do sleep 5; done; tail -5 log", "npx vitest run --port 5100", "node test.mjs http://localhost:5100", "npx vite build --watch",
                    "tail -f server.log", "node shots.mjs dev", "sleep 600", "swift build"]
        check("servers: a watch, a test or a build is none", work.allSatisfy { !ServerCommand.surelyServes($0) && !ServerCommand.serves($0, ports: []) } && !ServerCommand.serves("node test.mjs http://localhost:5100", ports: [5100]),
              "\(work.filter(ServerCommand.surelyServes))")
        let more = ["rm -rf dist && node serve.mjs", "kill 12; sleep 1; pnpm dev", "kill $(lsof -ti:5173); pnpm dev", "node build.mjs && node serve.mjs", "pnpm dev > src/index.html", "pnpm dev & sleep 2", "sudo caddy run"]
        check("servers: one that does more is never typed again without an agent", more.allSatisfy { ServerCommand.program($0) == nil } && ServerCommand.serves("node build.mjs && node serve.mjs", ports: [5100]), "\(more.filter { ServerCommand.program($0) != nil })")
        check("servers: it is typed where it was", ServerCommand.folder("cd /a && pnpm dev", chat: "/c", was: "/a") == "/c" && ServerCommand.folder("pnpm dev", chat: "/c", was: "/a") == "/a" && ServerCommand.folder("cd web && pnpm dev", chat: "/c", was: "/c/web") == nil, "")

        // Typed in a folder an earlier command had gone to, which nobody saw.
        let root = NSTemporaryDirectory() + "kept-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root + "/player", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root + "/player/serve.mjs", contents: nil)
        defer { try? FileManager.default.removeItem(atPath: root) }
        func typed(_ c: String, _ id: String) -> TItem { var t = TItem(kind: .tool); t.id = id; t.toolName = "Bash"; t.toolInput = JSONText.encode(["command": c]); return t }
        let plays = KeptServer(id: "p", name: "p", command: "sleep 1 && LOUD=1 node serve.mjs", folder: root)
        let went = [typed("cd /tmp && ls", "1"), typed("cd \(root)/player && ls; git status", "2"), typed("ls", "3"), typed("cd /tmp; cd \"/usr\" && ls", "4"), typed(plays.command, "p"), typed("cd / && ls", "5")]
        check("servers: one typed in a folder gone to before is found by the file it starts", ServerCommand.misses(plays.command, in: root) && KeptServers.place(plays, went) == root + "/player" && KeptServers.place(plays, [went[0], went[4]]) == "",
              "\(ServerCommand.file(plays.command) ?? "-") \(KeptServers.place(plays, went)) \(went.map { ServerCommand.went(JSONText.decode($0.toolInput ?? "")?.s("command") ?? "") ?? "-" })")
        check("servers: one that goes to a folder itself, or names no file, is typed as it is", !ServerCommand.misses("cd web && node serve.mjs", in: root) && !ServerCommand.misses("python3 -m http.server 8123", in: root) && ServerCommand.misses("pnpm dev", in: root), "")

        // Several at once, and one that isn't a server among them.
        func call(_ id: String, _ c: String, _ at: Double) -> KeptServers.Call { KeptServers.Call(id: id, name: id, command: c, at: Date(timeIntervalSince1970: at)) }
        let two = [call("a", "pnpm dev", 10), call("b", "node serve.mjs 4100", 20)]
        let own = KeptServers.matched(two, [KeptServers.Group(ports: [4100], began: 11), KeptServers.Group(ports: [5173, 60_001], began: 21)], chat: "/c")
        check("servers: each command gets its own port", own?.map(\.port) == [5173, 4100], "\(String(describing: own))")
        check("servers: with a build beside them the chat goes on as before", KeptServers.matched(two + [call("c", "swift build", 30)], [KeptServers.Group(ports: [4100], began: 11), KeptServers.Group(ports: [5173], began: 21), KeptServers.Group(ports: [], began: 31)], chat: "/c") == nil
              && KeptServers.matched(two, [KeptServers.Group(ports: [4100], began: 11)], chat: "/c") == nil && KeptServers.matched([two[0]], [KeptServers.Group(ports: [60_001], began: 11)], chat: "/c") == nil, "")

        // A real one: up in a chat that is done, a quit, a launch.
        guard let port = (45_000...45_900).shuffled().first(where: { !PageShots.answers($0) }) else { check("servers: a free port", false, ""); return }
        let command = "cd /tmp && exec nc -lk 127.0.0.1 \(port)"
        func row(_ c: String) -> TItem {
            var t = TItem(kind: .tool); t.toolName = "Bash"; t.status = "running"; t.meta["background"] = "1"
            t.toolInput = JSONText.encode(["command": c, "description": "Start the preview"])
            return t
        }
        func goesOn() { ChatFilesTests.wait { await store.resumeInterrupted(primary: true, pause: 0) }; settle() }
        var (s, e) = chat()
        s.persistent = false
        ask(s, "Show me the page"); turn(s, "It is on.")
        s.append(row(command)); s.background = 1
        let host = Host(command)
        s.engine = host
        until { PageShots.answers(port) }
        KeptServers.shared.note([s])
        let r = s.record
        check("servers: before a quit the app sees what a done chat keeps on", s.leftServers?.first?.port == port && r.servers?.count == 1 && r.interrupted == nil && r.left != true, "\(String(describing: s.leftServers)) \(String(describing: r.interrupted))")
        host.stop()
        until { !PageShots.answers(port) }
        (s, e) = reopened(s)
        store.lineUp(primary: true)
        check("servers: after the launch that chat waits for nothing", !s.goesOnSoon && !s.wasInterrupted, "")
        goesOn()
        // (nc closes for a moment after each visitor: one answer is the proof, a second look right behind it can miss.)
        var on = false
        until { on = PageShots.answers(port); return on }
        check("servers: its page is on again, and its agent was not woken", on && e.sent.isEmpty && s.state == .idle && s.servers.first?.on == true && s.servers.first?.pid != nil && !s.items.contains { $0.kind == .note }, "\(e.sent) \(s.servers)")
        let again = s.record
        check("servers: and stays in the chat's file for the next restart", again.servers?.first?.port == port && again.interrupted == nil, "")
        settle(0.8)
        ask(s, "Make it blue")
        check("servers: the agent hears of it with your next message, once", e.sent.count == 1 && e.sent[0].hasPrefix("Make it blue") && e.sent[0].contains("don't start it a second time") && e.sent[0].contains("port \(port)"), "\(e.sent)")
        turn(s, "Blue.")
        ask(s, "And round")
        check("servers: the message after that is only yours", e.sent.last == "And round", "\(e.sent)")
        turn(s, "Round.")
        KeptServers.shared.stop(s)
        until { !PageShots.answers(port) }
        check("servers: Stop ends it", !PageShots.answers(port) && s.servers.isEmpty && s.record.servers == nil, "\(s.servers)")

        // One that can't come back, and one nobody could look at before the app was gone.
        (s, e) = chat(); s.persistent = false
        ask(s, "Show me the page"); turn(s, "It is on.")
        s.servers = [KeptServer(id: "gone", name: "Start the preview", command: "cd /tmp && exec node no-such-serve.mjs", folder: "/tmp", port: port)]
        (s, e) = reopened(s)
        goesOn()
        until(10) { s.servers.first?.on == false }
        check("servers: one that doesn't come back says so and wakes nobody", s.servers.first?.on == false && e.sent.isEmpty, "\(s.servers) \(e.sent)")
        ask(s, "Is it on?")
        check("servers: its agent hears that with your next message", e.sent.last?.contains("still off: “Start the preview”") == true, "\(e.sent)")
        turn(s, "No.")
        let was = [TItem(kind: .user, text: "Show me"), row("cd /tmp && exec node serve.mjs \(port)")]
        var alarm = TItem(kind: .tool); alarm.toolName = "ScheduleWakeup"
        // Codex: another name for the call, the command alone, and its helpers beside what it started.
        func shell(_ c: String, _ folder: String? = nil) -> TItem {
            var t = TItem(kind: .tool); t.toolName = "Shell"; t.status = "running"; t.meta["background"] = "1"; t.toolInput = c
            if let folder { t.meta["cwd"] = folder }
            return t
        }
        let voice = "cd player && LOUD=1 \"$HOME/env/bin/python\" -Bu server.py 4386 voices/a.pocket"
        let long = "/bin/zsh -lc \"date; grep -inE 'map|roads' notes.md | head -3; cd /work/map && ls -l serve.mjs && node --check serve.mjs && if \"'! lsof -nP -iTCP:4420 -sTCP:LISTEN; then exec node serve.mjs; fi'"
        let codex = KeptServers.guess([TItem(kind: .user, text: "Show me"), shell(voice, "/work"), shell(long)], chat: "/c")
        check("servers: Codex's rows tell it too", codex?.map(\.port) == [4386, 4420] && codex?.map(\.folder) == ["/work", "/c"] && codex?.allSatisfy { ServerCommand.program($0.command) != nil } == true, "\(String(describing: codex))")
        check("servers: a Codex chat with a build still running goes on as before", KeptServers.guess([shell(voice), shell("swift build")], chat: "/c") == nil, "")
        func g(_ ports: [Int], _ began: UInt64) -> KeptServers.Group { KeptServers.Group(ports: ports, began: began) }
        check("servers: Codex's helpers are told from what it started", KeptServers.own(two, [g([], 2), g([4100], 21), g([5173], 11), g([], 11), g([9000], 300)])?.map(\.ports) == [[5173], [4100]]
              && KeptServers.own([two[0]], [g([], 10), g([], 11)]) == nil && KeptServers.own([two[0]], [g([5173], 90)]) == nil, "")

        let beside = store.create(provider: .codex, cwd: "/tmp", accountId: account.id, title: "Codex page")
        made.append(beside)
        (beside.engineId, beside.titleBy, beside.persistent, beside.state) = ("y", "user", false, .idle)
        // (With its answer and the end of its turn: without them it looks cut off in the middle, and goes on rightly.)
        beside.append(TItem(kind: .user, text: "Show me the page")); turn(beside, "It is on.")
        beside.goal = Goal(text: "The page is on", state: .reached)
        beside.append(shell(command)); beside.background = 1
        let helped = Host("sleep 300 & " + command)
        beside.engine = helped
        until { PageShots.answers(port) }
        KeptServers.shared.note([beside])
        check("servers: before a quit the app sees what a finished Codex chat keeps on", beside.leftServers?.map(\.port) == [port] && beside.record.left != true && beside.record.interrupted == nil, "\(String(describing: beside.leftServers))")
        helped.stop()
        until { !PageShots.answers(port) }
        let (after, quiet) = reopened(beside)
        goesOn()
        on = false
        until { on = PageShots.answers(port); return on }
        check("servers: after the restart its page is on, and Codex was not woken", on && quiet.sent.isEmpty && after.state == .idle && after.goal?.state == .reached && !after.items.contains { $0.kind == .note }, "\(on) \(quiet.sent) \(after.servers)")
        KeptServers.shared.stop(after)
        until { !PageShots.answers(port) }
        // The same saved by an app that couldn't look (an older build, a crash): its rows tell, and it sleeps too.
        let unseen = store.create(provider: .codex, cwd: "/tmp", accountId: account.id, title: "Codex page, unseen")
        made.append(unseen)
        (unseen.engineId, unseen.titleBy, unseen.persistent, unseen.state) = ("z", "user", false, .idle)
        unseen.append(TItem(kind: .user, text: "Show me the page")); turn(unseen, "It is on.")
        // As in tests/agents/model.py, skip HTTPServer's reverse lookup between binding and listening.
        // That lookup alone can take over 30 seconds on a hosted Mac. Serve only the fixture directory.
        let preview = """
        import socketserver, sys
        from http.server import HTTPServer, SimpleHTTPRequestHandler
        class Server(HTTPServer):
            def server_bind(self):
                socketserver.TCPServer.server_bind(self)
                self.server_name, self.server_port = self.server_address[:2]
        Server(("127.0.0.1", int(sys.argv[1])), SimpleHTTPRequestHandler).serve_forever()
        """
        do { try preview.write(toFile: root + "/serve.py", atomically: true, encoding: .utf8) }
        catch { check("servers: write the local preview", false, error.localizedDescription); return }
        unseen.append(shell("exec python3 -I serve.py \(port)", root)); unseen.background = 1
        check("servers: one nobody looked at is saved as left running", unseen.leftServers == nil && unseen.record.left == true, "\(String(describing: unseen.record.left))")
        store.saveNow(all: true); store.flushSaves()
        let (woke, still) = reopened(unseen)
        goesOn()
        on = false
        until(15) { on = PageShots.answers(port); return on }
        check("servers: after that restart its page is on as well, and Codex was not woken",
              on && woke.servers.first?.port == port && woke.servers.first?.folder == root && still.sent.isEmpty && woke.state == .idle && !woke.items.contains { $0.kind == .note },
              "\(on) \(still.sent) \(woke.servers)")
        KeptServers.shared.stop(woke)
        until { !PageShots.answers(port) }
        check("servers: after a crash its rows tell", KeptServers.guess(was, chat: "/tmp")?.first?.port == port && KeptServers.guess(was + [row("swift build")], chat: "/tmp") == nil && KeptServers.guess(was + [alarm], chat: "/tmp") == nil && KeptServers.guess([], chat: "/tmp") == nil, "")
    }

    // MARK: a quit before the agent had read it

    /// The app closed and opened again: the chat as its file has it, with an agent of its own.
    private static func reopened(_ old: AgentSession, _ f: (inout SessionRecord) -> Void = { _ in }) -> (AgentSession, Paper) {
        var r = (try? JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(old.record))) ?? old.record
        f(&r)
        let s = AgentSession(record: r), e = Paper()
        s.engine = e
        s.persistent = false        // a chat reads back as one that keeps going, which is told how that works
        store.sessions = store.sessions.filter { $0 !== old } + [s]
        made.append(s)
        return (s, e)
    }

    private static func quits(_ check: Check) {
        let again = SessionStore.resumePrompt
        func goesOn() { ChatFilesTests.wait { await store.resumeInterrupted(primary: true, pause: 0) }; settle() }
        func yours(_ s: AgentSession) -> [String] { s.items.filter { $0.kind == .user }.map(\.text) }
        func note(_ s: AgentSession, _ t: String) -> Bool { s.items.contains { $0.kind == .note && $0.text.contains(t) } }
        /// A chat with an agent that says when it has read something (`heard`), and nothing on the way to it yet.
        func fresh(_ id: String? = nil) -> (AgentSession, Paper) { let c = chat(); (c.0.engineId, c.0.persistent) = (id, false); return c }

        // An update restarted the app 16 seconds after a new chat's first message; its agent takes up to 30 to start.
        var (s, e) = fresh()
        ask(s, "Make a model of this")
        let row = s.items.last { $0.kind == .user }?.id, id = s.onItsWay.first?.id
        (s, e) = reopened(s)
        goesOn()
        check("quit: a new chat's message that no agent had read goes out again", e.sent == ["Make a model of this"] && s.state == .running && note(s, "before the agent had read this"), "\(e.sent) \(s.state)")
        check("quit: it is the same message, in the chat once", yours(s) == ["Make a model of this"] && s.onItsWay.map(\.row) == [row] && s.nextMessageUUID == id && id != nil, "\(yours(s)) \(s.onItsWay)")
        // And once more, before that agent was ready.
        (s, e) = reopened(s)
        goesOn()
        check("quit: twice in a row too", e.sent == ["Make a model of this"] && yours(s).count == 1, "\(e.sent)")
        s.heard(s.nextMessageUUID)
        (s, e) = reopened(s)
        goesOn()
        // No agent of that chat has a transcript here, so there is nothing to go on with either.
        check("quit: once it is read it isn't sent again", !e.sent.contains("Make a model of this"), "\(e.sent)")

        // A chat that has talked.
        (s, e) = fresh("x")
        ask(s, "One")
        turn(s, "Done.")
        check("quit: after a turn nothing is on its way", s.onItsWay.isEmpty && s.record.onItsWay == nil, "\(s.onItsWay)")
        ask(s, "Two")
        (s, e) = reopened(s)
        goesOn()
        check("quit: an agent that hadn't begun isn't told to continue the turn before", e.sent == ["Two"], "\(e.sent)")
        s.heard(s.nextMessageUUID)
        ask(s, "Three")
        ask(s, "Four")
        (s, e) = reopened(s)
        goesOn()
        check("quit: written in the middle of a turn, it goes out after that turn was told to go on", e.sent == [again, "Three", "Four"] && yours(s) == ["One", "Two", "Three", "Four"], "\(e.sent)")
        // That is read, and the app is closed again.
        s.heard(s.onItsWay.first?.id)
        (s, e) = reopened(s)
        goesOn()
        check("quit: and after another one, with only that much read", e.sent == [again, "Three", "Four"] && yours(s).count == 4, "\(e.sent)")
        s.heard()
        turn(s, "All done.")
        check("quit: and the chat is as any other afterwards", !s.wasInterrupted && !s.resuming && s.onItsWay.isEmpty, "\(s.wasInterrupted) \(s.resuming)")

        // What the app itself had sent stands in no row.
        (s, e) = fresh("x")
        ChatFilesTests.wait { await store.send(s, "Read the mail: invoice 7", echo: false) }
        (s, e) = reopened(s)
        goesOn()
        check("quit: a job's run that hadn't begun runs", e.sent == ["Read the mail: invoice 7"] && yours(s).isEmpty, "\(e.sent)")
        // A new job's first run: the chat shows what you wrote, the agent gets the mail with it.
        (s, e) = fresh()
        let asked = TItem(kind: .user, text: "Read the mail")
        s.append(asked)
        ChatFilesTests.wait { await store.send(s, "Read the mail: invoice 7", echo: false, row: asked.id) }
        check("quit: nor is a job's own task told it as another session's work", s.recapText(without: s.onItsWay).isEmpty && s.carried.values.first?.text == "Read the mail: invoice 7", s.recapText(without: s.onItsWay))
        (s, e) = reopened(s)
        goesOn()
        check("quit: and all of it goes out again, not only what the chat shows", e.sent == ["Read the mail: invoice 7"] && yours(s) == ["Read the mail"] && s.carried.values.first?.text == "Read the mail: invoice 7", "\(e.sent) \(s.carried)")

        // You are quicker than the app.
        (s, e) = fresh()
        ask(s, "Make a model of this")
        (s, e) = reopened(s)
        ask(s, "continue")
        goesOn()
        check("quit: written before the chat goes on, both go in one message, and only then", e.sent == ["Make a model of this\n\ncontinue"] && yours(s) == ["Make a model of this", "continue"], "\(e.sent)")
        // And the app is closed again before that was read.
        (s, e) = reopened(s)
        goesOn()
        check("quit: closed again, still both", e.sent == ["Make a model of this\n\ncontinue"], "\(e.sent)")

        // In the middle of a turn: the agent is told that it was cut off, and what you wrote comes first.
        (s, e) = fresh("x")
        ask(s, "Build it")
        s.heard(s.nextMessageUUID)
        (s, e) = reopened(s)
        ask(s, "And in blue")
        goesOn()
        check("quit: written before a cut off turn goes on, the agent hears of both", e.sent == ["And in blue\n\n---\n" + SessionStore.cutNote] && yours(s) == ["Build it", "And in blue"], "\(e.sent)")
        ask(s, "Thanks")
        check("quit: once", e.sent.last == "Thanks", "\(e.sent)")
        s.heard()
        (s, e) = reopened(s)
        ask(s, "/compact")
        check("quit: a command goes as it is", e.sent == ["/compact"], "\(e.sent)")

        // From the launch until its turn comes it shows as working, not as waiting for you.
        func sign(_ s: AgentSession) -> RowSign? { RowSign.of(s, below: 0, unread: false, unreadBelow: 0) }
        (s, e) = fresh("x")
        ask(s, "Build it")
        s.heard(s.nextMessageUUID)
        (s, e) = reopened(s)
        check("quit: cut off with nobody to go on with it, it asks for you", sign(s) == .asks && !s.goesOnSoon, "\(String(describing: sign(s)))")
        store.lineUp(primary: true)
        check("quit: from the launch on it says that it goes on by itself", sign(s) == .working && s.goesOnSoon && RowSign.working.words(s, below: 0, unreadBelow: 0) == "Goes on by itself in a moment"
              && Activity.describe(s, elapsed: 0).words.contains("Going on in a moment"), "\(String(describing: sign(s))) \(Activity.describe(s, elapsed: 0).words)")
        s.goal = Goal(text: "It is live", turns: 2); s.persistent = true
        Goals.tick(now: Date().addingTimeInterval(200)); settle()
        check("quit: and its goal doesn't start it a second time meanwhile", e.sent.isEmpty, "\(e.sent)")
        s.goal = nil; s.persistent = false
        // Closed again while it moves to another account: neither idle nor at work.
        s.resuming = true
        check("quit: closed again before it was at work, it still goes on the next time", AgentSession(record: s.record).wasInterrupted, "")
        s.resuming = false
        goesOn()
        check("quit: then it works, and stands in no line any more", e.sent == [again] && s.state == .running && s.inLine == nil && !s.goesOnSoon, "\(e.sent) \(String(describing: s.inLine))")
        store.lineUp(primary: false)
        check("quit: a second copy of the app lines nothing up", store.sessions.allSatisfy { $0.inLine == nil }, "")

        // Who goes on first.
        func one(_ asked: Double, under: AgentSession? = nil) -> AgentSession {
            let c = AgentSession(provider: .claude, title: "c", accountId: "", cwd: "/tmp", parentId: under?.id, kind: under == nil ? .root : .sub)
            c.lastAsked = Date(timeIntervalSince1970: asked)
            return c
        }
        let old = one(1), new = one(9), open = one(2), beside = one(3), kid = one(4, under: new)
        let line = SessionStore.line([old, new, kid, beside, open], inView: [open.id, beside.id]).map(\.id)
        check("quit: the chat on your screen first, then the one beside it, then what others wait for, then the newest", line == [open, beside, kid, new, old].map(\.id), "\(line)")
        // None waits for the one before it to be ready.
        let many = (0..<4).map { _ in let c = fresh("x"); ask(c.0, "Go"); c.0.heard(c.0.nextMessageUUID); return reopened(c.0) }
        let began = Date()
        ChatFilesTests.wait { await store.resumeInterrupted(primary: true, pause: 0.05) }; settle()
        check("quit: four of them are at work within a second", many.allSatisfy { $0.1.sent == [again] } && Date().timeIntervalSince(began) < 3, "\(many.map { $0.1.sent.count }) \(Date().timeIntervalSince(began))")
        check("quit: a Mac that is far behind gets them more slowly, a busy one does not", SessionStore.gap(load: 50, cores: 16) == 0.5 && SessionStore.gap(load: 100, cores: 16) == 2, "")

        // Between two turns, with work left running that would have woken it: the quit ends that work, and it goes on too.
        let left = SessionStore.leftPrompt
        func between(_ f: (AgentSession, Paper) -> Void) -> (AgentSession, Paper) { let c = fresh("x"); ask(c.0, "Build it"); turn(c.0, "It builds."); f(c.0, c.1); return c }
        (s, e) = between { s, _ in s.background = 2 }
        (s, e) = reopened(s)
        store.lineUp(primary: true)
        check("quit left: with work in the background, it says from the launch on that it goes on", s.goesOnSoon && sign(s) == .working, "\(s.wasInterrupted) \(String(describing: sign(s)))")
        goesOn()
        check("quit left: and it does, told that this work has stopped", e.sent == [left] && s.state == .running && note(s, "ended what this had left running") && yours(s) == ["Build it"], "\(e.sent)")
        s.heard(s.nextMessageUUID)
        (s, e) = reopened(s)
        goesOn()
        check("quit left: closed in the middle of that turn, it is a turn cut off like any other", e.sent == [again], "\(e.sent)")
        turn(s, "Built.")
        (s, e) = reopened(s)
        goesOn()
        check("quit left: once, and then the chat is as any other", e.sent.isEmpty && !s.wasInterrupted && !s.wasLeft, "\(e.sent)")
        (s, e) = between { _, e in e.wakesAt = Date().addingTimeInterval(600) }
        (s, e) = reopened(s)
        goesOn()
        check("quit left: an alarm it had set counts too", e.sent == [left], "\(e.sent)")
        // A launch that only restarts once more: nothing has gone on yet.
        (s, e) = between { s, _ in s.background = 1 }
        (s, e) = reopened(s)
        store.lineUp(primary: true)
        (s, e) = reopened(s)
        goesOn()
        check("quit left: two restarts in a row lose nothing", e.sent == [left], "\(e.sent)")
        (s, e) = between { s, _ in s.background = 1 }
        (s, e) = reopened(s)
        ask(s, "Is it done?")
        goesOn()
        check("quit left: write first, and the agent hears of both", e.sent == ["Is it done?\n\n---\n" + SessionStore.leftNote], "\(e.sent)")
        (s, e) = between { s, _ in s.background = 1 }
        (s, e) = reopened(s) { $0.updated = Date().addingTimeInterval(-90_000) }
        goesOn()
        check("quit left: a server in a chat untouched for a day wakes nobody and asks for nobody", e.sent.isEmpty && !s.wasInterrupted && sign(s) != .asks, "\(e.sent) \(String(describing: sign(s)))")
        (s, e) = between { s, _ in s.background = 1 }
        (s, e) = reopened(s)
        check("quit left: with continuing turned off, it says what happened", store.cutOff(resume: false).isEmpty && note(s, "ended what this had left running. Send a message") && e.sent.isEmpty, "\(s.items.map(\.text))")
        s.wasInterrupted = false
        // In the cloud the quit ended nothing: its helpers worked on there, and the chat said that they were stopped.
        func helper(_ id: String, _ agent: String?) -> TItem {
            var t = TItem(kind: .tool); t.id = id; t.toolName = agent == nil ? "Bash" : "Agent"; t.status = "running"; t.meta["background"] = "1"; t.meta["agentId"] = agent
            return t
        }
        func ends(_ id: String) -> String? { s.items.first { $0.id == id }?.status }
        (s, e) = between { s, _ in s.append(helper("call-1", "a1")); s.append(helper("call-2", nil)); s.append(helper("call-3", "a3")); s.background = 3 }
        let there = CloudHandoff.Record(session: s.id, sid: "s", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date())
        CloudHandoff.shared.putForTests(s.id, there)
        (s, e) = reopened(s)
        store.lineUp(primary: true)
        check("quit cloud: a chat that works there isn't one that was cut off", !s.goesOnSoon && s.inLine == nil && !store.comesBack(s, primary: true), "\(s.wasInterrupted) \(String(describing: s.inLine))")
        goesOn()
        check("quit cloud: nobody tells it that its work has stopped, and its helpers still run", e.sent.isEmpty && !note(s, "closed") && !s.wasInterrupted && ["call-1", "call-2", "call-3"].allSatisfy { ends($0) == "running" }, "\(e.sent) \(s.items.map { $0.status ?? $0.text })")
        let on = ClaudeEngine(following: s)
        check("quit cloud: read on, they count as running", s.background == 3, "\(s.background)")
        on.replay(#"{"type":"system","subtype":"task_notification","task_id":"a1","tool_use_id":"call-1","status":"completed","summary":"Built."}"#)
        on.replay(#"{"type":"system","subtype":"task_notification","task_id":"b7","tool_use_id":"call-2","status":"failed","summary":"No room."}"#)
        on.replay(#"{"type":"system","subtype":"task_notification","task_id":"zz","status":"completed"}"#)
        check("quit cloud: and the end of each reaches its row, a command's too", ends("call-1") == "done" && ends("call-2") == "failed" && ends("call-3") == "running" && s.background == 1, "\(ends("call-1") ?? "-") \(ends("call-2") ?? "-") \(s.background)")
        check("quit cloud: with continuing turned off it says nothing either", store.cutOff(resume: false).isEmpty && !note(s, "closed"), "")
        CloudHandoff.shared.putForTests(s.id, nil)
        (s, e) = reopened(s)
        check("quit cloud: back on this Mac, what its rows say is running ended with the app", ends("call-3") == "stopped", ends("call-3") ?? "-")
        s.wasInterrupted = false
        // The builds before 64 saved nothing of it, but the rows of what ran say so.
        func older(_ running: Bool) -> (AgentSession, Paper) {
            let c = between { s, _ in
                var t = TItem(kind: .tool); t.toolName = "Bash"; t.status = running ? "running" : "done"; t.meta["background"] = "1"
                s.append(t)
            }
            store.saveNow(all: true); store.flushSaves()
            let o = reopened(c.0) { $0.left = nil }
            o.0.unloadRows()
            return o
        }
        let was = older(true), not = older(false)
        check("quit left: a chat from an older build isn't judged before its rows were read", was.0.leftUnknown && not.0.leftUnknown && was.0.record.left == nil && !was.0.wasInterrupted, "\(was.0.leftUnknown)")
        store.lineUp(primary: true); until { was.0.goesOnSoon }
        check("quit left: then it stands in line as well", was.0.goesOnSoon && !not.0.goesOnSoon, "\(was.0.wasInterrupted) \(not.0.wasInterrupted)")
        goesOn()
        check("quit left: and goes on; one whose work had ended does not", was.1.sent == [left] && not.1.sent.isEmpty && !not.0.leftUnknown && not.0.record.left == false, "\(was.1.sent) \(not.1.sent)")

        // Going on by itself is turned off.
        (s, e) = fresh()
        ask(s, "Make a model of this")
        (s, e) = reopened(s)
        let list = store.cutOff(resume: false)
        check("quit: with continuing turned off, the chat says that it wasn't read", list.isEmpty && note(s, "It goes along with your next message") && e.sent.isEmpty, "\(s.items.map(\.text))")
        (s, e) = reopened(s)
        ask(s, "continue")
        check("quit: and it does go along", e.sent == ["Make a model of this\n\ncontinue"], "\(e.sent)")

        // Stop before the quit: you didn't want it.
        (s, e) = fresh("x")
        ask(s, "Drop the table")
        store.stop(s)
        (s, e) = reopened(s)
        goesOn()
        check("quit: what you had stopped isn't sent by itself", !e.sent.contains("Drop the table"), "\(e.sent)")

        // Its transcript knows better than the last save.
        let home = account.home + "/projects/-tmp", file = home + "/quit-1.jsonl"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: file) }
        (s, e) = fresh("quit-1")
        ask(s, "Pay the invoice")
        try? "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"Pay the invoice\"},\"uuid\":\"\(s.nextMessageUUID ?? "-")\"}\n".write(toFile: file, atomically: true, encoding: .utf8)
        (s, e) = reopened(s)
        goesOn()
        check("quit: read after the last save, it isn't done twice", e.sent == [again], "\(e.sent)")
        try? "{\"type\":\"queue-operation\",\"operation\":\"enqueue\",\"content\":\"c\",\"id\":\"C\"}\n{\"uuid\":\"A\"}\n{\"attachment\":{\"type\":\"queued_command\",\"source_uuid\":\"B\"}}\n".write(toFile: file, atomically: true, encoding: .utf8)
        let read = SessionStore.readMessages(["A", "B", "C", "D"], in: file)
        check("quit: read is what began a turn or came into one, not what only waited", read == ["A", "B"] && SessionStore.readMessages(["A"], in: file + "-none").isEmpty, "\(read)")

        // Chats closed by a build before 58, which saved nothing of it.
        (s, e) = fresh()
        ask(s, "Make a model of this")
        (s, e) = reopened(s) { $0.onItsWay = nil }
        goesOn()
        check("quit: closed by an older build, a new chat's message goes out too", e.sent == ["Make a model of this"], "\(e.sent)")
        (s, e) = fresh("x")
        ask(s, "One")
        s.append(TItem(kind: .assistant, text: "Looking"))
        (s, e) = reopened(s) { $0.onItsWay = nil }
        goesOn()
        check("quit: one that was being answered goes on as before", e.sent == [again], "\(e.sent)")

        // What a new agent is told of the chat before.
        (s, e) = fresh()
        ask(s, "Hello")
        check("quit: a new chat's first message isn't told as the work of another session", s.recapText(without: s.onItsWay).isEmpty && s.recapText().contains("User: Hello"), s.recapText(without: s.onItsWay))
        s.append(SessionStore.userItem("Like this", images: ["/tmp/a b.png"]))
        check("quit: a recap says where the pictures are", s.recapText().contains("User: Like this (attached: /tmp/a b.png)"), s.recapText())
    }

    // MARK: sleep, the network, the cloud, held messages

    private static func away(_ check: Check) {
        // The Mac slept in the middle of a turn: nothing failed, and you may write before the app does.
        var (s, e) = chat(Goal(text: "It is live", silent: 1))
        s.turnStart = Date()
        s.state = .running
        SleepGuard.shared.markPaused(s)
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s); settle()
        for h in 1...10 { Goals.tick(now: Date().addingTimeInterval(Double(h) * 3600)); settle(0.01) }
        check("sleep: the turn it cut counts for nothing, and the goal waits for the Mac", e.sent.isEmpty && s.goal?.runs == true && s.goal?.failures == 0 && s.goal?.silent == 1 && s.netPaused, "\(e.sent.count) \(String(describing: s.goal))")
        ask(s, "Where were we?")
        check("sleep: what you write before the app goes on takes its place", !s.netPaused && !SleepGuard.shared.wasPaused(s.id) && s.state == .running, "\(s.netPaused)")
        turn(s, "Here.\n" + status("working", "half"))
        check("sleep: and the goal goes on after it", e.sent.count == 2, "\(e.sent.count)")

        // It slept before the agent had read a word: nothing to continue, so what it was sent goes out again.
        func asleep(_ unsaid: String?) {
            (s, e) = chat()
            (s.engineId, s.persistent) = (nil, false)
            SleepGuard.shared.markPaused(s)
            s.unsaid = unsaid.map { QueuedMessage(text: $0) }
        }
        func wakes() -> Bool { var on = false; ChatFilesTests.wait { on = await store.goOn(s, "The Mac woke up: continuing where it stopped.") }; settle(); return on }
        asleep("Read the mail: invoice 7")
        let went = wakes()
        check("sleep: before the agent had read a word, it is told again", went && e.sent == ["Read the mail: invoice 7"] && !s.netPaused && s.unsaid == nil && s.state == .running, "\(went) \(e.sent)")
        asleep(nil)
        store.enqueue(s, "Look at this")
        let queued = wakes()
        check("sleep: your first message, back in the queue, goes out", queued && e.sent == ["Look at this"] && s.upNext.isEmpty && !s.netPaused, "\(queued) \(e.sent)")
        // A chat that had talked before: "continue" would begin the old work again.
        asleep(nil)
        (s.engineId, s.unbegun) = ("x", true)
        store.enqueue(s, "And the docs")
        let first = wakes()
        check("sleep: nor is a chat told to continue a turn that had ended", first && e.sent == ["And the docs"] && !s.netPaused && !s.unbegun, "\(first) \(e.sent)")
        asleep(nil)
        (s.engineId, s.unbegun) = ("x", true)
        let dropped = wakes()
        check("sleep: with the message taken out of the queue, all is done", !dropped && e.sent.isEmpty && !s.netPaused, "\(dropped) \(e.sent)")
        // You write before the app goes on.
        asleep("Read the mail: invoice 7")
        ask(s, "and?")
        check("sleep: what it had never read goes first when you write before the chat goes on", e.sent == ["Read the mail: invoice 7\n\nand?"] && s.items.last { $0.kind == .user }?.text == "and?" && s.unsaid == nil && s.turnPrompt == e.sent.first, "\(e.sent)")
        // And the Mac sleeps again before that was read.
        SleepGuard.shared.markPaused(s)
        store.handBack(s, s.items.compactMap { $0.meta["msg"] }, unbegun: true)
        s.state = .idle
        let both = (s.unsaid?.text ?? "-", s.upNext.map(\.text)), twice = wakes()
        check("sleep: twice in a row, neither of the two is lost", both == ("Read the mail: invoice 7", ["and?"]) && twice && e.sent.last == "Read the mail: invoice 7", "\(both) \(e.sent)")
        // The app's words and yours, both unread.
        asleep(nil)
        s.netPaused = false
        ChatFilesTests.wait { await store.send(s, "Read the mail: invoice 8", echo: false) }
        ask(s, "and this?")
        SleepGuard.shared.markPaused(s)
        store.handBack(s, Array(s.carried.keys) + s.items.compactMap { $0.meta["msg"] }, unbegun: true)
        check("sleep: what the app had sent isn't lost because you wrote after it", s.unsaid?.text == "Read the mail: invoice 8" && s.upNext.map(\.text) == ["and this?"], "\(s.unsaid?.text ?? "-") \(s.upNext.map(\.text))")
        // With a goal, which goes on as soon as you write.
        (s, e) = chat(Goal(text: "It is live"))
        SleepGuard.shared.markPaused(s)
        s.unsaid = QueuedMessage(text: "Read the mail: invoice 9")
        ask(s, "and?")
        check("sleep: nor in a chat with a goal", e.sent.count == 1 && e.sent[0].contains("Read the mail: invoice 9\n\nand?"), "\(e.sent)")
        asleep(nil)
        let before = s.netComesBack, none = wakes()
        check("sleep: with nothing to go on with, nobody waits for it any longer", before && !none && e.sent.isEmpty && !s.netComesBack && s.netPaused, "\(before) \(none) \(e.sent)")

        // Ten failed tries on a network that is there: no wake and no network event will come.
        (s, e) = chat(Goal(text: "It is live"))
        s.turnStart = Date()
        s.state = .running
        s.netPaused = true
        s.append(.note("Couldn't reach the API after 10 tries."))
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s); settle()
        check("network: ten failed tries are a failed turn of the goal", s.goal?.failures == 1 && abs(minutes(s.goal?.nextAt) - 1) < 0.1 && e.sent.isEmpty, "\(String(describing: s.goal))")
        Goals.tick(now: Date().addingTimeInterval(61)); settle()
        check("network: the goal's own next try goes out", e.sent.count == 1 && !s.netPaused && e.sent.last?.contains("cut off by an error") == true, "\(e.sent.count)")
        s.state = .idle
        s.goal = Goal(text: "It is live", state: .paused, word: "Stopped after 4 failed turns: the API can't be reached", failures: 4)
        s.netPaused = true
        Goals.resume(s); settle()
        check("network: Resume on the goal goes on, whatever had stopped the chat", e.sent.count == 2 && !s.netPaused && s.goal?.failures == 0, "\(e.sent.count) \(s.netPaused)")

        // On its way to the cloud: up to 25 seconds in which the chat looks free.
        (s, e) = chat(Goal(text: "It is live"))
        store.enqueue(s, "and the docs")
        s.turnStart = Date()
        s.state = .running
        CloudHandoff.shared.leaving.insert(s.id)
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s)
        settle(0.8)
        Goals.tick(now: Date().addingTimeInterval(3600)); settle()
        ask(s, "one more thing")
        check("hand-off: nothing starts in a chat on its way to the cloud", e.sent.isEmpty && s.upNext.map(\.text) == ["and the docs", "one more thing"] && s.goal?.failures == 0 && s.goal?.silent == 0, "\(e.sent.count) \(s.upNext.count)")
        CloudHandoff.shared.leaving.remove(s.id)
        store.sendNextQueued(s); settle()
        check("hand-off: it could not leave, so it goes on here", e.sent.last?.hasPrefix("and the docs\n\none more thing") == true, e.sent.last ?? "-")

        // A message held for an account, sent again another way.
        (s, e) = chat()
        s.held = HeldMessage(text: "Old", until: Date().addingTimeInterval(3600))
        s.banner = SessionStore.heldBanner(.claude, Date())
        ask(s, "Old, but now")
        check("held: a message of yours that goes out takes the held one's place", s.held == nil && s.banner == nil && e.sent.count == 1, "\(s.held?.text ?? "-")")
        // A new chat whose first message is held has a name from it.
        let (h, _) = chat(title: nil)
        h.accountId = "gone"
        AppModel.shared.usage.snapshots[account.id] = LimitSnapshot(at: Date(), windows: [LimitWindow(key: "five_hour", label: "5h", used: 100, resetsAt: Date().addingTimeInterval(3600), minutes: 300)],
                                                                   plan: nil, status: "rejected", error: nil, source: "session")
        ask(h, "Build the parser")
        // The first held in a chat that has just changed provider, then a second: the agent hears of both.
        let (m, _) = chat()
        m.items = [TItem(kind: .user, text: "Old work"), TItem(kind: .assistant, text: "Done")]
        (m.provider, m.engineId) = (.codex, "t1")
        store.switchProvider(m, to: .claude)
        ask(m, "Fix bug A")
        ask(m, "Also update the README")
        store.prepareContext(m)
        check("held: a second message doesn't lose the first one held", m.held?.text == "Also update the README" && m.recap?.contains("Old work") == true && m.recap?.contains("User: Fix bug A") == true, m.recap ?? "-")
        AppModel.shared.usage.snapshots[account.id] = nil
        // Nobody is signed in: what you typed stays, over the line that says so.
        let (n, _) = chat(title: nil)
        n.accountId = "gone"
        AppModel.shared.accounts.setForTests([])
        ask(n, "A long prompt")
        AppModel.shared.accounts.setForTests([account])
        check("held: with no account to run on, your message is in the chat", n.items.map(\.kind) == [.user, .error] && n.items.first?.text == "A long prompt" && n.title == "A long prompt", "\(n.items.map(\.text)) \(n.title)")
        check("held: a new chat has its name while its message waits", h.held?.text == "Build the parser" && h.title == "Build the parser", "\(h.title) \(h.held?.text ?? "-")")
    }

    // MARK: your goal, your pause

    private static func yours(_ check: Check) {
        var (s, e) = chat(title: nil)
        Goals.set(s, "All 40 files parse and the tests pass"); settle()
        let first = e.sent.last ?? ""
        check("yours: a goal you set in a new chat names it, not the app's own words", s.title == "All 40 files parse and the tests pass", s.title)
        check("yours: the agent is told that it is yours, and still how to set one later", first.contains("which the user wrote") && first.contains("leave it as it is") && first.hasSuffix("The goal so far: All 40 files parse and the tests pass")
              && first.contains("<goal>one short sentence") && !first.contains("set the goal yourself"), first.clipped(300))
        turn(s, "<goal>The parser reads all files</goal>\nOn it.\n" + status("working", "3 left"))
        check("yours: the agent's easier one doesn't take its place", s.goal?.text == "All 40 files parse and the tests pass" && s.goal?.yours == true && s.goal?.word == "3 left" && s.items.contains { $0.text == "On it." }, "\(String(describing: s.goal))")
        ask(s, "Do the docs too")
        turn(s, "<goal>All 40 files parse and the docs are written</goal>\n" + status("working"))
        check("yours: once you ask for more, it may", s.goal?.text == "All 40 files parse and the docs are written" && s.goal?.yours == false, "\(String(describing: s.goal))")

        // Written while it finished something else: never told to the agent, whose "met" was about its own.
        (s, e) = chat()
        ask(s, "Rename it")
        s.goal = Goal(text: "It is renamed")
        Goals.set(s, "It is renamed and the tests pass")
        turn(s, "Renamed.\n" + status("met"))
        check("yours: a goal you write while it works is checked, not called reached", s.goal?.state == .checking && e.sent.last?.contains("It is renamed and the tests pass") == true, "\(String(describing: s.goal?.state))")

        (s, e) = chat()
        ask(s, "Fix the parser")
        turn(s, "<goal>It parses</goal>\n" + status("working"))
        Goals.pause(s)
        turn(s, "<goal>Every file parses</goal>\n" + status("working", "half"))
        check("yours: a pause holds, whatever the agent calls the goal", s.goal?.state == .paused && s.goal?.text == "Every file parses" && e.sent.count == 2, "\(e.sent.count) \(String(describing: s.goal?.state))")
        check("yours: and isn't something to tell you about", s.goal?.word == "" && needs(s).isEmpty, "\(needs(s)) \(s.goal?.word ?? "")")
    }

    // MARK: archive and Settings

    private static func putAway(_ check: Check) {
        var (s, e) = chat()
        ask(s, "Fix it")
        s.goal = Goal(text: "It is fixed")
        store.setArchived(s, true)
        turn(s, "Half.\n" + status("working"))
        for m in 1...5 { Goals.tick(now: Date().addingTimeInterval(Double(m) * 600)); settle(0.01) }
        check("archive: a chat put away at work ends its turn and stays put away", s.archivedAt != nil && e.sent.count == 1 && s.goal?.state == .paused && needs(s).isEmpty, "\(e.sent.count) \(needs(s))")
        s.goal?.word = "Stopped after 4 failed turns: x"
        check("archive: nothing about it needs you", needs(s).isEmpty, "\(needs(s))")
        s.held = HeldMessage(text: "Later", until: Date().addingTimeInterval(-60))
        store.sendHeld(); settle()
        check("archive: nor does a held message bring it back", s.held != nil && s.archivedAt != nil && e.sent.count == 1, "")
        s.held = nil
        // There is no switch in Settings that stops them all any more (One turn is gone, 25 Dec 2026): Pause stops one.
    }

    // MARK: the queue

    private static func queue(_ check: Check) {
        // Stopped by sleep, with a message queued for after the turn.
        let (s, e) = chat(Goal(text: "It is live"))
        s.turnStart = Date()
        s.state = .running
        store.enqueue(s, "don't touch the API")
        SleepGuard.shared.markPaused(s)
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s); settle()
        let back = AgentSession(record: s.record)
        check("queue: held over a night's sleep, and over a quit", s.upNext.count == 1 && e.sent.isEmpty && back.upNextPaused == s.upNextPaused && back.upNextFailed == s.upNextFailed, "")
        turn(s, "Went on.\n" + status("working", "half"))
        until(2) { !e.sent.isEmpty }
        check("queue: after the turn that was resumed it goes out, before the goal's next one", e.sent == ["don't touch the API"] && s.upNext.isEmpty && !s.upNextPaused, "\(e.sent.map { $0.clipped(40) })")

        // The CLI dies: the goal tries again by itself, and the queue goes on with it.
        turn(s, "Noted.\n" + status("working"))
        store.enqueue(s, "and the docs")
        s.state = .failed("gone")
        store.turnDied(s)
        let held = s.upNextPaused, n = e.sent.count
        Goals.tick(now: Date().addingTimeInterval(61)); settle()
        let again = e.sent.count == n + 1 && e.sent.last?.contains("cut off by an error") == true
        turn(s, "Back.\n" + status("working"))
        until(2) { e.sent.count > n + 1 }
        check("queue: a dead CLI holds it until a turn ends well again", held && again && e.sent.last == "and the docs", "\(held) \(again) \(e.sent.last?.clipped(40) ?? "-")")

        // Its turn was cut short by new settings: no end of turn, so nobody sends it.
        store.enqueue(s, "left behind")
        store.retireEngine(s, hard: true)
        s.engine = e
        let sent = e.sent.count
        Goals.tick(now: Date().addingTimeInterval(20)); settle()
        check("queue: a message left behind goes out before the goal does", e.sent.count == sent + 1 && e.sent.last == "left behind" && s.upNext.isEmpty, "\(e.sent.last?.clipped(40) ?? "-")")

        // Stop is yours: only you lift it, whatever had held the queue before.
        store.enqueue(s, "later")
        store.stop(s)
        turn(s, "Stopped.\n" + status("working"))
        ask(s, "Something else")
        turn(s, "Done.\n" + status("blocked"))
        settle(0.8)
        check("queue: after Stop it waits for you", s.upNextPaused && s.upNext.map(\.text) == ["later"] && e.sent.last == "Something else", "\(s.upNext.count) \(e.sent.last ?? "-")")
        store.resumeQueue(s); settle()
        check("queue: Resume sends it", e.sent.last == "later" && s.upNext.isEmpty, "\(e.sent.last ?? "-")")
    }

    /// Turns that end in an error (a limit, the API) with the usual footer after it, and three messages queued.
    private static func queueErrors(_ check: Check) {
        let (s, e) = chat()
        s.persistent = false
        for t in ["one", "two", "three"] { store.enqueue(s, t) }
        func broke() {
            (s.turnStart, s.state) = (Date(), .running)
            s.append(.error("You've hit your 5-hour limit"))
            s.append(TItem(kind: .result))
            s.state = .idle
            store.turnFinished(s)
            settle(0.8)
        }
        broke()
        check("queue: a turn that ends in an error holds it", e.sent.isEmpty && s.upNext.count == 3 && s.upNextPaused && s.upNextFailed, "\(e.sent) \(s.upNextPaused)")
        broke()
        check("queue: and another one doesn't let it go", e.sent.isEmpty && s.upNext.count == 3 && s.upNextPaused, "\(e.sent) \(s.upNextPaused)")
        // The next turn says nothing at all, and goes well: the error before it isn't its own.
        settle(0.02)
        (s.turnStart, s.state) = (Date(), .running)
        s.append(TItem(kind: .result))
        s.state = .idle
        store.turnFinished(s)
        until(3) { !e.sent.isEmpty }
        check("queue: one that ends well does, with all of it in one turn", e.sent == ["one\n\ntwo\n\nthree"] && s.upNext.isEmpty && !s.upNextPaused, "\(e.sent) \(s.upNextPaused)")
        // In the chat each is a message of its own; to the agent they are one, on its way until it says that it was read.
        let rows = s.items.filter { $0.kind == .user }, way = s.onItsWay
        check("queue: each has its own row", rows.map(\.text) == ["one", "two", "three"] && Set(rows.map { $0.meta["msg"] }).count == 1 && way.map(\.rows) == [rows.map(\.id)] && way.first?.opens == true, "\(rows.map(\.text)) \(way)")
        check("queue: a new agent's recap leaves out all it is sent anyway", !s.recapText(without: way).contains("User: ") && s.recapText().contains("User: two"), s.recapText(without: way))
        let saved = (try? JSONEncoder.iso.encode(way)).flatMap { try? JSONDecoder.iso.decode([OnItsWay].self, from: $0) }
        let old = try? JSONDecoder.iso.decode([OnItsWay].self, from: Data(#"[{"id":"a","row":"r","text":"t","images":[],"opens":true}]"#.utf8))
        check("queue: that is saved with the chat, and read from build 58 too", saved == way && old?.first?.rows == ["r"], "\(String(describing: old))")
        // Edited from one of them, all that went out with it is back in the new branch's box, with the pictures.
        let shown = AppModel.shared.selection, (p, _) = chat()
        ChatFilesTests.wait { await store.send(p, together: [QueuedMessage(text: "Look", images: ["/tmp/a.png"]), QueuedMessage(text: "", images: ["/tmp/b.png"]), QueuedMessage(text: "and here")]) }
        if let m = p.items.first(where: { $0.kind == .user }) { store.editFrom(p, m) }
        if case .session(let id)? = AppModel.shared.selection, id != p.id, let branch = store.session(id) {
            made.append(branch)
            let text = ComposerBus.shared.take(for: id), pictures = ComposerBus.shared.takeImages(for: id)
            check("queue: Edit from here brings back all that went out together, and the pictures", text == "Look\n\nand here" && pictures == ["/tmp/a.png", "/tmp/b.png"], "\(text ?? "-") \(pictures)")
        } else { check("queue: Edit from here opens a branch", false, "") }
        AppModel.shared.selection = shown
        // Stopped before the agent had read it: back in the queue, a line each.
        store.stop(s)
        store.handBack(s, way.map(\.id), unbegun: true)
        check("queue: taken back, they are single lines again", s.upNext.map(\.text) == ["one", "two", "three"] && s.upNextPaused && !s.items.contains { $0.kind == .user }, "\(s.upNext.map(\.text))")
        // A command goes as a turn of its own, for only then it is one.
        s.upNext = [QueuedMessage(text: "first"), QueuedMessage(text: "/compact"), QueuedMessage(text: "last")]
        s.state = .idle
        store.resumeQueue(s); settle()
        let a = e.sent.count, left = s.upNext.count
        for _ in 0..<2 { s.append(TItem(kind: .result)); s.state = .idle; store.turnFinished(s); settle(0.8) }
        check("queue: a command goes out in a turn of its own", left == 2 && Array(e.sent.suffix(3)) == ["first", "/compact", "last"] && e.sent.count == a + 2 && s.upNext.isEmpty, "\(left) \(e.sent.suffix(3))")
    }

    // MARK: a question it left open

    private static func openQuestion(_ check: Check) {
        func asks() -> (AgentSession, Paper) {
            let (s, e) = chat(Goal(text: "The shop is live"))
            var q = TItem(id: "later", kind: .permission)
            q.meta = ["ask": AskForm(fields: [AskForm.Field(id: "q0", question: "Which colour?", kind: .one, options: [AskForm.Option(label: "Red"), AskForm.Option(label: "Blue")])]).text, "later": "1"]
            q.status = "pending"
            s.append(q); s.asksLater = [q.id]
            return (s, e)
        }
        var (s, e) = asks()
        turn(s, "The rest is done.\n" + status("working", "waits for the colour"), calls: 0)
        let left = s.goal?.nextAt?.timeIntervalSinceNow ?? 0
        check("open question: a goal with nothing else to do waits for your answer, and isn't asked again and again", e.sent.isEmpty && s.goal?.state == .waiting && left > 1700 && left < 1810 && s.hasOpenQuestion, "\(e.sent.count) \(String(describing: s.goal?.state)) \(left)")
        s.reply(s.items.first { $0.id == "later" }!, ["q0": ["Blue"]]); settle()
        check("open question: your answer sets it going", e.sent.count == 1 && e.sent[0].hasPrefix("Which colour?\nBlue") && s.state == .running && s.goal?.nextAt == nil, "\(e.sent)")
        (s, e) = asks()
        turn(s, "The basket works.\n" + status("working", "next the pages"), calls: 3)
        check("open question: while it has other work, it goes on with that", e.sent.count == 1 && s.state == .running && s.hasOpenQuestion, "\(e.sent.count) \(s.state)")
        // That turn breaks. The question stands last again, and isn't taken for how it ended.
        s.append(.error("API Error: 500")); s.append(TItem(kind: .result)); s.state = .idle; store.turnFinished(s); settle()
        let again = s.goal?.nextAt?.timeIntervalSinceNow ?? 0
        check("open question: a turn that breaks under it counts as one, and is tried again in a minute",
              s.items.last?.id == "later" && s.endedInError?.text == "API Error: 500" && s.goal?.failures == 1 && again > 50 && again < 70 && e.sent.count == 1,
              "\(s.items.last?.id ?? "-") \(s.endedInError?.text ?? "-") \(s.goal?.failures ?? -1) \(again)")
        let kept = Outline(s.items).recent
        check("open question: the lists know both of a chat whose rows are put away", kept.last?.id == "later" && kept.contains { $0.kind == .error }, "\(kept.map(\.kind))")

        // A password window stands open for you. To its program it is a command in the background.
        func window() -> (AgentSession, Paper) {
            let (s, e) = chat(Goal(text: "The shop is live"))
            var w = TItem(id: "window", kind: .tool)
            (w.toolName, w.status, w.meta) = ("mcp__driver__fill_password", "running", ["background": "1", "server": "1"])
            s.append(w); s.asksLater = [w.id]; s.background = 1
            return (s, e)
        }
        (s, e) = window()
        for n in 1...2 { turn(s, "Page \(n) works.\n" + status("working", "next the others"), calls: 2) }
        check("open window: a goal goes on with its other work beside it, turn after turn", e.sent.count == 2 && s.state == .running && s.goal?.nextAt == nil && s.openWindows == 1,
              "\(e.sent.count) \(s.state) \(String(describing: s.goal?.nextAt))")
        turn(s, "The rest is done.\n" + status("working", "waits for the sign-in"), calls: 0)
        let rest = s.goal?.nextAt?.timeIntervalSinceNow ?? 0
        check("open window: with nothing else to do it rests until you have signed in", e.sent.count == 2 && s.goal?.state == .waiting && rest > 1700 && rest < 1810, "\(e.sent.count) \(rest)")
        (s, e) = window()
        s.background = 2
        turn(s, "It builds.\n" + status("working", "then the tests"), calls: 2)
        let build = s.goal?.nextAt?.timeIntervalSinceNow ?? 0
        check("open window: a build of its own beside it is still waited for", e.sent.isEmpty && s.goal?.state == .waiting && build > 200 && build < 310, "\(e.sent.count) \(build)")
    }

    // MARK: a message typed under its last words

    private static func unread(_ check: Check) {
        func working(at: Date = Date()) -> (AgentSession, ClaudeEngine) {
            let s = AgentSession(provider: .claude, title: "c", accountId: "", cwd: "/tmp"), e = ClaudeEngine(session: s)
            s.engine = e
            e.attachForTests { _ in }
            s.goal = Goal(text: "It is live")
            s.turnStart = Date().addingTimeInterval(-10)
            s.state = .running
            var m = TItem(kind: .user, text: "Stop there, don't deploy yet")
            m.meta = ["msg": "u1", "queued": "1"]
            m.at = at
            s.append(m)
            return (s, e)
        }
        func says(_ e: ClaudeEngine, _ t: String) { e.replay(JSONText.encode(["type": "assistant", "message": ["id": UUID().uuidString, "content": [["type": "text", "text": t]]]] as JSON)) }
        let end = #"{"type":"result","subtype":"success","is_error":false,"num_turns":1}"#
        var (s, e) = working()
        says(e, "Deploying next.\n" + status("working", "built"))
        e.replay(end); settle()
        check("unread: a message typed under the last words keeps the chat at work", s.state == .running && s.goal?.turns == 0 && !SessionStore.free(s), "\(s.state) \(s.goal?.turns ?? -1)")
        e.replay(#"{"type":"system","subtype":"init","session_id":"x"}"#)
        e.replay(#"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"Stop there"}]}}"#)
        says(e, "It isn't deployed.\n" + status("blocked", "your word to deploy"))
        ClaudeEngine.takesUp = 0.05
        e.replay(end); settle(0.15)
        check("unread: its answer ends the turn, and what it says there counts", s.state == .idle && s.goal?.state == .blocked && s.goal?.turns == 0 && s.items.filter { $0.kind == .result }.count == 2, "\(s.state) \(String(describing: s.goal))")
        // Ten failed tries had stopped the turn it was typed in.
        (s, e) = working()
        s.netPaused = true
        e.replay(end)
        e.replay(#"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"Stop there"}]}}"#)
        says(e, "The API is back, and it isn't deployed.\n" + status("working", "waits for you"))
        e.replay(end); settle(0.15)
        check("unread: an answer that got through is not a failed turn", !s.netPaused && s.goal?.failures == 0 && s.goal?.turns == 1, "\(s.netPaused) \(String(describing: s.goal))")
        // The CLI never takes it up (it was stopped, the message taken back).
        (s, e) = working()
        says(e, "Deploying next.\n" + status("working", "built"))
        e.replay(end)
        until(2) { !s.state.busy }
        settle()
        check("unread: one that is never taken up doesn't leave the chat at work for ever", s.state == .idle && s.goal?.turns == 1, "\(s.state) \(s.goal?.turns ?? -1)")
        ClaudeEngine.takesUp = 10
        (s, e) = working(at: Date().addingTimeInterval(-3600))
        e.replay(end)
        check("unread: a mark left from an earlier turn says nothing", s.state == .idle, "\(s.state)")
    }

    // MARK: Antigravity

    private static func antigravity(_ check: Check) {
        let s = AgentSession(provider: .antigravity, title: "a", accountId: "", cwd: "/tmp"), e = AntigravityEngine(session: s)
        s.engine = e
        s.turnStart = Date()
        s.state = .running
        func says(_ t: String, _ kind: String = "agent_message_chunk") { e.replay(["sessionUpdate": kind, "content": ["type": "text", "text": t]]) }
        says("<goal>It bui"); says("lds</goal>\nLooking first.")
        says("Hm.", "agent_thought_chunk")
        let text = s.items.first { $0.kind == .assistant }?.text
        check("antigravity: the goal is heard as soon as its reply is whole", s.goal?.text == "It builds" && text == "Looking first.", "\(String(describing: s.goal)) \(text ?? "-")")
        says("Half of it.\n" + status("working", "2 of 4"))
        e.replay(nil)
        settle()
        check("antigravity: where it is too, and the next turn starts", s.goal?.word == "2 of 4" && s.goal?.silent == 0 && s.goal?.turns == 1 && !s.items.contains { $0.text.contains("<goal") }, "\(String(describing: s.goal))")
    }

    // MARK: what another chat waits for

    private static func bridge(_ check: Check) {
        func file(_ s: AgentSession) -> SubStatus? { told(s.id) }
        // At work when the app went away, and not continued.
        let (dead, _) = chat(), (fine, _) = chat()
        for s in [dead, fine] { s.startedByAgent = true }
        try? FileManager.default.createDirectory(at: SubSessionBridge.statusDir, withIntermediateDirectories: true)
        let before = SubSessionBridge()
        dead.state = .running
        for s in [dead, fine] { before.writeStatus(s, force: true) }
        dead.state = .idle
        SubSessionBridge.settle()
        let was = FileStamp.of(SubSessionBridge.statusURL(fine.id))
        let b = SubSessionBridge()
        b.start(); b.tick()
        check("sub-sessions: one cut off by a quit doesn't say that it runs for ever", file(dead)?.busy == false && file(dead)?.state == "done", "\(file(dead)?.state ?? "-")")
        check("sub-sessions: the others' files are left alone", FileStamp.of(SubSessionBridge.statusURL(fine.id)) == was, "")

        // A chat another one opened and waits for, between two turns toward its goal.
        let (s, e) = chat()
        s.openedBy = UUID()
        let c = SubSessionBridge()
        c.start()
        c.apply(SessionRequest(op: "send", id: s.id, req: "r1", prompt: "Build it"))
        until { e.sent.count == 1 }
        c.tick()
        Goals.pause = 30
        turn(s, "<goal>It builds</goal>\nHalf.\n" + status("working"))
        c.tick()
        check("open_session: a chat with more to do isn't done between two turns", !s.state.busy && file(s)?.busy == true && file(s)?.done != "r1", "\(file(s)?.state ?? "-") \(file(s)?.done ?? "-")")
        Goals.pause = 0
        turn(s, "All of it.\n" + status("blocked", "a key"))
        c.tick()
        check("open_session: it is once its goal is reached, or it can't go on", file(s)?.busy == false && file(s)?.done == "r1", "\(file(s)?.state ?? "-") \(file(s)?.done ?? "-")")
        for s in [dead, fine, s] { try? FileManager.default.removeItem(at: SubSessionBridge.statusURL(s.id)) }
    }

    /// "Send that to the main session", said in a side chat: send_message with the id main.
    private static func toMain(_ check: Check) {
        let b = SubSessionBridge()
        func say(_ s: AgentSession, _ text: String) -> [String: String] {
            let r = SessionRequest(op: "main", id: s.id, prompt: text), f = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            b.apply(r)
            defer { try? FileManager.default.removeItem(at: f) }
            return ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] ?? [:]
        }
        let (main, e) = chat(title: "Database latency")
        ask(main, "Measure it")
        let side = store.sideChat(main)
        made.append(side)
        side.title = "btw: Which regions?"
        let start = main.turnStart
        var o = say(side, "One database for the EU, one for the USA.")
        until { e.sent.count == 2 }
        let told = "From the side chat “Which regions?” (its agent wrote this, not the user):\n\nOne database for the EU, one for the USA."
        check("side chat: what it passes on joins the turn that runs in the main chat, and nothing there is interrupted",
              o["now"] == "joins" && o["title"] == "Database latency" && e.sent.last?.hasPrefix(told) == true && main.state == .running && main.turnStart == start && main.upNext.isEmpty
              && main.items.contains { $0.kind == .user && $0.text == told }, "\(o) \(e.sent.count) \(main.state) \(main.upNext.map(\.text))")
        turn(main, "Made both.", calls: 0)
        settle(0.7)
        check("side chat: it goes in once", e.sent.count == 2 && main.upNext.isEmpty, "\(e.sent.count)")
        o = say(side, "And one for Greece?")
        until { e.sent.count == 3 }
        check("side chat: a main chat that is free starts on it at once", o["now"] == "sent" && e.sent.count == 3 && main.upNext.isEmpty, "\(o) \(e.sent.count)")
        // After Stop what waits there is on hold, and this joins it.
        main.upNext = [QueuedMessage(text: "then the docs")]
        (main.upNextPaused, main.state) = (true, .idle)
        o = say(side, "Not yet.")
        settle(0.1)
        check("side chat: behind messages on hold it waits for you too", o["now"] == "paused" && e.sent.count == 3 && main.upNext.count == 2 && main.upNextPaused, "\(o) \(e.sent.count) \(main.upNext.count)")
        (main.upNext, main.upNextPaused) = ([], false)
        // A message that waits for a free account keeps its place.
        main.held = HeldMessage(text: "later", until: Date().addingTimeInterval(600))
        o = say(side, "After that one.")
        settle(0.1)
        check("side chat: a message held for an account isn't lost to it", o["now"] == "waits" && main.held?.text == "later" && e.sent.count == 3 && main.upNext.count == 1, "\(o) \(e.sent.count)")
        (main.held, main.upNext) = (nil, [])
        check("side chat: a chat of its own has no main chat", say(main, "Hello")["why"] != nil && e.sent.count == 3, "")
        let gone = AgentSession(provider: .claude, title: "Gone", accountId: account.id, cwd: "/tmp")
        let lone = store.create(provider: .claude, cwd: "/tmp", accountId: account.id, parent: gone, kind: .fork, title: "btw: Hm?")
        made.append(lone)
        check("side chat: and it says so when that one is deleted", say(lone, "Hello")["why"]?.contains("deleted") == true, "")
        check("side chat: and to do it without asking you", SessionStore.sideNote.contains("by yourself, without asking first") && SessionStore.sideNote.contains("Never ask the user to copy or paste"), "")
        check("side chat: its agent is told how, and the chat still shows only your question", SessionStore.sideNote.contains("send_message") && SessionStore.sideNote.hasPrefix("You are a side chat"), "")
    }

    /// A chat and those beside it: each can list the others, the main one hears what was asked and answered there, and two never go on for ever.
    private static func beside(_ check: Check) {
        let b = SubSessionBridge()
        func req(_ op: String, _ s: AgentSession, _ to: String? = nil, _ text: String? = nil) -> [String: String] {
            let r = SessionRequest(op: op, id: s.id, title: to, prompt: text), f = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            b.apply(r)
            defer { try? FileManager.default.removeItem(at: f) }
            return ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] ?? [:]
        }
        func under(_ main: AgentSession, _ title: String, side: Bool, agent: Bool = false) -> (AgentSession, Paper) {
            let s = side ? store.sideChat(main) : store.create(provider: .claude, cwd: "/tmp", accountId: account.id, parent: main, kind: .sub, title: title), e = Paper()
            (s.title, s.engine, s.engineId, s.titleBy, s.startedByAgent, s.persistent) = (title, e, "x", "user", agent, false)
            made.append(s)
            return (s, e)
        }
        let (main, e) = chat(title: "Kite shop")
        main.persistent = false
        let (side, se) = under(main, "btw: Which colour?", side: true), (mine, _) = under(main, "Price list", side: false), (theirs, te) = under(main, "Stock check", side: false, agent: true)
        let all = req("family", main)["list"] ?? "", from = req("family", side)["list"] ?? ""
        check("beside: a chat finds its side chats, your sub-chats and its sub-sessions", all.contains("side chat “Which colour?” [\(side.id.uuidString)]") && all.contains("sub-chat the user started “Price list”") && all.contains("sub-session “Stock check”"), all)
        check("beside: a side chat finds the main chat and the others there, not itself", from.contains("“Kite shop” [\(main.id.uuidString)]") && from.contains("“Stock check”") && from.contains("“Price list”") && !from.contains(side.id.uuidString), from)
        let (lone, _) = chat(title: "Lone")
        check("beside: a chat with nobody beside it says so", req("family", lone)["list"]?.contains("No chats belong") == true, "")
        main.config.outside = Outside(may: .ask)
        let strict = req("family", main)["list"] ?? ""
        check("beside: one that strangers' words start sees only its own", strict.contains("Stock check") && !strict.contains("Price list") && !strict.contains("Which colour") && Beside.news(main) == nil, strict)
        main.config.outside = nil

        // What was said there goes along with the next message, once.
        _ = Beside.news(main)
        settle(0.02)
        ask(side, "Red or blue?")
        turn(side, "Blue sells better.", calls: 0)
        ask(theirs, "Count them")
        turn(theirs, "41 kites.", calls: 0)
        settle(0.02)
        ask(main, "Go on")
        let heard = e.sent.last ?? "", row = main.items.last { $0.kind == .user }
        check("beside: the main chat hears what was asked and answered in its side chat, and the chat shows only your words",
              heard.hasPrefix("Go on") && heard.contains("asked “Red or blue?”") && heard.contains("answered “Blue sells better.”") && !heard.contains("41 kites") && row?.text == "Go on", heard.clipped(900))
        turn(main, "Fine.", calls: 0)
        ask(main, "And now?")
        check("beside: once", e.sent.last?.contains("Blue sells better") == false, e.sent.last ?? "-")
        check("beside: a quit doesn't make it hear it again", abs(AgentSession(record: main.record).asidesTold.timeIntervalSince(main.asidesTold)) < 1.1, "")

        // A side chat reaches the sub-sessions of its main chat, at work too; and an answer to an answer goes nowhere.
        ask(theirs, "Count again")
        let n = te.sent.count, o = req("to", side, theirs.id.uuidString, "Count the red ones too")
        until { te.sent.count == n + 1 }
        check("beside: a side chat reaches a sub-session of its main chat while that works", o["now"] == "joins" && te.sent.last?.contains("Count the red ones too") == true && theirs.state == .running, "\(o)")
        let first = req("to", main, side.id.uuidString, "Which shade?")
        until { se.sent.last?.contains("Which shade?") == true }
        let second = req("main", side, nil, "Sky blue.")
        until { e.sent.last?.contains("Sky blue.") == true }
        let third = req("to", main, side.id.uuidString, "Thanks!")
        check("beside: two that answer each other stop", ["sent", "joins"].contains(first["now"]) && second["now"] != nil && third["why"]?.contains("nothing more goes out") == true, "\(first) \(second) \(third)")
        // Codex would drop the rest of its sentence: it gets it once that is written, in the same turn.
        let (cod, ce) = chat(title: "Kite codex")
        cod.persistent = false
        let (by, _) = under(cod, "btw: Codex?", side: true)
        ask(cod, "Write")
        cod.provider = .codex
        var words = TItem(kind: .assistant, text: "Half a sen")
        words.live = true
        cod.append(words)
        cod.append(.note("A card below it"))
        let c = req("main", by, nil, "Mind the wind")
        settle(0.5)
        let kept = ce.sent.count == 1 && cod.record.upNext?.count == 1
        cod.mutate(words.id) { $0.live = false }
        until { ce.sent.count == 2 }
        check("beside: Codex finishes its sentence first, then reads it in the same turn", c["now"] == "soon" && kept && ce.sent.last?.contains("Mind the wind") == true && cod.upNext.isEmpty && cod.state.busy, "\(c) \(kept) \(ce.sent.count) \(cod.state)")
        let (far, fe) = chat(title: "Far away")
        ask(far, "Work")
        mine.turnPrompt = nil
        let w = req("to", mine, far.id.uuidString, "Hello")
        check("beside: a chat that isn't one of them ends its turn first", w["now"] == "waits" && fe.sent.count == 1 && far.upNext.count == 1, "\(w) \(fe.sent.count)")
    }

    /// What the file says that the chat waiting for this one reads.
    private static func told(_ id: UUID) -> SubStatus? {
        SubSessionBridge.settle()
        return (try? Data(contentsOf: SubSessionBridge.statusURL(id))).flatMap { try? JSONDecoder.iso.decode(SubStatus.self, from: $0) }
    }

    /// What agents and chats send each other, and what a chat that waits for another one hears.
    private static func between(_ check: Check) {
        try? FileManager.default.createDirectory(at: SubSessionBridge.statusDir, withIntermediateDirectories: true)
        SubSessionBridge.takesUp = 0.2
        defer { SubSessionBridge.takesUp = 1.5 }
        let b = SubSessionBridge(), (up, ue) = chat(title: "Kite repair")
        up.persistent = false
        func sub(_ title: String) -> (AgentSession, Paper) {
            let s = store.create(provider: .claude, cwd: "/tmp", accountId: account.id, parent: up, kind: .sub, title: title), e = Paper()
            (s.engine, s.engineId, s.titleBy, s.startedByAgent, s.persistent) = (e, "x", "user", true, false)
            return (s, e)
        }
        func send(_ s: AgentSession, _ req: String, _ text: String) { b.apply(SessionRequest(op: "send", id: s.id, req: req, prompt: text)); settle() }
        func asks(_ op: String, _ s: AgentSession, _ who: String? = nil, _ text: String? = nil) -> [String: String] {
            let r = SessionRequest(op: op, id: s.id, title: who, prompt: text), f = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            b.apply(r)
            defer { try? FileManager.default.removeItem(at: f) }
            return ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] ?? [:]
        }

        // To one at work: read at its next step, and saved until then. A quit lost it, and agents stopped each other to be heard.
        let (s, e) = sub("Kite string")
        ask(s, "Fix it")
        send(s, "r1", "and the docs")
        let saved = (try? JSONEncoder.iso.encode(s.record)).flatMap { try? JSONDecoder.iso.decode(SessionRecord.self, from: $0) }
        check("messages: one to a sub-session at work goes into the turn that runs, and is saved until it was read",
              e.sent == ["Fix it", "and the docs"] && s.upNext.isEmpty && saved?.onItsWay?.contains { $0.text == "and the docs" } == true, "\(e.sent) \(saved?.onItsWay?.map(\.text) ?? [])")
        turn(s, "Fixed.")
        b.tick(); b.tick()
        let early = told(s.id)
        settle(0.3); b.tick()
        let late = told(s.id)
        check("messages: the report from before it isn't its answer yet", early?.busy == true && early?.done == nil && late?.busy == false && late?.done == "r1", "\(early?.state ?? "-") \(early?.done ?? "-") \(late?.done ?? "-")")
        let (a, ae) = sub("Kite tail")
        (a.provider, a.state) = (.antigravity, .running)
        send(a, "r1", "and the docs")
        check("messages: a CLI that takes none in the middle gets it after the turn, and until then it is saved too", ae.sent.isEmpty && a.record.upNext?.map(\.text) == ["and the docs"] && !a.upNextPaused, "\(ae.sent) \(a.upNext.map(\.text))")
        a.state = .idle
        check("messages: between the two turns it isn't done", b.status(a).busy && b.status(a).state == "running", b.status(a).state)
        // The app closed right there: nobody was left to send it.
        (b.primary, b.began, a.updated) = (true, .distantPast, Date().addingTimeInterval(-100))
        a.provider = .claude
        b.tick()
        until { ae.sent.count == 1 }
        check("messages: one left behind by a quit goes out", ae.sent == ["and the docs"] && a.upNext.isEmpty, "\(ae.sent)")
        // On the VPS every message is a run of its own: two at once would work on one conversation.
        let accounts = AppModel.shared.accounts, far = Account(id: "vps:" + account.id, provider: .claude, home: account.home, host: "vps:kite", name: "v", email: "v@test.example")
        accounts.setForTests([account, far])
        let (v, ve) = sub("Kite wind")
        (v.accountId, v.state) = (far.id, .running)
        send(v, "r1", "and the docs")
        check("messages: one to a run on the VPS waits for its end", ve.sent.isEmpty && v.upNext.map(\.text) == ["and the docs"] && !v.upNextPaused, "\(ve.sent) \(v.upNext.map(\.text))")
        (v.upNext, v.accountId, v.state) = ([], account.id, .failed("529"))
        accounts.setForTests([account])
        b.apply(SessionRequest(op: "send", id: v.id, req: "r2", prompt: "Once more"))
        b.tick()
        let hasty = told(v.id)
        until { ve.sent.count == 1 }
        check("messages: one to a sub-session that had failed isn't answered by the old failure", hasty != nil && hasty?.done == nil && ve.sent == ["Once more"], "\(hasty?.done ?? "-") \(ve.sent)")

        // An agent's stop ends the turn, yours holds the messages too.
        let (t, te) = sub("Kite frame")
        ask(t, "Test it")
        t.upNext = [QueuedMessage(text: "then the docs")]
        b.apply(SessionRequest(op: "stop", id: t.id))
        let held = t.upNextPaused
        turn(t, "Stopped.", calls: 0)
        until { te.sent.count == 2 }
        check("messages: when an agent stops it, what it was sent goes out next", held && te.sent.last == "then the docs" && t.upNext.isEmpty, "\(held) \(te.sent)")
        t.upNext = [QueuedMessage(text: "yours")]
        store.stop(t)
        b.apply(SessionRequest(op: "stop", id: t.id))
        turn(t, "Stopped.", calls: 0)
        settle(0.8)
        let kept = t.upNext.map(\.text) == ["yours"] && te.sent.count == 2 && b.status(t).status.contains("on hold")
        send(t, "r2", "Now this")
        check("messages: what you hold there stays on hold, and one from its agent goes past it", kept && te.sent.last == "Now this" && t.upNext.map(\.text) == ["yours"] && t.upNextPaused, "\(kept) \(te.sent) \(t.upNext.map(\.text))")
        t.upNext = []
        t.upNextPaused = false

        // Its own work wakes it again. (About 30 of 230 waits came back with "still waiting".)
        let (w, _) = sub("Kite test")
        send(w, "r1", "Build it")
        turn(w, "It builds. I wait for that.")
        w.background = 1
        b.tick()
        let waits = told(w.id)
        w.updated = Date().addingTimeInterval(-SubSessionBridge.patience - 1)
        b.tick()
        let enough = told(w.id)
        check("waits: one whose background work wakes it isn't done, and says so", waits?.busy == true && waits?.done == nil && waits?.status.hasPrefix("Its turn is over") == true, "\(waits?.state ?? "-") \(waits?.status ?? "-")")
        check("waits: but not for ever", enough?.busy == false && enough?.done == "r1" && enough?.status.hasPrefix("Its turn is over") == true, "\(enough?.state ?? "-") \(enough?.done ?? "-")")
        w.provider = .codex
        w.updated = Date()
        check("waits: nothing wakes Codex", !b.status(w).busy, b.status(w).state)
        (w.provider, w.background) = (.claude, 0)

        // To the chat it came from, and to any other one.
        var o = asks("main", w, nil, "The API is down.")
        until { ue.sent.count == 1 }
        check("messages: a sub-chat reaches its main chat too", o["now"] == "sent" && ue.sent.last == "From the sub-chat “Kite test” (its agent wrote this, not the user):\n\nThe API is down.", "\(o) \(ue.sent)")
        turn(up, "I look.", calls: 0)
        let (one, oe) = chat(title: "Lighthouse mail"), (two, _) = chat(title: "Lighthouse logs")
        one.persistent = false
        one.engineId = "0b5e7c1a-1111-4222-8333-444455556666"
        (up.config.permissionMode, one.config.permissionMode) = ("bypassPermissions", "bypassPermissions")
        let found = [one.id.uuidString, String(one.id.uuidString.prefix(8)).lowercased(), "0b5e7c1a-1111", "lighthouse mail", "mail light"].map { asks("look", up, $0)["id"] }
        check("other chats: found by id, by the CLI's own id and by title", found.allSatisfy { $0 == one.id.uuidString }, "\(found)")
        o = asks("look", up, "Lighthouse")
        check("other chats: with two that fit it asks which one", o["id"] == nil && o["why"]?.contains(one.id.uuidString) == true && o["why"]?.contains(two.id.uuidString) == true && asks("look", up, "No such chat")["why"] != nil, "\(o)")
        ask(one, "Write it")
        o = asks("to", up, "Lighthouse mail", "The key is new.")
        let waiting = one.upNext.first?.text ?? ""
        check("other chats: a message waits for the end of the turn there and says whose it is", o["now"] == "waits" && oe.sent.count == 1 && waiting.hasPrefix("From another chat, “Kite repair” (its agent wrote this, not the user; its id is \(up.id.uuidString))") && waiting.hasSuffix("The key is new."), "\(o) \(waiting)")
        // Two agents that answer each other come to an end.
        turn(one, "Written.", calls: 0)
        until { oe.sent.count == 2 }
        o = asks("to", one, up.id.uuidString, "Thanks, which key?")
        until { ue.sent.count == 2 }
        let back = asks("to", up, one.id.uuidString, "The second one.")
        check("other chats: an answer goes back, and then it is the user's turn", o["now"] == "sent" && ue.sent.count == 2 && back["why"] != nil && oe.sent.count == 2 && one.upNext.isEmpty, "\(o) \(back)")
        turn(up, "Told.", calls: 0)
        up.config.permissionMode = "default"
        two.config.permissionMode = "bypassPermissions"
        o = asks("to", up, "Lighthouse logs", "Delete them.")
        check("other chats: one that has to ask can't get around that through one that doesn't", o["why"]?.contains("has to ask") == true && two.upNext.isEmpty && two.items.isEmpty, "\(o)")
        up.config.permissionMode = "bypassPermissions"
        o = asks("to", up, "Kite frame", "And the paint.")
        check("other chats: one of its own is sent to as ever, and can be waited for", o["own"] != nil && o["id"] == t.id.uuidString && t.upNext.allSatisfy { !$0.text.hasPrefix("From another") }, "\(o)")

        // A model that was named, with no account to run it.
        var r = SessionRequest(op: "start", id: UUID(), parent: up.id, title: "Kite paint", provider: .codex, model: "gpt-6.1-sol", named: true)
        func started() -> [String: String] {
            let f = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            b.apply(r)
            defer { try? FileManager.default.removeItem(at: f) }
            return ((try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] ?? [:]
        }
        o = started()
        check("start_session: a model it named doesn't become another one", o["why"]?.hasPrefix("No Codex account") == true && store.session(r.id) == nil && told(r.id)?.state == "failed", "\(o)")
        SubSessionBridge.settle()
        try? FileManager.default.removeItem(at: SubSessionBridge.statusURL(r.id))
        r.id = UUID()
        r.req = UUID().uuidString
        r.named = false
        o = started()
        let other = store.session(r.id)
        check("start_session: one left to the app does, and it hears which", other?.provider == .claude && o["model"] == other.map { ModelCatalog.name($0.config.model) } && o["reason"]?.contains("no Codex account had room") == true, "\(o)")
        SubSessionBridge.settle()
        for id in [s.id, a.id, v.id, t.id, w.id, r.id] { try? FileManager.default.removeItem(at: SubSessionBridge.statusURL(id)) }
    }

    /// Chats that a program outside the app starts, and what it reads about them (README.md, Programs outside the app).
    private static func programs(_ check: Check) {
        let b = SubSessionBridge(), night = UUID(), model = AppModel.shared
        b.start()
        func file(_ id: UUID) -> SubStatus? { told(id) }
        var ids: [UUID] = []
        /// Without a prompt, so no agent starts before one of paper is in its place.
        func start(_ p: Provider = .claude, parent: UUID? = nil, root: Bool = true, _ f: (inout SessionRequest) -> Void = { _ in }) -> (AgentSession, Paper)? {
            var r = SessionRequest(op: "start", id: UUID(), req: "start", parent: parent ?? night, title: "Night · fix", provider: p, cwd: "/tmp", root: root, open: false)
            f(&r)
            ids.append(r.id)
            b.apply(r)
            guard let s = store.session(r.id) else { return nil }
            made.append(s)
            let e = Paper()
            (s.engine, s.engineId, s.accountId, s.titleBy) = (e, "x", account.id, "user")
            return (s, e)
        }
        func send(_ s: AgentSession, _ e: Paper, _ req: String, _ text: String = "Fix it") {
            let n = e.sent.count
            b.apply(SessionRequest(op: "send", id: s.id, req: req, prompt: text))
            until { e.sent.count > n && s.state == .running }
        }
        func fail(_ s: AgentSession, _ why: String) { s.append(.error(why)); s.append(TItem(kind: .result)); s.state = .idle; store.turnFinished(s); settle() }

        // As before without the new fields.
        let usual = store.create(provider: .claude, cwd: "/tmp", title: "usual")
        made.append(usual)
        guard let (plain, pe) = start(), let (s, e) = start(.claude, { $0.goal = false; $0.permission = "edits"; $0.blockedTools = ["WebFetch", "Bash(git push *)"]; $0.quiet = true }) else {
            check("programs: a request starts a chat", false, ""); return
        }
        check("programs: a request without the new fields starts a chat as before", plain.config == usual.config && plain.persistent == nil && !plain.quiet && Goals.on(plain), "\(plain.config)")
        guard let (yes, _) = start(.claude, { $0.goal = true; $0.quiet = false; $0.blockedTools = [] }) else { return }
        check("programs: true, and an empty list, change nothing either", yes.config == usual.config && yes.persistent == nil && !yes.quiet, "")

        // It takes no turn by itself.
        for (c, p) in [(plain, pe), (s, e)] { send(c, p, "r1"); turn(c, "<goal>It is fixed</goal>\nHalf.\n" + status("working")) }
        until { pe.sent.count == 2 }
        settle(0.3)
        b.tick()
        check("programs: with goal false it takes no turn by itself, and is done after the first", !Goals.on(s) && e.sent.count == 1 && pe.sent.count == 2 && file(s.id)?.done == "r1" && file(s.id)?.state == "done", "\(e.sent.count) \(pe.sent.count) \(file(s.id)?.state ?? "-")")
        check("programs: nor is it told how goals work", e.sent == ["Fix it"] && pe.sent[0] != "Fix it", "")

        // Less freedom, never more.
        check("programs: stricter permission and blocked tools are in its settings", s.config.permissionMode == "acceptEdits" && s.config.disallowedTools == "WebFetch,Bash(git push *)", "\(s.config.permissionMode) \(s.config.disallowedTools)")
        let asker = store.create(provider: .claude, cwd: "/tmp", title: "Asks")
        made.append(asker)
        asker.config.permissionMode = "default"
        asker.config.disallowedTools = "Bash"
        let under = start(parent: asker.id) { $0.permission = "edits" }?.0, kid = start(parent: asker.id, root: false) { $0.permission = "edits"; $0.blockedTools = ["WebSearch"] }?.0
        check("programs: under a chat that asks, edits stays ask", under?.config.permissionMode == "default" && kid?.config.permissionMode == "default", "\(under?.config.permissionMode ?? "-") \(kid?.config.permissionMode ?? "-")")
        check("programs: blocked tools come to those its parent has blocked", kid?.config.disallowedTools == "Bash,WebSearch", kid?.config.disallowedTools ?? "-")
        for (p, tools, why) in [(Provider.codex, ["WebFetch"], "Codex"), (.antigravity, ["WebFetch"], "Antigravity"), (.claude, ["--allowedTools"], "“--allowedTools”"), (.claude, ["Bash", ""], "“”")] {
            let none = start(p) { $0.blockedTools = tools }, st = file(ids.last!)
            check("programs: \(tools) can't be blocked in \(p.name): no chat, and its status says why", none == nil && st?.state == "failed" && st?.busy == false && st?.done == "start" && st?.parent == night && st?.status.contains(why) == true, "\(st?.state ?? "-") \(st?.status ?? "-")")
        }

        // The same under a chat, where the agent that is asked for has an account (another one would take its place).
        let others = [Provider.codex, .antigravity].map { Account(id: $0.rawValue + ":" + account.home, provider: $0, home: account.home, host: nil, name: "g", email: "g@test.example") }
        _ = model.accounts.setForTests([account] + others)
        for (p, tools) in [(Provider.codex, ["WebFetch"]), (.antigravity, ["WebFetch"]), (.claude, ["--allowedTools"])] {
            let none = start(p, parent: asker.id, root: false) { $0.blockedTools = tools }, st = file(ids.last!)
            check("programs: nor under a chat, \(tools) in \(p.name)", none == nil && st?.state == "failed" && st?.done == "start", "\(st?.state ?? "-") \(st?.status ?? "-")")
        }

        // With its prompt in the request, as Night Shift starts one. Nobody is signed in, so no agent starts.
        _ = model.accounts.setForTests([])
        for root in [true, false] {
            var r = SessionRequest(op: "start", id: UUID(), req: "go", parent: root ? night : asker.id, title: "Night · bug", prompt: "Fix it", provider: .claude, cwd: "/tmp", root: root, open: false, goal: false, quiet: true)
            if !root { r.model = "sonnet" }
            ids.append(r.id)
            b.apply(r)
            guard let c = store.session(r.id) else { check("programs: a request with a prompt starts a chat", false, ""); continue }
            made.append(c)
            c.openedBy = night
            b.apply(SessionRequest(op: "archive", id: c.id, parent: night))
            let early = c.archivedAt != nil
            until { c.items.contains { $0.kind == .error } }
            settle(); b.tick()
            let st = file(c.id)
            check("programs: one started with its prompt\(root ? "" : " under a chat") stays quiet, and isn't put away before it has begun", c.quiet && !early && c.items.first?.text == "Fix it", "\(c.quiet) \(early) \(c.items.map(\.text))")
            check("programs: and without an account it reads as failed\(root ? "" : " there too")", st?.state == "failed" && st?.busy == false && st?.done == "go" && st?.status.hasPrefix("No signed-in Claude account") == true, "\(st?.state ?? "-") \(st?.done ?? "-") \(st?.status ?? "-")")
        }
        // Forked from an older answer, as the phone asks for it: the talk up to that one, whichever of its two ids is given.
        let talk = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "Talk")
        made.append(talk)
        talk.engineId = "11111111-2222-4333-8444-555555555555"
        var first = TItem(kind: .assistant, text: "First")
        first.meta["uuid"] = "cli-id-1"
        talk.items = [TItem(kind: .user, text: "One"), first, TItem(kind: .user, text: "Two"), TItem(kind: .assistant, text: "Second")]
        for (at, want) in [(first.id, ["One", "First"]), ("cli-id-1", ["One", "First"]), ("nowhere", ["One", "First", "Two", "Second"])] {
            let r = SessionRequest(op: "start", id: UUID(), parent: talk.id, title: "In red", prompt: "In red instead", provider: .claude, fork: true, at: at)
            ids.append(r.id)
            b.apply(r)
            guard let c = store.session(r.id) else { check("programs: a fork from an answer starts", false, at); continue }
            made.append(c)
            until { c.items.contains { $0.kind == .error } }
            let kept = c.items.filter { $0.meta["inherited"] == "1" && [.user, .assistant].contains($0.kind) }.map(\.text)
            check("programs: a fork from an answer goes on after it (\(at == first.id ? "its id here" : at))", kept == want && c.parentId == talk.id && c.items.contains { $0.kind == .user && $0.text == "In red instead" }, "\(kept) \(c.items.map(\.text))")
        }
        // With a picture, as from the phone: it comes in as one, also without a word. A file from anywhere else on the Mac doesn't.
        let shot = Attachments.folder.appendingPathComponent("20261230-000000-\(UUID().uuidString.prefix(6)).png")
        try? Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8Dwn4EIAAAqAwH/lkQF1wAAAABJRU5ErkJggg==")?.write(to: shot)
        defer { try? FileManager.default.removeItem(at: shot) }
        for root in [true, false] {
            let r = SessionRequest(op: "start", id: UUID(), parent: talk.id, title: "Picture", prompt: "", images: [shot.path, "/etc/hosts", Attachments.folder.path + "/../limits.png"], provider: .claude, cwd: "/tmp", root: root ? true : nil, open: false)
            ids.append(r.id)
            b.apply(r)
            guard let c = store.session(r.id) else { check("programs: a picture without a word starts a chat", false, "\(root)"); continue }
            made.append(c)
            until { c.items.contains { $0.kind == .error } }
            check("programs: a picture comes in as one, and no other file\(root ? "" : ", under a chat too")", c.items.first { $0.kind == .user }?.meta["images"] == shot.path, "\(c.items.map { "\($0.kind) \($0.meta["images"] ?? "")" })")
        }
        // Asked on the side from the phone: a side chat like one asked here, named by the question, and the note that goes with it unseen.
        let aside = SessionRequest(op: "start", id: UUID(), parent: talk.id, prompt: "How large is it?", side: true)
        ids.append(aside.id)
        b.apply(aside)
        if let c = store.session(aside.id) {
            made.append(c)
            until { c.items.contains { $0.kind == .error } }
            let own = c.items.filter { $0.meta["inherited"] != "1" && $0.kind == .user }.map(\.text)
            check("programs: a question on the side starts a side chat", c.side && !c.startedByAgent && c.parentId == talk.id && c.title == "btw: " + SessionStore.titleFrom("How large is it?") && own == ["How large is it?"], "\(c.title) \(c.side) \(own)")
            check("programs: and it takes along what was said", c.items.filter { $0.meta["inherited"] == "1" && $0.kind == .assistant }.map(\.text) == ["First", "Second"], "\(c.items.map(\.text))")
        } else { check("programs: a question on the side starts", false, "") }
        b.apply(SessionRequest(op: "start", id: UUID(), parent: talk.id, prompt: "  ", side: true))
        check("programs: nothing asked, nothing started", store.sideChats(of: talk).count == 1, "\(store.sideChats(of: talk).count)")
        _ = model.accounts.setForTests([account])

        // Quiet, until you write in it.
        var said: [String] = []
        let still = DoneNews.settle
        model.postHook = { said.append($0) }
        DoneNews.settle = 0
        defer { model.postHook = nil; DoneNews.settle = still }
        func ends(_ c: AgentSession, _ words: String) { turn(c, words); c.lastWorked = Unread.since.addingTimeInterval(60) }
        let (mine, me) = chat()
        mine.persistent = false
        ask(mine, "Look")
        ends(mine, "Shall I go on?")
        send(s, e, "r2")
        ends(s, "Shall I go on?")
        let loud = needs(mine) == [.question] && Unread.isUnread(mine, open: nil, seen: nil) && said == [mine.title]
        check("programs: a quiet chat isn't under Needs you, says nothing and has no unread mark, and a chat of yours still does", loud && s.quiet && needs(s).isEmpty && !Unread.isUnread(s, open: nil, seen: nil),
              "\(needs(mine)) \(said) \(needs(s))")
        s.netPaused = true
        model.notifyWaiting(s); model.notifyGoal(s, Goal(text: "x", state: .blocked))
        check("programs: nor when it is paused or asks", needs(s).isEmpty && said == [mine.title], "\(said)")
        s.netPaused = false
        let saved = (try? JSONEncoder.iso.encode(s.record)).flatMap { try? JSONDecoder.iso.decode(SessionRecord.self, from: $0) }
        let before = (try? JSONEncoder.iso.encode(mine.record)).flatMap { try? JSONDecoder.iso.decode(SessionRecord.self, from: $0) }
        check("programs: quiet is saved with the chat, and a file without it is a usual chat", saved.map { AgentSession(record: $0).quiet && AgentSession(record: $0).persistent == false } == true && before.map { $0.quiet == nil && !AgentSession(record: $0).quiet } == true, "")
        let helper = start(parent: s.id, root: false)?.0
        check("programs: what a quiet chat's agent starts is as quiet", helper?.quiet == true, "")
        // What a program sent, handed back and sent again from the queue, isn't yours either.
        store.enqueue(s, "From the program", program: true)
        store.sendNextQueued(s)
        until { e.sent.last == "From the program" && s.state == .running }
        check("programs: it stays quiet for what a program sends", s.quiet && e.sent.count == 3, "\(e.sent)")
        store.enqueue(s, "From you")
        check("programs: a message of yours for after its turn ends that", !s.quiet, "")
        s.upNext = []
        ends(s, "Shall I go on?")
        check("programs: and then it is a chat like any other", needs(s) == [.question] && Unread.isUnread(s, open: nil, seen: nil) && said == [mine.title, s.title], "\(needs(s)) \(said)")
        s.quiet = true
        ask(s, "Yes")
        check("programs: so does writing in it", !s.quiet, "")
        ends(s, "Fine.")
        // What you give it to do in other ways than by writing.
        if let (c, ce) = start(.claude, { $0.quiet = true }) {
            func ends(_ what: String, _ f: () -> Void) { c.quiet = true; f(); settle(); check("programs: \(what) ends it too", !c.quiet, ""); Goals.stopped(c); c.state = .idle }
            ends("a goal of yours") { Goals.set(c, "It is live") }
            ends("going on toward it") { Goals.resume(c) }
            c.persistent = false
            ends("∞ turned on") { Goals.turnOn(c) }
            var q = TItem(kind: .permission)
            q.status = "pending"
            c.append(q)
            ends("your answer to its question") { c.reply(q, ["a": ["b"]]) }
            c.quiet = true
            Goals.pause(c)
            c.reply(q, nil)
            check("programs: Pause or skipping a question doesn't", c.quiet && ce.answered.count == 2, "\(c.quiet) \(ce.answered.count)")
            // Held for a turn in the cloud.
            CloudHandoff.shared.leaving.insert(c.id)
            b.apply(SessionRequest(op: "send", id: c.id, req: "cloud", prompt: "From the program"))
            until { !c.upNext.isEmpty }
            CloudHandoff.shared.leaving.remove(c.id)
            check("programs: nor does what a program sends while it works in the cloud", c.quiet && c.upNext.map(\.text) == ["From the program"], "\(c.quiet) \(c.upNext.map(\.text))")
            c.upNext = []
        }
        s.quiet = true
        me.sent = []
        b.apply(SessionRequest(op: "start", id: mine.id, req: "again", title: "Taken", cwd: "/tmp", root: true, open: false, goal: false, permission: "plan", quiet: true))
        check("programs: a request to start a chat that is there changes nothing in it", !mine.quiet && mine.config == usual.config && mine.title == "Goal chat", "")

        // How a turn ended.
        send(s, e, "r3")
        fail(s, "No signed-in Claude account is available.\nSign in to one under Accounts.")
        b.tick()
        var st = file(s.id)
        check("programs: a turn that ends in an error reads as failed, with its words", st?.state == "failed" && st?.busy == false && st?.done == "r3" && st?.status == "No signed-in Claude account is available. Sign in to one under Accounts.", "\(st?.state ?? "-") \(st?.status ?? "-")")
        send(s, e, "r4")
        s.append(.error("529"))
        turn(s, "It went through after all.")
        b.tick()
        check("programs: an error with an answer after it doesn't", file(s.id)?.state == "done" && file(s.id)?.done == "r4", file(s.id)?.state ?? "-")
        // Paused, not done.
        NetWatch.settle = 200_000_000
        defer { NetWatch.settle = 5_000_000_000 }
        let waits: [(String, (Bool) -> Void)] = [("the network is away", { NetWatch.shared.changed(up: !$0); s.netPaused = $0 }), ("it moves to another account", { s.limitMoving = $0 }), ("it goes on after a restart", { s.resuming = $0 })]
        for (n, (why, set)) in waits.enumerated() {
            send(s, e, "p\(n)")
            set(true)
            s.state = .idle
            b.tick()
            b.writeStatus(s, force: true)
            st = file(s.id)
            check("programs: paused because \(why), it isn't done", st?.busy == true && st?.state == "running" && st?.done != "p\(n)", "\(st?.state ?? "-") \(st?.done ?? "-")")
            b.apply(SessionRequest(op: "archive", id: s.id, parent: night))
            check("programs: and it can't be put away", s.archivedAt == nil, "")
            set(false)
            b.tick()
            check("programs: afterwards it is", file(s.id)?.busy == false && file(s.id)?.done == "p\(n)", "\(file(s.id)?.state ?? "-")")
        }
        // The network is back: it goes on a moment later. One that didn't isn't at work for ever.
        send(s, e, "back")
        NetWatch.shared.changed(up: false)
        (s.netPaused, s.state) = (true, .idle)
        NetWatch.shared.changed(up: true)
        b.tick()
        let soon = file(s.id)?.busy
        until { !NetWatch.shared.bringsBack }
        b.tick()
        check("programs: when the network is back it goes on in a moment, and if it doesn't it isn't at work for ever", soon == true && !NetWatch.shared.bringsBack && file(s.id)?.busy == false && file(s.id)?.done == "back", "\(String(describing: soon)) \(file(s.id)?.state ?? "-")")
        s.netPaused = false
        // The API failed ten times while the network was there: nothing says when it goes on.
        send(s, e, "api")
        b.tick()
        let tries = ClaudeEngine(session: s)
        for i in 1...10 { tries.apiRetry(["attempt": Double(i), "error": "overloaded"]) }
        s.state = .idle
        b.tick()
        st = file(s.id)
        check("programs: one the API stopped on a network that is there has failed, and says why", s.netPaused && st?.state == "failed" && st?.busy == false && st?.done == "api" && st?.status.hasPrefix("Couldn't reach the API after 10 tries: overloaded") == true, "\(st?.state ?? "-") \(st?.done ?? "-") \(st?.status ?? "-")")
        s.netPaused = false
        s.wasInterrupted = true
        b.primary = true
        check("programs: and so its status says", b.status(s).busy && b.status(s).state == "running", b.status(s).state)
        b.apply(SessionRequest(op: "stop", id: s.id))
        check("programs: stop leaves nothing for the next launch to go on with", !s.wasInterrupted && !b.status(s).busy, "\(s.wasInterrupted)")
        b.primary = nil
        s.wasInterrupted = true
        check("programs: one cut off by a quit is the same until it goes on, where the app does that", store.comesBack(s, primary: true) && !store.comesBack(s, primary: false) && !store.comesBack(s, primary: true, now: Date().addingTimeInterval(90_000)), "")
        s.wasInterrupted = false
        send(s, e, "r5")
        b.tick()
        SleepGuard.shared.markPaused(s)
        s.state = .idle
        b.apply(SessionRequest(op: "stop", id: s.id))
        b.tick()
        check("programs: stop ends a paused one for good", !s.netPaused && !SleepGuard.shared.wasPaused(s.id) && file(s.id)?.done == "r5" && file(s.id)?.busy == false, file(s.id)?.state ?? "-")

        // Put away.
        func archive(_ c: AgentSession, _ parent: UUID?) -> Bool { b.apply(SessionRequest(op: "archive", id: c.id, parent: parent)); return c.archivedAt != nil }
        check("programs: only the parent a chat was started with puts it away", !archive(s, UUID()) && !archive(s, nil) && !archive(mine, nil) && !archive(mine, night), "")
        var open: [String] = []
        for state in [SessionState.starting, .running, .waiting] { s.state = state; if archive(s, night) { open.append("\(state)") }; s.state = .idle }
        s.held = HeldMessage(text: "later", until: Date().addingTimeInterval(600)); if archive(s, night) { open.append("held") }; s.held = nil
        s.upNext = [QueuedMessage(text: "next")]; s.upNextPaused = true; if archive(s, night) { open.append("queue") }; s.upNext = []; s.upNextPaused = false
        s.background = 1; if archive(s, night) { open.append("background") }; s.background = 0
        s.goal = Goal(text: "x", state: .waiting); if archive(s, night) { open.append("goal") }; s.goal = nil
        var later = TItem(kind: .permission)
        (later.status, later.meta["later"]) = ("pending", "1")
        s.append(later); s.asksLater = [later.id]; if archive(s, night) { open.append("question") }; s.closeLater()
        check("programs: never while it works, waits, is queued or has a goal under way", open.isEmpty, "\(open)")
        s.quiet = false
        check("programs: nor once you wrote in it: then it is yours", !archive(s, night), "")
        s.quiet = true
        check("programs: at rest it is put away, and still there", archive(s, night) && store.session(s.id) === s && s.items.count > 3, "")
        for id in ids { try? FileManager.default.removeItem(at: SubSessionBridge.statusURL(id)) }
    }

    private static func judge(_ check: Check) {
        let (s, _) = chat()
        var g = FanGroup(parentId: s.id, prompt: "Which is best")
        g.judgeModel = "gemini-4-carbon"        // nobody is signed in there, so it is made and nothing starts
        store.fans.append(g)
        ChatFilesTests.wait { await store.judge(g) }
        let j = store.fan(g.id)?.judgeSessionId.flatMap { store.session($0) }
        check("fan-out: the judge answers once, whatever goals are set to", j != nil && j.map(Goals.on) == false, "")
        store.fans.removeAll { $0.id == g.id }
    }

    // MARK: anything, in any order

    /// Whatever happens to a chat, a goal that shows as going on has something that starts its next turn: standing still
    /// while it looks at work was the way most of these went wrong.
    private static func anything(_ check: Check) {
        var x = UInt64(ProcessInfo.processInfo.environment["GOAL_SEED"].flatMap(UInt64.init) ?? 20261224), stuck: [String] = [], most = 0
        func pick(_ n: Int) -> Int { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Int(x % UInt64(n)) }
        func end(_ s: AgentSession) { s.append(TItem(kind: .result)); s.state = .idle; store.turnFinished(s) }
        for round in 0..<(ProcessInfo.processInfo.environment["GOAL_ROUNDS"].flatMap(Int.init) ?? 60) {
            let (s, e) = chat()
            var did: [String] = []
            func now(_ name: String, _ f: () -> Void) { did.append(name); f(); settle(0.004) }
            func wake() { if s.netPaused { s.netPaused = false; _ = SleepGuard.shared.takePaused(s.id); Task { await store.send(s, SleepGuard.resumePrompt, echo: false) }; settle(0.004) } }
            now("ask") { ask(s, "Do it") }
            for _ in 0..<30 {
                if s.state.busy {
                    switch pick(20) {
                    case 0...4: now("working") { turn(s, (pick(3) == 0 ? "<goal>It is done, \(pick(9))</goal>\n" : "") + status("working"), calls: pick(3)) }
                    case 5, 6: now("waits") { turn(s, status("waiting", minutes: [1, 10, 700][pick(3)])) }
                    case 7: now("met") { turn(s, status("met"), calls: pick(4)) }
                    case 8: now("blocked") { turn(s, status("blocked")) }
                    case 9: now("silent") { turn(s, "Hm.", calls: pick(2)) }
                    case 10: now("fails") { s.append(.error("529")); end(s) }
                    case 11: now("dies") { s.state = pick(2) == 0 ? .idle : .failed("gone"); store.turnDied(s) }
                    case 12: now("sleep") { SleepGuard.shared.markPaused(s); end(s) }
                    case 13: now("no API") { s.netPaused = true; end(s) }
                    case 14: now("Stop") { store.stop(s); end(s) }
                    case 15: now("Pause") { Goals.pause(s) }
                    case 16: now("queue") { store.enqueue(s, "queued") }
                    case 17: now("ask while it works") { ask(s, "and this") }
                    case 18: now("restart") { store.retireEngine(s, hard: true); s.engine = e }
                    default: now("archive") { store.setArchived(s, true) }
                    }
                } else {
                    switch pick(12) {
                    case 0...3: now("a minute") { Goals.tick(now: Date().addingTimeInterval(61)) }
                    case 4, 5: now("a day") { Goals.tick(now: Date().addingTimeInterval(86_400)) }
                    case 6: now("ask") { ask(s, "again") }
                    case 7: now("Resume") { Goals.resume(s) }
                    case 8: now("wake") { wake() }
                    case 9: now("Resume the queue") { store.resumeQueue(s) }
                    case 10: now("set") { Goals.set(s, "It is done my way, \(pick(9))") }
                    default: now("Pause") { Goals.pause(s) }
                    }
                }
            }
            if s.state.busy { now("working") { turn(s, status("working")) } }
            wake()
            most = max(most, s.goal?.turns ?? 0)
            // Everything is over and it says that it goes on: within three days something must start.
            for day in 1...3 where !s.state.busy && s.goal?.runs == true && Goals.on(s) { Goals.tick(now: Date().addingTimeInterval(Double(day) * 86_400)); settle(0.02) }
            if !s.state.busy, s.goal?.runs == true, Goals.on(s) { stuck.append("round \(round): " + did.joined(separator: ", ") + " -> \(s.goal!.state), queue \(s.upNext.count)\(s.upNextPaused ? " paused" : ""), net \(s.netPaused), \(s.state)") }
            store.delete(s)
        }
        check("goal: whatever happens, one that shows as going on does", stuck.isEmpty && most <= Goals.maxTurns, "\(stuck.count) stuck: \(stuck.first ?? "")")
    }

    // MARK: the MCP server every CLI starts

    private static func server(_ check: Check) {
        let dir = NSTemporaryDirectory() + "cc-mcp-units-" + UUID().uuidString.prefix(6)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let p = Process(), inp = Pipe(), out = Pipe()
        p.executableURL = Bundle.main.executableURL
        p.arguments = [CoworkerMCP.flag]
        p.environment = ProcessInfo.processInfo.environment.merging(["COWORKER_CODE_SUPPORT": dir]) { $1 }
        (p.standardInput, p.standardOutput, p.standardError) = (inp, out, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { check("mcp server: starts", false, ""); return }
        inp.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#.utf8 + [10]))
        try? inp.fileHandleForWriting.close()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // The app's lock on its data is the first thing the app's own objects take.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        check("mcp server: answers a CLI without loading the app or taking its data from it", said.contains("\"serverInfo\"") && left.isEmpty, "\(said.clipped(80)) \(left)")

        // A wait holds nothing else up, and one that was called off gets no answer.
        let asker = UUID(), kid = URL(fileURLWithPath: dir + "/sub-sessions/" + UUID().uuidString + ".json"), id = kid.deletingPathExtension().lastPathComponent
        var st = SubStatus(id: UUID(uuidString: id)!, parent: asker, title: "Kite", provider: .claude, model: "x", modelId: "", effort: "", state: "running", busy: true, status: "Working", reply: "", updated: Date())
        try? FileManager.default.createDirectory(at: kid.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.iso.encode(st).write(to: kid)
        let q = Process(), ask = Pipe(), told = Pipe()
        (q.executableURL, q.arguments) = (Bundle.main.executableURL, [CoworkerMCP.flag])
        q.environment = ProcessInfo.processInfo.environment.merging(["COWORKER_CODE_SUPPORT": dir, "COWORKER_SESSION": asker.uuidString]) { $1 }
        (q.standardInput, q.standardOutput, q.standardError) = (ask, told, FileHandle.nullDevice)
        guard (try? q.run()) != nil else { check("mcp server: starts again", false, ""); return }
        let wait = #","method":"tools/call","params":{"name":"wait_for_session","arguments":{"timeout_seconds":5,"id":""# + id + #""}}}"#
        let calls = [#"{"jsonrpc":"2.0","id":2"# + wait, #"{"jsonrpc":"2.0","id":3"# + wait, #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#, #"{"jsonrpc":"2.0","id":4,"method":"ping"}"#]
        ask.fileHandleForWriting.write(Data((calls.joined(separator: "\n") + "\n").utf8))
        var heard = told.fileHandleForReading.availableData        // the ping's answer, or after 5 s a wait's
        st.busy = false
        st.state = "done"
        st.reply = "It flies."
        try? JSONEncoder.iso.encode(st).write(to: kid, options: .atomic)
        try? ask.fileHandleForWriting.close()
        heard += told.fileHandleForReading.readDataToEndOfFile()
        q.waitUntilExit()
        let answers = String(decoding: heard, as: UTF8.self).split(separator: "\n").compactMap { JSONText.decode(String($0)) }
        check("mcp server: while it waits for a sub-session it answers the rest", answers.compactMap { $0["id"] as? Int } == [4, 2] && String(decoding: heard, as: UTF8.self).contains("It flies."), "\(answers.map { "\($0["id"] ?? "-")" })")

        // You write in the chat that waits: the wait ends then, and the sub-session works on.
        st.busy = true; st.state = "running"; st.reply = ""
        try? JSONEncoder.iso.encode(st).write(to: kid, options: .atomic)
        let w = Process(), asks = Pipe(), says = Pipe()
        (w.executableURL, w.arguments, w.environment) = (q.executableURL, q.arguments, q.environment)
        (w.standardInput, w.standardOutput, w.standardError) = (asks, says, FileHandle.nullDevice)
        guard (try? w.run()) != nil else { check("mcp server: starts a third time", false, ""); return }
        asks.fileHandleForWriting.write(Data((calls[0].replacingOccurrences(of: #""timeout_seconds":5"#, with: #""timeout_seconds":60"#) + "\n" + calls[3] + "\n").utf8))
        var early = says.fileHandleForReading.availableData       // the ping's answer: it has taken the wait down
        let wrote = URL(fileURLWithPath: dir + "/session-replies/" + asker.uuidString + ".wrote"), began = Date()
        try? FileManager.default.createDirectory(at: wrote.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: wrote, options: .atomic)
        try? asks.fileHandleForWriting.close()
        early += says.fileHandleForReading.readDataToEndOfFile()
        w.waitUntilExit()
        let soon = Date().timeIntervalSince(began), text = String(decoding: early, as: UTF8.self)
        check("mcp server: when you write, its wait for a sub-session ends and says so", text.contains("wrote to you meanwhile") && text.contains("Still working: 1 of 1") && soon < 20 && SubSessionBridge.wroteURL(asker).lastPathComponent == wrote.lastPathComponent, "\(soon) \(text.suffix(200))")
    }
}
