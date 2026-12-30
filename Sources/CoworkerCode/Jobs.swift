import SwiftUI
import AppKit

/// A prompt that runs on a schedule, each run in its own session (auto-routed like any other).
struct Job: Codable, Identifiable, Hashable {
    enum Schedule: String, Codable, CaseIterable { case every, daily, weekdays }

    var id = UUID()
    var title: String
    var prompt: String
    var cwd: String
    var model = ""
    var provider: Provider = .claude
    var schedule: Schedule = .daily
    var everyHours = 6
    var hour = 9
    var minute = 0
    var enabled = true
    var lastRun: Date?
    var lastSession: UUID?
    var nextRun: Date?

    // Triggers, conditions and waits (JobFlow.swift). All optional, so jobs.json from before them loads unchanged.
    var startAt: Date?           // the first run is not before this ("in 2 days", "from Mon 8 Dec 09:00")
    var once: Bool?              // a single run at startAt (or now), then the job ends
    var maxRuns: Int?            // ends after this many runs
    var endAt: Date?             // ends at this time ("for a week", "until 12 Dec")
    var condition: String?       // what every run judges, met or not ("ElevenLabs replied to the grant email")
    var stopWhenMet: Bool?       // with a condition: ends at the first met run (default true)
    var ifMet: JobStep?          // runs right after a met run
    var ifNotMet: JobStep?       // runs right after each run that is not met
    var onTimeout: JobStep?      // runs when the job ends by its run limit or end date without the condition ever met
    var then: [JobStep]?         // run one after another once the job has ended, each after its own wait

    // Progress
    var runCount: Int?           // runs of the main prompt so far
    var inFlight: String?        // the run going on now: "main" or a step's kind
    var inFlightSince: Date?
    var moves: Bool?             // changed to another folder or agent during that run: it ends where it is, the next begins a chat of its own
    var lastOutcome: JobOutcome?
    var lastLabel: String?
    var metAt: Date?
    var queue: [JobQueued]?      // steps still to run, the first one at its time
    var endReason: String?       // why the repeating part ended: met, run limit, end date, once
    var finishedAt: Date?        // everything done
    var ran: [String]?           // the kinds of steps that have run

    // Something outside starts it instead of the clock (JobTriggers.swift)
    var trigger: JobTrigger?
    var starts: [Date]?          // when it was started that way, the newest twenty

    /// Someone who keeps an eye on something, with a chat and threads of their own (Employees.swift)
    var employee: Employee?

    var summary: String { employee?.phrase(clock, trigger) ?? trigger?.phrase ?? clock }

    var clock: String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch schedule {
        case .every: return everyHours == 1 ? "Every hour" : "Every \(everyHours) hours"
        case .daily: return "Every day at \(time)"
        case .weekdays: return "Weekdays at \(time)"
        }
    }

    func next(after d: Date) -> Date {
        let cal = Calendar.current
        switch schedule {
        case .every:
            return d.addingTimeInterval(Double(max(1, everyHours)) * 3600)
        case .daily, .weekdays:
            var c = cal.dateComponents([.year, .month, .day], from: d)
            c.hour = hour
            c.minute = minute
            var t = cal.date(from: c) ?? d
            if t <= d { t = cal.date(byAdding: .day, value: 1, to: t) ?? t }
            if schedule == .weekdays {
                while cal.isDateInWeekend(t) { t = cal.date(byAdding: .day, value: 1, to: t) ?? t }
            }
            return t
        }
    }
}

@MainActor
final class JobStore: ObservableObject {
    @Published var jobs: [Job] = []
    private var timer: Timer?
    /// Checks: takes what an employee's chat would be sent (Employees.swift).
    var hands: ((AgentSession, String) -> Void)?
    /// An employee's earlier chat whose agent still answers, and the one that took its place.
    var leaving: [UUID: UUID] = [:]
    private var inboxWatch: DispatchSourceFileSystemObject?
    private let file: URL
    var support: URL { file.deletingLastPathComponent() }
    /// A list that couldn't be read whole is set aside, and is here until you have looked (JobTriggerForm.swift, BrokenJobs).
    @Published var broken: URL?

    init(_ support: URL = Paths.support) {
        file = support.appendingPathComponent("jobs.json")
        load()
    }

    func start() {
        for i in jobs.indices where jobs[i].nextRun == nil { jobs[i].refreshNext(Date()) }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        watchInbox()
        MacLine.shared.start(self)
    }

    func tick() {
        processInbox()
        // A developer run (--shot and the like, on a copy of the data) never runs the copied jobs for real.
        guard !Lifecycle.developerRun, !AppUpdater.shared.again else { return }
        let now = Date()
        SiteRounds.shared.round(self, now: now)
        leaveLater()
        for j in jobs where j.inFlight != nil { checkFinished(j, now) }
        for j in jobs {
            switch j.due(now) {
            case .main: run(j)
            case .step: runStep(j)
            case .end: expire(j)
            case nil: if j.trigger != nil { startWaiting(j, now) }
            }
        }
    }

    // MARK: jobs made in a chat (CoworkerMCP.swift)

    /// The MCP server drops requests in the inbox; they are applied as soon as the folder changes (and on every tick).
    private func watchInbox() {
        let dir = CoworkerMCP.inbox
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        processInbox()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.processInbox() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        inboxWatch = src
    }

    func processInbox() {
        let dir = CoworkerMCP.inbox
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        for n in names {
            let u = dir.appendingPathComponent(n)
            defer { try? FileManager.default.removeItem(at: u) }
            guard let data = try? Data(contentsOf: u), let r = try? JSONDecoder.iso.decode(JobRequest.self, from: data) else { continue }
            switch r.op {
            case "upsert": if let j = r.job { upsert(j) }
            case "enable", "disable": if let j = jobs.first(where: { $0.id == r.id }) { setEnabled(j, r.op == "enable") }
            case "delete": if let j = jobs.first(where: { $0.id == r.id }) { delete(j) }
            default: break
            }
        }
    }

    /// Where a job runs: the workspace its folder belongs to (the Assistant's own folder makes it an Assistant job).
    func place(_ j: Job) -> Workspace? { AppModel.shared.workspaces.workspace(for: j.cwd) }

    func placeName(_ j: Job) -> String {
        guard let w = place(j) else { return Paths.tilde(j.cwd) }
        return w.isAssistant ? "Assistant" : w.name
    }

    /// Told to every run, so a run with nothing to report stays one quiet line and only real findings make noise.
    static let quietRule = "This is a scheduled run of a recurring job. If nothing needs the user's attention this time, answer in one short line that starts with \"All clear:\". Otherwise say what needs them first, then the rest briefly."

    /// A run goes into the job's own thread: one session per job, each run a dated turn in it (a new session per run
    /// piled near identical sessions into the sidebar). A thread still busy (the user chatting in it) skips this run.
    func run(_ j: Job) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }) else { return }
        let now = Date()
        if j.trigger != nil { startWaiting(j, now, byHand: true); return }
        if let t = thread(j), atWork(t) {
            t.append(.note("Scheduled run at \(Dates.clock(now)) skipped: the last one is still working"))
            jobs[i].lastRun = now
            jobs[i].refreshNext(now)
            save()
            return
        }
        jobs[i].beginMain(now)
        var text = j.prompt + "\n\n" + (j.employee == nil ? Self.quietRule : Job.round)
        if j.hasCondition { text += "\n\n" + j.outcomeRule }
        launch(i, text: text, note: "Scheduled run · " + Self.stamp(now))
    }

    /// The next step (a branch or a "then"), once its wait is over and the thread is free.
    func runStep(_ j: Job) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }) else { return }
        if let t = thread(j), atWork(t) { return }
        let now = Date()
        let heads = Dictionary(j.lines.map { ($0.kind, $0.head) }, uniquingKeysWith: { a, _ in a })
        guard let q = jobs[i].beginStep(now) else { return }
        launch(i, text: jobs[i].stepPrompt(q), note: "Job step · \(heads[q.kind] ?? q.kind) · " + Self.stamp(now))
    }

    /// The end date passed between runs: the job ends and what follows it is queued.
    func expire(_ j: Job) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }) else { return }
        jobs[i].expire(Date())
        noteEnd(jobs[i])
        save()
    }

    /// A run that was going on has ended: read its outcome from the answer and move the job on.
    func checkFinished(_ j: Job, _ now: Date) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }), let kind = j.inFlight else { return }
        let t = thread(j)
        // It has not begun: it waits for an account of the agent the job has left, for days perhaps. The new one takes it over.
        if let t, j.moves == true, t.provider != j.provider, t.queued != nil {
            (t.queued, t.banner) = (nil, nil)
            t.append(.note("Not sent: this job runs with \(j.provider.name) now."))
            jobs[i].letGo(now)
            jobs[i].moveOn()
            if jobs[i].queue == nil, jobs[i].endReason == nil { jobs[i].nextRun = now }
            save()
            return
        }
        if let t, atWork(t) { return }
        let top = t?.items.filter { $0.parent == nil } ?? []
        let mark = top.lastIndex(where: Self.beginsRun)
        let after = mark.map { Array(top[($0 + 1)...]) } ?? []
        let ended = after.contains { $0.kind == .result || $0.kind == .error }
        // A turn just sent may not show as busy yet: without its end in the thread, give it two minutes.
        guard t == nil || ended || now.timeIntervalSince(j.inFlightSince ?? .distantPast) > 120 else { return }
        let answer = after.last { $0.kind == .assistant }?.text ?? ""
        let judged = kind == "main" && j.hasCondition
        let parsed = Job.parseOutcome(answer)
        let outcome: JobOutcome = judged ? (parsed?.0 == .met ? .met : .notMet) : .done
        let label = parsed?.1 ?? (judged && parsed == nil ? (answer.isEmpty ? "no answer" : "no outcome stated") : nil)
        let wasEnded = j.endReason != nil
        jobs[i].finish(outcome, label: label, now)
        if kind == "main", j.employee != nil { found(j.id, answer, now) }
        if judged { t?.append(.note("Outcome: \(outcome.rawValue)" + (label.map { " · " + $0 } ?? ""))) }
        if !wasEnded { noteEnd(jobs[i]) } else if jobs[i].isFinished { t?.append(.note("Job done")) }
        jobs[i].moveOn()
        save()
        if jobs[i].employee != nil, thread(jobs[i]) == nil { settle(jobs[i].id, new: false, before: t) }
    }

    /// "Job ended: met. Next: If they replied" in the thread, when the repeating part has just ended.
    private func noteEnd(_ j: Job) {
        guard let r = j.endReason, let t = thread(j) else { return }
        let why = ["met": "the condition was met", "run limit": "it ran \(j.runCount ?? 0) times", "end date": "its end date came", "once": "it ran once"][r] ?? r
        if j.isFinished { t.append(.note("Job done: \(why)")); return }
        let next = j.queue?.first.flatMap { q in j.lines.first { $0.kind == q.kind }?.head } ?? ""
        t.append(.note("Job ended: \(why)" + (next.isEmpty ? "" : ". Next: \(next)")))
    }

    /// Its run is going on, or was stopped and goes on by itself: by sleep, a lost network, a limit or a quit, or in the cloud. Taken
    /// for finished, it was booked without an answer, and the next run took its place for good.
    func atWork(_ t: AgentSession) -> Bool {
        t.state.busy || t.queued != nil || t.netComesBack || t.limitMoving || t.resuming || AppModel.shared.sessions.comesBack(t) || CloudHandoff.shared.inCloud(t)
    }

    func thread(_ j: Job) -> AgentSession? { j.lastSession.flatMap { AppModel.shared.sessions.session($0) } }

    /// Sends a run's text to the job's thread, making the thread on the first run.
    func launch(_ i: Int, text: String, note: String, meta: [String: String] = [:]) {
        let j = jobs[i]
        let sessions = AppModel.shared.sessions
        var note = TItem.note(note)
        note.meta = meta
        if let t = thread(j), j.trigger?.keeps(t) ?? true {
            j.trigger?.limit(t, j)
            t.append(note)
            Goals.askedElsewhere(t)
            save()
            Task { await sessions.send(t, text, echo: false) }
            return
        }
        let s = sessions.create(provider: j.provider, cwd: j.cwd, title: j.title)
        s.config.model = j.model
        // The project's (or the Assistant's) instructions, as for any session started there.
        if let w = place(j), !w.instructions.trimmed.isEmpty {
            s.config.appendSystemPrompt = ([s.config.appendSystemPrompt, w.instructions].filter { !$0.trimmed.isEmpty }).joined(separator: "\n\n")
        }
        j.trigger?.limit(s, j)
        let it = TItem(kind: .user, text: j.prompt)
        s.append(it)
        s.append(note)
        jobs[i].lastSession = s.id
        save()
        Task { await sessions.send(s, text, echo: false, row: it.id) }
    }

    nonisolated static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM, HH:mm"
        return f.string(from: d)
    }

    /// A session that belongs to a job: its thread, or a run from before threads (titled "<job> · <time>").
    func owns(_ s: AgentSession) -> Bool {
        jobs.contains { $0.lastSession == s.id || (s.cwd == $0.cwd && !$0.title.isEmpty && s.title.hasPrefix($0.title + " · ")) }
    }

    struct Run: Identifiable {
        var id: String           // the run's note, or the old session
        var session: UUID
        var at: Date
        var line: String         // what it found, one line
        var needsYou: Bool
        var running: Bool
        var skipped: Bool
        var outcome: JobOutcome? = nil
        var step: String? = nil   // a step's name ("If they replied"), nil for a scheduled run
        var started: TItem? = nil // its note, when something outside started it
    }

    /// Every run of a job, newest first: the turns of its thread, then the separate sessions of the runs before it.
    func runs(_ j: Job) -> [Run] {
        let store = AppModel.shared.sessions
        var out: [Run] = []
        if let id = j.lastSession, let t = store.session(id) {
            let top = t.items.filter { $0.parent == nil }
            let mark = Self.beginsRun
            for (i, it) in top.enumerated() where mark(it) {
                let skipped = it.text.hasPrefix("Scheduled run") && it.text.contains("skipped")
                let rest = top[(i + 1)...]
                let next = rest.firstIndex(where: mark) ?? top.endIndex
                let step = it.text.hasPrefix("Job step") ? it.text.components(separatedBy: " · ").dropFirst().first : nil
                let answer = top[(i + 1)..<next].last { $0.kind == .assistant }?.text.trimmed ?? ""
                let running = next == top.endIndex && t.state.busy && !skipped
                let line = skipped ? "Skipped: the last run was still working"
                    : (answer.isEmpty ? (running ? "Running…" : "No answer") : (answer.split(separator: "\n").first.map(String.init) ?? answer))
                let outcome = j.hasCondition && step == nil && !running ? Job.parseOutcome(answer)?.0 : nil
                out.append(Run(id: it.id, session: t.id, at: it.at, line: line.replacingOccurrences(of: "**", with: "").clipped(140),
                               needsYou: !skipped && !answer.isEmpty && !answer.lowercased().hasPrefix("all clear"), running: running, skipped: skipped,
                               outcome: outcome, step: step, started: it.meta["started"] == nil ? nil : it))
            }
        }
        for s in store.sessions where s.id != j.lastSession && s.cwd == j.cwd && !j.title.isEmpty && s.title.hasPrefix(j.title + " · ") {
            let answer = s.outline.recent.last { $0.kind == .assistant && $0.parent == nil }?.text.trimmed ?? ""
            out.append(Run(id: s.id.uuidString, session: s.id, at: s.created,
                           line: (answer.split(separator: "\n").first.map(String.init) ?? "No answer").replacingOccurrences(of: "**", with: "").clipped(140),
                           needsYou: !answer.isEmpty && !answer.lowercased().hasPrefix("all clear"), running: s.state.busy, skipped: false))
        }
        return out.sorted { $0.at > $1.at }
    }

    /// The jobs that run in a workspace.
    func jobs(in w: Workspace) -> [Job] { jobs.filter { place($0)?.id == w.id } }

    /// The job whose thread this session is.
    func job(thread s: AgentSession) -> Job? { jobs.first { $0.lastSession == s.id } }

    /// The newest run's answer said nothing needs the user.
    static func allClear(_ s: AgentSession) -> Bool {
        guard let last = s.recent().last(where: { $0.kind == .assistant && $0.parent == nil }) else { return false }
        return last.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("all clear")
    }

    func upsert(_ j: Job) {
        var j = j
        let desk = j.employee == nil ? nil : thread(j)
        if let old = jobs.first(where: { $0.id == j.id }) {
            j.keepProgress(of: old)
            if (old.trigger == nil) != (j.trigger == nil) {
                // A chat with other people's words in it never gets the rights of a scheduled one, and the other way round.
                // A run that is going on there began under other rules ("only once"), so it ends nothing here and counts for
                // nothing: counted, "only once" by the clock never came.
                (j.lastSession, j.moves) = (nil, nil)
                if j.inFlight == "main" { j.letGo(Date()) } else if j.inFlight != nil { j.finish(.done, label: nil, Date()) }
            } else if old.cwd != j.cwd || old.provider != j.provider {
                // A chat stays in its folder and with its agent. A run that is going on ends there first, with its outcome and
                // what follows from it; elsewhere the next one begins a chat of its own.
                if j.inFlight == nil { j.lastSession = nil } else { j.moves = true }
            } else if old.model != j.model, let t = thread(old), t.provider == j.provider {
                t.config.model = j.model
                (t.engine as? ClaudeEngine)?.setModel(j.model)
            }
            // What came for the event it waited for before starts no run of the new one.
            if let a = old.trigger, let b = j.trigger, a.kind != b.kind || a.event != b.event { JobMail.shared.empty(j.id) }
        }
        if let t = j.trigger {
            if j.title.trimmed.isEmpty { j.title = t.phrase }
            if j.provider != .claude { (j.provider, j.model) = (.claude, "") }
            j.startAt = nil
        }
        j.refreshNext(Date())
        let new = !jobs.contains { $0.id == j.id }
        if let i = jobs.firstIndex(where: { $0.id == j.id }) { jobs[i] = j } else { jobs.append(j) }
        save()
        guard j.employee != nil else { return }
        settle(j.id, new: new, before: desk)
        if !Lifecycle.developerRun { SiteRounds.shared.round(self) }
    }

    /// An employee's chat goes to the archive with its threads: nothing they found is lost.
    func delete(_ j: Job) {
        let desk = j.employee == nil ? nil : thread(j)
        jobs.removeAll { $0.id == j.id }
        save()
        if let desk { AppModel.shared.sessions.setArchived(desk, true) }
    }

    func setEnabled(_ j: Job, _ on: Bool) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }) else { return }
        jobs[i].enabled = on
        if on { jobs[i].refreshNext(Date()) }
        save()
    }

    /// Back to the first run, settings kept.
    func startOver(_ j: Job) {
        guard let i = jobs.firstIndex(where: { $0.id == j.id }) else { return }
        jobs[i].resetProgress(Date())
        jobs[i].enabled = true
        save()
    }

    private func load() {
        broken = Self.aside(support)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        // One by one: a job that can't be read takes no other with it.
        let list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode([Lossy<Job>].self, from: $0) }
        jobs = list?.compactMap(\.value) ?? []
        if list?.count != jobs.count { broken = setAside(file) }
    }

    func save() {
        guard Lifecycle.ownsData else { return }
        guard let data = try? JSONEncoder.iso.encode(jobs) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

struct JobsView: View {
    @EnvironmentObject var jobs: JobStore
    @EnvironmentObject var model: AppModel
    @State private var editing: Job?
    @State private var offering = false      // there were no jobs when the page came up: the other starters stay until it goes

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHead(title: "Jobs", help: "Prompts that run on a schedule, or when something happens in one of your apps, in a project or the Assistant. Make one here, or ask any chat (“every weekday at 8:30, review yesterday's commits”). They run while \(AppInfo.name) is open; it stays in the menu bar when the window is closed.") {
                    Button("New job") { editing = Job(title: "", prompt: "", cwd: AppModel.shared.defaultFolder) }.buttonStyle(InkButtonStyle(height: 28))
                }
                if let u = jobs.broken { BrokenJobs(file: u) }
                if !jobs.jobs.isEmpty {
                    // Grouped by where they run: the Assistant first, then each project; or one project's, from its clock.
                    let shown = model.jobsFilter.map { f in jobs.jobs.filter { jobs.place($0)?.id == f } } ?? jobs.jobs
                    if model.jobsFilter != nil {
                        Button { model.jobsFilter = nil } label: {
                            Label("Show every project's jobs", systemImage: "line.3.horizontal.decrease.circle").font(.caption)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    let groups = Dictionary(grouping: shown, by: { jobs.placeName($0) })
                    let order = groups.keys.sorted { a, b in a == "Assistant" ? true : b == "Assistant" ? false : a.lowercased() < b.lowercased() }
                    ForEach(order, id: \.self) { key in
                        let list = groups[key] ?? []
                        VStack(alignment: .leading, spacing: 8) {
                            Text(key).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, j in
                                    JobRow(job: j, edit: { if j.employee != nil { if let t = jobs.thread(j) { model.selection = .session(t.id) } } else { editing = j } })
                                    if i < list.count - 1 { Divider().padding(.leading, 14) }
                                }
                            }
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                        }
                    }
                }
                if offering || jobs.jobs.isEmpty { VStack(spacing: 0) { JobStarters { editing = $0 }; TriggerStarters { editing = $0 } } }
            }
            .pageBody()
        }
        .sheet(item: $editing) { j in JobEditor(job: j) }
        // The + in the rail's Jobs list: this page with a new job's form.
        .onAppear { offering = jobs.jobs.isEmpty; openRequestedJob() }
        .onChange(of: model.newJobRequested) { _, _ in openRequestedJob() }
    }

    func openRequestedJob() {
        guard model.newJobRequested else { return }
        model.newJobRequested = false
        editing = JobTrigger.take() ?? Job(title: "", prompt: "", cwd: AppModel.shared.defaultFolder)
    }
}

struct JobRow: View {
    let job: Job
    var edit: () -> Void
    @EnvironmentObject var jobs: JobStore
    @EnvironmentObject var model: AppModel
    @State private var showRuns = JobRow.openRuns
    static var openRuns = false    // the screenshots open every job's runs

    var body: some View {
        let runs = jobs.runs(job)
        VStack(alignment: .leading, spacing: 0) {
            header(runs)
            if showRuns && !runs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(runs) { r in RunRow(run: r) }
                }
                .padding(.leading, 52).padding(.trailing, 14).padding(.bottom, 8)
            }
        }
        .opacity(job.enabled ? 1 : 0.6)
    }

    func header(_ runs: [JobStore.Run]) -> some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { job.enabled }, set: { jobs.setEnabled(job, $0) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().help(job.enabled ? "On" : "Paused")
            JobMark(trigger: job.trigger)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title.isEmpty ? "Untitled job" : job.title).font(.callout.weight(.semibold))
                if job.hasFlow {
                    // The job as sentences: what repeats, then each branch and step, the current one marked.
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(job.lines, id: \.kind) { l in JobLineRow(line: l) }
                    }
                    .padding(.top, 2).padding(.bottom, 1)
                    Text(ModelCatalog.name(job.model)).font(.caption2).foregroundStyle(Theme.text3).lineLimit(1)
                } else {
                    Text(job.prompt).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(job.summary).font(.caption2).lineLimit(1)
                        Text("· \(ModelCatalog.name(job.model))").font(.caption2).lineLimit(1)
                    }
                    .foregroundStyle(Theme.text3)
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 2) {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    let st = job.status(ctx.date)
                    if job.trigger != nil, TriggerState.says(job) { TriggerState(job: job, now: ctx.date) }
                    else if job.hasFlow, !st.isEmpty {
                        Text(st).font(.caption).foregroundStyle(job.isFinished || !job.enabled ? .secondary : .primary).lineLimit(1)
                            .help(job.plannedNext(ctx.date).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
                    } else if job.enabled, let n = job.nextRun {
                        Text("Next in \(Dates.until(n, now: ctx.date))").font(.caption).help(n.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if let p = job.progress { Text(p).font(.caption2).foregroundStyle(Theme.text3) }
                if !runs.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.15)) { showRuns.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            if runs.first?.needsYou == true { Circle().fill(Color.orange).frame(width: 6, height: 6) }
                            Text("\(runs.count) run\(runs.count == 1 ? "" : "s")")
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(showRuns ? 90 : 0))
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.text2)
                    .help("Every run: when, and what it found")
                }
            }
            Menu {
                if job.isFinished || job.endReason != nil { Button("Start Over") { jobs.startOver(job) } }
                else { Button("Run Now") { jobs.run(job) }.disabled(job.inFlight != nil) }
                Button("Edit…", action: edit)
                Divider()
                ClearWaiting(job: job)
                Button("Delete", role: .destructive) { jobs.delete(job) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// One sentence of a job: a marker for where the job is (done, now, waiting, skipped), its head and its prompt.
struct JobLineRow: View {
    let line: JobLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            marker.frame(width: 10)
            (Text(line.head + ": ").foregroundColor(line.state == .current ? .primary : .secondary).fontWeight(.medium)
             + Text(line.body).foregroundColor(.secondary))
                .font(.caption)
                .strikethrough(line.state == .skipped, color: .secondary.opacity(0.5))
                .lineLimit(2)
                .opacity(line.state == .skipped ? 0.55 : 1)
        }
        .help(line.body)
    }

    @ViewBuilder var marker: some View {
        switch line.state {
        case .current: Circle().fill(Theme.ink).frame(width: 6, height: 6)
        case .pending: Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1).frame(width: 6, height: 6)
        case .done: Image(systemName: "checkmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary)
        case .skipped: Image(systemName: "minus").font(.system(size: 7, weight: .bold)).foregroundStyle(.tertiary)
        }
    }
}

/// One run of a job: when, and what it found in one line; a click opens it.
struct RunRow: View {
    let run: JobStore.Run
    @EnvironmentObject var model: AppModel
    @State private var hovering = false

    var body: some View {
        Button { model.selection = .session(run.session) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if run.running { ProgressView().controlSize(.mini) }
                    else { Circle().fill(run.needsYou ? Color.orange : Color.primary.opacity(0.18)).frame(width: 6, height: 6) }
                }
                .frame(width: 12)
                Text(JobStore.stamp(run.at)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 118, alignment: .leading)
                if let n = run.started { RunMark(note: n) }
                if let step = run.step {
                    Text(step).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                if let o = run.outcome {
                    Text(o.rawValue).font(.caption2.weight(.medium)).foregroundStyle(o == .met ? Color.green : .secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill((o == .met ? Color.green : Color.primary).opacity(o == .met ? 0.12 : 0.06)))
                }
                Text(run.line).font(.caption).foregroundStyle(run.skipped ? .tertiary : (run.needsYou ? .primary : .secondary)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open this run")
    }
}

struct JobEditor: View {
    @State var job: Job
    @EnvironmentObject var jobs: JobStore
    @Environment(\.dismiss) private var dismiss
    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(jobs.jobs.contains { $0.id == job.id } ? "Edit Job" : "New Job").font(.title2.weight(.semibold))
            TextField("Name, e.g. Morning review", text: $job.title).textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt").font(.caption.weight(.semibold))
                TextEditor(text: $job.prompt)
                    .font(.body).frame(height: 110).scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            HStack {
                Text("Runs in").font(.caption.weight(.semibold)).frame(width: 60, alignment: .leading)
                JobPlacePicker(cwd: $job.cwd)
                Spacer()
            }
            HStack {
                Text("Model").font(.caption.weight(.semibold)).frame(width: 60, alignment: .leading)
                Picker("", selection: Binding(get: { job.provider.rawValue + "|" + job.model }, set: { v in
                    let parts = v.split(separator: "|", maxSplits: 1).map(String.init)
                    job.provider = Provider(rawValue: parts[0]) ?? .claude
                    job.model = parts.count > 1 ? parts[1] : ""
                })) {
                    Text("Claude Code · account default").tag("claude|")
                    if job.trigger == nil { Text("Codex · account default").tag("codex|") }
                    Divider()
                    ForEach(ModelCatalog.main.filter { job.trigger == nil || $0.provider == .claude }) { m in Text(m.name).tag(m.provider.rawValue + "|" + m.id) }
                }
                .labelsHidden()
            }
            JobStartRows(job: $job, saved: jobs.jobs.first { $0.id == job.id })
            if job.trigger == nil {
            HStack {
                Text("Runs").font(.caption.weight(.semibold)).frame(width: 60, alignment: .leading)
                Picker("", selection: $job.schedule) {
                    Text("Every few hours").tag(Job.Schedule.every)
                    Text("Every day").tag(Job.Schedule.daily)
                    Text("Weekdays").tag(Job.Schedule.weekdays)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            HStack {
                Spacer().frame(width: 68)
                if job.schedule == .every {
                    Stepper("Every \(job.everyHours) hour\(job.everyHours == 1 ? "" : "s")", value: $job.everyHours, in: 1...48)
                } else {
                    DatePicker("At", selection: Binding(get: {
                        Calendar.current.date(bySettingHour: job.hour, minute: job.minute, second: 0, of: Date()) ?? Date()
                    }, set: { d in
                        job.hour = Calendar.current.component(.hour, from: d)
                        job.minute = Calendar.current.component(.minute, from: d)
                    }), displayedComponents: .hourAndMinute)
                    .fixedSize()
                }
                Spacer()
            }
            }
            DisclosureGroup(isExpanded: $more) {
                JobFlowEditor(job: $job).padding(.top, 8)
            } label: {
                Text("Start, end, condition and next steps").font(.caption.weight(.semibold))
                    .contentShape(Rectangle()).onTapGesture { withAnimation(.snappy(duration: 0.15)) { more.toggle() } }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { jobs.upsert(job); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(job.prompt.trimmed.isEmpty || !JobStartRows.ready(job))
            }
        }
        .padding(22)
        .frame(width: 560)
        .modifier(FitsScreen())
        .onAppear { more = job.hasFlow }
    }
}

/// The optional part of a job: when it starts, when it ends, the condition each run judges, and what follows.
struct JobFlowEditor: View {
    @Binding var job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            row(job.trigger == nil ? "Starts" : "Runs") {
                if job.trigger == nil {
                Picker("", selection: Binding(get: { job.startAt != nil }, set: { on in
                    job.startAt = on ? (job.startAt ?? Calendar.current.date(byAdding: .day, value: 1, to: Date())) : nil
                })) {
                    Text("Now").tag(false)
                    Text("At").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if job.startAt != nil {
                    DatePicker("", selection: Binding(get: { job.startAt ?? Date() }, set: { job.startAt = $0 })).labelsHidden().fixedSize()
                }
                Toggle("Only once", isOn: Binding(get: { job.once == true }, set: { job.once = $0 ? true : nil })).toggleStyle(.checkbox)
            }
            if job.once != true {
                row("Ends") {
                    Picker("", selection: Binding(get: { job.maxRuns != nil ? 1 : job.endAt != nil ? 2 : 0 }, set: { v in
                        job.maxRuns = v == 1 ? (job.maxRuns ?? 7) : nil
                        job.endAt = v == 2 ? (job.endAt ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())) : nil
                    })) {
                        Text("Never").tag(0)
                        Text("After").tag(1)
                        Text("On").tag(2)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if let m = job.maxRuns {
                        Stepper("\(m) run\(m == 1 ? "" : "s")", value: Binding(get: { m }, set: { job.maxRuns = $0 }), in: 1...365).fixedSize()
                    } else if job.endAt != nil {
                        DatePicker("", selection: Binding(get: { job.endAt ?? Date() }, set: { job.endAt = $0 })).labelsHidden().fixedSize()
                    }
                }
            }
            row("Checks") {
                TextField("A condition each run judges, e.g. ElevenLabs replied to the grant email", text: Binding(
                    get: { job.condition ?? "" }, set: { job.condition = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
            }
            if job.hasCondition {
                row("") {
                    Toggle("Stop when it is met", isOn: Binding(get: { job.stopWhenMet ?? true }, set: { job.stopWhenMet = $0 ? nil : false })).toggleStyle(.checkbox)
                }
                row("If met") { step(\.ifMet, "What to do when it is, e.g. summarize the reply and draft an answer") }
                row("If not") { step(\.ifNotMet, "Optional: what to do after each run where it isn't") }
                if job.once != true && (job.maxRuns != nil || job.endAt != nil) {
                    row("If never") { step(\.onTimeout, "What to do if it ends without being met, e.g. draft a polite follow-up") }
                }
            }
            row("Then") {
                TextField("Optional: a step after the job ends", text: Binding(get: { job.then?.first?.prompt ?? "" }, set: { v in
                    var list = job.then ?? []
                    if v.isEmpty { if !list.isEmpty { list.removeFirst() } }
                    else if list.isEmpty { list = [JobStep(prompt: v)] } else { list[0].prompt = v }
                    job.then = list.isEmpty ? nil : list
                }))
                .textFieldStyle(.roundedBorder)
                if job.then?.first != nil {
                    TextField("wait", text: Binding(get: { job.then?.first?.waitMinutes.map { JobFlow.words(minutes: $0) } ?? "" }, set: { v in
                        job.then?[0].waitMinutes = JobFlow.minutes(v.replacingOccurrences(of: " ", with: ""))
                    }))
                    .textFieldStyle(.roundedBorder).frame(width: 90)
                    .help("Wait before it, e.g. 2d, 3h, 30m")
                }
            }
        }
    }

    func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption.weight(.semibold)).frame(width: 60, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    func step(_ kp: WritableKeyPath<Job, JobStep?>, _ hint: String) -> some View {
        TextField(hint, text: Binding(get: { job[keyPath: kp]?.prompt ?? "" }, set: { v in
            if v.isEmpty { job[keyPath: kp] = nil }
            else if job[keyPath: kp] == nil { job[keyPath: kp] = JobStep(prompt: v) }
            else { job[keyPath: kp]?.prompt = v }
        }))
        .textFieldStyle(.roundedBorder)
    }
}

/// Where a job runs: the Assistant or one of the projects (or another folder), as a menu of plain rows.
struct JobPlacePicker: View {
    @Binding var cwd: String
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        let current = workspaces.workspace(for: cwd)
        Menu {
            if let a = workspaces.assistant {
                Button { cwd = a.path } label: { Label("Assistant", systemImage: "bubble.left") }
            }
            Divider()
            ForEach(workspaces.workspaces.filter { !$0.isAssistant }) { w in
                Button { cwd = w.path } label: { Label(w.name, systemImage: "folder") }
            }
            Divider()
            Button("Other Folder…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                p.directoryURL = URL(fileURLWithPath: cwd)
                if p.runModal() == .OK, let u = p.url { cwd = u.path }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: current?.isAssistant == true ? "bubble.left" : "folder").font(.caption)
                Text(current.map { $0.isAssistant ? "Assistant" : $0.name } ?? Paths.tilde(cwd)).font(.callout)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(Paths.tilde(cwd))
    }
}
