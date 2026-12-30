import Foundation
import SQLite3

// Every request an agent on this Mac makes, written down once: when, on which account, with which model, in which chat, its
// tokens and what they cost at the API's prices. It reads what the CLIs write themselves (Claude Code's transcripts, also of
// subagents and of chats outside the app; Codex's sessions), from where it stopped last time, so a request is here a second or
// two after it ended, and a quit or a crash loses nothing. Beside it, every reading of the limits, kept for good.
//
// Foundation and SQLite only: the app and the command line check use the same file.

struct UsageRoot: Hashable {
    enum Kind: String { case claude, codex }
    var kind: Kind
    /// The CLI's home ("~/.claude").
    var home: String
    /// The account signed in there, for what doesn't name its own.
    var account: String
    var folder: String { home + (kind == .claude ? "/projects" : "/sessions") }
}

final class UsageLedger {
    private var db: OpaquePointer?
    private var ready: [String: OpaquePointer] = [:]
    private var names: [String: Int64] = [:]
    let path: String
    /// Rows written since it was opened, for whoever shows them.
    private(set) var written = 0
    /// Asked between two pieces of a file; true stops after the piece.
    var stop: () -> Bool = { false }
    var read: (Int) -> Void = { _ in }
    /// Something couldn't be written (a full disk): it was taken back whole, and is still to be read. Whoever reads tries again later.
    var trouble = false
    private var broken = false

    init?(_ path: String) {
        self.path = path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 5000)
        exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-8000")
        exec("""
        CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS name(id INTEGER PRIMARY KEY, v TEXT UNIQUE);
        CREATE TABLE IF NOT EXISTS chat(id INTEGER PRIMARY KEY, sid TEXT UNIQUE, cwd TEXT);
        CREATE TABLE IF NOT EXISTS file(path TEXT PRIMARY KEY, rel TEXT, off INTEGER, acct INTEGER, sure INTEGER, model TEXT);
        CREATE INDEX IF NOT EXISTS file_rel ON file(rel);
        CREATE TABLE IF NOT EXISTS owner(chat INTEGER, t INTEGER, acct INTEGER, PRIMARY KEY(chat, t)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS request(id INTEGER PRIMARY KEY, t INTEGER, acct INTEGER, model INTEGER, chat INTEGER, sub INTEGER,
            input INTEGER, w5 INTEGER, w1 INTEGER, rd INTEGER, output INTEGER, search INTEGER, way INTEGER, usd REAL);
        CREATE INDEX IF NOT EXISTS request_t ON request(t);
        CREATE INDEX IF NOT EXISTS request_chat ON request(chat, t);
        -- The same added up by the quarter of an hour, for the pages: SQLite keeps it right with every row that comes or changes.
        CREATE TABLE IF NOT EXISTS slot(t INTEGER, acct INTEGER, model INTEGER, chat INTEGER, usd REAL, tokens INTEGER, fresh INTEGER, cached INTEGER,
            output INTEGER, n INTEGER, unpriced INTEGER, PRIMARY KEY(t, acct, model, chat)) WITHOUT ROWID;
        CREATE TRIGGER IF NOT EXISTS request_new AFTER INSERT ON request BEGIN
            INSERT INTO slot VALUES(new.t/900*900, new.acct, new.model, new.chat, coalesce(new.usd,0), (new.input+new.w5+new.w1+new.rd+new.output), (new.input+new.w5+new.w1), new.rd, new.output, 1, (new.usd IS NULL))
              ON CONFLICT DO UPDATE SET usd=usd+excluded.usd, tokens=tokens+excluded.tokens, fresh=fresh+excluded.fresh, cached=cached+excluded.cached,
              output=output+excluded.output, n=n+excluded.n, unpriced=unpriced+excluded.unpriced;
        END;
        CREATE TRIGGER IF NOT EXISTS request_changed AFTER UPDATE ON request BEGIN
            INSERT INTO slot VALUES(old.t/900*900, old.acct, old.model, old.chat, -coalesce(old.usd,0), -(old.input+old.w5+old.w1+old.rd+old.output), -(old.input+old.w5+old.w1), -old.rd, -old.output, -1, -(old.usd IS NULL))
              ON CONFLICT DO UPDATE SET usd=usd+excluded.usd, tokens=tokens+excluded.tokens, fresh=fresh+excluded.fresh, cached=cached+excluded.cached,
              output=output+excluded.output, n=n+excluded.n, unpriced=unpriced+excluded.unpriced;
            INSERT INTO slot VALUES(new.t/900*900, new.acct, new.model, new.chat, coalesce(new.usd,0), (new.input+new.w5+new.w1+new.rd+new.output), (new.input+new.w5+new.w1), new.rd, new.output, 1, (new.usd IS NULL))
              ON CONFLICT DO UPDATE SET usd=usd+excluded.usd, tokens=tokens+excluded.tokens, fresh=fresh+excluded.fresh, cached=cached+excluded.cached,
              output=output+excluded.output, n=n+excluded.n, unpriced=unpriced+excluded.unpriced;
        END;
        CREATE TABLE IF NOT EXISTS sample(acct INTEGER, win TEXT, t INTEGER, used REAL, resets INTEGER, PRIMARY KEY(acct, win, t)) WITHOUT ROWID;
        """)
        guard one("SELECT count(*) FROM sqlite_master WHERE name='sample'") == 1 else { sqlite3_close(db); return nil }
        if meta("prices") != String(UsagePrices.version) { reprice() }
    }

    deinit { ready.values.forEach { sqlite3_finalize($0) }; sqlite3_close(db) }

    // MARK: SQLite

    @discardableResult private func exec(_ s: String) -> Bool { sqlite3_exec(db, s, nil, nil, nil) == SQLITE_OK }
    private static let copies = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func statement(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        var s = ready[sql]
        if s == nil { sqlite3_prepare_v2(db, sql, -1, &s, nil); ready[sql] = s }
        guard let s else { return nil }
        sqlite3_reset(s); sqlite3_clear_bindings(s)
        for (i, a) in args.enumerated() {
            let k = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(s, k, Int64(v))
            case let v as Int64: sqlite3_bind_int64(s, k, v)
            case let v as Double: sqlite3_bind_double(s, k, v)
            case let v as String: sqlite3_bind_text(s, k, v, -1, Self.copies)
            default: sqlite3_bind_null(s, k)
            }
        }
        return s
    }
    @discardableResult private func run(_ sql: String, _ args: Any?...) -> Bool {
        guard let s = statement(sql, args) else { broken = true; return false }
        let r = sqlite3_step(s)
        sqlite3_reset(s)
        if r != SQLITE_DONE, r != SQLITE_ROW { broken = true; return false }
        return true
    }
    private func begin() { broken = false; exec("BEGIN") }
    /// All of it or nothing: how far a file was read and its rows are never apart.
    @discardableResult private func commit() -> Bool {
        if !broken, exec("COMMIT") { return true }
        exec("ROLLBACK")
        names = [:]
        trouble = true
        return false
    }
    /// For a check: no room for more than it has, as on a full disk; 0 is room again.
    func cap(_ pages: Int) { exec("PRAGMA max_page_count=\(pages > 0 ? pages : 1 << 30)") }
    struct Row {
        fileprivate let s: OpaquePointer
        func int(_ i: Int) -> Int { Int(sqlite3_column_int64(s, Int32(i))) }
        func dbl(_ i: Int) -> Double { sqlite3_column_double(s, Int32(i)) }
        func str(_ i: Int) -> String { sqlite3_column_text(s, Int32(i)).map { String(cString: $0) } ?? "" }
        func null(_ i: Int) -> Bool { sqlite3_column_type(s, Int32(i)) == SQLITE_NULL }
    }
    func each(_ sql: String, _ args: [Any?] = [], _ f: (Row) -> Void) {
        guard let s = statement(sql, args) else { return }
        while sqlite3_step(s) == SQLITE_ROW { f(Row(s: s)) }
        sqlite3_reset(s)
    }
    func one(_ sql: String, _ args: Any?...) -> Int { var v = 0; each(sql, args) { v = $0.int(0) }; return v }

    func meta(_ k: String) -> String? { var v: String?; each("SELECT v FROM meta WHERE k=?", [k]) { v = $0.str(0) }; return v }
    func setMeta(_ k: String, _ v: String) { run("INSERT INTO meta VALUES(?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", k, v) }

    func name(_ v: String) -> Int64 {
        if let i = names[v] { return i }
        run("INSERT OR IGNORE INTO name(v) VALUES(?)", v)
        let i = Int64(one("SELECT id FROM name WHERE v=?", v))
        if i > 0 { names[v] = i }
        return i
    }
    private func chat(_ sid: String, cwd: String?) -> Int64 {
        let key = "chat " + sid
        if let i = names[key] { return i }
        run("INSERT OR IGNORE INTO chat(sid, cwd) VALUES(?,?)", sid, cwd)
        let i = Int64(one("SELECT id FROM chat WHERE sid=?", sid))
        // Known without its folder only while nothing has named one.
        if cwd != nil { run("UPDATE chat SET cwd=? WHERE id=? AND cwd IS NULL", cwd, i); if i > 0 { names[key] = i } }
        return i
    }

    /// New prices: every request once more from its own tokens.
    private func reprice() {
        exec("BEGIN")
        var rows: [(Int, Double?)] = []
        each("SELECT r.id, n.v, r.input, r.w5, r.w1, r.rd, r.output, r.search, r.way FROM request r JOIN name n ON n.id=r.model") { r in
            let c = TokenCount(input: r.int(2), write5m: r.int(3), write1h: r.int(4), read: r.int(5), output: r.int(6), searches: r.int(7))
            rows.append((r.int(0), UsagePrices.dollars(r.str(1), c, fast: r.int(8) & 1 != 0, us: r.int(8) & 2 != 0)))
        }
        for (id, usd) in rows { run("UPDATE request SET usd=? WHERE id=?", usd, id) }
        setMeta("prices", String(UsagePrices.version))
        exec("COMMIT")
    }

    // MARK: finding what is new

    struct Found { var path: String, rel: String, size: Int, changed: Double, root: UsageRoot }

    /// Every transcript of these homes that has more than was read. Newest chats first; within one chat the shortest copy
    /// first (a chat that moved to another account is copied there, and goes on in the copy), its subagents after it.
    func pending(_ roots: [UsageRoot]) -> [Found] {
        var known: [String: Int] = [:]
        each("SELECT path, off FROM file") { known[$0.str(0)] = $0.int(1) }
        var all: [String: [Found]] = [:], newest: [String: Double] = [:]
        for root in roots {
            let base = root.folder
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: base), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                                         options: [.producesRelativePathURLs]) else { continue }
            for case let u as URL in e where u.pathExtension == "jsonl" {
                guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = v.fileSize, size > 0 else { continue }
                let f = Found(path: base + "/" + u.relativePath, rel: u.relativePath, size: size, changed: v.contentModificationDate?.timeIntervalSince1970 ?? 0, root: root)
                let key = Self.family(f.rel)
                newest[key] = max(newest[key] ?? 0, f.changed)
                // One that is shorter than what was read was written anew.
                if known[f.path] != size { all[key, default: []].append(f) }
            }
        }
        return all.sorted { newest[$0.key] ?? 0 > newest[$1.key] ?? 0 }.flatMap { $0.value.sorted(by: Self.before) }
    }

    /// The chat a transcript belongs to: its own name, or that of the folder a subagent's lies in.
    static func family(_ rel: String) -> String {
        let p = rel.split(separator: "/", omittingEmptySubsequences: true)
        if p.count > 2, let k = p.firstIndex(of: "subagents"), k > 0 { return String(p[k - 1]) }
        return String((p.last ?? "").dropLast(6))
    }
    static func isSub(_ rel: String) -> Bool { rel.contains("/subagents/") }

    private static func before(_ a: Found, _ b: Found) -> Bool {
        let (s, u) = (isSub(a.rel), isSub(b.rel))
        if s != u { return u }
        if a.rel != b.rel { return a.rel < b.rel }
        if a.size != b.size { return a.size < b.size }
        // Copies of one length: the CLI's own home is where they come from.
        return a.root.home.count < b.root.home.count
    }

    /// One file that changed. A copy that is new here (its chat just moved) waits for the one it came from to be read to its end:
    /// what that has more is still the old account's.
    @discardableResult
    func follow(_ path: String, _ roots: [UsageRoot]) -> Int {
        func found(_ p: String) -> Found? {
            guard p.hasSuffix(".jsonl"), let r = roots.first(where: { p.hasPrefix($0.folder + "/") }), let a = try? FileManager.default.attributesOfItem(atPath: p),
                  let size = (a[.size] as? NSNumber)?.intValue, size > 0 else { return nil }
            return Found(path: p, rel: String(p.dropFirst(r.folder.count + 1)), size: size, changed: 0, root: r)
        }
        guard let f = found(path) else { return 0 }
        var n = 0
        if !knows(path) {
            var twins: [String] = []
            each("SELECT path FROM file WHERE rel=?", [f.rel]) { twins.append($0.str(0)) }
            for t in twins { if let g = found(t) { n += take(g) } }
        }
        return n + take(f)
    }
    func knows(_ path: String) -> Bool { one("SELECT count(*) FROM file WHERE path=?", path) > 0 }

    /// Transcripts that lost their repeated pictures: how far each was read, in the shorter one.
    func shortened(_ files: [(path: String, shift: OnePicture.Shift)]) {
        begin()
        for f in files {
            var off: Int?
            each("SELECT off FROM file WHERE path=?", [f.path]) { off = $0.int(0) }
            if let off { run("UPDATE file SET off=? WHERE path=?", f.shift(off), f.path) }
        }
        commit()
    }

    // MARK: reading

    /// Reads what one file has more than last time. Whole lines only: a line still being written is read when it is done.
    @discardableResult
    func take(_ f: Found) -> Int {
        guard !stop() else { return 0 }
        // Whoever's folder a request was written in paid for it. Codex has one folder for every account, and names it in the file.
        let home = name(f.root.account), claude = f.root.kind == .claude
        guard home > 0 else { trouble = true; return 0 }
        var off = 0, acct = home, sure = false, model: String?, known = false
        each("SELECT off, acct, sure, model FROM file WHERE path=?", [f.path]) { r in
            known = true; off = r.int(0); sure = r.int(2) == 1; model = r.null(3) ? nil : r.str(3)
            if sure, !claude { acct = Int64(r.int(1)) }
        }
        let h = open(f.path, O_RDONLY)
        guard h >= 0 else { return 0 }
        defer { close(h) }
        // A first reading goes through gigabytes: they stay out of the memory the Mac keeps files in.
        if f.size - off > 32 << 20 { _ = fcntl(h, F_NOCACHE, 1) }
        let size = Int(lseek(h, 0, SEEK_END))
        if off > size { off = 0; sure = false }   // written anew
        if !known {
            // A copy of one read already: only what it has more than that.
            var twins: [(String, Int, Int64, Bool, String?)] = []
            each("SELECT path, off, acct, sure, model FROM file WHERE rel=? AND path<>? ORDER BY off DESC", [f.rel, f.path]) {
                twins.append(($0.str(0), $0.int(1), Int64($0.int(2)), $0.int(3) == 1, $0.null(4) ? nil : $0.str(4)))
            }
            var best: (n: Int, i: Int) = (0, 0)
            for (i, t) in twins.enumerated() where min(t.1, size) > best.n { let n = Self.common(h, t.0, upTo: min(t.1, size)); if n > best.n { best = (n, i) } }
            // Codex's lines say what model and account the later ones are of: only a whole copy is gone on with.
            if best.n > 0, claude || best.n == twins[best.i].1 {
                off = best.n; model = twins[best.i].4
                if twins[best.i].3, !claude { acct = twins[best.i].2; sure = true }
            }
        }
        var tail = Data(), at = off, count = 0
        var ctx = Context(acct: acct, sure: sure, model: model, family: Self.family(f.rel), sub: Self.isSub(f.rel))
        begin()
        while at < size, !stop() {
            let want = min(4 << 20, size - at)
            var piece = Data(count: want)
            let got = piece.withUnsafeMutableBytes { pread(h, $0.baseAddress, want, off_t(at)) }
            guard got > 0 else { break }
            at += got
            read(got)
            if tail.isEmpty { tail = piece.prefix(got) } else { tail.append(piece.prefix(got)) }
            guard let end = tail.lastIndex(of: 10) else { continue }
            autoreleasepool {
                let lines = tail[tail.startIndex...end]
                count += claude ? self.claude(lines, &ctx) : codex(lines, &ctx)
            }
            off += end - tail.startIndex + 1
            tail = Data(tail[(end + 1)...])
            save(f, off, ctx)
            if count > 4000 {
                guard commit() else { return 0 }
                written += count; count = 0
                begin()
            }
        }
        save(f, off, ctx)
        guard commit() else { return 0 }
        written += count
        return count
    }

    private func save(_ f: Found, _ off: Int, _ c: Context) {
        run("INSERT INTO file VALUES(?,?,?,?,?,?) ON CONFLICT(path) DO UPDATE SET off=excluded.off, acct=excluded.acct, sure=excluded.sure, model=excluded.model",
            f.path, f.rel, off, c.acct, c.sure ? 1 : 0, c.model)
    }

    /// How far two copies are one, to the end of a line. The one left behind often has a few lines more than the one that went on:
    /// its CLI wrote them on its way out.
    private static func common(_ h: Int32, _ other: String, upTo n: Int) -> Int {
        let o = open(other, O_RDONLY)
        guard o >= 0 else { return 0 }
        defer { close(o) }
        func part(_ fd: Int32, _ from: Int, _ len: Int) -> Data? {
            var d = Data(count: len)
            return d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, len, off_t(from)) } == len ? d : nil
        }
        func alike(_ from: Int, _ len: Int) -> Bool { part(h, from, len).map { $0 == part(o, from, len) } ?? false }
        guard n > 0 else { return 0 }
        let back = min(64 << 10, n)
        if alike(0, min(4096, n)), alike(n - back, back) { return n }
        // They part once and for all: looked for by halves, then byte by byte.
        var low = 0, high = n / 4096
        while high - low > 1 { let mid = (low + high) / 2; if alike(mid * 4096, 4096) { low = mid } else { high = mid } }
        let last = min(8192, n - low * 4096)
        guard let a = part(h, low * 4096, last), let b = part(o, low * 4096, last) else { return 0 }
        var end = low * 4096 + zip(a, b).prefix { $0 == $1 }.count
        while end > 0 {
            let len = min(1 << 20, end)
            guard let d = part(h, end - len, len) else { return 0 }
            if let k = d.lastIndex(of: 10) { return end - len + k + 1 }
            end -= len
        }
        return 0
    }

    struct Context {
        var acct: Int64, sure: Bool, model: String?
        var family: String, sub: Bool
        var fast = false
    }

    private static func lines(_ d: Data, _ f: (UnsafeRawBufferPointer) -> Void) {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard let base = b.baseAddress else { return }
            var i = 0
            while i < b.count, let e = memchr(base + i, 10, b.count - i) {
                let n = UnsafeRawPointer(e) - (base + i)
                if n > 1 { f(UnsafeRawBufferPointer(start: base + i, count: n)) }
                i += n + 1
            }
        }
    }
    private static func has(_ l: UnsafeRawBufferPointer, _ s: StaticString, within: Int = .max) -> Bool {
        memmem(l.baseAddress!, min(l.count, within), s.utf8Start, s.utf8CodeUnitCount) != nil
    }
    private static func json(_ l: UnsafeRawBufferPointer) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: l.baseAddress!), count: l.count, deallocator: .none))) as? [String: Any]
    }

    // MARK: Claude Code

    private func claude(_ d: Data, _ c: inout Context) -> Int {
        var n = 0
        Self.lines(d) { l in
            if Self.has(l, "{\"type\":\"session-owner\"", within: 24) {
                // Who began the chat, said again and again also after it moved: true until its first move (`settle`).
                guard !c.sure, let id = Self.json(l)?["accountUuid"] as? String, !id.isEmpty else { return }
                c.sure = true
                run("INSERT OR IGNORE INTO owner VALUES(?,0,?)", chat(c.family, cwd: nil), name("claude:" + id))
                return
            }
            // The CLI's own notes begin with their type; the copies of whole requests among them are most of a transcript.
            if Self.has(l, "{\"type\":\"", within: 9), !Self.has(l, "{\"type\":\"assistant\"", within: 19) { return }
            guard Self.has(l, "\"type\":\"assistant\""), Self.has(l, "\"usage\":{"), let j = Self.json(l), j["type"] as? String == "assistant",
                  let m = j["message"] as? [String: Any], let u = m["usage"] as? [String: Any], let model = m["model"] as? String, model != "<synthetic>",
                  let id = m["id"] as? String, let t = (j["timestamp"] as? String).flatMap(Self.time) else { return }
            let chat = chat(c.sub ? c.family : j["sessionId"] as? String ?? c.family, cwd: j["cwd"] as? String)
            let way = (u["speed"] as? String == "fast" ? 1 : 0) | (u["inference_geo"] as? String == "us" ? 2 : 0)
            func put(_ id: String, _ model: String, _ u: [String: Any]) {
                var k = TokenCount()
                func int(_ d: [String: Any]?, _ key: String) -> Int { (d?[key] as? NSNumber)?.intValue ?? 0 }
                let w = u["cache_creation"] as? [String: Any]
                k.input = int(u, "input_tokens"); k.read = int(u, "cache_read_input_tokens"); k.output = int(u, "output_tokens")
                k.write1h = int(w, "ephemeral_1h_input_tokens")
                k.write5m = max(0, int(u, "cache_creation_input_tokens") - k.write1h)
                k.searches = int(u["server_tool_use"] as? [String: Any], "web_search_requests")
                guard k.all > 0 else { return }
                n += add(Self.hash(id), t, c.acct, model, chat, c.sub, k, way)
            }
            put(id, model, u)
            // An adviser or a summary the API made on the way is paid beside the answer, and not in its sum.
            for (i, x) in ((u["iterations"] as? [[String: Any]]) ?? []).enumerated() {
                guard let kind = x["type"] as? String, kind == "advisor_message" || kind == "compaction" else { continue }
                put("\(id)#\(i)", x["model"] as? String ?? model, x)
            }
        }
        return n
    }

    // MARK: Codex

    private func codex(_ d: Data, _ c: inout Context) -> Int {
        var n = 0
        Self.lines(d) { l in
            if Self.has(l, "\"type\":\"token_count\"", within: 220) {
                guard let j = Self.json(l), let p = j["payload"] as? [String: Any], let t = (j["timestamp"] as? String).flatMap(Self.time) else { return }
                func int(_ d: [String: Any]?, _ key: String) -> Int { (d?[key] as? NSNumber)?.intValue ?? 0 }
                if let i = p["info"] as? [String: Any], let last = i["last_token_usage"] as? [String: Any], let total = i["total_token_usage"] as? [String: Any], int(last, "total_tokens") > 0 {
                    var k = TokenCount()
                    k.read = int(last, "cached_input_tokens"); k.write5m = int(last, "cache_write_input_tokens")
                    k.input = max(0, int(last, "input_tokens") - k.read - k.write5m); k.output = int(last, "output_tokens")
                    // Told again with the same totals (also in a chat's fork, which begins with a copy): the same request.
                    let id = ["input_tokens", "cached_input_tokens", "output_tokens"].map { "\(int(total, $0)) \(int(last, $0))" }.joined(separator: " ")
                    n += add(Self.hash("codex " + id), t, c.acct, c.model ?? "unknown", chat(c.family, cwd: nil), c.sub, k, c.fast ? 1 : 0)
                }
                let r = p["rate_limits"] as? [String: Any]
                for key in ["primary", "secondary"] {
                    // Without its reset it is a number repeated from memory.
                    guard let w = r?[key] as? [String: Any], let u = (w["used_percent"] as? NSNumber)?.doubleValue, int(w, "resets_at") > 0 else { continue }
                    let minutes = int(w, "window_minutes")
                    sample(c.acct, minutes >= 10080 ? "week" : "short", t, u, int(w, "resets_at"))
                }
            } else if Self.has(l, "\"type\":\"turn_context\"", within: 220) {
                if let p = Self.json(l)?["payload"] as? [String: Any], let m = p["model"] as? String {
                    c.model = m
                    if let cwd = p["cwd"] as? String { _ = chat(c.family, cwd: cwd) }
                }
            } else if Self.has(l, "\"type\":\"session_meta\"", within: 220) {
                // The first is the chat's own; a fork's others are those it was copied from.
                guard !c.sure, let p = Self.json(l)?["payload"] as? [String: Any] else { return }
                if let a = p["creator_account_id"] as? String, !a.isEmpty { (c.acct, c.sure) = (name("codex:" + a), true) }
                _ = chat(c.family, cwd: p["cwd"] as? String)
            } else if Self.has(l, "\"type\":\"thread_settings_applied\"", within: 220) {
                let p = Self.json(l)?["payload"] as? [String: Any], s = p?["thread_settings"] as? [String: Any]
                c.fast = ["fast", "priority"].contains((s?["service_tier"] ?? p?["service_tier"]) as? String ?? "")
            }
        }
        return n
    }

    // MARK: writing down

    private func add(_ id: Int64, _ t: Int, _ acct: Int64, _ model: String, _ chat: Int64, _ sub: Bool, _ k: TokenCount, _ way: Int) -> Int {
        let usd = UsagePrices.dollars(model, k, fast: way & 1 != 0, us: way & 2 != 0)
        // A message is told once for each of its parts, and its last has all it wrote. Whoever's copy had it first keeps it.
        run("""
        INSERT INTO request VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET output=excluded.output, usd=excluded.usd WHERE excluded.output>output
        """, id, t, acct, name(model), chat, sub ? 1 : 0, k.input, k.write5m, k.write1h, k.read, k.output, k.searches, way, usd)
        return Int(sqlite3_changes(db)) > 0 ? 1 : 0
    }

    /// A chat's moves between accounts, from the notes the app left in it. For what was read after the fact: a chat that came back
    /// to an account it had been on left no copy that ends where it moved the first time.
    func settle(chat sid: String, moves: [(at: Date, account: String)]) {
        let id = one("SELECT id FROM chat WHERE sid=?", sid)
        guard id > 0, !moves.isEmpty else { return }
        begin()
        for m in moves { run("INSERT OR REPLACE INTO owner VALUES(?,?,?)", id, Int(m.at.timeIntervalSince1970), name(m.account)) }
        var line: [(Int, Int)] = []
        each("SELECT t, acct FROM owner WHERE chat=? ORDER BY t", [id]) { line.append(($0.int(0), $0.int(1))) }
        for (i, o) in line.enumerated() {
            run("UPDATE request SET acct=? WHERE chat=? AND t>=? AND t<? AND acct<>?", o.1, id, o.0, i + 1 < line.count ? line[i + 1].0 : Int.max, o.1)
        }
        commit()
    }

    /// One reading of a limit ("week" or "short"), kept when it says something new.
    func sample(_ acct: Int64, _ win: String, _ t: Int, _ used: Double, _ resets: Int) {
        var last: (t: Int, u: Double, r: Int)?
        each("SELECT t, used, resets FROM sample WHERE acct=? AND win=? AND t<=? ORDER BY t DESC LIMIT 1", [acct, win, t]) { last = ($0.int(0), $0.dbl(1), $0.int(2)) }
        if let l = last, l.t == t || abs(l.u - used) < 0.01 && abs(l.r - resets) < 120 && t - l.t < 3600 { return }
        run("INSERT OR IGNORE INTO sample VALUES(?,?,?,?,?)", acct, win, t, used, resets)
    }
    func sample(account: String, _ win: String, _ t: Date, _ used: Double, resets: Date?) {
        sample(name(account), win, Int(t.timeIntervalSince1970), used, Int(resets?.timeIntervalSince1970 ?? 0))
    }

    static func hash(_ s: String) -> Int64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return Int64(bitPattern: h)
    }

    /// "2026-12-27T14:07:16.443Z" in seconds, without a formatter: there are a million of them.
    static func time(_ s: String) -> Int? {
        let u = Array(s.utf8)
        guard u.count >= 19, u[4] == 45, u[10] == 84 else { return nil }
        func n(_ a: Int, _ b: Int) -> Int { var v = 0; for i in a..<b { v = v * 10 + Int(u[i]) - 48 }; return v }
        let mo = n(5, 7), y = n(0, 4) - (mo <= 2 ? 1 : 0), era = y / 400, yoe = y - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + n(8, 10) - 1, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return (era * 146097 + doe - 719468) * 86400 + n(11, 13) * 3600 + n(14, 16) * 60 + n(17, 19)
    }
}
