import Foundation

// The chats beside a chat: its side chats, sub-chats and forks, and for one of those the chat it was asked on and the others there.
// A chat hears of them in two ways. What matters to its work the other one writes there itself (send_message, SubSessions.swift).
// The rest goes along with the next message there, in a few lines: no turn starts for it.

@MainActor
enum Beside {
    /// In the order of what happened there last. No fan-out runs, no drafts.
    private static func under(_ s: AgentSession) -> [AgentSession] {
        AppModel.shared.sessions.children(of: s).filter { $0.kind != .fan && !$0.isDraft && $0.archivedAt == nil }.sorted { $0.updated > $1.updated }
    }

    static func kind(_ s: AgentSession) -> String {
        s.side ? "side chat" : s.startedByAgent ? "sub-session" : s.kind == .fork ? "fork" : "sub-chat the user started"
    }

    // MARK: list_sessions

    static func list(_ s: AgentSession, most: Int = 20, status: (AgentSession) -> SubStatus) -> String {
        func lines(_ all: [AgentSession]) -> [String] {
            all.prefix(most).map { k in
                let st = status(k)
                return "- \(kind(k)) “\(k.asked.clipped(80))” [\(k.id.uuidString)] · \(st.model) · \(st.state): \(st.status.clipped(200))"
            } + (all.count > most ? ["- and \(all.count - most) older ones"] : [])
        }
        var out: [String] = []
        // Strangers' words start its runs: it hears only of what it started itself.
        let outside = s.config.outside != nil, own = under(s).filter { !outside || $0.startedByAgent }
        if !own.isEmpty { out += ["Under this chat:"] + lines(own) }
        if !outside, let p = AppModel.shared.sessions.session(s.parentId) {
            let st = status(p), rest = under(p).filter { $0.id != s.id }
            out += ["The main chat this one belongs to (send_message with the id main):",
                    "- “\(p.title.clipped(80))” [\(p.id.uuidString)] · \(st.model) · \(st.state): \(st.status.clipped(200))"]
            if !rest.isEmpty { out += ["Others under that chat (send_message reaches them by id):"] + lines(rest) }
        }
        return out.isEmpty ? "No chats belong to this one: no sub-sessions, no side chats." : out.joined(separator: "\n")
    }

    // MARK: with the next message

    /// What was asked and answered beside `s` since it last heard of it, once. Sub-sessions its agent started report by themselves.
    /// `with`: the message it goes along with, which can come from one of them.
    static func news(_ s: AgentSession, with text: String = "", now: Date = Date(), most: Int = 3) -> String? {
        guard s.config.outside == nil, !text.hasPrefix("/") else { return nil }
        let since = s.asidesTold
        s.asidesTold = max(since, now)
        func own(_ k: AgentSession, _ kind: TItem.Kind) -> TItem? { k.lastRow { $0.kind == kind && $0.parent == nil && $0.meta["inherited"] != "1" && (kind == .result || !$0.text.trimmed.isEmpty) } }
        let fresh = under(s).filter { k in
            guard !k.startedByAgent, !text.contains("“\(k.asked.clipped(60))” (its agent wrote this") else { return false }
            return k.state.busy ? k.lastAsked > since : (own(k, .result)?.at ?? .distantPast) > since
        }
        guard !fresh.isEmpty else { return nil }
        func short(_ t: String, _ n: Int) -> String { t.replacingOccurrences(of: "\n", with: " ").trimmed.clipped(n) }
        let lines = fresh.prefix(most).map { k -> String in
            let asked = own(k, .user).map { short($0.text, 160) } ?? "", said = k.state.busy ? nil : own(k, .assistant).map { short(AnswerFooter.plainReply($0.text), 240) }
            return "- \(kind(k)) [\(k.id.uuidString)]: asked “\(asked)”, " + (said.map { "answered “\($0)”" } ?? "still at work")
        }
        return "(From Coworker Code, not from the user: what went on in the chats beside this one since your last message. Use it where it touches your work, "
            + "otherwise don't mention it. get_session with the id gives the whole last answer.)\n" + lines.joined(separator: "\n")
            + (fresh.count > most ? "\n- and \(fresh.count - most) more: list_sessions" : "")
    }
}
