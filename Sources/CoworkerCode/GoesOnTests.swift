import Foundation

/// Checks for chats that go on by themselves (GoesOn.swift), run by LimitSwitchTests with its accounts and its recorded limit.
@MainActor
enum GoesOnTests {
    static func limits(_ check: (String, Bool, String) -> Void, store: SessionStore, usage: UsageMonitor, full: Account, roomy: Account, low: Account,
                       reset: () -> Void, session: (Account, Bool) -> (AgentSession, ClaudeEngine), recorded lines: [String]) {
        let now = Date()
        // The recorded message says "resets 6:40pm": in the hours before that it really was the first reset, and two checks failed by the
        // clock (17:10 to 18:40 on 25 Dec 2026). Here it resets four hours from now, after every other account.
        let clock = DateFormatter()
        (clock.locale, clock.timeZone, clock.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "Europe/Athens"), "h:mma")
        let later = clock.string(from: now.addingTimeInterval(4 * 3600)).lowercased(), recorded = lines.map { $0.replacingOccurrences(of: "6:40pm", with: later) }
        check("goes on: the recorded limit resets after the others", recorded != lines || later == "6:40pm", later)
        func out(_ a: Account, _ until: TimeInterval) { usage.snapshots[a.id]?.limitedUntil = now.addingTimeInterval(until) }
        func near(_ d: Date?, _ t: TimeInterval) -> Bool { d.map { abs($0.timeIntervalSince(now) - t) < 5 } ?? false }

        // No account has room: it waits for the first reset. (It stood still for good, and only a goal was tried again.)
        reset(); out(roomy, 5400); out(low, 2700)
        var (s, e) = session(full, true)
        for l in recorded { e.replay(l) }
        check("goes on: with every account at its limit, a chat without a goal waits for the first reset",
              near(s.held?.until, 2720) && s.held?.text == SessionStore.limitOverPrompt && s.banner == s.held?.say && s.banner?.contains("goes on by itself") == true && !s.state.busy,
              "\(String(describing: s.held)) \(s.banner ?? "-")")
        check("goes on: whoever waits for it hears that it isn't done", store.goesOnLater(s) && s.queued != nil, "")
        let saved = AgentSession(record: s.record)
        check("goes on: it is saved with the chat, words and all", saved.held == s.held && saved.banner == s.banner, "\(saved.banner ?? "-")")
        // Its time has come, and the accounts were used up again: it waits on, and no CLI starts for nothing.
        out(low, 9000)
        check("goes on: used up again meanwhile, it waits for the next reset", store.holdForReset(s) && near(s.held?.until, 5420), "\(String(describing: s.held?.until))")
        reset()
        check("goes on: with room again it doesn't wait", !store.holdForReset(s), "")

        // The chats with a goal have their own clock.
        reset(); out(roomy, 5400); out(low, 2700)
        (s, e) = session(full, true)
        s.persistent = true
        s.goal = Goal(text: "It is live")
        for l in recorded { e.replay(l) }
        check("goes on: a goal keeps its own time, once", s.held == nil && s.goal?.state == .waiting && s.goal?.nextAt != nil, "\(String(describing: s.goal?.state)) \(String(describing: s.held))")

        // Pinned: by its own account, whatever room there is elsewhere.
        reset(); out(full, 3600)
        (s, e) = session(full, false)
        store.limitHit(s, text: "You've hit your usage limit.")
        check("goes on: a pinned chat waits for its own account", near(s.held?.until, 3620) && s.banner?.contains("4@test.example has") == true, "\(String(describing: s.held?.until)) \(s.banner ?? "-")")

        // Moved a moment ago, and that account is out too.
        reset()
        (s, e) = session(full, true)
        s.lastLimitMove = Date()
        for l in recorded { e.replay(l) }
        check("goes on: a second limit within a minute is tried again after one", near(s.held?.until, 60), "\(String(describing: s.held?.until))")

        // A message of yours that waits already stays the one that goes out.
        reset(); out(roomy, 5400); out(low, 2700)
        (s, e) = session(full, true)
        s.held = HeldMessage(text: "Mine", until: now.addingTimeInterval(500))
        for l in recorded { e.replay(l) }
        check("goes on: your own waiting message isn't replaced", s.held?.text == "Mine", "\(s.held?.text ?? "-")")

        // Told again and again without a time, the account keeps the reset it has.
        reset(); out(full, 600)
        for i in 0..<5 { usage.markLimited(full.id, text: nil, now: now.addingTimeInterval(Double(i) * 10)) }
        check("goes on: an account comes back at its reset, however often its limit is told", near(usage.snapshots[full.id]?.limitedUntil, 600), "\(String(describing: usage.snapshots[full.id]?.limitedUntil))")
        reset()
        usage.snapshots[full.id]?.windows[0].used = 100
        usage.markLimited(full.id, text: nil, now: now)
        check("goes on: with no time told, its full window's reset counts", near(usage.snapshots[full.id]?.limitedUntil, 7200), "\(String(describing: usage.snapshots[full.id]?.limitedUntil))")

        // What a move ends is told with the next message.
        reset()
        (s, e) = session(full, true)
        s.turnStart = now.addingTimeInterval(-60)
        var agent = TItem(id: "toolu_a", kind: .tool)
        (agent.toolName, agent.text, agent.status) = ("Agent", "Repair the hands", "running")
        s.items.append(agent)
        s.background = 1
        for l in recorded { e.replay(l) }
        let note = store.takeMovedNote(s) ?? ""
        check("goes on: after a move the agent hears what stopped, and that the message isn't a new one",
              note.contains("“Repair the hands”") && note.contains("don't start over") && note.hasPrefix("(From Coworker Code") && store.takeMovedNote(s) == nil, note)

        // Ended from outside.
        reset()
        for (code, wait) in [(Int32(143), 5.0), (15, 5), (137, 60)] {
            (s, e) = session(roomy, true)
            e.replay(exit: code)
            check("goes on: an agent ended from outside (exit \(code)) goes on by itself", near(s.held?.until, wait) && s.held?.text == SessionStore.outsidePrompt && !s.state.busy, "\(String(describing: s.held))")
        }
        for _ in 0..<2 { s.held = nil; store.endedOutside(s, 143) }
        s.held = nil
        store.endedOutside(s, 143)
        check("goes on: but not a fourth time within the hour", s.held == nil && s.outsideEnds.count == 4, "\(s.outsideEnds.count)")
        (s, e) = session(roomy, true)
        e.replay(exit: 1)
        check("goes on: a CLI that failed by itself doesn't", s.held == nil && s.state.isFailed, "\(s.state)")
        (s, e) = session(roomy, true)
        s.state = .idle
        e.replay(exit: 143)
        check("goes on: nor one that had nothing to do", s.held == nil, "")
    }
}
