import Foundation

/// Words for a chat that works in the cloud, and the chats beside it (31 Dec 2026).
///
/// - What you write reaches its agent there at its next step, as here. It used to wait until the turn was back on the Mac, and Send Now took
///   it out of the line and put it back again, with a note each time: seven of them stood in one chat. The agent runs under `talker`, which
///   hands over what the Mac lays into the run's `mail`; Claude Code says back which message it has read.
/// - A run that has asked for the Mac (macWords) ends with its turn. It waited for a test that it had left running, for up to two hours.
/// - A side chat or a sub-chat of a chat there begins there: a copy of the conversation as it is by then, in the same files, with what runs
///   there. Nothing of it starts on the Mac, which has an older conversation and older files (`startThere`).
/// - And it goes where its chat goes: with a chat that is picked for the cloud, its side chats and sub-chats are too (`goesNext`).
extension CloudHandoff {
    // MARK: what you write to a chat there

    /// Its run can be written to. One that an earlier build began can't.
    func hears(_ s: AgentSession) -> Bool { records[s.id].map { $0.mail == true && $0.recalled != true && $0.stopped != true } ?? false }

    /// A turn of it goes on there, as far as this Mac has read.
    func answering(_ s: AgentSession) -> Bool { records[s.id].map { $0.closed != true && $0.spent == nil } ?? false }

    static let waitsNote = "Your message waits: the chat is busy in the cloud and gets it once this turn is done there. Bring it to this Mac, and it gets it sooner."

    /// To its agent there. It stands in the chat as not read yet until that has it.
    func tell(_ s: AgentSession, _ said: [QueuedMessage]) {
        let all = QueuedMessage.joined(said), mid = UUID().uuidString.lowercased()
        let rows = said.map { m -> String in
            var it = SessionStore.userItem(m.text, images: m.images)
            (it.meta["msg"], it.meta["queued"]) = (mid, "1")
            s.append(it)
            return it.id
        }
        let store = AppModel.shared.sessions
        pass(s, store.outgoing(s, all.text, rows: rows), images: all.images, id: mid)
        store.save()
    }

    /// A message whose rows stand in the chat already, as not read yet.
    func pass(_ s: AgentSession, _ text: String, images: [String], id mid: String) {
        let store = AppModel.shared.sessions
        Task {
            let run = records[s.id]?.epoch, came = (try? await post(s.id, mid, Self.line(text, images: images, id: mid))) != nil
            // It didn't arrive, or its run was over by then and is back here: it waits as it did before.
            guard !came || records[s.id]?.epoch != run, s.items.contains(where: { $0.meta["msg"] == mid && $0.meta["queued"] != nil }) else { return }
            store.handBack(s, [mid])
            if records[s.id] == nil { store.sendNextQueued(s) }
        }
    }

    /// Written while the message before it was still beginning its turn there: it goes after that one. An agent was started for it on this Mac,
    /// beside the one there, and what it answered was cut off again when the chat came back (31 Dec 2026).
    func after(_ s: AgentSession, rows: [String], id mid: String, images: [String], text: () -> String) {
        let store = AppModel.shared.sessions
        s.onItsWay.removeAll { $0.id == mid }
        s.state = .idle
        guard !rows.isEmpty else { return }       // the app's own words: the turn there goes on without them
        for r in rows { s.mutate(r) { ($0.meta["msg"], $0.meta["queued"]) = (mid, "1") } }
        if hears(s) { pass(s, text(), images: images, id: mid) } else {
            store.handBack(s, [mid])
            if isLeaving(s) { soon[s.id, default: []].formUnion(s.upNext.prefix(rows.count).map(\.id)) }
        }
        store.save()
    }

    /// What you wrote while it was on its way there, now that it is.
    func tellSoon(_ s: AgentSession) {
        guard let ids = soon.removeValue(forKey: s.id), hears(s) else { return }
        let said = s.upNext.filter { ids.contains($0.id) }
        s.upNext.removeAll { ids.contains($0.id) }
        if !said.isEmpty { tell(s, said) }
    }

    /// A message as Claude Code reads it.
    static func line(_ text: String, images: [String], id: String) -> Data {
        Data(JSONText.encode(["type": "user", "message": ["role": "user", "content": ClaudeEngine.content(text, images: images)] as JSON, "parent_tool_use_id": NSNull(), "session_id": "", "uuid": id] as JSON).utf8)
    }

    private func post(_ id: UUID, _ mid: String, _ line: Data) async throws {
        guard let r = records[id], let remote = remoteFor(r) else { throw EngineError("it isn't there any more") }
        let f = Self.runsDir + "/" + r.sid + "/mail/\(Int(Date().timeIntervalSince1970 * 1000))-\(mid).json", q = Launcher.q
        try await remote.put(f + ".new", line)
        guard try await remote.exec("mv -f \(q(f + ".new")) \(q(f))", timeout: 30).ok else { throw EngineError("it didn't arrive") }
        quick[id] = Date().addingTimeInterval(60)
    }

    /// Out of its mail again. False when its agent has it.
    func takeBack(_ s: AgentSession, _ mid: String) async -> Bool {
        guard let r = records[s.id], let remote = remoteFor(r) else { return false }
        let out = try? await remote.exec("cd \(Launcher.q(Self.runsDir + "/" + r.sid + "/mail")) && mv -f *-\(Launcher.q(mid)).json taken && echo taken", timeout: 30)
        return out?.stdout.contains("taken") == true
    }

    /// What its agent never read, now that its run is over: back into the line, first.
    func unheard(_ s: AgentSession) {
        var ids: [String] = []
        // Not what a side chat shows of its chat: that one's unread message was sent by the side chat too.
        for it in s.items where it.kind == .user && it.meta["queued"] != nil && it.meta["inherited"] != "1" { if let m = it.meta["msg"], !ids.contains(m) { ids.append(m) } }
        if !ids.isEmpty { AppModel.shared.sessions.handBack(s, ids) }
    }

    // MARK: the chats beside it

    /// The chat this one was taken from, when it shares its place: its side chats, sub-chats and copies in the same folder.
    func above(_ s: AgentSession) -> AgentSession? {
        guard s.provider == .claude, s.kind != .fan, !s.quiet, !s.unattended, !s.startedByAgent || s.yours, s.config.outside == nil,
              AppModel.shared.accounts.account(s.accountId)?.host == nil, let p = AppModel.shared.sessions.session(s.parentId), p.provider == .claude, p.cwd == s.cwd else { return nil }
        return p
    }

    /// The run of the chat it was taken from, when it can begin beside that one: with a copy of what is said there, or its own conversation.
    func beside(_ s: AgentSession) -> Record? {
        guard !records.isEmpty, !inCloud(s), !asking.contains(s.id), !stays.contains(s.id), !hereOnce.contains(s.id), s.background == 0, let p = above(s),
              let r = records[p.id], r.recalled != true, r.stopped != true, s.forkFrom == r.sid || s.forkFrom == nil && s.engineId != nil else { return nil }
        return r
    }

    /// The account its chat is at work on goes first, where it has one with room: only that one has the conversation at hand. On another a
    /// side chat read 925,000 tokens anew before it could answer (31 Dec 2026).
    static func together(_ list: [SignIn], with id: String?) -> [SignIn] { list.filter { $0.account.id == id } + list.filter { $0.account.id != id } }

    /// Its turn begins there. False when that didn't work: then it begins here, as any other.
    /// `wanted`: not stopped meanwhile.
    func startThere(_ s: AgentSession, _ text: String, images: [String], id mid: String, wanted: () -> Bool) async -> Bool {
        guard let p = beside(s), let remote = remoteFor(p), let a = AppModel.shared.accounts.account(s.accountId) else { return false }
        let ins = Self.together(await signIns(s).list, with: p.accounts.flatMap { $0.indices.contains(p.at ?? 0) ? $0[p.at ?? 0] : nil })
        guard !ins.isEmpty else { return false }
        if s.engine != nil { AppModel.shared.sessions.retireEngine(s, hard: false); s.state = .starting }
        let new = s.engineId == nil || s.forkFrom != nil, sid = new ? UUID().uuidString.lowercased() : s.engineId ?? ""
        let q = Launcher.q, dir = Self.runsDir + "/" + sid, epoch = (leases[sid] ?? 0) + 1, folder = Self.folderName(p.cwd)
        let there = "\(Self.home)/.claude/projects/\(folder)/\(sid).jsonl", key = p.git.map { Self.key(p.machine, $0.root) }
        do {
            var transcript = a.home + "/projects/" + folder + "/" + sid + ".jsonl", from = 0, sent = 0
            if !new {
                guard let mine = Self.transcriptPath(home: a.home, sid: sid, cwd: p.cwd) else { return false }
                transcript = mine
                // It has been there before, and nothing was said here since: it still lies there.
                let size = CloudTranscript.size(mine)
                let look = try await remote.exec("F=\(q(there)); [ -f \"$F\" ] && { wc -c < \"$F\"; tail -c 65536 \"$F\" | sha256sum | cut -d' ' -f1; }", timeout: 30).stdout.split(whereSeparator: \.isWhitespace).map(String.init)
                if look.count == 2, let n = Int(look[0]), n > 0, n <= size, look[1] == CloudTranscript.mark(mine, end: size, sent: n) { (from, sent) = (size - n, n) } else {
                    from = CloudTranscript.cut(mine); sent = size - from
                    let talk = try await CloudTranscript.send(mine, from: from) { try await remote.putPart(dir + "/" + CloudTranscript.partName($0), $1) }
                    let came = try await remote.exec("D=\(q(dir)); " + CloudTranscript.landing(there, parts: talk), timeout: 120)
                    guard Int(came.stdout.trimmed) == sent else { return false }
                }
            }
            let words = "\n\n---\n(From \(AppInfo.name), not from the user.) You run on the cloud machine where the chat you were taken from works: the same files, and what it left running. The tools of the coworker-code MCP server aren't here. "
                + "To tell that chat something, where you would use send_message with the id main: bash \(Self.runsDir)/bin/tell.sh \(p.sid) \(q(s.asked.clipped(60))) 'the message'. " + Self.macWords(dir)
            let first = Self.line(text.hasPrefix("/") ? text : text + words, images: images, id: mid)
            try await withThrowingTaskGroup(of: Void.self) { g in
                g.addTask { try await remote.put(dir + "/first.json", first) }
                for (n, t) in Self.scripts { g.addTask { try await remote.put(dir + "/" + n, Data(t.utf8)) } }
                try await g.waitForAll()
            }
            let snap = key.flatMap(ground) ?? p.git
            let prep = try await remote.exec(Self.prepareScript(sid: sid, epoch: epoch, snap: snap, cwd: p.cwd, parts: 0, sub: false, way: .shared), timeout: 60)
            guard prep.stdout.contains("ready") else { return false }
            if let snap { await GitSync.keep(snap.commit, root: snap.root, id: sid) }
            let hub = await CloudGitHub.login(), c = s.config, keys = await CloudKeys.of(p.git?.root ?? p.cwd)
            var env = ["CC_CWD": p.cwd, "CC_REPO": s.side ? "" : snap?.root ?? "", "CC_FIRST": dir + "/first.json", "CC_FORK": new ? p.sid : "", "CC_AT": new ? s.resumeAt ?? "" : "",
                       "CC_APPEND": ([c.appendSystemPrompt, Self.askedSystem, CloudGitHub.words(hub), CloudKeys.words(keys), AgentPrompts.rules].filter { !$0.trimmed.isEmpty }).joined(separator: "\n\n"),
                       "CC_MODEL": c.model, "CC_EFFORT": ModelCatalog.cliEffort(c, .claude), "CC_MOVED": Self.movedPrompt, "CC_KEYS": ins.map(\.value).joined(separator: "\n")]
            env.merge(CloudGitHub.env(hub)) { $1 }
            env.merge(Self.aloneEnv(s)) { $1 }
            // It clears nothing up: its chat hears of that.
            if s.side { env["CC_LOW"] = "0" }
            env.merge(keys.env) { mine, _ in mine }
            // Stopped, or its chat came back meanwhile: then its files are here.
            guard wanted(), beside(s) != nil else { return false }
            let pid = try await remote.startKept(sid, "bash \(q(Self.runsDir + "/bin/run.sh")) \(q(sid)) \(epoch)", env: env)
            put(Record(session: s.id, sid: sid, machine: p.machine, epoch: epoch, cwd: p.cwd, transcript: transcript, git: snap, started: Date(), queuePaused: s.upNextPaused && !s.upNextFailed, pid: pid,
                       talkFrom: from, talkSent: sent, home: a.id, accounts: ins.map(\.account.id), at: 0, folders: p.folders, mail: true, light: s.side ? true : nil, first: mid))
        } catch { return false }
        s.upNextPaused = true
        s.banner = nil
        s.state = .idle
        quick[s.id] = Date().addingTimeInterval(120)
        if !s.side { s.append(.note("Works in the cloud, beside the chat it was taken from and in the same files.")) }
        if !wanted() { _ = stopCloud(s) }
        Task { await follow(s.id) }
        return true
    }

    /// What lies beside a run first, and is put in place with it (prepareScript).
    static var scripts: [(String, String)] { [("run.new", runner), ("wait.new", waiter), ("bring.new", bringer), ("tell.new", teller), ("talk.new", talker), ("point.new", pointer), ("mend.new", mender), ("hold.new", holder)] }

    // MARK: on the machine

    /// One run of Claude Code that can be written to while it works.
    nonisolated static let talker = #"""
    #!/usr/bin/env python3
    # Coworker Code: one run of Claude Code that can be written to while it works. What the Mac puts into $D/mail reaches it at its next step.
    #   talk.py $D claude ARGS...      CC_SAY: the first message, or CC_FIRST: a file with it as a line of stream-json
    #   CC_ALONE: its goal so far, and the words that carry it on (CloudAlone.swift). With the Mac away its next turn begins here.
    import errno, json, os, re, signal, subprocess, sys, threading, time, uuid
    D, args = sys.argv[1], sys.argv[2:]
    say, first = os.environ.pop("CC_SAY", ""), os.environ.pop("CC_FIRST", "")
    MAIL = os.path.join(D, "mail"); os.makedirs(MAIL, exist_ok=True)
    lock = threading.RLock()
    unread, tasks = {}, set()      # sent and not read yet: its id and its file; what it left running
    turn, over, shut, since = True, False, False, 0.0
    alone, MINUTE, AWAY = os.environ.pop("CC_ALONE", ""), float(os.environ.get("CC_MINUTE", 60)), float(os.environ.get("CC_AWAY", 60))

    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    with open(os.path.join(D, "agent"), "w") as f: f.write(str(p.pid))
    signal.signal(signal.SIGTERM, lambda *_: p.terminate())

    def put(line):
        try: p.stdin.write(line.strip() + b"\n"); p.stdin.flush(); return True
        except (OSError, ValueError): return False

    log = bytearray()
    def write(data=b""):
        """Into the run's log. What a full disk doesn't take waits here for room: False."""
        log.extend(data)
        while log:
            try: n = os.write(1, log)
            except OSError as e:
                if e.errno not in (errno.ENOSPC, errno.EDQUOT): raise
                try: os.unlink(os.path.join(D, "room"))
                except OSError: pass
                return False
            del log[:n]
        return True

    LOW, told, looked = float(os.environ.get("CC_LOW", 1.5e9)), None, 0.0
    def short():
        """The machine's disk is nearly full: the agent hears it in time, and once more when it got much worse."""
        global told, looked
        if time.time() - looked < 15: return
        looked = time.time()
        s = os.statvfs(D); free = s.f_bavail * s.f_frsize
        if not LOW or free > LOW or told is not None and free > told / 3: return
        told = free
        line = json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "(From Coworker Code, not from the user.) The cloud machine's disk is nearly full: %d MB are left, and other chats use it too. On a full disk nothing can be saved. So first delete what you made here yourself and don't need any more, and what can be had again: build folders, downloads, package caches, your files in /tmp. Leave alone what other chats made, and what you can't tell. Then go on with your work. Mention it only when it changes something for the user." % (free / 1e6)}]}, "parent_tool_use_id": None, "session_id": "", "uuid": str(uuid.uuid4())}).encode()
        if put(line): unread[json.loads(line)["uuid"]] = ""

    def below(pid):
        """Every process under this one."""
        kids = {}
        for l in subprocess.run(["ps", "-eo", "pid=,ppid="], capture_output=True, text=True).stdout.split("\n"):
            a = l.split()
            if len(a) == 2: kids.setdefault(int(a[1]), []).append(int(a[0]))
        out, go = [], [pid]
        while go:
            for k in kids.get(go.pop(), []): out.append(k); go.append(k)
        return out

    class Goal:
        """What the Mac does between two turns of a chat with a goal (Goals.swift), for when it is away. The same rules, as far as they need nobody."""
        TAG = re.compile(r"^ {0,3}<goal>((?:(?!\n[ \t]*\n|</?goal)[\s\S]){1,3000})</goal>", re.M)
        SAID = re.compile(r'<goal-status((?:\s+[a-z]+\s*=\s*"[^"\n]*")*)\s*(?:/>|>((?:(?!</?goal)[\s\S]){0,2000})</goal-status>)')
        def __init__(self, given):
            self.file = os.path.join(D, "goal.json")
            try:
                with open(self.file) as f: self.g = json.load(f)
            except (OSError, ValueError): self.g = json.loads(given)
            self.words, self.texts, self.tools, self.next = json.loads(given)["words"], [], 0, None
            self.ended = 0.0
        def save(self):
            # A full disk takes it the next time.
            try:
                with open(self.file + ".new", "w") as f: json.dump(self.g, f)
                os.replace(self.file + ".new", self.file)
            except OSError: pass
        def heard(self, m):
            """A line of the agent's: its words, and what it does."""
            if m.get("parent_tool_use_id"): return
            for c in (m.get("message") or {}).get("content") or []:
                if not isinstance(c, dict): continue
                if c.get("type") == "text": self.texts.append(c.get("text") or "")
                elif c.get("type") == "tool_use": self.tools += 1
        def asked(self):
            """Somebody wrote: what held it back counts from nothing again, and a goal that is reached is over."""
            self.next, g = None, self.g
            if g.get("state") == "reached": g["text"] = ""
            g.update(state="working", yours=False, idle=0, silent=0, checks=0, waited=0, inCheck=False)
        def turned(self):
            """Its turn is over: what comes next, as (kind, seconds), or None for nothing without somebody."""
            text = re.sub(r"^[ \t]*(```|~~~)[\s\S]*?^[ \t]*\1[ \t]*$", "", "\n".join(self.texts), flags=re.M)
            text = re.sub(r"`[^`\n]+`", "", text)
            did, self.texts, self.tools, self.ended, g = self.tools, [], 0, time.time(), self.g
            named, said = self.TAG.findall(text), self.SAID.findall(text)
            if named and not g.get("yours"):
                if not g.get("text") or g.get("state") == "reached": g.update(turns=0, calls=0, checks=0, idle=0, silent=0, waited=0)
                g["text"], g["state"] = re.sub(r"\s+", " ", named[-1]).strip(), g.get("state") if g.get("state") == "checking" else "working"
            self.next = None
            # It says where it is and never named the goal: it went to the cloud in the middle of the sentence that did.
            if said and not g.get("text"): g.update(text=self.words["whole"], state="working")
            if not g.get("text") or g.get("state") in ("reached", "blocked", "paused"): self.save(); return
            attrs = dict(re.findall(r'([a-z]+)\s*=\s*"([^"]*)"', said[-1][0])) if said else {}
            state = (attrs.get("state") or "working").lower() if said else None
            checking, waited = g.get("state") == "checking" or g.get("inCheck"), 0 if did >= 10 else g.get("waited", 0)
            g["calls"] = g.get("calls", 0) + did
            g["idle"], g["silent"] = 0 if did else g.get("idle", 0) + 1, 0 if said else g.get("silent", 0) + 1
            g["waited"], g["inCheck"] = 0, False
            if state in ("met", "reached", "done", "complete", "completed"):
                if not checking and g.get("checks", 0) < 3 and (g.get("turns", 0) > 0 or g["calls"] >= 10 or g.get("yours")):
                    g["state"], g["checks"] = "checking", g.get("checks", 0) + 1
                    self.next = ("check", 1.0)
                else: g["state"] = "reached"
            elif state == "blocked": g["state"] = "blocked"
            elif state == "waiting":
                if waited >= 1440: g["state"] = "paused"
                else:
                    try: asked = int(attrs.get("minutes") or 10)
                    except ValueError: asked = 10
                    n = max(min(max(asked, 1), 1440), min(120, waited // 3))
                    g.update(state="waiting", waited=waited + n, idle=0, inCheck=bool(checking))
                    self.next = ("wait", n * MINUTE)
            else:
                g["state"] = "working"
                if g["idle"] < 3 and g["silent"] < 3 and g.get("turns", 0) < 60: self.next = ("on", 1.0)
                else: g["state"] = "paused"
            self.save()
        def seen(self):
            try: return os.stat(os.path.join(D, "seen")).st_mtime
            except OSError: return 0.0
        def due(self):
            """'end': the Mac takes it from here, or nothing is left. 'stay': not decided yet, or it waits. Else the words of the next turn."""
            if not self.next or os.path.exists(os.path.join(D, "stop")): return "end"
            now, seen = time.time(), self.seen()
            if now - seen < AWAY: return "end" if seen > self.ended else "stay"
            kind, wait = self.next
            if now < self.ended + wait:
                try: os.makedirs("/tmp/vps", exist_ok=True); open("/tmp/vps/busy", "w").close()
                except OSError: pass
                return "stay"
            self.next = None
            if kind != "wait": self.g["turns"] = self.g.get("turns", 0) + 1
            if self.g["state"] == "waiting": self.g["state"] = "checking" if self.g.get("inCheck") else "working"
            self.save()
            # As the runner writes them: the Mac knows such a line by how it begins.
            write(json.dumps({"type": "coworker_cloud", "subtype": "goal", "does": kind, "text": self.g["text"]}, separators=(",", ":")).encode() + b"\n")
            return self.words["check" if kind == "check" else "next"].replace("@GOAL@", self.g["text"])
    goal = Goal(alone) if alone else None

    def message(text):
        return json.dumps({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": text}]}, "parent_tool_use_id": None, "session_id": "", "uuid": str(uuid.uuid4())}).encode()

    def end(now):
        """Nothing more comes. `now`: what it left running isn't waited for."""
        global shut
        if shut: return
        shut = True
        left = below(p.pid) if now else []
        try: p.stdin.close()
        except OSError: pass
        if now:
            def stop():
                try: p.wait(1.5)
                except subprocess.TimeoutExpired: p.terminate()
                for k in left:
                    try: os.kill(k, signal.SIGTERM)
                    except OSError: pass
            threading.Thread(target=stop, daemon=True).start()

    def look():
        """Hands over what came, and ends the run once nothing is left to do."""
        global since
        with lock:
            if shut: return
            if over: end(True); return
            for n in sorted(x for x in os.listdir(MAIL) if x.endswith(".json")):
                f = os.path.join(MAIL, n)
                with open(f, "rb") as h: line = h.read()
                try: u = json.loads(line).get("uuid") or n
                except ValueError: os.rename(f, f + ".bad"); continue
                if not put(line): return
                os.rename(f, f + ".sent"); unread[u] = f; since = 0.0
                if goal: goal.asked()
            if turn and not unread: short()
            if turn or unread: since = 0.0; return
            if os.path.exists(os.path.join(D, "mac")): end(True); return
            # Not for a server it started, which never ends: half an hour after its turn the goal goes on all the same.
            if tasks and not (goal and goal.next and time.time() - goal.ended > 30 * MINUTE): since = 0.0; return
            # A moment, for a turn that begins by itself.
            if not since: since = time.time()
            elif time.time() - since > 1.5:
                words = goal.due() if goal else "end"
                if words == "end": end(False)
                elif words != "stay":
                    line = message(words)
                    if put(line): unread[json.loads(line)["uuid"]] = ""; since = 0.0

    def watch():
        while p.poll() is None:
            look()
            with lock: write()
            time.sleep(0.3)
        # Something it started may hold its output open for hours.
        time.sleep(2); done()

    def done():
        lock.acquire()
        # An hour, for somebody to make room.
        for _ in range(1200):
            if write(): break
            time.sleep(3)
        # What it never read goes to who comes next: another account, or back to the Mac.
        for f in filter(None, unread.values()):
            try: os.rename(f + ".sent", f)
            except OSError: pass
        code = p.wait(); code = code if code >= 0 else 128 - code
        # Ended here with its turn done, that is no failure; ended for an error, it is one whatever it says.
        if over: code = code or 1
        elif shut: code = 0
        os._exit(code)

    def heard(m):
        global turn, over
        t, s = m.get("type"), m.get("subtype")
        if t == "system":
            if s == "init": turn = True
            elif s == "task_started": tasks.add(m.get("task_id"))
            elif s == "task_notification" or s == "task_updated" and (m.get("patch") or {}).get("status") in ("completed", "failed", "killed", "stopped", "cancelled"): tasks.discard(m.get("task_id"))
            elif s == "session_state_changed" and m.get("state") == "idle": turn = False
        elif t == "user" and m.get("uuid") in unread:
            # Read: started again after a stop it isn't handed over once more.
            f = unread.pop(m["uuid"]); turn = True
            if f:
                try: os.rename(f + ".sent", f + ".read")
                except OSError: pass
        elif t == "assistant" and goal: goal.heard(m)
        elif t == "result":
            turn = False
            # It closed an empty turn about work that had ended, before it read what it was sent.
            if m.get("num_turns") == 0 and not m.get("is_error"): return
            # Out of its limit or signed out: the next account goes on.
            if m.get("is_error"): over = True
            elif goal: goal.turned()

    if first:
        with open(first, "rb") as h: line = h.read()
    else: line = message(say)
    unread[json.loads(line)["uuid"]] = ""
    put(line)
    threading.Thread(target=watch, daemon=True).start()
    for raw in p.stdout:
        with lock: write(raw)
        if raw[:1] != b"{": continue
        try: m = json.loads(raw.decode("utf-8", "replace"))
        except ValueError: continue
        if isinstance(m, dict):
            with lock: heard(m)
    done()
    """#

    /// From a chat there to the one it was taken from, whose agent reads it at its next step.
    nonisolated static let teller = #"""
    #!/bin/bash
    # Coworker Code: tell.sh SESSION 'who says it' 'what'
    exec python3 -I - "$HOME/.coworker-cloud/$1" "$2" "$3" <<'TELL'
    import json, os, sys, time, uuid
    d, who, what = sys.argv[1:4]
    if open(d + "/status").read().strip() != "running": sys.exit("It isn't at work here right now, so it can't read this. Tell the user what it has to know.")
    u, m = str(uuid.uuid4()), d + "/mail"
    os.makedirs(m, exist_ok=True)
    f = "%s/%d-%s.json" % (m, time.time() * 1000, u)
    with open(f + ".new", "w") as h: json.dump({"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "(From the chat “%s” beside this one: its agent wrote this, not the user.) %s" % (who, what)}]}, "parent_tool_use_id": None, "session_id": "", "uuid": u}, h)
    os.rename(f + ".new", f)
    print("It reads that at its next step.")
    TELL
    """#

    /// Where a copy of a conversation begins: after the last thing in it that is whole. `$2`: the place that was asked for, if it is there.
    nonisolated static let pointer = #"""
    import json, sys
    path, want = sys.argv[1], sys.argv[2]
    at, open_ = "", set()
    for raw in open(path, "rb"):
        if want and want.encode() in raw and ('"uuid":"%s"' % want).encode() in raw.replace(b'": "', b'":"'): print(want); sys.exit()
        if b'"assistant"' not in raw and b'"user"' not in raw: continue
        try: m = json.loads(raw)
        except ValueError: continue
        if m.get("isSidechain") or m.get("type") not in ("assistant", "user"): continue
        c = (m.get("message") or {}).get("content")
        kinds = [b for b in c if isinstance(b, dict)] if isinstance(c, list) else []
        for b in kinds:
            if b.get("type") == "tool_use": open_.add(b.get("id"))
            if b.get("type") == "tool_result": open_.discard(b.get("tool_use_id"))
        done = any(b.get("type") == ("text" if m["type"] == "assistant" else "tool_result") for b in kinds)
        if done and not open_ and m.get("uuid"): at = m["uuid"]
    print(at)
    """#
}
