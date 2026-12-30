import Foundation
import AppKit

/// Why the app went away, written down for next time (5 Dec 2026: it "suddenly died", the system said SIGKILL, and
/// nothing on disk said why). Three records in `exits.log` in the data folder:
/// - a run that ended without quitting (killed or crashed): found at the next launch from `run.json`, a heartbeat the
///   app rewrites every 5 seconds and removes when it quits;
/// - who sent a SIGTERM (its pid and name), before the app quits for it;
/// - a frozen main thread: after 2.5 seconds a `sample` of the app goes to `hangs/` (once a minute, and once more when it
///   lasts), since a frozen app is often force quit, which is a SIGKILL with no crash report. And how long it took, once it is over.
enum Diagnostics {
    static var log: URL { Paths.support.appendingPathComponent("exits.log") }
    static var runFile: URL { Paths.support.appendingPathComponent("run.json") }
    static var hangs: URL { Paths.support.appendingPathComponent("hangs", isDirectory: true) }

    struct Run: Codable {
        var pid: Int32; var started: Date; var beat: Date; var version: String; var boot: String? = nil
        /// What a program outside may ask of this version that an older one would get wrong (the phone link reads it).
        var can: [String]? = ["forkAt", "side", "images"]
    }

    /// Another one each time the Mac starts. The clock can't tell: after a crash it was 40 minutes behind for a while (30 Dec 2026).
    static let boot: String? = {
        var n = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &n, nil, 0) == 0, n > 1 else { return nil }
        var b = [CChar](repeating: 0, count: n)
        return sysctlbyname("kern.bootsessionuuid", &b, &n, nil, 0) == 0 ? String(cString: b) : nil
    }()

    /// The main thread's last ping, on the clock that stops while the Mac sleeps (a night with the lid closed was
    /// logged as a 921 s freeze).
    nonisolated(unsafe) private(set) static var lastPing = ProcessInfo.processInfo.systemUptime
    nonisolated(unsafe) private static var sampling = false
    nonisolated(unsafe) private static var lastSample = Date.distantPast
    nonisolated(unsafe) private static var lastLong = Date.distantPast      // the last one of a freeze that had lasted ten seconds
    nonisolated(unsafe) private static var watchdog: DispatchSourceTimer?
    nonisolated(unsafe) private static var beatTimer: Timer?
    nonisolated(unsafe) private static var started = Date()
    /// How long the main thread has gone without its ping (0 when it is fine): read during layout by LoopBreaker.
    static var mainStalled: Double { watching ? max(0, ProcessInfo.processInfo.systemUptime - lastPing - 0.6) : 0 }
    nonisolated(unsafe) private static var watching = false

    /// The last run froze and was killed: this launch doesn't open the chat it had open (it may freeze again at once).
    nonisolated(unsafe) static var lastRunFroze = false
    /// Written by the signal handler (async-signal-safe: a plain store), read when the quit runs.
    nonisolated(unsafe) static var termSender: Int32 = 0

    /// The primary app only: checks how the last run ended, then starts the heartbeat and the hang watch.
    @MainActor static func start(watchOnly: Bool = false) {
        if !watchOnly { checkLastRun() }
        started = Date()
        beat()
        beatTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in beat() }
        // The main thread pings twice a second; a background timer notices when the pings stop.
        lastPing = ProcessInfo.processInfo.systemUptime      // set now: a lazy static would first be read by the watchdog, as "just now"
        // In every run loop mode: a text selection's mouse tracking runs its own mode, and the ping stopping there
        // looked like a freeze.
        let ping = Timer(timeInterval: 0.5, repeats: true) { _ in
            let now = ProcessInfo.processInfo.systemUptime, gap = now - lastPing
            lastPing = now
            var load = [0.0]
            if gap > 2.5, let line = over(gap, load: getloadavg(&load, 1) == 1 ? load[0] : 0) { write(line) }
        }
        watching = true
        RunLoop.main.add(ping, forMode: .common)
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { checkHang() }
        t.resume()
        watchdog = t
    }

    /// The app is quitting on purpose: no heartbeat left to look like a kill. Heartbeats still queued are written
    /// first and the file removed after them (one landing later would read as a kill at the next launch).
    static func cleanExit(_ why: String) {
        quitting = true
        let file = runFile
        io.sync { try? FileManager.default.removeItem(at: file) }
        if why != "quit" { write("Quit: \(why)") }
        flush()
    }
    nonisolated(unsafe) private static var quitting = false

    /// Waits for the queued writes (quitting, and checks that read the log right after writing it).
    static func flush() { io.sync {} }

    /// The sender of the SIGTERM being handled, as "pid 123 (build.sh)".
    static func senderName() -> String {
        let pid = termSender
        guard pid > 0 else { return "an unknown process" }
        var buf = [CChar](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        let name = n > 0 ? String(cString: buf) : "gone"
        return "pid \(pid) (\(name))"
    }

    /// Files are written here, never on the main thread: on a nearly full disk opening one small file took seconds,
    /// and the heartbeat every 5 s froze the window by itself (10 Dec 2026, hang-2026-12-10-002728).
    private static let io = DispatchQueue(label: "co.humanlike.coworker-code.diagnostics", qos: .utility)

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let text = "\(stamp)  [\(AppInfo.label)]  \(line)\n"
        let log = log
        io.async {
            if let h = try? FileHandle(forWritingTo: log) {
                h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
            } else {
                try? Data(text.utf8).write(to: log)
            }
        }
        DelayWatch.wrote(line)
        ReportUploader.exitLogged(line)     // crash, freeze and kill records go to the developer, when allowed
    }

    @MainActor private static func beat() {
        // The build too ("0.1.0 (25)"): a kill report named only "0.1.0", and the next run that writes it down may be
        // another build after an update.
        let r = Run(pid: getpid(), started: started, beat: Date(), version: AppInfo.label, boot: boot)
        let file = runFile
        if let d = try? JSONEncoder.iso.encode(r) { io.async { if !quitting { try? d.write(to: file, options: .atomic) } } }
    }

    /// A heartbeat left by a run that is gone means it never quit: killed (force quit, kill -9) or crashed.
    @MainActor static func checkLastRun() {
        guard let d = try? Data(contentsOf: runFile), let r = try? JSONDecoder.iso.decode(Run.self, from: d) else { return }
        try? FileManager.default.removeItem(at: runFile)
        guard r.pid != getpid(), kill(r.pid, 0) != 0 else { return }
        var line = "The last run (pid \(r.pid), \(r.version), started \(JobStore.stamp(r.started))) ended without quitting, "
            + "last seen alive \(JobStore.stamp(r.beat)): killed (force quit or kill -9) or crashed."
        if let b = r.boot, let now = boot, b != now { line += " The Mac went down with it." }
        if let report = crashReport(since: r.started) { line += " Crash report: \(report)" }
        if let hang = latestHang(since: r.started) { line += " It froze before: \(hang.path)"; lastRunFroze = true }
        write(line)
        NSLog("Coworker Code: %@", line)
    }

    private static func crashReport(since: Date) -> String? {
        let dir = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("CoworkerCode") && $0.pathExtension == "ips" }
            .first { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > since }?.path
    }

    private static func latestHang(since: Date) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: hangs, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > since }
            .max { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// What is written when a freeze is over: the log had only how long it had lasted when it was first seen ("3 s" for one of 26).
    /// In words of its own, for the lines with "blocked for" are counted, one for each freeze.
    static func over(_ gap: Double, load: Double) -> String? {
        gap > 2.5 ? "The window moves again after \(Int(gap.rounded())) s (load \(Int(load.rounded())))" : nil
    }

    /// Whether to look now: once a minute, and once more within it at a freeze that has lasted ten seconds. The one of 81 s began
    /// 24 s after another, and nobody looked until it was over (26 Dec 2026).
    static func looks(stalled: Double, sinceLast: Double, sinceLong: Double) -> Bool {
        stalled > 2.5 && (sinceLast > 60 || stalled > 10 && sinceLong > 60)
    }

    /// On the background timer: the main thread missed its pings for 2.5 seconds. It waited for 4 before, and `sample`
    /// takes a moment to start, so most freezes (3 to 5 s) were over when it looked: their samples showed nothing but
    /// the idle event loop (9 Dec 2026).
    private static func checkHang() {
        let stalled = ProcessInfo.processInfo.systemUptime - lastPing
        guard !sampling, looks(stalled: stalled, sinceLast: Date().timeIntervalSince(lastSample), sinceLong: Date().timeIntervalSince(lastLong)) else { return }
        sampling = true
        lastSample = Date()
        if stalled > 10 { lastLong = lastSample }
        try? FileManager.default.createDirectory(at: hangs, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
        let out = hangs.appendingPathComponent("hang-\(f.string(from: Date())).txt")
        write("The main thread has been blocked for \(Int(stalled)) s; sampling it to \(out.lastPathComponent)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(getpid()), "3", "-mayDie", "-file", out.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in sampling = false }
        do { try p.run() } catch { sampling = false }
        // Keep the newest 20.
        let all = ((try? FileManager.default.contentsOfDirectory(at: hangs, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in all.dropFirst(20) { try? FileManager.default.removeItem(at: old) }
    }
}
