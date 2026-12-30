import Foundation

// What an agent, a workflow or a command left running writes down by itself: an agent's own transcript
// (…/<session>/subagents/agent-<id>.jsonl), a workflow's journal (…/subagents/workflows/<run>/journal.jsonl), a command's
// output. Read away from the window's thread, only while a card or a page of it is on the screen, only what is new since the
// last look, every two seconds, and no more once it is over.

/// One agent of a workflow, as its journal tells it.
struct AgentKid: Identifiable, Equatable, Sendable {
    enum State: Int, Sendable { case waiting, working, done, failed, stopped }
    var id: String
    var name: String
    var phase: String
    var state: State
    var began: Date?, ended: Date?
    /// Its answer, as the journal has it (JSON or words).
    var answer: String?
}

struct AgentLook: Sendable {
    /// Its file or folder was there.
    var found = false
    /// It was looked for at least once.
    var looked = false
    var asked: String?
    var rows: [TItem] = []
    var kids: [AgentKid] = []
    var output: String?
}

/// Where the work of a call is written.
enum AgentSource: Hashable, Sendable {
    /// An agent: its number when the tool's answer said it, else the call's; the homes and the CLI's session it is under.
    case agent(id: String?, call: String, session: String?, homes: [String], path: String?)
    case workflow(String)
    case output(String)
}

/// Reads one of them on, from where it was.
final class AgentReader: @unchecked Sendable {
    static let queue = DispatchQueue(label: "agent-files", qos: .utility)
    let source: AgentSource
    // Only on the queue.
    private var file: URL?, at: UInt64 = 0, rest = Data(), look = AgentLook(), builder = ChatRecovery.Builder(stop: [], inheritedBefore: nil)
    private var strangers = Set<String>()

    init(_ s: AgentSource) { source = s }

    /// What there is now; nil when nothing changed since the last look.
    func next() async -> AgentLook? { await withCheckedContinuation { c in Self.queue.async { c.resume(returning: self.read()) } } }

    private func read() -> AgentLook? {
        let first = !look.looked
        look.looked = true
        let new: Bool
        switch source {
        case .agent: new = agent()
        case .workflow(let dir): new = workflow(dir)
        case .output(let p): new = output(p)
        }
        return new || first ? look : nil
    }

    // MARK: an agent

    private func agent() -> Bool {
        if file == nil { file = find() }
        guard let file else { return false }
        look.found = true
        var new = false
        each(of: file) { l in
            guard Self.isTalk(l), var m = JSONText.decode(l) else { return }
            // Every line of an agent's own transcript is marked as beside the chat's: here it is the chat.
            m["isSidechain"] = nil
            let had = builder.rows.count
            _ = builder.take(m)
            new = true
            // What it was asked comes first, and once.
            if look.asked == nil, had == 0, let f = builder.rows.first, f.kind == .user {
                builder.rows.removeAll()
                if let t = Self.asked(f.text) { look.asked = t }
            }
        }
        if new { look.rows = builder.rows.filter { $0.kind != .result } }
        return new
    }

    private static let talk = [Data(#""type":"user""#.utf8), Data(#""type":"assistant""#.utf8)]
    private static func isTalk(_ l: Data) -> Bool { talk.contains { l.range(of: $0) != nil } }

    /// The task without what a workflow puts around it; nil for a message that isn't the task.
    static func asked(_ t: String) -> String? {
        guard t.hasPrefix("[Workflow harness") else { return t.trimmed }
        guard let r = t.range(of: "The computed task text follows:\n") else { return nil }
        return t[r.upperBound...].components(separatedBy: "\n").map { $0.hasPrefix("  ") ? String($0.dropFirst(2)) : $0 }.joined(separator: "\n").trimmed
    }

    private func find() -> URL? {
        guard case .agent(let id, let call, let session, let homes, let path) = source else { return nil }
        let fm = FileManager.default
        if let path, fm.fileExists(atPath: path) { return URL(fileURLWithPath: path).resolvingSymlinksInPath() }
        guard let session else { return nil }
        for home in homes {
            let projects = home + "/projects"
            for d in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
                let dir = "\(projects)/\(d)/\(session)/subagents"
                if let id {
                    let p = "\(dir)/agent-\(id).jsonl"
                    if fm.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
                    continue
                }
                // While it works, only the note beside its transcript says which call began it.
                for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".meta.json") && !strangers.contains(f) {
                    guard let j = JSONText.read(dir + "/" + f) else { continue }
                    if j.s("toolUseId") == call { return URL(fileURLWithPath: dir + "/" + f.dropLast(10) + ".jsonl") }
                    strangers.insert(f)
                }
            }
        }
        return nil
    }

    // MARK: a workflow

    private func workflow(_ dir: String) -> Bool {
        let journal = URL(fileURLWithPath: dir + "/journal.jsonl"), fm = FileManager.default
        guard fm.fileExists(atPath: journal.path) else { return false }
        look.found = true
        var new = false
        func dates(_ id: String) -> (Date?, Date?) {
            let began = (try? fm.attributesOfItem(atPath: "\(dir)/agent-\(id).meta.json"))?[.creationDate] as? Date
            let a = try? fm.attributesOfItem(atPath: "\(dir)/agent-\(id).jsonl")
            return (began ?? a?[.creationDate] as? Date, a?[.modificationDate] as? Date)
        }
        each(of: journal) { l in
            guard let m = JSONText.decode(l), let id = m.s("agentId") else { return }
            new = true
            let at = look.kids.firstIndex { $0.id == id }
            switch m.s("type") {
            case "started":
                guard at == nil else { return }
                let name = m.s("label") ?? "Agent \(look.kids.count + 1)", phase = m.s("phase") ?? ""
                let kid = AgentKid(id: id, name: name, phase: phase, state: .working, began: dates(id).0)
                // One that failed and was begun again keeps its place.
                if let old = look.kids.firstIndex(where: { $0.state == .failed && $0.name == name && $0.phase == phase }) { look.kids[old] = kid } else { look.kids.append(kid) }
            case "result", "failed":
                guard let at else { return }
                look.kids[at].state = m.s("type") == "failed" ? .failed : .done
                look.kids[at].ended = dates(id).1
                if let t = m.s("result") { look.kids[at].answer = t } else if let r = m["result"], !(r is NSNull) { look.kids[at].answer = AgentRun.readable(r) }
            default: break
            }
        }
        return new
    }

    // MARK: a command

    private func output(_ path: String) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        look.found = true
        let end = (try? h.seekToEnd()) ?? 0
        guard end != at || look.output == nil else { return false }
        at = end
        // The end of it is what counts.
        try? h.seek(toOffset: end > 24_000 ? end - 24_000 : 0)
        look.output = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        return true
    }

    /// The whole lines that were added to a file. A piece at a time: they grow to many megabytes.
    private func each(of f: URL, _ take: (Data) -> Void) {
        guard let h = try? FileHandle(forReadingFrom: f) else { return }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd(), end > at else { return }
        try? h.seek(toOffset: at)
        var searched = rest.count, more = true
        while more {
            autoreleasepool {
                guard let d = try? h.read(upToCount: 1 << 20), !d.isEmpty else { more = false; return }
                at += UInt64(d.count)
                rest.append(d)
                let (l, left) = LineProcess.lines(in: rest, from: searched)
                if !l.isEmpty { rest = left }
                searched = rest.count
                l.forEach(take)
            }
        }
    }
}

/// The look at one of them that a card and its page share. It goes on while somebody holds it and the work isn't over.
@MainActor
final class AgentWatch: ObservableObject {
    @Published private(set) var look = AgentLook()
    private let reader: AgentReader
    private var held = 0, live = false
    private var going: Task<Void, Never>?
    static let pace = Duration.seconds(2)

    private static var all: [AgentSource: AgentWatch] = [:]
    static func of(_ s: AgentSource) -> AgentWatch {
        if let w = all[s] { return w }
        // The ones nobody looks at are read again when somebody does.
        if all.count > 24 { all = all.filter { $0.value.held > 0 } }
        let w = AgentWatch(s)
        all[s] = w
        return w
    }

    private init(_ s: AgentSource) { reader = AgentReader(s) }

    func hold(live: Bool) { held += 1; self.live = live; go() }
    func drop() { held -= 1; if held <= 0 { held = 0; going?.cancel(); going = nil } }
    /// It ended, or began again. Its last words can be written a moment later: one more look.
    func turn(live: Bool) { guard live != self.live else { return }; self.live = live; going?.cancel(); going = nil; go(again: !live) }

    private func go(again: Bool = false) {
        guard going == nil, held > 0 else { return }
        going = Task { [weak self] in
            var left = again ? 2 : 1
            while !Task.isCancelled {
                guard let r = self?.reader else { return }
                let l = await r.next()
                guard let self else { return }
                // Kept also when nobody looks any more: the reader has passed these lines and won't give them again.
                if let l { self.look = l }
                guard !Task.isCancelled else { return }
                if !self.live { left -= 1; if left <= 0 { break } }
                try? await Task.sleep(for: Self.pace)
            }
            if !Task.isCancelled { self?.going = nil }
        }
    }
}
