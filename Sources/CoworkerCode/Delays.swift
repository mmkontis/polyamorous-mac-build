import Foundation

// What slows the work down, in Analytics: chats that wait, a window that stands still, crashes, errors, commands ended for their
// memory, and a Mac that is full, overloaded, hot or asleep. This file has what an entry is and the rules that find a delay and say
// where it came from (pure, so `--units` can check them); DelayWatch.swift watches, DelaysView.swift shows.

struct DelayEvent: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case wait, freeze, crash, error, memory, load, disk, heat, sleep
        var name: String {
            switch self {
            case .wait: return "Waits"
            case .freeze: return "Freezes"
            case .crash: return "Crashes"
            case .error: return "Errors"
            case .memory: return "Memory"
            case .load: return "Busy Mac"
            case .disk: return "Disk"
            case .heat: return "Heat"
            case .sleep: return "Sleep"
            }
        }
        var symbol: String {
            switch self {
            case .wait: return "hourglass"
            case .freeze: return "snowflake"
            case .crash: return "bolt.slash"
            case .error: return "exclamationmark.circle"
            case .memory: return "memorychip"
            case .load: return "gauge.with.dots.needle.100percent"
            case .disk: return "internaldrive"
            case .heat: return "thermometer.high"
            case .sleep: return "moon.zzz"
            }
        }
    }
    /// What a chat waits for.
    enum On: String, Codable, Sendable { case step, model, start, work, you, limit, network }

    var id = UUID().uuidString
    var kind: Kind
    var at: Date
    var until: Date
    /// The time it took: of freezes the seconds the window stood still, not the time between the first and the last.
    var seconds: Double
    var title: String
    /// More about it, in a few words: how much, who.
    var detail: String?
    var count = 1
    var chat: UUID?
    var chatTitle: String?
    var on: On?
    /// How long this step takes as a rule, where that is known and it took much longer.
    var usual: Double?
    /// What the Mac had at that time, found by itself.
    var cause: [Kind]?
    /// Which rules told what it waited for: 2 since a command counts as one, whatever Claude Code calls it.
    var rules: Int?
    /// Builds 84 to 88 took most longer commands for the model's silence, and a call behind another one for the slow one.
    var misjudged: Bool { kind == .wait && rules == nil && (on == .model || on == .step) }

    init(_ kind: Kind, _ at: Date, until: Date? = nil, seconds: Double? = nil, _ title: String, detail: String? = nil) {
        (self.kind, self.at, self.title, self.detail) = (kind, at, title, detail)
        self.until = until ?? at
        self.seconds = seconds ?? max(0, (until ?? at).timeIntervalSince(at))
        rules = 2
    }
}

// MARK: - The Mac's troubles

/// One look at the Mac.
struct MacReading: Sendable {
    var at = Date()
    var load = 0.0, cores = 1
    var level = 1                       // macOS's own word for its memory: 1 fine, 2 short, 4 out
    var swap: UInt64 = 0                // what it moved to the disk
    var ram: UInt64 = 0                 // what it has
    var squeezed: UInt64 = 0            // what of it is taken by memory pressed together
    var disk: UInt64 = .max             // free
    var hot = false
}

/// Turns readings into troubles with a beginning and an end. One reading over the line is no trouble yet, and one under it no end.
struct MacTroubles {
    static let kinds: [DelayEvent.Kind] = [.memory, .load, .disk, .heat]
    private(set) var open: [DelayEvent.Kind: DelayEvent] = [:]
    private var since: [DelayEvent.Kind: Date] = [:], times: [DelayEvent.Kind: Int] = [:], fine: [DelayEvent.Kind: Int] = [:]
    private var most: [DelayEvent.Kind: Double] = [:]

    static func over(_ k: DelayEvent.Kind, _ r: MacReading) -> Bool {
        switch k {
        // macOS calls it fine while a quarter of the memory lies on the disk (12.7 GB of 48 on 28 December), and all is slow by then.
        // With a full disk nothing can go there: on 30 December the Mac crashed with 30 of its 48 GB pressed together and 3 GB on the disk.
        case .memory: return r.level >= 2 || (r.ram > 0 && (r.swap >= r.ram / 4 || r.squeezed >= r.ram / 5 * 2))
        case .load: return r.load >= Double(r.cores) * 3
        case .disk: return r.disk < 5 << 30
        case .heat: return r.hot
        default: return false
        }
    }
    static func under(_ k: DelayEvent.Kind, _ r: MacReading) -> Bool {
        switch k {
        case .load: return r.load < Double(r.cores) * 2
        case .disk: return r.disk > 6 << 30
        case .memory: return r.level < 2 && (r.ram == 0 || r.swap < r.ram / 5 && r.squeezed < r.ram / 3)
        default: return !over(k, r)
        }
    }
    private static func much(_ k: DelayEvent.Kind, _ r: MacReading) -> Double {
        switch k {
        case .memory: return Double(r.level) * 1e15 + Double(r.swap) + Double(r.squeezed)
        case .load: return r.load
        case .disk: return -Double(r.disk)
        default: return 0
        }
    }
    static func title(_ k: DelayEvent.Kind, _ r: MacReading) -> (String, String?) {
        switch k {
        case .memory:
            var held = r.ram > 0 && r.squeezed >= r.ram / 3 ? ["\(ActivityFormat.mem(r.squeezed)) pressed together"] : []
            if held.isEmpty || r.swap >= 1 << 30 { held.append("\(ActivityFormat.mem(r.swap)) moved to the disk") }
            return (r.level >= 4 ? "Memory ran out" : "Memory was full", held.joined(separator: ", "))
        case .load: return ("The Mac had too much to do", "load \(Int(r.load.rounded())) on \(r.cores) cores")
        case .disk: return ("The disk was nearly full", "\(ActivityFormat.mem(r.disk)) free")
        case .heat: return ("The Mac was too hot", nil)
        default: return ("", nil)
        }
    }

    /// What ended with this reading, and whether something began or got worse.
    mutating func take(_ r: MacReading) -> (ended: [DelayEvent], moved: Bool) {
        var ended: [DelayEvent] = [], moved = false
        for k in Self.kinds {
            if var e = open[k] {
                e.until = r.at; e.seconds = r.at.timeIntervalSince(e.at)
                if Self.much(k, r) > most[k] ?? -.infinity { most[k] = Self.much(k, r); (e.title, e.detail) = Self.title(k, r); moved = true }
                fine[k] = Self.under(k, r) ? (fine[k] ?? 0) + 1 : 0
                if fine[k]! >= 3 { open[k] = nil; most[k] = nil; times[k] = 0; ended.append(e); moved = true } else { open[k] = e }
            } else if Self.over(k, r) {
                times[k, default: 0] += 1
                if times[k] == 1 { since[k] = r.at }
                guard times[k]! >= 2 else { continue }
                let t = Self.title(k, r)
                open[k] = DelayEvent(k, since[k] ?? r.at, until: r.at, t.0, detail: t.1)
                (most[k], fine[k], moved) = (Self.much(k, r), 0, true)
            } else { times[k] = 0 }
        }
        return (ended, moved)
    }
    /// The Mac slept or the app ends: what was open is over.
    mutating func close(_ at: Date) -> [DelayEvent] {
        let all = Self.kinds.compactMap { open[$0] }.map { e in var e = e; e.until = max(e.at, at); e.seconds = e.until.timeIntervalSince(e.at); return e }
        self = MacTroubles()
        return all
    }
    mutating func name(_ k: DelayEvent.Kind, _ who: String) { open[k]?.chatTitle = who }
}

// MARK: - The rules for chats

enum DelayRules {
    /// From when a wait is worth an entry.
    static func least(_ on: DelayEvent.On) -> Double {
        switch on {
        case .step: return 120
        case .model: return 90
        case .start, .network: return 30
        case .limit: return 60
        case .work, .you: return 300
        }
    }

    /// Never what takes the time, or only waits for something else.
    private static let small = Set("""
        cd echo export set true false sleep head tail grep cat ls wc date sed cut sort mkdir rm cp mv if fi done for while until elif case esac [ [[ test break
        continue exit return read printf pwd source . kill pkill pgrep ps wait touch chmod trap local shift uniq tr awk xargs tee which command type alias unset eval let declare
        uptime df du umask ln sysctl lsof stat file cmp diff id whoami top vm_stat sw_vers jq seq basename dirname realpath open clear hash ulimit disown jobs
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let around: Set<String> = ["nice", "time", "exec", "env", "sudo", "nohup", "npx", "caffeinate", "timeout", "gtimeout", "setsid", "arch", "do", "then", "else"]
    /// What takes the time is the script they are given.
    private static let runners: Set<String> = ["python", "node", "ruby", "perl", "bash", "sh", "zsh", "ssh", "osascript", "deno", "bun", "tsx"]
    /// How long they take only says how much there was to do.
    private static let byAmount: Set<String> = ["curl", "wget", "rsync", "scp", "find", "ffmpeg", "ffprobe", "tar", "gzip", "zip", "unzip"]

    /// A command without the text of its here-documents and what is in quotes: a script in there is no command of its own.
    static func bare(_ c: String) -> String {
        var lines: [Substring] = [], end: String?
        for l in c.split(separator: "\n", omittingEmptySubsequences: false) {
            if let e = end { if l.trimmingCharacters(in: .whitespaces) == e { end = nil }; continue }
            if let r = l.range(of: #"(?<!<)<<(?!<)-?\s*[\\'"]?[A-Za-z_][A-Za-z0-9_]*"#, options: .regularExpression) {
                end = String(l[r].drop { !($0.isLetter || $0 == "_") }); lines.append(l[..<r.lowerBound])
            } else { lines.append(l) }
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: #"'[^']*'|"(?:\\.|[^"\\])*""#, with: "Q", options: .regularExpression)
    }

    /// What a command is, whatever it works on: "./publish.sh build delays 2>&1" and "cd x && ./publish.sh build other" are one, and
    /// "python3 a.py" and "python3 b.py" are two. Empty when it has no name to know it by again, like a script typed into the command.
    static func signature(tool: String, command: String?) -> String {
        guard let command, !command.isEmpty else { return tool }
        func fits(_ s: String, _ p: String) -> Bool { s.range(of: "^(?:" + p + ")$", options: .regularExpression) != nil }
        for part in bare(String(command.prefix(20_000))).split(whereSeparator: { ";\n|&".contains($0) }) {
            var w = part.drop { " \t({!$".contains($0) }.split(whereSeparator: \.isWhitespace).map(String.init)
            while let f = w.first, f.contains("=") || f.hasPrefix("-") || f.hasPrefix("<") || f.hasPrefix(">") || fits(f, #"\d+[smh]?"#) || around.contains(f) { w.removeFirst() }
            guard let f = w.first else { continue }
            let head = (f.trimmingCharacters(in: CharacterSet(charactersIn: ")}")) as NSString).lastPathComponent
            guard !small.contains(head), head != head.uppercased(), fits(head, "[A-Za-z][A-Za-z0-9._+-]*") else { continue }
            if byAmount.contains(head) { return "" }
            let rest = Array(w.dropFirst()), runner = head.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789."))
            if runners.contains(runner) {
                if let m = rest.firstIndex(of: "-m"), m + 1 < rest.count { return runner + " " + rest[m + 1] }
                guard !rest.prefix(3).contains(where: { ["-c", "-e", "-"].contains($0) }), let s = rest.prefix(5).first(where: { fits($0, #"[\w./~+-]*\.[A-Za-z]{1,4}"#) }) else { return "" }
                return runner + " " + (s as NSString).lastPathComponent
            }
            // A word after it says what it does ("swift build", "npm test"), unless it is a file, a number or an option.
            return ([head] + rest.prefix(1).filter { fits($0, "[a-z][a-z:-]{1,20}") }).joined(separator: " ")
        }
        return ""
    }

    struct Held: Sendable, Equatable { var name: String, held: UInt64 }
    /// The lines of `top -stats uid,mem,command`: who is not this user and holds a gigabyte or more. "202  38G  coreaudiod".
    static func held(top text: String, not uid: UInt32) -> [Held] {
        text.split(whereSeparator: \.isNewline).compactMap { l in
            let w = l.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard w.count == 3, let u = UInt32(w[0]), u != uid else { return nil }
            let m = w[1].trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            guard let unit = m.last, let n = UInt64(m.dropLast()) else { return nil }
            let b: UInt64 = unit == "G" ? n << 30 : unit == "M" ? n << 20 : 0
            return b >= 1 << 30 ? Held(name: w[2].trimmed, held: b) : nil
        }
    }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }
    /// How long it takes as a rule, when this time was much longer: twice that and a minute more, after three times at least.
    static func slow(_ took: Double, _ before: [Double]) -> Double? {
        guard before.count >= 3, let m = median(before), took >= m * 2, took - m >= 60 else { return nil }
        return m
    }

    /// What the Mac had during a wait: a trouble that was there for a third of it, or for five minutes. The longest first, two at most.
    static func cause(_ from: Date, _ to: Date, _ mac: [DelayEvent]) -> [DelayEvent.Kind]? {
        let whole = max(1, to.timeIntervalSince(from))
        var share: [DelayEvent.Kind: Double] = [:]
        for e in mac where (MacTroubles.kinds + [.sleep]).contains(e.kind) && e.on == nil && e.until > e.at {
            share[e.kind, default: 0] += max(0, min(to, e.until).timeIntervalSince(max(from, e.at)))
        }
        let order: [DelayEvent.Kind] = [.sleep, .memory, .load, .disk, .heat]
        let found = share.filter { $0.value >= whole / 3 || $0.value >= 300 }.sorted { ($0.value, order.firstIndex(of: $1.key)!) > ($1.value, order.firstIndex(of: $0.key)!) }.map(\.key)
        return found.isEmpty ? nil : Array(found.prefix(2))
    }
    static func words(_ c: [DelayEvent.Kind]) -> String {
        c.map { k in
            switch k {
            case .memory: return "memory was full"
            case .load: return "the Mac was overloaded"
            case .disk: return "the disk was nearly full"
            case .heat: return "the Mac was too hot"
            case .sleep: return "the Mac slept"
            default: return k.name.lowercased()
            }
        }.joined(separator: " and ")
    }

    /// What it waited for, as a line of "Where the time went".
    static func group(_ e: DelayEvent) -> String {
        let t = e.title.lowercased()
        func has(_ w: String...) -> Bool { w.contains { t.range(of: "\\b" + $0, options: .regularExpression) != nil } }
        switch e.on {
        case .you: return "Your answer"
        case .limit: return "Usage limits"
        case .network: return "The network"
        case .model: return "The model's reply"
        case .start: return "Agents starting"
        case .step, .work, .none:
            if has("releas", "publish", "notari", "queue", "in line") { return "Releases" }
            if has("deploy") { return "Deploys" }
            if has("build", "compil") { return "Builds" }
            if has("test", "check", "suite") { return "Tests and checks" }
            if has("agent", "reviewer") { return "Other agents" }
            return e.on == .work ? "Work in the background" : "Other commands"
        }
    }

    /// Time that any of them covers, so two waits of one chat at once count once.
    static func union(_ spans: [(Date, Date)]) -> Double {
        var sum = 0.0, end = Date.distantPast
        for s in spans.sorted(by: { $0.0 < $1.0 }) where s.1 > end { sum += s.1.timeIntervalSince(max(s.0, end)); end = s.1 }
        return sum
    }
}

// MARK: - What exits.log has

/// The app's own log goes back to its first day, so freezes, crashes and commands ended for their memory show from then on.
enum DelayLog {
    /// `zone`: the time zone it was written in, which the clock times in its text are of as well.
    struct Line: Sendable { var at: Date; var text: String; var zone: TimeZone? = nil }

    static func lines(_ s: String) -> [Line] {
        let iso = ISO8601DateFormatter()
        return s.split(whereSeparator: \.isNewline).compactMap { line(String($0), iso) }
    }
    private static func line(_ l: String, _ iso: ISO8601DateFormatter) -> Line? {
        guard let gap = l.firstIndex(of: " "), let at = iso.date(from: String(l[..<gap])) else { return nil }
        var text = l[gap...].trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("["), let end = text.range(of: "]  ") { text = String(text[end.upperBound...]) }
        return Line(at: at, text: text, zone: zone(l[..<gap]))
    }
    /// "2026-12-26T11:55:37+02:00" is two hours from UTC; nil where it doesn't say.
    static func zone(_ stamp: Substring) -> TimeZone? {
        let p = stamp.suffix(6)
        guard p.count == 6, p.hasPrefix("+") || p.hasPrefix("-"), let h = Int(p.dropFirst().prefix(2)), let m = Int(p.suffix(2)) else { return nil }
        return TimeZone(secondsFromGMT: (p.hasPrefix("-") ? -1 : 1) * (h * 3600 + m * 60))
    }
    private static func number(_ s: String, after w: String) -> Double? {
        guard let r = s.range(of: w) else { return nil }
        return Double(s[r.upperBound...].prefix { $0.isNumber })
    }

    /// `mac`, `apps`: what macOS wrote about crashes of the whole Mac and of this app.
    static func events(_ lines: [Line], mac: [DelayEvent] = [], apps: [AppCrash] = []) -> [DelayEvent] {
        var out: [DelayEvent] = [], still: [(from: Date, to: Date, load: Int, over: Bool)] = []
        for l in lines {
            let t = l.text
            if let n = number(t, after: "has been blocked for ") {
                let from = l.at.addingTimeInterval(-n)
                // A long one is written again and again until it is over.
                if let i = still.indices.last, !still[i].over, abs(still[i].from.timeIntervalSince(from)) < 30 { still[i].to = l.at } else { still.append((from, l.at, 0, false)) }
            } else if let n = number(t, after: "The window moves again after ") {
                let from = l.at.addingTimeInterval(-n)
                while let last = still.last, !last.over, last.from > from.addingTimeInterval(-5) { still.removeLast() }
                still.append((from, l.at, Int(number(t, after: "(load ") ?? 0), true))
            } else if let n = number(t, after: "Layout stalled for ") {
                still.append((l.at.addingTimeInterval(-n), l.at, 0, true))
            } else if t.hasPrefix("The last run (pid"), !t.contains(", test, started") {
                let pid = number(t, after: "(pid ").map { Int($0) }, seen = alive(t, l.at, l.zone) ?? l.at
                let own = apps.first { $0.pid == pid && $0.at > seen.addingTimeInterval(-120) && $0.at < l.at.addingTimeInterval(60) }, at = own?.at ?? seen
                // Older builds named the first report there was in that line, also one of a test run.
                let crashed = own != nil || t.contains("Crash report: ") && !apps.contains { $0.pid != pid && t.contains($0.file) }
                let down = t.contains("The Mac went down with it")
                var e = DelayEvent(.crash, at, down ? "The Mac went down" : crashed ? "Polyamorous crashed" : "Polyamorous was ended or crashed",
                                   detail: down ? "it wasn't shut down" : own?.why ?? (t.contains("It froze before") ? "it had frozen before" : nil))
                let gone = l.at.timeIntervalSince(at)
                if gone > 120 { e.detail = (e.detail.map { $0 + ", " } ?? "") + "back after " + Dates.duration(gone) }
                out.append(e)
            } else if t.hasPrefix("Quit: SIGTERM from ") {
                let who = t.components(separatedBy: "(").last?.replacingOccurrences(of: ")", with: "") ?? ""
                out.append(DelayEvent(.crash, l.at, "Polyamorous was closed by another program", detail: who.isEmpty ? nil : who))
            } else if t.hasPrefix("Memory guard: ended ") {
                let rest = t.dropFirst("Memory guard: ended ".count), name = rest.components(separatedBy: " (pid ").first ?? ""
                let held = rest.components(separatedBy: "), ").dropFirst().first?.components(separatedBy: " of ").first ?? ""
                let why = t.contains(", together(") ? "all chats' commands held too much together" : t.contains(", macFull(") ? "the Mac was out of memory" : t.contains(", agent") ? "the chat's own agent" : "too much for one command"
                var e = DelayEvent(.memory, l.at, "Stopped \(short(name))\(held.isEmpty ? "" : ", " + held)", detail: why)
                e.on = .step        // a command ended, not a time the Mac was full
                out.append(e)
            } else if t.hasPrefix("Update check failed") {
                out.append(DelayEvent(.error, l.at, "The update check failed"))
            } else if t.hasPrefix("Update to build"), t.contains("didn't go in") {
                out.append(DelayEvent(.error, l.at, "An update didn't go in at the restart"))
            }
        }
        out = MacCrash.put(mac, into: out, lines: lines.map(\.at))
        // The same names each time the log is read.
        var seen: [String: Int] = [:]
        return (out + freezes(still.map { ($0.from, $0.to, $0.load) })).map { e in
            var e = e; let id = "log \(e.kind.rawValue) \(Int(e.at.timeIntervalSince1970))"
            seen[id, default: 0] += 1; e.id = seen[id] == 1 ? id : "\(id) \(seen[id]!)"; return e
        }
    }
    /// Freezes one after the other are one entry with a count.
    private static func freezes(_ all: [(Date, Date, Int)]) -> [DelayEvent] {
        var out: [DelayEvent] = [], load = 0
        for f in all.sorted(by: { $0.0 < $1.0 }) {
            if let i = out.indices.last, f.0.timeIntervalSince(out[i].until) < 300 {
                // The log can have one freeze twice, its end before its beginning: only time that isn't counted yet counts.
                let twice = f.0 < out[i].until
                out[i].seconds += max(0, f.1.timeIntervalSince(max(f.0, out[i].until))); out[i].until = max(out[i].until, f.1)
                out[i].count += twice ? 0 : 1; load = max(load, f.2)
            } else { out.append(DelayEvent(.freeze, f.0, until: f.1, "")); load = f.2 }
            let n = out[out.count - 1].count
            out[out.count - 1].title = n == 1 ? "The window stood still" : "The window stood still \(n) times"
            out[out.count - 1].detail = load > 0 ? "load up to \(load)" : nil
        }
        return out
    }
    /// "Google Chrome Helper --type=gpu-process …" is Google Chrome Helper.
    static func short(_ command: String) -> String {
        let w = command.split(separator: " ").map(String.init)
        let head = w.prefix { !$0.hasPrefix("-") }.joined(separator: " ")
        if head.count > 3, head.lowercased() != "python", head != "node" { return head.clipped(44) }
        // "python -W ignore label.py" is label.py.
        return (w.first ?? "") + (w.dropFirst().first { $0.contains(".") && !$0.hasPrefix("-") }.map { " " + ($0 as NSString).lastPathComponent } ?? "")
    }
    /// "last seen alive Sat 26 Dec, 06:17": the year is the log line's.
    static func alive(_ t: String, _ line: Date, _ zone: TimeZone? = nil) -> Date? {
        guard let r = t.range(of: "last seen alive ") else { return nil }
        let s = t[r.upperBound...].prefix { $0 != ":" } + t[r.upperBound...].drop { $0 != ":" }.prefix(3)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "E d MMM, HH:mm yyyy"; f.timeZone = zone ?? .current
        let y = Calendar.current.component(.year, from: line)
        // Just after a crash of the Mac its clock can be behind, and the app was last seen later than now.
        for year in [y, y - 1] { if let d = f.date(from: "\(s) \(year)"), d <= line.addingTimeInterval(3 * 3600) { return min(d, line) } }
        return nil
    }
}

/// Crashes of this app as macOS wrote them down, with what failed in a few words.
struct AppCrash: Sendable, Equatable {
    var pid: Int, at: Date, file: String, why: String

    static let folder = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports", isDirectory: true)

    /// The newest sixty at most: each is 50 KB of JSON.
    static func reports(_ dir: URL = folder, since: Date = .distantPast) -> [AppCrash] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("CoworkerCode") && $0.pathExtension == "ips" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(60)
            .compactMap { f in (try? String(contentsOf: f, encoding: .utf8)).flatMap { read($0, file: f.lastPathComponent) } }.filter { $0.at > since }
    }
    /// A line about the report, then the report.
    static func read(_ s: String, file: String) -> AppCrash? {
        guard let n = s.firstIndex(of: "\n"), let j = JSONText.decode(String(s[n...])), let pid = j["pid"] as? Int, let time = j["captureTime"] as? String else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
        guard let at = f.date(from: time) else { return nil }
        let images = (j["usedImages"] as? [JSON] ?? []).map { $0["name"] as? String ?? "" }, threads = j["threads"] as? [JSON] ?? [], bad = j["faultingThread"] as? Int ?? 0
        let frames = (threads.indices.contains(bad) ? threads[bad]["frames"] as? [JSON] ?? [] : []).prefix(24).map { f -> (image: String, name: String) in
            let i = f["imageIndex"] as? Int ?? -1
            return (images.indices.contains(i) ? images[i] : "", f["symbol"] as? String ?? "")
        }
        return AppCrash(pid: pid, at: at, file: file, why: why(Array(frames)))
    }
    static func why(_ frames: [(image: String, name: String)]) -> String {
        if frames.contains(where: { $0.name.contains("gpuProcessExited") }) { return "the graphics of a web page in it hung" }
        // What only passes a fault on is not where it was.
        let passes = ["libsystem", "libdispatch", "libobjc", "libc++", "dyld", "CoreFoundation"]
        let real = frames.filter { f in !passes.contains { f.image.hasPrefix($0) } }
        if real.prefix(4).contains(where: { $0.image.contains("WebKit") || $0.image == "JavaScriptCore" }) { return "in a web page it showed" }
        if real.prefix(6).contains(where: { $0.name.contains("CoreDrag") }) { return "while something was dragged" }
        guard let first = real.first, !first.image.isEmpty else { return "macOS doesn't say where" }
        return first.image == "CoworkerCode" ? "in its own code" : "in \(first.image), a part of macOS"
    }
}

/// Crashes of the whole Mac. The app only knows that it was gone; macOS writes why, once it is up again.
enum MacCrash {
    static let folder = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports", isDirectory: true)

    static func reports(_ dir: URL = folder) -> [DelayEvent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [DelayEvent] = []
        for e in files.filter({ $0.pathExtension == "panic" && !$0.lastPathComponent.hasPrefix(".") }).compactMap(read).sorted(by: { $0.at < $1.at }) {
            // It can write two of one crash.
            if let l = out.last, e.at.timeIntervalSince(l.at) < 600 { if l.detail == nil { out[out.count - 1].detail = e.detail } } else { out.append(e) }
        }
        return out
    }
    /// The reason is in its first lines; a whole one has megabytes.
    private static func read(_ f: URL) -> DelayEvent? {
        guard let h = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 65_536)).flatMap { event(String(decoding: $0, as: UTF8.self)) }
    }
    static func event(_ s: String) -> DelayEvent? {
        guard let r = s.range(of: "\"timestamp\":\"") else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
        guard let at = f.date(from: String(s[r.upperBound...].prefix { $0 != "\"" })) else { return nil }
        var why: [String] = []
        if s.contains("LOW swap space") { why.append("memory ran over to the disk until no room was left") }
        if s.contains("watchdog timeout") { why.append("nothing answered any more") }
        return DelayEvent(.crash, at, "The Mac crashed", detail: why.isEmpty ? nil : why.joined(separator: ", "))
    }

    /// The app's own line about that moment has the time it happened, the report the reason: they are one entry.
    static func put(_ mac: [DelayEvent], into log: [DelayEvent], lines: [Date]) -> [DelayEvent] {
        var out = log
        for m in mac {
            let i = out.indices.filter { i in
                let e = out[i]
                return e.kind == .crash && !e.title.hasPrefix("Polyamorous was closed") && e.at <= m.at && m.at.timeIntervalSince(e.at) < 12 * 3600
                    // The app wrote something in between: that was another end of it.
                    && !lines.contains { $0 > e.at.addingTimeInterval(120) && $0 < m.at.addingTimeInterval(-120) }
            }.max { out[$0].at < out[$1].at }
            guard let i else { out.append(m); continue }
            out[i].title = m.title
            let back = out[i].detail?.components(separatedBy: ", ").last { $0.hasPrefix("back after") }
            out[i].detail = [m.detail, back].compactMap { $0 }.joined(separator: ", ")
            if out[i].detail == "" { out[i].detail = nil }
        }
        return out
    }
}

// MARK: - What the page shows

struct DelayReport: Sendable {
    struct Cause: Identifiable, Sendable { var id: String { name }; var name: String, seconds: Double, chats: Int, mac: [DelayEvent.Kind]? }
    var from: Date, to: Date
    var events: [DelayEvent] = []           // the newest first
    var causes: [Cause] = []
    var waited = 0.0, waits = 0, chats = 0
    var slow = 0, extra = 0.0
    var froze = 0, frozen = 0.0, full = 0.0
    var crashes = 0, errors = 0, stopped = 0

    init(_ all: [DelayEvent], from: Date, to: Date) {
        (self.from, self.to) = (from, to)
        events = all.filter { $0.until >= from && $0.at <= to }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        func spans(_ e: [DelayEvent]) -> Double {
            Dictionary(grouping: e, by: { $0.chat }).values.reduce(0) { $0 + DelayRules.union($1.map { (max($0.at, from), min($0.until, to)) }) }
        }
        let w = events.filter { $0.kind == .wait }
        (waited, waits, chats) = (spans(w), w.count, Set(w.compactMap(\.chat)).count)
        let s = w.filter { $0.usual != nil }
        (slow, extra) = (s.count, s.reduce(0) { $0 + max(0, $1.seconds - ($1.usual ?? 0)) })
        let f = events.filter { $0.kind == .freeze }
        (froze, frozen) = (f.reduce(0) { $0 + $1.count }, f.reduce(0) { $0 + $1.seconds })
        full = DelayRules.union(events.filter { $0.kind == .memory && $0.on == nil }.map { (max($0.at, from), min($0.until, to)) })
        crashes = events.filter { $0.kind == .crash }.count
        errors = events.filter { $0.kind == .error }.reduce(0) { $0 + $1.count }
        stopped = events.filter { $0.kind == .memory && $0.on == .step }.count
        causes = Dictionary(grouping: w, by: DelayRules.group).map { name, e in
            // What the Mac had for the most of it.
            var mac: [DelayEvent.Kind: Double] = [:]
            for x in e { for k in x.cause ?? [] { mac[k, default: 0] += x.seconds } }
            let total = e.reduce(0) { $0 + $1.seconds }, top = mac.filter { $0.value > total / 2 }.sorted { ($0.value, $0.key.rawValue) > ($1.value, $1.key.rawValue) }.map(\.key)
            return Cause(name: name, seconds: spans(e), chats: Set(e.compactMap(\.chat)).count, mac: top.isEmpty ? nil : Array(top.prefix(2)))
        }.sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }
    }
}
