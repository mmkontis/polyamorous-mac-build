import SwiftUI

/// The pictures of agents and calls (--look-shots DIR agents), in the made-up project Harbor, and the states only pictures
/// ask for. LOOK_ONLY=page takes only the pages whose names begin so.
@MainActor
enum AgentShots {
    /// Every run of calls opened; a Stop on every page that works; the workflow's agent that is open.
    static var opened = false, stops = false, inside: String?

    static func pages() -> [LookShots.Page] {
        let m = AppModel.shared
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 820), wait: Double = 2.0, opened: Bool = false, inside: String? = nil, chat: String, dock: String? = nil) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: wait) {
                (Self.opened, Self.stops, Self.inside) = (opened, true, inside)
                m.showDock = false
                m.selection = nil
                let s = Self.chat(chat)
                func after(_ t: Double, _ then: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated(then) } }
                // From rest, so that what it holds is made anew.
                after(0.25) { m.selection = .session(s.id) }
                after(0.6) {
                    m.dockTabs = []
                    if chat == "terminal" {
                        TerminalStore.shared.close(s.id.uuidString)
                        Task { _ = await TerminalToolTests.call(s, "terminal_run", ["command": "echo $((6*7))"]) }
                    } else if let dock { m.openDock(.agent(s.id, dock)) } else { m.showDock = false }
                }
            }
        }
        let narrow = NSSize(width: 960, height: 760)
        let all = [
            page("calls", chat: "calls"),
            page("terminal", wait: 4.5, opened: true, chat: "terminal"),
            page("calls-open", NSSize(width: 1240, height: 1180), opened: true, chat: "calls"),
            page("halted", chat: "halted"),
            page("two", chat: "two"),
            page("workflow", chat: "workflow"),
            page("page", chat: "two", dock: "ag-read"),
            page("page-done", chat: "two", dock: "ag-links"),
            page("page-workflow", chat: "workflow", dock: "wf"),
            page("page-inside", inside: "a3", chat: "workflow", dock: "wf"),
            page("page-command", chat: "two", dock: "cmd"),
            page("narrow", narrow, chat: "two", dock: "ag-read"),
            page("narrow-workflow", narrow, chat: "workflow", dock: "wf"),
            page("narrow-open", NSSize(width: 960, height: 1100), opened: true, chat: "calls", dock: "none"),
            page("screen", chat: "screen"),
            page("screen-large", NSSize(width: 1240, height: 940), chat: "screen-large"),
            page("screen-drawn", chat: "screen-drawn"),
            page("screen-drawn-large", NSSize(width: 1240, height: 940), chat: "screen-drawn-large"),
            page("screen-tool", chat: "screen-tool"),
            page("screen-words", chat: "screen-words"),
            page("screen-words-large", NSSize(width: 1240, height: 940), chat: "screen-words-large"),
            page("screen-phone", NSSize(width: 1240, height: 940), chat: "screen-phone"),
            page("screen-narrow", narrow, chat: "screen-large", dock: "none"),
            page("screen-three", chat: "screen-three"),
            page("screen-three-large", NSSize(width: 1240, height: 1040), chat: "screen-three-large"),
            page("screen-three-narrow", NSSize(width: 960, height: 900), chat: "screen-three-narrow", dock: "none"),
            page("screen-five", NSSize(width: 1240, height: 980), chat: "screen-five"),
            page("screen-tabs", chat: "screen-tabs"),
            page("screen-begins", chat: "screen-begins"),
            page("screen-chats", chat: "screen-chats"),
            page("screen-apps", chat: "screen-apps"),
            page("screen-apps-large", NSSize(width: 1240, height: 1040), chat: "screen-apps-large"),
        ] + SentLineTests.pages()
        let only = (ProcessInfo.processInfo.environment["LOOK_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all : all.filter { p in only.contains { $0.hasSuffix(".") ? p.name == $0.dropLast() : p.name.hasPrefix($0.replacingOccurrences(of: "*", with: "")) } }
    }

    // MARK: the chats

    private static var made: [String: AgentSession] = [:]
    private static func chat(_ name: String) -> AgentSession {
        if let s = made[name] { return s }
        let s = AppModel.shared.sessions.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: ["calls": "Booking emails", "halted": "Opening hours", "two": "Calendar on phones", "workflow": "Six empty states"][name] ?? "Tables on Friday")
        s.engineId = "demo-" + name
        switch name {
        case "terminal":
            s.title = "Check the shell"
            s.config = SessionConfig()
            s.items = [TItem(kind: .user, text: "Show me 6 times 7 in the integrated terminal."),
                       call(nil, "coworker-code.terminal_run", ["command": "echo $((6*7))"], out: "42"),
                       call(nil, "coworker-code.terminal_read", out: "42"),
                       say("The shell printed 42. You can type in the same tab.")]
        case "calls": s.items = calls()
        case "halted": s.items = halted()
        case "two": s.items = two(); s.state = .running; s.turnStart = Date().addingTimeInterval(-96)
        case let n where LaneTests.pictures.contains(n): LaneTests.fill(s, n)
        case let n where n.hasPrefix("screen"): ScreenTests.fill(s, n)
        default: s.items = workflow(); s.state = .running; s.turnStart = Date().addingTimeInterval(-141)
        }
        made[name] = s
        return s
    }

    static func call(_ id: String?, _ name: String, _ input: JSON = [:], out: String? = "ok", status: String = "done", ago: Double = 60, parent: String? = nil) -> TItem {
        var t = TItem(id: id ?? UUID().uuidString, kind: .tool)
        (t.toolName, t.toolInput, t.toolOutput, t.status, t.parent) = (name, JSONText.encode(input, pretty: true), status == "running" ? nil : out, status, parent)
        t.isError = status == "failed"
        t.at = Date().addingTimeInterval(-ago)
        return t
    }
    private static func say(_ t: String, parent: String? = nil) -> TItem { var i = TItem(kind: .assistant, text: t); i.parent = parent; return i }

    private static func calls() -> [TItem] {
        var end = TItem(kind: .result); end.meta["duration"] = "188"
        return [
            TItem(kind: .user, text: "Check why the confirmation email shows the wrong price, and fix it."),
            say("I'll look at the last orders and the email's template."),
            call(nil, "Read", ["file_path": "/harbor/Emails/Confirmation.swift"]), call(nil, "Read", ["file_path": "/harbor/Emails/Price.swift"]),
            call(nil, "Bash", ["command": "swift test --filter Price", "description": "Run the price tests"]), call(nil, "Bash", ["command": "git log -5", "description": "See the last changes"]),
            call(nil, "Bash", ["command": "ls Emails"]),
            say("The template takes the net price. I'll compare with what guests see on the page."),
            call(nil, "mcp__safari-browser__open", ["url": "https://www.harbor.example/book"]), call(nil, "mcp__safari-browser__snapshot"),
            call(nil, "mcp__safari-browser__eval_js", ["code": "document.title"], out: "Error: No result after 30s (the page may have navigated away).", status: "failed"),
            call(nil, "mcp__safari-browser__click", ["ref": "e4", "text": "Book"]), call(nil, "mcp__safari-browser__eval_js", ["code": "1"]),
            TItem(kind: .thinking, text: "The page adds the tax itself, so the email has to do the same before it is sent."),
            call(nil, "mcp__humanlike__gmail_search", ["query": "booking confirmed"]), call(nil, "mcp__humanlike__gmail_read", ["id": "1"]),
            call(nil, "Edit", ["file_path": "/harbor/Emails/Price.swift"]),
            say("Fixed: the email adds the tax, as the page does. The price tests pass, and the last booking reads €48.00 in both places."),
            end,
        ]
    }

    private static func halted() -> [TItem] {
        [TItem(kind: .user, text: "Copy the new opening hours from the old site."), say("I'll open the page and read them."),
         call(nil, "mcp__safari-browser__open", ["url": "https://old.harbor.example/hours"]),
         call(nil, "mcp__safari-browser__eval_js", ["code": "hours()"], out: "Error: No result after 30s (the page may have navigated away).", status: "failed")]
    }

    private static func two() -> [TItem] {
        var read = call("ag-read", "Agent", ["description": "Read how the calendar lays out weeks", "subagent_type": "Explore",
                                             "prompt": "Find every place that decides how wide a day is in the booking calendar.\n\nRead Calendar.swift and what it calls. Say which file and line decides it, and what would have to change so that a phone shows one day at a time.\n\nDon't change anything. Answer with a short list, the most important first, and say what you are not sure of."], status: "running", ago: 84)
        read.meta["agent"] = "Explore"; read.meta["background"] = "1"
        var links = call("ag-links", "Agent", ["description": "Try the old links", "prompt": "Open each old link and say where it lands."], out: "All **12 old links** land on the right week.\n\n1. `/book?date=` opens that day.\n2. `/week/` opens the week, on its Monday.\n\nagentId: a1b2 (use SendMessage)\n<usage>tool_uses: 14\nduration_ms: 41000</usage>", ago: 84)
        links.meta["agent"] = "general-purpose"; links.meta["steps"] = "14"; links.meta["took"] = "41"
        var phone = call("ag-phone", "Agent", ["description": "Take pictures on three phone sizes", "prompt": "Take them."], status: "running", ago: 83)
        phone.meta["agent"] = "general-purpose"; phone.meta["progress"] = "Taking the picture at 390 points"; phone.meta["steps"] = "6"; phone.meta["background"] = "1"
        let log = LookDemo.root.appendingPathComponent("server.output")
        try? "Building Harbor\nReady on http://localhost:4000\nGET /book 200 in 14 ms\nGET /book?date=2026-12-24 200 in 9 ms\nGET /api/weeks 200 in 31 ms".write(to: log, atomically: true, encoding: .utf8)
        var cmd = call("cmd", "Bash", ["command": "npm run dev -- --port 4000", "description": "Keep the site running", "run_in_background": true], status: "running", ago: 92)
        cmd.meta["background"] = "1"; cmd.meta["file"] = log.path
        return [
            TItem(kind: .user, text: "Make the booking calendar work on phones. The old links have to go on working."),
            say("I'll have three agents look at once: one reads the layout, one tries the old links, one takes pictures."),
            cmd, read, links, phone,
            say("While they look, I'm reading how the page picks its size.", parent: "none"),
            say("I'll start with the smallest width.", parent: "ag-read"),
            call(nil, "Grep", ["pattern": "dayWidth"], parent: "ag-read"), call(nil, "Read", ["file_path": "/harbor/Calendar.swift"], parent: "ag-read"), call(nil, "Read", ["file_path": "/harbor/Week.swift"], parent: "ag-read"),
            say("The width comes from `Week.swift`, line 41: a seventh of the page, never less than 88 points. Under 616 points the last days fall off the edge.", parent: "ag-read"),
            call(nil, "Bash", ["command": "git log -3 Week.swift", "description": "See why it was made so"], parent: "ag-read"),
            call(nil, "Read", ["file_path": "/harbor/PhoneList.swift"], status: "running", parent: "ag-read"),
        ]
    }

    private static func workflow() -> [TItem] {
        let dir = LookDemo.root.appendingPathComponent("wf_demo")
        let names = [("a1", "draw:one-line", "Draw"), ("a2", "draw:small-boat", "Draw"), ("a3", "draw:open-door", "Draw"), ("a4", "draw:calm-sea", "Draw"), ("a5", "judge:first", "Judge"), ("a6", "judge:second", "Judge")]
        files(dir, names, done: ["a1", "a2"], failed: ["a4"])
        var w = call("wf", "Workflow", ["name": "six-empty-states", "description": "Draw empty states for the calendar, then two agents pick the best one"], status: "running", ago: 132)
        w.meta["background"] = "1"; w.meta["dir"] = dir.path
        return [TItem(kind: .user, text: "Draw a few empty states for the calendar and pick the best one."),
                say("Four agents each draw one, then two more judge them without seeing each other's choice."), w,
                say("While they draw, I'm reading how the page shows an empty week today.")]
    }

    /// A workflow's folder as the CLI writes it.
    static func files(_ dir: URL, _ names: [(String, String, String)], done: [String], failed: [String]) {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var j = [#"{"type":"launched"}"#]
        for (id, label, phase) in names { j.append(#"{"type":"started","key":"k\#(id)","agentId":"\#(id)","label":"\#(label)","phase":"\#(phase)"}"#) }
        for id in done { j.append(#"{"type":"result","agentId":"\#(id)","result":{"idea":"One line that is the sea and the table","sure":true}}"#) }
        for id in failed { j.append(#"{"type":"failed","agentId":"\#(id)"}"#) }
        try? (j.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("journal.jsonl"), atomically: true, encoding: .utf8)
        for (id, _, _) in names {
            try? #"{"agentType":"workflow-subagent"}"#.write(to: dir.appendingPathComponent("agent-\(id).meta.json"), atomically: true, encoding: .utf8)
            try? talk().write(to: dir.appendingPathComponent("agent-\(id).jsonl"), atomically: true, encoding: .utf8)
            // Begun and written to some time ago.
            let n = Double(Int(id.suffix(1)) ?? 1)
            try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-124 + n)], ofItemAtPath: dir.path + "/agent-\(id).meta.json")
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60 + n * 9)], ofItemAtPath: dir.path + "/agent-\(id).jsonl")
        }
    }

    static func talk() -> String {
        func line(_ type: String, _ content: Any, _ n: Int) -> String {
            JSONText.encode(["type": type, "isSidechain": true, "uuid": "u\(n)", "timestamp": "2026-12-24T10:00:\(10 + n).000Z", "message": ["role": type, "content": content] as JSON] as JSON) + "\n"
        }
        func use(_ id: String, _ name: String, _ input: JSON) -> [JSON] { [["type": "tool_use", "id": id, "name": name, "input": input]] }
        func got(_ id: String, _ t: String) -> [JSON] { [["type": "tool_result", "tool_use_id": id, "content": t]] }
        return line("user", "[Workflow harness — computed task] The task text below was computed. The computed task text follows:\n  Draw an empty state for a week with no bookings.\n  \n  One idea only: the open door. A single line, no color, 240 points wide, and one short sentence under it. It has to look right in light and dark. Look at the pictures of the app before you begin, and at the other empty states, so that yours belongs with them.\n  \n  Give the file and one line on why.", 0)
            + line("assistant", [["type": "text", "text": "I'll look at the calendar as it is, then draw."]] as [JSON], 1)
            + line("assistant", use("t1", "Read", ["file_path": "/harbor/EmptyWeek.swift"]), 2) + line("user", got("t1", "struct EmptyWeek"), 3)
            + line("assistant", use("t2", "Bash", ["command": "open door.svg", "description": "Render the first drawing"]), 4) + line("user", got("t2", "done"), 5)
            + line("assistant", [["type": "text", "text": "The door reads as a book at this size. I'm making its handle larger and the frame thinner."]] as [JSON], 6)
            + line("assistant", use("t3", "Edit", ["file_path": "/harbor/door.svg"]), 7) + line("user", got("t3", "ok"), 8)
            + line("assistant", use("t4", "mcp__safari-browser__screenshot", [:]), 9)
    }
}
