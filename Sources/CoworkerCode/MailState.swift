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

    /// Yours, and it goes out by itself at its hour.
    static func waits(_ status: String?) -> Bool { ["schedul", "queue", "planned", "προγραμματ"].contains { (status ?? "").lowercased().contains($0) } }

    /// What Send says to the agent. What you changed in the draft goes with it, word for word; whom it goes to now is said first, so
    /// it never goes to the address that stood there.
    static func request(_ ref: ArtifactRef, _ edit: MailEdit = MailEdit()) -> String {
        guard edit.changed else { return start(ref) + (addresses(ref).first.map { " to " + $0 } ?? "") + " now." }
        var rest = edit, out = start(ref)
        if let to = edit.to {
            out += " now, to " + to + (addresses(ref).isEmpty ? "." : " instead of " + addresses(ref).joined(separator: ", ") + ".")
            rest.to = nil
        } else { out += (addresses(ref).first.map { " to " + $0 } ?? "") + " now." }
        return out + (rest.changed ? "\n\nI changed it here, so put exactly this into it before it goes out:\n" + rest.said : "")
    }
    private static func start(_ ref: ArtifactRef) -> String { "Send the email draft “\(subject(ref))”" }

    /// Your answer to an email that came in: with your words, or only what it should say.
    static func answer(_ ref: ArtifactRef, _ text: String, all: Bool = false) -> String {
        (all ? "Reply to everybody on the email " : "Reply to the email ") + about(ref) + " now, with exactly this text:\n\n" + text
    }
    static func draftAnswer(_ ref: ArtifactRef, _ text: String, all: Bool = false) -> String {
        (all ? "Draft a reply to everybody on the email " : "Draft a reply to the email ") + about(ref) + " and show it to me, don't send it yet." + (text.isEmpty ? "" : " It should say:\n\n" + text)
    }
    private static func about(_ ref: ArtifactRef) -> String { "“\(subject(ref))” from \((ref.options["from"] ?? "").trimmingCharacters(in: .whitespaces))" }

    /// What became of your answer to an email that came in.
    enum Answer: Equatable { case none, asked, drafted, sent }

    static func answered(_ ref: ArtifactRef, later: [(mine: Bool, text: String)]) -> Answer {
        var out = Answer.none
        let starts = [answer(ref, ""), answer(ref, "", all: true), draftAnswer(ref, ""), draftAnswer(ref, "", all: true)].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let from = MailPerson(ref.options["from"] ?? "").address.lowercased(), topic = MailWords.topic(subject(ref))
        for row in later {
            if row.mine {
                let t = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if starts.contains(where: { t.hasPrefix($0) }) { out = .asked }
            } else if row.text.contains("<artifact"), row.text.contains("email") {
                for r in Artifacts.split(row.text).refs where r.widget == .email && MailWords.topic(subject(r)) == topic && addresses(r).contains(from) {
                    switch MailState(status: r.options["status"]) {
                    case .sent: out = .sent
                    case .draft: out = .drafted
                    default: break
                    }
                }
            }
        }
        return out
    }
    @MainActor static func answered(_ ref: ArtifactRef, in chat: UUID?, item: String?) -> Answer { rows(ref, in: chat, item: item).map { answered(ref, later: $0) } ?? .none }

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
        guard said == .draft, let later = rows(ref, in: chat, item: item) else { return said }
        return of(ref, later: later)
    }

    /// What was said in its chat below the reply that shows it; nil when that is nowhere.
    @MainActor private static func rows(_ ref: ArtifactRef, in chat: UUID?, item: String?) -> [(mine: Bool, text: String)]? {
        guard let s = ArtifactWidgets.owner(of: ref, in: chat, fallback: false),
              let at = s.items.lastIndex(where: { $0.id == item }) ?? s.items.lastIndex(where: { $0.kind == .assistant && $0.text.contains(ref.source) }) else { return nil }
        return s.items[(at + 1)...].filter { ($0.kind == .user || $0.kind == .assistant) && $0.parent == nil }.map { ($0.kind == .user, $0.text) }
    }

    /// Two people can get an email with the same subject: a request that names an address is for that one.
    private static func asks(_ text: String, for ref: ArtifactRef) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix(start(ref) + " now.") || t.hasPrefix(request(ref)) { return true }
        let line = t.components(separatedBy: "\n")[0], was = addresses(ref)
        return line.hasPrefix(start(ref) + " now, to ") && (was.isEmpty || line.hasSuffix(" instead of " + was.joined(separator: ", ") + "."))
    }

    /// The same email: its subject and somebody it goes to, or, with a new subject, the same draft in the mailbox.
    static func same(_ a: ArtifactRef, _ b: ArtifactRef) -> Bool {
        if let u = a.options["url"], u == b.options["url"], u.range(of: #"[A-Za-z0-9_-]{14,}$"#, options: .regularExpression) != nil { return true }
        guard subject(a).lowercased() == subject(b).lowercased() else { return false }
        let x = Set(addresses(a)), y = Set(addresses(b))
        return x.isEmpty || y.isEmpty || !x.isDisjoint(with: y)
    }

    private static func subject(_ ref: ArtifactRef) -> String { ref.options["subject"]?.trimmingCharacters(in: .whitespaces) ?? "" }
    private static func addresses(_ ref: ArtifactRef) -> [String] { MailPerson.list(ref.options["to"]).map { MailPerson($0).address.lowercased() } }
}
