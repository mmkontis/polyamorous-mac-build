import SwiftUI

/// Calls in words, and agents: their cards, their pages, what is read off their files.
@MainActor
enum AgentTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        words(check)
        lines(check)
        agents(check)
        SentLineTests.unitChecks(check)
    }

    // MARK: words

    /// A call as it comes, and as it reads.
    private static let table: [(String, JSON, String)] = [
        ("mcp__safari-browser__eval_js", ["code": "1"], "Safari · ran a script on the page"),
        ("mcp__safari-browser__navigate", ["url": "https://www.example.com/a?b=1"], "Safari · opened example.com"),
        ("mcp__safari-browser__open", ["url": "http://localhost:3000/x"], "Safari · opened localhost:3000"),
        ("mcp__safari-browser__snapshot", [:], "Safari · read the page"),
        ("mcp__safari-browser__read_text", [:], "Safari · read the page"),
        ("mcp__safari-browser__screenshot", [:], "Safari · took a picture"),
        ("mcp__safari-browser__tabs", [:], "Safari · looked at the tabs"),
        ("mcp__driver__tabs", ["browser": "safari", "close": "w3:4"], "Browser · closed the tab"),
        ("mcp__driver__act", ["actions": [["op": "fill", "ref": "e1", "value": "a"], ["op": "select", "ref": "e2", "value": "b"], ["op": "check", "ref": "e3"], ["op": "click", "ref": "e4"]]], "Browser · filled in 3 fields"),
        ("mcp__driver__fill", ["fields": [["ref": "e1", "value": "a"], ["ref": "e2", "value": "b"]]], "Browser · filled in 2 fields"),
        ("mcp__safari-browser__click", ["ref": "e1"], "Safari · clicked on the page"),
        ("mcp__safari-browser__click", ["text": "Save"], "Safari · clicked “Save”"),
        ("mcp__safari-browser__fill", ["ref": "e1", "value": "secret"], "Safari · filled in a field"),
        ("mcp__safari-browser__type_text", ["text": "secret"], "Safari · typed on the page"),
        ("mcp__safari-browser__press_key", ["key": "Return"], "Safari · pressed Return"),
        ("mcp__safari-browser__fill_password", [:], "Safari · asked you for the sign-in"),
        ("mcp__driver__js", ["code": "1", "description": "Count the unread mail"], "Browser · count the unread mail"),
        ("mcp__driver__js", [:], "Browser · ran a script on the page"),
        ("mcp__driver__scroll", [:], "Browser · scrolled the page"),
        ("mcp__driver__act", ["actions": [["op": "wait", "ms": 200], ["op": "fill", "ref": 5, "value": "secret"], ["op": "click", "ref": 6]]], "Browser · filled in a field"),
        ("mcp__driver__act", ["actions": [["op": "click", "text": "Save"]]], "Browser · clicked “Save”"),
        ("mcp__driver__act", ["actions": [["op": "check", "ref": 4]]], "Browser · ticked a box"),
        ("mcp__driver__act", ["actions": [["op": "navigate", "url": "https://example.com/a"]]], "Browser · opened example.com"),
        ("mcp__driver__snapshot", ["browser": "desktop", "tab": "Notes"], "Notes · read the window"),
        ("mcp__driver__snapshot", ["browser": "desktop", "tab": "3603"], "This Mac · read the window"),
        ("mcp__driver__click", ["browser": "desktop", "ref": "a10"], "This Mac · clicked in the window"),
        ("mcp__driver__act", ["browser": "desktop", "actions": [["op": "type", "text": "secret"]]], "This Mac · typed in the window"),
        ("mcp__driver__open", ["browser": "desktop", "app": "Notes"], "This Mac · opened Notes"),
        ("mcp__driver__tabs", ["browser": "desktop"], "This Mac · looked at the apps"),
        ("mcp__driver__tabs", ["browser": "desktop", "select": "Notes"], "This Mac · went to Notes"),
        ("mcp__driver__js", ["browser": "desktop", "code": "1"], "This Mac · ran a script"),
        ("mcp__driver__js", ["browser": "desktop", "code": "1", "description": "Count the notes"], "This Mac · count the notes"),
        ("mcp__computer-use__left_click", ["coordinate": [10, 20]], "This Mac · clicked on the screen"),
        ("mcp__computer-use__type", ["text": "secret"], "This Mac · typed on the screen"),
        ("mcp__claude-in-chrome__javascript_tool", ["text": "x"], "Chrome · ran a script on the page"),
        ("mcp__claude-in-chrome__get_page_text", [:], "Chrome · read the page"),
        ("mcp__claude-in-chrome__computer", ["action": "screenshot"], "Chrome · took a picture"),
        ("mcp__claude-in-chrome__tabs_context_mcp", [:], "Chrome · looked at the tabs"),
        ("mcp__browser-harness-dedicated__browser_goto", ["url": "https://example.org"], "Browser Harness · opened example.org"),
        ("mcp__browser-harness-dedicated__browser_switch_tab", [:], "Browser Harness · went to another tab"),
        ("mcp__humanlike__gmail_search", ["query": "invoice"], "Gmail · searched for “invoice”"),
        ("mcp__humanlike__gmail_read", [:], "Gmail · read an email"),
        ("mcp__humanlike__gmail_send", [:], "Gmail · sent an email"),
        ("mcp__humanlike__gmail_download_attachment", [:], "Gmail · downloaded an attachment"),
        ("mcp__humanlike__crm_list_tasks_due_soon", [:], "CRM · tasks due soon"),
        ("mcp__humanlike__crm_search_records", [:], "CRM · searched records"),
        ("mcp__humanlike__google_calendar_events", [:], "Calendar · events"),
        ("mcp__humanlike__google_calendar_create", [:], "Calendar · created"),
        ("mcp__humanlike__cloudflare_api_request", [:], "Cloudflare · made a request"),
        ("mcp__humanlike__cloudflare_worker_create", [:], "Cloudflare · created a worker"),
        ("mcp__humanlike__cloudflare_dns_records_list", [:], "Cloudflare · DNS records"),
        ("mcp__humanlike__admin_read_rows", [:], "Admin · read rows"),
        ("mcp__coworker-code__get_session", [:], "\(AppInfo.name) · read a chat"),
        ("mcp__coworker-code__send_message", [:], "\(AppInfo.name) · wrote to a chat"),
        ("mcp__coworker-code__list_sessions", [:], "\(AppInfo.name) · looked at the chats"),
        ("mcp__coworker-code__browser_open", ["url": "https://example.com/a"], "Browser · opened example.com"),
        ("coworker-code.browser_read", [:], "Browser · read the page"),
        ("coworker-code.terminal_open", [:], "Terminal · opened the tab"),
        ("mcp__coworker-code__terminal_run", ["command": "pwd"], "Terminal · ran a command"),
        ("mcp__coworker_code__terminal_read", [:], "Terminal · read the output"),
        ("coworker-code.terminal_send", ["key": "Ctrl+C"], "Terminal · sent Ctrl+C"),
        ("mcp__coworker-code__browser_act", ["steps": [["do": "wait", "text": "x"], ["do": "click", "ref": 4]]], "Browser · clicked on the page"),
        ("mcp__coworker-code__create_job", [:], "\(AppInfo.name) · created a job"),
        ("coworker-code.wait_for_session", [:], "\(AppInfo.name) · waited for a chat"),
        ("safari-browser.snapshot", [:], "Safari · read the page"),
        ("mcp__claude_ai_Meetings__list_meetings", [:], "Meetings · meetings"),
        ("mcp__linear__create_issue", [:], "Linear · created an issue"),
        ("SendMessage", ["to": "a2d031b580071fb77", "message": "x"], "Wrote to an agent"),
        ("SendMessage", ["to": "reader", "message": "x"], "Wrote to reader"),
        ("ListAgents", [:], "Looked at its agents"),
        ("TaskStop", [:], "Stopped a background task"),
        ("PushNotification", [:], "Sent you a notification"),
        ("Skill", ["skill": "pdf"], "Used the pdf skill"),
        ("AskUserQuestion", [:], "Asked you a question"),
        ("ExitPlanMode", [:], "Showed you the plan"),
        ("ToolSearch", ["query": "select:a,b"], "Looked up 2 tools"),
        ("TodoWrite", [:], "Updated the list"),
        ("update_plan", [:], "Updated the list"),
        ("CronCreate", [:], "Set a timer"),
        ("ScheduleWakeup", [:], "Set a time to go on"),
        ("Read", ["file_path": "/a/Week.swift"], "Read Week.swift"),
        ("Write", ["file_path": "/a/Week.swift"], "Wrote Week.swift"),
        ("Grep", ["pattern": "dayWidth"], "Searched for dayWidth"),
        ("WebFetch", ["url": "https://www.example.com/x"], "Read example.com"),
        ("WebSearch", ["query": "tides"], "Searched the web for tides"),
        ("View image", [:], "Looked at a picture"),
        ("List folder", [:], "Looked in a folder"),
    ]

    private static func words(_ check: (String, Bool, String) -> Void) {
        var wrong: [String] = []
        for (name, input, want) in table {
            let got = ToolStyle.sentence(AgentShots.call(nil, name, input))
            if got != want { wrong.append("\(name): \(got), not \(want)") }
        }
        check("calls: \(table.count) of them read in words", wrong.isEmpty, wrong.joined(separator: " | "))
        let on = AgentShots.call(nil, "mcp__safari-browser__open", ["url": "https://example.com"], status: "running")
        check("calls: one that runs says so", ToolStyle.sentence(on) == "Safari · opening example.com", ToolStyle.sentence(on))
        check("calls: what was typed into a page never shows", !table.contains { $0.2.contains("secret") }, "")
        let signs = [["browser": "desktop", "tab": "Notes"], ["browser": "chrome"], [:]].map { (i: JSON) in ToolStyle.symbol(AgentShots.call(nil, "mcp__driver__click", i)) }
        check("calls: the driver has the Mac's sign in an app of it, a browser's in a browser", signs == ["desktopcomputer", "globe", "globe"] && ToolStyle.symbol(on) == "safari", signs.joined(separator: " "))
        // Codex's search and its changed files are no JSON.
        var web = TItem(kind: .tool), files = TItem(kind: .tool)
        (web.toolName, web.toolInput, web.status) = ("Web search", "high tide", "done")
        (files.toolName, files.toolInput, files.status) = ("Edit files", "update /a/Week.swift\nadd /a/Day.swift", "done")
        check("calls: Codex's too", ToolStyle.sentence(web) == "Searched the web for high tide" && ToolStyle.sentence(files) == "Edited Week.swift and 1 more", ToolStyle.sentence(web) + " | " + ToolStyle.sentence(files))
        let why = [("Error: No result after 30s (the page may have navigated away).", "The page didn't answer for 30 s."), ("Command timed out after 120000ms", "It took too long, over 120 s."),
                   ("connect ECONNREFUSED 127.0.0.1:3000", "Nothing answered there."), ("Exit code 1\nmake: *** error", "It ended with code 1.")]
        let bad = why.filter { w in ToolStyle.standstill(AgentShots.call(nil, "Bash", [:], out: w.0, status: "failed")) != w.1 }
        check("calls: why the work stands still, in words", bad.isEmpty, bad.map { ToolStyle.standstill(AgentShots.call(nil, "Bash", [:], out: $0.0, status: "failed")) }.joined(separator: " | "))
    }

    private static func lines(_ check: (String, Bool, String) -> Void) {
        func c(_ n: String, _ i: JSON = [:], _ st: String = "done") -> TItem { AgentShots.call(nil, n, i, status: st) }
        func line(_ name: String, _ l: [TItem], _ want: String) { let got = ToolStyle.groupSummary(l); check("fold line: " + name, got == want, got) }
        let js = "mcp__safari-browser__eval_js"
        line("a browser by its name", [c(js), c(js), c(js), c(js), c(js)], "Used Safari 5 times")
        line("an app of the Mac by its name", [c("mcp__driver__snapshot", ["browser": "desktop", "tab": "Notes"]), c("mcp__driver__click", ["browser": "desktop", "tab": "Notes", "ref": "a4"])], "Used Notes twice")
        line("once has no number", [c(js)], "Used Safari")
        line("files and commands", [c("Read", ["file_path": "/a"]), c("Read", ["file_path": "/b"]), c("Read", ["file_path": "/b"]), c("Bash"), c("Bash"), c("Bash")], "Read 2 files and ran 3 commands")
        line("two programs", [c("mcp__humanlike__gmail_search"), c(js), c(js)], "Used Gmail and Safari")
        line("a failure on the way is a quiet word", [c("Bash"), c(js), c(js, [:], "failed")], "Ran 1 command and used Safari twice · 1 didn't work")
        line("one call that failed", [c(js, [:], "failed")], "Used Safari · didn't work")
        line("while it runs, its own words", [c("Read"), c("Bash", ["command": "ls", "description": "Find the recent chats"], "running")], "Find the recent chats")
        line("the others", [c("Skill", ["skill": "pdf"]), c("SendMessage"), c("SendMessage")], "Used a skill and wrote to an agent twice")
        check("a run the work ended at says why, one it went on from doesn't", halts(), "")
        check("a push that was turned away isn't one you declined", ToolStyle.friendlyError("Exit code 1\n ! [rejected] main -> main (fetch first)") != ToolStyle.friendlyError("The user doesn't want to proceed with this tool use. The tool use was rejected"), "")
    }

    /// The page knows the run a chat stands still at.
    private static func halts() -> Bool {
        let rows = TranscriptRow.rows([TItem(kind: .user, text: "go"), AgentShots.call(nil, "Bash", [:], status: "failed"), TItem(kind: .assistant, text: "So I did it another way."), AgentShots.call(nil, "Bash", [:], status: "failed"), TItem(kind: .result)])
        return TranscriptView.halted(rows) == rows[3].id && TranscriptView.halted(Array(rows.prefix(3))) == nil
    }

    // MARK: agents

    private static func agents(_ check: (String, Bool, String) -> Void) {
        func a(_ id: String, _ st: String = "running") -> TItem { AgentShots.call(id, "Agent", ["description": "Look " + id, "subagent_type": "Explore", "prompt": "Look."], status: st, ago: 30) }
        let bash = AgentShots.call("b", "Bash")
        let rows = TranscriptRow.rows([TItem(kind: .user, text: "go"), bash, a("1"), a("2"), AgentShots.call("c", "Read"), a("3")])
        let shape = rows.map { r -> String in if case .tools(let l) = r { return l.map(\.id).joined() }; return "-" }
        check("agents: those started in one go stand in one card, apart from the calls", shape == ["-", "b", "12", "c", "3"], "\(shape)")
        var wait = a("w"); wait.meta["verb"] = "wait"
        check("agents: a call that only waits for them is no card", !AgentRun.starts(wait) && AgentRun.starts(a("1")) && ToolStyle.sentence(wait) == "Waiting for its agents", ToolStyle.sentence(wait))
        var one = a("1"); one.meta["agent"] = "Explore"
        let kids = [AgentShots.call("k1", "Grep", ["pattern": "x"], parent: "1"), AgentShots.call("k2", "Read", ["file_path": "/a/Week.swift"], status: "running", parent: "1")]
        check("agents: the row says what it is, its steps, and what it does now", AgentCard.under(one, kids) == "Agent · Explore · 2 steps · Reading Week.swift", AgentCard.under(one, kids))
        // What the CLI says on the way stays when its answer is replaced.
        AgentRun.note(&one, "Async agent launched successfully.\nagentId: a2d031 (internal ID)\noutput_file: /tmp/x/a2d031.output\nDo NOT", over: false)
        AgentRun.steps(&one, ["usage": ["tool_uses": 9] as JSON])
        one.toolOutput = "Found it.\nagentId: a2d031 (use SendMessage)\n<usage>tool_uses: 9</usage>"
        AgentRun.over(&one); one.status = "done"
        check("agents: number, file, steps and time are kept", one.meta["agentId"] == "a2d031" && one.meta["file"] == "/tmp/x/a2d031.output" && AgentRun.steps(one, []) == 9 && (AgentRun.took(one, []) ?? 0) >= 29, "\(one.meta)")
        check("agents: its answer has none of the CLI's own lines", AgentRun.answer(one.toolOutput) == "Found it." && AgentRun.answer("Async agent launched successfully.") == nil, AgentRun.answer(one.toolOutput) ?? "nil")
        let script = "export const meta = { name: 'six-empty-states', description: 'Draw and judge', phases: [] }"
        let w = AgentShots.call("w", "Workflow", ["script": script])
        check("agents: a workflow by its name", AgentRun.name(w) == "Six empty states" && AgentRun.asked(w) == "Draw and judge", AgentRun.name(w))
        let kid = AgentKid(id: "k", name: "draw:three-os", phase: "Draw", state: .working)
        check("agents: one in a phase doesn't say the phase again", AgentRun.name(kid) == "Three os", AgentRun.name(kid))
        let key = DockTab.agent(UUID(), "toolu_01:x")
        check("agents: a page's tab is kept with the panel", DockTab(key: key.key) == key && DockTab(key: "agent:no") == nil, key.key)
        opens(check)
        newChatPanel(check)
        files(check)
    }

    /// A new chat opens without a side panel of its own (it opened an empty one: "redundant", Minas, 25 Dec 2026); the chat it
    /// came from keeps its panel, and an empty panel kept from before comes back closed.
    private static func newChatPanel(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, was = (m.selection, m.dockTabs, m.dockTab, m.showDock)
        let a = m.sessions.create(provider: .claude, cwd: "/tmp/cc-panel", title: "Panel"), b = m.sessions.create(provider: .claude, cwd: "/tmp/cc-panel", title: "Other")
        a.engineId = "panel-a"; b.engineId = "panel-b"
        defer { m.selection = was.0; (m.dockTabs, m.dockTab, m.showDock) = (was.1, was.2, was.3); [a, b].forEach { m.sessions.delete($0) } }
        m.selection = .session(a.id)
        m.openDock(.files); m.openDock(.agent(a.id, "tu9"))
        m.newSession(.claude)
        let fresh = m.selectedSession
        check("panel: a new chat opens without a side panel", fresh?.id != a.id && !m.showDock, "\(m.showDock) \(m.dockTabs.map(\.key))")
        check("panel: it holds the tabs that follow a chat, not the other chat's agent", m.dockTabs == [.files], "\(m.dockTabs.map(\.key))")
        m.selection = .session(a.id)
        check("panel: the chat it came from has its panel again", m.showDock && m.dockTab == .agent(a.id, "tu9"), "\(m.showDock) \(String(describing: m.dockTab?.key))")
        check("panel: the new chat left empty is gone", fresh.map { m.sessions.session($0.id) == nil } ?? false, "")
        m.selection = .session(b.id)
        (m.dockTabs, m.dockTab, m.showDock) = ([], nil, true)
        m.selection = .session(a.id)
        m.selection = .session(b.id)
        check("panel: an empty panel kept from before comes back closed", !m.showDock && m.dockTab == nil, "\(m.showDock)")
    }

    /// A click opens its page beside the chat, once; another chat's panel doesn't take it along. And what an engine hears of it.
    private static func opens(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, was = (m.dockTabs, m.dockTab, m.showDock)
        let s = AgentSession(provider: .claude, title: "agents", accountId: "", cwd: "/tmp"), e = ClaudeEngine(session: s)
        s.state = .running
        for l in [
            #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"tu1","name":"Agent","input":{"description":"Read the notes","subagent_type":"Explore"}}]}}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t1","tool_use_id":"tu1"}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu1","content":"Async agent launched successfully.\nagentId: abc123 (internal ID)"}]}}"#,
            #"{"type":"system","subtype":"task_progress","task_id":"t1","tool_use_id":"tu1","description":"Reading notes.md","usage":{"tool_uses":7,"total_tokens":10,"duration_ms":100}}"#,
        ] { e.replay(l) }
        let on = AgentRun.find("tu1", in: s)
        check("agents: one at work can be stopped by itself", e.canStop("tu1") && !e.canStop("tu2") && on.map { AgentCard.under($0, []) } == "Agent · Explore · 7 steps · Reading notes.md", on.map { AgentCard.under($0, []) } ?? "nil")
        e.replay(#"{"type":"system","subtype":"task_notification","task_id":"t1","tool_use_id":"tu1","status":"completed","summary":"Read them."}"#)
        let off = AgentRun.find("tu1", in: s)
        check("agents: once it is over its row keeps where its work is", !e.canStop("tu1") && off?.meta["agentId"] == "abc123" && off?.meta["took"] != nil && off?.status == "done", "\(off?.meta ?? [:])")
        m.dockTabs = [.files]
        if let off { AgentRun.open(off, s); m.dockTab = .files; AgentRun.open(off, s) }
        check("agents: a click opens it in the side panel, once", m.dockTabs == [.files, .agent(s.id, "tu1")] && m.dockTab == .agent(s.id, "tu1") && m.showDock && m.fullArtifact == nil, "\(m.dockTabs.map(\.key))")
        (m.dockTabs, m.dockTab, m.showDock) = was
    }

    private static func files(_ check: (String, Bool, String) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        AgentShots.files(dir, [("a1", "draw:one", "Draw"), ("a2", "draw:two", "Draw"), ("a3", "judge", "Judge")], done: ["a1"], failed: ["a2"])
        /// Off this thread, waited for here: a unit check is no task.
        func next(_ r: AgentReader) -> AgentLook? {
            let done = DispatchSemaphore(value: 0)
            final class Box: @unchecked Sendable { var look: AgentLook? }
            let box = Box()
            Task.detached { box.look = await r.next(); done.signal() }
            done.wait()
            return box.look
        }
        let flow = AgentReader(.workflow(dir.path)), first = next(flow)
        check("agents: a workflow's journal says who works", first?.kids.map(\.state) == [.done, .failed, .working] && first?.kids.last?.phase == "Judge" && first?.kids.first?.answer?.contains("**Idea**") == true, "\(first?.kids.map(\.state.rawValue) ?? [])")
        check("agents: nothing new, nothing to draw", next(flow) == nil, "")
        let journal = dir.appendingPathComponent("journal.jsonl")
        if let h = try? FileHandle(forWritingTo: journal) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(#"{"type":"started","agentId":"a4","label":"draw:two","phase":"Draw"}"#.utf8 + Data("\n{\"type\":\"res".utf8))); try? h.close() }
        let second = next(flow)
        check("agents: one begun again keeps its place, half a line waits", second?.kids.map(\.id) == ["a1", "a4", "a3"], "\(second?.kids.map(\.id) ?? [])")
        let one = AgentReader(.agent(id: "a1", call: "x", session: nil, homes: [], path: dir.path + "/agent-a1.jsonl")), l = next(one)
        let calls = l?.rows.filter { $0.kind == .tool } ?? []
        check("agents: its own transcript gives what it was asked and its work", l?.asked?.hasPrefix("Draw an empty state for a week") == true && calls.count == 4 && l?.rows.first?.kind == .assistant, "\(l?.asked?.prefix(40) ?? "nil") \(calls.count)")
        check("agents: a call with no answer yet is going while the agent works", AgentRun.running(l?.rows ?? [], true).last?.status == "running" && AgentRun.running(l?.rows ?? [], false).last?.status == "done", "")
        // AGENT_DIR=<a workflow's folder>: a real one, only counted.
        if let real = ProcessInfo.processInfo.environment["AGENT_DIR"] {
            let kids = next(AgentReader(.workflow(real)))?.kids ?? []
            for k in kids.prefix(8) {
                let t = ProcessInfo.processInfo.systemUptime, l = next(AgentReader(.agent(id: k.id, call: "x", session: nil, homes: [], path: "\(real)/agent-\(k.id).jsonl")))
                print("agent file: state \(k.state.rawValue), asked \(l?.asked?.count ?? 0) characters, \(l?.rows.count ?? 0) rows, \(l?.rows.filter { $0.kind == .tool }.count ?? 0) calls, \(Int((ProcessInfo.processInfo.systemUptime - t) * 1000)) ms")
            }
        }
        let none = next(AgentReader(.workflow("/nowhere")))
        check("agents: a folder that isn't there", none?.looked == true && none?.found == false, "")
    }
}
