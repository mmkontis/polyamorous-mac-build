import SwiftUI
import AppKit
import Darwin
import IOKit

// Every program on this Mac and its tasks, with CPU, GPU and memory: the Programs side of the Activity Monitor window (⌥⌘M,
// ActivityMonitor.swift). It is read every 2 seconds on a background queue, only while it is on screen:
//   - which processes there are, and what macOS's own took: `ps`, about 40 ms (libproc tells only about processes of this user)
//   - CPU time and memory of this user's processes: libproc
//   - memory of macOS's own: `top`, every 30 seconds. `ps` knows only the part that is not compressed
//   - GPU time: the graphics driver keeps it for each client in the IO registry, under a millisecond to read
// A browser opens into its pages (BrowserPages.swift).

// MARK: - What is shown

protocol ProgramUse {
    var word: String { get }
    var cpu: Double { get }
    var gpu: Double { get }
    var mem: UInt64 { get }
}

/// Processes of one program that do the same thing.
struct ProgramTask: Sendable, Hashable, Identifiable, ProgramUse {
    var program: String
    var word: String
    var place = ""               // the folder it works in; empty when there is none, or several
    var count = 0
    var cpu = 0.0                // 100 is one core
    var gpu = 0.0                // 100 is the whole GPU
    var mem: UInt64 = 0
    var id: String { program + "/" + word }
}

struct ProgramRow: Sendable, Hashable, Identifiable, ProgramUse {
    var word: String
    var bundle: String?
    var symbol = "terminal"
    var count = 0
    var cpu = 0.0
    var gpu = 0.0
    var mem: UInt64 = 0
    var tasks: [ProgramTask] = []
    var id: String { word }
}

enum ProgramSort: String, CaseIterable {
    case name, cpu, gpu, mem

    var title: String {
        switch self {
        case .name: return "Program"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .mem: return "Memory"
        }
    }

    /// The most first. What reads the same on screen goes by memory, so rows at rest keep their places.
    func sorted<T: ProgramUse>(_ all: [T]) -> [T] {
        func tenth(_ v: Double) -> Double { (v * 10).rounded() }
        return all.sorted { a, b in
            if self == .cpu, tenth(a.cpu) != tenth(b.cpu) { return a.cpu > b.cpu }
            if self == .gpu, tenth(a.gpu) != tenth(b.gpu) { return a.gpu > b.gpu }
            if self != .name, a.mem != b.mem { return a.mem > b.mem }
            return a.word.localizedStandardCompare(b.word) == .orderedAscending
        }
    }

    /// The rows in the order they had when the pointer came over them, new ones at the end: none moves away under a click.
    static func held(_ rows: [ProgramRow], as kept: [String]?) -> [ProgramRow] {
        guard let kept else { return rows }
        let byName = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), there = Set(kept)
        return kept.compactMap { byName[$0] } + rows.filter { !there.contains($0.id) }
    }
}

// MARK: - Names

/// Turns a process into the program it belongs to and a word for what it does.
enum ProgramNames {
    struct Program: Sendable, Hashable {
        var name: String
        var bundle: String?
        var symbol = "terminal"
    }

    private static let spotlight: Set<String> = ["mds", "mds_stores", "mdbulkimport", "corespotlightd", "spotlightknowledged", "Spotlight"]
    private static let known = ["node": "Node", "bun": "Bun", "deno": "Deno", "ruby": "Ruby", "java": "Java", "postgres": "Postgres", "codex": "Codex"]
    private static let interpreters: Set<String> = ["Node", "Bun", "Deno", "Python", "Perl", "Ruby"]

    /// `owner`: the app that answers for the process, by its path. macOS runs Safari's pages and Metal's compiler as services
    /// of its own, for an app: they count for that app.
    static func program(path: String, owner: String = "", own: String = Bundle.main.bundlePath) -> Program {
        let file = (path as NSString).lastPathComponent
        if file == "WindowServer" { return Program(name: "Screen", symbol: "display") }
        if spotlight.contains(file) || file.hasPrefix("mdworker") { return Program(name: "Spotlight", symbol: "magnifyingglass") }
        if path.contains("CoreSimulator") { return Program(name: "Simulator", symbol: "iphone") }
        if path.contains("/claude/versions/") || path.contains("/claude-code/") || file == "claude" { return Program(name: "Claude Code", symbol: "sparkle") }
        if let a = app(path, own: own) { return a }
        if system(path) { return app(owner, own: own) ?? Program(name: "macOS", symbol: "gearshape") }
        let low = file.lowercased()
        if low.hasPrefix("python") { return Program(name: "Python") }
        if low.hasPrefix("perl") { return Program(name: "Perl") }
        return Program(name: known[low] ?? file)
    }

    /// The outermost app a path is in. Parts of macOS that are apps by their form are not, but for Finder.
    private static func app(_ path: String, own: String) -> Program? {
        guard let r = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<r.lowerBound]) + ".app"
        let name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
        if name == "Python" || (bundle.contains("/System/Library/") && name != "Finder") { return nil }
        return Program(name: bundle == own ? AppInfo.name : name, bundle: bundle, symbol: "app")
    }

    private static func system(_ path: String) -> Bool {
        path.isEmpty || ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// What the process does, in a word or two, and the folder it works in.
    static func task(_ p: Program, path: String, argv: [String], cwd: String, home: String = Paths.home) -> (word: String, place: String) {
        let file = (path as NSString).lastPathComponent
        func value(_ flag: String) -> String? { argv.first { $0.hasPrefix(flag) }.map { String($0.dropFirst(flag.count)) } }
        // The parts of a browser, or of an app made with one.
        if let type = value("--type=") {
            switch type {
            case "renderer": return (argv.contains("--extension-process") ? "Extensions" : "Pages", "")
            case "gpu-process": return ("Graphics", "")
            case "utility":
                let kind = value("--utility-sub-type=")?.split(separator: ".").last.map(String.init) ?? "Helper"
                return (kind.hasSuffix("Service") && kind != "Service" ? String(kind.dropLast(7)) : kind, "")
            default: return (type, "")
            }
        }
        if file.hasPrefix("com.apple.WebKit.") {
            let part = String(file.dropFirst("com.apple.WebKit.".count))
            return (["WebContent": "Pages", "GPU": "Graphics", "Networking": "Network"][part] ?? part, "")
        }
        if let b = p.bundle, path.hasPrefix(b + "/Contents/MacOS/") { return (argv.contains("--coworker-mcp") ? "Chat tools" : p.name, "") }
        let place = p.bundle == nil && !["macOS", "Spotlight", "Screen"].contains(p.name) ? folder(cwd, home: home) : ""
        if p.name == "Claude Code" { return (place.isEmpty ? "A chat" : "A chat in " + place, "") }
        if interpreters.contains(p.name), let s = script(argv) { return (s.clipped(48), place) }
        return (file.isEmpty ? "Unknown" : file, place)
    }

    /// The script an interpreter runs, by its name: "server.mjs", "maps/server.mjs", "vite" for one out of a package.
    static func script(_ argv: [String]) -> String? {
        let withValue: Set<String> = ["-r", "--require", "--import", "--loader", "--experimental-loader", "--env-file", "-W", "-X"]
        var i = 1
        while i < argv.count {
            let a = argv[i]
            if a == "-m", i + 1 < argv.count { return argv[i + 1] }
            if ["-c", "-p", "--eval", "--print"].contains(a) || (a.hasPrefix("-") && !a.hasPrefix("--") && a.count <= 4 && a.hasSuffix("e")) { return "Inline code" }
            if withValue.contains(a) { i += 2; continue }
            if !a.hasPrefix("-") { return scriptName(a) }
            i += 1
        }
        return nil
    }

    private static func scriptName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." }
        guard let file = parts.last else { return path }
        if let i = parts.lastIndex(of: "node_modules"), i + 1 < parts.count, parts[i + 1] != ".bin" {
            return parts[i + 1].hasPrefix("@") && i + 2 < parts.count ? parts[i + 1] + "/" + parts[i + 2] : parts[i + 1]
        }
        // A name half of all scripts have says nothing without its folder.
        let usual: Set<String> = ["index", "server", "main", "cli", "app", "mcp", "run", "start", "serve", "__main__"]
        let inner: Set<String> = ["dist", "src", "bin", "build", "lib", "scripts", "mcp", "server"]
        if usual.contains((file as NSString).deletingPathExtension.lowercased()), let dir = parts.dropLast().last(where: { !inner.contains($0) }) { return dir + "/" + file }
        return file
    }

    static func folder(_ cwd: String, home: String) -> String {
        cwd.hasPrefix(home + "/") ? (cwd as NSString).lastPathComponent : ""
    }
}

// MARK: - Reading (a background queue)

final class ProgramSampler: @unchecked Sendable {
    struct Use: Sendable, Hashable { var cpu: Double; var mem: UInt64 }

    struct Snapshot: Sendable {
        var at = Date()
        var rows: [ProgramRow] = []
        var cpu = 0.0                // of all cores together, 0 to 100
        var gpu: Double?             // nil: macOS doesn't say on this Mac
        var used: UInt64 = 0
        var ram: UInt64 = 0
        var count = 0
        var ready = false            // use is what changed between two readings: with one there is none yet
        var web: [Int32: Use] = [:]  // each process that runs pages for Safari
    }

    /// A line of `ps`.
    struct Line: Equatable {
        var pid: Int32
        var uid: UInt32
        var rss: UInt64
        var cpu: UInt64              // nanoseconds so far
        var path: String
    }

    private struct Known { var program: ProgramNames.Program; var word: String; var place: String }

    private let queue: DispatchQueue
    private var known: [String: Known] = [:]
    private var lastCPU: [String: UInt64] = [:]
    private var lastGPU: [UInt64: UInt64] = [:]
    private var lastTicks: (busy: UInt64, all: UInt64) = (0, 0)
    private var lastAt: UInt64 = 0
    private var held: [Int32: UInt64] = [:]          // macOS's own, by `top`
    private var heldAt: UInt64 = 0

    init(queue: DispatchQueue) { self.queue = queue }

    /// The next reading is a first one again (the page was closed for a while).
    func reset() { (lastAt, lastCPU, lastGPU) = (0, [:], [:]) }

    /// One reading, on the queue. `chats`: the CLI of each chat, with the chat's title.
    func sample(chats: [Int32: String]) -> Snapshot {
        let now = DispatchTime.now().uptimeNanoseconds
        let dt = lastAt > 0 && now > lastAt ? Double(now - lastAt) : 0
        lastAt = now
        if heldAt == 0 || now - heldAt > 30_000_000_000 { heldAt = now; readHeld() }

        let lines = Self.parse(ps: Self.run("/bin/ps", ["-axo", "pid=,uid=,rss=,time=,comm="], within: 10))
        let paths = Dictionary(lines.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        let gpu = Self.gpuTime()
        var gpuOf: [Int32: Double] = [:]
        if dt > 0 {
            for (client, u) in gpu ?? [:] {
                let before = lastGPU[client] ?? 0
                if u.time > before { gpuOf[u.pid, default: 0] += Double(u.time - before) / dt * 100 }
            }
        }
        lastGPU = (gpu ?? [:]).mapValues { $0.time }

        let me = getuid(), most = 100 * Double(ProcessInfo.processInfo.activeProcessorCount)
        var rows: [String: ProgramRow] = [:], tasks: [String: [String: ProgramTask]] = [:]
        var cpuNow: [String: UInt64] = [:], knownNow: [String: Known] = [:], web: [Int32: Use] = [:]
        for l in lines {
            // A process that turned into another program (a shell into what it starts) is a new one here.
            let key = "\(l.pid):\(l.path)"
            let k = known[key] ?? name(l, mine: l.uid == me, paths: paths)
            knownNow[key] = k
            var time = l.cpu, mem = held[l.pid] ?? l.rss
            if l.uid == me, let u = ProcStats.usage(l.pid) { (time, mem) = (u.cpu, u.mem) }
            cpuNow[key] = time
            // One that is new since the last reading took all its time since then.
            let before = lastCPU[key] ?? 0
            let cpu = dt > 0 && time > before ? min(most, Double(time - before) / dt * 100) : 0
            let gpu = min(100, gpuOf[l.pid] ?? 0)
            if l.path.hasSuffix("com.apple.WebKit.WebContent") { web[l.pid] = Use(cpu: cpu, mem: mem) }

            let p = k.program, word = chats[l.pid] ?? k.word, place = chats[l.pid] == nil ? k.place : ""
            var r = rows[p.name] ?? ProgramRow(word: p.name, bundle: p.bundle, symbol: p.symbol)
            r.count += 1; r.cpu += cpu; r.gpu += gpu; r.mem += mem
            rows[p.name] = r
            var t = tasks[p.name]?[word] ?? ProgramTask(program: p.name, word: word, place: place)
            if t.place != place { t.place = "" }
            t.count += 1; t.cpu += cpu; t.gpu += gpu; t.mem += mem
            tasks[p.name, default: [:]][word] = t
        }
        (known, lastCPU) = (knownNow, cpuNow)

        var s = Snapshot()
        s.rows = rows.values.map { r in var r = r; r.tasks = Array((tasks[r.word] ?? [:]).values); return r }
        s.count = lines.count
        s.web = web
        s.ready = dt > 0
        if gpu != nil { s.gpu = min(100, gpuOf.values.reduce(0, +)) }
        let ticks = Self.ticks()
        if ticks.all > lastTicks.all { s.cpu = Double(ticks.busy - min(ticks.busy, lastTicks.busy)) / Double(ticks.all - lastTicks.all) * 100 }
        lastTicks = ticks
        (s.used, s.ram) = Self.memory()
        return s
    }

    private func name(_ l: Line, mine: Bool, paths: [Int32: String]) -> Known {
        let answers = MemoryGuard.answersFor(l.pid)
        let p = ProgramNames.program(path: l.path, owner: answers == l.pid ? "" : paths[answers] ?? "")
        let t = ProgramNames.task(p, path: l.path, argv: mine ? ProcStats.args(l.pid) : [], cwd: mine ? Self.folder(l.pid) : "")
        return Known(program: p, word: t.word, place: t.place)
    }

    /// `top` takes over half a second: it runs beside the readings, and the next one has what it found.
    private func readHeld() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let h = Self.parse(top: Self.run("/usr/bin/top", ["-l", "1", "-F", "-R", "-stats", "pid,mem"], within: 20))
            guard let self, !h.isEmpty else { return }
            self.queue.async { self.held = h }
        }
    }

    // MARK: the sources

    private static func run(_ tool: String, _ args: [String], within seconds: Double) -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        (p.standardOutput, p.standardError, p.standardInput) = (out, FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return "" }
        // A Mac in trouble may never answer.
        let end = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: end)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        end.cancel()
        return text
    }

    static func parse(ps text: String) -> [Line] {
        text.split(separator: "\n").compactMap { l in
            let f = l.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let uid = Int64(f[1]), let kb = UInt64(f[2]) else { return nil }
            return Line(pid: pid, uid: UInt32(truncatingIfNeeded: uid), rss: kb * 1024, cpu: UInt64(seconds(String(f[3])) * 1e9), path: String(f[4]).trimmed)
        }
    }

    /// "40:55.62", "2:03:04.10" or "1-02:03:04" in seconds.
    static func seconds(_ time: String) -> Double {
        let days = time.split(separator: "-")
        let clock = (days.last ?? "0").split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        return clock + (days.count == 2 ? (Double(days[0]) ?? 0) * 86400 : 0)
    }

    /// The memory of each process in `top -stats pid,mem`: "397  774M+".
    static func parse(top text: String) -> [Int32: UInt64] {
        var out: [Int32: UInt64] = [:], listed = false
        for l in text.split(separator: "\n") {
            let f = l.split(separator: " ")
            if f.first == "PID" { listed = true; continue }
            guard listed, f.count >= 2, let pid = Int32(f[0].prefix { $0.isNumber }) else { continue }
            let n = f[1].prefix { $0.isNumber || $0 == "." }
            guard let v = Double(n) else { continue }
            let unit: Double
            switch f[1].dropFirst(n.count).first {
            case "K": unit = 1024
            case "M": unit = 1_048_576
            case "G": unit = 1_073_741_824
            default: unit = 1
            }
            out[pid] = UInt64(v * unit)
        }
        return out
    }

    private static func folder(_ pid: Int32) -> String {
        var i = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &i, size) == size else { return "" }
        return withUnsafeBytes(of: i.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// GPU time so far (nanoseconds) of each client of the graphics driver. nil on a Mac whose driver doesn't keep it.
    static func gpuTime() -> [UInt64: (pid: Int32, time: UInt64)]? {
        var found: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &found) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(found) }
        var out: [UInt64: (pid: Int32, time: UInt64)] = [:], told = false
        while case let gpu = IOIteratorNext(found), gpu != 0 {
            defer { IOObjectRelease(gpu) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(gpu, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let c = IOIteratorNext(clients), c != 0 {
                defer { IOObjectRelease(c) }
                func read(_ key: String) -> Any? { IORegistryEntryCreateCFProperty(c, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
                // "pid 397, WindowServer"
                guard let who = read("IOUserClientCreator") as? String, who.hasPrefix("pid "), let pid = Int32(who.dropFirst(4).prefix { $0.isNumber }),
                      let use = read("AppUsage") as? [[String: Any]] else { continue }
                told = true
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(c, &id) == KERN_SUCCESS else { continue }
                out[id] = (pid, use.reduce(UInt64(0)) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0) })
            }
        }
        return told ? out : nil
    }

    private static let host = mach_host_self()

    /// What all cores did since the Mac started, in ticks.
    private static func ticks() -> (busy: UInt64, all: UInt64) {
        var i = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &i) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return (0, 0) }
        let user = UInt64(i.cpu_ticks.0), system = UInt64(i.cpu_ticks.1), idle = UInt64(i.cpu_ticks.2), nice = UInt64(i.cpu_ticks.3)
        return (user + system + nice, user + system + nice + idle)
    }

    private static func memory() -> (used: UInt64, ram: UInt64) {
        let ram = ProcessInfo.processInfo.physicalMemory
        var i = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &i) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return (0, ram) }
        let apps = UInt64(i.internal_page_count) - min(UInt64(i.internal_page_count), UInt64(i.purgeable_count))
        return ((apps + UInt64(i.wire_count) + UInt64(i.compressor_page_count)) * UInt64(getpagesize()), ram)
    }
}

// MARK: - The monitor (main actor)

@MainActor
final class ProgramMonitor: ObservableObject {
    static let shared = ProgramMonitor()

    @Published private(set) var snap = ProgramSampler.Snapshot()
    @Published var unfolded: Set<String> = [] { didSet { askPages() } }
    /// The pages of each browser that is unfolded.
    @Published private(set) var pages: [String: BrowserPages.Answer] = [:]
    private var asking: Set<String> = []
    private var browsers: [String: String] = [:]          // an app's folder and its identifier
    private var ticks = 0
    /// The last 30 readings of each program, for its lines.
    private(set) var cpu: [String: [Double]] = [:]
    private(set) var gpu: [String: [Double]] = [:]

    private let queue: DispatchQueue
    private let sampler: ProgramSampler
    private var watchers = 0
    private var timer: Timer?
    private var inFlight = false
    private var standIn = false

    private init() {
        queue = DispatchQueue(label: "coworker.programs", qos: .utility)
        sampler = ProgramSampler(queue: queue)
    }

    /// It is read while at least one page shows it.
    func watch() {
        watchers += 1
        guard timer == nil, !standIn else { return }
        let sampler = sampler
        queue.async { sampler.reset() }
        (cpu, gpu) = ([:], [:])
        tick()
        // Use shows with the second reading, so that one comes soon.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { ProgramMonitor.shared.tick() } }
        let t = Timer(timeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { ProgramMonitor.shared.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func unwatch() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { timer?.invalidate(); timer = nil; pages = [:] }
    }

    /// The tabs of each unfolded browser, when it is unfolded and every 6 seconds after that.
    private func askPages() {
        guard watchers > 0, !standIn, !LookShots.offline else { return }
        for r in snap.rows where unfolded.contains(r.id) && !asking.contains(r.id) {
            guard let b = r.bundle else { continue }
            let id = browsers[b] ?? Bundle(path: b)?.bundleIdentifier ?? ""
            browsers[b] = id
            guard let kind = BrowserPages.known[id] else { continue }
            // Not those an agent runs without a window.
            let pids = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
            guard !pids.isEmpty else { pages[r.id] = nil; continue }
            asking.insert(r.id)
            let name = r.id
            Task { @MainActor in
                let a = await BrowserPages.ask(pids, kind)
                asking.remove(name)
                // One that was too busy to answer has the pages it had.
                if a != .nothing, watchers > 0, pages[name] != a { pages[name] = a }
            }
        }
    }

    private func tick() {
        guard watchers > 0, !inFlight, !standIn else { return }
        inFlight = true
        ticks += 1
        if ticks % 3 == 0 { askPages() }
        var chats: [Int32: String] = [:]
        for s in AppModel.shared.sessions.sessions { if let p = s.engine?.pid { chats[p] = s.title } }
        let sampler = sampler, named = chats
        queue.async {
            let s = sampler.sample(chats: named)
            DispatchQueue.main.async { MainActor.assumeIsolated { ProgramMonitor.shared.take(s) } }
        }
    }

    private func take(_ s: ProgramSampler.Snapshot) {
        inFlight = false
        guard !standIn else { return }
        show(s)
    }

    private func show(_ s: ProgramSampler.Snapshot) {
        if s.ready {
            var c: [String: [Double]] = [:], g: [String: [Double]] = [:]
            for r in s.rows {
                c[r.id] = Array(((cpu[r.id] ?? []) + [r.cpu]).suffix(30))
                g[r.id] = Array(((gpu[r.id] ?? []) + [r.gpu]).suffix(30))
            }
            (cpu, gpu) = (c, g)
        }
        snap = s
    }

    /// Made-up readings for pictures; nil goes back to this Mac's own.
    func stand(in all: [ProgramSampler.Snapshot]?, pages: [String: BrowserPages.Answer] = [:]) {
        standIn = all != nil
        self.pages = pages
        (cpu, gpu) = ([:], [:])
        for s in all ?? [] { show(s) }
    }
}

// MARK: - The page

struct ProgramsView: View {
    @ObservedObject private var mon = ProgramMonitor.shared
    @AppStorage("programSort") private var raw = ProgramSort.cpu.rawValue
    /// The order from when the pointer came over the list.
    @State private var kept: [String]?

    static let cols: [CGFloat] = [112, 112, 66]          // CPU, GPU, memory
    private var sort: ProgramSort { ProgramSort(rawValue: raw) ?? .cpu }
    private var rows: [ProgramRow] { ProgramSort.held(sort.sorted(mon.snap.rows), as: kept) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                head(.name).frame(maxWidth: .infinity, alignment: .leading)
                head(.cpu, "100% is one core").frame(width: Self.cols[0], alignment: .leading)
                head(.gpu, mon.snap.gpu == nil && mon.snap.ready ? "macOS doesn't tell it on this Mac" : "100% is the whole GPU").frame(width: Self.cols[1], alignment: .leading)
                head(.mem).frame(width: Self.cols[2], alignment: .trailing)
            }
            .padding(.leading, 38).padding(.trailing, 38).padding(.bottom, 6)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if mon.snap.rows.isEmpty {
                        Text("Reading…").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    }
                    ForEach(rows) { r in
                        ProgramLine(row: r, cpu: mon.cpu[r.id] ?? [], gpu: mon.gpu[r.id] ?? [], ready: mon.snap.ready, tells: mon.snap.gpu != nil, open: mon.unfolded.contains(r.id)) {
                            if mon.unfolded.remove(r.id) == nil { mon.unfolded.insert(r.id) }
                        }
                        if mon.unfolded.contains(r.id) {
                            ForEach(sort.sorted(r.tasks)) { t in
                                ProgramTaskLine(task: t, ready: mon.snap.ready, tells: mon.snap.gpu != nil)
                                if t.word == "Pages" { BrowserPageLines(browser: r.id, answer: mon.pages[r.id], use: mon.snap.web, sort: sort, ready: mon.snap.ready) }
                            }
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
                .onHover { kept = $0 ? rows.map(\.id) : nil }
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
        }
        .onAppear { mon.watch() }
        .onDisappear { mon.unwatch() }
    }

    private func head(_ s: ProgramSort, _ help: String = "") -> some View {
        Button { raw = s.rawValue } label: {
            HStack(spacing: 3) {
                Text(s.title)
                if sort == s { Image(systemName: s == .name ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold)) }
            }
            .font(.system(size: 11, weight: sort == s ? .semibold : .regular))
            .foregroundStyle(sort == s ? Theme.text1 : Theme.text3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help.isEmpty ? "Sort by \(s.title.lowercased())" : "Sort by \(s.title) (\(help))")
    }
}

struct ProgramLine: View {
    var row: ProgramRow
    var cpu: [Double]
    var gpu: [Double]
    var ready: Bool
    var tells: Bool
    var open: Bool
    var toggle: () -> Void
    @State private var hover = false

    var body: some View {
        let c = ProgramsView.cols
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                ProgramIcon(row: row)
                Text(row.word).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if row.count > 1 { Text("\(row.count)").font(.system(size: 11)).foregroundStyle(Theme.text3).help("\(row.count) processes") }
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text3)
                    .rotationEffect(.degrees(open ? 90 : 0)).opacity(hover || open ? 1 : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            part(cpu, row.cpu, known: ready).frame(width: c[0], alignment: .leading)
            part(gpu, row.gpu, known: ready && tells).frame(width: c[1], alignment: .leading)
            Text(ActivityFormat.mem(row.mem)).foregroundStyle(.secondary).frame(width: c[2], alignment: .trailing)
        }
        .font(.system(size: 12.5)).monospacedDigit()
        .padding(.horizontal, 14).frame(height: 36)
        .background(hover ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: toggle)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    private func part(_ past: [Double], _ now: Double, known: Bool) -> some View {
        HStack(spacing: 6) {
            Sparkline(values: known ? past : [], tint: ActivityFormat.cpuTint(now, busy: false)).frame(width: 54, height: 16)
            Text(known ? ActivityFormat.cpu(now) : "-").foregroundStyle(now >= 80 ? Color.red : now < 0.05 ? Theme.text3 : Color.primary)
        }
    }
}

struct ProgramTaskLine: View {
    var task: ProgramTask
    var ready: Bool
    var tells: Bool

    var body: some View {
        let c = ProgramsView.cols
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(task.word).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                if task.count > 1 { Text("×\(task.count)").font(.system(size: 11)).foregroundStyle(Theme.text3).help("\(task.count) processes").layoutPriority(1) }
                if !task.place.isEmpty { Text(task.place).font(.system(size: 11)).foregroundStyle(Theme.text3).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            use(task.cpu, known: ready).frame(width: c[0], alignment: .leading)
            use(task.gpu, known: ready && tells).frame(width: c[1], alignment: .leading)
            Text(ActivityFormat.mem(task.mem)).foregroundStyle(Theme.text3).frame(width: c[2], alignment: .trailing)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.leading, 41).padding(.trailing, 14).frame(height: 26)
        .background(Color.primary.opacity(0.025))
    }

    private func use(_ v: Double, known: Bool) -> some View {
        Text(known ? ActivityFormat.cpu(v) : "-").foregroundStyle(v >= 80 ? Color.red : v < 0.05 ? Theme.text3 : Theme.text2).padding(.leading, 60)
    }
}

struct ProgramIcon: View {
    var row: ProgramRow

    var body: some View {
        if row.word == "Claude Code" { ProviderAppIcon(provider: .claude, size: 18) }
        else if row.word == "Codex" { ProviderAppIcon(provider: .codex, size: 18) }
        else if let b = row.bundle { Image(nsImage: Self.icon(b)).resizable().frame(width: 18, height: 18) }
        else { Image(systemName: row.symbol).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18, height: 18) }
    }

    @MainActor private static var icons: [String: NSImage] = [:]
    @MainActor private static func icon(_ bundle: String) -> NSImage {
        if let i = icons[bundle] { return i }
        let i = NSWorkspace.shared.icon(forFile: bundle)
        icons[bundle] = i
        return i
    }
}

// MARK: - Checks (--units) and pictures (--look-shots DIR programs)

enum ProgramTests {
    @MainActor static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let own = "/Applications/Own.app", web = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
        let names: [(String, String, String)] = [
            ("/Applications/Google Chrome.app/Contents/Frameworks/F.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "", "Google Chrome"),
            (own + "/Contents/MacOS/Own", "", AppInfo.name), (web, "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", "Safari"),
            (web, own + "/Contents/MacOS/Own", AppInfo.name), (web, "", "macOS"), ("/usr/libexec/trustd", "", "macOS"), ("", "", "macOS"),
            ("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", "", "macOS"), ("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", "", "Finder"),
            ("/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", "", "Screen"), ("/x/Metadata.framework/Versions/A/Support/mds_stores", "", "Spotlight"),
            ("/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python", "", "Python"), ("/x/venv/bin/python3.11", "", "Python"),
            ("/opt/homebrew/bin/node", own + "/Contents/MacOS/Own", "Node"), ("/Users/x/.local/share/claude/versions/2.1.0", "", "Claude Code"), ("/usr/local/bin/ffmpeg", "", "ffmpeg"),
        ]
        let wrong = names.filter { ProgramNames.program(path: $0.0, owner: $0.1, own: own).name != $0.2 }
        check("programs: each process goes to its program", wrong.isEmpty, wrong.map { "\($0.0) is \(ProgramNames.program(path: $0.0, owner: $0.1, own: own).name)" }.joined(separator: " / "))

        let scripts: [([String], String?)] = [
            (["node", "/x/tools/maps/server.mjs"], "maps/server.mjs"), (["node", "--no-warnings", "/x/saved.mjs", "web"], "saved.mjs"), (["node", "--require", "/x/a.cjs", "/x/tools/clock/mcp/server.mjs"], "clock/server.mjs"),
            (["node", "/x/node_modules/.pnpm/vite@7/node_modules/vite/bin/vite.js"], "vite"), (["python", "-W", "ignore", "server.py"], "server.py"), (["python3", "-m", "http.server"], "http.server"),
            (["node", "/x/node_modules/@acme/tool/dist/index.js"], "@acme/tool"), (["perl", "-ne", "print"], "Inline code"), (["python3", "-c", "x"], "Inline code"), (["node"], nil),
        ]
        let off = scripts.filter { ProgramNames.script($0.0) != $0.1 }
        check("programs: a script has a name that says which", off.isEmpty, off.map { "\($0.0.joined(separator: " ")) is \(ProgramNames.script($0.0) ?? "-")" }.joined(separator: " / "))
        let node = ProgramNames.program(path: "/bin/x/node", own: own), t = ProgramNames.task(node, path: "/bin/x/node", argv: ["node", "/x/a.mjs"], cwd: "/Users/x/maps", home: "/Users/x")
        check("programs: a task says its folder", t.word == "a.mjs" && t.place == "maps", "\(t)")
        let chrome = ProgramNames.program(path: "/Applications/C.app/Contents/MacOS/C", own: own)
        let parts = [["--type=renderer"], ["--type=renderer", "--extension-process"], ["--type=gpu-process"], ["--type=utility", "--utility-sub-type=network.mojom.NetworkService"], []]
            .map { ProgramNames.task(chrome, path: "/Applications/C.app/Contents/MacOS/C", argv: $0, cwd: "/", home: "/Users/x").word }
        check("programs: the parts of a browser", parts == ["Pages", "Extensions", "Graphics", "Network", "C"], parts.joined(separator: ", "))

        let ps = ProgramSampler.parse(ps: "    1     0  24576   1:46.90 /sbin/launchd\n  397    88 150608  40:55.62 /System/A B/WindowServer\nnot a line\n")
        check("programs: what ps writes is read", ps.count == 2 && ps[1] == .init(pid: 397, uid: 88, rss: 150608 * 1024, cpu: ps[1].cpu, path: "/System/A B/WindowServer") && abs(Double(ps[1].cpu) / 1e9 - 2455.62) < 0.01, "\(ps)")
        check("programs: hours and days too", ProgramSampler.seconds("2:03:04") == 7384 && ProgramSampler.seconds("1-00:00:01") == 86401, "")
        let top = ProgramSampler.parse(top: "Processes: 2 total\nPhysMem: 41G used\n\nPID    MEM\n397    774M+\n1      2192K\n77*    1G-\n")
        check("programs: what top writes is read", top == [397: 774 * 1_048_576, 1: 2192 * 1024, 77: 1_073_741_824], "\(top)")

        let rows = [ProgramRow(word: "A", cpu: 1.01, gpu: 9, mem: 5), ProgramRow(word: "B", cpu: 1.02, gpu: 0, mem: 7), ProgramRow(word: "C", cpu: 50, gpu: 3, mem: 1)]
        func order(_ s: ProgramSort) -> String { s.sorted(rows).map(\.word).joined() }
        check("programs: sorted by each column", order(.cpu) == "CBA" && order(.gpu) == "ACB" && order(.mem) == "BAC" && order(.name) == "ABC", ProgramSort.allCases.map(order).joined(separator: " "))
        check("programs: under the pointer no row moves", ProgramSort.held(rows, as: ["C", "gone", "A"]).map(\.word) == ["C", "A", "B"], "")

        // This Mac, with a busy process of our own.
        guard let p = ActivityMonitorTests.spawnTree() else { check("programs: start a test process", false, ""); return }
        let q = DispatchQueue(label: "programs-test"), sampler = ProgramSampler(queue: q)
        Thread.sleep(forTimeInterval: 0.3)
        let first = q.sync { sampler.sample(chats: [:]) }
        Thread.sleep(forTimeInterval: 1.5)
        let s = q.sync { sampler.sample(chats: [p.processIdentifier: "Book a table"]) }
        ProcStats.signalTree(p.processIdentifier, SIGKILL)
        var load = [0.0]
        getloadavg(&load, 1)
        let share = min(1, Double(ProcessInfo.processInfo.activeProcessorCount) / max(1, load[0]))
        let perl = s.rows.first { $0.word == "Perl" }, mac = s.rows.first { $0.word == "macOS" }
        check("programs: use is there from the second reading on", !first.ready && s.ready && first.rows.allSatisfy { $0.cpu == 0 }, "")
        check("programs: a busy program shows its CPU", (perl?.cpu ?? 0) > 40 * share, String(format: "%.1f%%, load %.0f", perl?.cpu ?? -1, load[0]))
        check("programs: macOS's own are there, with their memory", (mac?.count ?? 0) > 10 && (mac?.mem ?? 0) > 50_000_000, "\(mac?.count ?? 0), \(ActivityFormat.mem(mac?.mem ?? 0))")
        let inRows = s.rows.map(\.count).reduce(0, +), inTasks = s.rows.flatMap(\.tasks).map(\.count).reduce(0, +)
        check("programs: every process is in one program and one task", s.count > 50 && inRows == s.count && inTasks == s.count, "\(s.count), \(inRows), \(inTasks)")
        check("programs: a chat's process has the chat's title", s.rows.contains { $0.tasks.contains { $0.word == "Book a table" } }, "")
        let use = s.cpu > 0 && s.cpu <= 100, gpuFits = (0...100).contains(s.gpu ?? 0)
        check("programs: the whole Mac's use", use && gpuFits && s.used > 0 && s.used < s.ram * 2, "CPU \(s.cpu), GPU \(s.gpu.map { "\($0)" } ?? "not told"), \(ActivityFormat.mem(s.used))")
    }

    /// Made-up programs.
    static func demo(gpu: Bool = true) -> [ProgramSampler.Snapshot] {
        func row(_ name: String, _ bundle: String?, _ symbol: String, _ tasks: [(String, String, Int, Double, Double, UInt64)]) -> ProgramRow {
            var r = ProgramRow(word: name, bundle: bundle, symbol: symbol)
            r.tasks = tasks.map { ProgramTask(program: name, word: $0.0, place: $0.1, count: $0.2, cpu: $0.3, gpu: $0.4, mem: $0.5 * 1_048_576) }
            for t in r.tasks { r.count += t.count; r.cpu += t.cpu; r.gpu += t.gpu; r.mem += t.mem }
            return r
        }
        let rows = [
            row("Spotlight", nil, "magnifyingglass", [("mdworker_shared", "", 32, 91, 0, 94), ("mds_stores", "", 1, 23, 0, 291)]),
            row("Node", nil, "terminal", [("vite", "harbor", 1, 31.4, 0, 488), ("maps/server.mjs", "", 26, 0.4, 0, 389), ("dev.mjs", "atlas", 1, 0, 0, 521), ("book.test.mjs", "harbor", 4, 55, 0, 302)]),
            row("Screen", nil, "display", [("WindowServer", "", 1, 46.3, 7.4, 774)]),
            row("Claude Code", nil, "sparkle", [("Move the bookings", "", 1, 4.1, 0, 201), ("Offline tiles", "", 1, 0.9, 0, 106)]),
            row("Safari", "/Applications/Safari.app", "app", [("Pages", "", 9, 12.7, 0, 1756), ("Graphics", "", 1, 4.1, 11.8, 153), ("Safari", "", 1, 1.2, 0, 362)]),
            row(AppInfo.name, Bundle.main.bundlePath, "app", [(AppInfo.name, "", 1, 18.8, 2.1, 550), ("Chat tools", "", 27, 0, 0, 96)]),
            row("Python", nil, "terminal", [("train.py", "tides", 1, 98.7, 61.5, 2310), ("http.server", "harbor", 1, 0, 0, 15)]),
            row("macOS", nil, "gearshape", [("coreaudiod", "", 1, 6.5, 0, 32), ("trustd", "", 4, 2.6, 0, 28), ("launchd", "", 1, 1.3, 0, 24)]),
            row("Google Chrome", "/Applications/Google Chrome.app", "app", [("Pages", "", 5, 8.2, 0, 940), ("Extensions", "", 3, 0.2, 0, 210), ("Graphics", "", 1, 2.4, 3.1, 330), ("Google Chrome", "", 1, 1.1, 0, 231)]),
            row("Finder", "/System/Library/CoreServices/Finder.app", "app", [("Finder", "", 1, 0, 0, 59)]),
        ]
        return (0..<30).map { i in
            var s = ProgramSampler.Snapshot()
            s.cpu = 38
            s.gpu = gpu ? 83 : nil
            (s.used, s.ram, s.count, s.ready) = (41 << 30, 48 << 30, 1216, true)
            s.web = [1: .init(cpu: 8.4, mem: 869 << 20), 2: .init(cpu: 3.1, mem: 398 << 20), 3: .init(cpu: 0, mem: 104 << 20)]
            s.rows = rows.map { r in var r = r; if i < 29 { let w = 0.75 + 0.25 * sin(Double(i) * 0.9 + Double(r.word.count)); r.cpu *= w; r.gpu *= w }; return r }
            return s
        }
    }

    /// Pages of sites that are out there, for their icons.
    static let safari: [OpenPage] = [
        OpenPage(title: "Tide - Wikipedia", url: "https://en.wikipedia.org/wiki/Tide", pid: 2), OpenPage(title: "Swift.org - Documentation", url: "https://www.swift.org/documentation/", pid: 1),
        OpenPage(title: "Harbor", url: "http://localhost:3000/", pid: 3), OpenPage(title: "Moon - Wikipedia", url: "https://en.wikipedia.org/wiki/Moon", pid: 2), OpenPage(title: "Start Page", url: "favorites://"),
    ]
    static let chrome: [OpenPage] = [
        OpenPage(title: "Node.js: Run JavaScript Everywhere", url: "https://nodejs.org/en"), OpenPage(title: "MDN Web Docs", url: "https://developer.mozilla.org/en-US/"),
        OpenPage(title: "A page with a title that is much longer than the room there is for it beside its numbers, as some have", url: "https://www.python.org/"), OpenPage(hidden: true),
    ]

    @MainActor private static var window: NSWindow?
    @MainActor static func pages() -> [LookShots.Page] {
        func page(_ name: String, width: CGFloat = 980, height: CGFloat = 560, wait: Double = 1, unfolded: Set<String> = [], gpu: Bool = true, refused: Bool = false) -> LookShots.Page {
            LookShots.Page(name: name, wait: wait, window: { window }) {
                window?.orderOut(nil)
                let m = AppModel.shared
                LinkMeta.shared.stand(in: NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in
                    NSColor.systemTeal.setFill(); r.fill()
                    NSColor.white.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 8, dy: 8)).fill()
                    return true
                }, of: "localhost:3000")
                ProgramMonitor.shared.stand(in: demo(gpu: gpu), pages: ["Safari": .pages(safari), "Google Chrome": refused ? .refused : .pages(chrome)])
                ProgramMonitor.shared.unfolded = unfolded
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.title = "Activity Monitor"
                w.contentView = NSHostingView(rootView: ActivityWindow(only: .programs).environmentObject(m).environmentObject(m.sessions).environmentObject(m.workspaces).environmentObject(m.accounts))
                w.orderFront(nil)
                window = w
            }
        }
        return [page("all"), page("open", unfolded: ["Node", "Safari"]), page("narrow", width: 820, unfolded: ["Python"]), page("no-gpu", gpu: false),
                page("pages", height: 860, wait: 3.5, unfolded: ["Safari", "Google Chrome"]), page("refused", width: 820, height: 700, unfolded: ["Google Chrome"], refused: true)]
    }
}
