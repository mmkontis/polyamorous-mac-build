import Foundation

/// Offline checks that a chat never continues without its conversation (run with --units, on a scratch data folder).
/// Recorded from "Greek law scraping" (6 Dec 2026): the app froze 8 seconds after the first message and was killed,
/// so the CLI's first line (its session id) was never read; the transcript existed under that id, but the app had
/// none, and "Continue" started a blank agent that went on to an unrelated task. No CLI starts here: every check works
/// on fake profile folders in a temporary directory.
@MainActor
enum ContextTests {
    static func unitChecks(_ report: (String, Bool, String) -> Void) {
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { report(name, ok, detail) }
        let model = AppModel.shared
        let store = model.sessions
        let fm = FileManager.default
        let root = Git.realPath(NSTemporaryDirectory()) + "/cc-context-units-" + UUID().uuidString.prefix(6)
        let cwd = root + "/dikio"
        try? fm.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }
        func acct(_ name: String, _ provider: Provider = .claude) -> Account {
            Account(id: "\(provider.rawValue):" + root + "/" + name, provider: provider, home: root + "/" + name, host: nil, name: name,
                    email: name + "@test.example")
        }
        let h4 = acct("h4"), red = acct("red"), cx = acct("codex", .codex)
        let saved = model.accounts.setForTests([h4, red, cx])
        defer { model.accounts.restoreForTests(saved) }
        func transcript(_ a: Account, _ id: String) -> String {
            a.home + "/projects/" + SessionStore.projectFolder(cwd) + "/" + id + ".jsonl"
        }
        func write(_ a: Account, _ id: String) {
            let p = transcript(a, id)
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(#"{"type":"user","message":{"content":"Is there an easy way to scrape all the Greek law?"}}"#.utf8))
        }
        let first = "Is there an easy way to scrape all the Greek law and interconnect it together?"
        func chat(on a: Account = h4, provider: Provider = .claude) -> AgentSession {
            let s = AgentSession(provider: provider, title: "Greek law scraping", accountId: a.id, cwd: cwd)
            s.items = [TItem(kind: .user, text: first)]
            return s
        }
        let id = { UUID().uuidString.lowercased() }

        // 1. The incident: cut off before the CLI said its id, but it wrote the transcript under the id we gave it.
        var s = chat()
        let started = id()
        s.startedId = started
        write(h4, started)
        check("context: a CLI cut off before its first line is resumed by the id it was started with",
              !store.blankContinue(s, "Continue") && s.engineId == started && s.startedId == nil && s.recap == nil,
              "\(String(describing: s.engineId)) \(String(describing: s.recap?.clipped(40)))")

        // 2. As saved before this fix (no id at all): "Continue" carries the conversation as a recap.
        s = chat()
        check("context: a chat with no id goes on with a recap of what was said, not blank",
              !store.blankContinue(s, "Continue") && s.engineId == nil && s.recap?.contains(first) == true
              && s.recap?.contains("User: Continue") == false, s.recap ?? "-")

        // 3. Started, but cut off before it wrote anything: the id is dropped and the recap carries the chat.
        s = chat()
        s.startedId = id()
        _ = store.blankContinue(s, "Continue")
        check("context: an id with no transcript is dropped for a recap", s.engineId == nil && s.startedId == nil && s.recap?.contains(first) == true)

        // 4. Moved to an account whose folder lacks the transcript: it is copied there before --resume.
        s = chat(on: h4)
        let moved = id()
        s.engineId = moved
        write(red, moved)
        _ = store.blankContinue(s, "Continue")
        check("context: looking for the conversation copies nothing, for that can take long", s.engineId == moved && s.recap == nil && !fm.fileExists(atPath: transcript(h4, moved)))
        ChatFilesTests.wait { await store.bringContext(s) }
        check("context: a transcript only in another account's folder is copied before resuming",
              s.engineId == moved && fm.fileExists(atPath: transcript(h4, moved)) && s.recap == nil)

        // 5. An id whose transcript is nowhere on this Mac: no failed --resume, a recap instead.
        s = chat()
        s.engineId = id()
        _ = store.blankContinue(s, "Continue")
        check("context: a lost transcript falls back to a recap", s.engineId == nil && s.recap?.contains(first) == true)

        // 6. A fork whose source transcript is gone: a recap, not a failed fork.
        s = chat()
        s.forkFrom = id()
        s.resumeAt = "x"
        _ = store.blankContinue(s, "Hi")
        check("context: a fork with no source transcript carries a recap", s.forkFrom == nil && s.resumeAt == nil && s.recap?.contains(first) == true)

        // 6b. A copy made in the middle of a reply ("Lip sync tutor", 25 Dec 2026): the chat shows messages the transcript doesn't have yet.
        do {
            func row(_ k: TItem.Kind, _ text: String, _ u: String) -> TItem { var i = TItem(kind: k, text: text); i.meta = ["uuid": u, "inherited": "1"]; return i }
            let a = id(), b = id(), c = id()
            var used = row(.tool, "", id())
            (used.toolName, used.toolInput, used.toolOutput, used.status, used.meta["resultUuid"]) = ("Read", "clay.png", "a face", "done", c)
            let rows = [row(.user, "Make faces", id()), row(.assistant, "Six faces are ready.", a), row(.assistant, "Shall I add an eye colour?", b), used]
            check("fork point: a point the transcript has is used as it is", SessionStore.forkStart(rows, known: [a, b, c]) == ForkStart(at: c))
            let f = SessionStore.forkStart(rows, known: [a])
            check("fork point: else the newest one that was written, and the agent is told what came after it", f.at == a && f.missed?.contains("Shall I add an eye colour?") == true
                  && f.missed?.contains("a face") == true && f.missed?.contains("Six faces") == false, f.missed ?? "-")
            check("fork point: with none written, the transcript's end", SessionStore.forkStart(rows, known: []) == ForkStart())
            var own = row(.user, "Make them talk", id())
            own.meta["inherited"] = nil
            check("fork point: what you wrote before its agent ever started goes along", SessionStore.unheard(rows + [own])?.contains("Make them talk") == true && SessionStore.unheard(rows) == nil)
            let p = root + "/ids.jsonl"
            fm.createFile(atPath: p, contents: Data("{\"parentUuid\":\"\(a)\",\"uuid\":\"\(b)\",\"text\":\"\\\"uuid\\\":\\\"\(c)\\\"\"}\n{\"uuid\":\"\(c.prefix(9))".utf8))
            check("fork point: a transcript's own messages, not those it only mentions, nor half a line", SessionStore.ids(p) == [b], "\(SessionStore.ids(p))")
            let e = chat()
            ClaudeEngine(session: e).replay(#"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["[ede_diagnostic] x","No message found with message.uuid of: 1"]}"#)
            check("errors: a turn that failed says why", e.items.last { $0.kind == .error }?.text == "No message found with message.uuid of: 1", "\(e.items.map(\.text))")
        }

        // 7. "Continue the task" prompts never go to an agent with nothing to continue.
        for prompt in SessionStore.continuePrompts {
            let blank = AgentSession(provider: .claude, title: "New", accountId: h4.id, cwd: cwd)
            let blocked = store.blankContinue(blank, prompt)
            check("context: \"\(prompt.prefix(40))…\" is not sent to a blank agent",
                  blocked && blank.items.last?.kind == .note && blank.items.last?.text.hasPrefix("Nothing to continue") == true)
        }
        s = chat()
        check("context: with the chat as a recap, the resume prompt may go", !store.blankContinue(s, SessionStore.resumePrompt) && s.recap != nil)
        let typed = AgentSession(provider: .claude, title: "New", accountId: h4.id, cwd: cwd)
        check("context: a first message in a new chat starts fresh, with no recap",
              !store.blankContinue(typed, first) && typed.recap == nil && typed.engineId == nil)

        // 8. A live CLI keeps its own context: nothing is touched while it runs.
        s = chat()
        final class LiveEngine: Engine {
            var isAlive: Bool { true }
            func start(resume: String?, fork: Bool) async throws {}
            func send(_ text: String, images: [String]) {}
            func interrupt() {}
            func respond(permission itemId: String, allow: Bool, always: Bool) {}
            func setMode(_ mode: String) {}
            func stop() {}
        }
        s.engine = LiveEngine()
        s.startedId = id()
        check("context: a message to a running CLI changes nothing", !store.blankContinue(s, "Continue") && s.startedId != nil && s.recap == nil)

        // Bypass: a permission the CLI asks for anyway is allowed by itself; in Ask mode it waits for you.
        do {
            let ask = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm -f $OUT/*.png"},"description":"Clear old shots"}}"#
            let b = chat()
            b.config.permissionMode = "bypassPermissions"
            ClaudeEngine(session: b).replay(ask)
            let bi = b.items.last { $0.kind == .permission }
            check("permissions: with Bypass on, a request the CLI makes anyway is allowed by itself", bi?.status == "allowed" && bi?.meta["auto"] == "1" && b.state != .waiting)
            let d = chat()
            d.config.permissionMode = "default"
            ClaudeEngine(session: d).replay(ask)
            check("permissions: in Ask mode it waits for you", d.items.last { $0.kind == .permission }?.status == "pending" && d.state == .waiting)
        }

        // 9. The CLI's first line confirms the id: startedId is cleared.
        s = chat()
        s.startedId = "abc"
        ClaudeEngine(session: s).replay(#"{"type":"system","subtype":"init","session_id":"abc","tools":[]}"#)
        check("context: the init line makes the started id the session's id", s.engineId == "abc" && s.startedId == nil)
        let rec = AgentSession(record: { var r = s.record; r.startedId = "keep"; return r }())
        check("context: the started id is saved with the session", rec.startedId == "keep")

        // 10. Codex: a thread id is kept; none, with a chat, means a recap.
        s = chat(on: cx, provider: .codex)
        _ = store.blankContinue(s, "Continue")
        check("context: Codex with no thread carries a recap", s.recap?.contains(first) == true)
        // Its thread is one file in the profile's folder, by the day in its id, compressed when it is old.
        func thread(_ a: Account, _ text: String, zst: Bool = false) -> String {
            let ms = UInt64(Date(timeIntervalSince1970: 1_796_000_000).timeIntervalSince1970 * 1000)
            let tid = String(format: "%08llx-%04llx-7", ms >> 16, ms & 0xffff) + id().suffix(22)
            let dir = a.home + "/sessions/" + (CodexThreads.days(tid).first ?? "")
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            fm.createFile(atPath: dir + "/rollout-x-" + tid + (zst ? ".jsonl.zst" : ".jsonl"), contents: Data(text.utf8))
            return tid
        }
        s = chat(on: cx, provider: .codex)
        s.engineId = thread(cx, "one", zst: true)
        let kept = s.engineId
        _ = store.blankContinue(s, "Continue")
        check("context: Codex with a thread resumes it", s.engineId == kept && s.recap == nil)
        s = chat(on: cx, provider: .codex)
        s.engineId = "01a00000-0000-7000-8000-000000000000"
        _ = store.blankContinue(s, "Continue")
        check("context: a Codex thread that is nowhere on this Mac becomes a recap, not a failed resume", s.engineId == nil && s.recap?.contains(first) == true)
        let cy = acct("codex-two", .codex)
        model.accounts.setForTests([h4, red, cx, cy])
        s = chat(on: cx, provider: .codex)
        s.engineId = thread(cx, "the whole conversation")
        let tid2 = s.engineId!
        ChatFilesTests.wait { await store.handoff(s, to: cy.id, reason: "test", resend: nil) }
        let there = CodexThreads.file(tid2, home: cy.home)
        check("handoff: a Codex chat takes its whole conversation to the other account", s.accountId == cy.id && s.engineId == tid2 && s.recap == nil
              && there.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "the whole conversation" && CodexThreads.file(tid2, home: cx.home) != nil, "\(there?.path ?? "-")")
        // It goes on there, then moves back: the newer one wins.
        try? "longer now".write(to: there!, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: there!.path)
        ChatFilesTests.wait { await store.handoff(s, to: cx.id, reason: "test", resend: nil) }
        let back = CodexThreads.file(tid2, home: cx.home)
        check("handoff: and back again with what was added", back.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "longer now" && s.engineId == tid2)
        check("handoff: never over a newer copy", CodexThreads.copy(tid2, from: cy.home, to: cx.home) && s.engineId == tid2)

        // 11. A fork of a Codex thread is the lines added to it and a reference to the thread it was made from: Codex
        // can't open it without that one's file, up to where the fork began.
        func meta(_ base: String?, _ bytes: Int = 0) -> String {
            var p: JSON = ["id": "x", "base_instructions": ["text": String(repeating: "Be brief. ", count: 9000)]]
            if let base { p["history_base"] = ["thread_id": base, "end_ordinal_exclusive": 14, "end_byte_offset": bytes] as JSON }
            return JSONText.encode(["type": "session_meta", "payload": p]) + "\n"
        }
        let root1 = meta(nil) + "the first conversation\n"
        let one = thread(cx, root1), two = thread(cx, meta(one, root1.utf8.count) + "forked\n"), three = thread(cx, meta(two, 100) + "forked again\n")
        s = chat(on: cx, provider: .codex)
        s.engineId = three
        ChatFilesTests.wait { await store.handoff(s, to: cy.id, reason: "test", resend: nil) }
        check("handoff: a forked Codex chat takes along the threads it goes on from", s.engineId == three && s.recap == nil && [one, two, three].allSatisfy { CodexThreads.file($0, home: cy.home) != nil }, "\(s.engineId ?? "recap")")
        // One moved by an older build: only its own file is there. It is put right from the account that has the rest.
        for t in [one, two] { CodexThreads.file(t, home: cy.home).map { try? fm.removeItem(at: $0) } }
        ChatFilesTests.wait { await store.bringContext(s) }
        check("context: a fork whose first part stayed behind gets it before it is resumed", s.engineId == three && s.recap == nil && [one, two].allSatisfy { CodexThreads.file($0, home: cy.home) != nil }, "\(s.engineId ?? "recap")")
        // An older, shorter copy of that part isn't enough.
        let copy = CodexThreads.file(one, home: cy.home) ?? URL(fileURLWithPath: cy.home + "/none")
        try? "short\n".write(to: copy, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: copy.path)
        ChatFilesTests.wait { await store.bringContext(s) }
        check("context: nor is an older copy of it enough", s.engineId == three && (try? String(contentsOf: copy, encoding: .utf8)) == root1, "")
        for h in [cx.home, cy.home] { CodexThreads.file(one, home: h).map { try? fm.removeItem(at: $0) } }
        _ = store.blankContinue(s, "Continue")
        check("context: with that part gone everywhere, the chat goes on with a recap", s.engineId == nil && s.recap?.contains(first) == true, "\(s.engineId ?? "-")")
        check("context: a fork of which only Codex can tell what it misses", CodexThreads.missing("invalid paginated history lineage for 01a00000-0000-7000-8000-0000000000aa: missing source rollout") == "01a00000-0000-7000-8000-0000000000aa"
              && CodexThreads.missing("no rollout found for thread id 01a00000-0000-7000-8000-0000000000aa") == nil && CodexThreads.base(URL(fileURLWithPath: "/tmp/rollout-x.jsonl.zst")) == nil)

        // 12. A move takes as long as its conversation is big (26 Dec 2026: the window stood still for up to 82 s). Your message stands in
        // the chat meanwhile, and Stop holds it back; the move itself is finished, never half.
        do {
            let m = chat(on: h4), big = id(), busy = DispatchSemaphore(value: 0), free = DispatchSemaphore(value: 0)
            (m.titleBy, m.persistent, m.engineId) = ("user", false, big)
            write(h4, big)
            store.sessions.append(m)
            defer { store.delete(m) }
            func until(_ f: () -> Bool) { let end = Date().addingTimeInterval(10); while !f(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) } }
            // Another copy is under way, so this one has to wait.
            Task.detached { _ = await Transcripts.offMain { () -> Bool in busy.signal(); free.wait(); return true } }
            _ = busy.wait(timeout: .now() + 10)
            Task { await store.send(m, "And the ministerial decisions?", hop: SessionStore.Hop(to: red.id, reason: "test")) }
            until { m.state == .starting }
            let shown = m.items.last { $0.kind == .user }?.text == "And the ministerial decisions?" && m.accountId == h4.id && m.limitMoving
            store.stop(m)
            let early = m.state == .idle && m.accountId == h4.id && !fm.fileExists(atPath: transcript(red, big))
            free.signal()
            until { m.accountId == red.id && !m.gate.taken }
            check("move: your message is in the chat at once, though the conversation is still being copied", shown, "\(m.state) \(m.items.map(\.text))")
            check("move: stopped meanwhile, it isn't sent, and the chat is whole on the other account", early && m.accountId == red.id && m.engineId == big && fm.fileExists(atPath: transcript(red, big)) && m.recap == nil
                  && m.engine == nil && m.state == .idle && !m.limitMoving && !m.road.taken && !m.items.contains { $0.kind == .error }, "\(early) \(m.accountId) \(m.state) \(m.items.map(\.text))")
            // Moved by hand no turn follows: what an agent sent the chat meanwhile stood in its queue for good.
            let q = chat(on: h4), its = id()
            q.engineId = its
            write(h4, its)
            store.sessions.append(q)
            var held = false, left = -1
            ChatFilesTests.wait {
                Task { held = q.limitMoving; store.enqueue(q, "And the decrees?", program: true) }
                await store.handoff(q, to: red.id, reason: "test", resend: nil)
                left = q.upNext.count
                // Deleted before it goes out: no agent starts here.
                store.delete(q)
            }
            check("move: what comes in meanwhile goes out once it is over", held && left == 0 && q.accountId == red.id, "\(held) \(left) \(q.accountId)")
        }

        // 13. A copy of a chat on another account: it can be opened at once, and its first agent waits for the conversation.
        do {
            let p = chat(on: h4), k = chat(on: red), its = id()
            (p.engineId, p.costSeen) = (its, 7)
            write(h4, its)
            store.carryConversation(from: p, to: k)
            check("fork: what the first chat had cost isn't its own", k.costSeen == 7 && k.cost == 0)
            let named = k.forkFrom == its && k.road.taken
            ChatFilesTests.wait { await store.bringContext(k) }
            check("fork: on another account it has the conversation before its agent starts", named && k.forkFrom == its && k.recap == nil && fm.fileExists(atPath: transcript(red, its)) && !k.road.taken, "\(k.forkFrom ?? "recap")")
            let lost = chat(on: red)
            p.engineId = id()
            store.carryConversation(from: p, to: lost)
            check("fork: with none to be found it gets a recap", lost.forkFrom == nil && lost.recap?.contains(first) == true && !lost.road.taken)
        }

        check("resume: notes written while working aren't taken for the answer, and a chat saved with the old words is known", SessionStore.resumePrompt.contains("no finished answer yet")
              && SessionStore.continuePrompts.isSuperset(of: [SessionStore.resumePrompt, SessionStore.oldResumePrompt]))
        check("cut off: after a sleep, a lost network or a limit too, an unfinished answer is given in full, and the old words are still known",
              [SleepGuard.resumePrompt, SessionStore.netResumePrompt, SessionStore.limitOverPrompt, SessionStore.outsidePrompt, CloudHandoff.movedPrompt].allSatisfy { $0.hasSuffix(SessionStore.unfinished) }
              && SessionStore.continuePrompts.contains(SleepGuard.resumePrompt.replacingOccurrences(of: SessionStore.unfinished, with: "If it was already done, say so in one line.")))
    }
}
