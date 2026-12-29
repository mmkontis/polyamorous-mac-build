import Foundation

/// Where Codex keeps its conversations on this Mac: one file per thread, in the profile's `sessions/<year>/<month>/<day>`
/// (compressed once it is a while old), found by the thread's id. Copied into another profile, `thread/resume` goes on
/// from it there: so a chat that moves to another ChatGPT account keeps its whole conversation. It used to start over
/// with a recap of 12,000 letters.
enum CodexThreads {
    /// The thread's file: the newest one, when both the plain and the compressed one are there.
    static func file(_ id: String, home: String) -> URL? {
        let fm = FileManager.default, root = home + "/sessions"
        func match(_ dir: String) -> [URL] {
            ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.contains(id) && ($0.hasSuffix(".jsonl") || $0.hasSuffix(".jsonl.zst")) }.map { URL(fileURLWithPath: dir + "/" + $0) }
        }
        func newest(_ list: [URL]) -> URL? { list.max { date($0) < date($1) } }
        // Its id says when it was made (UUIDv7), so the folder is known, give or take a day for the time zone.
        for day in days(id) { if let u = newest(match(root + "/" + day)) { return u } }
        if let u = newest(match(home + "/archived_sessions")) { return u }
        guard let walk = fm.enumerator(atPath: root) else { return nil }
        for case let p as String in walk where p.contains(id) && (p.hasSuffix(".jsonl") || p.hasSuffix(".jsonl.zst")) { return URL(fileURLWithPath: root + "/" + p) }
        return nil
    }

    static func days(_ id: String) -> [String] {
        guard let ms = UInt64(id.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { return [] }
        let made = Date(timeIntervalSince1970: Double(ms) / 1000)
        return [0.0, -86_400, 86_400].map { d in
            let c = Calendar.current.dateComponents([.year, .month, .day], from: made.addingTimeInterval(d))
            return String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
    }

    /// Puts the thread in `to`'s folder, over an older copy of it there. True when it is there afterwards.
    static func copy(_ id: String, from: String, to: String) -> Bool {
        let fm = FileManager.default
        guard let src = file(id, home: from) else { return false }
        let base = URL(fileURLWithPath: from).resolvingSymlinksInPath().path, rel = src.resolvingSymlinksInPath().path
        guard rel.hasPrefix(base + "/") else { return false }
        let dst = URL(fileURLWithPath: to + rel.dropFirst(base.count))
        // Profiles that share one folder already see it.
        if SessionStore.sameFile(src, dst) { return true }
        let old = file(id, home: to)
        if let old, date(old) > date(src) { return true }
        // Copied before and unchanged since: a copy keeps the time of what it was made from.
        if let old, old.standardizedFileURL == dst.standardizedFileURL, let a = FileStamp.of(src), let b = FileStamp.of(old), a.matches(b) { return true }
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(id).\(UUID().uuidString).tmp")
        do {
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dst.path) { _ = try fm.replaceItemAt(dst, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dst) }
        } catch {
            try? fm.removeItem(at: tmp)
            return false
        }
        // The copy it had, compressed or not, is an earlier state of the same conversation.
        if let old, old.standardizedFileURL != dst.standardizedFileURL { try? fm.removeItem(at: old) }
        return true
    }

    /// What a fork's file goes on from. Codex writes a fork as what was added to it and a reference to the thread it was
    /// made from, and can't open it without `bytes` of that one's file. Nil for a thread of its own, and for a compressed
    /// file, whose head can't be read here: Codex says then what it misses (`missing`).
    static func base(_ file: URL) -> (id: String, bytes: Int)? {
        guard file.pathExtension == "jsonl", let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        // Its first line, instructions and all: 22 KB and more.
        var head = Data()
        while !head.contains(0x0A), head.count < 8_000_000, let d = try? h.read(upToCount: 65_536), !d.isEmpty { head += d }
        guard let b = JSONText.decode(Data(head.prefix { $0 != 0x0A }))?.d("payload")?.d("history_base"), let id = b.s("thread_id") else { return nil }
        return (id, Int(b.n("end_byte_offset") ?? 0))
    }

    /// The thread is in this folder, and all of it that a fork needs (of a compressed one that can't be told).
    static func has(_ id: String, home: String, bytes: Int) -> Bool {
        guard let f = file(id, home: home) else { return false }
        return f.pathExtension != "jsonl" || bytes <= ((try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0)
    }

    /// The thread Codex missed: "invalid paginated history lineage for <thread>: missing source rollout".
    static func missing(_ said: String) -> String? {
        guard said.contains("missing source rollout"), let r = said.range(of: #"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"#, options: .regularExpression) else { return nil }
        return String(said[r])
    }

    /// All of a thread is in these folders: its own file, and those of the threads it goes on from.
    static func known(_ id: String, in homes: [String]) -> Bool {
        var next: (id: String, bytes: Int)? = (id, 0), seen = Set<String>()
        while let t = next, seen.insert(t.id).inserted {
            guard let h = homes.first(where: { has(t.id, home: $0, bytes: t.bytes) }) else { return false }
            next = file(t.id, home: h).flatMap(base)
        }
        return true
    }

    /// The same for one folder, with what it lacks copied there from the first other one that has it. Files can be big: not on the
    /// main thread.
    static func ensure(_ id: String, in home: String, from others: [String]) -> Bool {
        var next: (id: String, bytes: Int)? = (id, 0), seen = Set<String>()
        while let t = next, seen.insert(t.id).inserted {
            guard has(t.id, home: home, bytes: t.bytes) || others.contains(where: { o in
                o != home && has(t.id, home: o, bytes: t.bytes) && copy(t.id, from: o, to: home) && has(t.id, home: home, bytes: t.bytes)
            }) else { return false }
            // A fork can't be opened without the thread it goes on from, nor that one without its own.
            next = file(t.id, home: home).flatMap(base)
        }
        return true
    }

    private static func date(_ u: URL) -> Date { (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? .distantPast }
}

extension SessionStore {
    /// The Codex profiles on this Mac.
    var codexHomes: [String] { AppModel.shared.accounts.accounts.filter { $0.provider == .codex && $0.host == nil }.map(\.home) }

    /// Codex, on this Mac: a thread that is nowhere is dropped, so the chat goes on with a recap instead of failing to resume. One
    /// that is in another account's folder is brought to this one's before the CLI starts (bringContext).
    func claimCodexThread(_ s: AgentSession) {
        guard s.provider == .codex, let a = AppModel.shared.accounts.account(s.accountId), a.host == nil else { return }
        let homes = [a.home] + codexHomes
        if let id = s.engineId, !CodexThreads.known(id, in: homes) { s.engineId = nil; save() }
        if let id = s.forkFrom, !CodexThreads.known(id, in: homes) { s.forkFrom = nil; s.forkTurn = nil; save() }
    }

    /// The thread is in this account's folder with all it needs, copied from the account that has it if need be.
    func ensureCodexThread(_ id: String, on a: Account) async -> Bool {
        let home = a.home, others = codexHomes
        return await Transcripts.offMain { CodexThreads.ensure(id, in: home, from: others) }
    }
}
