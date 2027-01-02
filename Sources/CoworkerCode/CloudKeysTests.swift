import Foundation

/// Checks for a project's keys in the cloud (CloudKeys.swift), for a chat that is sent there by an agent, and for one that waits for the
/// cloud's next day (CloudNext.swift). `--units`, no machine.
extension CloudTests {
    static func keyUnits(_ check: (String, Bool, String) -> Void) {
        typealias K = CloudKeys
        let env = "# mine\nCF_TOKEN=wide-one\nexport OTHER='with space' \nEMPTY=\nQUOTED=\"a#b\" # why\nPLAIN=abc # why\nNEVER=secret\n"
        let k = K.pick("CF_TOKEN=narrow-one\nOTHER\nQUOTED\nPLAIN\nEMPTY\nGONE\n# NEVER\nPATH=/evil\nCC_KEYS=x\nCLAUDE_CODE_OAUTH_TOKEN=x\nbad name\n", from: env)
        check("cloud keys: only what the project names goes, and its own value goes before the Mac's", k.env == ["CF_TOKEN": "narrow-one", "OTHER": "with space", "QUOTED": "a#b", "PLAIN": "abc"], "\(k.names)")
        check("cloud keys: a name without a value is said, and what runs the chat can't be changed", k.missing == ["EMPTY", "GONE"], "\(k.missing)")
        let said = K.words(k)
        check("cloud keys: the agent hears the names and never a value", said.contains("CF_TOKEN, OTHER, PLAIN, QUOTED") && !["narrow-one", "with space", "a#b", "abc"].contains(where: said.contains) && K.words(.init()).isEmpty && !said.contains { "\u{2013}\u{2014}".contains($0) }, said)
        let fm = FileManager.default, dir = Git.realPath(fm.temporaryDirectory.path) + "/cc-keys-" + UUID().uuidString.prefix(6)
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        func git(_ a: String...) { _ = Shell.runSync(Git.exe, ["-C", dir] + a, env: [:], cwd: nil, timeout: 20) }
        func now() -> K.Keys { var out = K.Keys(); ChatFilesTests.wait { out = await K.of(dir) }; return out }
        git("init", "-q")
        let none = now()
        try? "A=1\nB=2\n".write(toFile: dir + "/.env", atomically: true, encoding: .utf8)
        try? "A\n".write(toFile: dir + "/.env.cloud", atomically: true, encoding: .utf8)
        let one = now()
        git("add", "-f", ".env.cloud")
        let two = now()
        check("cloud keys: read from the project's folder, and not once git has the file", none == .init() && one.env == ["A": "1"] && two.env.isEmpty && two.tracked && K.words(two).contains("take it out of git"), "\(one.names) \(two.names)")
        check("cloud keys: the agent hears which ones stayed, by name", two.rest.isEmpty && one.rest == ["B"] && K.words(one).contains("stayed on the Mac: B.") && k.rest == ["NEVER"], "\(one.rest) \(k.rest)")

        // What the page Cloud Keys does (CloudKeysPage.swift).
        let pem = "-----BEGIN KEY-----\nabc\ndef\n-----END KEY-----"
        check("cloud keys: a value of several lines in quotes is one value", K.lines("P=\"-----BEGIN KEY-----\nabc\ndef\n-----END KEY-----\"\nQ=1\n").map(\.value) == [pem, "1"] && K.lines("P=\"a\\nb\"").first?.value == "a\nb", "")
        let odd = ["plain", "with space", "a # b", "'a'", "\"a\"", " a ", "a\\nb", pem, "it's # here"]
        check("cloud keys: every value it writes is read back the same", odd.allSatisfy { v in K.quoted(v).map { !$0.contains("\n") && K.lines("A=" + $0).first?.value == v } == true } && K.quoted("'\"\n") == nil,
              "\(odd.filter { v in K.quoted(v).map { K.lines("A=" + $0).first?.value == v } != true })")
        let hand = "# what may go\nA\n\nTOKEN=x\n"
        check("cloud keys: switching one leaves the other lines alone", K.set(hand, "B", on: true) == hand + "B\n" && K.set(hand, "A", on: false) == "# what may go\n\nTOKEN=x\n"
              && K.set(hand, "A", on: true, value: "own") == "# what may go\n\nTOKEN=x\nA=own\n" && K.set("A\n", "A", on: false) == "" && K.set("AB\n", "A", on: false) == "AB\n", K.set(hand, "A", on: true, value: "own") ?? "-")
        git("rm", "-q", "--cached", ".env.cloud")
        try? fm.removeItem(atPath: dir + "/.env.cloud")
        try? "B=local\nCLAUDE_CODE_OAUTH_TOKEN=x\n".write(toFile: dir + "/.env.local", atomically: true, encoding: .utf8)
        try? fm.createDirectory(atPath: dir + "/web", withIntermediateDirectories: true)
        try? "A=web\nC=3\n".write(toFile: dir + "/web/.env", atomically: true, encoding: .utf8)
        let held = K.held(dir)
        check("cloud keys: found in the project and the folders in it, the nearest one counts", held.map { "\($0.name)=\($0.value) \($0.from)" } == ["B=local .env.local", "CLAUDE_CODE_OAUTH_TOKEN=x .env.local", "A=1 .env", "C=3 web/.env"], "\(held.map { $0.name + " " + $0.from })")
        let desk = CloudKeysDesk()
        ChatFilesTests.wait { await desk.load(dir); desk.turn(["B", "C"], on: true); desk.add([("D", "only there")]); desk.turn(["C"], on: false); await desk.settled() }
        let made = now(), mode = (try? fm.attributesOfItem(atPath: dir + "/.env.cloud"))?[.posixPermissions] as? Int
        check("cloud keys: what the page switches is what a run gets", made.env == ["B": "local", "D": "only there"] && desk.on == 2 && desk.problem == nil, "\(made.names) \(desk.problem ?? "")")
        check("cloud keys: its rows, the agent's own sign-in can't be switched", desk.rows.map { "\($0.name) \($0.kind) \($0.on)" } == ["D own true", "B held true", "CLAUDE_CODE_OAUTH_TOKEN never false", "A held false", "C held false"], "\(desk.rows.map { "\($0.name) \($0.kind) \($0.on)" })")
        let seen = Shell.runSync(Git.exe, ["-C", dir, "status", "--porcelain", "-uall"], env: [:], cwd: nil, timeout: 20).out
        check("cloud keys: the file it makes is yours alone, and git passes it over", mode == 0o600 && !seen.contains(".env.cloud") && seen.contains(".env.local"), "\(mode ?? 0) \(seen)")
        git("-c", "user.name=u", "-c", "user.email=u@localhost", "commit", "-q", "--allow-empty", "-m", "x")
        git("worktree", "add", "-q", dir + "/tree")
        var far = K.Keys()
        ChatFilesTests.wait { far = await K.of(dir + "/tree") }
        check("cloud keys: a worktree has those of its project", far.env == made.env, "\(far.names)")
        // The same by telling a chat (CloudKeysChat.swift).
        func tell(_ a: JSON) -> (text: String, failed: Bool) { var out = ("", true); ChatFilesTests.wait { out = await CloudKeysChat.change(a, project: "Harbor", folder: dir) }; return out }
        let told = tell(["key": "MAIL_KEY", "value": " typed-in-chat\n"]), let_ = tell(["key": "C"]), all = tell([:])
        check("cloud keys by chat: one with its value, one from the project's file", now().env == ["B": "local", "D": "only there", "MAIL_KEY": "typed-in-chat", "C": "3"] && !told.failed && let_.text.contains("web/.env"), "\(now().names) \(let_.text)")
        check("cloud keys by chat: it lists names, and no answer has a value in it", all.text.contains("go to the cloud: D, MAIL_KEY, B, C.") && all.text.contains("Only on this Mac: A.")
              && ![told, let_, all].contains { $0.text.contains("typed-in-chat") || $0.text.contains("only there") }, all.text)
        let off = [tell(["key": "MAIL_KEY", "off": true]), tell(["key": "C", "off": true, "value": "x"])], no = [tell(["key": "NOWHERE"]), tell(["key": "CLAUDE_CODE_OAUTH_TOKEN", "value": "x"]), tell(["key": "a b", "value": "x"])]
        check("cloud keys by chat: off again, and what can't be is said and changes nothing", !off.contains(where: \.failed) && no.allSatisfy(\.failed) && now().env == made.env && no[0].text.contains("page: true"), "\(now().names) \(no.map(\.text))")
        ChatFilesTests.wait { desk.turn(["B", "D"], on: false); await desk.settled() }
        check("cloud keys: with none left the file is gone", !fm.fileExists(atPath: dir + "/.env.cloud") && now().env.isEmpty, "")
        let pasted = CloudKeysDesk.typed("E=1\nF='2 3'\nGH_TOKEN=x\n", "")
        check("cloud keys: pasted lines are keys at once, without the agent's own", pasted.keys.map { $0.name + "=" + $0.value } == ["E=1", "F=2 3"] && pasted.wrong?.contains("GH_TOKEN") == true
              && CloudKeysDesk.typed("not a name", "x").keys.isEmpty && CloudKeysDesk.typed("OK", " x\n").keys.first?.value == "x", "\(pasted.keys.map(\.name))")
        check("cloud keys: the file itself never goes there", GitSync.excludes.contains(":(exclude,glob)**/.env.*") && CloudFolders.secret(K.file), "")

        // The owner's machines have no such hours.
        let wake = AgentsVPS.wake(owner: "me", size: CloudSize.regular.json, idleMinutes: 20, waitSeconds: 60)
        check("cloud hours: this app's machines are started without a limit, and still sleep when nothing runs",
              wake["admin"] as? Bool == true && wake["idleMinutes"] as? Int == 20 && wake["owner"] as? String == "me" && JSONSerialization.isValidJSONObject(wake), "\(wake)")

        // Where the cloud has hours and they are used up, a click isn't lost to that.
        let day = "the cloud machine didn't start: Agents VPS: Machines for this account were awake 240 minutes today, the daily limit. It resets at midnight UTC."
        check("cloud hours: used up for today it says when it goes on", CloudHandoff.plain(day).hasPrefix("the cloud has used up its hours for today and opens again at ") && !CloudHandoff.plain(day).contains("UTC") && CloudHandoff.plain("it broke") == "it broke"
              && CloudHandoff.opens(TimeZone(identifier: "Europe/Athens")!) == (TimeZone(identifier: "Europe/Athens")!.isDaylightSavingTime(for: CloudHandoff.midnight()) ? "03:00" : "02:00")
              && CloudHandoff.opensLater(CloudHandoff.plain(day)) && !CloudHandoff.opensLater("it broke"), CloudHandoff.plain(day))
    }

    /// `one`: a quiet chat in a project, nothing of it in the cloud.
    static func sendUnits(_ check: (String, Bool, String) -> Void, _ one: AgentSession) {
        let cloud = CloudHandoff.shared
        defer { cloud.dawn = []; cloud.keepHere(one); cloud.stay(one.id, false) }
        cloud.dawn = [one.id]
        cloud.mark(one.id, true)
        check("cloud hours: a chat that waits for them is still picked, and its word says so", cloud.goesNext(one) && cloud.place(one) == .next && CloudPlace.word(.next, waits: true)?.hasPrefix("Cloud from ") == true, CloudPlace.word(.next, waits: true) ?? "-")
        var went = 0
        let hook = cloud.goHook
        cloud.goHook = { _ in went += 1 }
        cloud.turnBegan(one)
        check("cloud hours: until then its turns stay here, without asking the cloud each time", went == 0, "\(went)")
        cloud.dawn = []
        cloud.turnBegan(one)
        cloud.goHook = hook
        check("cloud hours: and go again after that", went == 1, "\(went)")
        cloud.dawn = [one.id]
        cloud.keepHere(one)
        check("cloud hours: kept here it waits no more", cloud.dawn.isEmpty && !cloud.goesNext(one), "")
        check("cloud by an agent: it hears where the chat is", cloud.sent(one, back: true) == "It works on this Mac already.", cloud.sent(one, back: true))
        let store = AppModel.shared.sessions
        let yours = store.create(provider: .claude, cwd: one.cwd, accountId: "", parent: one, kind: .sub, title: "unit: yours"), its = store.create(provider: .claude, cwd: one.cwd, accountId: "", parent: one, kind: .sub, title: "unit: its")
        (yours.background, its.background, its.startedByAgent) = (1, 1, true)
        for s in [yours, its] { s.items = [TItem(kind: .user, text: "Go")] }
        defer { for s in [yours, its] { s.background = 0; cloud.stay(s.id, false); store.delete(s) } }
        check("cloud family: a quiet chat goes itself beside a sub-chat of yours that works, not while its agent waits for one", cloud.goesItself(one, with: [yours]) && !cloud.goesItself(one, with: [yours, its]) && !cloud.goesItself(yours, with: [yours]), "")
        cloud.stay(yours.id, true)
        check("cloud family: one that you keep on this Mac stays when its chat goes", cloud.family(one).map(\.title) == ["unit: its"] && cloud.family(yours).map(\.title) == ["unit: yours"], "\(cloud.family(one).map(\.title))")
        let bridge = AppModel.shared.subs, w = AppModel.shared.project(of: one)
        let may = bridge.mayKeys(SessionRequest(op: "keys", id: one.id, cwd: w?.path)), own = bridge.mayKeys(SessionRequest(op: "keys", id: one.id)), other = bridge.mayKeys(SessionRequest(op: "keys", id: one.id, cwd: "/nowhere")), gone = bridge.mayKeys(SessionRequest(op: "keys", id: UUID(), cwd: w?.path))
        check("cloud keys by chat: a chat of the user's may, for a project that is there", may["title"] == w?.name && own == may && own["path"] == w?.path && w != nil && other["why"] != nil && gone["why"] != nil, "\(may) \(other)")
        check("cloud keys by chat: there is a tool for it, and it goes to the cloud no less for having used it", CoworkerMCP.tools.contains { $0.s("name") == "cloud_keys" && $0.s("description")?.contains("only when the user asks") == true } && CloudHandoff.doneOnceCalled.contains("mcp__coworker-code__cloud_keys"), "")
        let tool = CoworkerMCP.tools.first { $0.s("name") == "cloud_session" }
        check("cloud by an agent: there is a tool for it", tool?.s("description")?.contains("only when the user asks") == true, "")
    }
}
