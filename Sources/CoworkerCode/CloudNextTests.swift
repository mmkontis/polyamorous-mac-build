import AppKit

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
            for id in all.map(\.id) + [w.id, x.id] { cloud.mark(id, false); cloud.stay(id, false) }
            cloud.asking = []; cloud.hereOnce = []; cloud.here = []; cloud.rounds = [:]; cloud.leaving = []; cloud.off = []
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
        check("cloud next: a quiet chat can be sent", says(cloud.menu(one)) == ["Send to Cloud"] && !cloud.goesNext(one) && cloud.place(one) == .mac, "\(says(cloud.menu(one)))")
        cloud.turnBegan(one)
        check("cloud next: one nobody sent stays with its turn", went.isEmpty, "\(went)")
        cloud.mark(one.id, true)
        check("cloud next: picked, its menu takes it back", says(cloud.menu(one)) == ["Bring to This Mac"] && cloud.goesNext(one) && !cloud.goesNext(two) && cloud.place(one) == .next, "\(says(cloud.menu(one)))")
        cloud.keepHere(one)
        cloud.turnBegan(one)
        check("cloud next: taken back, it stays", went.isEmpty && says(cloud.menu(one)) == ["Send to Cloud"], "\(went)")
        cloud.mark(one.id, true)
        cloud.turnBegan(two)
        cloud.turnBegan(one)
        cloud.turnBegan(one)
        check("cloud next: every turn of it goes, and no other chat does", went == ["one", "one"] && cloud.goesNext(one), "\(went)")
        cloud.hereOnce.insert(one.id)
        cloud.turnBegan(one)
        cloud.turnBegan(one)
        check("cloud next: what came back in the middle ends that turn here, and the one after goes", went == ["one", "one", "one"], "\(went)")
        cloud.keepHere(one)

        // The button on its top line.
        cloud.asking.insert(one.id)
        check("cloud button: it says that the machine is being made ready", cloud.place(one) == .readying && says(cloud.menu(one)) == ["Cancel Move to Cloud"], "\(says(cloud.menu(one)))")
        cloud.turnBegan(one)
        cloud.asking.remove(one.id)
        cloud.putForTests(one.id, CloudHandoff.Record(session: one.id, sid: "s", machine: "m", epoch: 1, cwd: folder, transcript: "/tmp/none.jsonl", git: nil, started: Date()))
        check("cloud button: there it brings the chat back", cloud.place(one) == .cloud && cloud.place(codex) == nil, "")
        cloud.putForTests(one.id, nil)
        let places = CloudHandoff.Place.allCases
        check("cloud button: every sign it shows is there, each its own", Set(places.map(CloudButton.symbol)).count == places.count && places.allSatisfy { NSImage(systemSymbolName: CloudButton.symbol($0), accessibilityDescription: nil) != nil }, "")
        check("cloud button: a right-click has the whole project too", says(CloudButton.menu(one)) == ["Send to Cloud", "Send All Chats to Cloud"], "\(says(CloudButton.menu(one)))")

        // Taken back on its way: at once, and nothing goes on by itself.
        cloud.mark(one.id, true)
        let first = cloud.begin([one, two]), second = cloud.begin([two])
        one.banner = "Copying to the cloud"
        cloud.keepHere(one)
        check("cloud off: taken back while the machine is made ready, it stays at once", !cloud.goesNext(one) && cloud.place(one) == .mac && one.banner == nil && !cloud.wants(one, first), "\(cloud.place(one).map { "\($0)" } ?? "-")")
        check("cloud off: a pick ends with those that still want to go", cloud.end([one, two], first).isEmpty && cloud.asking == [two.id] && cloud.end([two], second).map(\.id) == [two.id] && cloud.asking.isEmpty, "")
        cloud.leaving.insert(one.id)
        check("cloud off: stopped here to go it is on its way", cloud.place(one) == .cloud, "")
        cloud.recall(one)
        check("cloud off: and one click turns it round", cloud.off == [one.id] && cloud.place(one) == .back && says(cloud.menu(one)).first == "(Coming Back to This Mac…)", "\(says(cloud.menu(one)))")
        cloud.leaving = []; cloud.off = []
        cloud.putForTests(one.id, CloudHandoff.Record(session: one.id, sid: "s", machine: "m", epoch: 1, cwd: folder, transcript: "/tmp/none.jsonl", git: nil, started: Date(), recalled: true))
        check("cloud off: brought back, it says that it comes", cloud.place(one) == .back, "")
        cloud.putForTests(one.id, nil)

        // A new chat: nothing to move until its agent has begun.
        one.state = .running
        cloud.mark(one.id, true)
        cloud.send([one], picked: one)
        check("cloud new: sent before its agent has begun it waits for that, without a complaint", CloudHandoff.notBegun(one) && cloud.asking.isEmpty && cloud.place(one) == .next && one.items.count == 1, "\(one.items.map(\.text))")
        went = []
        cloud.turnBegan(one)
        check("cloud new: and goes as its turn begins", went == ["one"], "\(went)")
        went = []
        one.state = .idle
        cloud.keepHere(one)

        ProjectCloudTests.unitChecks(check, w, one, two, other)
        talkUnits(check, one, w.id)
        sendUnits(check, one)

        // The word under the text box, and its menu.
        check("cloud place: a chat that runs here says nothing, one that goes there or is there does", places.map { CloudPlace.word($0) } == [nil, "Moving to cloud", "Cloud", "This Mac, then cloud", "Cloud", "Coming back"], "\(places.map { CloudPlace.word($0) ?? "-" })")
        check("cloud place: the menu's row takes it to this Mac, and can't be pressed twice", places.map { CloudPlace.bring($0).title } == ["Bring to this Mac", "Stay on this Mac", "Bring to this Mac", "Stay on this Mac", "Bring to this Mac", "Coming to this Mac…"]
              && places.filter { !CloudPlace.bring($0).on } == [.back], "\(places.map { CloudPlace.bring($0).title })")
        check("cloud place: over the text box stands only how far it is and what is wrong", CloudPlace.news(.readying, "Copying to the cloud: 1 of 2 MB") == "Copying to the cloud: 1 of 2 MB"
              && CloudPlace.news(.cloud, "In the cloud; can't reach the machine") != nil && CloudPlace.news(.cloud, "Working in the cloud (Agents VPS). It comes back.") == nil
              && CloudPlace.news(.readying, CloudHandoff.preparing) == nil && CloudPlace.news(.next, "x") == nil && CloudPlace.news(.cloud, nil) == nil, "")

        let name = "unit-test-secret"
        SecretStore.set(name, "one")
        let set = SecretStore.get(name) == "one" && SecretStore.has(name) && SecretStore.quietly(name).value == "one"
        let there = Shell.runSync("/usr/bin/security", ["find-generic-password", "-s", SecretStore.service, "-a", name], env: [:], cwd: nil, timeout: 10).ok
        SecretStore.delete(name)
        check("secrets: a test keeps what it sets to itself, the Keychain never sees it", set && !there && SecretStore.get(name) == nil && !SecretStore.has(name), "\(set) \(there)")

        check("cloud button: refused for its starts of this hour it goes by itself later, not when the day is used up", CloudHandoff.opensSoon("the cloud machine didn't start: Agents VPS: Machines for this account started 6 times in the last hour, the limit.")
              && !CloudHandoff.opensSoon("the cloud machine didn't start: Agents VPS: Machines for this account were awake 240 minutes today, the daily limit. It resets at midnight UTC."), "")

        // What goes on by itself.
        one.engineId = "e"
        check("cloud go on: a quiet chat with something left goes on, a new one waits for its message", CloudHandoff.isOpen(one) && !CloudHandoff.isOpen(two), "")
        one.goal = Goal(text: "x", state: .reached)
        check("cloud go on: not one that is done", !CloudHandoff.isOpen(one), "")
        one.goal = Goal(text: "x", state: .blocked)
        check("cloud go on: nor one that needs you", !CloudHandoff.isOpen(one), "")
        one.goal = nil
        check("cloud go on: it is told to go on without asking, in words that never show in the chat", CloudHandoff.onPrompt.contains("without asking first") && ChatRecovery.Builder.others.contains { CloudHandoff.onPrompt.hasPrefix($0) }
              && !CloudHandoff.onPrompt.contains { "\u{2013}\u{2014}".contains($0) }, "")

        // A project.
        went = []
        check("cloud next: a project has it in both its menus", says(RailProjectButton.entries(w, model)).contains("Send All Chats to Cloud")
              && says(WorkspaceHeader.entries(for: w, store: model.workspaces, model: model) {}).contains("Send All Chats to Cloud"), "")
        cloud.mark(w.id, true)
        check("cloud next: a project's chats all go, whichever Claude chat it is", cloud.goesNext(one) && cloud.goesNext(two) && !cloud.goesNext(codex) && !cloud.goesNext(other)
              && says(cloud.menu(w)) == ["Keep on This Mac"], "\(says(cloud.menu(w)))")
        one.quiet = true
        cloud.turnBegan(one)
        one.quiet = false
        cloud.turnBegan(other)
        check("cloud next: not a turn the app runs for itself, nor one in another project", went.isEmpty, "\(went)")
        cloud.turnBegan(two)
        cloud.turnBegan(one)
        check("cloud next: each of them, each time", went == ["two", "one"] && cloud.goesNext(two), "\(went)")
        cloud.keepHere(one)
        cloud.turnBegan(one)
        check("cloud next: one that you keep here stays, the others go on going", went == ["two", "one"] && !cloud.goesNext(one) && cloud.goesNext(two) && cloud.place(one) == .mac, "\(went)")
        one.wasInterrupted = true
        two.wasInterrupted = true
        two.engineId = "e"
        check("cloud next: a project takes what stands still and isn't done, too", Set(cloud.standing(in: w).map(\.title)) == ["unit: one", "unit: two"], "\(cloud.standing(in: w).map(\.title))")
        (one.wasInterrupted, two.wasInterrupted) = (false, false)
        (one.engineId, two.engineId) = (nil, nil)
        check("cloud next: and leaves alone what is done", cloud.standing(in: w).isEmpty, "")
        cloud.putForTests(two.id, CloudHandoff.Record(session: two.id, sid: "s", machine: "m", epoch: 1, cwd: folder, transcript: "/tmp/none.jsonl", git: nil, started: Date()))
        check("cloud next: with one there the project can bring all back", says(cloud.menu(w)) == ["Bring All Back to This Mac"], "\(says(cloud.menu(w)))")
        cloud.putForTests(two.id, nil)
        cloud.keepHere(w)
        check("cloud next: kept here, nothing of it is left", !cloud.goesNext(two) && !cloud.stays.contains(one.id) && says(cloud.menu(w)) == ["Send All Chats to Cloud"], "")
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
        check("project menu: only what is used often, the rest in Advanced", short.filter { !$0.isEmpty } == ["3 Chats Running >", "New Chat", "Send All Chats to Cloud", "Cloud Machine >", "Icon and Color >", "Show in Finder", "Advanced >", "Archive Project"], "\(short)")
        check("project menu: Advanced holds all the others", rare.filter { !$0.isEmpty } == ["New Employee", "Roadmap", "Set Website", "Rename and Instructions", "Cloud Keys", "New Codex Chat", "New Antigravity Chat", "Link a Linear Project", "Move Up", "Move Down", "All Projects", "Remove from Sidebar"], "\(rare)")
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

    /// `--handofftest next`: a chat nobody has written in yet is marked for the cloud. Its messages go to a throwaway machine by
    /// themselves, each of them, until it is kept here.
    static func nextMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("next: the key", false, ""); return }
        let machine = "cc-next-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-next-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir)
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && printf '.env\\n.env.cloud\\n' > .gitignore && git add . && git commit -qm init && printf 'UNIT_KEY=wide\\nUNIT_OTHER=other\\nUNIT_NEVER=never\\n' > .env && printf 'UNIT_KEY=narrow\\nUNIT_OTHER\\n' > .env.cloud", in: repo)
        await model.accounts.refresh()
        do { try await remote.ensure(waitSeconds: 150) } catch { check("next: a machine", false, error.localizedDescription) }
        let s = model.sessions.create(provider: .claude, cwd: repo, title: "Next")
        s.config.model = "haiku"
        let why = await cloud.obstacle(s, next: true)
        check("next: nothing keeps a new chat here", why == nil, why ?? "")
        let t0 = Date()
        // Send to Cloud in the moment after its first message, before its agent has begun.
        var early = false
        Task { while !s.state.busy, Date().timeIntervalSince(t0) < 30 { try? await Task.sleep(nanoseconds: 5_000_000) }; early = CloudHandoff.notBegun(s); cloud.pick(s) }
        await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(30); print('slept')\" 2) Run this shell command: (uname -s; echo $UNIT_KEY $UNIT_OTHER ${UNIT_NEVER:-none}; ls -a | grep -c '^.env') > where.txt 3) Reply with exactly DONE.")
        while cloud.records[s.id] == nil, s.state.busy || cloud.inCloud(s), Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        check("next: sent before its agent had begun, nothing complains", early && !s.items.contains { $0.kind == .note && $0.text.hasPrefix("Can't move") }, "\(early)")
        check("next: its message goes there by itself", cloud.records[s.id] != nil && s.engine == nil && cloud.goesNext(s), "\(Int(Date().timeIntervalSince(t0))) s; " + (s.items.last { $0.kind == .note }?.text ?? "-"))
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 400 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 60, approve: true)
        let there = await sh("cat where.txt", in: repo).out.trimmed
        check("next: the project's keys were there, only those it names, and no file with them", there.split(separator: "\n").dropFirst().map(String.init) == ["narrow other none", "0"], there)
        check("next: it was done there and is back", there.hasPrefix("Linux") && s.items.contains { $0.kind == .note && $0.text.hasPrefix("Back on this Mac after the cloud turn") }, "\(Int(Date().timeIntervalSince(t0))) s; \(there)")
        // The next one goes as well, and is brought back in the middle of its command.
        let t1 = Date()
        await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: uname -s > first.txt; sleep 45 2) Run this shell command: uname -s > second.txt 3) Reply with exactly BOTH.")
        func sleeps() -> Bool { cloud.records[s.id] != nil && s.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains("sleep 45") && $0.status == "running" } }
        while !sleeps(), Date().timeIntervalSince(t1) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        check("next: its second message goes there too", cloud.records[s.id] != nil, "\(Int(Date().timeIntervalSince(t1))) s")
        cloud.recall(s)
        while cloud.inCloud(s), Date().timeIntervalSince(t1) < 240 { try? await Task.sleep(nanoseconds: 300_000_000) }
        await SelfTest.waitIdle(s, seconds: 150, approve: true)
        let both = await sh("cat second.txt", in: repo).out.trimmed
        check("next: brought back, it ends its turn here by itself", both == "Darwin" && s.items.contains { $0.kind == .note && $0.text.contains("you brought it back") }, "\(Int(Date().timeIntervalSince(t1))) s; \(both)")
        await model.sessions.send(s, "Run this shell command with your Bash tool: uname -s > here.txt, then reply with exactly HERE.")
        await SelfTest.waitIdle(s, seconds: 120, approve: true)
        let here = await sh("cat here.txt", in: repo).out.trimmed
        check("next: and what you write then stays here", here == "Darwin" && cloud.records[s.id] == nil, here)
        s.engine?.stop()
        model.sessions.delete(s)
        check("next: the throwaway machine is deleted", await remote.delete(), "")
    }

    /// `--handofftest project`: Send All Chats to Cloud on a project with one chat at work, one that was cut off, one that is done and one
    /// begun later. The first two go at once, the others with their next message. A chat of another project stays.
    static func projectMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("project: the key", false, ""); return }
        let machine = "cc-project-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        func folder(_ name: String) async -> String {
            let d = fm.temporaryDirectory.appendingPathComponent("cc-\(name)-" + String(UUID().uuidString.prefix(6))).path
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            let r = Git.realPath(d)
            _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: r)
            return r
        }
        let repo = await folder("project"), away = await folder("elsewhere")
        defer { for d in [repo, away] { try? fm.removeItem(atPath: d) } }
        await model.accounts.refresh()
        // Whose account has room: one at its limit answers after a minute, from the next.
        await model.usage.refreshAll()
        let w = model.workspaces.add(repo), x = model.workspaces.add(away)
        func chat(_ title: String, _ cwd: String) -> AgentSession {
            let s = model.sessions.create(provider: .claude, cwd: cwd, title: title)
            s.config.model = "haiku"
            s.persistent = false
            return s
        }
        func wait(_ seconds: Double, _ done: () -> Bool) async -> Int {
            let t = Date()
            while !done(), Date().timeIntervalSince(t) < seconds { try? await Task.sleep(nanoseconds: 200_000_000) }
            return Int(Date().timeIntervalSince(t))
        }
        func note(_ s: AgentSession) -> String { s.items.last { $0.kind == .note }?.text ?? "-" }
        let work = chat("Work", repo), cut = chat("Cut", repo), done = chat("Done", repo), other = chat("Elsewhere", away)
        let long = "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(60); print('slept')\" 2) Run this shell command: uname -s > "
        func sleeps(_ s: AgentSession) -> Bool { s.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains("time.sleep(") && $0.status == "running" } }
        // One is done, one is cut off in the middle of its command, as when the app closes.
        async let a: Void = model.sessions.send(cut, long.replacingOccurrences(of: "sleep(60)", with: "sleep(15)") + "cut.txt 3) Reply with exactly CUT.")
        async let b: Void = model.sessions.send(done, "Reply with exactly DONE.")
        _ = await (a, b)
        _ = await wait(60) { sleeps(cut) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        model.sessions.retireEngine(cut, hard: true)
        cut.state = .idle
        cut.wasInterrupted = true
        await SelfTest.waitIdle(done, seconds: 120, approve: true)
        await model.sessions.send(other, long + "other.txt 3) Reply with exactly OTHER.")
        await model.sessions.send(work, long + "work.txt 3) Reply with exactly WORKED.")
        let begun = await wait(150) { sleeps(work) && other.state.busy }
        check("project: one at work, one cut off, one done, and one elsewhere", cloud.atWork(in: w).map(\.title) == ["Work"] && cloud.standing(in: w).map(\.title) == ["Cut"] && other.state.busy,
              "\(begun) s; \(cloud.atWork(in: w).map(\.title)) \(cloud.standing(in: w).map(\.title)) \(other.state)")
        guard cloud.atWork(in: w).map(\.title) == ["Work"] else {
            for s in [work, other] { SelfTest.dump(s, s.title); s.engine?.stop() }
            _ = await remote.delete()
            return
        }
        // The click: the row of the project's own menu.
        var said = false
        for case .item(let title, _, _, _, let act) in cloud.menu(w) where title == "Send All Chats to Cloud" { said = true; act() }
        let t = await wait(150) { cloud.records[work.id] != nil && cloud.records[cut.id] != nil }
        check("project: one click takes the one at work and the one that was cut off", said && cloud.records[work.id] != nil && cloud.records[cut.id] != nil, "\(t) s; \(note(work).clipped(60)) / \(note(cut).clipped(60))")
        check("project: the done one and the one elsewhere are left alone", cloud.records[done.id] == nil && !done.state.busy && !cloud.inCloud(other) && !cloud.goesNext(other), "")
        // Meanwhile a new chat begins there, and the done one gets a message.
        let new = chat("New", repo)
        await model.sessions.send(new, long.replacingOccurrences(of: "sleep(60)", with: "sleep(20)") + "new.txt 3) Reply with exactly NEW.")
        await model.sessions.send(done, long.replacingOccurrences(of: "sleep(60)", with: "sleep(20)") + "done.txt 3) Reply with exactly AGAIN.")
        let n = await wait(180) { cloud.records[new.id] != nil && cloud.records[done.id] != nil }
        check("project: a new chat and the done one go with their next message", cloud.records[new.id] != nil && cloud.records[done.id] != nil, "\(n) s; \(note(new).clipped(60)) / \(note(done).clipped(60))")
        let all = [work, cut, done, new]
        let back = await wait(400) { !all.contains { cloud.inCloud($0) } }
        for s in all + [other] { await SelfTest.waitIdle(s, seconds: 120, approve: true) }
        let made = await sh("for f in work cut done new; do echo $f $(cat $f.txt); done", in: repo).out, there = await sh("cat other.txt", in: away).out.trimmed
        check("project: all four worked there, and their files are back here", made == "work Linux\ncut Linux\ndone Linux\nnew Linux\n", "\(back) s; \(made)")
        check("project: the one elsewhere worked on this Mac", there == "Darwin", there)
        if there != "Darwin" { SelfTest.dump(other, "elsewhere") }
        if made.contains("cut\n") { SelfTest.dump(cut, "cut off") }
        cloud.keepHere(w)
        await model.sessions.send(done, "Run this shell command with your Bash tool: uname -s > kept.txt, then reply with exactly KEPT.")
        await SelfTest.waitIdle(done, seconds: 120, approve: true)
        let kept = await sh("cat kept.txt", in: repo).out.trimmed
        check("project: kept on this Mac, the next message stays here", kept == "Darwin", kept)
        for s in all + [other] { s.engine?.stop(); model.sessions.delete(s) }
        for p in [w, x] { model.workspaces.remove(p.id) }
        check("project: the throwaway machine is deleted", await remote.delete(), "")
    }
}
