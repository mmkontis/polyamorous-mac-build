import Foundation

/// Checks for a chat that goes on in the cloud without this Mac (CloudAlone.swift).
///   --units                   the rules, a poll, and the lines of such a run as the app reads them
///   --handofftest offline     the machine's own scripts with a stand-in for Claude Code: twenty runs at the same time
extension CloudTests {
    static func aloneUnits(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        let cloud = H.shared, store = AppModel.shared.sessions
        let s = store.create(provider: .claude, cwd: "/tmp", title: "unit: alone")
        defer { cloud.putForTests(s.id, nil); cloud.mark(s.id, false); store.delete(s) }
        s.persistent = true

        // What goes along.
        var g = Goal(text: "It is live")
        (g.turns, g.calls, g.checks) = (4, 12, 1)
        let given = H.aloneGoal(g), words = given.d("words")
        check("alone: the goal goes along with its counts, and the words for the next turn", given.s("text") == "It is live" && given.n("turns") == 4 && given.n("checks") == 1
              && words?.s("next")?.replacingOccurrences(of: "@GOAL@", with: g.text) == Goals.nextPrompt(g) && words?.s("check")?.contains("@GOAL@") == true, "\(given.keys.sorted())")
        g.state = .reached
        check("alone: a reached goal doesn't, nor one it is still to choose", H.aloneGoal(g)["text"] == nil && H.aloneGoal(nil)["text"] == nil, "")
        let on = H.aloneEnv(s)["CC_ALONE"] != nil
        s.persistent = false
        check("alone: a chat that answers once gets none, and all hear how to go on after a stop", on && H.aloneEnv(s)["CC_ALONE"] == nil && H.aloneEnv(s)["CC_AGAIN"]?.contains("@MINUTES@") == true, "")
        s.persistent = true
        let said = [H.againPrompt, H.cutPrompt, H.resetPrompt, H.backPrompt("x", [], lost: "")]
        check("alone: what the app says there is never taken for yours, and has no long dashes", said.allSatisfy { w in ChatRecovery.Builder.others.contains { w.hasPrefix($0) } }
              && !(said.joined() + H.aloneSystem).contains { "\u{2013}\u{2014}".contains($0) }, "")

        // Where to read on.
        let gens = H.gens("a:100:1000,b:80:2000,c:300:3000")
        check("alone: after a restart it reads on from where the log is the same", gens.count == 3 && H.rewound(gens, known: "b", offset: 500)?.offset == 300 && H.rewound(gens, known: nil, offset: 500)?.offset == 80
              && H.rewound(gens, known: "b", offset: 120)?.offset == 120 && H.rewound(gens, known: nil, offset: 500)?.id == "c", "\(gens)")
        check("alone: with no restart it goes on as before", H.rewound(gens, known: "c", offset: 500) == nil && H.rewound(H.gens("-"), known: nil, offset: 5) == nil, "")
        check("alone: a poll says it, and one of an earlier build still reads", H.parsePoll("running - 9 0 a:100:1000\n")?.gens.first?.size == 100 && H.parsePoll("running - 9 0 -\n")?.gens == [] && H.parsePoll("done 0 9\n")?.status == "done", "")

        // A run that is older than the one this Mac knows.
        let dir = NSTemporaryDirectory() + "cc-alone-" + UUID().uuidString.prefix(6)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for (n, t) in [("status", "done"), ("lease", "mac 4"), ("exit", "0"), ("run.log", "x\n"), ("gens", "9-1 5 77\n9-2 6 88\n")] { try? t.write(toFile: dir + "/" + n, atomically: true, encoding: .utf8) }
        func poll(_ epoch: Int, looks: Bool = false) -> H.Poll? { H.parsePoll(Shell.runSync("/bin/bash", ["-c", H.pollScript(dir: dir, offset: 0, epoch: epoch, looks: looks)], env: [:], cwd: nil, timeout: 10).out) }
        let old = poll(5), own = poll(3), touched = { FileManager.default.fileExists(atPath: dir + "/seen") }
        check("alone: an older run of the chat on a machine from an older save isn't taken for this one", old?.status == "none" && own?.status == "done", "\(old?.status ?? "-") \(own?.status ?? "-")")
        check("alone: the poll reads every restart", own?.gens.map(\.id) == ["9-1", "9-2"] && own?.gens.last?.size == 6, "\(own?.gens ?? [])")
        let before = touched()
        _ = poll(3, looks: true)
        check("alone: only a Mac that is awake says that it looks", !before && touched(), "")

        // The lines of its log.
        cloud.putForTests(s.id, H.Record(session: s.id, sid: "sid", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date(), closed: true, mail: true))
        s.goal = Goal(text: "It is live")
        _ = cloud.heard(#"{"type":"coworker_cloud","subtype":"goal","does":"on"}"#, s)
        let one = (s.goal?.turns, s.items.last?.text, cloud.answering(s))
        _ = cloud.heard(#"{"type":"coworker_cloud","subtype":"goal","does":"check"}"#, s)
        let whole = store.create(provider: .claude, cwd: "/tmp", title: "unit: whole")
        cloud.wentOn(whole, "on", text: H.wholeGoal)
        check("alone: one that never named its goal has one by then", whole.goal?.text == H.wholeGoal && whole.goal?.turns == 1, "")
        whole.goal = nil
        whole.persistent = true
        whole.goalSaid = Goals.Said(state: "working", word: "half", minutes: nil)
        cloud.putForTests(whole.id, H.Record(session: whole.id, sid: "sid", machine: "m", epoch: 1, cwd: "/tmp", transcript: "/tmp/none.jsonl", git: nil, started: Date(), mail: true))
        Goals.turnEnded(whole)
        check("alone: also when the Mac reads the end of that turn", whole.goal?.text == H.wholeGoal && whole.goal?.runs == true, "\(String(describing: whole.goal?.state))")
        cloud.putForTests(whole.id, nil)
        store.delete(whole)
        check("alone: a turn that began there counts, and the chat says so", one.0 == 1 && one.1 == "Keeps going, in the cloud" && one.2 && s.goal?.state == .checking && s.goal?.checks == 1 && s.items.last?.meta["goal"] == "check", "\(one)")
        _ = cloud.heard(#"{"type":"coworker_cloud","subtype":"rests","until":1800000000,"to":0}"#, s)
        let rests = s.items.last?.text ?? ""
        _ = cloud.heard(#"{"type":"coworker_cloud","subtype":"moved","why":"reset","to":0}"#, s)
        check("alone: it says that it waits for a limit, and that it goes on", rests.contains("waits in the cloud") && s.items.last?.text.contains("has reset") == true && cloud.records[s.id]?.spent == nil, rests)
        cloud.startedAgain(s, saved: Date())
        check("alone: it says that the machine started again", s.items.last?.text.contains("started again by itself") == true, s.items.last?.text ?? "-")
        s.append(TItem(kind: .assistant, text: "Half of the page is done."))
        check("alone: with its run lost, the agent here hears what it said there", H.lastWords(s, since: Date().addingTimeInterval(-60)).contains("> Half of the page is done.") && H.backPrompt("x", [], lost: "y").contains("is gone")
              && !H.backPrompt("x", []).contains("is gone"), "")

        // As the Mac falls asleep.
        cloud.putForTests(s.id, nil)
        s.engineId = "e"
        let free = cloud.restsNow(s)
        cloud.mark(s.id, true)
        s.goal?.nextAt = Date().addingTimeInterval(1800)
        s.goal?.state = .waiting
        s.goal?.word = "The build runs."
        let prompt = H.restPrompt(s)
        check("alone: a chat of the cloud that waits for its next turn goes there as the Mac falls asleep, with its wait", !free && cloud.restsNow(s) && prompt.contains("between two of your turns") && prompt.contains("The build runs.") && prompt.contains("minutes=\"30\""), prompt.suffixClipped(200))
        s.goal?.state = .blocked
        check("alone: one that needs you stays", !cloud.restsNow(s), "")
    }

    /// The runner and the talker, run here.
    static func aloneRounds(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default, base = Git.realPath(fm.temporaryDirectory.path) + "/cc-alone-" + UUID().uuidString.prefix(6)
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: base) }
        for (n, t) in [("run.sh", CloudHandoff.runner), ("talk.py", CloudHandoff.talker), ("rounds.py", rounds)] { try? t.write(toFile: base + "/" + n, atomically: true, encoding: .utf8) }
        let out = await Shell.run("/usr/bin/env", ["python3", "-I", base + "/rounds.py", base], env: Shell.baseEnv(), cwd: base, timeout: 90)
        let all = out.out.split(separator: "\n").compactMap { JSONText.decode(String($0)) }
        for r in all { check("alone, on the machine: " + (r.s("name") ?? "?"), r.b("ok") == true, r.s("got") ?? "") }
        check("alone, on the machine: every round ended", all.count == 20, "\(all.count) \(out.err.suffixClipped(300))")
    }

    /// `--handofftest alone`: a chat with a goal on a throwaway machine. The Mac falls asleep in the middle of its first turn, the machine is
    /// stopped by force in the middle of the second, and the goal has to be reached all the same, with everything here once the Mac looks again.
    static func aloneMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("alone: the key", false, ""); return }
        let machine = "cc-alone-test-" + String(UUID().uuidString.prefix(6)).lowercased(), cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default
        let remote = CloudRemote(base: url, key: key, machine: machine, owner: "coworker-code-" + NSUserName())
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-alone-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir), t0 = Date()
        func at() -> String { "\(Int(Date().timeIntervalSince(t0))) s" }
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: repo)
        await model.accounts.refresh()
        do { try await remote.ensure(waitSeconds: 150) } catch { check("alone: a machine", false, error.localizedDescription) }
        let s = model.sessions.create(provider: .claude, cwd: repo, title: "Alone")
        s.config.model = "haiku"
        s.persistent = true
        cloud.mark(s.id, true)
        await model.sessions.send(s, """
        This is a test of how you go on over several turns, so keep exactly to these steps. Your goal is: The file steps.txt has the lines one, two and three.
        Turn 1: run with your Bash tool, in the foreground: python3 -c "import time; time.sleep(20)"; echo one >> steps.txt    Then end the turn with a working goal-status.
        Turn 2 (after you are told to keep working): run in the foreground: python3 -c "import time; time.sleep(75)"; echo two >> steps.txt    Then end the turn with a working goal-status.
        Turn 3: run echo three >> steps.txt    Then end with a met goal-status.
        Never put more than one of these steps in a turn. If a step was cut off, look at steps.txt first and do only what is missing.
        """)
        func calls(_ w: String) -> Bool { s.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains(w) } }
        while !(cloud.records[s.id] != nil && calls("sleep(20)")), Date().timeIntervalSince(t0) < 150 { try? await Task.sleep(nanoseconds: 200_000_000) }
        let sid = cloud.records[s.id]?.sid ?? ""
        func kept() async -> [JSON] { ((try? await remote.info())?.a("runs") ?? []).compactMap { $0 as? JSON } }
        let one = await kept().count
        check("alone: at work there, and the service keeps its run", cloud.records[s.id] != nil && one == 1, "\(one), \(at())")
        // The lid closes.
        cloud.shutForTests = true
        await cloud.goingAway()
        func there(_ cmd: String) async -> String { (try? await remote.exec(cmd, timeout: 20).stdout.trimmed) ?? "?" }
        let log = "\(CloudHandoff.runsDir)/\(sid)/run.log"
        var second = false
        while !second, Date().timeIntervalSince(t0) < 240 { try? await Task.sleep(nanoseconds: 3_000_000_000); second = await there("pgrep -f 'sleep.75' > /dev/null && grep -c 'Keep working' \(log)") >= "1" }
        check("alone: with the Mac asleep its next turn begins there", second, at())
        // Stopped by force in the middle of it. The last save may be from the turn before: then that is done once more.
        _ = try? await remote.exec("kill -TERM 1", timeout: 3)
        var restarts = 0.0, up = Date()
        while restarts < 1, Date().timeIntervalSince(up) < 120 { try? await Task.sleep(nanoseconds: 1_000_000_000); restarts = await kept().first?.n("restarts") ?? 0 }
        check("alone: stopped by force, the machine is back and the run goes on, with nobody looking", restarts == 1, "\(Int(Date().timeIntervalSince(up))) s, \(at())")
        up = Date()
        while await there("cat \(CloudHandoff.runsDir)/\(sid)/status") != "done", Date().timeIntervalSince(up) < 420 { try? await Task.sleep(nanoseconds: 4_000_000_000) }
        let steps = await there("cat \(Launcher.q(repo))/steps.txt")
        check("alone: it reaches its goal there, over several turns", steps.split(separator: "\n").map(String.init) == ["one", "two", "three"], "\(steps.replacingOccurrences(of: "\n", with: " ")), \(at())")
        // The lid opens.
        let here = await sh("cat steps.txt 2>/dev/null | wc -l", in: repo).out.trimmed
        cloud.shutForTests = false
        up = Date()
        while cloud.inCloud(s), Date().timeIntervalSince(up) < 90 { try? await Task.sleep(nanoseconds: 300_000_000) }
        await SelfTest.waitIdle(s, seconds: 90, approve: true)
        let now = await sh("cat steps.txt", in: repo).out.split(separator: "\n").map(String.init)
        check("alone: awake again, the Mac has it all", here == "0" && now == ["one", "two", "three"] && !cloud.inCloud(s), "\(here) \(now) \(Int(Date().timeIntervalSince(up))) s")
        let notes = s.items.filter { $0.kind == .note }.map(\.text)
        check("alone: the chat tells what happened, in its order", notes.contains { $0.contains("started again by itself") } && notes.contains("Keeps going, in the cloud") && s.goal?.state == .reached, "\(s.goal.map { "\($0.state)" } ?? "-") \(notes.dropFirst().map { $0.clipped(90) })")
        let left = await kept().count
        check("alone: nothing is left to be started again", left == 0, "\(left)")
        let id = s.engineId ?? "", talk = model.accounts.account(s.accountId).flatMap { CloudHandoff.transcriptPath(home: $0.home, sid: id, cwd: repo) }
        check("alone: the conversation here has the turns it did there", talk.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.contains("echo three") == true, "")
        s.engine?.stop()
        model.sessions.delete(s)
        check("alone: the throwaway machine is deleted", await remote.delete(), "")
    }

    /// Each round has its own folder; all at the same time.
    private static let rounds = #"""
    import json, os, subprocess, sys, tempfile, threading, time
    H=sys.argv[1]; BASE=tempfile.mkdtemp(prefix="cc-alone-"); BIN=BASE+"/bin"; os.makedirs(BIN)
    CLAUDE='''#!/usr/bin/env python3
    import json, os, sys, time
    H=os.environ["HOME"]; calls=H+"/calls"; key=os.environ.get("CLAUDE_CODE_OAUTH_TOKEN","")
    def say(**m): print(json.dumps(m), flush=True)
    plan=json.load(open(H+"/plan"))
    for raw in sys.stdin:
        m=json.loads(raw); t=m["message"]["content"][-1]["text"]
        n=len(open(calls).read().splitlines()) if os.path.exists(calls) else 0
        open(calls,"a").write(key+" "+t.replace("\\n"," ")[:90]+"\\n")
        say(type="system",subtype="init"); say(type="user",isReplay=True,uuid=m["uuid"],message=m["message"])
        step=plan[min(n,len(plan)-1)]
        if step=="LIMIT":
            say(type="rate_limit_event",rate_limit_info={"status":"rejected","resetsAt":int(time.time())+int(os.environ.get("RESET","3"))})
            say(type="result",subtype="success",is_error=True,num_turns=1,result="You've hit your usage limit"); continue
        if step=="ERROR": say(type="result",subtype="success",is_error=True,num_turns=1,result="API Error: 529 Overloaded"); continue
        if step=="HANG": time.sleep(60)
        tools=[{"type":"tool_use","id":"t","name":"Bash","input":{}}] if "NOTOOL" not in step else []
        say(type="assistant",message={"content":tools+[{"type":"text","text":step.replace("NOTOOL","")}]})
        say(type="result",subtype="success",is_error=False,num_turns=1,result=step)
    '''
    for n,t in (("claude",CLAUDE),("flock","#!/bin/bash\nexit 0\n"),("run.sh",open(H+"/run.sh").read()),("talk.py",open(H+"/talk.py").read())):
        open(BIN+"/"+n,"w").write(t); os.chmod(BIN+"/"+n,0o755)
    def S(s,w="x",**a): return f'Report.\n<goal-status state="{s}"'+"".join(f' {k}="{v}"' for k,v in a.items())+f'>{w}</goal-status>'
    WORDS={"next":"NEXT @GOAL@","check":"CHECK @GOAL@","whole":"All of it"}
    def round_(name,plan,keys=("k1",),goal=None,seen=None,after=None,limit=40,env={},before=None):
        home=f"{BASE}/{name}"; d=home+"/.coworker-cloud/sid"; os.makedirs(d); os.makedirs(home+"/.claude/projects/p"); json.dump(plan,open(home+"/plan","w"))
        open(home+"/.claude/projects/p/sid.jsonl","w").write('{"a":1}\n{"half'); open(d+"/lease","w").write("cloud 1")
        e={k:v for k,v in os.environ.items() if not k.startswith(("CLAUDE","ANTHROPIC"))}
        e.update(HOME=home,PATH=BIN+":/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin",CC_CWD=home,CC_PROMPT="FIRST",CC_MOVED="MOVED",CC_AGAIN="AGAIN @MINUTES@",CC_CUT="CUT",CC_RESET="RESET",CC_KEYS="\n".join(keys),CC_AWAY="3",CC_LOW="0",CC_ROOM="1000",CC_STEP="1",CC_MINUTE="2",
                 CC_ALONE=json.dumps({"words":WORDS,**(goal or {})}),**env)
        if before: before(d,home)
        p=subprocess.Popen(["/bin/bash",BIN+"/run.sh","sid","1"],env=e,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE,start_new_session=True); t0=time.time(); stop=[False]
        if seen:
            def touch():
                while not stop[0] and p.poll() is None: open(d+"/seen","w").close(); time.sleep(0.5)
            threading.Thread(target=touch,daemon=True).start()
        if after: threading.Thread(target=after,args=(d,home),daemon=True).start()
        try: p.wait(limit)
        except subprocess.TimeoutExpired: os.killpg(p.pid,9)
        stop[0]=True
        rd=lambda f: open(f).read().strip() if os.path.exists(f) else ""
        log=[json.loads(l) for l in rd(d+"/run.log").splitlines() if l.startswith('{"type":"coworker_cloud"')]
        return dict(calls=rd(home+"/calls").splitlines(),log=[(x["subtype"],x.get("does") or x.get("why") or "") for x in log],exit=rd(d+"/exit"),status=rd(d+"/status"),took=round(time.time()-t0,1),goal=json.loads(rd(d+"/goal.json") or "{}"),gens=rd(d+"/gens"),held=os.path.exists(d+"/grew"),err=p.stderr.read().decode()[-300:],talk=rd(home+"/.claude/projects/p/sid.jsonl"),raw=rd(d+"/run.log"))
    OUT={}; G={"text":"It is live","state":"working"}
    def go(name,want,**a):
        def f():
            r=round_(name,**a); ok=want(r); OUT[name]=ok; print(json.dumps({"name":name,"ok":bool(ok),"got":"" if ok else str({k:v for k,v in r.items() if k!="raw"})}),flush=True)
        t=threading.Thread(target=f); t.start(); return t
    calls=lambda r:[c.split(" ",1)[1] for c in r["calls"]]
    def wait_then(sec,do): return lambda d,h:(time.sleep(sec),do(d,h))
    def halfway(d,h):
        open(d+"/run.log","w").write('{"type":"system"}\n{"type":"cut'); os.utime(d+"/run.log",(time.time()-300,)*2); open(d+"/status","w").write("running"); open(d+"/at","w").write("1"); os.makedirs(d+"/mail"); open(d+"/mail/1-a.json.sent","w").write(json.dumps({"uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"LATE"}]}})); open(d+"/mail/0-b.json.read","w").write("{}")
    def held(ago): return lambda d,h:(halfway(d,h),open(d+"/grew","w").close(),os.utime(d+"/grew",(time.time()-ago,)*2))
    T=[
     go("alone",lambda r:calls(r)==["FIRST","NEXT It is live","CHECK It is live"] and r["exit"]=="0" and r["log"]==[("goal","on"),("goal","check")] and r["goal"]["state"]=="reached",plan=[S("working"),S("met"),S("met")],goal=G),
     go("names its goal",lambda r:calls(r)==["FIRST","NEXT The page is up"] and r["goal"]["text"]=="The page is up",plan=["<goal>The page is up</goal>\n"+S("working"),S("blocked","Pay?")],goal={}),
     go("mac there",lambda r:calls(r)==["FIRST"] and r["exit"]=="0" and r["took"]<8 and not r["log"],plan=[S("working")],goal=G,seen=True),
     go("mac closes",lambda r:calls(r)==["FIRST","NEXT It is live"],plan=[S("working"),S("blocked")],goal=G,before=lambda d,h:open(d+"/seen","w").close()),
     go("waits",lambda r:calls(r)==["FIRST","NEXT It is live"] and r["took"]>8 and r["log"]==[("goal","wait")],plan=[S("waiting","a build",minutes="4"),S("blocked")],goal=G),
     go("back while it waits",lambda r:calls(r)==["FIRST"] and r["took"]<9 and r["exit"]=="0",plan=[S("waiting","a build",minutes="60")],goal=G,after=wait_then(5,lambda d,h:open(d+"/seen","w").close())),
     go("never names it",lambda r:calls(r)==["FIRST","NEXT All of it"],plan=[S("working"),S("blocked")],goal={}),
     go("no goal",lambda r:calls(r)==["FIRST"] and r["exit"]=="0" and not r["log"],plan=["Hello there"],goal={}),
     go("in code it is no goal",lambda r:calls(r)==["FIRST"],plan=["```\n<goal>x</goal>\n<goal-status state=\"working\">y</goal-status>\n```\nAll."],goal={}),
     go("nothing done three times",lambda r:len(r["calls"])==3 and r["goal"]["state"]=="paused",plan=["NOTOOL"+S("working")],goal=G),
     go("limit, waits for the reset",lambda r:r["calls"]==["k1 FIRST","k2 MOVED","k1 RESET"] and r["exit"]=="0" and r["log"]==[("moved","limit"),("rests",""),("moved","reset")],plan=["LIMIT","LIMIT","Done."],goal={},keys=("k1","k2")),
     go("limit, mac there",lambda r:len(r["calls"])==1 and r["log"]==[("spent","limit")] and r["exit"]=="1",plan=["LIMIT"],goal={},seen=True),
     go("limit, reset far off",lambda r:len(r["calls"])==1 and r["log"]==[("spent","limit")],plan=["LIMIT"],goal={},env={"RESET":"90000"}),
     go("an error is tried again",lambda r:calls(r)==["FIRST","CUT","CUT"] and r["exit"]=="0" and r["log"]==[("moved","cut")]*2,plan=["ERROR","ERROR","Done."],goal={}),
     go("started again",lambda r:r["calls"][0].startswith("k2 AGAIN 6") and any("LATE" in c for c in r["calls"]) and r["talk"]=='{"a":1}' and r["gens"].split()[1]=="18" and '"cut' not in r["raw"] and r["log"][0]==("restarted","") and r["exit"]=="0",plan=["Done."],goal={},keys=("k1","k2"),env={"VPS_RESTARTED":"1"},before=halfway),
     go("held for more room",lambda r:r["calls"][0]=="k2 GREW" and r["gens"].startswith("grew-") and r["talk"]=='{"a":1}' and not r["held"] and r["exit"]=="0",plan=["Done."],goal={},keys=("k1","k2"),env={"VPS_RESTARTED":"1","CC_GREW":"GREW"},before=held(0)),
     go("held long ago, then an accident",lambda r:r["calls"][0].startswith("k2 AGAIN 6") and not r["gens"].startswith("grew") and not r["held"],plan=["Done."],goal={},keys=("k1","k2"),env={"VPS_RESTARTED":"1","CC_GREW":"GREW"},before=held(9000)),
     go("over before the stop",lambda r:not r["calls"] and r["status"]=="done",plan=["x"],goal={},env={"VPS_RESTARTED":"1"},before=lambda d,h:open(d+"/status","w").write("done")),
     go("stopped, then the machine",lambda r:not r["calls"] and r["status"]=="done" and r["exit"]=="143",plan=["x"],goal={},env={"VPS_RESTARTED":"1"},before=lambda d,h:(open(d+"/status","w").write("running"),open(d+"/stop","w").close())),
     go("stop while it waits",lambda r:len(r["calls"])==1 and r["took"]<12,plan=[S("waiting",minutes="60")],goal=G,after=wait_then(6,lambda d,h:open(d+"/stop","w").close())),
    ]
    [t.join() for t in T]; subprocess.run(["rm","-rf",BASE])
    """#
}
