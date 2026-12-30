import Foundation

/// The words of an answer while it is written, for the phone and the web (server/phone/mac/link.mjs). The CLI's own record has an
/// answer only once it is finished: 350 words came all at once, six seconds late (measured 29 Dec 2026). For a chat somebody looks at there the
/// link puts an empty file live/<chat>.watch and renews it every half minute; the app answers in live/<chat>.json a few times a second.
/// While nobody looks nothing is written, and a piece of text costs one look at the clock.
@MainActor
enum LiveWords {
    static var folder = Paths.support.appendingPathComponent("live", isDirectory: true)
    private static var wanted: Set<UUID> = []
    private static var lookedAt = -10.0
    /// The row whose words go out next, by chat.
    private static var due: [UUID: String] = [:]
    private static let disk = DispatchQueue(label: "live-words", qos: .utility)
    private static let pace = 0.12
    private static let stays = 75.0

    static func wrote(_ s: AgentSession, _ item: TItem) {
        guard item.kind == .assistant, item.parent == nil else { return }
        look()
        guard wanted.contains(s.id) else { return }
        let id = s.id, first = due[id] == nil
        due[id] = item.id
        guard first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + pace) { [weak s] in
            MainActor.assumeIsolated { put(id, s) }
        }
    }

    private static func put(_ id: UUID, _ s: AgentSession?) {
        guard let row = due.removeValue(forKey: id), let s, let i = s.index(of: row),
              let d = try? JSONSerialization.data(withJSONObject: ["i": row, "x": s.items[i].text]) else { return }
        let file = folder.appendingPathComponent(id.uuidString + ".json")
        disk.async { try? d.write(to: file, options: .atomic) }
    }

    /// Who is looked at, read once a second at most.
    private static func look(now: Double = ProcessInfo.processInfo.systemUptime) {
        guard now - lookedAt >= 1 else { return }
        lookedAt = now
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        wanted = Set(files.compactMap { u in
            guard u.pathExtension == "watch", let at = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  Date().timeIntervalSince(at) < stays else { return nil }
            return UUID(uuidString: u.deletingPathExtension().lastPathComponent)
        })
    }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ d: String = "") { report("live words: " + n, ok, d) }
        let was = folder, fm = FileManager.default
        folder = fm.temporaryDirectory.appendingPathComponent("live-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder); (folder, wanted, due, lookedAt) = (was, [], [:], -10) }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let s = AgentSession(provider: .claude, title: "Live", accountId: "", cwd: "/tmp"), file = folder.appendingPathComponent(s.id.uuidString + ".json"), ask = folder.appendingPathComponent(s.id.uuidString + ".watch")
        var row = TItem(kind: .assistant, text: "")
        row.live = true
        s.append(row)
        func said() -> [String: String]? { put(s.id, s); disk.sync {}; return (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } }
        lookedAt = -10
        s.stream(row.id) { $0.text += "Nobody " }
        check("nobody looks: nothing is written", due.isEmpty && said() == nil)
        try? Data().write(to: ask)
        lookedAt = -10
        s.stream(row.id) { $0.text += "looks, " }
        s.stream(row.id) { $0.text += "and then somebody." }
        check("a chat that is looked at: all its words so far, once for several pieces", due.count == 1 && said() == ["i": row.id, "x": "Nobody looks, and then somebody."], "\(due)")
        var thought = TItem(kind: .thinking, text: ""), under = TItem(kind: .assistant, text: "")
        thought.live = true
        under.parent = "agent"
        s.append(thought)
        s.append(under)
        s.stream(thought.id) { $0.text += "hm" }
        s.stream(under.id) { $0.text += "for the agent" }
        check("no thoughts, and nothing an agent under it says", due.isEmpty)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-100)], ofItemAtPath: ask.path)
        lookedAt = -10
        s.stream(row.id) { $0.text += " Gone." }
        check("it stops when nobody has asked for a while", due.isEmpty)
    }
}
