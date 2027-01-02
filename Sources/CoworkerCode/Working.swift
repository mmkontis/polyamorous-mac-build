import SwiftUI
import AppKit

// The transcript while an agent works: at its end what it looks at as a tiny picture (Peek.swift) or a tiny page on which that
// kind of work goes on (LiveMark.swift), what it is doing in its own words, and how long it has been at that (the whole turn on
// hover); a ring counts down a sleep. Scrolling up while it types stops the page from following; a floating pill with the page
// and the same words brings you back down.

/// Working text, dimmed. It was a band sweeping over the text, drawn by a TimelineView 30 times a second; every frame
/// made SwiftUI lay the whole window out again, and with long transcripts the app stopped answering clicks (CPU
/// reports, 4 Dec 2026). What moves on the working line runs on Core Animation (LitWords, LiveMark).
struct Shimmer: ViewModifier {
    var active = true
    func body(content: Content) -> some View { content.opacity(active ? 0.75 : 1) }
}

extension View {
    func shimmer(_ active: Bool = true) -> some View { modifier(Shimmer(active: active)) }
}

@MainActor
enum Activity {
    /// The page at work, the page standing still (it waits for you), or a ring counting down.
    enum Glyph { case live, still, timer }

    struct Now {
        var verb: String
        /// What the line says: the agent's own words for it, or a plain sentence.
        var words: String
        var detail: String?          // the command or file behind the verb (ActivityMonitor)
        /// The command, file or address, shown when the line is clicked.
        var more: String?
        var glyph: Glyph
        var countdown: (left: TimeInterval, total: TimeInterval)?
        /// What goes on on its small page.
        var page: PageWork { mark ?? .of(verb) }
        /// Where it goes on, when that is not here: a mark of the cloud (CloudMarks.swift).
        var mark: PageWork?
        /// When this step began; nil: with the turn.
        var since: Date?

        init(verb: String, words: String? = nil, detail: String? = nil, more: String? = nil, glyph: Glyph = .live, countdown: (left: TimeInterval, total: TimeInterval)? = nil, since: Date? = nil, mark: PageWork? = nil) {
            self.mark = mark
            // One line, and never so long that fitting it costs time.
            let line = String((words ?? verb).trimmed.prefix(160).prefix { !$0.isNewline })
            (self.verb, self.words, self.detail, self.more, self.glyph, self.countdown, self.since) = (verb, line.isEmpty ? verb : line, detail, more, glyph, countdown, since)
        }

        /// Beside a live screen the program is named under the line, so the line says what is done there: "Clicking “Next”", not "Using Safari".
        func at(_ screen: ScreenSeen?) -> Now {
            guard let d = screen?.doing, !d.isEmpty, glyph == .live else { return self }
            var n = self
            n.words = d
            return n
        }

        /// Beside several tabs of its own, each of which says what is done there, the line says how many.
        func at(_ lanes: [ScreenLane]) -> Now {
            guard lanes.count > 1 else { return at(lanes.first?.seen) }
            let own = lanes.filter { $0.since == nil && $0.ended == nil }
            // The others of them are closed: what it does in the last one.
            if own.count == 1, lanes.allSatisfy({ $0.since == nil }) { return at(own[0].seen) }
            guard own.count > 1, glyph == .live, own.contains(where: { !$0.seen.doing.isEmpty }) else { return self }
            var n = self
            let apps = own.filter { !$0.seen.app.isEmpty }.count
            n.words = "Working in \(own.count) " + (apps == 0 ? "tabs" : apps == own.count ? "apps" : "places")
            return n
        }
    }

    /// What the agent is doing now: one plain verb, and the line's words (the command itself only on request).
    static func describe(_ s: AgentSession, elapsed: TimeInterval, now: Date = Date()) -> Now {
        if let n = CloudMarks.line(s) { return n }
        switch s.state {
        case .waiting: return Now(verb: "Waiting for you", glyph: .still, since: s.waitingSince)
        case .starting: return Now(verb: "Starting")
        case .idle, .failed:
            if s.goesOnSoon { return Now(verb: "Going on", words: "\(AppInfo.name) was restarted. Going on in a moment") }
            // The turn ended but agents or commands it started still run; it reports when they end.
            if s.background > 0 {
                let agents = s.items.filter { $0.meta["background"] == "1" && $0.status == "running" }
                // All it could do is done: a password window stands open for you.
                if let ask = agents.last(where: \.wantsPassword) { return Now(verb: "Waiting for you", words: ToolStyle.passwordAsk(ask), glyph: .still, since: ask.at) }
                let what = agents.first.map { (ToolStyle.chipText($0).lead + ToolStyle.chipText($0).bold).trimmed }
                if s.background == 1, let c = agents.first.flatMap(command), let w = CloudMarks.fetching(c) { return Now(verb: "Fetching", words: w, detail: what, more: c, since: agents.first?.at, mark: .fromMac) }
                let verb = s.background == 1 ? "Working in the background" : "\(s.background) running in the background"
                let words = s.background == 1 ? agents.first.flatMap(describe).map { "In the background: " + $0 } : agents.count == s.background && agents.allSatisfy { AgentRun.starts($0) } ? atWork(agents.count) : nil
                return Now(verb: verb, words: words, detail: what, more: what, since: agents.map(\.at).min(), mark: s.background == 1 ? agents.first.flatMap(GPURuns.way)?.mark : nil)
            }
        default: break
        }
        if let i = s.items.lastIndex(where: { $0.kind == .tool && $0.status == "running" && $0.parent == nil && !leftBehind($0, s) && !Checklist.isCall($0.toolName) }) {
            let t = s.items[i]
            let words = ToolStyle.chipText(t), away = sentAway(t, s)
            // The command's description ("Rebuild and run tests"), as Claude Code shows it; the command when there is none.
            let detail = describe(t) ?? away?.command ?? command(t) ?? (words.lead + words.bold).trimmed
            let more = away?.command ?? command(t) ?? target(t)
            let since = away?.at ?? t.at
            if let secs = sleepSeconds(t) {
                let left = max(0, secs - now.timeIntervalSince(t.at))
                return Now(verb: "Waiting", words: describe(t), detail: detail, more: more, glyph: .timer, countdown: (left, secs), since: since)
            }
            if let w = CloudMarks.fetching(command(t)) { return Now(verb: "Fetching", words: w, detail: detail, more: more, since: since, mark: .fromMac) }
            let kind = ToolStyle.kind(t)
            // Several files at once are one thing it does.
            let beside = kind != .edit ? 1 : s.items[max(0, i - 20)...i].reduce(0) { $0 + ($1.kind == .tool && $1.status == "running" && $1.parent == nil && ToolStyle.kind($1) == .edit ? 1 : 0) }
            // A program's "description" is what it is given to write down (an issue's text), not what the call is for.
            let said = away.map { purpose(command: $0.command) } ?? (kind == .mcp ? nil : describe(t)) ?? sentence(t, files: beside)
            // On a cloud computer: the chat itself stays here (CloudComputer.swift).
            if away != nil, CloudComputer.sending.contains(s.id) { return Now(verb: "Uploading", words: "Uploading the project", detail: detail, more: away?.command, since: since, mark: .toCloud) }
            if let away { return Now(verb: "Running", words: said, detail: detail, more: away.command, since: since, mark: .cloudComputer) }
            // To a graphics card, or an upload (GPURuns.swift).
            if let w = GPURuns.way(t) { return Now(verb: w.upload ? "Uploading" : "Running", words: said, detail: detail, more: more, since: since, mark: w.mark) }
            switch kind {
            case .agent:
                // Several at once: each says itself what it does, so the line says how many, since the first of them began.
                let all = s.items.filter { $0.status == "running" && $0.parent == nil && AgentRun.starts($0) && !leftBehind($0, s) }
                if all.count > 1 { return Now(verb: "Delegating", words: atWork(all.count), detail: detail, more: more, since: all.map(\.at).min()) }
                return Now(verb: "Delegating", words: said, detail: detail, more: more, since: since)
            case .command: return Now(verb: "Running", words: said, detail: detail, more: more, since: since)
            case .read: return Now(verb: "Reading", words: said, detail: detail, more: more, since: since)
            case .edit: return Now(verb: "Editing", words: said, detail: detail, more: more, since: since)
            case .search: return Now(verb: "Searching", words: said, detail: detail, more: more, since: since)
            case .web: return Now(verb: "Browsing", words: said, detail: detail, more: more, since: since)
            default: return Now(verb: "Working", words: said, detail: detail.isEmpty ? t.toolName : detail, more: more, since: since)
            }
        }
        if let last = s.items.last(where: { $0.parent == nil }), last.live {
            if last.kind == .thinking { return Now(verb: "Thinking", since: last.at) }
            if last.kind == .assistant { return Now(verb: "Writing", since: last.at) }
        }
        // Nothing runs and nothing is being written: the step of its list it is at, since the last thing that happened.
        return Now(verb: "Working", words: Checklist.live(s)?.current, since: s.updated)
    }

    private static func atWork(_ n: Int) -> String { "\(n) agents at work" }

    /// Whether a running call goes on by itself while the turn does something else. Claude Code marks every longer command as
    /// background work from its first second; one really left behind has its answer already and runs on.
    static func leftBehind(_ t: TItem, _ s: AgentSession) -> Bool {
        guard t.meta["background"] != nil else { return false }
        return s.provider != .claude || t.meta["resultUuid"] != nil
    }

    /// A command that another machine runs for it, and since when. `heavy_run` has the command; when it takes long the agent asks
    /// again with `heavy_result`, which has only the run's number: the call that began it said that number in its answer.
    static func sentAway(_ t: TItem, _ s: AgentSession) -> (command: String, at: Date)? {
        guard let call = ToolStyle.serverTool(t.toolName), call.server == "heavy" else { return nil }
        if call.tool == "heavy_run" { return command(t).map { ($0, t.at) } }
        guard call.tool == "heavy_result", let run = t.toolInput.flatMap(JSONText.decode)?.s("run")?.trimmed, !run.isEmpty else { return nil }
        let first = s.latest(300).last { ToolStyle.serverTool($0.toolName)?.tool == "heavy_run" && $0.toolOutput?.contains(run) == true }
        return first.flatMap { f in command(f).map { ($0, f.at) } }
    }

    /// What a long command is for, in words anybody knows; the script's name when it is none of these. The first that fits any
    /// step of it: what is installed or built on the way to the tests is not what it is for.
    nonisolated(unsafe) private static let purposes: [(String, NSRegularExpression)] = [
        ("Running the tests", #"\b(vitest|jest|pytest|mocha|ctest)\b|\b(npm|pnpm|yarn|bun|npx|swift|cargo|go|deno|playwright)\b.*\btests?\b|\bnode\b.*\s--test\b|\b(node|bash|sh|zsh|python3?|tsx|bun)\b.*(\s|/)(tests?|e2e|__tests__)/|\b(tests?|e2e)[\w-]*\.(sh|[cm]?[jt]s|py)\b"#),
        ("Checking the types", #"\btsc\b|\btype-?check"#),
        ("Checking the code", #"\b(eslint|biome|oxlint|ruff|lint|prettier)\b"#),
        ("Running the checks", #"\b(npm|pnpm|yarn|bun)\b.*\bcheck\b|(\s|/)checks?/|\b(checks?|verify)[\w-]*\.(sh|[cm]?[jt]s|py)\b"#),
        ("Measuring the page", #"\blighthouse\b"#),
        ("Rendering", #"\b(ffmpeg|remotion)\b|\brender[\w-]*\.(sh|[cm]?[jt]s|py)\b"#),
        ("Building it", #"\b(npm|pnpm|yarn|bun|npx|vite|next|vinext|cargo|go|docker|swift)\b.*\bbuild\b|\b(webpack|rollup|esbuild)\b|^make\b|\bbuild[\w-]*\.(sh|[cm]?[jt]s|py)\b"#),
        ("Installing what it needs", #"\b(npm|pnpm|yarn|bun)\b.*\s(install|i|ci|add)\b|\bpip3? install\b"#),
        ("Running an agent", #"^claude\b"#),
    ].map { ($0.0, try! NSRegularExpression(pattern: $0.1)) }

    /// Known answers: the line asks for the same one every second.
    private static var meant: [String: String] = [:]

    static func purpose(command: String) -> String {
        let c = String(command.prefix(2000))
        if let known = meant[c] { return known }
        let said = readPurpose(c)
        if meant.count > 40 { meant = [:] }
        meant[c] = said
        return said
    }

    nonisolated static func readPurpose(_ c: String) -> String {
        // Without what it sets first: A=1, B="two words", C=$(that), D=(a list).
        let bare = c.replacingOccurrences(of: #"(^|(?<=[\s;&|]))\w+=("[^"]*"|'[^']*'|\$\([^)]*\)|\([^)]*\)|[^\s;&|]*)"#, with: "", options: .regularExpression)
        // What stands before the work itself: one way of a case, a branch, a time limit.
        let before = #"^(\(\s*|(case\s+\S+\s+in|[^\s(]*\)|then|else|do|\{|!|time|nohup|exec|sudo|nice(\s+-n)?(\s+-?\d+)?|timeout(\s+-\S+(\s+\d\w*)?)*\s+\d\S*)\s+)+"#
        // What only prepares, tidies up or reads the answer names no work.
        let aside: Set<String> = ["cd", "rm", "cp", "mv", "ln", "ls", "du", "df", "mkdir", "touch", "chmod", "cat", "echo", "printf", "export", "set", "source", ".", "shift", "trap", "wait", "sleep", "kill", "pkill", "free", "nproc", "which",
                                  "grep", "rg", "head", "tail", "sed", "cut", "sort", "wc", "true", "exit", "if", "elif", "for", "while", "until", "fi", "done", "esac"]
        var steps: [String] = []
        for part in bare.components(separatedBy: CharacterSet(charactersIn: "&;|\n")) {
            let step = part.trimmed.replacingOccurrences(of: before, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\)(?=\s|$)"#, with: "", options: .regularExpression).trimmed
            guard let first = step.first, first.isLetter || first == "/" || first == "." || first == "~", !step.hasPrefix("//") else { continue }
            let program = step.split(separator: " ").first.map(String.init) ?? step
            if !aside.contains(program) { steps.append(step) }
        }
        for (words, sign) in purposes {
            for step in steps where sign.firstMatch(in: step, range: NSRange(step.startIndex..., in: step)) != nil { return words }
        }
        return sentence(command: steps.joined(separator: ";"))
    }

    /// The file, address or question of a call without a command.
    static func target(_ t: TItem) -> String? {
        guard let j = t.toolInput.flatMap(JSONText.decode) else { return t.toolInput?.trimmed.nilIfEmpty.map { $0.clipped(400) } }
        return ["file_path", "notebook_path", "path", "url", "pattern", "query"].lazy.compactMap { j.s($0)?.trimmed.nilIfEmpty }.first
    }

    /// A call in a plain sentence, when it has no description of its own.
    static func sentence(_ t: TItem, files: Int = 1) -> String {
        let name = t.toolName ?? "", j = t.toolInput.flatMap(JSONText.decode)
        func file(_ p: String) -> String { (p as NSString).lastPathComponent }
        func short(_ s: String?) -> String? {
            guard let one = s?.trimmed, !one.isEmpty, one.count <= 40, !one.contains("\n") else { return nil }
            return one
        }
        if name == "ToolSearch" { return "Looking up its tools" }
        // Claude Code writes mcp__server__tool, Codex server.tool.
        if name.hasPrefix("mcp__") || name.contains(".") && !name.contains(" ") { return "Using " + place(name) }
        switch ToolStyle.kind(t) {
        case .agent: return "Working with an agent"
        case .command: return sentence(command: command(t) ?? t.toolInput ?? "")
        case .read:
            return ["file_path", "path", "notebook_path"].lazy.compactMap { j?.s($0) }.first.map { "Reading " + file($0) } ?? "Reading"
        case .edit:
            if files > 1 { return "Editing \(files) files" }
            if let p = ["file_path", "path", "notebook_path"].lazy.compactMap({ j?.s($0) }).first { return (name == "Write" ? "Writing " : "Editing ") + file(p) }
            // Codex's: "update path", one file a line.
            let lines = (t.toolInput ?? "").split(separator: "\n")
            return lines.count == 1 ? "Editing " + file(String(lines[0])) : lines.isEmpty ? "Editing files" : "Editing \(lines.count) files"
        case .search:
            if name == "Glob" { return "Looking for files" }
            // A search in signs only programmers read is said without them.
            let what = short(j?.s("pattern") ?? j?.s("query"))
            return what.flatMap { $0.rangeOfCharacter(from: CharacterSet(charactersIn: "\\|()[]{}*+?^$")) == nil ? "Searching for " + $0 : nil } ?? "Searching the files"
        case .web:
            if let host = j?.s("url").flatMap({ URL(string: $0)?.host }) { return "Reading " + (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) }
            return short(j?.s("query") ?? (j == nil ? t.toolInput : nil)).map { "Searching the web for " + $0 } ?? "Searching the web"
        case .skill: return j?.s("skill").map { "Using the skill " + ($0.split(separator: ":").last.map(String.init) ?? $0) } ?? "Using a skill"
        default: return name.isEmpty ? "Working" : "Using " + ToolStyle.title(t)
        }
    }

    /// Where a tool of a server works, by the name people know: "Safari", "the Mac", "Gmail".
    static func place(_ tool: String) -> String {
        let server = tool.hasPrefix("mcp__") ? tool.dropFirst(5).components(separatedBy: "__")[0] : String(tool.split(separator: ".").first ?? "")
        let low = server.lowercased()
        for (part, name) in [("heavy", "a cloud computer"), ("safari", "Safari"), ("chrome", "Chrome"), ("simulator", "the iPhone simulator"), ("computer", "the Mac"), ("driver", "the browser"), ("browser", "the browser"), ("coworker", AppInfo.name)] where low.contains(part) { return name }
        // A server known only by a number.
        if low.range(of: #"^[0-9a-f]{8}-"#, options: .regularExpression) != nil { return "a connected tool" }
        if tool.hasPrefix("mcp__"), !low.hasPrefix("claude_ai_"), let g = ToolStyle.mcpParts(tool)?.group { return g }
        return (low.hasPrefix("claude_ai_") ? String(server.dropFirst(10)) : server).split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// A command without a description, in a few words: "Running swift build", "Reading notes.md".
    nonisolated static func sentence(command c: String) -> String {
        var words: [String] = []
        for step in c.components(separatedBy: CharacterSet(charactersIn: "&;|\n")).map(\.trimmed) where !step.isEmpty {
            words = step.split(separator: " ").map(String.init)
            // What only prepares: variables, nice, a move to a folder.
            while let w = words.first, ["env", "nice", "time", "sudo", "nohup", "exec", "-n"].contains(w) || Int(w) != nil || w.contains("=") && w.first?.isLetter == true { words.removeFirst() }
            if let p = words.first, ["cd", "export", "set", "source", "mkdir", "echo", "printf", "#"].contains(p) { continue }
            break
        }
        guard let first = words.first, first.first.map({ $0.isLetter || $0 == "/" || $0 == "." || $0 == "~" }) == true else { return "Running a command" }
        let program = (first as NSString).lastPathComponent, rest = words.dropFirst()
        switch program {
        case "cat", "head", "tail", "sed", "less", "nl", "wc":
            guard let f = rest.last(where: { !$0.hasPrefix("-") && $0.rangeOfCharacter(from: CharacterSet(charactersIn: "'\"$*(){}<>,")) == nil && $0.contains(where: \.isLetter) }) else { return "Reading files" }
            return "Reading " + (f as NSString).lastPathComponent
        case "bash", "sh", "zsh", "node", "python", "python3", "tsx":
            // The script it runs; one that is only called "run" goes with its folder.
            guard let f = rest.first(where: { $0.range(of: #"^[\w./~$-]+\.(sh|[cm]?[jt]sx?|py)$"#, options: .regularExpression) != nil }) else { return "Running " + program }
            let parts = f.split(separator: "/").map(String.init), file = parts.last ?? f
            let plain = ["run.", "index.", "main."].contains { file.hasPrefix($0) }
            return "Running " + parts.suffix(plain ? 2 : 1).joined(separator: "/")
        case "rg", "grep", "ag": return "Searching the files"
        case "ls", "find", "fd", "tree": return "Looking through the files"
        case "curl", "wget":
            return rest.lazy.compactMap { URL(string: $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")))?.host }.first.map { "Reading " + $0 } ?? "Reading from the web"
        default:
            var said = [program]
            for w in rest.prefix(["npm", "pnpm", "yarn", "bun"].contains(program) ? 2 : 1) {
                guard w.range(of: #"^[a-z][a-z0-9:-]*$"#, options: .regularExpression) != nil else { break }
                said.append(w)
            }
            return "Running " + said.joined(separator: " ")
        }
    }

    /// At most so many letters, cut between two words.
    static func short(_ s: String, _ most: Int = 28) -> String {
        guard s.count > most else { return s }
        let head = s.prefix(most + 1)
        guard let at = head.lastIndex(of: " "), s.distance(from: s.startIndex, to: at) > most / 2 else { return String(s.prefix(most)).trimmed + "…" }
        return head[..<at].trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.-")) + "…"
    }

    /// What a call is for, in the agent's words (Bash's description).
    static func describe(_ t: TItem) -> String? {
        guard let j = t.toolInput.flatMap(JSONText.decode), let d = j.s("description")?.trimmed, !d.isEmpty else { return nil }
        return d
    }

    /// The shell command of a running call, as typed.
    static func command(_ t: TItem) -> String? {
        guard let j = t.toolInput.flatMap(JSONText.decode) else { return nil }
        return (j.s("command") ?? j.s("cmd")).map { $0.trimmed }
    }

    /// Seconds of a `sleep N` (alone or first in the command), for the countdown.
    nonisolated static func sleepSeconds(command: String) -> TimeInterval? {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = c.range(of: #"^sleep\s+(\d+(\.\d+)?)\s*(s|m)?(\s|;|&&|$)"#, options: .regularExpression) else { return nil }
        let parts = c[r].split(whereSeparator: { $0 == " " || $0 == ";" || $0 == "&" })
        guard parts.count >= 2 else { return nil }
        var token = String(parts[1])
        var mult = 1.0
        if token.hasSuffix("m") { mult = 60; token.removeLast() } else if token.hasSuffix("s") { token.removeLast() }
        guard let n = Double(token), n > 0 else { return nil }
        return n * mult
    }

    static func sleepSeconds(_ t: TItem) -> TimeInterval? {
        guard ToolStyle.kind(t) == .command, let c = command(t) else { return nil }
        return sleepSeconds(command: c)
    }

    nonisolated static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.down))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(s % 60)s" : "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// The whole turn, for the pointer: in minutes, as a hover text that changes every second never comes up.
    nonisolated static func inAll(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        return m < 1 ? "Under a minute in all" : m < 60 ? "\(m)m in all" : "\(m / 60)h \(m % 60)m in all"
    }

    nonisolated static func countdown(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// A faint ring with a bright quarter that goes round it.
struct TurningArc: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerAnimView { LayerAnimView(kind: .arc, tint: NSColor(Theme.ink)) }
    func updateNSView(_ v: LayerAnimView, context: Context) {}
    func sizeThatFits(_ p: ProposedViewSize, nsView: LayerAnimView, context: Context) -> CGSize? { CGSize(width: 14, height: 14) }
}

/// An SF Symbol that breathes (the brain while thinking), by a Core Animation opacity loop.
struct PulsingSymbol: NSViewRepresentable {
    var symbol: String
    var tint: Color
    var size: CGFloat = 12
    func makeNSView(context: Context) -> LayerAnimView { LayerAnimView(kind: .symbol(symbol, size), tint: NSColor(tint)) }
    func updateNSView(_ v: LayerAnimView, context: Context) { v.tint = NSColor(tint) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: LayerAnimView, context: Context) -> CGSize? { CGSize(width: size + 4, height: size + 2) }
}

/// The layers behind those marks; rebuilt only when the size, color or appearance changes.
final class LayerAnimView: NSView {
    enum Kind { case arc, symbol(String, CGFloat), dot }
    let kind: Kind
    var tint: NSColor { didSet { if tint != oldValue { rebuild() } } }
    private var builtFor: CGSize = .zero

    init(kind: Kind, tint: NSColor) {
        self.kind = kind
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func layout() { super.layout(); if bounds.size != builtFor { rebuild() } }
    override func viewDidChangeEffectiveAppearance() { rebuild() }

    /// The Mac is set to show less motion.
    static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// An endless one, at the same point of its round however often its layer is made again.
    static func forever(_ a: CAAnimation, _ seconds: Double, late: Double = 0) -> CAAnimation {
        a.duration = seconds
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.timeOffset = (CACurrentMediaTime() - late + seconds).truncatingRemainder(dividingBy: seconds)
        return a
    }

    private func rebuild() {
        guard let root = layer, bounds.width > 0 else { return }
        builtFor = bounds.size
        root.sublayers?.forEach { $0.removeFromSuperlayer() }
        var resolved = tint.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = self.tint.cgColor }
        let color = resolved
        switch kind {
        case .arc:
            let side = min(bounds.width, bounds.height), box = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            for (part, strength) in [(1.0, 0.22), (0.27, 0.9)] {
                let ring = CAShapeLayer()
                ring.frame = box
                ring.path = CGPath(ellipseIn: CGRect(x: 1, y: 1, width: side - 2, height: side - 2), transform: nil)
                ring.fillColor = nil
                ring.strokeColor = color.copy(alpha: strength)
                ring.lineWidth = 1.5
                ring.lineCap = .round
                ring.strokeEnd = part
                if part < 1, !Self.still {
                    let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                    turn.fromValue = 0; turn.toValue = 2 * Double.pi
                    ring.add(Self.forever(turn, 1.1), forKey: "turn")
                }
                root.addSublayer(ring)
            }
        case .dot:
            // A shape, not a symbol: a symbol in a layer keeps the colors of the Mac's own appearance, and by day the dot was white on white.
            let side = min(bounds.width, bounds.height), dot = CAShapeLayer()
            dot.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
            dot.path = CGPath(ellipseIn: dot.bounds, transform: nil)
            dot.fillColor = color
            if !Self.still {
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.values = [1, 0.25, 1]
                pulse.timingFunctions = [.init(name: .easeInEaseOut), .init(name: .easeInEaseOut)]
                dot.add(Self.forever(pulse, WorkingDot.round), forKey: "pulse")
            }
            root.addSublayer(dot)
        case .symbol(let name, let size):
            let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: [tint]))
            guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
            let l = CALayer()
            let sz = img.size
            l.frame = CGRect(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height)
            l.contents = img
            l.contentsGravity = .resizeAspect
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0.35
            fade.duration = 0.8; fade.autoreverses = true; fade.repeatCount = .infinity
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if !Self.still { l.add(fade, forKey: "pulse") }
            root.addSublayer(l)
        }
    }
}

/// A small ring that empties as a wait runs down.
struct CountdownRing: View {
    var fraction: Double
    var tint: Color
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.001, fraction)).stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 12, height: 12)
        .frame(width: 16, height: 16)
        .animation(.linear(duration: 1), value: fraction)
    }
}

/// Words in gray with a light that passes slowly over them. Two pictures of the same words, the bright one seen only
/// through a band that Core Animation moves: nothing is laid out or drawn again while it moves.
struct LitWords: NSViewRepresentable {
    var words: String
    var size: CGFloat = 13.5
    var moving = true

    func makeNSView(context: Context) -> LitWordsView { LitWordsView() }
    func updateNSView(_ v: LitWordsView, context: Context) { v.show(words, size: size, moving: moving) }
    func sizeThatFits(_ p: ProposedViewSize, nsView v: LitWordsView, context: Context) -> CGSize? {
        v.show(words, size: size, moving: moving)
        return v.fit(p.width ?? .infinity).size
    }
}

final class LitWordsView: NSView {
    private var words = "", size: CGFloat = 13.5, moving = true
    private let gray = CALayer(), bright = CALayer(), band = CAGradientLayer()
    private var drawn: (words: String, width: CGFloat, scale: CGFloat)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        band.colors = [NSColor.clear, .black, .clear].map(\.cgColor)
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        bright.mask = band
        for l in [gray, bright] { layer?.addSublayer(l) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func layout() { super.layout(); draw() }
    override func viewDidChangeEffectiveAppearance() { drawn = nil; needsLayout = true }
    override func viewDidChangeBackingProperties() { drawn = nil; needsLayout = true }

    func show(_ w: String, size s: CGFloat, moving m: Bool) {
        guard w != words || s != size || m != moving else { return }
        if w != words || s != size { (fits, full) = ([:], nil) }
        (words, size, moving) = (w, s, m)
        drawn = nil
        needsLayout = true
    }

    private var font: NSFont { .systemFont(ofSize: size) }
    /// What fits, by the room for it, and how wide all of it is. A layout asks for several widths and drawing for another, every
    /// second: with only the last answer kept, the words were measured again each time.
    private var fits: [CGFloat: (words: String, size: CGSize)] = [:]
    private var full: CGFloat?
    private(set) var measured = 0       // how often, for the checks

    /// The words that fit, cut between two of them, never inside one.
    func fit(_ room: CGFloat) -> (words: String, size: CGSize) {
        if let f = fits[room] { return f }
        let font = self.font, tall = ceil(font.ascender - font.descender + font.leading)
        func wide(_ s: String) -> CGFloat { measured += 1; return ceil((s as NSString).size(withAttributes: [.font: font]).width) }
        let all = full ?? wide(words)
        full = all
        if room >= all { return (words, CGSize(width: all, height: tall)) }
        var said = words, w = all
        if w > room {
            var parts = words.split(separator: " ").map(String.init)
            while parts.count > 1, w > room {
                parts.removeLast()
                said = parts.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.-")) + "…"
                w = wide(said)
            }
        }
        let size = CGSize(width: min(w, max(0, room)), height: tall)
        // Every width of a window that is being resized comes by here.
        if fits.count > 50 { fits = [:] }
        fits[room] = (said, size)
        return (said, size)
    }

    private func draw() {
        let scale = window?.backingScaleFactor ?? 2, said = fit(bounds.width).words
        guard bounds.width > 0, drawn == nil || drawn! != (said, bounds.width, scale) else { return }
        let another = drawn == nil ? false : drawn!.words != said
        drawn = (said, bounds.width, scale)
        let font = self.font, box = CGRect(origin: .zero, size: bounds.size)
        var colors = (NSColor.gray, NSColor.black)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = (NSColor(cgColor: NSColor(Theme.text2).cgColor) ?? .gray, NSColor(cgColor: NSColor(Theme.ink).cgColor) ?? .black)
        }
        func picture(_ c: NSColor) -> Any? {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle       // one word longer than the line
            return NSImage(size: box.size, flipped: true) { r in
                (said as NSString).draw(in: r, withAttributes: [.font: font, .foregroundColor: c, .paragraphStyle: style])
                return true
            }.layerContents(forContentsScale: scale)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (l, c) in [(gray, colors.0), (bright, colors.1)] {
            l.frame = box
            l.contentsScale = scale
            l.contents = picture(c)
        }
        let wide: CGFloat = 120
        band.bounds = CGRect(x: 0, y: 0, width: wide, height: box.height)
        band.position = CGPoint(x: -wide, y: box.midY)
        CATransaction.commit()
        if another, !LayerAnimView.still {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            gray.add(fade, forKey: "change")
        }
        band.removeAnimation(forKey: "pass")
        guard moving, !LayerAnimView.still else { return }
        // Two seconds from one end to the other, and a rest.
        let pass = CAKeyframeAnimation(keyPath: "position.x")
        pass.values = [-wide / 2, box.width + wide / 2, box.width + wide / 2]
        pass.keyTimes = [0, 0.62, 1]
        band.add(LayerAnimView.forever(pass, 3.2), forKey: "pass")
    }
}

/// A button that looks the same when there is nothing behind it.
private struct PlainLine: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
}

/// The line at the end of the transcript while the session works: what it looks at or its small page, what it is doing in the
/// agent's own words, and how long this step has taken; the pointer on it says how long the whole turn has. A click shows
/// the command, or what runs in the background; a sleep counts down.
struct WorkingLine: View {
    @ObservedObject var session: AgentSession
    @ObservedObject private var pulse: RowFeed
    @State private var showDetail = false

    init(session: AgentSession) { self.session = session; _pulse = ObservedObject(wrappedValue: session.pulse) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { t in
            // From the turn's start, so leaving the session and coming back keeps counting.
            let start = (session.goesOnSoon ? session.inLine ?? t.date : nil) ?? session.turnStart ?? session.items.last(where: { $0.kind == .user && $0.parent == nil })?.at ?? t.date
            let elapsed = max(0, t.date.timeIntervalSince(start))
            // At a browser or a screen: that one, live, in place of the small mark, and what is done there. Several at once, its own and its
            // helpers', stand beside each other over the line.
            let lanes = ScreenAtWork.all(session, now: t.date), screen = lanes.count == 1 ? lanes[0] : nil
            let now = Activity.describe(session, elapsed: elapsed, now: t.date).at(lanes)
            let time = now.countdown.map { Activity.countdown($0.left) } ?? Activity.clock(now.since.map { max(0, t.date.timeIntervalSince($0)) } ?? elapsed)
            let more = now.more?.isEmpty == false
            let whole = session.goesOnSoon ? "" : Activity.inAll(elapsed)
            let peek = now.glyph == .live && lanes.isEmpty && now.mark == nil ? Peek.of(session, now: t.date) : nil
            VStack(alignment: .leading, spacing: lanes.count > 1 ? 10 : 4) {
                if lanes.count > 1 { ScreenCards(lanes: lanes, session: session) }
                if let screen {
                    ScreenLine(seen: screen.seen, watch: .of(session.id, screen), still: now.glyph == .still) { line(now, nil, time: time, whole: whole, more: more, mark: now.glyph != .live) }
                } else {
                    HStack(spacing: 8) {
                        if case .picture(let p)? = peek { PeekButton(path: p) }
                        line(now, peek, time: time, whole: whole, more: more)
                    }
                }
                if showDetail {
                    let bg = session.background > 0 ? session.items.filter { $0.meta["background"] == "1" && $0.status == "running" } : []
                    if !bg.isEmpty {
                        // Every agent and command left running: a click shows its whole task and what it has done.
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(bg, id: \.id) { b in BackgroundTaskRow(item: b, session: session, now: t.date) }
                        }
                        .padding(.leading, 18)
                    } else if let d = now.more, !d.isEmpty {
                        Text(d).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                            .padding(.leading, 24)
                    }
                }
            }
        }
        .padding(.top, 2)
        .task(id: session.id) { await ScreenScripts.follow(session) }
    }

    private func line(_ now: Activity.Now, _ peek: Peek.What?, time: String, whole: String, more: Bool, mark: Bool = true) -> some View {
        let hint = more ? (showDetail ? "Click to hide what is behind it" : "Click to show what is behind it") : ""
        return Button { if more { withAnimation(.snappy(duration: 0.15)) { showDetail.toggle() } } } label: {
            HStack(spacing: 8) {
                switch peek {
                case .picture?: EmptyView()          // in front of the line, a button of its own
                case .sheet(let lines)?: PeekMark(what: .sheet(lines)).frame(height: 24)
                case nil: if mark { ActivityGlyph(now: now) }
                }
                LitWords(words: now.words, moving: now.glyph != .still)
                Text(time).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text3).fixedSize()
                if more {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.text3)
                        .rotationEffect(.degrees(showDetail ? 90 : 0))
                }
                if let q = session.queued, !q.isEmpty {
                    Text("a message is queued").font(.caption).foregroundStyle(Theme.text3).lineLimit(1).layoutPriority(-1)
                }
            }
            .frame(minHeight: 24)
        }
        .buttonStyle(PlainLine())
        .focusable(more)
        .help([whole, hint].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityLabel([now.words, time, whole].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint(hint)
    }
}

/// The picture at the head of the line: a click opens it beside the chat. It is a little taller than the line, which stays as
/// high as without it, so nothing on the page moves when one takes the other's place.
private struct PeekButton: View {
    let path: String
    var body: some View {
        Button { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) } label: { PeekMark(what: .picture(path)).frame(height: 24) }
            .buttonStyle(PlainLine())
            .help("What it looks at. Click to open it beside the chat")
            .accessibilityLabel("The picture it looks at")
    }
}

/// The floating pill shown when the transcript isn't following: what the agent is doing, with its small page.
struct JumpPill: View {
    @ObservedObject var session: AgentSession
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if session.state.busy {
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        let now = Activity.describe(session, elapsed: 0, now: t.date)
                        HStack(spacing: 5) {
                            ActivityGlyph(now: now, small: true)
                            Text(Activity.short(now.words)).font(.caption.weight(.medium)).lineLimit(1)
                        }
                    }
                } else {
                    Text("Latest").font(.caption.weight(.medium))
                }
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(hovering ? 0.18 : 0.1)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Back to the end, and keep following")
    }
}

/// The mark for what the agent is doing: its small page, still while it waits for you, or a ring counting down a sleep.
struct ActivityGlyph: View {
    let now: Activity.Now
    var small = false

    var body: some View {
        if now.glyph == .timer {
            CountdownRing(fraction: now.countdown.map { $0.left / max(1, $0.total) } ?? 0, tint: Theme.text2)
        } else if small {
            LiveMark(page: now.page, size: LiveMark.small).frame(height: 14)
        } else {
            LiveMark(page: now.page).frame(height: 24)
        }
    }
}
