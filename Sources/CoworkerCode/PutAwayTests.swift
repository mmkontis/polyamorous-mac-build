import Foundation

/// A chat an agent puts in the archive (PutAway.swift): when it goes, what keeps it in the list, and what the agent is told. With an
/// agent of paper; no CLI starts.
@MainActor
enum PutAwayTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, store = m.sessions, home = NSTemporaryDirectory() + "cc-put-away", fm = FileManager.default
        let a = Account(id: "antigravity:" + home, provider: .antigravity, home: home, host: nil, name: "g", email: "g@test.example")
        let saved = m.accounts.setForTests([a])
        Goals.pause = 0
        var made: [AgentSession] = []
        defer { for s in made { store.delete(s) }; m.accounts.restoreForTests(saved); Goals.pause = 1 }
        func chat(_ title: String, parent: AgentSession? = nil) -> AgentSession {
            let s = parent.map { store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, parent: $0, kind: .sub, title: title) } ?? store.create(provider: .antigravity, cwd: "/tmp", accountId: a.id, title: title)
            s.engine = GoalTests.Paper()
            s.engineId = "x"
            made.append(s)
            return s
        }
        func ask(_ s: AgentSession, _ t: String, program: Bool = false) { ChatFilesTests.wait { await store.send(s, t, program: program) } }
        func turn(_ s: AgentSession, _ reply: String) {
            let it = TItem(kind: .assistant, text: reply)
            s.append(it)
            Goals.hear(s, it.id)
            s.append(TItem(kind: .result))
            s.state = .idle
            store.turnFinished(s)
            ChatFilesTests.settle(0.08)
        }
        /// As the agent's call reaches the app.
        func call(_ s: AgentSession, _ other: String? = nil, undo: Bool = false) -> [String: String] {
            let r = SessionRequest(op: undo ? "bringback" : "putaway", id: s.id, title: other), file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
            defer { try? fm.removeItem(at: file) }
            m.subs.apply(r)
            return (try? Data(contentsOf: file)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] } ?? [:]
        }

        // Its own chat, in the middle of its turn.
        let s = chat("unit: put away, the first")
        ask(s, "If the lamp works, archive this chat")
        let told = call(s)
        PutAway.tick()
        check("put away: asked in its own turn, a chat stays until that is over", told["now"] == "later" && s.archiveWhenDone && s.archivedAt == nil && s.state.busy, "\(told) \(s.state)")
        let again = (try? JSONDecoder.iso.decode(SessionRecord.self, from: JSONEncoder.iso.encode(s.record))).map { AgentSession(record: $0) }
        check("put away: it is still to go after a restart", again?.archiveWhenDone == true, "")
        turn(s, "It works.")
        let before = s.archivedAt
        PutAway.tick()
        check("put away: then it goes by itself, with its answer", before == nil && s.archivedAt != nil && !s.archiveWhenDone && s.items.contains { $0.text == "It works." }, "\(s.state) \(s.outline.looksCut)")
        check("put away: Reopen Closed Chat would bring it back", CloseKey.closed.last == s.id, "")
        check("put away: archived already, its agent is told so", call(s)["why"]?.contains("already") == true, "")
        check("put away: and it comes back", call(s, undo: true)["now"] == "back" && s.archivedAt == nil, "")
        check("put away: with nothing to undo it says so", call(s, undo: true)["now"] == "", "")

        // What keeps it.
        ask(s, "Archive it when the goal is reached")
        _ = call(s)
        s.nextGoals = true
        turn(s, "<goal>The lamp works</goal>\nNot yet.\n<goal-status state=\"working\">the bulb</goal-status>")
        PutAway.tick()
        check("put away: a goal that isn't reached keeps it", s.archivedAt == nil && s.goal?.runs == true, "\(String(describing: s.goal?.state))")
        turn(s, "It does.\n<goal-status state=\"met\">switched it on</goal-status>")
        PutAway.tick()
        let checking = s.archivedAt == nil && s.goal?.state == .checking
        turn(s, "It holds.\n<goal-status state=\"met\">switched it on again</goal-status>")
        PutAway.tick()
        check("put away: reached and checked it goes, and chooses no next goal", checking && s.archivedAt != nil && s.goal?.state == .reached && s.goal?.choosing != true, "\(checking) \(String(describing: s.goal?.state))")
        let t = chat("unit: put away, the second")
        ask(t, "Archive this when you are done")
        _ = call(t)
        turn(t, "Two lamps fit. Which one do you want?")
        PutAway.tick()
        check("put away: a question to you keeps it", t.archivedAt == nil && t.archiveWhenDone, "")
        ask(t, "A word from a program", program: true)
        let kept = t.archiveWhenDone
        ask(t, "The red one, and then the garden")
        check("put away: a message of yours calls it off, a program's doesn't", kept && !t.archiveWhenDone, "\(kept)")
        _ = call(t)
        check("put away: its agent can call it off", call(t, undo: true)["now"] == "off" && !t.archiveWhenDone, "")
        _ = call(t)
        t.background = 1
        turn(t, "Done.")
        PutAway.tick()
        let waits = t.archivedAt == nil
        t.background = 0
        PutAway.tick()
        check("put away: a command it left running keeps it until that ends", waits && t.archivedAt != nil, "\(waits)")

        // Another chat you name.
        let me = chat("unit: put away, who asks"), other = chat("unit: zinnia lamp"), kid = chat("unit: under the lamp", parent: other)
        ask(me, "Archive the zinnia one")
        kid.state = .running
        let later = call(me, "zinnia lamp")
        kid.state = .idle
        check("put away: another chat with work under it goes later", later["now"] == "later" && other.archivedAt == nil && other.archiveWhenDone, "\(later)")
        let now = call(me, "zinnia lamp")
        check("put away: one at rest goes at once, and not the one that asked", now["now"] == "done" && now["title"] == other.title && other.archivedAt != nil && me.archivedAt == nil && !me.archiveWhenDone, "\(now)")
        check("put away: one that isn't there is said", call(me, "no such chat 90417")["why"]?.contains("No other chat") == true, "")
        me.config.outside = Outside(may: .ask)
        check("put away: a chat that works on strangers' messages can't touch your others", call(me, "unit: zinnia lamp", undo: true)["why"] != nil && other.archivedAt != nil, "")
        me.config.outside = nil

        let tool = CoworkerMCP.tools.first { $0.s("name") == CoworkerMCP.archiveTool }
        check("put away: every chat has the tool from the start", tool?.d("_meta")?.b("anthropic/alwaysLoad") == true && tool?.d("inputSchema")?["required"] == nil, "")
        check("put away: and hears what became of it", CoworkerMCP.archived("x", "later", own: true).contains("write your report") && CoworkerMCP.archived("x", "done", own: false).hasPrefix("Archived “x”"), "")
    }
}
