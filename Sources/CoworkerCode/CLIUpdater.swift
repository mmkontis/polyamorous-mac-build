import SwiftUI

/// Keeps the Claude Code CLI up to date, quietly, on this Mac. Anthropic's own installer does the work
/// (`claude install <version>`); the app only decides when, checks the result, and puts the old version back if
/// the new one does not pass. Nothing is bundled in the app.
///
/// It looks at every app start, every hour and after the Mac wakes, with one tiny request: the channel's version
/// number from the same place the native installer reads it (downloads.claude.ai/claude-code-releases/latest or
/// /stable). No user, project or account data goes with it.
///
/// It installs only a version that is strictly newer than the one in use, and only for the native install
/// (~/.local/bin/claude pointing into ~/.local/share/claude/versions). A Homebrew or npm copy is left alone and the
/// line names the command. Running agents are never touched: they keep their version until they start again.
/// Agents themselves run with DISABLE_AUTOUPDATER=1 (Shell.baseEnv), so they never race each other and a "stable"
/// channel can never move the CLI down behind our back.
@MainActor
final class CLIUpdater: ObservableObject {
    static let shared = CLIUpdater()

    enum Status: Equatable {
        case off(String)               // not started, and why
        case checking
        case upToDate                  // `lastChecked` says when
        case installing(String)        // the version coming in
        case updated(String)           // put in place and checked
        case manual(String, String)    // a newer version, and the command that gets it (Homebrew, npm)
        case lowDisk(String, Int)      // a newer version, and the free MB
        case blocked(String)           // the user said no (DISABLE_UPDATES, or the picker is Off)
        case failed(String)
    }

    @Published private(set) var status: Status = .off("Claude Code updates start with the app")
    /// The version the CLI is at right now ("2.1.358"), when known.
    @Published private(set) var installed: String?
    @Published private(set) var lastChecked: Date?

    static let prefKey = "cliUpdateChannel"   // "" follows Claude's settings, else "latest", "stable" or "off"

    private var started = false
    private var busy = false
    private var timer: Timer?
    /// Versions that failed their checks: not tried again until the app restarts.
    private var skipped: Set<String> = []
    /// How often a version's installer stopped (no network, a full disk). It may go through an hour later, but not
    /// for ever: each try can be a download of 340 MB.
    private var stops: [String: Int] = [:]

    /// Starts the looks (the primary app only, like AppUpdater). Safe to call twice.
    func start() {
        guard !started else { return }
        guard Lifecycle.isPrimary else { status = .off("Off in developer runs"); return }
        started = true
        status = .checking
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { CLIUpdater.shared.checkNow() } }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { CLIUpdater.shared.checkNow() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { MainActor.assumeIsolated { CLIUpdater.shared.checkNow() } }
        }
    }

    /// Looks now. One look or install at a time.
    func checkNow() {
        guard started, !busy else { return }
        busy = true
        let was = status
        status = .checking
        let pref = UserDefaults.standard.string(forKey: Self.prefKey) ?? ""
        let skip = skipped
        Task {
            let out = await Task.detached(priority: .utility) {
                CLIUpdate.work(pref: pref, skip: skip, progress: { v in
                    Task { @MainActor in CLIUpdater.shared.status = .installing(v) }
                })
            }.value
            busy = false
            if let v = out.installed { installed = v }
            if let bad = out.skip { skipped.insert(bad) }
            if let v = out.stopped {
                stops[v, default: 0] += 1
                if CLIUpdate.givesUp(after: stops[v] ?? 0) { skipped.insert(v) }
            }
            if out.looked { lastChecked = Date() }
            status = out.status ?? was
            if case .failed(let m) = status { Diagnostics.write("Claude Code update: \(m)") }
            if case .updated(let v) = status { Diagnostics.write("Claude Code updated to \(v)") }
        }
    }

    var working: Bool {
        if case .installing = status { return true }
        return status == .checking
    }

    /// The Settings line: "Claude Code 2.1.358, up to date, checked 5 min ago".
    var line: String {
        CLIUpdate.line(installed: installed, status: status, checked: lastChecked.map { AppUpdater.ago($0) })
    }
}

/// What one look found.
struct CLIOutcome: Sendable {
    var status: CLIUpdater.Status?
    var installed: String?
    var skip: String?       // a version that failed its checks
    var looked: Bool
    var stopped: String?    // a version whose installer stopped: worth another try
}

/// The logic, with no state and nothing from the app, so the checks can feed it made-up files.
enum CLIUpdate {
    enum Kind: Equatable { case native, brew, npm, other }

    static let teamID = "Q6L2SF6YDW"
    static let signingID = "com.anthropic.claude-code"
    static let base = "https://downloads.claude.ai/claude-code-releases"
    static let minFreeBytes: Int64 = 1_000_000_000

    // MARK: versions

    /// "2.1.358" as numbers, or nil for anything else (a prerelease, an error page, a flag).
    static func parse(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 6, p.allSatisfy({ $0 >= "0" && $0 <= "9" }), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    /// `a` is strictly newer than `b`, by number ("2.1.10" is newer than "2.1.9"). False when either is not a version.
    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = parse(a), let y = parse(b) else { return false }
        return y.lexicographicallyPrecedes(x)
    }

    /// The first word of `claude --version` ("2.1.358 (Claude Code)"), when it is a version.
    static func versionFrom(output: String) -> String? {
        guard let w = output.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init), parse(w) != nil else { return nil }
        return w
    }

    // MARK: channel and switches

    /// The channel to follow: the app's picker when it was set, else autoUpdatesChannel in the CLI's settings, else
    /// latest. nil means off.
    static func channel(pref: String, settings: [String: Any]?) -> String? {
        switch pref {
        case "off": return nil
        case "latest", "stable": return pref
        default: return (settings?["autoUpdatesChannel"] as? String) == "stable" ? "stable" : "latest"
        }
    }

    /// DISABLE_UPDATES set in the settings' env block (the CLI's own switch for "never update").
    static func updatesDisabled(settings: [String: Any]?) -> Bool {
        guard let env = settings?["env"] as? [String: Any], let v = env["DISABLE_UPDATES"] else { return false }
        if let s = v as? String { return !["", "0", "false", "no"].contains(s.lowercased()) }
        if let n = v as? NSNumber { return n.intValue != 0 }   // true and 1 both come as NSNumber from JSON
        return false
    }

    static func lowDisk(freeBytes: Int64) -> Bool { freeBytes < minFreeBytes }

    /// Three stopped installs of one version are enough until the app starts again.
    static func givesUp(after stops: Int) -> Bool { stops >= 3 }

    // MARK: which install

    /// Native (the installer's own folder), Homebrew, npm or something else, from where `claude` really is.
    static func kind(resolved path: String) -> Kind {
        if path.contains("/.local/share/claude/versions/") { return .native }
        if path.contains("/node_modules/") { return .npm }
        if path.contains("/Cellar/") || path.contains("/Caskroom/") || path.hasPrefix("/opt/homebrew/") { return .brew }
        return .other
    }

    static func command(for kind: Kind, path: String) -> String? {
        switch kind {
        case .brew: return path.contains("/Caskroom/") ? "brew upgrade --cask claude-code" : "brew upgrade claude-code"
        case .npm: return "npm install -g @anthropic-ai/claude-code@latest"
        default: return nil
        }
    }

    // MARK: files

    /// Where a symlink points, as an absolute path (the installer writes absolute ones).
    static func target(of link: String) -> String? {
        guard let d = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return nil }
        return d.hasPrefix("/") ? d : (link as NSString).deletingLastPathComponent + "/" + d
    }

    /// The file `link` points at, only when that is the CLI itself. A link to another link is nil: the installer moves
    /// the last one, so putting back the first would change nothing and say it did.
    static func direct(_ link: String, resolved: String) -> String? {
        guard let t = target(of: link),
              URL(fileURLWithPath: t).resolvingSymlinksInPath().path == resolved,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: t)) == nil else { return nil }
        return t
    }

    /// Points `link` at `dest` in one step (a new link beside it, then a rename over the old one).
    static func repoint(_ link: String, to dest: String) -> Bool {
        let tmp = link + ".cc-\(UUID().uuidString.prefix(6))"
        do { try FileManager.default.createSymbolicLink(atPath: tmp, withDestinationPath: dest) } catch { return false }
        if rename(tmp, link) == 0 { return true }
        try? FileManager.default.removeItem(atPath: tmp)
        return false
    }

    /// Why the new version is not good, or nil when it passes: the link points at it, it answers --version with its
    /// own number, and its signature is Anthropic's.
    static func verify(link: String, versionFile: String, expected: String,
                       versionOutput: (String) -> String?, signature: (String) -> (valid: Bool, id: String?, team: String?)) -> String? {
        let linked = target(of: link).map { ($0 as NSString).standardizingPath }
        if linked != (versionFile as NSString).standardizingPath { return "the link does not point at \(expected)" }
        guard let said = versionOutput(link).flatMap({ versionFrom(output: $0) }) else { return "\(expected) did not answer --version" }
        if said != expected { return "--version said \(said), not \(expected)" }
        let sig = signature(versionFile)
        if !sig.valid { return "the signature of \(expected) is not valid" }
        if sig.team != teamID || sig.id != signingID { return "\(expected) is not signed by Anthropic" }
        return nil
    }

    /// Puts the link back on `previous`, only when that file still exists, can be run and answers.
    static func rollback(link: String, to previous: String, answers: (String) -> Bool) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: previous), answers(previous) else { return false }
        return repoint(link, to: previous)
    }

    /// An empty file the installer left in the versions folder after a failed try (it left a 0-byte one when the
    /// disk was full). Only that: a file with content, or the one in use, stays.
    static func removeEmptyLeftover(_ file: String, inUse: String?) {
        let fm = FileManager.default
        guard file != inUse, let a = try? fm.attributesOfItem(atPath: file),
              (a[.type] as? FileAttributeType) == .typeRegular, (a[.size] as? NSNumber)?.intValue == 0 else { return }
        try? fm.removeItem(atPath: file)
    }

    // MARK: the line

    static func line(installed: String?, status: CLIUpdater.Status, checked: String?) -> String {
        let name = "Claude Code" + (installed.map { " " + $0 } ?? "")
        switch status {
        case .off(let why): return why
        case .checking: return name + ", checking…"
        case .upToDate: return name + ", up to date" + (checked.map { ", checked " + $0 } ?? "")
        case .installing(let v): return name + ", installing \(v)…"
        case .updated(let v): return "Claude Code \(v), updated. Chats take it when they next start"
        case .manual(let v, let cmd): return name + ", \(v) is out. Run: \(cmd)"
        case .lowDisk(let v, let mb): return name + ", \(v) needs 1 GB free and there is \(mb) MB. Will try again later"
        case .blocked(let why): return name + ", " + why
        case .failed(let m): return name + ", update failed: " + m
        }
    }

    // MARK: one look (runs off the main thread)

    static func readSettings() -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: Paths.home + "/.claude/settings.json") else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    static func freeBytes(at path: String) -> Int64? {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return v?.volumeAvailableCapacity.map { Int64($0) }
    }

    /// The channel's version: one GET with a generic User-Agent and no cookies, nothing about the user.
    static func fetchVersion(channel: String, timeout: TimeInterval = 8) -> String? {
        guard let url = URL(string: base + "/" + channel) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("cli-version-check", forHTTPHeaderField: "User-Agent")
        req.httpShouldHandleCookies = false
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        let body = DataBox(), code = DataBox()
        let sem = DispatchSemaphore(value: 0)
        URLSession(configuration: cfg).dataTask(with: req) { d, r, _ in
            if let d { body.set(d) }
            code.set(Data(String((r as? HTTPURLResponse)?.statusCode ?? 0).utf8))
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 2)
        guard String(decoding: code.get(), as: UTF8.self) == "200" else { return nil }
        let text = String(decoding: body.get(), as: UTF8.self).trimmed
        return parse(text) != nil ? text : nil   // an HTML error page is not a version
    }

    static func signature(of file: String) -> (valid: Bool, id: String?, team: String?) {
        let ok = Shell.runSync("/usr/bin/codesign", ["--verify", "--strict", file], env: [:], cwd: nil, timeout: 40).ok
        let r = Shell.runSync("/usr/bin/codesign", ["-dv", "--verbose=2", file], env: [:], cwd: nil, timeout: 40)
        func field(_ k: String) -> String? {
            (r.err + "\n" + r.out).split(separator: "\n").first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) }
        }
        return (ok, field("Identifier"), field("TeamIdentifier"))
    }

    static func versionOutput(of exe: String) -> String? {
        let r = Shell.runSync(exe, ["--version"], env: Shell.baseEnv(), cwd: nil, timeout: 20)
        return r.ok ? r.out : nil
    }

    static func work(pref: String, skip: Set<String>, progress: @escaping @Sendable (String) -> Void) -> CLIOutcome {
        let settings = readSettings()
        guard let exe = Shell.which("claude") else {
            return CLIOutcome(status: .failed("Claude Code was not found"), installed: nil, skip: nil, looked: true)
        }
        let resolved = URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
        let kind = kind(resolved: resolved)
        let nameInPath = (resolved as NSString).lastPathComponent
        let have: String? = (kind == .native && parse(nameInPath) != nil) ? nameInPath : versionOutput(of: exe).flatMap { versionFrom(output: $0) }
        func done(_ s: CLIUpdater.Status, skip bad: String? = nil, installed v: String? = nil) -> CLIOutcome {
            CLIOutcome(status: s, installed: v ?? have, skip: bad, looked: true)
        }
        if updatesDisabled(settings: settings) { return done(.blocked("updates are off in your Claude settings")) }
        guard let ch = channel(pref: pref, settings: settings) else { return done(.blocked("updates are off here")) }
        guard let latest = fetchVersion(channel: ch) else { return done(.failed("could not reach the update server")) }
        guard let cur = have, isNewer(latest, than: cur) else { return done(.upToDate) }   // never installs an older one
        if skip.contains(latest) { return done(.failed("\(latest) did not go in, trying again after a restart")) }
        guard kind == .native else {
            if let cmd = command(for: kind, path: resolved) { return done(.manual(latest, cmd)) }
            return done(.blocked("this copy is not managed here, \(latest) is out"))
        }
        let versions = (resolved as NSString).deletingLastPathComponent
        let free = freeBytes(at: versions) ?? Int64.max
        if lowDisk(freeBytes: free) { return done(.lowDisk(latest, Int(free / 1_000_000))) }

        // Install. The old target is kept so it can be put back.
        guard let previous = direct(exe, resolved: resolved) else { return done(.blocked("\(latest) is out. Run: claude install \(latest)")) }
        progress(latest)
        let file = versions + "/" + latest
        var env = Shell.baseEnv()
        env.removeValue(forKey: "DISABLE_AUTOUPDATER")   // the only call that may update
        let r = Shell.runSync(exe, ["install", latest], env: env, cwd: nil, timeout: 900)
        func back(_ why: String, stopped: Bool = false) -> CLIOutcome {
            var kept = true
            if target(of: exe) != previous {
                kept = rollback(link: exe, to: previous, answers: { versionOutput(of: $0) != nil })
            }
            removeEmptyLeftover(file, inUse: target(of: exe))
            var out = done(.failed(kept ? "\(latest) failed (\(why)), kept \(cur)" : "\(latest) failed (\(why)) and \(cur) could not be put back"),
                           skip: stopped && kept ? nil : latest)
            if stopped { out.stopped = latest }
            return out
        }
        if !r.ok {
            let tail = (r.err.isEmpty ? r.out : r.err).split(separator: "\n").last.map { String($0).trimmed.prefix(80) } ?? ""
            return back("the installer stopped" + (tail.isEmpty ? "" : ": " + tail), stopped: true)
        }
        if let bad = verify(link: exe, versionFile: file, expected: latest,
                            versionOutput: { versionOutput(of: $0) }, signature: { signature(of: $0) }) { return back(bad) }
        return done(.updated(latest), installed: latest)
    }
}

/// Settings › Coworker Code: the Claude Code line with Check Now, and the channel picker under it.
struct CLIUpdateRow: View {
    @ObservedObject var updater = CLIUpdater.shared
    @AppStorage(CLIUpdater.prefKey) private var channel = ""

    var body: some View {
        HStack(spacing: 6) {
            Text(updater.line).font(.callout).foregroundStyle(.secondary)
            Spacer()
            if case .off = updater.status {} else {
                Button("Check Now") { updater.checkNow() }
                    .controlSize(.small)
                    .disabled(updater.working)
            }
        }
        Picker("Claude Code updates", selection: $channel) {
            Text("Like Claude settings").tag("")
            Text("Latest").tag("latest")
            Text("Stable").tag("stable")
            Text("Off").tag("off")
        }
        .onChange(of: channel) { _, _ in updater.checkNow() }
    }
}

@MainActor
enum CLIUpdaterTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        typealias C = CLIUpdate
        check("cli: 2.1.9 is older than 2.1.10, by number", C.isNewer("2.1.10", than: "2.1.9") && !C.isNewer("2.1.9", than: "2.1.10"))
        check("cli: the same version is not newer", !C.isNewer("2.1.358", than: "2.1.358"))
        check("cli: never goes down (stable behind latest)", !C.isNewer("2.1.352", than: "2.1.358") && C.isNewer("3.0.0", than: "2.9.99"))
        check("cli: not a version, no install", !C.isNewer("<html>", than: "2.1.1") && !C.isNewer("2.1.2-beta", than: "2.1.1")
              && !C.isNewer("2.1.2", than: "x") && C.parse("2.1") == nil && C.parse("2.1.3.4") == nil && C.parse("2..3") == nil)
        check("cli: --version output gives the number", C.versionFrom(output: "2.1.358 (Claude Code)\n") == "2.1.358" && C.versionFrom(output: "error") == nil)

        check("cli: with nothing set, the channel is latest", C.channel(pref: "", settings: nil) == "latest")
        check("cli: Claude's settings choose the channel", C.channel(pref: "", settings: ["autoUpdatesChannel": "stable"]) == "stable"
              && C.channel(pref: "", settings: ["autoUpdatesChannel": "latest"]) == "latest" && C.channel(pref: "", settings: ["autoUpdatesChannel": "odd"]) == "latest")
        check("cli: the picker beats Claude's settings", C.channel(pref: "latest", settings: ["autoUpdatesChannel": "stable"]) == "latest"
              && C.channel(pref: "stable", settings: nil) == "stable" && C.channel(pref: "off", settings: nil) == nil)

        let home = "/Users/x"
        check("cli: native by path", C.kind(resolved: home + "/.local/share/claude/versions/2.1.358") == .native)
        check("cli: brew by path", C.kind(resolved: "/opt/homebrew/Caskroom/claude-code/2.1.358/claude") == .brew
              && C.kind(resolved: "/usr/local/Cellar/claude-code/2.1.358/bin/claude") == .brew)
        check("cli: npm by path", C.kind(resolved: "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js") == .npm
              && C.kind(resolved: home + "/.nvm/versions/node/v22/lib/node_modules/@anthropic-ai/claude-code/cli.js") == .npm)
        check("cli: anything else is left alone", C.kind(resolved: "/usr/local/bin/claude") == .other && C.command(for: .other, path: "/x") == nil
              && C.command(for: .native, path: "/x") == nil)
        check("cli: brew and npm lines name their command", C.command(for: .brew, path: "/opt/homebrew/Caskroom/claude-code/1/claude") == "brew upgrade --cask claude-code"
              && C.command(for: .npm, path: "/x/node_modules/y") == "npm install -g @anthropic-ai/claude-code@latest")

        check("cli: under 1 GB free waits, 1 GB and over goes", C.lowDisk(freeBytes: 673_000_000) && !C.lowDisk(freeBytes: 1_000_000_000)
              && C.lowDisk(freeBytes: 999_999_999) && !C.lowDisk(freeBytes: 5_000_000_000))
        check("cli: DISABLE_UPDATES in the settings' env stops it", C.updatesDisabled(settings: ["env": ["DISABLE_UPDATES": "1"]])
              && C.updatesDisabled(settings: ["env": ["DISABLE_UPDATES": true]]) && C.updatesDisabled(settings: ["env": ["DISABLE_UPDATES": 1]]))
        check("cli: other env or a zero does not", !C.updatesDisabled(settings: ["env": ["DISABLE_UPDATES": "0"]]) && !C.updatesDisabled(settings: ["env": ["DISABLE_AUTOUPDATER": "1"]])
              && !C.updatesDisabled(settings: nil) && !C.updatesDisabled(settings: ["env": ["DISABLE_UPDATES": false]]))

        // Rollback and checks, with fake files in a temp folder. Nothing here is the real CLI.
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "cc-cli-\(UUID().uuidString.prefix(6))"
        let vers = dir + "/share/claude/versions", bin = dir + "/bin", link = bin + "/claude"
        try? fm.createDirectory(atPath: vers, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        func fake(_ v: String, runs: Bool = true, size: Int = 8) {
            fm.createFile(atPath: vers + "/" + v, contents: Data(repeating: 0x23, count: size), attributes: [.posixPermissions: runs ? 0o755 : 0o644])
        }
        fake("2.1.357"); fake("2.1.358")
        try? fm.createSymbolicLink(atPath: link, withDestinationPath: vers + "/2.1.358")
        let prev = C.target(of: link) ?? ""
        check("cli: the old target is read from the link", prev == vers + "/2.1.358")
        check("cli: a link is repointed", C.repoint(link, to: vers + "/2.1.357") && C.target(of: link) == vers + "/2.1.357"
              && ((try? fm.contentsOfDirectory(atPath: bin)) ?? []) == ["claude"])
        _ = C.repoint(link, to: prev)

        fake("2.1.359")
        _ = C.repoint(link, to: vers + "/2.1.359")
        let good: (String) -> (valid: Bool, id: String?, team: String?) = { _ in (true, C.signingID, C.teamID) }
        func v(out: String?, sig: (String) -> (valid: Bool, id: String?, team: String?)) -> String? {
            C.verify(link: link, versionFile: vers + "/2.1.359", expected: "2.1.359", versionOutput: { _ in out }, signature: sig)
        }
        check("cli: a good install passes", v(out: "2.1.359 (Claude Code)", sig: good) == nil)
        check("cli: a wrong --version fails", v(out: "2.1.357 (Claude Code)", sig: good) != nil && v(out: nil, sig: good) != nil)
        check("cli: a wrong team or id fails", v(out: "2.1.359", sig: { _ in (true, C.signingID, "AAAAAAAAAA") }) != nil
              && v(out: "2.1.359", sig: { _ in (true, "other", C.teamID) }) != nil && v(out: "2.1.359", sig: { _ in (false, C.signingID, C.teamID) }) != nil)
        check("cli: a link that did not move fails", C.verify(link: link, versionFile: vers + "/2.1.360", expected: "2.1.360",
              versionOutput: { _ in "2.1.360" }, signature: good) != nil)

        let real = URL(fileURLWithPath: vers + "/2.1.359").resolvingSymlinksInPath().path, second = dir + "/second"
        try? fm.createSymbolicLink(atPath: second, withDestinationPath: link)
        check("cli: the link to the CLI itself can be put back", C.direct(link, resolved: real) == vers + "/2.1.359")
        check("cli: a link to that link is left alone", C.direct(second, resolved: real) == nil && C.direct(vers + "/2.1.359", resolved: real) == nil)
        check("cli: a stopped installer gets three tries", !C.givesUp(after: 1) && !C.givesUp(after: 2) && C.givesUp(after: 3))

        // Failed checks: the link goes back to the old version, but only when that file is there and runs.
        check("cli: rollback puts the old version back", C.rollback(link: link, to: prev, answers: { _ in true }) && C.target(of: link) == prev)
        _ = C.repoint(link, to: vers + "/2.1.359")
        check("cli: rollback does nothing when the old file is gone", !C.rollback(link: link, to: vers + "/2.1.300", answers: { _ in true })
              && C.target(of: link) == vers + "/2.1.359")
        fake("2.1.356", runs: false)
        check("cli: rollback does nothing when the old file cannot run", !C.rollback(link: link, to: vers + "/2.1.356", answers: { _ in true })
              && !C.rollback(link: link, to: prev, answers: { _ in false }) && C.target(of: link) == vers + "/2.1.359")

        // The 0-byte file a full disk left behind goes; a real one and the one in use stay.
        fake("2.1.360", size: 0)
        C.removeEmptyLeftover(vers + "/2.1.360", inUse: prev)
        C.removeEmptyLeftover(vers + "/2.1.359", inUse: prev)
        C.removeEmptyLeftover(prev, inUse: prev)
        check("cli: only an empty leftover is removed", !fm.fileExists(atPath: vers + "/2.1.360") && fm.fileExists(atPath: vers + "/2.1.359")
              && fm.fileExists(atPath: prev))
        try? fm.removeItem(atPath: dir)

        let l = C.line(installed: "2.1.358", status: .upToDate, checked: "5 min ago")
        check("cli: the line reads plainly", l == "Claude Code 2.1.358, up to date, checked 5 min ago", l)
        let all: [CLIUpdater.Status] = [.off("x"), .checking, .upToDate, .installing("2.1.359"), .updated("2.1.359"), .manual("2.1.359", "brew upgrade claude-code"),
                                        .lowDisk("2.1.359", 500), .blocked("updates are off here"), .failed("no")]
        check("cli: no line has a long dash", all.allSatisfy { let s = C.line(installed: "2.1.358", status: $0, checked: "just now"); return !s.contains("\u{2014}") && !s.contains("\u{2013}") })
        check("cli: low disk says so", C.line(installed: "2.1.358", status: .lowDisk("2.1.359", 500), checked: nil).contains("500 MB"))
    }
}
