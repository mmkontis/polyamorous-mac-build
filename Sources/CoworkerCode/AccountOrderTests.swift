import Foundation

/// Which account goes first (Router.swift), an order of your own, and what the CLI says of a limit (Limits.swift). With --units, and
/// alone with UNITS_ONLY=limits. The first case is this Mac on 26 Dec 2026, 18:11, when two accounts with 5 % of their week stood unused.
@MainActor
enum AccountOrderTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report("accounts: " + name, ok, detail) }
        let model = AppModel.shared, usage = model.usage, store = model.sessions, d = UserDefaults.standard
        let now = Date(), hour = 3600.0
        func acct(_ n: String, _ p: Provider = .claude) -> Account { Account(id: "\(p.rawValue):/tmp/order/\(n)", provider: p, home: "/tmp/order/" + n, host: nil, name: n, email: n + "@test.example") }
        func read(_ five: Double, _ fiveIn: Double?, _ week: Double, _ weekIn: Double?, until: Double? = nil, at: Double = 0, source: String = "usage API") -> LimitSnapshot {
            LimitSnapshot(at: now.addingTimeInterval(at * hour), windows: [
                LimitWindow(key: "five_hour", label: "5h", used: 100 - five, resetsAt: fiveIn.map { now.addingTimeInterval($0 * hour) }, minutes: 300),
                LimitWindow(key: "seven_day", label: "Week", used: 100 - week, resetsAt: weekIn.map { now.addingTimeInterval($0 * hour) }, minutes: 10080),
            ], plan: nil, status: nil, error: nil, source: source, limitedUntil: until.map { now.addingTimeInterval($0 * hour) })
        }
        let names = ["miatrou", "minas-u", "1-u", "minas-h", "1-h", "greece", "3-h", "4-h", "2-h"]
        let accounts = names.map { acct($0) }
        func id(_ n: String) -> String { "claude:/tmp/order/" + n }
        let saved = model.accounts.setForTests(accounts), snaps = usage.snapshots, readings = usage.history
        let order = d.object(forKey: AccountOrder.key(.claude)), hook = store.limitMoveHook
        defer {
            model.accounts.restoreForTests(saved)
            usage.setForTests(snaps, readings)
            // Removed, not set back: `object(forKey:)` gives the registered default, and written down it counted for every test run
            // on this Mac, of other builds too (26 Dec 2026).
            d.removeObject(forKey: Prefs.reserve); d.set(order, forKey: AccountOrder.key(.claude))
            store.limitMoveHook = hook
            Router.forgetComing()
        }
        d.set(1.0, forKey: Prefs.reserve); d.removeObject(forKey: AccountOrder.key(.claude))
        Router.forgetComing()
        func today() {
            usage.setForTests([
                id("miatrou"): read(97, 2.6, 99, 151.8), id("minas-u"): read(7, 4.3, 3, 65.8), id("1-u"): read(0, 1.8, 79, 150.8, until: 1.8),
                id("minas-h"): read(0, 1, 33, 99.8, until: 1), id("1-h"): read(0, 3.6, 8, 11.8, until: 3.6), id("greece"): read(100, nil, 5, 41.8),
                id("3-h"): read(100, nil, 5, 0.8), id("4-h"): read(0, 3.6, 48, 82.8, until: 3.6), id("2-h"): read(1, 1.1, 13, 23.8, until: 1.1),
            ])
        }
        func line(_ at: Date = now) -> [String] { Router.outlooks(provider: .claude, now: at).filter(\.usable).map(\.account.name) }
        func first(_ at: Date = now) -> String { line(at).first ?? "-" }

        // MARK: which one goes first
        today()
        check("5 % of a week that ends in 48 minutes goes first", first() == "3-h", "\(line())")
        check("5 % left for two days is used too, and no account with room is left out", Set(line()) == ["3-h", "miatrou", "greece", "minas-u"], "\(line())")
        let all = Router.outlooks(provider: .claude, now: now)
        check("the ones that can't run stand at the end, the first one back first", all.suffix(5).map(\.account.name) == ["minas-h", "2-h", "1-u", "1-h", "4-h"] || all.suffix(5).first?.account.name == "minas-h", "\(all.map(\.account.name))")
        check("it says why", all.first?.reason.contains("so it goes first") == true && all.first?.ends != nil, all.first?.reason ?? "-")
        // Four hours later every 5-hour window is new: the two that end within a day go before the others, the sooner one first.
        let later = now.addingTimeInterval(4 * hour)
        check("later the 8 % and the 13 % that end within a day go first, in that order", Array(line(later).prefix(2)) == ["1-h", "2-h"], "\(line(later))")
        usage.setForTests([id("miatrou"): read(100, nil, 40, 100), id("4-h"): read(100, nil, 60, 30), id("1-u"): read(100, nil, 90, 160)])
        check("of those with more than a day, the one with the most left per hour", Array(line().prefix(3)) == ["4-h", "1-u", "miatrou"], "\(line())")
        usage.setForTests([id("miatrou"): read(100, nil, 0.4, 10), id("4-h"): read(100, nil, 60, 100)])
        check("a week with nothing left is out, whatever it ends", !line().contains("miatrou") && first() == "4-h", "\(line())")
        usage.setForTests([id("miatrou"): read(1, 2, 60, 100), id("4-h"): read(2, 2, 60, 100)])
        check("the reserve counts for five hours", !line().contains("miatrou") && line().contains("4-h"), "\(line())")
        d.set(30.0, forKey: Prefs.reserve)
        usage.setForTests([id("miatrou"): read(100, nil, 5, 10)])
        check("and never for a week, which is used to its end", first() == "miatrou", "\(line())")
        d.set(1.0, forKey: Prefs.reserve)
        usage.setForTests([id("miatrou"): read(100, nil, 50, 100)])
        check("one nobody has read yet comes after those whose room is known", first() == "miatrou" && line().count == accounts.count, "\(line())")

        // MARK: chats that work at once
        today()
        func chats(_ n: Int) -> [AgentSession] { (0..<n).map { _ in AgentSession(provider: .claude, title: "c", accountId: "", cwd: "/tmp") } }
        let some = chats(14)
        var went: [String: Int] = [:]
        usage.setForTests([id("miatrou"): read(100, 5, 99, 150), id("4-h"): read(100, 5, 90, 150), id("1-u"): read(100, 5, 80, 150), id("3-h"): read(100, nil, 5, 0.8)])
        model.accounts.setForTests(accounts.filter { ["miatrou", "4-h", "1-u", "3-h"].contains($0.name) })
        for s in some { if let o = Router.pick(.claude) { went[o.account.name, default: 0] += 1; Router.sent(s, to: o.account.id) } }
        check("fourteen chats at one limit fill the accounts one by one: two on the 5 % that end first, then five on each", went == ["3-h": 2, "miatrou": 5, "4-h": 5, "1-u": 2], "\(went)")
        Router.forgetComing()
        check("those on their way are forgotten after a minute", { Router.sent(some[0], to: id("3-h"), now: now.addingTimeInterval(-61)); return Router.atWork(now: now)[id("3-h")] == nil }(), "")
        Router.forgetComing()
        model.accounts.setForTests(accounts)

        // MARK: when a chat moves
        func chat(on n: String, quiet: Double) -> AgentSession {
            let s = AgentSession(provider: .claude, title: "c", accountId: id(n), cwd: "/tmp")
            s.updated = now.addingTimeInterval(-quiet * hour)
            return s
        }
        today()
        check("a chat at work stays while its account has room", Router.shouldMove(chat(on: "miatrou", quiet: 0.1), lastMove: nil, now: now) == nil, "")
        let cold = Router.shouldMove(chat(on: "miatrou", quiet: 2), lastMove: nil, now: now)
        check("one you come back to later moves to what expires", cold?.0.account.name == "3-h" && cold?.1.contains("week ends sooner") == true, cold?.1 ?? "-")
        check("but not twice in half an hour", Router.shouldMove(chat(on: "miatrou", quiet: 2), lastMove: now.addingTimeInterval(-600), now: now) == nil, "")
        check("off a full account it moves at once", Router.shouldMove(chat(on: "4-h", quiet: 0), lastMove: now, now: now)?.0.account.name == "3-h", "")

        // MARK: what counts as the CLI's word
        d.set(5.0, forKey: Prefs.reserve)
        today()
        usage.snapshots[id("greece")]?.windows[0].used = 20
        usage.markLimited(id("greece"), text: nil, now: now)
        let mark = usage.snapshots[id("greece")]?.limitedUntil.map { $0.timeIntervalSince(now) } ?? 0
        check("told without a time, 5 % left of a week isn't taken for its end", abs(mark - 1800) < 1, "\(mark)")
        d.set(1.0, forKey: Prefs.reserve)
        today()
        store.limitMoveHook = { _, _ in }
        let s = chat(on: "1-u", quiet: 0)
        s.state = .running
        usage.snapshots[id("1-u")]?.limitedUntil = nil
        store.limitHit(s, guess: true)
        check("what the app only works out itself is never kept as the CLI's word", usage.snapshots[id("1-u")]?.limitedUntil == nil && usage.snapshots[id("1-u")]?.status == nil, "")
        Router.forgetComing()

        func told(_ ago: Double?, _ reading: LimitSnapshot) -> Bool {
            var old = read(100, nil, 5, 41.8, until: 41.8)
            old.status = "rejected"; old.limitedAt = ago.map { now.addingTimeInterval(-$0) }
            usage.snapshots[id("greece")] = old
            usage.ingest(id("greece"), reading)
            return usage.snapshots[id("greece")]?.limitedUntil != nil
        }
        let fine = read(100, nil, 5, 41.8)
        check("a reading with room, ten minutes after, ends a limit", !told(700, fine) && line().contains("greece"), "\(line())")
        check("one of the builds before, which has no time, too", !told(nil, fine), "")
        check("a reading right after it may lag behind: the limit stays", told(60, fine), "")
        check("a reading that shows it used up keeps it", told(700, read(100, nil, 0, 41.8)) && told(700, read(1, 2, 50, 41.8)), "")
        check("a chat's own numbers don't end it", told(700, read(100, nil, 5, 41.8, source: "session")), "")
        usage.ingestClaudeEvent(id("greece"), ["status": "allowed_warning", "rateLimitType": "seven_day", "utilization": 0.95, "resetsAt": now.addingTimeInterval(41.8 * hour).timeIntervalSince1970])
        check("an answer does", usage.snapshots[id("greece")]?.limitedUntil == nil && usage.snapshots[id("greece")]?.limitedAt == nil, "")

        // MARK: how fast it goes
        func pace(_ u: [Double]) -> Double? {
            usage.setForTests([:], [id("1-u"): ["five_hour": u.enumerated().map { .init(t: now.addingTimeInterval(Double($0 - u.count + 1) * 600), u: $1) }]])
            return usage.burnRate(id("1-u"), "five_hour", lookback: 2 * hour, now: now)
        }
        check("numbers that chats side by side tell late don't count twice", pace([50, 56, 53, 57, 54, 60, 62]) == 12, "\(pace([50, 56, 53, 57, 54, 60, 62]) ?? -1)")
        check("a reset in between counts what came after it", pace([90, 96, 0, 4, 8, 12, 18]) == 24, "\(pace([90, 96, 0, 4, 8, 12, 18]) ?? -1)")

        // MARK: an order of your own
        today()
        check("on Auto until you drag one", AccountOrder.ids(.claude) == nil && AccountOrder.place(accounts[0]) == nil, "")
        AccountOrder.set(.claude, ["minas-u", "4-h", "greece", "miatrou", "3-h"].map(id))
        check("your order counts, without those that can't run", line() == ["minas-u", "greece", "miatrou", "3-h"], "\(line())")
        AccountOrder.set(.claude, ["minas-u", "greece", "miatrou", "3-h"].map(id))
        let two = chats(2), one = Router.pick(.claude)
        Router.sent(two[0], to: one?.account.id ?? "")
        check("what you put first gets a chat with 3 % left, and the second chat goes to the next one", one?.account.name == "minas-u" && first() == "greece", "\(one?.account.name ?? "-") \(line())")
        Router.forgetComing()
        AccountOrder.set(.claude, ["minas-u", "4-h", "greece", "miatrou", "3-h"].map(id))
        let shown = AccountOrder.shown(Router.outlooks(provider: .claude, now: now), .claude).map(\.account.name)
        check("the page shows it as you made it, new accounts last", Array(shown.prefix(5)) == ["minas-u", "4-h", "greece", "miatrou", "3-h"] && shown.count == accounts.count, "\(shown)")
        check("and it says the number", Router.outlooks(provider: .claude, now: now).first { $0.account.name == "greece" }?.reason.contains("number 3 in your order") == true, "")
        check("moved down, up and nowhere", AccountOrder.moved(["a", "b", "c", "d"], "a", to: "c") == ["b", "c", "a", "d"] && AccountOrder.moved(["a", "b", "c", "d"], "d", to: "b") == ["a", "d", "b", "c"]
              && AccountOrder.moved(["a", "b"], "a", to: "a") == ["a", "b"] && AccountOrder.moved(["a", "b"], "x", to: "a") == ["a", "b"], "")
        check("one step from the menu, and none past the ends", AccountOrder.stepped(["a", "b", "c"], "b", by: -1) == ["b", "a", "c"] && AccountOrder.stepped(["a", "b", "c"], "c", by: 1) == ["a", "b", "c"], "")
        let drag = AccountDrag.shared
        _ = drag.begin(id("3-h"), in: ["miatrou", "4-h", "3-h"].map(id))
        drag.over(id("4-h")); drag.over(id("miatrou"))
        check("a pull over the rows moves it at once and keeps nothing yet", drag.order == ["3-h", "miatrou", "4-h"].map(id) && AccountOrder.ids(.claude)?.first == id("minas-u"), "\(drag.order)")
        drag.end()
        check("let go nowhere, the order is as it was", drag.id == nil && AccountOrder.ids(.claude)?.first == id("minas-u"), "")
        _ = drag.begin(id("3-h"), in: ["miatrou", "4-h", "3-h"].map(id))
        drag.over(id("miatrou")); drag.drop(.claude)
        check("dropped, it is kept", AccountOrder.ids(.claude) == ["3-h", "miatrou", "4-h"].map(id), "\(AccountOrder.ids(.claude) ?? [])")
        AccountOrder.set(.claude, nil)
        check("Auto takes over again", AccountOrder.ids(.claude) == nil && first() == "3-h", "\(line())")

        // MARK: what the rows say
        func cell(_ n: String, _ l: StripLimit) -> LimitCell { LimitCell(Router.outlooks(provider: .claude, now: now).first { $0.account.name == n }!, l, now: now) }
        check("the limit that stops an account is red, the other only fainter", cell("1-u", .five).out && !cell("1-u", .week).out && cell("1-u", .week).faint && !cell("miatrou", .five).out && !cell("miatrou", .five).faint, "")
        usage.snapshots[id("greece")] = read(100, nil, 5, 41.8, until: 41.8)
        check("a week the CLI says is over is red, not its untouched five hours", cell("greece", .week).out && cell("greece", .five).faint && !cell("greece", .five).out, "")
        check("colors: untouched, some, nearly gone, gone", LimitTone(100) == .whole && LimitTone(60) == .fine && LimitTone(19) == .low && LimitTone(0.2) == .out && LimitTone(40, out: true) == .out, "")
        check("left or used, never 0 % of what still works", LimitNumber.percent(97, used: false) == 97 && LimitNumber.percent(97, used: true) == 3 && LimitNumber.percent(0.6, used: false) == 1 && LimitNumber.percent(99.2, used: false) == 99 && LimitNumber.percent(0, used: true) == 100, "")
    }
}
