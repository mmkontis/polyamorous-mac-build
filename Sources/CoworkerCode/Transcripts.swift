import Foundation

/// Where Claude Code keeps its conversations on this Mac, one file per chat in a profile's `projects/<folder>`, and how one gets
/// into another profile, so a chat goes on there with all of it.
///
/// What went wrong before (26 Dec 2026): each move copied the whole transcript on the main thread and deleted the copy that was
/// there first. One can be hundreds of megabytes, and 22 of 48 freezes were this, up to 82 seconds. Everything here works away from
/// the main thread, one conversation after the other; a copy is a clone (APFS), takes its place in one step, and the old one is
/// deleted later.
enum Transcripts {
    private static let line = DispatchQueue(label: "co.humanlike.coworker-code.transcripts", qos: .userInitiated)
    private static let bin = DispatchQueue(label: "co.humanlike.coworker-code.transcripts.bin", qos: .utility)

    /// Work on conversations that whoever asks waits for, without holding up the window.
    static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in line.async { c.resume(returning: work()) } }
    }

    /// While no conversation is on its way to another account.
    static func alone<T>(_ work: () -> T) -> T { line.sync(execute: work) }

    // MARK: finding one

    /// The folders Claude Code can look in for a working folder: as given and as the system resolves it (/var is /private/var).
    static func names(_ cwd: String) -> Set<String> { [SessionStore.projectFolder(Git.realPath(cwd)), SessionStore.projectFolder(cwd)] }

    /// The newest of these folders that has the conversation.
    private static func newest(_ id: String, _ dirs: [String]) -> String? {
        dirs.compactMap { d in FileStamp.of(URL(fileURLWithPath: d + "/" + id + ".jsonl")).map { (d, $0.time) } }.max { $0.1 < $1.1 }?.0
    }

    /// The project folder of this profile that has it: the chat's own first (a fan-out copy can hold an older copy of the same
    /// conversation), then the newest anywhere.
    static func folder(_ id: String, home: String, mine: Set<String>) -> String? {
        let projects = home + "/projects"
        if let d = newest(id, mine.map { projects + "/" + $0 }) { return d }
        return newest(id, ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).map { projects + "/" + $0 })
    }

    /// Its file, wherever on this Mac it is: the first profile first.
    static func file(_ id: String, homes: [String], cwd: String) -> String? {
        let mine = names(cwd)
        for h in homes { if let d = newest(id, mine.map { h + "/projects/" + $0 }) { return d + "/" + id + ".jsonl" } }
        for h in homes { if let d = folder(id, home: h, mine: []) { return d + "/" + id + ".jsonl" } }
        return nil
    }

    // MARK: bringing one

    /// Puts the conversation in `home`, with its own folder (its subagents' transcripts and saved tool results: without them a resumed
    /// chat can't continue an agent it started). From the first of `homes` when that has it, else from where it was written last.
    /// With `toCwd` it goes where Claude looks for that working folder. True when it is there afterwards.
    static func bring(_ id: String, from homes: [String], to home: String, fromCwd: String? = nil, toCwd: String? = nil) -> Bool {
        let fm = FileManager.default, mine = fromCwd.map(names) ?? []
        func at(_ h: String) -> String? { folder(id, home: h, mine: mine) }
        func written(_ d: String) -> Double { FileStamp.of(URL(fileURLWithPath: d + "/" + id + ".jsonl"))?.time ?? 0 }
        guard let dir = homes.first.flatMap(at) ?? homes.dropFirst().compactMap(at).max(by: { written($0) < written($1) }) else { return false }
        let own = (dir as NSString).lastPathComponent
        // Found in the folder of another project only: it goes where this chat's agent looks for it.
        let folders = toCwd.map(names) ?? (mine.isEmpty || mine.contains(own) ? [own] : mine)
        let src = URL(fileURLWithPath: dir + "/" + id + ".jsonl"), its = URL(fileURLWithPath: dir + "/" + id, isDirectory: true)
        var ok = false
        for name in folders {
            let there = home + "/projects/" + name, dst = URL(fileURLWithPath: there + "/" + id + ".jsonl")
            // Profiles can share one projects folder (Orca links its profiles' projects to ~/.claude/projects): then the other
            // profile already sees it, and nothing may be copied over it.
            if SessionStore.sameFile(src, dst) { ok = true; continue }
            try? fm.createDirectory(atPath: there, withIntermediateDirectories: true)
            if SessionStore.sameFile(src, dst) { ok = true; continue }
            // Its folder first: once the transcript is there, nobody looks again for what is missing beside it.
            let sub = URL(fileURLWithPath: there + "/" + id, isDirectory: true)
            if fm.fileExists(atPath: its.path), !SessionStore.sameFile(its, sub) { merge(its, into: sub) }
            if put(src.resolvingSymlinksInPath().path, at: dst.path, through: there) { ok = true }
        }
        return ok
    }

    /// Copies every file of `src` under `dst`, over older copies; files only in `dst` stay.
    static func merge(_ src: URL, into dst: URL) {
        let fm = FileManager.default
        // Paths compared resolved: a profile folder reached through a link (/var is /private/var) lists its files
        // under the resolved path.
        let root = src.resolvingSymlinksInPath(), base = root.path, through = dst.deletingLastPathComponent().path
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
        for case let f as URL in walker {
            let fp = f.resolvingSymlinksInPath().path
            guard fp.hasPrefix(base) else { continue }
            let rel = fp.dropFirst(base.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let to = dst.appendingPathComponent(rel)
            if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            } else {
                try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                put(fp, at: to.path, through: through)
            }
        }
    }

    /// One file, by way of a hidden copy in `dir`: what is there stays whole until the new one takes its place. Left alone when it
    /// is the same already (a copy keeps the time of what it was made from). The source is never touched.
    @discardableResult
    static func put(_ src: String, at dst: String, through dir: String) -> Bool {
        let old = FileStamp.of(URL(fileURLWithPath: dst))
        if let old, let new = FileStamp.of(URL(fileURLWithPath: src)), new.matches(old) { return true }
        func hidden() -> String { dir + "/." + ((dst as NSString).lastPathComponent as NSString).deletingPathExtension + "." + UUID().uuidString + ".tmp" }
        var new = hidden()
        do { try FileManager.default.copyItem(atPath: src, toPath: new) } catch { toss(new); return false }
        if old != nil, dst.hasSuffix(".jsonl") {
            switch weave(new, over: dst, hidden()) {
            case .newer: break
            case .behind: toss(new); return true
            case .both(let woven): toss(new); new = woven
            }
        }
        // The two change places, and the old one is deleted when nobody waits: for a big one that alone took seconds.
        if old != nil, renamex_np(new, dst, UInt32(RENAME_SWAP)) == 0 { toss(new); return true }
        if rename(new, dst) == 0 { return true }
        toss(new)
        return false
    }

    static func toss(_ path: String) { bin.async { try? FileManager.default.removeItem(atPath: path) } }

    /// Hidden copies that a quit in the middle left behind.
    static func sweep(_ homes: [String], now: Date = Date()) {
        let fm = FileManager.default
        for home in homes {
            for d in (try? fm.contentsOfDirectory(atPath: home + "/projects")) ?? [] {
                let dir = home + "/projects/" + d
                for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.range(of: #"^\..+\.[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\.tmp$"#, options: .regularExpression) != nil {
                    // When it was made, not its date: that is the one of the file it was copied from.
                    var st = stat()
                    guard lstat(dir + "/" + f, &st) == 0, now.timeIntervalSince1970 - Double(st.st_ctimespec.tv_sec) > 3600 else { continue }
                    try? fm.removeItem(atPath: dir + "/" + f)
                }
            }
        }
    }

    // MARK: two copies of one conversation

    enum Weave: Equatable {
        case newer              // the one there is an earlier state of this one
        case behind             // the one there has all of this one, and more
        case both(String)       // both went on by themselves: a file with the messages of both
    }

    /// `new` is about to take the place of `old`, the same conversation in another profile. Claude Code only ever adds lines at the
    /// end, so most often one is the beginning of the other. When both grew, what only the old one has is kept, before what only the
    /// new one has: the conversation goes on from its last message, and that stays the one of the chat that moves.
    static func weave(_ new: String, over old: String, _ out: String) -> Weave {
        guard let n = try? Data(contentsOf: URL(fileURLWithPath: new), options: .alwaysMapped),
              let o = try? Data(contentsOf: URL(fileURLWithPath: old), options: .alwaysMapped) else { return .newer }
        let same = common(n, o)
        if same == o.count { return .newer }
        // From the start of the line in which they part.
        let from = lineStart(n, same), mine = lines(n, from), theirs = lines(o, from)
        let here = Set(mine.map { n[$0] }), known = names(n, mine)
        func has(_ l: Data, _ lines: Set<Data>, _ names: Set<String>) -> Bool {
            if lines.contains(l) { return true }
            // The same message without its repeated pictures (OnePicture) is the same message.
            let its = Self.names(l)
            return !its.isEmpty && its.isSubset(of: names)
        }
        let only = theirs.filter { !has(o[$0], here, known) }
        if only.isEmpty { return .newer }
        let there = Set(theirs.map { o[$0] }), told = names(o, theirs)
        if same == n.count || mine.allSatisfy({ has(n[$0], there, told) }) { return .behind }
        do {
            // A clone again: only what comes after that line is written.
            try FileManager.default.copyItem(atPath: new, toPath: out)
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
            defer { try? h.close() }
            try h.truncate(atOffset: UInt64(from))
            try h.seek(toOffset: UInt64(from))
            for r in only { try h.write(contentsOf: o[r]) }
            var at = from
            while at < n.count {
                let end = min(at + 4_000_000, n.count)
                try h.write(contentsOf: n[at..<end])
                at = end
            }
            return .both(out)
        } catch {
            // No room to write: the chat that moves has all of its own.
            toss(out)
            return .newer
        }
    }

    /// How many bytes the two begin with in common.
    private static func common(_ a: Data, _ b: Data) -> Int {
        a.withUnsafeBytes { (x: UnsafeRawBufferPointer) -> Int in
            b.withUnsafeBytes { (y: UnsafeRawBufferPointer) -> Int in
                guard let p = x.baseAddress, let q = y.baseAddress else { return 0 }
                let n = min(x.count, y.count), end = min(n, 65_536), mark = Array(#""uuid":""#.utf8)
                // The same message at the same place in both: all before it is the same too, and hundreds of megabytes needn't be read.
                if memcmp(p + (n - end), q + (n - end), end) == 0, memmem(p + (n - end), end, mark, mark.count) != nil { return n }
                var at = 0
                while at < n {
                    let l = min(65_536, n - at)
                    if memcmp(p + at, q + at, l) != 0 { break }
                    at += l
                }
                while at < n, x[at] == y[at] { at += 1 }
                return at
            }
        }
    }

    private static func lineStart(_ d: Data, _ at: Int) -> Int {
        var i = min(at, d.count)
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in while i > 0, b[i - 1] != 0x0A { i -= 1 } }
        return i
    }

    /// Its whole lines from `from` on, each with its line break. Half a line is one that was never written to its end.
    private static func lines(_ d: Data, _ from: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard let base = b.baseAddress else { return }
            var at = from
            while at < b.count, let hit = memchr(base + at, 0x0A, b.count - at) {
                let end = base.distance(to: hit) + 1
                out.append(at..<end)
                at = end
            }
        }
        return out
    }

    /// What a line is known by: its messages' ids, or, for a note of a request, the sum it is kept under.
    private static func names(_ l: Data) -> Set<String> {
        guard l.starts(with: Data(#"{"type":"api-request-blob""#.utf8)) else { return ids(l) }
        guard let r = l.range(of: Data(#""hash":""#.utf8)), let e = l[r.upperBound...].firstIndex(of: 0x22) else { return [] }
        return ["blob " + String(decoding: l[r.upperBound..<e], as: UTF8.self)]
    }
    private static func names(_ d: Data, _ lines: [Range<Int>]) -> Set<String> { lines.reduce(into: []) { $0.formUnion(names(d[$1])) } }

    /// The ids of the messages in a piece of a transcript.
    static func ids(_ d: Data) -> Set<String> {
        let mark = Array(#""uuid":""#.utf8)
        var out = Set<String>()
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard let base = b.baseAddress else { return }
            var at = 0
            while at < b.count, let hit = memmem(base + at, b.count - at, mark, mark.count) {
                let from = base.distance(to: hit) + mark.count
                guard from + 36 <= b.count else { return }
                out.insert(String(decoding: b[from..<(from + 36)], as: UTF8.self))
                at = from + 36
            }
        }
        return out
    }
}
