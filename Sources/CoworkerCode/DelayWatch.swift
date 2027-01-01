import Combine
import Darwin
import Foundation

// Watches for what slows the work down (Delays.swift has the rules). Every five seconds it looks at what each working chat waits for,
// every ten at the Mac's memory, load, disk and heat. It learns how long each kind of command takes as a rule, so one that takes much
// longer is found by itself, with what the Mac had at that time. Kept in `delays.jsonl`, one line for each entry, for 90 days; what
// exits.log has (freezes, crashes, commands ended for their memory) is read from there.

@MainActor
final class DelayWatch: ObservableObject {
    static let shared = DelayWatch()

    /// What is over, in no order: from this file and from exits.log.
    @Published private(set) var past: [DelayEvent] = []
    /// What goes on now: the Mac's troubles first, then the chats that wait.
    @Published private(set) var now: [DelayEvent] = []
    private(set) var running = false

    /// What a chat waits for at this moment. `key` changes when it is something else.
    struct Step: Equatable { var key: String, on: DelayEvent.On, title: String, since: Date, signature = "" }
    private struct Wait { var step: Step; var last: Date }

    /// What macOS wrote about crashes of the whole Mac.
    private var macCrashes: [DelayEvent] = []
    /// And about crashes of this app.
    private var appCrashes: [AppCrash] = []
    private var kept: [DelayEvent] = [], logged: [DelayEvent] = [], lines: [DelayLog.Line] = []
    private var waits: [UUID: Wait] = [:], mac = MacTroubles()
    /// The last change of a chat's rows, for how long its model has said nothing.
    private var said: [UUID: (mark: Int, at: Date)] = [:]
    private var usual: [String: [Double]] = [:]
    private var lastWall = Date(), lastUp = ProcessInfo.processInfo.systemUptime, ticks = 0
    private var rereading = false, looking = false
    private let file: URL, usualFile: URL
    private static let io = DispatchQueue(label: "co.humanlike.coworker-code.delays", qos: .utility)
    nonisolated(unsafe) private static var cpu: [String: UInt64] = [:]
    nonisolated static let days = 90.0

    init(folder: URL = Paths.support) {
        file = folder.appendingPathComponent("delays.jsonl"); usualFile = folder.appendingPathComponent("step-times.json")
    }

    // MARK: starting

    func start() {
        guard !running else { return }
        running = true
        if Self.since == nil { UserDefaults.standard.set(Date(), forKey: Self.sinceKey) }
        let file = file, usualFile = usualFile, log = Diagnostics.log
        // What builds 84 to 88 learned: every Codex command under one name, and a file's reading as long as the command before it.
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("delays-usual.json"))
        Task {
            let (old, how, text, crashes, own) = await Task.detached(priority: .utility) { () -> ([DelayEvent], [String: [Double]], [DelayLog.Line], [DelayEvent], [AppCrash]) in
                let old = Self.read(file)
                let how = (try? Data(contentsOf: usualFile)).flatMap { try? JSONDecoder().decode([String: [Double]].self, from: $0) } ?? [:]
                return (old, how, DelayLog.lines((try? String(contentsOf: log, encoding: .utf8)) ?? ""), MacCrash.reports(), AppCrash.reports())
            }.value
            kept = old + kept; usual.merge(how) { a, _ in a }
            // What was written while it was being read is in the file too.
            lines = text + lines.filter { l in !text.contains { $0.at == l.at && $0.text == l.text } }
            (macCrashes, appCrashes) = (crashes, own)
            logged = DelayLog.events(lines, mac: crashes, apps: own)
            show()
            (lastWall, lastUp) = (Date(), ProcessInfo.processInfo.systemUptime)
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000_000); tick() }
        }
    }

    /// One entry a line; a later line of the same entry takes the place of the earlier one. Written anew without what is too old.
    nonisolated static func read(_ file: URL, now: Date = Date()) -> [DelayEvent] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let d = JSONDecoder.iso, lines = text.split(whereSeparator: \.isNewline)
        var at: [String: Int] = [:], out: [DelayEvent] = []
        for l in lines {
            guard let e = try? d.decode(DelayEvent.self, from: Data(l.utf8)), now.timeIntervalSince(e.until) < days * 86400, !e.misjudged else { continue }
            if let i = at[e.id] { out[i] = e } else { at[e.id] = out.count; out.append(e) }
        }
        if lines.count > out.count + 200 {
            let c = JSONEncoder.iso
            try? Data(out.compactMap { (try? c.encode($0)).map { String(decoding: $0, as: UTF8.self) + "\n" } }.joined().utf8).write(to: file, options: .atomic)
        }
        return out
    }

    private func keep(_ e: DelayEvent) {
        if let i = kept.lastIndex(where: { $0.id == e.id }) { kept[i] = e } else { kept.append(e) }
        write(e)
    }
    private func write(_ e: DelayEvent) {
        let file = file
        Self.io.async {
            guard var d = try? JSONEncoder.iso.encode(e) else { return }
            d.append(10)
            // On a full disk nothing is written; the page still has it until the app quits.
            if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: d); try? h.close() } else { try? d.write(to: file) }
        }
    }
    private func show() { let all = kept + logged; if all != past { past = all } }

    private static let sinceKey = "delaysSince"
    /// When it began to watch.
    static var since: Date? { UserDefaults.standard.object(forKey: sinceKey) as? Date }

    /// The app quits: what goes on is over for it.
    func end() {
        guard running else { return }
        let at = Date()
        for (id, w) in waits { over(id, AppModel.shared.sessions.session(id)?.title, w, at) }
        for e in mac.close(at) { keep(e) }
        waits = [:]; running = false
        Self.io.sync {}
    }

    // MARK: what others tell it

    /// A line that goes into exits.log (from any thread).
    nonisolated static func wrote(_ text: String) {
        let l = DelayLog.Line(at: Date(), text: text)
        Task { @MainActor in
            let me = shared
            guard me.running else { return }
            me.lines.append(l)
            guard !me.rereading else { return }
            me.rereading = true
            // A window that stutters writes a line every few seconds.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            me.rereading = false
            let lines = me.lines, crashes = me.macCrashes, own = me.appCrashes
            me.logged = await Task.detached(priority: .utility) { DelayLog.events(lines, mac: crashes, apps: own) }.value
            me.show()
        }
    }

    /// macOS can be later with its report of a crash than the app is with its start.
    private func readCrashes() {
        let lines = lines, had = macCrashes, hadOwn = appCrashes
        Task {
            let new = await Task.detached(priority: .utility) { () -> ([DelayEvent], [AppCrash], [DelayEvent])? in
                let r = MacCrash.reports(), own = AppCrash.reports()
                return r.map(\.at) == had.map(\.at) && own == hadOwn ? nil : (r, own, DelayLog.events(lines, mac: r, apps: own))
            }.value
            if let new { (macCrashes, appCrashes, logged) = new; show() }
        }
    }

    /// A chat's turn ended with an error.
    func failed(_ s: AgentSession, _ item: TItem) {
        guard running else { return }
        let text = item.text.split(whereSeparator: \.isNewline).first.map { String($0).trimmed } ?? ""
        // The same again within ten minutes is one entry.
        if var e = kept.last(where: { $0.kind == .error && $0.chat == s.id }), e.title == text.clipped(110), item.at.timeIntervalSince(e.until) < 600 {
            e.count += 1; e.until = item.at; e.seconds = 0
            keep(e); show(); return
        }
        var e = DelayEvent(.error, item.at, text.isEmpty ? "Stopped with an error" : text.clipped(110))
        (e.chat, e.chatTitle) = (s.id, s.title)
        e.cause = DelayRules.cause(item.at.addingTimeInterval(-60), item.at, troubles)
        keep(e); show()
    }

    // MARK: looking

    private var troubles: [DelayEvent] {
        let from = Date().addingTimeInterval(-86400)
        return kept.filter { $0.kind != .wait && $0.kind != .error && $0.until > from } + mac.open.values.map { e in var e = e; e.until = Date(); return e }
    }

    func tick(_ at: Date = Date(), up: Double = ProcessInfo.processInfo.systemUptime, chats: [AgentSession]? = nil) {
        // The clock went on and the Mac's own didn't: it slept in between.
        let slept = at.timeIntervalSince(lastWall) - (up - lastUp)
        if slept > 20, up >= lastUp {
            for e in mac.close(lastWall) { keep(e) }
            // Awake for a moment in the night and asleep again is one sleep.
            if var e = kept.last(where: { $0.kind == .sleep }), lastWall.timeIntervalSince(e.until) < 180 { e.until = at; e.seconds += slept; e.count += 1; keep(e) }
            else { keep(DelayEvent(.sleep, lastWall, until: at, seconds: slept, "The Mac slept")) }
        }
        (lastWall, lastUp) = (at, up)
        ticks += 1
        // A trouble that goes on is on the disk every minute, in case the app or the Mac ends in the middle of it.
        if ticks % 12 == 0 { for e in mac.open.values { write(e) } }
        if ticks % 2 == 1 { look() }
        if running, ticks == 24 || ticks % 720 == 0 { readCrashes() }
        let all = chats ?? AppModel.shared.sessions.sessions
        var here: Set<UUID> = []
        for s in all {
            guard let step = step(s, at) else { continue }
            here.insert(s.id)
            if let w = waits[s.id], w.step.key != step.key { over(s.id, s.title, w, at) }
            waits[s.id] = Wait(step: step, last: at)
        }
        for (id, w) in waits where !here.contains(id) { over(id, all.first { $0.id == id }?.title, w, at); waits[id] = nil; said[id] = nil }
        open(all, at)
        show()
    }

    /// What this chat waits for, if for anything.
    func step(_ s: AgentSession, _ at: Date) -> Step? {
        if s.archivedAt != nil { return nil }
        // What its model said last counts only while it is the model that works: a pause in between is not its silence.
        let spoke = said.removeValue(forKey: s.id)
        func began(_ key: String) -> Date { waits[s.id].flatMap { $0.step.key == key ? $0.step.since : nil } ?? at }
        if s.netPaused { return Step(key: "network", on: .network, title: "Waited for the network", since: began("network")) }
        if s.state == .waiting { return Step(key: "you", on: .you, title: "Waited for your answer", since: s.waitingSince ?? began("you")) }
        if s.state == .starting { return Step(key: "start", on: .start, title: "Its agent was starting", since: began("start")) }
        if s.state.busy {
            // What it runs in the foreground; without that its model thinks or writes.
            if let t = Self.call(s) {
                let w = waits[s.id].flatMap { $0.step.on == .step ? $0 : nil }, same = w?.step.key == t.id
                // Calls sent together stand behind the first of them. The next one is waited for only from when that was over, and how
                // long it takes from then on says nothing about it as a rule.
                let behind = same ? w!.step.signature.isEmpty : (w.map { t.at <= $0.last } ?? false)
                return Step(key: t.id, on: .step, title: Self.name(t).clipped(90), since: same ? w!.step.since : behind ? at : t.at,
                            signature: same ? w!.step.signature : behind ? "" : DelayRules.signature(tool: t.toolName ?? "A step", command: Self.command(t)))
            }
            var h = Hasher(); h.combine(s.rowCount); if let l = s.latest(1).last { h.combine(l.id); h.combine(l.text.utf8.count); h.combine(l.status) }
            let mark = h.finalize()
            let since = spoke?.mark == mark ? spoke!.at : at
            said[s.id] = (mark, since)
            return Step(key: "model \(since.timeIntervalSince1970)", on: .model, title: "Waited for the model", since: since)
        }
        if s.held != nil { return Step(key: "limit", on: .limit, title: "Waited for room in the usage limit", since: began("limit")) }
        // All it could do without you is done: a question or a password window is still open.
        if s.hasOpenQuestion { return Step(key: "you", on: .you, title: "Waited for your answer", since: began("you")) }
        if let g = s.goal, g.state == .waiting {
            // It wakes for a moment to look, and waits on: `over` makes one entry of those.
            return Step(key: "work", on: .work, title: (g.word.isEmpty ? "Waited for work in the background" : g.word).clipped(110), since: began("work"))
        }
        return nil
    }

    /// The call its turn waits for: the first one that still runs. Claude Code marks every longer command as background work from its
    /// first second; one really left in the background has its answer at once and runs on.
    static func call(_ s: AgentSession) -> TItem? {
        let from = s.turnStart ?? .distantPast
        return s.latest(300).first {
            $0.kind == .tool && $0.status == "running" && $0.parent == nil && $0.at >= from
                && ($0.meta["background"] != "1" || s.provider == .claude && $0.meta["resultUuid"] == nil)
        }
    }

    /// A command as typed. Codex gives it as it is, Claude Code in JSON.
    static func command(_ t: TItem) -> String? {
        if let c = Activity.command(t) { return c }
        guard ToolStyle.kind(t) == .command, let i = t.toolInput, JSONText.decode(i) == nil, !i.trimmed.isEmpty else { return nil }
        return i.trimmed
    }

    /// What a call does, in words.
    static func name(_ t: TItem) -> String {
        if let n = Activity.describe(t) ?? command(t) { return n }
        if let (place, deed) = ToolStyle.words(t.toolName, t.toolInput.flatMap(JSONText.decode)) { return place + " · " + deed.did }
        return t.toolName ?? "A step"
    }

    private func entry(_ id: UUID, _ title: String?, _ w: Wait, _ at: Date) -> DelayEvent? {
        let took = at.timeIntervalSince(w.step.since)
        let how = w.step.on == .step ? DelayRules.slow(took, usual[w.step.signature] ?? []) : nil
        guard took >= DelayRules.least(w.step.on) || how != nil else { return nil }
        var e = DelayEvent(.wait, w.step.since, until: at, w.step.title)
        (e.chat, e.chatTitle, e.on, e.usual) = (id, title, w.step.on, how)
        // You being away is nobody's delay.
        e.cause = w.step.on == .you ? nil : DelayRules.cause(w.step.since, at, troubles)
        return e
    }

    private func over(_ id: UUID, _ title: String?, _ w: Wait, _ at: Date) {
        let e = entry(id, title, w, at)
        if w.step.on == .step, !w.step.signature.isEmpty {
            let took = at.timeIntervalSince(w.step.since)
            // What is over in a few seconds is never what you wait for. A sleep in between says nothing about the command.
            if took >= 10, e?.cause?.contains(.sleep) != true { learn(w.step.signature, took) }
        }
        guard var e else { return }
        if e.on == .work, var last = kept.last(where: { $0.chat == id && $0.kind == .wait }), last.on == .work, e.at.timeIntervalSince(last.until) < 240 {
            last.until = e.until; last.seconds += e.seconds; last.title = e.title; last.count += 1
            last.cause = DelayRules.cause(last.at, last.until, troubles)
            e = last
        }
        keep(e)
    }

    private func learn(_ signature: String, _ took: Double) {
        usual[signature, default: []].append(took.rounded())
        if usual[signature]!.count > 20 { usual[signature]!.removeFirst() }
        let all = usual, file = usualFile
        Self.io.async { if let d = try? JSONEncoder().encode(all) { try? d.write(to: file, options: .atomic) } }
    }

    private func open(_ all: [AgentSession], _ at: Date) {
        let macs = MacTroubles.kinds.compactMap { mac.open[$0] }
        let chats = waits.compactMap { id, w -> DelayEvent? in
            // The same entry each time, or the list would jump.
            guard var e = entry(id, all.first { $0.id == id }?.title, w, at) else { return nil }
            e.id = "now \(id) \(w.step.key)"; return e
        }.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let next = macs + chats
        // How long is counted by the page; a new second alone tells nobody anything.
        func same(_ a: [DelayEvent], _ b: [DelayEvent]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { $0.id == $1.id && $0.title == $1.title && $0.detail == $1.detail && $0.cause == $1.cause && $0.chatTitle == $1.chatTitle && ($0.usual == nil) == ($1.usual == nil) } }
        if !same(next, now) { now = next }
    }

    /// The Mac is slow now, in few words; nil when it isn't.
    var slowNow: String? { let k = now.filter { $0.kind != .wait }.map(\.kind); return k.isEmpty ? nil : k.contains(.memory) ? "Memory full" : k.contains(.load) ? "Mac overloaded" : k.contains(.disk) ? "Disk nearly full" : "Mac too hot" }

    // MARK: the Mac

    private func look() {
        guard !looking else { return }
        looking = true
        let watched = Array(mac.open.keys)
        Task {
            let (r, who) = await Task.detached(priority: .utility) { (Self.reading(), watched.contains { $0 == .memory || $0 == .load } ? Self.users() : nil) }.value
            looking = false
            take(r)
            if let who { mac.name(.memory, who.memory); if !who.cpu.isEmpty { mac.name(.load, who.cpu) } }
        }
    }
    func take(_ r: MacReading) {
        let had = Set(mac.open.keys), was = mac.take(r)
        for e in was.ended { keep(e) }
        // It is written as it begins: memory filled up and took the Mac down within four minutes (30 Dec 2026).
        for (k, e) in mac.open where !had.contains(k) { write(e) }
        if was.moved { open(AppModel.shared.sessions.sessions, r.at) }
    }

    nonisolated static func reading() -> MacReading {
        var r = MacReading()
        var l = [0.0]
        if getloadavg(&l, 1) == 1 { r.load = l[0] }
        r.cores = ProcessInfo.processInfo.activeProcessorCount
        var level: Int32 = 0, n = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, nil, 0) == 0 { r.level = Int(level) }
        var sw = xsw_usage(), m = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &m, nil, 0) == 0 { r.swap = sw.xsu_used }
        r.ram = ProcessInfo.processInfo.physicalMemory
        var pressed: UInt64 = 0, p = MemoryLayout<UInt64>.size
        if sysctlbyname("vm.compressor_bytes_used", &pressed, &p, nil, 0) == 0, p == MemoryLayout<UInt64>.size { r.squeezed = pressed }
        var fs = statfs()
        if statfs(Paths.support.path, &fs) == 0 { r.disk = UInt64(fs.f_bavail) * UInt64(fs.f_bsize) }
        r.hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        return r
    }

    /// Who holds the most memory and who used the processors most since the last look: programs of one name together. Only while the Mac is in trouble.
    nonisolated static func users() -> (memory: String, cpu: String) {
        var held: [String: (UInt64, Int)] = [:], used: [String: (UInt64, Int)] = [:], next: [String: UInt64] = [:]
        for p in ProcStats.ownPids() {
            guard let i = ProcStats.info(p), let u = ProcStats.usage(p) else { continue }
            let a = held[i.name] ?? (0, 0); held[i.name] = (a.0 + u.mem, a.1 + 1)
            next[i.key] = u.cpu
            if let b = cpu[i.key], u.cpu > b { let c = used[i.name] ?? (0, 0); used[i.name] = (c.0 + u.cpu - b, c.1 + 1) }
        }
        cpu = next
        func top(_ d: [String: (UInt64, Int)], _ more: (UInt64) -> String) -> String {
            d.sorted { ($0.value.0, $1.key) > ($1.value.0, $0.key) }.prefix(2).map { k, v in k + (v.1 > 1 ? " ×\(v.1)" : "") + more(v.0) }.joined(separator: ", ")
        }
        // What macOS runs for itself is not among them, and only `top` may read it: on 28 December its sound service held 38 GB for hours.
        for p in system() { let a = held[p.name] ?? (0, 0); held[p.name] = (a.0 + p.held, a.1 + 1) }
        return (top(held) { " " + ActivityFormat.mem($0) }, top(used) { _ in "" })
    }

    nonisolated(unsafe) private static var systemSeen: (at: Date, all: [DelayRules.Held]) = (.distantPast, [])
    /// Other users' processes (macOS's own) with a gigabyte or more. `top` takes a second or two, so once a minute.
    nonisolated private static func system() -> [DelayRules.Held] {
        guard Date().timeIntervalSince(systemSeen.at) > 60 else { return systemSeen.all }
        systemSeen.at = Date()
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        p.arguments = ["-l", "1", "-o", "mem", "-n", "20", "-stats", "uid,mem,command"]
        (p.standardOutput, p.standardError, p.standardInput) = (out, FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return systemSeen.all }
        // A Mac in trouble may never answer it.
        let end = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: end)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit(); end.cancel()
        systemSeen.all = DelayRules.held(top: text, not: getuid())
        return systemSeen.all
    }

    // MARK: checks and pictures

    func flush() { Self.io.sync {} }
    func setForTests(past: [DelayEvent], now: [DelayEvent]) { (kept, logged, self.now) = (past, [], now); self.past = past }
    func runForTests() { running = true }
    func learned(_ s: String) -> [Double] { usual[s] ?? [] }
    func learnForTests(_ s: String, _ v: [Double]) { usual[s] = v }
}
