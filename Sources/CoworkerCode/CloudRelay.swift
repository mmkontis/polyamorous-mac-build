import Foundation

/// A chat in the cloud whose account runs out over there goes on (26 Dec 2026). It used to stop: the Mac read the limit in the
/// run's output, moved its own old copy of the conversation to another account and asked that one to continue, which `hold`
/// threw away because the chat was in the cloud; then the cloud's conversation came back into the profile the chat had left.
///
/// Now, in this order:
/// 1. The machine goes on by itself, also while the Mac sleeps: the run gets the sign-ins of the accounts that have room, in
///    the order the chat would take them here, and starts the same conversation again with the next one (`runner`).
/// 2. With none left the chat comes back with all it did there, and goes on here: at once when an account has room (one whose
///    sign-in only this Mac can renew, say), else by itself after the first reset (GoesOn.swift).
/// The same for a sign-in that ran out over there, a run that was cut off, and one that never began. After Stop it stays.
extension CloudHandoff {
    typealias SignIn = (account: Account, value: String, source: String)

    // MARK: which accounts it may use there

    /// How an account looks for a run in the cloud: `out` is one that surely can't take a turn now.
    struct Look: Equatable { var id: String; var usable: Bool; var out: Bool }

    /// The accounts a run may use, in order: the chat's own, then (when it may move) the others with room as routing has them. Its own
    /// comes last when it is nearly full, and not at all when it is out. Pure, so `--units` can check it.
    nonisolated static func line(own: String, moves: Bool, looks: [Look]) -> [String] {
        let mine = looks.first { $0.id == own }
        let rest = moves ? looks.filter { $0.id != own && $0.usable }.map(\.id) : []
        if mine?.usable ?? true { return [own] + rest }
        return rest + (mine?.out == true ? [] : [own])
    }

    /// The sign-ins the run gets, or why there is none.
    func signIns(_ s: AgentSession, now: Date = Date()) async -> (list: [SignIn], why: String) {
        if let list = signInsForTests { return (list, "") }
        let accounts = AppModel.shared.accounts
        let moves = s.autoAccount && UserDefaults.standard.bool(forKey: Prefs.autoContinue)
        let away = Router.away(s)
        let looks = Router.outlooks(provider: .claude, now: now).filter { ($0.account.host == nil || $0.account.id == s.accountId) && !away.contains($0.account.id) }
            .map { o in
                let told = (o.snapshot?.limitedUntil).map { $0 > now } ?? false
                return Look(id: o.account.id, usable: o.usable, out: o.state == .limited && (told || (o.binding?.left ?? 1) <= 0))
            }
        let ids = Self.line(own: s.accountId, moves: moves, looks: looks)
        guard !ids.isEmpty else { return ([], moves ? "every account is at its usage limit" : "its account is at its usage limit") }
        var out: [SignIn] = []
        for id in ids {
            guard let a = accounts.account(id), let t = await token(for: a) else { continue }
            out.append((a, t.value, t.source))
        }
        return (out, "no account with room has a sign-in the cloud can use (add one under Accounts › Agents VPS)")
    }

    // MARK: what the run says

    /// The account at work in the cloud for this chat.
    func account(of s: AgentSession) -> String? {
        guard let r = records[s.id] else { return nil }
        return r.accounts.flatMap { $0.indices.contains(r.at ?? 0) ? $0[r.at ?? 0] : nil } ?? s.accountId
    }

    private func name(_ id: String?) -> String { AppModel.shared.accounts.account(id)?.label ?? "Its account" }

    /// A limit read in the output of a chat that is in the cloud, or on its way there. Nothing moves on this Mac: routing hears of it,
    /// and the run goes on or comes back by itself. True when nothing of it has to show.
    func limitSaid(_ s: AgentSession, _ text: String?) -> Bool {
        let usage = AppModel.shared.usage
        guard let a = account(of: s) else { usage.markLimited(s.accountId, text: text); return false }
        usage.markLimited(a, text: text)
        if let text { note(s.id) { $0.said = text } }
        return true
    }

    /// Ten calls in a row failed over there. The CLI there gives up by itself; with that the turn isn't over (pullBack).
    func triesFailed(_ s: AgentSession) { note(s.id) { $0.tired = true } }

    /// A line of the run's log that is for the hand-off and not for the chat.
    func heard(_ line: String, _ s: AgentSession) -> Bool {
        guard line.hasPrefix(#"{"type":"coworker_cloud""#) else {
            // The place of "type" in Claude's lines changes from version to version.
            if line.contains(#""result""#), JSONText.decode(line)?.s("type") == "result" { note(s.id) { $0.closed = true } }
            // Another turn there: you wrote, or work that it had left running is done.
            else if records[s.id]?.closed == true, line.contains(#""init""#), let m = JSONText.decode(line), m.s("type") == "system", m.s("subtype") == "init" { note(s.id) { $0.closed = nil } }
            // A chat beside it wrote to it there (teller).
            else if line.contains("(From the chat “"), let m = JSONText.decode(line), m.s("type") == "user", m.b("isReplay") == true,
                    let t = (m.d("message")?.a("content") as? [JSON])?.first?.s("text"), t.hasPrefix("(From the chat “") { s.append(.note(t.replacingOccurrences(of: " beside this one: its agent wrote this, not the user.)", with: ")").clipped(600))) }
            return false
        }
        guard let m = JSONText.decode(line) else { return true }
        // What it did there without the Mac (CloudAlone.swift).
        if m.s("subtype") == "goal" { wentOn(s, m.s("does") ?? "on", text: m.s("text")); note(s.id) { $0.closed = nil }; return true }
        if m.s("subtype") == "rests" {
            let until = Date(timeIntervalSince1970: m.n("until") ?? 0)
            if let from = account(of: s) { AppModel.shared.usage.markLimited(from, text: nil) }
            note(s.id) { ($0.at, $0.closed, $0.said) = (Int(m.n("to") ?? 0), nil, nil) }
            s.append(.note("Every account it has there is at its limit. It waits in the cloud for \(name(account(of: s))), which resets at \(Dates.clock(until))."))
            return true
        }
        guard let why = m.s("why") else { return true }
        let from = account(of: s), gone = name(from)
        if why == "limit", let from, records[s.id]?.said == nil { AppModel.shared.usage.markLimited(from, text: nil) }
        if m.s("subtype") == "spent" { note(s.id) { $0.spent = why }; return true }
        note(s.id) { ($0.at, $0.closed, $0.said, $0.tired) = (Int(m.n("to") ?? 0), nil, nil, nil) }
        if why == "cut" || why == "reset" {
            s.append(.note(why == "cut" ? "It was cut off by an error and tries again, still in the cloud." : "The limit of \(name(account(of: s))) has reset. It goes on, still in the cloud."))
            return true
        }
        var row = TItem.note(why == "limit" ? "\(gone) hit its limit. \(name(account(of: s))) has it from here, still in the cloud."
                             : "\(gone)'s sign-in ran out in the cloud. \(name(account(of: s))) has it from here, still in the cloud.")
        if why == "limit" { row.meta[NapRow.key] = gone }
        s.append(row)
        return true
    }

    // MARK: back here with the turn not done

    /// Why a run that is over didn't end its turn; nil when it did, or when you stopped it.
    static func unfinished(_ r: Record, exit: Int?, fate: Fate, names: [String]) -> String? {
        if r.stopped == true { return nil }
        if r.recalled == true, fate == .ended { return r.closed == true ? nil : "you brought it back" }
        switch fate {
        case .refused: return "the run in the cloud never began"
        case .lost: return "the cloud machine stopped and lost the run"
        case .ended: break
        }
        let who = names.isEmpty ? "its account" : ListFormatter.localizedString(byJoining: names)
        if r.spent == "limit" { return names.count > 1 ? "\(who) hit their usage limits there" : "\(who) hit its usage limit there" }
        if r.spent != nil { return "\(who) couldn't sign in there any more" }
        if r.tired == true, exit != 0 { return "the API couldn't be reached from there" }
        if exit == 28, r.closed != true { return "the cloud machine's disk was full" }
        return exit != 0 && r.closed != true ? "the run in the cloud was cut off" : nil
    }

    /// Only the project's folders come along.
    static let stayedThere = "What you wrote on that machine outside of the project and its folders (in the home folder or /tmp) isn't here: what you still need of it, make again from this conversation."
    /// With the next message after a turn that ended there: nothing else says that commands run here again.
    static let homeNote = "(From Coworker Code, not from the user.) Your last turn ran on a cloud machine. This session is back on the user's Mac now, with what you changed in its project: commands run here, and the Mac's own tools are here again. \(stayedThere)"

    /// `lost`: the run there is gone, and with it what this conversation would have of it; the end of what was said there, as the chat shows it.
    static func backPrompt(_ why: String, _ came: [String], lost: String? = nil) -> String {
        "This session was on a cloud machine and came back to the Mac in the middle of your turn, because \(why). "
        + (lost == nil ? "The conversation is all here" : "Your files and this conversation are as they were before it went there. What you did there is gone, but the user has seen it in the chat, and what reached others stays done (a push, a deploy, a message): look before you do such a thing again")
        + (came.isEmpty ? "" : ". Of the work there: " + came.joined(separator: "; "))
        + ". Background agents, commands and monitors you started have stopped, and the Mac's own tools are here again. " + (lost == nil ? stayedThere + " " : "") + "\(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)" + (lost ?? "")
    }

    /// It goes on here: at once, or after the first reset when no account has room.
    func goOnHere(_ s: AgentSession, _ prompt: String, limit: String?) {
        let store = AppModel.shared.sessions
        guard s.archivedAt == nil, s.provider == .claude else { return }
        if limit != nil, store.roomAt(s) != nil {
            // Your queue waits as after any turn that broke, and goes out once one ends well.
            store.holdQueue(s)
            if store.holdForReset(s) {
                if s.held?.say != nil { s.held?.text = prompt; store.save() }
                return
            }
            // A goal has its own clock: for it this was a turn that failed at the limit.
            s.movedNote = "(From Coworker Code, not from the user.) " + prompt
            (s.turnStart, s.turnTold) = (Date(), false)
            s.append(.error(limit ?? "Usage limit reached"))
            store.turnDied(s)
            return
        }
        if let hook = goOnHook { hook(s, prompt); return }
        // Nothing else begins in it until this does.
        s.limitMoving = true
        Task {
            let hop = store.moveBeforeTurn(s).map { SessionStore.Hop(to: $0.0.account.id, reason: $0.1, limit: limit != nil) }
            if hop == nil { s.limitMoving = false }
            await store.send(s, prompt, echo: false, hop: hop)
        }
    }

    // MARK: the machine first, then the move

    /// Before chats are stopped for Send to Cloud: the machine is up and has their repositories, which takes a minute or more the first
    /// time. They work on meanwhile, and nothing was stopped when one can't go. Why not, for each that can't.
    /// `quiet`: none of them works yet; they go on once this is done (CloudNext.swift).
    /// `round`: the pick it is for. A chat that was taken back meanwhile holds up nobody, and nothing more is copied for it.
    func ready(_ list: [AgentSession], quiet: Bool = false, round: UUID) async -> [UUID: String] {
        var out: [UUID: String] = [:], go: [AgentSession] = []
        func all(_ chats: [AgentSession], _ why: String) { for s in chats { out[s.id] = why } }
        guard let remote = remote() else { all(list, "the Agents VPS isn't connected (Accounts › Agents VPS)"); return out }
        for s in Self.lowestFirst(list).flatMap({ $0 }) {
            if let why = await obstacle(s, next: quiet, asked: true) { out[s.id] = why; continue }
            if let k = waitsFor(s, going: Set(go.map(\.id)), staying: Set(out.keys)) { out[s.id] = Self.waiting(k); continue }
            let (ins, none) = await signIns(s)
            if ins.isEmpty { out[s.id] = none } else { go.append(s) }
        }
        guard !go.isEmpty else { return out }
        var said = ""
        func say(_ text: String) {
            for s in go where wants(s, round) && (said.isEmpty || s.banner == said) { s.banner = text }
            said = text
        }
        say(Self.preparing)
        defer { for s in go where s.banner == said { s.banner = nil } }
        do { try await remote.ensure(waitSeconds: 150) } catch { all(go, Self.plain("the cloud machine didn't start: " + error.localizedDescription.clipped(200))); return out }
        // Asked of the machine, not of what is written down here: with its disk gone, minutes of copying began once the chat had stopped.
        var roots: [String: [AgentSession]] = [:], copied: Set<UUID> = []
        for s in go { if let (root, _) = await Git.root(of: s.cwd) { roots[root, default: []].append(s) } }
        for (root, chats) in roots.sorted(by: { $0.key < $1.key }) where mates(Self.key(remote.machine, root)).isEmpty {
            guard chats.contains(where: { wants($0, round) }) else { continue }
            // One copy of a project at a time: two of its chats picked one after the other would each bring it.
            let gate = Turnstile.of("cloud seed " + Self.key(remote.machine, root))
            await gate.enter()
            defer { gate.leave() }
            guard (try? await holds(root, on: remote)) == nil else { continue }
            let why = await preseed(root: root, remote: remote) { sent, of in
                guard chats.contains(where: { self.wants($0, round) }) else { throw TakenBack() }
                say("Copying the project to the cloud: \(Self.mb(sent, of))")
            }
            if let why { all(chats, why.hasPrefix("the ") ? why : "the project couldn't be copied there: " + why) }
            copied.formUnion(chats.map(\.id))
        }
        // Then the other folders each works in.
        for s in go where out[s.id] == nil && wants(s, round) {
            let (bag, why) = await pack(s)
            if let why { out[s.id] = why; continue }
            bags[s.id] = bag
            do {
                _ = try await along(s, remote, asked: true, again: true) { f, sent, of in
                    guard self.wants(s, round) else { throw TakenBack() }
                    if of > 20_000_000 { say("Copying \(f) to the cloud: \(Self.mb(sent, of))") }
                }
            } catch { out[s.id] = error.localizedDescription.clipped(240); bags[s.id] = nil }
        }
        for s in go where !quiet && out[s.id] == nil && !Self.atWork(s) {
            out[s.id] = copied.contains(s.id) ? "its turn ended while the project was copied. The project is there now, so the next time it goes at once"
                : "its turn ended before the machine was ready"
        }
        return out
    }

    // MARK: the other folders it works in (CloudFolders.swift)

    /// What a chat takes along beside its project's repository. `must`: it doesn't go without these.
    struct Bag: Equatable { var folders: [CloudFolders.Folder] = [], missing: [String] = [], must: Set<String> = [] }

    /// Which ones, from its last commands. Why it can't go, when what it works in is too much.
    func pack(_ s: AgentSession) async -> (Bag, why: String?) {
        let cwd = Git.realPath(s.cwd), top = await Git.root(of: cwd)?.0
        var bag = Bag()
        if top == nil, cwd == CloudFolders.home || CloudFolders.home.hasPrefix(cwd == "/" ? cwd : cwd + "/") { return (bag, "it works in your whole home folder. Move it to a project first") }
        let talk = s.engineId.flatMap { sid in AppModel.shared.accounts.account(s.accountId).flatMap { Self.transcriptPath(home: $0.home, sid: sid, cwd: cwd) } }
        let (own, use) = await CloudFolders.used(talk, project: top ?? cwd, whole: top == nil)
        if top == nil {
            guard let own else { return (bag, "its folder is too big to go along") }
            bag.folders = [.init(path: cwd, without: own.without)]
            bag.must = [cwd]
        }
        if let main = use.main { return (bag, "it works in \(CloudFolders.short(main)), which is too big to go along") }
        bag.folders += use.take
        bag.missing = use.big
        if let m = use.must { bag.must.insert(m) }
        return (bag, nil)
    }

    /// Brings them there, or what changed in them since. `again`: they are kept for when the chat goes. Before sleep only those
    /// that are there already, and only a little: the others are named to the agent.
    func along(_ s: AgentSession, _ remote: CloudRemote, asked: Bool, again: Bool = false, progress: ((String, Int, Int) throws -> Void)? = nil) async throws -> Bag {
        var bag = Bag()
        if let b = bags[s.id] { bag = b } else { bag = await pack(s).0 }
        if !again { bags[s.id] = nil }
        var out = Bag(missing: bag.missing, must: bag.must)
        for f in bag.folders {
            if !asked, CloudFolders.held(f.path, remote.machine).stamp.isEmpty { out.missing.append(f.path); continue }
            do {
                try await CloudFolders.push(f, remote, most: asked ? .max : Self.sleepPayloadLimit, keep: (bag.folders + bags.values.flatMap(\.folders)).map(\.path)) { try progress?(CloudFolders.short(f.path), $0, $1) }
                out.folders.append(f)
            } catch {
                if error is TakenBack || asked && bag.must.contains(f.path) { throw error }
                out.missing.append(f.path)
            }
        }
        if again { bags[s.id] = out }
        return out
    }

    /// Puts HEAD of a project on the machine at the Mac's path, checked out. Nil when done, else why not. What another working copy of
    /// the same project left there isn't sent again.
    @discardableResult
    func preseed(root: String, remote: CloudRemote, limit: Int = CloudHandoff.seedLimit, progress: ((_ sent: Int, _ of: Int) throws -> Void)? = nil) async -> String? {
        let id = "seed-" + String(UUID().uuidString.prefix(8)).lowercased(), dir = Self.runsDir + "/" + id, q = Launcher.q
        guard let snap = await GitSync.headOnly(root) else { return "it has no commit yet" }
        do {
            try await remote.ensure(waitSeconds: 60)
            var beside = await sibling(of: root, on: remote)
            guard var load = await GitSync.load(snap, base: beside?.head, most: limit) else { return "git couldn't list its files" }
            defer { try? FileManager.default.removeItem(atPath: load.list) }
            if load.size > limit { throw GitSync.TooBig(size: load.size, limit: limit) }
            // Its pack, all its files, and some air.
            guard let whole = await GitSync.load(snap, base: nil, history: 0) else { return "git couldn't list its files" }
            try? FileManager.default.removeItem(atPath: whole.list)
            func short() async throws -> String? {
                let free = Int(try await remote.exec("df -B1 --output=avail / | tail -1", timeout: 20).stdout.trimmed) ?? .max
                let need = load.size + whole.files + 500_000_000
                return free >= need ? nil : "the cloud machine has \(free / 1_000_000) MB free and the project needs \(need / 1_000_000)"
            }
            if var why = try await short() {
                // The copies there are only copies: what was done in them came back. With no chat at work in one, they make room.
                guard !records.values.contains(where: { $0.machine == remote.machine }) else { return why + ", while another chat works there" }
                let old = known(on: remote.machine).keys.sorted()
                if !old.isEmpty {
                    _ = try await remote.exec("rm -rf " + old.map(q).joined(separator: " "), timeout: 120)
                    for r in old { forget(r, on: remote.machine) }
                    beside = nil
                    try? FileManager.default.removeItem(atPath: load.list)
                    guard let again = await GitSync.load(snap, base: nil, most: limit) else { return "git couldn't list its files" }
                    load = again
                    if load.size > limit { throw GitSync.TooBig(size: load.size, limit: limit) }
                    guard let still = try await short() else { return try await copy() }
                    why = still
                }
                return why
            }
            return try await copy()

            func copy() async throws -> String? {
                let all = load.size, tally = Tally()
                try progress?(0, all)
                let parts = try await GitSync.stream(load, root: root) { i, d in
                    try await remote.putPart(dir + "/" + GitSync.partName(i), d)
                    let sent = await tally.add(d.count)
                    try await MainActor.run { try progress?(min(sent, all), all) }
                }
                let script = "set -e; D=\(q(dir)); R=\(q(root))\n" + GitSync.landing(snap, id: id, parts: parts, first: true, beside: beside?.root, ends: load.ends)
                    + "git -C \"$R\" update-ref -d \(q("refs/coworker/handoff/" + id)); cd \"$R\"\n" + GitSync.checkout(snap) + "\necho ready\n"
                try await remote.put(dir + "/seed.sh", Data(script.utf8))
                // Minutes for a big one, longer than a request may take: started, then asked after.
                _ = try await remote.startDetached("bash \(q(dir))/seed.sh > \(q(dir))/seed.log 2>&1; echo $? > \(q(dir))/seed.exit")
                let t0 = Date()
                var wait = 0.3
                while Date().timeIntervalSince(t0) < 1200 {
                    try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
                    wait = min(wait * 1.5, 3)
                    let r = try await remote.exec("cat \(q(dir))/seed.exit 2>/dev/null && tail -c 300 \(q(dir))/seed.log", timeout: 30).stdout.trimmed
                    guard !r.isEmpty else { continue }
                    _ = try? await remote.exec("rm -rf \(q(dir))", timeout: 30)
                    guard r.hasPrefix("0"), r.contains("ready") else { return "the machine couldn't unpack it: " + r.suffixClipped(200) }
                    learned(root, snap.head, on: remote.machine)
                    return nil
                }
                return "the machine took too long to unpack it"
            }
        } catch {
            // Half a copy is of no use to anybody there.
            if error is TakenBack { _ = try? await remote.exec("rm -rf \(q(dir))", timeout: 30) }
            return error.localizedDescription
        }
    }

    /// The commit of a project the machine still has, or nil.
    func holds(_ root: String, on remote: CloudRemote) async throws -> String? {
        guard let base = known(on: remote.machine)[root] else { return nil }
        let has = try await remote.exec("git -C \(Launcher.q(root)) cat-file -e \(Launcher.q(base + "^{commit}")) 2>/dev/null && echo yes", timeout: 20)
        if has.stdout.contains("yes") { return base }
        forget(root, on: remote.machine)
        return nil
    }

    private actor Tally { var sum = 0; func add(_ n: Int) -> Int { sum += n; return sum } }

    /// Another working copy of the same project that is on the machine already.
    private func sibling(of root: String, on remote: CloudRemote) async -> (root: String, head: String)? {
        guard let mine = await GitSync.common(root) else { return nil }
        for (r, head) in known(on: remote.machine) where r != root && FileManager.default.fileExists(atPath: r) {
            guard await GitSync.common(r) == mine,
                  let has = try? await remote.exec("git -C \(Launcher.q(r)) cat-file -e \(Launcher.q(head + "^{commit}")) 2>/dev/null && echo yes", timeout: 20), has.stdout.contains("yes") else { continue }
            return (r, head)
        }
        return nil
    }

    /// What keeps a chat here whatever the accounts say. An empty text: nothing to say about it. `next`: it goes with a turn that is still
    /// to begin, so what the last one used says nothing, and a new chat has its transcript by then.
    /// `asked`: you sent it there. Then what only the Mac has doesn't hold it (macWords), and a project without git goes as a plain folder.
    func obstacle(_ s: AgentSession, next: Bool = false, asked: Bool = false) async -> String? {
        // It hadn't read what it was sent: there is nothing to go on with over there. Nor has one that is on its way to another
        // account, and its agent would start here all the same once it is there. Said of a new chat it read as a fault: "it has no transcript yet".
        if !next, Self.notBegun(s) || s.limitMoving { return "" }
        // Over there nothing asks you, and other people's words start its runs (JobTriggers.swift).
        if s.config.outside != nil { return "something outside started it" }
        let root = asked ? nil : await Git.root(of: s.cwd)?.0
        return Self.blocker(provider: s.provider, local: AppModel.shared.accounts.account(s.accountId)?.host == nil, hasTranscript: next || s.engineId != nil,
                            kind: s.kind, macOnlyTool: next || asked ? nil : Self.macOnlyTool(s.items), inRepo: asked || root != nil)
    }
}
