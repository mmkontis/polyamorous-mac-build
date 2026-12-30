import Foundation

/// Checks of AutoContinue.swift: what a chat at a usage limit says, the checkbox, and Continue all. Run by LimitSwitchTests with its
/// accounts and its recorded limit; an agent of paper takes what is sent, so no CLI starts.
@MainActor
enum AutoContinueTests {
    static func checks(_ check: (String, Bool, String) -> Void, store: SessionStore, usage: UsageMonitor, full: Account, roomy: Account, low: Account,
                       reset: () -> Void, session: (Account, Bool) -> (AgentSession, ClaudeEngine), recorded: [String]) {
        let d = UserDefaults.standard, was = SessionStore.autoContinues, gap = SessionStore.betweenChats, pause = Goals.pause
        d.removeObject(forKey: Prefs.goOnAfterLimit)
        check("auto-continue: ticked from the start", SessionStore.autoContinues, "")
        (SessionStore.betweenChats, Goals.pause) = (0, 0)
        defer {
            if was { d.removeObject(forKey: Prefs.goOnAfterLimit) } else { d.set(false, forKey: Prefs.goOnAfterLimit) }
            (SessionStore.betweenChats, Goals.pause) = (gap, pause)
        }
        let now = Date()
        var made: [AgentSession] = []
        defer { for s in made { store.delete(s) } }
        func out(_ a: Account, _ t: TimeInterval) { usage.snapshots[a.id]?.limitedUntil = now.addingTimeInterval(t) }
        func near(_ a: Date?, _ t: TimeInterval) -> Bool { a.map { abs($0.timeIntervalSince(now) - t) < 8 } ?? false }
        /// Every account is out: the first is back in 45 minutes.
        func allOut() { reset(); out(full, 7200); out(roomy, 5400); out(low, 2700) }
        func settle() { ChatFilesTests.settle(0.08) }
        /// In the store, stopped at the recorded limit; `goal`: a chat that keeps going.
        func stopped(_ title: String, goal: Bool = false) -> AgentSession {
            let (s, e) = session(full, true)
            s.title = title
            store.sessions.append(s)
            made.append(s)
            s.persistent = goal
            if goal { s.goal = Goal(text: "It is live") }
            for l in recorded { e.replay(l) }
            return s
        }
        /// Takes what is sent. It stays on its account from here on: a move to a better one would end this agent and start a real one.
        func paper(_ s: AgentSession) -> GoalTests.Paper { let e = GoalTests.Paper(); s.engine = e; s.autoAccount = false; return e }

        // Ticked, as it is from the start: it goes on, and says so. (A chat with a goal said nothing.)
        allOut()
        check("auto-continue: on from the start", SessionStore.autoContinues, "")
        let a = stopped("Plain"), g = stopped("Goal", goal: true)
        // The recorded message names a reset of its own for the full account; the first one back is the low one, in 45 minutes.
        let free = store.roomAt(a, now: now)?.timeIntervalSince(now) ?? 0
        check("auto-continue: a chat at the limit says when it goes on", store.limitRest(a).map { $0.goesOn && near($0.at, free + 20) } == true && store.goesOnLater(a), "\(String(describing: store.limitRest(a)))")
        check("auto-continue: one with a goal says it too", g.held == nil && g.goal?.state == .waiting && store.limitRest(g).map { $0.goesOn && near($0.at, free + 20) } == true, "\(String(describing: store.limitRest(g))) \(String(describing: g.goal?.state))")
        check("keep awake: both keep the Mac awake until then", [a, g].allSatisfy { store.wakesItself($0) } && SleepGuard.needs(store).waiting >= 2, "\(SleepGuard.needs(store))")
        let again = AgentSession(record: g.record), plain = AgentSession(record: a.record)
        check("auto-continue: both still say it after a restart", store.limitRest(again) == store.limitRest(g) && store.limitRest(plain) == store.limitRest(a), "\(String(describing: store.limitRest(again)))")
        let head = try? JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(g.record(rows: false)))
        check("auto-continue: it is in the saved file", head?.atLimit != nil, "")

        // Unticked: those that wait stop waiting for the clock and wait for you.
        store.setAutoContinue(false, now: now)
        check("auto-continue off: chats that waited wait for you now", store.limitRest(a)?.goesOn == false && store.limitRest(g)?.goesOn == false && g.goal?.state == .paused && a.held?.paused == true && !store.goesOnLater(a),
              "\(String(describing: store.limitRest(a))) \(String(describing: g.goal?.state))")
        check("keep awake: with Auto-continue off neither does", ![a, g].contains { store.wakesItself($0) }, "\(SleepGuard.needs(store))")
        var (pa, pg) = (paper(a), paper(g))
        let later = now.addingTimeInterval(9 * 3600)
        reset()
        for _ in 0..<4 { store.tenSeconds(primary: true, now: later); settle() }
        check("auto-continue off: hours after the reset nothing has started", pa.sent.isEmpty && pg.sent.isEmpty && a.held != nil, "\(pa.sent) \(pg.sent)")
        allOut()
        let b = stopped("Stopped while off"), h = stopped("Goal while off", goal: true)
        check("auto-continue off: a chat that stops now waits for you", store.limitRest(b)?.goesOn == false && b.banner?.contains("waits for you") == true && b.held?.text == SessionStore.limitOverPrompt, "\(b.banner ?? "-")")
        check("auto-continue off: one with a goal too, once", store.limitRest(h)?.goesOn == false && h.held == nil && h.goal?.state == .paused, "\(String(describing: h.goal?.state)) \(String(describing: h.held))")
        store.limitHit(h, text: "You've hit your usage limit.")
        check("auto-continue off: told of the limit once more, it isn't held as well", h.held == nil && h.goal?.state == .paused, "\(String(describing: h.held))")

        // Ticked again: all four go on by the clock.
        store.setAutoContinue(true, now: now)
        check("auto-continue on again: every chat that waited for you goes on by itself", [a, g, b, h].allSatisfy { store.limitRest($0)?.goesOn == true && ($0.held?.until ?? $0.goal?.nextAt ?? now) > now } && b.banner?.contains("goes on by itself") == true, "\([a, g, b, h].map { String(describing: store.limitRest($0)) })")

        check("keep awake: ticked again, all four do", [a, g, b, h].allSatisfy { store.wakesItself($0) }, "\(SleepGuard.needs(store))")

        // Its reset comes: each goes on once, one after the other, and the notice is gone.
        reset()
        (pa, pg) = (paper(a), paper(g))
        let (pb, ph) = (paper(b), paper(h))
        store.tenSeconds(primary: true, now: later); settle()
        let first = [pa, pg, pb, ph].filter { !$0.sent.isEmpty }.count
        for _ in 0..<4 { store.tenSeconds(primary: true, now: later); settle() }
        check("auto-continue: after the reset each goes on, once", [pa, pg, pb, ph].allSatisfy { $0.sent.count == 1 } && pa.sent.first?.contains("There is room again") == true && pg.sent.first?.contains("It is live") == true, "\([pa, pg, pb, ph].map(\.sent.count))")
        check("auto-continue: not all in the same moment", first <= 2, "\(first)")
        check("auto-continue: at work, it says nothing of the limit", [a, g, b, h].allSatisfy { $0.atLimit == nil && $0.held == nil && store.limitRest($0) == nil }, "")
        for s in [a, g, b, h] { s.goal = nil; s.state = .idle }

        // Continue all: what stands still, and nothing else.
        allOut()
        store.setAutoContinue(false, now: now)
        let l1 = stopped("Limit"), l2 = stopped("Limit with goal", goal: true), gaveUp = stopped("Gave up", goal: true), mine = stopped("Stopped by me", goal: true)
        let asks = stopped("Needs an answer", goal: true), waits = stopped("Waits for a build", goal: true), old = stopped("Two weeks ago"), gone = stopped("Archived"), done = stopped("Done"), cut = stopped("Cut off")
        for s in [gaveUp, mine, asks, waits, done, cut] { (s.atLimit, s.held, s.banner) = (nil, nil, nil) }
        gaveUp.goal?.state = .paused; gaveUp.goal?.word = "3 turns in a row changed nothing"
        mine.goal?.state = .paused; mine.goal?.word = "You stopped it"
        asks.goal?.state = .blocked; asks.goal?.word = "Which logo?"
        waits.goal?.state = .waiting; waits.goal?.nextAt = now.addingTimeInterval(9000)
        old.updated = now.addingTimeInterval(-14 * 86_400)
        gone.archivedAt = now
        cut.wasInterrupted = true
        let ours = Set(made.map(\.id)), names = { (l: [AgentSession]) in l.filter { ours.contains($0.id) }.map(\.title).sorted() }
        check("continue all: takes the paused ones, not yours, not questions, not waits, not old ones", names(store.pausedChats) == ["Cut off", "Gave up", "Limit", "Limit with goal"], "\(names(store.pausedChats))")

        // No account has room: those at the limit go on when one has, though the checkbox is off.
        let papers = Dictionary(uniqueKeysWithValues: made.map { ($0.id, paper($0)) })
        func sent(_ s: AgentSession) -> Int { papers[s.id]?.sent.count ?? 0 }
        let back = store.roomAt(l1, now: now)?.timeIntervalSince(now) ?? 0
        store.continueAfterLimit(l1, now: now)
        check("continue: with no room yet it goes on at the reset, for this chat only", store.limitRest(l1)?.goesOn == true && back > 0 && near(l1.held?.until, back + 20) && store.limitRest(l2)?.goesOn == false && !SessionStore.autoContinues, "\(String(describing: store.limitRest(l1)))")
        store.setAutoContinue(false, now: now)
        store.sessions.first { $0 === l1 }?.held?.paused = true

        reset()
        let n = store.continueAll(now: now)
        for _ in 0..<8 { store.tenSeconds(primary: true, now: now.addingTimeInterval(1)); settle() }
        check("continue all: every paused chat goes on, once", n >= 4 && [l1, l2, gaveUp, cut].allSatisfy { sent($0) == 1 }, "\(n) \([l1, l2, gaveUp, cut].map(sent))")
        check("continue all: the others are left alone", [mine, asks, waits, old, gone, done].allSatisfy { sent($0) == 0 } && mine.goal?.word == "You stopped it", "\([mine, asks, waits, old, gone, done].map(sent))")
        check("continue all: nothing is paused then", names(store.pausedChats).isEmpty, "\(names(store.pausedChats))")
        for s in made { s.goal = nil; s.state = .idle }

        // The x: this chat only.
        allOut()
        store.setAutoContinue(true, now: now)
        let x = stopped("Leave me", goal: true), y = stopped("Leave me too"), z = stopped("Goes on")
        store.leaveAtLimit(x); store.leaveAtLimit(y)
        check("notice: its x leaves this chat as it is", [x, y].allSatisfy { store.limitRest($0) == nil && $0.held == nil } && x.goal?.state == .paused && store.limitRest(z)?.goesOn == true && !store.isPaused(x), "")

        // Another account got room before the reset: it may go on at once.
        check("notice: with every account out there is nothing to press", !store.isPaused(z), "")
        out(roomy, -60)
        check("notice: with room elsewhere it can go on now", store.isPaused(z) && store.roomAt(z, now: now) == nil, "")

        // The line: a dozen that wait for the same reset. One look of the app starts them all, each after the one before it.
        for s in made { (s.goal, s.held, s.atLimit, s.state) = (nil, nil, nil, .idle) }
        allOut()
        let many = (0..<12).map { stopped("Line \($0)", goal: $0 % 2 == 0) }, line = many.map(paper)
        func due() { for s in many { s.atLimit = now; if s.held != nil { s.held?.until = now } else { s.goal?.nextAt = now } } }
        func begun() -> Int { line.filter { !$0.sent.isEmpty }.count }
        due()
        store.lineOn = nil
        store.tenSeconds(primary: true, now: now.addingTimeInterval(1)); settle()
        check("line: at their time with every account still out, none starts only to hear the limit again", begun() == 0 && many.allSatisfy { ($0.held?.until ?? $0.goal?.nextAt ?? now) > now.addingTimeInterval(55) },
              "\(begun()) \(many.map { Int(($0.held?.until ?? $0.goal?.nextAt ?? now).timeIntervalSince(now)) })")
        reset()
        due()
        store.lineOn = nil
        store.tenSeconds(primary: true, now: now.addingTimeInterval(1)); settle()
        check("line: one starts, not one of each kind", begun() == 1, "\(begun())")
        let wait = SessionStore.lineGap, from = Date()
        SessionStore.lineGap = 0.05
        store.lineOn = nil
        store.tenSeconds(primary: true)
        while begun() < 12, Date().timeIntervalSince(from) < 8 { ChatFilesTests.settle(0.02) }
        let took = Date().timeIntervalSince(from)
        ChatFilesTests.settle(0.3)
        check("line: then the other eleven by themselves, each once, without ten seconds between two", line.allSatisfy { $0.sent.count == 1 } && took < 8, "\(line.map(\.sent.count)) in \(took) s")
        check("line: it ends with the last one", store.lineOn == nil, "")
        SessionStore.lineGap = wait
        for s in many { s.goal = nil; s.state = .idle }

        // The first in line hears the limit again: the others wait on, and start nothing.
        allOut(); due(); reset()
        for (s, e) in zip(many, line) { e.sent = []; s.state = .idle; if s.held == nil, s.goal == nil { s.held = HeldMessage(text: SessionStore.limitOverPrompt, until: now, say: "x"); s.atLimit = now } }
        store.lineOn = nil
        store.tenSeconds(primary: true, now: now.addingTimeInterval(1)); settle()
        let before = begun()
        allOut()
        SessionStore.lineGap = 0.05
        store.lineOn = nil
        store.startWaiting()
        ChatFilesTests.settle(0.5)
        check("line: used up by the first, the others wait for the next reset", before == 1 && begun() == 1 && many.filter { !$0.state.busy }.allSatisfy { store.limitRest($0).map { $0.at > now.addingTimeInterval(50) } == true }, "\(before) \(begun())")
        SessionStore.lineGap = wait
        for s in many { (s.goal, s.held, s.atLimit, s.state) = (nil, nil, nil, .idle) }

        // An account got room long before the reset they wait for.
        allOut()
        let early = [stopped("Early"), stopped("Early with goal", goal: true)], off = stopped("Pinned")
        check("line: they wait for the reset", early.allSatisfy { (store.limitRest($0)?.at ?? now) > now.addingTimeInterval(600) }, "")
        off.autoAccount = false
        store.roomAgain(now: now)
        check("line: with no room anywhere they wait on", early.allSatisfy { (store.limitRest($0)?.at ?? now) > now.addingTimeInterval(600) }, "")
        out(roomy, -60)
        store.roomAgain(now: now)
        check("line: an account with room again, and they go on at once; one that stays on its own account waits", early.allSatisfy { store.limitRest($0)?.at == now } && (store.limitRest(off)?.at ?? now) > now.addingTimeInterval(600),
              "\((early + [off]).map { Int((store.limitRest($0)?.at ?? .distantPast).timeIntervalSince(now)) })")

        // The words.
        let at = now.addingTimeInterval(1800)
        func words(_ goes: Bool, _ when: Date, _ room: Date?, _ others: Int) -> LimitWords { LimitWords.of(LimitRest(at: when, goesOn: goes), room: room, others: others, provider: "Claude", now: now) }
        check("notice: waiting for the reset", words(true, at, at, 25) == LimitWords(text: "Claude usage limit reached. This chat goes on by itself at \(Dates.clock(at)), like 25 others.", button: nil), "\(words(true, at, at, 25))")
        check("notice: alone, and with room on another account", words(true, at, nil, 0) == LimitWords(text: "Claude usage limit reached. This chat goes on by itself at \(Dates.clock(at)).", button: "Continue now"), "\(words(true, at, nil, 0))")
        check("notice: past its time", words(true, now, nil, 1).text == "There is room again. This chat goes on in a moment, like 1 other.", "\(words(true, now, nil, 1))")
        check("notice: off, before and after the reset", words(false, at, at, 0).button == "Continue at \(Dates.clock(at.addingTimeInterval(20)))" && words(false, now, nil, 0) == LimitWords(text: "There is room again. This chat waits for you.", button: "Continue"), "\(words(false, at, at, 0))")
    }
}
