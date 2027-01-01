import Foundation

/// Chats that stopped through no fault of theirs go on by themselves (25 Dec 2026). A chat with a goal had its next try; one without
/// (most of them, and every sub-session) stood still for good when every account was at its limit, or when something on the Mac
/// ended its agent. They wait as a message does that no account can take yet (HeldMessage): by the clock, saved with the chat, with
/// a Cancel button, and at work for whoever waits for their answer (SubSessions).
extension SessionStore {
    static let limitOverPrompt = "The last turn stopped because the account hit its usage limit. There is room again: check where things stand, then continue from where it stopped. Background agents, commands and monitors you had started may have stopped too, so start again what is still needed. \(SessionStore.unfinished)"
    static let outsidePrompt = "Your process was ended from outside in the middle of the work (another program on this Mac, not the user), and any background agents, commands or monitors you started have stopped. Check where things stand, then continue the task from there. If your own last command could have ended it (a kill by name, too much memory), do that another way. \(SessionStore.unfinished)"

    /// Its goal starts the next turn by itself (Goals.turnEnded): nothing else has to.
    /// (Or waits for you at a limit, with Auto-continue off: told of the limit once more, it isn't held a second time.)
    private func goalRuns(_ s: AgentSession) -> Bool { Goals.on(s) && (s.goal?.runs == true || s.goal?.state == .paused && s.atLimit != nil) }

    /// It stands still now and goes on later without you.
    func goesOnLater(_ s: AgentSession) -> Bool { s.held?.say != nil && s.held?.paused != true }

    // MARK: a usage limit with nowhere to go

    /// When a chat that waits for an account free at `free` goes on: 20 seconds after its reset. (It was a minute, and Minas wrote
    /// "CONTIUE" into three chats in it, 26 Dec 2026.) One whose time has passed and that is still out is asked again in a minute.
    nonisolated static func afterReset(_ free: Date, _ now: Date) -> Date { free > now ? free.addingTimeInterval(20) : now.addingTimeInterval(60) }

    /// Chats that wait for a reset go on as soon as any account has room for them: one you added, or one that was taken for out and
    /// isn't. Their time was set when they stopped, and nobody looked again before it. At their time with no room after all (others used
    /// it up, or it was the wrong time) they wait on, and no agent starts only to hear the limit once more.
    func roomAgain(now: Date = Date()) {
        let waiting = sessions.filter { $0.atLimit != nil && limitRest($0)?.goesOn == true && !sendingHeld.contains($0.id) }
        guard !waiting.isEmpty else { return }
        var lists: [Provider: [Outlook]] = [:], changed = false
        for s in waiting {
            let list = lists[s.provider] ?? Router.outlooks(provider: s.provider, now: now), due = (limitRest(s)?.at ?? now) <= now
            lists[s.provider] = list
            if let free = roomAt(s, now: now, list: list) {
                guard due else { continue }
                rest(s, until: Self.afterReset(free, now), goesOn: true)
                if s.held == nil { s.goal?.word = "The usage limit resets at \(Dates.clock(free))" }
            } else {
                // It moved less than a minute ago, and that account was out too: not at once again.
                guard !due, now.timeIntervalSince(s.lastLimitMove ?? .distantPast) > 60 else { continue }
                rest(s, until: now, goesOn: true)
            }
            changed = true
        }
        if changed { save() }
    }

    /// When there is room for this chat again; nil when there is now. A chat that may move goes by the first account that is free,
    /// one that stays where it is (you put it there, or moving is off) by its own.
    func roomAt(_ s: AgentSession, now: Date = Date(), list all: [Outlook]? = nil) -> Date? {
        let away = Router.away(s), list = (all ?? Router.outlooks(provider: s.provider, now: now)).filter { !away.contains($0.account.id) }
        let moves = s.autoAccount && UserDefaults.standard.bool(forKey: Prefs.autoContinue)
        let mine = moves ? list : list.filter { $0.account.id == s.accountId }
        if mine.contains(where: \.usable) { return nil }
        return mine.filter { $0.state == .limited }.map { $0.freesAt ?? now.addingTimeInterval(1800) }.min()
    }

    /// Its turn ended at a limit, or was about to run into one: it goes on right after the first reset (afterReset). With room elsewhere (it
    /// moved less than a minute ago, and that account is out too) it goes on in a minute. False when it doesn't have to wait.
    @discardableResult
    func holdForReset(_ s: AgentSession, now: Date = Date()) -> Bool {
        guard s.archivedAt == nil, !goalRuns(s) else { return false }
        // A message of yours waits already: it goes out then, and the agent reads all of it.
        if let h = s.held, h.say == nil { return true }
        let again = s.held != nil, free = roomAt(s, now: now)
        if free == nil, again { return false }
        // Nobody to wait for: no account of this kind is signed in.
        if free == nil, !Router.outlooks(provider: s.provider, now: now).contains(where: { $0.usable || $0.state == .limited }) { return false }
        let until = free.map { Self.afterReset($0, now) } ?? now.addingTimeInterval(60)
        let name = AppModel.shared.accounts.account(s.accountId)?.label ?? "The account"
        let say = free == nil ? "\(name) hit its usage limit. This chat goes on by itself in a minute, on another account."
            : s.autoAccount ? "Every \(s.provider.short) account is limited. This chat goes on by itself at \(Dates.clock(until)), when the first one resets."
            // Put there by you: also where there is room, should you rather move it.
            : (s.banner?.hasPrefix(name + " hit its usage limit.") == true && s.banner?.contains("goes on by itself") != true ? s.banner! : "\(name) hit its usage limit.") + " This chat goes on by itself at \(Dates.clock(until)), when its account resets."
        // No conversation yet: the message itself goes again.
        let first = s.engineId == nil && s.startedId == nil ? s.turnPrompt : nil
        // With room elsewhere it is no limit to wait for, and Auto-continue has no say in it. (A CLI tells its limit up to three times:
        // one that waits for you already goes on waiting.)
        let waits = free != nil && (again ? s.held?.paused == true : !Self.autoContinues)
        if !again { s.held = HeldMessage(text: first ?? Self.limitOverPrompt, images: first == nil ? [] : s.turnImages, until: until, say: say) }
        else { s.held?.until = until; s.held?.say = say }
        if waits { s.held?.paused = true; s.held?.say = Self.restWords(s.provider, until) }
        s.banner = s.held?.say
        s.atLimit = free == nil ? nil : until
        save()
        return true
    }

    // MARK: an agent ended from outside

    /// The app ends its agents itself and hears no more of them. One that was ended by a signal nobody here sent goes on: at 15:49 on
    /// 25 Dec 2026 a test's `pkill` hit two chats, and one of them waited until Minas wrote "CONTIUE". Three times an hour at most:
    /// what ends it may be its own work.
    func endedOutside(_ s: AgentSession, _ code: Int32, now: Date = Date()) {
        // SIGKILL and SIGTERM, as a shell says them and as Foundation does.
        guard [9, 15, 137, 143].contains(code), s.held == nil, s.archivedAt == nil, s.engineId != nil || s.startedId != nil, !goalRuns(s) else { return }
        s.outsideEnds = s.outsideEnds.filter { now.timeIntervalSince($0) < 3600 } + [now]
        guard s.outsideEnds.count <= 3 else { return }
        // Killed outright is mostly the Mac short of memory: a minute for that to pass.
        let hard = code == 9 || code == 137
        let say = "\(s.provider.short) was ended by something else on this Mac. This chat goes on by itself in " + (hard ? "a minute." : "a few seconds.")
        s.held = HeldMessage(text: Self.outsidePrompt, until: now.addingTimeInterval(hard ? 60 : 5), say: say)
        s.banner = say
        save()
    }

    // MARK: what ends with a move

    /// Before its agent is let go of for another account: what it has running ends with it, and a message sent once more reads like
    /// a new one. Both are said with the next message.
    func noteLost(_ s: AgentSession, limit: Bool = false) {
        let since = s.turnStart ?? .distantFuture
        let begun = limit && s.turnPrompt != nil && s.latest(200).contains { $0.at >= since && ($0.kind == .tool || $0.kind == .assistant) }
        let lost = s.background > 0 ? Self.running(s.latest(400)) : []
        guard begun || s.background > 0 else { return }
        var t = "(From Coworker Code, not from the user.) This conversation has moved to another account."
        if begun { t += " The message above is the one you were working on: what you did so far stands in this conversation, so go on from there and don't start over." }
        if s.background > 0 {
            t += " What you had running in the background has stopped with the move" + (lost.isEmpty ? " (agents, commands, monitors)." : ": " + lost.map { "“\($0)”" }.joined(separator: ", ") + ".")
            t += " Check what each had finished, and continue or start again what is still needed."
        }
        s.movedNote = t
    }

    /// What its background work is called in the chat, the newest eight.
    static func running(_ rows: ArraySlice<TItem>) -> [String] {
        rows.filter { $0.kind == .tool && $0.parent == nil && $0.status == "running" }.suffix(8).compactMap { it in
            if !it.text.trimmed.isEmpty { return it.text.trimmed.clipped(80) }
            let input = it.toolInput.flatMap { JSONText.decode(Data($0.utf8)) }
            return (input?.s("description") ?? input?.s("name") ?? it.toolName)?.trimmed.nilIfEmpty?.clipped(80)
        }
    }

    func takeMovedNote(_ s: AgentSession) -> String? {
        defer { s.movedNote = nil }
        return [s.movedNote, KeptServers.shared.takeNote(s)].compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty
    }
}
