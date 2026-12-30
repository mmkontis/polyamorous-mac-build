import Foundation

/// Checks of chats that keep each picture once (OnePicture.swift), on made-up transcripts. With --units, and alone with
/// UNITS_ONLY=pictures; then ONE_PICTURE_HOMES=/a/home:/another goes through the transcripts of these homes and says what came of it.
@MainActor
enum OnePictureTests {
    private static let fm = FileManager.default

    /// A picture's words: the same for the same number.
    private static func picture(_ n: Int, _ length: Int = 90_000) -> String {
        var x = UInt64(n) &* 0x9E3779B97F4A7C15 | 1, out = [UInt8]()
        out.reserveCapacity(length)
        let abc = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
        for _ in 0..<length { x ^= x << 13; x ^= x >> 7; x ^= x << 17; out.append(abc[Int(x & 63)]) }
        return String(decoding: out, as: UTF8.self)
    }
    private static let dot = String(decoding: OnePicture.stub, as: UTF8.self)
    private static func uuid(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }
    /// Lines as Claude Code writes them; `again` is what stands where a repeat is.
    private static func read(_ n: Int, _ pic: String, again: String) -> String {
        #"{"parentUuid":"p","type":"user","message":{"role":"user","content":[{"tool_use_id":"t\#(n)","type":"tool_result","content":[{"type":"image","source":{"type":"base64","data":"\#(pic)","media_type":"image/png"}}]}]},"uuid":"\#(uuid(n))","toolUseResult":{"type":"image","file":{"base64":"\#(again)","type":"image/png","originalSize":5}},"cwd":"/tmp"}"# + "\n"
    }
    private static func mcp(_ n: Int, _ pic: String, again: String) -> String {
        #"{"parentUuid":"p","type":"user","message":{"role":"user","content":[{"type":"tool_result","content":[{"type":"image","source":{"data":"\#(pic)","type":"base64"}}]}]},"uuid":"\#(uuid(n))","toolUseResult":[{"type":"text","text":"a \\\" b\\\\"},{"type":"image","source":{"data":"\#(again)","type":"base64"}}],"cwd":"/tmp"}"# + "\n"
    }
    private static func note(_ n: Int, _ pic: String) -> String {
        #"{"type":"api-request-blob","sessionId":"s","hash":"h\#(n)","message":{"role":"user","content":[{"type":"tool_result","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(pic)"}}]},{"type":"text","text":"note \#(n)"}]}}"# + "\n"
    }
    private static func say(_ n: Int, _ text: String) -> String { #"{"type":"assistant","message":{"content":"\#(text)"},"uuid":"\#(uuid(n))"}"# + "\n" }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report("one picture: " + name, ok, String(detail.prefix(400))) }
        let root = Git.realPath(NSTemporaryDirectory()) + "/cc-pictures-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: root) }
        let a = root + "/a", b = root + "/b", c = root + "/c", old = Date().addingTimeInterval(-9000)
        func path(_ home: String, _ name: String = "chat.jsonl") -> String { home + "/projects/-tmp/" + name }
        func write(_ p: String, _ t: String, at: Date? = nil) {
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
            try? fm.setAttributes([.modificationDate: at ?? old], ofItemAtPath: p)
        }
        func text(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "-" }
        func time(_ p: String) -> Double { FileStamp.of(URL(fileURLWithPath: p))?.time ?? 0 }
        func hidden(_ home: String) -> Int { ((try? fm.contentsOfDirectory(atPath: home + "/projects/-tmp")) ?? []).filter { $0.hasPrefix(".") }.count }
        /// Where on the disk a file's beginning is.
        func place(_ p: String) -> Int64 {
            let f = open(p, O_RDONLY); defer { close(f) }
            var l = log2phys(l2p_flags: 0, l2p_contigbytes: 4096, l2p_devoffset: 0)
            return fcntl(f, F_LOG2PHYS_EXT, &l) == 0 ? l.l2p_devoffset : -1
        }
        func settle(_ done: () -> Bool) { let end = Date().addingTimeInterval(10); while !done(), Date() < end { ChatFilesTests.settle(0.02) } }

        let p1 = picture(1), p2 = picture(2), p3 = picture(3), p4 = picture(4)
        // A picture in a text that only looks like one, one that is nowhere else, the same one looked at twice, half a line at the end.
        let quoted = #"{\"data\":\"\#(p1)\"}"#, torn = #"{"type":"user","message":{"content":[{"type":"image","source":{"data":"\#(p1)"#
        func first(_ x: Bool) -> String { read(1, p1, again: x ? dot : p1) + note(1, x ? dot : p1) + say(2, quoted) }
        func second(_ x: Bool) -> String { mcp(3, p2, again: x ? dot : p2) + note(2, p3) + read(4, p1, again: x ? dot : p1) + note(3, x ? dot : p2) + "\n" }
        write(path(a), first(false) + second(false) + torn)
        let was = time(path(a)), freed = OnePicture.run([a])
        check("every repeat goes, and nothing else changes by a byte", text(path(a)) == first(true) + second(true) + torn, "\(text(path(a)).count)")
        check("it says how much that was, and the chat keeps its date", freed == 5 * (90_000 - dot.count) && abs(time(path(a)) - was) < 0.001, "\(freed)")
        settle { hidden(a) == 0 }
        check("nothing is left behind, and rights stay", hidden(a) == 0 && ((try? fm.attributesOfItem(atPath: path(a)))?[.posixPermissions] as? Int) == 0o600, "\(hidden(a))")
        check("a second time there is nothing to do", OnePicture.run([a]) == 0 && OnePicture.found([a]).isEmpty)

        // The accounts a chat was on each have it as far as it was then.
        write(path(a), first(false)); write(path(b), first(false) + second(false)); write(path(c), first(false) + say(9, "went on alone") + read(10, p1, again: p1))
        _ = OnePicture.run([a, b, c])
        check("an older copy is the beginning of the newer, and one that went on by itself keeps its own", text(path(a)) == first(true) && text(path(b)) == first(true) + second(true)
              && text(path(c)) == first(true) + say(9, "went on alone") + read(10, p1, again: dot), "\(text(path(a)).count) \(text(path(b)).count) \(text(path(c)).count)")
        check("they share their place on the disk", place(path(a)) > 0 && place(path(a)) == place(path(b)) && place(path(c)) == place(path(b)), "\(place(path(a))) \(place(path(b))) \(place(path(c)))")
        // It goes on in one of them.
        if let h = FileHandle(forWritingAtPath: path(b)) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data((read(11, p4, again: p4) + note(4, p1)).utf8)); try? h.close() }
        try? fm.setAttributes([.modificationDate: old], ofItemAtPath: path(b))
        check("what came since loses its repeats too, also of a picture from before", OnePicture.run([a, b, c]) == 2 * (90_000 - dot.count) && text(path(b)) == first(true) + second(true) + read(11, p4, again: dot) + note(4, dot), "\(text(path(b)).count)")
        check("and still shares what was there", place(path(a)) > 0 && place(path(a)) == place(path(b)))
        // An older copy that still has them (it came from somewhere else).
        write(path(c), first(false))
        _ = OnePicture.run([a, b, c])
        check("a copy that comes later with its repeats joins the others", text(path(c)) == first(true) && place(path(c)) == place(path(b)), "\(text(path(c)).count)")

        // When it waits.
        let whole = first(false) + second(false)
        func still(_ name: String, _ go: () -> Int) { let n = go(); settle { hidden(a) == 0 }; check(name, n == 0 && text(path(a)) == whole && hidden(a) == 0, "\(n) \(text(path(a)).count) \(hidden(a))") }
        write(path(a), whole)
        write(a + "/sessions/1.json", #"{"pid":\#(getpid()),"sessionId":"chat"}"#)
        still("a chat that is open waits") { OnePicture.run([a]) }
        write(a + "/sessions/1.json", #"{"pid":99999999,"sessionId":"chat"}"#)
        still("with no room on the disk it waits, and nothing is half done") { OnePicture.run([a], free: { 0 }) }
        still("one that is in the cloud waits") { OnePicture.run([a], kept: [path(a)]) }
        write(path(a), whole, at: Date().addingTimeInterval(-60))
        still("one written to a minute ago waits") { OnePicture.run([a]) }
        write(path(a), whole)
        var asked = 0
        let copy = OnePicture.Copy(path: path(a), folder: a + "/projects/-tmp", stamp: FileStamp.of(URL(fileURLWithPath: path(a)))!)
        let late = OnePicture.thin([copy], ready: {
            asked += 1
            if asked == 2, let h = FileHandle(forWritingAtPath: path(a)) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(say(20, "just now").utf8)); try? h.close() }
            return true
        })
        check("one that goes on meanwhile keeps every word", late == .later && text(path(a)) == whole + say(20, "just now"), "\(late)")
        write(path(a), whole)
        check("closed again, it is done", OnePicture.run([a]) > 0 && text(path(a)) == first(true) + second(true))
        // A subagent's own transcript, and the chat it belongs to.
        write(path(a, "chat/subagents/agent-1.jsonl"), whole)
        write(a + "/sessions/1.json", #"{"pid":\#(getpid()),"sessionId":"chat"}"#)
        let early = OnePicture.run([a]), closed = { try? fm.removeItem(atPath: a + "/sessions/1.json"); return OnePicture.run([a]) }()
        check("its agents' transcripts too, once the chat is closed", early == 0 && closed > 0 && text(path(a, "chat/subagents/agent-1.jsonl")) == first(true) + second(true), "\(early) \(closed)")

        // A move between a copy with and one without.
        func move(_ from: String, _ to: String) -> String {
            write(path(a, "m.jsonl"), from); write(path(b, "m.jsonl"), to, at: old.addingTimeInterval(-50))
            _ = Transcripts.put(path(a, "m.jsonl"), at: path(b, "m.jsonl"), through: b + "/projects/-tmp")
            return text(path(b, "m.jsonl"))
        }
        check("a chat that moves over an older copy with repeats has each message once", move(first(true) + second(true), first(false)) == first(true) + second(true))
        check("and the other way round", move(first(false) + second(false), first(true)) == first(false) + second(false))
        check("a copy that is further stays", move(first(true), first(false) + second(false)) == first(false) + second(false))

        // What the ledger read stays read.
        let l = UsageLedger(root + "/ledger.db"), us = [UsageRoot(kind: .claude, home: a, account: "claude:a")], f = path(a, "u.jsonl"), t = "2026-12-20T10:00:0"
        let spoke = UsageTests.line("m1", t + "1Z", sid: "u", input: 10)
        write(f, read(1, p1, again: p1) + spoke + read(2, p2, again: p2))
        l?.follow(f, us)
        _ = OnePicture.run([a], exchange: { l?.shortened($0()) })
        func off() -> Int { l?.one("SELECT off FROM file WHERE path=?", f) ?? -1 }
        let now = off(), size = OnePicture.size(f)
        if let h = FileHandle(forWritingAtPath: f) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(UsageTests.line("m2", t + "2Z", sid: "u", input: 10).utf8)); try? h.close() }
        let more = l?.follow(f, us)
        check("the usage of a chat is counted on from where it was", now == size && size < 200_000 && more == 1 && off() == OnePicture.size(f) && l?.one("SELECT count(*) FROM request") == 2, "\(now) \(size) \(more ?? -1)")
        write(f, spoke)
        check("and one written shorter by someone else is read again, counted once", l?.pending(us).contains { $0.path == f } == true && l?.follow(f, us) == 0 && off() == OnePicture.size(f), "\(off())")
        let k = dot.count, s = OnePicture.Shift([10..<(k + 20), (k + 30)..<(2 * k + 35)])
        check("where a place is afterwards", [0, 10, k + 20, k + 25, 2 * k + 35, 2 * k + 40].map { s($0) } == [0, 10, k + 10, k + 15, 2 * k + 20, 2 * k + 25])
    }

    /// The transcripts of these homes for real: for copies of them, before a release.
    static func real(_ homes: [String], _ log: (String) -> Void) {
        let all = OnePicture.found(homes), began = Date(), n = all.flatMap { $0 }.reduce(0) { $0 + $1.stamp.size }
        log("\(all.count) conversations, \(n / 1_000_000) MB with their copies")
        let freed = OnePicture.run(homes, now: { Date().addingTimeInterval(86_400) })
        log("\(freed / 1_000_000) MB of repeats gone in \(String(format: "%.1f", -began.timeIntervalSinceNow)) s, \(OnePicture.found(homes).count) conversations left")
    }
}
