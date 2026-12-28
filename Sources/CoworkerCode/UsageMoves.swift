import Foundation

/// The moves between accounts that the app noted in its saved chats ("Continuing on 4@example.com · …"), for the requests from
/// before the ledger began. Read once, from the files themselves: most have none, and those aren't decoded.
enum UsageMoves {
    struct Chat { var sid: String; var moves: [(at: Date, account: String)] }

    /// The account a note says the chat goes on with: SessionStore.move writes both forms.
    static func target(_ note: String) -> String? {
        if note.hasPrefix("Continuing on "), let e = note.range(of: " · ") { return String(note[note.index(note.startIndex, offsetBy: 14)..<e.lowerBound]) }
        if let a = note.range(of: " hit its limit. "), let e = note.range(of: " has it from here.", range: a.upperBound..<note.endIndex) { return String(note[a.upperBound..<e.lowerBound]) }
        return nil
    }

    /// `account`: the ledger's key for a name as the app shows it.
    static func read(_ support: String, stop: () -> Bool = { false }, account: (String) -> String?, _ found: (Chat) -> Void) {
        let fm = FileManager.default, dir = support + "/sessions"
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            if stop() { return }
            autoreleasepool {
                let older = support + "/older/" + f.dropLast(5)
                let files = ((try? fm.contentsOfDirectory(atPath: older)) ?? []).sorted().map { older + "/" + $0 } + [dir + "/" + f]
                var moves: [(at: Date, account: String)] = [], sid: String?
                for p in files {
                    guard let d = try? Data(contentsOf: URL(fileURLWithPath: p), options: .alwaysMapped) else { continue }
                    let own = p.hasPrefix(dir)
                    guard has(d, "Continuing on ") || has(d, " has it from here.") || own && !moves.isEmpty, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                    if own, j["provider"] as? String == "claude" { sid = j["engineId"] as? String }
                    for i in j["items"] as? [[String: Any]] ?? [] where i["kind"] as? String == "note" {
                        guard let t = i["text"] as? String, let to = target(t).flatMap(account), let at = (i["at"] as? String).flatMap(UsageLedger.time) else { continue }
                        moves.append((Date(timeIntervalSince1970: Double(at)), to))
                    }
                }
                if let sid, !moves.isEmpty { found(Chat(sid: sid, moves: moves)) }
            }
        }
    }
    private static func has(_ d: Data, _ s: String) -> Bool { d.withUnsafeBytes { b in b.count > 0 && memmem(b.baseAddress!, b.count, s, s.utf8.count) != nil } }
}
