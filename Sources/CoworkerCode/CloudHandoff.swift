import Foundation

/// Close the lid, the work continues in the cloud (docs/cloud/index.html, "Recommended design"). When the Mac goes
/// to sleep with Settings › Sessions › Continue in the cloud on, each Claude Code session working on this Mac is
/// stopped cleanly, and its transcript, its uncommitted changes (GitSync) and its session id go to the Agents VPS
/// machine, which continues the same session with a detached `claude -p --resume`. On wake the Mac follows that run
/// (its stream-json log, read from an offset, shown in the chat as it would be locally) until the turn ends, then
/// pulls the transcript and the git result back, applies them if the Mac's tree is unchanged since the hand-off, and
/// takes the session back.
///
/// Never two agents on one session: a lease per session with an epoch, kept on the machine (`lease` beside the run)
/// and here (handoffs.json). The Mac starts a cloud run only with epoch n+1 written first; the runner refuses any
/// other epoch; taking it back writes "mac n+2", so a run that hadn't started yet can never start. The cloud never
/// starts anything on its own. While a session is in the cloud no local CLI starts for it (SessionStore.send holds
/// its messages until it is back). Credentials: the Claude token of the session's own account (a VPS twin's
/// long-lived token from Accounts › Agents VPS, else the profile's current sign-in when it stays valid for over an
/// hour), read from the Keychain and passed only in the run's environment, never written to the machine's disk. This Mac's GitHub
/// account goes along the same way (CloudGitHub.swift). A run whose
/// account runs out goes on with the next one's, and comes back here when none is left (CloudRelay.swift).
@MainActor
final class CloudHandoff {
    static let shared = CloudHandoff()

    static var machineName: String {
        if let m = UserDefaults.standard.string(forKey: CloudPrefs.machine)?.trimmed, !m.isEmpty { return m }
        return "coworker-code-cloud"
    }
    /// Payloads bigger than this can't go up inside the sleep window (the first copy of a big repo goes after a turn).
    static let sleepPayloadLimit = 40_000_000
    /// The first copy of a project. It was 400 MB, because the copy stood twice on this Mac's disk and once in memory before it left;
    /// now it goes as git makes it. What the machine has room for is asked before (CloudRelay.preseed).
    static let seedLimit = 4_000_000_000
    /// What is copied ahead by itself (turnEnded). Nobody asked for gigabytes then: a bigger project goes with its first Send to Cloud.
    static let aheadLimit = 400_000_000
    static let home = "/home/user"
    nonisolated static let runsDir = "/home/user/.coworker-cloud"

    struct Record: Codable {
        var session: UUID
        var sid: String              // the Claude session id (same on both sides)
        var machine: String
        var epoch: Int
        var cwd: String              // the real path, the same on the machine
        var transcript: String       // the local .jsonl; what the cloud adds to it comes back
        var git: GitSync.Snapshot?
        var started: Date
        var offset = 0               // bytes of run.log already shown
        var queuePaused = false      // the session's queue state before the hand-off
        var pid: Int?
        // Who it runs on, and how it went (CloudRelay.swift). Optional: a record an earlier build made has none of it.
        var talkFrom: Int?           // where in `transcript` the part that was sent begins (CloudTranscript)
        var talkSent: Int?           // how long that part was
        var home: String?            // the account whose profile holds `transcript`
        var accounts: [String]?      // whose sign-ins the run got, in the order it takes them
        var at: Int?                 // the one at work
        var said: String?            // its words for the limit
        var spent: String?           // none is left: "limit" or "signin"
        var closed: Bool?            // Claude said how the turn ended
        var tired: Bool?             // ten API calls in a row failed
        var stopped: Bool?           // you stopped it
        var recalled: Bool?          // you brought it back, and it goes on here
        var folders: [String]?       // what came along as plain files (CloudFolders.swift)
        // CloudTalk.swift
        var mail: Bool?              // what you write reaches its agent there
        var light: Bool?             // a side chat: what it changed comes back with the chats that work in the same files
        var first: String?           // it began there, with this message
        var gen: String?             // the last restart of the machine this Mac has read past (CloudAlone.swift)
    }

    private(set) var records: [UUID: Record] = [:] { didSet { if oldValue.count != records.count { tellRows(Set(oldValue.keys).symmetricDifference(records.keys)) } } }
    private(set) var leases: [String: Int] = [:]          // session id -> last epoch used
    private var repos: [String: String] = [:]        // "machine|repo root" -> the commit the machine has checked out
    private var preseeded: [String: Date] = [:]
    /// "machine|repo root" -> when this Mac and the machine were last the same there (CloudFamily.swift).
    var grounds: [String: GitSync.Snapshot] = [:]
    private var following: Set<UUID> = []
    private var replay: [UUID: ClaudeEngine] = [:]
    /// Tests point the hand-off at a throwaway machine with a key held in memory.
    var remoteOverride: CloudRemote?

    private var file: URL { SleepGuard.folder.appendingPathComponent("handoffs.json") }

    private init() { load() }

    // MARK: state on disk

    private struct Saved: Codable {
        var records: [Record] = []
        var leases: [String: Int] = [:]
        var repos: [String: String] = [:]
        var nexts: [UUID]?
        var stays: [UUID]?
        var dawn: [UUID]?
    }

    private func load() {
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        records = Dictionary(uniqueKeysWithValues: s.records.map { ($0.session, $0) })
        leases = s.leases
        repos = s.repos
        nexts = Set(s.nexts ?? [])
        stays = Set(s.stays ?? [])
        dawn = Set(s.dawn ?? [])
    }

    private func save() {
        let s = Saved(records: Array(records.values), leases: leases, repos: repos, nexts: nexts.isEmpty ? nil : Array(nexts), stays: stays.isEmpty ? nil : Array(stays), dawn: dawn.isEmpty ? nil : Array(dawn))
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
    }

    func note(_ id: UUID, _ change: (inout Record) -> Void) {
        guard var r = records[id] else { return }
        change(&r)
        records[id] = r
        save()
    }
    /// Tests say which sign-ins a run gets.
    var signInsForTests: [SignIn]?
    /// A chat's run there began.
    func put(_ r: Record) { here.remove(r.session); leases[r.sid] = r.epoch; told[r.session] = nil; records[r.session] = r; save() }
    /// Tests put a chat in the cloud with no machine behind it, or take it out again.
    func putForTests(_ id: UUID, _ r: Record?) { records[id] = r }
    /// Tests take a chat that goes on here (`goOnHere`) instead of starting its agent.
    var goOnHook: ((AgentSession, String) -> Void)?
    /// Send to Cloud was picked and the machine is being made ready; a chat at work goes on here meanwhile.
    var asking: Set<UUID> = [] { didSet { tellRows(asking.symmetricDifference(oldValue)) } }
    /// Which pick a chat is being made ready for. None, or a later one, and what the earlier one began ends (CloudOff.swift).
    var rounds: [UUID: UUID] = [:]
    /// Taken back after it was stopped here and before its run began there: it goes on here.
    var off: Set<UUID> = [] { didSet { tellRows(off.symmetricDifference(oldValue)) } }

    /// Chats, and projects, whose turns run there (CloudNext.swift), and the chats of such a project that you keep here. Kept over a restart.
    private(set) var nexts: Set<UUID> = []
    private(set) var stays: Set<UUID> = []
    /// Picked when the cloud had used up its hours for the day: they go by themselves once a new one begins (CloudNext.swift). Kept over a restart.
    var dawn: Set<UUID> = [] { didSet { if oldValue != dawn { save(); tellRows(dawn.symmetricDifference(oldValue)); awaitDawn() } } }
    var dawnTask: Task<Void, Never>?
    func mark(_ id: UUID, _ on: Bool) {
        guard nexts.contains(id) != on else { return }
        if on { nexts.insert(id) } else { nexts.remove(id) }
        save()
        // A project's: the pill is in each of its chats.
        let model = AppModel.shared
        if let s = model.sessions.session(id) { s.objectWillChange.send() }
        else { for s in model.sessions.sessions where model.project(of: s)?.id == id { s.objectWillChange.send() } }
        SidebarOrder.shared.noteActivity()
    }
    func stay(_ id: UUID, _ on: Bool) {
        guard stays.contains(id) != on else { return }
        if on { stays.insert(id) } else { stays.remove(id) }
        save()
        AppModel.shared.sessions.session(id)?.objectWillChange.send()
        SidebarOrder.shared.noteActivity()
    }
    /// What came back in the middle ends its turn here, once: sent there again at once it could go round for ever.
    var hereOnce: Set<UUID> = []
    /// Chats whose turns go there and whose turn at work now stays on this Mac (Place.here).
    var here: Set<UUID> = [] { didSet { tellRows(here.symmetricDifference(oldValue)) } }
    /// Why a chat stayed, as it was told last: with each of its turns going there it isn't said each time.
    var told: [UUID: String] = [:]
    /// The folders a chat takes along, from when the machine was made ready until it goes.
    var bags: [UUID: Bag] = [:]
    private var tries: [UUID: Int] = [:]
    /// Chats a file is being sent to (CloudBring.swift).
    var bringing: Set<UUID> = []
    /// Chats whose turn there is over and whose work is on its way here, once that takes more than a moment.
    var returning: Set<UUID> = [] { didSet { tellRows(returning.symmetricDifference(oldValue)) } }
    /// You just wrote there, and wait for the answer: looked at every second until then.
    var quick: [UUID: Date] = [:]
    /// Written while a chat was on its way there (tellSoon).
    var soon: [UUID: Set<UUID>] = [:]
    /// Tests: as if this Mac were asleep. Nothing there is looked at.
    var shutForTests = false
    /// Tests take a chat that goes with its turn (`turnBegan`), or goes on (`goOn`), instead of sending it.
    var goHook: ((AgentSession) -> Void)?
    var onHook: ((AgentSession) -> Void)?

    func inCloud(_ s: AgentSession) -> Bool { records[s.id] != nil || leaving.contains(s.id) }
    /// Stopped here and not there yet (`handOff`), which takes up to 25 seconds. Nothing may start in one meanwhile: its
    /// goal's next turn, or a queued message, started a CLI here on the conversation the cloud was about to go on with.
    var leaving: Set<UUID> = [] { didSet { tellRows(leaving.symmetricDifference(oldValue)) } }
    func isLeaving(_ s: AgentSession) -> Bool { leaving.contains(s.id) }

    /// Its agent works in the cloud: sent there from this Mac, or on an account that lives on another machine. Its row has a cloud
    /// before the title (CloudSign).
    func works(_ s: AgentSession) -> Bool { inCloud(s) || AppModel.shared.accounts.account(s.accountId)?.host != nil }

    /// The rows of chats that just went there or came back draw again. A moment later: the records are read while the app is still being made.
    private func tellRows(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for id in ids { AppModel.shared.sessions.session(id)?.objectWillChange.send() }
                self.tellBeside(ids)
                // And the chats over them, which count what works below.
                SidebarOrder.shared.noteActivity()
            }
        }
    }
    func lease(_ sid: String) -> Int? { leases[sid] }

    func remote() -> CloudRemote? { remoteOverride ?? CloudRemote.current(machine: Self.machineName) }

    // MARK: who may go

    /// Why a session stays on this Mac, or nil when it can go. Pure, so `--units` can check it.
    nonisolated static func blocker(provider: Provider, local: Bool, hasTranscript: Bool, kind: SessionKind,
                                    macOnlyTool: String?, inRepo: Bool) -> String? {
        if !local { return "it doesn't run on this Mac" }
        if provider != .claude { return "only Claude Code chats move to the cloud for now" }
        if !hasTranscript { return "its agent hasn't begun yet" }
        if kind == .fan { return "fan-out runs stay with their chat" }
        if let t = macOnlyTool { return "this turn used \(t), which only this Mac has" }
        if !inRepo { return "its folder isn't a git repository" }
        return nil
    }

    /// The app's own tools that are over once called: the work goes on without them. Every agent is told to show a checklist
    /// for work of several steps, and with that counted hardly any chat could go (found on 26 Dec 2026). What the heavy tools do on
    /// other machines the machine there does itself.
    nonisolated static let doneOnceCalled: Set<String> = ["mcp__coworker-code__update_checklist", "mcp__coworker-code__rename_session", "mcp__coworker-code__set_project_icon", "mcp__coworker-code__archive_session", "mcp__coworker-code__cloud_keys"]

    /// An MCP server whose tools the current turn used (the cloud machine has none of this Mac's). Pure.
    nonisolated static func macOnlyTool(_ items: [TItem]) -> String? {
        let start = (items.lastIndex { $0.kind == .user }).map { $0 + 1 } ?? 0
        guard start < items.count else { return nil }
        for it in items[start...] where it.kind == .tool {
            guard let n = it.toolName, n.hasPrefix("mcp__"), !n.hasPrefix("mcp__heavy__"), !doneOnceCalled.contains(n), !ofOtherChats.contains(n) else { continue }
            let parts = n.dropFirst(5).components(separatedBy: "__")
            return parts.first.map { $0 + " tools" } ?? n
        }
        return nil
    }

    /// The Claude token a cloud run of this account may use, and where it came from. Never logged.
    func token(for a: Account) async -> (name: String, value: String, source: String)? {
        let accounts = AppModel.shared.accounts.accounts
        if let twin = accounts.first(where: { $0.isVPS && $0.provider == .claude && $0.limitsFrom == a.id }),
           let t = SecretStore.get(AgentsVPS.tokenName(twin.id)), !t.isEmpty {
            return ("CLAUDE_CODE_OAUTH_TOKEN", t, "the account's Agents VPS sign-in")
        }
        if let o = await ClaudeKeychain.read(a), let exp = o.expires, exp > Date().addingTimeInterval(65 * 60) {
            return ("CLAUDE_CODE_OAUTH_TOKEN", o.token, "the account's current sign-in")
        }
        return nil
    }

    /// One line for Settings: what a hand-off would use now. Doesn't wake the machine.
    func readiness() async -> String {
        guard let r = remote() else { return "Connect the Agents VPS first (Accounts › Agents VPS): no project key in the Keychain." }
        var ready: [String] = [], not: [String] = []
        for a in AppModel.shared.accounts.accounts where a.provider == .claude && a.host == nil && AppModel.shared.accounts.isSignedIn(a.id) {
            if await token(for: a) != nil { ready.append(a.label) } else { not.append(a.label) }
        }
        let state = await r.state()
        var out = "Machine \(r.machine): " + (state ?? "not made yet (made at the first hand-off)") + ". "
        out += ready.isEmpty ? "No account has a sign-in the cloud can use right now. " : "Ready: \(ready.joined(separator: ", ")). "
        if !not.isEmpty { out += "Not ready (sign-in expires within the hour; add it under Accounts › Agents VPS for a lasting one): \(not.joined(separator: ", "))." }
        return out.trimmed
    }

    // MARK: the hand-off (willSleep)

    /// The machine's image has it (infra/cloudflare/agents-vps/image). Told that there are no browsers, an agent would not look at the
    /// page it had made (26 Dec 2026).
    nonisolated static let ownChrome = "To open and test web pages this machine has a Chrome of its own, without anybody's sign-ins: use the chrome-devtools tools, or google-chrome --headless=new --screenshot."

    /// A command cut off for the move, or for the Mac's sleep, stands in the conversation as "The user doesn't want to proceed with this tool use": the
    /// agent took that for a no, did nothing more and asked whether it may (seen on 26 Dec 2026).
    nonisolated static let notDeclined = "A tool call that reads as rejected or interrupted by the user was cut off by the app: the user declined nothing, so run it again if it is still needed, without asking."

    static let cloudPrompt = "The Mac went to sleep in the middle of your turn, so this session moved to a cloud machine (the Agents VPS) with the same conversation and the same files, uncommitted changes included, at the same paths. Background agents, commands and monitors you started have stopped, and tools that only run on the Mac (its browsers with the user's sign-ins, the phone, Coworker Code's own tools, its MCP servers) aren't available here. \(ownChrome) \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"
    static let cloudSystem = "You are running on a cloud machine while the user's Mac sleeps. Run commands in the foreground: this run ends when your turn ends, and anything left in the background stops with it. Don't push to remotes or open pull requests unless the conversation already asked for it."

    /// Send to Cloud, from a chat's menu: the hand-off sleep makes, asked for with the Mac awake. The turn goes on on the
    /// machine; the Mac follows it at once and takes the chat back when the turn ends. A chat that can't go stays here
    /// and says why; one stopped here that couldn't leave goes straight on here.
    static let askedPrompt = "The user moved this session to a cloud machine (the Agents VPS) in the middle of your turn, with the same conversation and the same files, uncommitted changes included, at the same paths. Background agents, commands and monitors you started have stopped, and tools that only run on the Mac (its browsers with the user's sign-ins, the phone, Coworker Code's own tools, its MCP servers) aren't available here. \(ownChrome) \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"
    /// The same for a chat whose turn was over while work it had left running went on.
    static let askedIdlePrompt = askedPrompt.replacingOccurrences(of: "in the middle of your turn", with: "while work you had left running in the background was still going")
    static let askedSystem = "You are running on a cloud machine: the user moved this session here from their Mac. Run commands in the foreground: this run ends when your turn ends, and anything left in the background stops with it. Don't push to remotes or open pull requests unless the conversation already asked for it."

    /// Where a run says that what is left can only be done on the Mac (pullBack reads it).
    nonisolated static func macWords(_ dir: String) -> String {
        "Heavy commands run right here: don't hand them to another machine. What can only be done on the Mac (its screen and apps, macOS commands, the phone, the user's sign-ins, files that aren't here, which keys go to the cloud when the user asks you to change that) is no reason to give up or to tell the user that it can't be done: do everything else first, then run echo 'why, in one line' > \(dir)/mac and end your turn. The app takes the session back to the Mac by itself then, and you go on there. Only what can't run here at all counts: a command that runs here is run here, also when it was begun on the Mac or its answer is another one here."
    }

    static let stayedPrompt = "Your turn was stopped to move this session to a cloud machine, but it couldn't move, so it stays on the Mac (background agents, commands and monitors you started have stopped). \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"

    /// The chat and what works under it (family). Each that can't go stays and says why.
    func send(_ s: AgentSession) { send(family(s), picked: s) }
    /// All of these at once. `picked`: the one it was picked on, nil for a project.
    func send(_ chats: [AgentSession], picked: AgentSession? = nil) {
        // One whose agent hasn't begun has nothing to move yet: it goes as its turn begins (turnBegan).
        let chats = chats.filter { !(Self.notBegun($0) && goesNext($0)) }
        guard !chats.isEmpty else { return }
        let round = begin(chats)
        Task {
            // The machine first: the first time it takes minutes, and a chat that can't go was stopped for nothing.
            let kept = await ready(chats, round: round)
            // Without those that were taken back meanwhile.
            let all = end(chats, round)
            for c in all {
                guard let why = kept[c.id] else { continue }
                staysNow(c)
                // One that got done meanwhile has nothing to say about it, unless you picked it.
                if !Self.atWork(c) {
                    if c === picked { c.append(.note("Its turn ended before the cloud machine was ready. " + (goesNext(c) ? "The next one runs there." : "The machine is ready now."))) }
                    continue
                }
                if why.isEmpty, c !== picked || goesNext(c) { continue }
                // Its hours for today are used up: it works on here and goes once they begin anew.
                if Self.opensLater(why), goesNext(c) { dawn.insert(c.id) }
                stayed(c, why.isEmpty ? "its agent hasn't read your message yet. Try again in a moment" : why)
            }
            AppModel.shared.sessions.save()
            let go = all.filter { kept[$0.id] == nil }
            guard !go.isEmpty else { return }
            _ = await handOff(go, deadline: Date().addingTimeInterval(240 + 30 * Double(go.count)), asked: true)
            for c in go where records[c.id] != nil { Task { await follow(c.id) } }
        }
    }

    /// It stays, and says why, once.
    func stayed(_ s: AgentSession, _ why: String) {
        guard told[s.id] != why else { return }
        told[s.id] = why
        s.append(.note("Can't move to the cloud: \(why)."))
    }

    /// Its turn works on here though its turns go there.
    private func staysNow(_ s: AgentSession) { if s.state.busy, goesNext(s), !inCloud(s) { here.insert(s.id) } }

    /// Hands each session to the cloud; returns the ones that stay (still running ones are stopped by SleepGuard).
    /// Sessions already stopped for sleep (LidGuard's three minutes) may be passed too. `asked`: Send to Cloud, not sleep.
    func handOff(_ list: [AgentSession], deadline: Date, asked: Bool = false) async -> [AgentSession] {
        let stays = asked ? "Can't move to the cloud" : "Stays on this Mac while it sleeps"
        guard let remote = remote() else {
            for s in list { s.append(.note("\(stays): the Agents VPS isn't connected (Accounts › Agents VPS).")) }
            return list
        }
        var stay: [AgentSession] = []
        var go: [AgentSession] = []
        func waits(_ s: AgentSession) -> String? { waitsFor(s, going: Set(go.map(\.id)), staying: Set(stay.map(\.id))).map(Self.waiting) }
        for s in Self.lowestFirst(list).flatMap({ $0 }) {
            var why = await obstacle(s, asked: asked) ?? waits(s)
            if why == nil { let ins = await signIns(s); if ins.list.isEmpty { why = ins.why } }
            guard let why else { go.append(s); continue }
            if !why.isEmpty { s.append(.note("\(stays): \(why).")) }
            stay.append(s)
        }
        // On its way to another account since it was looked at: it stays, as in obstacle.
        stay += go.filter(\.limitMoving)
        go.removeAll(where: \.limitMoving)
        // Done since it was picked: nothing of it is left to go on with.
        if asked { go.removeAll { !Self.atWork($0) } }
        guard !go.isEmpty else { return stay }
        // The machine wakes while the local turns stop.
        let wake = Task { () -> String? in
            do { try await remote.ensure(waitSeconds: 20); return nil } catch { return error.localizedDescription }
        }
        leaving.formUnion(go.map(\.id))
        // Whose turn was running, and since when.
        var turns: [UUID: Date] = [:]
        for s in go where s.state.busy || !asked && !restsNow(s) { turns[s.id] = s.turnStart ?? s.updated }
        for s in go where s.state.busy { s.engine?.interrupt() }
        for _ in 0..<40 where go.contains(where: { $0.state.busy }) { try? await Task.sleep(nanoseconds: 100_000_000) }
        // Stop before you send: the CLI ends, so the transcript ends at a finished message.
        for s in go { AppModel.shared.sessions.retireEngine(s, hard: false) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        for s in go where s.unbegun { pausedHere(s, "it hadn't begun yet", asked: asked); stay.append(s) }
        go.removeAll { $0.unbegun }
        if let err = await wake.value {
            for s in go { pausedHere(s, "the cloud machine didn't wake: \(err)", asked: asked) }
            return stay + go
        }
        // The folders that are ready there, by chats of this round.
        var laid: Set<String> = []
        func one(_ s: AgentSession) async {
            do {
                guard Date() < deadline else { throw EngineError(asked ? "it took too long" : "no time left before sleep") }
                if off.contains(s.id) { throw TakenBack() }
                if let why = waits(s) { throw EngineError(why) }
                // Read now: the turn that was stopped may have ended at a limit.
                let ins = await signIns(s)
                guard !ins.list.isEmpty else { throw EngineError(ins.why) }
                let folder = try await baton(s, ins.list, remote, deadline: deadline, asked: asked, turn: turns[s.id], laid: laid)
                laid.insert(folder)
                leaving.remove(s.id)
                _ = SleepGuard.shared.takePaused(s.id)
                s.netPaused = false
                CloudNotify.handoffStarted(s)
                // Taken back in the moment its run began there.
                if off.remove(s.id) != nil { _ = stopCloud(s, back: true) } else { tellSoon(s) }
            } catch {
                pausedHere(s, error.localizedDescription, asked: asked)
                stay.append(s)
            }
        }
        // The first chat of a folder brings its files. A chat goes after those under it, which it may wait for there.
        for level in Self.lowestFirst(go) { for s in level { await one(s) } }
        AppModel.shared.sessions.saveNow()
        return stay
    }

    /// A session that was stopped for the hand-off but couldn't leave: it continues here on wake, or at once when the
    /// hand-off was Send to Cloud (the Mac is awake).
    private func pausedHere(_ s: AgentSession, _ why: String, asked: Bool = false) {
        leaving.remove(s.id)
        soon[s.id] = nil
        let back = off.remove(s.id) != nil
        guard asked else {
            SleepGuard.shared.markPaused(s, note: "Couldn't move to the cloud (\(why.clipped(200))). It continues here when the Mac wakes.")
            return
        }
        s.append(.note(back ? "Kept on this Mac. It continues here." : "Couldn't move to the cloud (\(why.clipped(200))). It continues here."))
        guard !s.unbegun else { return }
        Task { await AppModel.shared.sessions.send(s, Self.stayedPrompt, echo: false) }
    }

    /// The local transcript of a session: the folder Claude uses for the working folder, in the account's profile.
    nonisolated static func transcriptPath(home: String, sid: String, cwd: String) -> String? {
        let fm = FileManager.default
        let projects = home + "/projects/"
        for folder in [Self.folderName(Git.realPath(cwd)), Self.folderName(cwd)] {
            let p = projects + folder + "/" + sid + ".jsonl"
            if fm.fileExists(atPath: p) { return p }
        }
        guard let dirs = try? fm.contentsOfDirectory(atPath: projects) else { return nil }
        return dirs.map { projects + $0 + "/" + sid + ".jsonl" }.filter { fm.fileExists(atPath: $0) }
            .max { (Self.mtime($0) ?? .distantPast) < (Self.mtime($1) ?? .distantPast) }
    }

    /// Claude's transcript folder name for a working folder (SessionStore.projectFolder, usable off the main actor).
    nonisolated static func folderName(_ cwd: String) -> String {
        cwd.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
    }

    nonisolated static func mtime(_ p: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date }

    private func baton(_ s: AgentSession, _ ins: [SignIn], _ remote: CloudRemote, deadline: Date, asked: Bool, turn: Date?, laid: Set<String>) async throws -> String {
        guard let sid = s.engineId, let a = AppModel.shared.accounts.account(s.accountId) else { throw EngineError("no transcript") }
        let cwd = Git.realPath(s.cwd)
        guard let transcript = Self.transcriptPath(home: a.home, sid: sid, cwd: cwd) else { throw EngineError("its transcript wasn't found") }
        // A project without git goes as a plain folder, like the others it works in (CloudFolders.swift).
        let top = await Git.root(of: cwd)?.0
        guard asked || top != nil else { throw EngineError("its folder isn't a git repository") }
        let q = Launcher.q
        let dir = Self.runsDir + "/" + sid
        let epoch = (leases[sid] ?? 0) + 1
        let repoKey = Self.key(remote.machine, top ?? cwd)
        // One at a time in a folder: bringing it there, and taking it back (pullBack).
        let gate = Turnstile.of("cloud folder " + repoKey)
        await gate.enter()
        defer { gate.leave() }
        _ = try await remote.exec("rm -f \(q(dir))/part-* \(q(dir))/talk-*", timeout: 20)
        var snap: GitSync.Snapshot?, way = Way.shared, away: [String: Int] = [:]
        var parts = 0, ends: [String] = []
        if top == nil {
        } else if laid.contains(repoKey), let g = ground(repoKey) {
            // A chat that left together with this one brought it.
            snap = g
            away = g.away ?? [:]
            way = .shared
            await GitSync.keep(g.commit, root: g.root, id: sid)
        } else {
            guard let now = await GitSync.snapshot(cwd: cwd, id: sid) else { throw EngineError("couldn't take a snapshot of the repository") }
            away = now.away ?? [:]
            let was = mates(repoKey, but: s.id).isEmpty ? nil : ground(repoKey)
            if let was, was.tree == now.tree, was.head == now.head {
                snap = was
                way = .shared
            } else {
                if let was {
                    // Theirs is another branch, or this one was rewritten: nothing can be laid over it.
                    var fits = was.branch == now.branch
                    if fits, was.head != now.head { fits = await GitSync.leads(was.head, to: now.head, in: now.root) }
                    guard fits else { throw EngineError("this folder is on another branch now than where \(who(repoKey, but: s.id)) works there") }
                }
                snap = now
                if let was { way = .joined(was) } else { way = .fresh }
                // What the machine needs: only what it lacks when it still has the commit checked out last, else a first copy.
                var base = try await holds(now.root, on: remote) ?? was?.head
                if base == nil {
                    if let why = await preseed(root: now.root, remote: remote, limit: asked ? Self.seedLimit : Self.sleepPayloadLimit) {
                        throw EngineError(asked || !why.hasPrefix("the project is too big") ? why
                                          : "the project isn't on the cloud machine yet and is too big to copy before sleep. Send one of its chats with Send to Cloud once, and it is there")
                    }
                    base = repos[repoKey]
                }
                let most = asked ? Self.seedLimit : Self.sleepPayloadLimit
                guard let load = await GitSync.load(now, base: base, most: most) else { throw EngineError("couldn't read what the machine lacks of the project") }
                defer { try? FileManager.default.removeItem(atPath: load.list) }
                ends = load.ends
                guard load.size <= most else { throw EngineError(asked ? GitSync.TooBig(size: load.size, limit: most).localizedDescription : "the changes are too big to send before sleep (\(load.size / 1_000_000) MB)") }
                parts = try await GitSync.stream(load, root: now.root) { try await remote.putPart(dir + "/" + GitSync.partName($0), $1) }
            }
        }
        // The other folders it works in: what changed in them since the machine was made ready.
        let bag = try await along(s, remote, asked: asked)
        guard Date() < deadline else { throw EngineError(asked ? "it took too long" : "no time left before sleep") }
        // The conversation as far as it is still read, and its folder (subagents, saved tool results).
        let folder = Self.folderName(cwd)
        let talkFrom = CloudTranscript.cut(transcript), talkSent = CloudTranscript.size(transcript) - talkFrom
        guard asked || talkSent < 150_000_000 else { throw EngineError("the conversation is too long to send before sleep (\(talkSent / 1_000_000) MB)") }
        let talk = try await CloudTranscript.send(transcript, from: talkFrom) { try await remote.putPart(dir + "/" + CloudTranscript.partName($0), $1) }
        let there = try await remote.exec("D=\(q(dir)); " + CloudTranscript.landing("\(Self.home)/.claude/projects/\(folder)/\(sid).jsonl", parts: talk), timeout: 120)
        guard Int(there.stdout.trimmed) == talkSent else { throw EngineError("the conversation didn't arrive whole" + (there.stderr.trimmed.isEmpty ? "" : ": " + there.stderr.trimmed.suffixClipped(160))) }
        var hasSub = false
        if let d = await CloudTranscript.folder(transcript, most: asked ? 60_000_000 : 20_000_000) {
            try await remote.put(dir + "/sub.tgz", d)
            hasSub = true
        }
        // Beside the run first: written over in place, a script that runs would go on in the middle of the new one. Once for all that leave together.
        if laid.isEmpty {
            for (n, t) in Self.scripts { try await remote.put(dir + "/" + n, Data(t.utf8)) }
        }
        // The Mac's git identity goes along: the copy's own config is new, and the machine has none, so commits there failed.
        let name = snap == nil ? "" : await Shell.run(Git.exe, ["-C", snap?.root ?? "", "config", "user.name"], timeout: 10).out.trimmed
        let email = snap == nil ? "" : await Shell.run(Git.exe, ["-C", snap?.root ?? "", "config", "user.email"], timeout: 10).out.trimmed
        // Its links to GitHub, and this Mac's account there.
        let hub = await CloudGitHub.login()
        var links = ""
        if way == .fresh, let snap { links = CloudGitHub.linking(await CloudGitHub.links(in: snap.root), await CloudGitHub.track(snap.branch, in: snap.root)) }
        let prep = try await remote.exec(Self.prepareScript(sid: sid, epoch: epoch, snap: snap, cwd: cwd, parts: parts, sub: hasSub,
                                                            name: name, email: email, way: way, ends: ends, links: links, away: Array(away.keys)), timeout: asked ? 400 : 120)
        guard prep.stdout.contains("ready") else {
            if let why = clash(prep.stdout, repoKey, but: s.id) { throw EngineError(why) }
            throw EngineError("the machine couldn't set up the folder: " + (prep.stdout + prep.stderr).trimmed.suffixClipped(240))
        }
        if case .joined = way, let snap { await moved(repoKey, to: snap) } else if let snap { grounds[repoKey] = snap }
        // What stayed here for its size, by its whole path.
        let inGit = !away.isEmpty
        away = Dictionary(uniqueKeysWithValues: away.map { ((snap?.root ?? cwd) + "/" + $0.key, $0.value) })
        for f in bag.folders { away.merge(CloudFolders.stayed(f.path, remote.machine)) { $1 } }
        let c = s.config
        let say = asked ? (turn == nil ? Self.askedIdlePrompt : Self.askedPrompt) : turn == nil ? Self.restPrompt(s) : Self.cloudPrompt
        let keys = await CloudKeys.of(top ?? cwd)
        var env = ["CC_CWD": cwd, "CC_REPO": snap?.root ?? "", "CC_PROMPT": say + "\n\n" + CloudFolders.words(bag.folders, missing: bag.missing, project: top ?? cwd, away: away, bring: "bash \(Self.runsDir)/bin/bring.sh \(sid)", git: inGit) + " " + Self.macWords(dir) + kin(s, on: remote.machine, since: turn),
                   "CC_APPEND": ([c.appendSystemPrompt, asked ? Self.askedSystem : Self.cloudSystem, Self.aloneSystem, CloudGitHub.words(hub), CloudKeys.words(keys), AgentPrompts.rules, AgentPrompts.suggest].filter { !$0.trimmed.isEmpty }).joined(separator: "\n\n"),
                   "CC_MODEL": c.model, "CC_EFFORT": ModelCatalog.cliEffort(c, .claude),
                   "CC_MOVED": Self.movedPrompt, "CC_KEYS": ins.map(\.value).joined(separator: "\n")]
        env.merge(CloudGitHub.env(hub)) { $1 }
        env.merge(Self.aloneEnv(s)) { $1 }
        env.merge(keys.env) { mine, _ in mine }
        if off.contains(s.id) { throw TakenBack() }
        var cmd = "bash \(q(Self.runsDir + "/bin/run.sh")) \(q(sid)) \(epoch)"
        if !s.quiet, let push = CloudNotify.machineFinishCommand(title: s.title, session: s.id) { cmd += "; " + push }
        let pid = try await remote.startKept(sid, cmd, env: env)
        leases[sid] = epoch
        if way != .shared, let snap { repos[repoKey] = snap.head }
        told[s.id] = nil
        records[s.id] = Record(session: s.id, sid: sid, machine: remote.machine, epoch: epoch, cwd: cwd, transcript: transcript, git: snap,
                               started: Date(), queuePaused: s.upNextPaused && !s.upNextFailed, pid: pid,
                               talkFrom: talkFrom, talkSent: talkSent, home: a.id,
                               accounts: ins.map(\.account.id), at: 0, folders: bag.folders.isEmpty ? nil : bag.folders.map(\.path), mail: true)
        save()
        s.upNextPaused = true
        let left = away.count
        let outside = bag.folders.map(\.path).filter { $0 != cwd }.map(CloudFolders.short)
        let skipped = (left > 0 ? " (\(left == 1 ? "1 big file stays here and goes there only if it is needed" : "\(left) big files stay here and go there only if one is needed"))" : "") + (outside.isEmpty ? "" : ", and with \(ListFormatter.localizedString(byJoining: outside)), where it works too")
        // Whose sign-ins went along is said: they are your accounts.
        let next = ins.dropFirst().map(\.account.label)
        let on = "on \(ins[0].account.label) (\(ins[0].source))" + (next.isEmpty ? "" : ", and at its limit goes on with \(ListFormatter.localizedString(byJoining: next))")
            + (hub.map { $0.name.isEmpty ? ", with your GitHub account" : ", with your GitHub account \($0.name)" } ?? "")
        if asked {
            s.banner = "Working in the cloud (Agents VPS · \(remote.machine)). It comes back here when the turn ends."
            if !s.side {
                s.append(.note("Sent to the cloud (\(remote.machine)): \(turn == nil ? "its work" : "this turn") moved there with its transcript and uncommitted changes" + skipped +
                               ". It works there \(on). It comes back here when the turn ends."))
            }
        } else {
            s.banner = "Working in the cloud (Agents VPS · \(remote.machine)) while the Mac sleeps. It comes back here when the turn ends."
            s.append(.note("The Mac is going to sleep: this turn moved to the cloud (\(remote.machine)) with its transcript and uncommitted changes" + skipped +
                           ". It works there \(on). It comes back when the Mac wakes."))
        }
        return repoKey
    }

    /// Sets the folder up on the machine: lease checked and taken, the repository at the Mac's path brought up to
    /// date from the parts beside the run, HEAD checked out with S's changes on top as uncommitted edits, the transcript folder in place.
    /// Where other chats work in the folder already nothing is checked out (`way`).
    /// `snap` nil: a project without git, whose files came as a plain folder.
    nonisolated static func prepareScript(sid: String, epoch: Int, snap: GitSync.Snapshot?, cwd: String, parts: Int, sub: Bool,
                                          name: String = "", email: String = "", way: Way = .fresh, ends: [String] = [], links: String = "", away: [String] = []) -> String {
        let q = Launcher.q
        let folder = Self.folderName(cwd)
        let tree: String
        if let snap {
        let landing = GitSync.landing(snap, id: sid, parts: parts, first: false, ends: ends)
        switch way {
        case .shared: tree = "cd \"$R\""
        case .joined(let was): tree = landing + "\ncd \"$R\"\n" + GitSync.joining(snap, was: was)
        case .fresh: tree = landing + """

            cd "$R"
            \(GitSync.checkout(snap))
            git config user.name \(q(name.isEmpty ? "Coworker Code" : name)); git config user.email \(q(email.isEmpty ? "coworker-code@localhost" : email))
            # S's files over HEAD's, and the index back on HEAD: what was uncommitted on the Mac is uncommitted here.
            git read-tree -m -u \(snap.head) \(snap.commit); git reset -q
            \(links)
            """
        }
        } else { tree = "cd \"$R\"" }
        let pass = snap == nil ? ":" : GitSync.passOver(away)
        return """
        set -e
        D=\(q(runsDir + "/" + sid)); R=\(q(snap?.root ?? cwd)); C=\(q(cwd)); P="$HOME/.claude/projects/"\(q(folder))
        mkdir -p "$D" "$P"
        exec 9>"$D/.lock"; flock 9
        cur=$(cat "$D/lease" 2>/dev/null || echo "mac 0"); n=${cur##* }
        if [ "$n" -ge \(epoch) ]; then echo "stale lease: $cur"; exit 3; fi
        B=\(q(runsDir + "/bin")); mkdir -p "$B"
        for x in run wait bring tell; do if [ -e "$D/$x.new" ]; then mv -f "$D/$x.new" "$B/$x.sh"; fi; done
        for x in talk point mend hold; do if [ -e "$D/$x.new" ]; then mv -f "$D/$x.new" "$B/$x.py"; fi; done
        # The Mac's path is made with sudo; the folder itself must be ours or git (2.34) calls it dubious. Always
        # chown: `[ -w ]` says yes for a root-owned folder on this container's filesystem.
        \(tree)
        \(pass)
        echo \(snap?.head ?? "-") > "$D/base"
        mkdir -p "$C"
        \(sub ? "tar xzf \"$D/sub.tgz\" -C \"$P\"" : ":")
        rm -f "$D/run.log" "$D/run.err" "$D/exit" "$D/w" "$D/back.bundle" "$D/sub.tgz" "$D/stop" "$D/pid" "$D/mac" "$D/agent" "$D/at" "$D/gens" "$D/grew" "$D/goal.json"; rm -rf "$D/want" "$D/mail"; touch "$D/seen"
        echo "cloud \(epoch)" > "$D/lease"; echo queued > "$D/status"
        echo ready
        """
    }

    static let movedPrompt = "The account this session ran on can't go on (its usage limit, or its sign-in), so the session goes on with another one: same machine, same files, same conversation. Background agents, commands and monitors you started have stopped. \(notDeclined) Check where things stand, then continue the task from where it stopped. \(SessionStore.unfinished)"

    /// The detached runner on the machine: one turn of Claude Code if the lease still says so, on the first sign-in that has
    /// room, then W and its bundle. `pack` as its third word: only those, for a run that was cut off.
    static let runner = #"""
    #!/bin/bash
    # Coworker Code: one Claude Code turn for a session the Mac handed over (started detached).
    sid="$1"; epoch="$2"; D="$HOME/.coworker-cloud/$sid"
    # The sign-ins, in the order it may use them. Read through a pipe and out of this process's environment at once: what
    # the agent starts sees the one it runs on and none of the others.
    if [ -n "$CC_KEYS" ]; then
      exec 8< <(printf '%s\n' "$CC_KEYS"); unset CC_KEYS; exec bash "$0" "$@"
    fi
    keys=()
    if { true <&8; } 2>/dev/null; then while IFS= read -r k <&8; do [ -n "$k" ] && keys+=("$k"); done; exec 8<&-; fi
    mine() { [ "$(cat "$D/lease" 2>/dev/null)" = "cloud $epoch" ]; }
    # A word the Mac waits for: whole or not at all, and tried again until the disk takes it. On a full one they were written empty, and the
    # Mac asked for ever. `room` is there to be let go of then (CloudFull.swift).
    put() {
      local i=0
      until { printf '%s\n' "$2" > "$D/$1.new" && [ -s "$D/$1.new" ] && mv -f "$D/$1.new" "$D/$1"; } 2>/dev/null; do
        rm -f "$D/room" "$D/$1.new"; i=$((i + 1)); [ $i -gt "${3:-1000}" ] && return 1; [ $i = 1 ] || sleep 3
      done
    }
    # Why Claude ended before its turn did, read from what it printed since byte $1: "limit", "signin", or nothing.
    spent() {
      tail -c +$(($1 + 1)) "$D/run.log" | python3 -I -c '
    import json, sys
    last, full, at = None, False, 0
    for raw in sys.stdin.buffer:
        if b"\"result\"" not in raw and b"rate_limit_event" not in raw: continue
        try: m = json.loads(raw.decode("utf-8", "replace"))
        except ValueError: continue
        if not isinstance(m, dict): continue
        if m.get("type") == "result": last = m
        if m.get("type") == "rate_limit_event":
            i = m.get("rate_limit_info") or {}
            full = i.get("status") == "rejected" and not str(i.get("overageStatus")).startswith("allowed")
            if full: at = int(i.get("resetsAt") or 0)
    if last and (last.get("is_error") or last.get("subtype") != "success"):
        t = str(last.get("result") or last.get("errors") or "").lower()
        if full or "rate_limit_error" in t or ("limit" in t and ("usage" in t or "reached" in t or "hit your" in t)): print("limit", at)
        elif "failed to authenticate" in t or "claude auth login" in t or "invalid api key" in t: print("signin")
    ' 2>> "$D/run.err"
    }
    # The Mac looks after this run (pollScript). Closed, or its app quit, it hasn't for a minute: then what the Mac would do next is done here.
    mt() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }
    seen() { [ $(($(date +%s) - $(mt "$D/seen"))) -lt "${CC_AWAY:-60}" ]; }
    # Whether it is away, now that something ended at $1: it looks every few seconds, so one look after that says no.
    gone() { [ -n "$CC_ALONE" ] || return 1; while seen; do { [ -e "$D/stop" ] || [ "$(mt "$D/seen")" -gt "$1" ]; } && return 1; sleep 1; done; }
    # Waits here until a time. Not once the Mac is back, after Stop, or when it has the chat again.
    rest() { while [ "$(date +%s)" -lt "$1" ]; do { [ -e "$D/stop" ] || seen || ! mine; } && return 1; mkdir -p /tmp/vps; touch /tmp/vps/busy; sleep "${CC_STEP:-5}"; done; mine; }
    exec 9>"$D/.lock"; flock 9
    if ! mine; then put status refused 5; exit 3; fi
    again=
    if [ "$3" != pack ]; then
      # Started twice: one agent is enough.
      p=$(cat "$D/pid" 2>/dev/null)
      if [ -n "$p" ] && [ "$p" != $$ ] && tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "run.sh $sid "; then exit 0; fi
      if [ -n "$VPS_RESTARTED" ]; then
        # The machine stopped by accident and is up again from its last save, which this run is in.
        [ "$(cat "$D/status")" = done ] && exit 0
        again=1; saved=$(mt "$D/run.log"); touch "$D/run.log"
        # Or it was held for a restart with more room (CloudGrow.swift).
        grew=; [ -e "$D/grew" ] && [ $(($(date +%s) - $(mt "$D/grew"))) -lt 7200 ] && { grew=1; saved=$(mt "$D/grew"); }; rm -f "$D/grew"
        # What was being written then may end in the middle of a line.
        for f in "$D/run.log" "$HOME/.claude/projects/"*"/$sid.jsonl"; do [ -s "$f" ] && python3 -I -c '
    import os, sys
    with open(sys.argv[1], "rb+") as f:
        end = f.seek(0, 2); at = max(0, end - 64_000_000); f.seek(at); i = f.read().rfind(b"\n")
        if i >= 0: f.truncate(at + i + 1)' "$f"; done
        python3 -I "$(dirname "$0")/mend.py" "$HOME/.claude/projects/"*"/$sid.jsonl" 2>/dev/null
        echo "${grew:+grew-}$(date +%s)-$RANDOM$RANDOM $(($(wc -c < "$D/run.log"))) $saved" >> "$D/gens"
        printf '{"type":"coworker_cloud","subtype":"restarted","saved":%d}\n' "$saved" >> "$D/run.log"
        for f in "$D"/mail/*.json.sent; do [ -e "$f" ] && mv -f "$f" "${f%.sent}"; done
        # Locks of a git that was at work then.
        [ -n "$CC_REPO" ] && find "$CC_REPO/.git" -name '*.lock' -type f ! -newer /tmp/deskd/start -delete 2>/dev/null
      fi
      put pid $$ 5 && put status running 5 || exit 28
      head -c "${CC_ROOM:-8000000}" /dev/urandom > "$D/room" 2>/dev/null
    fi
    exec 9>&-
    if [ "$3" = pack ]; then
      [ -s "$D/exit" ] || put exit "$(grep -qiE 'ENOSPC|no space left|disk is full' "$D/run.err" 2>/dev/null && echo 28 || echo 137)"
    elif ! cd "$CC_CWD"; then
      echo "folder missing" >> "$D/run.err"; put exit 1; put status done; exit 1
    else
      n=0; say="$CC_PROMPT"; tries=0; rounds=0
      export CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1
      if [ -n "$again" ]; then
        n=$(cat "$D/at" 2>/dev/null || echo 0); [ "$n" -lt ${#keys[@]} ] || n=0
        CC_MOVED_ONCE="${CC_AGAIN//@MINUTES@/$((($(date +%s) - saved) / 60 + 1))}"
        [ -n "$grew" ] && CC_MOVED_ONCE="${CC_GREW:-$CC_MOVED_ONCE}"
      fi
      code=143
      while [ -z "$again" ] || [ ! -e "$D/stop" ]; do
        echo $n > "$D/at"
        args=(-p --input-format stream-json --replay-user-messages --output-format stream-json --verbose --permission-mode bypassPermissions)
        if [ -n "$CC_FORK" ] && ! ls "$HOME/.claude/projects/"*"/$sid.jsonl" > /dev/null 2>&1; then
          # A copy of a chat that may be at work here. With an equals sign, so that ending that one by its name never ends this one.
          from=$(ls "$HOME/.claude/projects/"*"/$CC_FORK.jsonl" 2> /dev/null | head -1)
          at=$([ -n "$from" ] && python3 -I "$(dirname "$0")/point.py" "$from" "$CC_AT" 2>> "$D/run.err")
          args+=("--resume=$CC_FORK" --fork-session --session-id "$sid"); [ -n "$at" ] && args+=(--resume-session-at "$at")
        else
          args+=(--resume "$sid")
          # Its first message is in the conversation by now, unless it stopped before that.
          first=$([ -n "$CC_FIRST" ] && grep -oE '"uuid": ?"[^"]+"' "$CC_FIRST" | tail -1 | cut -d'"' -f4)
          if [ $rounds -gt 0 ] || [ -n "$again" ]; then
            say="${CC_MOVED_ONCE:-$CC_MOVED}"
            if [ -z "$again" ] || [ -z "$first" ] || grep -qF "$first" "$HOME/.claude/projects/"*"/$sid.jsonl"; then CC_FIRST=; fi
          fi
          CC_MOVED_ONCE=
        fi
        [ -n "$CC_MODEL" ] && args+=(--model "$CC_MODEL")
        [ -n "$CC_EFFORT" ] && args+=(--effort "$CC_EFFORT")
        [ -n "$CC_APPEND" ] && args+=(--append-system-prompt "$CC_APPEND")
        touch "$D/run.log"; from=$(($(wc -c < "$D/run.log"))); began=$(date +%s)
        CLAUDE_CODE_OAUTH_TOKEN="${keys[$n]}" CC_SAY="$say" CC_FIRST="$CC_FIRST" python3 -I "$(dirname "$0")/talk.py" "$D" claude "${args[@]}" < /dev/null >> "$D/run.log" 2>> "$D/run.err"
        code=$?; ended=$(date +%s); rounds=$((rounds + 1))
        read -r why reset <<< "$(spent "$from")"
        if [ -z "$why" ]; then
          # Cut off by an error (the API, its own process): the Mac would try again. With the Mac away it is tried here, after 1, 2, 4 .. minutes.
          [ "$code" = 0 ] && break
          [ $((ended - began)) -gt 600 ] && tries=0
          if [ -e "$D/stop" ] || ! mine || [ $tries -ge 8 ] || ! gone "$ended"; then break; fi
          rest $((ended + ${CC_MINUTE:-60} * (tries > 4 ? 30 : 1 << tries))) || break
          tries=$((tries + 1)); CC_MOVED_ONCE="$CC_CUT"
          printf '{"type":"coworker_cloud","subtype":"moved","why":"cut","to":%d}\n' "$n" >> "$D/run.log"
          continue
        fi
        tries=0
        [ "$why" = limit ] && resets[$n]=${reset:-0}
        # The next one takes over; not after Stop, nor once the Mac has the session back.
        if [ $((n + 1)) -ge ${#keys[@]} ] || [ -e "$D/stop" ] || ! mine; then
          # None is left. The Mac would go on after the first reset; with the Mac away that is waited for here, for six hours at most.
          soon=; for i in "${!resets[@]}"; do [ "${resets[$i]}" -gt 0 ] && { [ -z "$soon" ] || [ "${resets[$i]}" -lt "${resets[$soon]}" ]; } && soon=$i; done
          if [ -n "$soon" ] && [ ! -e "$D/stop" ] && mine && [ $((resets[soon] - ended)) -lt 21600 ] && gone "$ended"; then
            printf '{"type":"coworker_cloud","subtype":"rests","until":%d,"to":%d}\n' "${resets[$soon]}" "$soon" >> "$D/run.log"
            if rest $((resets[soon] + ${CC_MINUTE:-60})); then
              n=$soon; resets=(); CC_MOVED_ONCE="$CC_RESET"
              printf '{"type":"coworker_cloud","subtype":"moved","why":"reset","to":%d}\n' "$n" >> "$D/run.log"
              continue
            fi
          fi
          printf '{"type":"coworker_cloud","subtype":"spent","why":"%s"}\n' "$why" >> "$D/run.log"; break
        fi
        n=$((n + 1))
        printf '{"type":"coworker_cloud","subtype":"moved","why":"%s","to":%d}\n' "$why" "$n" >> "$D/run.log"
      done
      put exit "$code"
    fi
    rm -f "$D/room"
    # Lines of the conversation that a full disk broke.
    python3 -I "$(dirname "$0")/mend.py" "$HOME/.claude/projects/"*"/$sid.jsonl" 2>/dev/null
    keys=(); unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY GH_TOKEN
    if [ -n "${CC_REPO:=$4}" ] && cd "$CC_REPO" 2>/dev/null; then
      base=$(cat "$D/base"); head=$(git rev-parse HEAD)
      idx=$(mktemp); cp "$(git rev-parse --git-path index)" "$idx" 2>/dev/null || true
      # Other chats may be writing here: a file that goes while it is read makes git give up, and what it had by then isn't the folder.
      tree=
      for i in 1 2 3 4 5 6; do
        if GIT_INDEX_FILE="$idx" git add -A -- . ':(exclude,glob)**/node_modules' ':(exclude,glob)**/.env' ':(exclude,glob)**/.env.*' 2>> "$D/run.err"; then
          tree=$(GIT_INDEX_FILE="$idx" git write-tree 2>> "$D/run.err") && [ -n "$tree" ] && break
        fi
        tree=; sleep 1
      done
      rm -f "$idx"
      [ -n "$tree" ] && w=$(git -c user.name="Coworker Code" -c user.email=coworker-code@localhost -c commit.gpgsign=false commit-tree "$tree" -p "$head" -m "Coworker Code: the cloud turn's result") &&
      git update-ref "refs/coworker/w/$sid" "$w" &&
      git bundle create -q "$D/back.bundle" "refs/coworker/w/$sid" "^$base" 2>> "$D/run.err" && { echo "$w $head"; git remote -v; } > "$D/w"
    fi
    put status done
    """#

    /// What the Mac asks each time: the run's state, its exit code, the size of its log, then the log from `offset`. A run whose
    /// process is gone (the machine restarted under it) would say "running" for ever: it reads "died". So does one whose word is empty, for a
    /// full disk took it. `most`: how much of the log.
    /// `epoch`: on a machine that was started from an older save lies an older run of this chat. It said "done", and its conversation came back over
    /// the newer one here. `looks`: this Mac is awake and takes over between two turns (CloudAlone.swift).
    nonisolated static func pollScript(dir: String, offset: Int, most: Int = CloudHandoff.chunk, epoch: Int = 0, looks: Bool = false) -> String {
        """
        D=\(Launcher.q(dir)); \(looks ? "[ -d \"$D\" ] && touch \"$D/seen\"; " : "")s=$(cat "$D/status" 2>/dev/null || echo none); p=$(cat "$D/pid" 2>/dev/null); e=$(cat "$D/exit" 2>/dev/null)
        s=${s:-running}
        l=$(cat "$D/lease" 2>/dev/null); if [ "$s" != none ] && [ "${l##* }" -lt \(epoch) ] 2>/dev/null; then s=none; fi
        if [ "$s" = running ] && [ -n "$p" ] && ! grep -qa run.sh "/proc/$p/cmdline" 2>/dev/null; then s=$(cat "$D/status"); s=${s:-running}; [ "$s" = running ] && s=died; fi
        printf '%s %s %s %s %s\\n' "$s" "${e:--}" "$(stat -c %s "$D/run.log" 2>/dev/null || echo 0)" "$(ls "$D/want" 2>/dev/null | grep -c '\\.ask$')" "$({ tr ' \\n' ':,' < "$D/gens" | grep .; } 2>/dev/null || echo -)"; tail -c +\(offset + 1) "$D/run.log" 2>/dev/null | head -c \(most)
        """
    }

    // MARK: following the cloud run, and taking it back

    nonisolated static let chunk = 2_000_000

    /// A poll of `most` bytes from `offset` brought no whole line, though the log goes on: read on from where, and how much at once.
    /// One line longer than that (a picture in it) needs a bigger piece; one over 64 MB is passed over. Half a line at the end of a
    /// run that is over never gets its other half: it counts as read. The chat waited for it for good, "working in the cloud".
    nonisolated static func stuck(_ p: Poll, offset: Int, most: Int) -> (offset: Int, most: Int) {
        guard p.consumed == 0, p.size > offset else { return (offset, chunk) }
        if p.size - offset > most { return most < 64_000_000 ? (offset, min(most * 2, 64_000_000)) : (offset + most, most) }
        return ["done", "refused", "died"].contains(p.status) ? (p.size, chunk) : (offset, most)
    }

    /// The Mac woke: follow every session that is in the cloud.
    func macWoke() {
        for id in records.keys { Task { try? await Task.sleep(nanoseconds: 3_000_000_000); await follow(id) } }
    }

    /// At launch: sessions still in the cloud (the app quit or was updated meanwhile) are followed again.
    func start() {
        guard Lifecycle.isPrimary else { return }
        AppModel.shared.vps.mendKey()
        for id in records.keys { Task { await follow(id) } }
        CloudMachine.shared.watch()
        awaitDawn(now: true)
    }

    /// What one poll of the run says. Pure, so `--units` can check it.
    struct Poll: Equatable {
        var status: String
        var exit: Int?
        var size: Int
        var lines: [String]
        var consumed: Int   // bytes of the whole lines in this chunk
        var asks = 0        // files it waits for from this Mac (CloudBring.swift)
        var gens: [Gen] = []
    }

    nonisolated static func parsePoll(_ out: String) -> Poll? {
        guard let nl = out.firstIndex(of: "\n") else { return nil }
        let head = out[..<nl].split(separator: " ").map(String.init)
        guard (3...5).contains(head.count) else { return nil }
        var body = String(out[out.index(after: nl)...])
        // Only whole lines: the chunk may end in the middle of one.
        if let last = body.lastIndex(of: "\n") { body = String(body[...last]) } else { body = "" }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
        return Poll(status: head[0], exit: Int(head[1]), size: Int(head[2]) ?? 0, lines: lines, consumed: body.utf8.count, asks: head.count > 3 ? Int(head[3]) ?? 0 : 0, gens: head.count > 4 ? gens(head[4]) : [])
    }

    /// Follows a cloud run: shows its output in the chat as it comes, and takes the session back when it ends.
    func follow(_ id: UUID) async {
        guard !following.contains(id) else { return }
        following.insert(id)
        defer { following.remove(id) }
        var wait: UInt64 = 3
        var wake = true
        var asleepSince: Date?
        var most = Self.chunk
        while let r = records[id] {
            guard let s = AppModel.shared.sessions.session(id) else { records[id] = nil; save(); return }
            guard let remote = remoteFor(r) else { s.banner = "In the cloud; connect the Agents VPS to follow it."; return }
            // The Mac wakes for a moment now and then with its lid closed. A chat taken back then stood here until morning.
            if SleepGuard.shared.sleptAt != nil || shutForTests { try? await Task.sleep(nanoseconds: 5_000_000_000); continue }
            let cmd = Self.pollScript(dir: Self.runsDir + "/" + r.sid, offset: r.offset, most: most, epoch: r.epoch, looks: true)
            do {
                // A machine that slept after the turn wakes for this (once, and again after an error).
                if wake { try await remote.ensure(waitSeconds: 30); wake = false }
                let out = try await remote.exec(cmd, timeout: most > Self.chunk ? 180 : 60)
                guard let p = Self.parsePoll(out.stdout) else { throw EngineError("unexpected answer from the machine") }
                wait = 3
                asleepSince = nil
                if p.status != "none", let back = Self.rewound(p.gens, known: r.gen, offset: r.offset) {
                    // Read on from where the log is the same; what came with this poll began somewhere else.
                    replay[id] = nil
                    note(id) { ($0.gen, $0.offset) = (back.id, back.offset) }
                    startedAgain(s, saved: back.saved, grew: back.grew)
                    if r.stopped == true || r.recalled == true { halt(r, remote) }
                    continue
                }
                let engine = replay[id] ?? ClaudeEngine(following: s)
                replay[id] = engine
                for l in p.lines where !l.trimmed.isEmpty && !heard(l, s) { engine.replay(l) }
                if p.consumed > 0 { records[id]?.offset += p.consumed; save() }
                let next = Self.stuck(p, offset: r.offset, most: most)
                most = next.most
                if next.offset > r.offset { records[id]?.offset = next.offset; save() }
                if p.asks > 0, p.status == "running" { Task { await bring(id) } }
                if !bringing.contains(id), !(s.banner ?? "").hasPrefix("Working in the cloud") {
                    s.banner = "Working in the cloud (Agents VPS · \(r.machine)). It comes back here when the turn ends."
                }
                let caughtUp = (records[id]?.offset ?? 0) >= p.size
                if (p.status == "done" || p.status == "refused") && caughtUp {
                    await pullBack(id, p.status == "refused" ? .refused : .ended, exit: p.exit)
                    return
                }
                if p.status == "died" && caughtUp {
                    // What it had done by then is packed as at the end of a run; the next poll finds it done.
                    let q = Launcher.q
                    _ = try await remote.exec("bash \(q(Self.runsDir + "/bin/run.sh")) \(q(r.sid)) \(r.epoch) pack \(q(r.git?.root ?? ""))", timeout: 120)
                    continue
                }
                if ["none", "queued"].contains(p.status) && Date().timeIntervalSince(r.started) > 120 {
                    // The run's folder is gone (the machine was reset), or it never began: nothing ran that can come back.
                    await pullBack(id, p.status == "none" ? .lost : .refused)
                    return
                }
            } catch {
                // Asleep until its hours begin anew, with the work on its disk: asking every half minute changes nothing.
                let spent = error.localizedDescription.contains("the daily limit")
                if asleepSince == nil { asleepSince = Date() }
                let waking = Self.wakes(error.localizedDescription, since: asleepSince ?? Date())
                if !spent { await CloudMachine.shared.look() }
                s.banner = spent ? "The cloud machine has used up its hours for today. This chat goes on after \(Dates.clock(Self.midnight()))."
                    : CloudMachine.shared.growing ? "The cloud machine is getting more room. This chat goes on there in a minute or two."
                    : waking ? Self.wakingWords
                    : "In the cloud; can't reach the machine right now (\(error.localizedDescription.clipped(80))). Trying again."
                wait = spent ? 300 : waking ? 3 : min(wait * 2, 30)
                wake = true
            }
            if wait == 3, let until = quick[id] { if until > Date() { wait = 1 } else { quick[id] = nil } }
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
        }
    }

    /// It sleeps after twenty quiet minutes, and with 22 GB of files it took 146 seconds to be awake again: longer than one call waits for it.
    /// Until then it answers "asleep", which read as out of reach. After ten minutes of that something is wrong with it.
    nonisolated static func wakes(_ error: String, since: Date, now: Date = Date()) -> Bool { error == "Agents VPS: asleep" && now.timeIntervalSince(since) < 600 }
    nonisolated static let wakingWords = "Waking the cloud machine. This can take a few minutes."

    /// When the machine's day begins anew: midnight UTC.
    nonisolated static func midnight(after now: Date = Date()) -> Date { Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 86_400).rounded(.down) * 86_400 + 86_400) }

    func remoteFor(_ r: Record) -> CloudRemote? {
        guard var x = remote() else { return nil }
        x.machine = r.machine
        return x
    }

    /// The cloud turn ended: transcript and git result back, lease back, session back.
    enum Fate { case ended, refused, lost }

    func pullBack(_ id: UUID, _ fate: Fate = .ended, exit: Int? = 0) async {
        guard let r = records[id], let remote = remoteFor(r), let s = AppModel.shared.sessions.session(id) else { return }
        let slow = Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if !Task.isCancelled { returning.insert(id) } }
        defer { slow.cancel(); returning.remove(id) }
        let dir = Self.runsDir + "/" + r.sid
        let q = Launcher.q
        var notes: [String] = []
        var ok = true, onlyHere = ""
        // None runs here while the cloud works. One that does all the same would write into the conversation that is added to below.
        if s.engine != nil { AppModel.shared.sessions.retireEngine(s, hard: true) }
        // Over: a machine that stops from now on doesn't start it again.
        await remote.dropRun(r.sid)
        do {
            if fate == .ended {
                // What was said there, added to the conversation here.
                let folder = Self.folderName(r.cwd), file = "\(Self.home)/.claude/projects/\(folder)/\(r.sid).jsonl"
                let from = r.talkFrom ?? 0, sent = r.talkSent ?? 0
                let left = try await remote.exec("D=\(q(dir)); " + CloudTranscript.leaving(file, sent: sent, mark: sent > 0 ? CloudTranscript.mark(r.transcript, end: from + sent, sent: sent) : "none"), timeout: 300)
                if left.ok, let d = try await remote.get(dir + "/talk-back.gz") {
                    // Not while it is being copied to another account.
                    await s.road.enter()
                    defer { s.road.leave() }
                    // One that began there has none here yet.
                    if !FileManager.default.fileExists(atPath: r.transcript) {
                        try FileManager.default.createDirectory(atPath: (r.transcript as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                        FileManager.default.createFile(atPath: r.transcript, contents: nil)
                    }
                    try await CloudTranscript.rejoin(r.transcript, keep: left.stdout.trimmed == "added" ? from + sent : from, packed: d)
                }
                let sub = try await remote.exec("D=\(q(dir)); cd \"$HOME/.claude/projects/\"\(q(folder)) 2>/dev/null && [ -d \(q(r.sid)) ] && [ -n \"$(find \(q(r.sid)) -type f -newer \"$D/base\" | head -1)\" ] && find \(q(r.sid)) -type f -newer \"$D/base\" -print0 | tar czf \"$D/sub-back.tgz\" --null -T - && echo yes", timeout: 60)
                if sub.stdout.contains("yes"), let d = try await remote.get(dir + "/sub-back.tgz") {
                    let tgz = NSTemporaryDirectory() + "coworker-sub-back-\(UUID().uuidString).tgz"
                    try d.write(to: URL(fileURLWithPath: tgz))
                    _ = await Shell.run("/usr/bin/tar", ["xzf", tgz, "-C", (r.transcript as NSString).deletingLastPathComponent], timeout: 60)
                    try? FileManager.default.removeItem(atPath: tgz)
                }
                onlyHere = String(decoding: try await remote.get(dir + "/mac") ?? Data(), as: UTF8.self).trimmed
                // A side chat's files come with the chats that work in them too. As the last one there it brings them itself.
                let withOthers = r.light == true && records.values.contains { $0.session != id && $0.machine == r.machine && $0.cwd == r.cwd }
                if r.light == true, !withOthers, let root = r.git?.root {
                    _ = try await remote.exec("bash \(q(Self.runsDir + "/bin/run.sh")) \(q(r.sid)) \(r.epoch) pack \(q(root))", timeout: 120)
                }
                for f in withOthers ? [] : r.folders ?? [] {
                    do {
                        if let w = try await CloudFolders.pull(f, remote, progress: { if $1 > 20_000_000 { s.banner = "Bringing back \(CloudFolders.short(f)): \(Self.mb($0, $1))" } }).words { notes.append("in \(CloudFolders.short(f)) \(w)") }
                    } catch {
                        // Not a reason to keep the chat there for good.
                        tries[id, default: 0] += 1
                        if tries[id] ?? 0 < 4 { throw error }
                        ok = false
                        notes.append("what it did in \(CloudFolders.short(f)) is still on the cloud machine: \(error.localizedDescription.clipped(160))")
                    }
                }
                if withOthers, let root = r.git?.root { await GitSync.cleanUp(root: root, id: r.sid) }
                else if let root = r.git?.root {
                    let key = Self.key(r.machine, root)
                    // W and its commit, then the links it has there.
                    let report = String(decoding: try await remote.get(dir + "/w") ?? Data(), as: UTF8.self).trimmed.split(separator: "\n", maxSplits: 1).map(String.init)
                    let wline = (report.first ?? "").split(separator: " ").map(String.init)
                    if wline.count == 2, let bundle = try await remote.get(dir + "/back.bundle") {
                        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "coworker-back-\(UUID().uuidString).bundle")
                        try bundle.write(to: file)
                        defer { try? FileManager.default.removeItem(at: file) }
                        // One at a time in a folder. Counted from where both were the same last, which another chat may have moved on.
                        let gate = Turnstile.of("cloud folder " + key)
                        await gate.enter()
                        defer { gate.leave() }
                        guard let snap = records[id]?.git else { return }
                        switch await GitSync.apply(bundle: file, snapshot: snap, id: r.sid, w: wline[0], cloudHead: wline[1]) {
                        case .applied(let commits, let files):
                            let others = mates(key, but: id).isEmpty ? "" : ", with what \(who(key, but: id)) had done there by then"
                            notes.append("its changes are in your files (\(files) file\(files == 1 ? "" : "s")" +
                                         (commits > 0 ? ", \(commits) commit\(commits == 1 ? "" : "s") made in the cloud" : "") + others + ")")
                            if commits > 0 { repos[key] = wline[1] }
                            if let now = await GitSync.after(snap, w: wline[0], cloudHead: wline[1]) { await moved(key, to: now) }
                        case .branch(let name, let why):
                            notes.append("\(why), so its work is on the branch \(name) and your files were left as they are")
                        case .nothing:
                            notes.append("no files changed there")
                        case .failed(let msg):
                            ok = false
                            notes.append("its changes weren't applied: \(msg)")
                        }
                        let new = await CloudGitHub.adopt(CloudGitHub.links(report.dropFirst().first ?? ""), root: root)
                        if !new.isEmpty { notes.append("the project is linked to \(ListFormatter.localizedString(byJoining: new.map { CloudGitHub.short($0.url) })) now") }
                    } else {
                        ok = false
                        let err = String(decoding: try await remote.get(dir + "/run.err") ?? Data(), as: UTF8.self).trimmed
                        notes.append("the cloud didn't leave a git result" + (err.isEmpty ? "" : ": " + err.suffixClipped(200)))
                    }
                    await GitSync.cleanUp(root: root, id: r.sid)
                }
                // You put the chat on another account meanwhile: that profile needs the cloud's conversation too.
                if let home = r.home, home != s.accountId, s.provider == .claude {
                    await s.road.enter()
                    await AppModel.shared.sessions.copyClaudeTranscript(sessionId: r.sid, from: home, to: s.accountId, fromCwd: s.cwd)
                    s.road.leave()
                }
            } else {
                // One that never began changed nothing; one that is gone took what it had done along.
                ok = fate == .refused
                notes.append(ok ? "nothing had changed there" : "what it had done there since \(Dates.clock(r.started)) is lost")
            }
            // The lease comes back: a run that never started can't start any more.
            _ = try await remote.exec("D=\(q(dir)); mkdir -p \"$D\"; exec 9>\"$D/.lock\"; flock 9; echo 'mac \(r.epoch + 1)' > \"$D/lease\"; rm -f \"$D/back.bundle\" \"$D/sub-back.tgz\" \"$D/talk-back.gz\"", timeout: 30)
        } catch {
            // Can't reach the machine or a file failed: keep the record and try again.
            s.banner = "The cloud turn ended, but bringing it back failed (\(error.localizedDescription.clipped(100))). Trying again."
            Task { try? await Task.sleep(nanoseconds: 15_000_000_000); await self.follow(id) }
            return
        }
        leases[r.sid] = r.epoch + 1
        records[id] = nil
        (replay[id], tries[id], quick[id]) = (nil, nil, nil)
        save()
        CloudMachine.shared.growIfQuiet()
        // It never read the message it began with: that goes to an agent here.
        if let first = r.first, let m = s.onItsWay.first(where: { $0.id == first }), r.stopped != true, s.archivedAt == nil {
            if s.state.busy { s.state = .idle }
            (s.engine, s.banner, s.upNextPaused) = (nil, nil, r.queuePaused)
            hereOnce.insert(id)
            s.append(.note("The cloud didn't take the message. It goes on here."))
            Task { await AppModel.shared.sessions.send(s, m.text, images: m.images, echo: false, again: m) }
            return
        }
        unheard(s)
        if s.state.busy { s.state = .idle }
        s.engine = nil
        s.banner = nil
        // The run is over, and with it whatever its rows still say is running.
        s.background = 0
        s.settleRows()
        let mine = AppModel.shared.accounts
        let names = r.accounts.map { $0.prefix((r.at ?? 0) + 1).map { mine.account($0)?.label ?? "an account" } } ?? []
        // Not one that went to another agent meanwhile, or began a new conversation.
        let mineStill = s.provider == .claude && s.engineId == r.sid
        let why = mineStill ? Self.unfinished(r, exit: exit, fate: fate, names: names) ?? (onlyHere.isEmpty || r.stopped == true ? nil : "what is left needs this Mac (\(onlyHere.clipped(200)))") : nil
        if why != nil { hereOnce.insert(id) }
        // One that goes there again with its next turn hears nothing of it.
        else if mineStill, fate == .ended, s.movedNote == nil, !goesNext(s) { s.movedNote = Self.homeNote }
        if !s.side || why != nil || !notes.isEmpty {
            s.append(.note((why.map { "Back on this Mac: \($0). It goes on here" } ?? "Back on this Mac after the cloud turn") +
                           (notes.isEmpty ? "." : (why == nil ? ": " : "; ") + notes.joined(separator: "; ") + ".")))
        }
        s.upNextPaused = r.queuePaused
        AppModel.shared.sessions.save()
        if !s.side { CloudNotify.cameBack(s, ok: ok) }
        if let why { goOnHere(s, Self.backPrompt(why, notes, lost: fate == .lost ? Self.lastWords(s, since: r.started) : nil), limit: r.spent == "limit" ? r.said ?? "Usage limit reached" : nil) }
        else { AppModel.shared.sessions.sendNextQueued(s) }
    }

    // MARK: hooks from SessionStore

    /// A message for a session in the cloud goes to its agent there, or waits for it to come back where that can't be (Coworker Code's own
    /// resume prompts are dropped: the cloud run continues the turn already). True when that was all.
    func hold(_ s: AgentSession, _ said: [QueuedMessage], echo: Bool) -> Bool {
        guard inCloud(s) else { return false }
        guard echo else { return true }
        if hears(s) { tell(s, said); return true }
        for m in said { AppModel.shared.sessions.enqueue(s, m.text, images: m.images, program: true, byProgram: m.byProgram == true) }
        if isLeaving(s) { soon[s.id, default: []].formUnion(s.upNext.suffix(said.count).map(\.id)) }
        // Once for a stay there: with Send Now it stood in one chat seven times. On its way there it is said by the pill.
        if let from = records[s.id]?.started, !s.items.contains(where: { $0.kind == .note && $0.text == Self.waitsNote && $0.at >= from }) { s.append(.note(Self.waitsNote)) }
        return true
    }

    /// Stop on a session in the cloud stops the cloud run (what it did so far still comes back).
    /// `back`: Bring Back, and what isn't done goes on here.
    func stopCloud(_ s: AgentSession, back: Bool = false) -> Bool {
        guard let r = records[s.id], let remote = remoteFor(r) else { return false }
        if back, r.recalled == true { return true }
        note(s.id) { if back { $0.recalled = true } else { $0.stopped = true } }
        Task {
            await remote.dropRun(r.sid)
            await halted(r, remote)
            if !s.side { s.append(.note(back ? "Bringing it back to this Mac, with what it did there." : "Stopping the cloud run. What it did so far comes back here.")) }
        }
        return true
    }

    /// The mark first: a run that just changes its account doesn't start again.
    private func halted(_ r: Record, _ remote: CloudRemote) async {
        _ = try? await remote.exec("cd \(Launcher.q(Self.runsDir + "/" + r.sid)); touch stop; if [ -s agent ]; then kill -TERM \"$(cat agent)\"; else pkill -TERM -f -- \(Launcher.q("--resume " + r.sid)); fi; true", timeout: 30)
    }
    private func halt(_ r: Record, _ remote: CloudRemote) { Task { await halted(r, remote) } }

    /// After a local turn: a repository the machine has never had is copied there once, so a hand-off at sleep only
    /// sends a small bundle.
    func turnEnded(_ s: AgentSession) {
        if here.contains(s.id) { here.remove(s.id) }
        guard Lifecycle.isPrimary, UserDefaults.standard.bool(forKey: CloudPrefs.handoff), !inCloud(s), s.provider == .claude,
              AppModel.shared.accounts.account(s.accountId)?.host == nil, let remote = remote() else { return }
        Task {
            guard let (root, _) = await Git.root(of: s.cwd) else { return }
            let key = remote.machine + "|" + root
            guard repos[key] == nil, Date().timeIntervalSince(preseeded[key] ?? .distantPast) > 12 * 3600 else { return }
            preseeded[key] = Date()
            await preseed(root: root, remote: remote, limit: Self.aheadLimit)
        }
    }

    func forget(_ root: String, on machine: String) { repos[machine + "|" + root] = nil; save() }
    func known(on machine: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: repos.filter { $0.key.hasPrefix(machine + "|") }.map { (String($0.key.dropFirst(machine.count + 1)), $0.value) })
    }
    func learned(_ root: String, _ head: String, on machine: String) { repos[machine + "|" + root] = head; save() }
}
