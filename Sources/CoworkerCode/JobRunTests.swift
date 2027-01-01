import Foundation

/// Checks of a job's runs in its chat (Jobs.swift, JobTriggers.swift; run with --units): one that was stopped and goes on, one whose
/// folder is gone, and what a change of the job does to its chat. No agent is started.
@MainActor
enum JobRunTests {
    typealias Check = (String, Bool, String) -> Void

    static func unitChecks(_ check: Check) {
        // A second copy of the app beside the open one writes nothing.
        guard Lifecycle.ownsData else { return }
        let fm = FileManager.default, m = AppModel.shared, mail = JobMail.shared
        let root = fm.temporaryDirectory.appendingPathComponent("cc-job-runs-" + UUID().uuidString.prefix(8), isDirectory: true)
        let place = root.appendingPathComponent("Harbor", isDirectory: true).path, other = root.appendingPathComponent("Atlas", isDirectory: true).path
        for p in [place, other] { try? fm.createDirectory(atPath: p, withIntermediateDirectories: true) }
        var chats: [AgentSession] = [], ids: [UUID] = []
        defer {
            for s in chats { SleepGuard.shared.markPaused(s); _ = SleepGuard.shared.takePaused(s.id); m.sessions.delete(s) }
            for id in ids { mail.forget(id) }
            try? fm.removeItem(at: root)
        }
        let store = JobStore(root)
        /// A job with a chat that has had a run.
        func made(_ trigger: JobTrigger?, _ change: (inout Job) -> Void = { _ in }) -> (Job, AgentSession) {
            let s = m.sessions.create(provider: .claude, cwd: place, title: "Invoices")
            var j = Job(title: "Invoices", prompt: "Read it.", cwd: place)
            (j.trigger, j.lastSession, j.model) = (trigger, s.id, "claude-haiku-5-5")
            if trigger != nil { s.config.outside = Outside(may: .edits) }
            change(&j)
            chats.append(s); ids.append(j.id)
            store.upsert(j)
            return (now(j), s)
        }
        func now(_ j: Job) -> Job { store.jobs.first { $0.id == j.id }! }
        func event(_ n: Int, _ j: Job) -> OutsideEvent {
            OutsideEvent(["n": n, "id": "\(n)-abc", "job": j.id.uuidString.lowercased(), "source": "webhook", "title": "Call", "text": "{}", "at": "2026-12-24T14:05:00.000Z"])!
        }
        /// Its first run was stopped in the middle, as by sleep: the turn ends in the chat all the same.
        func stopped(_ j: Job, _ s: AgentSession) {
            if let i = store.jobs.firstIndex(where: { $0.id == j.id }) { (store.jobs[i].inFlight, store.jobs[i].inFlightSince) = ("main", Date().addingTimeInterval(-600)) }
            s.items = [.note("Scheduled run · today"), TItem(kind: .result)]
            s.state = .idle
            SleepGuard.shared.markPaused(s)
        }

        let (hook, chat) = made(JobTrigger(.webhook)) { ($0.condition, $0.once) = ("the invoice is paid", true) }
        stopped(hook, chat)
        _ = mail.keep(event(1, hook))
        store.checkFinished(now(hook), Date())
        store.startWaiting(now(hook))
        check("runs: one that sleep stopped isn't over, and nothing takes its place", now(hook).inFlight == "main" && now(hook).endReason == nil && mail.waits[hook.id] == 1 && chat.netPaused && chat.items.count == 2,
              "\(now(hook).inFlight ?? "-") \(mail.waits[hook.id] ?? 0) \(chat.items.count)")
        let (daily, day) = made(nil)
        stopped(daily, day)
        store.run(now(daily))
        check("runs: nor does the clock's next one", now(daily).inFlight == "main" && day.netPaused && day.items.last?.text.contains("skipped") == true, day.items.last?.text ?? "-")
        chat.netPaused = false
        _ = SleepGuard.shared.takePaused(chat.id)
        store.checkFinished(now(hook), Date())
        check("runs: it is over once it doesn't go on", now(hook).inFlight == nil, now(hook).inFlight ?? "-")
        chat.state = .idle
        let free = !store.atWork(chat)
        CloudHandoff.shared.leaving.insert(chat.id)
        check("runs: one that went on in the cloud isn't over either", free && store.atWork(chat), "\(free)")
        CloudHandoff.shared.leaving.remove(chat.id)

        // The folder.
        let (lost, lostChat) = made(JobTrigger(.webhook))
        _ = mail.keep(event(2, lost))
        try? fm.moveItem(atPath: place, toPath: place + " moved")
        store.startWaiting(now(lost))
        check("runs: without its folder what comes in stays, and the job says why", store.stuck(now(lost)) == "Its folder is gone" && mail.waits[lost.id] == 1 && now(lost).inFlight == nil && lostChat.items.isEmpty, store.stuck(now(lost)) ?? "-")
        // Run Now, for a job that has only one run.
        let (only, onlyChat) = made(JobTrigger(.webhook)) { $0.once = true }
        _ = mail.keep(event(4, only))
        for _ in 1...2 { store.run(now(only)) }
        store.checkFinished(now(only), Date())
        check("runs: Run Now without the folder starts nothing, uses nothing up, and says why once", now(only).runCount == nil && now(only).inFlight == nil && !now(only).isFinished && mail.waits[only.id] == 1
              && onlyChat.items.map(\.text) == [JobStore.noPlace], "\(now(only).runCount ?? 0) \(mail.waits[only.id] ?? 0) \(onlyChat.items.map(\.text))")
        try? fm.moveItem(atPath: place + " moved", toPath: place)
        check("runs: with it back they start", store.hasPlace(now(lost)), "")

        // A change of the job.
        var j = now(lost)
        let before = lostChat.config.model
        j.model = "claude-sonnet-5-6"
        store.upsert(j)
        check("jobs: another model counts in the chat it has", now(j).lastSession == lostChat.id && before != j.model && lostChat.config.model == j.model, before + " " + lostChat.config.model)
        _ = mail.took(j.id, mail.waiting(j.id)); _ = mail.keep(event(3, j))
        j = now(j); j.title = "Bills"
        store.upsert(j)
        let kept = mail.waits[j.id] == 1 && mail.last(j.id).count == 1
        var t = JobTrigger(.event)
        (t.event, t.app) = ("gmail_email_received", "gmail")
        j = now(j); j.trigger = t
        store.upsert(j)
        check("jobs: what waited for the old event starts nothing of the new one", kept && mail.waits[j.id] == nil && mail.last(j.id).isEmpty, "\(kept) \(mail.waits[j.id] ?? 0) \(mail.last(j.id).count)")
        // Changed while a run goes on in the chat it has.
        func during(_ trigger: JobTrigger?, _ set: @escaping (inout Job) -> Void, change: (inout Job) -> Void) -> (Job, AgentSession) {
            let (j, s) = made(trigger, set)
            if let i = store.jobs.firstIndex(where: { $0.id == j.id }) { set(&store.jobs[i]); (store.jobs[i].inFlight, store.jobs[i].inFlightSince) = ("main", Date()) }
            s.items = [.note("Scheduled run · today")]
            s.state = .running
            var edited = now(j)
            change(&edited)
            store.upsert(edited)
            store.checkFinished(now(j), Date())
            return (now(j), s)
        }
        func ends(_ j: Job, _ s: AgentSession, _ said: String) -> Job {
            s.items += [TItem(kind: .assistant, text: said), TItem(kind: .result)]
            s.state = .idle
            store.checkFinished(now(j), Date())
            return now(j)
        }
        var (moved, old) = during(nil, { $0.runCount = 1 }) { $0.cwd = other }
        let going = moved.inFlight == "main" && moved.lastSession == old.id && moved.cwd == other
        moved = ends(moved, old, "All clear: nothing new")
        check("jobs: moved to another folder during a run, that one ends where it is, and the next begins a chat there", going && moved.lastSession == nil && moved.moves == nil && moved.inFlight == nil && (moved.nextRun ?? .distantPast) > Date(), "\(going) \(moved.nextRun as Any)")
        (moved, old) = during(nil, { ($0.condition, $0.maxRuns, $0.runCount, $0.onTimeout) = ("They answered", 7, 7, JobStep(prompt: "Ask again")) }) { $0.provider = .codex }
        let early = moved.queue
        moved = ends(moved, old, "They did.\nOutcome: met")
        check("jobs: how its last run went still counts", early == nil && moved.endReason == "met" && moved.queue == nil && moved.lastOutcome == .met, "\(moved.endReason ?? "-") \(moved.queue as Any)")
        (moved, old) = during(nil, { ($0.once, $0.runCount, $0.then) = (true, 1, [JobStep(prompt: "Write the mail")]) }) { $0.cwd = other }
        let tooSoon = moved.queue != nil || moved.endReason != nil
        moved = ends(moved, old, "Here is what I found")
        check("jobs: and what comes after it waits for its end", !tooSoon && moved.queue?.map(\.kind) == ["then 1"] && moved.lastSession == nil, "\(tooSoon) \(moved.queue as Any)")
        (moved, old) = during(nil, { $0.runCount = 5 }) { ($0.trigger, $0.once) = (JobTrigger(.webhook), true) }
        check("jobs: one that a webhook starts from now on isn't over because the clock's run was going on", moved.listens && moved.lastSession == nil && moved.inFlight == nil && moved.endReason == nil, "\(moved.endReason ?? "-")")

        (moved, old) = during(JobTrigger(.webhook), { ($0.once, $0.runCount) = (true, 1) }) { ($0.trigger, $0.startAt) = (nil, Date().addingTimeInterval(3600)) }
        check("jobs: nor has one that the clock starts from now on, only once, had its run", moved.nextRun != nil && moved.nextRun == moved.startAt && moved.inFlight == nil && !moved.isFinished, "\(moved.nextRun as Any)")
        // The run hadn't begun: every account of the old agent is at its limit.
        func held(_ set: @escaping (inout Job) -> Void, _ kind: String, change: (inout Job) -> Void) -> (Job, AgentSession) {
            let (j, s) = made(nil, set)
            if let i = store.jobs.firstIndex(where: { $0.id == j.id }) { set(&store.jobs[i]); (store.jobs[i].inFlight, store.jobs[i].inFlightSince) = (kind, Date()) }
            s.held = HeldMessage(text: "Look", images: [], until: Date().addingTimeInterval(86_400))
            var edited = now(j)
            change(&edited)
            store.upsert(edited)
            store.checkFinished(now(j), Date())
            return (now(j), s)
        }
        (moved, old) = held({ $0.runCount = 3 }, "main") { $0.provider = .codex }
        check("jobs: a run that waits for the old agent's limit begins with the new one instead", moved.due(Date()) == .main && moved.runCount == 2 && moved.lastSession == nil && old.held == nil && old.items.last?.text == "Not sent: this job runs with Codex now.", "\(moved.runCount ?? -1) \(moved.inFlight ?? "-") \(old.items.last?.text ?? "-")")
        (moved, old) = held({ ($0.once, $0.runCount, $0.endReason, $0.then) = (true, 1, "once", [JobStep(prompt: "Write the mail")]) }, "then 1") { $0.provider = .codex }
        check("jobs: and so does a step", moved.due(Date()) == .step && moved.queue?.map(\.step.prompt) == ["Write the mail"] && !moved.isFinished && old.held == nil, "\(moved.queue as Any)")
        (moved, old) = held({ $0.runCount = 3 }, "main") { $0.cwd = other }
        check("jobs: in another folder but with the same agent it goes on waiting", moved.inFlight == "main" && old.held != nil, moved.inFlight ?? "-")

        // The chat of such a job.
        lostChat.items = [TItem(kind: .assistant, text: "Done.")]
        let was = lostChat.config
        check("rights: a chat that something outside started stays in Claude Code", !m.sessions.switchProvider(lostChat, to: .codex, model: "gpt-6-astra") && lostChat.provider == .claude && lostChat.config == was
              && lostChat.items.last?.text == SessionStore.staysHere, lostChat.provider.name)
        let slots = [SessionStore.FanSlot(provider: .codex, model: "gpt-6-astra"), .init(provider: .claude, model: "claude-opus-5-5")]
        check("rights: and so do its copies", SessionStore.allowed(slots, for: lostChat) == [.init(provider: .claude), slots[1]] && SessionStore.allowed(slots, for: day) == slots, "")
        // One account here and one on another machine: the second copy went there, where it can't start.
        func account(_ n: String, _ host: String?) -> Account { Account(id: "claude:\(host ?? "")/tmp/cc-job-\(n)", provider: .claude, home: "/tmp/cc-job-\(n)", host: host, name: n, email: n + "@test.example") }
        let own = m.accounts.setForTests([account("here", nil), account("away", "machine.example")])
        let two = [SessionStore.FanSlot(provider: .claude), .init(provider: .claude)]
        let picked = SessionStore.picks(two, for: lostChat).map { $0.account?.name ?? "none" }, others = Set(SessionStore.picks(two, for: day).map { $0.account?.name ?? "none" })
        m.accounts.restoreForTests(own)
        check("rights: and they run on this Mac", picked == ["here", "here"] && others == ["here", "away"], "\(picked) \(others)")
        var c = SessionConfig()
        let file = root.appendingPathComponent("servers.json")
        (c.outside, c.mcpConfig) = (Outside(may: .read), file.path)
        let gone = ClaudeEngine.ownMCP(c)
        try? Data("{}".utf8).write(to: file)
        let there = ClaudeEngine.ownMCP(c)
        let next = m.sessions.create(provider: .claude, cwd: other, title: "On")
        chats.append(next)
        lostChat.config = c
        _ = WorkspaceFromChat.carry(lostChat, into: next)
        c.mcpConfig = JobTrigger.none
        check("jobs: a project made from a job's chat keeps its limits, and not the job's file, which goes with the job", next.config == c, next.config.mcpConfig)
        c.outside = nil; c.mcpConfig = "/nowhere/mine.json"
        check("jobs: the chat of a deleted job goes on without its apps", gone == JobTrigger.none && there == file.path && ClaudeEngine.ownMCP(c) == "/nowhere/mine.json", gone)
    }
}
