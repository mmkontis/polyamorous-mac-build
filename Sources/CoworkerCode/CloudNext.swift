import AppKit
import SwiftUI

/// Send to Cloud is one click (30 Dec 2026): on a chat's top line, in its menu, and on a project for all its chats. Nobody is asked, neither
/// you nor the agent.
///
/// - A chat at work goes in the middle of its turn (`send`). A quiet one that isn't done goes on by itself from its conversation: its turn
///   begins here, where it gets all it goes out with (pictures, the goal, what other chats said), and moves as soon as the agent has it.
/// - From then on each of its turns runs there. Between two it is back here, with its files, so it can be read and kept at any time.
///   It used to go once, and the next turn was on the Mac again.
/// - Bring Back, or Keep on This Mac, ends that.
extension CloudHandoff {
    // MARK: picked

    /// Said to a quiet chat that goes on because it was sent there.
    static let onPrompt = "(From Coworker Code, not from the user.) The user pressed Send to Cloud on this chat: it moves to a cloud machine, and you go on there by yourself from where the conversation stopped. Look at what was cut off or left open and do it, without asking first. If everything is done, say so in one line and start nothing new."

    /// Send to Cloud on a chat, whatever it is doing.
    /// `again`: the app tries once more by itself; `asked`: an agent does it for you. Then nobody waits to hear that it went well.
    func pick(_ s: AgentSession, again: Bool = false, asked: Bool = false) {
        guard !asking.contains(s.id) else { return }
        told[s.id] = nil
        guard connected() != nil else { refused(Self.noMachine, s); return }
        stay(s.id, false)
        mark(s.id, true)
        let below = family(s)
        if !below.isEmpty { send(below, picked: s) }
        guard goesItself(s, with: below) else { return }
        let round = begin([s])
        Task {
            let why = await ready([s], quiet: true, round: round)[s.id]
            guard !end([s], round).isEmpty else { return }
            if let why {
                // A click isn't lost to that: it stays picked, and goes by itself.
                if Self.opensSoon(why), goesNext(s) {
                    if !again { tell(s.title, "The cloud has no room right now. It goes there by itself once there is", s) }
                    later(s)
                    return
                }
                if Self.opensLater(why), goesNext(s) {
                    if !again || !dawn.contains(s.id) { tell(s.title, "The cloud's hours are used up for today. It goes there by itself at \(Self.opens())", s) }
                    dawn.insert(s.id)
                    return
                }
                mark(s.id, false)
                refused(why, s)
                return
            }
            // Taken back meanwhile, or you wrote in it: that turn goes.
            guard goesNext(s), !inCloud(s) else { return }
            if Self.atWork(s) { send(s); return }
            let more = Self.isOpen(s)
            if !again, !asked { tell(s.title, more ? "Goes on in the cloud, also while this Mac sleeps" : "Runs in the cloud from its next message", s) }
            if more { goOn(s) }
        }
    }

    /// A quiet chat goes on there by itself, also beside sub-chats that go in the middle of their work: with one of yours at work under it
    /// only that one went (31 Dec 2026). One that is at work goes with its turn, and one whose agent waits for what works below, once it hears.
    func goesItself(_ s: AgentSession, with below: [AgentSession]) -> Bool { !Self.atWork(s) && !below.contains { $0.startedByAgent } }

    /// The service starts only so many machines an hour, and says so. That passes within the hour, unlike its daily limit.
    static func opensSoon(_ why: String) -> Bool { why.contains("in the last hour") }
    /// When its hours begin anew, as the clock here says it: it is always the next time the clock shows that.
    static func opens(_ zone: TimeZone = .current) -> String {
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), zone, "HH:mm")
        return f.string(from: midnight())
    }
    /// Its hours for the day are used up: open again with the next one.
    static func opensLater(_ why: String) -> Bool { why.contains("used up its hours for today") }
    /// The service's words for that, in ours.
    static func plain(_ why: String) -> String {
        why.contains("the daily limit") ? "the cloud has used up its hours for today and opens again at \(opens())" : why
    }

    /// Those that wait for a new day go once it begins, one after the other. A chat at work by then goes with its turn.
    /// `now`: as the app starts they try at once, for the cloud may be open again, or have no such hours any more. Refused, they wait on.
    func awaitDawn(now: Bool = false) {
        guard !dawn.isEmpty, now || dawnTask == nil, Lifecycle.isPrimary else { return }
        dawnTask?.cancel()
        dawnTask = Task {
            // Looked at again and again: a Mac that sleeps stands still in the middle of a long wait.
            let until = now ? Date().addingTimeInterval(20) : Self.midnight().addingTimeInterval(20)
            while Date() < until, !dawn.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .seconds(min(60, max(1, until.timeIntervalSinceNow)))) }
            guard !Task.isCancelled else { return }
            let go = dawn
            dawnTask = nil
            dawn = []
            for id in go { if let s = AppModel.shared.sessions.session(id), s.archivedAt == nil, goesNext(s), !inCloud(s) { pick(s, again: true); try? await Task.sleep(for: .seconds(3)) } }
        }
    }

    /// cloud_session: an agent sends a chat there, or has it brought back, because the user asked it to. What it hears.
    func sent(_ s: AgentSession, back: Bool) -> String {
        if back {
            guard inCloud(s) || asking.contains(s.id) || goesNext(s) else { return "It works on this Mac already." }
            let there = inCloud(s)
            recall(s)
            return there ? "It is coming back to this Mac, with what it did there, and goes on here." : "It stays on this Mac from now on."
        }
        guard s.provider == .claude, s.kind != .fan, AppModel.shared.accounts.account(s.accountId)?.host == nil else { return "Only Claude Code chats of this Mac can go to the cloud." }
        if inCloud(s) { return "It works in the cloud already." }
        if asking.contains(s.id) { return "It is on its way there already." }
        let open = Self.atWork(s) || Self.isOpen(s)
        pick(s, asked: true)
        return "The cloud is being made ready for it. " + (open ? "It goes on there by itself." : "It runs there from its next message.")
            + " get_session says where it is."
    }

    /// Picked once more in a while, unless it was kept here or anything was said in it meanwhile.
    private func later(_ s: AgentSession) {
        let said = s.sends
        Task {
            try? await Task.sleep(for: .seconds(Self.again))
            guard AppModel.shared.sessions.session(s.id) === s, s.sends == said, goesNext(s), !inCloud(s), !Self.atWork(s) else { return }
            pick(s, again: true)
        }
    }
    static let again = 180.0

    /// Something is left to go on with, without you. Not when it is done, or waits for an answer.
    static func isOpen(_ s: AgentSession) -> Bool {
        if s.state == .waiting || s.hasOpenQuestion { return false }
        if AppModel.shared.sessions.isPaused(s) || !s.upNext.isEmpty { return true }
        return s.engineId != nil && s.held == nil && !Goals.reached(s) && s.goal?.state != .blocked && PlainQuestion.of(s) == nil
    }

    /// A quiet chat goes on by itself. Its turn moves as it begins (turnBegan).
    func goOn(_ s: AgentSession) {
        if let hook = onHook { hook(s); return }
        let store = AppModel.shared.sessions
        if store.isPaused(s) { store.continueAll([s]) }
        else if !s.upNext.isEmpty { store.resumeQueue(s) }
        else { Task { await store.send(s, Self.onPrompt, echo: false) } }
    }

    /// Send to Cloud on a project: what works goes now, what stands still and isn't done goes on there, the rest with its next message,
    /// new chats too.
    func pick(_ w: Workspace) {
        guard let remote = connected() else { refused(Self.noMachine); return }
        for s in chats(in: w) { stay(s.id, false); told[s.id] = nil }
        mark(w.id, true)
        let go = atWork(in: w), still = standing(in: w)
        send(go)
        let round = begin(still)
        let n = go.count + still.count
        tell(w.name, n == 0 ? "Its chats run in the cloud from their next message" : "\(n) chat\(n == 1 ? " goes" : "s go") to the cloud, the others with their next message")
        Task {
            guard !still.isEmpty else {
                if go.isEmpty { try? await remote.ensure(waitSeconds: 60) }
                return
            }
            let kept = await ready(still, quiet: true, round: round), still = end(still, round)
            for s in still { if let why = kept[s.id], !why.isEmpty { if Self.opensSoon(why) { later(s) } else if Self.opensLater(why) { dawn.insert(s.id) } else { stayed(s, why) } } }
            // One after the other: a dozen agents that start at the same moment are too much for the Mac.
            let on = still.filter { kept[$0.id] == nil && goesNext($0) && !inCloud($0) && !Self.atWork($0) }
            if let hook = onHook { on.forEach(hook) } else { AppModel.shared.sessions.continueAll(on) }
        }
    }

    /// The machine, also when the app has no key for it yet but this Mac does: nobody has to go to Accounts first.
    private func connected() -> CloudRemote? {
        if let r = remote() { return r }
        return AppModel.shared.vps.importFromEnvFiles() ? remote() : nil
    }

    static let noMachine = "the Agents VPS isn't connected (Accounts › Agents VPS)"

    private func tell(_ title: String, _ line: String, _ s: AgentSession? = nil) {
        DoneToasts.shared.say(title, line, symbol: "icloud.and.arrow.up", chat: s?.id)
    }
    private func refused(_ why: String, _ s: AgentSession? = nil) {
        DoneToasts.shared.say(s.map { "\($0.title.clipped(40)): stays on this Mac" } ?? "Can't move to the cloud", why.prefix(1).uppercased() + why.dropFirst(), symbol: "icloud.slash", went: false, chat: s?.id)
    }

    // MARK: who goes

    /// The chats of a project that can work there: not a job's, a comparison's or what an agent started, which goes with its chat.
    func chats(in w: Workspace) -> [AgentSession] {
        AppModel.shared.sessions.sessions.filter { $0.archivedAt == nil && project(for: $0, marked: false) == w.id }
    }

    /// What works in a project and can go: every chat and sub-chat in it.
    func atWork(in w: Workspace) -> [AgentSession] {
        let model = AppModel.shared
        var out: [AgentSession] = []
        for s in model.sessions.workingSessions {
            guard s.provider == .claude, s.kind != .fan, !s.side, s.archivedAt == nil, !inCloud(s), !asking.contains(s.id) else { continue }
            if model.project(of: s)?.id == w.id { out.append(s) }
        }
        return out.sorted { $0.created < $1.created }
    }

    /// What stands still in it though it isn't done, and goes on with one word (SessionStore.isPaused).
    func standing(in w: Workspace) -> [AgentSession] {
        let store = AppModel.shared.sessions
        return chats(in: w).filter { !inCloud($0) && !asking.contains($0.id) && !Self.atWork($0) && store.isPaused($0) && store.limitRest($0) == nil }
            .sorted { $0.updated > $1.updated }
    }

    /// The project this chat goes with. Nobody's own turns count there: not a job's, nor a sub-session's.
    private func project(for s: AgentSession, marked: Bool = true) -> UUID? {
        guard s.provider == .claude, s.kind != .fan, !s.side, !s.quiet, !s.unattended, AppModel.shared.accounts.account(s.accountId)?.host == nil,
              let w = AppModel.shared.project(of: s), !marked || nexts.contains(w.id) else { return nil }
        return w.id
    }

    /// Its turns go to the cloud.
    func goesNext(_ s: AgentSession) -> Bool {
        guard !nexts.isEmpty || !records.isEmpty else { return false }
        if nexts.contains(s.id) { return true }
        if stays.contains(s.id) { return false }
        if project(for: s) != nil { return true }
        // Its side chats and sub-chats go where it goes.
        guard let p = above(s) else { return false }
        return records[p.id].map { $0.recalled != true && $0.stopped != true } ?? false || goesNext(p)
    }

    /// Its turns stay here from now on, also when its project's go.
    func keepHere(_ s: AgentSession) {
        mark(s.id, false)
        dawn.remove(s.id)
        if goesNext(s) { stay(s.id, true) }
        callOff(s)
    }
    func keepHere(_ w: Workspace) {
        mark(w.id, false)
        for s in chats(in: w) { mark(s.id, false); stay(s.id, false); callOff(s) }
    }

    /// Bring Back: out of the cloud in the middle of its turn, which goes on here.
    func recall(_ s: AgentSession) {
        keepHere(s)
        if records[s.id] != nil { _ = stopCloud(s, back: true) }
    }

    /// A turn began on this Mac (ClaudeEngine, its first line). It goes there when the chat's turns do.
    func turnBegan(_ s: AgentSession) {
        // What came back in the middle ends its turn here, and its chat says so (Place.here).
        if hereOnce.remove(s.id) != nil { if !inCloud(s) { here.insert(s.id) }; return }
        // Left from a turn that was cut off: this one goes again.
        if here.contains(s.id) { here.remove(s.id) }
        guard !inCloud(s), !asking.contains(s.id), goesNext(s), !dawn.contains(s.id) else { return }
        if let hook = goHook { hook(s) } else { send(family(s)) }
    }

    // MARK: the menus

    /// Its rows in a project's menu.
    func menu(_ w: Workspace) -> [MenuEntry] {
        if w.isAssistant || w.isArchived { return [] }
        let send = MenuEntry.item("Send All Chats to Cloud", "icloud.and.arrow.up") { self.pick(w) }
        let there = chats(in: w).filter { inCloud($0) }
        // Chats of it that were sent one by one can be brought back together too.
        guard nexts.contains(w.id) else { return there.isEmpty ? [send] : [send, .item("Bring All Back to This Mac", "icloud.and.arrow.down") { self.keepHere(w); there.forEach(self.recall) }] }
        let back: MenuEntry = there.isEmpty ? .item("Keep on This Mac", "icloud.slash") { self.keepHere(w) }
            : .item("Bring All Back to This Mac", "icloud.and.arrow.down") { self.keepHere(w); there.forEach(self.recall) }
        return atWork(in: w).contains(where: { !goesNext($0) }) ? [send, back] : [back]
    }

    /// What the button on a chat's top line shows and does; nil where there is none.
    /// `here`: its turns go to the cloud, but the one at work now runs on this Mac.
    enum Place: Equatable, CaseIterable { case mac, readying, next, here, cloud, back }
    func place(_ s: AgentSession) -> Place? {
        guard s.provider == .claude, s.kind != .fan, AppModel.shared.accounts.account(s.accountId)?.host == nil else { return nil }
        if inCloud(s) { return off.contains(s.id) || records[s.id]?.recalled == true || returning.contains(s.id) ? .back : .cloud }
        if asking.contains(s.id) { return .readying }
        guard goesNext(s) else { return .mac }
        // Not in the second before a turn that has begun goes there.
        return s.state.busy && here.contains(s.id) || !s.state.busy && s.background > 0 ? .here : .next
    }
}

/// Send to Cloud on a chat's top line, always in sight: one click there. Once it goes there or is there, a click opens the same small menu
/// as the word under the text box (CloudPlace.swift). A right-click has its project too.
struct CloudButton: View {
    @ObservedObject var session: AgentSession
    @State private var open = false

    var body: some View {
        let cloud = CloudHandoff.shared
        if let place = cloud.place(session) {
            Group {
                if let mark = CloudMarks.sign(session, place) { MarkButton(mark: mark, help: Self.help(place)) { open.toggle() } } else {
                    QuietIcon(symbol: Self.symbol(place), size: 13.5, on: place == .cloud, help: Self.help(place)) {
                        if place == .mac { cloud.pick(session) } else { open.toggle() }
                    }
                }
            }
            .popover(isPresented: $open, arrowEdge: .bottom) { PlaceRows(session: session) { open = false } }
            .rightClickMenu { Self.menu(session) }
        }
    }

    static func symbol(_ p: CloudHandoff.Place) -> String {
        switch p {
        case .mac: return "icloud.and.arrow.up"
        case .readying: return "arrow.triangle.2.circlepath.icloud"
        case .back: return "icloud.and.arrow.down"
        case .next: return "cloud"
        case .here: return "laptopcomputer"
        case .cloud: return "cloud.fill"
        }
    }
    static func help(_ p: CloudHandoff.Place) -> String {
        switch p {
        case .mac: return "Send to Cloud: it goes on there by itself"
        case .readying: return "Getting the cloud ready. Click to choose where it runs"
        case .back: return "Coming back to this Mac"
        case .next: return "Runs in the cloud from its next message. Click to choose where it runs"
        case .here: return "Works on this Mac now, and in the cloud from its next message. Click to choose where it runs"
        case .cloud: return "Works in the cloud. Click to choose where it runs"
        }
    }
    @MainActor static func menu(_ s: AgentSession) -> [MenuEntry] {
        let cloud = CloudHandoff.shared
        return cloud.menu(s) + (AppModel.shared.project(of: s).map { cloud.menu($0) } ?? [])
    }
}
