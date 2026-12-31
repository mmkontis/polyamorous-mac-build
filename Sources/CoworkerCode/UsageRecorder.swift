import Combine
import CoreServices
import Foundation

// Keeps the ledger (UsageLedger.swift) up to date while the app runs. macOS tells which transcripts grew, two seconds after they
// did at most, and only what they have more is read. The first time it goes through every transcript there is, the newest chats
// first, a file at a time, so what is written meanwhile still comes in between.

@MainActor
final class UsageRecorder: ObservableObject {
    static let shared = UsageRecorder()

    /// What is being spent.
    @Published private(set) var now = UsageNow()
    /// How far the first reading is, from 0 to 1; nil once everything is read.
    @Published private(set) var reading: Double?
    /// Goes up when there is something new to show.
    @Published private(set) var tick = 0
    private(set) var running = false

    private let work = DispatchQueue(label: "usage.recorder", qos: .utility), ask = DispatchQueue(label: "usage.report", qos: .userInitiated)
    /// One connection writes, the other answers, so a page never waits for a transcript of gigabytes.
    nonisolated(unsafe) private(set) var ledger: UsageLedger?
    nonisolated(unsafe) private var reader: UsageLedger?
    /// Both on the ledger's queue.
    nonisolated(unsafe) private var catching = false
    nonisolated(unsafe) private var watched: [UsageRoot] = []
    /// What appeared while everything else was read: looked at after it.
    nonisolated(unsafe) private var missed: Set<String> = []
    nonisolated(unsafe) private var retrying = false
    /// How long after a write that failed (a full disk) it is tried again.
    nonisolated(unsafe) static var again = 60.0
    /// Which reading runs, and which is wanted: one of folders that are no longer the ones to read ends where it is, also in the
    /// middle of a file of gigabytes.
    nonisolated(unsafe) private var turn = 0
    nonisolated(unsafe) private var wanted = 0
    /// The folders that are reached through a link: macOS names what changed by where it really lies.
    nonisolated(unsafe) private var links: [(real: String, folder: String)] = []
    private var roots: [UsageRoot] = [], stream: FSEventStreamRef?
    /// The app's account to the ledger's: two profiles of one account are one there.
    private var keys: [String: String] = [:]
    private var dirty = false, waiting = false
    /// A check's own folders stay: a reading of a real account's limits that comes in meanwhile doesn't bring its folder along.
    private var fixed = false

    static var folder: URL { Paths.support.appendingPathComponent("usage", isDirectory: true) }

    // MARK: starting

    /// A check gives its own folders: the accounts here are real ones, and their chats are gigabytes.
    func start(at folder: URL? = nil, watching own: [UsageRoot]? = nil) {
        guard !running else { return }
        let folder = folder ?? Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("ledger.db").path
        guard let l = UsageLedger(path), let r = UsageLedger(path) else { return }
        (ledger, reader, running) = (l, r, true)
        l.stop = { [weak self] in self.map { $0.turn != $0.wanted } ?? true }
        refresh()   // what was recorded so far, before the new is read
        fixed = own != nil
        if let own { watch(own); return }
        look()
        let old = AppModel.shared.usage.history, keys = keys
        work.async {
            // The readings from before the ledger: the app kept eight days of them.
            guard l.meta("history") == nil else { return }
            // Codex's are in its own sessions.
            for (id, w) in old { for (key, win) in [("seven_day", "week"), ("five_hour", "short")] { if let k = keys[id] { for s in w[key] ?? [] { l.sample(account: k, win, s.t, s.u, resets: nil) } } } }
            l.setMeta("history", "1")
        }
    }

    func stop() {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
        (stream, roots, running) = (nil, [], false)
        wanted += 1
        work.sync {}
        ask.sync {}
        (ledger, reader) = (nil, nil)
    }

    /// The accounts' folders on this Mac. Those that belong to other apps stay theirs: macOS would ask about them.
    private static func roots(_ accounts: [Account], _ keys: [String: String]) -> [UsageRoot] {
        var out: [UsageRoot] = []
        func add(_ kind: UsageRoot.Kind, _ home: String, _ key: String) {
            guard !out.contains(where: { $0.home == home && $0.kind == kind }) else { return }
            out.append(UsageRoot(kind: kind, home: home, account: key))
        }
        for a in accounts where a.host == nil && (!a.home.hasPrefix(Paths.home + "/Library/") || a.home.hasPrefix(Paths.support.path)) {
            switch a.provider {
            case .claude: add(.claude, a.home, keys[a.id] ?? a.id)
            case .codex: add(.codex, a.home, keys[a.id] ?? a.id)
            case .antigravity: break
            }
        }
        return out
    }

    /// The account signed in at a home, as its CLI names it: it stays the same when the profile is renamed or signed in elsewhere.
    nonisolated static func key(_ a: Account) -> String {
        func json(_ p: String) -> [String: Any]? { FileManager.default.contents(atPath: p).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        switch a.provider {
        case .claude:
            let f = a.isDefaultHome ? a.home + ".json" : a.home + "/.claude.json"
            if let id = (json(f)?["oauthAccount"] as? [String: Any])?["accountUuid"] as? String, !id.isEmpty { return "claude:" + id }
        case .codex:
            if let id = (json(a.home + "/auth.json")?["tokens"] as? [String: Any])?["account_id"] as? String, !id.isEmpty { return "codex:" + id }
        case .antigravity: break
        }
        return a.id
    }

    /// Looks who is signed in where, and watches their folders when that changed.
    private func look() {
        guard !fixed else { return }
        let accounts = AppModel.shared.accounts.accounts.filter { $0.host == nil && $0.provider != .antigravity }
        keys = Dictionary(accounts.map { ($0.id, Self.key($0)) }, uniquingKeysWith: { a, _ in a })
        watch(Self.roots(accounts, keys))
    }

    func watch(_ new: [UsageRoot]) {
        guard running, new != roots, !new.isEmpty else { return }
        roots = new
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let call: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            Unmanaged<UsageRecorder>.fromOpaque(info).takeUnretainedValue().grew(list)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        if let s = FSEventStreamCreate(nil, call, &ctx, new.map(\.folder) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, flags) {
            FSEventStreamSetDispatchQueue(s, work)
            FSEventStreamStart(s)
            stream = s
        }
        catchUp(new)
    }

    /// Transcripts change places with shorter ones (OnePicture): nothing reads them meanwhile, and what was read stays read. Without
    /// a ledger that could be told they stay as they are.
    nonisolated func exchange(_ swap: () -> [(path: String, shift: OnePicture.Shift)]) {
        work.sync {
            guard let l = ledger else { return }
            l.shortened(swap())
        }
    }

    // MARK: reading

    /// On the ledger's queue.
    nonisolated private func grew(_ paths: [String]) {
        guard let l = ledger else { return }
        let roots = watched
        var n = 0
        for path in Set(paths) where path.hasSuffix(".jsonl") {
            let p = links.first { path.hasPrefix($0.real + "/") }.map { $0.folder + path.dropFirst($0.real.count) } ?? path
            // During the first reading a file nobody has read waits for its turn: its shorter copies come first.
            if catching, !l.knows(p) { missed.insert(p); continue }
            n += l.follow(p, roots)
        }
        retry(l)
        if n > 0 { Task { @MainActor in self.changed() } }
    }

    /// What couldn't be written is read once more, a minute later.
    nonisolated private func retry(_ l: UsageLedger) {
        guard l.trouble, !retrying, !catching else { return }
        l.trouble = false
        retrying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.again) {
            MainActor.assumeIsolated {
                self.retrying = false
                if self.running, self.ledger === l { self.catchUp(self.roots) }
            }
        }
    }

    /// Everything there is that wasn't read yet, a file at a time.
    private func catchUp(_ roots: [UsageRoot]) {
        guard let l = ledger else { return }
        let first = reader?.meta("read") == nil
        if first { reading = 0 }
        wanted += 1
        let mine = wanted
        work.async { [weak self] in
            guard let self, mine == self.wanted else { return }
            self.turn = mine
            self.catching = true
            self.watched = roots
            self.links = roots.compactMap { r in
                guard let c = realpath(r.folder, nil) else { return nil }
                defer { free(c) }
                let real = String(cString: c)
                return real == r.folder ? nil : (real, r.folder)
            }
            let list = l.pending(roots)
            self.next(l, roots, list[...], done: 0, of: max(1, list.reduce(0) { $0 + $1.size }), first: first)
        }
    }

    nonisolated private func next(_ l: UsageLedger, _ roots: [UsageRoot], _ list: ArraySlice<UsageLedger.Found>, done: Int, of all: Int, first: Bool) {
        var rest = list, done = done, n = 0
        let began = Date()
        while turn == wanted, -began.timeIntervalSinceNow < 0.5, let f = rest.popFirst() { n += l.take(f); done += f.size }
        let (left, d, new) = (rest, done, n)
        Task { @MainActor in
            guard self.roots == roots, self.ledger === l else { return }
            if first { self.reading = min(0.99, Double(d) / Double(all)) }
            if new > 0 { self.changed() }
            if !left.isEmpty { self.work.async { self.next(l, roots, left, done: d, of: all, first: first) }; return }
            self.finish(l, first: first)
        }
    }

    private func finish(_ l: UsageLedger, first: Bool) {
        let names = names(), support = Paths.support.path
        work.async {
            self.catching = false
            for p in self.missed { l.follow(p, self.watched) }
            self.missed = []
            let whole = !l.trouble
            self.retry(l)
            if first, whole {
                UsageMoves.read(support, account: { names[$0] }) { l.settle(chat: $0.sid, moves: $0.moves) }
                l.setMeta("read", "1")
            }
            Task { @MainActor in self.reading = nil; self.changed() }
        }
    }

    /// What the app has called each account.
    private func names() -> [String: String] {
        var out: [String: String] = [:]
        for a in AppModel.shared.accounts.accounts where a.provider == .claude { for n in [a.label, a.email, a.name].compactMap({ $0 }) where out[n] == nil { out[n] = keys[a.id] } }
        return out
    }

    // MARK: the limits

    /// The limits that stand for the whole subscription: not a single model's, nor what is paid beside it.
    nonisolated static func window(_ w: LimitWindow) -> String? {
        guard ["five_hour", "seven_day", "codex.primary", "codex.secondary"].contains(w.key) else { return nil }
        return w.minutes >= 10080 ? "week" : "short"
    }

    /// A reading of an account's limits: every one is kept, with its time.
    func note(_ id: String, _ s: LimitSnapshot) {
        guard running, let l = ledger, !s.windows.isEmpty else { return }
        if keys[id] == nil { look() }
        guard let k = keys[id] else { return }
        let list = s.windows.compactMap { w in Self.window(w).map { ($0, w) } }
        work.async { for (win, w) in list { l.sample(account: k, win, s.at, w.used, resets: w.resetsAt) } }
        changed()
    }

    // MARK: showing

    /// New rows: those who show them hear of it at most every two seconds.
    private func changed() {
        dirty = true
        guard !waiting else { return }
        waiting = true
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { self.waiting = false; if self.dirty { self.changed() } } }
    }

    func refresh() {
        dirty = false
        guard let r = reader else { return }
        ask.async {
            let n = r.now(today: Calendar.current.startOfDay(for: Date()))
            Task { @MainActor in if self.now != n { self.now = n }; self.tick += 1 }
        }
    }

    /// The accounts with their plan, its price and what is used of the week.
    func accounts() -> [UsageAccount] {
        let m = AppModel.shared, now = Date()
        var out: [UsageAccount] = []
        // Two accounts can share an email (one person in two teams): those say their own name too.
        let same = Dictionary(grouping: m.accounts.accounts.filter { $0.host == nil }, by: { $0.provider.rawValue + $0.label })
        for a in m.accounts.accounts where a.host == nil && a.provider != .antigravity {
            let key = keys[a.id] ?? a.id, s = m.usage.snapshots[a.id], w = s?.windows.first { Self.window($0) == "week" }
            let over = w?.resetsAt.map { $0 <= now } ?? false, plan = s?.plan ?? a.plan
            let one = UsageAccount(key: key, name: a.name != a.label && (same[a.provider.rawValue + a.label]?.count ?? 0) > 1 ? "\(a.label) (\(a.name))" : a.label, provider: a.provider.rawValue, plan: plan, month: UsagePlanPrice.of(key) ?? UsagePrices.month(provider: a.provider.rawValue, plan: plan),
                                   used: over ? 0 : w?.used, resets: over ? nil : w?.resetsAt)
            if let i = out.firstIndex(where: { $0.key == key }) { if out[i].used == nil { out[i] = one } } else { out.append(one) }
        }
        return out
    }

    func report(_ range: UsageRange) async -> UsageReport? {
        guard let r = reader else { return nil }
        let accounts = accounts()
        return await withCheckedContinuation { c in
            ask.async {
                let now = Date(), from = range.from(now, first: r.first())
                c.resume(returning: r.report(from: from, to: now.addingTimeInterval(1), hours: range == .today, accounts: accounts))
            }
        }
    }
}

enum UsageRange: String, CaseIterable, Identifiable {
    case today = "Today", week = "7 days", month = "30 days", all = "All"
    var id: String { rawValue }
    static let key = "usageRange"

    func from(_ now: Date, first: Date?) -> Date {
        let cal = Calendar.current, day = cal.startOfDay(for: now)
        switch self {
        case .today: return day
        case .week: return cal.date(byAdding: .day, value: -6, to: day) ?? day
        case .month: return cal.date(byAdding: .day, value: -29, to: day) ?? day
        case .all: return cal.startOfDay(for: first ?? day)
        }
    }
}

/// What you say a month of an account costs, where the list price isn't yours (paid for a year, another currency, a discount).
enum UsagePlanPrice {
    static let key = "usagePlanPrices"
    static func of(_ account: String) -> Double? { (UserDefaults.standard.dictionary(forKey: key)?[account] as? NSNumber)?.doubleValue }
    static func set(_ account: String, _ v: Double?) {
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[account] = v
        UserDefaults.standard.set(d, forKey: key)
    }
}
