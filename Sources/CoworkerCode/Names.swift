import Foundation

/// Short session names: 1 to 3 words ("Pharos email", "Jobs triggers"), written by a small model from the first
/// message, instead of the first 60 characters of it. A session the user renamed keeps its name, and so does a job's
/// thread (it carries the job's name). Sessions saved before this get named in batches when the app opens.
@MainActor
final class SessionNamer {
    static let shared = SessionNamer()
    static let model = "claude-haiku-5-5"
    nonisolated static let maxWords = 3

    private var inFlight: Set<UUID> = []
    /// How often the model was asked for a chat's name since the app opened: one that never says what it is about isn't asked for with
    /// every message.
    private var tries: [UUID: Int] = [:]
    static let mostTries = 3
    private var backfilling = false

    /// The first thing typed in the session itself (not the part a fork inherited).
    static func firstAsk(_ s: AgentSession) -> String? {
        let t = s.outline.firstOwnAsk
        return t.isEmpty ? nil : t
    }

    /// What came after its first message, for one that doesn't say what the chat is about: its goal, else the last thing you wrote.
    static func later(_ s: AgentSession) -> String? {
        let t = (s.goal?.text ?? s.lastRow { $0.kind == .user && $0.parent == nil && $0.meta["inherited"] != "1" }?.text ?? "").trimmed
        return t.isEmpty || t == firstAsk(s) ? nil : t
    }

    /// No name was written yet, or only a word that says so.
    static func unnamed(_ s: AgentSession) -> Bool { s.titleBy == nil || s.titleBy == "ai" && saysNothing(s.title) }

    /// Not renamed by the user, not named yet, has something typed, listed in the sidebar, not a job's thread.
    static func wants(_ s: AgentSession) -> Bool {
        // " · " marks the old one-session-per-run job titles ("Unsubscribe sweep · 09:00") and fan-out runs.
        guard unnamed(s), !s.side, s.kind != .fan, !s.title.contains(" · "), firstAsk(s) != nil else { return false }
        return !AppModel.shared.jobs.jobs.contains { $0.lastSession == s.id }
    }

    /// A short title an agent gave (start_session "Branding") is kept as it is.
    static func alreadyShort(_ s: AgentSession) -> Bool {
        guard let ask = firstAsk(s), !saysNothing(s.title) else { return false }
        return words(s.title) <= maxWords && s.title != SessionStore.titleFrom(ask)
    }

    nonisolated static func words(_ t: String) -> Int { t.split(whereSeparator: { $0 == " " || $0 == "\n" }).count }

    /// Checks take the chat here: no model is asked for its name.
    static var hook: ((AgentSession) -> Void)?

    /// Names one session now (after its first message).
    func nameSoon(_ s: AgentSession) {
        guard Self.wants(s), !inFlight.contains(s.id), tries[s.id, default: 0] < Self.mostTries else { return }
        if let hook = Self.hook { hook(s); return }
        if Self.alreadyShort(s) { s.titleBy = "ai"; return }
        inFlight.insert(s.id)
        Task {
            let knew = Self.later(s)
            await run([s])
            // Its first message said nothing, and its goal came while the model was asked.
            if Self.wants(s), let now = Self.later(s), now != knew { await run([s]) }
            inFlight.remove(s.id)
        }
    }

    /// Names every saved session that has no short name yet, newest first, 30 to a call.
    func backfill(_ all: [AgentSession]) {
        guard !backfilling else { return }
        var list: [AgentSession] = []
        for s in all.sorted(by: { $0.updated > $1.updated }) where Self.wants(s) && !inFlight.contains(s.id) {
            if Self.alreadyShort(s) { s.titleBy = "ai" } else { list.append(s) }
        }
        guard !list.isEmpty else { return }
        backfilling = true
        list.forEach { inFlight.insert($0.id) }
        Task {
            var i = 0
            while i < list.count {
                await run(Array(list[i..<min(i + 30, list.count)]))
                i += 30
            }
            list.forEach { inFlight.remove($0.id) }
            backfilling = false
        }
    }

    private func run(_ batch: [AgentSession]) async {
        let rows = batch.enumerated().map { (String($0.offset + 1), Self.firstAsk($0.element) ?? "", Self.saysNothing($0.element.title) ? "" : $0.element.title) }
        var later: [String: String] = [:]
        for (i, s) in batch.enumerated() { tries[s.id, default: 0] += 1; later[String(i + 1)] = Self.later(s) }
        var names = await Self.generate(rows, later)
        if names == nil { try? await Task.sleep(nanoseconds: 3_000_000_000); names = await Self.generate(rows, later) }
        for (i, s) in batch.enumerated() {
            // The user may have renamed it while the model was writing.
            guard Self.unnamed(s) else { continue }
            if let n = names?[String(i + 1)].flatMap(Self.clean) { s.title = n; s.titleBy = "ai" }
            else if names == nil, s.titleBy == nil, let ask = Self.firstAsk(s) { s.title = Self.fallback(ask); s.titleBy = "ai" }
            // Still no name: the beginning of its first message says more than "Untitled".
            else if names != nil, s.titleBy != nil, let ask = Self.firstAsk(s) { s.title = SessionStore.titleFrom(ask); s.titleBy = nil }
        }
        AppModel.shared.sessions.save()
    }

    nonisolated static func prompt(_ rows: [(id: String, ask: String, title: String)], later: [String: String] = [:]) -> String {
        let list = rows.map { r -> String in
            var o: [String: String] = ["id": r.id, "first_message": r.ask.clipped(320), "current_title": r.title.clipped(80)]
            if let l = later[r.id] { o["later"] = l.clipped(320) }
            let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
            return String(decoding: d, as: UTF8.self)
        }.joined(separator: "\n")
        return """
        Name each chat between a developer and their coding agent in 1 to 3 words, like a short folder name: the topic \
        only. No verbs like Check, Fix, Research or Create, no "I want", no punctuation, no quotes, no emoji. Keep product \
        and proper names as written (MAI Transcribe, Cloudflare, Pharos, HEAD 1, THE-36). Write it in the language the \
        message is in. Good names: Pharos email, Jobs triggers, MAI Transcribe, Cloudflare deploy, HEAD 1 Modal, Partner \
        Center, Branding. "later" is the chat's goal or its last message: use it when the first message doesn't say what the chat is \
        about. When neither does (a link, a picture, a few unclear words), answer with an empty string for that chat, never with \
        a word like Untitled or Unclear.

        Chats, one JSON object per line:
        \(list)

        Answer with only a JSON object mapping each id to its name, for example {"1": "Pharos email", "2": "Branding"}.
        """
    }

    /// One tool-less, unsaved `claude -p` call on the account routing would pick.
    static func generate(_ rows: [(String, String, String)], _ later: [String: String] = [:]) async -> [String: String]? {
        guard let pick = Router.pick(.claude), pick.account.host == nil else { return nil }
        guard let l = Launcher.words(pick.account, prompt(rows.map { (id: $0.0, ask: $0.1, title: $0.2) }, later: later), model: model) else { return nil }
        let r = await Shell.run(l, timeout: 120)
        guard r.ok else { return nil }
        return parse(r.out)
    }

    nonisolated static func parse(_ out: String) -> [String: String]? {
        guard let a = out.firstIndex(of: "{"), let b = out.lastIndex(of: "}"), a < b,
              let data = String(out[a...b]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var m: [String: String] = [:]
        for (k, v) in obj { if let s = v as? String { m[k] = s } }
        return m.isEmpty ? nil : m
    }

    /// The model's answer made safe: no quotes or end punctuation, at most 3 words and 32 characters.
    nonisolated static func clean(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*#.:;,!?"))
        t = t.replacingOccurrences(of: "\n", with: " ")
        let w = t.split(separator: " ").prefix(maxWords).joined(separator: " ")
        let out = String(w.prefix(32)).trimmingCharacters(in: .whitespaces)
        return out.isEmpty || saysNothing(out) ? nil : out
    }

    /// Words a model writes where it has no name. Taken for one, they named a chat for good: "Untitled", "Unclear input", "Image"
    /// (26 Dec 2026).
    nonisolated static func saysNothing(_ name: String) -> Bool {
        let w = name.lowercased().split { !$0.isLetter }.map(String.init)
        guard let first = w.first else { return false }
        return ["untitled", "unnamed", "unclear", "garbled"].contains(first) || nothing.contains(w.joined(separator: " "))
    }
    private nonisolated static let nothing: Set<String> = [
        "image", "picture", "photo", "link", "text", "message", "chat", "session", "unknown", "continuation", "new chat", "new session", "new sub session", "sub session", "no title", "no topic", "no name",
        "unknown topic", "unknown input", "unknown request", "session continuation", "chat continuation", "continued session", "continued chat",
    ]

    private nonisolated static let filler: Set<String> = [
        "i", "want", "you", "to", "can", "could", "please", "also", "so", "ok", "okay", "hey", "now", "and", "the", "a", "an",
        "check", "do", "make", "let's", "lets", "we", "need", "should", "would", "like", "if", "via", "my", "on", "in", "of",
        "for", "with", "some", "start", "doing", "is", "are", "it", "this", "that", "what", "how", "why", "me", "go", "try",
        "research", "possible", "create", "new", "have", "has", "been", "be", "just", "maybe", "tell", "give", "show", "add",
    ]

    /// Without a model (no Claude account free): the first 3 words that aren't filler, the first one capitalized.
    nonisolated static func fallback(_ text: String) -> String {
        // The first typed line in full (titleFrom cuts at 60 characters, mid-word).
        let first = text.split(separator: "\n").map(String.init)
            .first { let l = $0.trimmingCharacters(in: .whitespaces); return !l.isEmpty && !l.hasPrefix(">") } ?? SessionStore.titleFrom(text)
        let tokens = first.split(whereSeparator: { $0 == " " || $0 == "\n" }).map {
            String($0).trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-")))
        }.filter { !$0.isEmpty }
        var keep = tokens.filter { !filler.contains($0.lowercased()) }.prefix(maxWords).map { $0 }
        if keep.isEmpty { keep = Array(tokens.prefix(maxWords)) }
        guard var s = keep.joined(separator: " ").nonEmptyOrNil else { return first.clipped(32) }
        s = s.prefix(1).uppercased() + s.dropFirst()
        return String(s.prefix(32))
    }
}

private extension String {
    var nonEmptyOrNil: String? { isEmpty ? nil : self }
}
