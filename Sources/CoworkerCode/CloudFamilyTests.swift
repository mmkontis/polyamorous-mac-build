import Foundation

/// Checks for a chat that goes to the cloud with what works under it (CloudFamily.swift).
///   --units                   who goes, what the menu offers, what a chat that waits hears; no machine
///   --handofftest offline     the machine's own scripts, run here: several chats in one folder there, and back one after the other
extension CloudTests {
    static func familyUnits(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        let cloud = H.shared, model = AppModel.shared, store = model.sessions
        let top = store.create(provider: .claude, cwd: "/tmp", accountId: "", title: "unit: family")
        let one = store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: top, kind: .sub, title: "unit: one")
        let two = store.create(provider: .claude, cwd: "/tmp", accountId: "", parent: one, kind: .sub, title: "unit: two")
        let other = store.create(provider: .codex, cwd: "/tmp", accountId: "", parent: top, kind: .sub, title: "unit: other")
        let all = [top, one, two, other]
        for s in all { s.items = [TItem(kind: .user, text: "Go")]; s.quiet = true }
        defer {
            for s in all.reversed() { cloud.putForTests(s.id, nil); s.background = 0; s.state = .idle; store.delete(s) }
            cloud.grounds["m|/r"] = nil
        }
        /// What the menu says about the cloud; a grey one in brackets.
        func says(_ s: AgentSession) -> [String] {
            cloud.menu(s).compactMap { e in
                guard case .item(let t, _, _, let off, _) = e else { return nil }
                return off ? "(" + t + ")" : t
            }
        }
        func names(_ s: AgentSession) -> [String] { cloud.family(s).map { String($0.title.dropFirst(6)) } }

        check("cloud menu: it can be picked with nothing at work, on a chat and on a sub-chat", says(top) == ["Send to Cloud"] && says(one) == ["Send to Cloud"], "\(says(top)) \(says(one))")
        check("cloud menu: in the chat's own menu, on both", [top, one].allSatisfy { s in SessionMenu.entries(s, rename: nil).contains { $0.id == "i:Send to Cloud" } }, "")
        two.state = .running
        check("cloud menu: a sub-chat at work can go, from its own row and from every one over it", [top, one, two].allSatisfy { says($0) == ["Send to Cloud"] } && names(top) == ["two"], "\(names(top))")
        one.background = 1
        check("cloud menu: work left running in the background counts", names(top) == ["one", "two"] && names(two) == ["two"], "\(names(top))")
        top.state = .running
        other.state = .running
        check("cloud menu: a chat takes along all that works under it, and Codex stays", names(top) == ["family", "one", "two"] && says(other).isEmpty, "\(names(top)) \(says(other))")
        check("cloud family: the lowest ones go first", H.lowestFirst(cloud.family(top)).map { $0.map(\.title) } == [["unit: two"], ["unit: one"], ["unit: family"]], "")

        let going = Set([one.id, two.id])
        check("cloud family: a sub-chat you started yourself holds nobody back", cloud.waitsFor(top, going: going, staying: []) == nil, "")
        other.startedByAgent = true
        check("cloud family: a chat stays with one that its agent waits for", cloud.waitsFor(top, going: going, staying: []) === other, "")
        other.state = .idle
        check("cloud family: not with one that is done", cloud.waitsFor(top, going: going, staying: []) == nil, "")
        one.startedByAgent = true
        check("cloud family: nor when that one goes too, but when it couldn't", cloud.waitsFor(top, going: going, staying: []) == nil && cloud.waitsFor(top, going: going, staying: [one.id]) === one, "")

        // One is there.
        let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40), c = String(repeating: "c", count: 40)
        let snap = GitSync.Snapshot(root: "/r", head: a, branch: "main", commit: b, tree: c)
        one.background = 0
        cloud.putForTests(one.id, H.Record(session: one.id, sid: "sid-one", machine: "m", epoch: 1, cwd: "/r", transcript: "/tmp/none.jsonl", git: snap, started: Date()))
        check("cloud menu: in the cloud it can be brought back, and what works here under it can follow", says(one) == ["Bring Back to This Mac", "Send to Cloud"], "\(says(one))")
        two.state = .idle
        check("cloud menu: with nothing more to send only that", says(one) == ["Bring Back to This Mac"], "\(says(one))")
        top.state = .idle
        SidebarOrder.shared.forgetUnread()
        check("cloud family: the chat over it counts it as working", SidebarOrder.shared.workingBelow(top.id) == 1, "\(SidebarOrder.shared.workingBelow(top.id))")
        let st = model.subs.status(one)
        check("cloud family: an agent that waits for it here isn't told that it is done", st.busy && st.state == "running" && st.status.hasPrefix("Works in the cloud"), "\(st.state) \(st.status)")

        other.items.append(TItem(kind: .assistant, text: "Found three of them."))
        other.updated = Date()
        let told = cloud.kin(top, on: "m", since: Date().addingTimeInterval(-60))
        check("cloud family: a chat there hears how to wait for its sub-chats", told.contains("bin/wait.sh sid-one ") && told.contains("“unit: one”") && told.contains(one.id.uuidString), told)
        check("cloud family: and what one said that ended in this turn", told.contains("“unit: other” is done") && told.contains("Found three of them.")
              && !cloud.kin(top, on: "m", since: nil).contains("Found three") && !cloud.kin(top, on: "m", since: Date().addingTimeInterval(60)).contains("Found three"), "")
        check("cloud family: nothing to hear without any", cloud.kin(two, on: "m", since: Date().addingTimeInterval(-60)).isEmpty, "")

        let key = H.key("m", "/r")
        check("cloud family: it knows who is in a folder there", cloud.mates(key).map(\.session) == [one.id] && cloud.mates(key, but: one.id).isEmpty && cloud.mates(H.key("m", "/x")).isEmpty && cloud.ground(key) == snap, "")
        let files = cloud.clash("x\nclash files\n", key, but: top.id) ?? "", commits = cloud.clash("clash commits", key, but: top.id) ?? ""
        check("cloud family: when two don't fit it says who is there", files.hasSuffix("by “unit: one”") && commits.hasPrefix("“unit: one” made commits") && cloud.clash("ready", key, but: top.id) == nil, files + " / " + commits)

        func script(_ way: H.Way) -> String { H.prepareScript(sid: "s", epoch: 1, snap: snap, cwd: "/r", parts: 1, sub: false, way: way) }
        let ways = [script(.fresh), script(.shared), script(.joined(snap))]
        check("cloud family: only the first chat of a folder checks it out", ways.map { $0.contains("git checkout") || $0.contains("git clean") || $0.contains("read-tree -m") } == [true, false, false]
              && ways[2].contains("git apply --check") && ways.allSatisfy { $0.contains("echo ready") && $0.contains("$D/$x.new") }, "")
        check("cloud family: one that had only background work left hears that, and no long dashes", H.askedIdlePrompt.contains("left running in the background") && H.askedIdlePrompt != H.askedPrompt
              && ChatRecovery.Builder.others.contains { H.askedIdlePrompt.hasPrefix($0) } && !(H.askedIdlePrompt + told + files + commits).contains { "\u{2013}\u{2014}".contains($0) }, "")
    }

    /// Chats that share a folder there, from a project without a commit: its own scripts, run here in a second folder.
    static func familyRounds(_ check: (String, Bool, String) -> Void) async {
        typealias H = CloudHandoff
        let fm = FileManager.default
        let base = Git.realPath(fm.temporaryDirectory.path) + "/cc-family-" + UUID().uuidString.prefix(6)
        let mac = base + "/mac", there = base + "/there", runs = base + "/home/.coworker-cloud"
        for d in [mac, runs] { try? fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(atPath: base) }
        let env = stands(base)
        for (n, text) in [("run.sh", H.runner), ("wait.sh", H.waiter)] { try? text.write(toFile: base + "/" + n, atomically: true, encoding: .utf8) }
        func lay(_ sid: String, _ snap: GitSync.Snapshot, known: String?, _ way: H.Way) async -> String {
            try? fm.createDirectory(atPath: runs + "/" + sid, withIntermediateDirectories: true)
            var n = 0
            if way != .shared { n = await sent(snap, base: known, dir: runs + "/" + sid).parts }
            let text = H.prepareScript(sid: sid, epoch: 1, snap: snap, cwd: mac, parts: n, sub: false, way: way)
                .replacingOccurrences(of: H.runsDir, with: runs).replacingOccurrences(of: mac, with: there)
            let r = await Shell.run("/bin/bash", ["-c", text], env: env, cwd: base, timeout: 60)
            return (r.out + r.err).trimmed
        }
        /// The end of a run there, and its way back: W and its commit.
        func back(_ sid: String, _ snap: GitSync.Snapshot) async -> (done: GitSync.Applied, now: GitSync.Snapshot?) {
            let r = await Shell.run("/bin/bash", [base + "/run.sh", sid, "1", "pack", there], env: env, cwd: base, timeout: 60)
            let w = ((try? String(contentsOfFile: runs + "/" + sid + "/w", encoding: .utf8)) ?? "").trimmed.split(separator: " ").map(String.init)
            guard w.count == 2 else { return (.failed("no result: " + (r.out + r.err).trimmed), nil) }
            let done = await GitSync.apply(bundle: URL(fileURLWithPath: runs + "/" + sid + "/back.bundle"), snapshot: snap, id: sid, w: w[0], cloudHead: w[1])
            return (done, await GitSync.after(snap, w: w[0], cloudHead: w[1]))
        }

        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && printf '1\\n2\\n3\\n' > a.txt && echo SECRET=1 > .env", in: mac)
        guard let seed = await GitSync.headOnly(mac), let s1 = await GitSync.snapshot(cwd: mac, id: "a") else { check("family: a project without a commit can go", false, "no snapshot"); return }
        let first = await landed(seed, id: "seed", base: nil, first: true, there: there, dir: base + "/seed")
        var said = await lay("a", s1, known: seed.head, .fresh)
        var look = await sh("git status --porcelain; ls -a", in: there).out
        let born = await sh("git rev-parse -q --verify HEAD || echo unborn", in: mac).out
        check("family: a project without a commit goes there, its files open as here, and stays without one here", first.ok && said.contains("ready") && look.contains("?? a.txt") && !look.contains(".env")
              && born.contains("unborn") && s1.head == seed.head, "\(first.out) | \(said) | \(look) | \(born)")

        // The second chat comes into the folder the first one works in.
        _ = await sh("echo from a > one.txt", in: there)
        said = await lay("b", s1, known: nil, .shared)
        look = await sh("cat one.txt a.txt", in: there).out
        check("family: a second chat begins in the same files, and the first one's work stays", said.contains("ready") && look.contains("from a") && look.contains("3"), said + " | " + look)

        // The first one commits and is done, while the second is half way.
        _ = await sh("git add -A && git commit -qm 'the first one' && echo half > two.txt", in: there)
        let one = await back("a", s1)
        look = await sh("git log --format=%s; git status --porcelain; cat two.txt .env", in: mac).out
        check("family: the first one back brings its commit, and the folder as it is by then", one.done == .applied(commits: 1, files: 2) && look.hasPrefix("the first one") && look.contains("?? two.txt") && look.contains("half")
              && look.contains("SECRET=1"), "\(one.done) \(look)")
        guard let g1 = one.now else { check("family: both sides are the same again", false, ""); return }

        // Its chat goes on here; the second one ends there.
        _ = await sh("echo here > mac.txt && sed -i '' 's/^3$/three/' a.txt", in: mac)
        _ = await sh("echo whole > two.txt && sed -i '' 's/^1$/one/' a.txt", in: there)
        let two = await back("b", g1)
        look = await sh("cat two.txt mac.txt a.txt; git branch --list 'coworker/*'", in: mac).out
        check("family: the next one brings only what is new, joined with what was done here meanwhile", two.done == .applied(commits: 0, files: 2) && look == "whole\nhere\none\n2\nthree\n", "\(two.done) \(look)")
        guard let g2 = two.now else { return }

        // One follows later, after a commit here, while a third works there.
        _ = await sh("echo third > three.txt", in: there)
        _ = await sh("git add a.txt two.txt mac.txt && git commit -qm 'made here' && echo open >> mac.txt", in: mac)
        guard let s3 = await GitSync.snapshot(cwd: mac, id: "d") else { return }
        let leads = await GitSync.leads(g2.head, to: s3.head, in: mac)
        said = await lay("d", s3, known: g2.head, .joined(g2))
        look = await sh("git log -1 --format=%s; git status --porcelain; cat mac.txt three.txt a.txt", in: there).out
        check("family: one that follows brings what changed here since, and the work there stays", leads && said.contains("ready") && look.hasPrefix("made here\n") && look.contains("?? three.txt") && look.contains("here\nopen\nthird\none\n2\nthree"), said + " | " + look)

        // Both sides in the same lines.
        _ = await sh("sed -i '' 's/^2$/zwei/' a.txt", in: there)
        _ = await sh("sed -i '' 's/^2$/deux/' a.txt", in: mac)
        guard let s4 = await GitSync.snapshot(cwd: mac, id: "e") else { return }
        said = await lay("e", s4, known: s3.head, .joined(s3))
        look = await sh("cat a.txt", in: there).out
        check("family: where both changed the same lines it doesn't go, and nothing there is touched", said.contains("clash files") && look.contains("zwei") && !look.contains("deux"), said + " | " + look)
        let last = await back("d", s3)
        look = await sh("cat a.txt; ls", in: mac).out
        if case .branch(_, let why) = last.done {
            check("family: back in the same lines it waits on a branch", why.contains("same files") && look.contains("deux") && !look.contains("three.txt"), "\(last.done) \(look)")
        } else { check("family: back in the same lines it waits on a branch", false, "\(last.done) \(look)") }

        // A chat that waits there for its sub-chats.
        func put(_ sid: String, _ files: [String: String]) {
            try? fm.createDirectory(atPath: runs + "/" + sid, withIntermediateDirectories: true)
            for (n, x) in files { try? x.write(toFile: runs + "/" + sid + "/" + n, atomically: true, encoding: .utf8) }
        }
        let half = #"{"type":"assistant","message":{"content":[{"type":"text","text":"half way"}]}}"# + "\n"
        put("w1", ["status": "done\n", "run.log": half + #"{"type":"result","is_error":false,"result":"The report."}"# + "\n"])
        put("w2", ["status": "done\n", "run.log": half + #"{"type":"result","is_error":true,"result":"limit"}"# + "\n" + #"{"type":"coworker_cloud","subtype":"spent","why":"limit"}"# + "\n"])
        put("w3", ["status": "running\n", "pid": "\(getpid())\n"])
        put("w4", ["status": "running\n", "pid": "99999999\n", "run.log": half])
        var short = env
        short["CC_WAIT"] = "2"
        let out = await Shell.run("/bin/bash", [base + "/wait.sh", "w1", "w2", "w3", "w4"], env: short, cwd: base, timeout: 60).out
        let parts = out.components(separatedBy: "== ").dropFirst().map(\.trimmed)
        check("family: waiting there gives the report of each, and says who is still at work", parts.count == 4 && parts[0] == "w1\nThe report." && parts[1].contains("goes on on the Mac") && parts[1].hasSuffix("half way")
              && parts[2].contains("Still at work") && parts[3] == "w4\nhalf way", out)
    }
    /// `--handofftest family`: a chat whose agent waits for two sub-chats, all three at work in a project without a commit, goes to a
    /// throwaway machine with one pick in its menu. It has to get both reports there.
    static func familyMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("family: the key", false, ""); return }
        let machine = "cc-family-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-family-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir)
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && echo SECRET=1 > .env", in: repo)
        await model.accounts.refresh()
        func chat(_ title: String, under: AgentSession? = nil) -> AgentSession {
            let s = model.sessions.create(provider: .claude, cwd: repo, parent: under, kind: under == nil ? .root : .sub, title: title)
            s.config.model = "haiku"
            s.startedByAgent = under != nil
            return s
        }
        let nap = "python3 -c \"import time; time.sleep(40); print('slept')\""
        let top = chat("Family"), plum = chat("Plum", under: top), pear = chat("Pear", under: top), all = [top, plum, pear]
        for (s, word) in [(plum, "PLUM"), (pear, "PEAR")] {
            Task { await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: \(nap) 2) Write the word \(word) into a new file \(word.lowercased()).txt 3) Reply with one line: the word is \(word)") }
        }
        Task { await model.sessions.send(top, "You have two sub-sessions at work, “Plum” and “Pear”; each will report one word. Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: \(nap) 2) Get the reports of both sub-sessions. 3) Write both words into a new file words.txt. 4) Run this shell command: gh api user --jq .login > gh.txt; git ls-remote https://github.com/cli/cli HEAD >> gh.txt 5) Reply with one line: both words.") }
        var t0 = Date()
        func naps(_ s: AgentSession) -> Bool { s.items.contains { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep(40)") } }
        // The machine wakes meanwhile, so that the three are still at work when it is ready.
        do { try await remote.ensure(waitSeconds: 150) } catch { check("family: a machine", false, error.localizedDescription) }
        while !all.allSatisfy(naps), Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        check("family: all three are at work", all.allSatisfy(naps), "\(all.map(naps))")
        t0 = Date()
        cloud.send(top)
        while !all.allSatisfy({ cloud.records[$0.id] != nil }), Date().timeIntervalSince(t0) < 120 { try? await Task.sleep(nanoseconds: 200_000_000) }
        check("family: one pick on the chat takes all three there", all.allSatisfy { cloud.records[$0.id] != nil && $0.engine == nil }, "\(Int(Date().timeIntervalSince(t0))) s; " + all.map { s in s.items.last { $0.kind == .note }?.text ?? "-" }.joined(separator: " / "))
        while all.contains(where: cloud.inCloud), Date().timeIntervalSince(t0) < 600 { try? await Task.sleep(nanoseconds: 500_000_000) }
        for s in all { await SelfTest.waitIdle(s, seconds: 120, approve: true) }
        let notes = all.map { s in s.items.last { $0.kind == .note && $0.text.hasPrefix("Back on this Mac") }?.text ?? "-" }
        check("family: all three came back, done", notes.allSatisfy { $0.hasPrefix("Back on this Mac after the cloud turn") }, "\(Int(Date().timeIntervalSince(t0))) s; " + notes.joined(separator: " / "))
        let files = await sh("cat plum.txt pear.txt words.txt draft.txt .env; git branch --list 'coworker/*'", in: repo).out
        let said = top.items.last { $0.kind == .assistant }?.text ?? "", asked = top.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains("bin/wait.sh") }
        check("family: the chat waited for both reports there and used them", asked && said.uppercased().contains("PLUM") && said.uppercased().contains("PEAR"), "waited: \(asked); " + said.clipped(200))
        check("family: what each one made is in the files here, and nothing waits on a branch", files.contains("PLUM") && files.contains("PEAR") && files.contains("open") && files.contains("SECRET=1") && !files.contains("coworker/"), files)
        if let me = await CloudGitHub.login() {
            let there = await sh("cat gh.txt", in: repo).out
            check("family: GitHub works there with this Mac's account", there.hasPrefix(me.name + "\n") && there.contains("\tHEAD"), there.clipped(200))
            let trace = (try? await remote.exec("ls -d ~/.config/gh ~/.gitconfig ~/.git-credentials 2>/dev/null; grep -rlE 'gh[opsu]_[A-Za-z0-9]{20}' ~/.coworker-cloud ~/.claude ~/.config \(Launcher.q(repo)) 2>/dev/null", timeout: 60))?.stdout.trimmed ?? "not asked"
            check("family: and nothing of the sign-in is left on its disk", trace.isEmpty, trace)
        } else { check("family: GitHub is signed in on this Mac", false, "gh auth login") }
        for s in all { s.engine?.stop() }
        for s in all.reversed() { model.sessions.delete(s) }
        check("family: the throwaway machine is deleted", await remote.delete(), "")
    }
}
