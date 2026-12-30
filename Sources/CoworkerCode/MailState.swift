import Foundation

/// Where an email that is shown in a chat stands. Send is only for one that still waits to go out: a mail that had come in and one that
/// was sent already had the button too, and the agent was asked to send them once more (30 Dec 2026).
enum MailState: Equatable {
    /// Yours to send or change. It is the only one with Send.
    case draft
    /// You pressed Send, and the agent has it.
    case asked
    case sent
    /// The same email stands further down in the chat, written anew.
    case changed
    /// One that came in, or that waits for its hour.
    case other

    /// What the tag says. An agent that says nothing has drafted it.
    init(status: String?) {
        let s = (status ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func has(_ words: [String]) -> Bool { words.contains { s.contains($0) } }
        if s.isEmpty || has(["not sent", "unsent", "not yet", "to be sent", "δεν στάλθηκε"]) { self = .draft }
        else if has(["sent", "delivered", "στάλθηκε", "απεσταλμένο"]) { self = .sent }
        else if has(["draft", "ready", "to send", "πρόχειρο"]) { self = .draft }
        else { self = .other }
    }

    /// What Send says to the agent.
    static func request(_ ref: ArtifactRef) -> String {
        "Send the email draft “\(subject(ref))”" + (addresses(ref).first.map { " to " + $0 } ?? "") + " now."
    }

    /// Where it stands by all that was said after it. `later`: the chat's rows below it, yours and the agent's.
    static func of(_ ref: ArtifactRef, later: [(mine: Bool, text: String)]) -> MailState {
        var state = MailState(status: ref.options["status"])
        guard state == .draft else { return state }
        for row in later {
            if row.mine {
                if state == .draft, asks(row.text, for: ref) { state = .asked }
            } else if row.text.contains("<artifact"), row.text.contains("email") {
                for r in Artifacts.split(row.text).refs where r.widget == .email && same(ref, r) {
                    switch MailState(status: r.options["status"]) {
                    case .sent: return .sent
                    case .draft: state = .changed
                    default: break
                    }
                }
            }
        }
        return state
    }

    /// The same in the chat it stands in, below the reply that shows it.
    @MainActor static func of(_ ref: ArtifactRef, in chat: UUID?, item: String?) -> MailState {
        let said = MailState(status: ref.options["status"])
        guard said == .draft, let s = ArtifactWidgets.owner(of: ref, in: chat, fallback: false),
              let at = s.items.lastIndex(where: { $0.id == item }) ?? s.items.lastIndex(where: { $0.kind == .assistant && $0.text.contains(ref.source) }) else { return said }
        return of(ref, later: s.items[(at + 1)...].filter { ($0.kind == .user || $0.kind == .assistant) && $0.parent == nil }.map { ($0.kind == .user, $0.text) })
    }

    /// Two people can get an email with the same subject: a request that names an address is for that one.
    private static func asks(_ text: String, for ref: ArtifactRef) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines), start = "Send the email draft “\(subject(ref))”"
        return t.hasPrefix(start + " now.") || t.hasPrefix(request(ref))
    }

    /// The same email: its subject and somebody it goes to, or, with a new subject, the same draft in the mailbox.
    static func same(_ a: ArtifactRef, _ b: ArtifactRef) -> Bool {
        if let u = a.options["url"], u == b.options["url"], u.range(of: #"[A-Za-z0-9_-]{14,}$"#, options: .regularExpression) != nil { return true }
        guard subject(a).lowercased() == subject(b).lowercased() else { return false }
        let x = Set(addresses(a)), y = Set(addresses(b))
        return x.isEmpty || y.isEmpty || !x.isDisjoint(with: y)
    }

    private static func subject(_ ref: ArtifactRef) -> String { ref.options["subject"]?.trimmingCharacters(in: .whitespaces) ?? "" }
    private static func addresses(_ ref: ArtifactRef) -> [String] {
        EmailWidget.addresses(ref.options["to"]).map { a in
            guard let i = a.lastIndex(of: "<"), let j = a.lastIndex(of: ">"), i < j else { return a.lowercased() }
            return String(a[a.index(after: i)..<j]).lowercased()
        }
    }
}
