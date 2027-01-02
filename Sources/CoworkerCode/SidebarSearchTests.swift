import Foundation
import QuartzCore

/// Self-test checks (--units) for the rail's pages (their saved order) and Search inside chats, plus Plugins (PluginTests.swift).
@MainActor
enum SidebarSearchTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        orderChecks(check)
        searchChecks(check)
        speedChecks(check)
        foldChecks(check)
        newSubsessionChecks(check)
        gitPlaceChecks(check)
        placesChecks(check)
        sortChecks(check)
        // Turn into Workspace (WorkspaceFromChat): a safe folder name, and a free one beside folders in use.
        check("workspace from chat: slashes and colons leave the folder's name", WorkspaceFromChat.folderName(" a/b: c ") == "a b  c"
              && WorkspaceFromChat.folderName("  ") == "New Project", WorkspaceFromChat.folderName(" a/b: c "))
        do {
            let base = NSTemporaryDirectory() + "cc-wfc-\(UUID().uuidString.prefix(6))"
            try? FileManager.default.createDirectory(atPath: base + "/Site", withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: base + "/Site/a.txt", contents: Data())
            try? FileManager.default.createDirectory(atPath: base + "/Empty", withIntermediateDirectories: true)
            check("workspace from chat: a folder already in use gets a number, an empty one is used as it is",
                  WorkspaceFromChat.freeFolder(base, "Site") == base + "/Site 2" && WorkspaceFromChat.freeFolder(base, "Empty") == base + "/Empty", "")
            try? FileManager.default.removeItem(atPath: base)
        }
        railProjectChecks(check)
        SlimTests.unitChecks(check)
        ColumnTests.unitChecks(check)
        StripTests.unitChecks(check)
        UploadTests.unitChecks(check)
        MachineTests.unitChecks(check)
        StartTests.unitChecks(check)
        ChatWindowTests.unitChecks(check)
        MediaTests.unitChecks(check)
        EmployeeTests.unitChecks(check)
        RoadmapTests.unitChecks(check)
        RoadmapVersionTests.unitChecks(check)
        // The terminal (Terminal.swift): Ctrl+` by the key's place or the backtick it types; the tab is kept by name.
        check("terminal: Ctrl+` is the key left of 1 (US) or beside left Shift (European), or any key typing a backtick",
              TerminalStore.isBacktick(keyCode: 50, characters: ";") && TerminalStore.isBacktick(keyCode: 42, characters: "`")
              && !TerminalStore.isBacktick(keyCode: 10, characters: "§"), "")
        check("terminal: its side panel tab is kept across launches", DockTab(key: DockTab.terminal.key) == .terminal, DockTab.terminal.key)
        let terminal = AgentSession(provider: .codex, title: "Terminal", accountId: "", cwd: "/tmp")
        let tools = CoworkerMCP.tools.filter { $0.s("name")?.hasPrefix("terminal_") == true }
        check("terminal: open, run, read and send are registered for this chat only",
              tools.count == 4 && Set(tools.compactMap { $0.s("name") }) == ["terminal_open", "terminal_run", "terminal_read", "terminal_send"]
              && tools.allSatisfy { $0.d("inputSchema")?.d("properties")?["id"] == nil }
              && CoworkerMCP.codexOverrides(session: terminal).joined().contains(terminal.terminalBinding.uuidString), "")
        terminal.config.sandbox = "workspace-write"
        let sandbox = TerminalTools.allowed(terminal)
        terminal.provider = .claude
        let here = CoworkerMCP.claudeConfig(session: terminal).contains(terminal.terminalBinding.uuidString)
        terminal.config.permissionMode = "plan"
        check("terminal: a restricted chat gets no access to the user's shell", !sandbox && here && !TerminalTools.allowed(terminal)
              && !CoworkerMCP.claudeConfig(session: terminal).contains(terminal.terminalBinding.uuidString), "")
        PluginTests.unitChecks(check)
    }

    /// The rail's projects (RailProjects.swift): their initials, and what counts as unread.
    static func railProjectChecks(_ check: (String, Bool, String) -> Void) {
        let I = RailProjectButton.initials
        check("rail: a project's initials", I("HumanlikeAI") == "Hu" && I("club-penguin") == "CP" && I("ai greece") == "AG"
              && I("MMK-Personal-Site") == "MP" && I("x") == "X", [I("HumanlikeAI"), I("club-penguin"), I("ai greece"), I("MMK-Personal-Site")].joined(separator: ","))
        let since = Date(timeIntervalSince1970: 1_700_000_000)
        let U = { (worked: Double, seen: Double?) in Unread.endedUnseen(lastWorked: since.addingTimeInterval(worked), seen: seen.map { since.addingTimeInterval($0) }, since: since) }
        check("unread: a turn that ended after your last look", U(600, 300), "")
        check("unread: not when you looked after it ended", !U(600, 900), "")
        check("unread: not for an end before the dots began, even never opened", !U(-60, nil), "")
        check("unread: a chat never opened that ended after the dots began", U(120, nil), "")
        // 11 Dec 2026: a sub-session an agent started shows its blue dot too once it finished; a side chat doesn't.
        let agentRun = AgentSession(provider: .claude, title: "unread check", accountId: "", cwd: "/tmp")
        agentRun.startedByAgent = true
        agentRun.items = [TItem(kind: .user, text: "go")]          // a chat with nothing in it is a draft, never unread
        agentRun.lastWorked = Unread.since.addingTimeInterval(60)
        let sideRun = AgentSession(provider: .claude, title: "unread check side", accountId: "", cwd: "/tmp")
        sideRun.side = true
        sideRun.lastWorked = Unread.since.addingTimeInterval(60)
        // Archive (11 Dec 2026): kept across a save and a load.
        let arch = AgentSession(provider: .claude, title: "archive check", accountId: "", cwd: "/tmp")
        arch.items = [TItem(kind: .user, text: "go")]
        arch.archivedAt = Date(timeIntervalSince1970: 1_765_000_000)
        let back = (try? JSONEncoder.iso.encode(arch.record)).flatMap { try? JSONDecoder.iso.decode(SessionRecord.self, from: $0) }
            .map { AgentSession(record: $0) }
        check("archive: an archived chat stays archived after a save and a load", back?.archivedAt == arch.archivedAt, "\(String(describing: back?.archivedAt))")
        // A job's run is in Jobs, not in its project's list: its mark on the project would lead nowhere.
        let all = AppModel.shared.workspaces, place = all.add("/tmp/cc-unit-counts", name: "unit counts")
        let done = AgentSession(provider: .claude, title: "counts a chat", accountId: "", cwd: place.path), run = AgentSession(provider: .claude, title: "counts a job", accountId: "", cwd: place.path)
        for s in [done, run] { s.items = [TItem(kind: .user, text: "go")]; s.lastWorked = Unread.since.addingTimeInterval(60) }
        let jobs = JobStore(), had = jobs.jobs
        var job = Job(title: "counts", prompt: "x", cwd: place.path)
        job.lastSession = run.id
        jobs.jobs = [job]
        let c = RailProjects.counts([place], sessions: [done, run], workspaces: all, jobs: jobs)[place.id]
        jobs.jobs = had
        all.remove(place.id)
        check("projects: a job's finished run doesn't mark its project", c?.unread == 1, "\(c?.unread ?? -1) unread")
        check("unread: a finished sub-session an agent started has its blue dot; a side chat has none",
              Unread.isUnread(agentRun, open: nil, seen: nil) && !Unread.isUnread(sideRun, open: nil, seen: nil), "")
    }

    /// The Chats list's sorts (SidebarSort): Recent Activity, Date Created, Custom with drags, and holding still.
    static func sortChecks(_ check: (String, Bool, String) -> Void) {
        typealias S = SidebarSort
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func row(_ n: Int, busy: Bool = false, worked: Double, created: Double) -> S.Row {
            S.Row(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!, busy: busy,
                  lastWorked: t0.addingTimeInterval(worked), created: t0.addingTimeInterval(created))
        }
        let old = row(1, worked: 50, created: 0)           // made first, stopped working at 50
        let done = row(2, worked: 300, created: 10)        // stopped most recently
        let runA = row(3, busy: true, worked: 200, created: 20)   // working since 200
        let runB = row(4, busy: true, worked: 250, created: 5)    // working since 250
        let new = row(5, worked: 40, created: 400)         // made last, worked long ago
        let rows = [old, done, runA, runB, new]
        let ids = { (r: [S.Row]) in r.map(\.id) }
        check("sort: Recent Activity puts working chats first, the last to start on top, then the last to stop",
              S.arrange(rows, .activity) == ids([runB, runA, done, old, new]), "")
        check("sort: Date Created is newest first", S.arrange(rows, .created) == ids([new, runA, done, runB, old]), "")
        let saved = ids([done, old, runA])
        check("sort: Custom keeps the dragged order, new chats come in at the top (newest first)",
              S.arrange(rows, .custom, saved: saved) == ids([new, runB, done, old, runA]), "")
        check("sort: Custom ignores chats that are gone", S.arrange([old, done], .custom, saved: ids([runA, done, old])) == ids([done, old]), "")
        let order = ids([old, done, runA, runB])
        check("sort: a chat dropped on the upper half of another lands above it",
              S.move(runB.id, to: done.id, after: false, in: order) == ids([old, runB, done, runA]), "")
        check("sort: dropped on the lower half, below it",
              S.move(old.id, to: runA.id, after: true, in: order) == ids([done, runA, old, runB]), "")
        check("sort: a chat dropped on itself, or on a row of another list, changes nothing",
              S.move(old.id, to: old.id, after: true, in: order) == order && S.move(old.id, to: new.id, after: false, in: order) == order, "")
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        let below = S.workingBelow([(a, nil, false), (b, a, false), (c, b, true), (d, a, true), (e, nil, true)])
        check("working: a chat counts every working chat under it, every level down",
              below[a] == 2 && below[b] == 1 && below[c] == nil && below[d] == nil && below[e] == nil, "\(below.values.sorted())")
        check("row time: now, minutes, hours, then the weekday",
              SessionRow.shortAgo(t0, now: t0.addingTimeInterval(30)) == "now" && SessionRow.shortAgo(t0, now: t0.addingTimeInterval(300)) == "5m"
                && SessionRow.shortAgo(t0, now: t0.addingTimeInterval(3 * 3600)) == "3h" && SessionRow.shortAgo(t0, now: t0.addingTimeInterval(2 * 86400)).count == 3,
              SessionRow.shortAgo(t0, now: t0.addingTimeInterval(2 * 86400)))
        let w1 = UUID(), w2 = UUID(), r1 = UUID(), n1 = UUID()
        let held = S.holdWorking([w1, r1, n1], all: [w1, w2, r1, n1], held: (working: [w1, w2], seen: [w1, w2, r1]))
        check("working: under the pointer, a chat that finished stays in Working, one that started waits, a new one comes in",
              held == [w1, w2, n1], "\(held.count)")
        check("working: away from the pointer, Working is what works now",
              S.holdWorking([w1, r1], all: [w1, w2, r1], held: nil) == [w1, r1], "")
        check("sort: holding still under the pointer, known rows keep their places and a new one comes first",
              S.hold(ids([runB, done, old, new]), ids([old, done, runB])) == ids([new, old, done, runB]), "")
        // A chat's last-worked time moves when it starts and when it stops working, not while it streams.
        let s = AgentSession(provider: .claude, title: "sort check", accountId: "", cwd: "/tmp", created: t0)
        let made = s.lastWorked
        s.state = .running
        let started = s.lastWorked
        s.state = .waiting
        let waiting = s.lastWorked
        s.state = .idle
        check("sort: a chat's last-worked time moves when it starts and stops, not between running and waiting",
              made == t0 && started > t0 && waiting == started && s.lastWorked >= started, "")
    }

    /// Pages between the rail and the Chats list's top rows (NavPlaces): dragged either way, above or below another.
    static func placesChecks(_ check: (String, Bool, String) -> Void) {
        typealias P = NavPlaces
        let start = P(navRaw: "", listRaw: "")
        check("places: by default every page is on the rail and the Assistant is the list's row",
              start.rail == NavOrder.standard && start.list == [.assistant], "\(start)")
        var r = P.toList(.jobs, before: .assistant, after: true, navRaw: "", listRaw: "")
        var p = P(navRaw: r.nav, listRaw: r.list)
        check("places: Jobs dragged below the Assistant leaves the rail", p.list == [.assistant, .jobs] && !p.rail.contains(.jobs), "\(p)")
        r = P.toList(.needsYou, before: .assistant, after: false, navRaw: r.nav, listRaw: r.list)
        p = P(navRaw: r.nav, listRaw: r.list)
        check("places: Needs you dragged above the Assistant", p.list == [.needsYou, .assistant, .jobs] && p.rail == [.chats, .library, .activity], "\(p)")
        r = P.toRail(.jobs, before: .chats, after: true, navRaw: r.nav, listRaw: r.list)
        p = P(navRaw: r.nav, listRaw: r.list)
        check("places: Jobs dragged back onto the rail, below Chats", p.rail == [.chats, .jobs, .library, .activity] && p.list == [.needsYou, .assistant], "\(p)")
        r = P.toRail(.assistant, before: nil, after: false, navRaw: r.nav, listRaw: r.list)
        p = P(navRaw: r.nav, listRaw: r.list)
        check("places: the Assistant onto the rail's end", p.rail.last == .assistant && p.list == [.needsYou], "\(p)")
        r = P.toList(.assistant, before: .needsYou, after: true, navRaw: r.nav, listRaw: r.list)
        p = P(navRaw: r.nav, listRaw: r.list)
        check("places: the Assistant back into the list, below Needs you", p.list == [.needsYou, .assistant] && !p.rail.contains(.assistant), "\(p)")
        let same = P.toList(.chats, before: nil, after: false, navRaw: r.nav, listRaw: r.list)
        check("places: Chats never leaves the rail", same.nav == r.nav && same.list == r.list, "")
    }

    /// The sidebar's branch and worktree mark, read from .git's files: a throwaway repository with its main checkout
    /// on main, the same checkout moved to a branch, and a linked worktree.
    static func gitPlaceChecks(_ check: (String, Bool, String) -> Void) {
        let base = NSTemporaryDirectory() + "cc-gitplace-\(UUID().uuidString.prefix(6))"
        let repo = base + "/repo", tree = base + "/tree"
        defer { try? FileManager.default.removeItem(atPath: base) }
        func git(_ args: [String], in dir: String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit()
        }
        try? FileManager.default.createDirectory(atPath: repo + "/sub", withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: repo)
        git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "one"], in: repo)
        let main = GitPlace.read(repo + "/sub")
        check("branch mark: the main checkout on main has none", main?.branch == "main" && main?.worktree == false && main?.elsewhere == false, "\(String(describing: main))")
        git(["worktree", "add", "-q", "-b", "feature", tree], in: repo)
        let wt = GitPlace.read(tree)
        check("branch mark: a linked worktree has one, with its branch and the main checkout's",
              wt?.worktree == true && wt?.branch == "feature" && wt?.mainBranch == "main" && wt?.elsewhere == true, "\(String(describing: wt))")
        git(["checkout", "-q", "-b", "other"], in: repo)
        let br = GitPlace.read(repo)
        check("branch mark: the main checkout on another branch has one", br?.branch == "other" && br?.worktree == false && br?.elsewhere == true, "\(String(describing: br))")
        check("branch mark: a folder outside git has none", GitPlace.read(NSTemporaryDirectory()) == nil, "")
    }

    /// Main sessions only (⌥⌘U, the branch button in the Chats header): every parent folded, new ones too; a
    /// chevron opens one; turning it off shows them all again; the per-session folds keep working without it.
    static func foldChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared
        let was = (m.hideSubSessions, m.foldedSessions, m.unfoldedSessions)
        defer { m.hideSubSessions = was.0; m.foldedSessions = was.1; m.unfoldedSessions = was.2 }
        let a = UUID(), b = UUID()
        m.foldedSessions = []
        m.foldAll(true)
        check("main sessions only: every session folded, one never seen before too", m.isFolded(a) && m.isFolded(b), "")
        m.toggleFold(a)
        check("main sessions only: a chevron opens just that one", !m.isFolded(a) && m.isFolded(b), "")
        m.foldAll(false)
        check("main sessions only off: all shown again", !m.isFolded(a) && !m.isFolded(b) && m.unfoldedSessions.isEmpty, "")
        m.toggleFold(b)
        check("without it, a chevron still folds one", m.isFolded(b) && !m.isFolded(a), "")
        m.foldAll(true); m.foldAll(false)
        check("turning it on and off clears single folds", !m.isFolded(b), "")
    }

    /// New Subsession in a chat's menu: in the sidebar before its first message, also under a folded chat, still there
    /// when you leave it empty and after a restart; its first message names it.
    static func newSubsessionChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions
        let was = (m.selection, m.hideSubSessions, m.foldedSessions, m.unfoldedSessions)
        let a = store.create(provider: .claude, cwd: "/tmp", title: "unit: parent"), mid = store.create(provider: .claude, cwd: "/tmp", parent: a, kind: .sub, title: "unit: middle")
        a.items = [TItem(kind: .user, text: "Hello")]; mid.items = a.items
        defer {
            for k in store.children(of: mid) { store.delete(k) }
            store.delete(mid); store.delete(a)
            m.selection = was.0; m.hideSubSessions = was.1; m.foldedSessions = was.2; m.unfoldedSessions = was.3
        }
        func row(_ id: UUID) -> SidebarLine? { SidebarLines(store, SidebarOrder.shared).lines([a]).first { $0.session?.id == id } }
        var names: [String] = [], press: (() -> Void)?
        for e in SessionMenu.entries(mid, rename: nil) {
            guard case .item(let title, _, _, _, let run) = e else { continue }
            names.append(title)
            if title == "New Subsession" { press = run }
        }
        check("new subsession: the menu calls it that", press != nil && !names.contains { $0.contains("Empty Sub-chat") }, "\(names)")
        m.hideSubSessions = false
        m.foldedSessions = [a.id, mid.id]
        press?()
        guard let s = store.children(of: mid).first else { check("new subsession: a chat is made", false, ""); return }
        check("new subsession: it is open, by its name, under its chat", m.selection == .session(s.id) && s.title == "New subsession" && s.rowCount == 0 && s.parentId == mid.id, s.title)
        check("new subsession: in the sidebar before its first message, its folded parents open", row(s.id)?.depth == 2 && !m.isFolded(a.id) && !m.isFolded(mid.id), "\(String(describing: row(s.id)?.depth))")
        m.selection = .session(a.id)
        check("new subsession: left empty, it stays", store.session(s.id) != nil && row(s.id) != nil, "")
        m.foldAll(true)
        let second = m.newSubsession(under: mid)
        check("new subsession: with main chats only, its row shows too", row(second.id) != nil, "")
        let back = (try? JSONEncoder.iso.encode(s.record)).flatMap { try? JSONDecoder.iso.decode(SessionRecord.self, from: $0) }.map { AgentSession(record: $0) }
        check("new subsession: saved and read back, it is still listed", back?.listed == true && back?.isDraft == false && back?.title == "New subsession", "")
        store.saveNow(all: true); store.flushSaves()
        let disk = SessionStore(), again = disk.session(s.id)
        check("new subsession: on disk too, a restart lists it under its chat", again?.isDraft == false && again?.parentId == mid.id && again?.title == "New subsession"
              && disk.session(mid.id).map { p in SidebarLines(disk, SidebarOrder.shared).lines([p]).contains { $0.session?.id == s.id } || m.isFolded(p.id) } == true, "\(again?.title ?? "gone")")
        check("new subsession: its first message still names it", s.isUnnamed && back?.isUnnamed == true, "")
        let plain = store.create(provider: .claude, cwd: "/tmp")
        check("new subsession: an ordinary new chat is still a draft until its first message", plain.isDraft && !plain.listed, "")
        store.delete(plain)
    }

    static func orderChecks(_ check: (String, Bool, String) -> Void) {
        typealias O = NavOrder
        check("rail order: nothing saved is the default", O.parse("") == O.standard, "")
        check("rail order: a page dragged above another", O.move(O.standard, .jobs, to: .chats, after: false) == [.jobs, .chats, .needsYou, .library, .activity], "")
        check("rail order: a page dragged below another", O.move(O.standard, .chats, to: .library, after: true) == [.needsYou, .jobs, .library, .chats, .activity], "")
        check("rail order: dropped on itself changes nothing", O.move(O.standard, .needsYou, to: .needsYou, after: true) == O.standard, "")
        check("rail order: Move Up and Move Down, stopping at the ends",
              O.step(O.standard, .needsYou, by: -1) == [.needsYou, .chats, .jobs, .library, .activity] && O.step(O.standard, .chats, by: -1) == O.standard
                && O.step(O.standard, .activity, by: 1) == O.standard, "")
        let odd = O.parse("jobs, nonsense,jobs,chats")
        check("rail order: unknown names and repeats dropped, missing pages back in their place", odd == [.jobs, .library, .activity, .chats, .needsYou], "\(odd)")
        // An order the sidebar's old top rows saved: New and Assistant are no pages now, Skills & MCPs and Jobs keep
        // the order they were dragged into.
        // The Assistant: onto the rail where it is dropped, kept there by name, back off it; pages never leave the rail.
        let withA = O.move(O.standard, .assistant, to: .jobs, after: false)
        check("rail order: the Assistant dropped on the rail comes in where it is dropped", withA == [.chats, .needsYou, .assistant, .jobs, .library, .activity], "\(withA)")
        check("rail order: the Assistant stays on the rail once saved", O.parse(O.raw(withA)) == withA, O.raw(withA))
        check("rail order: dropped below the last icon, at the end", O.adding(O.standard, .assistant) == O.standard + [.assistant], "")
        check("rail order: dragged back to the list, it leaves the rail; a page can't",
              O.removing(withA, .assistant) == O.standard && O.removing(O.standard, .jobs) == O.standard, "")
        check("rail order: not on the rail unless dragged there", !O.parse("").contains(.assistant), "")
        let old = O.parse("library,jobs,new,assistant")
        check("rail order: the old top rows' saved order still reads", old == [.chats, .needsYou, .library, .activity, .jobs], "\(old)")

        // Saved and read back by a fresh defaults object on the same domain: what a restart sees.
        let suite = "coworker-code-units-\(UUID().uuidString)"
        guard let d = UserDefaults(suiteName: suite) else { check("rail order: scratch defaults", false, ""); return }
        let order: [NavItem] = [.library, .jobs, .chats, .needsYou, .activity]
        O.save(order, d)
        let again = UserDefaults(suiteName: suite).map { O.load($0) }
        check("rail order: saved and kept after a restart", again == order && d.string(forKey: O.key) == "library,jobs,chats,needsYou,activity", "\(String(describing: again))")
        O.save(O.standard, d)
        check("rail order: Reset Rail Order saves nothing (the default)", d.object(forKey: O.key) == nil && O.load(d) == O.standard, "")
        d.removePersistentDomain(forName: suite)
    }

    static func chat(_ title: String, _ items: [TItem], side: Bool = false) -> AgentSession {
        let s = AgentSession(provider: .claude, title: title, accountId: "", cwd: "/tmp")
        s.items = items
        s.side = side
        return s
    }

    static func searchChecks(_ check: (String, Bool, String) -> Void) {
        let index = ChatSearch()
        var tool = TItem(kind: .tool)
        tool.toolName = "Bash"; tool.toolOutput = "zanzibar output of a tool"
        var subagent = TItem(kind: .assistant, text: "quokka said by a subagent")
        subagent.parent = "tool-1"
        let ask = TItem(kind: .user, text: "Please fix the CSV parser, it drops the last line")
        let reply = TItem(kind: .assistant, text: "Καλημέρα! The deploy finished and the parser keeps the last line now.")
        let a = chat("Parser work", [ask, tool, reply, subagent, TItem(kind: .result)])
        let b = chat("Other", [TItem(kind: .user, text: "nothing to see"), TItem(kind: .assistant, text: "Indeed.")])
        var old = TItem(kind: .assistant, text: "the chat it was asked on says wombat"); old.meta["inherited"] = "1"
        let side = chat("btw: Which animal?", [old, TItem(kind: .assistant, text: "a side chat says platypus")], side: true)
        index.refresh([a, b, side])
        index.waitForIndex()

        let greek = index.searchNow("καλημερα")
        check("chat search: a reply found without its accent or capital", greek.count == 1 && greek.first?.itemId == reply.id && greek.first?.fromUser == false, "\(greek)")
        if let h = greek.first {
            let marked = Array(h.snippet)[h.highlight].map(String.init).joined()
            check("chat search: the snippet marks the match", marked == "Καλημέρα", "\(h.snippet) [\(marked)]")
        }
        let asked = index.searchNow("csv PARSER")
        check("chat search: what you sent is found too", asked.first?.fromUser == true && asked.first?.itemId == ask.id && asked.first?.sessionId == a.id, "\(asked)")
        check("chat search: tool output and a subagent's steps are left out", index.searchNow("zanzibar").isEmpty && index.searchNow("quokka").isEmpty, "")
        check("chat search: a side chat is found by what was said in it, not by what it took over from its chat",
              index.searchNow("platypus").first?.sessionId == side.id && index.searchNow("wombat").isEmpty && side.asked == "Which animal?", "\(index.searchNow("platypus"))")
        check("chat search: one letter searches nothing", index.searchNow("a").isEmpty, "")

        // The found message is a transcript row, and find in chat sees it too (Search opens the chat with it).
        let rows = TranscriptRow.rows(a.items.filter { $0.parent == nil })
        check("chat search: the hit is a row of the transcript that find in chat also finds",
              rows.map(\.id).contains(reply.id) && FindInChat.hits(rows, query: "καλημερα") == [reply.id], "")

        // Several messages match: counted once each, the newest one shown.
        let later = TItem(kind: .user, text: "Is the last line kept in the export too?")
        a.items.append(later); a.touch()
        b.items.append(TItem(kind: .assistant, text: "A zebra crossing appeared.")); b.touch()
        index.refresh([a, b])
        index.waitForIndex()
        let lines = index.searchNow("last line")
        check("chat search: counts the messages that match and shows the newest", lines.first?.count == 3 && lines.first?.itemId == later.id, "\(lines)")
        check("chat search: a chat that changed is read again", index.searchNow("zebra").first?.sessionId == b.id, "")
        index.refresh([a])
        index.waitForIndex()
        check("chat search: a deleted chat is dropped", index.searchNow("zebra").isEmpty && index.indexedChats == 1, "")

        let long = String(repeating: "filler words here ", count: 40) + "the needle is in the middle " + String(repeating: "and more after it ", count: 40)
        let (snip, r) = ChatSearch.snippet(long, query: "NEEDLE")
        let mid = Array(snip)[r].map(String.init).joined()
        check("chat search: a long message gives a short line around the match", snip.hasPrefix("…") && snip.hasSuffix("…") && snip.count < 200 && mid == "needle", "\(snip.count) \(mid)")
        check("chat search: snippets are one line", !ChatSearch.snippet("first\n\nsecond line has it", query: "it").0.contains("\n"), "")

        // Opening a hit: the chat opens at that message, then find in chat opens on the text (also when it is open).
        let m = AppModel.shared
        let was = m.selection
        let s = m.sessions.create(provider: .claude, cwd: "/tmp", title: "Found (units)")
        s.items = [ask, reply]
        let tick = FindBus.shared.openTick
        m.openFound(s.id, row: reply.id, query: "keeps the last")
        let opened = m.selection == .session(s.id) && ScrollMemory.top[s.id] == reply.id && ScrollMemory.reading.contains(s.id)
        let first = ChatFilesTests.eventually { FindBus.shared.openTick == tick &+ 1 }
        m.openFound(s.id, row: ask.id, query: "CSV parser")
        let second = ChatFilesTests.eventually { FindBus.shared.openTick == tick &+ 2 }
        check("chat search: opens the chat at the found message with find in chat on the text, again when it is open",
              opened && first && second, "opened \(opened), first \(first), second \(second)")
        FindBus.shared.pendingQuery = nil
        m.selection = was
        m.sessions.delete(s)
    }

    /// 120 chats of 1,500 messages each: the main thread's part stays small and a search answers quickly.
    static func speedChecks(_ check: (String, Bool, String) -> Void) {
        let words = ["deploy", "parser", "sidebar", "release", "account", "limit", "session", "window", "Ελλάδα", "build",
                     "token", "search", "index", "thread", "agent", "review", "screen", "button", "folder", "change"]
        var rng = SystemRandomNumberGenerator()
        var chats: [AgentSession] = []
        for c in 0..<120 {
            var items: [TItem] = []
            items.reserveCapacity(1500)
            for i in 0..<1500 {
                var line = ""
                for _ in 0..<(30 + Int(rng.next() % 40)) { line += words[Int(rng.next() % UInt64(words.count))] + " " }
                if c == 77 && i == 1234 { line += "the unmistakable flamingo marker" }
                items.append(TItem(kind: i % 2 == 0 ? .user : .assistant, text: line))
            }
            chats.append(chat("Chat \(c)", items))
        }
        let index = ChatSearch()
        let t0 = CACurrentMediaTime()
        index.refresh(chats)
        let main = (CACurrentMediaTime() - t0) * 1000
        index.waitForIndex()
        let build = (CACurrentMediaTime() - t0) * 1000
        let t1 = CACurrentMediaTime()
        let rare = index.searchNow("flamingo marker")
        let rareMs = (CACurrentMediaTime() - t1) * 1000
        let t2 = CACurrentMediaTime()
        let common = index.searchNow("ελλαδα")
        let commonMs = (CACurrentMediaTime() - t2) * 1000
        // A save while one chat streams reads only that chat again.
        chats[3].items.append(TItem(kind: .assistant, text: "streamed words")); chats[3].touch()
        let t3 = CACurrentMediaTime()
        index.refresh(chats)
        let again = (CACurrentMediaTime() - t3) * 1000
        index.waitForIndex()
        let detail = String(format: "main thread %.1f ms, built in %.0f ms, rare word %.1f ms, common word %.1f ms (%d chats), update %.2f ms", main, build, rareMs, commonMs, common.count, again)
        check("chat search: 120 chats x 1,500 messages, the main thread's part under 30 ms", main < 30 && again < 5, detail)
        check("chat search: 120 chats x 1,500 messages, a search under 150 ms", rareMs < 150 && commonMs < 150, detail)
        let hit = rare.first
        check("chat search: finds the one message among 180,000", rare.count == 1 && hit?.sessionId == chats[77].id && hit?.itemId == chats[77].items[1234].id
              && index.searchNow("streamed words").first?.sessionId == chats[3].id, detail)
    }
}
