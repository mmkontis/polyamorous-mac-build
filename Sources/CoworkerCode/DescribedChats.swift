import Foundation

// A chat found from how you describe it ("the one where the voice samples sounded unnatural"), not only by its title or a phrase as it
// was said. (Minas, 28 Dec 2026: "I mostly describe and AI auto finds session".) Every word of the description that says something
// counts by how few chats have it, more in a title and in a message of yours, most when they stand together in one message.

enum Described {
    /// A chat that fits a description.
    struct Fit: Equatable, Sendable {
        let sessionId: UUID
        let score: Double
        /// A line around the rarest word, from the message that has the most of them; "" when only the title fits.
        let snippet: String
    }

    /// What the index doesn't have: a chat's title, its project and when it was last used.
    struct Name: Sendable { let title: String, place: String, updated: Date }

    /// The beginnings of the words that say something, each once: "the voices we tested" is "voic" and "test".
    static func words(_ q: String) -> [String] {
        var seen = Set<String>()
        return ChatText.fold(q).split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { !empty.contains($0) && ($0.count > 2 || $0.contains(where: \.isNumber)) }.map(stem).filter { seen.insert($0).inserted }
    }

    /// Without its ending, so "samples" also finds "sample", and «δείγματα» «δείγμα».
    static func stem(_ w: String) -> String {
        guard w.allSatisfy(\.isLetter) else { return w }
        if w.utf8.count == w.count {
            for (end, least) in [("ings", 8), ("ing", 7), ("ies", 6), ("ed", 5), ("es", 6), ("s", 5)] where w.hasSuffix(end) && w.count >= least && !w.hasSuffix("ss") && !w.hasSuffix("eed") { return String(w.dropLast(end.count)) }
            return w
        }
        return w.count > 4 ? String(w.dropLast(w.count > 7 ? 3 : 2)) : w
    }

    /// Words that say nothing about which chat is meant.
    private static let empty: Set<String> = Set("""
        the a an of in on at to for from with and or but that this those these which what where when who whose why how we i you it its they them there their was were is are be been am did do does done had has have
        my our your me us one ones chat chats session sessions thread conversation find show open about into by as so then than some any all not no yes please can could would should will just also like thing things
        stuff found said say asked told talked made did was last other same something somewhere agent please again
        το τα τη την της τις του των τον τους στο στη στην στα στις στους με και για που πως πως απο ειναι ηταν εχει ειχε εκεινο εκεινη αυτο αυτη αυτα ενα μια ενας οι ο η να θα δεν μου μας σου τι οπου οταν συνομιλια κουβεντα
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Whether what stands behind an "@" can be a description: a few words, and no sentence that has gone on.
    static func can(_ words: String) -> Bool {
        words.count >= 4 && words.split(separator: " ").count <= 9 && words.range(of: #"[.,;:!?·](\s|$)"#, options: .regularExpression) == nil && !Self.words(words).isEmpty
    }

    static func rank(_ q: String, chats: [UUID: ChatText], names: [UUID: Name], now: Date = Date(), stale: () -> Bool = { false }) -> [Fit] {
        let words = Self.words(q)
        guard !words.isEmpty, !names.isEmpty else { return [] }
        struct Found { var title = 0.0; var many = 0; var entries: [Int] = [] }
        var per: [[UUID: Found]] = []
        let heads = names.mapValues { (title: Array(ChatText.fold($0.title).utf8), place: Array(ChatText.fold($0.place).utf8)) }
        for w in words {
            let needle = Array(w.utf8)
            var of: [UUID: Found] = [:]
            for (id, head) in heads {
                if stale() { return [] }
                var f = Found()
                if ChatText.begins(needle, in: head.title) { f.title = 1 } else if ChatText.begins(needle, in: head.place) { f.title = 0.4 }
                if let c = chats[id] { f.entries = c.entries(needle); f.many = f.entries.count }
                if f.title > 0 || f.many > 0 { of[id] = f }
            }
            per.append(of)
        }
        let n = Double(names.count), rare = per.map { log(1 + (n - Double($0.count) + 0.5) / (Double($0.count) + 0.5)) }
        // A word that is nowhere (a slip of the keyboard) tells nothing, for or against.
        let whole = zip(per, rare).reduce(0) { $0 + ($1.0.isEmpty ? 0 : $1.1) }
        guard whole > 0 else { return [] }
        let known = per.filter { !$0.isEmpty }.count
        var out: [(Fit, Double)] = []
        for id in Set(per.flatMap(\.keys)) {
            var score = 0.0, has = 0.0, together: [Int: Double] = [:]
            for (i, of) in per.enumerated() {
                guard let f = of[id] else { continue }
                has += rare[i]
                score += rare[i] * (2.2 * f.title + Double(f.many) / (Double(f.many) + 2))
                for e in f.entries { together[e, default: 0] += rare[i] }
            }
            // Less than half of what the description says isn't it.
            guard has >= whole * 0.5, let name = names[id] else { continue }
            let mine = chats[id]?.fromUser ?? []
            let best = together.map { (at: $0.key, worth: $0.value * (mine[$0.key] ? 1.25 : 1)) }.max { ($0.worth, $0.at) < ($1.worth, $1.at) }
            score += known > 1 ? 1.4 * (best?.worth ?? 0) : 0
            score *= (has / whole) * (1 + 0.25 * exp(-max(0, now.timeIntervalSince(name.updated)) / 864_000))
            out.append((Fit(sessionId: id, score: score, snippet: best.map { b in snippet(chats[id]!.texts[b.at], words.indices.filter { per[$0][id]?.entries.contains(b.at) == true }.max { rare[$0] < rare[$1] }.map { words[$0] } ?? "") } ?? ""), score))
        }
        return out.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.sessionId.uuidString < $1.0.sessionId.uuidString }.map(\.0)
    }

    private static func snippet(_ text: String, _ word: String) -> String { ChatSearch.snippet(text, query: word, before: 30, length: 110).0 }
}

extension ChatText {
    /// The messages in which a word begins with these letters, each once, in their order.
    func entries(_ needle: [UInt8]) -> [Int] {
        guard !buffer.isEmpty, !needle.isEmpty, needle.count <= buffer.count else { return [] }
        var out: [Int] = []
        buffer.withUnsafeBytes { hay in
            needle.withUnsafeBytes { n in
                guard let base = hay.baseAddress, let nb = n.baseAddress else { return }
                var from = 0
                while from < hay.count, let p = memmem(base + from, hay.count - from, nb, n.count) {
                    let at = base.distance(to: p)
                    guard Self.starts(at, hay.bindMemory(to: UInt8.self), needle[0]) else { from = at + 1; continue }
                    let entry = Self.entry(of: at, in: starts)
                    out.append(entry)
                    from = entry + 1 < starts.count ? starts[entry + 1] : hay.count
                }
            }
        }
        return out
    }

    static func begins(_ needle: [UInt8], in text: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= text.count else { return false }
        return text.withUnsafeBufferPointer { t in
            (0...(t.count - needle.count)).contains { i in t[i] == needle[0] && starts(i, t, needle[0]) && (0..<needle.count).allSatisfy { t[i + $0] == needle[$0] } }
        }
    }

    /// Whether a word begins at this byte: no letter or number right before it. A letter that isn't Latin has two bytes, of which the first says
    /// so (Greek, Cyrillic); a dash or a quote mark has three.
    private static func starts(_ at: Int, _ t: UnsafeBufferPointer<UInt8>, _ first: UInt8) -> Bool {
        guard at > 0 else { return true }
        let b = t[at - 1]
        if b < 0x80 { return !(b >= 48 && b <= 57 || b >= 97 && b <= 122 || b >= 65 && b <= 90) }
        guard first >= 0x80, at > 1 else { return true }
        return !(0xC3...0xD4).contains(t[at - 2])
    }
}

@MainActor
extension ChatSearch {
    /// The chats that fit a description, the best first.
    func described(_ q: String, in sessions: [AgentSession], stale: @escaping @Sendable () -> Bool = { false }) async -> [Described.Fit] {
        let names = Dictionary(sessions.map { ($0.id, Described.Name(title: $0.asked, place: ChatTags.place($0), updated: $0.updated)) }) { a, _ in a }
        return await reading { Described.rank(q, chats: $0, names: names, stale: stale) }
    }
}
