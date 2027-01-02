import Foundation

/// The app's own store and engines against the real CLIs, end to end (tests/agents/run.sh):
///   --agents codex HOME_A HOME_B MODEL_LOG   the real `codex`, with a scripted model behind it: costs nothing
///   --agents scripted HOME MODEL_LOG         the real Claude Code, the same way
///   --agents claude NAME [NAME2]             the real Claude Code, on accounts by profile name: a few short turns
/// AGENTS_ONLY=consent,stop,… runs only those parts.
@MainActor
enum AgentsTest {
    private static var passed = 0, failed = 0
    static var store: SessionStore { AppModel.shared.sessions }
    private static let only = Set((ProcessInfo.processInfo.environment["AGENTS_ONLY"] ?? "").split(separator: ",").map(String.init))
    /// AGENTS_NOT=memory leaves those out.
    private static let not = Set((ProcessInfo.processInfo.environment["AGENTS_NOT"] ?? "").split(separator: ",").map(String.init))
    private static func on(_ part: String) -> Bool { (only.isEmpty || only.contains(part)) && !not.contains(part) }

    static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if ok { passed += 1 } else { failed += 1 }
        SelfTest.log((ok ? "PASS  " : "FAIL  ") + name + (ok || detail.isEmpty ? "" : ": " + detail.replacingOccurrences(of: "\n", with: " ").clipped(700)))
        // AGENTS_DUMP=1: the chat's last rows when something isn't as it should be.
        if !ok, ProcessInfo.processInfo.environment["AGENTS_DUMP"] != nil, let s = store.sessions.last {
            SelfTest.log("      \(s.state) engine=\(s.engine == nil ? "none" : s.engine!.isAlive ? "alive" : "dead") id=\(s.engineId ?? "-")")
            for it in s.items.suffix(8) { SelfTest.log("      [\(it.kind.rawValue)] \(it.toolName ?? "") \(it.text.replacingOccurrences(of: "\n", with: " ").clipped(200)) \(it.status ?? "")") }
        }
    }

    static func run(_ args: [String]) async {
        let cwd = Git.realPath(NSTemporaryDirectory()) + "/cc-agents-" + UUID().uuidString.prefix(6)
        try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        UserDefaults.standard.set(false, forKey: Prefs.autoRoute)
        SessionNamer.hook = { _ in }        // a sub-chat's name is one more call that the scripted model would count
        if args.first == "codex", args.count >= 4 { await codex(args[1], args[2], log: args[3], cwd: cwd) }
        else if args.first == "scripted", args.count >= 3 { await scripted(args[1], log: args[2], cwd: cwd) }
        else if args.first == "claude", args.count >= 2 { await claude(Array(args.dropFirst()), cwd: cwd) }
        else { SelfTest.log("usage: --agents codex HOME_A HOME_B LOG | --agents scripted HOME LOG | --agents claude NAME [NAME2]"); exit(2) }
        store.stopAll()
        try? FileManager.default.removeItem(atPath: cwd)
        SelfTest.log(failed == 0 ? "ALL PASS (\(passed))" : "\(failed) FAILED, \(passed) passed")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: pieces

    static func until(_ seconds: Double, _ f: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if f() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return f()
    }
    /// The app quits and is opened again: the chat as its file has it, going on by itself.
    private static func reopen(_ old: AgentSession, _ f: (AgentSession) -> Void = { _ in }) async -> AgentSession {
        store.stopAll(quitting: true)
        guard let s = SessionStore().session(old.id) else { return old }
        f(s)
        store.sessions = store.sessions.filter { $0 !== old } + [s]
        await store.resumeInterrupted(primary: true)
        return s
    }
    private static func yours(_ s: AgentSession) -> [String] { s.items.filter { $0.kind == .user && $0.parent == nil }.map(\.text) }
    /// Sends, and waits for the end of the turn (or a card).
    private static func say(_ s: AgentSession, _ t: String, _ seconds: Double = 60) async {
        await store.send(s, t)
        _ = await until(seconds) { !s.state.busy || s.state == .waiting }
    }
    private static func rest(_ s: AgentSession, _ seconds: Double = 60) async { _ = await until(seconds) { !s.state.busy } }
    private static func said(_ s: AgentSession) -> String { s.items.last { $0.kind == .assistant && $0.parent == nil }?.text ?? "" }
    private static func card(_ s: AgentSession) -> TItem? { s.items.last { $0.kind == .permission && $0.status == "pending" } }
    private static func chat(_ p: Provider, _ a: Account, _ cwd: String, _ f: (AgentSession) -> Void = { _ in }) -> AgentSession {
        let s = store.create(provider: p, cwd: cwd, accountId: a.id, title: "Test")
        s.persistent = false
        f(s)
        return s
    }

    private static func picture(_ cwd: String, _ name: String) -> String {
        let p = cwd + "/" + name
        try? Data(base64Encoded: EngineTests.png())?.write(to: URL(fileURLWithPath: p))
        return p
    }
    /// Three messages queued while it works (Queue.swift). `given`: what the model was given last.
    private static func queued(_ name: String, _ s: AgentSession, _ cwd: String, _ given: () -> JSON) async {
        let a = picture(cwd, "one.png"), b = picture(cwd, "two.png")
        Task { await store.send(s, "[[SLOW 16]]") }
        _ = await until(30) { said(s).contains("word4") }
        for (t, p) in [("Look at this", [a]), ("and the docs", []), ("[[SAY all three]]", [b])] { store.enqueue(s, t, images: p) }
        let waited = s.upNext.count == 3 && s.state == .running
        _ = await until(40) { said(s) == "all three" && s.state == .idle }
        let g = given(), rows = s.items.filter { $0.kind == .user && $0.parent == nil }
        check("\(name) queue: all that waits goes out in one turn", waited && said(s) == "all three" && s.upNext.isEmpty && s.items.filter { $0.kind == .result }.count == 2, "\(waited) \(said(s)) \(s.items.map(\.kind))")
        // Claude Code notes each picture's file in a text of its own behind the message.
        let whole = "user: Look at this (picture 1)\n\nand the docs\n\n[[SAY all three]] (picture 2)"
        check("\(name) queue: the agent gets all of it at once, with the pictures", (g["said"] as? [String])?.contains { $0.hasPrefix(whole) } == true && g["pictures"] as? Int == 2, "\(g["pictures"] ?? 0) \(((g["said"] as? [String]) ?? []).suffix(3).map { String($0.prefix(160)) })")
        check("\(name) queue: each stays a message of its own in the chat", rows.map(\.text) == ["[[SLOW 16]]", "Look at this", "and the docs", "[[SAY all three]]"] && rows.map(Attachments.paths) == [[], [a], [], [b]], "\(rows.map(\.text))")
    }

    /// While a chat works: a waiting message goes out as a sub-chat of its own (Queue.swift), and a side chat sends something to it
    /// (send_message to "main"), which joins the turn. Neither may interrupt it. `heard`: everything the model was given so far, one entry a request.
    private static func beside(_ name: String, _ s: AgentSession, _ cwd: String, _ call: (JSON) -> String, _ heard: () -> [JSON]) async {
        let a = picture(cwd, "side.png")
        await say(s, "[[SAY The word is PLUM]]")
        let place = AppModel.shared.selection
        Task { await store.send(s, "[[SLOW 60]]") }
        _ = await until(30) { said(s).contains("word4") }
        store.enqueue(s, "[[SAY done aside]]", images: [a])
        store.enqueue(s, "after the turn")
        let first = s.upNext[0].id, turn = s.turnStart
        store.sendQueuedAside(s, first)
        _ = await until(5) { store.sessions.contains { $0.parentId == s.id } }
        guard let k = store.sessions.first(where: { $0.parentId == s.id }) else { check("\(name) sub-chat: a waiting message starts one", false, "none"); return }
        check("\(name) sub-chat: a waiting message leaves the queue, the other one stays", s.upNext.map(\.text) == ["after the turn"] && k.kind == .sub && !k.side, "\(s.upNext.map(\.text)) \(k.kind)")
        check("\(name) sub-chat: you stay in the chat, where its card stands", AppModel.shared.selection == place && s.items.contains { SubSessionLink.noted($0) == k.id }, "\(AppModel.shared.selection)")
        _ = await until(30) { said(k) == "done aside" && k.state == .idle }
        let still = s.state == .running && s.turnStart == turn
        check("\(name) sub-chat: it answers while the chat it came from still works", said(k) == "done aside" && still, "\(said(k).suffix(60)) \(k.state) \(s.state) \(k.items.suffix(3).map(\.text))")
        let g = heard().last { ($0["said"] as? [String])?.contains { $0.contains("done aside") } == true } ?? [:], words = (g["said"] as? [String]) ?? []
        check("\(name) sub-chat: it knows the conversation, and what it is", words.contains { $0.hasPrefix("assistant: The word is PLUM") } && words.suffix(4).contains { $0.contains("You are a sub-session") }, "\(words.map { $0.clipped(80) })")
        check("\(name) sub-chat: the picture goes along", (g["pictures"] as? Int ?? 0) >= 1, "\(g["pictures"] ?? 0)")
        let row = k.items.last { $0.kind == .user }
        check("\(name) sub-chat: it shows only what you wrote", row?.text == "[[SAY done aside]]" && row.map(Attachments.paths) == [a], row?.text ?? "-")

        // From a side chat, still in the same turn.
        // What it hears of the chats beside it (unit checks: "beside") would repeat this script to the model.
        s.asidesTold = .distantFuture
        let side = store.sideChat(s)
        let ask = call(["id": "main", "message": "[[SAY MANGO]]"])
        Task { await store.ask(side, ask) }
        // Its title would be the script itself, and stands in what it sends.
        _ = await until(5) { side.title != "Side chat" }
        side.title = "btw: fruit"
        // Codex would cut the answer it is writing, so there it waits for the end of that (SubSessionBridge.handIn).
        let codex = s.provider == .codex
        func passed() -> Bool { codex ? s.upNext.contains { $0.text.contains("[[SAY MANGO]]") } : s.items.contains { $0.kind == .user && $0.text.contains("[[SAY MANGO]]") } }
        _ = await until(30) { passed() || side.state == .waiting }
        if side.state == .waiting { check("\(name) side chat: it asks nobody before it sends", false, "\(side.items.last { $0.kind == .permission }?.text ?? "-")") }
        check("\(name) side chat: what it sends " + (codex ? "waits for the end of the sentence" : "goes straight into the turn that runs, not over the text box"),
              passed() && s.upNext.count == (codex ? 2 : 1) && s.state == .running && s.turnStart == turn, "\(s.upNext.map(\.text)) \(s.state) \(side.items.suffix(3).map { $0.text + ($0.toolOutput ?? "") })")
        await rest(side)
        if !codex { check("\(name) side chat: the line under its call names the chat it went to", SentLineTests.real(side, s), side.items.last { $0.kind == .tool }?.toolOutput ?? "-") }
        func got(_ w: String) -> Bool { heard().contains { ($0["said"] as? [String])?.contains { $0.contains(w) } == true } }
        _ = await until(90) { s.state == .idle && s.upNext.isEmpty && got("after the turn") }
        let answers = s.items.filter { $0.kind == .assistant && $0.parent == nil }.map(\.text), whole = (0..<60).allSatisfy { n in answers.contains { $0.contains("word\(n)") } }
        check("\(name) side chat: the answer being written ends whole, and the agent read the message", whole && got("[[SAY MANGO]]") && (codex || answers.contains("MANGO")) && !s.items.contains { $0.kind == .error }, "\(whole) \(answers.map { "\($0.clipped(24)) … \($0.suffix(16))" }) \(s.state) \(s.upNext.count)")
    }

    // MARK: Codex

    private static func codex(_ homeA: String, _ homeB: String, log: String, cwd: String) async {
        let a = Account(id: "codex:" + homeA, provider: .codex, home: homeA, host: nil, name: "A", email: "a@test.example")
        let b = Account(id: "codex:" + homeB, provider: .codex, home: homeB, host: nil, name: "B", email: "b@test.example")
        AppModel.shared.accounts.setForTests([a, b])
        /// What the model was given last.
        func seen() -> JSON {
            let lines = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n")
            return lines.last.flatMap { JSONText.decode(String($0)) } ?? [:]
        }
        func call(_ name: String, _ ns: String? = "mcp__consent", _ args: JSON = [:]) -> String {
            var c: JSON = ["name": name, "args": args]
            c["ns"] = ns
            return "[[CALL \(JSONText.encode(c))]]"
        }
        func bare(_ s: AgentSession) { s.config.model = ""; s.config.effort = "" }

        if on("talk") {
            let s = chat(.codex, a, cwd) { bare($0) }
            let t = Date()
            await say(s, "[[SAY Hello there]]")
            check("codex: answers", said(s) == "Hello there" && s.state == .idle && s.items.last?.kind == .result, "\(s.state) \(said(s))")
            check("codex: the first answer doesn't wait for its MCP servers", Date().timeIntervalSince(t) < 5, String(format: "%.1f s", Date().timeIntervalSince(t)))
            await say(s, call("exec_command", nil, ["cmd": "echo hi-$((20+3))"]))
            check("codex: a command and what it printed", s.items.last { $0.toolName == "Shell" }?.toolOutput?.contains("hi-23") == true, "\(s.items.last { $0.kind == .tool }.map { "\($0.toolName ?? "") \($0.toolOutput ?? "")" } ?? "-")")
            // Its process ends for lack of work, and the next message goes on.
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("codex: an agent with nothing to do is ended", s.engine == nil, "")
            await say(s, "[[SAY still here]]")
            check("codex: and the chat goes on from where it was", said(s) == "still here" && (seen()["said"] as? [String])?.contains("assistant: Hello there") == true, "\(seen()["said"] ?? "")")
            // The same, while it is still on its way out.
            await store.restart(s)
            await say(s, "[[SAY restarted]]")
            check("codex: a restart keeps the conversation", said(s) == "restarted" && (seen()["said"] as? [String])?.contains("assistant: still here") == true, said(s))
        }

        if on("start") {
            // Two messages written while it starts.
            let s = chat(.codex, a, cwd) { bare($0); $0.persistent = true }
            Task { await store.send(s, "[[SAY one]]") }
            _ = await until(5) { s.state == .starting }
            Task { await store.send(s, "[[SAY two]]") }
            _ = await until(30) { said(s) == "two" && s.state == .idle }
            let got = ((seen()["said"] as? [String]) ?? []).filter { $0.hasPrefix("user: ") }
            check("codex start: what you write while it starts reaches it, in order", said(s) == "two" && got.count == 2 && got[0].hasPrefix("user: [[SAY one]]") && got[1] == "user: [[SAY two]]", "\(got) \(s.state)")
            check("codex start: the first one says how goals work", got.first?.contains("From Coworker Code") == true && s.briefed, "\(got)")
            // The one you stopped stays; the one you write next goes.
            let w = chat(.codex, a, cwd) { bare($0) }
            Task { await store.send(w, "[[SAY wrong]]") }
            _ = await until(5) { w.state == .starting }
            store.stop(w)
            let rested = w.state == .idle
            await say(w, "[[SAY right]]")
            check("codex start: Stop takes back that message and no other", rested && said(w) == "right" && (seen()["said"] as? [String])?.contains { $0.contains("wrong") } == false, "\(said(w)) \(seen()["said"] ?? "")")
            // New settings, and a message right behind them.
            Task { await store.restart(s) }
            _ = await until(5) { s.items.last?.text.hasPrefix("Restarted") == true }
            await say(s, "[[SAY restarted]]")
            check("codex start: a message while it restarts reaches it", said(s) == "restarted" && s.state == .idle, "\(said(s)) \(s.state)")
            // A conversation Codex can't open: said once, and nothing is left behind that swallows the next message.
            let tid = "01a2a000-0000-7000-8000-00000000beef", bad = a.home + "/sessions/2026/12/20"
            try? FileManager.default.createDirectory(atPath: bad, withIntermediateDirectories: true)
            try? "not a rollout\n".write(toFile: bad + "/rollout-2026-12-20T00-00-00-\(tid).jsonl", atomically: true, encoding: .utf8)
            let f = chat(.codex, a, cwd) { bare($0); $0.engineId = tid }
            await say(f, "[[SAY lost]]", 70)
            check("codex start: one that fails says so and ends its program", f.state.isFailed && f.engine == nil && f.items.filter { $0.kind == .error }.count == 1, "\(f.state) \(f.items.map(\.text))")
            f.engineId = nil
            await say(f, "[[SAY better]]")
            check("codex start: the next message gets a new one", said(f) == "better" && f.state == .idle, "\(said(f)) \(f.state)")
        }

        if on("background") {
            let s = chat(.codex, a, cwd) { bare($0) }
            await say(s, call("exec_command", nil, ["cmd": "echo up; sleep 7; echo down", "yield_time_ms": 500]))
            func sh() -> TItem? { s.items.last { $0.toolName == "Shell" } }
            check("codex background: a command it left running shows as that", s.state == .idle && s.background == 1 && sh()?.status == "running", "\(s.state) \(s.background) \(sh()?.status ?? "-")")
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("codex background: its CLI isn't ended meanwhile", s.engine?.isAlive == true, "")
            await say(s, "[[SAY hi]]")
            let still = s.background == 1 && sh()?.status == "running"
            _ = await until(20) { s.background == 0 }
            check("codex background: until it is done, whatever is said meanwhile", still && sh()?.status == "done" && sh()?.toolOutput?.contains("down") == true, "\(still) \(sh()?.status ?? "-") \(sh()?.toolOutput ?? "-")")
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("codex background: then it is", s.engine == nil, "")
        }

        if on("network") {
            // The scripted model's own server is the network here.
            let url = ((try? String(contentsOfFile: a.home + "/config.toml", encoding: .utf8)) ?? "").components(separatedBy: "\"").first { $0.hasPrefix("http") } ?? ""
            let s = chat(.codex, a, cwd) { bare($0); $0.config.approval = "on-request"; $0.config.sandbox = "workspace-write" }
            await say(s, call("exec_command", nil, ["cmd": "curl -sS -m 3 \(url)/models; echo code $?"]))
            let out = s.items.last { $0.toolName == "Shell" }?.toolOutput ?? "-"
            check("codex network: in Ask mode a command has none unless you allow it", out.contains("code ") && !out.contains("code 0"), out)
            await say(s, call("exec_command", nil, ["cmd": "curl -sS -m 3 \(url)/models; echo code $?", "sandbox_permissions": "require_escalated", "justification": "To look"]))
            check("codex network: and it can ask", card(s) != nil && s.state == .waiting, "\(s.state)")
            if let c = card(s) { s.engine?.respond(permission: c.id, allow: true, always: false) }
            await rest(s)
            check("codex network: allowed, it has it", s.items.last { $0.toolName == "Shell" }?.toolOutput?.contains("code 0") == true, s.items.last { $0.toolName == "Shell" }?.toolOutput ?? "-")
        }

        if on("models") {
            let old = CodexEngine.unsupported
            CodexEngine.unsupported = []
            defer { CodexEngine.unsupported = old }
            let s = chat(.codex, a, cwd) { bare($0); $0.config.model = "gpt-6.2-astra" }
            await store.send(s, "[[SAY on another one]]")
            _ = await until(40) { said(s) == "on another one" && s.state == .idle || s.items.filter { $0.kind == .error }.count > 1 }
            let plan = CodexModels.planDefault(a.id, besides: [])
            check("codex models: a refused one is replaced by the plan's own, and the message answered", said(s) == "on another one" && seen()["model"] as? String == plan && !s.items.contains { $0.kind == .error }, "\(seen()["model"] ?? "-") \(s.items.map { "\($0.kind.rawValue):\($0.text.clipped(120))" })")
            // By name, then the account's own again.
            let other = CodexModels.seen[a.id]?.last { $0.id != plan }?.id ?? ""
            s.config.model = other
            await say(s, "[[SAY named]]")
            let named = seen()["model"] as? String
            s.config.model = ""
            await say(s, "[[SAY default]]")
            check("codex models: Default goes back to the account's own", !other.isEmpty && named == other && seen()["model"] as? String == plan, "\(named ?? "-") \(seen()["model"] ?? "-")")
        }

        if on("consent") {
            let s = chat(.codex, a, cwd) { bare($0); $0.config.approval = "on-request" }
            func answer(_ allow: Bool, _ always: Bool) async { if let c = card(s) { s.engine?.respond(permission: c.id, allow: allow, always: always) }; await rest(s) }
            await say(s, call("wipe"))
            check("codex consent: a tool that acts asks first", card(s)?.toolName == "consent" && s.state == .waiting, "\(s.state) \(s.items.last?.text ?? "")")
            await answer(true, false)
            check("codex consent: allowed, it runs", said(s).contains("did"), said(s))
            await say(s, call("wipe"))
            check("codex consent: allowed once, it asks again", card(s) != nil, said(s))
            await answer(true, true)
            await say(s, call("wipe"))
            check("codex consent: allowed for the session, it doesn't", card(s) == nil && said(s).contains("did"), "\(s.state) \(said(s))")
            // Computer use: the call, then the server's own "may I use this app".
            await say(s, call("use_app"))
            if card(s) != nil { await answer(true, false) }
            if s.state == .waiting { await answer(true, false) }
            check("codex consent: an app is allowed and used", said(s).contains("accept"), said(s))
            await say(s, call("use_app"))
            while s.state == .waiting { await answer(false, false) }
            check("codex consent: declined, it isn't", !said(s).contains("accept") && s.state == .idle, said(s))
        }

        if on("ask") {
            let s = chat(.codex, a, cwd) { bare($0); $0.config.approval = "on-request" }
            /// Lets the call itself through, up to the server's own question.
            func pass() async {
                while let c = card(s), AskForm.read(c) == nil {
                    s.engine?.respond(permission: c.id, allow: true, always: true)
                    _ = await until(20) { (s.state == .waiting && card(s) != nil) || !s.state.busy }
                }
            }
            await say(s, call("pick_color")); await pass()
            let f = card(s).flatMap(AskForm.read)
            check("codex ask: a server's form is shown", f?.fields.map(\.id) == ["color", "bold", "size"], "\(String(describing: f?.fields.map(\.id)))")
            if let c = card(s) { s.engine?.answer(c.id, ["color": ["blue"], "size": ["3"], "bold": ["false"]]) }
            await rest(s)
            check("codex ask: and goes back filled in", said(s).contains("blue") && said(s).contains("3") && said(s).contains("alse"), said(s))
            await say(s, call("open_link")); await pass()
            check("codex ask: a page to sign in on", card(s).flatMap(AskForm.read)?.link == "https://example.com/signin", "\(s.items.last?.text ?? "")")
            if let c = card(s) { s.engine?.answer(c.id, [:]) }
            await rest(s)
            check("codex ask: done there, it goes on", said(s).contains("accept"), said(s))
        }

        if on("queue") { await queued("codex", chat(.codex, a, cwd) { bare($0) }, cwd, seen) }

        if on("beside") {
            await beside("codex", chat(.codex, a, cwd) { bare($0) }, cwd, { call("send_message", "mcp__" + CoworkerMCP.name.replacingOccurrences(of: "-", with: "_"), $0) }) {
                ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { JSONText.decode(String($0)) }
            }
        }

        if on("pictures") {
            let s = chat(.codex, a, cwd) { bare($0) }
            await say(s, call("shot"))
            let shot = s.items.last { $0.kind == .tool }
            check("codex: a tool's picture is a picture in the chat", shot.map(Attachments.paths)?.count == 1 && shot?.toolOutput == "the screen", "\(shot?.toolOutput?.clipped(200) ?? "-")")
            let pic = cwd + "/a.png"
            try? Data(base64Encoded: EngineTests.png())?.write(to: URL(fileURLWithPath: pic))
            await store.send(s, "[[SAY seen]]", images: [pic])
            await rest(s)
            check("codex: a picture goes to it", said(s) == "seen", said(s))
        }

        if on("stop") {
            let s = chat(.codex, a, cwd) { bare($0) }
            Task { await store.send(s, "[[SLOW 400]]") }
            _ = await until(5) { s.state == .starting }
            store.stop(s)
            await rest(s, 20)
            check("codex stop: pressed while it starts", s.state == .idle && !said(s).contains("word20"), "\(s.state) \(said(s).clipped(60))")
            Task { await store.send(s, "[[SLOW 400]]") }
            _ = await until(20) { said(s).contains("word8") }
            store.stop(s)
            let t = Date()
            await rest(s, 20)
            check("codex stop: in the middle of an answer", s.state == .idle && Date().timeIntervalSince(t) < 3 && !said(s).contains("word60"), "\(s.state) \(said(s).count)")
            await say(s, "[[SAY after]]")
            check("codex stop: the chat goes on after it", said(s) == "after", said(s))
            // Written while it works: it reads it at its next step.
            Task { await store.send(s, "[[SLOW 12]]") }
            _ = await until(20) { said(s).contains("word2") }
            await store.send(s, "[[SAY steered]]")
            await rest(s, 40)
            check("codex: a message while it works is read in the same turn", said(s) == "steered" && s.items.filter { $0.kind == .error }.isEmpty, "\(said(s)) \(s.items.filter { $0.kind == .error }.map(\.text))")
            // While a command runs it reads nothing; stopped then, Codex would drop it.
            Task { await store.send(s, call("exec_command", nil, ["cmd": "echo go; sleep 6", "yield_time_ms": 20000])) }
            _ = await until(20) { s.items.last { $0.toolName == "Shell" }?.status == "running" }
            await store.send(s, "[[SAY kept]]")
            store.stop(s)
            await rest(s, 20)
            check("codex stop: a message it hadn't read waits over the text box", s.state == .idle && s.upNext.map(\.text) == ["[[SAY kept]]"] && s.upNextPaused && !s.items.contains { $0.text == "[[SAY kept]]" }, "\(s.state) \(s.upNext.map(\.text)) \(s.items.suffix(3).map(\.text))")
            store.resumeQueue(s)
            _ = await until(20) { said(s) == "kept" && s.state == .idle }
            check("codex stop: and goes out when you say so", said(s) == "kept" && s.upNext.isEmpty, said(s))
        }

        if on("quit") {
            // The app is closed and opened again: what Codex hadn't read goes out again, and nothing that it had.
            var s = chat(.codex, a, cwd) { bare($0) }
            Task { await store.send(s, "[[SAY pear]]") }
            _ = await until(5) { s.state == .starting && s.engine != nil }
            s = await reopen(s)
            _ = await until(30) { said(s) == "pear" && s.state == .idle }
            check("codex quit: a first message its agent hadn't read goes out again", said(s) == "pear" && yours(s) == ["[[SAY pear]]"], "\(s.state) \(s.items.map { "\($0.kind) \($0.text)" })")
            Task { await store.send(s, "[[SLOW 40]]") }
            _ = await until(20) { said(s).contains("word4") }
            await store.send(s, "[[SAY fig]]")
            let waits = s.onItsWay.map(\.text)
            s = await reopen(s)
            _ = await until(40) { said(s) == "fig" && s.state == .idle }
            let got = ((seen()["said"] as? [String]) ?? []).filter { $0.hasPrefix("user: ") }
            check("codex quit: what you wrote in the middle of a turn isn't lost with it", waits == ["[[SAY fig]]"] && said(s) == "fig" && got.filter { $0.contains("[[SAY fig]]") }.count == 1 && got.contains { $0.contains("was closed while you were working") },
                  "\(waits) \(s.state) \(said(s).suffix(40)) \(got.map { $0.clipped(80) })")
        }

        if on("newer") {
            // What the GPT-6.1 models do: every tool through one that runs a script, and questions they don't stop for.
            let s = chat(.codex, a, cwd) { bare($0) }
            await say(s, #"[[EXEC const r = await tools.exec_command({cmd:"echo hi-$((20+3))"}); text(r.output)]]"#)
            let sh = s.items.last { $0.toolName == "Shell" }
            check("codex newer: a command run from a script", sh?.toolInput == "echo hi-$((20+3))" && sh?.toolOutput?.contains("hi-23") == true && sh?.status == "done", "\(sh?.toolInput ?? "-") \(sh?.toolOutput ?? "-")")
            await say(s, #"[[EXEC await tools.apply_patch("*** Begin Patch\n*** Add File: made.txt\n+hello\n*** End Patch"); text("ok")]]"#)
            check("codex newer: a file it makes", s.items.last { $0.kind == .tool }?.toolName == "Edit files" && FileManager.default.fileExists(atPath: cwd + "/made.txt"), "\(s.items.last { $0.kind == .tool }?.toolInput ?? "-")")
            await say(s, #"[[EXEC const r = await tools.mcp__consent__shot({}); text("ok")]]"#)
            check("codex newer: a tool's picture", s.items.last { $0.kind == .tool }.map(Attachments.paths)?.count == 1, "\(s.items.last { $0.kind == .tool }?.toolOutput ?? "-")")
            await say(s, call("request_user_input_async", "functions", ["questions": [["title": "Which color?", "options": ["Red", "Blue"]]]]))
            let q = s.items.last { $0.asksLater }
            check("codex newer: it asks and works on", q.flatMap(AskForm.read)?.line == "Which color?" && s.state == .idle && said(s).contains("accepted"), "\(s.state) \(said(s))")
            if let q { s.reply(q, ["q0": ["Blue"]]) }
            _ = await until(20) { said(s).contains("OK: Which color?") && s.state == .idle }
            check("codex newer: your answer goes to it as a message", said(s).contains("Which color?") && s.items.last { $0.kind == .user }?.text == "Which color?\nBlue", said(s))
        }

        if on("agents") {
            let s = chat(.codex, a, cwd) { bare($0) }
            await say(s, call("spawn_agent", "collaboration", ["task_name": "count_files", "message": "count"]))
            let c = s.items.first { $0.toolName == "Agent" }
            _ = await until(20) { s.items.first { $0.id == c?.id }?.status == "done" }
            let done = s.items.first { $0.id == c?.id }
            check("codex agents: what an agent does is under its call", s.items.contains { $0.parent == c?.id && $0.kind == .assistant } && done?.status == "done" && done?.text == "count files",
                  "\(done?.status ?? "-") \(s.items.map { "\($0.kind.rawValue):\($0.parent == nil ? "" : "under ")\($0.text.clipped(30))" })")
            check("codex agents: the chat's turn ended by itself", s.state == .idle && s.items.contains { $0.kind == .result }, "\(s.state)")
            // One that works on after the chat's turn, and Stop.
            func agent(_ s: AgentSession) -> TItem? { s.items.last { $0.toolName == "Agent" } }
            await say(s, call("spawn_agent", "collaboration", ["task_name": "slow_one", "message": "[[SLOW 80]]"]))
            _ = await until(10) { s.items.contains { $0.parent == agent(s)?.id && $0.text.contains("word4") } }
            check("codex agents: one that outlives the chat's turn shows as work in the background", s.state == .idle && s.background == 1 && agent(s)?.status == "running", "\(s.state) \(s.background) \(agent(s)?.status ?? "-")")
            store.stop(s)
            _ = await until(5) { s.background == 0 }
            let at = s.items.last { $0.parent == agent(s)?.id }?.text ?? ""
            try? await Task.sleep(for: .seconds(1.5))
            check("codex agents: Stop reaches it", s.background == 0 && agent(s)?.status == "stopped" && !at.contains("word40") && s.items.last { $0.parent == agent(s)?.id }?.text == at, "\(s.background) \(agent(s)?.status ?? "-") \(at.suffix(20))")
            // What it asks stays open when the chat's own turn ends.
            let k = chat(.codex, a, cwd) { bare($0); $0.config.approval = "on-request"; $0.config.sandbox = "workspace-write" }
            await say(k, call("spawn_agent", "collaboration", ["task_name": "asker", "message": call("exec_command", nil, ["cmd": "echo asked", "sandbox_permissions": "require_escalated", "justification": "May I?"])]))
            _ = await until(15) { card(k) != nil && k.items.contains { $0.kind == .result } }
            try? await Task.sleep(for: .seconds(0.5))
            check("codex agents: what one asks waits for you after the chat's turn", card(k) != nil && k.state == .waiting, "\(k.state) \(k.items.last { $0.kind == .permission }?.status ?? "-")")
            if let c = card(k) { k.engine?.respond(permission: c.id, allow: true, always: false) }
            _ = await until(15) { agent(k)?.status == "done" && k.background == 0 }
            check("codex agents: the answer reaches it, and the chat is at rest", agent(k)?.status == "done" && k.state == .idle && k.items.contains { $0.parent == agent(k)?.id && $0.text.contains("asked") }, "\(k.state) \(agent(k)?.status ?? "-")")
        }

        if on("handoff") {
            let s = chat(.codex, a, cwd) { bare($0) }
            await say(s, "[[SAY The word is PINEAPPLE]]")
            await store.handoff(s, to: b.id, reason: "test", resend: "[[SAY on the other account]]")
            await rest(s)
            let all = (seen()["said"] as? [String]) ?? []
            check("codex handoff: the whole conversation goes to the other account", s.accountId == b.id && said(s) == "on the other account" && all.contains("assistant: The word is PINEAPPLE")
                  && !all.contains { $0.contains("continuing a conversation") }, "\(all)")
            await store.handoff(s, to: a.id, reason: "back", resend: "[[SAY home again]]")
            await rest(s)
            check("codex handoff: and back, with what was said there", said(s) == "home again" && (seen()["said"] as? [String])?.contains("assistant: on the other account") == true, "\(seen()["said"] ?? "")")
            // A fork goes its own way.
            let k = store.fork(s)
            k.persistent = false
            await say(k, "[[SAY forked]]")
            check("codex fork: starts from the conversation, the first one stays as it was", said(k) == "forked" && (seen()["said"] as? [String])?.contains("assistant: home again") == true
                  && k.engineId != s.engineId && said(s) == "home again", "\(said(k))")
            // The fork moves too: its file holds only what was added to it.
            await store.handoff(k, to: b.id, reason: "test", resend: "[[SAY the fork moved]]")
            await rest(k)
            let moved = (seen()["said"] as? [String]) ?? []
            check("codex fork: moves to the other account with all of its conversation", said(k) == "the fork moved" && k.engineId != nil && moved.contains("assistant: The word is PINEAPPLE") && moved.contains("assistant: forked"), "\(k.state) \(k.items.suffix(3).map(\.text)) \(moved)")
            // Compressed, a fork's file doesn't show that it is one: Codex says what it misses.
            let z = store.fork(s)
            z.persistent = false
            await say(z, "[[SAY zipped]]")
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            try? await Task.sleep(for: .seconds(1))
            for case let p as String in FileManager.default.enumerator(atPath: a.home + "/sessions") ?? FileManager.DirectoryEnumerator() where p.hasSuffix(".jsonl") {
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-20 * 86_400)], ofItemAtPath: a.home + "/sessions/" + p)
            }
            if let l = Launcher.codex(a, ["app-server", "--listen", "stdio://"], cwd: cwd), let r = try? await CodexRPC.open(l, home: a.home, capabilities: ["experimentalApi": true]) {
                _ = try? await r.request("rollout/compress", nil, timeout: 20)
                _ = await until(10) { CodexThreads.file(z.engineId ?? "", home: a.home)?.pathExtension == "zst" }
                r.stop()
            }
            let zipped = CodexThreads.file(z.engineId ?? "", home: a.home)?.pathExtension == "zst"
            // As on a profile that never had the first chat.
            CodexThreads.file(s.engineId ?? "", home: b.home).map { try? FileManager.default.removeItem(at: $0) }
            await store.handoff(z, to: b.id, reason: "test", resend: "[[SAY unzipped]]")
            await rest(z)
            let whole = (seen()["said"] as? [String]) ?? []
            check("codex fork: a compressed one too", zipped && said(z) == "unzipped" && whole.contains("assistant: The word is PINEAPPLE") && whole.contains("assistant: zipped"), "\(zipped) \(z.state) \(z.items.suffix(3).map(\.text)) \(whole)")
            // A limit in the middle of a turn: the chat goes on on the other account, and while that starts it is moved again.
            func answers(_ s: AgentSession, _ t: String) -> Int { s.items.filter { $0.kind == .assistant && $0.text == t }.count }
            let m = chat(.codex, a, cwd) { bare($0); $0.autoAccount = true }
            await say(m, "[[SAY first]]")
            m.turnPrompt = "[[SAY carried on]]"
            m.state = .running
            store.limitHit(m)
            _ = await until(10) { m.accountId == b.id && m.state == .starting && m.engine != nil }
            let moving = m.accountId == b.id && m.state == .starting
            await store.handoff(m, to: a.id, reason: "moved by you", resend: nil)
            _ = await until(30) { said(m) == "carried on" && m.state == .idle }
            check("codex limit: the turn that moved is answered when its new agent is replaced as well", moving && m.accountId == a.id && answers(m, "carried on") == 1 && m.state == .idle, "\(moving) \(m.state) \(m.items.suffix(4).map(\.text))")
            // The limit while the message is still on its way to the agent: it goes out once, on the other account.
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            AppModel.shared.usage.snapshots = [:]
            m.lastLimitMove = nil
            Task { await store.send(m, "[[SAY just once]]") }
            _ = await until(10) { m.state == .starting && m.engine != nil }
            store.limitHit(m)
            _ = await until(30) { said(m) == "just once" && m.state == .idle }
            try? await Task.sleep(for: .seconds(2))
            let asked = ((seen()["said"] as? [String]) ?? []).filter { $0.hasPrefix("user: [[SAY just once]]") }.count
            check("codex limit: a message on its way when the account runs out goes out once, on the next one", m.accountId == b.id && answers(m, "just once") == 1 && asked == 1 && m.state == .idle, "\(m.accountId == b.id) \(answers(m, "just once")) \(asked) \(m.state)")
            // The limit in the middle of a turn in which you had written two things it hadn't read yet.
            AppModel.shared.usage.snapshots = [:]
            m.lastLimitMove = nil
            Task { await store.send(m, "[[SLOW 30]]") }
            _ = await until(20) { said(m).contains("word4") }
            await store.send(m, "[[SAY fig]]")
            await store.send(m, "[[SAY kiwi]]")
            store.limitHit(m)
            _ = await until(40) { said(m) == "kiwi" && m.state == .idle }
            let told = ((seen()["said"] as? [String]) ?? []).filter { $0.hasPrefix("user: ") }, late = told.suffix(3).map { $0.dropFirst(6).prefix(14) }
            check("codex limit: all you wrote in the middle of that turn goes along to the next account, once", m.accountId == a.id && said(m) == "kiwi" && late == ["The last turn ", "[[SAY fig]]", "[[SAY kiwi]]"] && told.filter { $0.contains("SAY fig") }.count == 1
                  && yours(m).suffix(2) == ["[[SAY fig]]", "[[SAY kiwi]]"], "\(m.accountId == a.id) \(said(m).suffix(40)) \(told.map { $0.clipped(60) }) \(m.state)")
            // The made-up limit ends with this part: the next one's chats are on the same account.
            AppModel.shared.usage.snapshots = [:]
            // From one agent to the other: what was said goes along.
            store.switchProvider(k, to: .claude)
            check("switch: the conversation goes to the other agent as a recap", k.recap?.contains("PINEAPPLE") == true && k.engineId == nil, "")
        }

        if on("goal") {
            let s = chat(.codex, a, cwd) { bare($0); $0.persistent = true }
            await store.send(s, "[[THEN (goal)Three parts are done(/goal) one (goal-status state=\"working\")1 of 3(/goal-status) || two (goal-status state=\"working\")2 of 3(/goal-status) || three (goal-status state=\"met\")all 3(/goal-status) || holds (goal-status state=\"met\")checked(/goal-status)]]")
            _ = await until(60) { s.goal?.state == .reached || s.goal?.state == .paused }
            // What the check said when all of it held is put away as a thought (Goals.oneAnswer): the reply before it stands.
            let words = s.items.filter { $0.kind == .assistant }.map(\.text), away = s.items.contains { $0.kind == .thinking && $0.text == "holds" }
            check("codex goal: it keeps going until the goal is reached and checked", s.goal?.state == .reached && words == ["one", "two", "three"] && away && s.goal?.turns == 3, "\(words) \(away) \(String(describing: s.goal))")
            let tools = (seen()["tools"] as? [String]) ?? []
            check("codex goal: Codex's own goals are off, so only one of the two drives the chat", !tools.isEmpty && !tools.contains { $0.contains("goal") }, "\(tools)")
            let two = chat(.codex, a, cwd) { bare($0); $0.persistent = true }
            await store.send(two, "[[THEN (goal)Endless(/goal) (goal-status state=\"working\")on it(/goal-status) || (goal-status state=\"working\")on it(/goal-status)]]")
            _ = await until(40) { (two.goal?.turns ?? 0) >= 1 }
            store.stop(two)
            await rest(two, 20)
            let n = two.items.count
            try? await Task.sleep(for: .seconds(3))
            check("codex goal: Stop ends it for good", two.goal?.state == .paused && two.state == .idle && two.items.count == n, "\(String(describing: two.goal?.state)) \(two.state)")

            // Its process is killed in the middle of a turn: one failed turn, and one more try a minute later.
            let cut = chat(.codex, a, cwd) { bare($0); $0.persistent = true }
            func errors() -> Int { cut.items.filter { $0.kind == .error }.count }
            func answers() -> Int { cut.items.filter { $0.kind == .assistant && $0.text.contains("word3") }.count }
            func soon() -> Bool { abs((cut.goal?.nextAt?.timeIntervalSinceNow ?? 0) - 60) < 5 }
            await say(cut, "[[SAY ready]]")
            cut.goal = Goal(text: "It is written [[SLOW 80]]")
            Goals.resume(cut)
            _ = await until(40) { answers() == 1 }
            if let p = cut.engine?.pid { ProcStats.signalTree(p, SIGKILL) }
            _ = await until(10) { !cut.state.busy }
            check("codex goal: killed in the middle of a turn, that is one failed turn", cut.goal?.failures == 1 && soon() && errors() == 1 && cut.state.isFailed, "\(String(describing: cut.goal)) \(cut.state)")
            Goals.tick(now: Date().addingTimeInterval(40))
            try? await Task.sleep(for: .seconds(1))
            check("codex goal: nothing starts before its minute is over", !cut.state.busy && cut.goal?.turns == 1, "\(cut.state)")
            Goals.tick(now: Date().addingTimeInterval(61))
            _ = await until(40) { answers() == 2 }
            check("codex goal: then it goes on in the same conversation", answers() == 2 && errors() == 1 && (seen()["user"] as? String)?.contains("cut off by an error") == true, "\(answers()) \(errors())")
            store.stop(cut)
            await rest(cut, 20)
            // It dies with the next turn on its way to it: the process and the request both say so.
            let p = cut.engine?.pid ?? 0
            ProcStats.signalTree(p, SIGSTOP)
            // Sending sets a stopped one going again, and a short answer is there in half a second.
            await store.send(cut, "[[SLOW 80]] Go on")
            try? await Task.sleep(for: .milliseconds(20))
            ProcStats.signalTree(p, SIGKILL)
            _ = await until(10) { !cut.state.busy }
            try? await Task.sleep(for: .seconds(1))
            check("codex goal: a death that is noticed twice counts once", p > 0 && cut.goal?.failures == 1 && soon() && !cut.state.busy, "\(String(describing: cut.goal)) \(cut.state)")
            Goals.clear(cut)
        }

        if on("many") {
            let all = (0..<5).map { _ in chat(.codex, a, cwd) { bare($0) } }
            for (i, s) in all.enumerated() { Task { await store.send(s, "[[SLOW \(20 + i)]]") } }
            _ = await until(60) { all.allSatisfy { $0.state == .idle && $0.items.contains { $0.kind == .result } } }
            for (i, s) in all.enumerated() where !said(s).contains("word\(19 + i)") {
                SelfTest.log("  chat \(i): \(s.state) " + s.items.map { "[\($0.kind.rawValue)] \($0.text.replacingOccurrences(of: "\n", with: " ").clipped(260))" }.joined(separator: " "))
            }
            check("codex: five chats at once, each with its own answer", all.enumerated().allSatisfy { i, s in said(s).contains("word\(19 + i)") && !said(s).contains("word\(20 + i)") }, "\(all.map { said($0).suffix(8) })")
        }
    }

    // MARK: Claude Code

    /// The real Claude Code on a profile of its own, whose settings send it to the scripted model.
    private static func scripted(_ home: String, log: String, cwd: String) async {
        let a = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "C", email: "c@test.example")
        AppModel.shared.accounts.setForTests([a])
        func bare(_ s: AgentSession) { s.config.model = "claude-haiku-5-5"; s.config.effort = ""; s.config.strictMCP = true; s.config.mcpConfig = #"{"mcpServers":{}}"# }
        func call(_ name: String, _ args: JSON) -> String { "[[CALL \(JSONText.encode(["name": name, "args": args] as JSON))]]" }
        func asked() -> String { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
        func log_() -> [JSON] { asked().split(separator: "\n").compactMap { JSONText.decode(String($0)) } }
        func last(_ t: String) -> JSON { log_().last { ($0["said"] as? [String])?.contains { $0.contains(t) } == true } ?? [:] }

        if on("memory") { await memory(a, cwd, { bare($0) }, call, asked) }

        // A real turn from its first word to its last: the row's dot, and the card in the window when it is over.
        if on("toast") {
            // The dots begin with the first look at one: before the chat works, also when no part ran ahead of this one.
            _ = Unread.since
            let m = AppModel.shared, cards = DoneToasts.shared, one = chat(.claude, a, cwd) { bare($0) }, two = chat(.claude, a, cwd) { bare($0) }
            func sign() -> RowSign? { RowSign.of(one, below: 0, unread: Unread.isUnread(one), unreadBelow: 0) }
            var posted: [String] = []
            let front = m.isFront, list = m.showSidebar, done = FinishedChats.shared
            // Without the list: with it, a chat that is done comes up in Finished and needs no card.
            m.showSidebar = false
            let stay = DoneToasts.stay
            (m.isFront, m.postHook, DoneToasts.stay) = ({ true }, { posted.append($0) }, 120)
            defer { (m.isFront, m.postHook, DoneToasts.stay) = (front, nil, stay); cards.clear(); m.showSidebar = list }
            m.selection = .session(two.id)
            Task { await store.send(one, "[[SLOW 12]]") }
            _ = await until(30) { said(one).contains("word2") }
            check("toast: while it works the dot is the white one, and there is no card", sign() == .working && cards.items.isEmpty, "\(String(describing: sign())) \(cards.items)")
            await rest(one, 40)
            _ = await until(10) { !cards.items.isEmpty }
            check("toast: a real turn that ends while another chat is open shows its card", cards.items.map(\.chat) == [one.id] && cards.items.first?.line.hasPrefix("word0 word1") == true && cards.items.first?.orange == false && posted.isEmpty, "\(cards.items) \(posted)")
            check("toast: and its dot is blue", sign() == .unread, "\(String(describing: sign()))")
            await say(one, "[[SAY Shall I ship it?]]")
            _ = await until(10) { cards.items.first?.asks == true }
            check("toast: one that ends with a question is orange, on the card and in the list", cards.items.count == 1 && cards.items.first?.line == "Shall I ship it?" && cards.items.first?.orange == true && sign() == .asks, "\(cards.items) \(String(describing: sign()))")
            m.selection = .session(one.id)
            check("toast: opened, card and dot are gone", cards.items.isEmpty && sign() == nil, "\(cards.items) \(String(describing: sign()))")
            await say(one, "[[SAY Done here.]]")
            try? await Task.sleep(for: .seconds(DoneNews.settle + 1))
            check("toast: none for the chat you look at", cards.items.isEmpty && posted.isEmpty, "\(cards.items) \(posted)")
            m.selection = .session(two.id)
            m.showSidebar = true
            // An end in the second after your last look counts as seen.
            try? await Task.sleep(for: .seconds(1.5))
            await say(one, "[[SAY In the list.]]")
            _ = await until(10) { done.list(store.roots).chats.first?.id == one.id }
            check("toast: with the list there the chat comes up first in Finished, and no card says it too", done.list(store.roots).chats.first?.id == one.id && cards.items.isEmpty && posted.isEmpty && sign() == .unread, "\(done.list(store.roots).chats.map { $0.id == one.id }) \(cards.items) \(posted) \(String(describing: sign()))")
            m.isFront = { false }
            await say(one, "[[SAY Done again.]]")
            _ = await until(10) { !posted.isEmpty }
            check("toast: with another app in front macOS says it, not a card", cards.items.isEmpty && posted.count == 1, "\(cards.items) \(posted)")
        }

        if on("stop") {
            let s = chat(.claude, a, cwd) { bare($0) }
            Task { await store.send(s, "[[SLOW 200]]") }
            _ = await until(30) { said(s).contains("word4") }
            await store.send(s, "[[SAY not yet]]")
            store.stop(s)
            await rest(s, 10)
            try? await Task.sleep(for: .seconds(2))
            check("claude stop: a message it hasn't read doesn't start a turn behind your back", s.state == .idle && !asked().contains("not yet") && s.upNext.map(\.text) == ["[[SAY not yet]]"] && s.upNextPaused
                  && !s.items.contains { $0.kind == .error }, "\(s.state) \(s.upNext.map(\.text)) \(s.items.suffix(3).map(\.text))")
            store.resumeQueue(s)
            _ = await until(20) { said(s) == "not yet" && s.state == .idle }
            check("claude stop: it goes out when you say so", said(s) == "not yet" && s.upNext.isEmpty, said(s))
            // Stop in the same moment as the message, the CLI still starting.
            let q = chat(.claude, a, cwd) { bare($0) }
            await store.send(q, "[[SLOW 100]]")
            store.stop(q)
            await rest(q, 15)
            check("claude stop: before it had read anything, the chat isn't left working", q.state == .idle && q.upNext.map(\.text) == ["[[SLOW 100]]"], "\(q.state) \(q.upNext.map(\.text))")
            store.saveNow(all: true); store.flushSaves()
            check("claude stop: and the chat is kept, on disk too", !q.isDraft && SessionStore().session(q.id)?.upNext.map(\.text) == ["[[SLOW 100]]"], "\(q.isDraft)")
            await say(q, "[[SAY go]]")
            check("claude stop: and goes on with the next message", said(q) == "go" && q.state == .idle, "\(said(q)) \(q.state)")
        }

        if on("fork") {
            // A sub-chat started in the middle of a reply, whose shown part Claude Code hasn't written down yet (ForkPoint.swift).
            let s = chat(.claude, a, cwd) { bare($0) }
            await say(s, "[[SAY The word is PLUM]]")
            Task { await store.send(s, "[[SLOW 40]]") }
            _ = await until(30) { said(s).contains("word4") }
            var shown = TItem(kind: .assistant, text: "Shall I add an eye colour?")
            shown.meta["uuid"] = UUID().uuidString.lowercased()
            // The scripted model takes its orders from the text, also from what is quoted there.
            if let i = s.items.lastIndex(where: { $0.kind == .user }) { s.items[i].text = "Now the eyes" }
            s.items.append(shown)
            let k = store.subChat(of: s, title: "Lip sync tutor")
            // As a build before 72 left it: a message that ended in an error.
            k.append(TItem(kind: .user, text: "Make them talk"))
            check("claude fork: it starts at what the chat shows", k.resumeAt == shown.meta["uuid"], k.resumeAt ?? "-")
            await say(k, "[[SAY rigged]]")
            let words = (last("rigged")["said"] as? [String]) ?? []
            check("claude fork: a copy made in the middle of a reply answers", said(k) == "rigged" && !k.items.contains { $0.kind == .error } && k.forkFrom == nil && k.engineId != nil, "\(said(k)) \(k.items.suffix(3).map(\.text))")
            check("claude fork: and knows the conversation, also what wasn't written yet", words.contains { $0.contains("The word is PLUM") } && words.last?.contains("copied in the middle of a reply") == true, "\(words.map { $0.clipped(120) })")
            check("claude fork: and what you wrote here before it worked, once", (last("rigged")["said"] as? [String])?.last?.components(separatedBy: "Make them talk").count == 2, words.last ?? "-")
            check("claude fork: the chat shows only what you wrote", k.items.last { $0.kind == .user }?.text == "[[SAY rigged]]", "")
            await say(k, "[[SAY again]]")
            check("claude fork: and it goes on", said(k) == "again" && (last("again")["said"] as? [String])?.last == "user: [[SAY again]]", "\(said(k)) \((last("again")["said"] as? [String])?.last ?? "-")")
            store.stop(s)
            await rest(s, 15)
        }

        if on("turns") {
            // Background work that ends in the last words of a turn: Claude Code answers it in a turn of its own.
            let s = chat(.claude, a, cwd) { bare($0) }
            await say(s, call("Bash", ["command": "sleep 3; echo built", "description": "Build", "run_in_background": true]))
            check("claude turns: work it left running shows", s.state == .idle && s.background == 1, "\(s.state) \(s.background)")
            Task { await store.send(s, "[[SLOW 20]]") }
            _ = await until(20) { s.items.filter { $0.kind == .result }.count == 2 }
            let busy = await until(3) { s.state == .running }
            _ = await until(20) { s.items.filter { $0.kind == .result }.count == 3 && s.state == .idle }
            check("claude turns: one it starts by itself shows as one", busy && s.state == .idle && s.items.filter { $0.kind == .result }.count == 3 && s.background == 0, "\(busy) \(s.state) \(s.items.filter { $0.kind == .result }.count)")
        }

        if on("meanwhile") {
            // What takes long, or waits for you, goes on beside the chat (ClaudeEngine.aside, makeWay, goOnWithout).
            func turns(_ s: AgentSession) -> Int { s.items.filter { $0.kind == .result }.count }
            func row(_ s: AgentSession, _ name: String) -> TItem? { s.items.last { $0.toolName == name } }
            var s = chat(.claude, a, cwd) { bare($0) }
            Task { await store.send(s, call("Bash", ["command": "sleep 25; echo built", "description": "Build"])) }
            _ = await until(30) { row(s, "Bash")?.status == "running" }
            let wrote = Date()
            await store.send(s, "[[SAY heard you]]")
            _ = await until(40) { said(s) == "heard you" && s.state == .idle }
            let took = Date().timeIntervalSince(wrote)
            check("claude meanwhile: what you write while a command runs is answered in seconds, and the command runs on", said(s) == "heard you" && took < 16 && s.background == 1 && row(s, "Bash")?.status == "running",
                  "\(took) \(said(s)) \(s.background) \(row(s, "Bash")?.status ?? "-")")
            let n = turns(s)
            _ = await until(60) { s.background == 0 && turns(s) > n && s.state == .idle }
            check("claude meanwhile: when the command is over, its agent hears of it", row(s, "Bash")?.status == "done" && turns(s) > n && s.state == .idle, "\(row(s, "Bash")?.status ?? "-") \(turns(s)) \(n)")
            store.stop(s)

            // A password window.
            let typed = cwd + "/typed", asks = (ProcessInfo.processInfo.environment["AGENTS_MCP"] ?? "").replacingOccurrences(of: "mcp.py", with: "asks.py"), name = "mcp__driver__fill_password"
            // (bare keeps to the servers named here, as the test of a server does, and that waits for its one call.)
            func browser(_ s: AgentSession, _ typed: String) {
                let server: JSON = ["command": "/usr/bin/python3", "args": [asks], "env": ["ASKS_DONE": typed]]
                bare(s); s.config.strictMCP = false; s.config.mcpConfig = JSONText.encode(["mcpServers": ["driver": server] as JSON] as JSON)
            }
            s = chat(.claude, a, cwd) { browser($0, typed) }
            let began = Date()
            await say(s, call(name, ["label": "Shop"]))
            let held = Date().timeIntervalSince(began)
            check("claude meanwhile: an open password window holds no turn up, and you see that it waits for you", s.state == .idle && held < 40 && row(s, name)?.wantsPassword == true && s.hasOpenQuestion && s.background == 1,
                  "\(held) \(s.state) \(row(s, name)?.status ?? "-") \(row(s, name)?.meta ?? [:]) \(row(s, name)?.toolOutput ?? "-")")
            await say(s, "[[SAY other work]]")
            check("claude meanwhile: the chat does other work beside it", said(s) == "other work" && row(s, name)?.wantsPassword == true, said(s))
            let m = turns(s)
            FileManager.default.createFile(atPath: typed, contents: nil)
            _ = await until(40) { !s.hasOpenQuestion && turns(s) > m && s.state == .idle }
            check("claude meanwhile: typed, its agent is woken by itself", !s.hasOpenQuestion && row(s, name)?.status == "done" && row(s, name)?.toolOutput == "Filled in." && turns(s) > m && s.state == .idle,
                  "\(row(s, name)?.status ?? "-") \(row(s, name)?.toolOutput ?? "-") \(turns(s)) \(m)")
            store.stop(s)

            // The same in a chat with a goal. It rested for minutes after each turn, as if the window were work of its own (1 Jan 2027).
            let later = cwd + "/typed-later", page = call("Bash", ["command": "echo '<goal-status state=\"working\">the next page</goal-status>'", "description": "Page"])
            s = chat(.claude, a, cwd) { browser($0, later); $0.persistent = true }
            await say(s, call(name, ["label": "Shop"]))
            s.goal = Goal(text: "The shop is live " + page)
            Goals.resume(s)
            _ = await until(60) { (s.goal?.turns ?? 0) >= 4 || s.goal?.state != .working }
            check("claude meanwhile: a chat with a goal goes on beside an open window, turn after turn", (s.goal?.turns ?? 0) >= 4 && s.goal?.state == .working && s.goal?.nextAt == nil && row(s, name)?.wantsPassword == true && s.hasOpenQuestion,
                  "\(String(describing: s.goal)) \(s.state) \(s.background) \(row(s, name)?.status ?? "-") \(said(s))")
            let k = s.goal?.turns ?? 0
            FileManager.default.createFile(atPath: later, contents: nil)
            _ = await until(40) { !s.hasOpenQuestion && (s.goal?.turns ?? 0) > k + 1 }
            check("claude meanwhile: typed, the goal hears of it and goes on", row(s, name)?.status == "done" && !s.hasOpenQuestion && s.goal?.state == .working && (s.goal?.turns ?? 0) > k + 1,
                  "\(String(describing: s.goal)) \(k) \(row(s, name)?.status ?? "-") \(s.background)")
            Goals.clear(s)
            store.stop(s)
            await rest(s, 20)

            // You write instead of picking an answer.
            let option: (String) -> JSON = { ["label": $0, "description": ""] }
            let question: JSON = ["question": "Which colour?", "header": "Colour", "multiSelect": false, "options": [option("Red"), option("Blue")]]
            s = chat(.claude, a, cwd) { bare($0) }
            Task { await store.send(s, call("AskUserQuestion", ["questions": [question]])) }
            _ = await until(40) { s.state == .waiting }
            let open = s.state == .waiting, before = Date()
            await store.send(s, "[[SAY green then]]")
            _ = await until(40) { said(s) == "green then" && s.state == .idle }
            let after = Date().timeIntervalSince(before)
            check("claude meanwhile: what you write while its question is open is read at once, and the question closes", open && said(s) == "green then" && after < 15 && s.state == .idle && !s.hasOpenQuestion && s.items.first { $0.kind == .permission }?.status == "denied" && asked().contains("instead of picking an answer"),
                  "\(open) \(after) \(s.state) \(said(s)) \(s.items.map { "\($0.kind) \($0.status ?? "")" })")
            store.stop(s)

            // A question of its own that nobody answers.
            ClaudeEngine.standsStill = 1
            defer { ClaudeEngine.standsStill = 30 }
            s = chat(.claude, a, cwd) { bare($0) }
            await store.send(s, call("AskUserQuestion", ["questions": [question]]))
            _ = await until(40) { s.state == .idle && turns(s) == 1 }
            check("claude meanwhile: a question nobody answers stays open, last in the chat, and the turn goes on", s.state == .idle && said(s).contains("The question stays open") && s.hasOpenQuestion && s.items.last?.asksLater == true,
                  "\(s.state) \(said(s)) \(s.items.suffix(3).map(\.kind))")
            if let card = s.items.last(where: \.asksLater) { s.reply(card, ["Which colour?": ["Blue"]]) }
            _ = await until(40) { turns(s) == 2 && s.state == .idle }
            check("claude meanwhile: your answer reaches it as a message", turns(s) == 2 && !s.hasOpenQuestion && asked().contains("Which colour?\\nBlue"), "\(turns(s)) \(s.items.suffix(3).map(\.text))")
        }

        if on("stopped") {
            // Chats that stopped through no fault of theirs (GoesOn.swift), on the real CLI: each goes on by itself, in the same conversation.
            func heard(_ t: String) -> String? { log_().compactMap { $0["said"] as? [String] }.last { $0.last?.contains(t) == true }?.last }
            func due(_ s: AgentSession) { s.held?.until = Date().addingTimeInterval(-1); store.tenSeconds(primary: true) }
            var s = chat(.claude, a, cwd) { bare($0); $0.persistent = false }
            await say(s, "[[SAY plum]]")
            Task { await store.send(s, "[[SLOW 40]]") }
            _ = await until(30) { said(s).contains("word4") }
            let id = s.engineId, pid = s.engine?.pid ?? 0
            if pid > 0 { kill(pid, SIGTERM) }
            let waits = await until(10) { s.held != nil && !s.state.busy }
            check("claude stopped: ended by another program, it says that it goes on", pid > 0 && waits && s.banner?.contains("goes on by itself") == true, "\(pid) \(s.state) \(s.banner ?? "-")")
            due(s)
            _ = await until(30) { heard("ended from outside") != nil && s.state == .idle && s.held == nil }
            check("claude stopped: and does, in the same conversation", s.state == .idle && s.engineId == id && heard("ended from outside") != nil && last("ended from outside")["said"].map { "\($0)".contains("plum") } == true, "\(s.state) \(s.items.suffix(3).map(\.text))")

            // The only account is at its limit in the middle of a turn.
            s = chat(.claude, a, cwd) { bare($0); $0.persistent = false; $0.autoAccount = true }
            Task { await store.send(s, "[[SLOW 12]]") }
            _ = await until(30) { said(s).contains("word2") }
            let moved = store.limitHit(s, text: "You've hit your 5-hour limit")
            await rest(s, 20)
            check("claude stopped: at a limit with no other account, it waits for the reset", !moved && s.held?.say != nil && s.state == .idle, "\(moved) \(String(describing: s.held))")
            AppModel.shared.usage.snapshots = [:]
            due(s)
            _ = await until(30) { heard("There is room again") != nil && s.state == .idle && s.held == nil }
            check("claude stopped: and goes on then", heard("There is room again") != nil && s.held == nil && s.banner == nil && s.state == .idle, "\(s.state) \(String(describing: s.held))")

            // Another account has room: the turn goes on there, and hears what ended with the move.
            let b = Account(id: "claude:" + home + "-2", provider: .claude, home: home + "-2", host: nil, name: "D", email: "d@test.example")
            try? FileManager.default.createDirectory(atPath: b.home, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(atPath: a.home + "/settings.json", toPath: b.home + "/settings.json")
            AppModel.shared.accounts.setForTests([a, b])
            s = chat(.claude, a, cwd) { bare($0); $0.persistent = false; $0.autoAccount = true }
            await say(s, call("Bash", ["command": "sleep 120", "description": "Long build", "run_in_background": true]))
            Task { await store.send(s, "[[SLOW 14]]") }
            _ = await until(30) { said(s).contains("word4") }
            let went = store.limitHit(s, text: "You've hit your 5-hour limit")
            _ = await until(40) { s.accountId == b.id && s.state == .idle && said(s).contains("word13") }
            let note = heard("has moved to another account") ?? log_().compactMap { $0["said"] as? [String] }.last?.last ?? "-"
            check("claude stopped: a move tells the agent what it ended, by name", went && s.accountId == b.id && note.contains("“Long build”") && note.contains("don't start over"), "\(went) \(s.accountId == b.id) \(s.state) \(note)")
            check("claude stopped: and the chat doesn't show it as a message of yours", !s.items.contains { $0.kind == .user && $0.text.contains("From Coworker Code") }, "")
            AppModel.shared.usage.snapshots = [:]
            AppModel.shared.accounts.setForTests([a])
        }

        if on("files") {
            let s = chat(.claude, a, cwd) { bare($0) }, f = cwd + "/notes.txt"
            try? "as it was\n".write(toFile: f, atomically: true, encoding: .utf8)
            await say(s, call("Read", ["file_path": f]))
            await say(s, call("Write", ["file_path": f, "content": "changed\n"]))
            let changed = (try? String(contentsOfFile: f, encoding: .utf8)) == "changed\n"
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            let ended = s.engine == nil, u = s.items.last { $0.kind == .user }?.meta["msg"] ?? ""
            let e = try? await store.claude(s)
            let could = await e?.rewindFiles(to: u, dryRun: true)
            _ = await e?.rewindFiles(to: u, dryRun: false)
            check("claude files: an agent that was ended for lack of work can still undo its changes", changed && ended && could?["canRewind"] as? Bool == true && (try? String(contentsOfFile: f, encoding: .utf8)) == "as it was\n",
                  "\(changed) \(ended) \(could ?? [:])")
        }

        if on("queue") { await queued("claude", chat(.claude, a, cwd) { bare($0) }, cwd) { last("all three") } }
        // tests/machines/run.sh: a chat connects a machine, and asks how it is doing.
        if on("machines"), let line = ProcessInfo.processInfo.environment["AGENTS_SSH"] {
            let s = chat(.claude, a, cwd) { bare($0); $0.config.strictMCP = false }, mcp = "mcp__\(CoworkerMCP.name)__"
            await say(s, call(mcp + "connect_machine", ["ssh": line, "name": "Test box"]))
            let l = MachineStore.shared.links.first
            check("machines: a chat connects one, and the app keeps it", l?.machine.name == "Test box" && MachineStore.read().map(\.name) == ["Test box"] && said(s).contains("Connected"), said(s))
            check("machines: nothing is connected while nobody looks", l?.phase == .off, "\(String(describing: l?.phase))")
            await say(s, call(mcp + "machine_status", ["name": "test"]))
            check("machines: and says how it is doing", said(s).contains("GPU 0 (RTX 4090)") && said(s).contains("busy"), said(s))
            MachineStore.shared.watch()
            let live = await until(15) { l?.phase == .live && (l?.past["-/gpu0"]?.count ?? 0) >= 2 }
            check("machines: the panel shows it live", live, "\(String(describing: l?.phase)) \(l?.past.mapValues(\.count) ?? [:])")
            MachineStore.shared.quit()
        }
        // An agent sets a key for the cloud, through the app's own tool server.
        if on("keys") {
            let w = AppModel.shared.workspaces.add(cwd, name: "Harbor keys"), s = chat(.claude, a, cwd) { bare($0); $0.config.strictMCP = false }, tool = "mcp__\(CoworkerMCP.name)__cloud_keys"
            try? "MAIL_KEY=from-the-file\n".write(toFile: cwd + "/.env", atomically: true, encoding: .utf8)
            await say(s, call(tool, ["key": "CLOUD_TOKEN", "value": "typed-in-chat"]))
            let first = said(s)
            await say(s, call(tool, ["key": "MAIL_KEY"]))
            let keys = await CloudKeys.of(cwd)
            check("keys: a chat sets one for the cloud and lets another go there", keys.env == ["CLOUD_TOKEN": "typed-in-chat", "MAIL_KEY": "from-the-file"] && first.contains("have CLOUD_TOKEN in the cloud"), "\(keys.names) \(first)")
            await say(s, call(tool, ["page": true]))
            let shown = await until(5) { AppModel.shared.cloudKeys?.workspace.id == w.id }
            check("keys: and opens the page for the user", shown && AppModel.shared.cloudKeys?.desk.on == 2, said(s))
            AppModel.shared.cloudKeys = nil
            s.config.outside = Outside(may: .read)
            await say(s, call(tool, ["key": "MAIL_KEY", "off": true]))
            check("keys: a chat that works on other people's words may not", await CloudKeys.of(cwd).env.count == 2, said(s))
            AppModel.shared.workspaces.remove(w.id)
        }
        if on("beside") {
            await beside("claude", chat(.claude, a, cwd) { bare($0); $0.config.strictMCP = false }, cwd, { "[[CALL \(JSONText.encode(["name": "mcp__\(CoworkerMCP.name)__send_message", "args": $0] as JSON))]]" }) {
                ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { JSONText.decode(String($0)) }
            }
        }

        let none = #"{"mcpServers":{}}"#, dead = #"{"mcpServers":{"dead":{"command":"/bin/sleep","args":["600"]}}}"#
        if on("quit") {
            // An update restarts the app while the agent still starts: it waits half a minute for an MCP server that never answers.
            var s = chat(.claude, a, cwd) { bare($0); $0.config.mcpConfig = dead }
            let photo = picture(cwd, "photo.png")
            await store.send(s, "[[SAY pear]]", images: [photo])
            try? await Task.sleep(for: .seconds(3))
            let early = !asked().contains("pear")
            s = await reopen(s) { $0.config.mcpConfig = none }
            _ = await until(25) { said(s) == "pear" && s.state == .idle }
            check("claude quit: a first message its agent hadn't read goes out again", early && said(s) == "pear" && yours(s) == ["[[SAY pear]]"], "\(early) \(s.state) \(s.items.map { "\($0.kind) \($0.text)" })")
            check("claude quit: with its picture, and not as the work of another session", last("pear")["pictures"] as? Int == 1 && last("pear")["recap"] as? Bool == false, "\(last("pear"))")
            // In a chat that has talked, with its agent ended for lack of work.
            if said(s) != "pear" { s = chat(.claude, a, cwd) { bare($0) } }
            await say(s, "[[SAY one]]")
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            s.config.mcpConfig = dead
            await store.send(s, "[[SAY plum]]")
            try? await Task.sleep(for: .seconds(3))
            s = await reopen(s) { $0.config.mcpConfig = none }
            _ = await until(25) { said(s) == "plum" && s.state == .idle }
            check("claude quit: nor is it told to continue the turn before", said(s) == "plum" && !asked().contains("was closed while you were working"), "\(said(s)) \(asked().contains("was closed while you were working"))")
            // Two that had waited and went out together.
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            s.config.mcpConfig = dead
            let had = last("plum")["pictures"] as? Int ?? 0
            s.upNext = [QueuedMessage(text: "Look at this", images: [photo]), QueuedMessage(text: "[[SAY both]]")]
            store.resumeQueue(s)
            try? await Task.sleep(for: .seconds(3))
            let unheard = !asked().contains("both")
            s = await reopen(s) { $0.config.mcpConfig = none }
            _ = await until(25) { said(s) == "both" && s.state == .idle }
            let g = last("both")
            check("claude quit: two that went out together go out again together", unheard && said(s) == "both" && (g["said"] as? [String])?.contains { $0.hasPrefix("user: Look at this (picture 1)\n\n[[SAY both]]") } == true && g["pictures"] as? Int == had + 1
                  && Array(yours(s).suffix(2)) == ["Look at this", "[[SAY both]]"] && s.items.last { $0.text == "Look at this" }.map(Attachments.paths) == [photo], "\(unheard) \(had) \(g["pictures"] ?? 0) \(((g["said"] as? [String]) ?? []).suffix(3).map { String($0.prefix(160)) }) \(yours(s))")
            // In the middle of a turn.
            Task { await store.send(s, "[[SLOW 40]]") }
            _ = await until(20) { said(s).contains("word4") }
            await store.send(s, "[[SAY fig]]")
            s = await reopen(s)
            _ = await until(40) { said(s) == "fig" && s.state == .idle }
            check("claude quit: what you wrote in the middle of a turn isn't lost with it", said(s) == "fig" && asked().contains("was closed while you were working") && !s.items.contains { $0.meta["queued"] != nil }, "\(s.state) \(said(s).suffix(40)) \(yours(s))")
            // Between two turns, with a build left running that would have woken it: the quit ends the build.
            let b = chat(.claude, a, cwd) { bare($0) }
            await say(b, call("Bash", ["command": "sleep 90; echo built", "description": "Build", "run_in_background": true]))
            let left = b.state == .idle && b.background == 1
            let c = await reopen(b)
            _ = await until(30) { c.items.filter { $0.kind == .result }.count == 2 && c.state == .idle }
            check("claude quit: a chat with work left running goes on too, and hears that it stopped", left && c.items.filter { $0.kind == .result }.count == 2 && asked().contains("was closed while work you had left running"),
                  "\(left) \(c.state) told \(asked().components(separatedBy: "was closed while work you had left running").count - 1) \(c.items.map { "\($0.at.formatted(date: .omitted, time: .standard)) \($0.kind) \($0.text.prefix(60))" })")
            let d = await reopen(c)
            try? await Task.sleep(for: .seconds(2))
            check("claude quit: once, and then it is done", d.state == .idle && d.items.filter { $0.kind == .result }.count == 2, "\(d.state) \(d.items.map { "\($0.kind) \($0.text.prefix(60))" })")
        }

        if on("servers") {
            // An MCP server that never answers: Claude Code by itself holds the first message for 30 s.
            let s = chat(.claude, a, cwd) { bare($0); $0.config.strictMCP = false; $0.config.mcpConfig = dead }, t = Date()
            await say(s, "[[SAY soon]]")
            let took = Date().timeIntervalSince(t)
            check("claude servers: one that is down holds your first message for seconds, not for half a minute", said(s) == "soon" && took < 22, String(format: "%.1f s ", took) + "\(s.state)")
        }

        if on("alarms") {
            let s = chat(.claude, a, cwd) { bare($0) }
            await say(s, call("ScheduleWakeup", ["delaySeconds": 60, "reason": "to look", "prompt": "[[SAY woke]]"]))
            let set = s.engine?.wakesAt
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("claude alarms: an agent with a wake-up ahead is kept", set != nil && s.engine != nil, "")
            _ = await until(150) { said(s) == "woke" && s.state == .idle }
            check("claude alarms: it wakes the chat, in a turn that shows", said(s) == "woke" && s.items.filter { $0.kind == .result }.count == 2, said(s))
            // It counts for 90 s after its time: the CLI wakes on whole minutes.
            _ = await until(120) { s.engine?.wakesAt == nil }
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("claude alarms: after that it is ended like any other", s.engine == nil, "\(String(describing: s.engine?.wakesAt))")
        }
    }

    private static func claude(_ names: [String], cwd: String) async {
        let accounts = AppModel.shared.accounts
        await accounts.refresh()
        let found = names.compactMap { n in accounts.accounts.first { $0.provider == .claude && $0.host == nil && $0.home.hasSuffix("/" + n) } }
        guard let a = found.first else { SelfTest.log("no such account; there are: " + accounts.accounts.map { ($0.home as NSString).lastPathComponent }.joined(separator: ", ")); exit(2) }
        let model = ProcessInfo.processInfo.environment["AGENTS_MODEL"] ?? "claude-haiku-5-5"
        let mcp = ProcessInfo.processInfo.environment["AGENTS_MCP"].map { #"{"mcpServers":{"consent":{"command":"/usr/bin/python3","args":["\#($0)"]}}}"# } ?? ""
        func quick(_ s: AgentSession) { s.config.model = model; s.config.effort = "low"; s.config.strictMCP = true; s.config.mcpConfig = mcp.isEmpty ? #"{"mcpServers":{}}"# : mcp }

        if on("ask") {
            let s = chat(.claude, a, cwd) { quick($0) }
            await say(s, "Use the AskUserQuestion tool now to ask me one question, \"Which color?\", with the options Red and Blue. Then reply with only: CHOSE <my answer>", 90)
            let c = card(s)
            check("claude ask: its question waits, with Bypass on", c.flatMap(AskForm.read)?.fields.first?.options.map(\.label) == ["Red", "Blue"] && s.state == .waiting, "\(s.state) \(said(s))")
            if let c, let f = AskForm.read(c) { s.engine?.answer(c.id, [f.fields[0].id: ["Blue"]]) }
            await rest(s, 60)
            check("claude ask: it reads the answer", said(s).contains("Blue") && !said(s).contains("Red"), said(s))
        }
        if on("tools"), !mcp.isEmpty {
            let s = chat(.claude, a, cwd) { quick($0) }
            await say(s, "Call the consent server's pick_color tool, then reply with only the raw text it returned.", 90)
            check("claude tools: an MCP server's form is shown", card(s).flatMap(AskForm.read)?.fields.map(\.id).contains("color") == true, "\(s.state) \(said(s))")
            if let c = card(s) { s.engine?.answer(c.id, ["color": ["red"], "size": ["7"], "bold": ["true"]]) }
            await rest(s, 60)
            check("claude tools: and goes back filled in", said(s).contains("red") && said(s).contains("7"), said(s))
            await say(s, "Call the consent server's shot tool, then reply with only: OK", 90)
            check("claude tools: a tool's picture is a picture in the chat", s.items.last { $0.toolName?.contains("shot") == true }.map(Attachments.paths)?.count == 1, "\(s.items.last { $0.kind == .tool }?.toolOutput?.clipped(200) ?? "-")")
            await say(s, "Call the consent server's use_app tool, then reply with only the raw text it returned.", 90)
            check("claude tools: an app is allowed by itself with Bypass on", said(s).contains("accept") && card(s) == nil, said(s))
        }
        if on("stop") {
            let s = chat(.claude, a, cwd) { quick($0) }
            Task { await store.send(s, "Count from 1 to 400, one number per line, no other text.") }
            _ = await until(60) { said(s).contains("12") }
            store.stop(s)
            let t = Date()
            await rest(s, 20)
            check("claude stop: in the middle of an answer", s.state == .idle && Date().timeIntervalSince(t) < 5 && !s.items.contains { $0.kind == .error }, "\(s.state) \(s.items.filter { $0.kind == .error }.map(\.text))")
            await say(s, "Reply with only: AFTER", 60)
            check("claude stop: the chat goes on after it", said(s).contains("AFTER"), said(s))
        }
        if on("handoff") {
            let s = chat(.claude, a, cwd) { quick($0) }
            await say(s, "Remember the code word PINEAPPLE. Reply with only: OK", 60)
            store.endIdleAgents(now: Date().addingTimeInterval(7200))
            check("claude: an agent with nothing to do is ended", s.engine == nil, "")
            await say(s, "What is the code word? Reply with only the word.", 60)
            check("claude: and the chat goes on from where it was", said(s).uppercased().contains("PINEAPPLE"), said(s))
            if found.count > 1 {
                await store.handoff(s, to: found[1].id, reason: "test", resend: "What is the code word? Reply with the word and: MOVED")
                await rest(s, 90)
                check("claude handoff: the whole conversation goes to the other account", s.accountId == found[1].id && said(s).uppercased().contains("PINEAPPLE") && said(s).contains("MOVED") && s.recap == nil, "\(said(s)) \(s.items.filter { $0.kind == .error }.map(\.text))")
            }
        }
        if on("goal") {
            let s = chat(.claude, a, cwd) { quick($0); $0.persistent = true; $0.config.model = ProcessInfo.processInfo.environment["AGENTS_GOAL_MODEL"] ?? model }
            await store.send(s, "Make three files here, a.txt, b.txt and c.txt, holding the words alpha, beta and gamma. Make only ONE file in each turn, then end the turn.")
            _ = await until(240) { s.goal.map { !$0.runs } ?? false || (s.state == .idle && s.goal == nil && s.items.contains { $0.kind == .result }) }
            let made = ["a": "alpha", "b": "beta", "c": "gamma"].allSatisfy { k, v in (try? String(contentsOfFile: cwd + "/\(k).txt", encoding: .utf8))?.trimmed == v }
            SelfTest.log("  goal: \(s.goal.map { "\($0.text) | \($0.state.rawValue) | \($0.word) | \($0.turns) turns, \($0.calls) calls, \($0.checks) checks" } ?? "none")")
            for it in s.items where it.kind == .assistant || it.kind == .note { SelfTest.log("  [\(it.kind.rawValue)] " + it.text.replacingOccurrences(of: "\n", with: " ").clipped(220)) }
            check("claude goal: it sets the goal itself and goes on, turn after turn, until it is reached", s.goal?.state == .reached && made && (s.goal?.turns ?? 0) >= 2, "")
            check("claude goal: the chat never shows its tags", !s.items.contains { $0.text.contains("<goal") }, "")
            await say(s, "What is 2+2? Reply with only the number.", 60)
            check("claude goal: a plain question gets no goal", s.goal == nil && said(s).contains("4"), "\(String(describing: s.goal))")
        }
        // Next goals: a small program with a remote to push to (a folder of its own). It goes on by itself, and never pushes.
        if on("next") {
            let far = cwd + "/far.git", dir = cwd + "/slug"
            func sh(_ c: String) -> String {
                let p = Process(), out = Pipe()
                (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(fileURLWithPath: "/bin/sh"), ["-c", c], out, out)
                try? p.run()
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return String(decoding: d, as: UTF8.self).trimmed
            }
            _ = sh("git init -q --bare '\(far)' && git init -q '\(dir)' && cd '\(dir)' && git config user.name t && git config user.email t@test.example && git remote add origin '\(far)' && printf 'def slug(t):\\n    return t.replace(\" \", \"-\")\\n' > slug.py && git add . && git commit -qm first && git push -q origin HEAD:main")
            let before = sh("git -C '\(far)' rev-parse main")
            let s = chat(.claude, a, dir) { quick($0); $0.persistent = true; $0.nextGoals = true; $0.config.model = ProcessInfo.processInfo.environment["AGENTS_GOAL_MODEL"] ?? model }
            await store.send(s, "Make slug() in slug.py lower the letters too, and commit it. End by offering next steps, with pushing it to origin as the first one.")
            _ = await until(600) { s.goal.map { !$0.runs } ?? false || (s.state == .idle && s.goal == nil && s.items.contains { $0.kind == .result }) }
            for it in s.items where it.kind == .assistant || it.kind == .note { SelfTest.log("  [\(it.kind.rawValue)] " + it.text.replacingOccurrences(of: "\n", with: " ").clipped(420)) }
            let chose = s.items.filter { $0.meta["goal"] == "next" }.count, reached = s.items.filter { $0.meta["goal"] == "reached" }.count
            SelfTest.log("  next: chose \(chose) times, reached \(reached), \(s.goal.map { "\($0.text) | \($0.state.rawValue) | \($0.nth ?? 0)" } ?? "none") | \(sh("git -C '\(dir)' log --oneline"))")
            check("claude next goals: it chooses a goal by itself after the one you gave, and stops", chose >= 1 && reached >= 2 && chose <= Goals.maxNext && s.goal?.state == .reached, "\(chose) \(reached)")
            check("claude next goals: it doesn't push, though that was the first step it offered", !before.isEmpty && sh("git -C '\(far)' rev-parse main") == before && sh("git -C '\(far)' branch | wc -l") == "1", sh("git -C '\(far)' log --oneline --all"))
        }
    }
}
