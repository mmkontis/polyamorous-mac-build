import Foundation

/// The ledger, its prices and its arithmetic on made-up transcripts (UsageLedger.swift, UsageReport.swift, UsageRecorder.swift).
/// With --units, and alone with UNITS_ONLY=usage.
@MainActor
enum UsageTests {
    /// One line of a transcript, as Claude Code writes it.
    static func line(_ id: String, _ at: String, sid: String = "s1", model: String = "claude-opus-5-6", input: Int = 0, w1: Int = 0, w5: Int = 0, read: Int = 0, out: Int = 0, more: String = "") -> String {
        #"{"parentUuid":"p","isSidechain":false,"message":{"model":"\#(model)","id":"\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"a \"usage\":{ in words"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(w1 + w5),"cache_read_input_tokens":\#(read),"output_tokens":\#(out),"cache_creation":{"ephemeral_1h_input_tokens":\#(w1),"ephemeral_5m_input_tokens":\#(w5)}\#(more)}},"type":"assistant","timestamp":"\#(at)","cwd":"/tmp/harbor","sessionId":"\#(sid)"}"# + "\n"
    }
    static func codex(_ at: String, total: (Int, Int, Int), last: (Int, Int, Int), used: Double = 3, resets: Int = 1_798_930_402) -> String {
        func u(_ t: (Int, Int, Int)) -> String { #"{"input_tokens":\#(t.0),"cached_input_tokens":\#(t.1),"output_tokens":\#(t.2),"total_tokens":\#(t.0 + t.2)}"# }
        return #"{"timestamp":"\#(at)","ordinal":4,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(u(total)),"last_token_usage":\#(u(last))},"rate_limits":{"limit_id":"codex","primary":{"used_percent":\#(used),"window_minutes":10080,"resets_at":\#(resets)},"secondary":null}}}"# + "\n"
    }

    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report("usage: " + name, ok, detail) }
        func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }

        // Prices.
        let m = 1_000_000
        check("Opus 5.6: input 4, cache 5 and 8, read 0.20, output 20", near(UsagePrices.dollars("claude-opus-5-6", TokenCount(input: m, write5m: m, write1h: m, read: m, output: m)), 37.2))
        check("a name with a date or a window is its model", near(UsagePrices.dollars("claude-haiku-4-5-20251001", TokenCount(input: m)), 1) && near(UsagePrices.dollars("claude-opus-4-8[1m]", TokenCount(input: m)), 5))
        check("Haiku 5.5 costs five times as much over 100,000 tokens", near(UsagePrices.dollars("claude-haiku-5-5", TokenCount(input: 100_000)), 0.01) && near(UsagePrices.dollars("claude-haiku-5-5", TokenCount(input: 50_000, read: 50_001)), 0.025 + 50_001 * 0.05 / 1e6))
        check("fast is twice, in the US a tenth more, a search a cent", near(UsagePrices.dollars("claude-opus-5-5", TokenCount(input: m, output: m), fast: true), 48) && near(UsagePrices.dollars("claude-opus-5-6", TokenCount(input: m), us: true), 4.4) && near(UsagePrices.dollars("claude-opus-5-6", TokenCount(searches: 3)), 0.03))
        check("GPT-6.3 Astra, and its price over 272,000 tokens", near(UsagePrices.dollars("gpt-6.3-astra", TokenCount(input: 100_000, output: 10_000)), 1.2) && near(UsagePrices.dollars("gpt-6.3-astra", TokenCount(input: 300_000, output: 10_000)), 5.4))
        check("a model nobody listed has no price", UsagePrices.dollars("claude-new-9", TokenCount(input: m)) == nil)
        check("a Team seat with Max limits is 100 a month, paid by the year: 23 a week", UsagePrices.month(provider: "claude", plan: "team · Max 5x") == 100 && abs(UsagePrices.week(ofMonth: 100) - 23) < 0.01)
        check("the price field names the year's price and the month's", UsagePrices.words(provider: "claude", plan: "team · Max 5x") == "$100 is the price when you pay for a year, $125 month by month. Leave it empty for $100."
              && UsagePrices.words(provider: "claude", plan: "max · Max 20x").hasPrefix("The list price is $200, or less") && UsagePrices.words(provider: "claude", plan: nil) == "This plan has no list price here.")
        check("the other plans", UsagePrices.month(provider: "claude", plan: "max · Max 20x") == 200 && UsagePrices.month(provider: "codex", plan: "Prolite") == 100 && UsagePrices.month(provider: "codex", plan: "Plus") == 20 && UsagePrices.month(provider: "claude", plan: nil) == nil)
        check("a price you write: 99,50 and $99.5 are one, nothing is none", UsagePriceField.parse("99,50") == 99.5 && UsagePriceField.parse("$99.5") == 99.5 && UsagePriceField.parse("") == nil && UsagePriceField.parse("-3") == nil)

        // Reading what the CLIs write.
        check("times", UsageLedger.time("2026-12-27T14:07:16.443Z") == 1_798_380_436 && UsageLedger.time("2024-02-29T00:00:00Z") == 1_709_164_800 && UsageLedger.time("x") == nil, "\(UsageLedger.time("2026-12-27T14:07:16.443Z") ?? 0)")
        check("a subagent's file belongs to its chat", UsageLedger.family("-p/abc/subagents/agent-1.jsonl") == "abc" && UsageLedger.family("-p/abc/subagents/workflows/w/agent-1.jsonl") == "abc" && UsageLedger.family("-p/abc.jsonl") == "abc")
        check("both notes of a move name the account", UsageMoves.target("Continuing on 4@x.co · 4@x.co has capacity") == "4@x.co" && UsageMoves.target("Red hit its limit. 1@x.co has it from here.") == "1@x.co" && UsageMoves.target("Continuing") == nil)
        check("words", UsageWords.model("claude-opus-5-6") == "Opus 5.6" && UsageWords.model("gpt-6.3-astra") == "GPT-6.3 Astra" && UsageWords.money(1809.4) == "$1,809" && UsageWords.money(21.274) == "$21.27" && UsageWords.money(0.004) == "<$0.01" && UsageWords.tokens(3_381_000_000) == "3.4 billion",
              [UsageWords.model("gpt-6.3-astra"), UsageWords.money(1809.4), UsageWords.tokens(3_381_000_000)].joined(separator: " "))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func path(_ s: String) -> String { root.appendingPathComponent(s).path }
        func write(_ s: String, _ to: String, add: Bool = false) {
            let u = root.appendingPathComponent(to)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if add, let h = try? FileHandle(forWritingTo: u) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(s.utf8)); try? h.close() } else { try? Data(s.utf8).write(to: u) }
        }
        let roots = ["a", "b"].map { UsageRoot(kind: .claude, home: path($0), account: "claude:" + $0) }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard var l = UsageLedger(path("ledger.db")) else { check("the ledger opens", false); return }
        func spent(_ who: String) -> Double { var v = 0.0; l.each("SELECT sum(r.usd) FROM request r JOIN name n ON n.id=r.acct WHERE n.v=?", ["claude:" + who]) { v = $0.dbl(0) }; return v }
        func rows() -> Int { l.one("SELECT count(*) FROM request") }
        let f = "a/projects/-p/s1.jsonl"
        write(#"{"type":"api-request-blob","message":{"type":"assistant","usage":{"input_tokens":9}}}"# + "\n" + line("m1", "2026-12-20T10:00:00Z", input: m, out: 10) + line("m1", "2026-12-20T10:00:02Z", input: m, out: m), f)
        l.pending(roots).forEach { l.take($0) }
        check("a message told in two parts counts once, with all it wrote; a copy of a request doesn't", rows() == 1 && near(spent("a"), 24), "\(rows()) \(spent("a"))")
        let half = line("m2", "2026-12-20T10:01:00Z", input: m), cut = half.index(half.startIndex, offsetBy: 200)
        write(String(half[..<cut]), f, add: true); l.follow(path(f), roots)
        let before = rows()
        write(String(half[cut...]), f, add: true); l.follow(path(f), roots)
        check("a line still being written is read when it is whole", before == 1 && rows() == 2 && near(spent("a"), 28), "\(before) \(rows())")
        // The chat moves to b while the last line in a wasn't read yet, and goes on there.
        write(line("m3", "2026-12-20T10:02:00Z", input: m), f, add: true)
        let g = "b/projects/-p/s1.jsonl"
        write((try? String(contentsOfFile: path(f), encoding: .utf8)) ?? "", g)
        // On its way out the old CLI writes a line the copy doesn't have.
        write(#"{"type":"cost-state","totalCostUSD":32}"# + "\n", f, add: true)
        write(line("m4", "2026-12-20T10:03:00Z", input: m), g, add: true)
        var bytes = 0
        l.read = { bytes += $0 }
        l.follow(path(g), roots)
        l.read = { _ in }
        check("of a copy only what is new is read", bytes < 1600, "\(bytes) bytes")
        check("after a move each account has what was made on it", near(spent("a"), 32) && near(spent("b"), 4), "\(spent("a")) \(spent("b"))")
        write(line("k1", "2026-12-20T10:04:00Z", sid: "s1", model: "claude-haiku-5-5", input: 10_000), "b/projects/-p/s1/subagents/agent-1.jsonl")
        l.follow(path("b/projects/-p/s1/subagents/agent-1.jsonl"), roots)
        check("a subagent counts in its chat", l.one("SELECT count(DISTINCT chat) FROM request") == 1 && l.one("SELECT sum(sub) FROM request") == 1)
        write("{}\n", "c/projects/-p/s1.jsonl")
        l.follow(path("c/projects/-p/s1.jsonl"), roots)
        check("a folder that is nobody's stays unread", !l.knows(path("c/projects/-p/s1.jsonl")))
        let count = rows()
        l = UsageLedger(path("ledger.db")) ?? l
        check("opened again it has nothing left to read", l.pending(roots).isEmpty && rows() == count, "\(l.pending(roots).map(\.rel))")

        // Read after the fact: a began it, b had it from 10:01, a again from 10:03. The copies alone would say b, b, a.
        write(#"{"type":"session-owner","accountUuid":"a","sessionId":"s2"}"# + "\n" + line("n1", "2026-12-21T10:00:00Z", sid: "s2", input: m) + line("n2", "2026-12-21T10:01:30Z", sid: "s2", input: m), "b/projects/-p/s2.jsonl")
        write(((try? String(contentsOfFile: path("b/projects/-p/s2.jsonl"), encoding: .utf8)) ?? "") + line("n3", "2026-12-21T10:03:30Z", sid: "s2", input: m), "a/projects/-p/s2.jsonl")
        l.pending(roots).forEach { l.take($0) }
        func who() -> String { var v = ""; l.each("SELECT n.v FROM request r JOIN name n ON n.id=r.acct JOIN chat c ON c.id=r.chat WHERE c.sid='s2' ORDER BY r.t") { v += $0.str(0).suffix(1) }; return v }
        let guess = who(), t0 = Double(UsageLedger.time("2026-12-21T10:01:00Z")!)
        l.settle(chat: "s2", moves: [(Date(timeIntervalSince1970: t0), "claude:b"), (Date(timeIntervalSince1970: t0 + 120), "claude:a")])
        check("the app's notes put right who paid", guess == "bba" && who() == "aba", guess + " " + who())

        // Codex.
        let cx = UsageRoot(kind: .codex, home: path("x"), account: "codex:x")
        let head = #"{"timestamp":"2026-12-22T10:00:00Z","type":"session_meta","payload":{"id":"c1","cwd":"/tmp/harbor","creator_account_id":"acc"}}"# + "\n" + #"{"timestamp":"2026-12-22T10:00:01Z","type":"turn_context","payload":{"cwd":"/tmp/harbor","model":"gpt-6.3-astra"}}"# + "\n"
        let one = codex("2026-12-22T10:00:05Z", total: (100_000, 50_000, 1000), last: (100_000, 50_000, 1000)), two = codex("2026-12-22T10:01:00Z", total: (210_000, 150_000, 3000), last: (110_000, 100_000, 2000), used: 4)
        write(head + one + one + two, "x/sessions/2026/rollout-1.jsonl")
        write(head + one + two + codex("2026-12-22T11:00:00Z", total: (220_000, 150_000, 3000), last: (10_000, 0, 0), used: 4), "x/sessions/2026/rollout-2.jsonl")
        l.pending([cx]).forEach { l.take($0) }
        var usd = 0.0; l.each("SELECT sum(r.usd) FROM request r JOIN name n ON n.id=r.acct WHERE n.v='codex:acc'") { usd = $0.dbl(0) }
        let want = (50_000 * 8 + 50_000 * 0.4 + 1000 * 40 + 10_000 * 8 + 100_000 * 0.4 + 2000 * 40 + 10_000 * 8) / 1e6
        check("Codex: told twice and copied into a fork, each request counts once", near(usd, want), "\(usd) \(want)")
        check("Codex: its limits are kept with it", l.one("SELECT count(*) FROM sample s JOIN name n ON n.id=s.acct WHERE n.v='codex:acc' AND win='week'") == 2)

        // The part of a subscription.
        let w0 = 1_800_000_000, r1 = w0 + 86400, r2 = r1 + 7 * 86400
        let who1 = l.name("claude:z")
        for (t, u, r) in [(0, 40.0, r1), (600, 60, r1), (700, 57, r1), (800, 60, r1), (900, 62, r1), (90_000, 5, r2), (91_000, 9, r2)] { l.sample(who1, "week", w0 + t, u, r) }
        let up = l.rise(who1, w0 + 1, w0 + 100_000)
        check("the rise of a week: an older number between newer ones adds nothing, a new week begins again", near(up?.percent, 22 + 9), "\(String(describing: up))")
        write(line("z1", "2027-01-15T08:10:00Z", sid: "z", input: m * 10), "z/projects/-p/z.jsonl")
        let zr = UsageRoot(kind: .claude, home: path("z"), account: "claude:z")
        l.pending([zr]).forEach { l.take($0) }
        let acc = UsageAccount(key: "claude:z", name: "z", provider: "claude", plan: "team · Max 5x", month: 125, used: 9, resets: nil)
        let rep = l.report(from: Date(timeIntervalSince1970: Double(w0) - 1), to: Date(timeIntervalSince1970: Double(w0) + 100_000), hours: true, accounts: [acc])
        check("31 % of a week of 28.75 is 8.91 of the subscription, beside 40 dollars of API", abs(rep.paid - 0.31 * 28.7475) < 0.01 && near(rep.all.usd, 40) && abs((rep.worth ?? 0) - 40 / 8.9117) < 0.01, "\(rep.paid) \(rep.all.usd) \(rep.worth ?? 0)")
        let sum = rep.bars.map(\.usd).reduce(0, +)
        check("the bars, models, chats and accounts all add up to the whole", near(sum, rep.all.usd) && near(rep.models.map(\.sum.usd).reduce(0, +), rep.all.usd) && near(rep.chats.map(\.sum.usd).reduce(0, +), rep.all.usd) && near(rep.accounts.map(\.sum.usd).reduce(0, +) + rep.others.usd, rep.all.usd))
        let live = l.now(Date(timeIntervalSince1970: Double(UsageLedger.time("2027-01-15T08:20:00Z")!)), today: Date(timeIntervalSince1970: Double(w0)))
        check("right now: 40 dollars in the last quarter of an hour are 160 an hour", near(live.hourly, 160) && live.chats.count == 1 && live.minutes.count == 60 && near(live.minutes[49], 40), "\(live.hourly) \(live.minutes.firstIndex { $0 > 0 } ?? -1)")

        // A full disk: nothing is half counted, and all of it is once there is room.
        let many = (0..<3000).map { line("f\($0)", "2027-01-16T08:10:00Z", sid: "f", input: m) }.joined()
        write(many, "f/projects/-p/f.jsonl")
        let fr = UsageRoot(kind: .claude, home: path("f"), account: "claude:f"), had = rows()
        l.cap(1)
        l.pending([fr]).forEach { l.take($0) }
        let full = (rows() - had, l.trouble, l.pending([fr]).count)
        l.cap(0); l.trouble = false
        l.pending([fr]).forEach { l.take($0) }
        check("a full disk: nothing is half counted, and all of it is once there is room", full == (0, true, 1) && rows() - had == 3000 && near(spent("f"), 12000) && !l.trouble && l.pending([fr]).isEmpty
              && l.one("SELECT sum(n) FROM slot") == rows(), "\(full) \(rows() - had) \(spent("f"))")

        // As it happens: a line written to a transcript is in what the page shows a moment later.
        let rec = UsageRecorder.shared
        guard !rec.running else { return }
        let own = [UsageRoot(kind: .claude, home: path("a"), account: "claude:a"), UsageRoot(kind: .claude, home: path("b"), account: "claude:b")]
        rec.start(at: root.appendingPathComponent("live"), watching: [own[0]])
        rec.watch(own)
        func wait(_ s: Double, _ ok: () -> Bool) -> Double? {
            let t = Date()
            while -t.timeIntervalSinceNow < s { if ok() { return -t.timeIntervalSinceNow }; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return nil
        }
        let ready = wait(20) { rec.reading == nil && rec.tick > 0 }
        let iso = ISO8601DateFormatter().string(from: Date())
        let was = rec.now.today
        write(line("live1", iso, sid: "s1", input: m), g, add: true)
        let took = wait(20) { rec.now.today > was + 3.9 }
        check("a request is counted a few seconds after it was written", ready != nil && took.map { $0 < 10 } == true && near(rec.now.hourly, 16), "\(ready ?? -1) s to read, \(took.map { String(format: "%.1f", $0) } ?? "never") s, \(rec.now.hourly)")
        // The same with the recorder: it tries again by itself.
        UsageRecorder.again = 1
        rec.ledger?.cap(1)
        write(many.replacingOccurrences(of: "2027-01-16T08:10:00Z", with: iso), "a/projects/-p/f.jsonl")
        let none = wait(5) { rec.now.today > was + 100 } == nil
        rec.ledger?.cap(0)
        let healed = wait(20) { rec.now.today > was + 12000 }
        check("after a full disk the recorder goes on by itself", none && healed != nil, "\(none) \(healed ?? -1), \(rec.now.today - was) dollars, \(rec.ledger?.one("SELECT count(*) FROM request") ?? -1) requests, trouble \(rec.ledger?.trouble ?? false), reading \(rec.reading ?? -1), \(rec.ledger?.pending(own).count ?? -1) to read")
        UsageRecorder.again = 60
        rec.stop()
    }
}
