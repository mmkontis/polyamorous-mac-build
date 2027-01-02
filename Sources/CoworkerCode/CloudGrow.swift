import Foundation

// More room for the cloud machine while chats work on it (1 Jan 2027). A disk of 20 GB had run full, and the bigger one waited until no chat worked
// there: with several chats at work that is never.
//
// - A machine that runs can't be made bigger. So it is saved, stopped and started again with more, and the runs go on: a minute or two for the chats.
// - The service looks once a minute (`grow` in what it is started with), so it happens with the Mac closed as well. The disk early, with a quarter
//   left: up to 20 GB a machine comes back from a snapshot in seconds, with everything.
// - Before it stops the machine it runs `holder`, which waits for a moment when no chat is inside a command and holds them all there. So nothing
//   is done twice, and nothing is lost. After ten minutes without such a moment, or with the disk full, it is done all the same.
// - `grew` in the run's folder tells the runner that this was meant, and it says so to the agent and to the chat.
// - 40 GB are the most Cloudflare has. On that one the agents are told to clear up (CloudFull.swift).
extension CloudHandoff {
    static let grewPrompt = "(From Coworker Code, not from the user.) The cloud machine was short of room, so it was restarted with more. Your files and this conversation are as they were. Background agents, commands and monitors you started have stopped, and installed packages or caches may be missing: start or install again what you still need. \(notDeclined) Check where things stand, then continue the task from there. \(SessionStore.unfinished)"

    /// What the service gets to do it with.
    nonisolated static func growBody(_ most: CloudSize) -> JSON {
        func cmd(_ word: String) -> String { "python3 -I " + Launcher.q(runsDir + "/bin/hold.py") + " " + word }
        return ["size": most.json, "hold": cmd("hold"), "letGo": cmd("go")]
    }

    /// Its answer: 0 when all of them are held, 4 for not now.
    nonisolated static let holder = #"""
    # Coworker Code: hold.py hold|go. Holds the runs of all chats for a restart of the machine, or lets them go on.
    import json, os, signal, subprocess, sys, time
    ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    WAIT, GUARD = float(os.environ.get("CC_HOLD", 38)), os.environ.get("CC_GUARD", "1200")

    def word(sid, name):
        try:
            with open(os.path.join(ROOT, sid, name)) as f: return f.read().strip()
        except (OSError, ValueError): return ""

    def alive(pid):
        try: os.kill(int(pid), 0); return True
        except (OSError, ValueError): return False

    def chats(): return [d for d in os.listdir(ROOT) if d != "bin" and os.path.isdir(os.path.join(ROOT, d))]
    def working(): return [d for d in chats() if word(d, "status") == "running" and alive(word(d, "pid"))]

    def under(sid):
        """The runner and the talker of a run, and all that the agent started."""
        kids = {}
        for l in subprocess.run(["ps", "-eo", "pid=,ppid="], capture_output=True, text=True).stdout.split("\n"):
            a = l.split()
            if len(a) == 2: kids.setdefault(int(a[1]), []).append(int(a[0]))
        def below(p): return [p] + [x for k in kids.get(p, []) for x in below(k)]
        every, agent = below(int(word(sid, "pid"))), word(sid, "agent")
        mine = [p for p in below(int(agent)) if p in every] if agent.isdigit() else []
        return [p for p in every if p not in mine], mine

    def tell(pids, sig):
        for p in pids:
            try: os.kill(p, sig)
            except OSError: pass

    def inside(sid):
        """It waits for a command, or left something running."""
        calls, tasks = set(), set()
        try:
            with open(os.path.join(ROOT, sid, "run.log"), "rb") as f:
                f.seek(max(0, f.seek(0, 2) - 16_000_000)); lines = f.read().split(b"\n")
        except OSError: return False
        for raw in lines:
            if not any(w in raw for w in (b"tool_use", b"tool_result", b'"task_', b'"result"', b"coworker_cloud")): continue
            try: m = json.loads(raw.decode("utf-8", "replace"))
            except ValueError: continue
            if not isinstance(m, dict): continue
            t, s = m.get("type"), m.get("subtype")
            if t == "coworker_cloud" and s in ("restarted", "moved"): calls.clear(); tasks.clear()
            elif t == "result": calls.clear()
            elif t == "system":
                if s == "task_started": tasks.add(m.get("task_id"))
                elif s == "task_notification" or s == "task_updated" and (m.get("patch") or {}).get("status") in ("completed", "failed", "killed", "stopped", "cancelled"): tasks.discard(m.get("task_id"))
            elif t in ("assistant", "user"):
                c = (m.get("message") or {}).get("content")
                for x in c if isinstance(c, list) else []:
                    if not isinstance(x, dict): continue
                    if x.get("type") == "tool_use": calls.add(x.get("id"))
                    elif x.get("type") == "tool_result": calls.discard(x.get("tool_use_id"))
        return bool(calls or tasks)

    def unguard():
        """The guard of an earlier try would wake them in the middle of this one."""
        me = os.path.abspath(__file__) + " guard"
        for l in subprocess.run(["ps", "-eo", "pid=,args="], capture_output=True, text=True).stdout.split("\n"):
            a = l.strip().split(" ", 1)
            if len(a) == 2 and a[1].endswith(me) and int(a[0]) != os.getpid(): tell([int(a[0])], signal.SIGKILL)

    def go():
        unguard()
        for sid in working():
            try: os.unlink(os.path.join(ROOT, sid, "grew"))
            except OSError: pass
            outer, agent = under(sid); tell(outer + agent, signal.SIGCONT)

    def mark(sid):
        # A full disk takes it once `room` is gone.
        for _ in range(2):
            try:
                with open(os.path.join(ROOT, sid, "grew"), "w") as f: f.write("1\n")
                return
            except OSError:
                try: os.unlink(os.path.join(ROOT, sid, "room"))
                except OSError: return

    def hold():
        now, kept, end = os.environ.get("VPS_HOLD_NOW") == "1", set(os.environ.get("VPS_RUNS", "").split()), time.time() + WAIT
        while True:
            runs = working()
            # One that the service doesn't know, from an earlier build: nobody would start it again.
            if set(runs) - kept: return 4
            # Files of a chat are on their way here, or back.
            moving = [d for d in chats() if d not in runs and time.time() - os.stat(os.path.join(ROOT, d)).st_mtime < 60]
            if now or not moving and not any(map(inside, runs)):
                held = [under(d) for d in runs]
                for _, agent in held: tell(agent, signal.SIGSTOP)
                # What it had said by then still goes into the log.
                time.sleep(0.4)
                if now or not any(map(inside, runs)):
                    for d, (outer, _) in zip(runs, held): mark(d); tell(outer, signal.SIGSTOP)
                    unguard()
                    # Should nobody restart the machine after all, they go on.
                    subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), "guard"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
                    os.sync(); return 0
                for _, agent in held: tell(agent, signal.SIGCONT)
            if time.time() > end: return 4
            time.sleep(0.25)

    if sys.argv[1] == "guard": time.sleep(float(GUARD)); go()
    elif sys.argv[1] == "go": go()
    else: sys.exit(hold())
    """#
}
