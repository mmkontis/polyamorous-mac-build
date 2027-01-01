import SwiftUI
import AppKit
import Darwin

// The activity monitor: every agent CLI this app runs, one row each, with what it is doing, how long its turn has run,
// its CPU and memory (with the processes it started: MCP servers, commands), its background work and sub-agents, and
// Pause and Stop. Agent processes an earlier run left behind (their app is gone) show too, with Stop. A side panel tab
// (the health layout, docs/upgrades/trust) and a window from Window › Activity Monitor (⌥⌘M; docs/upgrades/control),
// where every other program of the Mac is too, with its GPU (Programs.swift).
//
// Process stats are read every 2 seconds on a background queue (libproc: proc_listpids, proc_pidinfo,
// proc_pid_rusage) and published as one small snapshot. Nothing here waits on a process on the main thread; signals
// (pause, resume, stop) are sent from the same background queue.

// MARK: - Reading processes (any thread)

enum ProcStats {
    struct Info: Sendable, Hashable {
        var pid: Int32
        var ppid: Int32
        var stopped: Bool
        var name: String
        var started: UInt64          // seconds since 1970, with pid a key that survives pid reuse
        var key: String { "\(pid):\(started)" }
    }

    /// Every process of this user.
    static func ownPids() -> [Int32] {
        let uid = getuid()
        let need = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard need > 0 else { return [] }
        var buf = [Int32](repeating: 0, count: Int(need) / 4 + 64)
        let got = buf.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_UID_ONLY), uid, $0.baseAddress, Int32($0.count)) }
        return Array(buf.prefix(max(0, Int(got)) / 4)).filter { $0 > 0 }
    }

    static func info(_ pid: Int32) -> Info? {
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size else { return nil }
        var name = cString(b.pbi_name)
        if name.isEmpty { name = cString(b.pbi_comm) }
        return Info(pid: pid, ppid: Int32(b.pbi_ppid), stopped: b.pbi_status == 4 /* SSTOP */, name: name, started: b.pbi_start_tvsec)
    }

    private static func cString<T>(_ t: T) -> String {
        withUnsafeBytes(of: t) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static let timebase: (UInt64, UInt64) = {
        var t = mach_timebase_info()
        mach_timebase_info(&t)
        return (UInt64(max(1, t.numer)), UInt64(max(1, t.denom)))
    }()

    /// CPU time used so far (nanoseconds) and the memory footprint (what Activity Monitor shows as Memory).
    static func usage(_ pid: Int32) -> (cpu: UInt64, mem: UInt64)? {
        var ri = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return nil }
        return ((ri.ri_user_time + ri.ri_system_time) * timebase.0 / timebase.1, ri.ri_phys_footprint)
    }

    /// The process's arguments (argv), read from the kernel.
    static func args(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }       // the executable's path
        while i < size, buf[i] == 0 { i += 1 }       // and its padding
        var out: [String] = []
        while out.count < Int(argc), i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }

    /// The process table of this user: each process and its children.
    struct Table {
        var infos: [Int32: Info] = [:]
        var children: [Int32: [Int32]] = [:]

        static func read() -> Table {
            var t = Table()
            for p in ownPids() { if let i = info(p) { t.infos[p] = i; t.children[i.ppid, default: []].append(p) } }
            return t
        }

        /// The root and everything under it, parents before their children.
        func tree(_ root: Int32) -> [Int32] {
            guard infos[root] != nil else { return [] }
            var out = [root], i = 0
            while i < out.count {
                out += (children[out[i]] ?? []).filter { !out.contains($0) }
                i += 1
                if out.count > 2000 { break }
            }
            return out
        }
    }

    /// Sends a signal to a process and everything under it (children first for SIGSTOP and SIGTERM, so a parent
    /// never sees a child die while it is still running; the root first for SIGCONT).
    static func signalTree(_ root: Int32, _ sig: Int32, table: Table = .read()) {
        let pids = table.tree(root)
        for p in (sig == SIGCONT ? pids : pids.reversed()) where p > 1 && p != getpid() { kill(p, sig) }
    }
}

/// Short command lines for display: the program's name and its arguments, without long paths.
enum ProcLabel {
    static func short(_ argv: [String], name: String) -> String {
        guard let first = argv.first else { return name }
        let exe = (first as NSString).lastPathComponent
        var rest = argv.dropFirst().prefix(6).map { a -> String in
            a.hasPrefix("/") && a.count > 24 ? (a as NSString).lastPathComponent : a
        }.joined(separator: " ")
        if rest.count > 80 { rest = String(rest.prefix(80)) + "…" }
        return rest.isEmpty ? exe : exe + " " + rest
    }
}

// MARK: - Sampling (a background queue)

/// Agent processes paused from the monitor, by root pid, readable from atexit: a quit resumes them, so the SIGTERM
/// the quit sends them is delivered (a stopped process holds signals until it continues).
enum PausedAgents {
    nonisolated(unsafe) private static var roots: Set<Int32> = []
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hooked = false

    static func add(_ pid: Int32) {
        lock.lock(); roots.insert(pid)
        if !hooked { hooked = true; atexit { PausedAgents.resumeAll() } }
        lock.unlock()
    }
    static func remove(_ pid: Int32) { lock.lock(); roots.remove(pid); lock.unlock() }
    static var all: Set<Int32> { lock.lock(); defer { lock.unlock() }; return roots }
    static func resumeAll() {
        let r = all
        guard !r.isEmpty else { return }
        let table = ProcStats.Table.read()
        for p in r { ProcStats.signalTree(p, SIGCONT, table: table) }
        lock.lock(); roots.removeAll(); lock.unlock()
    }
}

final class ActivitySampler: @unchecked Sendable {
    struct Proc: Sendable, Hashable, Identifiable {
        var pid: Int32
        var name: String
        var command: String          // the full command line (matching background commands)
        var label: String            // short, for display
        var cpu: Double
        var mem: UInt64
        var id: Int32 { pid }
    }

    struct Tree: Sendable {
        var root: Int32
        var cpu: Double = 0
        var mem: UInt64 = 0
        var stopped = false
        var procs: [Proc] = []       // the root first
    }

    struct Orphan: Sendable, Identifiable, Hashable {
        var pid: Int32
        var session: UUID?
        var name: String
        var label: String
        var cpu: Double
        var mem: UInt64
        var procs: Int
        var started: Date
        var id: Int32 { pid }
    }

    struct Snapshot: Sendable {
        var at = Date()
        var trees: [Int32: Tree] = [:]
        var orphans: [Orphan] = []
        var appMem: UInt64 = 0
        var appCPU: Double = 0
        var freezesToday = 0
    }

    private var lastCPU: [String: UInt64] = [:]
    private var lastAt: UInt64 = 0
    private var argsCache: [String: [String]] = [:]
    private var agentVerdict: [String: UUID?] = [:]      // launchd's children: an agent CLI (with its session) or nil
    private var notAgent: Set<String> = []
    private var logStamp: Date?
    private var logFreezes = 0
    let ownPid: Int32
    let logURL: URL

    init(ownPid: Int32 = getpid(), logURL: URL = Diagnostics.log) {
        self.ownPid = ownPid
        self.logURL = logURL
    }

    private func args(_ i: ProcStats.Info) -> [String] {
        if let a = argsCache[i.key] { return a }
        let a = ProcStats.args(i.pid)
        argsCache[i.key] = a
        return a
    }

    /// One reading: each root's tree, this app, and agent CLIs whose app is gone.
    func sample(roots: [Int32]) -> Snapshot {
        let table = ProcStats.Table.read()
        let now = DispatchTime.now().uptimeNanoseconds
        let dt = lastAt > 0 && now > lastAt ? Double(now - lastAt) : 0
        lastAt = now
        var seen: [String: UInt64] = [:]
        func use(_ i: ProcStats.Info) -> (cpu: Double, mem: UInt64) {
            guard let u = ProcStats.usage(i.pid) else { return (0, 0) }
            seen[i.key] = u.cpu
            guard dt > 0 else { return (0, u.mem) }
            if let before = lastCPU[i.key] { return (Double(u.cpu >= before ? u.cpu - before : 0) / dt * 100, u.mem) }
            // Started since the last reading: all its CPU time falls in this one.
            let age = Date().timeIntervalSince1970 - TimeInterval(i.started)
            return age <= dt / 1e9 + 1 ? (min(Double(u.cpu) / dt * 100, 100 * Double(ProcessInfo.processInfo.activeProcessorCount)), u.mem) : (0, u.mem)
        }
        func tree(_ root: Int32) -> Tree? {
            guard let ri = table.infos[root] else { return nil }
            var t = Tree(root: root, stopped: ri.stopped)
            for p in table.tree(root) {
                guard let i = table.infos[p] else { continue }
                let u = use(i)
                let a = args(i)
                t.procs.append(Proc(pid: p, name: i.name, command: a.joined(separator: " "), label: ProcLabel.short(a, name: i.name), cpu: u.cpu, mem: u.mem))
                t.cpu += u.cpu
                t.mem += u.mem
            }
            return t
        }

        var s = Snapshot()
        // A root paused here that runs again (a message sent to it continues it) brings its children back too.
        for r in PausedAgents.all {
            guard let i = table.infos[r] else { PausedAgents.remove(r); continue }
            if !i.stopped { ProcStats.signalTree(r, SIGCONT, table: table); PausedAgents.remove(r) }
        }
        for r in Set(roots) { if let t = tree(r) { s.trees[r] = t } }
        if let me = table.infos[ownPid] { let u = use(me); s.appMem = u.mem; s.appCPU = u.cpu }
        // Orphans: launchd adopted them (their parent is gone) and their arguments name a session (Lifecycle).
        for (pid, i) in table.infos where i.ppid == 1 && pid != ownPid {
            if notAgent.contains(i.key) { continue }
            let id: UUID?
            if let v = agentVerdict[i.key] { id = v } else {
                let a = ProcStats.args(pid)
                let line = a.joined(separator: " ")
                guard line.contains("COWORKER_SESSION"), !Lifecycle.executablePath(pid).hasSuffix("/CoworkerCode") else {
                    notAgent.insert(i.key); continue
                }
                id = Lifecycle.sessionId(inCommand: line)
                agentVerdict[i.key] = .some(id)
                argsCache[i.key] = a
            }
            guard let t = tree(pid) else { continue }
            s.orphans.append(Orphan(pid: pid, session: id, name: i.name, label: t.procs.first?.label ?? i.name, cpu: t.cpu, mem: t.mem,
                                    procs: t.procs.count, started: Date(timeIntervalSince1970: TimeInterval(i.started))))
        }
        s.orphans.sort { $0.started < $1.started }
        lastCPU = seen
        // Forget what belongs to processes that are gone.
        let live = Set(table.infos.values.map(\.key))
        argsCache = argsCache.filter { live.contains($0.key) }
        agentVerdict = agentVerdict.filter { live.contains($0.key) }
        notAgent = notAgent.filter { live.contains($0) }
        s.freezesToday = freezes()
        return s
    }

    private func freezes() -> Int {
        let m = (try? logURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let today = Calendar.current.startOfDay(for: Date())
        if m != nil, m == logStamp, (logStamp ?? .distantPast) >= today { return logFreezes }
        logStamp = m
        let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        logFreezes = Self.freezes(inLog: text, day: Date())
        return logFreezes
    }

    /// Freezes on `day` in exits.log: "The main thread has been blocked for N s" lines, where the lines a long freeze
    /// writes once a minute (4 s, 64 s, 125 s…) count as one.
    static func freezes(inLog text: String, day: Date, calendar: Calendar = .current) -> Int {
        let iso = ISO8601DateFormatter()
        var starts: [Date] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let r = line.range(of: "blocked for "), let stamp = line.split(separator: " ").first,
                  let d = iso.date(from: String(stamp)), calendar.isDate(d, inSameDayAs: day) else { continue }
            let secs = Double(line[r.upperBound...].prefix { $0.isNumber }) ?? 0
            let start = d.addingTimeInterval(-secs)
            if !starts.contains(where: { abs($0.timeIntervalSince(start)) < 30 }) { starts.append(start) }
        }
        return starts.count
    }
}

/// Disk the app's data takes (the health panel's Disk lines), read on the background queue now and then.
struct DiskUse: Sendable, Hashable, Identifiable {
    var name: String
    var bytes: UInt64
    var id: String { name }

    /// Not the agents' own transcripts: the copies in the accounts' folders share their space, so any sum of them misleads.
    static func read() -> [DiskUse] {
        [DiskUse(name: "Worktrees", bytes: size(URL(fileURLWithPath: Paths.home + "/.coworker-code/worktrees"))),
         DiskUse(name: "Chats", bytes: ["sessions", "sessions.json", "older", "heads", "chat-words", "sub-sessions"].reduce(0) { $0 + size(Paths.support.appendingPathComponent($1)) }),
         DiskUse(name: "Pictures", bytes: size(ToolImages.folder) + size(Attachments.folder)),
         DiskUse(name: "Shown files", bytes: size(KeptFiles.folder)),
         DiskUse(name: "Hang samples", bytes: size(Diagnostics.hangs))]
    }

    /// Bytes on disk under a folder (or a file), without following links; stops after 300,000 files.
    static func size(_ url: URL) -> UInt64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        if let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { return UInt64(v.totalFileAllocatedSize ?? 0) }
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: UInt64 = 0, n = 0
        for case let f as URL in e {
            n += 1
            if n > 300_000 { break }
            if let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true { total += UInt64(v.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}

// MARK: - The monitor (main actor: small snapshots in, buttons out)

@MainActor
final class ActivityMonitor: ObservableObject {
    static let shared = ActivityMonitor()

    @Published private(set) var snap = ActivitySampler.Snapshot()
    @Published private(set) var disk: [DiskUse] = []
    /// Recent CPU per session (the sparklines), and the totals' for the health cards; 30 readings, one per 2 s.
    private(set) var history: [UUID: [Double]] = [:]
    private(set) var cpuHistory: [Double] = []
    private(set) var memHistory: [Double] = []
    /// Screenshots and checks: a test process stands in for a session's CLI.
    var demoPids: [UUID: Int32] = [:]

    private let queue = DispatchQueue(label: "coworker.activity-monitor", qos: .utility)
    private let sampler = ActivitySampler()
    private var watchers = 0
    private var timer: Timer?
    private var inFlight = false
    private var nextDisk = Date.distantPast

    private var store: SessionStore { AppModel.shared.sessions }

    func pid(_ s: AgentSession) -> Int32? { demoPids[s.id] ?? s.engine?.pid }

    /// A view showing the monitor appeared: sampling runs while at least one is on screen.
    func watch() {
        watchers += 1
        guard timer == nil else { return }
        tick()
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { ActivityMonitor.shared.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func unwatch() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { timer?.invalidate(); timer = nil }
    }

    /// The sessions with a CLI: those with a process on this Mac, and turns running elsewhere (the VPS).
    var sessions: [AgentSession] {
        store.sessions.filter { s in demoPids[s.id] != nil || (s.engine != nil && (s.engine?.pid != nil || s.state.busy)) }
            .sorted { a, b in
                if a.state.busy != b.state.busy { return a.state.busy }
                return (a.turnStart ?? a.updated) > (b.turnStart ?? b.updated)
            }
    }

    func tree(_ s: AgentSession) -> ActivitySampler.Tree? { pid(s).flatMap { snap.trees[$0] } }

    func tick() {
        guard !inFlight else { return }
        inFlight = true
        let roots = sessions.compactMap(pid)
        let wantDisk = Date() >= nextDisk
        if wantDisk { nextDisk = Date().addingTimeInterval(600) }      // tens of thousands of files
        let sampler = sampler
        queue.async {
            let s = sampler.sample(roots: roots)
            let d = wantDisk ? DiskUse.read() : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { ActivityMonitor.shared.publish(s, disk: d) } }
        }
    }

    private func publish(_ s: ActivitySampler.Snapshot, disk d: [DiskUse]?) {
        inFlight = false
        var h: [UUID: [Double]] = [:]
        var cpu = s.appCPU
        var mem = Double(s.appMem)
        for ses in sessions {
            guard let t = pid(ses).flatMap({ s.trees[$0] }) else { continue }
            h[ses.id] = Array(((history[ses.id] ?? []) + [t.cpu]).suffix(30))
            cpu += t.cpu
            mem += Double(t.mem)
        }
        history = h
        cpuHistory = Array((cpuHistory + [cpu]).suffix(30))
        memHistory = Array((memHistory + [mem]).suffix(30))
        if let d { disk = d }
        snap = s
    }

    var totalCPU: Double { cpuHistory.last ?? 0 }
    var agentsMem: UInt64 { snap.trees.values.reduce(0) { $0 + $1.mem } }

    // MARK: buttons

    /// Pause: SIGSTOP to the CLI and everything it started. Resume: SIGCONT. A message sent to a paused chat continues
    /// it by itself (ClaudeEngine.send), and the next reading continues its children too.
    func setPaused(_ s: AgentSession, _ on: Bool) {
        guard let root = pid(s) else { return }
        signal(root, on ? SIGSTOP : SIGCONT)
        if on { PausedAgents.add(root) } else { PausedAgents.remove(root) }
    }

    func paused(_ s: AgentSession) -> Bool { tree(s)?.stopped ?? false }

    func pauseAll(_ on: Bool) {
        for s in sessions where pid(s) != nil && (on ? !paused(s) : paused(s)) { setPaused(s, on) }
    }

    /// Stop: a turn running is stopped as the chat's own Stop does; an idle CLI is ended (its memory freed; the chat
    /// starts it again with the next message). A paused one is continued first so it can hear it.
    func stop(_ s: AgentSession) {
        if let root = pid(s), paused(s) || PausedAgents.all.contains(root) { setPaused(s, false) }
        if s.state.busy { store.stop(s) } else if s.engine != nil { store.retireEngine(s, hard: false) }
    }

    /// A background command's processes (found by its command line): ended with SIGTERM.
    func stopProcess(_ pid: Int32) {
        queue.async {
            let t = ProcStats.Table.read()
            ProcStats.signalTree(pid, SIGCONT, table: t)
            ProcStats.signalTree(pid, SIGTERM, table: t)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { ActivityMonitor.shared.tick() } }
    }

    /// An orphan (its app is gone): SIGTERM, then SIGKILL two seconds later if it is still the same process.
    func stopOrphan(_ o: ActivitySampler.Orphan) {
        queue.async {
            let t = ProcStats.Table.read()
            let pids = t.tree(o.pid).compactMap { t.infos[$0] }
            ProcStats.signalTree(o.pid, SIGCONT, table: t)
            ProcStats.signalTree(o.pid, SIGTERM, table: t)
            self.queue.asyncAfter(deadline: .now() + 2) {
                for i in pids where ProcStats.info(i.pid)?.started == i.started { kill(i.pid, SIGKILL) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { ActivityMonitor.shared.tick() } }
    }

    private func signal(_ root: Int32, _ sig: Int32) {
        queue.async { ProcStats.signalTree(root, sig) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { ActivityMonitor.shared.tick() } }
    }

    /// Opens the chat (a side chat opens on its session, in the side panel).
    func open(_ s: AgentSession, keepPanel: Bool) {
        let model = AppModel.shared
        if s.side, let p = s.parentId {
            model.selection = .session(p)
            model.openDock(.chat(s.id))
        } else {
            model.selection = .session(s.id)
            if keepPanel { model.openDock(.activity) }
        }
        let main = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }
            ?? NSApp.windows.first { $0.isVisible && $0.frame.width > 600 && $0.identifier?.rawValue.hasPrefix(ActivityCommands.windowId) != true }
        main?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - What each row says

/// A row's line about what the agent is doing now, with its symbol.
struct NowLine {
    var symbol: String
    var text: String
    var mono: Bool
    var tint: Color?

    @MainActor static func of(_ s: AgentSession, paused: Bool) -> NowLine {
        if paused { return NowLine(symbol: "pause.fill", text: "Paused", mono: false, tint: .orange) }
        if case .failed = s.state, s.background == 0 { return NowLine(symbol: "exclamationmark.circle", text: "Stopped with an error", mono: false, tint: .red) }
        if !s.state.busy && s.background == 0 { return NowLine(symbol: "moon.zzz", text: "Idle", mono: false, tint: .secondary) }
        let n = Activity.describe(s, elapsed: s.turnStart.map { Date().timeIntervalSince($0) } ?? 0)
        let symbol: String
        switch n.verb {
        case "Running": symbol = "terminal"
        case "Editing": symbol = "pencil"
        case "Reading": symbol = "doc.text"
        case "Searching": symbol = "magnifyingglass"
        case "Browsing": symbol = "globe"
        case "Delegating": symbol = "person.2"
        case "Thinking": symbol = "brain"
        case "Writing": symbol = "text.cursor"
        case "Waiting for you": symbol = "bell"
        case "Waiting": symbol = "timer"
        case "Starting": symbol = "hourglass"
        default: symbol = s.state.busy ? "ellipsis" : "square.stack.3d.up"
        }
        if n.verb == "Waiting for you" { return NowLine(symbol: symbol, text: n.verb, mono: false, tint: .orange) }
        if let d = n.detail, !d.isEmpty, n.verb != "Thinking", n.verb != "Writing" {
            // The call's own description reads as words; without one the command or file shows as typed.
            let running = s.items.last { $0.kind == .tool && $0.status == "running" && $0.parent == nil && $0.meta["background"] == nil }
            return NowLine(symbol: symbol, text: d, mono: running.map { Activity.describe($0) == nil } ?? false, tint: nil)
        }
        return NowLine(symbol: symbol, text: n.verb, mono: false, tint: nil)
    }
}

/// A sub-agent or a background command a session runs.
struct KidRow: Identifiable {
    var id: String
    var title: String
    var now: NowLine
    var agent: Bool
    var started: Date
    var proc: ActivitySampler.Proc?

    @MainActor static func of(_ s: AgentSession, tree: ActivitySampler.Tree?) -> [KidRow] {
        s.items.filter { $0.kind == .tool && $0.status == "running" && $0.parent == nil && ($0.meta["background"] == "1" || ToolStyle.kind($0) == .agent) }
            .map { t in
                let words = ToolStyle.chipText(t)
                let agent = ToolStyle.kind(t) == .agent
                let title = Activity.describe(t) ?? Activity.command(t) ?? (words.lead + words.bold).trimmed
                var now: NowLine
                if agent {
                    if let step = s.items.last(where: { $0.parent == t.id && $0.kind == .tool && $0.status == "running" }) {
                        let w = ToolStyle.chipText(step)
                        now = NowLine(symbol: "arrow.turn.down.right", text: Activity.command(step) ?? (w.lead + w.bold).trimmed, mono: true)
                    } else if let p = t.meta["progress"] {
                        now = NowLine(symbol: "arrow.turn.down.right", text: p, mono: false)
                    } else {
                        now = NowLine(symbol: "brain", text: "Thinking", mono: false)
                    }
                } else {
                    let what = t.meta["progress"] ?? Activity.command(t) ?? title
                    now = what == title ? NowLine(symbol: "terminal", text: "In the background", mono: false)
                        : NowLine(symbol: "terminal", text: what, mono: t.meta["progress"] == nil)
                }
                var proc: ActivitySampler.Proc?
                if !agent, let c = Activity.command(t), let tree {
                    // The shell running it carries the command in its arguments (quotes may be escaped: match the
                    // part before the first quote).
                    let key = String(c.prefix { $0 != "'" && $0 != "\"" && $0 != "\\" }.prefix(60)).trimmed
                    if key.count >= 3 { proc = tree.procs.dropFirst().first { $0.command.contains(key) } }
                }
                return KidRow(id: t.id, title: title, now: now, agent: agent, started: t.at, proc: proc)
            }
    }
}

enum ActivityFormat {
    static func mem(_ b: UInt64) -> String {
        let mb = Double(b) / 1_048_576
        if mb >= 1000 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.0f MB", mb)
    }

    static func cpu(_ c: Double) -> String { c >= 9.95 || c == 0 ? String(format: "%.0f%%", c) : String(format: "%.1f%%", c) }

    static func elapsed(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "" }
        let s = Int(max(0, now.timeIntervalSince(d)))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return s % 3600 < 60 ? "\(s / 3600)h" : "\(s / 3600)h \(s % 3600 / 60)m"
    }

    static func cpuTint(_ c: Double, busy: Bool) -> Color {
        c >= 80 ? .red : busy || c >= 15 ? Theme.claude : Color.secondary
    }
}

// MARK: - Small parts

struct Sparkline: View {
    var values: [Double]
    var tint: Color
    var floor: Double = 10

    var body: some View {
        GeometryReader { g in
            let top = max(floor, values.max() ?? 0)
            Path { p in
                guard values.count > 1 else {
                    p.move(to: CGPoint(x: 0, y: g.size.height - 1)); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height - 1)); return
                }
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(values.count - 1),
                                     y: g.size.height - 1 - (g.size.height - 2) * CGFloat(min(1, v / top)))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
    }
}

struct IconButton: View {
    var symbol: String
    var help: String
    var red = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                .frame(width: 22, height: 22)
                .foregroundStyle(red ? Color.red : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(red ? Color.red.opacity(0.14) : Color.primary.opacity(0.06)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct NowLabel: View {
    var now: NowLine
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: now.symbol).font(.system(size: 10)).foregroundStyle(now.tint ?? Color.secondary).frame(width: 13)
            Text(now.text)
                .font(now.mono ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                .foregroundStyle(now.tint ?? (now.mono ? Color.primary : Color.secondary))
                .lineLimit(1).truncationMode(.tail)
        }
    }
}

/// The processes behind a row's memory, for its tooltip.
private func procsHelp(_ t: ActivitySampler.Tree?) -> String {
    guard let t else { return "" }
    return t.procs.prefix(12).map { "\($0.label.clipped(60))  \(ActivityFormat.mem($0.mem))  \(ActivityFormat.cpu($0.cpu))" }.joined(separator: "\n")
        + (t.procs.count > 12 ? "\n+\(t.procs.count - 12) more" : "")
}

@MainActor private func accountLine(_ s: AgentSession) -> String {
    let a = AppModel.shared.accounts.account(s.accountId)
    var parts = [s.provider.name]
    if let a { parts.append(a.label) }
    return parts.joined(separator: " · ")
}

// MARK: - The side panel tab (the health layout)

struct ActivityPanel: View {
    @ObservedObject private var mon = ActivityMonitor.shared
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var workspaces: WorkspaceStore

    var body: some View {
        let list = mon.sessions
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    card("memorychip", "Memory", ActivityFormat.mem(mon.agentsMem + mon.snap.appMem), mon.memHistory, sub: "App \(ActivityFormat.mem(mon.snap.appMem))")
                    card("cpu", "CPU", ActivityFormat.cpu(mon.totalCPU), mon.cpuHistory, sub: "\(list.count) agent\(list.count == 1 ? "" : "s")")
                }
                freezeCard
                label("terminal", "Running · \(list.count)")
                VStack(spacing: 0) {
                    if list.isEmpty && mon.snap.orphans.isEmpty {
                        Text("No agent is running.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                    ForEach(list, id: \.id) { s in
                        PanelRow(session: s, workspace: workspaces.workspace(of: s))
                        ForEach(KidRow.of(s, tree: mon.tree(s))) { k in PanelKid(kid: k).onTapGesture { mon.open(s, keepPanel: true); AppModel.shared.openDock(.agent(s.id, k.id)) }.help("See its work beside its chat") }
                    }
                    ForEach(mon.snap.orphans) { o in PanelOrphan(orphan: o, title: o.session.flatMap { sessions.session($0)?.title }) }
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
                if !mon.disk.isEmpty { diskSection }
            }
            .padding(14)
        }
        .onAppear { mon.watch() }
        .onDisappear { mon.unwatch() }
    }

    func card(_ symbol: String, _ title: String, _ value: String, _ hist: [Double], sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                Text(sub).font(.caption2).foregroundStyle(Theme.text3).lineLimit(1)
            }
            Sparkline(values: hist, tint: .secondary, floor: title == "CPU" ? 10 : 1).frame(height: 16)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
    }

    var freezeCard: some View {
        let n = mon.snap.freezesToday
        return Button { NSWorkspace.shared.open(Diagnostics.log) } label: {
            HStack(spacing: 8) {
                Image(systemName: "snowflake").foregroundStyle(n > 0 ? Theme.claude : Color.secondary)
                Text(n == 0 ? "No freezes today" : n == 1 ? "1 freeze today" : "\(n) freezes today")
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            .font(.callout)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Opens exits.log: each freeze, quit and crash of the app")
    }

    func label(_ symbol: String, _ text: String) -> some View {
        Label(text.uppercased(), systemImage: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
    }

    var diskSection: some View {
        let total = mon.disk.reduce(0) { $0 + $1.bytes }
        let top = max(1, mon.disk.map(\.bytes).max() ?? 1)
        return VStack(alignment: .leading, spacing: 7) {
            label("internaldrive", "Disk · \(ActivityFormat.mem(total))")
            ForEach(mon.disk) { d in
                HStack(spacing: 10) {
                    Text(d.name).font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.track)
                            Capsule().fill(d.bytes == top ? Theme.claude : Color.secondary).frame(width: max(2, g.size.width * CGFloat(Double(d.bytes) / Double(top))))
                        }
                    }
                    .frame(height: 4)
                    Text(ActivityFormat.mem(d.bytes)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text3).frame(width: 60, alignment: .trailing)
                }
            }
        }
    }
}

struct PanelRow: View {
    @ObservedObject var session: AgentSession
    var workspace: Workspace?
    @ObservedObject private var mon = ActivityMonitor.shared
    @State private var hover = false

    var body: some View {
        let t = mon.tree(session)
        let paused = t?.stopped ?? false
        let now = NowLine.of(session, paused: paused)
        HStack(alignment: .top, spacing: 9) {
            ProviderLogo(provider: session.provider, size: 14).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(session.title).font(.callout).lineLimit(1)
                    if let workspace { ProjectMark(workspace: workspace, size: 11) }
                }
                NowLabel(now: now)
                HStack(spacing: 6) {
                    if let t {
                        Text(ActivityFormat.cpu(t.cpu)).foregroundStyle(ActivityFormat.cpuTint(t.cpu, busy: session.state.busy))
                        Text("·")
                        Text(ActivityFormat.mem(t.mem)).help(procsHelp(t))
                    } else {
                        Text("Not on this Mac")
                    }
                    if session.state.busy, let st = session.turnStart { Text("·"); Text(ActivityFormat.elapsed(st, now: mon.snap.at)) }
                    if let w = workspace { Text("·"); Text(w.name).lineLimit(1) }
                }
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.text3)
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if t != nil { IconButton(symbol: paused ? "play.fill" : "pause.fill", help: paused ? "Resume" : "Pause (SIGSTOP; a message resumes it)") { mon.setPaused(session, !paused) } }
                IconButton(symbol: "stop.fill", help: session.state.busy ? "Stop the turn" : "End this CLI (the chat starts it again with the next message)", red: true) { mon.stop(session) }
            }
            .opacity(hover || paused || session.state.busy ? 1 : 0.35)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(hover ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { mon.open(session, keepPanel: true) }
        .help(accountLine(session))
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

struct PanelKid: View {
    var kid: KidRow
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: kid.agent ? "person.2" : "square.stack.3d.up").font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(kid.title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                NowLabel(now: kid.now).font(.system(size: 11))
            }
            Spacer(minLength: 4)
            Text(kid.proc.map { ActivityFormat.mem($0.mem) } ?? "shared").font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.text3)
            Text(ActivityFormat.elapsed(kid.started, now: mon.snap.at)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.text3)
            if let p = kid.proc { IconButton(symbol: "stop.fill", help: "End this command", red: true) { mon.stopProcess(p.pid) } }
        }
        .padding(.leading, 32).padding(.trailing, 10).padding(.vertical, 6)
        .background(Color.black.opacity(0.06))
    }
}

struct PanelOrphan: View {
    var orphan: ActivitySampler.Orphan
    var title: String?
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text((title ?? "No chat") + " · left by a killed run").font(.callout).foregroundStyle(.red).lineLimit(1)
                Text(verbatim: "\(orphan.label) · \(ActivityFormat.mem(orphan.mem)) · \(ActivityFormat.cpu(orphan.cpu)) · since \(Dates.clock(orphan.started))")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(Theme.text3).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Stop") { mon.stopOrphan(orphan) }.controlSize(.small)
                .help("Ends it (and the \(orphan.procs) process\(orphan.procs == 1 ? "" : "es") under it): its app is gone, so nobody sees its work")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

// MARK: - The window (the activity monitor layout)

struct ActivityWindow: View {
    /// Every program of the Mac (Programs.swift), or this app's agents with what they do.
    enum Shows: String, CaseIterable {
        case programs, agents
        var title: String { self == .programs ? "Programs" : "Agents" }
    }

    /// Always this side, whatever was picked last (pictures).
    var only: Shows?
    static let key = "activityShows"
    @AppStorage(Self.key) private var raw = Shows.programs.rawValue

    /// From a place that names the programs (Settings): on their side, whatever was picked last.
    static func openPrograms(_ d: UserDefaults = .standard, open: () -> Void = { RailView.openActivityWindow() }) {
        d.set(Shows.programs.rawValue, forKey: key)
        open()
    }
    @ObservedObject private var mon = ActivityMonitor.shared
    @ObservedObject private var programs = ProgramMonitor.shared
    @EnvironmentObject var sessions: SessionStore
    @EnvironmentObject var workspaces: WorkspaceStore

    static let cols: [CGFloat] = [210, 30, 110, 64, 44, 52]   // now, background, cpu, memory, time, buttons

    var body: some View {
        Group { if (only ?? Shows(rawValue: raw)) == .agents { agents } else { allPrograms } }
            .frame(minWidth: 820, minHeight: 360, alignment: .topLeading)
            .background(Theme.canvas)
    }

    private var pick: some View {
        Picker("", selection: Binding(get: { (only ?? Shows(rawValue: raw) ?? .programs).rawValue }, set: { raw = $0 })) {
            ForEach(Shows.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize().accessibilityLabel("Shows")
    }

    private var allPrograms: some View {
        let s = programs.snap
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Activity").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1)
                pick
                chip("cpu", s.ready ? "CPU \(Int(s.cpu.rounded()))%" : "CPU", help: "All cores of this Mac together")
                chip("square.3.layers.3d", s.ready ? s.gpu.map { "GPU \(Int($0.rounded()))%" } ?? "GPU -" : "GPU", help: s.ready && s.gpu == nil ? "macOS doesn't tell it on this Mac" : "The whole GPU of this Mac")
                chip("memorychip", String(format: "%.0f of %.0f GB", Double(s.used) / 1_073_741_824, Double(s.ram) / 1_073_741_824), help: "Memory in use")
                chip("terminal", "\(s.count)", help: "Processes")
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
            ProgramsView()
        }
    }

    @ViewBuilder private var agents: some View {
        let list = mon.sessions
        let anyPaused = list.contains { mon.paused($0) }
        let bg = list.reduce(0) { $0 + KidRow.of($1, tree: nil).count }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Activity").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text1)
                pick
                chip("terminal", "\(list.count)", help: "Agents running")
                chip("cpu", ActivityFormat.cpu(mon.totalCPU), help: "CPU of the agents and the app")
                chip("memorychip", ActivityFormat.mem(mon.agentsMem), help: "Memory of the agents and what they started")
                chip("square.stack.3d.up", "\(bg)", help: "Background tasks and sub-agents")
                chip("app", "App \(ActivityFormat.mem(mon.snap.appMem))", help: "\(AppInfo.name)'s own memory")
                Button { NSWorkspace.shared.open(Diagnostics.log) } label: {
                    chip("snowflake", mon.snap.freezesToday == 1 ? "1 freeze today" : "\(mon.snap.freezesToday) freezes today", help: "Opens exits.log", hot: mon.snap.freezesToday > 0)
                }.buttonStyle(.plain)
                Spacer()
                Button { mon.pauseAll(!anyPaused) } label: {
                    Label(anyPaused ? "Resume all" : "Pause all", systemImage: anyPaused ? "play.fill" : "pause.fill").font(.callout)
                }
                .disabled(list.allSatisfy { mon.pid($0) == nil })
            }
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
            header.padding(.horizontal, 38).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 0) {
                    if list.isEmpty && mon.snap.orphans.isEmpty {
                        Text("No agent is running.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    }
                    ForEach(list, id: \.id) { s in
                        WindowRow(session: s, workspace: workspaces.workspace(of: s))
                        ForEach(KidRow.of(s, tree: mon.tree(s))) { k in WindowKid(kid: k) }
                    }
                    ForEach(mon.snap.orphans) { o in WindowOrphan(orphan: o, title: o.session.flatMap { sessions.session($0)?.title }) }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
        }
        .onAppear { mon.watch() }
        .onDisappear { mon.unwatch() }
    }

    func chip(_ symbol: String, _ text: String, help: String, hot: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10))
            Text(text).monospacedDigit()
        }
        .font(.system(size: 12))
        .foregroundStyle(hot ? Theme.claude : Color.secondary)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(Capsule().fill(hot ? Theme.claude.opacity(0.15) : Color.primary.opacity(0.06)))
        .help(help)
    }

    var header: some View {
        let c = Self.cols
        return HStack(spacing: 12) {
            Spacer(minLength: 0)
            Text("Now").frame(width: c[0], alignment: .leading)
            Image(systemName: "square.stack.3d.up").frame(width: c[1]).help("Background tasks and sub-agents")
            Image(systemName: "cpu").frame(width: c[2], alignment: .leading).help("CPU, with the processes it started")
            Image(systemName: "memorychip").frame(width: c[3], alignment: .leading).help("Memory, with the processes it started")
            Image(systemName: "clock").frame(width: c[4], alignment: .leading).help("How long the turn has run")
            Color.clear.frame(width: c[5], height: 1)
        }
        .font(.system(size: 11)).foregroundStyle(Theme.text3)
    }
}

struct WindowRow: View {
    @ObservedObject var session: AgentSession
    var workspace: Workspace?
    @ObservedObject private var mon = ActivityMonitor.shared
    @State private var hover = false

    var body: some View {
        let c = ActivityWindow.cols
        let t = mon.tree(session)
        let paused = t?.stopped ?? false
        let kids = KidRow.of(session, tree: t).count
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                ProviderAppIcon(provider: session.provider, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    HStack(spacing: 4) {
                        if let workspace { ProjectMark(workspace: workspace, size: 10); Text(workspace.name); Text("·") }
                        Text(accountLine(session)).lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(Theme.text3).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            NowLabel(now: NowLine.of(session, paused: paused)).frame(width: c[0], alignment: .leading)
            Text("\(kids)").foregroundStyle(kids > 0 ? Color.secondary : Color.secondary.opacity(0.5)).frame(width: c[1])
            HStack(spacing: 6) {
                Sparkline(values: mon.history[session.id] ?? [], tint: ActivityFormat.cpuTint(t?.cpu ?? 0, busy: session.state.busy)).frame(width: 54, height: 16)
                Text(t.map { ActivityFormat.cpu($0.cpu) } ?? "-").foregroundStyle((t?.cpu ?? 0) >= 80 ? Color.red : Color.primary)
            }
            .frame(width: c[2], alignment: .leading)
            Text(t.map { ActivityFormat.mem($0.mem) } ?? "-").foregroundStyle(.secondary).frame(width: c[3], alignment: .leading).help(procsHelp(t))
            Text(session.state.busy ? ActivityFormat.elapsed(session.turnStart, now: mon.snap.at) : "").foregroundStyle(.secondary).frame(width: c[4], alignment: .leading)
            HStack(spacing: 4) {
                if t != nil { IconButton(symbol: paused ? "play.fill" : "pause.fill", help: paused ? "Resume" : "Pause (SIGSTOP; a message resumes it)") { mon.setPaused(session, !paused) } }
                IconButton(symbol: "stop.fill", help: session.state.busy ? "Stop the turn" : "End this CLI (the chat starts it again with the next message)", red: true) { mon.stop(session) }
            }
            .frame(width: c[5], alignment: .trailing)
        }
        .font(.system(size: 12.5)).monospacedDigit()
        .padding(.horizontal, 14).frame(minHeight: 46)
        .background(hover ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { mon.open(session, keepPanel: false) }
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

struct WindowKid: View {
    var kid: KidRow
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        let c = ActivityWindow.cols
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: kid.agent ? "person.2" : "square.stack.3d.up").font(.system(size: 11)).foregroundStyle(.tertiary).frame(width: 18)
                Text(kid.title).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            NowLabel(now: kid.now).frame(width: c[0], alignment: .leading)
            Text("").frame(width: c[1])
            HStack(spacing: 6) {
                Color.clear.frame(width: 54, height: 1)
                Text(kid.proc.map { ActivityFormat.cpu($0.cpu) } ?? "").foregroundStyle(.secondary)
            }
            .frame(width: c[2], alignment: .leading)
            Text(kid.proc.map { ActivityFormat.mem($0.mem) } ?? "shared").foregroundStyle(Theme.text3).frame(width: c[3], alignment: .leading)
            Text(ActivityFormat.elapsed(kid.started, now: mon.snap.at)).foregroundStyle(.secondary).frame(width: c[4], alignment: .leading)
            HStack {
                if let p = kid.proc { IconButton(symbol: "stop.fill", help: "End this command", red: true) { mon.stopProcess(p.pid) } }
            }
            .frame(width: c[5], alignment: .trailing)
        }
        .font(.system(size: 12.5)).monospacedDigit()
        .padding(.leading, 40).padding(.trailing, 14).frame(minHeight: 40)
        .background(Color.black.opacity(0.08))
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

struct WindowOrphan: View {
    var orphan: ActivitySampler.Orphan
    var title: String?
    @ObservedObject private var mon = ActivityMonitor.shared

    var body: some View {
        let c = ActivityWindow.cols
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(.red).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text((title ?? "No chat") + " · left by a killed run").font(.system(size: 13, weight: .medium)).foregroundStyle(.red).lineLimit(1)
                    Text(verbatim: "pid \(orphan.pid) · since \(Dates.clock(orphan.started)) · \(orphan.procs) process\(orphan.procs == 1 ? "" : "es")")
                        .font(.system(size: 11)).foregroundStyle(Theme.text3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(orphan.label).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).frame(width: c[0], alignment: .leading)
            Text("").frame(width: c[1])
            HStack(spacing: 6) {
                Color.clear.frame(width: 54, height: 1)
                Text(ActivityFormat.cpu(orphan.cpu))
            }
            .frame(width: c[2], alignment: .leading)
            Text(ActivityFormat.mem(orphan.mem)).foregroundStyle(.secondary).frame(width: c[3], alignment: .leading)
            Text(ActivityFormat.elapsed(orphan.started, now: mon.snap.at)).foregroundStyle(.secondary).frame(width: c[4], alignment: .leading)
            Button("Stop") { mon.stopOrphan(orphan) }.controlSize(.small).frame(width: c[5] + 10, alignment: .trailing)
                .help("Its app is gone, so nobody sees its work: ends it and what it started")
        }
        .font(.system(size: 12.5)).monospacedDigit()
        .padding(.horizontal, 14).frame(minHeight: 46)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

// MARK: - Checks (--units) and screenshots (--shot)

enum ActivityMonitorTests {
    /// A test child process of our own, with a child of its own, standing in for an agent CLI and a command it runs.
    static func spawnTree() -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The shell stays (two commands); its child is a busy loop for CPU that ends by itself after 15 seconds.
        p.arguments = ["-c", "/usr/bin/perl -e '$t = time + 15; 1 while time < $t' & sleep 15"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        return p
    }

    /// An orphan stand-in: a process whose parent exits at once (launchd adopts it) and whose arguments carry a
    /// session id the way an agent CLI's MCP config does.
    static func spawnOrphan(_ id: UUID) -> Int32? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "/bin/sh -c 'sleep 60; true # COWORKER_SESSION=\(id.uuidString)' >/dev/null 2>&1 & echo $!"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()       // the shell that starts it ends at once (a test, not the app's main thread at work)
        return Int32(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmed)
    }

    /// Screenshots (--shot, on a copy of the data): four made-up chats, each with a test process of our own standing
    /// in for its CLI (they end by themselves within two minutes), and one orphan. Made once.
    nonisolated(unsafe) static var demoMade: [Int32] = []
    @MainActor static func demo() {
        guard demoMade.isEmpty else { return }
        let model = AppModel.shared, mon = ActivityMonitor.shared
        // A process using about `share` of a core for 120 seconds, with a child whose command line is `child`.
        func spawn(_ share: Double, child: String? = nil) -> Int32? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            let busy = String(format: "/usr/bin/perl -MTime::HiRes=time,sleep -e '$e = time + 120; while (time < $e) { $t = time + %.3f; 1 while time < $t; sleep %.3f }'", 0.1 * share, 0.1 * (1 - share))
            p.arguments = ["-c", (child.map { "/bin/sh -c 'sleep 120; true # \($0)' & " } ?? "") + busy + "; wait"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return nil }
            demoMade.append(p.processIdentifier)
            return p.processIdentifier
        }
        func tool(_ name: String, _ input: String, parent: String? = nil, background: Bool = false, ago: TimeInterval = 20) -> TItem {
            var t = TItem(kind: .tool)
            t.toolName = name; t.toolInput = input; t.status = "running"; t.parent = parent
            t.at = Date().addingTimeInterval(-ago)
            if background { t.meta["background"] = "1" }
            return t
        }
        let hl = Paths.home + "/Projects/HumanlikeAI"
        let a = model.sessions.create(provider: .claude, cwd: hl, title: "Cloudflare connect fix, deploy")
        var agent = tool("Agent", #"{"description":"Review OAuth refresh paths","subagent_type":"Explore"}"#, background: true, ago: 180)
        agent.meta["agent"] = "Explore"
        a.items = [TItem(kind: .user, text: "Fix the Cloudflare connect flow and deploy it"),
                   agent,
                   tool("Edit", #"{"file_path":"\#(hl)/Humanlike-next/app/utils/calendar-providers/tokenStore.ts"}"#, parent: agent.id),
                   tool("Bash", #"{"command":"pnpm dev --port 3000","run_in_background":true}"#, background: true, ago: 2 * 3600),
                   tool("Bash", #"{"command":"pnpm test --filter node"}"#)]
        a.state = .running; a.turnStart = Date().addingTimeInterval(-14 * 60); a.background = 2
        let b = model.sessions.create(provider: .codex, cwd: Paths.home + "/Projects/Univation-Platform", title: "Android Teams button bug")
        b.items = [TItem(kind: .user, text: "The Teams button does nothing on Android"), tool("Bash", #"{"command":"./gradlew assembleDebug"}"#)]
        b.state = .running; b.turnStart = Date().addingTimeInterval(-6 * 60)
        let c = model.sessions.create(provider: .claude, cwd: hl + "/tools/coworker-code", title: "Control designs")
        c.items = [TItem(kind: .user, text: "Design the control upgrades"), TItem(kind: .assistant, text: "Done.")]
        let d = model.sessions.create(provider: .antigravity, cwd: hl, title: "OAuth audit for every provider")
        d.items = [TItem(kind: .user, text: "Audit OAuth for every provider")]
        d.state = .waiting; d.turnStart = Date().addingTimeInterval(-2 * 60)
        for (s, share, child) in [(a, 0.23, Optional("pnpm dev --port 3000")), (b, 0.9, nil), (c, 0.02, nil), (d, 0.0, nil)] {
            if let pid = spawn(share, child: child) { mon.demoPids[s.id] = pid }
        }
        if let o = spawnOrphan(UUID()) { demoMade.append(o) }
    }

    /// Ends the screenshot processes and takes their chats away.
    @MainActor static func endDemo() {
        let t = ProcStats.Table.read()
        for p in demoMade { ProcStats.signalTree(p, SIGCONT, table: t); ProcStats.signalTree(p, SIGKILL, table: t) }
        demoMade = []
        let mon = ActivityMonitor.shared
        for id in mon.demoPids.keys { if let s = AppModel.shared.sessions.session(id) { AppModel.shared.sessions.delete(s) } }
        mon.demoPids = [:]
    }

    /// The window's layout, drawn into a window of its own for a screenshot.
    @MainActor static func windowShot(_ path: String, dark: Bool) {
        let model = AppModel.shared
        let host = NSHostingView(rootView: ActivityWindow(only: .agents)
            .environmentObject(model).environmentObject(model.sessions).environmentObject(model.workspaces).environmentObject(model.accounts))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = host
        w.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            Shots.capture(w, path)
            w.orderOut(nil)
        }
    }

    /// The side panel tab and the window, for --shot: a few readings come in before each picture.
    @MainActor static func shotJobs(dir: String, mode: String, appearance: NSAppearance.Name) -> [() -> Void] {
        let model = AppModel.shared
        var jobs: [() -> Void] = [{
            NSApp.appearance = NSAppearance(named: appearance)
            demo()
            if let first = ActivityMonitor.shared.demoPids.keys.compactMap({ model.sessions.session($0) }).first(where: { $0.provider == .claude && $0.state.busy }) {
                model.selection = .session(first.id)
            }
            model.dockTabs = []
            model.openDock(.activity)
        }]
        jobs += Array(repeating: {}, count: 4)
        jobs.append {
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 1200 }) {
                w.setContentSize(NSSize(width: 1320, height: 860))
                Shots.capture(w, "\(dir)/\(mode)-panel-activity.png")
            }
            windowShot("\(dir)/\(mode)-activity-window.png", dark: mode == "dark")
        }
        jobs += Array(repeating: {}, count: 4)
        jobs.append { model.showDock = false; endDemo() }
        return jobs
    }

    @MainActor static func unitChecks(_ check: (String, Bool, String) -> Void) {
        // Freezes in exits.log: a long freeze writes a line a minute and counts once; other days don't count.
        let log = """
        2026-12-06T17:10:45+02:00  The main thread has been blocked for 4 s; sampling it to hang-1.txt
        2026-12-06T17:11:46+02:00  The main thread has been blocked for 65 s; sampling it to hang-2.txt
        2026-12-06T17:12:47+02:00  The main thread has been blocked for 126 s; sampling it to hang-3.txt
        2026-12-06T17:12:50+02:00  The window moves again after 130 s (load 40)
        2026-12-06T17:12:59+02:00  The last run (pid 3789) ended without quitting
        2026-12-06T21:12:57+02:00  [0.1.0 (4)]  The main thread has been blocked for 5 s; sampling it to hang-4.txt
        2026-12-05T10:00:00+02:00  The main thread has been blocked for 4 s; sampling it to hang-0.txt
        """
        let iso = ISO8601DateFormatter()
        let day = iso.date(from: "2026-12-06T12:00:00+02:00")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(secondsFromGMT: 7200)!
        let n = ActivitySampler.freezes(inLog: log, day: day, calendar: cal)
        check("activity: freezes today count a long freeze once", n == 2, "\(n)")
        check("freezes: one is looked at once a minute, and again when it lasts", Diagnostics.looks(stalled: 3, sinceLast: 61, sinceLong: 900) && !Diagnostics.looks(stalled: 3, sinceLast: 24, sinceLong: 900)
              && Diagnostics.looks(stalled: 11, sinceLast: 24, sinceLong: 900) && !Diagnostics.looks(stalled: 20, sinceLast: 9, sinceLong: 9) && !Diagnostics.looks(stalled: 2, sinceLast: 900, sinceLong: 900), "")
        let end = Diagnostics.over(26.2, load: 40)
        check("freezes: how long one took is written, and isn't another freeze", end?.contains("26 s") == true && end?.contains("blocked") == false && Diagnostics.over(0.6, load: 1) == nil, end ?? "-")
        check("activity: sizes read as MB and GB", ActivityFormat.mem(612 * 1_048_576) == "612 MB" && ActivityFormat.mem(1_395_864_371) == "1.3 GB",
              ActivityFormat.mem(1_395_864_371))
        check("activity: turn time", ActivityFormat.elapsed(Date(timeIntervalSinceNow: -14 * 60 - 5)) == "14m" && ActivityFormat.elapsed(Date(timeIntervalSinceNow: -41)) == "41s", "")
        let argv = ["/opt/homebrew/bin/node", "/Users/x/.npm/_npx/abc/node_modules/server/dist/index.js", "--stdio"]
        check("activity: short command lines", ProcLabel.short(argv, name: "node") == "node index.js --stdio", ProcLabel.short(argv, name: "node"))

        // ⌥⌘M opens the window and nothing else in the menus uses it (AppKit's alternates, such as Minimize All, too).
        func items(_ m: NSMenu?) -> [NSMenuItem] { (m?.items ?? []).flatMap { [$0] + items($0.submenu) } }
        let all = items(NSApp.mainMenu)
        let optM = all.filter { $0.keyEquivalent == "m" && $0.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control]) == [.command, .option] }
        check("activity: ⌥⌘M is free for Activity Monitor", optM.map(\.title) == ["Activity Monitor"] || (all.isEmpty && optM.isEmpty),
              all.isEmpty ? "no menu in this run" : optM.map(\.title).joined(separator: ", "))

        // Process stats of a test child (with its own child), read the way the monitor reads them.
        guard let p = spawnTree() else { check("activity: start a test process", false, ""); return }
        let sampler = ActivitySampler(logURL: URL(fileURLWithPath: "/nonexistent/exits.log"))
        let root = p.processIdentifier
        Thread.sleep(forTimeInterval: 0.3)
        _ = sampler.sample(roots: [root])
        Thread.sleep(forTimeInterval: 1.2)
        let s = sampler.sample(roots: [root])
        let t = s.trees[root]
        check("activity: a child process's tree is found with its own child", (t?.procs.count ?? 0) >= 2 && t?.procs.first?.pid == root,
              t.map { $0.procs.map { "\($0.pid) \($0.label)" }.joined(separator: ", ") } ?? "no tree")
        // On a crowded Mac a busy process gets only its share of a core.
        var load = [0.0]
        getloadavg(&load, 1)
        let share = min(1, Double(ProcessInfo.processInfo.activeProcessorCount) / max(1, load[0]))
        check("activity: its CPU counts the busy child", (t?.cpu ?? 0) > 40 * share, String(format: "%.1f%%, load %.0f", t?.cpu ?? -1, load[0]))
        check("activity: its memory is read", (t?.mem ?? 0) > 100_000, "\(t?.mem ?? 0) bytes")
        check("activity: the app's own memory is read", s.appMem > 1_000_000, ActivityFormat.mem(s.appMem))
        check("activity: the test process is not an orphan", !s.orphans.contains { $0.pid == root }, "")

        // Pause and resume (SIGSTOP, SIGCONT) on the whole tree.
        ProcStats.signalTree(root, SIGSTOP)
        Thread.sleep(forTimeInterval: 0.3)
        let table = ProcStats.Table.read()
        let stopped = table.tree(root).allSatisfy { table.infos[$0]?.stopped == true }
        _ = sampler.sample(roots: [root])
        Thread.sleep(forTimeInterval: 1.0)
        let ps = sampler.sample(roots: [root])
        check("activity: pause stops the process and its children", stopped && ps.trees[root]?.stopped == true, "")
        check("activity: a paused tree uses no CPU", (ps.trees[root]?.cpu ?? 99) < 3, String(format: "%.1f%%", ps.trees[root]?.cpu ?? -1))
        // A root continued by someone else (a message to the CLI) brings its children back at the next reading.
        PausedAgents.add(root)
        kill(root, SIGCONT)
        Thread.sleep(forTimeInterval: 0.2)
        _ = sampler.sample(roots: [root])
        Thread.sleep(forTimeInterval: 0.2)
        let t2 = ProcStats.Table.read()
        check("activity: a resumed CLI's children resume too", t2.tree(root).allSatisfy { t2.infos[$0]?.stopped == false } && !PausedAgents.all.contains(root), "")

        // Orphans: a process launchd adopted whose arguments name a session.
        let oid = UUID()
        if let op = spawnOrphan(oid) {
            Thread.sleep(forTimeInterval: 0.3)
            let os = sampler.sample(roots: [])
            let found = os.orphans.first { $0.pid == op }
            check("activity: an agent process whose app is gone is an orphan", found != nil && found?.session == oid,
                  found.map { "pid \($0.pid) \($0.label)" } ?? "not found among \(os.orphans.count)")
            check("activity: processes that don't name a session are not orphans", !os.orphans.contains { $0.pid == getpid() || $0.label.hasPrefix("launchd") }, "")
            if let found { ActivityMonitor.shared.stopOrphan(found) }
            Thread.sleep(forTimeInterval: 0.6)
            check("activity: Stop ends the orphan", ProcStats.info(op) == nil, "")
            kill(op, SIGKILL)
        } else {
            check("activity: start a test orphan", false, "")
        }
        // The whole test tree goes (children first), while its root still holds them.
        ProcStats.signalTree(root, SIGCONT)
        ProcStats.signalTree(root, SIGKILL)
    }
}

// MARK: - Settings › General

struct RunningProgramsSettings: View {
    var body: some View {
        Section("This Mac") {
            LabeledContent("Running programs") {
                HStack(spacing: 10) {
                    Text("⌥⌘M").foregroundStyle(.secondary)
                    Button("Open") { ActivityWindow.openPrograms() }.accessibilityLabel("Open running programs")
                }
            }
            .help("Every program and its processes, with CPU, GPU and memory")
        }
    }
}

// MARK: - Window › Activity Monitor (⌥⌘M)

struct ActivityCommands: Commands {
    static let windowId = "activity"
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(before: .windowArrangement) {
            Button("Activity Monitor") { openWindow(id: Self.windowId) }.keyboardShortcut("m", modifiers: [.command, .option])
            Divider()
        }
    }
}
