import Foundation
import AppKit

@MainActor
final class SessionStore: ObservableObject {
    private var limitTimer: Timer?
    @Published var sessions: [AgentSession] = [] { didSet { reindex() } }
    @Published var fans: [FanGroup] = []
    /// Files each fan-out run changed (read from its copy of the repo; not saved).
    @Published var fanStats: [UUID: [FileStat]] = [:]
    private let file = Paths.support.appendingPathComponent("sessions.json")
    private let fansFile = Paths.support.appendingPathComponent("fans.json")
    private var saveTask: Task<Void, Never>?
    /// The chats on disk (ChatRows.swift).
    nonisolated static let files = ChatFiles(root: Paths.support)

    init() { load() }

    // Every row of the sidebar asked for its chat, its chats below and their parents, and each question read the whole
    // list: with 437 chats that was most of a second's work each time the page changed. Worked out once per change of
    // the list instead.
    private var byId: [UUID: AgentSession] = [:]
    private var below: [UUID: [AgentSession]] = [:]

    private func reindex() {
        byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        working.formIntersection(byId.keys)
        below = Dictionary(grouping: sessions.filter { $0.parentId != nil }, by: { $0.parentId! })
            .mapValues { $0.sorted { $0.created < $1.created } }
    }

    func session(_ id: UUID?) -> AgentSession? { id.flatMap { byId[$0] } }

    func children(of s: AgentSession) -> [AgentSession] { below[s.id] ?? [] }

    var roots: [AgentSession] {
        // Newest message from you first (not the last change of any kind: streaming chats swapped places all the time).
        sessions.filter { $0.parentId == nil || byId[$0.parentId!] == nil }
            .sorted { $0.lastAsked != $1.lastAsked ? $0.lastAsked > $1.lastAsked : $0.created > $1.created }
    }

    /// Chats with a turn running, or work a finished turn left running. Kept by the chats themselves (AgentSession.state
    /// and background), so the timers that watch working chats never read the others.
    private(set) var working: Set<UUID> = []
    func noteWorking(_ s: AgentSession) {
        if s.state.busy || s.background > 0 { working.insert(s.id) } else { working.remove(s.id) }
        MenuState.shared.note()
    }
    var workingSessions: [AgentSession] { working.compactMap { byId[$0] } }

    // MARK: creating

    @discardableResult
    func create(provider: Provider, cwd: String? = nil, accountId: String = "", parent: AgentSession? = nil,
                kind: SessionKind = .root, title: String? = nil, id: UUID = UUID(), listed: Bool = false) -> AgentSession {
        let folder = cwd ?? parent?.cwd ?? AppModel.shared.defaultFolder
        let s = AgentSession(id: id, provider: provider, title: title ?? AgentSession.unnamed, accountId: accountId, cwd: folder,
                             parentId: parent?.id, kind: kind)
        s.listed = listed
        if let parent {
            s.config = parent.config
            // What a sub-session is told about its report goes to no chat below it: "nobody is watching" and "a report for that agent"
            // were the instructions of side chats and copies you started yourself. One that an agent starts gets its own (startSub).
            s.config.appendSystemPrompt = AgentPrompts.withoutSub(s.config.appendSystemPrompt)
            PermissionModes.carry(parent.config, from: parent.provider, into: &s.config, for: provider)
        } else {
            // The ones you start yourself get what is picked for new chats (`start`, StartOn.swift).
            let usual = StartPick.usual(provider)
            (s.config.model, s.config.effort) = (usual.model, usual.effort)
        }
        if parent == nil, UserDefaults.standard.bool(forKey: Prefs.askBeforeActing) {
            s.config.permissionMode = "default"
            s.config.approval = "on-request"
            s.config.sandbox = "workspace-write"
        }
        s.autoAccount = accountId.isEmpty
        sessions.append(s)
        save()
        if parent == nil { Task { await AppModel.shared.workspaces.ensure(for: folder) } }
        return s
    }

    /// Sends a prompt: picks an account if needed, starts or resumes the agent, then sends.
    /// `answers`: it answers one of the questions the agent left open, so the others stay (AgentSession.reply).
    /// `program`: not written by you just now (a request from outside, a message whose turn has come).
    /// `row`: it stands in the chat already, there without what the app adds to it (a job's, a fan-out run's).
    /// `again`: what the agent hadn't read when the app quit goes out once more, with its id and its rows.
    /// `parts`: the messages this one is made of (Queue.swift), each with a row of its own.
    /// `hop`: the chat moves to another account first (limitHit); without it that is looked at here.
    func send(_ s: AgentSession, _ text: String, images: [String] = [], echo: Bool = true, answers: Bool = false, program: Bool = false, row: String? = nil, again: OnItsWay? = nil, parts: [QueuedMessage] = [], hop: Hop? = nil) async {
        var hop = hop
        // Nothing moves after all: the chat isn't held back for it any more.
        defer { if hop != nil { s.limitMoving = false } }
        // A session deleted meanwhile (a queued message, a resume, a fan-out run) never starts a CLI.
        guard sessions.contains(where: { $0 === s }) else { return }
        let t = text.trimmed
        guard !t.isEmpty || !images.isEmpty else { return }
        let said = parts.isEmpty ? [QueuedMessage(text: t, images: images, byProgram: program ? true : nil)] : parts
        HireDesk.shared.first(s, t)
        // Writing in an archived chat brings it back.
        if s.archivedAt != nil { s.archivedAt = nil }
        // You wrote before the chat went on by itself after a sleep or a quit: what the agent had never read goes first, in the
        // same message. Read here, for the chat forgets it as soon as it works or its goal goes on.
        let lost = s.wasInterrupted && !s.resuming && !s.state.busy ? s.onItsWay : []
        // What went along with it (how goals work, the rule about tables) was never read either, as in sendAgain.
        if !lost.isEmpty { s.forgot() }
        let first = (s.unsaid.map { [$0] } ?? []) + lost.map { QueuedMessage(text: $0.text, images: $0.images) }
        let cut = echo && s.wasInterrupted && !s.resuming && !s.state.busy && s.engineId != nil ? s.wasLeft ? Self.leftNote : Self.cutNote : nil
        s.leftUnknown = false
        let unread = first.isEmpty ? nil : QueuedMessage(text: first.map(\.text).joined(separator: "\n\n"), images: first.flatMap(\.images))
        let out = QueuedMessage.joined((unread.map { [$0] } ?? []) + said), all = out.text, pictures = out.images
        // (What waited in the queue goes out as a program's, but each message says whose it is.)
        if echo { Goals.asked(s, byYou: said.contains { $0.byProgram != true }) } else if row != nil { Goals.askedElsewhere(s) }
        if echo, !program { s.madeYours() }
        // You write in it again: it isn't put away behind your back (PutAway.swift).
        if echo, said.contains(where: { $0.byProgram != true }) { s.archiveWhenDone = false }
        // Working in the cloud (CloudHandoff): no local CLI starts; the message waits until the session is back.
        if CloudHandoff.shared.hold(s, said, echo: echo) { return }
        // Taken from a chat that works there: it begins there as well (CloudTalk.swift).
        let there = !s.state.busy && CloudHandoff.shared.beside(s) != nil
        let accounts = AppModel.shared.accounts
        if accounts.account(s.accountId) == nil {
            // Its account was removed: the transcript lived in that profile, so the new one starts with a recap.
            if !s.accountId.isEmpty, s.engineId != nil || s.forkFrom != nil {
                s.recap = s.recapText(without: s.onItsWay); s.engineId = nil; s.forkFrom = nil
            }
            guard let pick = Router.pick(s.provider, excluding: excludedSiblings(s).union(Router.away(s))) ?? Router.pick(s.provider, excluding: Router.away(s)) else {
                queueUntilFree(s, t, images: images, rows: echo ? said : [])
                return
            }
            s.accountId = pick.account.id
            s.routeNote = "Auto-routed to \(pick.account.label): \(pick.reason)"
        } else if hop == nil, !there, !s.limitMoving, !s.road.taken, let (alt, why) = moveBeforeTurn(s) {
            // Between turns: leave a limited account, or go to one that comes before it (Router.shouldMove). The move itself comes once your
            // message stands in the chat: a long conversation takes a moment, and what you wrote was nowhere to be seen until then.
            if s.engineId != nil {
                hop = Hop(to: alt.account.id, reason: why)
                Router.sent(s, to: alt.account.id)
            } else if s.forkFrom == nil {
                // One that was stopped while it started is still the old account's.
                if s.engine != nil { retireEngine(s, hard: true) }
                s.accountId = alt.account.id
                s.routeNote = "Auto-routed to \(alt.account.label): \(why)"
            }
        }
        if hop != nil { letGoToMove(s) }
        // A new CLI starts for this message: it continues the conversation (its transcript, else a recap of it).
        if blankContinue(s, t) {
            if let h = hop { hop = nil; await carryOver(s, h) }
            return
        }
        if echo, s.isUnnamed { s.title = Self.titleFrom(t.isEmpty ? "Image" : t) }
        // Claude messages carry our id: echoed when the agent reads them (until then a message sent while it works
        // shows as queued and can be taken back), and the point to restore files to.
        let mid = again?.id ?? UUID().uuidString.lowercased()
        let wasBusy = s.state.busy
        var rows = again?.rows ?? (row.map { [$0] } ?? []), whole = echo
        if echo {
            rows = said.map { m in
                var it = Self.userItem(m.text, images: m.images)
                if s.provider != .antigravity { it.meta["msg"] = mid }
                if s.provider == .claude, wasBusy { it.meta["queued"] = "1" }
                s.append(it)
                return it.id
            }
            SessionNamer.shared.nameSoon(s)
        }
        if again != nil, let row = rows.first, let i = s.index(of: row) { whole = s.items[i].meta["msg"] == mid }
        if !wasBusy { s.carried = [:] }
        s.carried[mid] = whole ? unread : QueuedMessage(text: all, images: pictures)
        s.lastPrompt = t
        s.turnPrompt = all
        s.turnImages = pictures
        s.banner = nil
        // A message held for an account is in the chat, where the agent that starts now reads it. Kept, it went out again
        // hours later, with no Cancel button left.
        s.held = nil
        s.atLimit = nil
        if echo, !answers, !wasBusy { s.closeLater() }
        if !wasBusy { s.turnStart = Date(); s.goalSaid = nil }
        if !wasBusy { newEffort(s) }
        // A turn begins with nothing before it. (Going on after a quit, more than one can be waiting.)
        if !wasBusy, !s.resuming { unqueue(s, lost); s.onItsWay = [] }
        let coming = OnItsWay(id: mid, row: rows.first, more: rows.count > 1 ? Array(rows.dropFirst()) : nil, text: all, images: pictures, opens: !wasBusy)
        s.sending(coming)
        s.state = .starting
        s.sends += 1
        let n = s.sends
        // In the order they were written, each once the agent is ready: a second message used to be dropped while the
        // agent still started for the first one.
        await s.gate.enter()
        defer { s.gate.leave() }
        // The start it waited for failed, and the chat says why: neither message went out.
        if s.state.isFailed { return }
        if CloudHandoff.shared.inCloud(s) {
            CloudHandoff.shared.after(s, rows: rows, id: mid, images: pictures) { outgoing(s, all, rows: rows, cut: cut) }
            return
        }
        if there {
            let moved = all.hasPrefix("/") ? nil : takeMovedNote(s)
            let was = (s.briefed, s.tablesTold, s.tablesSaid, s.asidesTold)
            if s.engineId == nil || s.forkFrom != nil { s.briefed = false }
            if await CloudHandoff.shared.startThere(s, outgoing(s, all, rows: rows, cut: cut, moved: moved), images: pictures, id: mid, wanted: { n > s.stopped }) { save(); return }
            (s.briefed, s.tablesTold, s.tablesSaid, s.asidesTold) = was
            if let moved { s.movedNote = moved }
        }
        // Stop, and what you write meanwhile, wait for the move: half a conversation in the other profile helps nobody.
        if let h = hop { hop = nil; await carryOver(s, h) }
        while true {
            // Stop, or the chat deleted, while it waited.
            guard n > s.stopped, sessions.contains(where: { $0 === s }) else { return }
            // On the other provider meanwhile: its account may still have to be picked.
            if accounts.account(s.accountId) == nil {
                guard let pick = Router.pick(s.provider, excluding: Router.away(s)) else { s.state = .idle; queueUntilFree(s, all, images: pictures, rows: []); return }
                s.accountId = pick.account.id
                s.routeNote = "Auto-routed to \(pick.account.label): \(pick.reason)"
            }
            s.state = .starting
            do {
                try await ensureEngine(s)
                break
            } catch is EngineRetired {
                // It goes to the agent that took its place.
            } catch {
                guard n > s.stopped else { return }
                s.append(.error(error.localizedDescription))
                s.state = .failed(error.localizedDescription)
                turnDied(s)
                return
            }
        }
        guard n > s.stopped else { return }
        s.state = .running
        s.nextMessageUUID = mid
        s.sending(coming)
        s.engine?.send(outgoing(s, all, rows: rows, cut: cut, moved: all.hasPrefix("/") ? nil : takeMovedNote(s)), images: pictures)
        if echo, wasBusy { readNow(s, mid, said, answers: answers) }
        // Its card is still open, and it reads this only after that: it waits for you as before.
        if s.state == .running, s.items.contains(where: \.blocks) { s.state = .waiting }
        save()
    }

    /// What you wrote while it works is read now, not once whatever runs is over. (What a program wrote waits for that.)
    /// `answers`: it answers a question that stood open beside the work, not the one that holds it up.
    func readNow(_ s: AgentSession, _ id: String, _ said: [QueuedMessage], answers: Bool = false) {
        guard said.contains(where: { $0.byProgram != true }) else { return }
        if !answers { s.wroteInstead() }
        (s.engine as? ClaudeEngine)?.makeWay(for: id)
        SubSessionBridge.wrote(s)
    }

    /// What the agent gets for a message: your words, and what the app adds to them. `rows`: where it stands in the chat.
    func outgoing(_ s: AgentSession, _ all: String, rows: [String], cut: String? = nil, moved: String? = nil) -> String {
        let named = ChatTags.outgoing(all, known: rows.flatMap { id in s.index(of: id).map { ChatTags.kept(s.items[$0]) } ?? [] }, in: s)
        let more = all.hasPrefix("/") ? "" : [cut, moved, named.note, Beside.news(s, with: all)].compactMap { $0 }.map { "\n\n---\n" + $0 }.joined()
        return ModelCatalog.withUltracode(HireDesk.shared.outgoing(s, Goals.outgoing(s, AgentPrompts.withTables(s, named.text + more))), s.config, provider: s.provider)
    }

    /// These don't wait in an agent's queue any more: they go along with another message.
    private func unqueue(_ s: AgentSession, _ m: [OnItsWay]) {
        for row in m.flatMap(\.rows) { if let i = s.index(of: row), s.items[i].meta["queued"] != nil { s.mutate(row) { $0.meta["queued"] = nil } } }
    }

    /// Before a turn: where an Auto session moves, if anywhere. When its limits already say its account is out, it
    /// moves before the turn instead of waiting for the CLI to fail, even with background work running (that work stops
    /// at the limit anyway). A move to a better one waits for background work, and needs a conversation to carry.
    func moveBeforeTurn(_ s: AgentSession) -> (Outlook, String)? {
        guard s.autoAccount, !s.state.busy, let (alt, why) = Router.shouldMove(s, lastMove: s.lastMove) else { return nil }
        let d = UserDefaults.standard
        let full = Router.outlooks(provider: s.provider).first { $0.account.id == s.accountId }.map { !$0.usable } ?? false
        if full { return d.bool(forKey: Prefs.autoContinue) || d.bool(forKey: Prefs.autoRoute) ? (alt, why) : nil }
        return d.bool(forKey: Prefs.autoRoute) && s.engineId != nil && s.background == 0 ? (alt, why) : nil
    }

    /// A user message as the transcript shows it, with its pictures.
    static func userItem(_ text: String, images: [String]) -> TItem {
        var it = TItem(kind: .user, text: text)
        if !images.isEmpty { it.meta["images"] = images.joined(separator: "\n") }
        ChatTags.keep(&it)
        return it
    }

    /// Every account is limited: keep the message and send it when the first one resets.
    private func queueUntilFree(_ s: AgentSession, _ text: String, images: [String] = [], rows: [QueuedMessage]) {
        // In the chat whatever comes of it: with no account at all, what you had typed was gone.
        for m in rows { s.append(Self.userItem(m.text, images: m.images)) }
        if !rows.isEmpty, s.isUnnamed { s.title = Self.titleFrom(text.isEmpty ? "Image" : text) }
        // A recap from before it (a switch to the other provider, a removed account) lacks it. Your next message can go
        // out before this one does, in its place: the agent then reads it there. Not what strangers wrote: it would stand
        // there as yours.
        let said = "User: " + text.clipped(8000) + "\n"
        if s.config.outside == nil, let r = s.recap, !r.trimmed.isEmpty, !r.hasSuffix(said) { s.recap = r + said }
        let free = Router.outlooks(provider: s.provider).filter { $0.state == .limited }.compactMap(\.freesAt).min()
        guard let free else {
            // It counts as a turn that failed, though none began: a goal tried again every 20 seconds, for as long as the
            // app was open.
            (s.turnStart, s.turnTold) = (Date(), false)
            defer { turnDied(s) }
            s.append(.error("No signed-in \(s.provider.short) account is available. Sign in to one under Accounts."))
            return
        }
        s.held = HeldMessage(text: text, images: images, until: max(Date().addingTimeInterval(30), Self.afterReset(free, Date())))
        s.banner = Self.heldBanner(s.provider, free)
        save()
    }

    static func heldBanner(_ p: Provider, _ free: Date) -> String {
        "Every \(p.short) account is limited. This message sends by itself at \(Dates.clock(free)), when the first one resets."
    }

    /// Messages held back because every account was at its limit go out when the first one is free again. By the clock
    /// and saved with the chat: the wait used to stop while the Mac slept, and quitting the app lost the message.
    /// True when a chat that goes on by itself is starting: the next in line comes after it (startWaiting).
    @discardableResult
    func sendHeld(now: Date = Date(), order: [AgentSession]? = nil, start: Bool = true) -> Bool {
        let begins = sessions.contains { sendingHeld.contains($0.id) && $0.held?.say != nil }
        var oneGoesOn = begins || !start
        for s in order ?? sessions {
            // Not in an archived chat: it would be back in the sidebar. It goes out once you bring the chat back.
            guard let h = s.held, h.paused != true, now >= h.until, !sendingHeld.contains(s.id), !s.state.busy, s.archivedAt == nil else { continue }
            // Closed for a day and more since: it isn't started out of nowhere (as after a quit, cutOff).
            if h.say != nil, now.timeIntervalSince(h.until) > 86_400 {
                (s.held, s.banner, s.atLimit) = (nil, nil, nil)
                s.append(.note("It would have gone on by itself, but that is more than a day ago. Send a message to continue."))
                save()
                continue
            }
            // Chats that go on by themselves, one at a time: a dozen can wait for the same reset, and each starts a CLI.
            if h.say != nil { guard !oneGoesOn else { continue }; oneGoesOn = true }
            sendingHeld.insert(s.id)
            Task {
                // One reading for all that go on together: each started a CLI of every other account to ask for its limits.
                if Date().timeIntervalSince(AppModel.shared.usage.lastRefresh ?? .distantPast) > 30 { await AppModel.shared.usage.refreshAll() }
                sendingHeld.remove(s.id)
                guard s.held == h, !s.state.busy else { return }
                // Used up again meanwhile, by the chats that went first: it waits for the next reset, and no CLI starts for nothing.
                if h.say != nil, holdForReset(s) { return }
                s.held = nil
                s.banner = nil
                await send(s, h.text, images: h.images, echo: false)
            }
        }
        return oneGoesOn && (start || begins)
    }
    private(set) var sendingHeld: Set<UUID> = []
    /// The next chat in line starts in a moment (startWaiting).
    var lineOn: Task<Void, Never>?

    /// The unit checks (--units) start no agent on a real account: one did, with "yes" as its task (24 Dec 2026). Only an account of
    /// a check's own, in the temporary folder. What was refused is a failed check at their end (SelfTest).
    private static let unitsOnly = CommandLine.arguments.contains("--units")
    static var refusedInUnits: [String] = []

    func ensureEngine(_ s: AgentSession) async throws {
        if let e = s.engine, e.isAlive { return }
        if Self.unitsOnly, AppModel.shared.accounts.account(s.accountId)?.home.hasPrefix(NSTemporaryDirectory()) != true {
            Self.refusedInUnits.append(s.title)
            throw EngineError("A unit check may not start an agent on a real account.")
        }
        // Its folder first: the CLI's own words for this were "The file "x" doesn't exist." as the answer to a message.
        var isFolder: ObjCBool = false
        if let a = AppModel.shared.accounts.account(s.accountId), a.host == nil, !(FileManager.default.fileExists(atPath: s.cwd, isDirectory: &isFolder) && isFolder.boolValue) {
            throw EngineError("This chat's folder is gone: \(Paths.tilde(s.cwd)). Put it back to go on here.")
        }
        // Its conversation is in this account's folder before anything resumes it there. That can take a while: moved to another
        // account meanwhile, that one needs it.
        let listed = session(s.id) === s
        var account: String
        repeat { account = s.accountId; await bringContext(s); await readCost(s) } while s.accountId != account && AppModel.shared.accounts.account(s.accountId) != nil
        // Deleted meanwhile, or on the other provider, whose account isn't picked yet.
        guard !listed || session(s.id) === s, s.accountId == account else { throw EngineRetired() }
        if let e = s.engine, e.isAlive { return }
        let e: Engine
        switch s.provider {
        case .claude: e = ClaudeEngine(session: s)
        case .codex: e = CodexEngine(session: s)
        case .antigravity: e = AntigravityEngine(session: s)
        }
        s.engine = e
        // In use again: not one to end for lack of work (endIdleAgents).
        s.updated = Date()
        // A new conversation hasn't heard how goals work, whatever the last one was told.
        if s.engineId == nil || s.forkFrom != nil { s.briefed = false }
        if s.engineId == nil, s.forkFrom == nil { (s.tablesTold, s.tablesSaid, s.costSeen) = (true, false, nil) }
        do {
            if let from = s.forkFrom {
                try await e.start(resume: from, fork: true)
            } else {
                try await e.start(resume: s.engineId, fork: false)
            }
        } catch {
            // Let go of while it started: what went wrong then is not this chat's.
            guard s.engine === e else { throw EngineRetired() }
            // Its program can be up with no conversation open in it. Kept, it took every later message and answered none.
            let was = s.state
            retireEngine(s, hard: true)
            guard error is ThreadLost else { throw error }
            (s.engineId, s.forkFrom, s.forkTurn) = (nil, nil, nil)
            s.state = was
            try await ensureEngine(s)
        }
        guard s.engine != nil else { throw EngineRetired() }
    }

    /// What Claude Code counts on from in the conversation it opens: the last total it wrote there itself ("cost-state"), zero without
    /// one. It is often a little under what was heard last, and taken for a new count the whole bill was added once more: at
    /// every restart, and at every move to another account (26 Dec 2026).
    private func readCost(_ s: AgentSession) async {
        guard s.provider == .claude, let id = s.forkFrom ?? s.engineId, let a = AppModel.shared.accounts.account(s.accountId), a.host == nil,
              let path = Self.claudeTranscript(id, home: a.home, cwd: s.cwd) else { return }
        // The CLI it was just let go of writes its total on its way out.
        await ended(s)
        let total = await Task.detached(priority: .userInitiated) { Self.startingCost(path) }.value
        guard let total, (s.forkFrom ?? s.engineId) == id else { return }
        s.costSeen = Self.countsFrom(total, heard: s.costSeen, copy: s.forkFrom != nil)
    }

    /// A copy starts at the original's total. In its own chat what was spent after the last result (a turn that was cut off, work in the
    /// background) is still to be counted: 17 of 460 chats had 131 dollars of it.
    nonisolated static func countsFrom(_ total: Double, heard: Double?, copy: Bool) -> Double { copy ? total : min(total, heard ?? 0) }

    /// Looked for from the end, where it stands; nil when the last 256 MB don't have it, so that what was heard last still counts.
    nonisolated static func startingCost(_ path: String) -> Double? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let mark = Data("{\"type\":\"cost-state\"".utf8), step: UInt64 = 4 << 20
        guard var end = try? h.seekToEnd() else { return nil }
        let least = end > 256 << 20 ? end - (256 << 20) : 0
        var after = Data()
        while end > least {
            let from = max(least, end > step ? end - step : 0)
            guard (try? h.seek(toOffset: from)) != nil, let d = try? h.read(upToCount: Int(end - from)), !d.isEmpty else { return nil }
            let part = d + after
            if let r = part.range(of: mark, options: .backwards) {
                return ((try? JSONSerialization.jsonObject(with: Data(part[r.lowerBound...].prefix { $0 != 10 }))) as? [String: Any])?["totalCostUSD"] as? Double
            }
            // A line that begins in the part before this one is read whole there.
            after = Data(d.prefix(64 << 10)); end = from
        }
        return least == 0 ? 0 : nil
    }

    // MARK: keeping the conversation

    /// The prompts that ask an agent to continue what it was doing: only for an agent that has the conversation.
    static var continuePrompts: Set<String> {
        let now = [resumePrompt, leftPrompt, netResumePrompt, SleepGuard.resumePrompt, limitResumePrompt, limitOverPrompt, outsidePrompt]
        // And as builds before 74 ended them, in chats saved then.
        return Set(now + [oldResumePrompt] + now.map { $0.replacingOccurrences(of: unfinished, with: "If it was already done, say so in one line.") })
    }

    /// Before a message that starts a new CLI: makes it continue the conversation (prepareContext). True, with a note,
    /// when the message asks to continue but there is nothing to continue: an agent told "continue the task" with no
    /// conversation picks up whatever it finds in the folder (6 Dec 2026, "Greek law scraping").
    func blankContinue(_ s: AgentSession, _ text: String) -> Bool {
        // One that is starting has the conversation it needs already.
        guard s.engine?.isAlive != true, !s.gate.taken else { return false }
        prepareContext(s)
        guard Self.continuePrompts.contains(text), !hasContext(s) else { return false }
        s.append(.note("Nothing to continue: this chat has no conversation saved yet. Send a message to start."))
        save()
        return true
    }

    /// Whether the next CLI starts with the conversation: resuming or forking a transcript, or carrying a recap.
    func hasContext(_ s: AgentSession) -> Bool {
        s.engineId != nil || s.forkFrom != nil || !(s.recap ?? "").trimmed.isEmpty
    }

    /// Before a new CLI starts: it must continue this chat, never start blank. Claude and Codex resume their transcript
    /// when it is on this Mac (`bringContext` puts it into this account's folder); with no transcript to resume,
    /// any chat that already has messages goes along as a recap. This only looks: nothing is copied here.
    func prepareContext(_ s: AgentSession) {
        claimClaudeTranscript(s)
        claimCodexThread(s)
        if s.engineId == nil, s.forkFrom == nil, (s.recap ?? "").trimmed.isEmpty, s.hasHistory { s.recap = s.recapText(without: s.onItsWay) }
    }

    /// The same, and what the next CLI resumes is in its account's folder when this returns. Copied away from the main thread:
    /// a transcript of hundreds of megabytes stood the whole window still.
    func bringContext(_ s: AgentSession) async {
        // One that is on its way there already (a move, a fork made a moment ago) comes first.
        await s.road.enter()
        defer { s.road.leave() }
        prepareContext(s)
        guard let a = AppModel.shared.accounts.account(s.accountId), a.host == nil else { return }
        for id in [s.engineId, s.forkFrom].compactMap({ $0 }) {
            if await bring(id, for: s, to: a) { continue }
            // Moved or switched meanwhile: that one looks for it itself.
            guard s.accountId == a.id, s.provider == a.provider else { return }
            if s.engineId == id { s.engineId = nil }
            if s.forkFrom == id { (s.forkFrom, s.resumeAt, s.forkTurn) = (nil, nil, nil) }
            prepareContext(s)
            save()
        }
    }

    /// True when the account has this conversation where its CLI looks for it, copied there from another folder or another account
    /// on this Mac if need be (a move whose copy missed it).
    private func bring(_ id: String, for s: AgentSession, to a: Account) async -> Bool {
        let home = a.home, cwd = s.cwd
        switch s.provider {
        case .claude:
            if Self.claudeTranscript(id, home: home, cwd: cwd) != nil { return true }
            let homes = [home] + claudeHomes.filter { $0 != home }
            return await Transcripts.offMain { Transcripts.bring(id, from: homes, to: home, fromCwd: cwd, toCwd: cwd) }
        case .codex:
            if CodexThreads.known(id, in: [home]) { return true }
            return await ensureCodexThread(id, on: a)
        case .antigravity:
            return true
        }
    }

    /// The Claude profiles on this Mac.
    var claudeHomes: [String] { AppModel.shared.accounts.accounts.filter { $0.provider == .claude && $0.host == nil }.map(\.home) }

    /// Claude only, on this Mac: makes `--resume` find the transcript. A CLI cut off before it reported its id still
    /// wrote the transcript under the id it was started with (startedId): that becomes the session's id. An id whose
    /// transcript is nowhere on this Mac is dropped, so the chat goes on with a recap instead of a failed resume.
    func claimClaudeTranscript(_ s: AgentSession) {
        guard s.provider == .claude, let a = AppModel.shared.accounts.account(s.accountId), a.host == nil else { return }
        if s.engineId == nil, s.forkFrom == nil, let id = s.startedId {
            s.startedId = nil
            if hasClaudeTranscript(id, for: s) { s.engineId = id; save(); return }
        }
        if let id = s.engineId, !hasClaudeTranscript(id, for: s) { s.engineId = nil; save() }
        if let id = s.forkFrom, !hasClaudeTranscript(id, for: s) { s.forkFrom = nil; s.resumeAt = nil; save() }
    }

    /// The transcript is on this Mac: in this account's folder, or where another account or another project's folder has it.
    func hasClaudeTranscript(_ id: String, for s: AgentSession) -> Bool {
        guard let a = AppModel.shared.accounts.account(s.accountId) else { return false }
        return Transcripts.file(id, homes: [a.home] + claudeHomes.filter { $0 != a.home }, cwd: s.cwd) != nil
    }

    /// The transcript where Claude looks for it: the one written last, when the folder has two names and each has one.
    nonisolated static func claudeTranscript(_ id: String, home: String, cwd: String) -> String? {
        Transcripts.names(cwd).map { home + "/projects/" + $0 + "/" + id + ".jsonl" }
            .compactMap { p in FileStamp.of(URL(fileURLWithPath: p)).map { (p, $0.time) } }.max { $0.1 < $1.1 }?.0
    }

    func stop(_ s: AgentSession) {
        // Stopping means "wait": what was queued for after this turn doesn't go out on its own.
        // (An agent's own stop lets it go: SubSessionBridge sets that mark after this.)
        if !s.upNext.isEmpty { s.upNextPaused = true }
        s.upNextFailed = false
        Goals.stopped(s)
        if CloudHandoff.shared.stopCloud(s) { return }
        // What was sent so far stays here, and what you write next goes out: Stop used to hit the next message instead.
        s.stopped = s.sends
        s.heard()       // nor does a restart send it
        // Still starting: there is no turn to interrupt yet.
        if s.state == .starting {
            s.append(.note("Stopped before the message reached the agent. Send it again when you want it."))
            s.state = .idle
            s.turnPrompt = nil
            s.wasInterrupted = false        // cut off by a quit before: you have seen to it now
            save()
            return
        }
        s.engine?.interrupt()
    }

    /// Messages a stop took back before the agent read them (by the id they went with): first in line over the text box.
    /// After your Stop they wait there for you; after the Mac's sleep or a lost network they go out once the chat goes on.
    /// `unbegun`: no turn had begun with them.
    func handBack(_ s: AgentSession, _ ids: [String], unbegun: Bool = false) {
        s.onItsWay.removeAll { ids.contains($0.id) }
        let rows = s.items.filter { it in it.meta["msg"].map { ids.contains($0) } ?? false }
        // By sleep or a lost network, on the way to the cloud too: the app goes on with it by itself (goOn).
        let again = unbegun && (s.netPaused || CloudHandoff.shared.isLeaving(s))
        if again { s.unbegun = true }
        // On waking the agent was told to continue what it had never heard of, and a new job never ran again.
        let hidden = ids.compactMap { s.carried.removeValue(forKey: $0) }, keep = again && !hidden.isEmpty
        if keep {
            let all = (s.unsaid.map { [$0] } ?? []) + hidden
            s.unsaid = QueuedMessage(text: all.map(\.text).joined(separator: "\n\n"), images: all.flatMap(\.images))
        }
        if !rows.isEmpty {
            s.items.removeAll { it in rows.contains { $0.id == it.id } }
            s.upNext.insert(contentsOf: rows.map { QueuedMessage(text: $0.text, images: Attachments.paths($0)) }, at: 0)
            if s.stopped == s.sends { s.upNextPaused = true }
        } else if !keep, s.items.last(where: { $0.parent == nil && $0.kind != .note })?.kind == .user {
            // Sent with more in it than the chat shows (a fan-out run's, a side chat's first): it stays where it is.
            s.append(.note("Stopped before the message reached the agent. Send it again when you want it."))
        }
        // How goals work may have gone with one of them. Said twice does no harm; not said, the chat never went on.
        if !ids.isEmpty { s.forgot() }
    }

    /// Lets go of a session's CLI (a restart, a move, a provider switch): its own exit handling never runs, so the
    /// running rows, the background count and the busy state are settled here. `hard` ends it at once.
    /// Claude Code takes an effort only when it starts. One that is up with another one ends first, and goes on with the
    /// same conversation: else a slide from Max to Low was only a word, and the most expensive effort kept running.
    func newEffort(_ s: AgentSession) {
        guard let e = s.engine as? ClaudeEngine, e.pid != nil, let was = e.startedEffort,
              was != ModelCatalog.cliEffort(s.config, .claude),
              s.background == 0, !e.holdsGrants, e.wakesAt == nil, !s.gate.taken else { return }
        retireEngine(s, hard: false)
    }

    func retireEngine(_ s: AgentSession, hard: Bool) {
        // What it had been given is gone with it. (What still waits for an agent to start goes to the next one.)
        if s.engine != nil, !s.gate.taken { s.onItsWay = [] }
        if let pid = s.engine?.pid { s.ending = pid }
        if hard { s.engine?.terminate() } else { s.engine?.stop() }
        s.engine = nil
        s.background = 0
        s.settleRows()
        if s.state.busy { s.state = .idle }
    }

    /// The chat's Claude Code, started again if it was ended for lack of work, for what only it can do (undoing its
    /// file changes).
    func claude(_ s: AgentSession) async throws -> ClaudeEngine? {
        guard !CloudHandoff.shared.inCloud(s) else { throw EngineError("the chat is working in the cloud.") }
        await s.gate.enter()
        defer { s.gate.leave() }
        try await ensureEngine(s)
        return s.engine as? ClaudeEngine
    }

    /// Restarts the agent with the current config, resuming the same conversation.
    func restart(_ s: AgentSession) async {
        retireEngine(s, hard: s.state.busy)
        s.append(.note("Restarted with new settings"))
        if s.engineId != nil || s.forkFrom != nil {
            // A message written meanwhile waits for it.
            await s.gate.enter()
            defer { s.gate.leave() }
            do { try await ensureEngine(s) } catch is EngineRetired {} catch { s.append(.error(error.localizedDescription)) }
        }
        save()
    }

    // MARK: forks, sub-sessions, fan-out

    /// Same conversation, continued separately. Claude uses --fork-session, Codex thread/fork.
    /// `cwd` runs the fork in another folder (a fan-out run's own copy of the repo); `carry: false` leaves carrying
    /// the conversation to the caller, for when that folder does not exist yet.
    @discardableResult
    /// `auto`: whether routing may move the fork (Auto). By default a fork keeps its parent's choice, and one put on an
    /// account of its own (Fork on…, a fan-out run) stays there. Forks used to be pinned always, so a sub-session forked
    /// from an Auto chat stayed on an account at its limit.
    func fork(_ s: AgentSession, accountId: String? = nil, auto: Bool? = nil, kind: SessionKind = .fork, title: String? = nil,
              cwd: String? = nil, carry: Bool = true, id: UUID = UUID()) -> AgentSession {
        let child = create(provider: s.provider, cwd: cwd ?? s.cwd, accountId: accountId ?? s.accountId, parent: s, kind: kind,
                           title: title ?? (s.title + " · fork"), id: id)
        child.autoAccount = auto ?? (accountId == nil ? s.autoAccount : false)
        child.items = s.items.map(\.handedDown)
        child.inheritOlder(from: s)
        child.append(.note("Forked from “\(s.title)”"))
        child.costSeen = s.costSeen
        if carry { carryConversation(from: s, to: child) }
        save()
        return child
    }

    /// Forks and immediately starts a task in the fork, so it runs next to the parent, which goes on undisturbed.
    /// `open`: you go there. Else you stay where you are, and a card in this chat shows how it goes.
    func spinOff(_ s: AgentSession, task: String, images: [String] = [], open: Bool = true) async {
        let t = task.trimmed
        guard !t.isEmpty || !images.isEmpty else { return }
        let child = subChat(of: s, title: Self.titleFrom(t.isEmpty ? "Image" : t))
        if open { AppModel.shared.selection = .session(child.id) } else { s.append(SubSessionLink.note(child)) }
        // The chat shows what you wrote; what the app adds to it goes along unseen, as in a side chat (SideChat.ask).
        let it = Self.userItem(t, images: images)
        child.append(it)
        // Its row is there already, so `send` doesn't ask for its name: it kept your whole first line as its title.
        SessionNamer.shared.nameSoon(child)
        save()
        await send(child, t + "\n\n---\n" + Self.subNote, images: images, echo: false, row: it.id)
    }

    static let subNote = "You are a sub-session: this conversation was copied from the main session, which goes on with its own work, maybe in this same folder right now. Do only the task above. Leave what the main session was in the middle of to it, and don't undo changes you didn't make. When you find or change something that the main session has to know to go on right, tell it yourself with send_message of the coworker-code MCP server, id \"main\"; it hears of the rest with its next message. End with a short report of what you did; when it compares things or gives several numbers, begin it with a table. The user reads this themselves: your report goes to no other agent, whatever your instructions say."

    /// The conversation so far in a sub-chat of its own, on another account where there is one. The chat it comes from can be
    /// in the middle of a turn: then it is what was said and done up to here, never half a tool call.
    func subChat(of s: AgentSession, title: String) -> AgentSession {
        let pick = Router.pick(s.provider, excluding: Router.away(s).union([s.accountId]))
        let child = fork(s, accountId: pick?.account.id ?? s.accountId, auto: true, kind: .sub, title: title)
        if let pick { child.routeNote = "Sub-chat on \(pick.account.label): \(pick.reason)" }
        // What the chat's agent hasn't read yet is no part of the conversation: it stays that chat's alone.
        child.items.removeAll { $0.meta["queued"] != nil }
        if child.forkFrom != nil, s.state.busy {
            if s.provider == .claude { child.resumeAt = Self.claudeForkPoint(s.items) }
            else { child.forkTurn = s.items.last { $0.kind == .result && $0.meta["turn"] != nil }?.meta["turn"] }
        }
        save()
        return child
    }

    func markWinner(_ s: AgentSession) {
        if let g = group(ofRun: s) { pick(g, s); return }
        guard let pid = s.parentId else { return }
        for k in sessions where k.parentId == pid { k.pinnedWinner = (k.id == s.id) }
        if let parent = session(pid) { parent.append(.note("Picked “\(s.title)” as the best run")) }
        save()
    }

    // MARK: accounts and limits

    /// Moves a session to another account, with its exact conversation: the transcript is copied into the other
    /// profile and resumed there. Only where that can't be done (a machine elsewhere, Antigravity) a new conversation
    /// starts with a recap of this one.
    func handoff(_ s: AgentSession, to accountId: String, reason: String, resend: String?, images: [String] = [], limit: Bool = false) async {
        guard accountId != s.accountId, AppModel.shared.accounts.account(accountId) != nil else { return }
        letGoToMove(s)
        await carryOver(s, Hop(to: accountId, reason: reason, limit: limit))
        if let resend { await send(s, resend, images: images, echo: false); return }
        // What waited in its queue, and what an agent sent it meanwhile: no turn ends here that would let it go.
        if !s.gate.taken, Self.free(s, queue: true) { sendNextQueued(s) }
    }

    /// A move to another account that a message brings about: it stands in the chat first, and goes out once the move is done (send).
    struct Hop {
        var to: String
        var reason: String
        var limit = false
    }

    /// The first half of a move: its CLI ends.
    private func letGoToMove(_ s: AgentSession) {
        noteLost(s)
        // A message that waits for an agent to start goes to the next one: the chat works on.
        let starting = s.gate.taken && s.state == .starting
        // Mid-turn (a limit): end the CLI at once; closing its input alone would leave it retrying on its own.
        retireEngine(s, hard: s.state.busy)
        if starting { s.state = .starting }
    }

    /// The second half: its conversation goes to the other profile, away from the main thread, and only then the chat is that
    /// account's. A quit in between leaves it where it was, with all of it. No agent starts meanwhile (bringContext), and nothing
    /// begins in it by itself (`limitMoving`).
    private func carryOver(_ s: AgentSession, _ hop: Hop) async {
        let listed = session(s.id) === s, accounts = AppModel.shared.accounts
        s.limitMoving = true
        await s.road.enter()
        defer { s.road.leave(); s.limitMoving = false }
        s.limitMoving = true
        // Deleted, moved there or switched to the other provider while it waited.
        guard !listed || session(s.id) === s, hop.to != s.accountId, let to = accounts.account(hop.to), to.provider == s.provider else { return }
        // One that started while this waited is the old account's.
        if s.engine != nil { letGoToMove(s) }
        let was = s.accountId, from = accounts.account(was)
        await ended(s)
        // A conversation whose CLI was cut off before it reported its id still moves along.
        claimClaudeTranscript(s)
        var whole = true
        if let id = s.engineId { whole = await carry(id, from: from, to: to, cwd: s.cwd) }
        guard !listed || session(s.id) === s, s.accountId == was, s.provider == to.provider else { return }
        if !whole {
            // Different machine (VPS): start fresh there, carrying a recap of the conversation.
            s.recap = s.recapText(without: s.onItsWay)
            s.engineId = nil
        }
        let name = from?.label ?? "previous account"
        s.accountId = to.id
        s.lastMove = Date()
        s.routeNote = "Moved from \(name) to \(to.label): \(hop.reason)"
        var note = TItem.note(hop.limit ? "\(name) hit its limit. \(to.label) has it from here." : "Continuing on \(to.label) · \(hop.reason)")
        if hop.limit { note.meta[NapRow.key] = name }
        s.append(note)
        save()
    }

    /// The CLI it was just let go of writes its last lines on its way out: copied before that, they were missing on the other account.
    /// Two seconds at most.
    private func ended(_ s: AgentSession) async {
        guard let pid = s.ending else { return }
        for _ in 0..<40 {
            guard kill(pid, 0) == 0 else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Only now: a move that begins meanwhile waits for it too.
        if s.ending == pid { s.ending = nil }
    }

    /// The whole conversation is in the other account's profile afterwards.
    private func carry(_ id: String, from a: Account?, to b: Account, cwd: String) async -> Bool {
        guard let a, a.host == nil, b.host == nil else { return false }
        let old = a.home, new = b.home
        switch b.provider {
        case .claude:
            // Its own account has the latest of it; only if that lost it, whichever was written last.
            let homes = [old] + claudeHomes.filter { $0 != old }
            return await Transcripts.offMain { Transcripts.bring(id, from: homes, to: new, fromCwd: cwd) }
        case .codex:
            let homes = codexHomes
            return await Transcripts.offMain { CodexThreads.copy(id, from: old, to: new) && CodexThreads.ensure(id, in: new, from: homes) }
        case .antigravity:
            return false
        }
    }

    /// Moves a session to the other CLI (a model from the other provider was picked, or it was dropped on an account
    /// of the other provider). The new agent starts fresh and carries a recap of the conversation.
    /// False when it stays: only Claude Code can be held to what a chat may do that something outside started.
    @discardableResult
    func switchProvider(_ s: AgentSession, to p: Provider, accountId: String = "", model: String = "") -> Bool {
        guard p != s.provider else { return true }
        guard s.config.outside == nil || p == .claude else {
            if s.items.last?.text != Self.staysHere { s.append(.note(Self.staysHere)) }
            save()
            return false
        }
        retireEngine(s, hard: s.state.busy)
        let started = s.engineId != nil || !s.items.isEmpty
        if started { s.recap = s.recapText(without: s.onItsWay) }
        s.engineId = nil
        s.forkFrom = nil
        let pick = StartPick(of: s).with(p, model: model)
        PermissionModes.carry(s.config, from: s.provider, into: &s.config, for: p)
        s.provider = p
        s.accountId = accountId
        s.autoAccount = accountId.isEmpty
        (s.config.model, s.config.effort) = (pick.model, pick.effort)
        s.info = nil
        let mode = PermissionModes.kind(s.config, p)
        // Said when it isn't free to do anything: the two don't have the same modes.
        let may = mode == .bypass ? "" : p == .codex && mode == .plan ? " It only reads, and asks before anything else." : " Permissions: \(PermissionModes.current(s).short)."
        if started { s.append(.note("Switched to \(p.name). The conversation so far goes along as a recap." + may)) }
        s.lastMove = Date()
        save()
        return true
    }
    static let staysHere = "Something outside started this chat, so it stays in Claude Code: only there it keeps to what the job may do."

    /// Drag and drop: put a session on a chosen account (pins it there; Auto turns off).
    func move(_ s: AgentSession, to a: Account) async {
        if a.provider != s.provider {
            guard switchProvider(s, to: a.provider, accountId: a.id) else { return }
        } else if s.engineId != nil {
            // Before it goes: the move takes a moment, and nothing sends it elsewhere meanwhile.
            s.autoAccount = false
            await handoff(s, to: a.id, reason: "moved by you", resend: nil)
        } else {
            s.accountId = a.id
            s.routeNote = "Placed on \(a.label) by you"
        }
        s.autoAccount = false
        save()
    }

    /// Copies a Claude transcript into another profile so `--resume` finds it there (Transcripts.swift). With `toCwd`, it goes into
    /// that folder's transcript folder instead (Claude looks transcripts up by working folder).
    @discardableResult
    func copyClaudeTranscript(sessionId: String, from: String, to: String, toCwd: String? = nil, fromCwd: String? = nil) async -> Bool {
        let accounts = AppModel.shared.accounts
        guard let a = accounts.account(from), let b = accounts.account(to), a.host == nil, b.host == nil else { return false }
        let old = a.home, new = b.home
        return await Transcripts.offMain { Transcripts.bring(sessionId, from: [old], to: new, fromCwd: fromCwd, toCwd: toCwd) }
    }

    /// Copies every file of `src` under `dst`, replacing older copies; files only in `dst` stay.
    nonisolated static func mergeCopy(_ src: URL, into dst: URL) { Transcripts.merge(src, into: dst) }

    /// True when both paths lead to the same file (symlinked folders included).
    nonisolated static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: a.path), fm.fileExists(atPath: b.path) else {
            return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
        }
        let ia = try? fm.attributesOfItem(atPath: a.path), ib = try? fm.attributesOfItem(atPath: b.path)
        if let na = ia?[.systemFileNumber] as? Int, let nb = ib?[.systemFileNumber] as? Int,
           let da = ia?[.systemNumber] as? Int, let db = ib?[.systemNumber] as? Int {
            return na == nb && da == db
        }
        return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }

    /// Where a session goes when its account hits its limit: the account with the most room, resending the turn that
    /// failed (or asking it to continue, for a turn the CLI started by itself).
    struct LimitMove {
        let to: Outlook
        let reason: String
        let resend: String
        let images: [String]
    }

    static let limitResumePrompt = "The last turn stopped because the account hit its usage limit. The conversation has moved to another account with room: continue from where it stopped."

    /// Nil when it stays: Auto is off (the session's own or the app's), no account has room, or it moved for a limit
    /// less than a minute ago (the new account is out too: the user decides).
    func limitMove(_ s: AgentSession, now: Date = Date()) -> LimitMove? {
        guard UserDefaults.standard.bool(forKey: Prefs.autoContinue), s.autoAccount else { return nil }
        if let m = s.lastLimitMove, now.timeIntervalSince(m) < 60 { return nil }
        guard let alt = Router.pick(s.provider, excluding: Router.away(s).union([s.accountId])) else { return nil }
        let name = AppModel.shared.accounts.account(s.accountId)?.label ?? "The previous account"
        return LimitMove(to: alt, reason: "\(name) hit its limit", resend: s.turnPrompt ?? Self.limitResumePrompt,
                         images: s.turnPrompt == nil ? [] : s.turnImages)
    }

    /// Tests take the move here instead of running it (no CLI starts).
    var limitMoveHook: ((AgentSession, LimitMove) -> Void)?

    /// Called by engines when the provider says the account is out of usage (`text`: the CLI's own words, which may
    /// name the reset). True when the session is moving: the engine then shows nothing of it, since the move ends
    /// that CLI and the next account answers the same turn. False: the engine shows the message once.
    /// `guess`: nobody said it, the app's own numbers do. They stay as they are, and nothing is kept as the CLI's word.
    @discardableResult
    func limitHit(_ s: AgentSession, text: String? = nil, guess: Bool = false) -> Bool {
        if s.limitMoving { return true }
        // Said by its run in the cloud: that one goes on over there or comes back (CloudRelay). Nothing moves here meanwhile.
        if CloudHandoff.shared.inCloud(s) { return CloudHandoff.shared.limitSaid(s, text) }
        let usage = AppModel.shared.usage
        // Routing knows at once, even when no live event came or the last reading still shows room.
        if !guess { usage.markLimited(s.accountId, text: text) }
        if limitMoveHook == nil { Task { await usage.refreshAll() } }
        guard let move = limitMove(s) else {
            let name = AppModel.shared.accounts.account(s.accountId)?.label ?? "This account"
            let alt = Router.pick(s.provider, excluding: Router.away(s).union([s.accountId]))
            s.banner = "\(name) hit its usage limit." + (alt.map { " \($0.account.label) has \(Int($0.headroom))% left." } ?? "")
            // The CLI said so, and its turn ends here: the chat goes on by itself once there is room. (A CLI that only sits there
            // retrying is still at work, and is moved as soon as another account has room: watchLimits.)
            if text != nil { holdForReset(s) }
            return false
        }
        s.limitMoving = true
        s.lastLimitMove = Date()
        Router.sent(s, to: move.to.account.id)
        // A message still on its way to this agent goes on to the next one by itself (send). What it had been given and hadn't
        // read goes there too: of two messages written in the middle of a turn, only the last one did (25 Dec 2026).
        let onItsWay = s.gate.taken, unread = onItsWay ? [] : s.onItsWay
        s.banner = nil
        s.atLimit = nil
        noteLost(s, limit: true)
        // Its CLI ends now: what it still prints (the limit again, from each agent, then the error result) is dropped.
        retireEngine(s, hard: true)
        if let hook = limitMoveHook { hook(s, move); return true }
        // The move is over before the turn is sent again: while the next agent starts it can be replaced as well (another model,
        // another account), and the turn then goes to the one after it.
        let hop = Hop(to: move.to.account.id, reason: move.reason, limit: true)
        Task {
            if onItsWay {
                await handoff(s, to: hop.to, reason: hop.reason, resend: nil, limit: true)
                s.limitMoving = false
            } else if unread.isEmpty {
                await send(s, move.resend, images: move.images, echo: false, hop: hop)
            } else {
                await sendAgain(s, unread, goOn: Self.limitResumePrompt, hop: hop)
            }
        }
        return true
    }

    /// A working session whose account is out (its limits say so) and that has shown nothing new for 30 seconds is
    /// moved, as if the CLI had reported the limit: a CLI at its limit can sit retrying without ever saying so.
    func watchLimits(now: Date = Date()) {
        guard UserDefaults.standard.bool(forKey: Prefs.autoContinue) else { return }
        for s in workingSessions where s.state.busy && s.autoAccount && s.state != .waiting {
            guard now.timeIntervalSince(s.updated) > 30,
                  let cur = Router.outlooks(provider: s.provider).first(where: { $0.account.id == s.accountId }),
                  cur.state == .limited, !cur.usable else { continue }
            limitHit(s, guess: true)
        }
    }

    func startLimitWatch() {
        guard limitTimer == nil else { return }
        limitTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.sessions.tenSeconds() }
        }
        limitTimer?.tolerance = 2
        let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { AppModel.shared.sessions.letGo(); AppModel.shared.sessions.endIdleAgents(); AppModel.shared.sessions.tidyFiles() }
        }
        t.tolerance = 15
        tidyFiles()
    }

    private var tidied: Date?
    /// At launch and once an hour: what the app keeps and nobody needs any more. Only at launch, an app left open for days filled the
    /// disk with pictures.
    func tidyFiles(now: Date = Date()) {
        guard Lifecycle.ownsData, now.timeIntervalSince(tidied ?? .distantPast) > 3600 else { return }
        let launch = tidied == nil
        tidied = now
        let homes = claudeHomes
        Task.detached(priority: .utility) { ToolImages.tidy(); KeptFiles.tidy(); Transcripts.sweep(homes) }
        // The chats that go on after a launch begin first.
        let recorder = UsageRecorder.shared
        OnePicture.tidy(homes, kept: Set(CloudHandoff.shared.records.values.map(\.transcript)), after: launch ? 180 : 0) { recorder.exchange($0) }
    }

    /// Every ten seconds. What starts a turn by itself is for the app people use alone: a developer run or a second copy
    /// has the same chats, and put a second agent to work in each of them, on the real account, in the real folder.
    func tenSeconds(primary: Bool? = nil, now: Date = Date()) {
        watchLimits(now: now)
        guard primary ?? Lifecycle.isPrimary else { return }
        startWaiting(now: now)
        PutAway.tick()
    }

    /// A turn that ended without its end being told: the CLI couldn't start, or it died. What waits for the end of a turn
    /// hears of it here, as of a failed one. Nothing did, so a goal started its next turn every 20 seconds, without end,
    /// and one continued after a relaunch never went on.
    func turnDied(_ s: AgentSession) {
        guard !s.turnTold else { return }
        s.turnTold = true
        s.heard()
        if s.resuming || s.wasInterrupted { s.resuming = false; s.wasInterrupted = false }
        Goals.turnEnded(s, died: true)
        holdQueue(s)
        save()
    }

    func turnFinished(_ s: AgentSession) {
        s.turnTold = true
        s.heard()
        s.turnPrompt = nil
        s.turnImages = []
        s.openQuestionsLast()
        if s.resuming || s.wasInterrupted { s.resuming = false; s.wasInterrupted = false; save() }
        // A chat that keeps going isn't done: its next turn starts by itself (Goals.swift).
        if !Goals.turnEnded(s), !goesOnLater(s), s.held?.paused != true { AppModel.shared.notifyFinished(s) }
        // Codex and Antigravity limits are cheap to re-read after a turn, and so is a guest's credit. Claude sessions report theirs live
        // (rate_limit_event).
        if let a = AppModel.shared.accounts.account(s.accountId), a.provider != .claude || Guests.isGuest(a) {
            let codex = s.engine as? CodexEngine
            // Codex's own process answers this; starting another one after every turn was half a second of work each.
            Task { if await codex?.readLimits() != true { await AppModel.shared.usage.refresh(a) } }
        }
        if fans.contains(where: { $0.judgeSessionId == s.id }) { applyVerdict(s) }
        if let g = group(ofRun: s) { Task { await refreshStats(s, in: g) } }
        upNextAfterTurn(s)
        CloudHandoff.shared.turnEnded(s)
        // What this turn showed from a folder the Mac empties at its next restart.
        let said = s.items.reversed().prefix { $0.kind != .user }.filter { $0.kind == .assistant && $0.text.contains("/") }.map(\.text)
        if !said.isEmpty { Task.detached(priority: .utility) { for t in said { let f = KeptFiles.named(t); if !f.isEmpty { KeptFiles.keep(f) } } } }
    }

    // MARK: housekeeping

    func delete(_ s: AgentSession) {
        AppModel.shared.jobs.putAway(s, deleted: true)
        for g in fans(of: s) { deleteFan(g) }
        for k in children(of: s) { delete(k) }
        s.engine?.stop()
        KeptServers.shared.stop(s)
        TerminalStore.shared.close(s.id.uuidString)
        AppModel.shared.subs.gone(s)
        sessions.removeAll { $0.id == s.id }
        save()
    }

    /// Quitting saves first (a session mid-turn is marked to continue next time), then ends every CLI at once.
    func stopAll(quitting: Bool = false) {
        if quitting {
            KeptServers.shared.note(sessions)
            saveNow(all: true)
            flushSaves()
            if Lifecycle.isPrimary { MemoryGuard.shared.beforeQuit() }
            KeptServers.shared.quit()
            for s in sessions { s.engine?.terminate() }
            return
        }
        for s in sessions { s.engine?.stop() }
        saveNow(all: true)
        flushSaves()
    }

    private func excludedSiblings(_ s: AgentSession) -> Set<String> {
        guard s.kind == .fan, let pid = s.parentId else { return [] }
        return Set(sessions.filter { $0.parentId == pid && $0.id != s.id }.map(\.accountId))
    }

    nonisolated static func titleFrom(_ text: String) -> String {
        // What was typed, not the quote above it; a message that is only a quote takes the quote's words.
        let lines = text.split(separator: "\n").map(String.init)
        let typed = lines.first { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let first = typed ?? lines.first.map { String($0.drop { $0 == ">" || $0 == " " }) } ?? text
        return first.trimmed.clipped(60)
    }

    static let netResumePrompt = "Your last turn stopped after 10 failed tries to reach the API (the network was down or the Mac was asleep). Check where things stand, then continue the task from there. \(SessionStore.unfinished)"

    /// Sessions stopped by failed API calls (ClaudeEngine.apiRetry) continue: the Mac woke, the network came back, or
    /// the app opened. One every 2 seconds.
    func resumeNetPaused(_ why: String) async {
        guard Lifecycle.isPrimary else { return }
        // At work in spite of the mark (stopped for sleep, it went straight on with a message of yours it hadn't read):
        // there is nothing to resume, and nothing holds its goal.
        for s in sessions where s.netPaused && s.state.busy { s.netPaused = false; _ = SleepGuard.shared.takePaused(s.id) }
        for s in sessions where s.netPaused && s.engineId == nil { claimClaudeTranscript(s) }
        for s in sessions where s.netPaused && !s.state.busy && s.archivedAt == nil {
            guard s.netPaused, !s.state.busy, await goOn(s, why + ": continuing where it stopped.") else { continue }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// A paused chat goes on. False when nothing of it had begun and nothing waits to be sent: only you can start that
    /// (`byHand`), and whoever waits for it is not told any more that it comes back.
    @discardableResult
    func goOn(_ s: AgentSession, _ note: String, byHand: Bool = false) async -> Bool {
        // Stopped by the Mac's sleep (SleepGuard) rather than by failed API calls: its own prompt.
        let unsaid = s.unsaid, unbegun = s.unbegun, slept = SleepGuard.shared.takePaused(s.id)
        if unsaid == nil, unbegun || s.engineId == nil {
            // Your message was taken back into the queue before the agent read it.
            if !s.upNext.isEmpty, byHand || !s.upNextPaused || s.upNextFailed {
                let m = takeQueued(s)
                (s.netPaused, s.upNextPaused) = (false, false)
                await send(s, together: m)
                return true
            }
            // You took it out of the queue meanwhile, or hold it there: the turn before it had ended, so all is done.
            if unbegun { s.netPaused = false; save(); return false }
            guard byHand else { return false }
        }
        s.netPaused = false
        s.append(.note(note))
        await send(s, unsaid?.text ?? (slept ? SleepGuard.resumePrompt : Self.netResumePrompt), images: unsaid?.images ?? [], echo: false)
        return true
    }

    /// How every note to go on ends: after a quit, a sleep, a lost network, a limit, a move.
    nonisolated static let unfinished = "If the user's last message has no finished answer yet, give it in full now: notes you wrote while working don't count as one. Only if the answer or the work was already complete, say so in one line."
    static let resumePrompt = "Coworker Code was closed while you were working on this, so your last turn was cut off (any background agents, commands or monitors you started have stopped). Check where things stand, then continue the task from there. If the user's last message has no finished answer yet, give it in full now: notes you wrote while working don't count as one. Only if the answer or the work was already complete, say so in one line."
    /// Its words until build 73, in chats saved then. "If it was already done" let an agent take its own notes for the answer to what
    /// you had asked (26 Dec 2026).
    static let oldResumePrompt = "Coworker Code was closed while you were working on this, so your last turn was cut off (any background agents, commands or monitors you started have stopped). Check where things stand, then continue the task from there. If it was already done, say so in one line."

    /// What goes along when you write in a chat that was cut off, before it went on by itself.
    static let cutNote = "(From Coworker Code, not from the user.) Coworker Code was closed while you were working on this, so your last turn was cut off, and any background agents, commands or monitors you started have stopped. Do what the user says here, and finish what was cut off too, unless they say otherwise."

    /// The same for a chat that was between two turns, with work left running that would have woken it (AgentSession.leftRunning).
    static let leftPrompt = "Coworker Code was closed while work you had left running in the background was still going, so all of it has stopped (agents, commands, monitors, alarms and schedules). Check where that work stands, start again only what is still needed (a server or a watch too), and go on from there. If nothing is left to do, say so in one line."
    static let leftNote = "(From Coworker Code, not from the user.) Coworker Code was closed while work you had left running in the background was still going, so all of it has stopped (agents, commands, monitors, alarms and schedules). Do what the user says here, and start again what is still needed of that work too, unless they say otherwise."

    /// Chats saved by a build before 64, which didn't say that work was left running: their rows show it, as the build that
    /// closed left them. Looked up once, at the first launch after it.
    private var leftSearch: Task<Void, Never>?
    func findLeft() async {
        let ids = sessions.filter { $0.leftUnknown && !$0.state.busy }.map(\.id), files = Self.files
        guard !ids.isEmpty else { return }
        let found = await Task.detached(priority: .userInitiated) { ids.filter { files.leftRunning($0) } }.value
        for id in ids {
            guard let s = session(id), s.leftUnknown else { continue }
            s.leftUnknown = false
            if found.contains(id), !s.state.busy, s.archivedAt == nil { s.markLeft() }
        }
    }

    /// Done, with nothing but its page's server left running, by its rows: nobody looked at it before the app was gone (a crash), or an
    /// older build saved it. The app starts that itself, and the chat sleeps on.
    func findServers() async {
        let files = Self.files
        for s in sessions where s.wasLeft && s.onItsWay.isEmpty && s.archivedAt == nil {
            let id = s.id, folder = s.cwd
            let k = await Task.detached(priority: .userInitiated) { KeptServers.guess(files.savedRows(id), chat: folder) }.value
            if let k, s.wasLeft, !s.state.busy { s.sleepsOn(k) }
        }
    }

    /// At launch, before the accounts are looked up (that takes a few seconds): what goes on by itself says so. Its row had a
    /// pause sign and "Send a message to continue" until its turn came (Minas, 25 Dec 2026: "when I clicked update, it didn't
    /// continue ongoing sessions").
    func lineUp(primary: Bool? = nil) {
        func line() { for s in sessions where s.inLine == nil && !s.state.busy && comesBack(s, primary: primary) { s.inLine = Date() } }
        line()
        guard primary ?? Lifecycle.isPrimary, sessions.contains(where: { $0.leftUnknown || $0.wasLeft }) else { return }
        leftSearch = Task { await findLeft(); await findServers(); line() }
    }

    /// Who goes on first: the chats you have in front of you, then sub-sessions (a parent that waits on them would only wait
    /// again), and of each the one you wrote in last.
    static func line(_ cut: [AgentSession], inView: [UUID]) -> [AgentSession] {
        func place(_ s: AgentSession) -> Int { inView.firstIndex(of: s.id) ?? inView.count + (s.parentId == nil ? 1 : 0) }
        return cut.sorted { (place($0), $1.lastAsked) < (place($1), $0.lastAsked) }
    }

    /// Between two that go on: half a second, and two while the Mac is far behind (it was just started, or is short of memory). With
    /// a dozen agents at work, three times its cores is an ordinary day: that must not slow an update down.
    nonisolated static func gap(load: Double, cores: Int) -> Double { load > 4 * Double(cores) ? 2 : 0.5 }
    nonisolated static func gapNow() -> Double {
        var l = [0.0]
        return gap(load: getloadavg(&l, 1) == 1 ? l[0] : 0, cores: ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Continues every session whose turn the app's quitting cut off (within the last day): those in front of you at once, the
    /// others one after the other (`gap`), so a restart doesn't start a dozen CLIs at the same moment. None waits for the one
    /// before it to be ready. Settings › Sessions can turn it off; the row's icon then stays.
    func resumeInterrupted(primary: Bool? = nil, pause: Double? = nil) async {
        guard primary ?? Lifecycle.isPrimary else { return }
        defer { for s in sessions where s.inLine != nil { s.inLine = nil } }
        if let t = leftSearch { await t.value; leftSearch = nil } else { await findLeft(); await findServers() }
        // CLIs a killed run left behind would work beside the resumed sessions: end them first.
        // A session whose CLI was still running was mid-turn, whatever the file says: it continues too.
        for id in await Lifecycle.stopOrphans(of: Set(sessions.map(\.id))) {
            // (One that only kept a page's server on had nothing to finish.)
            if let s = session(id), s.engineId != nil || s.startedId != nil, !s.state.busy, s.servers.isEmpty { s.wasInterrupted = true }
        }
        // In the cloud nothing was cut off: the run went on there without this Mac, with all it has running.
        for s in sessions where s.wasInterrupted && CloudHandoff.shared.inCloud(s) { (s.wasInterrupted, s.inLine) = (false, nil) }
        // Cut off before the CLI reported its id (the app froze on the first message): resume the transcript it wrote.
        // One with no transcript at all is not told to continue: to a blank agent that starts something else. It gets what it
        // hadn't read. (Nothing was sent again, and a new chat stood there with your message and no answer, 25 Dec 2026.)
        for s in sessions where s.wasInterrupted {
            if s.engineId == nil { claimClaudeTranscript(s) }
            await findUnread(s)
        }
        let kept = sessions.filter { !$0.servers.isEmpty && $0.archivedAt == nil }, on = UserDefaults.standard.bool(forKey: Prefs.resumeInterrupted)
        let starting = Task { await KeptServers.shared.begin(kept, on: on, pause: pause ?? 0.5) }
        defer { save() }
        let inView = AppModel.shared.chatsInView
        let line = Self.line(cutOff(resume: UserDefaults.standard.bool(forKey: Prefs.resumeInterrupted)), inView: inView)
        for s in line where s.inLine == nil { s.inLine = Date() }
        var going: [Task<Void, Never>] = []
        for s in line {
            // Still here, still cut off and idle: deleted or already continued by hand meanwhile is skipped.
            guard session(s.id) === s, s.wasInterrupted, !s.state.busy else { s.inLine = nil; continue }
            s.resuming = true
            let again = s.onItsWay, begun = again.first?.opens != true, left = s.wasLeft
            s.append(.note(left ? "\(AppInfo.name) closed and ended what this had left running. Going on from there." : begun || again[0].row == nil ? "\(AppInfo.name) closed while this was working. Continuing where it stopped." : "\(AppInfo.name) closed before the agent had read this. Sending it again."))
            going.append(Task {
                await sendAgain(s, again, goOn: left ? Self.leftPrompt : Self.resumePrompt)
                s.inLine = nil
                // It never got to a turn (Stop while it started, nothing to continue): there is none to wait for.
                if !s.state.busy, s.resuming { s.resuming = false; s.wasInterrupted = false }
            })
            if !inView.contains(s.id) { try? await Task.sleep(for: .seconds(pause ?? Self.gapNow())) }
        }
        for g in going { await g.value }
        await starting.value
    }

    /// What an agent had been given and never read goes to the one after it, in order. Written in the middle of a turn, that turn
    /// is told to go on first.
    /// `hop`: to an agent on another account, so the chat moves before the first of them.
    private func sendAgain(_ s: AgentSession, _ unread: [OnItsWay], goOn: String, hop: Hop? = nil) async {
        let stopped = s.stopped
        var hop = hop
        // How goals work may have gone with one of them (as in handBack).
        if !unread.isEmpty { s.forgot() }
        if unread.first?.opens != true { await send(s, goOn, echo: false, hop: hop); hop = nil }
        for (i, m) in unread.enumerated() {
            // The one before it couldn't go out, or you stopped it.
            guard i == 0 && m.opens || s.state.busy && s.stopped == stopped else { return }
            await send(s, m.text, images: m.images, echo: false, again: m, hop: hop)
            hop = nil
        }
    }

    /// The chats a quit cut off that go on now. One that doesn't (Settings, archived, or left more than a day ago) waits
    /// for you with all it has: its goal used to start it a minute after the chat had said that it would not go on.
    func cutOff(resume: Bool, now: Date = Date()) -> [AgentSession] {
        func old(_ s: AgentSession) -> Bool { now.timeIntervalSince(max(s.updated, s.goal?.nextAt ?? s.updated)) >= 86_400 }
        for s in sessions where s.goal?.runs == true || s.wasInterrupted {
            guard !CloudHandoff.shared.inCloud(s), old(s) || s.wasInterrupted && !resume || s.archivedAt != nil else { continue }
            if s.wasInterrupted { holdQueue(s) }
            Goals.hold(s, s.archivedAt != nil ? "You archived it" : old(s) ? "It was left more than a day ago" : "\(AppInfo.name) closed while it worked")
        }
        let cut = sessions.filter { wasCut($0, now: now) }
        if resume { return cut }
        for s in cut { s.append(.note(s.wasLeft ? "\(AppInfo.name) closed and ended what this had left running. Send a message to continue." : s.onItsWay.first?.opens == true ? "\(AppInfo.name) closed before the agent had read this. It goes along with your next message." : "\(AppInfo.name) closed while this was working. Send a message to continue.")) }
        return []
    }

    private func wasCut(_ s: AgentSession, now: Date) -> Bool { s.wasInterrupted && !CloudHandoff.shared.inCloud(s) && (s.engineId != nil || !s.onItsWay.isEmpty) && s.archivedAt == nil && now.timeIntervalSince(s.updated) < 86_400 }

    /// What the agent of a chat that was cut off had been sent and never read. Its transcript has the last word: an agent that
    /// outlived the app, or was quicker than the last save, may have read it since, and would do it twice.
    func findUnread(_ s: AgentSession) async {
        if s.waysUnknown {
            // Saved by a build before 58: a message of yours with nothing after it, where that can be looked up or no agent had begun.
            let last = s.items.last { $0.parent == nil && $0.kind != .note }
            let row = last?.kind == .user && (s.engineId == nil || s.provider == .claude && last?.meta["msg"] != nil) ? last : nil
            s.foundOnItsWay(row.map { [OnItsWay(id: $0.meta["msg"] ?? UUID().uuidString.lowercased(), row: $0.id, text: $0.text, images: Attachments.paths($0), opens: true)] } ?? [])
        }
        guard s.provider == .claude, !s.onItsWay.isEmpty, let id = s.engineId, let a = AppModel.shared.accounts.account(s.accountId), a.host == nil else { return }
        // Also where another account has it: a move can have been cut off, and what was read there isn't sent again.
        let ids = s.onItsWay.map(\.id), homes = [a.home] + claudeHomes.filter { $0 != a.home }, cwd = s.cwd
        let read = await Task.detached { Transcripts.file(id, homes: homes, cwd: cwd).map { Self.readMessages(ids, in: $0) } ?? [] }.value
        if let i = s.onItsWay.lastIndex(where: { read.contains($0.id) }) { s.onItsWay.removeSubrange(...i) }
    }

    /// Which of these messages a transcript of Claude Code has: one that begins a turn keeps our id as its own, one read in the
    /// middle of a turn as its source. (A line in its queue alone says nothing.) A file can be over 100 MB: searched as bytes.
    nonisolated static func readMessages(_ ids: [String], in file: String) -> Set<String> {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe) else { return [] }
        return d.withUnsafeBytes { h in
            guard let base = h.baseAddress else { return [] }
            return Set(ids.filter { id in
                ["\"uuid\":\"\(id)\"", "\"source_uuid\":\"\(id)\""].contains { n in let b = Array(n.utf8); return memmem(base, h.count, b, b.count) != nil }
            })
        }
    }

    /// Cut off by a quit and next in line to go on (one every two seconds): it isn't done.
    func comesBack(_ s: AgentSession, primary: Bool? = nil, now: Date = Date()) -> Bool {
        (primary ?? Lifecycle.isPrimary) && UserDefaults.standard.bool(forKey: Prefs.resumeInterrupted) && wasCut(s, now: now)
    }

    func togglePin(_ s: AgentSession) {
        s.pinnedAt = s.pinned ? nil : Date()
        save()
        SidebarOrder.shared.noteActivity()     // the list works out its sections again
    }

    /// Pinned sessions, at the top of the sidebar, in the order they were pinned.
    var pinned: [AgentSession] { sessions.filter { $0.pinned && $0.archivedAt == nil }.sorted { ($0.pinnedAt ?? .distantPast) < ($1.pinnedAt ?? .distantPast) } }

    // MARK: archive

    /// Archived chats (11 Dec 2026): out of the sidebar, Needs you and the rail's dots, kept with everything in them
    /// and still found by Search; the Archived section at the foot of the Chats list brings them back.
    func setArchived(_ s: AgentSession, _ on: Bool) {
        s.archivedAt = on ? Date() : nil
        s.archiveWhenDone = false
        // Put away, it does nothing by itself: its goal's next turn brought it back into the sidebar.
        if on { Goals.hold(s, "You archived it") }
        if on { AppModel.shared.jobs.putAway(s, deleted: false); KeptServers.shared.stop(s) }
        save()
        SidebarOrder.shared.noteActivity()
    }

    /// Archived chats that aren't under another archived chat, the last archived first.
    var archived: [AgentSession] {
        let ids = Set(sessions.filter { $0.archivedAt != nil }.map(\.id))
        return sessions.filter { s in s.archivedAt != nil && !(s.parentId.map { ids.contains($0) } ?? false) }
            .sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }

    func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// The main-thread part of a save, timed by the switch benchmark.
    func benchSave() { saveNow() }

    var dir: URL { Self.files.rowsDir }

    /// What is on disk of a chat: the counts of changes (AgentSession.revision, headRevision) it was last written at.
    private struct Saved { var rows: Int; var head: Int; var at: Double }
    private var saved: [UUID: Saved] = [:]
    /// Writes of a chat still on their way to the disk: its rows stay in memory until they are there.
    private var writing: [UUID: Int] = [:]
    /// Chats whose file the disk refused (full): tried again with the next save.
    private var refused: Set<UUID> = []
    /// A working chat's rows are written at most this often; its end of turn, and quitting, write them at once.
    static let rowsPace = 12.0
    /// Files written so far (the self-tests and the benchmark count them).
    private(set) var writes = (rows: 0, heads: 0)

    /// Writes the chats that changed since the last save, and only those: one whose rows changed whole, any other
    /// change (its title, a pin, its account) as its small head. Every save used to write every chat again (23 Dec
    /// 2026: 437 files, 370 MB, about once a second while an agent wrote).
    func saveNow(all: Bool = false) {
        // Another Coworker Code holds this data folder (a developer run on the real data): never write over it.
        guard Lifecycle.ownsData else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var whole: [ChatFiles.Whole] = [], heads: [(SessionRecord, Outline)] = []
        var live = Set<UUID>()
        var later = false
        for s in sessions {
            let was = saved[s.id]
            // Untouched since it was written: nothing about it is even read.
            if let was, was.rows == s.revision, was.head == s.headRevision, !refused.contains(s.id) { live.insert(s.id); continue }
            guard !s.isDraft else { continue }
            live.insert(s.id)
            // Its file couldn't be opened when it was asked for: read now, or left alone until it can be.
            if s.unread, !s.rejoin() { later = true; continue }
            let rowsMoved = s.rowsLoaded && (was?.rows != s.revision || refused.contains(s.id))
            if rowsMoved, !all, !s.unsavedAsk, s.state.busy, let was, now - was.at < Self.rowsPace {
                later = true
                // Its head goes now (a crash must find it marked as working), the long file a little later.
                if was.head != s.headRevision {
                    heads.append((s.record(rows: false), s.outline))
                    saved[s.id]?.head = s.headRevision
                }
                continue
            }
            if rowsMoved {
                let old = s.fileOldRows()
                whole.append(ChatFiles.Whole(record: s.record, parts: old, outline: s.outline))
                s.unsavedAsk = false
            } else { heads.append((s.record(rows: false), s.outline)) }
            refused.remove(s.id)
            saved[s.id] = Saved(rows: s.revision, head: s.headRevision, at: rowsMoved ? now : (was?.at ?? now))
        }
        let gone = saved.keys.filter { !live.contains($0) }
        for id in gone { saved[id] = nil }
        if later { saveLater() }
        let fanList = fans
        guard !whole.isEmpty || !heads.isEmpty || !gone.isEmpty || fanList != lastFans else { return }
        let fansMoved = fanList != lastFans
        lastFans = fanList
        writes.rows += whole.count
        writes.heads += heads.count
        let fansFile = self.fansFile, files = Self.files
        let ids = whole.map(\.record.id) + heads.map(\.0.id)
        for id in ids { writing[id, default: 0] += 1 }
        // Encoding and writing happen on a background queue, in order, so typing and streaming never wait for a save.
        Self.saveQueue.async {
            files.prepare()
            var failed: [(UUID, Past?)] = []
            for w in whole { autoreleasepool { if !files.write(w) { failed.append((w.record.id, w.parts.first?.past)) } } }
            for (r, o) in heads { autoreleasepool { if !files.write(headOf: r, outline: o) { failed.append((r.id, nil)) } } }
            for id in gone { files.remove(id) }
            if fansMoved, let data = try? JSONEncoder.iso.encode(fanList) { try? data.write(to: fansFile, options: .atomic) }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for id in ids { if let n = self.writing[id], n > 1 { self.writing[id] = n - 1 } else { self.writing[id] = nil } }
                    for (id, past) in failed {
                        self.refused.insert(id)
                        if let past { self.session(id)?.unfile(past) }
                    }
                    if !failed.isEmpty { self.saveLater() }
                }
            }
        }
    }

    private var laterQueued = false
    /// A working chat's rows, once their pace allows.
    private func saveLater() {
        guard !laterQueued else { return }
        laterQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rowsPace) { [weak self] in
            MainActor.assumeIsolated { self?.laterQueued = false; self?.saveNow() }
        }
    }

    // MARK: rows in memory

    /// When each chat was last on screen or worked, for letting go of its rows.
    private var lastUse: [UUID: Double] = [:]
    func used(_ id: UUID) { lastUse[id] = ProcessInfo.processInfo.systemUptime }
    /// The chats opened last keep their rows, so going back and forth between them reads nothing.
    static let keepLoaded = 6
    static let idleRows = 240.0

    /// Lets go of the rows of chats out of use: not on screen, not working, not among the last few opened, and safely
    /// on disk. They are read again when the chat is opened.
    func letGo(now: Double = ProcessInfo.processInfo.systemUptime, idle: Double = SessionStore.idleRows, keep: Int = SessionStore.keepLoaded) {
        let shown = AppModel.shared.chatsOnScreen
        var gone = 0
        let latest = Set(lastUse.sorted { $0.value > $1.value }.prefix(keep).map(\.key))
        for s in sessions where s.rowsLoaded && !s.state.busy && s.background == 0 && s.queued == nil {
            guard !shown.contains(s.id), !latest.contains(s.id), now - (lastUse[s.id] ?? 0) > idle,
                  writing[s.id] == nil, !refused.contains(s.id), !s.unread, !s.recovering, let was = saved[s.id], was.rows == s.revision,
                  FileManager.default.fileExists(atPath: Self.files.rows(s.id).path) else { continue }
            s.unloadRows()
            gone += 1
        }
        lastUse = lastUse.filter { byId[$0.key] != nil }
        guard gone > 0 else { return }
        SelectableBlocks.forget()
        MarkdownText.forget()
        // What was let go of goes back to the Mac: the allocator would keep it for itself.
        DispatchQueue.global(qos: .utility).async { malloc_zone_pressure_relief(nil, 0) }
    }

    /// Ends the CLIs that have had nothing to do for a while: each holds 170 to 340 MB, and one stayed for every chat
    /// that was ever written in. The chat keeps its conversation and starts it again with the next message. One that is
    /// working, has work in the background or set itself an alarm stays, and one that was told "Always Allow": only that
    /// process knows. The open chat's stays three times as long.
    func endIdleAgents(now: Date = Date(), minutes: Double = UserDefaults.standard.double(forKey: Prefs.idleMinutes)) {
        guard minutes > 0 else { return }
        let shown = AppModel.shared.chatsOnScreen
        for s in sessions {
            guard let e = s.engine, e.isAlive, e.pid != nil, e.wakesAt == nil, !e.holdsGrants, Self.idle(s),
                  now.timeIntervalSince(s.updated) > minutes * 60 * (shown.contains(s.id) ? 3 : 1),
                  s.engineId != nil else { continue }
            retireEngine(s, hard: false)
        }
    }

    /// Chats an older build cut get their beginning back, one at a time and once each: Search finds it again, and the
    /// lists know when you last wrote in them (ChatRecovery). The number of chats that got theirs.
    @discardableResult
    func recoverCut(pause: Double = 1.5) async -> Int {
        var n = 0, busy = false
        for s in sessions where s.mayBeCut {
            // One at work is in use: later, or its rows would come and go under its agent.
            if s.state.busy { busy = true; continue }
            let held = s.rowsLoaded
            await s.readRows(.utility)
            guard s.cut else { continue }
            await s.recover()
            if s.past.count > 0 { n += 1 }
            if !held {
                // Written first, then its rows go again.
                saveNow()
                await withCheckedContinuation { c in Self.saveQueue.async { c.resume() } }
                await Task.yield()
                if writing[s.id] == nil, saved[s.id]?.rows == s.revision, !refused.contains(s.id), !s.state.busy, !AppModel.shared.chatsOnScreen.contains(s.id) { s.unloadRows() }
            }
            try? await Task.sleep(for: .seconds(pause))
        }
        if busy, pause > 0 { try? await Task.sleep(for: .seconds(600)); n += await recoverCut(pause: pause) }
        return n
    }

    /// Nothing running, waiting, queued or on its way.
    static func idle(_ s: AgentSession) -> Bool {
        !s.state.busy && s.background == 0 && s.queued == nil && !s.limitMoving && !s.resuming && (s.upNext.isEmpty || s.upNextPaused)
    }

    /// How many chats have their rows in memory now.
    var loadedChats: Int { sessions.filter(\.rowsLoaded).count }
    private var lastFans: [FanGroup]?

    /// Takes a message back before the agent reads it: into the text box with its pictures, or (`delete`) gone. False
    /// when the agent had already read it.
    func takeBack(_ s: AgentSession, _ item: TItem, delete: Bool = false) async -> Bool {
        guard let went = await pulled(s, item) else { return false }
        if !delete { for m in went { backInBox(m, of: s) } }
        return true
    }

    /// Takes it back and starts a sub-chat with it, now, which knows this conversation. The chat works on, and you stay in it.
    /// False when the agent had already read it: then it is this chat's work.
    func takeAside(_ s: AgentSession, _ item: TItem) async -> Bool {
        guard s.canSpinOff, let went = await pulled(s, item) else { return false }
        // On its way to the cloud meanwhile: into the text box, so that no word is lost.
        guard s.canSpinOff else { for m in went { backInBox(m, of: s) }; return true }
        for t in went.flatMap({ ChatTags.kept($0) }) { ChatTags.remember(t.title, t.id) }
        let m = QueuedMessage.joined(went.map { QueuedMessage(text: $0.text, images: Attachments.paths($0)) })
        await spinOff(s, task: m.text, images: m.images, open: false)
        return true
    }

    /// A message the agent hasn't read, out of its queue and out of the chat: its rows, or nil when it had read it.
    private func pulled(_ s: AgentSession, _ item: TItem) async -> [TItem]? {
        guard let u = item.meta["msg"] else { return nil }
        let ok: Bool
        if CloudHandoff.shared.hears(s) { ok = await CloudHandoff.shared.takeBack(s, u) }
        else if let e = s.engine as? ClaudeEngine { ok = await e.takeBack(u) } else { return nil }
        let went = s.items.filter { $0.meta["msg"] == u }       // several, if they went out together
        if ok {
            s.onItsWay.removeAll { $0.id == u }
            s.items.removeAll { $0.meta["msg"] == u }
            s.touch()
            s.forgot()              // as in handBack
        } else if !went.isEmpty {
            for m in went { s.mutate(m.id) { $0.meta["queued"] = nil; $0.meta["read"] = "1" } }
            s.touch()
        }
        save()
        return ok ? went : nil
    }

    private func backInBox(_ m: TItem, of s: AgentSession) {
        for t in ChatTags.kept(m) { ChatTags.remember(t.title, t.id) }
        if !m.text.isEmpty { ComposerBus.shared.insert(m.text, into: s.id) }
        ComposerBus.shared.insertImages(Attachments.paths(m), into: s.id)
    }

    /// Edit a message already read: a new branch of the conversation from just before it, the message (and those that
    /// went out with it) in its text box. The original stays as it is.
    func editFrom(_ s: AgentSession, _ item: TItem) {
        let top = s.items.filter { $0.parent == nil }
        guard let i = top.firstIndex(where: { $0.id == item.id }) else { return }
        let before = top[..<i].last { $0.kind == .assistant || $0.kind == .tool || $0.kind == .result }
        let branch: AgentSession
        if let before, s.engineId != nil {
            branch = forkAt(s, at: before.id, kind: .fork, title: "Edit: " + Self.titleFrom(item.text), side: false)
        } else {
            branch = create(provider: s.provider, cwd: s.cwd, parent: s, kind: .fork, title: "Edit: " + Self.titleFrom(item.text))
        }
        AppModel.shared.selection = .session(branch.id)
        for m in top where m.id == item.id || m.kind == .user && m.meta["msg"] != nil && m.meta["msg"] == item.meta["msg"] { backInBox(m, of: branch) }
    }

    /// Waits for the saves already queued (quitting).
    func flushSaves() { Self.saveQueue.sync {} }

    nonisolated static let saveQueue = DispatchQueue(label: "co.humanlike.coworker-code.save", qos: .utility)

    private func load() {
        let found = Self.files.loadHeads(keepNew: Lifecycle.ownsData)
        if !found.isEmpty {
            // One file per session; one that doesn't read is moved aside, never lost or written over.
            var heads: [SessionHead] = []
            for f in found {
                switch f {
                case .head(let h): heads.append(h)
                case .unreadable(let u):
                    try? FileManager.default.moveItem(at: u, to: u.deletingPathExtension().appendingPathExtension("unread"))
                    NSLog("Coworker Code: %@ could not be read and was set aside", u.lastPathComponent)
                case .later(let u): NSLog("Coworker Code: %@ could not be opened; it shows at the next launch", u.lastPathComponent)
                }
            }
            sessions = heads.sorted { $0.record.created < $1.record.created }.map { AgentSession(head: $0.record, outline: $0.outline) }
            for s in sessions { saved[s.id] = Saved(rows: s.revision, head: s.headRevision, at: 0) }
            // The old single file has had its use: a launch that finds no chat file would bring its chats back as today's.
            if Lifecycle.isPrimary { Self.files.setAside(file) }
        } else if let data = try? Data(contentsOf: file) {
            // The old single file: read once, written out as one file per session on the first save.
            let lossy = (try? JSONDecoder.iso.decode([Lossy<SessionRecord>].self, from: data)) ?? []
            let records = lossy.compactMap(\.value)
            if records.count < lossy.count || (lossy.isEmpty && data.count > 2) {
                let stamp = Int(Date().timeIntervalSince1970)
                try? data.write(to: file.deletingLastPathComponent().appendingPathComponent("sessions.\(stamp).unread.json"))
                NSLog("Coworker Code: %d of %d saved sessions could not be read; the file was copied to sessions.%d.unread.json", lossy.count - records.count, lossy.count, stamp)
            }
            sessions = records.map { AgentSession(record: $0) }
        }
        if let data = try? Data(contentsOf: fansFile), let list = try? JSONDecoder.iso.decode([FanGroup].self, from: data) {
            let ids = Set(sessions.map(\.id))
            fans = list.filter { ids.contains($0.parentId) }.map { g in
                var g = g
                g.preparing = false
                for (k, t) in g.tests where t.state == .running { g.tests[k] = nil }
                return g
            }
        }
    }
}

/// Decodes an element of a list, or nothing when it doesn't read, so the rest of the list still loads.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
