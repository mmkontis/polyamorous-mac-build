import SwiftUI

/// Next steps for a folder, written by a small model from what happened there lately: the recent sessions (what was
/// asked, how far each got) and the repo's recent commits and uncommitted files. Shown on an empty session.
struct ProactiveSuggestion: Codable, Hashable {
    var title: String       // a few words, shown on the card
    var detail: String      // why now, one short line
    var prompt: String      // what a click puts in the composer
}

@MainActor
final class SuggestionStore: ObservableObject {
    static let shared = SuggestionStore()

    struct Entry: Codable {
        var at: Date
        var key: String
        var items: [ProactiveSuggestion]
    }

    @Published private(set) var entries: [String: Entry] = [:]
    @Published private(set) var loading: Set<String> = []
    private let file = Paths.support.appendingPathComponent("suggestions.json")
    static let model = "claude-haiku-5-5"

    init() {
        if let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    func items(for cwd: String) -> [ProactiveSuggestion] { entries[cwd]?.items ?? [] }

    /// Writes new suggestions when the folder's sessions changed since the last ones (at most every 20 minutes), or
    /// when they are over 6 hours old.
    func refreshIfNeeded(cwd: String, sessions: [AgentSession], force: Bool = false) {
        // Pictures of the look are taken without asking a model.
        guard !loading.contains(cwd), !LookShots.offline else { return }
        let recent = Self.recent(cwd: cwd, sessions)
        let key = recent.map { "\($0.id.uuidString):\(Int($0.updated.timeIntervalSince1970))" }.joined(separator: ",")
        if !force, let e = entries[cwd] {
            let age = Date().timeIntervalSince(e.at)
            if e.key == key && age < 6 * 3600 { return }
            if age < 20 * 60 { return }
        }
        loading.insert(cwd)
        let context = Self.sessionContext(recent)
        Task {
            let git = await Self.gitContext(cwd)
            let items = await Self.generate(cwd: cwd, sessions: context, git: git)
            loading.remove(cwd)
            guard let items, !items.isEmpty else { return }
            entries[cwd] = Entry(at: Date(), key: key, items: items)
            save()
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: file, options: .atomic) }
    }

    /// Made-up steps, for the pictures of the look.
    func demo(_ items: [ProactiveSuggestion], for cwd: String) { entries[cwd] = Entry(at: Date(), key: "demo", items: items) }

    /// The folder's latest sessions that have something in them (not side chats or fan-out runs). Nor one that something
    /// outside started: a suggestion is a message in your name, and there strangers wrote some of the words.
    static func recent(cwd: String, _ all: [AgentSession]) -> [AgentSession] {
        all.filter { ($0.cwd == cwd || $0.cwd.hasPrefix(cwd + "/")) && !$0.side && $0.kind != .fan
                     && $0.outline.asks > 0 && $0.config.outside == nil }
            .sorted { $0.updated > $1.updated }
            .prefix(8).map { $0 }
    }

    static func sessionContext(_ list: [AgentSession]) -> String {
        list.map { s in
            let rows = s.outline.recent
            let asked = s.outline.firstAsk.trimmed.clipped(240)
            let last = rows.last { $0.kind == .user }?.text.trimmed.clipped(200) ?? ""
            let answer = rows.last { $0.kind == .assistant }?.text.trimmed.clipped(360) ?? ""
            let state: String = s.state.busy ? "running now" : (rows.last?.kind == .error ? "ended with an error" : "idle")
            var lines = ["- \"\(s.title)\" (\(Dates.ago(s.updated)), \(state))", "  First asked: \(asked)"]
            if last != asked { lines.append("  Last asked: \(last)") }
            if !answer.isEmpty { lines.append("  Last answer: \(answer)") }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    static func gitContext(_ cwd: String) async -> String {
        guard await Git.root(of: cwd) != nil else { return "" }
        async let log = Git.run(["log", "-10", "--pretty=%s (%cr)"], in: cwd, timeout: 10)
        async let status = Git.run(["status", "--short", "--", "."], in: cwd, timeout: 10)
        async let branch = Git.run(["branch", "--show-current"], in: cwd, timeout: 10)
        let (l, st, b) = await (log, status, branch)
        let changed = st.out.split(separator: "\n").prefix(15).joined(separator: "\n")
        return "Branch: \(b.out.trimmed)\nRecent commits:\n\(l.out.trimmed)\nUncommitted files:\n\(changed.isEmpty ? "(none)" : changed)"
    }

    static func prompt(cwd: String, sessions: String, git: String) -> String {
        """
        You suggest what a developer should do next in a project, from what they worked on lately. \
        Folder: \(Paths.tilde(cwd)).

        Recent sessions with their coding agent (newest first):
        \(sessions.isEmpty ? "(none yet)" : sessions)

        \(git.isEmpty ? "Not a git repository." : git)

        Write exactly 3 next steps they are likely to want now: finish or check unfinished work, test or ship what \
        changed, fix what failed, or the natural next feature. Be specific to this project, never generic. \
        Answer with only a JSON array, no prose and no code fence: \
        [{"title": "3 to 6 words", "detail": "why now, under 12 words", "prompt": "the full request to the agent, 1 to 3 sentences"}]
        """
    }

    /// One tool-less, unsaved `claude -p` call on the account routing would pick.
    static func generate(cwd: String, sessions: String, git: String) async -> [ProactiveSuggestion]? {
        guard let pick = Router.pick(.claude), pick.account.host == nil else { return nil }
        guard let l = Launcher.words(pick.account, prompt(cwd: cwd, sessions: sessions, git: git), model: model) else { return nil }
        let r = await Shell.run(l, timeout: 90)
        guard r.ok else { return nil }
        return parse(r.out)
    }

    nonisolated static func parse(_ out: String) -> [ProactiveSuggestion]? {
        guard let a = out.firstIndex(of: "["), let b = out.lastIndex(of: "]"), a < b,
              let data = String(out[a...b]).data(using: .utf8),
              let list = try? JSONDecoder().decode([ProactiveSuggestion].self, from: data) else { return nil }
        let clean = list.filter { !$0.title.trimmed.isEmpty && !$0.prompt.trimmed.isEmpty }.prefix(3)
        return clean.isEmpty ? nil : Array(clean)
    }
}

extension Launcher {
    /// One answer in words: no tools, nothing saved, and an "@" with a path in what it is given opens no file.
    static func words(_ a: Account, _ prompt: String, model: String) -> Launch? {
        let args = ["-p", prompt, "--model", model, "--output-format", "text", "--tools", "", "--no-session-persistence", "--strict-mcp-config"]
        guard var l = claude(a, args, cwd: NSTemporaryDirectory()) else { return nil }
        l.env["CLAUDE_CODE_DISABLE_FILE_MENTIONS"] = "1"
        return l
    }
}
