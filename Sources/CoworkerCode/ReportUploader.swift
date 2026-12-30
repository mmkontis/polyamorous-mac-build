import SwiftUI
import AppKit
import CryptoKit

// Reports to the developer: every copy of the app sends the bug reports its user files (on by default) and, once the
// user has agreed (the onboarding's Open, or the one Agree window an existing install shows; Onboarding.swift), its
// crash, freeze and kill records from exits.log, to the coworker-code-reports Worker
// (tools/coworker-code/server/reports). Minas reads them in the admin inbox (AdminInbox.swift).
//
// What leaves the Mac: the report's own words (scrubbed), the page, the session's provider, model and effort (never its
// title), the app and macOS versions, a window picture only with Settings › "Include a picture of the window" on, and
// for crashes and freezes the app's own function names from the sample or crash report. Never chat text, the clicked
// words, the folder, the account, the repo, file paths under the home folder, emails or keys: `Scrub` takes those out
// and the server scrubs again. Each install has a random id and nothing else that names the person.

enum ReportPrefs {
    static let bugs = "reports.sendBugs"            // Bool, on unless turned off
    static let shots = "reports.sendShots"          // Bool, off unless turned on
    static let crashes = "reports.sendCrashes"      // "on" or "off"; missing means not agreed yet
    static let agreedAt = "reports.agreedAt"        // when the user agreed (seconds since 1970)
    static let install = "reports.installId"
    static let cursor = "reports.exitsCursor"       // the time of the newest exits.log line handled
    static let sent = "reports.sentIds"             // the last ids sent, so a line is not sent twice
    static let outbox = "reports.outbox"            // bug report ids that failed to send, retried later

    static var sendBugs: Bool { UserDefaults.standard.object(forKey: bugs) as? Bool ?? true }
    static var sendShots: Bool { UserDefaults.standard.bool(forKey: shots) }
    static var crashChoice: Bool? {
        switch UserDefaults.standard.string(forKey: crashes) { case "on": return true; case "off": return false; default: return nil }
    }

    /// Agreeing is the only way in: the onboarding's Open says so under it, an existing install's window has "Agree". A
    /// "Send Reports" answer to build 12's question counts; once agreed, Settings can still turn crash reports off.
    static func needsAgreement(crashes: String?, agreedAt: Double?) -> Bool { agreedAt == nil && crashes != "on" }
    static var agreed: Bool {
        let d = UserDefaults.standard
        return !needsAgreement(crashes: d.string(forKey: crashes), agreedAt: d.object(forKey: agreedAt) as? Double)
    }
    static func agree() {
        let d = UserDefaults.standard
        d.set("on", forKey: crashes)
        if d.object(forKey: agreedAt) == nil { d.set(Date().timeIntervalSince1970, forKey: agreedAt) }
    }
    /// A yes from before agreeing was a step: kept as the agreement, so turning reports off later doesn't ask again.
    static func keepEarlierYes() {
        let d = UserDefaults.standard
        if d.string(forKey: crashes) == "on", d.object(forKey: agreedAt) == nil { d.set(Date().timeIntervalSince1970, forKey: agreedAt) }
    }
}

// MARK: - Scrubbing

/// Takes out what must never leave the Mac. The same rules as `scrub` in the Worker (server/reports/src/index.js).
enum Scrub {
    private static func rx(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: o)
    }
    private static let pathTail = #"(?:/[^\s"'`),\]]*)?"#
    private static let homes = rx(#"(?:/Users/[^/\s"'`]+|/home/[^/\s"'`]+|~(?=/))"# + pathTail)
    private static let email = rx(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
    private static let known = rx(#"\b(?:sk-(?:ant-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abprs]-[A-Za-z0-9-]{10,}|lin_(?:api|oauth)_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,}|eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*)"#)
    private static let bearer = rx(#"\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}"#, .caseInsensitive)
    private static let keyValue = rx(#"\b([A-Za-z_]*(?:token|secret|password|passwd|api[_-]?key|auth)[A-Za-z_]*)(\s*[=:]\s*)("?)(?!Bearer\b|Basic\b|<token>)[^\s"',;]{4,}\3"#, .caseInsensitive)
    private static let longRandom = rx(#"\b(?=[A-Za-z0-9_\-]{32,}\b)(?=[A-Za-z0-9_\-]*[0-9])(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{32,}\b"#)
    private static let uuid = rx(#"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#)

    /// `generic` also replaces long random-looking strings (keys with no known prefix); off for function names.
    static func text(_ s: String, home: String = Paths.home, user: String = NSUserName(), fullName: String = NSFullUserName(),
                     data: String = Paths.support.path, generic: Bool = true) -> String {
        var out = s
        // The data folder first: its path has spaces ("Application Support/Coworker Code") the path rule stops at.
        if data.count > 1 { out = out.replacingOccurrences(of: data, with: "<data>") }
        out = out.replacingOccurrences(of: "/Library/Application Support/", with: "/Library/Application_Support/")
        if home.count > 1 {
            let mine = rx(NSRegularExpression.escapedPattern(for: home) + pathTail)
            out = replace(mine, in: out, with: "~/…")
        }
        out = replace(homes, in: out, with: "~/…")
        out = replace(email, in: out, with: "<email>")
        out = replace(known, in: out, with: "<token>")
        out = replace(bearer, in: out, with: "$1 <token>")
        out = replace(keyValue, in: out, with: "$1$2<token>")
        if generic {
            let ns = out as NSString
            for m in longRandom.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
                let word = ns.substring(with: m.range)
                if uuid.firstMatch(in: word, range: NSRange(location: 0, length: (word as NSString).length)) == nil {
                    out = (out as NSString).replacingCharacters(in: m.range, with: "<token>")
                }
            }
        }
        // The person's own name and login, wherever they turn up (a Mac called "Minas's MacBook", a path piece).
        for name in [fullName, user] where name.count >= 4 {
            out = replace(rx(#"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\b"#, .caseInsensitive), in: out, with: "<user>")
        }
        return out
    }

    private static func replace(_ r: NSRegularExpression, in s: String, with t: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }
}

// MARK: - What is sent

struct OutgoingReport: Codable, Equatable {
    var id: String
    var kind: String            // bug | crash | freeze | kill
    var version: String
    var os: String
    var title: String
    var text: String
    var page: String
    var fields: [BugReport.Field]
    var frames: [String]
    var at: Double              // ms since 1970
    var shot: String?           // base64 PNG

    static var os: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }

    /// Context lines that may go: nothing that holds chat text, a path, an account or a repo name.
    static let allowedFields: Set<String> = ["Page", "Session", "State", "Session made on", "Last turn ran on", "App", "When"]

    /// A bug report as it leaves the Mac.
    static func bug(_ r: BugReport, withShot: Bool, version: String = AppInfo.label) -> OutgoingReport {
        var fields: [BugReport.Field] = []
        for f in r.context where allowedFields.contains(f.name) {
            let v = f.name == "Session" ? sessionWithoutTitle(f.value) : f.value
            fields.append(.init(name: f.name, value: Scrub.text(v).clipped(300)))
        }
        var shot: String?
        if withShot, let p = r.shot, let d = try? Data(contentsOf: URL(fileURLWithPath: p)), d.count < 1_900_000 { shot = d.base64EncodedString() }
        return OutgoingReport(id: r.id.uuidString.lowercased(), kind: "bug", version: version, os: os,
                              title: Scrub.text(r.title), text: Scrub.text(r.text).clipped(6000),
                              page: r.context.first { $0.name == "Page" }?.value ?? "", fields: fields, frames: [],
                              at: r.created.timeIntervalSince1970 * 1000, shot: shot)
    }

    /// "Fix the parser (Claude Code, Opus 5.5, High) · Sub-session" → "Claude Code, Opus 5.5, High · Sub-session":
    /// the title is what the chat is about, so it stays here.
    static func sessionWithoutTitle(_ line: String) -> String {
        guard let r = line.range(of: #"\(([^()]*)\)(\s·\s.*)?$"#, options: .regularExpression) else { return "" }
        var s = String(line[r])
        s.removeFirst()
        if let close = s.firstIndex(of: ")") { s.remove(at: close) }
        return s
    }
}

// MARK: - exits.log records

enum ExitRecords {
    struct Line: Equatable { var at: Date; var version: String; var text: String; var raw: String }

    private static let stampFormat: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

    /// "2026-12-06T21:14:02+02:00  [0.1.0 (8)]  The main thread ..." → its parts.
    static func parse(_ raw: String) -> Line? {
        let parts = raw.components(separatedBy: "  ")
        guard parts.count >= 3, let at = stampFormat.date(from: parts[0]),
              parts[1].hasPrefix("["), parts[1].hasSuffix("]") else { return nil }
        return Line(at: at, version: String(parts[1].dropFirst().dropLast()), text: parts.dropFirst(2).joined(separator: "  "), raw: raw)
    }

    static func id(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The record for one line, or nil when the line is not a crash, freeze or kill. `readFile` reads a sample or a
    /// crash report by path (nil when it is not there yet).
    static func record(_ l: Line, hangs: URL, readFile: (String) -> String?) -> OutgoingReport? {
        var kind = "", title = "", frames: [String] = [], version = l.version
        let t = l.text
        if t.contains("ended without quitting") {
            if let v = first(#"pid \d+, (.+?), started"#, in: t) { version = v }
            if let crash = first(#"Crash report: (\S+\.ips)"#, in: t) {
                kind = "crash"
                let parsed = readFile(crash).map { crashSummary($0) } ?? (nil, [])
                title = parsed.0.map { "Crashed: \($0)" } ?? "Crashed"
                frames = parsed.1
            } else {
                kind = "kill"
                title = t.contains("It froze before") ? "Froze, then was killed or force quit" : "Ended without quitting (killed or force quit)"
            }
            if frames.isEmpty, let hang = first(#"It froze before: (.+\.txt)"#, in: t), let s = readFile(hang) { frames = topFrames(sample: s) }
        } else if t.contains("main thread has been blocked") {
            kind = "freeze"
            title = "Main thread blocked " + (first(#"blocked for (\d+) s"#, in: t).map { "\($0) s" } ?? "")
            if let f = first(#"sampling it to (\S+\.txt)"#, in: t), let s = readFile(hangs.appendingPathComponent(f).path) { frames = topFrames(sample: s) }
        } else if t.hasPrefix("Layout stalled") {
            // The safety valve (LoopBreaker) caught a layout that never settled and showed the chat's simple view.
            // These never reached the inbox (9 Dec 2026), though they are the freezes people hit most.
            kind = "freeze"
            title = "Layout stuck " + (first(#"stalled for (\d+) s"#, in: t).map { "\($0) s" } ?? "") + ", simple view shown"
        } else if t.hasPrefix("Quit: SIGTERM") {
            kind = "kill"
            title = "Quit by a SIGTERM" + (first(#"\(([^)]+)\)\s*$"#, in: t).map { " from \($0)" } ?? "")
        } else {
            return nil
        }
        return OutgoingReport(id: id(l.raw), kind: kind, version: version, os: OutgoingReport.os, title: Scrub.text(title.trimmed),
                              text: Scrub.text(t).clipped(1000), page: "", fields: [], frames: frames.map { Scrub.text($0, generic: false) },
                              at: l.at.timeIntervalSince1970 * 1000, shot: nil)
    }

    /// A freeze's heaviest path on the main thread, the app's own frames only, deepest first.
    static func topFrames(sample: String, app: String = "CoworkerCode", max: Int = 12) -> [String] {
        let lines = sample.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.contains("com.apple.main-thread") }) else { return [] }
        var path: [String] = []
        var lastDepth = -1
        for line in lines[(start + 1)...] {
            guard let digit = line.firstIndex(where: \.isNumber) else { break }
            let prefix = line[..<digit]
            guard prefix.allSatisfy({ " +!:|".contains($0) }) else { break }
            let depth = line.distance(from: line.startIndex, to: digit)
            if depth <= lastDepth { break }           // the first leaf: the heaviest path is done
            lastDepth = depth
            path.append(String(line[digit...]))
        }
        let mine = path.compactMap { l -> String? in
            guard l.contains("(in \(app))") else { return nil }
            // "2510 AppModel.reload() (in CoworkerCode) + 120  [0x...]  File.swift:42" → "AppModel.reload()"
            var s = l.drop { $0.isNumber }.trimmingCharacters(in: .whitespaces)
            if let r = s.range(of: "  (in ") ?? s.range(of: " (in ") { s = String(s[..<r.lowerBound]) }
            return s.trimmed
        }
        var out: [String] = []
        for f in mine.reversed() where out.last != f { out.append(f) }
        return Array(out.prefix(max))
    }

    /// A .ips crash report: the exception, and the crashed thread's app frames.
    static func crashSummary(_ ips: String, app: String = "CoworkerCode") -> (String?, [String]) {
        guard let nl = ips.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(ips[ips.index(after: nl)...].utf8)) as? [String: Any] else { return (nil, []) }
        var exception: String?
        if let e = body["exception"] as? [String: Any] {
            exception = [e["type"] as? String, (e["signal"] as? String).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        }
        let images = (body["usedImages"] as? [[String: Any]]) ?? []
        let threads = (body["threads"] as? [[String: Any]]) ?? []
        let faulting = body["faultingThread"] as? Int ?? threads.firstIndex { ($0["triggered"] as? Bool) == true } ?? 0
        guard faulting < threads.count, let frames = threads[faulting]["frames"] as? [[String: Any]] else { return (exception, []) }
        let mine = frames.compactMap { f -> String? in
            guard let i = f["imageIndex"] as? Int, i < images.count, (images[i]["name"] as? String) == app else { return nil }
            return f["symbol"] as? String
        }
        return (exception, Array(mine.prefix(12)))
    }

    private static func first(_ pattern: String, in s: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)), m.numberOfRanges > 1,
              let g = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[g])
    }
}

// MARK: - Sending

@MainActor
final class ReportUploader {
    static let shared = ReportUploader()

    nonisolated static var base: URL {
        URL(string: ProcessInfo.processInfo.environment["COWORKER_CODE_REPORTS_URL"] ?? "https://coworker-code-reports.mmkontis.workers.dev")!
    }

    /// This install's random id (made the first time).
    static var installId: String {
        if let id = UserDefaults.standard.string(forKey: ReportPrefs.install) { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: ReportPrefs.install)
        return id
    }

    /// The installed app sends; developer runs and bare builds don't, unless a test points them at a server.
    static var sendsFromHere: Bool {
        if ProcessInfo.processInfo.environment["COWORKER_CODE_REPORTS_URL"] != nil { return true }
        return Bundle.main.bundlePath.hasSuffix(".app") && !Lifecycle.developerRun && Lifecycle.isPrimary
    }

    private var pending: DispatchWorkItem?
    private var flushing = false

    /// Diagnostics.write calls this for every exits.log line (from any thread). The send waits a little, so a freeze's
    /// sample (3 s) is written first and a burst of lines goes in one pass.
    nonisolated static func exitLogged(_ line: String) {
        DispatchQueue.main.async { MainActor.assumeIsolated { shared.scheduleFlush(after: 15) } }
    }

    func scheduleFlush(after seconds: Double) {
        guard Self.sendsFromHere else { return }
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in Task { @MainActor in await self?.flush() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// A bug report the user just filed (BugInbox.file calls this).
    func bugFiled(_ r: BugReport) {
        guard Self.sendsFromHere, ReportPrefs.sendBugs else { return }
        Task {
            let status = await send(.bug(r, withShot: ReportPrefs.sendShots))
            if !Self.done(status) { addToOutbox(r.id.uuidString) }
        }
    }

    /// Sends what exits.log has that wasn't sent (once the user has agreed), then bug reports that failed before.
    func flush() async {
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        await retryOutbox()
        let text = (try? String(contentsOf: Diagnostics.log, encoding: .utf8)) ?? ""
        let d = UserDefaults.standard
        let cursor = d.object(forKey: ReportPrefs.cursor) as? Double ?? Date().addingTimeInterval(-7 * 86400).timeIntervalSince1970
        var sent = d.stringArray(forKey: ReportPrefs.sent) ?? []
        let lines = text.split(separator: "\n").compactMap { ExitRecords.parse(String($0)) }
            .filter { $0.at.timeIntervalSince1970 >= cursor }
        var records: [(ExitRecords.Line, OutgoingReport?)] = []
        for l in lines {
            // A freeze whose sample isn't written yet: wait for it (for 2 minutes at most).
            if l.text.contains("main thread has been blocked"), Date().timeIntervalSince(l.at) < 120,
               let f = l.text.range(of: #"hang-[0-9-]+\.txt"#, options: .regularExpression),
               !FileManager.default.fileExists(atPath: Diagnostics.hangs.appendingPathComponent(String(l.text[f])).path) {
                scheduleFlush(after: 20)
                break
            }
            records.append((l, ExitRecords.record(l, hangs: Diagnostics.hangs) { try? String(contentsOfFile: $0, encoding: .utf8) }))
        }
        guard let newest = records.last?.0 else { return }
        let toSend = records.compactMap { $0.1 }.filter { !sent.contains($0.id) }
        if !toSend.isEmpty {
            // Not agreed yet: the records wait (the onboarding or the Agree card asks; nothing here does).
            guard let choice = ReportPrefs.crashChoice else { return }
            if choice {
                for r in toSend {
                    let status = await send(r)
                    guard Self.done(status) else { return }   // offline or limited: the rest waits for the next pass
                    sent.append(r.id)
                    d.set(Array(sent.suffix(60)), forKey: ReportPrefs.sent)
                }
            }
        }
        d.set(newest.at.timeIntervalSince1970, forKey: ReportPrefs.cursor)
    }

    /// Sent, or refused for good (a 4xx other than 429): either way it is not tried again.
    static func done(_ status: Int?) -> Bool {
        guard let s = status else { return false }
        return (200..<300).contains(s) || ((400..<500).contains(s) && s != 429)
    }

    func send(_ r: OutgoingReport) async -> Int? {
        var req = URLRequest(url: Self.base.appendingPathComponent("v1/reports"))
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.installId, forHTTPHeaderField: "X-Install")
        req.httpBody = try? JSONEncoder().encode(r)
        guard let (_, resp) = try? await URLSession.shared.data(for: req), let h = resp as? HTTPURLResponse else { return nil }
        return h.statusCode
    }

    private func addToOutbox(_ id: String) {
        var box = UserDefaults.standard.stringArray(forKey: ReportPrefs.outbox) ?? []
        if !box.contains(id) { box.append(id) }
        UserDefaults.standard.set(Array(box.suffix(30)), forKey: ReportPrefs.outbox)
    }

    private func retryOutbox() async {
        let box = UserDefaults.standard.stringArray(forKey: ReportPrefs.outbox) ?? []
        guard !box.isEmpty, ReportPrefs.sendBugs else { return }
        var left: [String] = []
        for id in box {
            guard let r = BugInbox.shared.reports.first(where: { $0.id.uuidString == id }) else { continue }
            if !Self.done(await send(.bug(r, withShot: ReportPrefs.sendShots))) { left.append(id) }
        }
        UserDefaults.standard.set(left, forKey: ReportPrefs.outbox)
    }
}

// MARK: - Settings row

struct ReportSettings: View {
    @AppStorage(ReportPrefs.bugs) private var bugs = true
    @AppStorage(ReportPrefs.shots) private var shots = false
    @AppStorage(ReportPrefs.crashes) private var crashes = ""

    var body: some View {
        Section("Reports to the developer") {
            Toggle("Send bug reports I file to the \(AppInfo.name) developer", isOn: $bugs)
            Toggle("Include a picture of the window with them", isOn: $shots).disabled(!bugs)
            Toggle("Send crash and freeze reports to improve \(AppInfo.name)", isOn: Binding(
                get: { crashes == "on" },
                set: { crashes = $0 ? "on" : "off"; if $0 { ReportUploader.shared.scheduleFlush(after: 1) } }))
            Text("Sent: what you type in a bug report, the page, the model, the app and macOS versions, and the app's own function names from a freeze. Never your chats, file paths in your home folder, emails or keys.")
                .font(.caption).foregroundStyle(.secondary)
            AdminKeyRow()
        }
    }
}

// MARK: - Checks (--units)

@MainActor
enum ReportUploaderTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        func ok(_ name: String, _ pass: Bool, _ detail: String = "") { check(name, pass, detail) }
        let home = "/Users/alex"
        func s(_ x: String) -> String { Scrub.text(x, home: home, user: "alex", fullName: "Alex Marlow") }
        var out = s("Crash at /Users/alex/Projects/acme-secret/Sources/a.swift:12 and ~/Desktop/notes.txt")
        ok("scrub: paths under the home folder go", out == "Crash at ~/… and ~/…", out)
        out = s("open /Users/someone/Library/x too")
        ok("scrub: other people's home paths go", out == "open ~/… too", out)
        out = s("mail me at alex.m+test@example.co.uk")
        ok("scrub: emails go", out == "mail me at <email>", out)
        out = s("sk-ant-api03-abcdefghijklmnopqrstuvwx ghp_abcdefghijklmnopqrstuvwxyz12 lin_api_abcdefghijklmnopqrstuvwxyz AKIAABCDEFGHIJKLMNOP")
        ok("scrub: known keys go", out == "<token> <token> <token> <token>", out)
        out = s("Authorization: Bearer abc.def.ghi12345")
        ok("scrub: bearer tokens go", out == "Authorization: Bearer <token>", out)
        out = s("api_key=hunter2hunter2 password: \"swordfish\"")
        ok("scrub: key=value secrets go", out == "api_key=<token> password: <token>", out)
        out = s("x 8f3k2j4h5g6f7d8s9a0q1w2e3r4t5y6u7i8o9p y")
        ok("scrub: long random strings go", out == "x <token> y", out)
        out = s("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.sig")
        ok("scrub: JWTs go", out == "<token>", out)
        out = s("Alex Marlow's MacBook, user alex")
        ok("scrub: the person's name and login go", out == "<user>'s MacBook, user <user>", out)
        out = s("The sidebar froze after I clicked Jobs (0.1.0 build 8), id 6F9619FF-8B86-D011-B42D-00C04FC964FF")
        ok("scrub: ordinary words and UUIDs stay", out == "The sidebar froze after I clicked Jobs (0.1.0 build 8), id 6F9619FF-8B86-D011-B42D-00C04FC964FF", out)
        out = Scrub.text("SessionStore.saveEverythingAfterTheSessionsChanged2(x:)", home: home, user: "alex", fullName: "", generic: false)
        ok("scrub: function names keep their long words", out == "SessionStore.saveEverythingAfterTheSessionsChanged2(x:)", out)

        // A bug report keeps its words (scrubbed) and drops the chat's title, the clicked words, folder, account, repo.
        let bug = BugReport(text: "Model chip wrong for alex@corp.com\nsee /Users/alex/x.png", context: [
            .init(name: "Page", value: "Session"),
            .init(name: "Session", value: "Plan the Acme (secret) merger (Claude Code, Opus 5.5, High) · Sub-session"),
            .init(name: "Account", value: "alex@corp.com"), .init(name: "Folder", value: "~/Projects/acme"),
            .init(name: "Repo", value: "acme/merger · main"), .init(name: "Clicked", value: "the merger price is 40M"),
            .init(name: "App", value: "Coworker Code 0.1.0 (8) · macOS 26.1"),
        ], cwd: "/Users/alex/Projects/acme", shot: nil)
        let o = OutgoingReport.bug(bug, withShot: true, version: "0.1.0 (8)")
        let all = ([o.title, o.text] + o.fields.map { $0.name + $0.value }).joined(separator: "\n")
        ok("upload: a bug's context keeps only safe lines", o.fields.map(\.name) == ["Page", "Session", "App"], o.fields.map(\.name).joined(separator: ","))
        ok("upload: the session's title stays here", o.fields.first { $0.name == "Session" }?.value == "Claude Code, Opus 5.5, High · Sub-session",
              o.fields.first { $0.name == "Session" }?.value ?? "")
        ok("upload: no chat words, emails or paths in a bug", !all.contains("merger") && !all.contains("corp.com") && !all.contains("/Users") && !all.contains("acme"), all)
        ok("upload: no picture without one", o.shot == nil && o.kind == "bug" && o.page == "Session")

        // exits.log lines become records.
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        let stamp = f.string(from: Date(timeIntervalSince1970: 1_796_000_000))
        let kill = ExitRecords.parse("\(stamp)  [0.1.0 (8)]  The last run (pid 4410, 0.1.0 (7), started 6 Dec 08:12) ended without quitting, last seen alive 6 Dec 08:59: killed (force quit or kill -9) or crashed. It froze before: /Users/alex/Library/Application Support/Coworker Code/hangs/hang-1.txt")
        ok("exits: a line is read", kill?.version == "0.1.0 (8)" && kill?.at == Date(timeIntervalSince1970: 1_796_000_000), String(describing: kill))
        let sample = """
        Call graph:
            2510 Thread_4417929   DispatchQueue_1: com.apple.main-thread  (serial)
            + 2510 start  (in dyld) + 6076  [0x18a2e2b98]
            +   2510 main  (in CoworkerCode) + 12  [0x1]
            +     2500 AppModel.reload()  (in CoworkerCode) + 120  [0x2]  Router.swift:42
            +     ! 2500 SessionStore.saveNow()  (in CoworkerCode) + 88  [0x3]
            +     ! : 2500 JSONEncoder.encode<A>(_:)  (in libswiftFoundation.dylib) + 40  [0x4]
            +     10 AppModel.idle()  (in CoworkerCode) + 4  [0x5]
            2510 Thread_4417930
            + 2510 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x6]
        """
        let rec = kill.flatMap { ExitRecords.record($0, hangs: URL(fileURLWithPath: "/tmp")) { _ in sample } }
        ok("exits: a kill after a freeze carries the freeze's app frames, deepest first",
              rec?.kind == "kill" && rec?.version == "0.1.0 (7)" && rec?.frames == ["SessionStore.saveNow()", "AppModel.reload()", "main"],
              "\(rec?.kind ?? "nil") \(rec?.version ?? "") \(rec?.frames ?? [])")
        ok("exits: no home path in a record", !(rec?.text.contains("/Users") ?? true) && rec?.text.contains("~/…") == true, rec?.text ?? "")
        let freeze = ExitRecords.parse("\(stamp)  [0.1.0 (8)]  The main thread has been blocked for 7 s; sampling it to hang-2026-12-06-211402.txt")
        let fr = freeze.flatMap { ExitRecords.record($0, hangs: URL(fileURLWithPath: "/tmp")) { $0.hasSuffix("hang-2026-12-06-211402.txt") ? sample : nil } }
        ok("exits: a freeze record", fr?.kind == "freeze" && fr?.title == "Main thread blocked 7 s" && fr?.frames.count == 3, "\(String(describing: fr))")
        let stuck = ExitRecords.parse("\(stamp)  [0.1.0 (8)]  Layout stalled for 5 s. Requested simplified view for: Vnext site optimization")
        let st = stuck.flatMap { ExitRecords.record($0, hangs: URL(fileURLWithPath: "/tmp")) { _ in nil } }
        ok("exits: a layout the safety valve caught is a freeze record", st?.kind == "freeze" && st?.title == "Layout stuck 5 s, simple view shown" && st?.version == "0.1.0 (8)",
           "\(String(describing: st))")
        let term = ExitRecords.parse("\(stamp)  [0.1.0 (8)]  Quit: SIGTERM from pid 8812 (build.sh)")
        ok("exits: a SIGTERM is a kill", term.flatMap { ExitRecords.record($0, hangs: URL(fileURLWithPath: "/tmp")) { _ in nil } }?.title == "Quit by a SIGTERM from build.sh")
        let other = ExitRecords.parse("\(stamp)  [0.1.0 (8)]  Updates on: https://media.humanlike.co/coworker-code/appcast.xml")
        ok("exits: other lines are not sent", other.flatMap { ExitRecords.record($0, hangs: URL(fileURLWithPath: "/tmp")) { _ in nil } } == nil)
        ok("exits: the same line has the same id", ExitRecords.id("a") == ExitRecords.id("a") && ExitRecords.id("a") != ExitRecords.id("b") && ExitRecords.id("a").count == 32)
        let ips = "{\"app_name\":\"CoworkerCode\"}\n" + #"{"exception":{"type":"EXC_BAD_ACCESS","signal":"SIGSEGV"},"faultingThread":0,"usedImages":[{"name":"CoworkerCode"},{"name":"libsystem"}],"threads":[{"frames":[{"imageIndex":1,"symbol":"memmove"},{"imageIndex":0,"symbol":"SessionStore.saveNow()"},{"imageIndex":0,"symbol":"AppModel.reload()"}]}]}"#
        let cs = ExitRecords.crashSummary(ips)
        ok("exits: a crash report gives its exception and app frames", cs.0 == "EXC_BAD_ACCESS (SIGSEGV)" && cs.1 == ["SessionStore.saveNow()", "AppModel.reload()"], "\(cs)")
        ok("uploader: sent or refused is done, offline and 429 are not",
              ReportUploader.done(201) && ReportUploader.done(400) && !ReportUploader.done(429) && !ReportUploader.done(500) && !ReportUploader.done(nil))
        let words = [OutgoingReport.os, "Send crash and freeze reports to improve \(AppInfo.name)"].joined()
        ok("uploader: no long dashes", !words.contains("\u{2014}") && !words.contains("\u{2013}"))
        AdminInboxTests.unitChecks(check)
    }
}
