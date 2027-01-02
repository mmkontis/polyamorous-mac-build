import Foundation

/// Checks for words to a chat in the cloud and for the chats beside it (CloudTalk.swift).
///   --units                  who goes along, where a new one begins, and that the note stands once
///   --handofftest offline    the machine's own scripts with a stand-in for Claude Code
///   --handofftest talk       a real chat on a throwaway machine: written to in the middle of its work, with a side chat and a sub-chat
extension CloudTests {
    /// `p`: a quiet chat in the project `w`.
    static func talkUnits(_ check: (String, Bool, String) -> Void, _ p: AgentSession, _ w: UUID) {
        let cloud = CloudHandoff.shared, store = AppModel.shared.sessions
        p.engineId = "parent"
        let side = store.sideChat(p), sub = store.create(provider: .claude, cwd: p.cwd, accountId: "", parent: p, kind: .sub, title: "unit: sub")
        let own = store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: p, kind: .sub, title: "unit: elsewhere"), agents = store.create(provider: .claude, cwd: p.cwd, accountId: "", parent: p, kind: .sub, title: "unit: agent's")
        agents.startedByAgent = true
        sub.forkFrom = "parent"
        defer {
            for s in [side, sub, own, agents] { cloud.mark(s.id, false); cloud.stay(s.id, false); cloud.putForTests(s.id, nil); store.delete(s) }
            cloud.putForTests(p.id, nil); cloud.mark(p.id, false); cloud.hereOnce = []
            p.engineId = nil; p.upNext = []; p.upNextPaused = false
            p.items.removeAll { $0.kind == .note }
        }
        check("cloud beside: with a chat that stays here its side chats and sub-chats stay", !cloud.goesNext(side) && !cloud.goesNext(sub) && cloud.beside(side) == nil && cloud.place(side) == .mac, "")
        cloud.mark(p.id, true)
        check("cloud beside: they go where their chat goes; one in another folder and an agent's own don't by themselves", cloud.goesNext(side) && cloud.goesNext(sub) && !cloud.goesNext(own) && !cloud.goesNext(agents) && cloud.place(side) == .next, "")
        cloud.keepHere(side)
        check("cloud beside: one of them can be kept here", !cloud.goesNext(side) && cloud.goesNext(sub) && cloud.place(side) == .mac, "")
        cloud.stay(side.id, false)
        cloud.mark(p.id, false)
        func there(_ mail: Bool?, recalled: Bool? = nil) -> CloudHandoff.Record {
            CloudHandoff.Record(session: p.id, sid: "parent", machine: "m", epoch: 1, cwd: p.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date().addingTimeInterval(-60), recalled: recalled, mail: mail)
        }
        cloud.putForTests(p.id, there(true))
        check("cloud beside: with their chat at work there, a new one begins there", cloud.beside(side)?.sid == "parent" && cloud.beside(sub) != nil && cloud.beside(own) == nil && cloud.goesNext(side), "")
        check("cloud beside: and a chat there can be given a sub-chat", p.canSpinOff, "")
        let ins = ["a", "b", "c"].map { n -> CloudHandoff.SignIn in (Account(id: n, provider: .claude, home: "/tmp/" + n, host: nil, name: n, email: n + "@test.example"), n, "") }
        func order(_ id: String?) -> String { CloudHandoff.together(ins, with: id).map(\.value).joined() }
        check("cloud beside: it begins on the account its chat works on there, when that one has room", order("c") == "cab" && order("a") == "abc" && order("gone") == "abc" && order(nil) == "abc", "\(order("c")) \(order("gone"))")
        cloud.hereOnce = [side.id]
        check("cloud beside: not one that just came back in the middle", cloud.beside(side) == nil, "")
        cloud.hereOnce = []
        cloud.putForTests(p.id, there(true, recalled: true))
        check("cloud beside: nor with a chat that is on its way back", cloud.beside(side) == nil && !cloud.goesNext(side) && !cloud.hears(p), "")

        // A run that an earlier build began can't be written to.
        cloud.putForTests(p.id, there(nil))
        let rows = p.items.count
        for i in 0..<4 { _ = cloud.hold(p, [QueuedMessage(text: "word \(i)")], echo: true) }
        check("cloud words: what waits is said once, however often it is sent", p.items.count == rows + 1 && p.items.last?.text == CloudHandoff.waitsNote && p.upNext.count == 4, "\(p.items.count - rows) \(p.upNext.count)")
        check("cloud words: the app's own prompts go nowhere", cloud.hold(p, [QueuedMessage(text: "x")], echo: false) && p.upNext.count == 4, "")
        // What it never read is back in the line, first.
        var it = SessionStore.userItem("unread", images: [])
        (it.meta["msg"], it.meta["queued"]) = ("m1", "1")
        p.items.append(it)
        cloud.unheard(p)
        check("cloud words: what its agent never read waits first in line", p.upNext.first?.text == "unread" && p.upNext.count == 5 && !p.items.contains { $0.meta["msg"] == "m1" }, "\(p.upNext.map(\.text))")
        // A side chat has nothing to do with it.
        p.items.append({ var u = SessionStore.userItem("unread", images: []); (u.meta["msg"], u.meta["queued"]) = ("m2", "1"); return u }())
        let aside = store.sideChat(p)
        aside.items.append({ var u = SessionStore.userItem("shown", images: []); (u.meta["msg"], u.meta["queued"], u.meta["inherited"]) = ("m3", "1", "1"); return u }())
        cloud.unheard(aside)
        check("cloud words: a side chat doesn't take the unread message of its chat, nor send one it only shows", !aside.items.contains { $0.text == "unread" } && aside.upNext.isEmpty, "\(aside.upNext.map(\.text))")
        store.delete(aside)
        p.items.removeAll { $0.meta["msg"] == "m2" }
        // Written in the moment its turn begins there.
        var late = SessionStore.userItem("late", images: [])
        late.meta["msg"] = "m4"
        p.items.append(late)
        p.state = .starting
        let waiting = p.upNext.count
        cloud.putForTests(p.id, there(nil))
        cloud.after(p, rows: [late.id], id: "m4", images: []) { "late" }
        check("cloud words: one written while its turn begins there starts nothing here and isn't lost", p.state == .idle && p.engine == nil && p.upNext.first?.text == "late" && p.upNext.count == waiting + 1, "\(p.state) \(p.upNext.map(\.text))")
        // The working line, and a second turn there.
        cloud.putForTests(p.id, there(true))
        check("cloud words: a chat there shows that it works", cloud.answering(p), "")
        _ = cloud.heard(#"{"type":"result","subtype":"success"}"#, p)
        let over = !cloud.answering(p)
        _ = cloud.heard(#"{"type":"system","subtype":"init","session_id":"parent"}"#, p)
        check("cloud words: until its turn is over, and again with the next", over && cloud.answering(p), "")
        _ = cloud.heard(#"{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"(From the chat “Print view” beside this one: its agent wrote this, not the user.) Use A4"}]}}"#, p)
        check("cloud words: what a chat beside it wrote to it there stands in it", p.items.last?.text == "(From the chat “Print view”) Use A4", p.items.last?.text ?? "-")
        let line = JSONText.decode(String(decoding: CloudHandoff.line("Hi “you”\nthere", images: [], id: "u-1"), as: UTF8.self))
        check("cloud words: a message is one line with its id", line?.s("uuid") == "u-1" && (line?.d("message")?.a("content") as? [JSON])?.first?.s("text") == "Hi “you”\nthere" && !CloudHandoff.line("a\nb", images: [], id: "u").contains(10), "")
    }

    /// The talker, the teller and the pointer, run here. `claude` is a stand-in that says what it reads.
    static func talkRounds(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default, base = Git.realPath(fm.temporaryDirectory.path) + "/cc-talk-" + UUID().uuidString.prefix(6), q = Launcher.q
        defer { try? fm.removeItem(atPath: base) }
        let stand = #"""
        #!/usr/bin/env python3
        import json, subprocess, sys, time
        def say(**m): print(json.dumps(m), flush=True)
        for raw in sys.stdin:
            m = json.loads(raw); t = m["message"]["content"][-1]["text"]
            say(type="system", subtype="init", session_id="s"); say(type="user", isReplay=True, uuid=m["uuid"], message=m["message"])
            if t == "LEAVE": subprocess.Popen(["sleep", "47"]); say(type="system", subtype="task_started", task_id="t1")
            if t == "LIMIT": say(type="result", subtype="success", is_error=True, num_turns=1, result="You've hit your usage limit"); continue
            say(type="result", subtype="success", is_error=False, num_turns=1, result="read " + t)
        sys.exit(0)
        """#
        try? fm.createDirectory(atPath: base + "/bin", withIntermediateDirectories: true)
        for (n, t) in [("claude", stand), ("talk.py", CloudHandoff.talker), ("tell.sh", CloudHandoff.teller), ("point.py", CloudHandoff.pointer)] { try? t.write(toFile: base + "/bin/" + n, atomically: true, encoding: .utf8) }
        /// One run: its first message, and what is laid into its mail after a moment.
        func run(_ name: String, _ first: String, mail: String? = nil, mac: Bool = false) async -> (out: String, took: Double, left: [String]) {
            let d = base + "/home/.coworker-cloud/" + name
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            try? "running".write(toFile: d + "/status", atomically: true, encoding: .utf8)
            if mac { try? "why".write(toFile: d + "/mac", atomically: true, encoding: .utf8) }
            let t0 = Date(), late = mail.map { "(sleep 1.2; HOME=\(q(base + "/home")) bash \(q(base + "/bin/tell.sh")) \(name) Side \(q($0)) > /dev/null) & " } ?? ""
            let out = await sh("\(late)CC_LOW=0 CC_SAY=\(q(first)) python3 -I \(q(base + "/bin/talk.py")) \(q(d)) python3 -I \(q(base + "/bin/claude")); echo \"exit $?\"", in: base).out
            return (out, Date().timeIntervalSince(t0), ((try? fm.contentsOfDirectory(atPath: d + "/mail")) ?? []).map { ($0 as NSString).pathExtension })
        }
        async let a = run("plain", "ONE"), b = run("mail", "LEAVE", mail: "two words", mac: false), c = run("back", "LEAVE", mac: true), l = run("limit", "LIMIT", mail: "later")
        let plain = await a, back = await c, limit = await l
        check("talk: a run ends when its turn is over and nothing is left to do", plain.out.contains("read ONE") && plain.out.contains("exit 0") && plain.took < 8, "\(plain)")
        check("talk: one that asked for the Mac ends with its turn, whatever it left running", back.out.contains("read LEAVE") && back.out.contains("exit 0") && back.took < 12, "\(back.took) \(back.out)")
        check("talk: at a limit it ends as failed, for the next account to go on", limit.out.contains("usage limit") && limit.out.contains("exit 1") && !limit.left.contains("sent"), "\(limit)")
        // It waits for what it left running; meanwhile a message reaches it.
        for _ in 0..<60 { if await sh("cat \(q(base + "/home/.coworker-cloud/mail/mail"))/*.sent 2>/dev/null | wc -l", in: base).out.trimmed != "0" { break }; try? await Task.sleep(nanoseconds: 100_000_000) }
        _ = await sh("sleep 1; kill $(cat \(q(base + "/home/.coworker-cloud/mail/agent")))", in: base)
        let mail = await b
        check("talk: a message reaches it while it waits for what it left running", mail.out.contains("read (From the chat \\u201cSide\\u201d beside this one: its agent wrote this, not the user.) two words"), "\(mail)")
        _ = await sh("pkill -f 'sleep 47'", in: base)

        // Where a copy begins.
        let talk = base + "/t.jsonl"
        try? [#"{"type":"assistant","uuid":"a1","message":{"content":[{"type":"text","text":"x"}]}}"#, #"{"type":"assistant","uuid":"a2","message":{"content":[{"type":"tool_use","id":"t1"}]}}"#,
              #"{"type":"user","uuid":"u1","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#, #"{"type":"assistant","uuid":"a3","message":{"content":[{"type":"text","text":"y"}]}}"#,
              #"{"type":"assistant","uuid":"a4","message":{"content":[{"type":"tool_use","id":"t2"}]}}"#, #"{"type":"assistant","uuid":"a5","message":{"content":[{"type":"tool_use","id":"t3"}]}}"#,
              #"{"type":"user","uuid":"u2","message":{"content":[{"type":"tool_result","tool_use_id":"t2"}]}}"#].joined(separator: "\n").write(toFile: talk, atomically: true, encoding: .utf8)
        func at(_ want: String) async -> String { await sh("python3 -I \(q(base + "/bin/point.py")) \(q(talk)) \(q(want))", in: base).out.trimmed }
        let ends = [await at(""), await at("u1"), await at("gone")]
        check("talk: a copy begins after the last thing that is whole, or where you said", ends == ["a3", "u1", "a3"], "\(ends)")
    }

    /// Of a run's first answer: tokens that were at hand, and tokens read anew.
    private static func remoteUse(_ remote: CloudRemote, _ sid: String) async -> [Int] {
        let cmd = "grep -m1 '\"type\":\"assistant\"' \(CloudHandoff.runsDir)/\(sid)/run.log | grep -oE '\"cache_(read|creation)_input_tokens\":[0-9]+' | sort -ru | head -2 | cut -d: -f2"
        return ((try? await remote.exec(cmd, timeout: 30).stdout) ?? "").split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
    }

    /// `--handofftest talk`: a chat at work on a throwaway machine.
    static func talkMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("talk: the key", false, ""); return }
        let machine = "cc-talk-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-talk-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir)
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: repo)
        await model.accounts.refresh()
        do { try await remote.ensure(waitSeconds: 150) } catch { check("talk: a machine", false, error.localizedDescription) }
        let s = model.sessions.create(provider: .claude, cwd: repo, title: "Talk")
        s.config.model = "haiku"
        s.persistent = false
        func wait(_ seconds: Double, _ done: () -> Bool) async -> Int {
            let t = Date()
            while !done(), Date().timeIntervalSince(t) < seconds { try? await Task.sleep(nanoseconds: 200_000_000) }
            return Int(Date().timeIntervalSince(t))
        }
        func said(_ c: AgentSession, _ w: String) -> Bool { c.items.contains { $0.kind == .assistant && $0.meta["inherited"] != "1" && $0.text.contains(w) } }
        cloud.mark(s.id, true)
        await model.sessions.send(s, "The code word is PELICAN. Leave out this list of numbers: \((1...6000).map(String.init).joined(separator: " ")). Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: echo made-there > made.txt; python3 -c \"import time; time.sleep(50); print('slept')\" 2) Reply with exactly DONE, and after it whatever the user wrote to you meanwhile.")
        _ = await wait(120) { cloud.records[s.id] != nil && s.items.contains { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep(") } }
        check("talk: a chat at work there", cloud.hears(s) && cloud.answering(s), s.items.last { $0.kind == .note }?.text ?? "-")

        // In the middle of its command: a word to it, a side chat, and a sub-chat.
        await model.sessions.send(s, "The second word is WALRUS.")
        let one = s.items.last { $0.kind == .user }
        check("talk: what you write goes there at once, and stands as not read yet", one?.meta["queued"] == "1" && s.upNext.isEmpty && !s.items.contains { $0.text == CloudHandoff.waitsNote }, "\(s.upNext.count)")
        let side = model.sessions.sideChat(s), at = cloud.account(of: s)
        // It would begin on another account than its chat is at work on.
        if let other = cloud.records[s.id]?.accounts?.first(where: { $0 != at }) { side.accountId = other }
        let own = side.accountId, t1 = Date()
        await model.sessions.ask(side, "Run uname -s and cat made.txt with your Bash tool, then answer in one line: what these say, and the code word.")
        check("talk: a side chat of it begins there, with nothing of it on this Mac", cloud.records[side.id] != nil && side.engine == nil && cloud.place(side) == .cloud, "\(Int(Date().timeIntervalSince(t1) * 10)) tenths; \(side.items.suffix(2).map(\.text))")
        await model.sessions.spinOff(s, task: "Run this with your Bash tool: uname -s > sub.txt; then reply with exactly SUBBED.", open: false)
        let sub = model.sessions.children(of: s).first { $0.kind == .sub }
        check("talk: and a sub-chat", sub.map { cloud.records[$0.id] != nil && $0.engine == nil } == true, sub?.items.last?.text ?? "none")
        let t = await wait(60) { said(side, "PELICAN") }
        check("talk: the side chat knows the conversation and sees what its chat made there", said(side, "Linux") && said(side, "made-there") && said(side, "PELICAN"), "\(t) s; \(side.items.last { $0.kind == .assistant }?.text ?? "-")")
        // What its first answer read anew, and what the account had at hand.
        let use = await remoteUse(remote, cloud.records[side.id]?.sid ?? side.engineId ?? "")
        check("talk: it runs on its chat's account and doesn't read the conversation anew", own != at && cloud.account(of: side).map { $0 == at } != false && use.count == 2 && use[0] > 15_000 && use[1] < 6_000, "\(own != at) \(use)")
        let still = cloud.inCloud(s)
        _ = await wait(60) { !cloud.inCloud(side) }
        // Its second question.
        // and one more in the same moment, while that one still begins.
        let twice = Task { @MainActor in try? await Task.sleep(nanoseconds: 60_000_000); await model.sessions.ask(side, "After that, reply with exactly TWICE.") }
        await model.sessions.ask(side, "Reply with exactly AGAIN.")
        await twice.value
        let apart = side.engine == nil
        let second = cloud.inCloud(s) ? cloud.records[side.id] != nil : true
        _ = await wait(60) { said(side, "AGAIN") && said(side, "TWICE") }
        check("talk: its second question goes there too, and its chat worked on all the while", still && second && said(side, "AGAIN"), "\(still) \(second)")
        check("talk: and so does one written in the same moment, with no agent on this Mac", apart && said(side, "TWICE"), "\(apart)")
        check("talk: the side chat sends nothing that was written to its chat", !side.items.contains { $0.kind == .user && $0.text.contains("WALRUS") }, "")
        _ = await wait(150) { !cloud.inCloud(s) && !cloud.inCloud(side) && !(sub.map(cloud.inCloud) ?? false) }
        check("talk: the chat read your word in the middle of its turn", said(s, "DONE") && said(s, "WALRUS") && s.items.first { $0.id == one?.id }?.meta["queued"] == nil, s.items.last { $0.kind == .assistant }?.text ?? "-")
        let made = await sh("cat made.txt sub.txt", in: repo).out
        check("talk: what all of them made is here", made == "made-there\nLinux\n" && sub.map { said($0, "SUBBED") } == true, made)
        check("talk: the side chat says nothing of its way there and back", !side.items.contains { $0.kind == .note && $0.meta["inherited"] != "1" && ($0.text.hasPrefix("Sent") || $0.text.hasPrefix("Back")) }, "\(side.items.filter { $0.kind == .note }.map(\.text))")
        // Back here, the side chat goes on from what was said there.
        cloud.keepHere(s)
        await model.sessions.ask(side, "In my last two messages before this one I asked you to reply with exactly one word each. Which two words? Answer with these two words only.")
        await SelfTest.waitIdle(side, seconds: 90, approve: true)
        check("talk: with its chat here again it goes on here", cloud.records[side.id] == nil && side.items.last { $0.kind == .assistant }.map { $0.text.contains("AGAIN") && $0.text.contains("TWICE") } == true, side.items.last { $0.kind == .assistant }?.text ?? "-")

        // It leaves something running and asks for the Mac: back with its turn.
        cloud.mark(s.id, true)
        let t2 = Date()
        await model.sessions.send(s, "Do these now, one after the other, waiting for nothing. 1) With your Bash tool: uname -s . 2) With your Bash tool and run_in_background set to true: python3 -c \"import time; time.sleep(400)\" 3) What is left can only be done on the Mac: write into \(repo)/mac.txt what sw_vers -productName says. On a Linux machine hand it back to the Mac as you were told to.")
        _ = await wait(200) { fm.fileExists(atPath: repo + "/mac.txt") }
        await SelfTest.waitIdle(s, seconds: 60, approve: true)
        let mac = await sh("cat mac.txt", in: repo).out.trimmed
        check("talk: a run that asks for the Mac is back at once, whatever it left running", mac.lowercased().contains("macos") && Date().timeIntervalSince(t2) < 200, "\(Int(Date().timeIntervalSince(t2))) s; \(mac)")
        for c in [side, s] + (sub.map { [$0] } ?? []) { c.engine?.stop(); model.sessions.delete(c) }
        check("talk: the throwaway machine is deleted", await remote.delete(), "")
    }
}
