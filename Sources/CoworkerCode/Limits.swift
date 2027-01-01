import Foundation

struct LimitWindow: Codable, Hashable, Identifiable {
    var id: String { key }
    var key: String
    var label: String
    var used: Double          // percent, 0...100
    var resetsAt: Date?
    var minutes: Int

    var left: Double { max(0, 100 - used) }
    var isShort: Bool { minutes <= 12 * 60 }
}

struct LimitSnapshot: Codable, Hashable {
    var at: Date
    var windows: [LimitWindow]
    var plan: String?
    var status: String?       // allowed, allowed_warning, rejected
    var error: String?
    var source: String
    var retryAt: Date? = nil
    var scoped: [LimitWindow]? = nil  // Claude: a model's own weekly limit (Fable). Shown, but kept out of routing,
                                      // which would otherwise stop every model when only that one is used up.
    var freeResets: Int? = nil        // Codex: free one-off "Full reset" credits the account holds (rateLimitResetCredits)
    var freeResetsExpire: Date? = nil // when the first of them expires
    var limitedUntil: Date? = nil     // the CLI said this account hit its limit; out until then (UsageMonitor.markLimited)
    var limitedAt: Date? = nil        // when it said so

    /// Whether what the CLI said of a limit still holds against a reading taken of every limit at `now`. A reading can lag a few
    /// minutes behind it. After that an account with room in all of them works: two stood as out until the end of their week with
    /// 5 % of it left, and answered when asked (26 Dec 2026). Marks from before that have no time of their own.
    func overruled(by reading: [LimitWindow], now: Date = Date()) -> Bool {
        guard limitedUntil != nil, !reading.isEmpty, now.timeIntervalSince(limitedAt ?? .distantPast) > 600 else { return false }
        return (reading + (scoped ?? [])).allSatisfy { $0.left >= 2 || $0.resetsAt.map { $0 <= now } == true }
    }

    static func failure(_ e: String, retryAt: Date? = nil) -> LimitSnapshot {
        LimitSnapshot(at: Date(), windows: [], plan: nil, status: nil, error: e, source: "", retryAt: retryAt)
    }

    /// The free resets it still holds, and the day the first of them is lost. Once that day has passed that one is gone, also
    /// before the next reading says so, and the others' days aren't known.
    func resetsLeft(now: Date = Date()) -> (count: Int, until: Date?)? {
        let gone = freeResetsExpire.map { $0 <= now } == true, n = (freeResets ?? 0) - (gone ? 1 : 0)
        return n > 0 ? (count: n, until: gone ? nil : freeResetsExpire) : nil
    }

    var maxUsed: Double { windows.map(\.used).max() ?? 0 }
    var binding: LimitWindow? { windows.max { $0.used < $1.used } }
    var limited: Bool {
        status == "rejected" || windows.contains { $0.used >= 99.5 } || (limitedUntil.map { $0 > Date() } ?? false)
    }
}

enum WindowNames {
    static func label(minutes: Int) -> String {
        switch minutes {
        case 300: return "5h"
        case 10080: return "Week"
        case 1440: return "Day"
        default: return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes)m"
        }
    }

    static let claude: [(key: String, label: String, minutes: Int)] = [
        ("five_hour", "5h", 300), ("seven_day", "Week", 10080),
        ("seven_day_opus", "Week · Opus", 10080), ("seven_day_sonnet", "Week · Sonnet", 10080),
    ]
}

/// Reads usage limits for every signed-in account and keeps a short history to estimate burn rates.
@MainActor
final class UsageMonitor: ObservableObject {
    @Published var snapshots: [String: LimitSnapshot] = [:]
    @Published var loading: Set<String> = []
    @Published var lastRefresh: Date?
    /// Models each Codex account's plan offers (from app-server model/list), to grey out the others in the picker.
    @Published var codexModels: [String: [String]] = [:]

    struct Sample: Codable { var t: Date; var u: Double }
    private(set) var history: [String: [String: [Sample]]] = [:]

    weak var accounts: AccountStore?
    private var timer: Timer?
    private let file = Paths.support.appendingPathComponent("limits.json")

    init() { load() }

    func startPolling() {
        timer?.invalidate()
        let minutes = max(2.0, UserDefaults.standard.double(forKey: Prefs.pollMinutes).nonZero ?? 5)
        timer = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshAll() }
        }
    }

    /// When each Claude account may be read again. Anthropic throttles the usage endpoint per account
    /// (Claude Code's own /usage shares it), so reads are spaced out and Retry-After is honored.
    @Published var nextRead: [String: Date] = [:]
    static let claudeSpacing: TimeInterval = 15 * 60

    func refreshAll(force: Bool = false) async {
        // A check's made-up accounts have no limits to read: each of its turns started a CLI to ask for them.
        guard let accounts, !accounts.testing else { return }
        let now = Date()
        let list = accounts.accounts.filter { a in
            guard accounts.isSignedIn(a.id), !a.isVPS else { return false }
            guard a.provider == .claude, let next = nextRead[a.id], next > now else { return true }
            // A forced refresh may skip the spacing, never a Retry-After.
            return force && snapshots[a.id]?.retryAt == nil
        }
        loading.formUnion(list.map(\.id))
        await withTaskGroup(of: (String, LimitSnapshot, String?, String?, [String]?).self) { g in
            for a in list { g.addTask { await Self.fetch(a) } }
            for await (id, snap, email, plan, models) in g {
                ingest(id, snap)
                scheduleNext(id, snap)
                accounts.applyMeta(id, email: email, plan: plan)
                if let models, !models.isEmpty { codexModels[id] = models }
                loading.remove(id)
            }
        }
        for a in accounts.accounts where a.isVPS { mirror(a.id) }
        lastRefresh = Date()
        save()
    }

    /// A VPS account and the local account it came from share one plan, so they share one reading.
    func mirror(_ id: String) {
        guard let accounts else { return }
        if let a = accounts.account(id), let src = a.limitsFrom {
            if let s = snapshots[src] { snapshots[id] = s }
        }
        for b in accounts.accounts where b.limitsFrom == id {
            if let s = snapshots[id] { snapshots[b.id] = s }
        }
    }

    func refresh(_ a: Account) async {
        // A check's own accounts have no limits to read: each of its turns started a program for that (190 MB, a dozen
        // at once on a busy Mac).
        if accounts?.testing == true { return }
        if a.isVPS { mirror(a.id); return }
        if a.provider == .claude, let next = nextRead[a.id], next > Date(), snapshots[a.id]?.retryAt != nil { return }
        loading.insert(a.id)
        let (id, snap, email, plan, models) = await Self.fetch(a)
        ingest(id, snap)
        scheduleNext(id, snap)
        accounts?.applyMeta(id, email: email, plan: plan)
        if let models, !models.isEmpty { codexModels[id] = models }
        loading.remove(a.id)
        save()
    }

    private func scheduleNext(_ id: String, _ s: LimitSnapshot) {
        guard id.hasPrefix("claude:") else { return }
        nextRead[id] = s.retryAt ?? Date().addingTimeInterval(Guests.isGuest(id: id) ? 60 : Self.claudeSpacing)
    }

    /// Merges a new reading. A failed reading keeps the last known windows and marks the error.
    func ingest(_ id: String, _ s: LimitSnapshot) {
        var merged = s
        // Claude's reset times land half a second before the minute (22:59:59.5 means 23:00): round them.
        merged.windows = merged.windows.map { var w = $0; w.resetsAt = w.resetsAt?.nearestMinute; return w }
        merged.scoped = merged.scoped?.map { var w = $0; w.resetsAt = w.resetsAt?.nearestMinute; return w }
        if let old = snapshots[id] {
            if merged.freeResets == nil {
                merged.freeResets = old.freeResets
                merged.freeResetsExpire = old.freeResetsExpire
            }
            if merged.scoped == nil { merged.scoped = old.scoped }
            // A limit the CLI reported stays until its reset: a reading taken meanwhile can lag behind it.
            if merged.limitedUntil == nil, let u = old.limitedUntil, u > Date() {
                if s.source != "session", old.overruled(by: s.windows) { merged.status = s.status }
                else { (merged.limitedUntil, merged.limitedAt) = (u, old.limitedAt) }
            }
            if s.windows.isEmpty {
                merged.at = old.at
                merged.windows = old.windows
                merged.plan = s.plan ?? old.plan
                merged.status = s.status ?? old.status
            } else if s.source == "session" {
                // A live event may carry one window only: keep the others, and keep any Retry-After still running.
                var byKey = Dictionary(uniqueKeysWithValues: old.windows.map { ($0.key, $0) })
                for w in s.windows { byKey[w.key] = w }
                merged.windows = old.windows.map { byKey[$0.key] ?? $0 } + s.windows.filter { w in !old.windows.contains { $0.key == w.key } }
                merged.plan = old.plan
                if let r = old.retryAt, r > Date() { merged.retryAt = r }
            }
        }
        snapshots[id] = merged
        guard merged.error == nil || !s.windows.isEmpty else { return }
        UsageRecorder.shared.note(id, s)
        var h = history[id] ?? [:]
        let cutoff = Date().addingTimeInterval(-8 * 86400)
        for w in s.windows {
            var arr = (h[w.key] ?? []).filter { $0.t > cutoff }
            if let last = arr.last, abs(last.u - w.used) < 0.01, Date().timeIntervalSince(last.t) < 600 { continue }
            arr.append(Sample(t: s.at, u: w.used))
            h[w.key] = Array(arr.suffix(600))
        }
        history[id] = h
    }

    /// Recent burn rate in percent per hour for one window, ignoring drops caused by resets.
    /// Made-up readings, for the pictures and the tests.
    func setForTests(_ snaps: [String: LimitSnapshot], _ readings: [String: [String: [Sample]]] = [:]) { snapshots = snaps; history = readings }

    func burnRate(_ id: String, _ key: String, lookback: TimeInterval, now: Date = Date()) -> Double? {
        guard let arr = history[id]?[key], arr.count >= 2 else { return nil }
        let from = now.addingTimeInterval(-lookback)
        let recent = arr.filter { $0.t >= from }
        guard recent.count >= 2 else { return nil }
        // Chats side by side tell older numbers between newer ones (60, 57, 60): only what goes over the highest so far was used.
        // A fall by half is a reset.
        var rise = 0.0, high = recent[0].u
        for r in recent.dropFirst() {
            if r.u < high / 2, high > 5 { high = 0 }
            if r.u > high { rise += r.u - high; high = r.u }
        }
        let hours = recent.last!.t.timeIntervalSince(recent.first!.t) / 3600
        guard hours > 0.05 else { return nil }
        return rise / hours
    }

    // MARK: Claude live events

    /// Claude Code emits rate_limit_event during a session. Its utilization is always a fraction, and goes past 1 at
    /// the limit: 1.02 is 102% (it used to be read as 1.02%, so a full account looked almost empty).
    nonisolated static func claudeEventWindows(_ info: JSON) -> [LimitWindow] {
        var windows: [LimitWindow] = []
        func add(_ key: String, _ w: JSON?) {
            // Only the limits that stop work: extra-usage windows ("seven_day_overage_included") showed as raw keys.
            guard let w, let u = w.n("utilization"), let meta = WindowNames.claude.first(where: { $0.key == key }) else { return }
            windows.append(LimitWindow(key: key, label: meta.label, used: min(100, max(0, u * 100)),
                                       resetsAt: Dates.epoch(w.n("resetsAt")), minutes: meta.minutes))
        }
        if let uw = info.d("unifiedWindows") {
            for (k, v) in uw { add(k, v as? JSON) }
        } else if let type = info.s("rateLimitType") {
            add(type, info)
        }
        // Rejected: the window it names is full, whatever its utilization says.
        if info.s("status") == "rejected", let type = info.s("rateLimitType"), let i = windows.firstIndex(where: { $0.key == type }) {
            windows[i].used = 100
        }
        return windows
    }

    func ingestClaudeEvent(_ accountId: String, _ info: JSON) {
        let windows = Self.claudeEventWindows(info)
        var snap = LimitSnapshot(at: Date(), windows: windows, plan: nil, status: info.s("status"), error: nil, source: "session")
        if let st = info.s("status"), st.hasPrefix("allowed") {
            // The account works again: a limit marked from the CLI's words is over.
            snapshots[accountId]?.limitedUntil = nil
            snapshots[accountId]?.limitedAt = nil
        } else if info.s("status") == "rejected" {
            (snap.limitedUntil, snap.limitedAt) = (windows.first { $0.used >= 100 }?.resetsAt, Date())
        }
        ingest(accountId, snap)
        if let src = accounts?.account(accountId)?.limitsFrom, let merged = snapshots[accountId] { snapshots[src] = merged }
        mirror(accountId)
        save()
    }

    /// The CLI said this account is out ("You've hit your 5-hour limit · resets 6:40pm (Europe/Athens)"). Routing
    /// takes it as limited until the reset it names (30 minutes when it names none), even when no live event came and
    /// the last reading still shows room.
    func markLimited(_ accountId: String, text: String?, now: Date = Date()) {
        guard !accountId.isEmpty else { return }
        let old = snapshots[accountId]
        // Told without a time, what is known of it counts: the reset it was marked with, or that of its full window. Half an hour
        // from now, said again every ten seconds for a CLI that sat there retrying, moved on and on: the account stayed out long
        // after its reset (25 Dec 2026).
        let known = [old?.limitedUntil].compactMap { $0 }.filter { $0 > now }.max()
            // Only one that is used up: with those under the reserve, 5 % left of a week kept an account out until the week's end.
            ?? old?.windows.filter { $0.left < 1.5 }.compactMap(\.resetsAt).filter { $0 > now }.max()
        let until = text.flatMap { Self.resetTime(in: $0, now: now) } ?? known ?? now.addingTimeInterval(1800)
        var snap = snapshots[accountId] ?? LimitSnapshot(at: now, windows: [], plan: nil, status: nil, error: nil, source: "session")
        snap.status = "rejected"
        snap.limitedUntil = max(until, snap.limitedUntil ?? until)
        snap.limitedAt = now
        snapshots[accountId] = snap
        if let src = accounts?.account(accountId)?.limitsFrom { snapshots[src] = snap }
        mirror(accountId)
        save()
    }

    /// The reset a limit message names: "resets 6:40pm (Europe/Athens)", "resets Dec 8, 10am (Europe/Athens)", or
    /// Codex's "try again at 3:15 PM". A time without a date is the next one after `now`.
    nonisolated static func resetTime(in text: String, now: Date = Date()) -> Date? {
        let pattern = #"(?:resets|try again at)\s+(?:(?:on\s+)?([A-Za-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*([AaPp][Mm])(?:\s*\(([^)]+)\))?"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func g(_ i: Int) -> String? { Range(m.range(at: i), in: text).map { String(text[$0]) } }
        guard let h = g(3).flatMap(Int.init), (1...12).contains(h) else { return nil }
        let minute = g(4).flatMap(Int.init) ?? 0
        let hour = h % 12 + (g(5)?.lowercased() == "pm" ? 12 : 0)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = g(6).flatMap { TimeZone(identifier: $0.trimmingCharacters(in: .whitespaces)) } ?? .current
        if let monthName = g(1), let day = g(2).flatMap(Int.init) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            let names = (f.shortMonthSymbols + f.monthSymbols).map { $0.lowercased() }
            guard let idx = names.firstIndex(of: monthName.lowercased()) else { return nil }
            let month = idx % 12 + 1
            var c = cal.dateComponents([.year], from: now)
            c.month = month; c.day = day; c.hour = hour; c.minute = minute
            guard var d = cal.date(from: c) else { return nil }
            if d < now.addingTimeInterval(-86400) { c.year = (c.year ?? 0) + 1; d = cal.date(from: c) ?? d }
            return d
        }
        guard let today = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return nil }
        return today > now ? today : cal.date(byAdding: .day, value: 1, to: today)
    }

    // MARK: Codex live events

    func ingestCodex(_ accountId: String, _ params: JSON) {
        let windows = Self.parseCodex(params)
        guard !windows.isEmpty else { return }
        ingest(accountId, LimitSnapshot(at: Date(), windows: windows, plan: nil, status: nil, error: nil, source: "session"))
        save()
    }

    // MARK: fetching

    nonisolated static func fetch(_ a: Account) async -> (String, LimitSnapshot, String?, String?, [String]?) {
        switch a.provider {
        case .claude:
            return (a.id, await fetchClaude(a), nil, nil, nil)
        case .codex:
            let (snap, email, plan, models) = await fetchCodex(a)
            return (a.id, snap, email, plan, models)
        case .antigravity:
            return (a.id, await fetchAntigravity(a), AntigravityEngine.signedInEmail(), nil, nil)
        }
    }

    /// `agy usage --output-format json`: per model group, a weekly and a 5-hour bucket with the fraction left.
    nonisolated static func fetchAntigravity(_ a: Account) async -> LimitSnapshot {
        guard let l = Launcher.agy(a, ["usage", "--output-format", "json"], cwd: nil) else { return .failure("Antigravity CLI (agy) not found.") }
        let r = await Shell.run(l, timeout: 30)
        guard let j = JSONText.decode(r.out.trimmed), j.s("status") == "SUCCESS" else {
            let why = (r.err.trimmed.isEmpty ? r.out : r.err).trimmed.clipped(200)
            return .failure(why.isEmpty ? "Antigravity returned no usage." : why)
        }
        let windows = parseAntigravity(j)
        return LimitSnapshot(at: Date(), windows: windows, plan: nil, status: nil,
                             error: windows.isEmpty ? "Antigravity returned no limits." : nil, source: "agy usage")
    }

    nonisolated static func parseAntigravity(_ j: JSON) -> [LimitWindow] {
        var out: [LimitWindow] = []
        for g in (j.d("command")?.d("data")?.a("groups") as? [JSON]) ?? [] {
            let group = (g.s("name") ?? "").hasPrefix("Gemini") ? "Gemini" : "Claude/GPT"
            for b in (g.a("buckets") as? [JSON]) ?? [] {
                guard let id = b.s("id"), let left = b.n("remaining_fraction") else { continue }
                let weekly = b.s("window") == "weekly" || id.hasSuffix("weekly")
                // A bucket nobody has touched reports a 1970 reset.
                let reset = Dates.parse(b.s("reset_time")).flatMap { $0.timeIntervalSince1970 > 86400 ? $0 : nil }
                out.append(LimitWindow(key: id, label: (weekly ? "Week" : "5h") + " · " + group,
                                       used: min(100, max(0, (1 - left) * 100)), resetsAt: reset, minutes: weekly ? 10080 : 300))
            }
        }
        return out
    }

    nonisolated static func fetchClaude(_ a: Account) async -> LimitSnapshot {
        if let host = a.host { return await fetchClaudeRemote(a, host: host) }
        if Guests.isGuest(a) { return await Guests.fetch(a) }
        guard let tok = await ClaudeKeychain.read(a) else {
            return .failure("No CLI sign-in in the Keychain for this profile.")
        }
        if let e = tok.expires, e < Date() {
            return .failure("The saved sign-in expired. It refreshes the next time Claude runs on this account.")
        }
        do {
            let j = try await usageRequest(token: tok.token)
            var s = parseClaude(j)
            s.plan = [tok.plan, tok.tier.map(prettyTier)].compactMap { $0 }.joined(separator: " · ")
            return s
        } catch let e as UsageError {
            return .failure(e.message, retryAt: e.retryAt)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    nonisolated static func prettyTier(_ t: String) -> String {
        if t.contains("max_20x") { return "Max 20x" }
        if t.contains("max_5x") { return "Max 5x" }
        return t.replacingOccurrences(of: "default_claude_", with: "").replacingOccurrences(of: "_", with: " ")
    }

    /// The same read-only endpoint Claude Code's /usage screen uses.
    nonisolated static func usageRequest(token: String) async throws -> JSON {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("CoworkerCode/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let j = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            if code == 401 { throw UsageError("Anthropic rejected the saved sign-in (401). Run any chat on it to refresh.") }
            if code == 429 {
                let secs = Double((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 900
                let at = Date().addingTimeInterval(min(max(secs, 60), 6 * 3600))
                throw UsageError("Anthropic limits how often usage can be read. Next reading after \(Dates.clock(at)); running chats keep it current meanwhile.", retryAt: at)
            }
            throw UsageError("Usage request failed (HTTP \(code)).")
        }
        return j
    }

    nonisolated static func parseClaude(_ j: JSON) -> LimitSnapshot {
        var windows: [LimitWindow] = []
        for meta in WindowNames.claude {
            guard let w = j.d(meta.key), let u = w.n("utilization") else { continue }
            windows.append(LimitWindow(key: meta.key, label: meta.label, used: min(100, u), resetsAt: Dates.parse(w.s("resets_at")), minutes: meta.minutes))
        }
        // The weekly limit of one model (Fable today) is only in limits[], as weekly_scoped; the old per-model keys are null.
        var scoped: [LimitWindow] = []
        for l in (j.a("limits") as? [JSON]) ?? [] where l.s("kind") == "weekly_scoped" {
            guard let u = l.n("percent_precise") ?? l.n("percent") else { continue }
            let name = l.d("scope")?.d("model")?.s("display_name") ?? "model"
            let key = "weekly_scoped." + name.lowercased()
            guard !scoped.contains(where: { $0.key == key }) else { continue }
            scoped.append(LimitWindow(key: key, label: "Week · \(name)", used: min(100, u), resetsAt: Dates.parse(l.s("resets_at")), minutes: 10080))
        }
        var snap = LimitSnapshot(at: Date(), windows: windows, plan: nil, status: nil, error: nil, source: "usage API")
        snap.scoped = scoped
        return snap
    }

    nonisolated static func fetchClaudeRemote(_ a: Account, host: String) async -> LimitSnapshot {
        let script = """
        import json,os,sys,urllib.request
        h=os.path.expanduser(sys.argv[1]); c=json.load(open(os.path.join(h,'.credentials.json')))['claudeAiOauth']
        r=urllib.request.Request('https://api.anthropic.com/api/oauth/usage',headers={'Authorization':'Bearer '+c['accessToken'],'anthropic-beta':'oauth-2025-04-20','User-Agent':'CoworkerCode/0.1'})
        print(urllib.request.urlopen(r,timeout=15).read().decode())
        """
        let cmd = "python3 -c " + Launcher.q(script) + " " + Launcher.qPath(a.home)
        let r = await Shell.run(Launcher.ssh(host, cmd), timeout: 30)
        guard r.ok, let j = JSONText.decode(r.out.trimmed) else {
            return .failure("Could not read limits on \(host): " + (r.err.trimmed.isEmpty ? "no answer" : r.err.trimmed.clipped(160)))
        }
        return parseClaude(j)
    }

    @MainActor
    static func fetchCodex(_ a: Account) async -> (LimitSnapshot, String?, String?, [String]?) {
        guard let l = Launcher.codex(a, ["app-server", "--listen", "stdio://"], cwd: nil) else {
            return (.failure("Codex CLI not found."), nil, nil, nil)
        }
        do {
            let rpc = try await CodexRPC.open(l, home: a.home)
            defer { rpc.stop() }
            let acct = (try? await rpc.request("account/read", ["refreshToken": false], timeout: 10)) as? JSON
            let lim = try await rpc.request("account/rateLimits/read", nil, timeout: 20) as? JSON ?? [:]
            let info = acct?.d("account")
            let windows = parseCodex(lim)
            let plan = (lim.d("rateLimits")?.s("planType")) ?? info?.s("planType")
            var snap = LimitSnapshot(at: Date(), windows: windows, plan: plan?.capitalized, status: nil,
                                     error: windows.isEmpty ? "Codex returned no limits." : nil, source: "app-server")
            // Free one-off resets ChatGPT grants now and then; the app shows them (redeeming one is for the user).
            if let rc = lim.d("rateLimitResetCredits") {
                let open = ((rc.a("credits") as? [JSON]) ?? []).filter { ($0.s("status") ?? "available") == "available" }
                snap.freeResets = Int(rc.n("availableCount") ?? Double(open.count))
                snap.freeResetsExpire = open.compactMap { Dates.epoch($0.n("expiresAt")) }.min()
            }
            let list = ((try? await rpc.request("model/list", ["limit": 50], timeout: 15)) as? JSON)?.a("data") as? [JSON]
            if let list { CodexModels.note(list, account: a.id) }
            let models = list?.filter { $0.b("hidden") != true }.compactMap { $0.s("model") ?? $0.s("id") }
            return (snap, info?.s("email"), plan?.capitalized, models)
        } catch {
            return (.failure(error.localizedDescription), nil, nil, nil)
        }
    }

    nonisolated static func parseCodex(_ j: JSON) -> [LimitWindow] {
        var snaps: [JSON] = []
        if let by = j.d("rateLimitsByLimitId"), !by.isEmpty {
            snaps = by.keys.sorted().compactMap { by[$0] as? JSON }
        } else if let r = j.d("rateLimits") {
            snaps = [r]
        } else if j["primary"] != nil || j["secondary"] != nil {
            snaps = [j]
        }
        var out: [LimitWindow] = []
        for s in snaps {
            let lid = s.s("limitId") ?? "codex"
            for slot in ["primary", "secondary"] {
                guard let w = s.d(slot), let u = w.n("usedPercent") else { continue }
                let minutes = Int(w.n("windowDurationMins") ?? (slot == "primary" ? 300 : 10080))
                var label = WindowNames.label(minutes: minutes)
                if lid != "codex" { label += " · " + (s.s("limitName") ?? lid) }
                out.append(LimitWindow(key: "\(lid).\(slot)", label: label, used: min(100, u), resetsAt: Dates.epoch(w.n("resetsAt")), minutes: minutes))
            }
        }
        return out
    }

    // MARK: persistence

    private struct Stored: Codable {
        var snapshots: [String: LimitSnapshot]
        var history: [String: [String: [Sample]]]
    }

    private func load() {
        guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder.iso.decode(Stored.self, from: data) else { return }
        // Readings saved before extra-usage windows were dropped.
        snapshots = s.snapshots.mapValues { var v = $0; v.windows.removeAll { $0.key.contains("overage") }; return v }
        // Marks of the builds before 74 that their own last reading speaks against.
        for (id, snap) in snapshots where snap.limitedAt == nil && snap.overruled(by: snap.windows) {
            snapshots[id]?.limitedUntil = nil
            if snap.status == "rejected" { snapshots[id]?.status = nil }
        }
        history = s.history
        for (id, snap) in snapshots { if let r = snap.retryAt, r > Date() { nextRead[id] = r } }
    }

    /// Encoded and written off the main thread (it holds weeks of readings: 440 KB, after every one).
    func save() {
        let stored = Stored(snapshots: snapshots, history: history), file = self.file
        SessionStore.saveQueue.async {
            guard let data = try? JSONEncoder.iso.encode(stored) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}

struct UsageError: LocalizedError {
    let message: String
    var retryAt: Date?
    init(_ m: String, retryAt: Date? = nil) { message = m; self.retryAt = retryAt }
    var errorDescription: String? { message }
}

extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}

extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
