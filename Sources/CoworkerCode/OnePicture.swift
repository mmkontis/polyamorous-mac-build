import Foundation

/// Every picture of a chat once in its transcript.
///
/// Claude Code writes each picture a chat looks at up to three times: in the message that shows it, beside that message as the
/// tool's result (`toolUseResult`), and in its notes of whole requests (`api-request-blob`). Of 100 GB of transcripts on one Mac
/// 37 GB were such repeats (28 Dec 2026), and it has no setting against them. A resumed chat reads the message alone, so the
/// repeats give way here to a picture of one dot (`stub`) and everything else stays as it was, byte for byte.
///
/// Only a picture that stands in a message before it, compared byte by byte, counts as a repeat. A transcript that a Claude Code is
/// open on, or that changed in the last minutes, waits for its turn. The copies of one conversation in the accounts it was on share
/// their space on the disk (clones): they are done together, so they still do.
enum OnePicture {
    /// What stands where a repeat was: whoever opens it still finds a picture.
    static let stub = Array("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==".utf8)
    /// Shorter ones aren't worth a line.
    static let least = 1024
    /// What a file must give back to be written anew.
    static let worth = 64 << 10
    /// How long nobody wrote to it.
    static let quiet = 600.0
    /// Stays free on the disk while a file is written.
    static let spare = 1 << 30

    // MARK: finding the repeats

    struct Key: Hashable { let count: Int, a: UInt64, b: UInt64 }

    struct Plan {
        /// What goes, in order: the inside of a string each.
        var cuts: [Range<Int>] = []
        /// The pictures that stay, by where they are.
        var seen: [Key: [Range<Int>]] = [:]
    }

    /// The repeats in the whole lines from `from` on. What a line loses depends on it and the lines before it alone, so an older copy
    /// of a conversation comes out as the beginning of the newer one.
    static func plan(_ b: UnsafeRawBufferPointer, from: Int = 0, seen: [Key: [Range<Int>]] = [:]) -> Plan {
        var p = Plan(cuts: [], seen: seen)
        guard let base = b.baseAddress else { return p }
        var at = from
        while at < b.count {
            // The last line may still lack its end: it is looked at once it has one.
            guard let hit = memchr(base + at, 0x0A, b.count - at) else { break }
            let end = base.distance(to: hit)
            if end - at > least { line(b, base, at, end, &p) }
            at = end + 1
        }
        return p
    }

    private static let note = Array(#"{"type":"api-request-blob""#.utf8), result = Array("toolUseResult".utf8)
    private static let data = Array("data".utf8), base64 = Array("base64".utf8)

    private static func line(_ b: UnsafeRawBufferPointer, _ base: UnsafeRawPointer, _ from: Int, _ end: Int, _ p: inout Plan) {
        func same(_ r: Range<Int>, _ w: [UInt8]) -> Bool { r.count == w.count && memcmp(base + r.lowerBound, w, w.count) == 0 }
        let isNote = end - from > note.count && memcmp(base + from, note, note.count) == 0
        var i = from, depth = 0, key: Range<Int>?, inResult = false
        while i < end {
            switch b[i] {
            case 0x7B, 0x5B: depth += 1; key = nil; i += 1
            case 0x7D, 0x5D: depth -= 1; i += 1
            case 0x22:
                // To the quote that ends it: one after an odd number of backslashes is part of the words.
                let start = i + 1
                var j = start, stop = -1
                while j < end, let q = memchr(base + j, 0x22, end - j) {
                    let k = base.distance(to: q)
                    var n = 0
                    while k - n > start, b[k - n - 1] == 0x5C { n += 1 }
                    if n % 2 == 0 { stop = k; break }
                    j = k + 1
                }
                guard stop >= 0 else { return }     // half a line, never written to its end
                let s = start..<stop
                i = stop + 1
                if i < end, b[i] == 0x3A {
                    key = s
                    i += 1
                    if depth == 1 { inResult = same(s, result) }
                    continue
                }
                if s.count >= least, let k = key, same(k, data) || same(k, base64) { picture(b, base, s, again: isNote || inResult, &p) }
                key = nil
            default: i += 1
            }
        }
    }

    private static func picture(_ b: UnsafeRawBufferPointer, _ base: UnsafeRawPointer, _ s: Range<Int>, again: Bool, _ p: inout Plan) {
        func eight(_ o: Int) -> UInt64 { b.loadUnaligned(fromByteOffset: s.lowerBound + o, as: UInt64.self) }
        let k = Key(count: s.count, a: eight(s.count / 2), b: eight(s.count - s.count / 5))
        let there = p.seen[k]?.contains { memcmp(base + $0.lowerBound, base + s.lowerBound, s.count) == 0 } ?? false
        if again { if there { p.cuts.append(s) } } else if !there { p.seen[k, default: []].append(s) }
    }

    /// Where a place in the old file is in the new one.
    struct Shift: Sendable {
        private let ends: [Int], gone: [Int]
        init(_ cuts: [Range<Int>]) {
            var n = 0
            ends = cuts.map(\.upperBound)
            gone = cuts.map { n += $0.count - OnePicture.stub.count; return n }
        }
        func callAsFunction(_ at: Int) -> Int {
            var low = 0, high = ends.count
            while low < high { let m = (low + high) / 2; if ends[m] <= at { low = m + 1 } else { high = m } }
            return low == 0 ? at : at - gone[low - 1]
        }
    }

    // MARK: one conversation

    struct Copy: Equatable, Sendable { var path: String, folder: String, stamp: FileStamp }

    /// A copy and what takes its place.
    private struct Swap { var copy: Copy, new: String, shift: Shift, size: Int }

    /// Holds still whoever reads the transcripts by position while the files change places, and tells them where everything is now.
    typealias Exchange = (() -> [(path: String, shift: Shift)]) -> Void

    enum Done: Equatable { case nothing, later, noRoom, freed(Int) }

    /// Empties the repeats in all copies of one transcript. `free` says how full the disk is, `ready` whether nobody has it open.
    static func thin(_ all: [Copy], free: () -> Int = OnePicture.free, ready: @escaping () -> Bool, exchange: Exchange = { _ = $0() }) -> Done {
        let copies = all.sorted { $0.stamp.size > $1.stamp.size }
        guard let main = copies.first, let whole = map(main), ready() else { return .later }
        var swaps: [Swap] = []
        func drop() { for s in swaps { unlink(s.new) } }
        let plan = whole.withUnsafeBytes { Self.plan($0) }, saved = less(plan.cuts)
        var made: String?
        if saved >= worth {
            // From the first repeat on it is written; what is before it stays shared.
            let from = plan.cuts[0].lowerBound, needs = whole.count - from - saved
            guard free() > needs + spare else { return .noRoom }
            guard let new = write(like: main, from: main.path, keep: from, whole, plan.cuts, at: from) else { return .later }
            made = new
            swaps.append(Swap(copy: main, new: new, shift: Shift(plan.cuts), size: whole.count - saved))
        }
        for c in copies.dropFirst() {
            guard let own = map(c) else { drop(); return .later }
            let shared = Self.shared(whole, own)
            let before = plan.cuts.prefix { $0.upperBound <= shared }
            // Of the rest of it a picture can stand in what both have.
            let rest = own.withUnsafeBytes { b in Self.plan(b, from: shared, seen: plan.seen.compactMapValues { r in let k = r.filter { $0.upperBound <= shared }; return k.isEmpty ? nil : k }) }
            let cuts = Array(before) + rest.cuts, less = Self.less(cuts)
            guard less >= worth || made != nil && !before.isEmpty else { continue }
            let tail = own.count - shared - Self.less(rest.cuts)
            guard free() > tail + spare else { drop(); return .noRoom }
            // The part it has in common comes from the first one's file: one place on the disk for both.
            let new: String?, first = cuts[0].lowerBound
            if let made, !before.isEmpty { new = write(like: c, from: made, keep: Shift(plan.cuts)(shared), own, rest.cuts, at: shared) }
            else if made == nil, case let same = agree(own, cuts, whole), same > first { new = write(like: c, from: main.path, keep: Shift(cuts)(same), own, cuts, at: same) }
            else { new = write(like: c, from: c.path, keep: first, own, cuts, at: first) }
            guard let new else { drop(); return .later }
            swaps.append(Swap(copy: c, new: new, shift: Shift(cuts), size: own.count - less))
        }
        guard !swaps.isEmpty else { copies.forEach(mark); return .nothing }
        guard swaps.allSatisfy({ size($0.new) == $0.size }) else { drop(); return .later }
        // Nobody moves the chat or counts its tokens meanwhile, and none of its copies changed since it was read.
        var ok = false
        exchange {
            Transcripts.alone {
                guard ready(), copies.allSatisfy({ FileStamp.of(URL(fileURLWithPath: $0.path)).map($0.stamp.matches) ?? false }) else { return [] }
                ok = true
                return swaps.compactMap { s -> (path: String, shift: Shift)? in
                    guard renamex_np(s.new, s.copy.path, UInt32(RENAME_SWAP)) == 0 else { return nil }
                    // What someone wrote in this very moment is in the old one: it goes along.
                    if size(s.new) > s.copy.stamp.size { follow(s.new, s.copy.stamp.size, into: s.copy.path) }
                    return (s.copy.path, s.shift)
                }
            }
        }
        guard ok else { drop(); return .later }
        for s in swaps { Transcripts.toss(s.new) }
        for c in copies { if let now = FileStamp.of(URL(fileURLWithPath: c.path)) { mark(Copy(path: c.path, folder: c.folder, stamp: now)) } }
        return .freed(saved > 0 ? saved : swaps.reduce(0) { $0 + $1.copy.stamp.size - $1.size })
    }

    private static func less(_ cuts: [Range<Int>]) -> Int { cuts.reduce(0) { $0 + $1.count - stub.count } }

    private static func map(_ c: Copy) -> Data? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: c.path), options: .alwaysMapped), d.count == c.stamp.size else { return nil }
        return d
    }

    /// How far two copies are one, to the end of a line.
    static func shared(_ a: Data, _ b: Data) -> Int {
        a.withUnsafeBytes { x in b.withUnsafeBytes { y in
            guard let p = x.baseAddress, let q = y.baseAddress else { return 0 }
            let n = min(x.count, y.count)
            var at = 0
            while at < n { let l = min(64 << 10, n - at); guard memcmp(p + at, q + at, l) == 0 else { break }; at += l }
            while at < n, x[at] == y[at] { at += 1 }
            while at > 0, x[at - 1] != 0x0A { at -= 1 }
            return at
        } }
    }

    /// The same for one that still has its repeats and one that lost them already: up to where in `a` the two agree once `a` is without.
    private static func agree(_ a: Data, _ cuts: [Range<Int>], _ b: Data) -> Int {
        a.withUnsafeBytes { x in b.withUnsafeBytes { y in
            guard let p = x.baseAddress, let q = y.baseAddress else { return 0 }
            var i = 0, o = 0
            func on(to end: Int) -> Bool {
                while i < end {
                    let l = min(64 << 10, end - i, y.count - o)
                    guard l > 0 else { return false }
                    if memcmp(p + i, q + o, l) != 0 { while x[i] == y[o] { i += 1; o += 1 }; return false }
                    i += l; o += l
                }
                return true
            }
            for r in cuts {
                guard on(to: r.lowerBound), o + stub.count <= y.count, memcmp(q + o, stub, stub.count) == 0 else { break }
                i = r.upperBound; o += stub.count
            }
            if i >= cuts.last?.upperBound ?? 0 { _ = on(to: x.count) }
            while i > 0, x[i - 1] != 0x0A { i -= 1 }
            return i
        } }
    }

    /// A new file beside `c`, hidden until it takes its place (`Transcripts.sweep` clears one a quit left behind): the first `keep` bytes
    /// of `from`, sharing their space, then `d` from `at` on without the cuts. It has the dates and rights of `c`.
    private static func write(like c: Copy, from: String, keep: Int, _ d: Data, _ cuts: [Range<Int>], at: Int) -> String? {
        let new = c.folder + "/." + ((c.path as NSString).lastPathComponent as NSString).deletingPathExtension + "." + UUID().uuidString + ".tmp"
        var st = stat()
        guard stat(c.path, &st) == 0 else { return nil }
        do {
            if clonefile(from, new, 0) != 0 { try FileManager.default.copyItem(atPath: from, toPath: new) }
            let h = try FileHandle(forWritingTo: URL(fileURLWithPath: new))
            defer { try? h.close() }
            try h.truncate(atOffset: UInt64(keep))
            try h.seekToEnd()
            var i = at
            func put(to end: Int) throws { while i < end { let n = min(i + (8 << 20), end); try h.write(contentsOf: d[i..<n]); i = n } }
            for r in cuts where r.lowerBound >= at { try put(to: r.lowerBound); try h.write(contentsOf: stub); i = r.upperBound }
            try put(to: d.count)
            fchmod(h.fileDescriptor, st.st_mode & 0o7777)
            var times = [st.st_atimespec, st.st_mtimespec]
            // On the disk before the old one goes.
            guard fsync(h.fileDescriptor) == 0, futimens(h.fileDescriptor, &times) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch { unlink(new); return nil }
        return new
    }

    private static func follow(_ old: String, _ from: Int, into path: String) {
        guard let r = FileHandle(forReadingAtPath: old), let w = FileHandle(forWritingAtPath: path) else { return }
        defer { try? r.close(); try? w.close() }
        try? r.seek(toOffset: UInt64(from))
        guard let d = try? r.readToEnd(), !d.isEmpty else { return }
        _ = try? w.seekToEnd()
        try? w.write(contentsOf: d)
    }

    static func size(_ path: String) -> Int { var st = stat(); return stat(path, &st) == 0 ? Int(st.st_size) : -1 }
    static func free() -> Int { var s = statfs(); return statfs(NSHomeDirectory(), &s) == 0 ? Int(s.f_bavail) * Int(s.f_bsize) : 0 }

    // MARK: what was looked at

    /// Kept on the file: a copy of it was looked at as well, and one that grew is looked at again.
    private static let tag = "co.humanlike.coworker-code.one-picture"
    static func mark(_ c: Copy) {
        let v = Array("1 \(c.stamp.size)".utf8)
        setxattr(c.path, tag, v, v.count, 0, 0)
    }
    static func marked(_ path: String, _ size: Int) -> Bool {
        var v = [UInt8](repeating: 0, count: 40)
        let n = getxattr(path, tag, &v, v.count, 0, 0)
        return n > 0 && String(decoding: v.prefix(n), as: UTF8.self) == "1 \(size)"
    }

    // MARK: all of them

    /// The chats a Claude Code is open on, of the app or of a terminal: each leaves a note in its profile while it runs.
    static func open(_ homes: [String]) -> Set<String> {
        var out = Set<String>()
        for h in homes {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: h + "/sessions")) ?? [] where f.hasSuffix(".json") {
                guard let j = JSONText.read(h + "/sessions/" + f), let id = j.s("sessionId"), let pid = (j["pid"] as? NSNumber)?.int32Value,
                      kill(pid, 0) == 0 || errno == EPERM else { continue }
                out.insert(id)
            }
        }
        return out
    }

    /// The transcripts of these homes, every conversation with its copies, the biggest first. One that was looked at and hasn't changed
    /// is left out, unless another copy of it has.
    static func found(_ homes: [String]) -> [[Copy]] {
        var all: [String: [Copy]] = [:], files = Set<[UInt64]>()
        for h in homes {
            let base = URL(fileURLWithPath: h + "/projects")
            guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil, options: [.producesRelativePathURLs]) else { continue }
            for case let u as URL in e where u.pathExtension == "jsonl" {
                let rel = u.relativePath, path = h + "/projects/" + rel, parts = rel.split(separator: "/", maxSplits: 1)
                var st = stat()
                // Profiles can share one folder: a file is one, by whatever name.
                guard parts.count == 2, lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, Int(st.st_size) > worth,
                      files.insert([UInt64(UInt32(bitPattern: st.st_dev)), st.st_ino]).inserted, let s = FileStamp.of(URL(fileURLWithPath: path)) else { continue }
                all[String(parts[1]), default: []].append(Copy(path: path, folder: h + "/projects/" + parts[0], stamp: s))
            }
        }
        return all.values.filter { $0.contains { !marked($0.path, $0.stamp.size) } }.sorted { ($0.map(\.stamp.size).max() ?? 0) > ($1.map(\.stamp.size).max() ?? 0) }
    }

    private static let line = DispatchQueue(label: "co.humanlike.coworker-code.one-picture", qos: .utility)
    nonisolated(unsafe) private static var runs = false     // on `line`

    /// Goes through all of them away from everything else. `kept` are transcripts someone holds a place in (a chat that is in the cloud).
    static func tidy(_ homes: [String], kept: Set<String>, after: Double, exchange: @escaping @Sendable (() -> [(path: String, shift: Shift)]) -> Void) {
        line.async {
            guard !runs else { return }
            runs = true
            line.asyncAfter(deadline: .now() + after) { run(homes, kept: kept, exchange: exchange); runs = false }
        }
    }

    @discardableResult
    static func run(_ homes: [String], kept: Set<String> = [], now: () -> Date = Date.init, free: () -> Int = OnePicture.free, exchange: Exchange = { _ = $0() }) -> Int {
        var sum = 0, waits: [[Copy]] = []
        func one(_ g: [Copy]) {
            let chat = UsageLedger.family(g[0].path)
            guard !g.contains(where: { kept.contains($0.path) || now().timeIntervalSince1970 - $0.stamp.time < quiet }) else { return }
            autoreleasepool {
                switch thin(g, free: free, ready: { !open(homes).contains(chat) }, exchange: exchange) {
                case .freed(let n): sum += n
                case .noRoom: waits.append(g)
                case .nothing, .later: break
                }
            }
        }
        for g in found(homes) { one(g) }
        // The others made room.
        if sum > 0, !waits.isEmpty { let again = waits; waits = []; again.forEach(one) }
        return sum
    }
}
