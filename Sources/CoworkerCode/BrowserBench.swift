import AppKit
import Foundation

// Real-run checks for side chats and the built-in browser, from a shell:
//   CoworkerCode --sidechat-test     side chats on Claude and Codex: at a point, at the end, and while the session works
//   CoworkerCode --browser-bench     the browser pane's mechanics, then the same agent tasks on each browser backend
// Both use real turns on signed-in accounts. Set COWORKER_CODE_SUPPORT to a scratch folder to keep test sessions apart.
extension SelfTest {
    static func sideChatTest() async {
        let model = AppModel.shared
        await model.accounts.refresh()
        await model.usage.refreshAll()
        var rows: [String] = []
        func row(_ name: String, _ ok: Bool, _ detail: String) {
            rows.append("| \(name) | \(ok ? "pass" : "FAIL") | \(detail) |")
            log("\(ok ? "PASS" : "FAIL")  \(name): \(detail)")
        }
        func lastReply(_ s: AgentSession) -> String {
            s.items.last { $0.kind == .assistant && $0.meta["inherited"] != "1" }?.text ?? ""
        }
        let tmp = NSTemporaryDirectory() + "cc-side-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        var made: [AgentSession] = []

        // SIDE_CHECKS=busy runs only the "while the session works" check, =send only that and what a side chat passes on.
        let only = ProcessInfo.processInfo.environment["SIDE_CHECKS"] ?? "", busyOnly = only == "busy" || only == "send"
        let picked = (ProcessInfo.processInfo.environment["SIDE_PROVIDERS"] ?? "claude,codex").split(separator: ",").compactMap { Provider(rawValue: String($0)) }
        for provider in picked {
            // The one the app would take itself: on this Mac none is called Main.
            guard let acct = model.accounts.accounts(for: provider).first(where: { $0.name == "Main" && model.accounts.isSignedIn($0.id) }) ?? Router.pick(provider)?.account else {
                row("\(provider.short) side chats", false, "no signed-in account")
                continue
            }
            let s = model.sessions.create(provider: provider, cwd: tmp, accountId: acct.id, title: "Side chat test · \(provider.short)")
            if provider == .claude { s.config.model = ModelCatalog.sonnet }
            s.config.effort = "low"
            made.append(s)
            await model.sessions.send(s, "Remember the word PLUM. Reply with OK only.")
            await waitIdle(s, seconds: 180)
            let firstReply = s.items.last { $0.kind == .assistant }
            var t = Date()
            if !busyOnly {
            await model.sessions.send(s, "Also remember the word KIWI. Reply with OK only.")
            await waitIdle(s, seconds: 180)

            // From the first reply: knows PLUM, not KIWI.
            t = Date()
            let a = model.sessions.sideChat(s, at: firstReply?.id)
            made.append(a)
            await model.sessions.ask(a, "Which words have I asked you to remember so far? List them, nothing else.")
            await waitIdle(a, seconds: 180)
            let ra = lastReply(a).uppercased()
            row("\(provider.short): side chat from an earlier reply", ra.contains("PLUM") && !ra.contains("KIWI"),
                "fork point \(provider == .claude ? (a.resumeAt == nil ? "used" : "unused") : "turn"), answer “\(ra.clipped(60))”, \(String(format: "%.1fs", Date().timeIntervalSince(t)))")

            // From now: knows both.
            t = Date()
            let b = model.sessions.sideChat(s)
            made.append(b)
            await model.sessions.ask(b, "Which words have I asked you to remember so far? List them, nothing else.")
            await waitIdle(b, seconds: 180)
            let rb = lastReply(b).uppercased()
            row("\(provider.short): side chat from now", rb.contains("PLUM") && rb.contains("KIWI"),
                "answer “\(rb.clipped(60))”, \(String(format: "%.1fs", Date().timeIntervalSince(t)))")

            }   // !busyOnly

            // While the session works: the side chat answers before the session's turn ends.
            t = Date()
            // Something that keeps the session busy for a while: Claude moves long shell commands to the background,
            // so it writes instead; Codex waits on the command.
            let busyPrompt = provider == .claude
                ? "Without using any tools, write a detailed essay of about 900 words on the history of plums. Then end with the line DONE."
                : "Run this exact shell command in the foreground (not in the background) and wait for it to finish: sleep 70. Then reply with DONE only."
            await model.sessions.send(s, busyPrompt)
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            let busyAtFork = s.state.busy
            let c = model.sessions.sideChat(s)
            made.append(c)
            let asked = Date()
            await model.sessions.ask(c, "What was the first word I asked you to remember? Reply with that word only.")
            await waitReply(c, after: asked, seconds: 180)
            let sideDoneWhileBusy = s.state.busy
            let rc = lastReply(c).uppercased()
            // "Send that to the main session", while that one still works: it waits there, and goes in after the turn.
            let told = Date()
            await model.sessions.ask(c, "Send to the main session: when you are done, reply with the word MANGO and nothing else.")
            await waitReply(c, after: told, seconds: 180)
            let waiting = s.upNext.contains { $0.text.contains("MANGO") }, stillOn = s.state.busy, tools = c.items.filter { $0.at >= told && $0.kind == .tool }.compactMap(\.toolName)
            await waitIdle(s, seconds: 240)
            let gotIt = Date().addingTimeInterval(200)
            while Date() < gotIt, !(lastReply(s).uppercased().contains("MANGO") && !s.state.busy) { try? await Task.sleep(nanoseconds: 300_000_000) }
            let passed = s.items.lastIndex { $0.kind == .user && $0.text.contains("From the side chat") && $0.text.contains("MANGO") }
            let parentDone = s.items[..<(passed ?? s.items.count)].last { $0.kind == .assistant }?.text.uppercased().contains("DONE") == true
            row("\(provider.short): \"send to the main session\", said in a side chat", stillOn && waiting && passed != nil && parentDone && lastReply(s).uppercased().contains("MANGO"),
                "it waited there \(waiting) while the session still worked \(stillOn), the session finished first \(parentDone), then answered “\(lastReply(s).clipped(20))”; the side chat used \(tools) and said “\(lastReply(c).clipped(120))”")
            row("\(provider.short): side chat while the session works", busyAtFork && sideDoneWhileBusy && rc.contains("PLUM") && parentDone,
                "session busy when forked \(busyAtFork), side chat answered “\(rc.clipped(20))” while it still worked \(sideDoneWhileBusy), session then finished \(parentDone), \(String(format: "%.1fs", Date().timeIntervalSince(t)))")
            row("\(provider.short): titles", c.title.hasPrefix("btw: ") && c.side, "side chat titled “\(c.title)”")
        }

        log("\n| Check | Result | Detail |\n|---|---|---|\n" + rows.joined(separator: "\n"))
        for s in made.reversed() { model.sessions.delete(s) }
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(0)
    }

    /// Renders a session with its side chat docked, from demo rows (no agent runs), light and dark.
    static func panelShots(dir: String) async {
        let model = AppModel.shared
        let parent = model.sessions.create(provider: .claude, cwd: Paths.home + "/Projects/HumanlikeAI", title: "Make invoice.paid idempotent")
        parent.items = [
            TItem(kind: .user, text: "Make the invoice.paid webhook idempotent, smallest safe diff, plus a replay test."),
            { var t = TItem(kind: .tool); t.toolName = "Read"; t.toolInput = #"{"file_path":"Humanlike-node/plugins/billing/webhooks.ts"}"#; t.status = "done"; return t }(),
            { var t = TItem(kind: .tool); t.toolName = "Edit"; t.toolInput = #"{"file_path":"Humanlike-node/plugins/billing/webhooks.ts"}"#; t.status = "done"; return t }(),
            { var t = TItem(kind: .tool); t.toolName = "Bash"; t.toolInput = #"{"command":"pnpm test webhooks"}"#; t.status = "running"; return t }(),
        ]
        parent.state = .running
        let side = model.sessions.sideChat(parent)
        side.title = "btw: why a unique index and not a lock?"
        side.items += [
            TItem(kind: .user, text: "Why a unique index and not a lock?"),
            TItem(kind: .assistant, text: "A unique index makes the database reject the second insert for the same invoice, so two webhook deliveries can't both charge, even across servers. A lock would only protect one process and adds a release path that can fail."),
        ]
        model.dockTabs = []
        model.openDock(.chat(side.id))
        await Shots.snap(.session(parent.id), dir: dir, name: "sidechat")
        parent.state = .idle
        model.sessions.delete(parent)
        model.sessions.saveNow()
        exit(0)
    }

    /// Waits until the session has a non-empty reply written after `after` and is idle (a fork can end a short turn
    /// of its own first, before the reply to the question).
    static func waitReply(_ s: AgentSession, after: Date, seconds: Double) async {
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
            let answered = s.items.contains { $0.kind == .assistant && $0.meta["inherited"] != "1" && $0.at >= after && !$0.text.trimmed.isEmpty && !$0.live }
            if answered && !s.state.busy { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        log("timeout waiting for a reply in \(s.title)")
    }

    // MARK: browser benchmark

    struct BenchTask {
        let name: String
        let prompt: (String) -> String      // base URL -> prompt
        let expect: String
    }

    static let benchPages: [String: String] = [
        "table.html": """
        <!doctype html><title>Fruit prices</title><h1>Fruit prices</h1>
        <table border=1><tr><th>Item</th><th>Price</th></tr><tr><td>Apple</td><td>1.10</td></tr>
        <tr><td>Kiwi</td><td>4.20</td></tr><tr><td>Mango</td><td>2.75</td></tr></table>
        """,
        "form.html": """
        <!doctype html><title>Order form</title><h1>Order</h1>
        <label>Name <input id=name></label>
        <label>Plan <select id=plan><option>Basic</option><option>Team</option><option>Pro</option></select></label>
        <button id=go>Submit</button><p id=out></p>
        <script>document.getElementById('go').onclick=()=>{const n=document.getElementById('name').value.trim();
        const p=document.getElementById('plan').selectedIndex;document.getElementById('out').textContent=
        n?'Confirmation: CONF-'+(n.length*1000+p*7+731):'Please enter a name';};</script>
        """,
        "links.html": """
        <!doctype html><title>Reports</title><h1>Reports</h1><a href="report.html" target="_blank">Open report</a>
        """,
        "report.html": """
        <!doctype html><title>Report</title><h1>Report</h1><p id=t>Loading…</p>
        <script>setTimeout(()=>{document.getElementById('t').textContent='TOTAL: 31'},800)</script>
        """,
        "anim.html": """
        <!doctype html><title>Animation</title><style>@keyframes s{from{transform:translateX(0)}to{transform:translateX(600px)}}
        div{width:80px;height:80px;background:#3b82f6;animation:s 1.2s linear infinite alternate}</style><div></div>
        """,
        "click.html": """
        <!doctype html><title>Click</title><button id=b style="position:absolute;left:200px;top:150px;width:160px;height:60px">Press</button>
        <input id=i style="position:absolute;left:200px;top:260px;width:200px">
        <script>window.__clicks=[];document.getElementById('b').addEventListener('mousedown',()=>window.__clicks.push(performance.now()));</script>
        """,
    ]

    static let benchTasks: [BenchTask] = [
        BenchTask(name: "Read a table", prompt: { "Use the browser tools to open \($0)/table.html and tell me the price of Kiwi. Reply with the number only." }, expect: "4.20"),
        BenchTask(name: "Fill and submit a form", prompt: { "Use the browser tools to open \($0)/form.html, type Ada as the name, choose the Pro plan, press Submit, and tell me the confirmation code on the page. Reply with the code only." }, expect: "CONF-3745"),
        BenchTask(name: "Follow a link to a new tab", prompt: { "Use the browser tools to open \($0)/links.html, click Open report (it opens a new tab), wait until the report has loaded, and tell me the TOTAL it shows. Reply with the number only." }, expect: "31"),
    ]

    static func browserBench() async {
        let model = AppModel.shared
        let browser = model.browser
        await model.accounts.refresh()
        var rows: [String] = []
        func row(_ backend: String, _ name: String, _ ok: Bool, _ detail: String) {
            rows.append("| \(backend) | \(name) | \(ok ? "pass" : "FAIL") | \(detail) |")
            log("\(ok ? "PASS" : "FAIL")  [\(backend)] \(name): \(detail)")
        }
        func ms(_ t: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(t) * 1000) }

        // Test pages on a local web server.
        let site = NSTemporaryDirectory() + "cc-bench-site-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: site, withIntermediateDirectories: true)
        for (name, html) in benchPages { try? html.write(toFile: site + "/" + name, atomically: true, encoding: .utf8) }
        let port = 18000 + Int.random(in: 0..<2000)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", site]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try? server.run()
        let base = "http://127.0.0.1:\(port)"
        try? await Task.sleep(nanoseconds: 800_000_000)

        var made: [AgentSession] = []
        let acct = model.accounts.accounts(for: .claude).first { $0.name == "Main" && model.accounts.isSignedIn($0.id) }

        for backend in BrowserBackend.allCases {
            browser.stop()
            browser.backend = backend
            browser.enabled = true
            var t = Date()
            await browser.start()
            guard browser.ready else {
                row(backend.short, "Start", false, browser.status.clipped(160))
                continue
            }
            row(backend.short, "Start", true, "ready in \(ms(t))")

            // Pane: first frame after a navigation, frames per second on an animation, click and typing round trips.
            if backend == .own {
                let before = browser.frameCount
                t = Date()
                await browser.navigate(base + "/anim.html")
                while browser.frameCount == before, Date().timeIntervalSince(t) < 10 { try? await Task.sleep(nanoseconds: 20_000_000) }
                row(backend.short, "First frame after navigating", browser.frameCount > before, ms(t))
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let fps = browser.fps(over: 3)
                row(backend.short, "Live view frame rate", fps >= 10, String(format: "%.0f frames per second on an animation", fps))

                await browser.navigate(base + "/click.html")
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                t = Date()
                browser.mouse("mousePressed", x: 280, y: 180)
                browser.mouse("mouseReleased", x: 280, y: 180)
                var clicks = 0
                while clicks == 0, Date().timeIntervalSince(t) < 5 {
                    clicks = (await browser.evaluate("window.__clicks.length") as? NSNumber)?.intValue ?? 0
                    if clicks == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
                }
                row(backend.short, "Click from the pane reaches the page", clicks > 0, ms(t))
                browser.mouse("mousePressed", x: 300, y: 270)
                browser.mouse("mouseReleased", x: 300, y: 270)
                try? await Task.sleep(nanoseconds: 300_000_000)
                browser.type("hello pane")
                browser.key("Backspace", code: 8)
                try? await Task.sleep(nanoseconds: 600_000_000)
                let typed = await browser.evaluate("document.getElementById('i').value") as? String ?? ""
                row(backend.short, "Typing from the pane", typed == "hello pan", "field reads “\(typed)”")
            }

            // Agents: the same three tasks, through this backend's MCP tools.
            guard let acct else { row(backend.short, "Agent tasks", false, "no signed-in Claude Main account"); continue }
            let toolPrefix = backend == .own ? "mcp__coworker-code__browser_" : "mcp__browser-harness-dedicated__"
            let only = Set((ProcessInfo.processInfo.environment["BENCH_TASKS"] ?? "").split(separator: ",").compactMap { Int($0) })
            for (n, task) in benchTasks.enumerated() where only.isEmpty || only.contains(n + 1) {
                let s = model.sessions.create(provider: .claude, cwd: site, accountId: acct.id, title: "Browser bench · \(backend.short) · \(task.name)")
                made.append(s)
                t = Date()
                await model.sessions.send(s, task.prompt(base))
                await waitIdle(s, seconds: 300, approve: true)
                let secs = Date().timeIntervalSince(t)
                let reply = s.items.last { $0.kind == .assistant }?.text ?? ""
                let calls = s.items.filter { ($0.toolName ?? "").hasPrefix(toolPrefix) }.count
                let other = s.items.filter { $0.kind == .tool && !($0.toolName ?? "").hasPrefix(toolPrefix) }.compactMap(\.toolName)
                let ok = reply.contains(task.expect)
                row(backend.short, task.name, ok,
                    String(format: "%.0fs, %d browser calls%@, $%.2f, reply “%@”", secs, calls,
                           other.isEmpty ? "" : " (+ \(Set(other).sorted().joined(separator: ", ")))", s.cost, reply.trimmed.clipped(40)))
                if backend == .own, task.name == "Follow a link to a new tab" {
                    row(backend.short, "Pane follows the agent's new tab", browser.address.contains("report.html"), "pane shows \(browser.address)")
                }
            }
            // Codex gets the same browser through thread/start config (BENCH_CODEX=1): the form task.
            if backend == .own, ProcessInfo.processInfo.environment["BENCH_CODEX"] == "1",
               let cx = model.accounts.accounts(for: .codex).first(where: { $0.name == "Main" && model.accounts.isSignedIn($0.id) }) {
                let task = benchTasks[1]
                let s = model.sessions.create(provider: .codex, cwd: site, accountId: cx.id, title: "Browser bench · Codex · \(task.name)")
                made.append(s)
                t = Date()
                await model.sessions.send(s, task.prompt(base))
                await waitIdle(s, seconds: 300, approve: true)
                let reply = s.items.last { $0.kind == .assistant }?.text ?? ""
                let calls = s.items.filter { ($0.toolName ?? "").hasPrefix("coworker-code.browser_") }.count
                let other = s.items.filter { $0.kind == .tool && !($0.toolName ?? "").hasPrefix("coworker-code.browser_") }.compactMap(\.toolName)
                row(backend.short, "Codex: " + task.name, reply.contains(task.expect),
                    String(format: "%.0fs, %d browser calls%@, reply “%@”", Date().timeIntervalSince(t), calls,
                           other.isEmpty ? "" : " (+ \(Set(other).sorted().joined(separator: ", ")))", reply.trimmed.clipped(40)))
            }
            if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"], backend == .own, let s = made.last {
                model.openDock(.browser)
                await Shots.snap(.session(s.id), dir: dir, name: "browser-\(backend.rawValue)")
                model.closeDockTab(.browser)
            }
        }

        log("\n| Browser | Check | Result | Detail |\n|---|---|---|---|\n" + rows.joined(separator: "\n"))
        browser.stop()
        server.terminate()
        for s in made { model.sessions.delete(s) }
        model.sessions.saveNow()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(0)
    }
}
