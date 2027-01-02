import SwiftUI
import AppKit

// Sub-sessions a chat starts by itself, as Claude's desktop app does: the agent calls start_session on the app's own
// MCP server (CoworkerMCP.swift), which drops a request in session-inbox; the app makes the session under the chat
// that asked, picks its model (ModelChooser) and account (Router), sends the brief, and keeps a small status file
// per sub-session in sub-sessions/ that the server reads back for get_session, wait_for_session and list_sessions.
// Programs outside the app start chats the same way (README.md, Programs outside the app).

// MARK: - Picking the model

/// Picks a sub-session's model from what it is asked to do: Sonnet for reading, checking and research, Opus for
/// work that writes or changes code and files, Fable for hard reasoning (root causes, races, security). On Codex and Antigravity the model stays the account's and the effort follows the same three steps.
/// A model the chat names wins.
enum ModelChooser {
    enum Tier: String, Codable { case light, standard, deep }

    struct Choice: Equatable {
        var provider: Provider
        var model: String          // the CLI's model id; empty = the account's default
        var effort: String
        var tier: Tier
        var reason: String
        var modelName: String { model.isEmpty ? "\(provider.short) default" : ModelCatalog.name(model) }
    }

    struct Failure: Error { let message: String }

    static func choose(prompt: String, title: String = "", model: String? = nil, provider: String? = nil,
                       effort: String? = nil, parent: Provider) throws -> Choice {
        // A Codex model a ChatGPT sign-in has refused before isn't asked for again: the account's default instead.
        var model = model, provider = provider, refused = ""
        if let m = model?.trimmingCharacters(in: .whitespaces), !m.isEmpty, CodexEngine.unsupported.contains(m) || CodexEngine.unsupported.contains(resolve(m)?.id ?? "") {
            model = "auto"
            provider = "codex"      // still Codex, on the account's own model
            refused = "\(resolve(m)?.name ?? m) isn't available on this ChatGPT account, so its default model; "
        }

        let (tier, why) = tier(title + "\n" + prompt)
        let asked = (model ?? "").trimmed
        if !asked.isEmpty, asked.lowercased() != "auto" {
            guard let o = resolve(asked) else {
                throw Failure(message: "No model called \"\(asked)\". Use auto, sonnet, opus, fable, haiku, a GPT model (Codex) or a Gemini model (Antigravity).")
            }
            let e = validEffort(effort, o.provider) ?? forTier(tier, provider: o.provider).effort
            return Choice(provider: o.provider, model: o.id, effort: e, tier: tier, reason: "the chat asked for \(o.name)")
        }
        let p = Provider(rawValue: (provider ?? "").lowercased()) ?? parent
        let pick = forTier(tier, provider: p)
        return Choice(provider: p, model: pick.model, effort: validEffort(effort, p) ?? pick.effort, tier: tier, reason: refused + why)
    }

    /// The model and effort for a kind of task on a provider.
    static func forTier(_ t: Tier, provider p: Provider) -> (model: String, effort: String) {
        switch p {
        case .claude:
            switch t {
            case .light: return (ModelCatalog.sonnet, "medium")
            case .standard: return (ModelCatalog.opus, "high")
            case .deep: return (ModelCatalog.fable, "high")
            }
        case .codex:
            return ("", t == .light ? "low" : t == .standard ? "medium" : "high")
        case .antigravity:
            return ("gemini-4-neon", t == .light ? "low" : t == .standard ? "medium" : "high")
        }
    }

    static func validEffort(_ e: String?, _ p: Provider) -> String? {
        guard let e = e?.trimmed.lowercased(), !e.isEmpty, e != "auto" else { return nil }
        return ModelCatalog.efforts(p).contains { $0.value == e } || e == ModelCatalog.ultra && ModelCatalog.hasAgents(p) ? e : nil
    }

    /// A model the chat named: an id, a name as the picker shows it, or a short alias.
    static func resolve(_ asked: String) -> ModelOption? {
        let q = asked.trimmed.lowercased()
        let all = ModelCatalog.main + ModelCatalog.moreClaude + ModelCatalog.moreCodex + ModelCatalog.moreAntigravity
        if let o = all.first(where: { $0.id.lowercased() == q || $0.name.lowercased() == q }) { return o }
        let aliases = ["sonnet": ModelCatalog.sonnet, "opus": ModelCatalog.opus, "fable": ModelCatalog.fable,
                       "haiku": ModelCatalog.haiku, "astra": "gpt-6.3-astra", "sol": "gpt-6.2-sol", "terra": "gpt-6.1-terra",
                       "luna": "gpt-6-luna", "neon": "gemini-4-neon", "carbon": "gemini-4-carbon",
                       "helium": "gemini-helium", "hydrogen": "gemini-4-hydrogen"]
        if let first = q.split(whereSeparator: { !$0.isLetter }).first.map(String.init) {
            // A GPT family by name is the newest of it the accounts here offer.
            if let id = CodexModels.family(first) { return all.first { $0.id == id } }
            if let id = aliases[first] { return all.first { $0.id == id } }
        }
        // An id the catalog doesn't list yet, from a known family, goes to its CLI as it is.
        if ["claude-", "gpt-", "gemini-"].contains(where: { q.hasPrefix($0) }), !q.contains(" ") {
            return ModelOption(id: q, name: q, provider: ModelCatalog.provider(of: q))
        }
        return nil
    }

    // MARK: the kind of task

    /// (Not "architecture": a brief that only named a file under docs/architecture ran on Fable, 25 Dec 2026.)
    static let deepPhrases = ["root cause", "race condition", "deadlock", "security review", "security audit", "threat model",
                              "prove", "proof", "tricky", "subtle", "hardest", "hard bug",
                              "redesign", "system design", "migration plan", "memory leak", "performance regression",
                              "concurrency bug", "deep dive", "think hard", "think deeply", "ultrathink"]
    static let readOnlyPhrases = ["do not change", "don't change", "do not edit", "don't edit", "do not modify", "don't modify",
                                  "do not write", "don't write", "read-only", "read only", "without changing", "no changes",
                                  "change nothing", "nothing to change", "only read", "just read", "don't touch", "do not touch"]
    static let writeWords: Set<String> = ["add", "fix", "make", "port", "wire", "draw", "push", "post", "send", "build", "write",
                                          "create", "change", "edit", "patch", "install", "commit", "deploy", "design", "ship", "merge"]
    static let writeStems = ["implement", "refactor", "updat", "renam", "remov", "delet", "migrat", "rewrit", "convert",
                             "integrat", "generat", "configur", "publish"]
    static let strongWrite = ["implement", "refactor", "fix", "migrat", "port", "rewrit"]
    static let lightWords: Set<String> = ["check", "look", "find", "list", "search", "read", "compare", "fetch", "probe", "inspect",
                                          "verify", "count", "explain", "review", "tell", "describe", "measure", "report", "see",
                                          "what", "which", "how", "why", "where", "who", "answer", "gather", "collect", "scan",
                                          "audit", "test", "try", "ask", "learn", "study", "analyze", "analyse", "diagnose", "figure"]
    static let lightStems = ["summar", "research", "investigat", "examin", "explor", "understand", "identif", "determin",
                             "estimat", "benchmark"]

    static func tier(_ text: String) -> (Tier, String) {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let words = lower.split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init)
        let joined = " " + words.joined(separator: " ") + " "
        if let d = deepPhrases.first(where: { joined.contains(" " + $0 + " ") }) {
            return (.deep, "hard reasoning (\(d))")
        }
        if readOnlyPhrases.contains(where: { lower.contains($0) }) {
            return (.light, "reading and checking, told to change nothing")
        }
        func matches(_ w: String, _ exact: Set<String>, _ stems: [String]) -> Bool {
            exact.contains(w) || exact.contains { w == $0 + "s" || w == $0 + "es" || w == $0 + "ed" || w == $0 + "ing" }
                || stems.contains { w.hasPrefix($0) }
        }
        let firstWrite = words.firstIndex { matches($0, writeWords, writeStems) }
        let firstLight = words.firstIndex { matches($0, lightWords, lightStems) }
        switch (firstWrite, firstLight) {
        case (nil, nil):
            return (.standard, "no clear kind of task, so the all-round model")
        case (nil, .some):
            return (.light, "reading and checking, nothing to change")
        case (.some, nil):
            return (.standard, "it writes or changes code or files")
        case let (w?, l?):
            let strong = words.contains { w in strongWrite.contains { w.hasPrefix($0) } && !w.hasPrefix("report") }
            if strong || w < l { return (.standard, "it writes or changes code or files") }
            return (.light, "mostly reading and checking")
        }
    }
}

// MARK: - Requests and status files

/// A request from the MCP server, one file in session-inbox.
struct SessionRequest: Codable {
    var op: String                  // start, send, main, to, look, find, family, stop, rename, show, move, archive, browser
    var id: UUID                    // the sub-session (main, to, look: the chat that asks; `title` says which one it means)
    var req: String = UUID().uuidString
    var parent: UUID? = nil
    var title: String? = nil
    var prompt: String? = nil
    var images: [String]? = nil     // pictures that go with the prompt, by their paths in the app's own Attachments (the phone link puts them there)
    var provider: Provider? = nil
    var model: String? = nil
    var effort: String? = nil
    var tier: String? = nil
    var reason: String? = nil
    var named: Bool? = nil          // start_session: the chat named the model (true) or left it to the app (false), and waits to hear what started
    var fork: Bool? = nil
    var at: String? = nil           // with fork: only up to this reply, by its id here or in the CLI's own record
    var side: Bool? = nil           // a question on the side of `parent`, as from the phone: its side chat, not a sub-session
    var symbol: String? = nil       // projectStyle: a library icon ("" removes it)
    var color: String? = nil        // projectStyle: a ProjectColor ("" removes it)
    var cwd: String? = nil
    var root: Bool? = nil           // open_session: a session of its own in the project, not under the asking chat
    var open: Bool? = nil           // switch the app to it
    var workspaceName: String? = nil // create_workspace: the new workspace's name in the sidebar
    var instructions: String? = nil  // create_workspace: added to every new session there
    // What a program outside the app may ask for a chat it starts. Each only takes something away from what the chat would
    // have had. Words, not enums: one the app doesn't know would make the whole request unreadable.
    var goal: Bool? = nil           // false: it takes no turn by itself
    var permission: String? = nil   // plan, ask, edits: PermissionModes.hold
    var blockedTools: [String]? = nil // Claude Code only
    var quiet: Bool? = nil          // AgentSession.quiet
    var phonePersistent: Bool? = nil
    var phoneAgents: Bool? = nil
    var machine: Machine? = nil     // connect_machine: one it has just reached (Machines.swift)
    var terminalBinding: UUID? = nil
    var terminalUntil: Date? = nil
    var call: String? = nil         // browser: the call it came with, which says whose it is (Helper, ScreenLanes.swift)
}

/// What the MCP server reads back about a sub-session.
struct SubStatus: Codable {
    var id: UUID
    var parent: UUID?
    var title: String
    var provider: Provider
    var model: String               // as the picker names it
    var modelId: String
    var effort: String
    var reason: String?
    var state: String               // starting, queued, running, waiting, done, failed
    var busy: Bool
    var status: String              // one line: what it is doing, or how it ended
    var reply: String               // its last reply; its report once done
    var done: String?               // the last request whose turn has ended
    var account: String?
    var updated: Date
}

@MainActor
final class SubSessionBridge {
    static var inbox: URL { Paths.support.appendingPathComponent("session-inbox", isDirectory: true) }
    static var statusDir: URL { Paths.support.appendingPathComponent("sub-sessions", isDirectory: true) }
    static func statusURL(_ id: UUID) -> URL { statusDir.appendingPathComponent(id.uuidString + ".json") }
    /// show_session's answers: where the session it opened sits, one file per request.
    static var replyDir: URL { Paths.support.appendingPathComponent("session-replies", isDirectory: true) }
    /// Its date says when you last wrote in a chat whose agent waits for a sub-session: that wait ends then (CoworkerMCP.answerWaits).
    static func wroteURL(_ id: UUID) -> URL { replyDir.appendingPathComponent(id.uuidString + ".wrote") }
    static func wrote(_ s: AgentSession) {
        guard s.latest(200).contains(where: { $0.kind == .tool && $0.status == "running" && ToolStyle.serverTool($0.toolName)?.tool == "wait_for_session" && !Activity.leftBehind($0, s) }) else { return }
        let url = wroteURL(s.id)
        files.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data().write(to: url, options: .atomic)
        }
    }
    /// How deep agents may start sessions: a chat, its sub-session, and that one's sub-session.
    static let maxDepth = 2
    /// Sub-sessions of one chat working at once.
    static let maxRunning = 6

    /// `joins`: it went into a turn that was running, or waits for what goes first. `rest`: since when nothing ran after that.
    struct Pending { var req: String; var sawBusy = false; var items: Int; var at = Date(); var joins = false; var rest: Date? = nil }

    private var watch: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var pending: [UUID: Pending] = [:]
    private var done: [UUID: String] = [:]
    private var reasons: [UUID: String] = [:]
    /// What each status file was written from: the chat's counts of changes, compared as numbers. It was a text built
    /// for every sub-session (271 of them) twice a second for as long as the app was open.
    private struct Mark: Equatable { var rows: Int; var head: Int; var done: String?; var paused: Bool; var wakes: Bool; var cloud: Bool }
    private func mark(_ s: AgentSession) -> Mark { Mark(rows: s.revision, head: s.headRevision, done: done[s.id], paused: s.netComesBack, wakes: wakesSoon(s), cloud: CloudHandoff.shared.inCloud(s)) }
    private var written: [UUID: Mark] = [:]
    /// Status files are written here, one after the other, so that "done" is the last of them. On the main thread a full disk held the
    /// window for seconds, twice a second for each sub-session at work (26 Dec 2026).
    nonisolated private static let files = DispatchQueue(label: "co.humanlike.coworker-code.sub-sessions", qos: .utility)
    /// Waits for those on their way.
    nonisolated static func settle() { files.sync {} }
    var began = Date()

    func start() {
        Self.settle()
        // Sessions agents opened in projects, from the saved sessions (their status files go on being written).
        opened = Set(AppModel.shared.sessions.sessions.filter { $0.openedBy != nil }.map(\.id))
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.inbox, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Self.statusDir, withIntermediateDirectories: true)
        // What earlier runs of the app knew; status files of deleted sessions go.
        let ids = Set(AppModel.shared.sessions.sessions.map(\.id))
        var stale = Set<UUID>()
        for n in (try? fm.contentsOfDirectory(atPath: Self.statusDir.path)) ?? [] where n.hasSuffix(".json") {
            let u = Self.statusDir.appendingPathComponent(n)
            guard let d = try? Data(contentsOf: u), let st = try? JSONDecoder.iso.decode(SubStatus.self, from: d) else { continue }
            if !ids.contains(st.id) { try? fm.removeItem(at: u); continue }
            done[st.id] = st.done
            reasons[st.id] = st.reason
            if st.busy { stale.insert(st.id) }
        }
        // Answers nobody waited for any more.
        for n in (try? fm.contentsOfDirectory(atPath: Self.replyDir.path)) ?? [] {
            let p = Self.replyDir.appendingPathComponent(n).path
            if let at = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, Date().timeIntervalSince(at) > 3600 { try? fm.removeItem(atPath: p) }
        }
        process()
        let fd = open(Self.inbox.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.process() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            watch = src
        }
        // One that was at work when the app went away still says so: written again at the first look. It stayed "running"
        // for good, was waited for and counted toward the most a chat may have at once.
        for s in agentSessions where !stale.contains(s.id) { written[s.id] = mark(s) }
        wake()
    }

    /// The sub-sessions agents started and the sessions they opened: the ones with a status file.
    private var agentSessions: [AgentSession] { AppModel.shared.sessions.sessions.filter { $0.startedByAgent || opened.contains($0.id) } }

    /// Looks twice a second while something started here is under way, then not at all.
    func wake() {
        guard timer == nil, watch != nil || timer != nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func process() {
        wake()
        let dir = Self.inbox
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        for n in names {
            let u = dir.appendingPathComponent(n)
            defer { try? FileManager.default.removeItem(at: u) }
            guard let data = try? Data(contentsOf: u), let r = try? JSONDecoder.iso.decode(SessionRequest.self, from: data) else { continue }
            apply(r)
        }
    }

    func apply(_ r: SessionRequest) {
        let sessions = AppModel.shared.sessions
        switch r.op {
        case "start":
            startSub(r)
        case "phoneAccount":
            guard let p = r.provider else { return }
            Task {
                let added = await AppModel.shared.accounts.importPhone(p, id: r.id, name: r.title ?? "")
                answer(r, added ? ["ok": "1"] : ["why": "The Mac could not verify this sign-in. Try again."])
            }
        case "phonePick":
            guard let s = sessions.session(r.id), !s.quiet, s.archivedAt == nil else {
                return answer(r, ["why": "That chat is no longer available."])
            }
            if let why = Self.phonePick(s, r) { return answer(r, ["why": why]) }
            sessions.save()
            answer(r, ["ok": "1"])
        case "send":
            let text = (r.prompt ?? "").trimmed, images = Self.pictures(r)
            guard let s = sessions.session(r.id), !text.isEmpty || !images.isEmpty else { return }
            deliver(s, text, r.req, images: images)
        case "main":
            toMain(r)
        case "to":
            toChat(r)
        case "look":
            look(r)
        case "find":
            search(r)
        case "family":
            family(r)
        case "machine":
            // It comes from a file, so it is looked at again: these words go to ssh.
            guard let m = r.machine else { return answer(r, ["req": r.req, "why": "there was no machine in it."]) }
            do { try SSHLine.check(m) } catch { return answer(r, ["req": r.req, "why": error.localizedDescription]) }
            answer(r, ["req": r.req, "name": MachineStore.shared.add(m).name])
        case "stop":
            guard let s = sessions.session(r.id) else { return }
            if s.queued != nil { s.queued = nil; s.banner = nil }
            // One that waits for the network, or to go on after a restart, would start again later.
            if s.netPaused { s.netPaused = false; _ = SleepGuard.shared.takePaused(s.id) }
            if !s.state.busy { s.wasInterrupted = false }
            // Its turn ends, not what it was sent: agents stop a turn mostly to be heard, so that goes out next. What you hold there
            // yourself stays on hold.
            let yours = s.upNextPaused && !s.upNextFailed
            sessions.stop(s)
            if !yours { s.upNextFailed = true }
            sessions.save()
        case "archive":
            // Only by the program that started it and as long as it is that program's (quiet), and never while something in
            // it is under way or still to come.
            guard let s = sessions.session(r.id), let p = r.parent, s.openedBy == p, s.quiet, s.archivedAt == nil, pending[s.id] == nil, !goesOnLater(s),
                  SessionStore.idle(s), !CloudHandoff.shared.inCloud(s), s.upNext.isEmpty, !s.hasOpenQuestion, s.goal?.runs != true else { return }
            sessions.setArchived(s, true)
        case "rename":
            // rename_session: the user's own name for it, which short names never replace.
            guard let s = sessions.session(r.id), let t = r.title?.trimmed, !t.isEmpty else { return }
            s.title = t
            s.titleBy = "user"
            sessions.save()
        case "show":
            show(r)
        case "cloud", "uncloud":
            sendToCloud(r)
        case "keys":
            cloudKeys(r)
        case "move":
            move(r)
        case "putaway", "bringback":
            putAway(r)
        case "terminal":
            guard UUID(uuidString: r.req) != nil else { return }
            Task {
                let cancelled = Self.replyDir.appendingPathComponent(r.req + ".json.cancel")
                let result = await TerminalTools.run(r, cancelled: cancelled)
                if FileManager.default.fileExists(atPath: cancelled.path) {
                    try? FileManager.default.removeItem(at: cancelled)
                    return
                }
                var reply = ["req": r.req, "text": result.text]
                if result.failed { reply["failed"] = "1" }
                answer(r, reply)
            }
        case "browser":
            // browser_open and the others (BrowserHands.swift): `title` is the tool, `prompt` what it was given.
            Task {
                let who = await Helper.who(r.id, call: r.call)
                let said = await AppModel.shared.browsers.run(r.title ?? "", r.prompt.flatMap { JSONText.decode($0) } ?? [:], chat: who, call: r.call)
                var reply = ["req": r.req, "text": said.text]
                if said.failed { reply["failed"] = "1" }
                if let p = said.picture {
                    try? FileManager.default.createDirectory(at: Self.replyDir, withIntermediateDirectories: true)
                    let f = Self.replyDir.appendingPathComponent(r.req + ".jpg")
                    if (try? p.write(to: f, options: .atomic)) != nil { reply["picture"] = f.path }
                }
                answer(r, reply)
            }
        case "icons":
            // set_project_icon wrote a project's icon: draw it.
            ProjectIcons.shared.reloadCustom()
        case "projectStyle":
            // set_project_icon with a library icon or a color.
            if let w = AppModel.shared.workspaces.workspaces.first(where: { $0.id == r.id }) {
                if let sym = r.symbol { ProjectStyle.setSymbol(w, sym.isEmpty ? nil : sym) }
                if let c = r.color, let fresh = AppModel.shared.workspaces.workspaces.first(where: { $0.id == r.id }) {
                    ProjectStyle.setColor(fresh, ProjectColor(rawValue: c))
                }
            }
        default:
            break
        }
    }

    /// The sidebar opened down to a chat: its project and the chats over it, which it gives back from the nearest up.
    @discardableResult
    static func unfold(_ s: AgentSession) -> [AgentSession] {
        let model = AppModel.shared
        var chain: [AgentSession] = [], cur = s.parentId.flatMap { model.sessions.session($0) }
        while let c = cur, !chain.contains(where: { $0 === c }) { chain.append(c); cur = c.parentId.flatMap { model.sessions.session($0) } }
        for c in chain {
            model.foldedSessions.remove(c.id)
            if model.hideSubSessions { model.unfoldedSessions.insert(c.id) }
        }
        if let w = model.workspaces.sidebarProject(of: s), w.collapsed { model.workspaces.update(w.id) { $0.collapsed = false } }
        return chain
    }

    /// show_session: the window brought forward on a session that already exists (one the user can't find, a
    /// sub-session far down a long list), its parents unfolded so it shows in the sidebar. Found by its id, the
    /// start of its id, or words of its title (the most recently active match). The answer says where it is.
    private func show(_ r: SessionRequest) {
        let model = AppModel.shared
        let sessions = model.sessions
        var reply: [String: String] = ["req": r.req]
        if let s = find(r) {
            let chain = Self.unfold(s)
            model.pickChat(s.id)
            if !model.showSidebar { model.showSidebar = true }
            NSApp.activate(ignoringOtherApps: true)
            reply["id"] = s.id.uuidString
            reply["title"] = s.title
            reply["state"] = s.state.busy ? "working" : "idle"
            reply["under"] = chain.reversed().map(\.title).joined(separator: " › ")
            reply["project"] = model.workspaces.sidebarProject(of: s)?.name ?? Paths.tilde(s.cwd)
        }
        answer(r, reply)
    }

    private func answer(_ r: SessionRequest, _ reply: [String: String]) {
        try? FileManager.default.createDirectory(at: Self.replyDir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: reply) {
            try? d.write(to: Self.replyDir.appendingPathComponent(r.req + ".json"), options: .atomic)
        }
    }

    /// The chats these words can mean: by id (the app's, or the CLI's own, which is the one an agent finds on disk), whole or by its
    /// start, else by title.
    static func named(_ said: String, in all: [AgentSession]) -> [AgentSession] {
        let q = said.trimmed.lowercased()
        guard !q.isEmpty else { return [] }
        if q.count >= 6 {
            let ids = all.filter { $0.id.uuidString.lowercased().hasPrefix(q) || $0.engineId?.lowercased().hasPrefix(q) == true }
            if !ids.isEmpty { return ids }
        }
        let titles = all.map { ($0, $0.title.lowercased()) }, words = q.split(separator: " ")
        let ways: [(String) -> Bool] = [{ $0 == q }, { $0.contains(q) }, { t in words.allSatisfy { t.contains($0) } }]
        for fits in ways {
            let hits = titles.filter { fits($0.1) }.map { $0.0 }
            if !hits.isEmpty { return hits }
        }
        return []
    }

    /// The chat a request means: by its id, the start of its id, or words of its title (the most recently active match).
    private func find(_ r: SessionRequest) -> AgentSession? {
        let sessions = AppModel.shared.sessions
        if let s = sessions.session(r.id) { return s }
        let all = sessions.sessions.filter { !$0.isDraft }
        let hits = Self.named(r.id.uuidString, in: all) + Self.named(r.title ?? "", in: all)
        return hits.max { $0.updated < $1.updated }
    }

    // MARK: messages

    /// What the agent above, or a program, sends a chat of its own. One at work reads it at its next step, as what you type there; what
    /// can't go in now waits over its text box. Either way it is saved with the chat. It used to wait in memory for the turn to end: a
    /// quit lost it, and agents stopped each other's turns to be heard (26 Dec 2026).
    /// How it goes in: it "joins" the turn that runs, goes out "now" or "later".
    @discardableResult
    private func deliver(_ s: AgentSession, _ text: String, _ req: String, images: [String] = []) -> String {
        let store = AppModel.shared.sessions, busy = s.state.busy
        let cloud = CloudHandoff.shared.inCloud(s), held = s.queued != nil || s.limitMoving || cloud
        let joins = takesNow(s)
        let free = !busy && !held && !s.resuming && !s.netComesBack
        pending[s.id] = Pending(req: req, items: s.items.count, joins: !free)
        if joins || free && (s.upNext.isEmpty || s.upNextPaused && !s.upNextFailed) {
            Task {
                await store.send(s, text, images: images, program: true)
                writeStatus(s, force: true)
            }
            store.save()        // written once it is on its way, also when its CLI takes long to start
        } else {
            // What a failed turn or an agent's stop held back goes along; what you hold there yourself doesn't.
            if free || s.upNext.isEmpty && !cloud { s.upNextPaused = false }
            store.enqueue(s, text, images: images, program: true)
            if free { store.sendNextQueued(s) }
        }
        writeStatus(s, force: true)
        wake()
        return joins ? "joins" : free ? "now" : "later"
    }

    /// The pictures of a request, and only those that lie where the app keeps its own: a request comes from a file, and no other file of this
    /// Mac goes to an agent because one names it.
    private static func pictures(_ r: SessionRequest) -> [String] {
        Array((r.images ?? []).filter { p in
            !p.contains("/../") && p.hasPrefix(Attachments.folder.path + "/") && Attachments.isImage(URL(fileURLWithPath: p)) && FileManager.default.isReadableFile(atPath: p)
        }.prefix(10))
    }

    /// The turn that runs there can take a message at its next step.
    private func takesNow(_ s: AgentSession) -> Bool {
        // Not on the VPS: a run there takes nothing in the middle, and a second one would start beside it on the same conversation.
        s.state.busy && s.queued == nil && !s.limitMoving && !CloudHandoff.shared.inCloud(s) && s.provider != .antigravity
            && AppModel.shared.accounts.account(s.accountId)?.isVPS != true
    }

    /// Its agent is in the middle of a piece of text. (Cards and notes can stand below that by now.)
    private static func writes(_ s: AgentSession) -> Bool { s.lastRow { $0.parent == nil && $0.kind == .assistant }?.live == true }

    /// Between a chat and those beside it (its side chats, sub-chats and forks): one at work reads it at its next step, as what you type
    /// there with Return, and nothing is interrupted. It used to wait over the text box until the turn ended, which for a chat that
    /// works for hours was too late to matter (Minas, 27 Dec 2026). What can't go in now waits there as before.
    private func handIn(_ text: String, on p: AgentSession) -> String {
        guard takesNow(p) else { return queue(text, on: p) }
        let store = AppModel.shared.sessions
        // Codex drops the rest of what it is writing when a message comes in (0.165; Claude Code writes on to the end). So it waits over
        // the text box, where it is saved, until that piece is written, and joins the same turn then; a turn that ends takes it from there.
        if p.provider == .codex, Self.writes(p) {
            store.enqueue(p, text, program: true)
            guard let id = p.upNext.last?.id else { return "waits" }
            Task { @MainActor in
                while p.state.busy, Self.writes(p), p.upNext.contains(where: { $0.id == id }) { try? await Task.sleep(for: .seconds(0.2)) }
                guard takesNow(p), let i = p.upNext.firstIndex(where: { $0.id == id }) else { return }
                let m = p.upNext.remove(at: i)
                store.save()
                await store.send(p, m.text, images: m.images, program: true)
            }
            return "soon"
        }
        Task { await store.send(p, text, program: true) }
        store.save()
        return "joins"
    }

    /// Over the text box of a chat that isn't the sender's own, behind what waits there, as one typed there with ⌘Return: a turn that
    /// runs goes on to its end first, and until then you can read, change or remove it. What became of it: sent, waits or paused.
    private func queue(_ text: String, on p: AgentSession) -> String {
        let store = AppModel.shared.sessions
        if p.upNext.isEmpty, !CloudHandoff.shared.inCloud(p) { p.upNextPaused = false }
        store.enqueue(p, text, program: true)
        // Free means that nothing runs and nothing it was sent before is still to go out: a message held for an account, the
        // network or a restart keeps its place in front.
        let free = !p.state.busy && p.queued == nil && !p.limitMoving && !p.resuming && !p.netPaused && !CloudHandoff.shared.inCloud(p)
        defer { if free { store.sendNextQueued(p) } }
        return p.upNextPaused ? "paused" : free ? "sent" : "waits"
    }

    /// send_message to "main", from a side chat, a fork or a sub-chat to the chat it came from. (Minas, 25 Dec 2026: "send to main
    /// session" said in a side chat had no way to get there. A sub-chat had none until 26 Dec.)
    private func toMain(_ r: SessionRequest) {
        let store = AppModel.shared.sessions
        var reply = ["req": r.req]
        if let s = store.session(r.id), s.parentId != nil, s.kind != .fan, let text = r.prompt?.trimmed, !text.isEmpty {
            if let p = store.session(s.parentId) {
                (reply["id"], reply["title"]) = (p.id.uuidString, p.title)
                let n = chain(s)
                if n >= 2 { reply["why"] = Self.enough } else {
                    hops[p.id] = n + 1
                    reply["now"] = handIn(Self.fromBelow(s, text), on: p)
                }
            } else { reply["why"] = "The chat this one was asked on is deleted, so there is nowhere to send it. Give the user the message to copy." }
        } else { reply["why"] = "This chat wasn't asked on another one, so it has no main chat." }
        answer(r, reply)
    }

    /// Both write by themselves too, so neither may be taken for the user's own words.
    private static func fromBelow(_ s: AgentSession, _ text: String) -> String {
        (s.kind == .fork ? fromSide : fromSub) + "\(s.asked.clipped(60))” (its agent wrote this, not the user):\n\n" + text
    }
    static let fromSide = "From the side chat “", fromSub = "From the sub-chat “"
    private static let enough = "This turn began with an answer from another chat, so nothing more goes out from here by itself. Tell the user what you would send."

    static let fromChat = "From another chat, “"
    /// How many messages between chats led to this one, for each chat that got one: two that answer each other would never end.
    private var hops: [UUID: Int] = [:]
    private func chain(_ s: AgentSession) -> Int {
        [Self.fromChat, Self.fromSide, Self.fromSub].contains { s.turnPrompt?.hasPrefix($0) == true } ? hops[s.id] ?? 1 : 0
    }

    /// send_message to any other chat, by its id or title ("send this to that session", said in one of two chats that had no way to
    /// each other, 26 Dec 2026). It says where it comes from: that agent must not take it for your words.
    private func toChat(_ r: SessionRequest) {
        guard let s = AppModel.shared.sessions.session(r.id), let text = r.prompt?.trimmed, !text.isEmpty else { return answer(r, ["req": r.req, "why": "There was no message in it."]) }
        guard let p = other(r, than: s) else { return }
        var reply = ["req": r.req, "id": p.id.uuidString, "title": p.title]
        let n = chain(s)
        if owns(s, p) {
            reply["own"] = deliver(p, text, r.req)
        } else if p.id == s.parentId, n < 2 {
            hops[p.id] = n + 1
            reply["now"] = handIn(Self.fromBelow(s, text), on: p)
        } else if PermissionModes.kind(s.config, s.provider).rawValue < PermissionModes.kind(p.config, p.provider).rawValue {
            // An agent that has to ask can't get around that through one that doesn't.
            reply["why"] = "This chat has to ask before it acts and “\(p.title)” is freer, so nothing can go from here to there. Give the user the message to copy."
        } else if n >= 2 {
            reply["why"] = Self.enough
        } else {
            hops[p.id] = n + 1
            let words = Self.fromChat + "\(s.asked.clipped(60))” (its agent wrote this, not the user; its id is \(s.id.uuidString)):\n\n\(text)"
            // Its own side chat, or one beside it under the same chat; a stranger's turn runs to its end first.
            let kin = p.parentId == s.id || s.parentId != nil && p.parentId == s.parentId
            reply["now"] = kin ? handIn(words, on: p) : queue(words, on: p)
        }
        answer(r, reply)
    }

    /// get_session on a chat that isn't the asker's own: what it is and what it said last.
    private func look(_ r: SessionRequest) {
        guard let s = AppModel.shared.sessions.session(r.id), let p = other(r, than: s) else { return }
        let st = status(p)
        answer(r, ["req": r.req, "id": p.id.uuidString, "title": p.title, "project": place(p), "model": st.model, "state": st.state,
                   "status": st.status, "reply": st.reply, "at": Dates.clock(p.updated), "tag": ChatTags.tag(p.asked, p.id), "said": ChatTags.said(p) ?? ""])
    }

    /// list_sessions: the chats beside this one. It named only what its agent had started, so a chat knew nothing of its side chats and
    /// your own sub-chats, and a side chat nothing of the chat it was asked on ("paste this into the main chat": 27 Dec 2026).
    private func family(_ r: SessionRequest) {
        guard let s = AppModel.shared.sessions.session(r.id) else { return answer(r, ["req": r.req, "why": "This chat isn't in the app any more."]) }
        answer(r, ["req": r.req, "list": Beside.list(s) { status($0) }])
    }

    /// list_sessions with words: the chats that have them in the title, and the ones where they were said, each as a tag the agent can
    /// give the user ("what's their session?" had no answer to click, 27 Dec 2026).
    private func search(_ r: SessionRequest) {
        guard let me = AppModel.shared.sessions.session(r.id) else { return }
        // Strangers' words start its runs: the user's other chats are none of its business.
        guard me.config.outside == nil else { return answer(r, ["req": r.req, "why": "This chat works on other people's messages, so it can't look through the user's chats."]) }
        let q = (r.title ?? "").trimmed, all = AppModel.shared.sessions.sessions.filter { !$0.isDraft && $0.id != me.id }
        Task {
            let hits = await ChatSearch.shared.once(q, in: all), fits = Described.words(q).count > 1 ? await ChatSearch.shared.described(q, in: all) : []
            answer(r, ["req": r.req, "list": Self.found(q, titled: Self.titled(q, in: all), said: hits, fits: fits, in: all)])
        }
    }

    static func titled(_ q: String, in all: [AgentSession]) -> [AgentSession] {
        let words = ChatText.fold(q).split(separator: " ")
        return words.isEmpty ? [] : all.filter { s in let t = ChatText.fold(s.title); return words.allSatisfy { t.contains($0) } }
    }

    static func found(_ q: String, titled: [AgentSession], said: [ChatSearch.Hit], fits: [Described.Fit] = [], in all: [AgentSession], most: Int = 12) -> String {
        let names = Set(titled.map(\.id)), byId = Dictionary(all.map { ($0.id, $0) }) { a, _ in a }
        let inText = said.filter { !names.contains($0.sessionId) }.compactMap { h in byId[h.sessionId].map { ($0, h) } }.sorted { $0.0.updated > $1.0.updated }
        let hits = Dictionary(said.map { ($0.sessionId, $0) }) { a, _ in a }
        // As it was said or called, then what fits the words as a description, the best first.
        let exact = titled.sorted { $0.updated > $1.updated }.map { ($0, hits[$0.id]?.snippet) } + inText.map { ($0.0, Optional($0.1.snippet)) }
        let there = Set(exact.map(\.0.id)), near = fits.filter { !there.contains($0.sessionId) }.prefix(8).compactMap { f in byId[f.sessionId].map { ($0, f.snippet.isEmpty ? nil : f.snippet) } }
        let room = near.isEmpty ? most : max(4, most - near.count), rows = exact.prefix(room) + near
        guard !rows.isEmpty else { return "" }
        let lines = rows.map { s, l -> String in
            "- \(ChatTags.tag(s.asked, s.id)) in \(ChatTags.place(s)), last active \(Dates.ago(s.updated))" + (l.map { ": “\($0)”" } ?? "")
        }
        return lines.joined(separator: "\n") + (exact.count > room ? "\n\(exact.count - room) more. Use more exact words." : "")
    }

    /// The one other chat a request means. With none or several it answers so: the latest of several could be the wrong one.
    private func other(_ r: SessionRequest, than s: AgentSession) -> AgentSession? {
        let said = (r.title ?? "").trimmed, all = AppModel.shared.sessions.sessions.filter { !$0.isDraft && $0.id != s.id }
        if said.lowercased() == "main", let p = AppModel.shared.sessions.session(s.parentId) { return p }
        var hits = Self.named(said, in: all.filter { $0.archivedAt == nil && !$0.side })
        if hits.isEmpty { hits = Self.named(said, in: all) }
        if hits.count == 1 { return hits[0] }
        let list = hits.sorted { $0.updated > $1.updated }.prefix(5).map { "“\($0.title)” in \(place($0)), id \($0.id.uuidString)" }
        let why = hits.isEmpty ? "No other chat matches “\(said.clipped(80))”. Find it with list_sessions and `words`, which also takes a description, and give its id."
            : "\(hits.count) chats fit “\(said.clipped(80))”: \(list.joined(separator: "; ")). Say which one by its id; if you can't tell, ask the user."
        answer(r, ["req": r.req, "why": why])
        return nil
    }

    private func place(_ s: AgentSession) -> String { AppModel.shared.workspaces.sidebarProject(of: s)?.name ?? Paths.tilde(s.cwd) }
    /// `p` is one that `s` started, with a status file that wait_for_session reads.
    private func owns(_ s: AgentSession, _ p: AgentSession) -> Bool { (p.startedByAgent || opened.contains(p.id)) && (p.parentId ?? p.openedBy) == s.id }

    /// move_session: the chat is listed in another project from now on (MoveChat.swift).
    func move(_ r: SessionRequest) {
        let model = AppModel.shared
        var reply = ["req": r.req]
        if let s = find(r) {
            reply["title"] = s.title
            reply["from"] = model.project(of: s)?.name ?? Paths.tilde(s.cwd)
            reply["folder"] = Paths.tilde(s.cwd)
            if let w = model.workspaces.workspaces.first(where: { $0.path == r.cwd }) {
                if let why = model.cantMove(s, to: w) { reply["why"] = why } else { model.move(s, to: w) }
            } else { reply["why"] = "There is no such project in the sidebar." }
        }
        answer(r, reply)
    }

    /// cloud_session: this chat, or another the user names, goes to the cloud or comes back (CloudNext.swift).
    private func sendToCloud(_ r: SessionRequest) {
        guard let s = AppModel.shared.sessions.session(r.id) else { return answer(r, ["req": r.req, "why": "This chat isn't in the app any more."]) }
        let said = (r.title ?? "").trimmed
        guard s.config.outside == nil else { return answer(r, ["req": r.req, "why": "This chat works on other people's messages, so it stays where it is."]) }
        var c = s
        if !said.isEmpty, !(said.count >= 6 && s.id.uuidString.lowercased().hasPrefix(said.lowercased())) { guard let p = other(r, than: s) else { return }; c = p }
        answer(r, ["req": r.req, "title": c.title, "now": CloudHandoff.shared.sent(c, back: r.op == "uncloud")])
    }

    /// cloud_keys: whether this chat may change a project's keys for the cloud, or the page for them (CloudKeysChat.swift).
    private func cloudKeys(_ r: SessionRequest) { answer(r, ["req": r.req].merging(mayKeys(r)) { $1 }) }
    func mayKeys(_ r: SessionRequest) -> [String: String] {
        guard let s = AppModel.shared.sessions.session(r.id) else { return ["why": "This chat isn't in the app any more."] }
        guard s.config.outside == nil else { return ["why": "This chat works on other people's messages, so it can't change which keys go to the cloud."] }
        let w = r.cwd == nil ? AppModel.shared.project(of: s) : AppModel.shared.workspaces.workspaces.first { $0.path == r.cwd }
        guard let w, !w.isAssistant else { return ["why": r.cwd == nil ? "This chat is in no project: say which one with `project`." : "There is no such project in the sidebar."] }
        if r.open == true { CloudKeysDesk.open(w) }
        return ["title": w.name, "path": w.path]
    }

    /// archive_session: this chat, or another the user names, goes to the archive once nothing in it is under way (PutAway.swift).
    private func putAway(_ r: SessionRequest) {
        guard let s = AppModel.shared.sessions.session(r.id) else { return answer(r, ["req": r.req, "why": "This chat isn't in the app any more."]) }
        let said = (r.title ?? "").trimmed, own = said.isEmpty || said.count >= 6 && s.id.uuidString.lowercased().hasPrefix(said.lowercased())
        var c = s
        if !own {
            // Strangers' words start its runs: the user's other chats are none of its business.
            guard s.config.outside == nil else { return answer(r, ["req": r.req, "why": "This chat works on other people's messages, so it can't archive the user's other chats."]) }
            guard let p = other(r, than: s) else { return }
            c = p
        }
        var reply = ["req": r.req, "title": c.title]
        if r.op == "bringback" { reply["now"] = PutAway.undo(c) } else if let why = PutAway.cant(c) { reply["why"] = why } else { reply["now"] = PutAway.ask(c, own: own) }
        answer(r, reply)
    }

    /// Sessions an agent opened in a project (open_session): not sub-sessions, but their status is written too so
    /// wait_for_session and get_session work on them.
    private var opened: Set<UUID> = []

    /// Apply only the fields the phone changed. A provider change can retire an engine, so wait for idle.
    static func phonePick(_ s: AgentSession, _ r: SessionRequest) -> String? {
        var next: ModelOption?
        if let m = r.model, m != s.config.model {
            guard let option = (ModelCatalog.main + ModelCatalog.codexGuess).first(where: { $0.id == m }) else {
                return "That model is unavailable on this Mac."
            }
            if option.provider != s.provider && !SessionStore.free(s) { return "Wait for this turn to finish before switching providers." }
            next = option
        }
        let p = next?.provider ?? s.provider
        if let e = r.effort, !ModelCatalog.efforts(p).contains(where: { $0.value == e }) { return "Choose another thinking level." }
        if let next {
            AppModel.shared.sessions.take(next, for: s)
            guard s.provider == p else { return "This chat must stay with its current provider." }
        }
        if let e = r.effort { s.config.effort = e; s.config.effortBefore = nil }
        if let a = r.phoneAgents { s.config.agents = a && ModelCatalog.hasAgents(p) ? true : nil }
        if let on = r.phonePersistent {
            if on { Goals.turnOn(s) } else { s.persistent = false }
        }
        return nil
    }

    private func openRoot(_ r: SessionRequest) {
        let model = AppModel.shared
        let sessions = model.sessions
        guard sessions.session(r.id) == nil, let cwd = r.cwd else { return }
        let provider = r.provider ?? .claude
        let title = (r.title ?? "").trimmed.isEmpty ? AgentSession.unnamed : r.title!.trimmed
        if let why = Self.cantBlock(r.blockedTools, provider) { refuse(r, provider, title, why); return }
        // create_workspace: the project gets its workspace (with the name asked for) before the session, so the
        // session starts with its instructions and shows under it.
        if r.workspaceName != nil || r.instructions != nil {
            let w = model.workspaces.workspace(for: cwd) ?? model.workspaces.add(cwd, name: r.workspaceName)
            if let ins = r.instructions, w.instructions.trimmed.isEmpty { model.workspaces.update(w.id) { $0.instructions = ins } }
        }
        let s = sessions.create(provider: provider, cwd: cwd, title: title, id: r.id)
        if let m = r.model, !m.isEmpty { s.config.model = m }
        if let e = r.effort, !e.isEmpty { s.config.take(effort: e, s.provider) }
        if let asker = r.parent.flatMap({ sessions.session($0) }) {
            s.routeNote = "Opened from “\(asker.title)”"
            // An agent that has to ask can't get around that by opening a chat that doesn't.
            if PermissionModes.kind(asker.config, asker.provider) != .bypass { PermissionModes.carry(asker.config, from: asker.provider, into: &s.config, for: provider) }
        }
        s.openedBy = r.parent
        if r.phonePersistent != nil || r.phoneAgents != nil {
            _ = Self.phonePick(s, r)
        }
        hold(s, to: r)
        // The project's instructions, as a session started there by hand gets them.
        if let w = model.workspaces.workspace(for: cwd), !w.instructions.trimmed.isEmpty {
            s.config.appendSystemPrompt = [s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        }
        opened.insert(s.id)
        sessions.save()
        Task { await model.workspaces.ensure(for: cwd) }
        if r.open != false { model.selection = .session(s.id) }
        let prompt = (r.prompt ?? "").trimmed, images = Self.pictures(r)
        guard !prompt.isEmpty || !images.isEmpty else { writeStatus(s, force: true); return }
        pending[s.id] = Pending(req: r.req, items: s.items.count)
        writeStatus(s, force: true)
        Task {
            await sessions.send(s, prompt, images: images, program: true)
            writeStatus(s, force: true)
        }
    }

    /// What the request asks for a chat it starts, once the chat has the settings it would have had without it. What a
    /// quiet chat starts is as quiet.
    private func hold(_ s: AgentSession, to r: SessionRequest) {
        if r.goal == false { s.persistent = false }
        if let word = r.permission { PermissionModes.hold(&s.config, to: word, for: s.provider) }
        if let tools = r.blockedTools, !tools.isEmpty {
            s.config.disallowedTools = ([s.config.disallowedTools.trimmed] + tools).filter { !$0.isEmpty }.joined(separator: ",")
        }
        s.quiet = r.quiet == true || AppModel.shared.sessions.session(r.parent)?.quiet == true
    }

    /// Why a chat can't be started without `tools`: only Claude Code can be told to leave some out, and by a name it can
    /// read. Started all the same, it would have what it was not to have.
    static func cantBlock(_ tools: [String]?, _ p: Provider) -> String? {
        guard let tools, !tools.isEmpty else { return nil }
        guard p == .claude else { return "Tools can only be blocked in Claude Code, not in \(p.name)." }
        return tools.first { $0.range(of: #"^[A-Za-z][A-Za-z0-9_*-]*(\([^()\n]*\))?$"#, options: .regularExpression) == nil }.map { "“\($0.clipped(60))” is not the name of a tool." }
    }

    /// A chat that isn't started has nothing but its status file, which says why.
    private func refuse(_ r: SessionRequest, _ p: Provider, _ title: String, _ why: String) {
        let st = SubStatus(id: r.id, parent: r.parent, title: title, provider: p, model: "", modelId: r.model ?? "", effort: r.effort ?? "",
                           state: "failed", busy: false, status: why, reply: "", done: r.req, updated: Date())
        Self.write(st)
        if r.named != nil { answer(r, ["req": r.req, "why": why]) }
    }

    private static func write(_ st: SubStatus) {
        let url = statusURL(st.id)
        files.async {
            guard let data = try? JSONEncoder.iso.encode(st) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Why nothing can run on a model the chat named, and until when.
    static func noRoom(_ p: Provider, _ model: String) -> String {
        let name = model.isEmpty ? "it" : ModelCatalog.name(model), full = Router.outlooks(provider: p).filter { $0.state == .limited }
        guard !full.isEmpty else { return "No \(p.short) account here can run \(name): none is signed in and switched on. Name another model or leave model on auto, and tell the user if this one was their choice." }
        let until = full.compactMap(\.freesAt).min().map { " until \(Dates.clock($0))" } ?? " now"
        return "No \(p.short) account has room for \(name)\(until). Wait, name another model or leave model on auto, and tell the user if this one was their choice."
    }

    /// Something about the model it runs on that came out only later: the chat that waits for it hears of it.
    func note(_ s: AgentSession, _ why: String) {
        guard s.startedByAgent || opened.contains(s.id) else { return }
        reasons[s.id] = [reasons[s.id] ?? "", why].filter { !$0.isEmpty }.joined(separator: "; ")
        writeStatus(s, force: true)
    }

    private func startSub(_ r: SessionRequest) {
        if r.root == true { openRoot(r); return }
        let model = AppModel.shared
        let sessions = model.sessions
        guard let parent = r.parent.flatMap({ sessions.session($0) }), sessions.session(r.id) == nil else { return }
        if r.side == true {
            // The same side chat as one asked here: it runs on what its chat runs on, and nothing opens on this Mac by itself.
            let text = (r.prompt ?? "").trimmed, images = Self.pictures(r)
            guard !text.isEmpty || !images.isEmpty else { return }
            let s = sessions.sideChat(parent, id: r.id)
            Task { await sessions.ask(s, text, images: images) }
            return
        }
        var provider = r.provider ?? parent.provider
        var modelId = r.model ?? ""
        var effort = r.effort ?? ""
        var reason = r.reason ?? ""
        let title = (r.title ?? "").trimmed.isEmpty ? SessionStore.titleFrom(r.prompt ?? "Sub-chat") : r.title!.trimmed
        // A model the chat named runs or it doesn't: four asked for on GPT or Gemini ran on Claude or on another model, and the chat
        // was told that it got what it asked for (25 Dec 2026).
        if r.named == true, Router.pick(provider) == nil { refuse(r, provider, title, Self.noRoom(provider, modelId)); return }
        // No account of that provider has room: the same kind of model on one that does.
        if Router.pick(provider) == nil,
           let alt = [Provider.claude, .codex].first(where: { $0 != provider && Router.pick($0) != nil }) {
            let pick = ModelChooser.forTier(ModelChooser.Tier(rawValue: r.tier ?? "") ?? .standard, provider: alt)
            reason += "; no \(provider.short) account had room, so \(alt.short)"
            provider = alt
            modelId = pick.model
            effort = pick.effort
        }
        if let why = Self.cantBlock(r.blockedTools, provider) { refuse(r, provider, title, why); return }
        if r.named != nil { answer(r, ["req": r.req, "model": modelId.isEmpty ? "\(provider.short) default" : ModelCatalog.name(modelId), "effort": effort, "reason": reason]) }
        let s: AgentSession
        if r.fork == true, provider == parent.provider, parent.engineId != nil {
            let pick = Router.pick(provider, excluding: [parent.accountId])
            if let at = r.at, let reply = parent.items.last(where: { $0.id == at || $0.meta["uuid"] == at }) {
                s = sessions.forkAt(parent, at: reply.id, kind: .sub, title: title, side: false, id: r.id)
            } else {
                s = sessions.fork(parent, accountId: pick?.account.id ?? parent.accountId, auto: true, kind: .sub, title: title, id: r.id)
            }
        } else {
            s = sessions.create(provider: provider, cwd: r.cwd ?? parent.cwd, parent: parent, kind: .sub, title: title, id: r.id)
            s.config.mcpConfig = parent.config.mcpConfig
        }
        s.startedByAgent = true
        s.config.model = modelId
        s.config.take(effort: effort, s.provider)
        s.config.strictMCP = nil
        s.config.appendSystemPrompt = [s.config.appendSystemPrompt, AgentPrompts.subSession].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        s.routeNote = "Started by “\(parent.title)” on \(ModelCatalog.name(modelId)): \(reason)"
        reasons[s.id] = reason
        hold(s, to: r)
        sessions.save()
        pending[s.id] = Pending(req: r.req, items: s.items.count)
        writeStatus(s, force: true)
        let prompt = r.prompt ?? "", images = Self.pictures(r)
        Task {
            await sessions.send(s, prompt, images: images, program: true)
            writeStatus(s, force: true)
        }
    }

    /// How many agent-started sessions sit above `s`.
    func depth(_ s: AgentSession) -> Int {
        var n = 0
        var cur: AgentSession? = s
        let sessions = AppModel.shared.sessions
        // Sessions an agent opened in a project count under the chat that opened them.
        while let c = cur, c.startedByAgent || c.openedBy != nil {
            n += 1
            cur = sessions.session(c.parentId ?? c.openedBy)
        }
        return n
    }

    func tick() {
        let sessions = AppModel.shared.sessions
        for (id, p) in pending {
            guard let s = sessions.session(id) else { pending[id] = nil; continue }
            let busy = s.state.busy || s.queued != nil || goesOnLater(s)
            if busy { pending[id]?.sawBusy = true; pending[id]?.rest = nil; continue }
            var failed = false
            // One that had failed before starts again in a moment: a look before that took the old failure for the answer.
            if case .failed = s.state { failed = Date().timeIntervalSince(p.at) > 0.5 }
            // Sent as the turn ended, it is taken up a moment later in one of its own: before that, only the old report is there.
            if p.joins, !failed {
                guard let rest = p.rest else { pending[id]?.rest = Date(); continue }
                guard Date().timeIntervalSince(rest) > Self.takesUp else { continue }
            }
            let answered = s.items.count > p.items && s.items[p.items...].contains { [.assistant, .error, .result].contains($0.kind) }
            if p.sawBusy || answered || failed || Date().timeIntervalSince(p.at) > 30 {
                done[id] = p.req
                pending[id] = nil
                writeStatus(s, force: true)
            }
        }
        let mine = agentSessions
        for s in mine { writeStatus(s) }
        // The app closed between two turns: what waits for the next one had nobody to send it.
        if primary ?? Lifecycle.isPrimary, let s = mine.first(where: { sends($0) && SessionStore.free($0, queue: true) && !sessions.comesBack($0, primary: primary) && Date().timeIntervalSince(max($0.updated, began)) > 60 }) {
            sessions.sendNextQueued(s)
        }
        // Nothing starting and nothing working: the next request, or a chat that starts working, wakes it.
        if pending.isEmpty, !mine.contains(where: { $0.state.busy || $0.queued != nil || goesOn($0) || $0.netComesBack || sends($0) || wakesSoon($0) || CloudHandoff.shared.inCloud($0) }) {
            timer?.invalidate()
            timer = nil
        }
    }
    static var takesUp = 1.5

    /// Between two turns toward its goal: what it was asked for isn't done. (One that waits for a build, or for you, is:
    /// the chat that asked reads what it says.)
    private func goesOn(_ s: AgentSession) -> Bool { Goals.on(s) && (s.goal?.state == .working || s.goal?.state == .checking) }

    /// Messages wait over its text box and go out by themselves: the next turn is theirs. In between it said "done", with the report from
    /// before them.
    private func sends(_ s: AgentSession) -> Bool { !s.upNext.isEmpty && !s.upNextPaused && s.archivedAt == nil }

    /// Its turn is over and work it left running starts it again: commands, agents, monitors, an alarm. (Codex isn't woken by those.)
    private func leftWork(_ s: AgentSession) -> Bool { s.state == .idle && (s.background > 0 && s.provider != .codex || s.engine?.expectsWake == true) }
    /// That is soon: a chat that waits for it got "still waiting" as its report, and asked again seconds later (about 30 of 230 waits).
    /// Not for ever: a server left on has nothing more to say.
    private func wakesSoon(_ s: AgentSession) -> Bool { leftWork(s) && (s.engine?.expectsWake == true || Date().timeIntervalSince(s.updated) < Self.patience) }
    static let patience: TimeInterval = 300

    /// Not at work, and not done either: between two such turns, paused until the network is back, on its way to another
    /// account, going on after a restart, or at work in the cloud, where nothing of it runs here.
    private func goesOnLater(_ s: AgentSession) -> Bool {
        CloudHandoff.shared.inCloud(s) || goesOn(s) || sends(s) || wakesSoon(s) || s.netComesBack || s.limitMoving || s.resuming || AppModel.shared.sessions.comesBack(s, primary: primary)
    }
    /// Checks: as if this were the app itself, which continues what a quit cut off.
    var primary: Bool?

    func stateName(_ s: AgentSession) -> String {
        if s.queued != nil { return "queued" }
        switch s.state {
        case .starting: return "starting"
        case .running: return "running"
        case .waiting: return "waiting"
        case .failed: return goesOnLater(s) ? "running" : "failed"
        case .idle: return goesOnLater(s) ? "running" : pending[s.id] != nil ? "starting" : s.netPaused || s.endedInError != nil ? "failed" : "done"
        }
    }

    func status(_ s: AgentSession) -> SubStatus {
        let reply = s.lastRow { $0.kind == .assistant && $0.meta["inherited"] != "1" && !$0.text.trimmed.isEmpty }?.text ?? ""
        let state = stateName(s)
        // Paused after ten failed tries, the line about those says why.
        let error = s.state == .idle && state == "failed" ? (s.netPaused ? s.lastRow { $0.meta["retry"] != nil } : s.endedInError)?.text.trimmed.replacingOccurrences(of: "\n", with: " ") : nil
        let busy = state != "done" && state != "failed", waiting = s.upNext.count
        var line = error?.nilIfEmpty?.clipped(400) ?? s.liveStatus
        if CloudHandoff.shared.inCloud(s) { line = reply.isEmpty ? "Works in the cloud" : "Works in the cloud. It said last: " + line }
        if leftWork(s) { line = "Its turn is over; its own background work still runs and can start it again. " + line }
        if !busy, waiting > 0, s.upNextPaused { line += " (\(waiting == 1 ? "1 message" : "\(waiting) messages") to it not read yet: on hold over its text box since a Stop or an error.)" }
        return SubStatus(id: s.id, parent: s.parentId ?? s.openedBy, title: s.title, provider: s.provider,
                         model: s.modelLabel,
                         modelId: s.config.model, effort: s.config.effort, reason: reasons[s.id], state: state,
                         busy: busy, status: line, reply: String(reply.suffix(12000)),
                         done: done[s.id], account: AppModel.shared.accounts.account(s.accountId)?.label, updated: s.updated)
    }

    /// Deleted: its file says so, or an agent would wait for it until the next launch.
    func gone(_ s: AgentSession) {
        guard s.startedByAgent || opened.contains(s.id) else { return }
        var st = status(s)
        (st.state, st.busy, st.status) = ("failed", false, "This chat was deleted.")
        st.done = pending[s.id]?.req ?? done[s.id]
        pending[s.id] = nil
        Self.write(st)
    }

    func writeStatus(_ s: AgentSession, force: Bool = false) {
        guard AppModel.shared.sessions.session(s.id) === s else { return }
        let mark = mark(s)
        guard force || written[s.id] != mark else { return }
        written[s.id] = mark
        Self.write(status(s))
    }
}

extension AgentPrompts {
    /// Every sub-session an agent starts gets this.
    static let subSession = """
    You are a sub-session that another agent in Coworker Code started for one task. Nobody is watching you live, so \
    work on your own and don't ask questions you can answer yourself. When you finish, end with a short report for \
    that agent: what you found or changed (with file paths), and anything left undone. Keep the report under 200 words, \
    tables not counted. When the user writes to you here themselves, answer them, not that agent.
    """

    /// A chat's instructions without that text, for the chats made from one. By how it begins: saved chats have it as older builds
    /// wrote it, and one under another had it twice.
    static func withoutSub(_ p: String) -> String {
        let begins = "You are a sub-session that another agent in Coworker Code started"
        guard p.contains(begins) else { return p }
        return p.components(separatedBy: "\n\n").filter { !$0.trimmed.hasPrefix(begins) }.joined(separator: "\n\n").trimmed
    }
}

// MARK: - What it is doing

extension AgentSession {
    /// The model as the picker names it; on the account's default, the one the CLI reported.
    var modelLabel: String {
        if !config.model.isEmpty { return ModelCatalog.name(config.model) }
        if let m = info?.model, !m.isEmpty { return ModelCatalog.name(m) }
        return "\(provider.short) default"
    }

    /// One line about the session, as Claude's sub-session cards have: what it is doing while it works, how it
    /// ended once it stops.
    var liveStatus: String {
        if queued != nil { return "Waiting for an account with room" }
        switch state {
        case .failed(let e): return "Failed: " + (e.trimmed.split(separator: "\n").first.map(String.init) ?? "error").clipped(140)
        case .waiting: return "Waiting for approval"
        default: break
        }
        func own(_ it: TItem) -> Bool { it.meta["inherited"] != "1" && it.parent == nil }
        if state.busy {
            guard let last = lastRow(where: own) else { return "Starting" }
            switch last.kind {
            case .tool:
                if let j = last.toolInput.flatMap(JSONText.decode), let d = j.s("description"), !d.trimmed.isEmpty { return d.trimmed.clipped(140) }
                let sum = ToolStyle.summary(last)
                return (ToolStyle.title(last) + (sum.isEmpty ? "" : ": " + sum)).clipped(140)
            case .assistant:
                return Self.firstLine(last.text, fromEnd: true) ?? "Writing"
            case .thinking: return "Thinking"
            case .user: return "Starting"
            default: return "Working"
            }
        }
        if let r = lastRow(where: { own($0) && $0.kind == .assistant && !$0.text.trimmed.isEmpty }), let line = Self.firstLine(r.text, fromEnd: false) {
            return line
        }
        return lastRow(where: own) == nil ? "Not started" : "Done"
    }

    static func firstLine(_ text: String, fromEnd: Bool) -> String? {
        var lines = text.split(separator: "\n").map { $0.trimmed }.filter { !$0.isEmpty && !$0.hasPrefix("<") && !$0.hasPrefix("```") }
        if fromEnd { lines.reverse() }
        guard let l = lines.first else { return nil }
        let plain = l.replacingOccurrences(of: #"^(#{1,6}\s+|>\s*|[-*]\s+|\d+\.\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return plain.isEmpty ? nil : plain.clipped(140)
    }
}

// MARK: - The card in the chat that started it

enum SubSessionLink {
    /// The start_session call (Claude: mcp__coworker-code__start_session, Codex: coworker-code.start_session).
    static func isStart(_ item: TItem) -> Bool {
        guard let n = item.toolName else { return false }
        return n == "mcp__\(CoworkerMCP.name)__start_session" || n == "\(CoworkerMCP.name).start_session"
    }

    /// A sub-chat you started from the message box or from a waiting message: its card stands in the chat it came from.
    static let noteKey = "subchat"
    @MainActor static func note(_ sub: AgentSession) -> TItem {
        var n = TItem.note("Sent to a sub-chat: “\(sub.title)”")
        n.meta[noteKey] = sub.id.uuidString
        return n
    }
    static func noted(_ item: TItem) -> UUID? { item.kind == .note ? item.meta[noteKey].flatMap { UUID(uuidString: $0) } : nil }

    /// The sub-session the call started, read from its result ("Id: <uuid>").
    static func id(_ item: TItem) -> UUID? {
        guard isStart(item), let out = item.toolOutput,
              let r = out.range(of: #"Id: ([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})"#, options: .regularExpression)
        else { return nil }
        return UUID(uuidString: String(out[r].dropFirst(4)))
    }
}

/// A sub-session the chat started, as a card in its transcript: title, model, a dot for its state, and one line
/// with what it is doing. A click opens it.
struct SubSessionCard: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var pulse: RowFeed
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore
    @State private var hovering = false

    init(session: AgentSession) { self.session = session; _pulse = ObservedObject(wrappedValue: session.pulse) }

    var body: some View {
        Button { model.selection = .session(session.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    ProviderLogo(provider: session.provider, size: 13)
                    Text(session.title).font(.callout.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(session.modelLabel)
                        .font(.caption).foregroundStyle(.secondary)
                    dot
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                }
                Text(session.liveStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .padding(.leading, 21)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0.035)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(session.routeNote ?? "Open the sub-chat")
        .contextMenu {
            Button("Open") { model.selection = .session(session.id) }
            Button("Open in Side Panel") { model.openDock(.chat(session.id)) }
            if session.state.busy {
                Divider()
                Button("Stop") { sessions.stop(session) }
            }
        }
    }

    @ViewBuilder var dot: some View {
        switch session.state {
        case .starting, .running: ProgressView().controlSize(.mini).help("Working")
        case .waiting: Circle().fill(.orange).frame(width: 7, height: 7).help("Waiting for approval")
        case .failed: Circle().fill(.red).frame(width: 7, height: 7).help("Failed")
        case .idle: Circle().fill(Color.secondary.opacity(session.queued == nil ? 0.5 : 1)).frame(width: 7, height: 7)
            .help(session.queued == nil ? "Done" : "Waiting for an account")
        }
    }
}

// MARK: - Live check

extension SelfTest {
    /// `--subsession-test`: real chats start sub-sessions by themselves through the app's MCP server, and the app
    /// picks their model. SUB_PROVIDERS=claude,codex picks the parents' CLIs (default claude). Run it with
    /// COWORKER_CODE_SUPPORT set to a scratch folder.
    static func subSessionTest() async {
        let model = AppModel.shared
        await model.accounts.refresh()
        await model.usage.refreshAll()
        var fails = 0
        func row(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name): \(detail)")
        }
        let tmp = NSTemporaryDirectory() + "cc-sub-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        for f in ["alpha.txt", "beta.txt", "gamma.md"] { try? "x\n".write(toFile: tmp + "/" + f, atomically: true, encoding: .utf8) }
        var made: [AgentSession] = []

        // The server alone, no agent: it refuses a session too deep down, and picks Opus for a code brief.
        let exe = Bundle.main.executablePath ?? ""
        func server(_ env: [String: String], _ call: JSON) -> (String, Bool) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = [CoworkerMCP.flag]
            p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
            let inp = Pipe(), out = Pipe()
            p.standardInput = inp
            p.standardOutput = out
            guard (try? p.run()) != nil else { return ("could not start the server", true) }
            let lines = [["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]] as JSON,
                         ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": call] as JSON]
            for l in lines { inp.fileHandleForWriting.write(Data((JSONText.encode(l) + "\n").utf8)) }
            try? inp.fileHandleForWriting.close()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let reply = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { JSONText.decode(String($0)) }.first { ($0["id"] as? Int) == 2 }
            let result = reply?.d("result")
            let text = (result?["content"] as? [JSON])?.first?.s("text") ?? "no reply"
            return (text, result?.b("isError") ?? true)
        }
        let deep = server(["COWORKER_SESSION": UUID().uuidString, "COWORKER_DEPTH": "2", "COWORKER_PROVIDER": "claude"],
                          ["name": "start_session", "arguments": ["prompt": "List the files."]])
        row("a session two levels down can't start more", deep.1 && deep.0.contains("levels down"), deep.0.clipped(90))
        // A parent the app doesn't know: the server answers, the app drops the request, nothing runs.
        let code = server(["COWORKER_SESSION": UUID().uuidString, "COWORKER_DEPTH": "0", "COWORKER_PROVIDER": "claude"],
                          ["name": "start_session", "arguments": ["title": "Dark mode", "prompt": "Implement a dark mode toggle in Settings and add tests."]])
        row("the server picks the newest Opus for a code brief", !code.1 && code.0.contains("on " + ModelCatalog.name(ModelCatalog.opus)), code.0.split(separator: "\n").first.map(String.init) ?? "")

        let picked = (ProcessInfo.processInfo.environment["SUB_PROVIDERS"] ?? "claude").split(separator: ",").compactMap { Provider(rawValue: String($0)) }
        for provider in picked {
            guard let acct = model.accounts.accounts(for: provider).first(where: { $0.name == "Main" && model.accounts.isSignedIn($0.id) })
                    ?? model.accounts.accounts(for: provider).first(where: { model.accounts.isSignedIn($0.id) }) else {
                row("\(provider.short) parent", false, "no signed-in account")
                continue
            }
            let parent = model.sessions.create(provider: provider, cwd: tmp, accountId: acct.id, title: "Sub-session test · \(provider.short)")
            if provider == .claude { parent.config.model = ModelCatalog.sonnet; parent.config.effort = "low" }
            if provider == .codex { parent.config.effort = "low" }
            made.append(parent)
            let t = Date()
            await model.sessions.send(parent, """
            Use the start_session tool of the coworker-code MCP server to start one sub-session. Leave model on auto. \
            Its prompt: "List the files in \(tmp) and report how many there are and their names. Do not change anything." \
            Then call wait_for_session with the id it returns. When it is done, reply with only COUNT=<the number it reported>.
            """)
            await waitIdle(parent, seconds: 600)
            let secs = String(format: "%.0f s", Date().timeIntervalSince(t))
            let subs = model.sessions.children(of: parent).filter(\.startedByAgent)
            let sub = subs.first
            row("\(provider.short): the chat started a sub-session by itself", subs.count == 1 && sub?.kind == .sub && sub?.parentId == parent.id,
                sub.map { "“\($0.title)” under the chat, \(secs) in all" } ?? "none; parent said: " + (parent.items.last { $0.kind == .assistant }?.text.clipped(120) ?? "-"))
            guard let sub else { dump(parent, "parent"); continue }
            let want = provider == .claude ? sub.provider == .claude && sub.config.model == ModelCatalog.sonnet && sub.config.effort == "medium"
                                           : sub.provider == provider && sub.config.effort == "low"
            row("\(provider.short): the model was picked for a read-only brief", want,
                "\(sub.provider.short) \(ModelCatalog.name(sub.config.model)) \(sub.config.effort) · \(sub.routeNote ?? "")")
            let report = sub.items.last { $0.kind == .assistant && !$0.text.trimmed.isEmpty }?.text ?? ""
            row("\(provider.short): the sub-session did the work and reported", !sub.state.busy && report.contains("3"), report.replacingOccurrences(of: "\n", with: " ").clipped(100))
            let answer = parent.items.last { $0.kind == .assistant && !$0.text.trimmed.isEmpty }?.text ?? ""
            let tools = parent.items.filter { $0.kind == .tool }.compactMap(\.toolName)
            row("\(provider.short): the chat got the report through wait_for_session", answer.contains("COUNT=3") && tools.contains { $0.hasSuffix("wait_for_session") },
                "answer “\(answer.clipped(40))”, tools \(tools.joined(separator: ", ").clipped(140))")
            let card = parent.items.contains { SubSessionLink.id($0) == sub.id }
            row("\(provider.short): the chat shows it as a card", card, card ? "start_session result carries its id" : "no start_session item with its id")
            SubSessionBridge.settle()
            let st = (try? Data(contentsOf: SubSessionBridge.statusURL(sub.id))).flatMap { try? JSONDecoder.iso.decode(SubStatus.self, from: $0) }
            row("\(provider.short): its status file says done", st?.state == "done" && st?.done != nil, st.map { "\($0.state) · \($0.status.clipped(60))" } ?? "missing")
            if ProcessInfo.processInfo.environment["SUB_DUMP"] == "1" { dump(parent, "parent"); dump(sub, "sub") }
        }
        if ProcessInfo.processInfo.environment["SUB_KEEP"] != "1" {
            for s in made { model.sessions.delete(s) }
        }
        model.sessions.saveNow()
        log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(fails == 0 ? 0 : 1)
    }
}
