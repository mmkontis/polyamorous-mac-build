import Foundation

/// Checks of the arrow under a message of yours (WorkAside.swift): --units with an agent of paper, `--workaside-test` with real ones,
/// and its clicks in --slim-test.
@MainActor
enum WorkAsideTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let model = AppModel.shared, store = model.sessions, picked = model.selection
        var made: [AgentSession] = [], named: [AgentSession] = []
        SessionNamer.hook = { named.append($0) }
        defer { SessionNamer.hook = nil; model.selection = picked; for s in made where store.session(s.id) != nil { store.delete(s) } }
        func row(_ k: TItem.Kind, _ text: String = "", _ meta: [String: String] = [:], ago: Double) -> TItem { var i = TItem(kind: k, text: text); i.meta = meta; i.at = Date().addingTimeInterval(-ago); return i }
        /// Two turns that are over, and one at work with a message it took along.
        func chat(_ p: Provider = .claude) -> (AgentSession, GoalTests.Paper) {
            let s = store.create(provider: p, cwd: "/tmp", title: "unit: Invoices"), e = GoalTests.Paper()
            made.append(s)
            (s.titleBy, s.engineId, s.engine) = ("ai", "conversation-1", e)
            s.items = [row(.user, "Read the invoices", ago: 90), row(.assistant, "Read.", ["uuid": "u1"], ago: 80), row(.result, "", ["turn": "t1"], ago: 80),
                       row(.user, "Add them up", ago: 60), row(.assistant, "It is 214.", ["uuid": "u2"], ago: 50), row(.result, "", ["turn": "t2"], ago: 50),
                       row(.user, "Now send them all", ["msg": "m3"], ago: 30), row(.assistant, "Sending the first.", ["uuid": "u3"], ago: 20), row(.user, "The Greek ones too", ["read": "1"], ago: 10)]
            var t = row(.tool, "", ago: 5); (t.toolName, t.status) = ("Bash", "running"); s.items.append(t)
            s.state = .running
            return (s, e)
        }

        let (s, e) = chat(), tool = s.items.last!.id
        let old = store.create(provider: .claude, parent: s, kind: .sub, title: "unit: earlier sub-chat"), agents = store.create(provider: .claude, parent: s, kind: .sub, title: "unit: its agent's")
        agents.startedByAgent = true
        s.pinnedAt = Date(); s.goal = Goal(text: "All are sent"); s.upNext = [QueuedMessage(text: "Then archive them", images: [])]
        DraftStore.shared.set(s.id, text: "half a sente", quotes: [], images: [])
        model.selection = .session(s.id)
        let count = s.items.count
        guard let main = store.moveWorkAside(s) else { return check("aside: the work on the newest message moves", false, "\(store.canMoveWork(s))") }
        made.append(main)
        func own(_ s: AgentSession) -> [String] { s.items.filter { $0.meta["inherited"] != "1" && $0.kind == .user }.map(\.text) }
        check("aside: the work goes on: the same agent, still at work, with its running command, goal and queue", s.engine as? GoalTests.Paper === e && s.state == .running && e.sent.isEmpty && s.engineId == "conversation-1"
              && s.items.last?.id == tool && s.items.last?.status == "running" && s.goal?.text == "All are sent" && s.upNext.count == 1, "\(s.state)")
        check("aside: it stands under the chat that took its place, as a sub-chat with that work's messages", s.parentId == main.id && s.kind == .sub && store.children(of: main).contains { $0 === s } && own(s) == ["Now send them all", "The Greek ones too"]
              && s.items.count == count + 1 && s.pinnedAt == nil && s.title == "Now send them all" && named.last === s, "\(own(s)) \(s.title)")
        check("aside: the main chat is free, with all that came before and nothing of the work", !main.state.busy && main.engine == nil && main.title == "unit: Invoices" && main.parentId == nil && main.kind == .root && main.pinnedAt != nil && main.goal == nil && main.upNext.isEmpty
              && own(main) == ["Read the invoices", "Add them up"] && !main.items.contains { $0.meta["inherited"] == "1" }, "\(own(main)) \(main.title)")
        check("aside: it goes on from before the work's first message", main.forkFrom == "conversation-1" && main.resumeAt == "u2" && main.engineId == nil && main.recap == nil, "\(main.forkFrom ?? "-") \(main.resumeAt ?? "-")")
        check("aside: with a card for the work, and it hears of it with the next message", main.items.last.flatMap(SubSessionLink.noted) == s.id && Beside.news(main)?.contains("The Greek ones too") == true, "")
        check("aside: you are in it, with the words you were typing", model.selection == .session(main.id) && DraftStore.shared.get(main.id)?.text == "half a sente", "")
        check("aside: other sub-chats stay under it, what the working agent started stays with that", old.parentId == main.id && agents.parentId == s.id, "")
        check("aside: the agent hears of it with the next message", s.movedNote == SessionStore.asideNote, "")
        // Saved and read again, it is still so.
        let kept = AgentSession(record: s.record(rows: true)), keptMain = AgentSession(record: main.record(rows: true))
        check("aside: and after a restart", kept.parentId == main.id && kept.kind == .sub && keptMain.forkFrom == "conversation-1" && keptMain.resumeAt == "u2" && keptMain.parentId == nil, "")
        check("aside: once more, from a sub-chat", store.moveWorkAside(s).map { made.append($0); return $0.parentId == main.id && $0.kind == .sub && s.parentId == $0.id && $0.forkFrom == "conversation-1" } == true, "")

        // Its first message: nothing came before.
        let (f, _) = chat(); f.items = [row(.user, "Write the letter", ago: 5)]; f.engineId = nil
        if let m = store.moveWorkAside(f) {
            made.append(m)
            check("aside: with nothing before it the main chat is a new one, and the work keeps its name", m.forkFrom == nil && m.recap == nil && m.isUnnamed && f.title == "unit: Invoices" && f.parentId == m.id && store.session(m.id) != nil && !m.isDraft, "\(m.title) \(f.title)")
        } else { check("aside: a first message moves too", false, "") }
        // Codex goes back by turns; a conversation that can't be cut there goes along in words.
        let (c, _) = chat(.codex)
        if let m = store.moveWorkAside(c) { made.append(m); check("aside: Codex goes on after the last whole turn", m.forkFrom == "conversation-1" && m.forkTurn == "t2" && m.resumeAt == nil, "\(m.forkTurn ?? "-")") }
        let (d, _) = chat(.codex); for i in d.items.indices { d.items[i].meta["turn"] = nil }
        if let m = store.moveWorkAside(d) { made.append(m); check("aside: with no point to go back to it knows it in words, without the work", m.forkFrom == nil && m.recap?.contains("214") == true && m.recap?.contains("send them all") == false, "\(m.recap ?? "-")") }

        // Who keeps its place.
        let (a, _) = chat(); a.state = .idle
        let (g, _) = chat(); g.startedByAgent = true
        let (o, _) = chat(); o.side = true
        check("aside: not a chat at rest, a side chat, or one an agent waits for", [a, g, o].allSatisfy { !store.canMoveWork($0) && store.moveWorkAside($0) == nil }, "")
        check("aside: which messages it works on", { let (w, _) = chat(); return w.items.filter { $0.kind == .user }.map { store.atWork(w, on: $0) } == [false, false, true, true] }(), "")

        // One it hasn't read yet: the arrow beside its ×. With no account no agent starts for the sub-chat.
        let saved = model.accounts.setForTests([])
        func waits(cancelled: Bool) -> (AgentSession, String) {
            let (q, _) = chat(), cli = ClaudeEngine(session: q)
            var asked = "nothing"
            q.engine = cli
            cli.attachForTests { [weak cli] m in
                guard let r = m.d("request"), r.s("subtype") == "cancel_async_message" else { return }
                asked = r.s("message_uuid") ?? "-"
                cli?.replay(JSONText.encode(["type": "control_response", "response": ["subtype": "success", "request_id": m.s("request_id") ?? "", "response": ["cancelled": cancelled] as JSON] as JSON]))
            }
            q.items += [row(.user, "Is the shop open today?", ["msg": "w1", "queued": "1"], ago: 3), row(.user, "Draw the logo", ["msg": "w2", "queued": "1", "images": "/tmp/logo.png"], ago: 2)]
            model.selection = .session(q.id)
            var ok = !cancelled
            ChatFilesTests.wait { ok = await store.takeAside(q, q.items.last!) }
            made += store.children(of: q)
            return (q, "\(asked) \(ok)")
        }
        let (q, did) = waits(cancelled: true), kids = store.children(of: q), kid = kids.first
        let asks: [String] = (kid?.items ?? []).filter { $0.kind == .user }.map(\.text), pictures: [String] = kid?.items.last { $0.kind == .user }.map(Attachments.paths) ?? []
        let left: [String] = q.items.filter { $0.kind == .user && $0.meta["queued"] == "1" }.map(\.text)
        check("aside: a message it hasn't read starts a sub-chat, with its picture", did == "w2 true" && kids.count == 1 && kid?.kind == .sub && kid?.side == false && pictures == ["/tmp/logo.png"], "\(did) \(kids.count) \(pictures)")
        check("aside: which knows the conversation, and not what else waits", asks == ["Read the invoices", "Add them up", "Now send them all", "The Greek ones too", "Draw the logo"], "\(asks)")
        check("aside: it waits in the chat no more, the other one does", left == ["Is the shop open today?"] && !q.items.contains { $0.text == "Draw the logo" }, "\(left)")
        check("aside: the chat works on with a card for it, and you stay there", q.state == .running && kid != nil && q.items.last.flatMap(SubSessionLink.noted) == kid?.id && model.selection == .session(q.id), "\(q.state)")
        let (read, late) = waits(cancelled: false), mark = read.items.last?.meta ?? [:]
        check("aside: one it has read meanwhile stays, and starts nothing", late == "w2 false" && store.children(of: read).isEmpty && mark["read"] == "1" && mark["queued"] == nil, "\(late) \(mark)")
        model.accounts.restoreForTests(saved)

        // An earlier message.
        let (h, _) = chat(), n = h.items.count
        if let k = store.forkAfter(h, h.items[3]) {
            made.append(k)
            check("aside: an earlier message forks with its answer, and nothing leaves the chat", h.items.count == n && h.state == .running && k.parentId == h.id && k.kind == .sub && k.forkFrom == "conversation-1" && k.resumeAt == "u2" && k.title == "Add them up"
                  && k.items.filter { $0.kind == .user }.map(\.text) == ["Read the invoices", "Add them up"] && model.selection == .session(k.id) && !k.state.busy, "\(k.items.map(\.text)) \(k.resumeAt ?? "-")")
        } else { check("aside: an earlier message forks", false, "") }
        if let k = store.forkAfter(h, h.items[0]) { made.append(k); check("aside: the first one too", k.resumeAt == "u1" && k.items.contains { $0.text == "Read." } && !k.items.contains { $0.text == "Add them up" }, "\(k.resumeAt ?? "-")") }
    }

    /// `--workaside-test`: real agents (SIDE_PROVIDERS, else Claude and Codex). The work moves while a command of it runs.
    static func real() async {
        let model = AppModel.shared, store = model.sessions
        await model.accounts.refresh()
        await model.usage.refreshAll()
        func words(_ s: AgentSession) -> String { s.items.last { $0.kind == .assistant && $0.meta["inherited"] != "1" }?.text.uppercased() ?? "" }
        func row(_ name: String, _ ok: Bool, _ detail: String) { SelfTest.log("\(ok ? "PASS" : "FAIL")  \(name): \(detail)") }
        let ps = (ProcessInfo.processInfo.environment["SIDE_PROVIDERS"] ?? "claude,codex").split(separator: ",").compactMap { Provider(rawValue: String($0)) }
        await withTaskGroup(of: Void.self) { group in
            for p in ps { group.addTask { @MainActor in
                let dir = NSTemporaryDirectory() + "cc-aside-" + String(UUID().uuidString.prefix(6))
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                // ASIDE_ACCOUNT=<its address or name>: one with room, where the app doesn't know yet which are at their limit.
                let free = model.accounts.accounts(for: p).first { $0.label == ProcessInfo.processInfo.environment["ASIDE_ACCOUNT"] }
                let s = store.create(provider: p, cwd: dir, accountId: free?.id ?? "", title: "Work aside · \(p.short)")
                if p == .claude { s.config.model = ModelCatalog.sonnet }
                s.config.effort = "low"
                await store.send(s, "Remember the word PLUM. Reply with OK only.")
                await SelfTest.waitIdle(s, seconds: 120)
                // An account at its limit: the message goes out again on another one.
                let first = Date().addingTimeInterval(90)
                while Date() < first, s.state.busy || !words(s).contains("OK") { try? await Task.sleep(nanoseconds: 300_000_000) }
                await store.send(s, "The second word is KIWI. Now run this exact shell command in the foreground, not in the background, and wait for it: sleep 25 && echo ready > done.txt . Then reply with the words FINISHED KIWI only.")
                let until = Date().addingTimeInterval(60)
                while Date() < until, !s.items.contains(where: { $0.kind == .tool && $0.status == "running" }) { try? await Task.sleep(nanoseconds: 200_000_000) }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let pid = s.engine?.pid, ran = s.items.contains { $0.kind == .tool && $0.status == "running" }
                guard let main = store.moveWorkAside(s) else { return row("\(p.short): the work moves", false, "busy \(s.state.busy), background \(s.background), rows " + s.items.suffix(6).map { "\($0.kind) \($0.status ?? "") \(($0.toolInput ?? $0.text).clipped(120))" }.joined(separator: " | ")) }
                // Not yet told what went on beside it (Beside.news names the work's words): this is about the fork alone.
                if ProcessInfo.processInfo.environment["ASIDE_ROWS"] != nil {
                    @MainActor func rows(_ c: AgentSession) -> String { c.items.map { "  \($0.kind) \($0.meta["inherited"] ?? "-") \($0.meta["uuid"] ?? "-") \($0.text.clipped(90))" }.joined(separator: "\n") }
                    SelfTest.log("main: from \(main.forkFrom ?? "-") at \(main.resumeAt ?? "-") recap \(main.recap?.count ?? 0)\n\(rows(main))\nwork: \(s.engineId ?? "-")\n\(rows(s))")
                }
                let point = main.resumeAt ?? main.forkTurn, told = main.asidesTold
                main.asidesTold = Date()
                await store.send(main, "Which words have I asked you to remember so far? List them, nothing else.")
                await SelfTest.waitIdle(main, seconds: 120)
                let said = words(main), still = s.state.busy
                row("\(p.short): the main chat answers meanwhile, from before the work", said.contains("PLUM") && !said.contains("KIWI"), "answer “\(said.clipped(60))”, the work still ran \(still), fork point \(point != nil)")
                await SelfTest.waitIdle(s, seconds: 120)
                let file = FileManager.default.fileExists(atPath: dir + "/done.txt")
                row("\(p.short): the work goes on in the sub-chat without a break", ran && pid != nil && s.engine?.pid == pid && file && words(s).contains("FINISHED") && s.parentId == main.id,
                    "a command ran \(ran), same process \(s.engine?.pid == pid), its file is there \(file), answer “\(words(s).clipped(40))”")
                // Both go on, and the main one can tell what became of it.
                main.asidesTold = told
                await store.send(main, "What did the sub-chat beside you answer at the end? Reply with its words only.")
                await SelfTest.waitIdle(main, seconds: 120)
                row("\(p.short): the main chat has heard of it", words(main).contains("FINISHED"), "answer “\(words(main).clipped(60))”")
                await store.send(s, "Which chat id reaches your main session? Reply with that id only.")
                await SelfTest.waitIdle(s, seconds: 120)
                row("\(p.short): and the work's chat knows its main one", words(s).contains("MAIN"), "answer “\(words(s).clipped(60))”")
                if let first = main.items.first(where: { $0.kind == .user }), let k = store.forkAfter(main, first) {
                    await store.send(k, "Which words have I asked you to remember so far? List them, nothing else.")
                    await SelfTest.waitIdle(k, seconds: 120)
                    row("\(p.short): a fork from an earlier message", words(k).contains("PLUM") && !words(k).contains("KIWI"), "answer “\(words(k).clipped(60))”")
                }
                store.delete(main)
                try? FileManager.default.removeItem(atPath: dir)
            } }
        }
        store.saveNow()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(0)
    }
}
