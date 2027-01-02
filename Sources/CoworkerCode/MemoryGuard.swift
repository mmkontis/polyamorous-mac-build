import SwiftUI
import Darwin

/// A chat's command that would fill the Mac's memory is ended before it does, and the chat is told why.
///
/// What went wrong (25 Dec 2026): a chat ran two copies of a Python script whose table came out as every pixel times
/// every pixel, 120 GB each on a Mac with 48. macOS swapped until the disk was full and froze, once until the power
/// button. It counts everything a chat starts as this app's, so its Force Quit window said "Polyamorous (paused) 230 GB",
/// and every chat stood still.
///
/// macOS has no limit that would do: `taskpolicy -m` ends nothing, and `ulimit -v` only takes numbers above the 415 GB
/// of addresses every process reserves, counts each process alone and ends Chrome at its start. So this reads what the
/// chats' processes hold, twice a second (about 1 ms for 600 processes) and ten times while it climbs, on a queue of its own:
/// a main thread that waits for memory itself doesn't hold it up. Numpy takes 13 GB in one second, so once a second was late.
///
/// The user's own commands in the terminal panel, the app's helpers and other apps are never touched.
final class MemoryGuard: @unchecked Sendable {
    static let shared = MemoryGuard(kept: Paths.support.appendingPathComponent("chat-programs.json"))

    enum Why: Sendable, Equatable {
        case tooBig                      // one command over the limit
        case together(UInt64)            // none over the limit, but all the chats' commands together held this much, over `together`
        case macFull(UInt64)             // macOS ran out, and the chats' commands together held this much, over the limit
        case browsers(UInt64)            // memory was short, and the chats' unseen browsers together held this much, over `browserShare`
        case agent                       // the chat's CLI itself
    }

    struct Stopped: Sendable {
        var pid: Int32
        var chat: UUID?
        var conversation: String?        // when it left its chat before it was seen there: the CLI's own id of the chat,
        var mark = ""                    // and a word of its command line, to look for in what the chats ran
        var command: String
        var held: UInt64
        var limit: UInt64
        var why: Why
        var lowDisk = false
    }

    // MARK: the rules (pure, so `--units` can check them)

    /// Processes as one reading has them.
    struct Reading {
        var children: [Int32: [Int32]] = [:]
        var held: [Int32: UInt64] = [:]              // each alone

        /// What each process under `root` holds together with everything it started.
        func sums(_ root: Int32) -> [Int32: UInt64] {
            var order = [root], seen: Set<Int32> = [root], i = 0
            while i < order.count {
                for c in children[order[i]] ?? [] where seen.insert(c).inserted { order.append(c) }
                i += 1
            }
            var out: [Int32: UInt64] = [:]
            for p in order.reversed() {
                out[p] = (children[p] ?? []).reduce(held[p] ?? 0) { $0 + (out[$1] ?? 0) }
            }
            return out
        }

        /// The one to end in a command that holds too much: the deepest process that has most of it, so a script goes and
        /// the shell around it lives to say how it ended. Two big ones side by side go with the shell that runs them.
        func culprit(_ p: Int32, _ sums: [Int32: UInt64]) -> Int32 {
            var at = p
            while let next = (children[at] ?? []).first(where: { Double(sums[$0] ?? 0) >= 0.8 * Double(sums[at] ?? 0) }), (sums[at] ?? 0) > 0 { at = next }
            return at
        }

        /// The process in it that holds most by itself: the one to name.
        func biggest(_ p: Int32) -> Int32 { sums(p).keys.max { (held[$0] ?? 0, $1) < (held[$1] ?? 0, $0) } ?? p }
    }

    struct Order: Equatable { var pid: Int32; var why: Why; var held: UInt64 }

    /// What to end now. `agents`: the chats' CLIs; `detached`: commands of theirs that left them (nohup, &).
    /// `macFull`: macOS has been out of memory for some seconds, and nothing was ended for it just before.
    /// `crowded`: the same for all the commands together over `together`. `browsers`: the chats' unseen browsers, when they
    /// hold too much together while memory is short.
    static func decide(_ r: Reading, agents: [Int32], detached: [Int32], limit: UInt64, macFull: Bool, crowded: Bool = false, browsers: [Int32] = []) -> [Order] {
        guard limit > 0 else { return [] }
        var out: [Order] = [], all: UInt64 = 0
        var top: (pid: Int32, held: UInt64) = (0, 0)
        for (a, isAgent) in agents.map({ ($0, true) }) + detached.map({ ($0, false) }) {
            if isAgent, let own = r.held[a], own > limit { out.append(Order(pid: a, why: .agent, held: own)); continue }
            let sums = r.sums(a)
            for c in isAgent ? r.children[a] ?? [] : [a] {
                let held = sums[c] ?? 0
                all += held
                if held > top.held { top = (c, held) }
                guard held > limit else { continue }
                let p = r.culprit(c, sums)
                out.append(Order(pid: p, why: .tooBig, held: sums[p] ?? held))
            }
        }
        // When both totals are high, ending a renderer lets Chrome start it again. Close one whole browser first.
        let each = browsers.map { (pid: $0, held: r.sums($0)[$0] ?? 0) }
        if out.isEmpty, let b = each.max(by: { $0.held < $1.held }), b.held > 0 {
            out.append(Order(pid: b.pid, why: .browsers(each.reduce(0) { $0 + $1.held }), held: b.held))
        }
        // Many middling commands do it too. Only when they are what filled the Mac: with less than the limit in all of
        // them, something else did, and ending them would not help.
        if out.isEmpty, crowded || (macFull && all > limit), top.held > 0 {
            let sums = r.sums(top.pid), p = r.culprit(top.pid, sums)
            out.append(Order(pid: p, why: crowded ? .together(all) : .macFull(all), held: sums[p] ?? top.held))
        }
        return out
    }

    /// The browser's own process, not one of its helpers, as its name comes from the kernel (cut off after 15 letters).
    static func isBrowser(_ name: String) -> Bool {
        !name.contains(" He") && ["Google Chrome", "Chromium", "chrome-headless", "headless_shell"].contains(where: name.hasPrefix)
    }
    /// One that nobody looks at: without a window, or with a profile made for the moment. One with the user's pages is never ended.
    static func unseen(_ argv: [String]) -> Bool {
        guard !argv.contains(where: { $0.hasPrefix("--type=") }) else { return false }       // a helper under the browser's own name
        return argv.contains { $0 == "--headless" || $0.hasPrefix("--headless=") || ($0.hasPrefix("--user-data-dir=") && ["/tmp/", "/var/folders/"].contains(where: $0.contains)) }
            || argv.first.map { $0.hasSuffix("chrome-headless-shell") || $0.hasSuffix("headless_shell") } == true
    }

    /// What all the commands of all chats hold, without the chats' CLIs themselves.
    static func total(_ r: Reading, agents: [Int32], detached: [Int32]) -> UInt64 {
        agents.reduce(0) { n, a in n + (r.sums(a)[a] ?? 0) - (r.held[a] ?? 0) } + detached.reduce(0) { n, p in n + (r.sums(p)[p] ?? 0) }
    }

    // MARK: the setting

    static var ram: UInt64 { ProcessInfo.processInfo.physicalMemory }
    /// Half of the memory. A Mac with 16 GB or less gets three quarters: half of that is an ordinary build.
    static var usualShare: Double { ram <= 17_179_869_184 ? 0.75 : 0.5 }
    /// Settings › Chats; 0 is never.
    static func limit(_ share: Double, ram: UInt64 = MemoryGuard.ram) -> UInt64 { share > 0 ? UInt64(Double(ram) * min(share, 1)) : 0 }

    /// What all the chats' commands may hold together: three quarters of the memory, so macOS and the other apps keep a
    /// quarter. Without it several commands, each under its own limit, added up to 55 GB on a Mac with 48 (26 Dec 2026).
    static func together(_ limit: UInt64, ram: UInt64 = MemoryGuard.ram) -> UInt64 { limit > 0 ? max(limit, ram / 4 * 3) : 0 }

    /// What the chats' unseen browsers may hold together while memory is short: a third of it. Pages that draw in 3D take
    /// 2 to 6 GB each; on 1 Jan 2027 they held 25 GB of 48, each far under its own limit, and macOS ran out.
    /// With less than 2 GB left for swap, macOS could no longer add a swapfile and paused with only 5 GB
    /// in these browsers. Keep room for a smaller job. Disk space alone never ends anything.
    static func browserShare(_ limit: UInt64, ram: UInt64 = MemoryGuard.ram, lowDisk: Bool = false) -> UInt64 {
        guard limit > 0 else { return 0 }
        return lowDisk ? min(ram / 3, 4 << 30) : ram / 3
    }

    static func lowDisk(_ available: UInt64?) -> Bool { (available ?? .max) < (2 << 30) }

    /// Count blocks available now on the local swap volume, excluding space macOS might free later.
    private static func swapSpace() -> UInt64? {
        var fs = statfs()
        guard statfs("/System/Volumes/VM", &fs) == 0 else { return nil }
        return UInt64(fs.f_bavail) * UInt64(fs.f_bsize)
    }

    // MARK: watching

    struct Owners: Sendable {
        var conversations: [String: UUID] = [:]   // the CLI's conversation id to the chat in the app
        var servers: [String: UUID] = [:]         // a chat's server the app restarted itself, by pid and start
    }

    private var owners = Owners()

    private let queue = DispatchQueue(label: "coworker.memory-guard", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var agents: [Int32: UUID] = [:]          // the chats' CLIs, as the main thread last said
    private var limit: UInt64 = 0
    private var asked = false
    private var askedAt = 0.0
    private var fast = false

    private let ownPid: Int32
    private let responsibleFor: @Sendable (Int32) -> Int32
    private var chatOf: [String: UUID] = [:]         // processes seen under a chat, by pid and start: theirs still when they leave it
    private var others: Set<String> = []             // seen under the app and no chat: the terminal's, the app's helpers
    private var leftUs: [String: Bool] = [:]         // launchd's children: a chat's (true) or not
    private var ended: [String: Double] = [:]        // ended by us, and still going away (100 GB takes a few seconds)
    private var last: (at: Double, held: UInt64) = (0, 0)
    private var fullSince: Double?
    private var crowdedSince: Double?
    private var browsersSince: Double?
    private var restUntil = 0.0

    /// Which processes are the chats', for the next run of the app: a script goes on when the app starts again, macOS then says
    /// that it answers for itself, and the browsers it opened counted for nobody (seen 1 Jan 2027, after an update).
    private let kept: URL?
    private var keptLast: [String: UUID] = [:]     // after init, only on writing, and only after a successful save
    private var keptAt = -Double.infinity
    private static let writing = DispatchQueue(label: "coworker.memory-guard.kept", qos: .utility)

    init(ownPid: Int32 = getpid(), kept: URL? = nil, responsibleFor: @escaping @Sendable (Int32) -> Int32 = { MemoryGuard.answersFor($0) }) {
        self.responsibleFor = responsibleFor
        (self.ownPid, self.kept) = (ownPid, kept)
        guard let kept, let d = try? Data(contentsOf: kept), let all = try? JSONDecoder().decode([String: [String]].self, from: d) else { return }
        for (id, keys) in all { if let chat = UUID(uuidString: id) { for k in keys { chatOf[k] = chat } } }
        keptLast = chatOf
    }

    /// Every ten seconds at most, and not on the queue that watches: a full disk takes its time. A process is known by its pid and
    /// its start, so an old list never fits another one.
    private func keep(_ now: Double, force: Bool = false) {
        guard let kept, force || now - keptAt >= 10 else { return }
        keptAt = now
        Self.writing.async { [self, snapshot = chatOf] in
            guard snapshot != keptLast else { return }
            let all = Dictionary(grouping: snapshot.keys) { snapshot[$0]?.uuidString ?? "" }
            do {
                try JSONEncoder().encode(all).write(to: kept, options: .atomic)
                keptLast = snapshot
            } catch { /* Leave it due for the next save, even if the same programs are still running. */ }
        }
    }

    /// Catch programs started since the last save, before their CLIs get the quit signal. Only record ownership here.
    @MainActor func beforeQuit() {
        guard UserDefaults.standard.double(forKey: Prefs.memoryShare) > 0 else { return }
        let (live, known) = Self.running()
        finish(live, owners: known)
    }

    func finish(_ live: [Int32: UUID], owners: Owners = Owners()) {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            _ = track(.read(), live, owners)
            keep(ProcessInfo.processInfo.systemUptime, force: true)
            Self.writing.async { done.signal() }
        }
        // Do not hold up an update indefinitely when the disk has filled up.
        _ = done.wait(timeout: .now() + 1)
    }

    @MainActor func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            // Strict: macOS slows the timers of an app nobody looks at, and that is when the chats work.
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            t.setEventHandler { [weak self] in self?.tick() }
            t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(50))
            t.resume()
            timer = t
        }
    }

    private func tick() {
        // The chats and the setting come from the main thread, once a second and when it has a moment; until then the last ones count.
        let now = ProcessInfo.processInfo.systemUptime
        if !asked, now - askedAt >= 1 {
            (asked, askedAt) = (true, now)
            DispatchQueue.main.async { [self] in
                let ((a, o), l) = MainActor.assumeIsolated {
                    Self.tellAgents()
                    return (Self.running(), Self.limit(UserDefaults.standard.double(forKey: Prefs.memoryShare)))
                }
                queue.async { [self] in agents = a; owners = o; limit = l; asked = false }
            }
        }
        let level = Self.pressure()
        let low = level >= 2 && limit > 0 && Self.lowDisk(Self.swapSpace())
        for s in look(agents, limit: limit, macFull: level >= 4, short: level >= 2, lowDisk: low, owners: owners) {
            DispatchQueue.main.async { MainActor.assumeIsolated { MemoryGuard.tell(s) } }
        }
        let quick = growing
        if quick != fast {
            fast = quick
            timer?.schedule(deadline: .now() + (quick ? 0.1 : 0.5), repeating: quick ? 0.1 : 0.5, leeway: .milliseconds(quick ? 5 : 50))
        }
    }

    private(set) var growing = false

    private func track(_ table: ProcStats.Table, _ agents: [Int32: UUID], _ owners: Owners) -> ([Int32: UUID], [Int32]) {
        // A pid the main thread named a while ago may be another process by now: a chat's CLI is a child of this app.
        let live = agents.filter { table.infos[$0.key]?.ppid == ownPid }
        var next: [String: UUID] = [:]
        for (a, chat) in live { for p in table.tree(a) { if let i = table.infos[p] { next[i.key] = chat } } }
        var detached: [Int32] = []
        // A server restored for a chat is a command, even when the chat itself is asleep.
        for p in table.children[ownPid] ?? [] where live[p] == nil {
            guard let i = table.infos[p], let chat = owners.servers[i.key] else { continue }
            detached.append(p)
            for q in table.tree(p) { if let j = table.infos[q] { next[j.key] = chat } }
        }
        for p in table.tree(ownPid) where p != ownPid { if let i = table.infos[p], next[i.key] == nil { others.insert(i.key) } }
        // Those that left: known from before, or macOS says that this app answers for them and they came from no terminal.
        for p in table.children[1] ?? [] where p != ownPid {
            guard let i = table.infos[p] else { continue }
            let ours = leftUs[i.key] ?? (chatOf[i.key] != nil || (!others.contains(i.key) && responsibleFor(p) == ownPid && !Self.isSystem(p)))
            leftUs[i.key] = ours
            guard ours else { continue }
            detached.append(p)
            // A background command can leave before the first reading. Only after macOS links it to us may
            // its conversation identify the chat. A matching environment alone never makes a process ours.
            let tree = table.tree(p)
            let owner = chatOf[i.key] ?? tree.lazy.compactMap { q in
                Self.conversation(q).flatMap { owners.conversations[$0] }
            }.first
            for q in tree { if let j = table.infos[q], let chat = chatOf[j.key] ?? owner { next[j.key] = chat } }
        }
        others.subtract(next.keys)
        chatOf = next
        return (live, detached)
    }

    /// One reading, and what has to go is ended. Not on the main thread; the checks call it with processes of their own.
    /// `short`: macOS has begun to compress and swap. `browser`: for the checks, which have no browser to spare.
    func look(_ agents: [Int32: UUID], limit: UInt64, together: UInt64? = nil, browserShare: UInt64? = nil, macFull: Bool, short: Bool = false, lowDisk: Bool = false,
              owners: Owners = Owners(), browser: (Int32, String) -> Bool = { isBrowser($1) && unseen(ProcStats.args($0)) }, now: Double = ProcessInfo.processInfo.systemUptime) -> [Stopped] {
        guard limit > 0, !agents.isEmpty || !owners.servers.isEmpty || !owners.conversations.isEmpty || !chatOf.isEmpty || leftUs.values.contains(true) else {
            growing = false
            fullSince = nil
            crowdedSince = nil
            browsersSince = nil
            return []
        }
        let table = ProcStats.Table.read()
        let (live, detached) = track(table, agents, owners)
        keep(now)

        var r = Reading(children: table.children)
        for a in Array(live.keys) + detached {
            for p in table.tree(a) {
                guard let i = table.infos[p] else { continue }
                if let t = ended[i.key] {
                    if now - t > 5 { kill(p, SIGKILL); ended[i.key] = now }
                    continue
                }
                r.held[p] = ProcStats.usage(p)?.mem ?? 0
            }
        }
        let alive = Set(table.infos.values.map(\.key))
        ended = ended.filter { alive.contains($0.key) }
        others.formIntersection(alive)
        leftUs = leftUs.filter { alive.contains($0.key) }

        if macFull { fullSince = fullSince ?? now } else { fullSince = nil }
        let full = fullSince.map { now - $0 >= 3 } ?? false
        // A short peak of all of them together passes; three seconds of it don't.
        if Self.total(r, agents: Array(live.keys), detached: detached) > together ?? Self.together(limit) { crowdedSince = crowdedSince ?? now } else { crowdedSince = nil }
        let crowded = crowdedSince.map { now - $0 >= 3 } ?? false, rested = now >= restUntil
        // Browsers are only looked for while memory is short.
        let browsers = short ? r.held.keys.filter { p in table.infos[p].map { browser(p, $0.name) } == true } : []
        let ceiling = browserShare ?? Self.browserShare(limit, lowDisk: lowDisk)
        if short, browsers.reduce(0, { $0 + (r.sums($1)[$1] ?? 0) }) > ceiling { browsersSince = browsersSince ?? now } else { browsersSince = nil }
        let piled = browsersSince.map { now - $0 >= 3 } ?? false
        let orders = Self.decide(r, agents: Array(live.keys), detached: detached, limit: limit, macFull: full && rested, crowded: crowded && rested,
                                 browsers: piled && rested ? browsers : [])
        // Climbing: at a pace that would fill the limit within 24 seconds.
        let all = r.held.values.reduce(0, +)
        growing = now > last.at && Double(all) - Double(last.held) > Double(limit) / 24 * (now - last.at)
        last = (now, all)

        return orders.compactMap { o in
            guard let i = table.infos[o.pid] else { return nil }
            let whole: Bool = { if case .browsers = o.why { return true }; return false }()       // the browser, not its helper that draws
            let named = whole ? o.pid : r.biggest(o.pid), name = table.infos[named]?.name ?? i.name, argv = ProcStats.args(named)
            var s = Stopped(pid: o.pid, chat: chatOf[i.key], command: Self.words(argv, name: name), held: o.held, limit: limit, why: o.why, lowDisk: whole && lowDisk)
            if s.chat == nil {
                let whole = detached.map { table.tree($0) }.first { $0.contains(o.pid) } ?? [o.pid]
                s.conversation = whole.lazy.compactMap(Self.conversation).first
                s.mark = Self.mark(argv)
            }
            // Parents first: one that starts its child again must not get the chance.
            for p in table.tree(o.pid) where p > 1 && p != ownPid {
                guard let j = table.infos[p], ProcStats.info(p)?.started == j.started else { continue }
                kill(p, SIGKILL)
                ended[j.key] = now
            }
            // One at a time while the Mac is full or the chats hold too much together: what this one held has to come back first.
            restUntil = now + 10
            return s
        }
    }

    /// How short of memory macOS is: 1 is well, 2 it compresses and swaps, 4 it does all it can, and it isn't enough.
    static func pressure() -> Int32 {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 1
    }

    /// The app that answers for a process, as Force Quit adds them up. 0 when macOS doesn't say.
    private static let responsible: (@convention(c) (Int32) -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self) }
    static func answersFor(_ pid: Int32) -> Int32 { responsible?(pid) ?? 0 }
    /// macOS's own services that it runs for this app (Metal's compiler, Safari's) are not a chat's commands.
    private static func isSystem(_ pid: Int32) -> Bool { ["/System/", "/usr/libexec/"].contains(where: Lifecycle.executablePath(pid).hasPrefix) }

    /// The conversation a command was started from: Claude Code and Codex leave their id in its environment.
    private static func conversation(_ pid: Int32) -> String? {
        for v in ProcStats.environment(pid) { for k in ["CLAUDE_CODE_SESSION_ID=", "CODEX_THREAD_ID="] where v.hasPrefix(k) { return String(v.dropFirst(k.count)) } }
        return nil
    }

    /// The word that tells a command line from others: the longest of its arguments, without what a chat's record of it
    /// writes in another way (quotes, line breaks). Empty when there is none worth looking for.
    static func mark(_ argv: [String]) -> String {
        let w = argv.dropFirst().flatMap { $0.split { $0.isWhitespace || "\"'\\$`".contains($0) } }.max { $0.count < $1.count } ?? ""
        return w.count >= 6 ? String(w) : ""
    }

    /// A command as it is shown: on one line, short. "Python tools/hemview.py h0.jpg".
    static func words(_ argv: [String], name: String) -> String {
        ProcLabel.short(argv, name: name).split(whereSeparator: \.isWhitespace).joined(separator: " ").clipped(70)
    }

    // MARK: telling

    /// A chat may have left a command running even when its CLI is no longer there.
    @MainActor private static func running() -> ([Int32: UUID], Owners) {
        var out: [Int32: UUID] = [:], owners = Owners()
        for s in AppModel.shared.sessions.sessions {
            if let p = s.engine?.pid { out[p] = s.id }
            if let id = s.engineId ?? s.startedId, !id.isEmpty { owners.conversations[id] = s.id }
            for k in s.servers where k.on {
                if let p = k.pid, let t = k.began { owners.servers["\(p):\(t)"] = s.id }
            }
        }
        return (out, owners)
    }

    /// What a chat's agent still has to hear: it is told while it works. A chat at rest is not woken for it.
    @MainActor private static var untold: [UUID: [String]] = [:]

    @MainActor static func tell(_ x: Stopped) {
        let store = AppModel.shared.sessions
        let s = store.session(x.chat) ?? x.conversation.flatMap { id in store.sessions.first { $0.engineId == id } } ?? ran(x.mark, store.sessions)
        Diagnostics.write("Memory guard: ended \(x.command) (pid \(x.pid)), \(ActivityFormat.mem(x.held)) of \(ActivityFormat.mem(ram)), \(x.why)")
        AppModel.shared.notifyMemory(s, x)
        guard let s else { return }
        s.append(.note(row(x)))
        if x.why != .agent { untold[s.id, default: []].append(note(x)) }
        tellAgents()
    }

    /// The one chat with a CLI that ran something with this word in it lately; nil when none did, or more than one.
    @MainActor static func ran(_ mark: String, _ chats: [AgentSession]) -> AgentSession? {
        guard !mark.isEmpty else { return nil }
        let found = chats.filter { $0.engine?.pid != nil && $0.recent(60).contains { $0.kind == .tool && $0.toolInput?.contains(mark) == true } }
        return found.count == 1 ? found[0] : nil
    }

    /// With every tick: a chat that was at rest hears it once it works again.
    @MainActor static func tellAgents() {
        for (id, notes) in untold {
            guard let s = AppModel.shared.sessions.session(id) else { untold[id] = nil; continue }
            guard s.state.busy, s.engine?.isAlive == true else { continue }
            untold[id] = nil
            Task { await AppModel.shared.sessions.send(s, notes.joined(separator: "\n\n"), echo: false, program: true) }
        }
    }

    /// "24 GB", and "24.3 GB" where it isn't even.
    static func gb(_ b: UInt64) -> String { b >= 1 << 30 && b % (1 << 30) == 0 ? "\(b >> 30) GB" : ActivityFormat.mem(b) }

    /// The line in the chat.
    static func row(_ x: Stopped) -> String {
        let held = ActivityFormat.mem(x.held)
        switch x.why {
        case .tooBig: return "Stopped \(x.command): it used \(held) of memory, and a command may use \(gb(x.limit))"
        case .together(let all): return "Stopped \(x.command) (\(held)), the biggest one: all chats' commands together used \(ActivityFormat.mem(all)) of memory, and may use \(gb(together(x.limit)))"
        case .macFull(let all): return "Stopped \(x.command) (\(held)): the Mac was out of memory, and the chats' commands held \(ActivityFormat.mem(all)) of it"
        case .browsers(let all):
            if x.lowDisk { return "Stopped an unseen browser (\(held)). Memory was short and less than 2 GB was free for swap." }
            return "Stopped an unseen browser (\(held)), the biggest one: memory was short, and the chats' browsers held \(ActivityFormat.mem(all)) of it"
        case .agent: return "Ended this chat's agent: it used \(held) of memory. Your next message starts it again"
        }
    }

    /// What the agent hears.
    static func note(_ x: Stopped) -> String {
        let held = ActivityFormat.mem(x.held), whole = gb(ram)
        let head = "(From Coworker Code, not from the user.) "
        if case .together(let all) = x.why {
            return head + "All chats' commands together held \(ActivityFormat.mem(all)) of this Mac's \(whole), more than the \(gb(together(x.limit))) they may use, so the biggest one was ended: "
                + "`\(x.command)`, which you started. It held \(held). There is nothing wrong with it as such, and the exit code it ended with (137 as a rule) means only this. Run it again a little later, "
                + "with nothing else beside it, and in smaller parts if you can. Then go on with the task."
        }
        if case .macFull(let all) = x.why {
            return head + "This Mac was out of memory, so the biggest command of all chats was ended: `\(x.command)`, which you started. It held \(held), and all chats' "
                + "commands together \(ActivityFormat.mem(all)) of the Mac's \(whole). There is nothing wrong with it as such, and the exit code it ended with (137 as a rule) means only this. Run it again a little later, "
                + "with nothing else beside it, and in smaller parts if you can. Then go on with the task."
        }
        if case .browsers(let all) = x.why {
            if x.lowDisk {
                return head + "The Mac was short of memory with less than 2 GB free for swap. The chats' background browsers held \(ActivityFormat.mem(all)) together. "
                    + "The biggest one, `\(x.command)`, used \(held) and was stopped. Carry on with other work until pressure eases or space returns. "
                    + "Then run smaller jobs one at a time, using the Mac's queue for heavy commands if available. Close the browser when done."
            }
            return head + "This Mac was short of memory while the browsers all chats had started without a window held \(ActivityFormat.mem(all)) of its \(whole), so the biggest one was ended: "
                + "`\(x.command)`, which you started. It held \(held). There is nothing wrong with it as such. Start it again a little later, one at a time and through the Mac's queue for heavy commands if "
                + "there is one, and close it as soon as you have what you need. Then go on with the task."
        }
        return head + "The memory guard ended a command you started: `\(x.command)`. It held \(held), and one command may use \(gb(x.limit)) of this Mac's \(whole); "
            + "beyond that the Mac freezes for everyone. The exit code it ended with (137 as a rule) means only this. Don't run it again as it is: find out why it needs so much (often an array that comes "
            + "out far bigger than meant, a whole film or data set held at once, or several copies side by side), fix that or work in parts, and then go on with the task."
    }
}

/// Settings › Chats.
struct MemoryGuardSetting: View {
    @AppStorage(Prefs.memoryShare) private var share = MemoryGuard.usualShare

    var body: some View {
        Picker("Stop a command that uses more than", selection: $share) {
            ForEach([(0.25, "A quarter of the memory"), (0.5, "Half of the memory"), (0.75, "Three quarters")], id: \.0) { s, name in
                Text("\(name) (\(Int((Double(MemoryGuard.limit(s)) / 1_073_741_824).rounded())) GB)").tag(s)
            }
            Text("Never").tag(0.0)
        }
        .help("A command of a chat that grows past this is ended before the Mac runs out of memory and freezes. When all chats' commands together use more than three quarters, the biggest one is, and so is the biggest unseen browser when memory is short and the browsers hold a third of it. The chat says so, and its agent is told why.")
    }
}

extension ProcStats {
    /// A process's environment ("NAME=value"); empty where macOS keeps it to itself (Node, Apple's own programs).
    static func environment(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        return environment(buf[4..<size], argc: Int(argc))
    }

    /// The executable's path, one to eight zeros, the arguments, then the environment up to an empty string. (With a single zero, as after one
    /// path in eight by its length, the arguments were taken for the path and nothing was left: 27 Dec 2026.)
    static func environment(_ area: ArraySlice<UInt8>, argc: Int) -> [String] {
        let words = area.split(separator: 0, omittingEmptySubsequences: false).dropFirst().drop { $0.isEmpty }
        return words.dropFirst(argc).prefix { !$0.isEmpty }.map { String(decoding: $0, as: UTF8.self) }
    }
}
