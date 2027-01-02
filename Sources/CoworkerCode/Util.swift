import Foundation

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func s(_ k: String) -> String? { self[k] as? String }
    func d(_ k: String) -> JSON? { self[k] as? JSON }
    func a(_ k: String) -> [Any]? { self[k] as? [Any] }
    func n(_ k: String) -> Double? {
        if let v = self[k] as? NSNumber { return v.doubleValue }
        if let v = self[k] as? String { return Double(v) }
        return nil
    }
    func b(_ k: String) -> Bool? { self[k] as? Bool }
}

enum JSONText {
    static func encode(_ obj: Any, pretty: Bool = false) -> String {
        guard JSONSerialization.isValidJSONObject(obj) else {
            if let s = obj as? String { return s }
            return "\(obj)"
        }
        var opts: JSONSerialization.WritingOptions = [.withoutEscapingSlashes]
        if pretty { opts.formUnion([.prettyPrinted, .sortedKeys]) }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: opts) else { return "\(obj)" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ s: String) -> JSON? {
        guard let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }

    static func decode(_ d: Data) -> JSON? { (try? JSONSerialization.jsonObject(with: d)) as? JSON }

    static func any(_ s: String) -> Any? {
        guard let data = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func read(_ path: String) -> JSON? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSON
    }
}

extension Substring {
    var trimmed: String { String(self).trimmed }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    // Counting characters reads the whole text: only one that could be too long is counted (a command's output was, on
    // every piece of it that came in).
    func clipped(_ n: Int) -> String { utf8.count > n && count > n ? String(prefix(n)) + "…" : self }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// The app's data folder. COWORKER_CODE_SUPPORT points checks run from a shell at a scratch folder instead.
    static let support: URL = {
        let custom = ProcessInfo.processInfo.environment["COWORKER_CODE_SUPPORT"] ?? ""
        let u = !custom.isEmpty ? URL(fileURLWithPath: custom, isDirectory: true)
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Coworker Code", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static func tilde(_ p: String) -> String { p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p }
}

enum Dates {
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    /// Parses ISO 8601 with any number of fractional digits (the usage API sends microseconds).
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let cleaned = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return iso.date(from: cleaned)
    }

    static func epoch(_ v: Double?) -> Date? {
        guard let v, v > 0 else { return nil }
        return Date(timeIntervalSince1970: v > 10_000_000_000 ? v / 1000 : v)
    }

    static func until(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "" }
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "now" }
        return duration(s)
    }

    static func duration(_ s: TimeInterval) -> String {
        let m = Int(s / 60)
        if m < 1 { return "<1m" }
        if m < 60 { return "\(m)m" }
        let h = m / 60
        if h < 24 { return m % 60 == 0 ? "\(h)h" : "\(h)h \(m % 60)m" }
        let d = h / 24
        return h % 24 == 0 ? "\(d)d" : "\(d)d \(h % 24)h"
    }

    /// "just now", "5m ago", "3h ago", "2d ago".
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "just now" }
        return duration(s) + " ago"
    }

    static func clock(_ d: Date?) -> String {
        guard let d else { return "" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }
}

struct ShellResult {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
}

enum Shell {
    /// PATH from the login shell, so the app finds claude/codex when opened from Finder.
    static let userPATH: String = {
        let fallback = [Paths.home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                        "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        let r = runSync("/bin/zsh", ["-lc", "printf %s \"$PATH\""], env: ProcessInfo.processInfo.environment, cwd: nil, timeout: 4)
        let p = r.out.trimmed
        return p.isEmpty ? fallback : p + ":" + fallback
    }()

    static func which(_ name: String) -> String? {
        for dir in userPATH.split(separator: ":") {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Environment for child CLIs: inherits the user's, drops anything that would redirect auth or config, and Orca's
    /// variables (with them, the hooks Orca installs in ~/.claude/settings.json would report these runs to Orca and
    /// could answer their permission prompts).
    static func baseEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.hasPrefix("CLAUDE") || k.hasPrefix("ANTHROPIC_") || k.hasPrefix("CODEX_")
            || k == "OPENAI_API_KEY" || k == "OPENAI_BASE_URL" || k.hasPrefix("ORCA_") {
            env.removeValue(forKey: k)
        }
        env["DISABLE_AUTOUPDATER"] = "1"   // agents never update the CLI: CLIUpdater does, one at a time, and never down
        env["PATH"] = userPATH
        if env["TERM"] == nil { env["TERM"] = "xterm-256color" }
        return env
    }

    static func run(_ exe: String, _ args: [String], env: [String: String]? = nil, cwd: String? = nil,
                    timeout: TimeInterval = 30) async -> ShellResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runSync(exe, args, env: env ?? baseEnv(), cwd: cwd, timeout: timeout))
            }
        }
    }

    static func run(_ l: Launch, timeout: TimeInterval = 30) async -> ShellResult {
        await run(l.exe, l.args, env: l.env, cwd: l.cwd, timeout: timeout)
    }

    static func runSync(_ exe: String, _ args: [String], env: [String: String], cwd: String?, timeout: TimeInterval) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = env
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let end = ProgramEnd(p)
        do { try p.run() } catch { return ShellResult(status: -1, out: "", err: error.localizedDescription) }
        let o = DataBox(), e = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { o.set(out.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        group.enter()
        DispatchQueue.global().async { e.set(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        end.wait()
        _ = group.wait(timeout: .now() + 2)
        killer.cancel()
        return ShellResult(status: p.terminationStatus, out: String(decoding: o.get(), as: UTF8.self),
                           err: String(decoding: e.get(), as: UTF8.self))
    }
}

/// Waits for the end of a program. Made before it runs: `waitUntilExit` turns the thread's run loop, and for a program that was over at
/// once it now and then waited for good on a busy Mac, long after the end (30 Dec 2026: two of four copies to the cloud hung there).
final class ProgramEnd: @unchecked Sendable {
    private let over = DispatchSemaphore(value: 0)
    init(_ p: Process) { p.terminationHandler = { [over] _ in over.signal() } }
    func wait() { over.wait(); over.signal() }
}

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// What to run for an account: the local CLI with its profile folder, or the same over SSH on a VPS.
struct Launch {
    var exe: String
    var args: [String]
    var env: [String: String]
    var cwd: String?
}

enum Launcher {
    static func claude(_ a: Account, _ args: [String], cwd: String?) -> Launch? {
        if a.isVPS { return nil }
        if let host = a.host {
            var envs: [String: String] = [:]
            if a.home != "~/.claude" { envs["CLAUDE_CONFIG_DIR"] = a.home }
            return ssh(host, remote(cwd: cwd, envs: envs, tool: "claude", args: args))
        }
        guard let exe = Shell.which("claude") else { return nil }
        var env = Shell.baseEnv()
        if !a.isDefaultHome { env["CLAUDE_CONFIG_DIR"] = a.home }
        // wait_for_session (CoworkerMCP.swift) holds a tool call open for up to 10 minutes.
        if env["MCP_TOOL_TIMEOUT"] == nil { env["MCP_TOOL_TIMEOUT"] = "900000" }
        return Launch(exe: exe, args: args, env: env, cwd: cwd)
    }

    static func codex(_ a: Account, _ args: [String], cwd: String?) -> Launch? {
        if a.isVPS { return nil }
        if let host = a.host {
            return ssh(host, remote(cwd: cwd, envs: ["CODEX_HOME": a.home], tool: "codex", args: args))
        }
        guard let found = Shell.which("codex") else { return nil }
        let (exe, own) = codexProgram(found)
        var env = Shell.baseEnv().merging(own) { $1 }
        env["CODEX_HOME"] = a.home
        return Launch(exe: exe, args: args, env: env, cwd: cwd)
    }

    /// Codex itself, and what npm's `codex` sets for it. That one is a Node program that finds Codex, starts it and waits:
    /// 30 MB for each chat and 0.2 s at each start (26 Dec 2026). Any other `codex`, and one laid out in another way (pnpm
    /// and Bun put the program beside it, and have names of their own), is started as it is.
    static func codexProgram(_ found: String) -> (exe: String, env: [String: String]) {
        let js = URL(fileURLWithPath: found).resolvingSymlinksInPath().path, end = "/node_modules/@openai/codex/bin/codex.js"
        guard js.hasSuffix(end) else { return (found, [:]) }
        let root = String(js.dropLast("/bin/codex.js".count))
        #if arch(arm64)
        let (part, target) = ("codex-darwin-arm64", "aarch64-apple-darwin")
        #else
        let (part, target) = ("codex-darwin-x64", "x86_64-apple-darwin")
        #endif
        let exe = "\(root)/node_modules/@openai/\(part)/vendor/\(target)/bin/codex"
        guard FileManager.default.isExecutableFile(atPath: exe) else { return (found, [:]) }
        return (exe, ["CODEX_MANAGED_BY_NPM": "1", "CODEX_MANAGED_PACKAGE_ROOT": root])
    }

    /// The Antigravity CLI. It has one sign-in per Mac (~/.gemini), so it only runs here.
    static func agy(_ a: Account, _ args: [String], cwd: String?) -> Launch? {
        guard !a.isVPS, a.host == nil else { return nil }
        guard let exe = Shell.which("agy") ?? [Paths.home + "/.local/bin/agy"].first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return nil }
        return Launch(exe: exe, args: args, env: Shell.baseEnv(), cwd: cwd)
    }

    static func ssh(_ host: String, _ command: String) -> Launch {
        Launch(exe: "/usr/bin/ssh",
               args: ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=30", host, command],
               env: Shell.baseEnv(), cwd: nil)
    }

    static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A remote value that may start with ~/ (expanded by the remote shell).
    static func qPath(_ s: String) -> String {
        if s == "~" { return "\"$HOME\"" }
        if s.hasPrefix("~/") { return "\"$HOME\"/" + q(String(s.dropFirst(2))) }
        return q(s)
    }

    static func remote(cwd: String?, envs: [String: String], tool: String, args: [String]) -> String {
        var parts: [String] = []
        if let cwd { parts.append("cd \(qPath(cwd)) &&") }
        parts.append("env")
        for (k, v) in envs.sorted(by: { $0.key < $1.key }) { parts.append("\(k)=\(qPath(v))") }
        parts.append(tool)
        parts += args.map(q)
        // A login shell so ~/.local/bin and nvm paths are on PATH.
        return "bash -lc " + q(parts.joined(separator: " "))
    }
}

/// A child process that reports stdout line by line on the main actor and accepts stdin lines.
final class LineProcess {
    let launch: Launch
    private let process = Process()
    var pid: Int32 { process.processIdentifier }
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private var buffer = Data()
    /// Bytes of `buffer` already looked through for the end of a line: a line of several megabytes (a screenshot)
    /// comes in many pieces, and each one searched it again from its start.
    private var searched = 0
    private let lock = NSLock()
    private(set) var stderrTail = ""

    var onLine: (@MainActor (String) -> Void)?
    /// Each line as JSON, instead of `onLine`: read where the line arrives, so a big one never holds up the window.
    var onJSON: (@MainActor (JSON) -> Void)?
    var onStderr: (@MainActor (String) -> Void)?
    var onExit: (@MainActor (Int32) -> Void)?

    init(_ launch: Launch) { self.launch = launch }

    var isRunning: Bool { process.isRunning }

    func start() throws {
        process.executableURL = URL(fileURLWithPath: launch.exe)
        process.arguments = launch.args
        process.environment = launch.env
        if let cwd = launch.cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.consume(d)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + s).suffix(4000))
                MainActor.assumeIsolated { self.onStderr?(s) }
            }
        }
        process.terminationHandler = { [weak self] p in
            let code = p.terminationStatus
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard let self else { return }
                self.flushRemainder()
                MainActor.assumeIsolated { self.onExit?(code) }
            }
        }
        try process.run()
    }

    private func consume(_ d: Data) {
        lock.lock()
        buffer.append(d)
        let (lines, rest) = Self.lines(in: buffer, from: searched)
        if !lines.isEmpty { buffer = rest }
        searched = buffer.count
        lock.unlock()
        guard !lines.isEmpty else { return }
        if onJSON != nil {
            nonisolated(unsafe) let read = lines.compactMap { l -> JSON? in
                autoreleasepool {
                    guard !l.isEmpty, let m = JSONText.decode(l) else { return nil }
                    // Pictures become files here, so megabytes of them never reach the window (ToolImages).
                    return l.count > 200 && l.range(of: Self.picture) != nil ? ToolImages.lift(m) : m
                }
            }
            guard !read.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated { for m in read { self.onJSON?(m) } }
            }
            return
        }
        let texts = lines.map { String(decoding: $0, as: UTF8.self) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { for l in texts where !l.isEmpty { self.onLine?(l) } }
        }
    }

    private static let picture = Data("\"image".utf8)

    /// The whole lines in `d` and what is left after the last one; `from` bytes at its start are known to hold no line end.
    static func lines(in d: Data, from: Int) -> (lines: [Data], rest: Data) {
        var out: [Data] = [], start = 0
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var at = min(from, raw.count)
            while at < raw.count, let p = memchr(base + at, 0x0A, raw.count - at) {
                let end = base.distance(to: UnsafeRawPointer(p))
                out.append(Data(bytes: base + start, count: end - start))
                start = end + 1
                at = start
            }
        }
        return (out, start == 0 ? d : Data(d.dropFirst(start)))
    }

    private func flushRemainder() {
        lock.lock()
        let left = buffer
        buffer.removeAll()
        searched = 0
        lock.unlock()
        let rest = String(decoding: left, as: UTF8.self)
        guard !rest.trimmed.isEmpty else { return }
        MainActor.assumeIsolated {
            if let onJSON { if let m = JSONText.decode(left) { onJSON(m) } } else { onLine?(rest) }
        }
    }

    /// Written on a queue of its own, in order: a CLI that is still starting, or paused, doesn't read, and a message
    /// with a picture is far larger than the pipe holds, so the window froze until it did (2 seconds for a CLI that
    /// takes 2 seconds to start).
    private let writing = DispatchQueue(label: "co.humanlike.coworker-code.stdin", qos: .userInitiated)
    /// Reads what would be sent, instead of a running process (the engines' checks).
    var tap: ((String) -> Void)?

    func send(_ line: String) {
        if let tap { tap(line); return }
        guard process.isRunning else { return }
        writing.async { [inPipe] in try? inPipe.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
    }

    func closeInput() { writing.async { [inPipe] in try? inPipe.fileHandleForWriting.close() } }

    func terminate() {
        if process.isRunning { process.terminate() }
    }
}

extension Date {
    /// To the nearest whole minute.
    var nearestMinute: Date { Date(timeIntervalSinceReferenceDate: (timeIntervalSinceReferenceDate / 60).rounded() * 60) }
}
