import Foundation

/// A chat taken back before it is in the cloud (31 Dec 2026). Getting there takes seconds, or minutes when a lot is copied, and all that
/// time the button did nothing: "Keep on this Mac" only took the mark away, and the chat went all the same.
///
/// - While the machine is made ready the chat works on here. Taken back, its pick is over: what is being copied for it alone stops
///   with the next piece, and nothing of the chat was touched.
/// - Once it was stopped here to go, it goes on here at once, or, when its run has just begun there, as with Bring Back.
extension CloudHandoff {
    struct TakenBack: LocalizedError { var errorDescription: String? { "you kept it here" } }

    static let preparing = "Getting the cloud ready"

    /// Its agent has read nothing yet, so there is no conversation to move.
    static func notBegun(_ s: AgentSession) -> Bool { s.engineId == nil || s.unbegun }

    /// These are being made ready now, for this pick.
    func begin(_ chats: [AgentSession]) -> UUID {
        let round = UUID()
        for s in chats { rounds[s.id] = round }
        asking.formUnion(chats.map(\.id))
        return round
    }
    /// It is over: those that still want to go.
    func end(_ chats: [AgentSession], _ round: UUID) -> [AgentSession] {
        let all = chats.filter { wants($0, round) }
        for s in all { rounds[s.id] = nil }
        asking.subtract(all.map(\.id))
        return all
    }
    func wants(_ s: AgentSession, _ round: UUID) -> Bool { rounds[s.id] == round }

    /// The chat stays, and what works under it and was to go along.
    func callOff(_ s: AgentSession) {
        let store = AppModel.shared.sessions
        var next = [s], seen: Set<UUID> = []
        while let c = next.popLast() {
            guard seen.insert(c.id).inserted else { continue }
            if asking.contains(c.id) {
                rounds[c.id] = nil
                asking.remove(c.id)
                bags[c.id] = nil
                c.banner = nil
            }
            if leaving.contains(c.id), records[c.id] == nil { off.insert(c.id) }
            next += store.treeChildren(of: c)
        }
    }

    /// "120 of 834 MB"
    nonisolated static func mb(_ sent: Int, _ of: Int) -> String { "\(sent / 1_000_000) of \(of / 1_000_000) MB" }
}
