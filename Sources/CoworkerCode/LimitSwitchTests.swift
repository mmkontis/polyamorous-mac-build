import Foundation

/// Offline checks for the automatic account switch at a usage limit (run with --units, on a scratch data folder).
/// Recorded from the 6 Dec 2026 session that hit "You've hit your 5-hour limit" and stayed put: the CLI says the
/// limit as a subagent's text, as the main agent's text and as the error result, and the live event's utilization
/// goes past 1. No CLI starts: the move is caught by SessionStore.limitMoveHook.
@MainActor
enum LimitSwitchTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        Prefs.registerDefaults()
        // All test runs on this Mac share their settings: one had left another reserve behind, and an account 98 % used wasn't full.
        UserDefaults.standard.removeObject(forKey: Prefs.reserve)
        let model = AppModel.shared
        let store = model.sessions
        let usage = model.usage
        let home = NSTemporaryDirectory() + "cc-limit-units-" + UUID().uuidString.prefix(6)
        func acct(_ name: String, _ email: String) -> Account {
            Account(id: "claude:" + home + "/" + name, provider: .claude, home: home + "/" + name, host: nil, name: name, email: email)
        }
        let full = acct("red", "2@test.example"), roomy = acct("h4", "4@test.example"), low = acct("h3", "3@test.example")
        let saved = model.accounts.setForTests([full, roomy, low])
        let savedSnaps = usage.snapshots
        let savedHook = store.limitMoveHook
        defer {
            model.accounts.restoreForTests(saved)
            usage.snapshots = savedSnaps
            store.limitMoveHook = savedHook
        }
        let now = Date()
        func win(_ key: String, _ used: Double, _ minutes: Int, _ resets: TimeInterval) -> LimitWindow {
            LimitWindow(key: key, label: WindowNames.label(minutes: minutes), used: used, resetsAt: now.addingTimeInterval(resets), minutes: minutes)
        }
        func reset() {
            // The full account's last reading still shows room (no event came before the CLI said so).
            usage.snapshots[full.id] = LimitSnapshot(at: now, windows: [win("five_hour", 60, 300, 7200), win("seven_day", 70, 10080, 86400)],
                                                     plan: nil, status: "allowed", error: nil, source: "session")
            usage.snapshots[roomy.id] = LimitSnapshot(at: now, windows: [win("five_hour", 19, 300, 15000), win("seven_day", 30, 10080, 200000)],
                                                      plan: nil, status: "allowed", error: nil, source: "session")
            usage.snapshots[low.id] = LimitSnapshot(at: now, windows: [win("five_hour", 90, 300, 3600), win("seven_day", 60, 10080, 200000)],
                                                    plan: nil, status: "allowed", error: nil, source: "session")
        }
        var moves: [(AgentSession, SessionStore.LimitMove)] = []
        store.limitMoveHook = { moves.append(($0, $1)) }

        let limitText = "You've hit your 5-hour limit · resets 6:40pm (Europe/Athens)"
        let recorded = [
            // A subagent's turn, then the main agent's, then the failed result (claude 2.1.x, stream-json).
            #"{"type":"assistant","parent_tool_use_id":"toolu_015j","uuid":"cb5d","message":{"id":"m1","model":"<synthetic>","content":[{"type":"text","text":"\#(limitText)"}]}}"#,
            #"{"type":"assistant","uuid":"2fe6","message":{"id":"m2","model":"<synthetic>","content":[{"type":"text","text":"\#(limitText)"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"\#(limitText)","num_turns":1,"total_cost_usd":122.56}"#,
        ]
        func session(on a: Account, auto: Bool = true, prompt: String? = "Example at 60%: so this may raise, just not succeeding") -> (AgentSession, ClaudeEngine) {
            let s = AgentSession(provider: .claude, title: "Founder market scores", accountId: a.id, cwd: "/tmp", kind: .sub)
            s.autoAccount = auto
            s.engineId = "e-" + UUID().uuidString
            s.items = [TItem(kind: .user, text: prompt ?? "earlier")]
            s.turnPrompt = prompt
            let e = ClaudeEngine(session: s)
            s.engine = e
            s.state = .running
            return (s, e)
        }
        func limitRows(_ s: AgentSession) -> [TItem] { s.items.filter { $0.text.contains("hit your 5-hour limit") } }

        // 1. Auto: the CLI's words move the session at once, resend the failed turn, and show nothing of the limit.
        reset()
        moves = []
        var (s, e) = session(on: full)
        for l in recorded { e.replay(l) }
        check("limit: Auto moves to the account with room and resends the failed turn",
              moves.count == 1 && moves.first?.1.to.account.id == roomy.id && moves.first?.1.resend == s.turnPrompt,
              "\(moves.map { ($0.1.to.account.label, $0.1.resend) })")
        check("limit: no doubled limit text and no error row when it moves",
              limitRows(s).isEmpty && !s.items.contains { $0.kind == .error } && !s.items.contains { $0.kind == .result },
              s.items.map { "\($0.kind):\($0.text.clipped(30))" }.joined(separator: " | "))
        check("limit: its CLI is ended at once and the session is not left working or failed",
              s.engine == nil && !s.state.busy && !s.state.isFailed && s.banner == nil && s.limitMoving, "\(s.state)")
        let marked = Router.outlooks(provider: .claude).first { $0.account.id == full.id }
        var athens = Calendar(identifier: .gregorian)
        athens.timeZone = TimeZone(identifier: "Europe/Athens")!
        let frees = marked?.freesAt.map { athens.dateComponents([.hour, .minute], from: $0) }
        check("limit: the account counts as limited until the reset the CLI named, though its reading showed room",
              marked?.state == .limited && marked?.usable == false && frees?.hour == 18 && frees?.minute == 40,
              "\(String(describing: marked?.state)) \(String(describing: frees))")
        let late = s.items.count
        e.replay(recorded[2])
        check("limit: what the ended CLI still prints is dropped", s.items.count == late)

        // 2. The live event first (status rejected, utilization 1.02): it moves too, and the window reads 100%.
        reset()
        moves = []
        (s, e) = session(on: full)
        e.replay(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","utilization":1.02,"resetsAt":\#(Int(now.timeIntervalSince1970) + 7200)}}"#)
        for l in recorded { e.replay(l) }
        let five = usage.snapshots[full.id]?.windows.first { $0.key == "five_hour" }?.used
        check("limit: a rejected live event moves it once and nothing after it shows",
              moves.count == 1 && limitRows(s).isEmpty && !s.items.contains { $0.kind == .error }, "\(moves.count)")
        check("limit: utilization 1.02 reads as 100% used, not 1%", five == 100, "\(String(describing: five))")
        check("limit: event utilization is a fraction",
              UsageMonitor.claudeEventWindows(["rateLimitType": "five_hour", "utilization": 0.4]).first?.used == 40
              && UsageMonitor.claudeEventWindows(["rateLimitType": "five_hour", "utilization": 1.02]).first?.used == 100)
        // Extra usage carries the turn on: no move.
        reset()
        moves = []
        (s, e) = session(on: full)
        e.replay(#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","overageStatus":"allowed","rateLimitType":"five_hour","utilization":1.0}}"#)
        check("limit: rejected with extra usage allowed keeps working", moves.isEmpty && s.engine != nil)

        // 3. A turn the CLI started by itself (background work reporting): it continues instead of resending.
        reset()
        moves = []
        (s, e) = session(on: full, prompt: nil)
        for l in recorded { e.replay(l) }
        check("limit: a turn nobody sent continues on the next account", moves.first?.1.resend == SessionStore.limitResumePrompt)

        // 4. Pinned (Auto off): the limit shows once, as one error row, with the banner naming where there is room.
        reset()
        moves = []
        (s, e) = session(on: full, auto: false)
        for l in recorded { e.replay(l) }
        check("limit: pinned, it stays and says so once",
              moves.isEmpty && limitRows(s).count == 1 && limitRows(s).first?.kind == .error
              && s.items.contains { $0.kind == .result } && s.banner?.contains("2@test.example hit its usage limit. 4@test.example has 70% left.") == true,
              s.items.map { "\($0.kind)" }.joined(separator: ",") + " " + (s.banner ?? "-"))

        // 5. A second limit within a minute of a move (the new account is out too): the user decides.
        reset()
        moves = []
        (s, e) = session(on: full)
        s.lastLimitMove = Date()
        for l in recorded { e.replay(l) }
        check("limit: no second move within a minute", moves.isEmpty && limitRows(s).count == 1)

        // 6. Forks and sub-sessions keep Auto (they used to be pinned to whatever account they were put on).
        reset()
        let parent = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "Founderlike handoff")
        parent.accountId = full.id
        let plain = store.fork(parent)
        let sub = store.fork(parent, accountId: roomy.id, auto: true, kind: .sub, title: "sub")
        let pinned = store.fork(parent, accountId: roomy.id)
        check("fork: a fork keeps its parent's Auto, a sub-session routing placed stays Auto, Fork on… pins",
              parent.autoAccount && plain.autoAccount && sub.autoAccount && !pinned.autoAccount,
              "\(plain.autoAccount) \(sub.autoAccount) \(pinned.autoAccount)")
        for k in [plain, sub, pinned, parent] { store.delete(k) }

        // 7. Before a turn: limits already say the account is full, so it moves first, even with background work.
        reset()
        usage.snapshots[full.id]?.windows[0].used = 99
        let (b, _) = session(on: full)
        b.state = .idle
        b.engine = nil
        b.background = 2
        let before = store.moveBeforeTurn(b)
        check("before a turn: a full account moves even with background work running",
              before?.0.account.id == roomy.id, "\(String(describing: before?.1))")
        reset()
        check("before a turn: an account with room and background work stays", store.moveBeforeTurn(b) == nil)
        usage.snapshots[full.id]?.windows[0].used = 99
        b.autoAccount = false
        check("before a turn: a pinned session stays", store.moveBeforeTurn(b) == nil)
        b.autoAccount = true
        usage.snapshots[roomy.id]?.windows[0].used = 90
        check("before a turn: off a full account, a low one beats staying", store.moveBeforeTurn(b) != nil)

        GoesOnTests.limits(check, store: store, usage: usage, full: full, roomy: roomy, low: low, reset: reset, session: { session(on: $0, auto: $1) }, recorded: recorded)
        AutoContinueTests.checks(check, store: store, usage: usage, full: full, roomy: roomy, low: low, reset: reset, session: { session(on: $0, auto: $1) }, recorded: recorded)

        // 8. The reset the message names.
        let at = ISO8601DateFormatter().date(from: "2026-12-06T14:36:18Z")!
        let iso = ISO8601DateFormatter()
        check("reset: \"resets 6:40pm (Europe/Athens)\" is 16:40 UTC that day",
              UsageMonitor.resetTime(in: limitText, now: at).map(iso.string) == "2026-12-06T16:40:00Z")
        check("reset: a time already past is tomorrow's",
              UsageMonitor.resetTime(in: "resets 3pm (Europe/Athens)", now: at).map(iso.string) == "2026-12-07T13:00:00Z")
        check("reset: \"resets Dec 8, 10am (Europe/Athens)\" has its date",
              UsageMonitor.resetTime(in: "You've hit your weekly limit · resets Dec 8, 10am (Europe/Athens)", now: at).map(iso.string) == "2026-12-08T08:00:00Z")
        check("reset: Codex's \"try again at\" is read, and no time is nil",
              UsageMonitor.resetTime(in: "You've hit your usage limit. Try again at 3:15 PM.", now: at) != nil
              && UsageMonitor.resetTime(in: "You've hit your usage limit.", now: at) == nil)
        check("limit text is recognized", ClaudeEngine.looksLikeLimit(limitText) && !ClaudeEngine.looksLikeLimit("Limits row designs are done"))

        // 9. Codex says it twice (an error, then the failed turn): Auto moves once and shows neither; pinned, once.
        for auto in [true, false] {
            reset()
            moves = []
            let cx = Account(id: "codex:" + home + "/a", provider: .codex, home: home + "/a", host: nil, name: "a", email: "a@test.example")
            let cy = Account(id: "codex:" + home + "/b", provider: .codex, home: home + "/b", host: nil, name: "b", email: "b@test.example")
            model.accounts.setForTests([full, roomy, low, cx, cy])
            let c = AgentSession(provider: .codex, title: "Codex", accountId: cx.id, cwd: "/tmp")
            c.autoAccount = auto
            c.turnPrompt = "go on"
            let ce = CodexEngine(session: c)
            c.engine = ce
            c.state = .running
            let msg = "You've hit your usage limit. Upgrade to Pro or try again at 6:40 PM."
            ce.replay("turn/started", ["turn": ["id": "t1"]])
            ce.replay("error", ["error": ["message": msg, "codexErrorInfo": "usageLimitExceeded"], "willRetry": false])
            ce.replay("turn/completed", ["turn": ["id": "t1", "error": ["message": msg, "codexErrorInfo": "usageLimitExceeded"]]])
            let errs = c.items.filter { $0.kind == .error }.count
            if auto {
                check("codex limit: Auto moves once to the other account, no error rows",
                      moves.count == 1 && moves.first?.1.to.account.id == cy.id && errs == 0 && c.engine == nil, "\(moves.count) \(errs)")
            } else {
                check("codex limit: pinned, the error shows once", moves.isEmpty && errs == 1, "\(errs)")
            }
        }
    }
}
