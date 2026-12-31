import Foundation

/// The beginning of a chat that an older build dropped (it kept the newest 1,500 rows), read back from Claude Code's
/// own transcript, which has every message, call and result. Done once per chat, away from the main thread: the rows
/// found become the chat's older rows (ChatFiles.Part).
enum ChatRecovery {
    /// `none`: no transcript has them. `failed`: one that may couldn't be read this time.
    enum Found: Sendable { case rows([TItem]), none, failed }

    /// The rows before `kept` (the ones the app still has), oldest first.
    static func find(before kept: [TItem], transcript id: String, homes: [String], inheritedBefore: Date? = nil) -> Found {
        guard let file = transcript(id, homes: homes) else { return .none }
        guard let got = read(file, until: anchors(kept), inheritedBefore: inheritedBefore) else { return .failed }
        guard got.reached else { return .none }       // not this chat's transcript, or it went on under another id
        let rows = trimmed(got.rows, against: kept)
        return rows.isEmpty ? .none : .rows(rows)
    }

    static func rows(before kept: [TItem], transcript id: String, homes: [String], inheritedBefore: Date? = nil) -> [TItem]? {
        if case .rows(let r) = find(before: kept, transcript: id, homes: homes, inheritedBefore: inheritedBefore) { return r }
        return nil
    }

    /// Puts them away in parts, all or none, and says what they add up to; nil when the disk refused them.
    static func putAway(_ rows: [TItem], _ id: UUID, _ files: ChatFiles) -> Past? {
        var past = Past(), at = 0, list: [ChatFiles.Part] = []
        while at < rows.count {
            let part = Array(rows[at..<min(at + AgentSession.partRows, rows.count)])
            list.append(ChatFiles.Part(past: past, items: part))
            past.add(part)
            at += part.count
        }
        return files.putAway(id, all: list) ? past : nil
    }

    /// The longest copy: a chat moved between accounts left one in each, and only the last one goes on.
    static func transcript(_ id: String, homes: [String]) -> URL? {
        let fm = FileManager.default
        var best: (URL, Int)?
        for home in Set(homes) {
            let projects = home + "/projects"
            for d in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
                let p = projects + "/" + d + "/" + id + ".jsonl"
                guard let size = (try? fm.attributesOfItem(atPath: p))?[.size] as? Int, size > (best?.1 ?? 0) else { continue }
                best = (URL(fileURLWithPath: p), size)
            }
        }
        return best?.0
    }

    /// What names a row in both: the call's id, or the transcript record's.
    static func anchors(_ kept: [TItem]) -> Set<String> {
        var out = Set<String>()
        for it in kept {
            if it.kind == .tool { out.insert(it.id) }
            for k in ["uuid", "msg", "resultUuid"] { if let v = it.meta[k] { out.insert(v) } }
        }
        return out
    }

    private static let wanted = [Data(#""type":"user""#.utf8), Data(#""type":"assistant""#.utf8), Data(#""subtype":"compact_boundary""#.utf8),
                                 // What you sent while it worked is kept as an attachment, not as a message.
                                 Data(#""type":"queued_command""#.utf8)]

    /// The transcript up to the first record the app still has. A piece at a time: the longest are over 200 MB.
    static func read(_ file: URL, until stop: Set<String>, inheritedBefore: Date? = nil) -> (rows: [TItem], reached: Bool)? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var b = Builder(stop: stop, inheritedBefore: inheritedBefore)
        var buffer = Data(), searched = 0, more = true, broke = false
        while more {
            autoreleasepool {
                let read: Data?
                do { read = try h.read(upToCount: 1 << 20) } catch { broke = true; more = false; return }
                guard let d = read, !d.isEmpty else { more = false; return }
                buffer.append(d)
                let (lines, rest) = LineProcess.lines(in: buffer, from: searched)
                if !lines.isEmpty { buffer = rest }
                searched = buffer.count
                for l in lines where wanted.contains(where: { l.range(of: $0) != nil }) {
                    if let m = JSONText.decode(l), !b.take(m) { more = false; return }
                }
            }
        }
        if broke { return nil }
        // A last line with no end to it.
        if !b.reached, !buffer.isEmpty, wanted.contains(where: { buffer.range(of: $0) != nil }), let m = JSONText.decode(buffer) { _ = b.take(m) }
        b.endTurn()
        return (b.rows, b.reached)
    }

    /// The rows the app has before its first one with a name (written by an older build still) can be the newest ones
    /// found: those go, or they would show twice.
    static func trimmed(_ found: [TItem], against kept: [TItem]) -> [TItem] {
        let names = anchors(found.isEmpty ? [] : kept)
        var texts = Set<String>(), unnamed = 0
        for it in kept {
            if it.kind == .tool || it.meta["uuid"].map(names.contains) == true || it.meta["msg"] != nil { break }
            unnamed += 1
            if it.parent == nil, it.kind == .user || it.kind == .assistant { texts.insert(it.text.trimmed) }
        }
        var out = found
        // A fork's transcript can begin later than the rows the fork was given: nothing in it is older than those.
        if let first = kept.first?.at, let i = out.firstIndex(where: { $0.at > first.addingTimeInterval(2) }) { out.removeSubrange(i...) }
        if !texts.isEmpty, let i = out.indices.suffix(unnamed * 3 + 40).first(where: { out[$0].kind != .tool && texts.contains(out[$0].text.trimmed) }) { out.removeSubrange(i...) }
        // It ends with the end of a turn only if the chat goes on with a message of yours.
        if out.last?.kind == .result, let next = kept.first(where: { $0.parent == nil }), next.kind != .user { out.removeLast() }
        return out
    }

    struct Builder {
        let stop: Set<String>
        let inheritedBefore: Date?
        var rows: [TItem] = []
        var reached = false
        private var calls: [String: Int] = [:]
        private var turnAt: Date?
        private let clock: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

        init(stop: Set<String>, inheritedBefore: Date?) { self.stop = stop; self.inheritedBefore = inheritedBefore }

        /// False once a record is one the app still has.
        mutating func take(_ m: JSON) -> Bool {
            guard m.b("isSidechain") != true, m.b("isMeta") != true else { return true }
            let uuid = m.s("uuid"), at = m.s("timestamp").flatMap(clock.date(from:)) ?? rows.last?.at ?? Date.distantPast
            if let uuid, stop.contains(uuid) { reached = true; return false }
            if m.s("subtype") == "compact_boundary" { add(.note("Context compacted"), at, uuid); return true }
            if let a = m.d("attachment"), a.s("type") == "queued_command" {
                guard a.s("commandMode") ?? "prompt" == "prompt", a.b("isMeta") != true else { return true }
                let src = a.s("source_uuid")
                if let src, stop.contains(src) { reached = true; return false }
                let blocks = (a.a("prompt") as? [JSON]) ?? []
                asked(a.s("prompt") ?? blocks.compactMap { $0.s("text") ?? ($0.s("type") == "image" ? "[picture]" : nil) }.joined(separator: "\n\n"), at, src, meanwhile: true)
                return true
            }
            guard let msg = m.d("message") else { return true }
            switch m.s("type") {
            case "assistant":
                for b in (msg.a("content") as? [JSON]) ?? [] {
                    switch b.s("type") {
                    case "text": if let t = b.s("text"), !t.trimmed.isEmpty { add(TItem(kind: .assistant, text: t), at, uuid) }
                    case "thinking": if let t = b.s("thinking"), !t.trimmed.isEmpty { add(TItem(kind: .thinking, text: t), at, uuid) }
                    case "tool_use":
                        guard let id = b.s("id"), calls[id] == nil else { continue }
                        if stop.contains(id) { reached = true; return false }
                        var it = TItem(id: id, kind: .tool)
                        let input = b.d("input") ?? [:]
                        it.toolName = b.s("name") ?? "tool"
                        it.toolInput = JSONText.encode(input, pretty: true)
                        it.status = "done"
                        if it.toolName == "Task" || it.toolName == "Agent" { it.meta["agent"] = input.s("subagent_type") ?? "general-purpose"; it.text = input.s("description") ?? "" }
                        calls[id] = rows.count
                        add(it, at, uuid)
                    default: break
                    }
                }
            case "user":
                if m.b("isCompactSummary") == true { return true }
                if let t = msg.s("content") { asked(t, at, uuid); return true }
                let blocks = (msg.a("content") as? [JSON]) ?? []
                var said: [String] = []
                for b in blocks {
                    switch b.s("type") {
                    case "tool_result":
                        guard let id = b.s("tool_use_id"), let i = calls[id] else { continue }
                        let out = (b.s("content") ?? ((b.a("content") as? [JSON]) ?? []).map { $0.s("text") ?? ($0.s("type") == "image" ? "[picture]" : "") }.joined(separator: "\n"))
                        rows[i].toolOutput = out.clipped(30000)
                        if b.b("is_error") == true { rows[i].isError = true; rows[i].status = "failed" }
                        if let uuid { rows[i].meta["resultUuid"] = uuid }
                    case "text": if let t = b.s("text") { said.append(t) }
                    case "image": said.append("[picture]")
                    default: break
                    }
                }
                if !said.isEmpty { asked(said.joined(separator: "\n\n"), at, uuid) }
            default: break
            }
            return true
        }

        /// A message of yours: not what the CLI writes there for the agent, nor what this app sent it by itself (to go on
        /// after a restart, a limit or a lost network; those have a note in the chat), nor one it sent again.
        private mutating func asked(_ text: String, _ at: Date, _ uuid: String?, meanwhile: Bool = false) {
            // The app's notes to the agent go under your words (Goals, side chats).
            var t = text
            if let r = t.range(of: "\n\n---\n"), ["(From Coworker Code", "You are a side chat"].contains(where: t[r.upperBound...].hasPrefix) { t = String(t[..<r.lowerBound]) }
            let bare = t.trimmed
            guard !bare.isEmpty, !Self.others.contains(where: bare.hasPrefix) else { return }
            if let last = rows.last(where: { $0.kind == .user }), last.text.trimmed == bare, bare.count > 40 || rows.last?.id == last.id { return }
            if !meanwhile { endTurn() }
            var it = TItem(kind: .user, text: t)
            it.meta["msg"] = uuid
            if meanwhile { it.meta["read"] = "1" }
            add(it, at, nil)
            if !meanwhile { turnAt = at }
        }

        /// How texts begin that you didn't write.
        static let others = ["<task-notification", "<system-reminder", "<local-command", "<command-", "[Request interrupted", "(From Coworker Code",
                             "Coworker Code was closed while you were working on this", "Coworker Code was closed while work you had left running", "Your last turn stopped after 10 failed tries", "The Mac went to sleep while you were working",
                             "The Mac went to sleep in the middle of your turn", "The user moved this session to a cloud machine", "Your turn was stopped to move this session",
                             "The account this session ran on can't go on", "This session was on a cloud machine", "The last turn stopped because the account hit its usage limit"]

        mutating func endTurn() {
            guard let last = rows.last, last.kind != .result, last.kind != .user else { return }
            var r = TItem(kind: .result)
            if let turnAt { r.meta["duration"] = String(format: "%.0f", last.at.timeIntervalSince(turnAt)) }
            add(r, last.at, nil)
        }

        private mutating func add(_ item: TItem, _ at: Date, _ uuid: String?) {
            var it = item
            it.at = at
            if let uuid { it.meta["uuid"] = uuid }
            if let inheritedBefore, at < inheritedBefore { it.meta["inherited"] = "1" }
            rows.append(it)
        }
    }
}
