import Foundation

/// Checks for a machine that gets more room while chats work on it (CloudGrow.swift).
///   --units                  what the service is told, and what the chat and the gauge say
///   --handofftest grow       a chat at work on a throwaway machine of 20 GB whose disk fills up
///   --handofftest offline    the program that holds the chats, run here on stand-ins: eleven rounds at the same time
extension CloudTests {
    static func growUnits(_ check: (String, Bool, String) -> Void) {
        typealias H = CloudHandoff
        let body = H.growBody(.large)
        check("more room: the service hears how big it may get, and how to hold the chats", JSONSerialization.isValidJSONObject(body) && CloudSize(body["size"]) == .large
              && body.s("hold")?.hasSuffix("/bin/hold.py' hold") == true && body.s("letGo")?.hasSuffix("/bin/hold.py' go") == true, "\(body)")
        check("more room: the program goes along with the others", H.scripts.contains { $0.0 == "hold.new" } && H.prepareScript(sid: "abc", epoch: 1, snap: nil, cwd: "/x", parts: 0, sub: false).contains("mend hold;"), "")
        check("more room: what the app says there is never taken for yours", ChatRecovery.Builder.others.contains { H.grewPrompt.hasPrefix($0) } && !H.grewPrompt.contains { "\u{2013}\u{2014}".contains($0) }, "")

        let meant = H.gens("grew-1:100:1000"), both = H.gens("grew-1:100:1000,7-1:120:2000")
        check("more room: a restart for it isn't an accident, unless there was one too", H.rewound(meant, known: nil, offset: 500).map { $0.grew && $0.offset == 100 } == true
              && H.rewound(both, known: nil, offset: 500)?.grew == false && H.rewound(both, known: "7-1", offset: 500) == nil, "\(both)")
        let store = AppModel.shared.sessions, s = store.create(provider: .claude, cwd: "/tmp", title: "unit: more room")
        defer { H.shared.putForTests(s.id, nil); store.delete(s) }
        check("more room: a run hears of it in its own words", H.aloneEnv(s)["CC_GREW"] == H.grewPrompt, "")
        H.shared.startedAgain(s, saved: Date(), grew: true)
        check("more room: the chat says what happened", s.items.last?.text.contains("got more room") == true, s.items.last?.text ?? "-")

        let gb = 1_000_000_000
        func at(_ diskFree: Int, _ memoryFree: Int = 8) -> CloudReading { CloudReading(size: .before, awake: true, busy: 0.4, memory: 12 * gb, memoryFree: memoryFree * gb, disk: 20 * gb, diskFree: diskFree * gb) }
        check("more room: short means the same here as at the service", !at(6).tight && at(4).tight && at(10, 1).tight && !CloudReading(size: .before).tight, "")
        func foot(_ r: CloudReading, grows: Bool) -> String { CloudMachine.foot(r, chats: 2, wanted: .regular, waits: true, growing: false, refused: false, trouble: nil, grows: grows).last ?? "" }
        check("more room: the gauge says when", foot(at(4), grows: true).contains("in a few minutes") && foot(at(10), grows: true).contains("before it runs full") && foot(at(4), grows: false).contains("once no chat works there"), foot(at(4), grows: true))
        check("more room: between two sizes it is neither asleep nor out of reach", CloudMachine.restarts("sleeping", runs: 2) && CloudMachine.restarts("starting", runs: 1) && !CloudMachine.restarts("sleeping", runs: 0) && !CloudMachine.restarts("awake", runs: 1), "")
        let t = Date(), asleep = "Agents VPS: asleep"
        check("waking: a machine that isn't awake yet is not out of reach, one that stays asleep is", H.wakes(asleep, since: t.addingTimeInterval(-150), now: t) && !H.wakes(asleep, since: t.addingTimeInterval(-700), now: t) && !H.wakes("Agents VPS: HTTP 502", since: t, now: t), "")
        check("waking: the chat says so over the text box", CloudPlace.news(.cloud, H.wakingWords) == H.wakingWords, "")
    }

    /// The holder, run here.
    static func growRounds(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default, base = Git.realPath(fm.temporaryDirectory.path) + "/cc-grow-" + UUID().uuidString.prefix(6)
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: base) }
        for (n, t) in [("hold.py", CloudHandoff.holder), ("rounds.py", holdRounds)] { try? t.write(toFile: base + "/" + n, atomically: true, encoding: .utf8) }
        let out = await Shell.run("/usr/bin/env", ["python3", "-I", base + "/rounds.py", base], env: Shell.baseEnv(), cwd: base, timeout: 90)
        let all = out.out.split(separator: "\n").compactMap { JSONText.decode(String($0)) }
        for r in all { check("more room, on the machine: " + (r.s("name") ?? "?"), r.b("ok") == true, r.s("got") ?? "") }
        check("more room, on the machine: every round ended", all.count == 11, "\(all.count) \(out.err.suffixClipped(300))")
    }

    /// `--handofftest grow`: a chat counts on a small machine, one command after the other, and its disk runs short. The machine has to come back with
    /// more while the chat works, and every number has to be there once: none lost, none written twice.
    static func growMachine(_ check: (String, Bool, String) -> Void) async {
        guard let (url, key) = agentsKey() else { check("more room: the key", false, ""); return }
        let cloud = CloudHandoff.shared, model = AppModel.shared, fm = FileManager.default, last = 24
        var remote = CloudRemote(base: url, key: key, machine: "cc-grow-test-" + String(UUID().uuidString.prefix(6)).lowercased(), owner: "coworker-code-" + NSUserName())
        remote.size = .before
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-grow-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir), t0 = Date()
        func at() -> String { "\(Int(Date().timeIntervalSince(t0))) s" }
        defer { try? fm.removeItem(atPath: repo) }
        _ = await sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: repo)
        await model.accounts.refresh()
        do { try await remote.ensure(waitSeconds: 150) } catch { check("more room: a machine", false, error.localizedDescription) }
        let s = model.sessions.create(provider: .claude, cwd: repo, title: "More room")
        s.config.model = "haiku"
        cloud.mark(s.id, true)
        await model.sessions.send(s, """
        This is a test of how you go on. Count from 1 to \(last), one number in each Bash call, in the foreground, one call after the other, never several in one call or at once:
        python3 -c "import time; time.sleep(4)"; echo N >> count.txt    (with the number in place of N)
        Should you be told that you were stopped or restarted, look at count.txt first and go on with the next number. After \(last) say that you are done.
        """)
        func size() async -> CloudSize? { (try? await remote.info()).flatMap { CloudSize($0["size"]) } }
        func counted() async -> Int { Int((try? await remote.exec("wc -l < \(Launcher.q(repo + "/count.txt"))", timeout: 20).stdout.trimmed) ?? "") ?? 0 }
        while await counted() < 2, Date().timeIntervalSince(t0) < 180 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        let small = await size()
        check("more room: a chat at work on a machine of 20 GB", cloud.inCloud(s) && small?.diskMb == 20_000, "\(small?.words ?? "-"), \(at())")
        let filled = Date(), fill = (try? await remote.exec("fallocate -l 12G \"$HOME/fill\"; df -B1 --output=avail / | tail -1", timeout: 60).stdout.trimmed) ?? "?"
        var grown = false
        while !grown, Date().timeIntervalSince(filled) < 300 { try? await Task.sleep(nanoseconds: 2_000_000_000); grown = await size()?.diskMb == 40_000 }
        // Its new size is known before it answers again.
        var n = 0
        while n < 1, Date().timeIntervalSince(filled) < 420 { n = await counted(); if n < 1 { try? await Task.sleep(nanoseconds: 2_000_000_000) } }
        check("more room: its disk ran short, and it came back with 40 GB while the chat worked", grown && n > 0 && n < last, "\(fill) left, \(Int(Date().timeIntervalSince(filled))) s, at \(n), \(at())")
        while cloud.inCloud(s), Date().timeIntervalSince(t0) < 700 { try? await Task.sleep(nanoseconds: 500_000_000) }
        await SelfTest.waitIdle(s, seconds: 90, approve: true)
        let all = await sh("cat count.txt", in: repo).out.split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        check("more room: every number is there once, on this Mac", all == Array(1...last), "\(all), \(at())")
        let notes = s.items.filter { $0.kind == .note }.map(\.text)
        check("more room: the chat says so, and not that it was an accident", notes.contains { $0.contains("got more room") } && !notes.contains { $0.contains("started again by itself") }, "\(notes.map { $0.clipped(90) })")
        s.engine?.stop()
        model.sessions.delete(s)
        check("more room: the throwaway machine is deleted", await remote.delete(), "")
    }

    /// Each round has its own folder; all at the same time.
    private static let holdRounds = #"""
    import json, os, subprocess, sys, tempfile, threading, time
    HOLD=open(sys.argv[1]+"/hold.py").read(); BASE=tempfile.mkdtemp(prefix="cc-grow-"); LOCK=threading.Lock()
    RUN='echo $$ > "$D/pid"; echo running > "$D/status"; bash -c \'echo $$ > "$D/agent"; (while :; do sleep 0.1; echo x >> "$D/kid"; done) & while :; do echo x >> "$D/ticks"; sleep 0.1; done\' & while :; do sleep 0.1; done'
    use={"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}
    done={"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}
    task={"type":"system","subtype":"task_started","task_id":"b1"}; ended={"type":"system","subtype":"task_notification","task_id":"b1","status":"completed"}
    class Machine:
        def __init__(s,name):
            s.root=f"{BASE}/{name}"; s.bin=s.root+"/bin"; s.ps={}; os.makedirs(s.bin); open(s.bin+"/hold.py","w").write(HOLD)
        def chat(s,sid,*log):
            d=f"{s.root}/{sid}"; os.makedirs(d); s.say(sid,*log)
            s.ps[sid]=subprocess.Popen(["/bin/bash","-c",RUN],env={**os.environ,"D":d},start_new_session=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            t=time.time()
            while not (os.path.exists(d+"/kid") and os.path.exists(d+"/status")) and time.time()-t<15: time.sleep(0.05)
        def say(s,sid,*log): open(f"{s.root}/{sid}/run.log","a").write("".join(json.dumps(x)+"\n" for x in log))
        def hold(s,word="hold",wait=2,now=False,known=None,guard=60):
            t=time.time(); r=subprocess.run([sys.executable,"-I",s.bin+"/hold.py",word],env={**os.environ,"CC_HOLD":str(wait),"CC_GUARD":str(guard),"VPS_RUNS":" ".join(s.ps if known is None else known),"VPS_HOLD_NOW":"1" if now else ""},capture_output=True,text=True)
            s.err=r.stderr[-300:]; s.took=time.time()-t; return r.returncode
        def still(s,sid):
            """Nothing of it moves: neither the agent nor what it started."""
            d=f"{s.root}/{sid}"; n=lambda: [os.path.getsize(d+"/"+f) for f in ("ticks","kid")]
            a=n(); time.sleep(0.8); b=n(); return True if a==b else False if all(x<y for x,y in zip(a,b)) else None
        def marked(s,sid): return os.path.exists(f"{s.root}/{sid}/grew")
        def end(s):
            for p in s.ps.values():
                try: os.killpg(p.pid,9)
                except OSError: pass
                p.wait()
    def between(m):
        m.chat("a",use,done); m.chat("b",task,ended); c=m.hold(); held=[m.still("a"),m.still("b"),m.marked("a"),m.marked("b")]; m.hold("go"); return (c,held,[m.still("a"),m.still("b"),m.marked("a")])==(0,[True]*4,[False]*3)
    def inside(m): m.chat("a",use); m.chat("b",use,done); return (m.hold(),m.still("a"),m.still("b"),m.marked("a"))==(4,False,False,False) and m.took>=2
    def waits(m):
        m.chat("a",use); threading.Timer(1.5,lambda: m.say("a",done)).start(); return m.hold(wait=10)==0 and 1.4<m.took<9 and m.still("a") is True
    def full(m): m.chat("a",use); return m.hold(now=True)==0 and m.still("a") is True and m.marked("a")
    def background(m): m.chat("a",use,done,task); return m.hold()==4 and m.still("a") is False
    def unknown(m): m.chat("a",use,done); m.chat("b"); return m.hold(known=["a"])==4 and m.still("b") is False
    def moving(m): m.chat("a",use,done); os.makedirs(m.root+"/new"); return m.hold()==4 and m.still("a") is False
    def over(m):
        m.chat("a",use,done); os.makedirs(m.root+"/old"); open(m.root+"/old/status","w").write("done"); os.utime(m.root+"/old",(time.time()-300,)*2); return m.hold()==0 and not m.marked("old")
    def guard(m): m.chat("a",use,done); c=m.hold(guard=3); a=m.still("a"); time.sleep(4); return (c,a,m.still("a"),m.marked("a"))==(0,True,False,False)
    def again(m): m.chat("a",use,done); c=m.hold(guard=3); m.hold("go"); e=m.hold(); time.sleep(4); return (c,e,m.still("a"))==(0,0,True)
    def restarted(m): m.chat("a",use,{"type":"coworker_cloud","subtype":"restarted"}); return m.hold()==0
    def go(name,f):
        m=Machine(f.__name__)
        try: ok,got=f(m),""
        except Exception as e: ok,got=False,repr(e)
        with LOCK: print(json.dumps({"name":name,"ok":bool(ok),"got":"" if ok else f"{got} {getattr(m,'took',0):.1f} s {getattr(m,'err','')}"}),flush=True)
        m.end()
    T=[threading.Thread(target=go,args=a) for a in (
     ("between two commands all are held, and they go on when told",between),("in the middle of a command nobody is",inside),("it waits for the command to end",waits),
     ("with the disk full it doesn't wait",full),("something left running holds it up",background),("a run the service doesn't know does too",unknown),
     ("and a chat on its way there",moving),("a chat that is over doesn't",over),("not restarted after all, they go on by themselves",guard),("the guard of an earlier try leaves a later one alone",again),("what a stop cut off is no command any more",restarted))]
    [t.start() for t in T]; [t.join() for t in T]; subprocess.run(["rm","-rf",BASE])
    """#
}
