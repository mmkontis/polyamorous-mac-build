import Foundation

/// Checks for a chat in the cloud whose account runs out over there (CloudRelay.swift).
///   --units                   the rules, and the lines of a run read as the app reads them; no agent starts
///   --handofftest offline     the machine's own script, run here with a stand-in for `claude`
///   --handofftest             on a real machine, with a first sign-in that Anthropic really refuses
extension CloudTests {
    static func relayUnits(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        Prefs.registerDefaults()
        let cloud = H.shared, model = AppModel.shared, store = model.sessions, usage = model.usage
        func look(_ id: String, _ usable: Bool, out: Bool = false) -> H.Look { H.Look(id: id, usable: usable, out: out) }
        check("relay: its own account first, then the others with room as routing has them",
              H.line(own: "b", moves: true, looks: [look("a", true), look("b", true), look("c", false, out: true), look("d", true)]) == ["b", "a", "d"], "")
        check("relay: nearly full, its own goes last; out, not at all",
              H.line(own: "b", moves: true, looks: [look("a", true), look("b", false)]) == ["a", "b"]
              && H.line(own: "b", moves: true, looks: [look("a", true), look("b", false, out: true)]) == ["a"], "")
        check("relay: a pinned chat uses its own account only, and none when that is out",
              H.line(own: "b", moves: false, looks: [look("a", true), look("b", true)]) == ["b"]
              && H.line(own: "b", moves: false, looks: [look("a", true), look("b", false, out: true)]).isEmpty, "")

        // Three accounts, as in LimitSwitchTests; the chat is in the cloud, on the first.
        let home = NSTemporaryDirectory() + "cc-relay-units-" + UUID().uuidString.prefix(6)
        func acct(_ n: String) -> Account { Account(id: "claude:" + home + "/" + n, provider: .claude, home: home + "/" + n, host: nil, name: n, email: n + "@test.example") }
        let red = acct("red"), green = acct("green"), blue = acct("blue")
        let saved = model.accounts.setForTests([red, green, blue]), snaps = usage.snapshots, hook = store.limitMoveHook
        let now = Date()
        var moves = 0, went: [String] = [], made: [AgentSession] = []
        store.limitMoveHook = { _, _ in moves += 1 }
        cloud.goOnHook = { went.append($1) }
        defer {
            for s in made { cloud.putForTests(s.id, nil); store.delete(s) }
            model.accounts.restoreForTests(saved); usage.snapshots = snaps; store.limitMoveHook = hook; cloud.goOnHook = nil
        }
        func fresh() {
            for a in [red, green, blue] {
                usage.snapshots[a.id] = LimitSnapshot(at: now, windows: [LimitWindow(key: "five_hour", label: "5h", used: 40, resetsAt: now.addingTimeInterval(7200), minutes: 300)],
                                                      plan: nil, status: "allowed", error: nil, source: "session")
            }
            (moves, went) = (0, [])
        }
        func chat(_ accounts: [Account]) -> (AgentSession, ClaudeEngine) {
            let s = store.create(provider: .claude, cwd: "/tmp", accountId: red.id, title: "Relay")
            (s.autoAccount, s.engineId, s.quiet) = (true, "sid-" + UUID().uuidString, true)
            made.append(s)
            cloud.putForTests(s.id, H.Record(session: s.id, sid: s.engineId!, machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: now,
                                             home: red.id, accounts: accounts.map(\.id), at: 0))
            return (s, ClaudeEngine(session: s))
        }
        func read(_ s: AgentSession, _ e: ClaudeEngine, _ lines: [String]) { for l in lines where !cloud.heard(l, s) { e.replay(l) } }
        let limit = "You've hit your 5-hour limit"
        // "type" isn't first in the result line of today's CLI.
        let full = [#"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour","utilization":1.01,"resetsAt":\#(Int(now.timeIntervalSince1970) + 3600)}}"#,
                    #"{"type":"assistant","message":{"id":"m2","model":"<synthetic>","content":[{"type":"text","text":"\#(limit)"}]}}"#,
                    #"{"duration_api_ms":0,"type":"result","subtype":"success","is_error":true,"result":"\#(limit)","num_turns":1}"#]
        func moved(_ why: String, _ to: Int) -> String { #"{"type":"coworker_cloud","subtype":"moved","why":"\#(why)","to":\#(to)}"# }
        func spent(_ why: String) -> String { #"{"type":"coworker_cloud","subtype":"spent","why":"\#(why)"}"# }
        let works = [#"{"type":"assistant","message":{"id":"m3","model":"claude","content":[{"type":"text","text":"All done over there."}]}}"#,
                     #"{"duration_api_ms":9,"type":"result","subtype":"success","is_error":false,"result":"All done over there.","num_turns":3}"#]
        func out(_ a: Account) -> Bool { Router.outlooks(provider: .claude).first { $0.account.id == a.id }?.usable == false }

        fresh()
        var (s, e) = chat([red, green])
        read(s, e, full)
        check("relay: at a limit in the cloud nothing moves on this Mac, and nothing of it shows",
              moves == 0 && s.accountId == red.id && !s.limitMoving && s.held == nil && s.banner == nil && s.items.isEmpty, "\(moves) \(s.items.map(\.text)) \(s.banner ?? "-")")
        check("relay: routing hears of it", out(red) && !out(green), "")
        read(s, e, [moved("limit", 1)])
        check("relay: the chat says who has it now", s.items.map(\.text) == ["red@test.example hit its limit. green@test.example has it from here, still in the cloud."]
              && s.items.last?.meta[NapRow.key] == "red@test.example" && cloud.account(of: s) == green.id, "\(s.items.map(\.text))")
        read(s, e, works)
        let r = cloud.records[s.id]!
        check("relay: the next account's answer shows, and that turn is done",
              s.items.contains { $0.kind == .assistant && $0.text == "All done over there." } && H.unfinished(r, exit: 0, fate: .ended, names: ["a", "b"]) == nil, "\(r)")

        // The second one is out too: its limit is its own, and the chat comes back.
        fresh()
        (s, e) = chat([red, green])
        read(s, e, full + [moved("limit", 1)] + full + [spent("limit")])
        let both = cloud.records[s.id]!
        check("relay: each limit counts for the account that hit it", out(red) && out(green) && !out(blue) && moves == 0, "")
        check("relay: with none left it is to go on here, and says why",
              both.spent == "limit" && H.unfinished(both, exit: 1, fate: .ended, names: ["red", "green"]) == "red and green hit their usage limits there", "\(both)")
        cloud.putForTests(s.id, nil)
        cloud.goOnHere(s, "Go on", limit: both.said)
        check("relay: back here it goes on at once when an account has room", went == ["Go on"] && s.held == nil, "\(went) \(String(describing: s.held))")
        usage.markLimited(blue.id, text: nil, now: now)
        went = []
        cloud.goOnHere(s, "Go on later", limit: both.said)
        check("relay: with every account out it goes on by itself after the first reset", went.isEmpty && s.held?.text == "Go on later" && s.held?.say != nil
              && (s.held?.until ?? now) > now.addingTimeInterval(60), "\(String(describing: s.held))")
        s.held = nil
        s.persistent = true
        s.goal = Goal(text: "It is live")
        cloud.goOnHere(s, "Go on for the goal", limit: both.said)
        check("relay: a goal waits by its own clock and hears what happened", s.held == nil && s.goal?.state == .waiting && s.movedNote?.contains("Go on for the goal") == true,
              "\(String(describing: s.goal?.state)) \(s.movedNote ?? "-")")

        // A sign-in that ended over there.
        fresh()
        (s, e) = chat([red, green])
        let refused = "Failed to authenticate. API Error: 401 OAuth access token is invalid."
        let badKey = [#"{"type":"assistant","message":{"id":"m4","model":"<synthetic>","content":[{"type":"text","text":"\#(refused)"}]}}"#,
                      #"{"duration_api_ms":0,"type":"result","subtype":"success","is_error":true,"result":"\#(refused)","num_turns":1}"#]
        read(s, e, badKey + [moved("signin", 1)])
        check("relay: a sign-in that ran out there passes the chat on without an error, and its account keeps its room",
              s.items.map(\.text) == ["red@test.example's sign-in ran out in the cloud. green@test.example has it from here, still in the cloud."] && !out(red), "\(s.items.map(\.text))")
        // Ten failed calls over there say nothing about this Mac's network.
        for i in 1...11 { read(s, e, [#"{"type":"system","subtype":"api_retry","attempt":\#(i),"error_status":529}"#]) }
        check("relay: failed calls over there don't pause the chat here", !s.netPaused && cloud.records[s.id]?.tired == true, "")

        // How a run can end.
        var one = cloud.records[s.id]!
        (one.spent, one.closed, one.tired) = (nil, nil, nil)
        check("relay: a run that was cut off, never began or is lost goes on here", H.unfinished(one, exit: 137, fate: .ended, names: []) != nil
              && H.unfinished(one, exit: nil, fate: .refused, names: []) != nil && H.unfinished(one, exit: nil, fate: .lost, names: []) != nil, "")
        one.closed = true
        check("relay: one that ended with an error of its own stays, as here", H.unfinished(one, exit: 1, fate: .ended, names: []) == nil, "")
        (one.stopped, one.spent) = (true, "limit")
        check("relay: after Stop it stays", H.unfinished(one, exit: 143, fate: .ended, names: []) == nil, "")

        // On its way there, its own CLI says the limit: the turn ends as ever, and nothing moves.
        fresh()
        (s, e) = chat([red])
        cloud.putForTests(s.id, nil)
        cloud.leaving.insert(s.id)
        store.limitHit(s, text: limit)
        cloud.leaving.remove(s.id)
        check("relay: a limit on the way there moves nothing here, and routing hears of it", moves == 0 && out(red) && s.held == nil, "")

        let old = #"{"session":"\#(UUID().uuidString)","sid":"x","machine":"m","epoch":1,"cwd":"/","transcript":"/t","started":0,"offset":5,"queuePaused":false}"#
        check("relay: a record an earlier build made still reads", (try? JSONDecoder().decode(H.Record.self, from: Data(old.utf8)))?.offset == 5, "")
        let words = [H.movedPrompt, H.backPrompt("x", ["y"]), H.askedPrompt, H.stayedPrompt]
        check("relay: what the app tells the agent is never taken for yours", words.allSatisfy { w in ChatRecovery.Builder.others.contains { w.hasPrefix($0) } }, "")
        check("relay: whatever cut a command off, the agent hears that nobody declined it", (words + [H.cloudPrompt, SleepGuard.resumePrompt]).allSatisfy { $0.contains(H.notDeclined) }, "")
        check("relay: over there the agent hears of the machine's own Chrome", [H.cloudPrompt, H.askedPrompt].allSatisfy { $0.contains(H.ownChrome) }, "")
        check("relay: back here the agent hears that commands run on the Mac, and what stayed there", H.homeNote.hasPrefix("(From Coworker Code, not from the user.)") && [H.homeNote, H.backPrompt("x", [])].allSatisfy { $0.contains(H.stayedThere) }
              && !H.backPrompt("x", [], lost: "y").contains(H.stayedThere), "")
        check("relay: no long dashes in what is said", !(words.joined() + H.homeNote + s.items.map(\.text).joined()).contains { "\u{2013}\u{2014}".contains($0) }, "")
    }

    // MARK: the machine's own script

    /// The runner, run on this Mac in a folder of its own: `claude` is a stand-in that does what its sign-in's name says.
    static func runnerRounds(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default
        let base = Git.realPath(fm.temporaryDirectory.path) + "/cc-runner-" + UUID().uuidString.prefix(6)
        let bin = base + "/bin", repo = base + "/repo"
        for d in [bin, repo] { try? fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(atPath: base) }
        let stand = #"""
        #!/bin/bash
        IFS= read -r line
        echo "$CLAUDE_CODE_OAUTH_TOKEN keys:$(env | grep -c '^CC_KEYS') $(sed -E 's/.*"text": "([A-Z]+)".*/\1/' <<< "$line")" >> "$HOME/calls"
        [ -z "$UNIT_KEY" ] || echo "$UNIT_KEY" > "$HOME/own"
        end() { printf '{"duration_api_ms":0,"type":"result","subtype":"success","is_error":%s,"result":"%s","usage":{}}\n' "$1" "$2"; }
        case "$CLAUDE_CODE_OAUTH_TOKEN" in
          full*) echo "$CLAUDE_CODE_OAUTH_TOKEN was here" >> work.txt; end true "You've hit your 5-hour limit · resets 6:40pm (Europe/Athens)"; exit 1;;
          extra*) echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected"}}'; end true "You're out of extra usage"; exit 1;;
          bad*) end true "Failed to authenticate. API Error: 401 OAuth access token is invalid."; exit 1;;
          api*) end true "API Error: 500 Internal server error, no usage recorded"; exit 1;;
          dies*) echo half >> work.txt; kill -9 $$;;
          *) echo "$CLAUDE_CODE_OAUTH_TOKEN did it" >> work.txt; end false "I hit the rate limit tests: usage reached 100%";;
        esac
        """#
        for (n, t) in [("claude", stand), ("flock", "#!/bin/bash\nexit 0\n"), ("run.sh", CloudHandoff.runner), ("talk.py", CloudHandoff.talker), ("point.py", CloudHandoff.pointer), ("mend.py", CloudHandoff.mender)] {
            try? t.write(toFile: bin + "/" + n, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/" + n)
        }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo one > a.txt && git add . && git commit -qm c1", in: repo)
        func run(_ name: String, keys: [String], lease: String = "cloud 1", stop: Bool = false, pack: Bool = false) async -> (calls: [String], log: String, exit: String, status: String, packed: Bool, work: String) {
            let home = base + "/" + name, d = home + "/.coworker-cloud/sid"
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            _ = await sh("git checkout -q -f main && git clean -fdq && git rev-parse HEAD > \(Launcher.q(d))/base && echo '\(lease)' > \(Launcher.q(d))/lease" + (stop ? " && touch \(Launcher.q(d))/stop" : "")
                         + (pack ? " && echo half > work.txt && echo running > \(Launcher.q(d))/status" : ""), in: repo)
            var env = Shell.baseEnv()
            for k in env.keys where k.hasPrefix("CLAUDE") || k.hasPrefix("ANTHROPIC") { env[k] = nil }
            env["HOME"] = home
            env["PATH"] = bin + ":/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin"
            if !pack { env.merge(["CC_CWD": repo, "CC_REPO": repo, "CC_PROMPT": "FIRST", "CC_MOVED": "NEXT", "CC_LOW": "0", "CC_KEYS": keys.joined(separator: "\n"), "UNIT_KEY": "the project's own"]) { $1 } }
            _ = await Shell.run("/bin/bash", [bin + "/run.sh", "sid", "1"] + (pack ? ["pack", repo] : []), env: env, cwd: base, timeout: 40)
            func file(_ p: String) -> String { ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").trimmed }
            let w = file(d + "/w").split(separator: " ").first.map(String.init) ?? "none"
            let work = await sh("git show \(w):work.txt", in: repo).out.trimmed
            return (file(home + "/calls").split(separator: "\n").map(String.init), file(d + "/run.log"), file(d + "/exit"), file(d + "/status"), fm.fileExists(atPath: d + "/back.bundle"), work)
        }
        var r = await run("moves", keys: ["full-1", "bad-2", "extra-3", "good-4", "good-5"])
        check("runner: a limit, a refused sign-in and spent extra usage each pass the turn on; the first one that works ends it",
              r.calls == ["full-1 keys:0 FIRST", "bad-2 keys:0 NEXT", "extra-3 keys:0 NEXT", "good-4 keys:0 NEXT"] && r.exit == "0" && r.status == "done", "\(r.calls) \(r.exit) \(r.status)")
        let own = ((try? String(contentsOfFile: base + "/moves/own", encoding: .utf8)) ?? "").trimmed, disk = await sh("grep -rl \"the project's own\" moves/.coworker-cloud | wc -l", in: base).out.trimmed
        check("runner: a project's own key reaches the agent, on every account, and isn't written to the run's folder", own == "the project's own" && disk == "0", "\(own) \(disk)")
        check("runner: the log says each move, for the Mac to read", r.log.contains(#"{"type":"coworker_cloud","subtype":"moved","why":"limit","to":1}"#)
              && r.log.contains(#""why":"signin","to":2}"#) && r.log.contains(#""why":"limit","to":3}"#) && !r.log.contains("spent"), r.log.clipped(500))
        check("runner: what every account did comes back together", r.packed && r.work == "full-1 was here\ngood-4 did it", r.work)
        r = await run("none", keys: ["full-1", "full-2"])
        check("runner: with none left it says so and packs what was done", r.calls.count == 2 && r.log.contains(#""subtype":"spent","why":"limit"}"#) && r.exit == "1" && r.packed && r.work.contains("full-2 was here"), "\(r)")
        r = await run("stopped", keys: ["full-1", "good-2"], stop: true)
        check("runner: after Stop the next account doesn't start", r.calls.count == 1 && r.status == "done", "\(r.calls)")
        r = await run("error", keys: ["api-1", "good-2"])
        check("runner: an ordinary error is no reason to change the account", r.calls.count == 1 && r.exit == "1" && !r.log.contains("coworker_cloud"), "\(r.calls) \(r.log)")
        r = await run("cut", keys: ["dies-1", "good-2"])
        check("runner: cut off, it stops there and packs what was done", r.calls.count == 1 && r.exit == "137" && r.packed && r.work == "half" && !r.log.contains("coworker_cloud"), "\(r)")
        r = await run("pack", keys: [], pack: true)
        check("runner: a run whose machine restarted is packed without starting again", r.calls.isEmpty && r.exit == "137" && r.status == "done" && r.work == "half", "\(r)")
        r = await run("stale", keys: ["good-1"], lease: "mac 2")
        check("runner: with the session back on the Mac it doesn't start", r.calls.isEmpty && r.status == "refused", "\(r)")
    }

    /// `sudo` and `flock` as the machine has them, for its scripts run here.
    static func stands(_ base: String) -> [String: String] {
        let bin = base + "/bin", fm = FileManager.default
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        for (n, x) in [("flock", "exit 0"), ("sudo", "exec \"$@\""), ("sha256sum", "exec shasum -a 256")] where !fm.fileExists(atPath: bin + "/" + n) {
            try? "#!/bin/bash\n\(x)\n".write(toFile: bin + "/" + n, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin + "/" + n)
        }
        var env = Shell.baseEnv()
        (env["HOME"], env["PATH"]) = (base + "/home", bin + ":/usr/bin:/bin:/usr/sbin")
        return env
    }

    /// Sends what `there` lacks into `dir`, in very small parts.
    static func sent(_ snap: GitSync.Snapshot, base: String?, dir: String) async -> (parts: Int, size: Int, ends: [String]) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let load = await GitSync.load(snap, base: base) else { return (0, 0, []) }
        defer { try? FileManager.default.removeItem(atPath: load.list) }
        let n = try? await GitSync.stream(load, root: snap.root, part: 150) { try $1.write(to: URL(fileURLWithPath: dir + "/" + GitSync.partName($0))) }
        return (n ?? 0, load.size, load.ends)
    }

    /// The machine's half of a copy, run here in a folder of its own.
    static func landed(_ snap: GitSync.Snapshot, id: String, base: String?, first: Bool, beside: String? = nil, there: String, dir: String) async -> (ok: Bool, parts: Int, out: String) {
        let (n, _, ends) = await sent(snap, base: base, dir: dir)
        let script = "set -e; D=\(Launcher.q(dir)); R=\(Launcher.q(there))\n" + GitSync.landing(snap, id: id, parts: n, first: first, beside: beside, ends: ends) + "echo landed"
        let r = await Shell.run("/bin/bash", ["-c", script], env: stands((dir as NSString).deletingLastPathComponent), cwd: "/tmp", timeout: 60)
        return (r.out.contains("landed"), n, (r.out + r.err).trimmed)
    }

    /// The same project sent again and again, as it happens on the machine: its own script sets the folder up, here in a second folder.
    /// After work there and here; from a branch that has nothing to do with the last one; and from a second working copy.
    static func again(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default, q = Launcher.q
        let base = Git.realPath(fm.temporaryDirectory.path) + "/cc-again-" + UUID().uuidString.prefix(6)
        let mac = base + "/mac", there = base + "/there", run = base + "/home/.coworker-cloud/sid"
        for d in [mac, run] { try? fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(atPath: base) }
        let env = stands(base)
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo one > a.txt && head -c 60000 /dev/urandom > film.mp4 && git add . && git commit -qm c0 && echo two > a.txt && git commit -qam c1 && git update-ref refs/remotes/origin/main HEAD && echo draft >> a.txt", in: mac)
        guard let whole = await GitSync.headOnly(mac) else { check("again: HEAD", false, ""); return }
        let first = await landed(whole, id: "seed-1", base: nil, first: true, there: there, dir: base + "/seed")
        let there1 = await sh("\(GitSync.checkout(whole)); cat a.txt; wc -c < film.mp4; git log --oneline | wc -l; ls .git/objects/pack | grep -c coworker-in", in: there).out
        check("again: the first copy has every file and none of the history", first.ok && first.parts > 100 && there1.split(whereSeparator: \.isWhitespace).map(String.init) == ["two", "60000", "1", "0"], "\(first.parts) \(there1) \(first.out)")
        // A hand-off, as `baton` makes it: what the machine lacks, then its own script.
        func hand(_ what: String, epoch: Int, known: String, has: [String], branch: String) async {
            guard let snap = await GitSync.snapshot(cwd: mac, id: "sid") else { check("again: \(what)", false, "no snapshot"); return }
            let load = await sent(snap, base: known, dir: run)
            let script = CloudHandoff.prepareScript(sid: "sid", epoch: epoch, snap: snap, cwd: mac, parts: load.parts, sub: false)
                .replacingOccurrences(of: CloudHandoff.runsDir, with: base + "/home/.coworker-cloud").replacingOccurrences(of: mac, with: there)
            let r = await Shell.run("/bin/bash", ["-c", script], env: env, cwd: base, timeout: 60)
            let a = await sh("cat a.txt b.txt 2>/dev/null; git status --porcelain; echo on $(git branch --show-current)", in: there).out
            check("again: \(what)", r.out.contains("ready") && has.allSatisfy(a.contains) && a.contains("on " + branch) && load.size < 20_000, "\(load) " + (r.out + r.err + a).trimmed)
        }
        await hand("the work as it is here lies on top of it, and the film isn't sent again", epoch: 1, known: whole.head, has: ["draft", " M a.txt"], branch: "main")
        // The cloud commits what was open, the Mac takes it over (as GitSync.apply leaves it), and more work begins here.
        _ = await sh("git add -A && git -c user.name=a -c user.email=a@a commit -qm 'cloud work' && echo 'mac 2' > \(q(run))/lease", in: there)
        let cloud = await sh("git rev-parse HEAD", in: there).out.trimmed
        _ = await sh("git fetch -q \(q(there)) HEAD && git reset -q --hard FETCH_HEAD && echo draft again >> a.txt", in: mac)
        await hand("the same chat goes a second time", epoch: 3, known: cloud, has: ["draft again", " M a.txt"], branch: "main")
        // Another branch, from before all of that: nothing the machine has leads to it.
        _ = await sh("echo 'mac 4' > \(q(run))/lease", in: there)
        _ = await sh("git checkout -q -f -b other HEAD~2 2>/dev/null || git checkout -q -f -b other $(git rev-list --max-parents=0 HEAD | tail -1); echo else > b.txt; git add b.txt; git commit -qm b; echo open >> b.txt", in: mac)
        await hand("it goes from a branch that has nothing to do with the last one", epoch: 5, known: cloud, has: ["one", "else", "open", " M b.txt"], branch: "other")
        // A second working copy of the project: its film is there already.
        _ = await sh("git worktree add -q -b side ../mac2 HEAD && echo side > ../mac2/c.txt && git -C ../mac2 add c.txt && git -C ../mac2 commit -qm s", in: mac)
        if let side = await GitSync.headOnly(base + "/mac2"), let head = await GitSync.headOnly(mac) {
            let same = await GitSync.common(base + "/mac2") == GitSync.common(mac)
            let size = await sent(side, base: head.head, dir: base + "/x").size
            let l = await landed(side, id: "seed-2", base: head.head, first: true, beside: there, there: base + "/there2", dir: base + "/seed2")
            let out = await sh("\(GitSync.checkout(side)); cat c.txt; wc -c < film.mp4; git status --porcelain | wc -l; git fsck --connectivity-only 2>&1 | grep -ci missing", in: base + "/there2").out
            check("again: a second working copy of the project borrows what the first one brought", same && l.ok && size < 2_000 && out.split(whereSeparator: \.isWhitespace).map(String.init) == ["side", "60000", "0", "0"], "\(size) \(out) \(l.out)")
        } else { check("again: a second working copy", false, "no HEAD") }
        // Parts that didn't all arrive.
        let lost = GitSync.landing(whole, id: "x", parts: 3, first: true)
        try? fm.createDirectory(atPath: base + "/lost", withIntermediateDirectories: true)
        try? Data([1]).write(to: URL(fileURLWithPath: base + "/lost/" + GitSync.partName(0)))
        let r = await Shell.run("/bin/bash", ["-c", "set -e; D=\(q(base))/lost; R=\(q(base))/there3\n" + lost + "echo landed"], env: env, cwd: base, timeout: 30)
        check("again: with a part missing nothing is unpacked", r.out.contains("only 1 of 3 parts arrived") && !r.out.contains("landed"), r.out)
        let big = GitSync.TooBig(size: 5_000_000_000, limit: CloudHandoff.seedLimit).localizedDescription
        check("again: a project over the limit is refused with both numbers", big == "the project is too big to copy to the cloud machine (5000 MB, at most 4000)", big)
    }

    /// A long conversation on its way there and back: only what is still read goes, only what is new returns.
    static func talk(_ check: (String, Bool, String) -> Void) async {
        typealias T = CloudTranscript
        let fm = FileManager.default, q = Launcher.q
        let base = Git.realPath(fm.temporaryDirectory.path) + "/cc-talk-" + UUID().uuidString.prefix(6), run = base + "/run", there = base + "/far/projects/x/sid.jsonl"
        try? fm.createDirectory(atPath: run, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: base) }
        let env = stands(base)
        func line(_ id: String, _ text: String) -> String { #"{"type":"user","uuid":"\#(id)","message":{"content":"\#(text)"}}"# + "\n" }
        // 20 MB nobody reads any more, then the message the compaction kept, the compaction, and the talk since. One that only quotes a
        // compaction is none.
        let old = (0..<200).map { line("old-\($0)", String(repeating: "x", count: 100_000)) }.joined(), near = line("near", "just before")
        let kept = line("kept-1", "kept"), mark = #"{"type":"system","subtype":"compact_boundary","uuid":"b","parentUuid":null,"compactMetadata":{"trigger":"auto","preservedSegment":{"headUuid":"kept-1","tailUuid":"kept-1"}}}"# + "\n"
        let since = line("n1", #"it says \"subtype\":\"compact_boundary\" there"#) + line("n2", "the last one")
        let whole = old + near + kept + mark + since, file = base + "/talk.jsonl"
        try? whole.write(toFile: file, atomically: true, encoding: .utf8)
        let want = old.utf8.count, cut = T.cut(file, air: near.utf8.count)
        check("talk: it begins at what the last compaction kept, and a little before", cut == want, "\(cut) \(want)")
        check("talk: close to the beginning all of it goes", T.cut(file) == 0 || T.cut(file) < want, "\(T.cut(file))")
        try? (old + since).write(toFile: base + "/none.jsonl", atomically: true, encoding: .utf8)
        try? (old + mark + since).write(toFile: base + "/odd.jsonl", atomically: true, encoding: .utf8)
        check("talk: with no compaction, or one whose kept message isn't there, all of it goes", T.cut(base + "/none.jsonl", air: 0) == 0 && T.cut(base + "/odd.jsonl", air: 0) == 0, "")

        let sent = T.size(file) - cut
        let n = (try? await T.send(file, from: cut, part: 100) { try $1.write(to: URL(fileURLWithPath: run + "/" + T.partName($0))) }) ?? 0
        func sh2(_ s: String) async -> ShellResult { await Shell.run("/bin/bash", ["-c", "D=\(q(run)); " + s], env: env, cwd: base, timeout: 60) }
        let l = await sh2(T.landing(there, parts: n))
        let over = (try? String(contentsOfFile: there, encoding: .utf8)) ?? ""
        check("talk: it arrives in parts as it is here", n > 1 && Int(l.out.trimmed) == sent && over == near + kept + mark + since, "\(n) \(l.out.trimmed) \(sent) \(l.err)")
        // The cloud's turn is added there; it comes back alone and stands behind what is here, also when it is put back twice.
        let new = line("c1", "from the cloud") + line("c2", "done")
        try? (over + new).write(toFile: there, atomically: true, encoding: .utf8)
        let back = await sh2(T.leaving(there, sent: sent, mark: T.mark(file, end: cut + sent, sent: sent)))
        let gz = fm.contents(atPath: run + "/talk-back.gz") ?? Data()
        for _ in 0..<2 { try? await T.rejoin(file, keep: cut + sent, packed: gz) }
        let now = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        check("talk: only what is new comes back, and twice does no harm", back.out.trimmed == "added" && gz.count < 400 && now == whole + new, "\(back.out.trimmed) \(gz.count) \(now.utf8.count - whole.utf8.count) \(back.err)")
        // The file there isn't the one that was sent any more.
        try? (line("z", "written anew") + new).write(toFile: there, atomically: true, encoding: .utf8)
        let anew = await sh2(T.leaving(there, sent: sent, mark: T.mark(file, end: cut + sent, sent: sent)))
        try? await T.rejoin(file, keep: cut, packed: fm.contents(atPath: run + "/talk-back.gz") ?? Data())
        check("talk: one written anew there takes the place of the part that was sent", anew.out.trimmed == "whole" && (try? String(contentsOfFile: file, encoding: .utf8)) == old + line("z", "written anew") + new, anew.out + anew.err)
        // What comes back broken changes nothing.
        let was = T.size(file)
        var said = ""
        do { try await T.rejoin(file, keep: 10, packed: Data(gz.prefix(40))) } catch { said = error.localizedDescription }
        check("talk: a broken part leaves the conversation as it is", !said.isEmpty && T.size(file) == was, said)
        // Its folder: the newest first, up to a size.
        let sub = base + "/talk"
        try? fm.createDirectory(atPath: sub + "/tool results", withIntermediateDirectories: true)
        for (i, f) in ["old.txt", "tool results/new.txt"].enumerated() {
            try? Data(repeating: 65, count: 3000).write(to: URL(fileURLWithPath: sub + "/" + f))
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 1000)], ofItemAtPath: sub + "/" + f)
        }
        let tgz = await T.folder(file, most: 4000)
        try? tgz?.write(to: URL(fileURLWithPath: base + "/s.tgz"))
        let names = await sh2("tar tzf \(q(base))/s.tgz").out.trimmed
        let none = await T.folder(base + "/none.jsonl")
        check("talk: of its folder the newest files go, up to a size", names == "talk/tool results/new.txt" && none == nil, names)
    }

    /// A big real project: how long the first copy takes, and that a chat in it goes there and comes back. Its conversation was compacted
    /// before, and only what is read after that is sent.
    static func bigRound(_ check: (String, Bool, String) -> Void, _ roots: [String]) async {
        guard let root = roots.first, let (url, key) = agentsKey() else { check("big: a path and the key", false, ""); return }
        let machine = "cc-big-test-" + String(UUID().uuidString.prefix(6)).lowercased(), q = Launcher.q, cloud = CloudHandoff.shared, model = AppModel.shared
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        CloudTranscript.air = 0
        func free() -> Int { Int((try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0) / 1_000_000 }
        func there(_ cmd: String) async -> String { ((try? await remote.exec(cmd, timeout: 120))?.stdout ?? "no answer").trimmed }
        do {
            try await remote.ensure(waitSeconds: 150)
            log("machine \(machine): " + (await there("df -h / | tail -1; free -m | sed -n 2p")))
            // The chat first: a word to remember, then a compaction.
            await model.accounts.refresh()
            let s = model.sessions.create(provider: .claude, cwd: root, title: "Big project test")
            s.config.model = "haiku"
            await model.sessions.send(s, "Remember the word PLUM. Don't use any tools. Reply with exactly OK.")
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            await model.sessions.send(s, "/compact Keep the word to remember.")
            await SelfTest.waitIdle(s, seconds: 180, approve: true)
            let before = free()
            var least = before, most = 0.0, last = -200, t0 = Date()
            let why = await cloud.preseed(root: root, remote: remote) { sent, of in
                least = min(least, free()); most = max(most, WeightBench.footprint())
                if sent / 1_000_000 - last >= 200 { last = sent / 1_000_000; log("  \(last) of \(of / 1_000_000) MB after \(Int(Date().timeIntervalSince(t0))) s, \(free()) MB free on this Mac") }
            }
            let took = Int(Date().timeIntervalSince(t0))
            check("big: the project is copied to the machine", why == nil, "\(why ?? "") in \(took) s; this Mac's free space went from \(before) MB to \(least) at the least")
            check("big: it passes through without filling the memory", most < 700, "\(Int(most)) MB at the most")
            let head = await sh("git rev-parse HEAD; git ls-files | wc -l", in: root).out.split(whereSeparator: \.isWhitespace).map(String.init)
            let far = await there("cd \(q(root)) && git rev-parse HEAD; git ls-files | wc -l; git status --porcelain | wc -l; ls -A ~/.coworker-cloud").split(whereSeparator: \.isWhitespace).map(String.init)
            check("big: every file is there at the Mac's path, and nothing is left over", Array(far.prefix(2)) == head && far.count == 3 && far.last == "0", "\(head) \(far)")
            log("  on the machine: " + (await there("df -h / | tail -1; du -sh \(q(root))/.git | cut -f1")))

            await model.sessions.send(s, "Do these steps in order and change no files. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(25); print('slept')\" 2) Run: git ls-files | wc -l 3) Reply with one line: the word I asked you to remember, then that number.")
            t0 = Date()
            while Date().timeIntervalSince(t0) < 90, s.state.busy, !s.items.contains(where: { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep(25)") }) { try? await Task.sleep(nanoseconds: 300_000_000) }
            t0 = Date()
            cloud.send(s)
            while cloud.records[s.id] == nil, s.state.busy || cloud.inCloud(s), Date().timeIntervalSince(t0) < 240 { try? await Task.sleep(nanoseconds: 200_000_000) }
            let r = cloud.records[s.id]
            check("big: a chat of it leaves in seconds once the project is there", r != nil, "\(Int(Date().timeIntervalSince(t0))) s; " + (s.items.last { $0.kind == .note }?.text ?? ""))
            check("big: of a compacted conversation only what follows went", (r?.talkFrom ?? 0) > 0, "from \(r?.talkFrom ?? -1), \(r?.talkSent ?? -1) bytes")
            let same = await there("cd \(q(root)) && git status --porcelain | wc -l")
            let here = await sh("git status --porcelain -- . ':(exclude,glob)**/.env' ':(exclude,glob)**/.env.*' | wc -l", in: root).out.trimmed
            log("  uncommitted: \(here) here, \(same) there (new files over 5 MB stay here)")
            while cloud.inCloud(s), Date().timeIntervalSince(t0) < 420 { try? await Task.sleep(nanoseconds: 500_000_000) }
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            let back = s.items.last { $0.kind == .note && $0.text.hasPrefix("Back on this Mac") }?.text ?? "", said = s.items.last { $0.kind == .assistant }?.text ?? ""
            check("big: it worked there with what it knew from before, and came back", back.contains("after the cloud turn") && said.contains("PLUM"), back + " | " + said.clipped(120))
            await model.sessions.send(s, "Without tools, in one line: which word did I ask you to remember, and which number did you count?")
            await SelfTest.waitIdle(s, seconds: 120, approve: true)
            let again = s.items.last { $0.kind == .assistant }?.text ?? ""
            check("big: here again it knows both what was said here and there", again.contains("PLUM") && again.contains(where: \.isNumber), again.clipped(160))
            s.engine?.stop()
            model.sessions.delete(s)
            if roots.count > 1 {
                t0 = Date()
                var size = 0
                let why = await cloud.preseed(root: roots[1], remote: remote) { _, of in size = of }
                let n = await sh("git ls-files | wc -l", in: roots[1]).out.trimmed, m = await there("cd \(q(roots[1])) && git ls-files | wc -l; git status --porcelain | wc -l")
                check("big: another working copy borrows what is there", why == nil && m.split(whereSeparator: \.isWhitespace).map(String.init) == [n, "0"], "\(why ?? "") \(size / 1_000_000) MB in \(Int(Date().timeIntervalSince(t0))) s, \(m) of \(n)")
                log("  on the machine: " + (await there("df -h / | tail -1")))
            }
        } catch { check("big: no errors", false, error.localizedDescription) }
        check("big: the throwaway machine is deleted", await remote.delete(), "")
    }

    /// The agent goes on by itself after the move, and doesn't take the command that was cut off for one you declined. Three at once,
    /// on the smallest model: it was the one that stopped and asked.
    static func backRound(_ check: (String, Bool, String) -> Void) async {
        let model = AppModel.shared, fm = FileManager.default
        await model.accounts.refresh()
        var rounds: [(s: AgentSession, repo: String)] = []
        for i in 1...3 {
            let dir = fm.temporaryDirectory.appendingPathComponent("cc-back-\(i)-" + String(UUID().uuidString.prefix(6))).path
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let repo = Git.realPath(dir)
            _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo hi > a && git add . && git commit -qm i", in: repo)
            let s = model.sessions.create(provider: .claude, cwd: repo, title: "Back \(i)")
            s.config.model = "haiku"
            rounds.append((s, repo))
            Task { await model.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(15); print('slept')\" 2) Append a line with the word home to notes.txt. 3) Reply with exactly HOME.") }
        }
        await withTaskGroup(of: Void.self) { g in
            for (s, _) in rounds {
                g.addTask { @MainActor in
                    let t0 = Date()
                    while Date().timeIntervalSince(t0) < 60, !s.items.contains(where: { $0.kind == .tool && $0.status == "running" && ($0.toolInput ?? "").contains("time.sleep") }) { try? await Task.sleep(nanoseconds: 200_000_000) }
                    s.engine?.interrupt()
                    while s.state.busy, Date().timeIntervalSince(t0) < 70 { try? await Task.sleep(nanoseconds: 100_000_000) }
                    model.sessions.retireEngine(s, hard: false)
                    CloudHandoff.shared.goOnHere(s, CloudHandoff.backPrompt("its account hit its usage limit there", ["no files changed there"]), limit: nil)
                    await SelfTest.waitIdle(s, seconds: 80, approve: true)
                }
            }
        }
        for (i, r) in rounds.enumerated() {
            let notes = (try? String(contentsOfFile: r.repo + "/notes.txt", encoding: .utf8)) ?? ""
            let last = r.s.items.last { $0.kind == .assistant }?.text ?? ""
            check("back \(i + 1): cut off in the middle of a command, it goes on without asking and finishes", notes.contains("home") && last.contains("HOME"), last.clipped(160))
            r.s.engine?.stop(); model.sessions.delete(r.s); try? fm.removeItem(atPath: r.repo)
        }
    }
}
