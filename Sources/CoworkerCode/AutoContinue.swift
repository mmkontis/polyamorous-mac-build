import SwiftUI

// Auto-continue (26 Dec 2026): what a chat that stopped at a usage limit says until it goes on, the checkbox that has chats go on
// by themselves or wait for you, and one button for every chat that stands still.
//
// They did go on by themselves since build 68, but a chat with a goal never said so: its banner wasn't saved, and after a restart
// only the red line of the limit was left. Minas typed "cotinie" into one that would have gone on a minute later.

/// At rest because its last turn ended at a usage limit: when there is room for it again, and whether it goes on by itself then.
struct LimitRest: Equatable {
    var at: Date
    var goesOn: Bool
}

@MainActor
extension SessionStore {
    /// The checkbox: every chat's, saved. Off, a chat that stopped at a limit waits until you say Continue.
    static var autoContinues: Bool { UserDefaults.standard.bool(forKey: Prefs.goOnAfterLimit) }

    func limitRest(_ s: AgentSession) -> LimitRest? {
        guard let at = s.atLimit, !s.state.busy, s.archivedAt == nil, !CloudHandoff.shared.inCloud(s) else { return nil }
        // Words of yours that wait have their own line and Cancel (heldBanner).
        if let h = s.held { return h.say == nil ? nil : LimitRest(at: h.until, goesOn: h.paused != true) }
        guard let g = s.goal, Goals.on(s) else { return nil }
        if g.state == .waiting, let next = g.nextAt { return LimitRest(at: next, goesOn: true) }
        return g.state == .paused && !g.word.isEmpty && !Goals.byYou.contains(g.word) ? LimitRest(at: at, goesOn: false) : nil
    }

    /// It stands still and goes on without you, at a time the Mac has to be awake for: at a usage limit with Auto-continue on, a message
    /// of yours that waits for an account, or a goal between two turns (SleepGuard).
    func wakesItself(_ s: AgentSession) -> Bool {
        guard s.held != nil || s.goal?.nextAt != nil, !s.state.busy, s.background == 0, s.archivedAt == nil, !CloudHandoff.shared.inCloud(s) else { return false }
        if let h = s.held { return h.paused != true }
        return s.goal?.runs == true && Goals.on(s)
    }

    /// What a chat that waits says where there is only room for words: its row, a card, Needs you.
    static func restWords(_ p: Provider, _ at: Date) -> String {
        "Stopped at the \(p.short) usage limit. Auto-continue is off, so this chat waits for you. There is room again at \(Dates.clock(at))."
    }

    /// The checkbox, wherever it stands: chats that wait already follow it at once.
    func setAutoContinue(_ on: Bool, now: Date = Date()) {
        UserDefaults.standard.set(on, forKey: Prefs.goOnAfterLimit)
        objectWillChange.send()
        for s in sessions { if let r = limitRest(s), r.goesOn != on { rest(s, until: max(r.at, now), goesOn: on) } }
        save()
    }

    func rest(_ s: AgentSession, until: Date, goesOn: Bool) {
        s.atLimit = until
        if s.held != nil {
            s.held?.until = until
            s.held?.paused = goesOn ? nil : true
            s.held?.say = goesOn ? "Stopped at the \(s.provider.short) usage limit. This chat goes on by itself at \(Dates.clock(until))." : Self.restWords(s.provider, until)
            s.banner = s.held?.say
        } else if s.goal != nil {
            s.goal?.state = goesOn ? .waiting : .paused
            s.goal?.nextAt = goesOn ? until : nil
        }
    }

    /// The notice's Continue: now where an account has room, else as soon as one has, whatever the checkbox says.
    func continueAfterLimit(_ s: AgentSession, now: Date = Date()) {
        guard limitRest(s) != nil else { return }
        rest(s, until: roomAt(s, now: now).map { Self.afterReset($0, now) } ?? now, goesOn: true)
        save()
    }

    /// Its x: this chat stays as it is, and the others go on.
    func leaveAtLimit(_ s: AgentSession) {
        Goals.stopped(s)
        if s.goal?.state == .paused { s.goal?.word = "You stopped it" }
        (s.held, s.banner, s.atLimit) = (nil, nil, nil)
        save()
    }

    // MARK: all of them

    /// Stands still though it isn't done, and one word moves it on: at a limit with room again, or with nobody to go on for it;
    /// paused by the app on the way to its goal; cut off by a quit or the network; a queue a failed turn held back. Not what you
    /// stopped yourself, what waits for an answer, or what was left more than a week ago.
    func isPaused(_ s: AgentSession, now: Date = Date()) -> Bool {
        guard s.state == .idle, s.archivedAt == nil, !s.quiet, !s.limitMoving, !s.goesOnSoon, !s.resuming, s.background == 0,
              !CloudHandoff.shared.inCloud(s), now.timeIntervalSince(s.updated) < 7 * 86_400 else { return false }
        if let r = limitRest(s) { return !r.goesOn || r.at > now && roomAt(s, now: now) == nil }
        if s.held != nil { return false }
        if s.netPaused { return !NetWatch.shared.down && !s.netComesBack }
        if s.upNextPaused, s.upNextFailed, !s.upNext.isEmpty { return true }
        if s.wasInterrupted { return s.engineId != nil }
        guard let g = s.goal, Goals.on(s) else { return false }
        return g.state == .paused && !g.word.isEmpty && !Goals.byYou.contains(g.word)
    }

    var pausedChats: [AgentSession] { sessions.filter { isPaused($0) } }

    /// Each goes on as its own button would have it. They stand in line and start one after the other (tenSeconds): a dozen
    /// agents at the same moment is more than the Mac can take.
    @discardableResult
    func continueAll(_ list: [AgentSession]? = nil, now: Date = Date()) -> Int {
        let all = list?.filter { isPaused($0, now: now) } ?? pausedChats
        for s in all where limitRest(s) != nil { continueAfterLimit(s, now: now) }
        let rest = all.filter { limitRest($0) == nil }
        for s in rest where !s.netPaused && !s.wasInterrupted && !(s.upNextPaused && s.upNextFailed) { Goals.goOnInLine(s, now: now) }
        let others = rest.filter { $0.netPaused || $0.wasInterrupted || $0.upNextPaused && $0.upNextFailed }
        if !others.isEmpty { Task { await continueOthers(others) } }
        save()
        startWaiting(now: now)
        return all.count
    }

    private func continueOthers(_ list: [AgentSession]) async {
        for (i, s) in list.enumerated() {
            if i > 0 { try? await Task.sleep(for: .seconds(Self.betweenChats)) }
            // Deleted, or continued by hand meanwhile.
            guard session(s.id) === s, isPaused(s) else { continue }
            if s.netPaused { _ = await goOn(s, "Continuing where it stopped.", byHand: true); continue }
            if s.wasInterrupted {
                s.resuming = true
                // Its goal was held when the app opened (cutOff): it goes on with it.
                if s.goal?.state == .paused, Goals.on(s), !Goals.byYou.contains(s.goal?.word ?? "") { s.goal?.state = .working; s.goal?.word = "" }
                s.append(.note("\(AppInfo.name) closed while this was working. Continuing where it stopped."))
                await send(s, Self.resumePrompt, echo: false)
                if !s.state.busy { (s.resuming, s.wasInterrupted) = (false, false) }
                continue
            }
            resumeQueue(s)
        }
    }
    static var betweenChats = 2.0
    /// Tests set the breath between two in the line.
    static var lineGap: Double? = CommandLine.arguments.contains("--units") ? 3600 : nil

    /// What is due starts: one chat, and after a breath (gapNow, as after a restart) the next, until none is left. They started one
    /// every ten seconds: of 28 chats that waited for the reset at 19:00 the last went on at 19:03:42 (26 Dec 2026).
    /// The chats in front of you go first (line, as after a restart).
    func startWaiting(now: Date = Date()) {
        // Before each one: the first of them can have used up what there was.
        roomAgain(now: now)
        let line = Self.line(sessions.filter { isDue($0, now: now) }, inView: AppModel.shared.chatsInView)
        let ids = Set(line.map(\.id)), order = line.isEmpty ? sessions : line + sessions.filter { !ids.contains($0.id) }
        var went = false
        if let first = line.first, first.held == nil {
            went = Goals.tick(now: now, order: order)
            went = sendHeld(now: now, order: order, start: !went) || went
        } else {
            went = sendHeld(now: now, order: order)
            went = Goals.tick(now: now, order: order, start: !went) || went
        }
        guard went, lineOn == nil else { return }
        lineOn = Task {
            try? await Task.sleep(for: .seconds(Self.lineGap ?? Self.gapNow()))
            lineOn = nil
            // Not in a launch that restarts once more in a few seconds (tenSeconds).
            if !AppUpdater.shared.again { startWaiting() }
        }
    }

    /// Its time to go on by itself has come.
    private func isDue(_ s: AgentSession, now: Date) -> Bool {
        guard !s.state.busy, s.archivedAt == nil else { return false }
        if let h = s.held { return h.say != nil && h.paused != true && h.until <= now }
        guard let g = s.goal, g.runs, Goals.on(s), let at = g.nextAt else { return false }
        return at <= now
    }
}

extension Goals {
    /// Goes on toward it when its turn in the line comes (tick).
    static func goOnInLine(_ s: AgentSession, now: Date = Date()) {
        guard var g = s.goal, !g.runs, g.state != .reached else { return }
        afresh(s, &g)
        g.word = ""
        (g.state, g.nextAt) = (.waiting, now)
        s.goal = g
    }
}

// MARK: - What the page says

/// The words and buttons of the notice, apart from how it looks.
struct LimitWords: Equatable {
    var text: String
    /// Its one button; nil when there is nothing to do but wait.
    var button: String?

    /// `room`: when an account has room for it, nil for now. `others`: chats that rest at a limit as well.
    static func of(_ r: LimitRest, room: Date?, others: Int, provider: String, now: Date = Date()) -> LimitWords {
        let like = others == 0 ? "" : others == 1 ? ", like 1 other" : ", like \(others) others"
        if r.goesOn {
            if r.at.timeIntervalSince(now) < 15 { return LimitWords(text: "There is room again. This chat goes on in a moment\(like).", button: nil) }
            return LimitWords(text: "\(provider) usage limit reached. This chat goes on by itself at \(Dates.clock(r.at))\(like).", button: room == nil ? "Continue now" : nil)
        }
        guard let room, room > now else { return LimitWords(text: "There is room again. This chat waits for you\(like).", button: "Continue") }
        let at = SessionStore.afterReset(room, now)
        return LimitWords(text: "\(provider) usage limit reached, with room again at \(Dates.clock(at)). This chat waits for you\(like).", button: "Continue at \(Dates.clock(at))")
    }
}

/// Over the message box of a chat that stopped at a usage limit: when it goes on, the checkbox, and Continue.
struct LimitNotice: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var usage: UsageMonitor
    @AppStorage(Prefs.goOnAfterLimit) private var auto = true

    var body: some View {
        // The clock moves it on too: past the reset it says so.
        TimelineView(.periodic(from: .now, by: 10)) { t in
            if let r = sessions.limitRest(session) {
                let _ = usage.snapshots.count
                let others = sessions.sessions.filter { $0 !== session && $0.atLimit != nil && sessions.limitRest($0) != nil }.count
                let w = LimitWords.of(r, room: sessions.roomAt(session, now: t.date), others: others, provider: session.provider.short, now: t.date)
                let paused = sessions.pausedChats.count
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { words(w.text).fixedSize(); Spacer(minLength: 12); controls(w, paused) }
                    VStack(alignment: .leading, spacing: 7) {
                        words(w.text).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) { controls(w, paused); Spacer(minLength: 0) }.padding(.leading, 26)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.08)))
                .padding(.horizontal, 20).padding(.bottom, 6)
                .frame(maxWidth: 880)
                .accessibilityElement(children: .contain).accessibilityLabel("Usage limit")
            }
        }
    }

    private func words(_ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(.orange).accessibilityHidden(true)
            Text(t).font(.callout).foregroundStyle(Theme.text1)
        }
    }

    @ViewBuilder private func controls(_ w: LimitWords, _ paused: Int) -> some View {
        Toggle("Auto-continue", isOn: Binding(get: { auto }, set: { sessions.setAutoContinue($0) }))
            .toggleStyle(.checkbox).font(.callout).fixedSize()
            .help("Chats that stop at a usage limit go on by themselves once it resets. For every chat.")
        if let b = w.button {
            Button(b) { sessions.continueAfterLimit(session); sessions.startWaiting() }.buttonStyle(InkButtonStyle(height: 28)).fixedSize()
        }
        ContinueAllButton(paused: paused)
        Button { sessions.leaveAtLimit(session) } label: { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary)
            .help("Leave this chat as it is").accessibilityLabel("Leave this chat as it is")
    }
}

/// Every chat that stands still, from any of them. Only when there is more than one.
struct ContinueAllButton: View {
    var paused: Int
    var body: some View {
        if paused > 1 {
            Button("Continue all \(paused)") { AppModel.shared.sessions.continueAll() }.buttonStyle(SoftButtonStyle(height: 28)).fixedSize()
                .help("Every paused chat goes on, one after the other. Not those you stopped yourself, and not those that wait for an answer.")
        }
    }
}
