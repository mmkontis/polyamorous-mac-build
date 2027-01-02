import Foundation

// A chat in the cloud that needs no Mac (31 Dec 2026). It worked there for one turn: the next one, the wait for a usage limit, and a machine that had
// stopped all needed this Mac, so with the lid closed it stood still until morning.
//
// - Its goal goes along. With the Mac away the talker on the machine starts the next turn itself, by the rules of Goals.swift: on, wait, check. As soon
//   as the Mac looks again (`seen`, which each poll touches) the turn at work is the last one there, and the Mac takes over between two turns.
// - The same for a limit: it waits there for the first reset. And for an error of the API: it tries again after a while.
// - The service keeps what the run was started with, sealed, and saves the machine every few minutes while one works. When the machine stops by accident
//   it is up again in seconds, and the run goes on from the save. `gens` in the run's folder says so, and the Mac reads on from there.
// - As the Mac falls asleep, chats whose turns go to the cloud go there too, also one that only waits for its next turn.
extension CloudHandoff {
    /// How often a machine is saved while a chat works on it.
    static let saveMinutes = 2

    static let againPrompt = "(From Coworker Code, not from the user.) The cloud machine stopped by accident and was started again from a save made about @MINUTES@ minutes ago. Your files and this conversation are as they were then: what you did after that is gone here, and background agents, commands and monitors have stopped. \(notDeclined) What reached others in those minutes stays done (a push, a deploy, a message, a payment): look before you do such a thing again. Check where things stand, then continue the task from there. \(SessionStore.unfinished)"
    static let cutPrompt = "(From Coworker Code, not from the user.) Your last turn was cut off by an error (the API, or your own process), and the session goes on: same machine, same files, same conversation. Background agents, commands and monitors you started may have stopped. \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"
    static let resetPrompt = "(From Coworker Code, not from the user.) The usage limit that stopped you has reset, and the session goes on: same machine, same files, same conversation. Background agents, commands and monitors you started have stopped. \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"
    static let aloneSystem = "The user's Mac may be closed for hours, and nobody may be there to answer. So decide what you can decide yourself. Save finished steps as you go: commit them if this conversation or the project works that way."

    /// What a run gets to go on without the Mac: its goal so far, and the words for each case.
    static func aloneEnv(_ s: AgentSession) -> [String: String] {
        var env = ["CC_AGAIN": againPrompt, "CC_CUT": cutPrompt, "CC_RESET": resetPrompt, "CC_GREW": grewPrompt]
        // Side chats and what an agent started have somebody else who waits for their turn to end.
        guard Goals.on(s), !s.side, !s.quiet else { return env }
        env["CC_ALONE"] = JSONText.encode(aloneGoal(s.goal))
        return env
    }

    /// The goal of a chat that never named one but says that it isn't done.
    static let wholeGoal = "Everything asked for in this chat is done"

    /// The goal as the talker keeps it. One the agent is still to choose (Next goals) waits for the Mac.
    static func aloneGoal(_ g: Goal?) -> JSON {
        let at = "@GOAL@"
        var blank = Goal(text: at)
        (blank.yours, blank.nth) = (g?.yours ?? false, g?.nth)
        var out: JSON = ["words": ["next": Goals.nextPrompt(blank), "check": Goals.checkPrompt(blank), "whole": wholeGoal]]
        guard let g, g.state != .reached, g.choosing != true else { return out }
        out.merge(["text": g.text, "yours": g.yours, "turns": g.turns, "calls": g.calls, "checks": g.checks, "idle": g.idle, "silent": g.silent, "waited": g.waited ?? 0,
                   "state": g.state == .checking || g.inCheck == true ? "checking" : "working"]) { $1 }
        return out
    }

    // MARK: what the log says of it

    /// The talker began the next turn there: the goal here moves on with it. The end of the turn before has been read by then (Goals.turnEnded).
    func wentOn(_ s: AgentSession, _ does: String, text: String? = nil) {
        guard var g = s.goal ?? text.map({ Goal(text: $0) }) else { return }
        let check = does == "check"
        if does != "wait" { g.turns += 1 }
        g.nextAt = nil
        if check, g.state != .checking { g.state = .checking; g.checks += 1 } else if !check { g.state = g.inCheck == true ? .checking : .working }
        g.ended = nil
        s.goal = g
        var row = TItem.note(check ? "Checks that the goal is reached" : "Keeps going, in the cloud")
        row.meta["goal"] = check ? "check" : "on"
        s.append(row)
    }

    /// Where a restart of the machine left the run's log: "id size saved", one for each.
    struct Gen: Equatable { var id: String; var size: Int; var saved: Date }

    nonisolated static func gens(_ word: String) -> [Gen] {
        word.split(separator: ",").compactMap { g in
            let p = g.split(separator: ":").map(String.init)
            guard p.count == 3, let n = Int(p[1]), let t = Double(p[2]) else { return nil }
            return Gen(id: p[0], size: n, saved: Date(timeIntervalSince1970: t))
        }
    }

    /// Up to where the log is still the one this Mac has read, once it was started again. Nil when nothing happened since `known`.
    nonisolated static func rewound(_ gens: [Gen], known: String?, offset: Int) -> (id: String, offset: Int, saved: Date, grew: Bool)? {
        let new = gens.firstIndex { $0.id == known }.map { Array(gens[($0 + 1)...]) } ?? gens
        guard let last = new.last, let first = new.min(by: { $0.size < $1.size }) else { return nil }
        return (last.id, min(offset, first.size), first.saved, new.allSatisfy { $0.id.hasPrefix("grew") })
    }

    /// The machine was started again since this Mac looked last. `grew`: for more room, held at a good moment, so nothing is lost.
    func startedAgain(_ s: AgentSession, saved: Date, grew: Bool = false) {
        for i in s.items.indices where s.items[i].live { s.items[i].live = false }
        s.settleRows()
        note(s.id) { ($0.closed, $0.said, $0.tired) = (nil, nil, nil) }
        if !s.side { s.append(.note(grew ? "The cloud machine got more room and started again for it. The chat goes on there where it was." : "The cloud machine stopped and started again by itself. It goes on there from its save of \(Dates.clock(saved)); what it did after that it does again.")) }
        // What you wrote after the save is on no disk there.
        let lost = s.items.filter { $0.kind == .user && $0.at > saved && $0.meta["msg"] != nil && $0.meta["inherited"] != "1" }
        for mid in Set(lost.compactMap { $0.meta["msg"] }) where mid != records[s.id]?.first {
            let rows = lost.filter { $0.meta["msg"] == mid }, all = QueuedMessage.joined(rows.map { QueuedMessage(text: $0.text, images: Attachments.paths($0)) })
            for r in rows { s.mutate(r.id) { $0.meta["queued"] = "1"; $0.meta["read"] = nil } }
            pass(s, all.text, images: all.images, id: mid)
        }
    }

    /// The end of what was said there, for an agent here that never had it.
    static func lastWords(_ s: AgentSession, since: Date) -> String {
        let said = s.items.filter { $0.kind == .assistant && $0.parent == nil && $0.at >= since && !$0.text.trimmed.isEmpty }.suffix(4).map { $0.text.clipped(1500) }
        return said.isEmpty ? "" : "\n\nThe last of what you said there, oldest first:\n" + said.map { "> " + $0.replacingOccurrences(of: "\n", with: "\n> ") }.joined(separator: "\n\n")
    }

    // MARK: the Mac falls asleep

    /// Nobody looks at the runs from now on: they needn't wait a minute to find out.
    func goingAway() async {
        for (machine, list) in Dictionary(grouping: records.values, by: \.machine) {
            guard var remote = remote() else { return }
            remote.machine = machine
            _ = try? await remote.exec("rm -f " + list.map { Launcher.q(Self.runsDir + "/" + $0.sid + "/seen") }.joined(separator: " "), timeout: 8)
        }
    }

    /// Its turns go to the cloud, and it only waits for its next one.
    func restsNow(_ s: AgentSession) -> Bool {
        s.provider == .claude && goesNext(s) && !inCloud(s) && !asking.contains(s.id) && !s.state.busy && s.background == 0 && s.engineId != nil && s.archivedAt == nil
            && Goals.on(s) && s.goal?.runs == true && s.goal?.choosing != true && s.upNext.isEmpty && !s.hasOpenQuestion
    }

    /// Said to a chat that was at rest when the Mac fell asleep.
    static func restPrompt(_ s: AgentSession, now: Date = Date()) -> String {
        guard let g = s.goal else { return cloudPrompt }
        let wait = g.nextAt.map { Int(($0.timeIntervalSince(now) / 60).rounded(.up)) } ?? 0
        return cloudPrompt.replacingOccurrences(of: "The Mac went to sleep in the middle of your turn, so", with: "The Mac went to sleep between two of your turns, so") + "\n\n"
            + (g.state == .checking ? Goals.checkPrompt(g) : Goals.nextPrompt(g))
            + (wait > 1 && !g.word.isEmpty ? "\nYou were waiting for this: \(g.word) It isn't due for about \(wait) minutes. If there is nothing to do until then, say waiting with minutes=\"\(wait)\"." : "")
    }
}
