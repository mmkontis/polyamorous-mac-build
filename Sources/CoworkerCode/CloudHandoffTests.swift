import Foundation

/// Checks for the cloud hand-off (CloudHandoff.swift, GitSync.swift, CloudRemote.swift).
///   --units                     the pure checks below (called from CloudTests.unitChecks)
///   --handofftest awake         the same without the machine's sleep before the hand-off: one start of a machine, not two
///   --handofftest back          a real turn cut off here in the middle of a command and told what a chat is told that comes back
///   --handofftest family        a chat and two sub-chats at work, sent to a throwaway machine from the chat's menu and back (CloudFamilyTests)
///   --handofftest next          a new chat marked for the cloud: its first message runs on a throwaway machine and comes back (CloudNextTests)
///   --handofftest talk          a chat at work there is written to, and a side chat and a sub-chat of it begin there (CloudTalkTests)
///   --handofftest folders       a quiet chat in a project without git, whose work lies in another folder: one click, and it goes on there (CloudFoldersTests)
///   --handofftest big PATH [PATH2]   a real project copied to a throwaway machine, and a chat in it sent there and back; PATH2 is
///                               another working copy of it. The chat changes no files.
///   --handofftest offline       the git round trip on this Mac only (two folders stand in for Mac and machine)
///   --handofftest               a real local Claude turn handed to a throwaway Agents VPS machine mid-command,
///                               continued there, followed, pulled back and applied; then a local follow-up turn.
///                               The machine (cc-handoff-test-xxxxxx) is deleted at the end. Run it with
///                               COWORKER_CODE_SUPPORT pointing at an empty folder.
extension CloudTests {
    static func handoffUnits2(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        check("hand-off: a Claude chat or sub-chat on this Mac in a repo may go",
              [SessionKind.root, .sub, .fork].allSatisfy { H.blocker(provider: .claude, local: true, hasTranscript: true, kind: $0, macOnlyTool: nil, inRepo: true) == nil }, "")
        check("hand-off: Codex, VPS, no transcript, fan-out runs, Mac-only tools and non-repos stay",
              H.blocker(provider: .codex, local: true, hasTranscript: true, kind: .root, macOnlyTool: nil, inRepo: true) != nil
              && H.blocker(provider: .claude, local: false, hasTranscript: true, kind: .root, macOnlyTool: nil, inRepo: true) != nil
              && H.blocker(provider: .claude, local: true, hasTranscript: false, kind: .root, macOnlyTool: nil, inRepo: true) != nil
              && H.blocker(provider: .claude, local: true, hasTranscript: true, kind: .fan, macOnlyTool: nil, inRepo: true) != nil
              && H.blocker(provider: .claude, local: true, hasTranscript: true, kind: .root, macOnlyTool: "driver tools", inRepo: true) != nil
              && H.blocker(provider: .claude, local: true, hasTranscript: true, kind: .root, macOnlyTool: nil, inRepo: false) != nil, "")
        func tool(_ n: String) -> TItem { var t = TItem(kind: .tool); t.toolName = n; return t }
        let used = [tool("mcp__safari-browser__click"), TItem(kind: .user, text: "go"), tool("Bash"), tool("mcp__driver__click")]
        check("hand-off: an MCP tool in this turn keeps it here (earlier turns don't)",
              H.macOnlyTool(used) == "driver tools" && H.macOnlyTool(Array(used.prefix(3))) == nil, H.macOnlyTool(used) ?? "nil")
        let list = tool("mcp__coworker-code__update_checklist"), subs = [tool("mcp__coworker-code__start_session"), tool("mcp__coworker-code__wait_for_session")], job = tool("mcp__coworker-code__create_job")
        check("hand-off: a checklist and its sub-chats don't keep a chat here; the app's other tools do",
              H.macOnlyTool([TItem(kind: .user, text: "go"), list, tool("Bash")]) == nil && H.macOnlyTool([list] + subs) == nil && H.macOnlyTool([list, job]) == "coworker-code tools"
              && H.macOnlyTool([list, tool("mcp__driver__click")]) == "driver tools", "")
        let p = H.parsePoll("running - 120\n{\"a\":1}\n{\"b\":\"é\"}\n{\"c\":")
        check("hand-off: a poll keeps only whole lines and counts their bytes",
              p == H.Poll(status: "running", exit: nil, size: 120, lines: ["{\"a\":1}", "{\"b\":\"é\"}"], consumed: 8 + 11), "\(String(describing: p))")
        // One line that is longer than a poll, and a run that ended in the middle of one: the chat stayed in the cloud for good.
        func next(_ status: String, _ size: Int, _ consumed: Int = 0, most: Int = H.chunk) -> [Int] {
            let r = H.stuck(H.Poll(status: status, exit: nil, size: size, lines: [], consumed: consumed), offset: 100, most: most)
            return [r.offset, r.most]
        }
        check("hand-off: a line longer than a poll is asked for in a bigger piece", next("running", 5_000_000) == [100, 4_000_000] && next("done", 5_000_000, most: 4_000_000) == [100, 8_000_000]
              && next("done", 90_000_000, most: 64_000_000) == [64_000_100, 64_000_000] && next("done", 5_000_000, 3_000_000, most: 8_000_000) == [100, H.chunk], "\(next("running", 5_000_000))")
        check("hand-off: half a line at the end counts once the run is over, not before", next("done", 900) == [900, H.chunk] && next("died", 900) == [900, H.chunk] && next("running", 900) == [100, H.chunk]
              && next("done", 100) == [100, H.chunk], "\(next("done", 900))")
        check("hand-off: a poll asks for as much as it is told", H.pollScript(dir: "/r", offset: 0).contains("head -c 2000000") && H.pollScript(dir: "/r", offset: 0, most: 8_000_000).contains("head -c 8000000"), "")
        check("hand-off: a finished poll reads the exit code", H.parsePoll("done 0 0\n") == H.Poll(status: "done", exit: 0, size: 0, lines: [], consumed: 0), "")
        check("hand-off: a poll hears that a file is asked for", H.parsePoll("running - 0 2\n")?.asks == 2 && H.parsePoll("running - 0\n")?.asks == 0 && H.pollScript(dir: "/r", offset: 0).contains(#"grep -c '\.ask$'"#), "")
        fullUnits(check)
        let pass = GitSync.passOver(["models/a [1].onnx", "it's.bin"])
        check("hand-off: git there passes over what stayed here", pass.contains(#"'/models/a \[1].onnx'"#) && pass.contains(#"'/it'\''s.bin'"#) && GitSync.passOver([]) == ":", pass)
        let snap = GitSync.Snapshot(root: "/Users/me/My 'Repo'", head: String(repeating: "a", count: 40), branch: "main",
                                    commit: String(repeating: "b", count: 40), tree: String(repeating: "c", count: 40))
        check("hand-off: sent there by you, neither a Mac-only tool nor a project without git holds it, and the heavy helper never does",
              H.macOnlyTool([list, tool("mcp__heavy__heavy_run")]) == nil, "")
        let plain = H.prepareScript(sid: "abc", epoch: 3, snap: nil, cwd: "/x/y", parts: 0, sub: false)
        check("hand-off: a project without git is set up without a word of git", !["git init", "git config", "checkout", "read-tree", "index-pack"].contains(where: plain.contains) && plain.contains("R='/x/y'") && plain.contains("echo ready") && plain.contains("$D/mac"), "")
        check("hand-off: the machine's day begins anew at midnight UTC", H.midnight(after: Date(timeIntervalSince1970: 86_400 * 5 + 7)) == Date(timeIntervalSince1970: 86_400 * 6), "")
        let prep = H.prepareScript(sid: "abc", epoch: 3, snap: snap, cwd: "/Users/me/My 'Repo'/app", parts: 1, sub: true)
        check("hand-off: the machine refuses a stale lease and takes epoch n+1",
              prep.contains("if [ \"$n\" -ge 3 ]") && prep.contains("echo \"cloud 3\" > \"$D/lease\""), "")
        check("hand-off: paths are quoted for the shell", prep.contains("R='/Users/me/My '\\''Repo'\\'''"), "")
        check("hand-off: the repo folder is always given back to the machine's user (git refuses root-owned ones)",
              prep.contains("sudo mkdir -p \"$R\"; sudo chown \"$(id -u):$(id -g)\" \"$R\"") && !prep.contains("[ -w \"$R\" ]"), "")
        let named = H.prepareScript(sid: "abc", epoch: 3, snap: snap, cwd: "/x", parts: 1, sub: false, name: "Alex K", email: "m@x.co")
        check("hand-off: the Mac's git identity goes along so the cloud can commit",
              named.contains("git config user.name 'Alex K'; git config user.email 'm@x.co'")
              && prep.contains("git config user.name 'Coworker Code'"), "")
        check("hand-off: the runner starts only under its own lease",
              H.runner.contains("= \"cloud $epoch\" ]; }") && H.runner.contains("if ! mine; then put status refused") && H.runner.contains("--resume \"$sid\""), "")
        check("hand-off: the runner forgets the token before packing the result",
              H.runner.range(of: "unset CLAUDE_CODE_OAUTH_TOKEN")!.lowerBound < H.runner.range(of: "git bundle create")!.lowerBound, "")
        check("hand-off: env files and keys never go", GitSync.excludes.contains(":(exclude,glob)**/.env")
              && GitSync.excludes.contains(":(exclude,glob)**/.env.*") && GitSync.excludes.contains(":(exclude,glob)**/*.pem"), "")
    }

    // MARK: --handofftest

    static func sh(_ cmd: String, in dir: String) async -> ShellResult {
        await Shell.run("/bin/bash", ["-c", cmd], env: Shell.baseEnv(), cwd: dir, timeout: 120)
    }

    /// The git round trip on this Mac: a repo with edits, new files and an env file goes to a second folder the way
    /// the machine receives it, gets a commit and an edit there, and comes back; then again with the Mac's files
    /// changed meanwhile (it must land on a branch).
    static func gitRoundTrip(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default
        let base = Git.realPath(fm.temporaryDirectory.appendingPathComponent("cc-gitsync-" + String(UUID().uuidString.prefix(6))).path)
        let mac = base + "/mac", cloud = base + "/cloud"
        try? fm.createDirectory(atPath: mac, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: base) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo one > a.txt && git add . && git commit -qm c1 && echo two >> a.txt && echo new > draft.txt && echo SECRET=1 > .env && git add draft.txt", in: mac)
        let statusBefore = await sh("git status --porcelain", in: mac).out
        guard let snap = await GitSync.snapshot(cwd: mac, id: "t1") else { check("git: snapshot", false, "nil"); return }
        let statusAfter = await sh("git status --porcelain", in: mac).out
        check("git: the snapshot leaves the Mac's status and staging alone", statusBefore == statusAfter, statusAfter)
        let l = await landed(snap, id: "t1", base: nil, first: true, there: cloud, dir: base + "/run")
        check("git: the project goes over in parts and lands as a repository", l.ok && l.parts > 1, "\(l.parts) \(l.out)")
        _ = await sh("\(GitSync.checkout(snap)); git config user.email t@t; git config user.name t; git diff --binary \(snap.head) \(snap.commit) | git apply", in: cloud)
        let cloudStatus = await sh("git status --porcelain; cat a.txt; ls -a", in: cloud).out
        check("git: the machine sees the same uncommitted changes, without the env file",
              cloudStatus.contains(" M a.txt") && cloudStatus.contains("draft.txt") && cloudStatus.contains("two") && !cloudStatus.contains(".env"), cloudStatus)
        // The agent's work there: a commit and an uncommitted edit, then W and its bundle, as the runner does.
        let w = await sh("""
        git -c user.name=a -c user.email=a@a commit -qam 'cloud commit' && echo cloudline >> a.txt && echo more > b.txt
        idx=$(mktemp); cp .git/index $idx; GIT_INDEX_FILE=$idx git add -A; t=$(GIT_INDEX_FILE=$idx git write-tree)
        w=$(git -c user.name=cc -c user.email=cc@l commit-tree $t -p HEAD -m w); git update-ref refs/coworker/w/t1 $w
        git bundle create -q ../back.bundle refs/coworker/w/t1 ^\(snap.head) && echo "$w $(git rev-parse HEAD)"
        """, in: cloud).out.trimmed.split(separator: " ").map(String.init)
        guard w.count == 2 else { check("git: the cloud's result", false, w.joined(separator: " ")); return }
        let applied = await GitSync.apply(bundle: URL(fileURLWithPath: base + "/back.bundle"), snapshot: snap, id: "t1", w: w[0], cloudHead: w[1])
        let after = await sh("git log --oneline -1; cat a.txt; ls -a; cat .env", in: mac).out
        check("git: back on the Mac the cloud's commit is on HEAD and its edits in the files, the env file untouched",
              applied == .applied(commits: 1, files: 2) && after.contains("cloud commit") && after.contains("cloudline") && after.contains("b.txt")
              && after.contains("SECRET=1"), "\(applied) \(after)")
        // Again, with the Mac's files changed meanwhile: nothing is applied, the work waits on a branch.
        guard let snap2 = await GitSync.snapshot(cwd: mac, id: "t2") else { return }
        _ = await sh("echo local-edit >> a.txt", in: mac)
        _ = await sh("git fetch -q ../mac refs/coworker/handoff/t2 && git checkout -q -f -B main \(snap2.head) 2>/dev/null; git -c user.name=a -c user.email=a@a commit -q --allow-empty -m noop; idx=$(mktemp); cp .git/index $idx; echo z > z.txt; GIT_INDEX_FILE=$idx git add -A; t=$(GIT_INDEX_FILE=$idx git write-tree); w=$(git -c user.name=cc -c user.email=cc@l commit-tree $t -p HEAD -m w); git update-ref refs/coworker/w/t2 $w; git bundle create -q ../back2.bundle refs/coworker/w/t2 ^\(snap2.head); echo \"$w $(git rev-parse HEAD)\" > ../w2", in: cloud)
        let w2 = ((try? String(contentsOfFile: base + "/w2", encoding: .utf8)) ?? "").trimmed.split(separator: " ").map(String.init)
        if w2.count == 2 {
            let r = await GitSync.apply(bundle: URL(fileURLWithPath: base + "/back2.bundle"), snapshot: snap2, id: "t2", w: w2[0], cloudHead: w2[1])
            let tree = await sh("cat a.txt; git branch --list 'coworker/*'", in: mac).out
            if case .branch(let name, _) = r {
                check("git: with the Mac's files changed, the cloud's work goes to a branch and the files stay",
                      tree.contains("local-edit") && tree.contains(name) && !FileManager.default.fileExists(atPath: mac + "/z.txt"), "\(r)")
            } else {
                check("git: with the Mac's files changed, the cloud's work goes to a branch and the files stay", false, "\(r) \(tree)")
            }
        } else {
            check("git: second round result", false, w2.joined(separator: " "))
        }
    }

    /// The Agents VPS key and address from the HumanlikeAI env file, held in memory only (never saved to the Keychain
    /// from a developer build: that would replace the installed app's item).
    static func agentsKey() -> (url: String, key: String)? {
        // Another service than the one in use, to try a new version of it: CC_AGENTS_URL, and a file with its key.
        let env = ProcessInfo.processInfo.environment
        if let url = env["CC_AGENTS_URL"], let f = env["CC_AGENTS_KEY_FILE"], let key = try? String(contentsOfFile: f, encoding: .utf8).trimmed { return (url, key) }
        // The same files AgentsVPS.importFromEnvFiles reads: the main checkout first, then its worktrees.
        let root = Paths.home + "/Projects/HumanlikeAI"
        var files = [root + "/Humanlike-node/.env.local", root + "/.env.local"]
        if let wt = try? FileManager.default.contentsOfDirectory(atPath: root + "/.claude/worktrees") {
            files += wt.sorted().map { "\(root)/.claude/worktrees/\($0)/Humanlike-node/.env.local" }
        }
        for f in files {
            guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { continue }
            var key: String?, url: String?
            for line in text.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                func value(_ n: String) -> String? {
                    l.hasPrefix(n + "=") ? String(l.dropFirst(n.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")) : nil
                }
                if let v = value("HUMANLIKE_AGENTS_KEY"), !v.isEmpty { key = v }
                if let v = value("HUMANLIKE_AGENTS_URL"), !v.isEmpty { url = v }
            }
            if let key { return (url ?? AgentsVPS.defaultURL, key) }
        }
        return nil
    }

    static func handoffTest() async {
        var fails = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { fails += 1 }
            log("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : ": " + detail.replacingOccurrences(of: "\n", with: " | ").clipped(400))")
        }
        func finish() async -> Never {
            log(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            exit(fails == 0 ? 0 : 1)
        }
        // Alone with the machine: its scripts have been checked before.
        if CommandLine.arguments.contains("only") { if CommandLine.arguments.contains("grow") { await growMachine(check) } else { await aloneMachine(check) }; await finish() }
        await gitRoundTrip(check)
        await runnerRounds(check)
        await again(check)
        await familyRounds(check)
        await gitHubRounds(check)
        await talk(check)
        await folderRounds(check)
        await talkRounds(check)
        await aloneRounds(check)
        await fullRounds(check)
        await growRounds(check)
        if CommandLine.arguments.contains("offline") { await finish() }

        if CommandLine.arguments.contains("family") { await familyMachine(check); await finish() }
        if CommandLine.arguments.contains("next") { await nextMachine(check); await finish() }
        if CommandLine.arguments.contains("alone") { await aloneMachine(check); await finish() }
        if CommandLine.arguments.contains("grow") { await growMachine(check); await finish() }
        if CommandLine.arguments.contains("talk") { await talkMachine(check); await finish() }
        if CommandLine.arguments.contains("folders") { await folderMachine(check); await finish() }
        if CommandLine.arguments.contains("project") { await projectMachine(check); await finish() }
        if CommandLine.arguments.contains("back") { await backRound(check); await finish() }
        if let i = CommandLine.arguments.firstIndex(of: "big") { await bigRound(check, Array(CommandLine.arguments.dropFirst(i + 1).filter { $0.hasPrefix("/") })); await finish() }

        guard let (url, key) = agentsKey() else { check("Agents VPS key in Humanlike-node/.env.local", false); await finish() }
        let machine = "cc-handoff-test-" + String(UUID().uuidString.prefix(6)).lowercased()
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        CloudHandoff.shared.remoteOverride = remote
        log("throwaway machine: \(machine) on \(url)")
        let model = AppModel.shared
        let fm = FileManager.default
        // Made first: realpath only resolves /var to /private/var (the path the machine uses) for a folder that exists.
        let repoDir = fm.temporaryDirectory.appendingPathComponent("cc-handofftest-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: repoDir, withIntermediateDirectories: true)
        let repo = Git.realPath(repoDir)
        var made = false
        defer { try? fm.removeItem(atPath: repo) }
        do {
            var t0 = Date()
            try await remote.ensure(waitSeconds: 150)
            made = true
            log(String(format: "machine started in %.1fs", Date().timeIntervalSince(t0)))
            let v = try await remote.exec("claude --version; git --version; sudo -n true && echo sudo-ok", timeout: 60)
            let localV = await Shell.run(Shell.which("claude") ?? "claude", ["--version"], timeout: 20).out.trimmed
            log("machine: \(v.stdout.trimmed.replacingOccurrences(of: "\n", with: " · ")) · this Mac: \(localV)")
            check("the machine has passwordless sudo (for the Mac's path)", v.stdout.contains("sudo-ok"))

            // A repo with a commit, an uncommitted edit, a new file and an env file.
            try? fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
            _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo 'hello' > README.md && git add . && git commit -qm init && echo 'uncommitted line' >> README.md && echo 'draft' > draft.txt && echo 'SECRET=do-not-send' > .env", in: repo)
            await model.accounts.refresh()
            let s = model.sessions.create(provider: .claude, cwd: repo, title: "Hand-off test")
            s.config.model = "haiku"
            await model.sessions.send(s, "Reply with exactly the word READY.")
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            let acct = model.accounts.account(s.accountId)
            log("account: \(acct?.label ?? "none") · session \(s.engineId ?? "-")")
            check("a first local turn made a transcript", s.engineId != nil && !s.state.busy)
            if let a = acct { check("the account has a sign-in the cloud can use", await CloudHandoff.shared.token(for: a) != nil) }
            // Asleep, as it usually is when the lid closes: the hand-off wakes it.
            // (`awake`: not this time. A wake counts as a start, and the service allows six an hour.)
            if !CommandLine.arguments.contains("awake") {
                _ = try? await AgentsVPS.call(url, key, "POST", "/v1/machines/\(machine)/sleep", body: [String: Any](), timeout: 120)
                log("machine put to sleep: \(await remote.state() ?? "?")")
            }

            await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground (not in the background): python3 -c \"import time; time.sleep(25); print('slept')\" 2) Append a line with the word cloud to notes.txt (create it). 3) Commit every change in the repository with git, message: cloud work. 4) Reply with exactly DONE.")
            t0 = Date()
            while Date().timeIntervalSince(t0) < 90 {
                if s.items.contains(where: { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep(25)") }) { break }
                if !s.state.busy { break }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            check("the turn is inside its command when the Mac 'sleeps'", s.state.busy, "\(s.state)")
            let sid = s.engineId ?? ""
            t0 = Date()
            // The run's first sign-in is one Anthropic refuses: the machine has to go on with the second, the real one.
            if let a = acct, let real = await CloudHandoff.shared.token(for: a) {
                CloudHandoff.shared.signInsForTests = [(a, "sk-ant-oat01-refused-on-purpose", "a sign-in made up for this test"), (a, real.value, real.source)]
            }
            // What the sleep notice runs, with the setting on (this developer build's own defaults, reset below).
            UserDefaults.standard.set(true, forKey: CloudPrefs.handoff)
            await SleepGuard.shared.stopForSleep()
            let stay = CloudHandoff.shared.inCloud(s) ? [] : [s]
            let took = Date().timeIntervalSince(t0)
            let last = s.items.filter { $0.kind == .note }.suffix(3).map(\.text).joined(separator: " / ")
            check("the hand-off fits in the sleep window", stay.isEmpty && took < SleepGuard.budget, String(format: "%.1fs · %@", took, last))
            check("the session is in the cloud and no local CLI runs for it", CloudHandoff.shared.inCloud(s) && s.engine == nil && !s.state.busy)
            let local = await Shell.run("/bin/ps", ["-axo", "command="], timeout: 10).out
            check("no claude process on this Mac resumes it", !local.split(separator: "\n").contains { $0.contains("claude") && $0.contains(sid) && !$0.contains("CoworkerCode") })
            let thereOut = try await remote.exec("cd \(Launcher.q(repo)) && git status --porcelain && cat README.md && ls -a && cat ~/.coworker-cloud/\(sid)/lease", timeout: 30)
            let there = thereOut.stdout + (thereOut.ok ? "" : " [exit \(thereOut.code)] " + thereOut.stderr.trimmed.suffixClipped(300))
            check("the machine has the repo at the Mac's path, uncommitted edit and new file, no env file",
                  there.contains(" M README.md") && there.contains("uncommitted line") && there.contains("draft.txt") && !there.contains(".env"), there)
            check("the machine holds the lease for epoch 1", there.contains("cloud 1"), there)
            await model.sessions.send(s, "This should wait.")
            check("a message typed meanwhile waits instead of starting a local CLI", s.engine == nil && s.upNext.contains { $0.text == "This should wait." })

            // The Mac "wakes": follow the cloud run to its end and take it back.
            t0 = Date()
            // What the wake notice runs: follow every session in the cloud.
            CloudHandoff.shared.macWoke()
            while CloudHandoff.shared.inCloud(s) && Date().timeIntervalSince(t0) < 420 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            log(String(format: "cloud turn followed and pulled back in %.0fs", Date().timeIntervalSince(t0)))
            let back = s.items.last { $0.kind == .note && $0.text.hasPrefix("Back on this Mac") }?.text ?? ""
            let passed = s.items.first { $0.kind == .note && $0.text.contains("still in the cloud") }?.text ?? ""
            check("the refused sign-in passed the turn on to the next one, on the machine", passed.contains("sign-in ran out in the cloud") && !s.items.contains { $0.kind == .error }, passed)
            check("the session came back", !CloudHandoff.shared.inCloud(s) && !back.isEmpty, back)
            check("the cloud turn showed in the chat", s.items.contains { $0.kind == .assistant && $0.text.contains("DONE") }
                  || s.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains("notes.txt") })
            let mac = await sh("git log --oneline | head -3; cat notes.txt; git status --porcelain; cat .env", in: repo).out
            check("the cloud's commit and files are on the Mac, the env file untouched",
                  mac.contains("cloud work") && mac.contains("cloud") && mac.contains("SECRET=do-not-send"), mac)
            if let a = acct, let path = CloudHandoff.transcriptPath(home: a.home, sid: sid, cwd: repo) {
                let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                check("the local transcript has the cloud turn", text.contains("moved to a cloud machine"))
            } else {
                check("the local transcript has the cloud turn", false, "transcript not found")
            }
            let lease = try await remote.exec("cat ~/.coworker-cloud/\(sid)/lease", timeout: 30).stdout.trimmed
            check("the lease is back with the Mac (epoch 2)", lease == "mac 2" && CloudHandoff.shared.lease(sid) == 2, lease)
            // Never two agents: the runner started again under the old epoch refuses.
            _ = try await remote.exec("bash ~/.coworker-cloud/bin/run.sh \(Launcher.q(sid)) 1; cat ~/.coworker-cloud/\(sid)/status", timeout: 60)
            let st = try await remote.exec("cat ~/.coworker-cloud/\(sid)/status; pgrep -fa -- '--resume \(sid)' || true", timeout: 30).stdout
            check("a run under a stale epoch refuses to start", st.hasPrefix("refused") && !st.contains("claude -p"), st)

            // Asked for with Send to Cloud, and no sign-in works over there: it comes back in the middle of the turn and goes on here.
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            if let a = acct { CloudHandoff.shared.signInsForTests = [(a, "sk-ant-oat01-refused-on-purpose", "a sign-in made up for this test")] }
            await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(20); print('slept again')\" 2) Append a line with the word home to notes.txt. 3) Reply with exactly HOME.")
            t0 = Date()
            while Date().timeIntervalSince(t0) < 90, s.state.busy, !s.items.contains(where: { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep(20)") }) {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            CloudHandoff.shared.send(s)
            t0 = Date()
            while !CloudHandoff.shared.inCloud(s), Date().timeIntervalSince(t0) < 60 { try? await Task.sleep(nanoseconds: 200_000_000) }
            check("Send to Cloud takes a working chat there", CloudHandoff.shared.inCloud(s), s.items.last { $0.kind == .note }?.text ?? "")
            while CloudHandoff.shared.inCloud(s), Date().timeIntervalSince(t0) < 180 { try? await Task.sleep(nanoseconds: 500_000_000) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await SelfTest.waitIdle(s, seconds: 180, approve: true)
            let home = s.items.last { $0.kind == .note && $0.text.hasPrefix("Back on this Mac") }?.text ?? ""
            let notes = await sh("cat notes.txt", in: repo).out
            check("with no sign-in left it came back, went on here by itself and finished the task",
                  home.contains("It goes on here") && notes.contains("home") && s.engineId == sid && s.items.last { $0.kind == .assistant }?.text.contains("HOME") == true,
                  s.items.filter { $0.kind == .note }.suffix(3).map(\.text).joined(separator: " / ") + " | " + notes + " | " + (s.items.last { $0.kind == .assistant }?.text ?? "").clipped(80))
            CloudHandoff.shared.signInsForTests = nil

            // Killed over there in the middle of its work, as by a machine that restarts: what it had done comes back and it goes on here.
            await model.sessions.send(s, "Do these steps in order. 1) Append a line with the word early to notes.txt. 2) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(20); print('third')\" 3) Append a line with the word late to notes.txt. 4) Reply with exactly LATE.")
            t0 = Date()
            while Date().timeIntervalSince(t0) < 90, s.state.busy, !s.items.contains(where: { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("'third'") }) {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            CloudHandoff.shared.send(s)
            t0 = Date()
            while CloudHandoff.shared.records[s.id] == nil, Date().timeIntervalSince(t0) < 60 { try? await Task.sleep(nanoseconds: 200_000_000) }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let sent = s.items.last { $0.kind == .note && $0.text.hasPrefix("Sent to the cloud") }?.text ?? ""
            let killed = try await remote.exec("pkill -9 -f '[r]un.sh \(sid)'; pkill -9 -x claude; sleep 0.5; cat ~/.coworker-cloud/\(sid)/status", timeout: 30).stdout.trimmed
            while CloudHandoff.shared.inCloud(s), Date().timeIntervalSince(t0) < 180 { try? await Task.sleep(nanoseconds: 500_000_000) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await SelfTest.waitIdle(s, seconds: 180, approve: true)
            let all = await sh("cat notes.txt", in: repo).out
            check("killed over there in the middle of its work, it comes back, goes on here and finishes", killed == "running" && all.contains("early") && all.contains("late")
                  && s.items.contains { $0.kind == .note && $0.text.contains("the run in the cloud was cut off. It goes on here") } && s.engineId == sid,
                  "\(killed) | " + sent + " / " + (s.items.last { $0.kind == .note }?.text ?? "") + " | " + all)

            // A run whose process is gone while the file still says "running" (a machine that restarted under it).
            let dead = "D=~/.coworker-cloud/dead; mkdir -p $D; echo running > $D/status; echo 999999 > $D/pid; echo '{}' > $D/run.log; "
            let died = try await remote.exec(dead + CloudHandoff.pollScript(dir: CloudHandoff.runsDir + "/dead", offset: 0), timeout: 30)
            check("a run whose process is gone reads as died, not as running for ever", died.stdout.hasPrefix("died - 3"), died.stdout + died.stderr)

            // Back home: the queued message goes out, then a follow-up runs locally on the same session.
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            await model.sessions.send(s, "In one short line: which words did you append to notes.txt, in order?")
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            let answer = s.items.last { $0.kind == .assistant }?.text ?? ""
            check("a follow-up runs locally on the same session and remembers the cloud turn",
                  s.engineId == sid && answer.lowercased().contains("cloud"), answer.clipped(160))
            s.engine?.stop()
            model.sessions.delete(s)
        } catch {
            check("no errors", false, error.localizedDescription)
        }
        UserDefaults.standard.removeObject(forKey: CloudPrefs.handoff)
        if made {
            let gone = await remote.delete()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            // Gone from the owner's list (a GET on a deleted key answers "new": the service would start it afresh).
            let list = (try? await AgentsVPS.call(url, key, "GET", "/v1/machines?owner=" + remote.owner, timeout: 30)) as? JSON
            let left = (list?.a("machines") ?? []).compactMap { ($0 as? JSON)?.s("key") }
            check("the throwaway machine is deleted", gone && !left.contains(machine), "delete=\(gone) still listed: \(left)")
        }
        await finish()
    }
}
