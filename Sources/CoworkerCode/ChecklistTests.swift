import AppKit

/// Checks of the checklist (Checklist.swift) and of the live line's words (Activity), run with --units.
@MainActor
enum ChecklistTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        lists(check)
        theirs(check)
        page(check)
        words(check)
    }

    typealias Check = (String, Bool, String) -> Void

    static func call(_ name: String, _ input: String, out: String? = nil, id: String = UUID().uuidString) -> TItem {
        var t = TItem(id: id, kind: .tool)
        (t.toolName, t.toolInput, t.toolOutput, t.status) = (name, input, out, "done")
        return t
    }
    static func ours(_ input: String, id: String = UUID().uuidString) -> TItem { call(Checklist.claudeTool, input, id: id) }
    /// "done doing pending".
    private static func marks(_ l: Checklist?) -> String { l?.steps.map { $0.mark == .done ? "x" : $0.mark == .doing ? ">" : "." }.joined() ?? "none" }

    private static func lists(_ check: Check) {
        let go = TItem(kind: .user, text: "go"), end = TItem(kind: .result), start = ours(#"{"intro":"First this.","steps":["1. Read","- Write","Test"]}"#, id: "a")
        var items = [go, start]
        var b = Checklist.read(items)
        check("checklist: plain words are steps, without numbers, and the first one begins", b.live && b.lists.first?.steps.map(\.words) == ["Read", "Write", "Test"] && marks(b.lists.first) == ">.." && b.lists.first?.intro == "First this.", "\(b)")
        items.append(ours(#"{"advance":true}"#, id: "b"))
        b = Checklist.read(items)
        check("checklist: advance ends one and begins the next, where it was called", marks(b.lists.last) == "x>." && b.lists.count == 1 && b.lists.last?.place == "b", marks(b.lists.last))
        items.append(ours(#"{"done":[2],"start":3}"#))
        check("checklist: steps by number", marks(Checklist.read(items).lists.last) == "xx>", "")
        items.append(ours(#"{"done":["test"]}"#))
        check("checklist: and by their words", Checklist.read(items).lists.last?.finished == true, "")
        let open = [go, start, end]
        let run = TItem.note("Scheduled run · today"), next = Checklist.read(open + [run] + open)
        check("checklist: a job's next run begins without the list of the one before", !Checklist.read(open + [run]).live && next.live && next.lists.count == 2, "\(next.lists.count)")
        check("checklist: a run that was skipped leaves the list of the one that works", Checklist.read(open + [TItem.note("Scheduled run at 10:00 skipped: the last one is still working")]).live, "")
        check("checklist: a goal that goes on by itself keeps the list", Checklist.read(open + [TItem.note("Keeps going")]).live, "")
        check("checklist: so does a message you add while it works", Checklist.read([go, start, TItem(kind: .user, text: "and this")]).live, "")
        check("checklist: a message after the turn leaves it where it was", !Checklist.read(open + [go]).live, "")
        let more = Checklist.read(open + [TItem(kind: .user, text: "continue"), ours(#"{"advance":true}"#, id: "z")])
        check("checklist: until the agent moves it on again", more.live && more.lists.count == 1 && more.lists[0].place == "z", "\(more.lists.count)")
        let two = Checklist.read(open + [TItem(kind: .user, text: "now that"), ours(#"{"steps":["Other"]}"#)])
        check("checklist: a new one leaves the old one in its place", two.lists.map(\.steps.count) == [3, 1] && two.live, "\(two.lists.count)")
        var failed = ours(#"{"steps":["No"]}"#); failed.status = "failed"
        check("checklist: a call that failed says nothing", Checklist.read([go, failed]).lists.isEmpty && Checklist.read([go, ours("nonsense")]).lists.isEmpty && Checklist.read([go, ours(#"{"advance":true}"#)]).lists.isEmpty, "")
        var kid = start; kid.parent = "agent"
        check("checklist: a subagent's own list isn't the chat's", Checklist.read([go, kid]).lists.isEmpty, "")
        check("checklist: sloppy states are read", ["completed", "in_progress", "inProgress", "done", "todo"].map { Checklist.mark($0) } == [.done, .doing, .doing, .done, .pending]
              && marks(Checklist.read([go, ours(#"{"steps":"[{\"text\":\"A\",\"status\":\"completed\"},{\"text\":\"B\",\"status\":\"in_progress\"}]"}"#)]).lists.last) == "x>", "")
        check("checklist: what the tool answers", Checklist.answer(["steps": ["a", "b"]]).0 == "Shown (2 steps)." && !Checklist.answer(["advance": true]).1 && Checklist.answer([:]).1 && Checklist.answer(["steps": [Any]()]).1, "")
        // A long list keeps its height whatever is done.
        let long = (0..<14).map { Checklist.Step(words: "Step \($0)") }
        let tall = (0...14).map { n -> Int in
            let p = Checklist.part(long.enumerated().map { i, s in Checklist.Step(words: s.words, mark: i < n ? .done : i == n ? .doing : .pending) })
            return p.rows.count + (p.folded > 0 ? 1 : 0) + (p.more > 0 ? 1 : 0)
        }
        check("checklist: a long one is as tall at each step", Set(tall) == [Checklist.most], "\(tall)")
        let four = Checklist.part(long.enumerated().map { Checklist.Step(words: $1.words, mark: $0 < 4 ? .done : .pending) })
        check("checklist: with the done ones in one line", four.folded == 4 && four.rows.lowerBound == 4 && four.folded + four.rows.count + four.more == 14, "\(four)")
        check("checklist: nine or fewer are all shown", Checklist.part(Array(long.prefix(9))).rows == 0..<9, "")
    }

    private static func theirs(_ check: Check) {
        let go = TItem(kind: .user, text: "go"), end = TItem(kind: .result)
        func todo(_ a: String, _ b: String) -> TItem { call("TodoWrite", #"{"todos":[{"content":"Read","status":"\#(a)","activeForm":"Reading"},{"content":"Write","status":"\#(b)"}]}"#) }
        let t = Checklist.read([go, todo("in_progress", "pending"), todo("completed", "in_progress")])
        check("checklist: Claude Code's to-dos", t.lists.count == 1 && marks(t.lists.last) == "x>", "\(t)")
        func task(_ n: Int, _ words: String) -> TItem { call("TaskCreate", #"{"subject":"\#(words)","description":"d"}"#, out: "Task #\(n) created successfully: \(words)") }
        func to(_ n: Int, _ state: String) -> TItem { call("TaskUpdate", #"{"taskId":"\#(n)","status":"\#(state)"}"#, out: "Updated task #\(n) status") }
        var tasks = [go, task(3, "Read"), task(4, "Write"), task(5, "Drop"), to(3, "completed"), to(4, "in_progress"), to(5, "deleted")]
        let k = Checklist.read(tasks)
        check("checklist: and its tasks, by their numbers", k.lists.count == 1 && k.lists[0].steps.map(\.words) == ["Read", "Write"] && marks(k.lists[0]) == "x>", "\(k)")
        tasks += [to(4, "completed"), end, go, task(6, "Next")]
        check("checklist: tasks of a new request are a new list", Checklist.read(tasks).lists.map(\.steps.count) == [2, 1], "")
        // Codex: one row a turn, changed in place.
        let s = AgentSession(provider: .codex, title: "p", accountId: "", cwd: "/tmp")
        let e = CodexEngine(session: s)
        s.engine = e
        s.items = [go]
        s.state = .running
        func plan(_ a: String, _ b: String) { e.replay("turn/plan/updated", ["threadId": "main", "turnId": "t", "plan": [["step": "Read", "status": a], ["step": "Write", "status": b]]]) }
        plan("inProgress", "pending")
        s.append(TItem(id: "said", kind: .assistant, text: "Read."))
        let before = marks(Checklist.live(s))
        plan("completed", "inProgress")
        check("checklist: Codex's plan, moved on in its row", before == ">." && marks(Checklist.live(s)) == "x>" && Checklist.live(s)?.place == "said", before + " " + marks(Checklist.live(s)))
        check("checklist: and its row isn't drawn", TranscriptWindow.rows(s.items, lists: Checklist.folded(s)).count == 2, "")
        s.state = .idle
    }

    private static func page(_ check: Check) {
        let s = AgentSession(provider: .claude, title: "c", accountId: "", cwd: "/tmp")
        let go = TItem(kind: .user, text: "go"), end = TItem(kind: .result)
        s.items = [go, ours(#"{"steps":["Read","Write"]}"#, id: "a"), call("Bash", #"{"command":"ls"}"#, id: "x"), ours(#"{"advance":true}"#, id: "b"), call("Bash", #"{"command":"pwd"}"#, id: "y"), TItem(id: "r", kind: .assistant, text: "Done.")]
        func rows() -> [String] { TranscriptWindow.rows(s.items, lists: Checklist.folded(s)).map(\.id) }
        s.state = .running
        check("checklist: while it works the calls that move it leave nothing behind", rows() == [go.id, "tools-x", "r"] && Checklist.live(s) != nil, "\(rows())")
        if case .tools(let run)? = TranscriptWindow.rows(s.items).first(where: { $0.id == "tools-x" }) {
            check("checklist: and aren't counted", ToolStyle.groupSummary(run) == "Ran 2 commands", ToolStyle.groupSummary(run))
        }
        s.append(end)
        s.state = .idle
        check("checklist: once over it is one line after the calls it last changed in", rows() == [go.id, "tools-x", "list-b", "r", end.id] && Checklist.live(s) == nil, "\(rows())")
        let note = TranscriptWindow.rows(s.items, lists: Checklist.folded(s)).compactMap { r -> TItem? in if case .item(let i) = r, i.id == "list-b" { return i }; return nil }.first
        check("checklist: which says how far it got", note?.text == "2 of 2 done" && note?.meta[Checklist.noteKey].flatMap(Checklist.init(note:))?.steps.count == 2, note?.text ?? "none")
        s.items.removeAll { $0.id == "r" }
        check("checklist: with no answer the last step stays open", Checklist.read(s.items).lists.last?.steps.map(\.mark) == [.done, .doing], "\(Checklist.read(s.items).lists.last?.steps.map(\.mark) ?? [])")
        var aNote = TItem(id: "n", kind: .note, text: "x")
        aNote.meta[Checklist.noteKey] = "{}"
        check("checklist: the line that says why it stopped stays with it", TranscriptView.halted(TranscriptWindow.rows([go, s.items[1], call("Bash", #"{"command":"ls"}"#, id: "f"), aNote, end])) == "tools-f", "")
        s.items.insert(TItem(id: "r", kind: .assistant, text: "Done."), at: s.items.count - 1)
        let seven = #"{"steps":["1a","2b","3c","4d","5e","6f","7g"]}"#
        let skipped = Checklist.read([go, ours(seven, id: "a"), ours(#"{"advance":true}"#, id: "b"), ours(#"{"done":[2],"start":4}"#, id: "c"), ours(#"{"advance":true}"#, id: "d")]).lists.last?.steps.map(\.mark)
        check("checklist: after a skipped step it goes on, not back", skipped == [.done, .done, .pending, .done, .doing, .pending, .pending], "\(skipped ?? [])")
        let odd = Checklist.read([go, ours(seven, id: "a"), ours(#"{"done":[1e30, -9223372036854775808, 0], "start": 1e20}"#, id: "b"), call("TaskUpdate", #"{"taskId":1e30,"status":"completed"}"#, id: "c")]).lists
        check("checklist: a number that is none does nothing", odd.count == 1 && odd[0].steps.filter { $0.mark == .done }.isEmpty, "")
        let both = Checklist.read([go, ours(seven, id: "a"), call("TaskCreate", #"{"subject":"Something of its own"}"#, id: "t"), ours(#"{"advance":true}"#, id: "b")]).lists
        check("checklist: the agent's own tasks don't take its place", both.count == 1 && both[0].steps[1].mark == .doing, "\(both.count)")
        check("live line: what a program is given to write is not what the agent does", {
            let t = AgentSession(provider: .claude, title: "x", accountId: "", cwd: "/tmp")
            var c = call("mcp__linear__save_issue", #"{"title":"Prices","description":"Prices: a page of text"}"#, id: "m")
            c.status = "running"
            t.items = [c]
            t.state = .running
            let w = Activity.describe(t, elapsed: 1).words
            return !w.contains("Prices") && !w.contains("page of text") && Activity.Now(verb: "a", words: "one\ntwo").words == "one"
        }(), "")
        check("checklist: the same row each time it is asked for", TranscriptWindow.rows(s.items, lists: Checklist.folded(s)) == TranscriptWindow.rows(s.items, lists: Checklist.folded(s)), "")
        check("checklist: a chat that is only a call has no empty row", TranscriptWindow.rows([ours(#"{"advance":true}"#)]).isEmpty, "")
        check("checklist: agents are told once, without long dashes", AgentPrompts.checklist.contains(Checklist.tool) && !AgentPrompts.checklist.contains("\u{2014}") && !AgentPrompts.checklist.contains("\u{2013}"), "")
        check("checklist: its tool is always there", CoworkerMCP.tools.first { $0.s("name") == Checklist.tool }?.d("_meta")?.b("anthropic/alwaysLoad") == true && ToolStyle.isPlumbing(CoworkerMCP.name + "." + Checklist.tool), "")
        // Streamed words: the long chat isn't gone through again.
        let long = AgentSession(provider: .claude, title: "l", accountId: "", cwd: "/tmp")
        long.items = ChatFilesTests.rows(300) + [ours(#"{"steps":["Read","Write"]}"#), TItem(id: "w", kind: .assistant, text: "a")]
        long.state = .running
        _ = Checklist.live(long)
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<2000 { long.stream("w") { $0.text = "ab" }; _ = Checklist.live(long); _ = Checklist.folded(long) }
        let each = (CFAbsoluteTimeGetCurrent() - t0) / 2000 * 1e6
        check("checklist: a streamed word costs next to nothing in a long chat", each < 150, String(format: "%.1f µs with %d rows", each, long.items.count))
        long.state = .idle
    }

    private static func words(_ check: Check) {
        func say(_ name: String, _ input: String) -> String { Activity.sentence(call(name, input)) }
        let said = [say("Read", #"{"file_path":"/a/SessionView.swift"}"#), say("Grep", #"{"pattern":"GoalLine"}"#), say("Grep", #"{"pattern":"a|b.*"}"#), say("mcp__safari-browser__click", "{}"),
                    say("mcp__claude_ai_Gmail__search", "{}"), say("Edit files", "update /a/b.swift"), say("Edit files", "add a\nadd b\nupdate c"), say("WebFetch", #"{"url":"https://www.example.com/x"}"#), say("Web search", "swift 6.4")]
        check("live line: a call in a plain sentence", said == ["Reading SessionView.swift", "Searching for GoalLine", "Searching the files", "Using Safari", "Using Gmail", "Editing b.swift", "Editing 3 files", "Reading example.com", "Searching the web for swift 6.4"], "\(said)")
        let ran = ["cd /x && nice -n 10 swift build 2>&1 | tail", "A=1 npm run dev", "git status -s", "cat -n notes.md", "rg -n foo", "/usr/bin/python3 x.py", "$(x)", "sed -n 1,20p Sources/App.swift"].map { Activity.sentence(command: $0) }
        check("live line: a command without a description", ran == ["Running swift build", "Running npm run dev", "Running git status", "Reading notes.md", "Searching the files", "Running x.py", "Running a command", "Reading App.swift"], "\(ran)")
        let meant = ["npx vitest run", "cd a && pnpm install && pnpm build && node tests/run.mjs", "case $SHARD in 1) bash tests/line.sh one;; esac", "npx tsc --noEmit", "bash checks/all.sh", "JOBS=6 node film/render.mjs still",
                     "pnpm --dir web build", "pnpm install", "rm -rf log; A=\"b c\" bash walk.sh | tail", "cd x && timeout -k 5 270 bash light/run.sh", "(time python3 scan.py) > log", "mkdir -p out; echo ok"].map { Activity.purpose(command: $0) }
        check("live line: what a long command is for", meant == ["Running the tests", "Running the tests", "Running the tests", "Checking the types", "Running the checks", "Rendering",
                     "Building it", "Installing what it needs", "Running walk.sh", "Running light/run.sh", "Running scan.py", "Running a command"], "\(meant)")
        far(check)
        let s = AgentSession(provider: .claude, title: "w", accountId: "", cwd: "/tmp")
        s.state = .running
        var run = call("Bash", #"{"command":"swift test","description":"Taking hidden pictures of the finished build"}"#); run.status = "running"
        var move = ours(#"{"steps":["Read the notes","Write"]}"#); move.status = "running"
        s.items = [TItem(kind: .user, text: "go"), run, move]
        let a = Activity.describe(s, elapsed: 1)
        check("live line: the agent's own words, the command for the click", a.words == "Taking hidden pictures of the finished build" && a.more == "swift test", a.words)
        s.mutate(run.id) { $0.status = "done" }
        check("live line: with nothing running, the step it is at", Activity.describe(s, elapsed: 1).words == "Read the notes", Activity.describe(s, elapsed: 1).words)
        s.state = .waiting
        check("live line: it waits for you, and its page stands still", Activity.describe(s, elapsed: 1).words == "Waiting for you" && Activity.describe(s, elapsed: 1).glyph == .still && Activity.describe(s, elapsed: 1).page == .waiting, "")
        check("live line: and counts from when it began to wait", s.waitingSince != nil && Activity.describe(s, elapsed: 1).since == s.waitingSince, "")
        s.state = .idle
        let v = LitWordsView()
        v.show("Taking hidden pictures of the finished build", size: 13.5, moving: true)
        let whole = v.fit(.infinity).size.width, cut = v.fit(whole * 0.6)
        check("live line: cut between words, never inside one", cut.words.hasSuffix("…") && "Taking hidden pictures of the finished build".hasPrefix(cut.words.dropLast() + " ") && cut.size.width <= whole * 0.6, cut.words)
        // Asked for the same widths every second, the words are measured once for each.
        let before = v.measured, again = [v.fit(whole * 0.6).words, v.fit(whole).words, v.fit(whole + 40).words, v.fit(whole * 0.6).words]
        check("live line: a width asked for again is known", v.measured == before && again == [cut.words, "Taking hidden pictures of the finished build", "Taking hidden pictures of the finished build", cut.words], "\(v.measured - before) \(again)")
        v.show("Thinking", size: 13.5, moving: true)
        check("live line: other words are measured anew", v.fit(whole).words == "Thinking" && v.fit(whole).size.width < whole && v.measured > before, v.fit(whole).words)
        check("live line: and shorter on the pill", Activity.short("Taking hidden pictures of the finished build") == "Taking hidden pictures of…" && Activity.short("Thinking") == "Thinking", Activity.short("Taking hidden pictures of the finished build"))
    }
}

/// A long command on another machine: one call begins it, others ask for the rest of it.
extension ChecklistTests {
    static func away(_ began: Date, asked: Date, server: String = "mcp__heavy__") -> [TItem] {
        var run = call(server + "heavy_run", #"{"command":"npx vitest run","folder":"/demo"}"#, out: "The Mac is 60 % busy, above 40 %: runs on Cloudflare.\nRun 101200-ab12 is still going on Cloudflare after 50 s.")
        var rest = call(server + "heavy_result", #"{"run":"101200-ab12","wait_seconds":600}"#)
        (run.at, rest.at, rest.status) = (began, asked, "running")
        return [run, rest]
    }

    fileprivate static func far(_ check: Check) {
        let s = AgentSession(provider: .claude, title: "f", accountId: "", cwd: "/tmp"), now = Date(), go = TItem(kind: .user, text: "go")
        s.state = .running
        for server in ["mcp__heavy__", "heavy."] {
            let calls = away(now.addingTimeInterval(-252), asked: now.addingTimeInterval(-20), server: server)
            s.items = [go] + calls
            let n = Activity.describe(s, elapsed: 3669, now: now)
            check("live line: a run elsewhere says what it runs, since it began (\(server))", n.words == "Running the tests" && n.more == "npx vitest run" && n.since == calls[0].at, "\(n.words) \(n.more ?? "none")")
            s.items = [go, calls[1]]
            let alone = Activity.describe(s, elapsed: 3669, now: now)
            check("live line: a run nobody here began goes by the tool's name (\(server))", alone.words == "Using a cloud computer" && alone.since == calls[1].at, alone.words)
        }
        cloudComputer(check, s, now)
        var read = call("Read", #"{"file_path":"/a/b.swift"}"#)
        (read.at, read.status) = (now.addingTimeInterval(-3), "running")
        s.items = [go, read]
        check("live line: a step counts from its own start", Activity.describe(s, elapsed: 90).since == read.at, "")
        var long = call("Bash", #"{"command":"npm test","description":"Try every link"}"#)
        (long.at, long.status, long.meta["background"]) = (now.addingTimeInterval(-70), "running", "1")
        s.items = [go, long]
        let waits = Activity.describe(s, elapsed: 90)
        check("live line: a long command it waits for is what it does", waits.words == "Try every link" && waits.since == long.at, waits.words)
        s.mutate(long.id) { $0.meta["resultUuid"] = "u" }
        check("live line: one left in the background isn't", Activity.describe(s, elapsed: 90).words == "Working", Activity.describe(s, elapsed: 90).words)
        s.items = [go, read]
        s.mutate(read.id) { $0.status = "done" }
        check("live line: between two steps from the last thing that happened", Activity.describe(s, elapsed: 90).since == s.updated && s.updated > read.at, "")
        let said = [Activity.clock(12), Activity.clock(252), Activity.clock(3669), Activity.inAll(59), Activity.inAll(2480), Activity.inAll(3669)]
        check("live line: its times", said == ["12s", "4m 12s", "1h 1m", "Under a minute in all", "41m in all", "1h 1m in all"], "\(said)")
        s.state = .idle
    }
}

/// A command on a cloud computer, by its name and on its screen (CloudComputer.swift).
extension ChecklistTests {
    fileprivate static func cloudComputer(_ check: Check, _ s: AgentSession, _ now: Date) {
        typealias C = CloudComputer
        let tests = #"{"command":"npx vitest run","folder":"/demo","machines":3}"#, free = "The Mac is 20 % busy, not above 40 %: run the command here yourself, nothing was sent."
        func chip(_ t: TItem) -> String { let c = ToolStyle.chipText(t); return c.lead + c.bold + c.tail }
        var going = call("mcp__heavy__heavy_run", tests)
        (going.status, going.at) = ("running", now)
        let ran = call("mcp__heavy__heavy_run", tests, out: "The Mac is 60 % busy, above 40 %: runs on Cloudflare."), stayed = call("mcp__heavy__heavy_run", tests, out: free)
        let said = [going, ran, stayed, call("mcp__heavy__heavy_run", #"{"command":"swift build","folder":"/demo"}"#, out: "Run it on this Mac: \"swift build\" needs macOS."), call("mcp__heavy__heavy_result", #"{"run":"101200-ab12"}"#, out: "ok"), call("mcp__heavy__mac_busy", "{}", out: "20 %")].map(chip)
        check("cloud computer: its commands go by its name, and one that stayed here says so", said == ["Cloud computer · running the tests", "Cloud computer · ran the tests", "Not sent to a cloud computer: this Mac had room", "Not sent to a cloud computer: it needs this Mac",
              "Cloud computer · waited for the result", "Looked how busy this Mac is"], "\(said)")
        check("cloud computer: with a cloud, not a puzzle piece", ToolStyle.symbol("mcp__heavy__heavy_run") == "cloud" && ToolStyle.symbol("heavy.heavy_run") == "cloud", "")
        check("cloud computer: a fold line says that one was used, or that none was", ToolStyle.groupSummary([ran]) == "Used a cloud computer" && ToolStyle.groupSummary([stayed]) == "Looked how busy this Mac is", "\(ToolStyle.groupSummary([ran])) \(ToolStyle.groupSummary([stayed]))")

        // A run of the tool, by the files it leaves.
        let was = C.folder, fm = FileManager.default, base = fm.temporaryDirectory.path + "/cc-cloud-" + UUID().uuidString.prefix(6), clock = DateFormatter()
        defer { C.folder = was; try? fm.removeItem(atPath: base) }
        C.folder = base + "/tool"
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "HHmmss"
        let id = clock.string(from: now.addingTimeInterval(4)) + "-ab12", other = clock.string(from: now.addingTimeInterval(3)) + "-cd34"
        func put(_ p: String, _ t: String) { let u = URL(fileURLWithPath: base + "/" + p); try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try? t.write(to: u, atomically: true, encoding: .utf8) }
        for (i, c) in [(id, "npx vitest run"), (other, "make")] { put("tool/\(i)/meta.json", JSONText.encode(["cmd": c] as JSON)); put("tool/\(i)/pid", "\(getpid())") }
        put("tool/\(id)/out.txt", "   0.0 s  logs while it runs: \(base)/logs\n   7.1 s  3 x 8 processors\n")
        s.items = [TItem(kind: .user, text: "go"), going]
        put("logs/progress.json", #"{"stage":"sending","done":8200000,"total":13400000,"rate":1400000,"machines":3}"#)
        let sends = C.now(C.calls(s))
        check("cloud computer: while its project goes there, how much of it has", sends?.news == "Uploading 8.2 of 13.4 MB · 1.4 MB/s" && sends?.progress?.sends == true && sends?.lines == ["3 x 8 processors"], sends?.news ?? "none")
        try? fm.removeItem(atPath: base + "/logs/progress.json")
        let begun = C.now(C.calls(s))
        check("cloud computer: a run is found by its command, and says how far its machine is", begun?.id == id && begun?.machines == 3 && begun?.what == "Running the tests" && begun?.lines == ["3 x 8 processors"], "\(String(describing: begun))")
        put("logs/1.log", "\u{1B}[32mone\u{1B}[0m\n\n10 %\r20 %\n")
        check("cloud computer: then what the command prints, without colours", C.now(C.calls(s))?.lines == ["one", "20 %"], "\(C.now(C.calls(s))?.lines ?? [])")
        put("logs/1.live", " ✓ a.test.ts (3 tests) 4ms\n ✓ b.test.ts (9 tests) 8ms\n")
        put("logs/progress.json", #"{"stage":"running","tests":{"done":12,"files":2,"failed":1,"total":354,"guess":true}}"#)
        let tests12 = C.now(C.calls(s))
        check("cloud computer: how many tests are through, also when the command keeps its output for itself", tests12?.news == "12 of about 354 tests · 1 failed" && tests12?.lines.count == 2 && tests12?.progress?.sends == false, tests12?.news ?? "none")
        C.sending.insert(s.id)
        let up = Activity.describe(s, elapsed: 3)
        C.sending.remove(s.id)
        check("cloud computer: while it uploads, the working line says that", up.words == "Uploading the project" && up.page == .toCloud && Activity.describe(s, elapsed: 3).words == "Running the tests", up.words)
        put("tool/\(id)/exit", "0")
        check("cloud computer: gone once it is over", C.now(C.calls(s)) == nil, "")
        s.items = [TItem(kind: .user, text: "go"), stayed]
        check("cloud computer: none for a command that stayed here", C.calls(s).isEmpty, "")
    }
}

/// The checklist and the live line for pictures: --look-shots DIR window with LOOK_ONLY=list*.
@MainActor
enum ChecklistShots {
    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared
        func page(_ name: String, _ size: NSSize = NSSize(width: 1160, height: 860), wait: Double = 1.6, _ show: @escaping () -> Void) -> Page {
            Page(name: name, size: size, wait: wait) { (WindowShots.under, WindowShots.unfolded) = ([], []); show() }
        }
        /// A command on three cloud computers, waited for and beside other work.
        func cloud(_ waits: Bool, _ runs: [CloudComputer.Run]? = nil) {
            open("heavy")
            guard case .session(let id)? = m.selection, let s = m.sessions.session(id) else { return }
            CloudRunLine.shown[id] = runs ?? [.init(id: "101200-ab12", what: "Running the tests", began: Date().addingTimeInterval(-252), machines: 3, lines: (1...30).map { " ✓ tests/week-\($0).test.ts (\($0 * 7 % 23 + 3) tests) \($0 * 131 % 900) ms" },
                                                    progress: RunProgress.of(["stage": "running", "tests": ["done": 1212, "total": 3151, "failed": 2, "guess": true] as JSON]))]
            // The chat is the same one in light and dark.
            s.items.removeLast()
            if waits { s.items.append(ChecklistTests.away(Date().addingTimeInterval(-252), asked: Date().addingTimeInterval(-20))[1]) }
            else { var t = ChecklistTests.call("Read", #"{"file_path":"/demo/Booking.tsx"}"#); t.status = "running"; s.items.append(t) }
        }
        /// As narrow as the chat gets beside an open side panel.
        func narrow(_ title: String) -> Page {
            page("list-narrow-" + title, NSSize(width: 960, height: 800)) {
                open(title); m.showSidebar = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { m.dockTabs = []; m.openDock(.info) } }
            }
        }
        let all = [page("list-running") { open("running") }, page("list-over") { open("over") }, page("list-long") { open("long") }, page("list-codex") { open("codex") }, page("list-heavy") { open("heavy") }, page("list-cloud", wait: 2.4) { cloud(true) }, page("list-cloud-meanwhile", wait: 2.4) { cloud(false) },
                   page("list-cloud-upload", wait: 2.4) { cloud(true, [GPURunTests.sending]) }, page("list-gpu", wait: 2.4) { cloud(false, GPURunTests.shown) },
                   page("list-peek-phone") { open("peek-phone") }, page("list-peek-dark") { open("peek-dark") }, page("list-peek-desk") { open("peek-desk") }, page("list-peek-edit") { open("peek-edit") }, page("list-peek-read") { open("peek-read") }, page("list-peek-command") { open("peek-command") },
                   page("list-waiting") { open("waiting") }, page("list-behind") { open("behind") },
                   page("list-opened") { WindowShots.unfolded = ["checklist"]; open("opened") },
                   page("list-pill") {
                       // Read further up: the pill at the page's foot says what goes on.
                       open("pill")
                       if let s = made["pill"], let top = s.items.first?.id { ScrollMemory.top[s.id] = top; ScrollMemory.reading.insert(s.id) }
                   }, narrow("running"), narrow("long"), narrow("peek-desk")]
        let only = (ProcessInfo.processInfo.environment["LOOK_ONLY"] ?? "").split(separator: ",").map { $0.hasSuffix("*") ? String($0.dropLast()) : String($0) }
        return only.isEmpty ? all : all.filter { p in only.contains { p.name.hasPrefix($0) } }
    }

    private static var made: [String: AgentSession] = [:]
    private static func open(_ which: String) {
        let s = made[which] ?? make(which)
        made[which] = s
        s.turnStart = Date().addingTimeInterval(which == "heavy" ? -3669 : which == "long" ? -754 : -415)
        AppModel.shared.selection = .session(s.id)
    }

    private static let seven = ["Read the booking page and its links", "Draw the week in the new grid", "Read the next two weeks ahead", "Keep the old links working", "Try it on a phone and a tablet", "Take pictures in light and dark", "Write the note to the team"]
    private static let fourteen = seven + ["Show prices with tax", "Closed days in gray", "Move a booking by dragging it", "Ask before a booking is deleted", "Print the day's bookings", "Run every test once more", "Report"]

    private static func make(_ which: String) -> AgentSession {
        let titles = ["running": "Calendar on phones", "over": "Calendar links", "long": "Calendar, all of it", "codex": "Calendar tests", "waiting": "Calendar colors", "behind": "Calendar build", "opened": "Calendar on tablets", "pill": "Calendar, step by step", "heavy": "Calendar, every test",
                      "peek-phone": "Calendar on a small phone", "peek-dark": "Calendar in the dark", "peek-desk": "Calendar on a desk", "peek-edit": "Calendar menu", "peek-read": "Calendar notes", "peek-command": "Calendar changes"]
        let s = AppModel.shared.sessions.create(provider: which == "codex" ? .codex : .claude, cwd: LookDemo.harbor.path, accountId: "", title: titles[which] ?? which)
        s.engineId = "demo-" + s.id.uuidString
        func list(_ steps: [String], intro: String? = "I'll move the booking page to the new grid, then try it on phones and write to the team.") -> TItem {
            ChecklistTests.ours(JSONText.encode(["intro": intro ?? "", "steps": steps] as JSON))
        }
        let next = { ChecklistTests.ours(#"{"advance":true}"#) }
        func ran(_ what: String) -> TItem { ChecklistTests.call("Bash", JSONText.encode(["command": "npm test", "description": what] as JSON), out: "ok") }
        func reads(_ f: String) -> TItem { ChecklistTests.call("Read", JSONText.encode(["file_path": "/demo/" + f] as JSON), out: "…") }
        func running(_ what: String) -> TItem {
            var t = ChecklistTests.call("Bash", JSONText.encode(["command": "node shots.mjs --hidden --size phone,tablet", "description": what] as JSON))
            (t.status, t.toolOutput) = ("running", nil)
            return t
        }
        let ask = TItem(kind: .user, text: "Move the booking page to the new calendar, keep the old links working, and try it on phones.")
        switch which {
        case "running":
            s.items = [ask, list(seven), reads("Booking.tsx"), reads("Links.ts"), TItem(kind: .assistant, text: "The page keeps its dates in one place, so the grid can change without touching the links."),
                       next(), ran("Draw the week"), next(), ran("Read ahead"), next(), ran("Try the old links"), next(),
                       TItem(kind: .assistant, text: "Old links open the right week. I'm taking the pictures from a hidden window while the tests run."), running("Taking hidden pictures of the finished calendar")]
            s.state = .running
        case "pill":
            s.items = [ask, list(seven)] + (0..<16).map { TItem(kind: .assistant, text: "Week \($0 + 1) opens at once now, and its old link lands on the right day. I looked at it on a small phone and on a tablet, in light and in dark.") } + [running("Taking hidden pictures of the finished calendar")]
            s.state = .running
        case "over", "opened":
            s.items = [ask, list(seven), reads("Booking.tsx")] + (0..<6).flatMap { _ in [next(), ran("Check")] } + [next(), TItem(kind: .assistant, text: "The booking page uses the new calendar, on phones too. Old links open the right week."), end(),
                       TItem(kind: .user, text: "And the colors of the closed days?"), list(["Find the colors in use", "Draw closed days in gray", "Take pictures"], intro: nil), reads("Colors.ts"), next(), ran("Draw them"),
                       TItem(kind: .assistant, text: "Closed days are gray now. The pictures wait until the server is back."), end()]
        case "long":
            s.items = [ask, list(fourteen, intro: nil), reads("Booking.tsx"), next(), next(), next(), next(), ran("Try the old links"),
                       TItem(kind: .assistant, text: "Four of the fourteen are done. Now the phones."), running("Trying the calendar on a small phone, a large one and a tablet, in both directions")]
            s.state = .running
        case "codex":
            var p = TItem(kind: .note, text: "Plan")
            Checklist.keep([.init(words: "Read the tests that are there", mark: .done), .init(words: "Write one for old links", mark: .doing), .init(words: "Run them all")], after: nil, on: &p)
            s.items = [ask, .note(EngineTests.chronicleWarning), p, TItem(kind: .assistant, text: "Two tests cover the grid, none the links."), { var t = ChecklistTests.call("Edit files", "add tests/links.test.ts"); t.status = "running"; return t }()]
            s.state = .running
        case "heavy":
            s.items = [ask, list(Array(seven.prefix(5))), reads("Booking.tsx"), next(), ran("Draw the week"), next(), next(),
                       TItem(kind: .assistant, text: "Old links open the right week. Now every test, on another machine.")] + ChecklistTests.away(Date().addingTimeInterval(-252), asked: Date().addingTimeInterval(-20))
            s.state = .running
        case "peek-phone", "peek-dark", "peek-desk", "peek-edit", "peek-read", "peek-command":
            // What it looks at, at the head of the line.
            let dir = LookDemo.root.appendingPathComponent("peek"), steps = ["Trying it on a small phone", "Checking it in the dark", "Trying it on a desk", "Making the menu shorter", "Reading the release notes", "Looking at what changed"]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var seen: TItem
            switch which {
            case "peek-phone": seen = PeekTests.shot("mcp__driver__screenshot", PeekTests.picture(dir, which, 390, 844))
            case "peek-dark": seen = PeekTests.shot("mcp__driver__screenshot", PeekTests.picture(dir, which, 390, 844, dark: true))
            case "peek-desk": seen = PeekTests.shot("mcp__driver__screenshot", PeekTests.picture(dir, which, 1440, 900))
            case "peek-edit":
                seen = ChecklistTests.call("Edit", JSONText.encode(["file_path": "/demo/Menu.tsx", "old_string": "export function Menu() {\n  const items = useItems()\n  const more = useMore(items, 12)\n  const open = useOpen()\n  return (\n    <List items={items} more={more} />\n  )\n}",
                                                                   "new_string": "export function Menu() {\n  const items = useItems()\n  const few = items.slice(0, 5)\n  return (\n    <List items={few} />\n  )\n}"] as JSON), out: "ok")
            case "peek-command":
                seen = ChecklistTests.call("Bash", #"{"command":"git diff","description":"Look at what changed"}"#, out: "diff --git a/Week.tsx b/Week.tsx\n--- a/Week.tsx\n+++ b/Week.tsx\n@@ -4,6 +4,8 @@\n   const days = useDays()\n-  const open = days[0]\n+  const open = days.find(isToday)\n+  const kept = usePlace(open)\n   return (\n-    <Days days={days} />\n+    <Days days={days} open={kept} />\n   )")
            default:
                seen = ChecklistTests.call("Read", #"{"file_path":"/demo/NOTES.md"}"#, out: "1→# The new calendar\n2→\n3→Weeks load at once, and the next two are read ahead.\n4→Old links open the right week.\n5→\n6→## Phones\n7→\n8→The day is a list, as it was before, and it opens on today.\n9→It keeps its place when you come back.\n10→\n11→## Known\n12→Nothing.")
            }
            seen.at = Date().addingTimeInterval(-4)
            s.items = [ask, list(steps, intro: nil)] + (0..<(["peek-phone", "peek-dark", "peek-desk", "peek-edit", "peek-read", "peek-command"].firstIndex(of: which) ?? 0)).map { _ in next() } + [seen]
            s.state = .running
        case "waiting":
            s.items = [ask, list(Array(seven.prefix(3))), reads("Colors.ts"), TItem(kind: .assistant, text: "Which gray do you want for closed days?")]
            s.state = .waiting
        default:
            var b = running("Build the app for the phones"); b.meta["background"] = "1"
            s.items = [ask, list(Array(seven.prefix(5))), next(), b, TItem(kind: .assistant, text: "The build runs by itself. I'll go on when it is done."), end()]
            s.background = 1
        }
        return s
    }
    private static func end() -> TItem { var r = TItem(kind: .result); r.meta["duration"] = "415"; return r }
}
