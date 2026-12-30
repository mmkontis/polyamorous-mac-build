import Foundation

/// Where a copy of a working Claude chat starts. Claude Code writes a reply into its transcript only once all of it is there, but the
/// chat shows each part as it comes: a sub-chat or side chat started meanwhile was told to begin at a message no transcript had, and
/// answered every message with "error during execution" ("Lip sync tutor", 25 Dec 2026).
struct ForkStart: Equatable {
    var at: String?         // --resume-session-at; nil: the transcript's end
    var missed: String?     // what the chat shows after that point, for the agent to read with its first message
}

extension SessionStore {
    /// Looked up when the copy's first CLI starts: by then the transcript often has that point, here or in the folder of the account
    /// the chat it came from works on. Else the newest point that was written.
    func forkStart(_ s: AgentSession) async -> ForkStart {
        var start = await forkFrom(s)
        let new = Set(s.onItsWay.flatMap(\.rows))
        start.missed = [start.missed, Self.unheard(s.items.filter { !new.contains($0.id) })].compactMap { $0 }.joined()
        if start.missed?.isEmpty == true { start.missed = nil }
        return start
    }

    /// What you wrote in a copy whose agent never started: no transcript has it.
    static func unheard(_ items: [TItem]) -> String? {
        let mine = items.filter { $0.kind == .user && $0.parent == nil && $0.meta["inherited"] != "1" && !$0.text.trimmed.isEmpty }.map(\.text)
        return mine.isEmpty ? nil : "(From Coworker Code: the user wrote this here before, and it never reached you:)\n" + mine.joined(separator: "\n\n").clipped(12000) + "\n\n---\n"
    }

    private func forkFrom(_ s: AgentSession) async -> ForkStart {
        guard s.provider == .claude, let id = s.forkFrom, let at = s.resumeAt, let a = AppModel.shared.accounts.account(s.accountId), a.host == nil,
              let here = Self.claudeTranscript(id, home: a.home, cwd: s.cwd) else { return ForkStart(at: s.resumeAt) }
        var known = await Self.points(here)
        if known.contains(at) { return ForkStart(at: at) }
        for o in AppModel.shared.accounts.accounts where o.provider == .claude && o.host == nil && o.id != a.id {
            guard let there = Self.claudeTranscript(id, home: o.home, cwd: s.cwd), Self.size(there) > Self.size(here), await Self.points(there).contains(at) else { continue }
            guard await copyClaudeTranscript(sessionId: id, from: o.id, to: a.id, toCwd: s.cwd, fromCwd: s.cwd), let now = Self.claudeTranscript(id, home: a.home, cwd: s.cwd) else { continue }
            known = await Self.points(now)
            if known.contains(at) { return ForkStart(at: at) }
        }
        return Self.forkStart(s.items.filter { $0.meta["inherited"] == "1" }, known: known)
    }

    static func forkStart(_ items: [TItem], known: Set<String>) -> ForkStart {
        for i in items.indices.reversed() {
            guard let u = claudeForkPoint([items[i]]), known.contains(u) else { continue }
            return ForkStart(at: u, missed: missed(items[(i + 1)...]))
        }
        return ForkStart()
    }

    private static func missed(_ rows: ArraySlice<TItem>) -> String? {
        let lines: [String] = rows.filter { $0.parent == nil }.compactMap { it in
            switch it.kind {
            case .user: return "User: " + it.text
            case .assistant: return it.text.trimmed.isEmpty ? nil : "You: " + it.text
            case .tool: return "You used \(it.toolName ?? "a tool"): \((it.toolInput ?? "").clipped(600))" + ((it.toolOutput ?? "").isEmpty ? "" : "\nIt gave: \((it.toolOutput ?? "").clipped(600))")
            default: return nil
            }
        }
        guard !lines.isEmpty else { return nil }
        return "(From Coworker Code: this chat was copied in the middle of a reply. This came after the last message above:)\n" + lines.joined(separator: "\n").clipped(12000) + "\n\n---\n"
    }

    nonisolated private static func size(_ path: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }

    /// The ids of the messages in a transcript. One can be 100 MB: read off the main thread.
    nonisolated static func points(_ path: String) async -> Set<String> { await Task.detached(priority: .userInitiated) { ids(path) }.value }

    nonisolated static func ids(_ path: String) -> Set<String> {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return [] }
        return Transcripts.ids(d)
    }
}
