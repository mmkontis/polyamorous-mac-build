import Foundation

// What the ledger says of a stretch of time: the dollars at the API's prices, how much of the subscriptions' weekly limits went
// into it, and that part of their price.

/// One account as whoever asks knows it: its key in the ledger, its name, its plan and what a month of it costs.
struct UsageAccount: Equatable {
    var key: String, name: String, provider: String, plan: String?
    var month: Double?
    /// Percent of the week used now, and when it resets, as last read.
    var used: Double?, resets: Date?
    var week: Double? { month.map(UsagePrices.week(ofMonth:)) }
}

struct UsageReport: Equatable {
    struct Sum: Equatable {
        var usd = 0.0, tokens = 0, requests = 0, unpriced = 0
        static func += (a: inout Sum, b: Sum) { a.usd += b.usd; a.tokens += b.tokens; a.requests += b.requests; a.unpriced += b.unpriced }
    }
    struct Account: Equatable, Identifiable {
        var id: String { of.key }
        var of: UsageAccount
        var sum = Sum()
        /// Percent of weekly limits used in this time: two full weeks are 200.
        var percent: Double?
        /// Part of it lies before the first reading of the limit, and is worked out from the dollars.
        var guessed = false
        /// API dollars one percent of the week has bought.
        var perPercent: Double?
        /// The part of the subscription's price that percent stands for.
        var paid: Double? { percent.flatMap { p in of.week.map { p / 100 * $0 } } }
    }
    struct Line: Equatable, Identifiable { var id: String { name }; var name: String; var sum: Sum }
    struct Chat: Equatable, Identifiable { var id: String { sid }; var sid: String, cwd: String, sum: Sum, last: Date }
    struct Bar: Equatable, Identifiable { var id: String { "\(Int(at.timeIntervalSince1970)) \(name)" }; var at: Date, name: String, usd: Double }

    var from: Date, to: Date
    var all = Sum()
    var accounts: [Account] = []
    /// What was spent on accounts nobody here knows any more, and before the CLIs said whose a request was.
    var others = Sum()
    var models: [Line] = []
    var chats: [Chat] = []
    var projects: [Line] = []
    var bars: [Bar] = []
    /// Input told apart, for the note on what the cache saved.
    var fresh = 0, cached = 0, output = 0

    var percentKnown: Bool { accounts.contains { $0.percent != nil } }
    /// Subscription money used, and what the same accounts' limits of that time cost.
    var paid: Double { accounts.compactMap(\.paid).reduce(0, +) }
    /// API dollars of the accounts whose used part is known, over that part's price.
    var worth: Double? {
        let k = accounts.filter { ($0.paid ?? 0) > 0 }, p = k.compactMap(\.paid).reduce(0, +)
        return p > 0.5 ? k.map(\.sum.usd).reduce(0, +) / p : nil
    }
    var guessed: Bool { accounts.contains { $0.guessed && $0.percent != nil } }
}

/// What is being spent right now.
struct UsageNow: Equatable {
    struct Chat: Equatable, Identifiable { var id: String { sid }; var sid: String, cwd: String, usd: Double, requests: Int, last: Date }
    /// Dollars of the last quarter of an hour, as an hour's.
    var hourly = 0.0
    var today = 0.0
    /// Each of the last 60 minutes, oldest first.
    var minutes: [Double] = []
    var chats: [Chat] = []
    var last: Date?
}

extension UsageLedger {
    private static let sums = "sum(r.usd), sum(r.tokens), sum(r.n), sum(r.unpriced)"
    private func sum(_ r: Row, _ i: Int) -> UsageReport.Sum { .init(usd: r.dbl(i), tokens: r.int(i + 1), requests: r.int(i + 2), unpriced: r.int(i + 3)) }

    func first() -> Date? { let t = one("SELECT min(t) FROM slot"); return t > 0 ? Date(timeIntervalSince1970: Double(t)) : nil }

    /// The rise of an account's weekly limit between two moments, also over its resets, and since when it is known. Each week is
    /// followed by its own reset: chats side by side tell an older number after a newer one, and Codex's of a week that is over.
    func rise(_ acct: Int64, _ from: Int, _ to: Int) -> (percent: Double, since: Int)? {
        let week = 7 * 86400
        var weeks: [(reset: Int, high: Double)] = [], up = 0.0, since: Int?
        each("SELECT t, used, resets FROM sample WHERE acct=? AND win='week' AND t>=? AND t<? ORDER BY t", [acct, from - week, to]) { r in
            let t = r.int(0), u = r.dbl(1), s = r.int(2)
            func add(_ v: Double) { if t >= from, v > 0 { up += v } }
            if s > 0, let k = weeks.lastIndex(where: { abs($0.reset - s) < 43200 }) { add(u - weeks[k].high); weeks[k].high = max(weeks[k].high, u) }
            else if let k = weeks.indices.last, s == 0 || weeks[k].reset == 0, !(u < weeks[k].high / 2 && weeks[k].high > 5) {
                // The older readings don't say when their week ends: it is the same one until the number falls by half.
                add(u - weeks[k].high)
                weeks[k] = (max(weeks[k].reset, s), max(weeks[k].high, u))
            } else {
                // A week that began in this time counts from nothing, one from before from what is known first.
                if !weeks.isEmpty || s - week >= from { add(u) }
                if since == nil { since = max(from, s - week >= from ? s - week : t) }
                weeks.append((s, u))
            }
        }
        return since.map { (up, $0) }
    }

    private func spent(_ acct: Int64, _ from: Int, _ to: Int) -> Double {
        var v = 0.0
        each("SELECT sum(usd) FROM slot WHERE t>=? AND t<? AND acct=?", [from, to, acct]) { v = $0.dbl(0) }
        return v
    }

    /// API dollars one percent of the running week has bought; of the last 30 days while too little of it is used.
    private func perPercent(_ acct: Int64, _ a: UsageAccount, _ to: Int) -> (usd: Double, percent: Double)? {
        if let u = a.used, let r = a.resets, u >= 5 { let v = spent(acct, Int(r.timeIntervalSince1970) - 7 * 86400, to); if v > 0 { return (v, u) } }
        guard let r = rise(acct, to - 30 * 86400, to), r.percent >= 5 else { return nil }
        return (spent(acct, r.since, to), r.percent)
    }

    func report(from: Date, to: Date, hours: Bool, accounts: [UsageAccount]) -> UsageReport {
        let a = Int(from.timeIntervalSince1970), b = Int(to.timeIntervalSince1970)
        var out = UsageReport(from: from, to: to)
        var known: [Int64: Int] = [:]
        for k in accounts { let id = name(k.key); if known[id] == nil { known[id] = out.accounts.count; out.accounts.append(.init(of: k)) } }
        each("SELECT r.acct, \(Self.sums), sum(r.fresh), sum(r.cached), sum(r.output) FROM slot r WHERE r.t>=? AND r.t<? GROUP BY r.acct", [a, b]) { r in
            let s = sum(r, 1)
            out.all += s
            out.fresh += r.int(5); out.cached += r.int(6); out.output += r.int(7)
            if let i = known[Int64(r.int(0))] { out.accounts[i].sum += s } else { out.others += s }
        }
        // What a percent buys: each account's own, or that of the others with the same plan while too little of it is read.
        var rate: [Int: Double] = [:], plans: [String: (Double, Double)] = [:]
        for (id, i) in known {
            guard let p = perPercent(id, out.accounts[i].of, b) else { continue }
            rate[i] = p.usd / p.percent
            let k = out.accounts[i].of.provider + (out.accounts[i].of.plan ?? ""), o = plans[k] ?? (0, 0)
            plans[k] = (o.0 + p.usd, o.1 + p.percent)
        }
        for (id, i) in known {
            let of = out.accounts[i].of, same = plans[of.provider + (of.plan ?? "")].flatMap { $0.1 > 0 ? $0.0 / $0.1 : nil }
            out.accounts[i].perPercent = rate[i]
            let r = rise(id, a, b), first = r?.since ?? b
            var percent = r?.percent
            // Used before the limit was read for the first time.
            let early = first > a ? spent(id, a, first) : 0
            if early > 0, let k = rate[i] ?? same, k > 0 { percent = (percent ?? 0) + early / k; out.accounts[i].guessed = early / k > 1 }
            out.accounts[i].percent = percent
        }
        each("SELECT n.v, \(Self.sums) FROM slot r JOIN name n ON n.id=r.model WHERE r.t>=? AND r.t<? GROUP BY r.model ORDER BY 2 DESC", [a, b]) { out.models.append(.init(name: $0.str(0), sum: sum($0, 1))) }
        each("SELECT c.sid, c.cwd, \(Self.sums), max(r.t) FROM slot r JOIN chat c ON c.id=r.chat WHERE r.t>=? AND r.t<? GROUP BY r.chat ORDER BY 3 DESC LIMIT 40", [a, b]) {
            out.chats.append(.init(sid: $0.str(0), cwd: $0.str(1), sum: sum($0, 2), last: Date(timeIntervalSince1970: $0.dbl(6))))
        }
        each("SELECT coalesce(c.cwd,''), \(Self.sums) FROM slot r JOIN chat c ON c.id=r.chat WHERE r.t>=? AND r.t<? GROUP BY c.cwd ORDER BY 2 DESC", [a, b]) { out.projects.append(.init(name: $0.str(0), sum: sum($0, 1))) }
        // By the hour from `from` on, or by the day as the clock here has it, also over a change of the clocks.
        let cal = Calendar.current, slot = hours ? "(r.t-?)/3600" : "date(r.t+0*?,'unixepoch','localtime')"
        each("SELECT \(slot), n.v, sum(r.usd) FROM slot r JOIN name n ON n.id=r.model WHERE r.t>=? AND r.t<? GROUP BY 1, r.model ORDER BY 1", [a, a, b]) {
            var at = from.addingTimeInterval(Double($0.int(0)) * 3600)
            if !hours {
                let d = $0.str(0).split(separator: "-").compactMap { Int($0) }
                guard d.count == 3, let day = cal.date(from: DateComponents(year: d[0], month: d[1], day: d[2])) else { return }
                at = day
            }
            out.bars.append(.init(at: at, name: $0.str(1), usd: $0.dbl(2)))
        }
        return out
    }

    func now(_ at: Date = Date(), today: Date) -> UsageNow {
        let t = Int(at.timeIntervalSince1970)
        var out = UsageNow()
        each("SELECT sum(usd) FROM slot WHERE t>=? AND t<=?", [Int(today.timeIntervalSince1970), t]) { out.today = $0.dbl(0) }
        out.minutes = Array(repeating: 0, count: 60)
        each("SELECT (?-t)/60, sum(usd) FROM request WHERE t>? AND t<=? GROUP BY 1", [t, t - 3600, t]) { let k = 59 - $0.int(0); if out.minutes.indices.contains(k) { out.minutes[k] = $0.dbl(1) } }
        out.hourly = out.minutes.suffix(15).reduce(0, +) * 4
        each("SELECT c.sid, c.cwd, sum(r.usd), count(*), max(r.t) FROM request r JOIN chat c ON c.id=r.chat WHERE r.t>? AND r.t<=? GROUP BY r.chat ORDER BY 3 DESC", [t - 900, t]) {
            out.chats.append(.init(sid: $0.str(0), cwd: $0.str(1), usd: $0.dbl(2) * 4, requests: $0.int(3), last: Date(timeIntervalSince1970: $0.dbl(4))))
        }
        let l = one("SELECT max(t) FROM request")
        out.last = l > 0 ? Date(timeIntervalSince1970: Double(l)) : nil
        return out
    }
}
