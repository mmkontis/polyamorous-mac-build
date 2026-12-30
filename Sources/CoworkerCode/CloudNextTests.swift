import Foundation

/// Checks for Send to Cloud with nothing at work, on a chat and on a project (CloudNext.swift), and for what runs in a project
/// (ProjectRuns.swift): `--units`, no machine. `--handofftest next` is one real message to a throwaway machine and back.
extension CloudTests {
    static func nextUnits(_ check: (String, Bool, String) -> Void) {
        let cloud = CloudHandoff.shared, model = AppModel.shared, store = model.sessions
        let folder = "/tmp/unit-cloud-next", away = "/tmp/unit-cloud-other"
        for d in [folder, away] { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        let before = Set(model.workspaces.workspaces.map(\.id))
        let w = model.workspaces.add(folder), x = model.workspaces.add(away)
        let one = store.create(provider: .claude, cwd: folder, accountId: "", title: "unit: one")
        let two = store.create(provider: .claude, cwd: folder, accountId: "", title: "unit: two")
        let codex = store.create(provider: .codex, cwd: folder, accountId: "", title: "unit: codex")
        let other = store.create(provider: .claude, cwd: away, accountId: "", title: "unit: other")
        let all = [one, two, codex, other]
        for s in all { s.items = [TItem(kind: .user, text: "Go")] }
        var went: [String] = []
        cloud.goHook = { went.append(String($0.title.dropFirst(6))) }
        defer {
            cloud.goHook = nil
            for id in all.map(\.id) + [w.id, x.id] { cloud.mark(id, false) }
            for s in all { cloud.putForTests(s.id, nil); s.background = 0; s.state = .idle; store.delete(s) }
            for p in [w, x] where !before.contains(p.id) { model.workspaces.remove(p.id) }
        }
        func says(_ list: [MenuEntry]) -> [String] {
            list.compactMap { e -> String? in
                switch e {
                case .item(let t, _, _, let off, _): return off ? "(" + t + ")" : t
                case .submenu(let t, _, _): return t + " >"
                default: return nil
                }
            }
        }
        func inner(_ list: [MenuEntry]) -> [String] { if case .submenu(_, _, let i)? = list.first { return says(i) }; return [] }

        // A chat.
        check("cloud next: a quiet chat can be sent", says(cloud.menu(one)) == ["Send to Cloud"] && !cloud.goesNext(one), "\(says(cloud.menu(one)))")
        cloud.turnBegan(one)
        check("cloud next: one nobody sent stays with its turn", went.isEmpty, "\(went)")
        cloud.mark(one.id, true)
        check("cloud next: picked, its menu takes it back", says(cloud.menu(one)) == ["Keep on This Mac"] && cloud.goesNext(one) && !cloud.goesNext(two), "\(says(cloud.menu(one)))")
        cloud.keepHere(one)
        cloud.turnBegan(one)
        check("cloud next: taken back, it stays", went.isEmpty && says(cloud.menu(one)) == ["Send to Cloud"], "\(went)")
        cloud.mark(one.id, true)
        cloud.turnBegan(two)
        cloud.turnBegan(one)
        cloud.turnBegan(one)
        check("cloud next: it goes with its next turn, once, and no other chat does", went == ["one"] && !cloud.goesNext(one), "\(went)")

        // A project.
        went = []
        check("cloud next: a project has it in both its menus", says(RailProjectButton.entries(w, model)).contains("Send to Cloud")
              && says(WorkspaceHeader.entries(for: w, store: model.workspaces, model: model) {}).contains("Send to Cloud"), "")
        cloud.mark(w.id, true)
        check("cloud next: with nothing at work the next message in it goes, whichever Claude chat that is in", cloud.goesNext(one) && cloud.goesNext(two) && !cloud.goesNext(codex) && !cloud.goesNext(other)
              && says(cloud.menu(w)) == ["Keep on This Mac"], "\(says(cloud.menu(w)))")
        one.quiet = true
        cloud.turnBegan(one)
        one.quiet = false
        cloud.turnBegan(other)
        check("cloud next: not a turn the app runs for itself, nor one in another project", went.isEmpty, "\(went)")
        cloud.turnBegan(two)
        cloud.turnBegan(one)
        check("cloud next: only the first one", went == ["two"] && says(cloud.menu(w)) == ["Send to Cloud"], "\(went)")
        one.state = .running
        two.background = 1
        codex.state = .running
        other.state = .running
        check("cloud next: a project sends all that works in it, Codex stays", cloud.atWork(in: w).map(\.title).sorted() == ["unit: one", "unit: two"], "\(cloud.atWork(in: w).map(\.title))")

        // What runs in it.
        let menu = WorkspaceHeader.entries(for: w, store: model.workspaces, model: model) {}
        check("project runs: its menu begins with how many chats run, whichever agent", says(menu).first == "3 Chats Running >" && says(RailProjectButton.entries(w, model)).first == "3 Chats Running >", "\(says(menu).prefix(2))")
        check("project runs: beside it Stop All, then each by name", inner(menu).first == "Stop All 3" && Set(inner(menu).dropFirst()) == ["unit: one", "unit: two", "unit: codex"], "\(inner(menu))")
        if case .submenu(_, let sign, _)? = menu.first { check("project runs: with a spinner", sign == FloatingMenuRow.spins, sign) }
        check("project runs: its jobs still come right after New Chat", menu.firstIndex { $0.id == "i:New Chat" } == 2, "\(says(menu))")
        // Short, with the rest one step away.
        let short = says(menu), rare = menu.compactMap { e -> [String]? in if case .submenu("Advanced", _, let l) = e { return says(l) } else { return nil } }.first ?? []
        check("project menu: only what is used often, the rest in Advanced", short.filter { !$0.isEmpty } == ["3 Chats Running >", "New Chat", "Send to Cloud", "Icon and Color >", "Show in Finder", "Advanced >", "Archive Project"], "\(short)")
        check("project menu: Advanced holds all the others", rare.filter { !$0.isEmpty } == ["New Employee", "Roadmap", "Set Website", "Rename and Instructions", "New Codex Chat", "New Antigravity Chat", "Link a Linear Project", "Move Up", "Move Down", "All Projects", "Remove from Sidebar"], "\(rare)")
        for s in [two, codex] { s.background = 0; s.state = .idle }
        check("project runs: one is called one", inner(ProjectRuns.entries(w)) == ["Stop", "unit: one"] && says(ProjectRuns.entries(w)) == ["1 Chat Running >"], "\(says(ProjectRuns.entries(w)))")
        one.state = .starting
        ProjectRuns.stop(ProjectRuns.running(in: w))
        check("project runs: Stop ends what runs there and nothing elsewhere", one.state == .idle && other.state == .running && ProjectRuns.entries(w).isEmpty, "\(one.state) \(other.state)")
        for i in 0..<15 { let s = store.create(provider: .claude, cwd: folder, accountId: "", title: "unit: many \(i)"); s.items = [TItem(kind: .user, text: "Go")]; s.state = .running }
        let many = inner(ProjectRuns.entries(w))
        check("project runs: many of them stay one menu long", many.count == ProjectRuns.most + 2 && many.first == "Stop All 15" && many.last == "(3 more)", "\(many)")
        for s in store.sessions where s.title.hasPrefix("unit: many ") { s.state = .idle; store.delete(s) }
    }

    /// `--handofftest next`: a chat nobody has written in yet is marked for the cloud. Its first message goes to a throwaway machine by
    /// itself, and the second one stays here.
    static func nextMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("next: the key", false, ""); return }
        let machine = "cc-next-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-next-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir)
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: repo)
        await model.accounts.refresh()
        do { try await remote.ensure(waitSeconds: 150) } catch { check("next: a machine", false, error.localizedDescription) }
        let s = model.sessions.create(provider: .claude, cwd: repo, title: "Next")
        s.config.model = "haiku"
        let why = await cloud.obstacle(s, next: true)
        check("next: nothing keeps a new chat here", why == nil, why ?? "")
        cloud.mark(s.id, true)
        let t0 = Date()
        await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(30); print('slept')\" 2) Run this shell command: uname -s > where.txt 3) Reply with exactly DONE.")
        while cloud.records[s.id] == nil, s.state.busy || cloud.inCloud(s), Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        check("next: its message goes there by itself", cloud.records[s.id] != nil && s.engine == nil && !cloud.goesNext(s), "\(Int(Date().timeIntervalSince(t0))) s; " + (s.items.last { $0.kind == .note }?.text ?? "-"))
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 400 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 60, approve: true)
        let there = await sh("cat where.txt", in: repo).out.trimmed
        check("next: it was done there and is back", there == "Linux" && s.items.contains { $0.kind == .note && $0.text.hasPrefix("Back on this Mac after the cloud turn") }, "\(Int(Date().timeIntervalSince(t0))) s; \(there)")
        await model.sessions.send(s, "Run this shell command with your Bash tool: uname -s > here.txt, then reply with exactly HERE.")
        await SelfTest.waitIdle(s, seconds: 120, approve: true)
        let here = await sh("cat here.txt", in: repo).out.trimmed
        check("next: the one after it stays here", here == "Darwin" && cloud.records[s.id] == nil, here)
        s.engine?.stop()
        model.sessions.delete(s)
        check("next: the throwaway machine is deleted", await remote.delete(), "")
    }
}
