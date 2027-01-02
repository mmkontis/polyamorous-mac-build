import Foundation

/// Drives the real `claude` CLI headless: stream-json in and out, plus the stdio control protocol the Agent SDK uses
/// (permission prompts, interrupt, mode changes). One process per session; it stays alive across turns.
@MainActor
final class ClaudeEngine: Engine {
    /// The chat it speaks for. A chat can be deleted while an answer is still on its way: what comes in after that goes to a
    /// chat that is in no list. (It was an unowned link, and the late answer ended the app.)
    private weak var chat: AgentSession?
    private var session: AgentSession { chat ?? .gone }
    private var proc: LineProcess?
    private var counter = 0
    private var pendingControl: [String: (JSON) -> Void] = [:]
    private var permissionInputs: [String: (input: Any, suggestions: Any?)] = [:]
    /// Questions waiting for you, by request: its own (AskUserQuestion), or an MCP server's passed on (elicitation).
    private var questions: [String: (form: AskForm, mcp: Bool)] = [:]
    private var streamMsg: [String: String] = [:]      // parent key -> current message id
    private var liveItems: [String: String] = [:]      // "msgId:index" -> item id
    private var finalized: Set<String> = []
    private var gotResult = false
    private var limitShown = false   // this turn's usage-limit message is on screen already (limitReached)
    private var retired = false      // ended by a move or a restart: whatever it still prints is not this session's
    // Background work (agents, shell commands, monitors) by task id -> the tool call that started it. It keeps running
    // after the turn's result; when it ends, the CLI starts a new turn by itself to report it.
    private var backgroundTasks: [String: String] = [:] { didSet { session.background = backgroundTasks.count } }
    /// The commands and agents among them that the turn waits for, by task: they can go on in the background (makeWay).
    private var inFront: [String: String] = [:]
    /// Messages of yours that don't wait for those.
    private var urgent: Set<String> = []
    private var turnOpen = false     // between a turn's first line (init) and its result
    private var unread: [String] = []   // messages it hasn't read yet, by our id, oldest first
    // Agents VPS mode: no local process; each turn is one streamed exec of `claude -p` on the machine.
    private var vpsMachine: String?
    private var vpsToken: String?
    private var vpsTask: Task<Void, Never>?
    private var vpsFork = false
    /// What a copy of a chat shows but its transcript lacks (ForkPoint.swift): goes along with the first message.
    private var missed: String?
    /// Which run the turn now is: one before it can still be on its way out when the next begins (a goal's comes a second
    /// later), and its exit is not this one's.
    private var vpsRun = 0
    private var remoteErr = ""

    init(session: AgentSession) { self.chat = session }

    /// Alarms it set itself: the wake-up it asked for last, and its schedules by job. (A Monitor is background work, and
    /// counted as that while it runs.)
    private var wakeUpAt: Date?
    private var schedules: [String: Date] = [:]
    private(set) var holdsGrants = false     // an "Always Allow" it keeps for this process alone, not in a settings file
    /// What this process was started with: the CLI takes an effort only then.
    private(set) var startedEffort: String?
    var wakesAt: Date? { ([wakeUpAt].compactMap { $0 } + schedules.values).filter { $0 > Date() }.min() }

    var isAlive: Bool { proc?.isRunning ?? (vpsMachine != nil) }
    var pid: Int32? { proc.flatMap { $0.isRunning && $0.pid > 0 ? $0.pid : nil } }

    private static let recapIntro = "You are continuing a conversation that started in another session (another account or machine). The recent conversation was:\n\n"

    private var extraPrompt: String {
        var parts: [String] = []
        if !session.config.appendSystemPrompt.trimmed.isEmpty { parts.append(session.config.appendSystemPrompt) }
        if let r = session.recap, !r.isEmpty { parts.append(Self.recapIntro + r) }
        // The Browser Harness runs on this Mac: only sessions here can reach it.
        if AppModel.shared.accounts.account(session.accountId)?.host == nil, let hint = AppModel.shared.browser.agentHint { parts.append(hint) }
        if AppModel.shared.accounts.account(session.accountId)?.host == nil { parts.append(AgentScreens.hint) }
        // Files it makes show in the chat; only sessions on this Mac (a VPS's files aren't here).
        if let a = AppModel.shared.accounts.account(session.accountId), a.host == nil { parts.append(AgentPrompts.artifacts) }
        // A comparison is a table at once, wherever it runs.
        parts.append(AgentPrompts.rules)
        // Next steps it offers show as buttons (Answer.swift).
        parts.append(AgentPrompts.suggest)
        // Long commands go in the background while it keeps coding.
        parts.append(AgentPrompts.background)
        // Its steps as a checklist, where our own tools are (the same rule as in start).
        if AppModel.shared.accounts.account(session.accountId)?.host == nil, session.config.strictMCP != true { parts.append(AgentPrompts.checklist); if AppModel.shared.browser.agentHint == nil { parts.append(BrowserTools.hint) } }
        if TerminalTools.allowed(session) { parts.append(TerminalTools.hint) }
        return parts.joined(separator: "\n\n")
    }

    /// How long the first message waits for MCP servers that are still connecting, in milliseconds (Claude Code 2.1.274 or later).
    static let serverWait = "CLAUDE_CODE_MCP_STARTUP_WAIT_MS"
    /// Work nobody waits for gives a slow server twice the time. It had the CLI's own 30 s, and with one server down every turn of a
    /// sub-session began half a minute late (26 Dec 2026).
    static func serverPatience(unattended: Bool) -> String { unattended ? "10000" : "5000" }

    /// The longest an agent may let a command run in the background: Claude Code stopped one after two hours whatever was asked
    /// for. Pages went offline while you had them open, and watchers of a long job were gone before it ended (26 Dec 2026).
    /// Eight hours and not for ever: a goal waits for what still runs, the chat can't move to another account for pace, and the
    /// Mac stays awake. For the same reason one without a time of its own still ends after Claude Code's 30 minutes: it may
    /// hang. Agents are told to ask for the longest one for a server (AgentPrompts.background).
    static let longRuns = ["BASH_MAX_TIMEOUT_MS": "28800000"]

    /// What waits for somebody holds the chat up no longer. What an MCP server does as a task of its own (a password window, for as long
    /// as you take) goes on beside the chat from its first second, and any other call of a server after two minutes. A chat stood behind
    /// such a window until it gave up, and "done" went unread (1 Jan 2027).
    static let aside = ["CLAUDE_AUTO_BACKGROUND_TASKS": "1"]

    func start(resume: String?, fork: Bool) async throws {
        if let acct = AppModel.shared.accounts.account(session.accountId), acct.isVPS {
            // Over there every tool runs without a question.
            if session.config.outside != nil { throw EngineError(Router.onlyHere) }
            guard let machine = acct.vpsMachine, let token = SecretStore.get(AgentsVPS.tokenName(acct.id)) else {
                throw EngineError("This VPS account has no saved sign-in. Add it again from Accounts › Agents VPS.")
            }
            if !session.cwd.hasPrefix("/home/user") {
                session.cwd = "/home/user/" + ((session.cwd as NSString).lastPathComponent.isEmpty ? "work" : (session.cwd as NSString).lastPathComponent)
            }
            session.append(.note("Waking the VPS machine “\(machine)”…"))
            try await AppModel.shared.vps.ensure(machine)
            vpsMachine = machine
            vpsToken = token
            vpsFork = fork
            if resume == nil { session.engineId = nil }
            return
        }
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--include-partial-messages", "--permission-prompt-tool", "stdio",
                    // Each message comes back when the agent actually reads it: until then it shows as queued and can
                    // be taken back (cancel_async_message).
                    "--replay-user-messages"]
        let c = session.config
        if let resume {
            args += ["--resume", resume]
            if fork { args.append("--fork-session") }
            // A side chat cut at an earlier message (the desktop app's rewind does the same).
            if fork {
                let from = await AppModel.shared.sessions.forkStart(session)
                if let at = from.at { args += ["--resume-session-at", at] }
                missed = from.missed
            }
        } else {
            // A fresh conversation gets its id from us, saved before the CLI says it: if the app froze or quit, or the
            // turn was stopped before the CLI's first line was read, the next start still finds the transcript.
            let sid = UUID().uuidString.lowercased()
            args += ["--session-id", sid]
            session.startedId = sid
        }
        if !c.model.isEmpty { args += ["--model", c.model] }
        if !c.effort.isEmpty { args += ["--effort", ModelCatalog.cliEffort(c, .claude)] }
        startedEffort = ModelCatalog.cliEffort(c, .claude)
        if !c.permissionMode.isEmpty, c.permissionMode != "default" || c.outside != nil { args += ["--permission-mode", c.permissionMode] }
        if let o = c.outside { args += ["--settings", o.settings(session.id)] }
        // Always allowed, so the picker can switch a running session into bypass without a restart.
        args.append("--allow-dangerously-skip-permissions")
        if !extraPrompt.isEmpty { args += ["--append-system-prompt", extraPrompt] }
        session.recap = nil
        // Showing its checklist changes nothing, so it never asks.
        args += ["--allowedTools", [c.allowedTools.trimmed, Checklist.claudeTool].filter { !$0.isEmpty }.joined(separator: ",")]
        if !c.disallowedTools.trimmed.isEmpty { args += ["--disallowedTools", c.disallowedTools.trimmed] }
        if !c.agentsJSON.trimmed.isEmpty { args += ["--agents", c.agentsJSON.trimmed] }
        // The session's own MCP config, plus the app's own server
        // (jobs from chat, the side panel's browser, CoworkerMCP.swift). An MCP test gets its one server and nothing else.
        let local = AppModel.shared.accounts.account(session.accountId)?.host == nil
        let strict = c.strictMCP == true
        let extra = local && !strict ? [CoworkerMCP.claudeConfig(session: session)] : []
        let mcp = ([Self.ownMCP(c)] + extra).filter { !$0.isEmpty }
        if !mcp.isEmpty { args += ["--mcp-config"] + mcp }
        if strict { args.append("--strict-mcp-config") }
        for d in c.addDirs.split(separator: ",").map({ String($0).trimmed }) where !d.isEmpty { args += ["--add-dir", d] }

        guard let acct = AppModel.shared.accounts.account(session.accountId) else { throw EngineError("No account selected.") }
        if c.outside != nil, acct.host != nil { throw EngineError(Router.onlyHere) }
        guard var l = Launcher.claude(acct, args, cwd: session.cwd) else { throw EngineError("Claude Code CLI not found. Install it, then try again.") }
        // File checkpoints, so "Restore files to before this message" can undo an agent's edits (rewind_files).
        if acct.host == nil {
            l.env["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] = "1"
            // It says when it is done with everything it had to do (session_state_changed).
            l.env["CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS"] = "1"
            // A chat doesn't wait long for an MCP server that is down: one held back every first message for 30 s (25 Dec 2026). Its
            // tools come as soon as it answers. A test of a server gives it its time.
            if !strict, l.env[Self.serverWait] == nil { l.env[Self.serverWait] = Self.serverPatience(unattended: session.unattended) }
            for (k, v) in Self.longRuns where l.env[k] == nil { l.env[k] = v }
            // (A test of a server makes one call and waits for it.)
            if !strict { for (k, v) in Self.aside where l.env[k] == nil { l.env[k] = v } }
        }
        // It would read a file by itself, without a question, wherever a stranger's words name one with an @.
        if c.outside != nil { l.env["CLAUDE_CODE_DISABLE_FILE_MENTIONS"] = "1" }
        let p = LineProcess(l)
        // Only the session's current engine speaks for it: a CLI replaced by a move or a restart can still print or
        // exit afterwards, and used to mark the session idle while its new CLI worked.
        p.onJSON = { [weak self] m in guard let self, self.session.engine === self else { return }; self.handle(m) }
        p.onExit = { [weak self] code in
            guard let self else { return }
            if self.session.engine === self { self.exited(code) } else { self.proc = nil }
        }
        try p.start()
        proc = p
        gotResult = false
        // forwardSubagentText: subagent text and thinking arrive too, tagged with parent_tool_use_id.
        control(["subtype": "initialize", "hooks": NSNull(), "forwardSubagentText": true]) { [weak self] resp in self?.applyInitialize(resp) }
    }

    func send(_ text: String, images: [String]) {
        gotResult = false
        limitShown = false
        // A memory tool (Lean) may have paused an idle CLI with SIGSTOP; a message to a paused CLI would hang.
        wakeUp()
        if vpsMachine != nil { runRemote(text + Attachments.remoteNote(images)); return }
        let text = (missed ?? "") + text
        missed = nil
        var msg: JSON = [
            "type": "user",
            "message": ["role": "user", "content": Self.content(text, images: images)],
            "parent_tool_use_id": NSNull(),
            "session_id": session.engineId ?? "",
        ]
        // Our own id for the message: the CLI keeps it, echoes it when read, and takes it as the point to rewind to.
        if let u = session.nextMessageUUID { msg["uuid"] = u; unread.append(u); session.nextMessageUUID = nil }
        proc?.send(JSONText.encode(msg))
    }

    /// How long a message of yours waits for what runs, in case that is over at once.
    static var patience = 2.0

    /// A message of yours is read now, whatever command or agent the turn waits for: that goes on in the background, and the agent hears
    /// when it ends. It stood unread until then, for as long as the command took.
    func makeWay(for message: String) {
        guard vpsMachine == nil, unread.contains(message) else { return }
        urgent.insert(message)
        clearWay(in: Self.patience)
    }

    private func clearWay(in seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in MainActor.assumeIsolated { self?.clearWay() } }
    }

    private func clearWay() {
        urgent.formIntersection(unread)
        guard !retired, !urgent.isEmpty, turnOpen else { return }
        // Each by its call: without one the CLI would also take what its agents run for themselves.
        for call in Set(inFront.values) { control(["subtype": "background_tasks", "tool_use_id": call]) }
        inFront = [:]
    }

    /// What went wrong, in the CLI's own words, for a turn that ended with no text. Its notes to itself are left out.
    static func why(_ m: JSON) -> String? {
        let all = ((m["errors"] as? [String]) ?? []).map(\.trimmed).filter { !$0.isEmpty && !$0.hasPrefix("[") }
        return all.isEmpty ? nil : all.joined(separator: "\n").clipped(600)
    }

    /// A user message's content blocks: the pictures first (as the API advises), then the text.
    static func content(_ text: String, images: [String]) -> [JSON] {
        var out: [JSON] = images.compactMap { p in
            Attachments.base64(p).map { ["type": "image", "source": ["type": "base64", "media_type": $0.media, "data": $0.data]] }
        }
        if !text.isEmpty || out.isEmpty { out.append(["type": "text", "text": text]) }
        return out
    }

    func interrupt() {
        if vpsMachine != nil {
            vpsTask?.cancel()
            session.append(.note("Stopped following the VPS run. It may still finish on the machine."))
            session.state = .idle
            AppModel.shared.sessions.turnDied(session)
            return
        }
        interruptedAt = Date()
        // What it hasn't read yet goes too. Left in its queue, it started on that at once, in a chat that said it had stopped.
        control(["subtype": "interrupt", "cancel_queued": true]) { [weak self] r in
            guard let self, !self.retired else { return }
            self.takenBack((r.d("response")?.a("cancelled") as? [String]) ?? [])
        }
    }

    private func takenBack(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        unread.removeAll { ids.contains($0) }
        AppModel.shared.sessions.handBack(session, ids, unbegun: !turnOpen)
        // Taken back before its turn began: no result will come to end that.
        if !turnOpen { rest() }
        AppModel.shared.sessions.save()
    }

    /// Nothing runs and nothing it was sent is still to be read, though no result said so.
    private func rest() {
        guard unread.isEmpty, session.state.busy, session.state != .waiting else { return }
        session.state = .idle
        session.turnPrompt = nil
        // Continued after a quit and stopped before it began: that Stop holds at the next launch too.
        session.resuming = false
        session.wasInterrupted = false
    }

    /// When the app stopped this turn itself (Stop, the Mac going to sleep, a move): the CLI then reports the calls in
    /// flight as rejected and the turn as "error during execution", which read as "you declined it" and a red error.
    private var interruptedAt: Date?
    private var stoppedByApp: Bool { interruptedAt.map { Date().timeIntervalSince($0) < 30 } ?? false }
    static func isRejection(_ out: String) -> Bool {
        let low = out.lowercased()
        return low.contains("doesn't want to proceed") || low.contains("request interrupted") || low.contains("was rejected")
    }

    /// One turn on the Agents VPS. Tools run without asking there: the machine is a sandbox and has no way to
    /// answer a permission prompt mid-run.
    private func runRemote(_ text: String) {
        guard let machine = vpsMachine, let token = vpsToken else { return }
        session.heard()     // the machine has it, and goes on whatever happens here
        let c = session.config
        var args = ["-p", "\"$COWORKER_PROMPT\"", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--permission-mode", "bypassPermissions"]
        let q = Launcher.q
        if let id = session.engineId ?? session.forkFrom {
            args += ["--resume", q(id)]
            if session.engineId == nil || vpsFork { args.append("--fork-session"); vpsFork = false }
        }
        if !c.model.isEmpty { args += ["--model", q(c.model)] }
        if !c.effort.isEmpty { args += ["--effort", q(ModelCatalog.cliEffort(c, .claude))] }
        if !extraPrompt.isEmpty { args += ["--append-system-prompt", q(extraPrompt)] }
        if !c.disallowedTools.trimmed.isEmpty { args += ["--disallowedTools", q(c.disallowedTools.trimmed)] }
        session.recap = nil
        let cmd = "mkdir -p \(q(session.cwd)) && cd \(q(session.cwd)) && claude " + args.joined(separator: " ")
        let env = ["COWORKER_PROMPT": text, "CLAUDE_CODE_OAUTH_TOKEN": token]
        remoteErr = ""
        vpsRun += 1
        let run = vpsRun
        vpsTask = Task { [weak self] in
            do {
                // This Mac's GitHub account, as for a chat that was sent there (CloudGitHub.swift).
                let hub = CloudGitHub.env(await CloudGitHub.login())
                guard !Task.isCancelled else { return }
                for try await chunk in AppModel.shared.vps.run(machine, cmd, env: env.merging(hub) { $1 }) {
                    guard let self else { return }
                    if let out = chunk.s("stdout") {
                        for l in out.split(separator: "\n") { self.handle(String(l)) }
                    } else if let err = chunk.s("stderr") {
                        self.remoteErr = String((self.remoteErr + err).suffix(4000))
                    } else if let code = chunk.n("exit_code"), run == self.vpsRun {
                        self.remoteDone(Int32(code))
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, run == self.vpsRun else { return }
                self.session.append(.error(error.localizedDescription))
                self.session.state = .failed(error.localizedDescription)
                AppModel.shared.sessions.turnDied(self.session)
            }
        }
    }

    private func remoteDone(_ code: Int32) {
        if code != 0 && !gotResult {
            let msg = remoteErr.trimmed.isEmpty ? "Claude Code on the VPS stopped (exit \(code))." : remoteErr.trimmed.clipped(800)
            if Self.looksLikeLimit(msg) {
                if limitReached(msg) { return }
            } else {
                session.append(.error(msg))
            }
            session.state = .failed(msg)
        } else if session.state.busy {
            session.state = .idle
        } else { return }
        AppModel.shared.sessions.turnDied(session)
    }

    func setMode(_ mode: String) { control(["subtype": "set_permission_mode", "mode": mode]) }

    /// The chat's own MCP servers. The file of a job that something outside started goes with the job: its chat goes on without the
    /// job's apps, where the CLI would refuse to start.
    static func ownMCP(_ c: SessionConfig) -> String {
        let own = c.mcpConfig.trimmed
        return c.outside != nil && own.hasPrefix("/") && !FileManager.default.fileExists(atPath: own) ? JobTrigger.none : own
    }

    func setModel(_ model: String) { control(["subtype": "set_model", "model": model.isEmpty ? NSNull() : model]) }

    func terminate() {
        wakeUp()
        retired = true
        vpsTask?.cancel()
        vpsMachine = nil
        proc?.terminate()
        proc = nil
        dropControls()
    }

    func stop() {
        wakeUp()
        retired = true
        vpsTask?.cancel()
        vpsMachine = nil
        proc?.closeInput()
        dropControls()
        let p = proc
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { p?.terminate() }
        proc = nil
    }

    func respond(permission itemId: String, allow: Bool, always: Bool) {
        guard let i = session.index(of: itemId), let reqId = session.items[i].meta["requestId"],
              let saved = permissionInputs.removeValue(forKey: reqId) else { return }
        var r: JSON
        if allow {
            r = ["behavior": "allow", "updatedInput": saved.input]
            if always, let s = saved.suggestions {
                r["updatedPermissions"] = s
                if (s as? [JSON])?.contains(where: { $0.s("destination") == "session" }) == true { holdsGrants = true }
            }
        } else {
            r = ["behavior": "deny", "message": "The user declined this action in Coworker Code."]
        }
        let msg: JSON = ["type": "control_response", "response": ["subtype": "success", "request_id": reqId, "response": r]]
        proc?.send(JSONText.encode(msg))
        session.mutate(itemId) { $0.status = allow ? (always ? "always" : "allowed") : "denied" }
        if !session.items.contains(where: \.blocks) { session.state = .running }
    }

    func answer(_ itemId: String, _ answers: [String: [String]]?) {
        guard let i = session.index(of: itemId), let reqId = session.items[i].meta["requestId"], let q = questions.removeValue(forKey: reqId) else { return }
        reply(reqId, q, answers, declined: AskForm.declined(session.items[i]))
        session.mutate(itemId) {
            $0.status = answers == nil ? "denied" : "answered"
            $0.text = answers.map { q.form.summary($0) } ?? ""
        }
        settleWaiting()
    }

    /// How long the agent waits for your answer to a question of its own before it works on. While you have the chat in front of you, or
    /// are half through your answer, four times that.
    static var standsStill = 30.0

    private func goOnSoon(_ itemId: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.standsStill) { [weak self] in MainActor.assumeIsolated { self?.goOnWithout(itemId) } }
    }

    /// Nobody has answered yet: the question stays open in the chat, and the agent goes on with what doesn't depend on it. Your answer
    /// reaches it as a message, as with Codex's open questions.
    private func goOnWithout(_ itemId: String) {
        guard !retired, let i = session.index(of: itemId), session.items[i].blocks, let reqId = session.items[i].meta["requestId"] else { return }
        let model = AppModel.shared, reads = model.isFront() && model.chatsOnScreen.contains(session.id)
        let since = max(reads ? session.items[i].at : .distantPast, session.answering ?? .distantPast)
        if Date().timeIntervalSince(since) < Self.standsStill * 4 { goOnSoon(itemId); return }
        guard let q = questions.removeValue(forKey: reqId) else { return }
        reply(reqId, q, nil, declined: AskForm.meanwhile)
        session.mutate(itemId) { $0.meta["later"] = "1" }
        session.asksLater.insert(itemId)
        settleWaiting()
        AppModel.shared.sessions.save()
    }

    private func reply(_ reqId: String, _ q: (form: AskForm, mcp: Bool), _ answers: [String: [String]]?, declined: String = AskForm.skipped) {
        let r: JSON
        if q.mcp {
            r = ["action": answers != nil ? "accept" : declined == AskForm.skipped ? "decline" : "cancel", "content": answers.map { q.form.typed($0) as Any } ?? NSNull()]
        } else if let answers {
            var input = (permissionInputs.removeValue(forKey: reqId)?.input as? JSON) ?? [:]
            input["answers"] = q.form.byQuestion(answers)
            r = ["behavior": "allow", "updatedInput": input]
        } else {
            permissionInputs[reqId] = nil
            r = ["behavior": "deny", "message": declined]
        }
        proc?.send(JSONText.encode(["type": "control_response", "response": ["subtype": "success", "request_id": reqId, "response": r] as JSON]))
    }

    private func settleWaiting() {
        if session.state == .waiting, !session.items.contains(where: \.blocks) { session.state = .running }
    }

    // MARK: control protocol

    /// Takes back a message sent while the agent works, if it hasn't read it yet. True when it was taken back.
    func takeBack(_ messageUUID: String) async -> Bool {
        await withCheckedContinuation { cont in
            control(["subtype": "cancel_async_message", "message_uuid": messageUUID]) { r in
                cont.resume(returning: r.d("response")?.b("cancelled") == true)
            }
        }
    }

    /// Restores the files the agent changed after a message (file checkpoints). `dryRun` only says what would change.
    func rewindFiles(to messageUUID: String, dryRun: Bool) async -> JSON {
        await withCheckedContinuation { cont in
            var req: JSON = ["subtype": "rewind_files", "user_message_id": messageUUID]
            if dryRun { req["dry_run"] = true }
            control(req) { r in
                if r.s("subtype") == "error" { cont.resume(returning: ["error": r.s("error") ?? "failed"]) }
                else { cont.resume(returning: r.d("response") ?? [:]) }
            }
        }
    }

    /// The CLI is gone: whoever waits for its answer hears that, instead of waiting for ever.
    private func dropControls() {
        let all = pendingControl.values
        pendingControl = [:]
        for cb in all { cb(["subtype": "error", "error": "Claude Code stopped before it answered."]) }
    }

    private func control(_ request: JSON, _ cb: ((JSON) -> Void)? = nil) {
        counter += 1
        let id = "cc_\(counter)"
        if let cb { pendingControl[id] = cb }
        proc?.send(JSONText.encode(["type": "control_request", "request_id": id, "request": request]))
    }

    private func applyInitialize(_ resp: JSON) {
        guard let r = resp.d("response") else { return }
        var info = session.info ?? InitInfo()
        if let cmds = r.a("commands") as? [JSON] { info.commands = cmds.compactMap { $0.s("name") } }
        if let models = r.a("models") as? [JSON] { info.models = models.compactMap { $0.s("value") ?? $0.s("id") ?? $0.s("name") } }
        if let v = r.s("claude_code_version") { info.version = v }
        if let style = r.s("output_style") { info.outputStyle = style }
        session.info = info
    }

    // MARK: stream handling

    /// Feeds one stream line as if the CLI printed it (the self-test's replays).
    func replay(_ line: String) { handle(line) }
    /// The same for its process ending.
    func replay(exit code: Int32) { exited(code) }
    /// What it would send the CLI goes to `tap`.
    func attachForTests(_ tap: @escaping (JSON) -> Void) {
        let p = LineProcess(Launch(exe: "/usr/bin/true", args: [], env: [:], cwd: nil))
        p.tap = { if let m = JSONText.decode($0) { tap(m) } }
        proc = p
    }

    private func handle(_ line: String) { if let m = JSONText.decode(line) { handle(m) } }

    private func handle(_ m: JSON) {
        guard !retired, let type = m.s("type") else { return }
        switch type {
        case "system": system(m)
        case "stream_event": stream(m)
        case "assistant": assistant(m)
        case "user": user(m)
        case "result": result(m)
        case "rate_limit_event":
            if let info = m.d("rate_limit_info") {
                AppModel.shared.usage.ingestClaudeEvent(CloudHandoff.shared.account(of: session) ?? session.accountId, info)
                // Rejected, unless extra usage carries the turn on.
                if info.s("status") == "rejected", info.s("overageStatus")?.hasPrefix("allowed") != true {
                    AppModel.shared.sessions.limitHit(session)
                }
            }
        case "control_request": controlRequest(m)
        case "control_cancel_request":
            // It no longer needs the answer (the turn was stopped, a hook decided): the card closes. Left open, the chat
            // waited for you for ever.
            guard let reqId = m.s("request_id") else { break }
            permissionInputs[reqId] = nil
            questions[reqId] = nil
            session.mutate("perm-" + reqId) { if $0.status == "pending" { $0.status = "stopped" } }
            settleWaiting()
        case "control_response":
            if let r = m.d("response"), let id = r.s("request_id"), let cb = pendingControl.removeValue(forKey: id) { cb(r) }
        default: break
        }
    }

    private func system(_ m: JSON) {
        switch m.s("subtype") ?? "" {
        case "init":
            endWaits = nil
            if let sid = m.s("session_id") { session.engineId = sid; session.forkFrom = nil; session.resumeAt = nil; session.startedId = nil }
            var info = session.info ?? InitInfo()
            info.model = m.s("model")
            info.tools = (m.a("tools") as? [String]) ?? info.tools
            if let servers = m.a("mcp_servers") as? [JSON] {
                info.mcp = Dictionary(servers.compactMap { s in s.s("name").map { ($0, s.s("status") ?? "") } }, uniquingKeysWith: { a, _ in a })
            }
            if let cmds = m.a("slash_commands") as? [String] { info.commands = cmds }
            if let agents = m.a("agents") as? [String] { info.agents = agents }
            if let skills = m.a("skills") as? [String] { info.skills = skills }
            if let plugins = m.a("plugins") as? [JSON] { info.plugins = plugins.compactMap { $0.s("name") } }
            info.version = m.s("claude_code_version") ?? info.version
            info.permissionMode = m.s("permissionMode")
            info.cwd = m.s("cwd")
            info.outputStyle = m.s("output_style") ?? info.outputStyle
            session.info = info
            // This line comes once with every turn. One nobody just sent (background work that ended, a line of a watch,
            // an alarm, a message written in the last turn's last words) works like any other: with its Stop button. A
            // turn in the cloud only shows here.
            turnOpen = true
            gotResult = false
            if !session.state.busy, !CloudHandoff.shared.inCloud(session) { session.turnStart = Date(); session.state = .running }
            CloudHandoff.shared.turnBegan(session)
            AppModel.shared.sessions.save()
        case "session_state_changed":
            // It has nothing left to do, whether or not the last turn had a result.
            if m.s("state") == "idle" { turnOpen = false; rest() }
        case "task_started":
            guard let task = m.s("task_id"), let tool = m.s("tool_use_id"), session.index(of: tool) != nil else { break }
            backgroundTasks[task] = tool
            let server = m.s("task_type") == "mcp_task"
            session.mutate(tool) { $0.status = "running"; $0.meta["background"] = "1"; if server { $0.meta["server"] = "1" } }
            if let i = session.index(of: tool) {
                // A password window stands open for you, and the chat works on beside it.
                if session.items[i].wantsPassword { session.asksLater.insert(tool) }
                if m.b("is_backgrounded") == false, m.b("owned_by_subagent") != true, session.items[i].parent == nil {
                    inFront[task] = tool
                    // You wrote before the CLI said that it runs.
                    if !urgent.isEmpty { clearWay(in: 0.3) }
                }
            }
        case "task_progress":
            if let tool = m.s("tool_use_id"), let i = session.index(of: tool) {
                // Of its own task a server says how far it is, of an agent the CLI what it does.
                let server = session.items[i].meta["server"] == "1"
                if let d = (server ? m.s("summary") : m.s("description"))?.trimmed, !d.isEmpty { session.mutate(tool) { $0.meta["progress"] = d; if !server { AgentRun.steps(&$0, m) } } }
            }
        case "task_updated":
            guard let task = m.s("task_id") else { break }
            if m.d("patch")?.b("is_backgrounded") == true { inFront[task] = nil }
            if let st = m.d("patch")?.s("status") { finishTask(task, status: st, summary: nil) }
        case "task_notification":
            guard let task = m.s("task_id") else { break }
            let status = m.s("status") ?? "completed"
            if let tool = backgroundTasks[task] { session.mutate(tool) { if $0.meta["server"] != "1" { AgentRun.steps(&$0, m) } } }
            finishTask(task, call: m.s("tool_use_id"), status: status, summary: m.s("summary"))
            // Why a server's task failed comes only now, after its end.
            if status == "failed", let tool = m.s("tool_use_id"), let why = m.s("summary")?.trimmed, !why.isEmpty, session.index(of: tool).map({ session.items[$0].meta["server"] == "1" }) == true {
                session.mutate(tool) { $0.toolOutput = why.clipped(30000) }
            }
        case "compact_boundary":
            session.compacted()
        case "api_retry":
            apiRetry(m)
        case "model_fallback", "model_refusal_fallback":
            session.append(.note("Model fell back: " + (m.s("message") ?? m.s("to_model") ?? "")))
        case "informational", "notification":
            if let t = m.s("message") ?? m.s("text"), !t.isEmpty { session.append(.note(t)) }
        default:
            break
        }
    }

    static let maxRetries = 10
    private var retryNote: String?
    private var retries = 0

    /// One line for a run of failed API calls, updated in place (each try used to add a "Retrying" row and an empty
    /// "Thinking" row, for hours while the Mac slept). After 10 tries in a row the turn stops and waits for the Mac to
    /// wake, the network to come back or the app to reopen (SessionStore.resumeNetPaused).
    func apiRetry(_ m: JSON) {
        while let last = session.items.last, last.parent == nil, last.kind == .thinking,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            session.items.removeLast()
        }
        // Anything said since the last retry line means the calls got through: a new run of tries starts.
        if let id = retryNote, session.items.last?.id == id { retries += 1 } else { retries = 1; retryNote = nil }
        let attempt = Int(m.n("attempt") ?? 0)
        let why = (m.s("error") ?? m.d("error")?.s("message") ?? m.n("error_status").map { "HTTP \(Int($0))" })
            .map { ": " + $0.clipped(80) } ?? ""
        let text = "Retrying the API call" + (attempt > 0 ? " (attempt \(attempt))" : "")
            + (retries > 1 ? ", try \(retries) of \(Self.maxRetries)" : "") + why + "…"
        if let id = retryNote { session.mutate(id) { $0.text = text } }
        else { var n = TItem.note(text); n.meta["retry"] = "1"; retryNote = n.id; session.append(n) }
        guard retries >= Self.maxRetries, let id = retryNote else { return }
        // In the cloud the CLI gives up by itself, and this Mac's network says nothing about it.
        if CloudHandoff.shared.account(of: session) != nil { CloudHandoff.shared.triesFailed(session); return }
        session.netPaused = true
        session.mutate(id) {
            $0.text = "Couldn't reach the API after \(Self.maxRetries) tries\(why). Stopped; it starts again when the Mac wakes, the network is back or \(AppInfo.name) reopens."
        }
        retries = 0
        retryNote = nil
        interrupt()
        AppModel.shared.sessions.save()
    }

    /// Reads on in a run that went on in the cloud while the app was closed: what it has running was begun before this one was made.
    /// An agent's task has the agent's id; of a command only its call is known, which its end names too.
    convenience init(following s: AgentSession) {
        self.init(session: s)
        let on = s.items.filter { $0.status == "running" && $0.meta["background"] == "1" && $0.meta["inherited"] != "1" }
        guard !on.isEmpty else { return }
        backgroundTasks = Dictionary(on.map { ($0.meta["agentId"] ?? $0.id, $0.id) }, uniquingKeysWith: { $1 })
        // What an initializer sets runs no didSet: without this the chat counts none of it until the first one ends, and stands as finished.
        session.background = backgroundTasks.count
    }

    /// `call`: the call that began it, where its end says so.
    private func finishTask(_ task: String, call: String? = nil, status: String, summary: String?) {
        guard ["completed", "failed", "killed", "stopped", "cancelled"].contains(status) else { return }
        inFront[task] = nil
        let known = backgroundTasks[task] != nil ? task : backgroundTasks.first { $0.value == call }?.key
        guard let known, let tool = backgroundTasks.removeValue(forKey: known) else { return }
        session.asksLater.remove(tool)
        session.mutate(tool) {
            let said = $0.meta["progress"]
            $0.status = status == "completed" ? "done" : (status == "failed" ? "failed" : "stopped")
            $0.isError = status == "failed"
            $0.meta["progress"] = nil
            AgentRun.over(&$0)
            // A server's last word on its task is how it ended; the CLI's is only the tool's name.
            if $0.meta["server"] == "1" { $0.toolOutput = said ?? "It went on in the background until it was done." }
            else if let summary, !summary.trimmed.isEmpty { $0.toolOutput = summary.clipped(30000) }
        }
    }

    /// Ends one agent, workflow or command it left running, and nothing else. False when it isn't one.
    func canStop(_ call: String) -> Bool { backgroundTasks.values.contains(call) }
    func stopTask(_ call: String) {
        if let task = backgroundTasks.first(where: { $0.value == call })?.key { control(["subtype": "stop_task", "task_id": task]) }
    }

    private var runningInBackground: Set<String> { Set(backgroundTasks.values) }

    private func key(_ parent: String?) -> String { parent ?? "root" }

    private func stream(_ m: JSON) {
        guard let e = m.d("event"), let et = e.s("type") else { return }
        let parent = m.s("parent_tool_use_id")
        let pk = key(parent)
        switch et {
        case "message_start":
            if let id = e.d("message")?.s("id") { streamMsg[pk] = id }
        case "content_block_start":
            guard let msgId = streamMsg[pk], let block = e.d("content_block"), let idx = e.n("index") else { return }
            let bt = block.s("type") ?? ""
            guard bt == "text" || bt == "thinking" else { return }
            var item = TItem(kind: bt == "text" ? .assistant : .thinking)
            item.live = true
            item.parent = parent
            liveItems["\(msgId):\(Int(idx))"] = item.id
            session.append(item)
        case "content_block_delta":
            guard let msgId = streamMsg[pk], let idx = e.n("index"), let itemId = liveItems["\(msgId):\(Int(idx))"],
                  let d = e.d("delta") else { return }
            let piece = d.s("text") ?? d.s("thinking") ?? ""
            guard !piece.isEmpty else { return }
            session.stream(itemId) { $0.text += piece }
        default:
            break
        }
    }

    private func assistant(_ m: JSON) {
        guard let msg = m.d("message") else { return }
        let parent = m.s("parent_tool_use_id")
        let msgId = msg.s("id") ?? UUID().uuidString
        let blocks = (msg.a("content") as? [JSON]) ?? []
        // The transcript record's id: a side chat can fork the conversation at this message.
        let recordId = m.s("uuid")
        if parent == nil, let u = msg.d("usage") {
            let ctx = (u.n("input_tokens") ?? 0) + (u.n("cache_read_input_tokens") ?? 0) + (u.n("cache_creation_input_tokens") ?? 0)
            if ctx > 0 { session.contextTokens = Int(ctx) }
        }
        for b in blocks {
            switch b.s("type") ?? "" {
            case "text":
                let t = b.s("text") ?? ""
                // "You've hit your 5-hour limit · resets 6:40pm (Europe/Athens)": the CLI's own words, not the model's.
                if msg.s("model") == "<synthetic>", Self.looksLikeLimit(t) { limitReached(t); return }
                // In the cloud the next account takes over, or the chat comes back (CloudRelay).
                if msg.s("model") == "<synthetic>", Self.looksLikeSignedOut(t), CloudHandoff.shared.account(of: session) != nil { return }
                finalizeLive(msgId: msgId, kind: .assistant, text: t, parent: parent, recordId: recordId)
            case "thinking":
                finalizeLive(msgId: msgId, kind: .thinking, text: b.s("thinking") ?? "", parent: parent, recordId: recordId)
            case "tool_use":
                guard let id = b.s("id") else { continue }
                if session.index(of: id) != nil { continue }
                var item = TItem(id: id, kind: .tool)
                let name = b.s("name") ?? "tool"
                item.toolName = name
                let input = b.d("input") ?? [:]
                // At the next full minute, an hour at most; a new one takes the last one's place.
                if name == "ScheduleWakeup" { wakeUpAt = input.b("stop") == true ? nil : Date().addingTimeInterval(min(max(input.n("delaySeconds") ?? 3600, 60), 3600) + 90) }
                item.toolInput = JSONText.encode(input, pretty: true)
                item.status = "running"
                item.parent = parent
                if let recordId { item.meta["uuid"] = recordId }
                if name == "Task" || name == "Agent" {
                    item.meta["agent"] = input.s("subagent_type") ?? "general-purpose"
                    item.text = input.s("description") ?? ""
                }
                ScreenAtWork.message[id] = msgId
                session.append(item)
            default:
                break
            }
        }
    }

    private func finalizeLive(msgId: String, kind: TItem.Kind, text: String, parent: String?, recordId: String? = nil) {
        let candidates = liveItems.filter { $0.key.hasPrefix(msgId + ":") }
            .sorted { (Int($0.key.split(separator: ":").last ?? "0") ?? 0) < (Int($1.key.split(separator: ":").last ?? "0") ?? 0) }
        for (k, itemId) in candidates where !finalized.contains(k) {
            guard let i = session.index(of: itemId), session.items[i].kind == kind else { continue }
            finalized.insert(k)
            let shown = answers(kind, text.isEmpty ? session.items[i].text : text, parent)
            session.mutate(itemId) {
                $0.text = text.isEmpty ? $0.text : text
                $0.live = false
                if let recordId { $0.meta["uuid"] = recordId }
                if shown { $0.meta["shown"] = "1" }
            }
            Goals.hear(session, itemId)
            return
        }
        guard !text.trimmed.isEmpty else { return }
        var item = TItem(kind: kind, text: text)
        item.parent = parent
        if let recordId { item.meta["uuid"] = recordId }
        if answers(kind, text, parent) { item.meta["shown"] = "1" }
        session.append(item)
        Goals.hear(session, item.id)
    }

    /// The agent read a message of yours in the middle of its work and hasn't said a word since.
    private var owesAnswer = false

    /// Its answer to that can come as a short thought before the next command, and thoughts are folded: you saw "Thought" and no
    /// answer (26 Dec 2026). The first short one stays in view (TItem.answersYou). A long one is thinking, and with an answer in
    /// words nothing is owed.
    private func answers(_ kind: TItem.Kind, _ text: String, _ parent: String?) -> Bool {
        guard owesAnswer, parent == nil, !text.trimmed.isEmpty else { return false }
        if kind == .thinking, text.split(whereSeparator: \.isWhitespace).count > 120 { return false }
        owesAnswer = false
        return kind == .thinking
    }

    private func user(_ m: JSON) {
        if let u = m.s("uuid") {
            if let i = unread.firstIndex(of: u) { unread.removeSubrange(...i) }
            session.heard(u)
        }
        // The echo of a message we sent: the agent has read it now, so it is no longer queued.
        if let u = m.s("uuid"), let i = session.items.lastIndex(where: { $0.meta["msg"] == u }), session.items[i].meta["queued"] != nil {
            // Sent mid-turn, now read. (Several rows, if they went out together.)
            let rows = session.items[...i].reversed().prefix { $0.meta["msg"] == u }.map(\.id)
            for id in rows { session.mutate(id) { $0.meta["queued"] = nil; $0.meta["read"] = "1" } }
            // Read only after the turn's end, it begins a turn of its own, with an answer in words.
            owesAnswer = !session.items[i...].contains { $0.kind == .result }
            endWaits = nil
            // At work again: the ten failed tries that stopped it before say nothing about this one.
            if session.netPaused, !SleepGuard.shared.wasPaused(session.id) { session.netPaused = false }
        }
        guard let msg = m.d("message"), let blocks = msg.a("content") as? [JSON] else { return }
        for b in blocks where b.s("type") == "tool_result" {
            guard let id = b.s("tool_use_id") else { continue }
            let (out, images) = ToolImages.read(b["content"])
            let isErr = b.b("is_error") ?? false
            let resultId = m.s("uuid")
            let background = runningInBackground.contains(id) && !isErr
            inFront = inFront.filter { $0.value != id }
            if !isErr, let i = session.index(of: id) { noteSchedule(session.items[i], out) }
            // Cut off by a stop the app made, not declined by you: shown as stopped, not as a failure.
            let cut = isErr && stoppedByApp && Self.isRejection(out)
            session.mutate(id) {
                // That a server's task goes on in the background the CLI says to the agent; its row says what the server says.
                $0.toolOutput = cut ? "Stopped with the turn" : background && $0.meta["server"] == "1" ? nil : out.clipped(30000)
                $0.isError = isErr && !cut
                // A call that only launched background work stays running until that work ends.
                $0.status = cut ? "stopped" : (isErr ? "failed" : (background ? "running" : "done"))
                if let resultId { $0.meta["resultUuid"] = resultId }
                AgentRun.note(&$0, out, over: !background)
                if !images.isEmpty { $0.meta["images"] = images.joined(separator: "\n") }
            }
        }
    }

    /// A schedule it made or dropped (CronCreate, CronDelete): "Scheduled one-shot task 87df39af (…). Next run: Dec 24
    /// 12:26am." One that fires once is over then; any other lasts until it is dropped.
    private func noteSchedule(_ call: TItem, _ out: String) {
        if call.toolName == "CronDelete", let id = JSONText.decode(call.toolInput ?? "")?.s("id") { schedules[id] = nil }
        guard call.toolName == "CronCreate", let r = out.range(of: #"(?<=task |job )[0-9a-f]{6,}"#, options: .regularExpression) else { return }
        schedules[String(out[r])] = out.contains("one-shot") ? Self.nextRun(out) ?? Date().addingTimeInterval(86_400) : .distantFuture
    }

    /// The time in "Next run: Dec 24 12:26am.", and two minutes for it to begin.
    static func nextRun(_ out: String, now: Date = Date()) -> Date? {
        guard let r = out.range(of: #"(?<=Next run: )[A-Z][a-z]{2} \d{1,2} \d{1,2}:\d{2}[ap]m"#, options: .regularExpression) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d h:mma"
        let year = Calendar.current.component(.year, from: now)
        // No year in it: the first of these that isn't over.
        return [year, year + 1].compactMap { f.date(from: "\($0) \(out[r])")?.addingTimeInterval(120) }.first { $0 > now }
    }

    /// What came on top of the total seen last; all of it when the counting began again.
    static func spent(_ total: Double, seen: Double?) -> Double { total >= seen ?? 0 ? total - (seen ?? 0) : total }

    private func result(_ m: JSON) {
        // Opened again after a quit that ended its background work, the CLI closes an empty turn about that before it reads what
        // it was sent. Taken for the end, the chat said "finished", its message counted as read, and its goal sent another.
        if !unread.isEmpty, m.n("num_turns") == 0, m.b("is_error") != true, m.d("origin")?.s("kind") == "task-notification" { turnOpen = false; return }
        gotResult = true
        turnOpen = false
        owesAnswer = false
        let background = runningInBackground
        for i in session.items.indices where session.items[i].status == "running" {
            let it = session.items[i]
            if background.contains(it.id) || it.parent.map(background.contains) == true { continue }
            session.items[i].status = "stopped"
        }
        for i in session.items.indices where session.items[i].live { session.items[i].live = false }
        // What this turn cost: Claude Code tells what the whole conversation has cost so far, in a copy the original's too, and begins
        // again at zero with some of its starts. A side chat with one answer said 523 dollars, and others fell from 103 to 3.
        let total = m.n("total_cost_usd"), spent = total.map { Self.spent($0, seen: session.costSeen) } ?? 0
        session.cost += spent
        if let total { session.costSeen = total }
        if let u = m.d("usage") {
            session.tokens = Int((u.n("input_tokens") ?? 0) + (u.n("output_tokens") ?? 0) + (u.n("cache_read_input_tokens") ?? 0) + (u.n("cache_creation_input_tokens") ?? 0))
        }
        let isError = (m.b("is_error") ?? false) || (m.s("subtype") ?? "success") != "success"
        let text = m.s("result") ?? ""
        if isError {
            let msg = text.isEmpty ? (m.s("subtype") ?? "error").replacingOccurrences(of: "_", with: " ") : text
            if Self.looksLikeLimit(msg) {
                // Moved: the next account answers this turn, so it doesn't end here.
                if limitReached(msg) { return }
            } else if Self.looksLikeSignedOut(msg), CloudHandoff.shared.account(of: session) != nil {
                return
            } else if stoppedByApp && (m.s("subtype") ?? "") == "error_during_execution" {
                // The app stopped the turn on purpose and its note says why: no red "error during execution".
            } else {
                session.append(.error(text.isEmpty ? Self.why(m) ?? msg : msg))
            }
            if Self.looksLikeSignedOut(msg) { Task { await AppModel.shared.accounts.refresh() } }
        }
        limitShown = false
        var r = TItem(kind: .result)
        r.meta["duration"] = String(format: "%.0f", (m.n("duration_ms") ?? 0) / 1000)
        r.meta["turns"] = String(Int(m.n("num_turns") ?? 0))
        r.meta["cost"] = String(format: "%.2f", spent)
        session.append(r)
        endWaits = nil
        guard hasUnread else { ended(); return }
        // The CLI takes your message up at once, in a turn of its own: to the app it is all one turn. Taken for free in
        // between, the chat got its goal's next prompt, or a queued message, into the answer you were waiting for.
        session.state = .running
        AppModel.shared.sessions.save()
        let end = r.id
        endWaits = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.takesUp) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.endWaits == end, self.session.engine === self else { return }
                self.endWaits = nil
                self.ended()
            }
        }
    }

    /// The end of a turn, held back because a message of yours was still unread, until the CLI takes that up; should it
    /// not (you stopped it, it was taken back), the turn ends `takesUp` seconds later.
    private var endWaits: String?
    static var takesUp = 10.0

    /// You wrote while it said its last words, and it hasn't read that. (A mark left from an earlier CLI says nothing.)
    private var hasUnread: Bool {
        guard proc != nil, let from = session.turnStart else { return false }
        // One that goes out again after a quit is older than the turn.
        return session.onItsWay.contains { !$0.opens } || session.latest(400).contains { $0.kind == .user && $0.meta["queued"] != nil && $0.at >= from }
    }

    private func ended() {
        if !session.state.isFailed { session.state = .idle }
        AppModel.shared.sessions.save()
        AppModel.shared.sessions.turnFinished(session)
    }

    private func controlRequest(_ m: JSON) {
        guard let reqId = m.s("request_id"), let r = m.d("request") else { return }
        var item = TItem(id: "perm-" + reqId, kind: .permission)
        item.status = "pending"
        item.meta["requestId"] = reqId
        switch r.s("subtype") ?? "" {
        case "can_use_tool":
            let input = r["input"] ?? [String: Any](), tool = r.s("tool_name") ?? ""
            // Other people's words start its runs (JobTriggers.swift): what only reads its apps goes on, and a job that may
            // only read is refused the rest.
            if tool != "AskUserQuestion", let yes = session.config.outside?.decides(tool) {
                let say: JSON = yes ? ["behavior": "allow", "updatedInput": input] : ["behavior": "deny", "message": Outside.refusal]
                proc?.send(JSONText.encode(["type": "control_response", "response": ["subtype": "success", "request_id": reqId, "response": say] as JSON]))
                return
            }
            permissionInputs[reqId] = (input, r["permission_suggestions"])
            item.meta["tool"] = tool
            // Its question to you, not a tool to allow: allowed with nothing in it, the agent read an empty answer.
            if tool == "AskUserQuestion", let form = (input as? JSON).flatMap(AskForm.claude) {
                ask(item, reqId, form, mcp: false)
                return
            }
            item.toolName = r.s("display_name") ?? r.s("tool_name") ?? "tool"
            item.text = r.s("title") ?? r.s("description") ?? r.s("decision_reason") ?? ""
            item.toolInput = JSONText.encode(input, pretty: true)
            // The plan it wants to carry out, to read as a plan.
            if tool == "ExitPlanMode", let plan = (input as? JSON)?.s("plan"), !plan.trimmed.isEmpty {
                item.toolName = "the plan"
                item.meta["plan"] = plan
                item.toolInput = nil
                item.text = ""
            }
            if let s = r["permission_suggestions"] as? [Any], !s.isEmpty { item.meta["canAlways"] = "1" }
            if let blocked = r.s("blocked_path") { item.meta["path"] = blocked }
            // Bypass is on, and the CLI still asks before a few commands it holds risky (an rm of a path built from
            // a variable, 8 Dec 2026): you chose not to be asked, so it is allowed here and a line says so.
            if session.config.permissionMode == "bypassPermissions" {
                item.meta["auto"] = "1"
                session.append(item)
                respond(permission: item.id, allow: true, always: false)
                return
            }
            session.append(item)
            session.state = .waiting
            AppModel.shared.notifyWaiting(session)

        case "elicitation":
            // An MCP server asks: a form, a yes, or a page to sign in on.
            let server = r.s("display_name") ?? r.s("mcp_server_name") ?? "A tool", message = r.s("message") ?? ""
            item.toolName = server
            var form = AskForm.schema(r.d("requested_schema") ?? [:], message: message, order: (r.a("property_order") as? [String]) ?? [])
            if r.s("mode") == "url" { form = AskForm(message: message, link: r.s("url")) }
            if form.fields.isEmpty, form.link == nil {
                // Nothing to fill in: "Allow Claude to use TextEdit?" With Bypass on you already said yes.
                form.fields = AskForm.yes
                if session.config.permissionMode == "bypassPermissions" {
                    item.meta["ask"] = form.text
                    item.meta["auto"] = "1"
                    item.text = "yes, Bypass is on"
                    item.status = "answered"
                    session.append(item)
                    reply(reqId, (AskForm(message: message), true), [:])
                    return
                }
                questions[reqId] = (AskForm(message: message), true)
                item.meta["ask"] = form.text
                show(item)
                return
            }
            ask(item, reqId, form, mcp: true)

        default:
            let resp: JSON = ["type": "control_response",
                              "response": ["subtype": "error", "request_id": reqId, "error": "Not supported by Coworker Code"]]
            proc?.send(JSONText.encode(resp))
        }
    }

    private func ask(_ item: TItem, _ reqId: String, _ form: AskForm, mcp: Bool) {
        var item = item
        item.meta["ask"] = form.text
        // Nobody is there to ask (a sub-session, a job, a fan-out run): it decides itself.
        if session.unattended {
            item.status = "denied"
            item.text = "Asked “\(form.line.clipped(120))” with nobody there: it decides itself"
            session.append(item)
            reply(reqId, (form, mcp), nil, declined: AskForm.nobody)
            return
        }
        questions[reqId] = (form, mcp)
        show(item)
        // A server needs its answer to go on, and what only you can give waits for you.
        guard !mcp, !form.onlyYou else { return }
        goOnSoon(item.id)
    }

    private func show(_ item: TItem) {
        session.append(item)
        session.state = .waiting
        AppModel.shared.notifyWaiting(session)
    }

    private func exited(_ code: Int32) {
        let tail = proc?.stderrTail ?? ""
        proc = nil
        let working = session.state.busy || !backgroundTasks.isEmpty
        backgroundTasks = [:]
        inFront = [:]
        turnOpen = false
        if !unread.isEmpty { session.forgot() }     // what went with them never arrived
        unread = []
        dropControls()
        permissionInputs = [:]
        questions = [:]
        session.settleRows()
        endWaits = nil
        if code != 0 && code != 15 && !gotResult {
            let msg = tail.trimmed.isEmpty ? "Claude Code stopped (exit \(code))." : tail.trimmed.clipped(800)
            if Self.looksLikeLimit(msg) {
                if limitReached(msg) { session.touch(); return }
            } else {
                session.append(.error(msg))
            }
            if Self.looksLikeSignedOut(msg) { Task { await AppModel.shared.accounts.refresh() } }
            session.state = .failed(msg)
            AppModel.shared.sessions.turnDied(session)
        } else if session.state.busy {
            session.state = .idle
            AppModel.shared.sessions.turnDied(session)
        }
        if working { AppModel.shared.sessions.endedOutside(session, code) }
        session.touch()
    }

    /// The CLI's words for a usage limit. It says them as text (from the main agent and from each agent it runs), then
    /// again as the turn's error result: they used to show two or three times. Auto moves the session and resends the
    /// turn, showing none of it; otherwise they show once, as an error row. True when the session moved (this CLI has
    /// ended).
    @discardableResult
    private func limitReached(_ text: String) -> Bool {
        if AppModel.shared.sessions.limitHit(session, text: text) { return true }
        if !limitShown { limitShown = true; session.append(.error(text)) }
        return false
    }

    /// "Failed to authenticate… Run claude auth login": the profile's sign-in expired or was revoked.
    static func looksLikeSignedOut(_ t: String) -> Bool {
        let s = t.lowercased()
        return s.contains("failed to authenticate") || s.contains("claude auth login") || s.contains("invalid api key")
    }

    static func looksLikeLimit(_ t: String) -> Bool {
        let s = t.lowercased()
        return (s.contains("limit") && (s.contains("usage") || s.contains("reached") || s.contains("hit your"))) || s.contains("rate_limit_error")
    }
}

extension SessionState {
    var isFailed: Bool { if case .failed = self { return true }; return false }
}
