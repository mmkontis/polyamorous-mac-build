import AppKit

/// Checks of the employees (Employees.swift): with --units on made-up answers, and with --crew-test on a page on this Mac that goes
/// down and comes back, hired through the app's own tools for chats. No agent is started: what one would be sent is caught.
@MainActor
enum EmployeeTests {
    typealias Check = (String, Bool, String) -> Void

    static func unitChecks(_ check: Check) {
        siteChecks(check)
        toolChecks(check)
        eventChecks(check)
        guard Lifecycle.ownsData else { return }
        storeChecks(check)
        hireChecks(check)
    }

    private static func siteChecks(_ check: Check) {
        let c = SiteWatch.clean
        check("employee: an address as people type it", c("humanlike.co") == "https://humanlike.co" && c(" http://a.co/x/ ") == "http://a.co/x" && c("localhost:3000") == "http://localhost:3000" && c("a.co,") == "https://a.co", "\(c("humanlike.co") ?? "-")")
        check("employee: and what is none", ["", "hello", "file:///etc/passwd", "ftp://a.co", "https://me:pass@a.co", "a b.co", "javascript:alert(1)", "-o"].allSatisfy { c($0) == nil }, "")
        check("employee: several in one line, each once", SiteWatch.list("a.co, b.co/x\na.co; no").map(\.name) == ["a.co", "b.co/x"], "\(SiteWatch.list("a.co, b.co/x\na.co; no").map(\.name))")
        func up(_ s: Int, _ e: Int32 = 0) -> Bool { SiteRounds.judge(.init(status: s, exit: e)).up }
        check("employee: a site is down when it breaks, is gone or gives no answer, and not when it wants a sign-in", [200, 204, 301, 401, 403, 429].allSatisfy { up($0) } && [404, 410, 500, 502, 503].allSatisfy { !up($0) } && [6, 7, 28, 60].allSatisfy { !up(0, $0) }, "")
        check("employee: and it says how", SiteRounds.judge(.init(status: 502)).words == "HTTP 502" && SiteRounds.judge(.init(status: 0, exit: 6)).words.contains("DNS") && SiteRounds.judge(.init(status: 0, exit: 60)).words.contains("certificate"), "")
        let old = try? JSONDecoder.iso.decode(Employee.self, from: Data(#"{"sites":7,"everyMinutes":0}"#.utf8))
        check("employee: one that can't be read whole still loads", old == Employee(everyMinutes: 1), "\(String(describing: old))")

        var j = Job(title: "Site watch", prompt: "x", cwd: "/tmp")
        j.employee = Employee(sites: SiteWatch.list("a.co"))
        check("employee: in words", j.summary == "Checks a.co every 5 minutes", j.summary)
        check("employee: without rounds the clock starts nothing", j.plannedNext(Date()) == nil, "")
        j.employee?.loops = true
        check("employee: with rounds it does", j.summary == "Checks a.co every 5 minutes, every day at 09:00" && j.plannedNext(Date()) != nil, j.summary)
        j.employee = Employee()
        check("employee: one with neither works when you write", j.summary == "Works when you write", j.summary)
    }

    private static func toolChecks(_ check: Check) {
        func made(_ a: JSON, _ from: Job? = nil) -> (Job, String?) { var j = from ?? Job(title: "", prompt: "", cwd: "/tmp"); let e = CoworkerMCP.employee(&j, a); return (j, e) }
        let (j, e) = made(["sites": ["humanlike.co"], "check_minutes": 1])
        check("hire by chat: a site alone is enough, and it gets a name and a job", e == nil && HireDesk.ready(j)?.title == "humanlike.co watch" && HireDesk.ready(j)?.prompt.contains("humanlike.co") == true && j.employee?.everyMinutes == 1 && j.employee?.loops == false, "\(e ?? "-")")
        check("hire by chat: with nothing to look after nobody is hired", HireDesk.ready(made([:]).0) == nil, "")
        check("hire by chat: what is no address is said", made(["sites": ["nowhere"]]).1?.contains("nowhere") == true, "")
        let (r, _) = made(["name": "Morning", "job": "Read the logs.", "schedule": "weekdays", "time": "08:30"])
        check("hire by chat: rounds by the clock", r.employee?.loops == true && r.schedule == .weekdays && r.hour == 8 && r.minute == 30 && r.nextRun != nil, r.summary)
        let (t, _) = made(["time": "07:15"], r)
        check("hire by chat: only what is given changes", t.schedule == .weekdays && t.hour == 7 && t.title == "Morning" && t.prompt == "Read the logs.", t.summary)
        check("hire by chat: and rounds end", made(["schedule": "none"], r).0.nextRun == nil, "")
    }

    /// What an agent may name as the start of a round, and what it is told when that is nothing.
    private static func eventChecks(_ check: Check) {
        let c = apps
        func said(_ w: String, _ only: JSON = [:], _ c: Catalog? = c) -> String { switch CoworkerMCP.event(w, only, c) { case .success(let t): return "ok " + (t.event ?? t.kind.rawValue) + t.fields.map { " \($0.key)=\($0.value)" }.joined(); case .failure(let e): return e.words } }
        check("event by chat: by its name, as people write it", said("Gmail: New email") == "ok gmail.new" && said("new email in gmail".replacingOccurrences(of: " in", with: "")) == "ok gmail.new" && said("webhook") == "ok webhook" && said("a webhook") == "ok webhook", said("Gmail: New email"))
        check("event by chat: one there isn't is answered with what there is", said("Slack: new message").contains("Gmail: New email") && said("gmail").contains("more than one thing"), said("Slack: new message"))
        check("event by chat: an app without a sign-in is said to be one", said("GitHub: New issue").contains("isn't signed in"), said("GitHub: New issue"))
        check("event by chat: what it needs is asked for, and taken by its label", said("RSS: New post").contains("Feed") && said("RSS: New post", ["feed": "https://a.co/rss"]) == "ok rss.post url=https://a.co/rss", said("RSS: New post"))
        var no = c; no.off = true
        check("event by chat: where nothing may start a job, that is said", said("webhook", [:], no).contains("isn't switched on") && said("Gmail: New email", [:], nil).contains("Library, Apps"), said("webhook", [:], no))
        var j = Job(title: "Post", prompt: "Read the mail.", cwd: "/tmp")
        j.employee = Employee(loops: true)
        let both = CoworkerMCP.employee(&j, ["when": "webhook", "schedule": "daily"], catalog: c)
        check("event by chat: not the clock and an event at once", both?.contains("not both") == true, both ?? "-")
        let ok = CoworkerMCP.employee(&j, ["when": "Gmail: New email"], catalog: c)
        check("event by chat: it takes the clock's place", ok == nil && j.trigger?.event == "gmail.new" && j.employee?.loops == false && j.nextRun == nil, ok ?? j.summary)
        _ = CoworkerMCP.employee(&j, ["schedule": "daily", "time": "08:00"], catalog: c)
        check("event by chat: and the clock takes its place again", j.trigger == nil && j.employee?.loops == true && j.nextRun != nil, j.summary)
    }

    private static var apps: Catalog {
        var c = Catalog()
        c.events = [CatalogEvent(id: "gmail.new", name: "New email", app: "gmail", appName: "Gmail", account: "a@b.co"), CatalogEvent(id: "gmail.star", name: "Email starred", app: "gmail", appName: "Gmail", account: "a@b.co"),
                    CatalogEvent(id: "github.issue", name: "New issue", app: "github", appName: "GitHub"),
                    CatalogEvent(id: "rss.post", name: "New post", app: "rss", appName: "RSS", fields: [.init(key: "url", label: "Feed", required: true)], open: true)]
        return c
    }

    /// No form: the first sentence hires, a ready line hires, and the menu changes what starts them.
    private static func hireChecks(_ check: Check) {
        let names = { (t: String) in SiteWatch.inWords(t).map(\.name) }
        check("hire: the addresses in a sentence, and nothing else with a dot", names("Tell me when humanlike.co, or https://a.example/x?y=1 is down (or www.b.gr/book).") == ["humanlike.co", "a.example/x?y=1", "www.b.gr/book"]
              && names("Read server.swift, Node.js 18.2 and README.md at 9.30, e.g. for me@a.com") == [] && names("watch localhost:3000") == ["localhost:3000"], "\(names("Tell me when humanlike.co, or https://a.example/x?y=1 is down (or www.b.gr/book).")) \(names("Read server.swift, Node.js 18.2 and README.md at 9.30, e.g. for me@a.com"))")
        let m = AppModel.shared, fm = FileManager.default, sel = m.selection, desk = HireDesk.shared, jobs = m.jobs, had = Set(m.jobs.jobs.map(\.id)), hands = m.jobs.hands
        let place = fm.temporaryDirectory.appendingPathComponent("cc-hire-" + UUID().uuidString.prefix(8), isDirectory: true)
        try? fm.createDirectory(at: place.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let w = m.workspaces.add(place.path, name: "Hire here")
        let was = Set(m.sessions.sessions.map(\.id))
        jobs.hands = { _, _ in }
        defer {
            jobs.hands = hands
            for j in jobs.jobs where !had.contains(j.id) { jobs.delete(j) }
            m.selection = sel
            for s in m.sessions.sessions where !was.contains(s.id) { m.sessions.delete(s) }
            m.workspaces.remove(w.id)
            try? fm.removeItem(at: place)
        }
        func new() -> [Job] { jobs.jobs.filter { !had.contains($0.id) } }
        desk.open(w)
        guard let s = m.selectedSession, !was.contains(s.id) else { check("hire: an empty chat opens", false, ""); return }
        check("hire: New employee opens an empty chat in the project, and nobody is hired yet", s.cwd == place.path && s.isDraft && desk.hires(s) && new().isEmpty, "")
        desk.open(w)
        check("hire: asked for again, it is the same one", m.selectedSession?.id == s.id, "")
        check("hire: with no known site it offers to find it, and rounds in the morning", HireDesk.lines(s.cwd).map { $0.job == nil } == [true, false, false], "\(HireDesk.lines(s.cwd).map(\.title))")
        desk.first(s, "Tell me when harbor-hire.com is down, and read the logs every morning")
        let j = new().first
        check("hire: the first sentence hires, with the site it names", new().count == 1 && j?.lastSession == s.id && j?.employee?.names == "harbor-hire.com" && s.title == "harbor-hire.com watch" && !desk.hires(s), "\(new().map(\.summary)) \(s.title)")
        check("hire: until it has set itself up, its own chat needs no id for that, and no other chat gets it", CoworkerMCP.unset(s.id.uuidString, jobs.jobs) == j?.id.uuidString && CoworkerMCP.unset(UUID().uuidString, jobs.jobs) == nil && CoworkerMCP.unset(nil, jobs.jobs) == nil, "")
        var set = j ?? Job(title: "", prompt: "", cwd: "")
        _ = CoworkerMCP.employee(&set, ["name": "Harbor"])
        set.lastSession = s.id
        check("hire: after that a call without an id hires somebody else again", CoworkerMCP.unset(s.id.uuidString, [set]) == nil, "")
        let told = desk.outgoing(s, "x")
        check("hire: its agent is told once to set itself up", told.contains("call hire_employee with id \(j?.id.uuidString ?? "?")") && desk.outgoing(s, "x") == "x", told.clipped(200))
        desk.first(s, "And the shop")
        check("hire: the second sentence hires nobody else", new().count == 1, "")
        let plain = m.sessions.start(.claude, cwd: place.path)
        desk.first(plain, "Watch harbor-hire.com")
        check("hire: and in any other new chat a first sentence is just that", new().count == 1, "")

        // The menu.
        guard let id = j?.id else { return }
        func now() -> Job { jobs.jobs.first { $0.id == id }! }
        func all(_ l: [MenuEntry]) -> [(String, String, () -> Void)] { l.flatMap { e -> [(String, String, () -> Void)] in if case .item(let t, let s, _, _, let a) = e { return [(t, s, a)] }; if case .submenu(_, _, let i) = e { return all(i) }; return [] } }
        func on() -> [String] { all(jobs.triggers(jobs.thread(now())!)).filter { $0.1 == "checkmark" }.map(\.0) }
        /// The menu's own line before one in its submenus: both have an Every Hour.
        func pick(_ t: String) {
            let l = jobs.triggers(jobs.thread(now())!), top = l.filter { if case .submenu = $0 { return false }; return true }
            (all(top) + all(l)).first { $0.0 == t }?.2()
        }
        check("menu: what is on has a tick", on() == ["harbor-hire.com Is Down", "Every 5 Minutes"], "\(on())")
        pick("Every Morning at 09:00")
        check("menu: one click adds a round every morning, and the chat says so", on().contains("Every Morning at 09:00") && now().nextRun != nil && s.items.last?.text == "Checks harbor-hire.com every 5 minutes, every day at 09:00", "\(on()) \(s.items.last?.text ?? "")")
        pick("Every Hour")
        check("menu: another time takes its place", !on().contains("Every Morning at 09:00") && now().schedule == .every && now().everyHours == 1, "\(on())")
        pick("Every 15 Minutes")
        pick("harbor-hire.com Is Down")
        check("menu: a click on a tick takes it away", now().employee?.sites.isEmpty == true && now().employee?.everyMinutes == 15 && now().summary == "Every hour", now().summary)
        check("menu: its chat is the same all along", now().lastSession == s.id && s.archivedAt == nil, "")
        m.workspaces.update(w.id) { $0.site = "https://hire-here.com" }
        check("menu: the project's own site is offered", all(jobs.triggers(s)).first?.0 == "hire-here.com Is Down" && all(jobs.triggers(s)).first?.1 == "globe", "\(all(jobs.triggers(s)).map(\.0))")

        // Something outside starts it: other people's words never come into the chat it had.
        m.selection = .session(s.id)
        jobs.change(id) { $0.trigger = JobTrigger(.webhook); $0.employee?.loops = false }
        check("menu: started by a webhook it has a new chat, you are in it, and the old one is in the archive", now().lastSession != s.id && m.selection == .session(now().lastSession!) && s.archivedAt != nil && now().enabled, "\(now().summary)")
        check("menu: the webhook has the tick, and nothing is asked of its agent there", on().contains("Webhook") && jobs.thread(now())!.config.appendSystemPrompt.contains("under Triggers"), "\(on())")
        pick("Webhook")
        check("menu: and a click ends it", now().trigger == nil, "")
        // Asked for in their chat, while the agent there still answers: it finishes first.
        if let old = jobs.thread(now()) {
            m.selection = .session(old.id)
            old.state = .running
            jobs.change(id) { $0.trigger = JobTrigger(.webhook) }
            jobs.leaveLater()
            check("chat: with an agent still answering, its chat stays open until it is done", now().lastSession != old.id && old.archivedAt == nil && m.selection == .session(old.id), "")
            old.state = .idle
            jobs.leaveLater()
            check("chat: then it goes to the archive, and you are in the new one", old.archivedAt != nil && m.selection == .session(now().lastSession!) && jobs.leaving.isEmpty && now().enabled, "")
        }

        // A ready line.
        desk.open(w)
        guard let q = m.selectedSession, let l = HireDesk.lines(q.cwd).first else { return check("hire: a second one", false, "") }
        desk.take(l, q)
        let k = new().last
        check("hire: a click on the first line hires for the project's site, without an agent", l.title == "Tell me when hire-here.com is down, and why" && new().count == 2 && k?.lastSession == q.id && k?.employee?.names == "hire-here.com" && q.items.last?.text == "Hired. Checks hire-here.com every 5 minutes" && q.engine == nil && !q.state.busy, "\(l.title) \(q.items.map(\.text))")
        check("hire: and it isn't offered twice", HireDesk.lines(q.cwd).count == 2, "\(HireDesk.lines(q.cwd).map(\.title))")
    }

    private static func storeChecks(_ check: Check) {
        let m = AppModel.shared, fm = FileManager.default, sel = m.selection, hook = m.postHook
        let root = fm.temporaryDirectory.appendingPathComponent("cc-crew-" + UUID().uuidString.prefix(8), isDirectory: true), place = root.appendingPathComponent("Harbor").path
        try? fm.createDirectory(atPath: place, withIntermediateDirectories: true)
        let w = m.workspaces.add(place, name: "Harbor crew"), was = Set(m.sessions.sessions.map(\.id))
        var sent: [(UUID, String)] = [], said: [String] = []
        m.postHook = { said.append($0) }
        let store = JobStore(root)
        store.hands = { sent.append(($0.id, $1)) }
        defer {
            m.postHook = hook
            m.selection = sel
            for s in m.sessions.sessions where !was.contains(s.id) { m.sessions.delete(s) }
            m.workspaces.remove(w.id)
            try? fm.removeItem(at: root)
        }
        let url = "https://harbor.example", t0 = Date()
        var j = Job(title: "Site watch", prompt: "The booking site.", cwd: place)
        j.employee = Employee(sites: [SiteWatch(url: url)])
        store.upsert(j)
        func now() -> Job { store.jobs.first { $0.id == j.id }! }
        func threads() -> [EmployeeThread] { now().employee!.threads }
        guard let desk = store.thread(now()) else { check("employee: hired, it has a chat", false, ""); return }
        check("employee: hired, it has a chat by its name that stays in the list and knows its job", desk.title == "Site watch" && !desk.isDraft && desk.config.appendSystemPrompt.contains("harbor.example") && desk.config.appendSystemPrompt.contains(j.id.uuidString), desk.config.appendSystemPrompt.clipped(80))
        check("employee: it is its project's", store.employees(in: w).map(\.id) == [j.id] && store.employee(desk)?.id == j.id, "")

        store.siteDown(j.id, url, "HTTP 502", t0)
        guard let t = threads().first, let s = m.sessions.session(t.id) else { check("site down: a thread opens", false, ""); return }
        check("site down: a thread opens under it and is told to find out why, and to change nothing", threads().count == 1 && s.parentId == desk.id && s.title == "harbor.example is down" && sent.count == 1 && sent[0].0 == s.id && sent[0].1.contains("HTTP 502") && sent[0].1.contains("Only read"), "\(threads().count) \(s.title)")
        check("site down: with no tool that writes a file, and not as a chat that keeps going by itself", s.config.disallowedTools.contains("Edit") && s.config.disallowedTools.contains("Write") && !Goals.on(s), s.config.disallowedTools)
        check("site down: you are told, and so is its chat", said == ["harbor.example is down"] && desk.items.last?.text.contains("harbor.example is down since") == true, "\(said)")
        store.siteDown(j.id, url, "HTTP 502", t0.addingTimeInterval(60))
        check("site down: still down is no second thread", threads().count == 1 && sent.count == 1, "")
        check("site down: a thread that is done waits for you", store.waitsForYou(s), "")

        store.siteUp(j.id, url, t0.addingTimeInterval(720))
        check("site up: the thread is over and says after how long", threads()[0].closed != nil && s.items.last?.text == "harbor.example answers again, after 12 minutes" && !store.waitsForYou(s) && said.last == "harbor.example is up again", s.items.last?.text ?? "-")
        store.siteDown(j.id, url, "no answer", t0.addingTimeInterval(1500))
        check("site down: again within half an hour goes on in the same thread", threads().count == 1 && threads()[0].closed == nil && sent.count == 2 && sent[1].0 == s.id && sent[1].1.contains("is down again"), "\(threads().count)")

        // Yours: a chat that knows what was found.
        s.append(TItem(kind: .assistant, text: "The key isn't set."))
        guard let c = store.takeOn(s, fix: false) else { check("thread: opens as a chat", false, ""); return }
        check("thread: Open as Chat makes one of the project's chats that knows what was found", c.parentId == nil && c.cwd == place && c.title == "harbor.example is down" && c.items.contains { $0.text == "The key isn't set." } && (c.recap ?? "").contains("The key isn't set.") && m.selection == .session(c.id), c.title)
        check("thread: with the tools the thread hadn't, and nothing sent yet", c.config.disallowedTools.isEmpty && sent.count == 2, c.config.disallowedTools)
        check("thread: it waits for you no more", !store.waitsForYou(s), "")
        check("thread: Fix It goes on in the same chat, with the repair", store.takeOn(s, fix: true)?.id == c.id && sent.count == 3 && sent[2].0 == c.id && sent[2].1.hasPrefix("Fix this: harbor.example is down."), "\(sent.count)")

        // A round's answer.
        store.found(j.id, "All clear: nothing new.")
        check("round: all clear opens nothing", threads().count == 1, "")
        store.found(j.id, "**Payments fail since Monday.**\n\nThe card form says so.")
        store.found(j.id, "Payments fail since Monday\nStill.")
        check("round: what it finds gets a thread, the same one the next day", threads().count == 2 && threads()[0].what == "Payments fail since Monday" && threads()[0].site == nil, "\(threads().map(\.what))")
        if let p = m.sessions.session(threads()[0].id) { store.closeThread(p); check("round: Done ends it", threads()[0].closed != nil, "") }

        // Changed, paused, let go.
        var k = now()
        k.employee = Employee(sites: SiteWatch.list("b.example, harbor.example"), everyMinutes: 15)
        store.upsert(k)
        check("employee: changed, it keeps its chat, its threads and what it knows", store.thread(now())?.id == desk.id && threads().count == 2 && now().employee?.sites.last?.downSince != nil && desk.config.appendSystemPrompt.contains("b.example"), "")
        k.employee?.sites = SiteWatch.list("b.example")
        store.upsert(k)
        check("employee: a thread about a site it no longer looks at is over", threads().allSatisfy { $0.closed != nil }, "")
        k.provider = .codex
        store.upsert(k)
        check("employee: with another agent it gets a new chat, and the old one is archived", store.thread(now()).map { $0.id != desk.id && $0.provider == .codex } == true && desk.archivedAt != nil, "")
        for (n, u) in ["c1", "c2", "c3", "c4", "c5"].enumerated() {
            store.found(j.id, "Problem \(u)")
            if let p = m.sessions.session(threads()[0].id) { store.closeThread(p) }
            if n == 4 { check("employee: of the threads that are over the newest three stay in the list", threads().prefix(5).filter { m.sessions.session($0.id)?.archivedAt == nil }.count == 3, "") }
        }
        let last = store.thread(now())
        store.delete(now())
        check("employee: let go, its chat is in the archive and not lost", store.jobs.isEmpty && last?.archivedAt != nil && m.sessions.session(last?.id) != nil, "")
    }

    // MARK: a page that goes down

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var failed = 0
            func check(_ what: String, _ ok: Bool, _ detail: String = "") { print((ok ? "PASS  " : "FAIL  ") + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")")); if !ok { failed += 1 } }
            LookShots.offline = true
            try? await Task.sleep(for: .seconds(1.5))
            let m = AppModel.shared, jobs = m.jobs, rounds = SiteRounds.shared, port = 20000 + Int.random(in: 0..<20000), url = "http://127.0.0.1:\(port)"
            let folder = Paths.support.standardizedFileURL.appendingPathComponent("page", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "ok".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
            m.workspaces.add(folder.path, name: "Crew test")
            var sent: [(AgentSession, String)] = [], said: [String] = []
            jobs.hands = { sent.append(($0, $1)) }
            m.postHook = { said.append($0) }
            rounds.again = 300_000_000
            rounds.online = { true }
            func serve() -> Process {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                p.arguments = ["-I", "-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", folder.path]
                (p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
                try? p.run()
                return p
            }
            @MainActor func look(until ok: @MainActor () -> Bool) async { for _ in 0..<40 where !ok() { rounds.round(jobs, only: jobs.jobs.first?.id); try? await Task.sleep(for: .milliseconds(250)) } }

            var server = serve()
            // On a busy Mac Python takes seconds to start: a page that isn't there yet was found down, and that opened a thread.
            for _ in 0..<80 { if (try? await URLSession.shared.data(from: URL(string: url)!)) != nil { break }; try? await Task.sleep(for: .milliseconds(250)) }
            let answer = await tool("hire_employee", ["name": "Site watch", "job": "The test page.", "sites": [url], "check_minutes": 1], cwd: folder.path)
            check("chat: hire_employee answers that somebody is hired", answer.contains("Hired “Site watch”"), answer.clipped(300))
            jobs.processInbox()
            guard let id = jobs.jobs.first?.id, let desk = jobs.thread(jobs.jobs[0]) else { check("chat: and there they are, with a chat", false); server.terminate(); exit(1) }
            @MainActor func e() -> Employee { jobs.jobs.first { $0.id == id }?.employee ?? Employee() }
            check("chat: and there they are, with a chat", desk.title == "Site watch" && e().sites.map(\.url) == [url])
            await look { rounds.looks[url]?.up == true }
            check("page up: nothing opens", rounds.looks[url]?.up == true && e().threads.isEmpty && sent.isEmpty, "\(String(describing: rounds.looks[url])) \(e().threads.map(\.what)) \(sent.count)")

            let curl = rounds.ask
            var asked = 0
            rounds.ask = { asked += 1; return await curl($0) }
            rounds.restarting = { true }
            rounds.round(jobs, only: id); try? await Task.sleep(for: .milliseconds(300))
            check("an app that restarts once more for an update looks at nothing", asked == 0)
            rounds.restarting = { false }
            rounds.round(jobs, only: id); try? await Task.sleep(for: .milliseconds(500))
            check("and one that stays does", asked > 0)
            rounds.ask = curl

            server.terminate(); server.waitUntilExit()
            await look { !sent.isEmpty }
            check("page gone: one thread opens and its agent is asked why", e().threads.count == 1 && sent.count == 1 && sent.first?.0.parentId == desk.id && sent.first?.1.contains("refuses the connection") == true, "\(e().threads.count) \(sent.first?.1.clipped(160) ?? "-")")
            check("page gone: you are told", said.contains("127.0.0.1:\(port) is down"), "\(said)")
            for _ in 0..<4 { rounds.round(jobs, only: id); try? await Task.sleep(for: .milliseconds(300)) }
            check("page gone: looked at again and again it stays one thread", e().threads.count == 1 && sent.count == 1)
            let list = await tool("list_jobs", [:], cwd: folder.path)
            check("chat: list_jobs says who is there and what is down", list.contains("an employee in Crew test") && list.contains("is down since"), list.clipped(300))

            server = serve()
            await look { e().open.isEmpty }
            check("page back: the thread is over, and you are told", e().open.isEmpty && e().sites[0].downSince == nil && said.last?.hasSuffix("is up again") == true, "\(said)")
            let more = await tool("hire_employee", ["id": id.uuidString, "schedule": "daily", "time": "08:00"], cwd: folder.path)
            jobs.processInbox()
            check("chat: with the id it is changed, not hired twice", more.contains("Changed") && jobs.jobs.count == 1 && e().loops && e().sites.map(\.url) == [url] && jobs.thread(jobs.jobs[0])?.id == desk.id, more.clipped(200))
            server.terminate()
            print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }

    // MARK: with a real agent

    /// `--crew-live`: a made-up booking page that breaks (a wrong key in its settings). A real agent on Haiku finds out why and changes
    /// nothing; Fix It repairs it; the next look sees the page back.
    static func live() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var failed = 0
            func check(_ what: String, _ ok: Bool, _ detail: String = "") { print((ok ? "PASS  " : "FAIL  ") + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")")); if !ok { failed += 1 } }
            let m = AppModel.shared, jobs = m.jobs, rounds = SiteRounds.shared, port = 20000 + Int.random(in: 0..<20000), url = "http://127.0.0.1:\(port)"
            await m.accounts.refresh()
            await m.usage.refreshAll()
            let folder = Paths.support.standardizedFileURL.appendingPathComponent("booking", isDirectory: true), settings = folder.appendingPathComponent("settings.json")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            func write(_ name: String, _ text: String) { try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
            write("README.md", "# Booking page\n\n`server.py` serves the page on \(url). It reads `settings.json` at every request. Its log is `server.log`.\n")
            write("settings.json", "{\n  \"name\": \"Harbor\",\n  \"opening_hour\": \"09:00\"\n}\n")
            write("server.py", """
            import json, os, sys, traceback
            from http.server import BaseHTTPRequestHandler, HTTPServer
            HERE = os.path.dirname(os.path.abspath(__file__))
            class Page(BaseHTTPRequestHandler):
                def do_GET(self):
                    try:
                        with open(os.path.join(HERE, "settings.json")) as f:
                            s = json.load(f)
                        body, code = f"<h1>{s['name']}</h1><p>Open from {s['opening_hours']}</p>", 200
                    except Exception:
                        with open(os.path.join(HERE, "server.log"), "a") as f:
                            f.write(traceback.format_exc())
                        body, code = "Internal Server Error", 500
                    self.send_response(code)
                    self.end_headers()
                    self.wfile.write(body.encode())
                def log_message(self, *a):
                    pass
            HTTPServer(("127.0.0.1", int(sys.argv[1])), Page).serve_forever()
            """)
            let was = try? Data(contentsOf: settings), server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-I", folder.appendingPathComponent("server.py").path, String(port)]
            (server.standardOutput, server.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
            try? server.run()
            m.workspaces.add(folder.path, name: "Booking")
            var j = Job(title: "Site watch", prompt: "The booking page.", cwd: folder.path)
            (j.model, j.employee) = (ModelCatalog.haiku, Employee(sites: [SiteWatch(url: url)]))
            jobs.upsert(j)
            rounds.again = 500_000_000
            try? await Task.sleep(for: .seconds(1))
            await rounds.look(url, jobs)
            let e = { jobs.jobs.first?.employee ?? Employee() }
            guard let t = e().threads.first, let s = m.sessions.session(t.id) else { check("live: the broken page opens a thread", false, "\(String(describing: rounds.looks[url]))"); server.terminate(); exit(1) }
            check("live: the broken page opens a thread", e().sites[0].why == "HTTP 500", e().sites[0].why ?? "-")
            await SelfTest.waitIdle(s, seconds: 200)
            let answer = s.items.last { $0.kind == .assistant }?.text ?? ""
            print("--- it says\n" + answer + "\n---")
            check("live: the agent found the wrong key", answer.contains("opening_hour"), answer.clipped(200))
            check("live: and changed nothing", (try? Data(contentsOf: settings)) == was)
            check("live: the thread waits for you", jobs.waitsForYou(s), "\(s.state)")
            guard let c = jobs.takeOn(s, fix: true) else { check("live: Fix It opens a chat", false); server.terminate(); exit(1) }
            try? await Task.sleep(for: .seconds(2))
            await SelfTest.waitIdle(c, seconds: 200)
            print("--- the repair says\n" + (c.items.last { $0.kind == .assistant }?.text ?? "") + "\n---")
            await rounds.look(url, jobs)
            check("live: Fix It repaired it, and the next look sees the page back", rounds.looks[url]?.up == true && e().open.isEmpty, "\(String(describing: rounds.looks[url])) \(c.state)")
            server.terminate()
            for x in m.sessions.sessions { x.engine?.stop() }
            print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
            try? await Task.sleep(for: .seconds(1))
            exit(failed == 0 ? 0 : 1)
        }
    }

    /// `--crew-hire`: no form, a real agent. One sentence in an empty chat hires somebody, who gives themselves a name, the site and the
    /// times; a second one changes the times; and a site named nowhere is found in the project's files.
    static func hired() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var failed = 0
            func check(_ what: String, _ ok: Bool, _ detail: String = "") { print((ok ? "PASS  " : "FAIL  ") + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")")); if !ok { failed += 1 } }
            let m = AppModel.shared, jobs = m.jobs
            await m.accounts.refresh()
            await m.usage.refreshAll()
            SiteRounds.shared.ask = { _ in .init(status: 200) }
            let folder = Paths.support.standardizedFileURL.appendingPathComponent("shop", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? #"{ "name": "harbor-shop", "homepage": "https://shop.harbor-demo.com" }"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
            let w = m.workspaces.add(folder.path, name: "Shop")
            @MainActor func hire(_ words: String) async -> (AgentSession, Job?) {
                HireDesk.shared.open(w)
                let s = m.selectedSession!
                s.config.model = ModelCatalog.haiku
                await m.sessions.send(s, words)
                try? await Task.sleep(for: .seconds(1))
                await SelfTest.waitIdle(s, seconds: 90)
                for i in s.items where i.kind == .tool { print("tool: \(i.text.clipped(80)) \(i.meta.filter { ["input", "output", "result", "name"].contains($0.key) }.map { $0.key + "=" + $0.value.clipped(500) })") }
                let box = (try? FileManager.default.contentsOfDirectory(atPath: CoworkerMCP.inbox.path)) ?? []
                print("inbox: \(box)  jobs: \(jobs.jobs.map { $0.id.uuidString.prefix(8) + " " + $0.title })")
                jobs.processInbox()
                return (s, jobs.employee(s))
            }
            let (s, a) = await hire("Tell me when harbor-demo.com is down, and look at its reviews on weekdays at half past eight")
            print("--- it says\n" + (s.items.last { $0.kind == .assistant }?.text ?? "") + "\n--- " + (a.map { $0.title + ": " + $0.summary } ?? "nobody"))
            check("live: one sentence hires somebody with that site and those times", a?.employee?.names == "harbor-demo.com" && a?.employee?.loops == true && a?.schedule == .weekdays && a?.hour == 8 && a?.minute == 30, a?.summary ?? "-")
            check("live: with a name of its own", a.map { $0.title != "harbor-demo.com watch" && $0.title.split(separator: " ").count <= 3 } == true && s.title == a?.title, a?.title ?? "-")
            check("live: and it answers in a line", (s.items.last { $0.kind == .assistant }?.text.count ?? 999) < 400)
            await m.sessions.send(s, "Make that every day at 7 instead")
            try? await Task.sleep(for: .seconds(1))
            await SelfTest.waitIdle(s, seconds: 90)
            jobs.processInbox()
            let b = jobs.employee(s)
            check("live: a second sentence changes the times and nothing else", b?.schedule == .daily && b?.hour == 7 && b?.minute == 0 && b?.employee?.names == "harbor-demo.com" && b?.title == a?.title && jobs.jobs.count == 1, b?.summary ?? "-")
            let (t, c) = await hire("Tell me when this project's site is down, and why.")
            print("--- it says\n" + (t.items.last { $0.kind == .assistant }?.text ?? "") + "\n--- " + (c.map { $0.title + ": " + $0.summary } ?? "nobody"))
            check("live: a site named nowhere is found in the project", c?.employee?.names == "shop.harbor-demo.com" && c?.employee?.loops == false && jobs.jobs.count == 2, c?.summary ?? "-")
            for x in m.sessions.sessions { x.engine?.stop() }
            print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
            try? await Task.sleep(for: .seconds(1))
            exit(failed == 0 ? 0 : 1)
        }
    }

    /// One call to the app's own server, as an agent makes it: the same binary, on its input and output.
    private static func tool(_ name: String, _ args: JSON, cwd: String) async -> String {
        guard let exe = Bundle.main.executablePath else { return "no binary" }
        let lines: [JSON] = [["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [:] as JSON, "clientInfo": ["name": "crew-test", "version": "1"]] as JSON],
                             ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": name, "arguments": args] as JSON]]
        let said = lines.map { JSONText.encode($0) }.joined(separator: "\n") + "\n", support = Paths.support.path
        return await Task.detached {
            let p = Process(), i = Pipe(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = [CoworkerMCP.flag]
            p.environment = ProcessInfo.processInfo.environment.merging(["COWORKER_CWD": cwd, "COWORKER_CODE_SUPPORT": support]) { $1 }
            (p.standardInput, p.standardOutput, p.standardError) = (i, o, FileHandle.nullDevice)
            guard (try? p.run()) != nil else { return "didn't start" }
            i.fileHandleForWriting.write(Data(said.utf8))
            try? i.fileHandleForWriting.close()
            let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            let last = out.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? JSON }.first { ($0["id"] as? Int) == 2 }
            return (((last?["result"] as? JSON)?["content"] as? [JSON])?.first?["text"] as? String) ?? out
        }.value
    }
}
