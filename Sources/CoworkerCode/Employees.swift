import SwiftUI
import AppKit

// An employee (Minas, 25 Dec 2026: "a persistent looping chat with triggers … the person to check whenever the site is down and to
// research and check what's wrong", with threads, and a button to go on with one as a chat of your own or to fix it). It is a job
// (Jobs.swift) with a standing chat that shows over its project's chats. The app itself looks at its sites every few minutes, which
// costs no tokens. Only when one doesn't answer an agent starts, in a thread under the employee, and finds out why; it changes
// nothing. A round on a schedule, or started by an app or a webhook, goes into the standing chat, and what it finds gets a thread too.

/// An address an employee looks at.
struct SiteWatch: Codable, Hashable, Identifiable {
    var url: String
    var downSince: Date?
    var why: String?
    var id: String { url }

    /// "humanlike.co", "humanlike.co/pricing"
    var name: String {
        var s = url
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// What was typed, as an address of the web; nil when it is none. A name without a dot is one only on this Mac.
    static func clean(_ typed: String) -> String? {
        var t = typed.trimmed
        while let l = t.last, ".,;/".contains(l) { t.removeLast() }
        guard !t.isEmpty, !t.contains(where: { $0.isWhitespace || "\"'`<>\\".contains($0) }) else { return nil }
        let local = t.hasPrefix("localhost") || t.hasPrefix("127.0.0.1")
        if !t.contains("://") { t = (local ? "http://" : "https://") + t }
        guard let u = URLComponents(string: t), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = u.host, !host.isEmpty,
              host.contains(".") || host == "localhost", u.user == nil, u.password == nil else { return nil }
        return t
    }

    static func list(_ typed: String) -> [SiteWatch] {
        var out: [SiteWatch] = []
        for part in typed.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            if let u = clean(String(part)), !out.contains(where: { $0.url == u }) { out.append(SiteWatch(url: u)) }
        }
        return out
    }
}

extension SiteWatch {
    /// The addresses in a sentence. Strict, for "file.swift" and "e.g." have a dot too: what it misses the agent finds.
    static func inWords(_ said: String) -> [SiteWatch] {
        let ends: Set = ["com", "co", "org", "net", "io", "ai", "app", "dev", "gr", "eu", "uk", "de", "fr", "it", "es", "nl", "ch", "at", "cy", "us", "ca", "me", "tv", "info", "biz", "shop", "store", "site", "online", "cloud", "tech", "blog", "gov", "edu"]
        let words = said.split(whereSeparator: { $0.isWhitespace || "\"'“”‘’()[]<>,;«»".contains($0) }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".:!?;")) }
        return list(words.filter { w in
            if w.contains("@") { return false }
            if w.hasPrefix("http://") || w.hasPrefix("https://") { return true }
            let host = w.split(separator: "/", maxSplits: 1).first.map(String.init) ?? w
            if host.range(of: #"^(localhost|127\.0\.0\.1):\d+$"#, options: .regularExpression) != nil { return true }
            return host.contains(".") && host.split(separator: ".").last.map { ends.contains($0.lowercased()) } == true
        }.joined(separator: " "))
    }
}

/// One thing an employee found, in a chat of its own under it.
struct EmployeeThread: Codable, Hashable, Identifiable {
    var id: UUID                // its chat
    var site: String?           // the address it is about; nil: a round found it
    var what: String            // "humanlike.co is down"
    var opened: Date
    var closed: Date?
    var manual: UUID?           // the chat of yours that went on from it
}

struct Employee: Codable, Hashable {
    var sites: [SiteWatch] = []
    var everyMinutes = 5
    /// It also makes a round on the job's schedule.
    var loops = false
    var threads: [EmployeeThread] = []
    /// Hired with a sentence, and not set up yet: the first hire_employee of its own chat is about itself, with its id or without.
    var fresh: Bool?

    init(sites: [SiteWatch] = [], everyMinutes: Int = 5, loops: Bool = false) { (self.sites, self.everyMinutes, self.loops) = (sites, everyMinutes, loops) }

    /// Never fails: one job that can't be read would take all the others with it.
    init(from d: Decoder) throws {
        let c = try? d.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ t: T.Type) -> T? { (try? c?.decodeIfPresent(t, forKey: k)) ?? nil }
        sites = get(.sites, [SiteWatch].self) ?? []
        everyMinutes = max(1, get(.everyMinutes, Int.self) ?? 5)
        loops = get(.loops, Bool.self) ?? false
        threads = get(.threads, [EmployeeThread].self) ?? []
        fresh = get(.fresh, Bool.self)
    }

    var open: [EmployeeThread] { threads.filter { $0.closed == nil } }
    var names: String { sites.map(\.name).joined(separator: ", ") }

    /// "Checks humanlike.co every 5 minutes, every day at 09:00"
    func phrase(_ clock: String, _ trigger: JobTrigger?) -> String {
        var out: [String] = []
        if !sites.isEmpty { out.append("Checks \(names) every " + (everyMinutes == 1 ? "minute" : everyMinutes == 60 ? "hour" : "\(everyMinutes) minutes")) }
        if let trigger { out.append(trigger.phrase) } else if loops { out.append(out.isEmpty ? clock : clock.prefix(1).lowercased() + clock.dropFirst()) }
        return out.isEmpty ? "Works when you write" : out.joined(separator: ", ")
    }

    /// Another version of it was saved: what it knows stays, and a thread about a site it no longer looks at is over.
    mutating func keep(_ old: Employee, _ now: Date = Date()) {
        threads = old.threads
        for i in sites.indices { if let o = old.sites.first(where: { $0.url == sites[i].url }) { (sites[i].downSince, sites[i].why) = (o.downSince, o.why) } }
        for i in threads.indices where threads[i].closed == nil {
            if let s = threads[i].site, !sites.contains(where: { $0.url == s }) { threads[i].closed = now }
        }
    }
}

// MARK: - What it is told

extension Job {
    /// Stands before everything in its chats.
    var standing: String {
        """
        You are “\(title)”, an employee the user hired for this project in the app \(AppInfo.name). What you look after:
        \(prompt)
        \(summary). The app itself looks at the sites and opens a thread for you when one is down. This chat is your desk: it stays, your rounds come into it, and the user writes to you here. You find out and tell; you change, deploy, restart or send nothing unless the user asks you to in this chat. When they want you to look after something else, at other times, or when something happens in one of their apps, \(trigger == nil ? "call hire_employee with id \(id.uuidString) and only what changes, then your whole answer is one short line, what you watch now and when" : "say that they can click it under Triggers, over the message box: started by an app or a webhook, you can't change that yourself").
        """
    }

    /// Ends every round of an employee, in place of what other jobs are told.
    static let round = "This is one of your rounds, and nobody sits at the screen. If nothing needs the user, answer in one short line that starts with \"All clear:\". Otherwise the first line names the problem in at most 8 words, in the same words as last time when it is the same one. Then what is wrong, why, and the fix you propose. Change nothing yourself."

    func research(_ site: SiteWatch, _ why: String, at: Date, again: Bool = false) -> String {
        """
        \(site.url) is down\(again ? " again" : ""). The app looked twice at \(JobStore.stamp(at)): \(why).

        Find out what is wrong and why. Look at it from outside (does it answer now, its name, its certificate, the pages behind it), at the status page of whoever hosts it, at the latest commits and deploys of this project, and at the logs you can read. Say so if it is back already.
        Only read. Don't change files, deploy, restart, roll back or send anything: the user decides that, with a button under this thread.
        End with three short parts: What is wrong, Why, and The fix, as steps. If you couldn't find out, say what you ruled out and what you would need.
        """
    }

    static func fix(_ what: String) -> String { "Fix this: \(what). Start from what is found above, check that it works afterwards, and ask me before anything that can't be undone." }
}

// MARK: - Its place in the store

extension JobStore {
    func employees(in w: Workspace) -> [Job] { jobs.filter { $0.employee != nil && (thread($0).flatMap { AppModel.shared.workspaces.workspace(of: $0) } ?? place($0))?.id == w.id } }

    /// The employee whose standing chat this is.
    func employee(_ s: AgentSession) -> Job? { jobs.first { $0.employee != nil && $0.lastSession == s.id } }

    /// The thread this chat is, with whose it is.
    func finding(_ s: AgentSession) -> (job: Job, thread: EmployeeThread)? {
        guard s.parentId != nil else { return nil }
        for j in jobs { if let t = j.employee?.threads.first(where: { $0.id == s.id }) { return (j, t) } }
        return nil
    }

    /// Found, and nobody has taken it on yet.
    func waitsForYou(_ s: AgentSession) -> Bool { finding(s).map { $0.thread.closed == nil && $0.thread.manual == nil } == true && !s.state.busy }

    private func at(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id && $0.employee != nil } }

    /// An employee was hired or changed: it has its chat, by its name, that knows what it looks after. `before`: the chat it had. With
    /// another agent, folder or way to be started it begins a new one, and that goes to the archive.
    func settle(_ id: UUID, new: Bool, before: AgentSession? = nil) {
        guard let i = at(id) else { return }
        let sessions = AppModel.shared.sessions, j = jobs[i]
        let s = thread(j) ?? {
            let s = sessions.create(provider: j.provider, cwd: j.cwd, title: j.title)
            if !j.model.isEmpty { s.config.model = j.model }
            s.append(.note((new ? "Hired. " : "") + j.summary))
            jobs[i].lastSession = s.id
            return s
        }()
        if let before, before.id != s.id, before.archivedAt == nil {
            // Its agent may be the one that asked for this: then it finishes its answer first.
            if atWork(before) { leaving[before.id] = s.id } else { leave(before, for: s.id) }
        }
        (s.title, s.titleBy) = (j.title, "user")
        let told = [place(j)?.instructions ?? "", j.standing].filter { !$0.trimmed.isEmpty }.joined(separator: "\n\n")
        if s.config.appendSystemPrompt != told {
            s.config.appendSystemPrompt = told
            // An agent that still runs was told the old: the next message starts it with this.
            if s.engine != nil, !s.state.busy { sessions.retireEngine(s, hard: false) }
        }
        save()
        sessions.save()
    }

    /// Its earlier chat goes to the archive, and whoever reads it goes on in the new one.
    private func leave(_ old: AgentSession, for new: UUID) {
        let m = AppModel.shared
        if m.selection == .session(old.id) { m.selection = .session(new) }
        m.sessions.setArchived(old, true)
    }

    func leaveLater() {
        for (id, new) in leaving {
            guard let old = AppModel.shared.sessions.session(id), old.archivedAt == nil else { leaving[id] = nil; continue }
            if !atWork(old) { leaving[id] = nil; leave(old, for: new) }
        }
    }

    /// Its chat was put away: it rests. Deleted: it is let go.
    func putAway(_ s: AgentSession, deleted: Bool) {
        guard let j = employee(s) else { return }
        if deleted { jobs.removeAll { $0.id == j.id }; save() } else if j.enabled { setEnabled(j, false); s.append(.note("Paused: its chat is in the archive")) }
    }

    /// Looks at once: at the sites, and at the rest of what it does.
    func checkNow(_ j: Job) {
        if j.employee?.sites.isEmpty == false { SiteRounds.shared.round(self, only: j.id) }
        if j.employee?.loops == true || j.trigger != nil || j.employee?.sites.isEmpty != false, j.inFlight == nil { run(j) }
    }

    // MARK: threads

    /// A thread's chat, under the standing one. It may only read: Claude Code has no tool there that writes a file.
    private func begin(_ i: Int, _ what: String, site: String?, _ now: Date) -> AgentSession? {
        if thread(jobs[i]) == nil { settle(jobs[i].id, new: false) }
        guard let desk = thread(jobs[i]) else { return nil }
        let j = jobs[i], s = AppModel.shared.sessions.create(provider: j.provider, cwd: j.cwd, parent: desk, kind: .sub, title: what)
        s.titleBy = "user"
        s.autoAccount = true
        s.persistent = false            // one task with an end, not a chat that keeps going
        if site != nil {
            // Nobody else's words are in it, also when an app starts the employee's rounds.
            var c = SessionConfig()
            (c.model, c.effort, c.appendSystemPrompt) = (desk.config.model, desk.config.effort, desk.config.appendSystemPrompt)
            if UserDefaults.standard.bool(forKey: Prefs.askBeforeActing) { (c.permissionMode, c.approval, c.sandbox) = ("default", "on-request", "workspace-write") }
            c.disallowedTools = "Edit,Write,MultiEdit,NotebookEdit"
            s.config = c
        }
        jobs[i].employee?.threads.insert(EmployeeThread(id: s.id, site: site, what: what, opened: now), at: 0)
        tidy(i)
        return s
    }

    /// Of those that are over, the newest three stay in the list; the others are archived, not deleted.
    private func tidy(_ i: Int) {
        let sessions = AppModel.shared.sessions
        for t in (jobs[i].employee?.threads.filter { $0.closed != nil } ?? []).dropFirst(3) {
            if let s = sessions.session(t.id), s.archivedAt == nil, !s.state.busy { sessions.setArchived(s, true) }
        }
        if let n = jobs[i].employee?.threads.count, n > 60 { jobs[i].employee?.threads.removeLast(n - 60) }
    }

    /// A site stopped answering. One that was back for less than half an hour goes on in the thread it had.
    func siteDown(_ job: UUID, _ url: String, _ why: String, _ now: Date = Date()) {
        guard let i = at(job), let w = jobs[i].employee?.sites.firstIndex(where: { $0.url == url }), let site = jobs[i].employee?.sites[w], site.downSince == nil else { return }
        (jobs[i].employee!.sites[w].downSince, jobs[i].employee!.sites[w].why) = (now, why)
        let sessions = AppModel.shared.sessions, j = jobs[i], what = "\(site.name) is down"
        AppModel.shared.notifyEmployee(what, "\(why). \(j.title) finds out why")
        if let k = j.employee?.threads.firstIndex(where: { $0.site == url }), let t = j.employee?.threads[k], let end = t.closed, now.timeIntervalSince(end) < 1800, let s = sessions.session(t.id), !atWork(s) {
            jobs[i].employee?.threads[k].closed = nil
            if s.archivedAt != nil { sessions.setArchived(s, false) }
            s.append(.note("Down again at \(Dates.clock(now)): \(why)"))
            save()
            say(s, j.research(site, why, at: now, again: true), nil)
        } else if let s = begin(i, what, site: url, now) {
            let it = TItem(kind: .user, text: "\(what): \(why). Find out what is wrong.")
            s.append(it)
            s.append(.note("Seen by the check every \(j.employee?.everyMinutes == 1 ? "minute" : "\(j.employee?.everyMinutes ?? 5) minutes") · " + Self.stamp(now)))
            save()
            say(s, j.research(site, why, at: now), it.id)
        }
        thread(jobs[i])?.append(.note("\(what) since \(Dates.clock(now)): \(why). It has a thread of its own"))
    }

    /// It answers again: the thread says so and is over.
    func siteUp(_ job: UUID, _ url: String, _ now: Date = Date()) {
        guard let i = at(job), let w = jobs[i].employee?.sites.firstIndex(where: { $0.url == url }), let site = jobs[i].employee?.sites[w], let since = site.downSince else { return }
        (jobs[i].employee!.sites[w].downSince, jobs[i].employee!.sites[w].why) = (nil, nil)
        let line = "\(site.name) answers again, after \(JobFlow.words(minutes: max(1, Int(now.timeIntervalSince(since) / 60))))"
        for k in jobs[i].employee!.threads.indices where jobs[i].employee!.threads[k].site == url && jobs[i].employee!.threads[k].closed == nil {
            jobs[i].employee!.threads[k].closed = now
            AppModel.shared.sessions.session(jobs[i].employee!.threads[k].id)?.append(.note(line))
        }
        thread(jobs[i])?.append(.note(line))
        tidy(i)
        save()
        AppModel.shared.notifyEmployee("\(site.name) is up again", line)
    }

    /// A round's answer said that something needs you: that gets a thread, one for each problem and not one a day.
    func found(_ job: UUID, _ answer: String, _ now: Date = Date()) {
        guard let i = at(job), !answer.trimmed.isEmpty, !answer.trimmed.lowercased().hasPrefix("all clear") else { return }
        let first = answer.split(separator: "\n").first { !$0.trimmed.isEmpty }.map(String.init) ?? answer
        let what = first.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "#*`:. ")).clipped(60)
        let sessions = AppModel.shared.sessions
        if let t = jobs[i].employee?.open.first(where: { $0.site == nil && $0.what.lowercased() == what.lowercased() }), let s = sessions.session(t.id) {
            s.append(.note("Still there on the round of " + Self.stamp(now)))
            if !atWork(s) { s.append(TItem(kind: .assistant, text: answer)) }
            return
        }
        guard let s = begin(i, what, site: nil, now) else { return }
        s.append(.note("Found on the round of " + Self.stamp(now)))
        s.append(TItem(kind: .assistant, text: answer))
        s.recap = "You (the assistant) found this on a round as “\(jobs[i].title)”:\n\n" + answer.clipped(12000)
        save()
        sessions.save()
        AppModel.shared.notifyEmployee(what, "Found by \(jobs[i].title)")
    }

    func closeThread(_ s: AgentSession) {
        for i in jobs.indices { if let k = jobs[i].employee?.threads.firstIndex(where: { $0.id == s.id }) { jobs[i].employee?.threads[k].closed = Date(); tidy(i) } }
        save()
    }

    /// Goes on with a thread as a chat of yours, in the project's list: it knows what was found, and may do what your chats may.
    /// `fix`: and starts with the repair. A second time it is the same chat.
    @discardableResult
    func takeOn(_ s: AgentSession, fix: Bool) -> AgentSession? {
        guard let (job, t) = finding(s), let i = at(job.id), let k = jobs[i].employee?.threads.firstIndex(where: { $0.id == s.id }) else { return nil }
        let sessions = AppModel.shared.sessions
        let c: AgentSession
        if let had = t.manual.flatMap({ sessions.session($0) }), had.archivedAt == nil { c = had } else {
            c = sessions.create(provider: s.provider, cwd: s.cwd, accountId: s.accountId, title: t.what)
            (c.titleBy, c.autoAccount) = ("user", s.autoAccount)
            c.config.appendSystemPrompt = place(job)?.instructions ?? ""
            // Other people wrote part of what it read: then it asks you first, whatever your chats may do else.
            if s.config.outside != nil { (c.config.permissionMode, c.config.approval, c.config.sandbox) = ("default", "on-request", "workspace-write") }
            c.items = s.items.map { var i = $0; i.meta["inherited"] = "1"; i.live = false; return i }
            c.inheritOlder(from: s)
            c.append(.note("Goes on from \(job.title)'s thread “\(t.what)”"))
            if s.engineId != nil { sessions.carryConversation(from: s, to: c) } else { c.recap = s.recap ?? s.recapText() }
            jobs[i].employee?.threads[k].manual = c.id
            save()
            sessions.save()
        }
        if fix, !atWork(c) { say(c, Job.fix(t.what), nil, echo: true) }
        AppModel.shared.selection = .session(c.id)
        return c
    }

    private func say(_ s: AgentSession, _ text: String, _ row: String?, echo: Bool = false) {
        if let hands { hands(s, text); return }
        Task { await AppModel.shared.sessions.send(s, text, echo: echo, row: row) }
    }

    /// Its chat's own lines in its menu.
    func entries(_ s: AgentSession) -> [MenuEntry] {
        if let j = employee(s) {
            return [.item(j.employee?.sites.isEmpty == false ? "Check Now" : "Make a Round Now", "arrow.clockwise", disabled: !j.enabled) { self.checkNow(j) },
                    .item("Triggers…", "bolt") { FloatingMenu.shared.showAtPointer(self.triggers(s)) },
                    .item(j.enabled ? "Pause" : "Back to Work", j.enabled ? "pause" : "play") { self.setEnabled(j, !j.enabled) },
                    .item("Let Go", "person.badge.minus") { self.delete(j) }, .divider]
        }
        if let (_, t) = finding(s) {
            return [.item("Open as Chat", "bubble.left.and.text.bubble.right") { self.takeOn(s, fix: false) },
                    .item("Fix It", "wrench.and.screwdriver", disabled: s.state.busy) { self.takeOn(s, fix: true) }]
                + (t.closed == nil && t.site == nil ? [.item("Done", "checkmark") { self.closeThread(s) }] : []) + [.divider]
        }
        return []
    }
}

// MARK: - The sites

/// Looks at the employees' sites, each every few minutes, from this Mac and while the app is open. An address two employees look
/// at is asked once.
@MainActor
final class SiteRounds: ObservableObject {
    static let shared = SiteRounds()

    struct Look: Equatable { var at: Date; var up: Bool; var words: String }
    /// What the server said, or how curl ended without a word from it.
    struct Reply: Equatable { var status: Int; var exit: Int32 = 0 }

    @Published private(set) var looks: [String: Look] = [:]
    private var going: Set<String> = []
    /// One look that failed is none: a second one this much later has to fail too.
    var again: UInt64 = 20_000_000_000
    var ask: (String) async -> Reply = SiteRounds.curl
    var restarting: () -> Bool = { AppUpdater.shared.again }
    /// Whether this Mac is on the network at all, asked before a site that gives no answer is called down.
    var online: () async -> Bool = { await SiteRounds.curl("https://www.apple.com/library/test/success.html").status == 200 }

    /// A page that says "not here" or "I am broken" is down. One that wants a sign-in, or turns away a program, answers.
    nonisolated static func judge(_ r: Reply) -> (up: Bool, words: String) {
        switch r.status {
        case 404, 410, 500...: return (false, "HTTP \(r.status)")
        case 100...: return (true, "HTTP \(r.status)")
        default: break
        }
        switch r.exit {
        case 6: return (false, "its name is not found (DNS)")
        case 7: return (false, "the server refuses the connection")
        case 28: return (false, "no answer in 20 seconds")
        case 35, 51, 58, 59, 60, 77, 83, 90, 91: return (false, "its certificate or its encryption fails")
        case 47: return (false, "it sends you round in circles (too many redirects)")
        default: return (false, "no answer")
        }
    }

    /// The Mac's own curl: no cookies, no sign-in, nothing about you, and none of your settings for it.
    nonisolated static func curl(_ url: String) async -> Reply {
        let r = await Shell.run("/usr/bin/curl", ["-q", "-sS", "-L", "--max-redirs", "10", "--proto", "=http,https", "--proto-redir", "=http,https", "-m", "20", "-A", "Mozilla/5.0 (Macintosh) site check",
                                                  "-o", "/dev/null", "-w", "%{http_code}", "--", url], timeout: 25)
        return Reply(status: r.status == 0 ? Int(r.out.trimmed) ?? 0 : 0, exit: r.status)
    }

    /// The ones whose time has come, or all of one employee's. A site that is down is looked at every minute, to see it come back.
    func round(_ store: JobStore, only: UUID? = nil, now: Date = Date()) {
        // Nor in a launch that restarts once more for a newer update: a thread that began there was cut off seconds later.
        guard !NetWatch.shared.down, !restarting() else { return }
        var list: [String] = []
        for j in store.jobs where j.enabled || j.id == only {
            guard let e = j.employee, only == nil || only == j.id else { continue }
            for s in e.sites where !going.contains(s.url) && !list.contains(s.url) {
                let wait = Double(s.downSince == nil ? max(1, e.everyMinutes) : 1) * 60 - 10
                if only != nil || now.timeIntervalSince(looks[s.url]?.at ?? .distantPast) >= wait { list.append(s.url) }
            }
        }
        for u in list {
            going.insert(u)
            Task { await self.look(u, store); self.going.remove(u) }
        }
    }

    func look(_ url: String, _ store: JobStore) async {
        var v = Self.judge(await ask(url))
        if !v.up {
            // Known to be down: one look is enough to know it still is.
            if !store.jobs.contains(where: { $0.employee?.sites.contains { $0.url == url && $0.downSince != nil } == true }) {
                try? await Task.sleep(nanoseconds: again)
                v = Self.judge(await ask(url))
            }
            if !v.up, !v.words.hasPrefix("HTTP"), !(await online()) { return }
        }
        looks[url] = Look(at: Date(), up: v.up, words: v.words)
        for j in store.jobs where j.enabled { if j.employee?.sites.contains(where: { $0.url == url }) == true { v.up ? store.siteUp(j.id, url) : store.siteDown(j.id, url, v.words) } }
    }

    /// Checks and pictures.
    func pretend(_ l: [String: Look]) { looks = l }
}

// MARK: - In its chats

/// Over the message box of an employee's chat: how its sites are, and the ways on. In a thread: what is wrong, a chat of your own
/// that goes on from it, and the repair.
struct EmployeeBar: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var jobs = AppModel.shared.jobs
    @ObservedObject private var rounds = SiteRounds.shared

    var body: some View {
        if let j = jobs.employee(session) {
            TimelineView(.periodic(from: .now, by: 30)) { t in
                let l = Self.line(j, rounds.looks, t.date)
                bar(l.tint, l.text) {
                    if j.enabled { WordButton(title: j.employee?.sites.isEmpty == false ? "Check Now" : "Round Now", size: 13) { jobs.checkNow(j) } }
                    else { WordButton(title: "Back to Work", size: 13) { jobs.setEnabled(j, true) } }
                    WordButton(title: "Triggers", help: "What starts them: sites, times, apps. Or write it to them here", size: 13) { FloatingMenu.shared.showAtPointer(jobs.triggers(session)) }
                }
            }
        } else if let (j, t) = jobs.finding(session) {
            let busy = session.state.busy
            TimelineView(.periodic(from: .now, by: 30)) { c in
                bar(t.closed != nil ? .green : Theme.failed, Self.line(j, t, busy, c.date)) {
                    WordButton(title: "Open as Chat", help: "A chat of yours in the project that goes on from here", size: 13) { jobs.takeOn(session, fix: false) }
                    WordButton(title: "Fix It", help: busy ? "It still finds out why" : "A chat of yours that starts with the repair", size: 13, strong: true) { jobs.takeOn(session, fix: true) }.disabled(busy)
                    if t.closed == nil, t.site == nil { WordButton(title: "Done", size: 13) { jobs.closeThread(session) } }
                }
            }
        }
    }

    private func bar<B: View>(_ tint: Color, _ text: String, @ViewBuilder _ buttons: () -> B) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle).help(text)
            Spacer(minLength: 8)
            HStack(spacing: 2) { buttons() }.foregroundStyle(Theme.text1)
        }
        .padding(.leading, 14).padding(.trailing, 7)
        .frame(maxWidth: 840).frame(height: 32)
        .padding(.horizontal, 20).padding(.bottom, 2)
    }

    static func line(_ j: Job, _ looks: [String: SiteRounds.Look], _ now: Date) -> (tint: Color, text: String) {
        guard j.enabled else { return (Theme.text3, "Paused") }
        guard let e = j.employee else { return (Theme.text3, "") }
        if let s = e.sites.first(where: { $0.downSince != nil }) {
            return (Theme.failed, "\(s.name) is down since \(Dates.clock(s.downSince)): \(s.why ?? "no answer")")
        }
        guard !e.sites.isEmpty else { return (j.inFlight != nil ? Theme.needsYou : Theme.text3, j.summary + (j.nextRun.map { ", next in \(Dates.until($0, now: now))" } ?? "")) }
        let last = e.sites.compactMap { looks[$0.url]?.at }.min(), ago = last.map { now.timeIntervalSince($0) < 60 ? "checked just now" : "checked \(JobFlow.words(minutes: Int(now.timeIntervalSince($0) / 60))) ago" }
        return (last == nil ? Theme.text3 : .green, last == nil ? j.summary : (e.sites.count == 1 ? "\(e.names) answers" : "All \(e.sites.count) sites answer") + ", " + ago!)
    }

    static func line(_ j: Job, _ t: EmployeeThread, _ busy: Bool, _ now: Date) -> String {
        if let end = t.closed { return t.site == nil ? "Done" : "\(t.what.replacingOccurrences(of: " is down", with: "")) answers again since \(Dates.clock(end))" }
        let since = t.site == nil ? "Found \(JobStore.stamp(t.opened))" : "Down since \(Dates.clock(t.opened))"
        return busy ? since + ", \(j.title) finds out why" : since
    }
}

// MARK: - Hiring

/// No form (Minas, 25 Dec 2026: "it must be ultra minimalistic, not input anything like that"). New employee opens an empty chat: the
/// first sentence there hires somebody, who gives themselves a name, the sites and the times it asks for (hire_employee). A click on
/// a ready line under the box hires at once, and costs nothing.
@MainActor
final class HireDesk {
    static let shared = HireDesk()
    /// The empty chats in which the first words hire.
    private var drafts: Set<UUID> = []
    /// Just hired with words: their agent is told once to set itself up.
    private var fresh: Set<UUID> = []

    func hires(_ s: AgentSession) -> Bool { drafts.contains(s.id) && s.isDraft }

    func open(_ w: Workspace?) {
        let m = AppModel.shared, w = w ?? m.workspaces.current
        if let s = m.selectedSession, hires(s), m.workspaces.workspace(for: s.cwd)?.id == w?.id { ComposerBus.shared.putCursor(in: s.id); return }
        let s = m.sessions.start(.claude, cwd: w?.path)
        s.title = "New employee"
        drafts.insert(s.id)
        m.selection = .session(s.id)
        ComposerBus.shared.putCursor(in: s.id)
    }

    /// The first message of an empty chat goes out (SessionStore.send): if it was opened to hire, that hires them.
    func first(_ s: AgentSession, _ said: String) {
        guard hires(s) else { return }
        drafts.remove(s.id)
        var j = Job(title: "", prompt: said.isEmpty ? "What the pictures in the first message show." : said, cwd: s.cwd)
        (j.provider, j.schedule, j.employee) = (s.provider, .daily, Employee(sites: SiteWatch.inWords(said)))
        j.employee?.fresh = true
        guard let ready = Self.ready(j) else { return }
        fresh.insert(s.id)
        AppModel.shared.jobs.hire(ready, in: s)
    }

    /// What goes to the agent with that message, once.
    func outgoing(_ s: AgentSession, _ text: String) -> String {
        guard fresh.remove(s.id) != nil, let j = AppModel.shared.jobs.employee(s) else { return text }
        return text + """


        ---
        This message hired you in \(AppInfo.name); “\(j.title)” is only a first guess at your name. Set yourself up before anything else: call hire_employee with id \(j.id.uuidString), a name of one to three words, job (what you look after and what counts as wrong, complete enough for a later round that doesn't see this chat), and what they asked for of sites, check_minutes, schedule, time and when. Watch the sites they name and no others, also when the project's files hold more. Only if they name none and mean this project's site, find its address in the project's files. Ask nothing you can find out or choose sensibly, and don't start on the work itself unless they want it now: the app makes the first look at the sites. Then your whole answer is one short line, what you watch and when: no report, no list, no headings, whatever format your other instructions ask for.
        """
    }

    /// A line under the empty box that hires with one click. `say`: something has to be found out first, so it is said to the agent.
    struct Ready: Identifiable, Equatable {
        var title: String
        var job: Job?
        var say: String?
        var id: String { title }
    }

    static func lines(_ cwd: String) -> [Ready] {
        let m = AppModel.shared, w = m.workspaces.workspace(for: cwd), site = (w?.site).flatMap(SiteWatch.clean).map { SiteWatch(url: $0) }
        var out: [Ready] = []
        func one(_ title: String, _ name: String, _ prompt: String, _ e: Employee) { var j = Job(title: name, prompt: prompt, cwd: cwd); (j.schedule, j.employee) = (.daily, e); out.append(Ready(title: title, job: ready(j))) }
        if let site {
            if !m.jobs.jobs.contains(where: { $0.employee?.sites.contains { $0.url == site.url } == true }) { one("Tell me when \(site.name) is down, and why", "", "", Employee(sites: [site])) }
        } else if w?.isAssistant != true {
            out.append(Ready(title: "Tell me when the site is down, and why", say: "Tell me when this project's site is down, and why."))
        }
        if FileManager.default.fileExists(atPath: (cwd as NSString).appendingPathComponent(".git")) {
            one("Look over the day's commits every morning", "Commit review", "Read this project's commits since the last round. Say which of them can break something, and where.", Employee(loops: true))
        }
        one("Look for new errors in the logs every morning", "Log check", "Read the newest logs of this project that you can reach. Say which errors are new since the last round, and where they come from.", Employee(loops: true))
        return out
    }

    func take(_ r: Ready, _ s: AgentSession) {
        guard hires(s) else { return }
        if let j = r.job {
            drafts.remove(s.id)
            AppModel.shared.jobs.hire(j, in: s, say: true)
            ComposerBus.shared.putCursor(in: s.id)
        } else if let say = r.say { Task { await AppModel.shared.sessions.send(s, say) } }
    }

    /// What was left empty is said from what wasn't; nil when there is nothing to look after.
    nonisolated static func ready(_ j: Job) -> Job? {
        var j = j
        guard let e = j.employee, !j.prompt.trimmed.isEmpty || !e.sites.isEmpty else { return nil }
        if j.prompt.trimmed.isEmpty { j.prompt = "Keep an eye on \(e.names). When something is wrong there, find out what and why." }
        if j.title.trimmed.isEmpty { j.title = e.sites.first.map { $0.name.clipped(30) + " watch" } ?? SessionStore.titleFrom(j.prompt).clipped(40) }
        return j
    }
}

/// Under the box of an empty hiring chat.
struct HireLines: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(HireDesk.lines(session.cwd)) { l in
                NextStepLine(title: l.title, help: l.job.map { "Hires them at once. " + $0.summary } ?? "Hires them. They find the address in the project") { HireDesk.shared.take(l, session) }
            }
        }
        .padding(.leading, 35).padding(.trailing, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - What starts them, by hand

extension JobStore {
    /// This chat is theirs from now on. `say`: nobody will answer in it, so it says itself what they do.
    func hire(_ j: Job, in s: AgentSession, say: Bool = false) {
        var j = j
        j.lastSession = s.id
        if say { s.append(.note("Hired. " + j.summary)) }
        upsert(j)
    }

    /// Changed in the menu: saved, and said in their chat.
    func change(_ id: UUID, _ edit: (inout Job) -> Void) {
        guard var j = jobs.first(where: { $0.id == id && $0.employee != nil }) else { return }
        let was = j.summary, desk = j.lastSession
        edit(&j)
        upsert(j)
        guard let now = jobs.first(where: { $0.id == id }), now.summary != was, now.lastSession == desk else { return }
        thread(now)?.append(.note(now.summary))
        AppModel.shared.sessions.save()
    }

    /// The Triggers menu: what is on has a tick, a click changes it. What needs words is begun in the message box, for them to do.
    func triggers(_ s: AgentSession) -> [MenuEntry] {
        guard let j = employee(s), let e = j.employee else { return [] }
        let id = j.id
        func write(_ words: String) { AppModel.shared.selection = .session(s.id); ComposerBus.shared.insert(words, into: s.id); ComposerBus.shared.putCursor(in: s.id) }
        var out: [MenuEntry] = []
        let own = (place(j)?.site).flatMap(SiteWatch.clean)
        for u in e.sites.map(\.url) + [own].compactMap({ $0 }).filter({ u in !e.sites.contains { $0.url == u } }) {
            let on = e.sites.contains { $0.url == u }
            out.append(.item(SiteWatch(url: u).name + " Is Down", on ? "checkmark" : "globe") {
                self.change(id) { if on { $0.employee?.sites.removeAll { $0.url == u } } else { $0.employee?.sites.append(SiteWatch(url: u)) } }
            })
        }
        if !e.sites.isEmpty {
            func every(_ n: Int) -> String { n == 1 ? "Every Minute" : n == 60 ? "Every Hour" : "Every \(n) Minutes" }
            out.append(.submenu("Look " + every(e.everyMinutes), "timer", Set([1, 5, 15, 60, e.everyMinutes]).sorted().map { n in
                .item(every(n), n == e.everyMinutes ? "checkmark" : "timer") { self.change(id) { $0.employee?.everyMinutes = n } }
            }))
        }
        if j.trigger == nil { out.append(.item("Another Site…", "plus") { write("Also watch ") }) }
        out.append(.divider)

        let rounds = e.loops && j.trigger == nil, times: [(String, Job.Schedule)] = [("Every Hour", .every), ("Every Morning at 09:00", .daily), ("Weekdays at 09:00", .weekdays)]
        func same(_ t: Job.Schedule) -> Bool { rounds && j.schedule == t && (t == .every ? j.everyHours == 1 : j.hour == 9 && j.minute == 0) }
        if rounds, !times.contains(where: { same($0.1) }) { out.append(.item(j.clock, "checkmark") { self.change(id) { $0.employee?.loops = false } }) }
        for (name, t) in times {
            let on = same(t)
            out.append(.item(name, on ? "checkmark" : "clock") {
                self.change(id) {
                    $0.employee?.loops = !on
                    $0.trigger = nil
                    if !on { ($0.schedule, $0.everyHours, $0.hour, $0.minute) = (t, 1, 9, 0) }
                }
            })
        }
        if j.trigger == nil { out.append(.item("Another Time…", "plus") { write("Make your rounds every ") }) }

        func start(_ t: JobTrigger?) { change(id) { $0.trigger = t; $0.employee?.loops = false } }
        let store = Integrations.shared, c = store.catalog, open = store.there != false && !store.shut && c != nil && c?.off != true && c?.noJobs == nil
        guard open || j.trigger != nil else { return out }
        out.append(.divider)
        let events = open ? c!.events.filter { $0.ready && !$0.fields.contains(where: \.required) }.prefix(16) : []
        if let t = j.trigger, t.kind == .event, !events.contains(where: { $0.id == t.event }) { out.append(.item(t.phrase, "checkmark") { start(nil) }) }
        if !events.isEmpty {
            out.append(.submenu("When Something Happens", "bolt", events.map { v in
                let on = j.trigger?.kind == .event && j.trigger?.event == v.id
                return .item("\(v.appName): \(v.name)", on ? "checkmark" : "bolt") { start(on ? nil : JobTrigger(v)) }
            }))
        } else if open { out.append(.item("When Something Happens…", "bolt") { AppModel.shared.selection = .apps }) }
        let hook = j.trigger?.kind == .webhook
        out.append(.item("Webhook", hook ? "checkmark" : "link") { start(hook ? nil : JobTrigger(.webhook)) })
        if hook, let a = MacLine.shared.hooks[id]?.address {
            out.append(.item("Copy Webhook Address", "doc.on.doc") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(a, forType: .string) })
        }
        return out
    }
}

// MARK: - In the list

/// Over a project's chats, while it has nobody yet. Its name's row and New chat's have the same button at their right.
struct SlimHire: View {
    let project: Workspace
    static let sign = "person.badge.plus"
    static let help = "Someone who keeps an eye on something here: a site that goes down, a round every morning. One sentence hires them"

    var body: some View {
        SlimRow(title: "New employee", icon: Look.column ? Self.sign : nil, faint: true, tip: { Self.help }, action: { HireDesk.shared.open(project) }) { EmptyView() }
    }
}

/// The same as a small button at the end of a row, there while the pointer is on the row.
struct HireButton: View {
    let project: Workspace?
    private var name: String { project.map { "New employee in " + $0.name } ?? "New employee" }

    var body: some View {
        Button { HireDesk.shared.open(project) } label: {
            Image(systemName: SlimHire.sign).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text2)
                .frame(width: Slim.end, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(name + ". " + SlimHire.help).accessibilityLabel(name)
    }
}
