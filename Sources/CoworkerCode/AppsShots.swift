import SwiftUI
import AppKit

/// The pictures of the apps, and of jobs that something outside starts (--look-shots DIR apps). The list is our server's own
/// when the test's copy of it runs (tests/triggers/run.sh pictures DIR), else a short made-up one. The accounts are made up.
/// LOOK_ONLY=job,apps-none: only the pages whose names begin so.
@MainActor
enum AppsShots {
    private static var real: Catalog?

    static func load() async {
        let store = Integrations.shared
        if ProcessInfo.processInfo.environment["COWORKER_CODE_HUMANLIKE"] != nil {
            LookShots.offline = false
            await store.refresh()
            for _ in 0..<80 where store.marks.count < 65 { try? await Task.sleep(for: .milliseconds(100)) }
            LookShots.offline = true
        }
        real = store.catalog ?? Catalog.read(IntegrationTests.answer())
        print("apps: \(real?.apps.count ?? 0), logos: \(store.marks.count)")
    }

    private static let who = ["gmail": "alex@harbor.example", "google-calendar": "alex@harbor.example", "google-drive": "alex@harbor.example", "linear": "Harbor", "github": "harbor-app", "slack": "Harbor", "notion": "Harbor"]

    /// The list with these apps on, `waiting` without an account.
    private static func list(_ on: [String], waiting: [String] = [], accounts: [String] = Array(who.keys), at: Date = Date(), mine: Bool = true, shared: Bool = false, noJobs: String? = nil) -> Catalog? {
        guard var c = real else { return nil }
        for i in c.apps.indices {
            let a = c.apps[i]
            c.apps[i].on = (on + waiting).contains(a.id)
            c.apps[i].accounts = !waiting.contains(a.id) && accounts.contains(a.id) ? [who[a.id] ?? "Harbor"] : []
        }
        for i in c.events.indices { c.events[i].account = c.events[i].open || waiting.contains(c.events[i].app) || !accounts.contains(c.events[i].app) ? nil : who[c.events[i].app] ?? "Harbor" }
        (c.at, c.canChange, c.server) = (at, mine, "Sam's server")
        (c.shared, c.page, c.noJobs, c.yours) = (shared, c.origin + "/coworker/dashboard/mcps/1/apps", noJobs, true)
        return c
    }

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared, store = Integrations.shared, line = MacLine.shared
        let some = ["gmail", "google-calendar", "linear", "github"]
        func page(_ name: String, size: NSSize = NSSize(width: 1240, height: 860), wait: Double = 0.9, sheet: Bool = false, _ show: @escaping () -> Void) -> Page {
            Page(name: name, size: size, wait: wait + (sheet ? 1.0 : 0.4), window: sheet ? { main?.attachedSheet } : nil) {
                (AppsList.typed, AppRow.under, AppsSetup.typed, StartedRow.opened, JobRow.openRuns, FitsScreen.screen) = ("", "", "", false, false, nil)
                (m.fullArtifact, m.fullScreen, m.jobs.broken) = (nil, false, nil)
                if let was = signedIn { _ = m.accounts.setForTests(was); signedIn = nil }
                store.demo(list(some, waiting: ["notion"]))
                line.demo(.open)
                JobMail.shared.demo([:])
                m.selection = .accounts         // a page and a sheet that begin anew
                if let s = pageRun { m.sessions.delete(s); pageRun = nil }
                after(0.35, show)
            }
        }
        /// A new job's form with this in it.
        func form(_ name: String, _ t: JobTrigger?, _ change: @escaping (inout Job) -> Void = { _ in }, then: @escaping (Job) -> Void = { _ in }) -> Page {
            page(name, size: NSSize(width: 1240, height: 940), sheet: true) {
                var j = Job(title: "", prompt: "", cwd: LookDemo.harbor.path)
                j.trigger = t
                change(&j)
                JobTrigger.asked = j
                (m.jobsFilter, m.selection, m.newJobRequested) = (nil, .jobs, true)
                then(j)
            }
        }
        func on(_ id: String) -> JobTrigger { real?.event(id).map { JobTrigger($0) } ?? JobTrigger(.event) }
        let invoices = "Put the amount, the date and who it is from into invoices.csv. Tell me if something looks off."
        let address = "https://api.humanlike.co/coworker/mac/hook/Zm9yLXRoZS1waWN0dXJlcy1vbmx5LW5vdC1yZWFs/bm90LWEtcmVhbC1hZGRyZXNz"
        let link = "https://api.humanlike.co/mcp/s/for-the-pictures?key=not-a-real-one"

        let all: [Page] = [
            page("apps") { m.selection = .apps },
            page("apps-hover") { AppRow.under = "gmail"; m.selection = .apps },
            page("apps-search") { AppsList.typed = "google"; m.selection = .apps },
            page("apps-none") { store.demo(list([])); m.selection = .apps },
            page("apps-offline") { store.demo(list(some, at: Date().addingTimeInterval(-7300)), old: true); m.selection = .apps },
            page("apps-problem") { store.demo(list(some, waiting: ["notion"]), busy: ["google-drive"], signingIn: "notion", problem: "Slack: Humanlike didn't answer in 45 s."); m.selection = .apps },
            page("apps-setup") { store.demo(nil, there: false); m.selection = .apps },
            page("apps-setup-link") { AppsSetup.typed = link; store.demo(nil, there: false); m.selection = .apps },
            page("apps-setup-no-key") { AppsSetup.typed = link.components(separatedBy: "?")[0]; store.demo(nil, there: false); m.selection = .apps },
            page("apps-teammate") {
                var c = list(some, mine: false)
                if let i = c?.apps.firstIndex(where: { $0.id == "gmail" }) { (c!.apps[i].accounts, c!.apps[i].unseen) = ([], true) }
                store.demo(c)
                m.selection = .apps
            },
            page("apps-link-stopped") { store.demo(list(some, at: Date().addingTimeInterval(-90_000)), old: true, shut: true); m.selection = .apps },
            page("apps-other-owner") { store.demo(list(some, mine: false)); m.selection = .apps },
            page("apps-shared") { store.demo(list(some, shared: true)); m.selection = .apps },
            page("apps-narrow", size: NSSize(width: 960, height: 700)) { m.selection = .apps; m.openDock(.tasks) },
            page("apps-full", size: NSSize(width: 1240, height: 800)) { Look.shared.bar = .full; m.selection = .apps },
            page("jobs-first") { m.jobs.jobs = []; made = nil; m.selection = .jobs },
            page("jobs") { jobs(); JobRow.openRuns = true; m.selection = .jobs },
            page("jobs-states") {
                let j = jobs()
                line.demo(.open, answers: [j.build: .init(ok: false, error: "Connect GitHub first.", needsAccount: "github")], untold: [.webhook: "Not switched on yet"])
                JobMail.shared.demo([j.mail: 3], lost: [j.mail: 23])
                m.selection = .jobs
                JobRow.openRuns = false
            },
            page("jobs-trouble") {
                let j = jobs()
                line.demo(.open, hooks: [j.hook: .init(address: address, signed: "stripe", last: Date().addingTimeInterval(-9000), refused: Date().addingTimeInterval(-260))],
                          answers: [j.build: .init(ok: true, trouble: "GitHub can't find what this job watches. Check the job's fields.")])
                JobMail.shared.demo([j.mail: 3])
                signedIn = m.accounts.accounts
                _ = m.accounts.setForTests([])
                m.selection = .jobs
            },
            page("jobs-damaged") { jobs(); line.demo(.off(MacLine.unseen)); m.jobs.broken = URL(fileURLWithPath: LookDemo.harbor.path + "/jobs-broken.json"); m.selection = .jobs },
            page("run-page") { m.selection = .session(paged()) },
            page("run") { let j = jobs(); m.selection = m.jobs.jobs.first { $0.id == j.mail }?.lastSession.map { .session($0) } },
            page("run-open") { let j = jobs(); StartedRow.opened = true; m.selection = m.jobs.jobs.first { $0.id == j.mail }?.lastSession.map { .session($0) } },
            form("job-time", nil),
            form("job-pick", JobTrigger(.event)),
            form("job-mail", on("gmail_email_received"), { $0.title = "Invoices"; $0.prompt = invoices; $0.trigger?.fields = ["emailFilterFrom": "billing@"] }),
            form("job-build", on("github_ci_failed"), { $0.title = "Failed checks"; $0.prompt = "Find out why it failed and fix it on a branch of its own."; $0.trigger?.may = .edits }) { _ in store.demo(list(["gmail"], accounts: ["gmail"])) },
            form("job-more", on("gmail_email_received"), { $0.title = "Invoices"; $0.prompt = invoices; $0.maxRuns = 5 }),
            form("job-webhook", JobTrigger(.webhook), { $0.title = "New sign-ups"; $0.prompt = "Say in one line who signed up and where they came from." }) {
                line.demo(.open, hooks: [$0.id: .init(address: address)], tests: [$0.id: .arrived(0.6)])
            },
            form("job-webhook-signed", JobTrigger(.webhook), { $0.title = "Payments"; $0.prompt = "Thank them in a draft."; $0.trigger?.may = .read }) { line.demo(.open, hooks: [$0.id: .init(address: address, signed: "stripe")]) },
            form("job-webhook-unsigned", JobTrigger(.webhook), { $0.title = "Payments"; $0.prompt = "Thank them in a draft." }) {
                line.demo(.open, hooks: [$0.id: .init(address: address)], untold: [.webhook: "Humanlike can't be reached"], orders: [$0.id: ["sign": ["kind": "stripe", "secret": "made-up"] as JSON]])
            },
            form("job-webhook-new", JobTrigger(.webhook)) { _ in line.demo(.connecting) },
            form("job-no-answer", real?.events.first { e in e.open == false && real?.app(e.app) == nil }.map { JobTrigger($0) }, { $0.title = "Questions"; $0.prompt = "Draft an answer for me." }) { j in
                guard var c = list(some), let app = j.trigger?.app else { return }
                for i in c.events.indices where c.events[i].app == app { c.events[i].account = "Harbor" }
                store.demo(c)
            },
            form("job-off", JobTrigger(.event)) { _ in if var c = list(some) { c.off = true; store.demo(c) } },
            form("job-setup", JobTrigger(.event)) { _ in store.demo(nil, there: false) },
            form("job-team", JobTrigger(.event)) { _ in store.demo(list(some, shared: true, noJobs: "Your team can change this Humanlike server and could read what starts your jobs.")) },
            form("job-small-screen", on("gmail_email_received"), { $0.title = "Invoices"; $0.prompt = invoices; $0.maxRuns = 5; $0.condition = "An invoice over €1,000 came in" }) { _ in FitsScreen.screen = 760 },
        ]
        let only = (ProcessInfo.processInfo.environment["LOOK_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all : all.filter { p in only.contains { p.name.hasPrefix($0) } }
    }

    private static func after(_ s: Double, _ run: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated(run) } }
    private static var main: NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 && !($0 is NSPanel) && $0.sheetParent == nil } }

    /// The accounts of the pictures, while a page is without.
    private static var signedIn: [Account]?

    // MARK: jobs with runs

    private static func start(_ s: AgentSession, by t: JobTrigger) {
        let o = Outside(may: t.may)
        (s.config.outside, s.config.permissionMode) = (o, o.mode)
    }

    private static var pageRun: AgentSession?
    /// A run whose answer names a page, a remote desktop and a link.
    private static func paged() -> UUID {
        let s = AppModel.shared.sessions.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "demo-claude", title: "Failed checks"), page = LookDemo.harbor.path + "/report.html"
        try? "<!doctype html><h1>Report</h1>".write(toFile: page, atomically: true, encoding: .utf8)
        s.engineId = "demo-" + s.id.uuidString
        start(s, by: JobTrigger(.event))
        pageRun = s
        var n = TItem.note("Started by GitHub: A check fails"), end = TItem(kind: .result)
        n.meta = ["started": "event", "app": "github", "what": "GitHub: A check fails", "title": "harbor/app: build failed on main", "said": "The build failed on main."]
        end.meta["duration"] = "38"
        s.items = [TItem(kind: .user, text: "Find out why it failed. Put what you found on a page."), n, TItem(kind: .assistant, text: #"""
        **A file is missing from the build**: `menu.json` was renamed yesterday, and one import still has the old name.

        <artifact path="\#(page)"/>

        <artifact kind="desktop" url="http://203.0.113.7:6080/vnc.html"/>

        The full log is on [the build's page](https://ci.example/harbor/app/runs/311).
        """#), end]
        return s.id
    }

    private static var made: (mail: UUID, hook: UUID, build: UUID)?

    @discardableResult
    private static func jobs() -> (mail: UUID, hook: UUID, build: UUID) {
        if let made { return made }
        let m = AppModel.shared
        func job(_ title: String, _ prompt: String, _ t: JobTrigger?, _ runs: [(ago: Double, title: String, said: String, count: Int, answer: String)] = [], _ change: (inout Job) -> Void = { _ in }) -> Job {
            var j = Job(title: title, prompt: prompt, cwd: LookDemo.harbor.path)
            j.trigger = t
            change(&j)
            guard !runs.isEmpty else { return j }
            let s = m.sessions.create(provider: .claude, cwd: j.cwd, accountId: "demo-claude", title: title)
            s.engineId = "demo-" + s.id.uuidString
            if let t { start(s, by: t) }
            var rows = [TItem(kind: .user, text: prompt)]
            for r in runs {
                let at = Date().addingTimeInterval(-r.ago)
                var n = TItem.note("Started by \(t?.name ?? "") · " + JobStore.stamp(at)), a = TItem(kind: .assistant, text: r.answer), e = TItem(kind: .result)
                n.meta = ["started": t?.kind.rawValue ?? "you", "what": t?.name ?? "", "title": r.title, "said": r.said]
                n.meta["app"] = t?.app
                if r.count > 1 { n.meta["count"] = "\(r.count)" }
                e.meta["duration"] = "21"
                (n.at, a.at, e.at) = (at, at.addingTimeInterval(20), at.addingTimeInterval(21))
                rows += [n, a, e]
            }
            rows[0].at = Date().addingTimeInterval(-(runs.first?.ago ?? 0) - 1)
            s.items = rows
            (j.lastSession, j.runCount, j.lastRun) = (s.id, runs.count, Date().addingTimeInterval(-(runs.last?.ago ?? 0)))
            return j
        }
        func on(_ id: String) -> JobTrigger { real?.event(id).map { JobTrigger($0) } ?? JobTrigger(.event) }
        var mail = on("gmail_email_received"), build = on("github_ci_failed")
        mail.fields = ["emailFilterFrom": "billing@"]
        build.fields = ["repo": "harbor/app"]
        build.may = .edits
        let list = [
            job("Invoices", "Put the amount, the date and who it is from into invoices.csv. Tell me if something looks off.", mail, [
                (93_000, "Your November invoice", "From: billing@northwind.example\nYour November invoice\n\nHello Alex, your invoice for November is attached. The total is €48.00.", 1, "All clear: Northwind, €48.00, added."),
                (9_400, "Invoice 2026-1187", "From: billing@papertrail.example\nInvoice 2026-1187\n\nThe total for December is €1,240.00. Please pay to the new account below.", 3,
                 "**Papertrail asks for €1,240.00**, ten times the last one, and names a new bank account. I'd call them before paying.\n\nThe other two are added: Northwind €48.00 and Lumen €19.00."),
            ]),
            job("New sign-ups", "Say in one line who signed up and where they came from.", JobTrigger(.webhook), [(3_100, "New sign-up", "{\n  \"event\": \"New sign-up\",\n  \"plan\": \"Team\"\n}", 1, "All clear: a restaurant in Lyon, on the Team plan, from the spring newsletter.")]),
            job("Failed checks", "Find out why it failed and fix it on a branch of its own.", build),
            job("Morning review", "Review yesterday's commits. What needs me first?", nil) { ($0.schedule, $0.hour, $0.minute) = (.weekdays, 8, 30) },
        ]
        m.jobs.jobs = list
        for i in m.jobs.jobs.indices { m.jobs.jobs[i].refreshNext(Date()) }
        made = (list[0].id, list[1].id, list[2].id)
        return made!
    }
}
