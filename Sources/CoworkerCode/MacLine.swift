import AppKit
import Combine
import Network

// The way from our server to this Mac (docs/integrations/PLAN.md): one line this app opens itself, so a home router and a
// changing address don't matter. The server keeps what happens while the Mac sleeps and hands it over when the line is
// back. What comes is written down first (JobMail), then the server is told that it is here: an event is never lost
// between the two, and one that comes twice is known by its id.
//
// The line is open only while a job waits for something. The sign-in stays with the Humanlike server of this Mac: what
// opens the line is a ticket good for ten minutes, kept in memory and nowhere else.

/// An open line, or one that is being opened.
@MainActor
protocol LineSocket: AnyObject {
    func next() async throws -> String
    func say(_ text: String) async throws
    /// It answers.
    func alive() async -> Bool
    func end()
    /// Why the server ended it (4000 and up are ours), and its answer when it wouldn't open one.
    var closed: Int { get }
    var refused: Int? { get }
}

@MainActor
final class MacLine: ObservableObject {
    static let shared = MacLine(Paths.support, mail: .shared)

    enum State: Equatable { case idle, connecting, open, trouble(String), off(String) }
    /// `last`: a call that came through; `refused`: one without the right signature.
    struct Hook: Equatable { var address: String; var on = true; var signed: String?; var last: Date?; var refused: Date? }
    /// `trouble`: it listens, but the server's last look into the app failed. `off`: not switched on for you. `account`: whose
    /// it listens to.
    struct Answer: Equatable { var ok: Bool; var error: String?; var needsAccount: String?; var trouble: String?; var off = false; var account: String? }
    enum Test: Equatable { case sent(Date), arrived(TimeInterval), failed(String) }

    @Published private(set) var state = State.idle
    @Published private(set) var hooks: [UUID: Hook] = [:]
    @Published private(set) var answers: [UUID: Answer] = [:]
    @Published private(set) var tests: [UUID: Test] = [:]
    /// Why the server hasn't been told about the jobs yet.
    @Published private(set) var untold: [JobTrigger.Kind: String] = [:]
    /// Said once with the next list of webhooks: a new address, or who signs its calls.
    @Published private var orders: [UUID: JSON] = [:]
    /// A job with a webhook that isn't saved yet: it has its address already, and loses it when the form is closed.
    var draft: UUID? { didSet { if draft != oldValue { if draft != nil { poke() }; changed() } } }

    /// The other end, replaced in the checks.
    struct Server {
        var ask: @MainActor (_ tool: String, _ args: JSON) async throws -> JSON
        var post: @MainActor (_ url: URL, _ ticket: String?, _ body: JSON) async throws -> (Int, JSON)
        var open: @MainActor (_ url: URL, _ ticket: String) -> LineSocket
        @MainActor static let real = Server(
            ask: { try await HumanlikeMCP.shared.call($0, $1) },
            post: { url, ticket, body in
                var r = URLRequest(url: url, timeoutInterval: 20)
                r.httpMethod = "POST"
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if let ticket { r.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization") }
                r.httpBody = JSONText.encode(body).data(using: .utf8)
                let (d, a) = try await WebLine.session.data(for: r)
                return ((a as? HTTPURLResponse)?.statusCode ?? 0, JSONText.decode(d) ?? [:])
            },
            open: { WebLine($0, ticket: $1) })
    }
    var server = Server.real
    /// How long it waits after the first failure, and how long what came may wait for more of the same.
    var firstWait = 2.0, settle = 1.5
    /// How old what the server was told may get, and how old it has to be to be told again because you look.
    var oldest: TimeInterval = 6 * 3600, newest: TimeInterval = 60

    /// The jobs, and what starts one: the app's own, or a check's.
    struct Work {
        var jobs: @MainActor () -> [Job]
        var changes: AnyPublisher<Void, Never>
        var start: @MainActor (Job) -> Void
    }

    private struct Kept: Codable { var device: String; var seen: [String] = []; var told = false }
    private var kept: Kept
    private let file: URL, mail: JobMail
    private var work: Work?
    private var jobs: [Job] { work?.jobs() ?? [] }
    private var watching: Set<AnyCancellable> = []
    private var net: NWPathMonitor?

    init(_ support: URL, mail: JobMail) {
        file = support.appendingPathComponent("mac-line.json")
        self.mail = mail
        kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept(device: "mac-" + UUID().uuidString.lowercased())
    }
    private func keep() { if let d = try? JSONEncoder().encode(kept) { try? d.write(to: file, options: .atomic) } }

    // MARK: start

    /// `force`: in a check. Otherwise only the app that people use listens, never a second copy or a developer run.
    func start(_ store: JobStore, force: Bool = false) {
        guard force || Lifecycle.isPrimary else { return }
        // It would tell the server that the jobs it couldn't read are gone, and with them every address.
        guard store.broken == nil else { state = .off(Self.unseen); return }
        start(Work(jobs: { [weak store] in store?.jobs ?? [] }, changes: store.$jobs.map { _ in }.eraseToAnyPublisher(), start: { [weak store] in store?.startWaiting($0) }))
    }

    func start(_ w: Work) {
        guard work == nil else { return }
        work = w
        if shut != nil { state = .idle }           // you have looked
        w.changes.debounce(for: .milliseconds(400), scheduler: RunLoop.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.changed() } }.store(in: &watching)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in MainActor.assumeIsolated { self?.again(after: 2) } }.store(in: &watching)
        let m = NWPathMonitor()
        var up = true
        m.pathUpdateHandler = { [weak self] path in
            let now = path.status == .satisfied
            Task { @MainActor in
                let back = now && !up
                up = now
                if back { self?.again(after: 1) } else if now { await self?.look() }
            }
        }
        m.start(queue: DispatchQueue(label: "co.humanlike.coworker-code.line"))
        net = m
        changed()
        if !mail.waits.isEmpty { fresh() }         // what came in before the app was last quit
    }

    func stop() {
        (syncing, listening, starting) = (nil, nil, nil)
        tasks.forEach { $0.cancel() }
        tasks = []
        line?.end()
        line = nil
        net?.cancel()
        watching = []
        work = nil
        state = .idle
    }
    private var tasks: [Task<Void, Never>] = []

    // MARK: what the server is to know

    /// What a job is called stays on this Mac.
    private struct Wish: Equatable { var job: UUID; var on: Bool; var event = ""; var fields: [String: String] = [:] }
    private struct Plan: Equatable { var hooks: [Wish] = []; var events: [Wish] = [] }
    /// What the server was told in this run of the app; nil: nothing yet.
    private var toldHooks: [Wish]?, toldEvents: [Wish]?
    private var toldAt = Date()

    private var plan: Plan {
        var p = Plan()
        for j in jobs {
            guard let t = j.trigger else { continue }
            if t.kind == .webhook { p.hooks.append(Wish(job: j.id, on: j.listens)) }
            else if let e = t.event { p.events.append(Wish(job: j.id, on: j.listens, event: e, fields: t.fields.filter { !$0.value.trimmed.isEmpty })) }
        }
        if let d = draft, !p.hooks.contains(where: { $0.job == d }) { p.hooks.append(Wish(job: d, on: true)) }
        return p
    }
    private var needsLine: Bool { let p = plan; return p.hooks.contains(where: \.on) || p.events.contains(where: \.on) }

    /// The jobs changed, or an account was signed in.
    func changed() {
        guard work != nil else { return }
        mail.look(jobs)
        let p = plan
        // Somebody who has no such job never calls anywhere.
        guard kept.told || !p.hooks.isEmpty || !p.events.isEmpty else { return }
        for id in hooks.keys where !p.hooks.contains(where: { $0.job == id }) { hooks[id] = nil }
        for id in answers.keys where !p.events.contains(where: { $0.job == id }) { answers[id] = nil }
        for id in orders.keys where !p.hooks.contains(where: { $0.job == id }) { orders[id] = nil }
        if toldHooks != p.hooks || toldEvents != p.events || !orders.isEmpty { sync() }
        if needsLine { listen() } else { line?.end() }
    }

    /// The server stops listening when an account is gone, and this Mac isn't told. Asked again, it listens or says why not.
    private func remind() {
        guard toldEvents?.contains(where: \.on) == true, Date().timeIntervalSince(toldAt) > oldest else { return }
        toldEvents = nil
        changed()
    }

    /// All of it is told again, whatever the server said before: an account may be there now, or gone.
    func retry() {
        if toldEvents?.isEmpty == false { toldEvents = nil }
        if toldHooks?.isEmpty == false { toldHooks = nil }
        poke()
        changed()
    }

    /// The Jobs page or a job's form came up. What keeps a job from hearing anything may have changed by now.
    func freshen() {
        guard work != nil, Date().timeIntervalSince(toldAt) > newest else { return }
        toldAt = Date()
        retry()
    }

    /// Another Humanlike sign-in on this Mac: what the server was told, it told somebody else, and the line is theirs.
    func anew() {
        guard work != nil else { return }
        (pass, toldEvents, toldHooks, hooks, answers) = (nil, nil, nil, [:], [:])
        if let l = line { renewed = true; l.end() }
        poke()
        changed()
    }

    /// Whose account a job listens to in this app. It keeps the one it has: a new job may get another, which the catalog names.
    func account(_ job: UUID, _ app: String?) -> String? {
        jobs.first { $0.id == job }?.trigger?.app == app ? answers[job]?.account?.nilIfEmpty : nil
    }

    /// Why nothing starts a job though it is on, as the server last said it.
    func trouble(_ job: UUID) -> String? {
        if let a = answers[job] {
            if a.off { return Self.notYet }
            if !a.ok { return a.error ?? "Can't listen" }
            if let t = a.trouble { return t }
        }
        if let at = hooks[job]?.refused, at > hooks[job]?.last ?? .distantPast { return "Refused a call \(Dates.ago(at)): its signature was wrong" }
        return nil
    }
    static let notYet = "Not switched on yet"
    /// With a damaged list of jobs.
    static let unseen = "Off until you have looked at the old jobs"
    /// Said as long as the server is asked nothing at all.
    var shut: String? { state == .off(Self.unseen) ? Self.unseen : nil }

    /// To the millisecond, for which of two calls came last can hang on it. Dates.parse cuts to the second.
    private static func moment(_ s: String?) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return s.flatMap(f.date(from:)) ?? Dates.parse(s)
    }

    /// A new address for a job's webhook; the old one stops at once.
    func renew(_ job: UUID) { hooks[job] = nil; order(job, "renew", true) }
    /// Who signs its calls. The secret goes to the server and is kept there only. nil: anyone who knows the address can call.
    func sign(_ job: UUID, _ kind: String?, secret: String = "") { order(job, "sign", kind.map { ["kind": $0, "secret": secret] as Any } ?? NSNull()) }
    private func order(_ job: UUID, _ key: String, _ v: Any) { orders[job, default: [:]][key] = v; poke(); changed() }
    /// The server hasn't said yes to that so far.
    func ordered(_ job: UUID) -> Bool { orders[job] != nil }
    /// Who is to sign its calls, until then.
    func signer(_ job: UUID) -> String? { orders[job]?.d("sign")?.s("kind") }

    private var syncing: Task<Void, Never>?

    private func sync() {
        guard syncing == nil else { return }        // it looks again before it ends
        let t = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled, let me = self, me.work != nil {
                let p = me.plan
                if me.toldHooks == p.hooks, me.toldEvents == p.events, me.orders.isEmpty { break }
                // One that is refused never keeps the other from being told.
                var bad: [Error] = []
                do { try await me.tellEvents(p); me.untold[.event] = nil } catch { bad.append(error); if !Task.isCancelled { me.untold[.event] = Self.words(error) } }
                do { try await me.tellHooks(p); me.untold[.webhook] = nil } catch { bad.append(error); if !Task.isCancelled { me.untold[.webhook] = Self.words(error) } }
                if Task.isCancelled { return }
                if bad.isEmpty { fails = 0; continue }
                fails += 1
                await me.nap(bad.allSatisfy(Self.isOff) ? 3600 : me.pause(fails))
            }
            self?.syncing = nil
        }
        syncing = t
        tasks.append(t)
    }

    private func tellEvents(_ p: Plan) async throws {
        guard toldEvents != p.events else { return }
        if !p.events.isEmpty || toldEvents != nil || kept.told {
            let said = try await promised {
                try await server.ask("code_app_triggers", ["device": kept.device, "triggers": p.events.map { w in
                    ["job": w.job.uuidString.lowercased(), "on": w.on, "event": w.event, "fields": w.fields] as JSON
                }])
            }
            var got: [UUID: Answer] = [:]
            for one in said.a("triggers") as? [JSON] ?? [] {
                guard let id = one.s("job").flatMap(UUID.init(uuidString:)) else { continue }
                func words(_ k: String) -> String? { one.s(k).map { OutsideQuestion.plain($0).clipped(160) } }
                got[id] = Answer(ok: one.b("ok") == true, error: words("error"), needsAccount: one.s("needs_account"), trouble: words("trouble"), off: one.b("off") == true, account: words("account"))
            }
            answers = got
        }
        (toldEvents, toldAt) = (p.events, Date())
        remember()
    }

    private func tellHooks(_ p: Plan) async throws {
        guard toldHooks != p.hooks || !orders.isEmpty else { return }
        if !p.hooks.isEmpty || toldHooks != nil || kept.told {
            let sent = orders
            let said = try await promised {
                let t = try await ticket()
                let (status, said) = try await server.post(t.hooks, t.ticket, ["hooks": p.hooks.map { w in
                    (["job": w.job.uuidString.lowercased(), "on": w.on] as JSON).merging(sent[w.job] ?? [:]) { $1 }
                }])
                if status == 401 { pass = nil }
                guard status == 200 else { throw Refusal(status: status, message: said.s("error") ?? "The server answered \(status).") }
                return said
            }
            var got: [UUID: Hook] = [:]
            for one in said.a("hooks") as? [JSON] ?? [] {
                guard let id = one.s("job").flatMap(UUID.init(uuidString:)), let address = one.s("address"), Self.safe(URL(string: address), "http") else { continue }
                got[id] = Hook(address: address, on: one.b("on") ?? true, signed: one.s("signed"), last: Self.moment(one.s("last")), refused: Self.moment(one.s("refused")))
            }
            hooks = got
            for (id, o) in sent where JSONText.encode(orders[id] ?? [:], pretty: true) == JSONText.encode(o, pretty: true) { orders[id] = nil }
        }
        (toldHooks, toldAt) = (p.hooks, Date())
        remember()
    }

    /// This Mac's id is on the disk before the server hears it. An app that ends before the answer comes takes back at its
    /// next start what the server may have made by then. A server that says no has made nothing.
    private func promised(_ tell: () async throws -> JSON) async throws -> JSON {
        let first = !kept.told
        if first { kept.told = true; keep() }
        do { return try await tell() } catch {
            if first, Self.isOff(error) { kept.told = false; keep() }
            throw error
        }
    }

    /// Whether the server has anything of this Mac: only then it is told that there is nothing any more.
    private func remember() {
        let some = !(toldHooks ?? []).isEmpty || !(toldEvents ?? []).isEmpty || (kept.told && (toldHooks == nil || toldEvents == nil))
        if kept.told != some { kept.told = some; keep() }
    }

    // MARK: the ticket

    private struct Pass { var line: URL; var hooks: URL; var ticket: String; var until: Date }
    private var pass: Pass?
    struct Refusal: LocalizedError { var status: Int; var message: String; var errorDescription: String? { message } }

    /// Only over an encrypted connection, or to this Mac itself (the checks).
    static func safe(_ u: URL?, _ scheme: String) -> Bool {
        guard let u, let host = u.host else { return false }
        return u.scheme == scheme + "s" || (u.scheme == scheme && ["127.0.0.1", "localhost"].contains(host))
    }

    private func ticket() async throws -> Pass {
        if let p = pass, p.until > Date() { return p }
        let j = try await server.ask("code_app_line", ["device": kept.device])
        guard let l = j.s("line").flatMap(URL.init(string:)), let h = j.s("hooks").flatMap(URL.init(string:)), let t = j.s("ticket"), Self.safe(l, "ws"), Self.safe(h, "http") else {
            throw HumanlikeMCP.Failure(message: "Your Humanlike server gave no line to this Mac.")
        }
        let p = Pass(line: l, hooks: h, ticket: t, until: Date().addingTimeInterval(max(60, j.n("expires_in") ?? 600) - 45))
        pass = p
        return p
    }

    // MARK: the line

    private var listening: Task<Void, Never>?
    private var line: LineSocket?
    /// Ended by this app, to begin again at once.
    private var renewed = false
    /// The server said hello on the line that is open.
    private var greeted = false

    private func listen() {
        guard listening == nil else { return }
        let t = Task { [weak self] in
            var fails = 0
            while !Task.isCancelled, let me = self, me.needsLine {
                var wait: TimeInterval
                if me.state != .open { me.state = .connecting }
                do {
                    let t = try await me.ticket()
                    let s = me.server.open(t.line, t.ticket), began = Date()
                    me.line = s
                    await me.hear(s)
                    if Task.isCancelled { return }
                    me.line = nil
                    if me.renewed { (me.renewed, fails, wait) = (false, 0, 0) }
                    else { (fails, wait) = me.after(s, fails, lasted: Date().timeIntervalSince(began)) }
                } catch {
                    if Task.isCancelled { return }
                    fails += 1
                    let off = Self.isOff(error)
                    me.state = off ? .off(Self.words(error)) : .trouble(Self.words(error))
                    wait = off ? 3600 : me.pause(fails)
                }
                guard me.needsLine else { break }
                if wait > 0 { await me.nap(wait) }
            }
            guard !Task.isCancelled, let me = self else { return }
            (me.listening, me.line) = (nil, nil)
            if me.needsLine { me.listen() } else { me.state = .idle }
        }
        listening = t
        tasks = tasks.filter { !$0.isCancelled } + [t]
    }

    /// Why a line ended decides how long the next one waits. Returns the failures in a row and the wait.
    private func after(_ s: LineSocket, _ before: Int, lasted: TimeInterval) -> (Int, TimeInterval) {
        let n = lasted > 60 ? 1 : before + 1
        if unsaved {
            state = .trouble("Can't save what comes in. Is the disk full?")
            return (n, pause(max(n, 5)))
        }
        switch (s.refused, s.closed) {
        case (403, _):
            state = .off(Self.notYet)
            return (n, 3600)
        case (_, 4000):
            state = .trouble("Another \(AppInfo.name) listens for this Mac")
            return (n, 1800)
        case (401, _), (_, 4001):       // its ticket is too old, or a day is over: a new one, at once
            pass = nil
            state = .connecting
            return (n, n < 3 ? 0 : pause(n))
        default:
            state = n < 3 ? .connecting : .trouble("Humanlike can't be reached")
            return (n, pause(n))
        }
    }

    private func pause(_ fails: Int) -> TimeInterval { min(300, firstWait * pow(2, Double(min(fails, 9) - 1))) * Double.random(in: 0.85...1.15) }

    /// Listens until the line ends, whoever ends it.
    private func hear(_ s: LineSocket) async {
        greeted = false
        let watch = Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled, !self.greeted { s.end(); return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(50))
                if Task.isCancelled { return }
                if await !s.alive() { s.end(); return }
                self.remind()
            }
        }
        defer { watch.cancel(); s.end() }
        while let text = try? await s.next() {
            guard let m = JSONText.decode(text) else { continue }
            switch m.s("type") {
            case "hello":
                (greeted, state, unsaved) = (true, .open, false)
                // What was wrong when it was last asked may be right by now.
                if answers.values.contains(where: { !$0.ok || $0.trouble != nil }), Date().timeIntervalSince(toldAt) > newest { toldEvents = nil; changed() } else { remind() }
                await missed(m, s)
            case "lost":
                await missed(m, s)
            case "events":
                let got = take(m.a("events") ?? [])
                if !got.isEmpty, (try? await s.say(JSONText.encode(["type": "got", "ids": got]))) == nil { return }
                // The server sends what is missing once more over the next line only.
                if unsaved { return }
            case "refused":
                // Without a time: one with the right signature came since.
                if let id = m.s("job").flatMap(UUID.init(uuidString:)) { hooks[id]?.refused = Self.moment(m.s("at")) }
            default: break
            }
        }
    }

    /// The Mac woke up, or the network is back: the old line is dead, whatever it says.
    private func again(after s: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(s))
            guard let me = self, me.work != nil else { return }
            if let l = me.line { me.renewed = true; l.end() }
            me.poke()
        }
    }
    private func look() async { if state == .open, let l = line, await !l.alive() { l.end() } }

    // MARK: waiting

    private var naps: [UUID: Task<Void, Never>] = [:]
    private func nap(_ s: TimeInterval) async {
        let id = UUID(), t = Task { try? await Task.sleep(for: .seconds(s)); return }
        naps[id] = t
        await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
        naps[id] = nil
    }
    /// Whatever waits for its next try goes on now.
    func poke() { naps.values.forEach { $0.cancel() } }

    private static func words(_ e: Error) -> String {
        if let r = e as? Refusal { return r.status == 403 ? notYet : r.message.clipped(160) }
        let t = e.localizedDescription
        if t.contains("Unknown tool") { return "Your Humanlike server can't start jobs yet" }
        if HumanlikeMCP.shut(e) { return "Your Humanlike link stopped working" }
        if HumanlikeMCP.off(e) { return "Your Humanlike server is switched off" }
        if passing(e) { return "Humanlike can't be reached" }
        return t.clipped(160)
    }
    private static func passing(_ t: String) -> Bool { ["unreachable", "didn't answer", "stopped", "isn't running", "Try again", "Rate limit"].contains { t.contains($0) } }
    /// Nobody said no: the server wasn't there, or couldn't answer just now.
    static func passing(_ e: Error) -> Bool { e is URLError || passing(e.localizedDescription) }
    /// The server said no: asking again in a few seconds changes nothing.
    private static func isOff(_ e: Error) -> Bool {
        if let r = e as? Refusal { return r.status == 403 || r.status == 422 }
        return e is HumanlikeMCP.Failure && (HumanlikeMCP.shut(e) || !passing(e.localizedDescription))
    }

    // MARK: what comes

    static let testMark = "coworker-code-test-"
    private var words: [String: UUID] = [:]
    /// A test of this app's own, seen in what a webhook got. A mail that holds these words is a mail.
    private static func test(_ j: JSON) -> String? {
        guard j.s("source") == "webhook", let t = j.s("text"), t.count < 200, let r = t.range(of: testMark + "[a-z0-9]{8}", options: .regularExpression) else { return nil }
        return String(t[r])
    }

    /// Whether it is what the job waits for: it may have been changed since, or somebody wants to start it with something else.
    private static func fits(_ j: JSON, _ t: JobTrigger?) -> Bool {
        t?.kind == .webhook ? j.s("source") == "webhook" : j.s("source") != "webhook" && t?.event != nil && j.s("event") == t?.event
    }

    /// Something couldn't be written down. It is still on the server.
    private var unsaved = false

    /// Written down, or known already, or for nobody here: the ids the server can forget.
    private func take(_ list: [Any]) -> [String] {
        var got: [String] = [], new = false
        for one in list {
            guard let j = one as? JSON, let id = j.s("id") else { continue }
            if let word = Self.test(j) { arrived(word); got.append(id); continue }
            guard let e = OutsideEvent(j), !kept.seen.contains(id), let job = jobs.first(where: { $0.id == e.job }), job.listens, Self.fits(j, job.trigger) else { got.append(id); continue }
            if j.s("source") == "webhook" { hooks[e.job]?.last = Self.moment(j.s("at")) ?? e.at }
            switch mail.keep(e) {
            case .no: unsaved = true
            case .full: got.append(id)
            case .here:
                kept.seen = (kept.seen + [id]).suffix(500)
                got.append(id)
                new = true
            }
        }
        if new { keep(); fresh() }
        return got
    }

    /// So many never came, ever: the server had no room for them, or they waited there for a week. It says so on every new
    /// line. For a job that is gone it needn't count any longer.
    private func missed(_ m: JSON, _ s: LineSocket) async {
        var gone: [String] = []
        for (id, n) in m.d("lost") ?? [:] {
            if let job = jobs.first(where: { $0.id == UUID(uuidString: id) && $0.trigger != nil }) { mail.missed(job.id, max(0, (n as? NSNumber)?.intValue ?? 0)) } else { gone.append(id) }
        }
        if !gone.isEmpty { try? await s.say(JSONText.encode(["type": "got", "ids": [String](), "gone": gone.sorted()] as JSON)) }
    }

    private var starting: Task<Void, Never>?
    /// Ten mails at once are one run: it waits a moment for the rest.
    private func fresh() {
        guard starting == nil else { return }
        let t = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.settle ?? 0))
            guard !Task.isCancelled, let me = self else { return }
            me.starting = nil
            for j in me.jobs where me.mail.waits[j.id] != nil { me.work?.start(j) }
        }
        starting = t
        tasks.append(t)
    }

    // MARK: a test call

    /// Calls the job's own address the way anyone would. It comes back over the line and starts no run.
    func test(_ job: UUID) async {
        guard let h = hooks[job], let u = URL(string: h.address), Self.safe(u, "http") else { tests[job] = .failed("No address yet"); return }
        let word = Self.testMark + UUID().uuidString.prefix(8).lowercased()
        words[word] = job
        let began = Date()
        tests[job] = .sent(began)
        do {
            let (status, said) = try await server.post(u, nil, ["test": word])
            guard status == 202 || status == 200 else { tests[job] = .failed(said.s("error") ?? "It answered \(status)."); return }
            if said.b("paused") == true { tests[job] = .failed("The job is paused."); return }
        } catch { tests[job] = .failed("Humanlike can't be reached"); return }
        try? await Task.sleep(for: .seconds(12))
        if case .sent(began)? = tests[job] { tests[job] = .failed(state == .open ? "Sent, but it didn't arrive" : "Sent. It arrives when this Mac is connected") }
    }

    private func arrived(_ word: String) {
        guard let job = words.removeValue(forKey: word) else { return }
        if case .sent(let at)? = tests[job] { tests[job] = .arrived(Date().timeIntervalSince(at)) } else { tests[job] = .arrived(0) }
    }
    func forgetTest(_ job: UUID) { tests[job] = nil }

    // MARK: pictures

    func demo(_ s: State, hooks h: [UUID: Hook] = [:], answers a: [UUID: Answer] = [:], tests t: [UUID: Test] = [:], untold u: [JobTrigger.Kind: String] = [:], orders o: [UUID: JSON] = [:]) {
        (state, hooks, answers, tests, untold, orders) = (s, h, a, t, u, o)
    }
}

// MARK: the real line

final class WebLine: NSObject, LineSocket {
    /// No cookies, no cache, nothing of it on the disk.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.urlCache = nil
        // It is quiet for hours between two events: whether it still answers is asked with pings.
        c.timeoutIntervalForRequest = 24 * 3600
        return URLSession(configuration: c)
    }()
    private let task: URLSessionWebSocketTask

    init(_ url: URL, ticket: String) {
        var r = URLRequest(url: url)
        r.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization")
        task = Self.session.webSocketTask(with: r)
        // One message holds up to 50 events; the system stops at one megabyte.
        task.maximumMessageSize = 32 * 1024 * 1024
        super.init()
        task.resume()
    }

    func next() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }
    func say(_ text: String) async throws { try await task.send(.string(text)) }
    func alive() async -> Bool {
        let t = task
        return await withCheckedContinuation { c in
            let once = Once()
            t.sendPing { e in if once.first() { c.resume(returning: e == nil) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if once.first() { c.resume(returning: false) } }
        }
    }
    func end() { task.cancel(with: .goingAway, reason: nil) }
    var closed: Int { task.closeCode.rawValue }
    var refused: Int? { (task.response as? HTTPURLResponse).flatMap { $0.statusCode == 101 ? nil : $0.statusCode } }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }
}
