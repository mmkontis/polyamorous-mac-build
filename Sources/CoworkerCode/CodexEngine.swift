import Foundation

extension TItem {
    /// Shorten only the Chronicle notice, including in saved chats. Keep the original diagnostic on the row.
    var transcriptText: String {
        guard kind == .note, text.hasPrefix("Under-development features enabled: chronicle.") else { return text }
        return "Chronicle is experimental."
    }
}

/// Drives `codex app-server` (JSON-RPC): one thread per session, turns, live items and approvals.
@MainActor
final class CodexEngine: Engine {
    /// The chat it speaks for. A chat can be deleted while an answer is still on its way: what comes in after that goes to a
    /// chat that is in no list. (It was an unowned link, and the late answer ended the app.)
    private weak var chat: AgentSession?
    private var session: AgentSession { chat ?? .gone }
    private var rpc: CodexRPC?
    private var threadId: String?
    private var turnId: String?
    /// What waits for your answer, by row: Codex's request and how it wants to be answered.
    private enum Ask { case command, legacy, access(JSON), tool, question(AskForm), form(AskForm), link }
    private var asks: [String: (id: Any, how: Ask)] = [:]
    private var askedBy: [String: String] = [:]     // for a card that is a subagent's: the thread it works in
    private var stopAsked = false                   // Stop pressed before the turn had its id
    private var sending = 0                         // messages on their way: a turn/start without its answer
    private var unread: [String] = []               // messages the agent hasn't read yet, by our id
    private var opener: String?                     // the one that began the turn
    private var cutOff: [String] = []               // of those, the ones that were there when it was stopped
    private var retryRow: String?                   // "Reconnecting… 2 of 5", one row for a run of tries
    /// Subagents work in threads of their own on the same connection: each one's rows go under the call that started
    /// it. Their turns used to be taken for the chat's: the first one to finish ended it, with its agent still working.
    private var agentRow: [String: String] = [:]
    private var agentTurn: [String: String] = [:]   // the subagents at work: each one's thread, and its turn
    /// Commands that haven't ended, by row, each with the thread that runs it. Codex keeps them running when their turn
    /// is over (a server, a long build): `left` are those, until it says that they ended.
    private var commands: [String: String] = [:]
    private var left: Set<String> = []
    private var ownModel: String?                   // what "Default" is here: the profile's model, or its plan's when it can't have that one
    private var ran: String?                        // the model the thread runs on: it keeps the one named last
    private var workspace: JSON = [:]               // the profile's own settings for a sandbox that writes in the folder
    private(set) var holdsGrants = false            // an "Always Allow", which Codex keeps in this process alone
    private var unsupportedRetry: String?           // the prompt to send again once the turn ends, on the account's own model
    private var limitShown = false                  // this turn's usage-limit message is on screen already (limitReached)
    private var starting = false                    // what goes wrong now is start()'s to report
    private var retired = false                     // ended by a move or a restart: its late events are not this session's

    /// Models a ChatGPT sign-in refused ("… is not supported when using Codex with a ChatGPT account"): new sessions
    /// and sub-sessions don't ask for them again.
    nonisolated static var unsupported: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "codexUnsupportedModels") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "codexUnsupportedModels") }
    }

    nonisolated static func isUnsupportedModel(_ msg: String) -> Bool {
        let m = msg.lowercased()
        return m.contains("model is not supported") || (m.contains("not supported") && m.contains("chatgpt account"))
    }

    /// The model was refused: drop it, say so once, and send the message again on the account's default model.
    private func handleUnsupported(_ msg: String) -> Bool {
        let model = session.config.model
        guard Self.isUnsupportedModel(msg), !model.isEmpty, unsupportedRetry == nil else { return false }
        Self.unsupported.insert(model)
        session.config.model = ""
        // Named, or the thread would go on with the one just refused.
        ran = model
        if ownModel == nil || ownModel == model { ownModel = CodexModels.planDefault(session.accountId, besides: Self.unsupported) }
        session.append(.note("\(ModelCatalog.name(model)) isn't available on this ChatGPT account, so this continues on its default model"))
        AppModel.shared.subs.note(session, "\(ModelCatalog.name(model)) isn't available on this ChatGPT account, so it runs on its default model")
        unsupportedRetry = session.lastPrompt ?? ""
        return true
    }
    // Agents VPS mode: no app-server; each turn is one streamed `codex exec --json` on the machine, with the
    // sign-in that lives on the machine's own disk.
    private var vpsMachine: String?
    private var vpsHome = ""
    private var vpsTask: Task<Void, Never>?
    private var vpsTurn = 0
    private var vpsTurnStart = Date()
    private var vpsContext: String?                 // instructions and recap, sent ahead of the first prompt
    private var vpsGotEnd = false
    private var remoteErr = ""

    /// Checks run from a shell set this to run the VPS turn logic against a local shell instead of a machine.
    static var localExecForTests = false

    init(session: AgentSession) { self.chat = session }

    var isAlive: Bool { rpc?.alive ?? (vpsMachine != nil) }
    var pid: Int32? { rpc?.pid }

    func start(resume: String?, fork: Bool) async throws {
        guard let acct = AppModel.shared.accounts.account(session.accountId) else { throw EngineError("No account selected.") }
        if acct.isVPS {
            try await startRemote(acct, resume: resume)
            return
        }
        // The app's own server (jobs from chat, the side panel's browser, CoworkerMCP.swift), for this session's own app-server process.
        let appArgs = acct.host == nil ? CoworkerMCP.codexOverrides(session: session) : []
        // The app keeps the chat's goal (Goals.swift): with Codex's own on as well, both would start its next turn.
        guard let l = Launcher.codex(acct, ["app-server", "--listen", "stdio://", "-c", "features.goals=false"] + appArgs, cwd: session.cwd) else {
            throw EngineError("Codex CLI not found. Install it, then try again.")
        }
        // experimentalApi: permission requests and the other parts of the protocol Codex still marks as new.
        let r = try await CodexRPC.open(l, home: acct.home, capabilities: ["experimentalApi": true]) { r in
            r.onNotification = { [weak self] method, params in
                guard let self, self.session.engine === self, !self.retired else { return }
                self.notification(method, params)
            }
            r.onServerRequest = { [weak self] id, method, params in
                guard let self, self.session.engine === self, !self.retired else { return }
                self.serverRequest(id, method, params)
            }
            r.onExit = { [weak self] code, tail in
                guard let self else { return }
                if self.session.engine === self { self.exited(code, tail) }
            }
        }
        // Ended while it waited its turn to start (the chat was moved, deleted or switched to another agent).
        guard !retired else { r.stop(); throw EngineRetired() }
        rpc = r
        starting = true
        defer { starting = false }

        let c = session.config
        var p: JSON = ["cwd": session.cwd, "approvalPolicy": c.approval, "sandbox": c.sandbox]
        if !c.model.isEmpty { p["model"] = c.model }
        var dev = c.appendSystemPrompt.trimmed
        if let recap = session.recap, !recap.isEmpty {
            dev += (dev.isEmpty ? "" : "\n\n") + "You are continuing a conversation that started in another session. The recent conversation was:\n\n" + recap
        }
        // The side panel's browser, for sessions on this Mac.
        if acct.host == nil { dev += (dev.isEmpty ? "" : "\n\n") + (AppModel.shared.browser.agentHint ?? BrowserTools.hint) }
        if TerminalTools.allowed(session) { dev += "\n\n" + TerminalTools.hint }
        if acct.host == nil { dev += (dev.isEmpty ? "" : "\n\n") + AgentScreens.hint }
        // Files it makes show in the chat (Artifacts.swift); only sessions on this Mac.
        if acct.host == nil { dev += (dev.isEmpty ? "" : "\n\n") + AgentPrompts.artifacts }
        dev += (dev.isEmpty ? "" : "\n\n") + AgentPrompts.rules + "\n\n" + AgentPrompts.suggest
        if !dev.isEmpty { p["developerInstructions"] = dev }

        let resp: JSON
        if let resume {
            p["threadId"] = resume
            p["excludeTurns"] = true
            // A side chat cut at an earlier turn.
            if fork, let turn = session.forkTurn { p["lastTurnId"] = turn }
            resp = fork ? try await open(r, "thread/fork", p, acct) : try await reopen(r, p, acct)
        } else {
            resp = (try await r.request("thread/start", p, timeout: 60) as? JSON) ?? [:]
        }
        session.recap = nil
        guard let thread = resp.d("thread"), let tid = thread.s("id") else { throw EngineError("Codex did not start a thread.") }
        threadId = tid
        session.engineId = tid
        session.forkFrom = nil
        session.forkTurn = nil
        var info = session.info ?? InitInfo()
        info.model = resp.s("model") ?? thread.s("model")
        info.version = thread.s("cliVersion")
        info.cwd = session.cwd
        info.permissionMode = c.approval
        info.tools = ["shell", "apply_patch", "web_search", "view_image", "update_plan"]
        session.info = info
        ran = info.model
        let profile = (try? await r.request("config/read", ["cwd": session.cwd], timeout: 15) as? JSON)?.d("config")
        workspace = profile?.d("sandbox_workspace_write") ?? [:]
        ownModel = profile?.s("model") ?? (resume == nil && c.model.isEmpty ? ran : nil)
        if let models = try? await r.request("model/list", ["limit": 50], timeout: 15) as? JSON,
           let data = models.a("data") as? [JSON] {
            CodexModels.note(data, account: session.accountId)
            let available = data.filter { $0.b("hidden") != true }.compactMap { $0.s("model") ?? $0.s("id") }
            session.info?.models = available
            let def = data.first(where: { $0.b("isDefault") == true }) ?? data.first
            if profile != nil, !available.isEmpty, !available.contains(ownModel ?? "") { ownModel = def?.s("model") ?? def?.s("id") }
            // A profile's config.toml can name a model its sign-in cannot use: fall back to the plan's default.
            if c.model.isEmpty, let configured = session.info?.model, !available.isEmpty, !available.contains(configured),
               let def, let m = def.s("model") ?? def.s("id") {
                ownModel = m
                session.info?.model = m
                session.append(.note("This profile's default model \(configured) is not available on its plan, so \(def.s("displayName") ?? m) is used."))
            }
        }
        // Its servers and their tools, once they have all answered: that takes six seconds with two dozen of them, and
        // your first message used to wait for it.
        Task { [weak self] in
            guard let list = try? await r.request("mcpServerStatus/list", [String: Any](), timeout: 45) as? JSON, let self, !self.retired,
                  let data = list.a("data") as? [JSON] else { return }
            self.noteServers(data)
        }
        AppModel.shared.sessions.save()
    }

    /// Resumes the thread. While another process has it open, Codex refuses: one that was ended a moment ago is on its
    /// way out, so that is waited for; one that stays (the chat is open in the Codex app too) leaves this chat to go on
    /// as a copy. It used to fail there, with every message.
    private func reopen(_ r: CodexRPC, _ p: JSON, _ acct: Account) async throws -> JSON {
        for wait in [0.3, 0.7, 1.5, 0] {
            do { return try await open(r, "thread/resume", p, acct) } catch {
                guard Self.isOpenElsewhere(error.localizedDescription) else { throw error }
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
        let copy = try await open(r, "thread/fork", p, acct)
        session.append(.note("This conversation is open in another app too, so it goes on here as a copy of it."))
        return copy
    }

    /// A thread that is a fork needs the one it was made from in the same profile. A compressed file doesn't show that
    /// it is one, so what Codex says it misses is brought from the account that has it; when none does, the
    /// conversation can't be opened any more.
    private func open(_ r: CodexRPC, _ method: String, _ p: JSON, _ acct: Account) async throws -> JSON {
        var missed = Set<String>()
        while true {
            do { return (try await r.request(method, p, timeout: 60) as? JSON) ?? [:] } catch {
                let said = error.localizedDescription
                guard said.contains("history lineage") else { throw error }
                guard acct.host == nil, let id = CodexThreads.missing(said), missed.insert(id).inserted else { throw ThreadLost() }
                guard await AppModel.shared.sessions.ensureCodexThread(id, on: acct) else { throw ThreadLost() }
            }
        }
    }

    nonisolated static func isOpenElsewhere(_ msg: String) -> Bool { msg.contains("active writer") }

    /// What each MCP server is doing, in the words the session panel knows from Claude Code.
    private func noteServers(_ data: [JSON]) {
        var servers: [String: String] = [:], tools = ["shell", "apply_patch", "web_search", "view_image", "update_plan"]
        for d in data {
            guard let name = d.s("name") else { continue }
            let its = (d.d("tools") ?? [:]).keys.sorted()
            servers[name] = d.s("toolsError") != nil ? "failed" : !its.isEmpty ? "connected" : d.s("authStatus") == "notLoggedIn" ? "needs-auth" : "connected"
            tools += its.map { "mcp__\(name)__\($0)" }
        }
        session.info?.mcp = servers
        session.info?.tools = tools
    }

    func send(_ text: String, images: [String]) {
        wakeUp()
        stopAsked = false
        limitShown = false
        if vpsMachine != nil { runRemote(text + Attachments.remoteNote(images)); return }
        guard let rpc, let tid = threadId else {
            let msg = "Codex has no conversation open for this chat. Send the message again."
            session.append(.error(msg))
            session.state = .failed(msg)
            return
        }
        var p: JSON = ["threadId": tid, "input": Self.input(text, images: images)]
        if let u = session.nextMessageUUID {
            p["clientUserMessageId"] = u
            unread.append(u)
            if turnId == nil, sending == 0 { opener = u }
            session.nextMessageUUID = nil
        }
        let c = session.config
        // "Default" names a model only when the thread has run on another one, which it would keep.
        let model = c.model.isEmpty ? (ran == ownModel ? nil : ownModel) : c.model
        if let model {
            p["model"] = model
            ran = model
            if c.model.isEmpty { session.info?.model = model }
        }
        if !c.effort.isEmpty { p["effort"] = CodexModels.effort(c.effort, model: model ?? session.info?.model ?? "") }
        p["approvalPolicy"] = c.approval
        // With the approvals: a chat switched to Bypass, or back, in the middle kept the sandbox it had started with.
        p["sandboxPolicy"] = Self.sandbox(c.sandbox, cwd: session.cwd, own: workspace)
        sending += 1
        Task {
            defer { sending -= 1 }
            do {
                let r = try await rpc.request("turn/start", p, timeout: 60) as? JSON
                if let t = r?.d("turn")?.s("id") { began(t) }
            } catch {
                guard !retired else { return }
                session.forgot()            // what went with the message may not have arrived either
                session.append(.error(error.localizedDescription))
                session.state = .failed(error.localizedDescription)
                AppModel.shared.sessions.turnDied(session)
            }
        }
    }

    /// What is left of the account's limits, asked of the process that is already there.
    func readLimits() async -> Bool {
        guard let rpc, let j = try? await rpc.request("account/rateLimits/read", nil, timeout: 15) as? JSON, j.d("rateLimits") != nil else { return false }
        AppModel.shared.usage.ingestCodex(session.accountId, j)
        return true
    }

    func interrupt() {
        if vpsMachine != nil {
            vpsTask?.cancel()
            session.append(.note("Stopped following the VPS run. It may still finish on the machine."))
            session.state = .idle
            AppModel.shared.sessions.turnDied(session)
            return
        }
        cutOff = unread
        // Its subagents work in turns of their own, which go on when the chat's is stopped.
        for (thread, turn) in agentTurn { stopTurn(turn, in: thread) }
        // No turn yet (the message is on its way, or the last turn's end just came): stopped as soon as it has begun.
        guard let turn = turnId else { stopAsked = sending > 0 || session.state.busy && session.state != .waiting; return }
        stopTurn(turn)
    }

    private func stopTurn(_ turn: String, in thread: String? = nil) {
        guard let rpc, let tid = thread ?? threadId else { return }
        Task { _ = try? await rpc.request("turn/interrupt", ["threadId": tid, "turnId": turn], timeout: 15) }
    }

    private func began(_ turn: String) {
        turnId = turn
        if stopAsked { stopAsked = false; stopTurn(turn) }
    }

    /// The sandbox as a turn wants it (thread/start takes the same thing by name). `own`: what the profile's config.toml
    /// says about writing in the folder, which this takes the place of. No network unless it is allowed there: the agent
    /// asks when it needs it.
    static func sandbox(_ mode: String, cwd: String, own: JSON = [:]) -> JSON {
        switch mode {
        case "read-only": return ["type": "readOnly", "networkAccess": false]
        case "workspace-write":
            return ["type": "workspaceWrite", "writableRoots": [cwd] + ((own.a("writable_roots") as? [String]) ?? []), "networkAccess": own.b("network_access") ?? false,
                    "excludeTmpdirEnvVar": own.b("exclude_tmpdir_env_var") ?? false, "excludeSlashTmp": own.b("exclude_slash_tmp") ?? false]
        default: return ["type": "dangerFullAccess"]
        }
    }

    func setMode(_ mode: String) { session.config.approval = mode }

    func stop() {
        wakeUp()
        retired = true
        vpsTask?.cancel()
        vpsMachine = nil
        rpc?.stop()
        rpc = nil
    }

    // MARK: Agents VPS

    private func startRemote(_ acct: Account, resume: String?) async throws {
        guard let machine = acct.vpsMachine else { throw EngineError("This VPS account has no machine.") }
        if !Self.localExecForTests {
            if !session.cwd.hasPrefix("/home/user") {
                let name = (session.cwd as NSString).lastPathComponent
                session.cwd = "/home/user/" + (name.isEmpty ? "work" : name)
            }
            session.append(.note("Waking the VPS machine “\(machine)”…"))
            try await AppModel.shared.vps.ensure(machine)
        }
        vpsMachine = machine
        vpsHome = acct.home
        // codex exec has no flag for developer instructions: they go ahead of the first prompt instead.
        var ctx = [session.config.appendSystemPrompt.trimmed, resume == nil ? AgentPrompts.rules : ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let r = session.recap, !r.isEmpty {
            ctx += (ctx.isEmpty ? "" : "\n\n") + "You are continuing a conversation that started in another session. The recent conversation was:\n\n" + r
        }
        vpsContext = ctx.isEmpty ? nil : ctx
        session.recap = nil
        if resume == nil { session.engineId = nil }
        var info = session.info ?? InitInfo()
        info.cwd = session.cwd
        info.permissionMode = "never (VPS sandbox)"
        info.tools = ["shell", "apply_patch", "web_search", "update_plan"]
        session.info = info
    }

    /// turn/start input: the text, then each picture as a local image the app-server reads from disk.
    static func input(_ text: String, images: [String]) -> [JSON] {
        var out: [JSON] = []
        if !text.isEmpty || images.isEmpty { out.append(["type": "text", "text": text, "text_elements": [Any]()]) }
        out += images.map { ["type": "localImage", "path": $0] }
        return out
    }

    /// One turn on the machine: `codex exec --json`, resuming the thread after the first turn. Tools run without
    /// asking there: the machine is a sandbox and a turn can't stop for a prompt.
    private func runRemote(_ text: String) {
        guard let machine = vpsMachine else { return }
        session.heard()     // the machine has it, and goes on whatever happens here
        vpsTurn += 1
        vpsTurnStart = Date()
        vpsGotEnd = false
        remoteErr = ""
        let c = session.config
        let q = Launcher.q
        var flags = ["--json", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox"]
        if !c.model.isEmpty { flags += ["-m", q(c.model)] }
        // Agents is Codex's Ultra level, whatever the slider says.
        let effort = ModelCatalog.cliEffort(c, .codex)
        if !effort.isEmpty { flags += ["-c", q("model_reasoning_effort=\"\(effort)\"")] }
        var verb = "exec " + flags.joined(separator: " ")
        if let id = session.engineId {
            verb = "exec resume " + flags.joined(separator: " ") + " " + q(id)
        } else if let from = session.forkFrom {
            verb = "exec fork " + flags.joined(separator: " ") + " " + q(from)
        }
        let prompt = vpsContext.map { $0 + "\n\n---\n\n" + text } ?? text
        vpsContext = nil
        let home = Self.localExecForTests ? q(vpsHome) : Launcher.qPath(vpsHome)
        let cmd = "mkdir -p \(q(session.cwd)) && cd \(q(session.cwd)) && CODEX_HOME=\(home) codex \(verb) \"$COWORKER_PROMPT\" < /dev/null"
        let env = ["COWORKER_PROMPT": prompt]
        let stream = Self.localExecForTests ? Self.localExec(cmd, env: env) : AppModel.shared.vps.run(machine, cmd, env: env)
        // The run before it can still be on its way out: its exit is not this turn's.
        let run = vpsTurn
        session.state = .running
        vpsTask = Task { [weak self] in
            do {
                for try await chunk in stream {
                    guard let self else { return }
                    if let out = chunk.s("stdout") {
                        for l in out.split(separator: "\n") { self.handleExec(String(l)) }
                    } else if let err = chunk.s("stderr") {
                        self.remoteErr = String((self.remoteErr + err).suffix(4000))
                    } else if let code = chunk.n("exit_code"), run == self.vpsTurn {
                        self.remoteExited(Int32(code))
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, run == self.vpsTurn else { return }
                self.session.append(.error(error.localizedDescription))
                self.session.state = .failed(error.localizedDescription)
                AppModel.shared.sessions.turnDied(self.session)
            }
        }
    }

    /// The same chunks the VPS exec streams ({"stdout"}, {"stderr"}, {"exit_code"}), from a local shell.
    static func localExec(_ cmd: String, env: [String: String]) -> AsyncThrowingStream<JSON, Error> {
        AsyncThrowingStream { cont in
            var e = Shell.baseEnv()
            for (k, v) in env { e[k] = v }
            let p = LineProcess(Launch(exe: "/bin/bash", args: ["-lc", cmd], env: e, cwd: nil))
            p.onLine = { line in cont.yield(["stdout": line]) }
            p.onStderr = { text in cont.yield(["stderr": text]) }
            p.onExit = { code in cont.yield(["exit_code": Int(code)]); cont.finish() }
            do { try p.start() } catch { cont.finish(throwing: error) }
            cont.onTermination = { _ in p.terminate() }
        }
    }

    /// Both Codex transports can repeat a profile warning on every turn. Let updates finish their own row.
    private func warningText(_ message: String, updating id: String? = nil) -> String? {
        let text = message.clipped(300)
        if text.hasPrefix("Under-development features enabled:"),
           session.items.contains(where: { $0.kind == .note && $0.id != id && $0.text == text }) { return nil }
        return text
    }

    private func handleExec(_ line: String) {
        guard let e = JSONText.decode(line), let type = e.s("type") else { return }
        switch type {
        case "thread.started":
            if let id = e.s("thread_id") { session.engineId = id; session.forkFrom = nil; AppModel.shared.sessions.save() }
        case "turn.started":
            session.state = .running
        case "item.started", "item.updated", "item.completed":
            guard var item = e.d("item"), let id = item.s("id") else { return }
            item["id"] = "vps\(vpsTurn)-" + id      // item ids restart at item_0 every turn
            upsertExec(item, final: type == "item.completed")
        case "turn.completed":
            vpsGotEnd = true
            if let u = e.d("usage") {
                session.tokens += Int((u.n("input_tokens") ?? 0) + (u.n("output_tokens") ?? 0))
                if let input = u.n("input_tokens"), input > 0 { session.contextTokens = Int(input) }
            }
            finishRemoteTurn(error: nil)
        case "turn.failed":
            vpsGotEnd = true
            finishRemoteTurn(error: e.d("error")?.s("message") ?? e.s("message") ?? "The Codex turn failed.")
        case "error":
            if let m = e.s("message"), let text = warningText(m) { session.append(.note(text)) }
        default:
            break
        }
    }

    /// codex exec items (snake_case) as transcript rows, the same way app-server items are shown.
    private func upsertExec(_ item: JSON, final: Bool) {
        guard let id = item.s("id"), let type = item.s("type") else { return }
        var row = session.index(of: id).map { session.items[$0] } ?? TItem(id: id, kind: .note)
        row.live = !final
        switch type {
        case "agent_message":
            row.kind = .assistant
            if let t = item.s("text"), !t.isEmpty { row.text = t }
        case "reasoning":
            row.kind = .thinking
            if let t = item.s("text"), !t.isEmpty { row.text = t }
        case "command_execution":
            row.kind = .tool
            row.toolName = "Shell"
            row.toolInput = item.s("command") ?? ""
            if let out = item.s("aggregated_output") { row.toolOutput = out.suffixClipped(30000) }
            let exit = item.n("exit_code")
            row.isError = exit != nil && exit != 0
            row.status = Self.status(item.s("status"), final: final, error: row.isError)
        case "file_change":
            row.kind = .tool
            row.toolName = "Edit files"
            let changes = (item.a("changes") as? [JSON]) ?? []
            row.toolInput = changes.map { "\($0.s("kind") ?? "update") \($0.s("path") ?? "")" }.joined(separator: "\n")
            row.status = Self.status(item.s("status"), final: final, error: item.s("status") == "failed")
        case "mcp_tool_call":
            row.kind = .tool
            row.toolName = "\(item.s("server") ?? "mcp").\(item.s("tool") ?? "tool")"
            if let args = item["arguments"], !(args is NSNull) { row.toolInput = JSONText.encode(args, pretty: true) }
            Self.result(item, into: &row)
            row.status = Self.status(item.s("status"), final: final, error: row.isError)
        case "web_search":
            row.kind = .tool
            row.toolName = "Web search"
            row.toolInput = item.s("query") ?? ""
            row.status = final ? "done" : "running"
        case "todo_list":
            row.kind = .note
            let steps = ((item.a("items") as? [JSON]) ?? []).map { Checklist.Step(words: Checklist.clean($0.s("text") ?? ""), mark: $0.b("completed") == true ? .done : .pending) }
            Self.plan(&row, steps, after: session.items.last { $0.parent == nil && $0.id != id }?.id)
        case "error":
            guard let text = warningText(item.s("message") ?? "Codex warning", updating: id) else { return }
            row.kind = .note
            row.text = text
        default:
            row.kind = .note
            row.text = type
        }
        if session.index(of: id) != nil {
            session.mutate(id) { $0 = row }
        } else if !(row.kind == .assistant && row.text.isEmpty && final) {
            session.append(row)
        }
        if final, row.kind == .assistant { Goals.hear(session, id) }
    }

    private func finishRemoteTurn(error: String?) {
        for i in session.items.indices where session.items[i].live { session.items[i].live = false }
        for i in session.items.indices where session.items[i].status == "running" { session.items[i].status = "stopped" }
        if let msg = error {
            if Self.isLimit(msg) {
                if limitReached(msg) { return }
            } else {
                session.append(.error(msg))
            }
        }
        var r = TItem(kind: .result)
        r.meta["duration"] = String(format: "%.0f", Date().timeIntervalSince(vpsTurnStart))
        session.append(r)
        if error != nil { session.state = .failed(error!) } else if !session.state.isFailed { session.state = .idle }
        AppModel.shared.sessions.save()
        AppModel.shared.sessions.turnFinished(session)
    }

    private func remoteExited(_ code: Int32) {
        guard !vpsGotEnd else {
            if session.state.busy { session.state = .idle }
            return
        }
        if code == 0 { finishRemoteTurn(error: nil); return }
        let tail = remoteErr.trimmed
        let msg: String
        if tail.localizedCaseInsensitiveContains("not logged in") || tail.localizedCaseInsensitiveContains("codex login")
            || tail.contains("CODEX_HOME points to") {
            msg = "Codex on the VPS is not signed in. Add the account again under Accounts › Agents VPS."
        } else {
            msg = tail.isEmpty ? "Codex on the VPS stopped (exit \(code))." : tail.suffixClipped(800)
        }
        finishRemoteTurn(error: msg)
    }

    func respond(permission itemId: String, allow: Bool, always: Bool) {
        guard let (id, how) = asks.removeValue(forKey: itemId) else { return }
        if allow, always { holdsGrants = true }
        let answer: JSON
        switch how {
        case .command: answer = ["decision": allow ? (always ? "acceptForSession" : "accept") : "decline"]
        case .legacy: answer = ["decision": allow ? (always ? "approved_for_session" : "approved") : "denied"]
        case .access(let wanted): answer = ["permissions": allow ? wanted : [String: Any](), "scope": always ? "session" : "turn"]
        // Also a tool's own question with nothing to fill in ("Allow Codex to use TextEdit?").
        default:
            var a: JSON = ["action": allow ? "accept" : "decline", "content": allow ? [String: Any]() : NSNull(), "_meta": NSNull()]
            if allow, always { a["_meta"] = ["persist": "session"] }
            answer = a
        }
        rpc?.respond(id, result: answer)
        session.mutate(itemId) { $0.status = allow ? (always ? "always" : "allowed") : "denied" }
        settleWaiting()
    }

    func answer(_ itemId: String, _ answers: [String: [String]]?) {
        guard let (id, how) = asks.removeValue(forKey: itemId) else { return }
        var said = ""
        switch how {
        case .question(let form):
            if let answers { said = form.summary(answers) }
            let none = AskForm.declined(session.index(of: itemId).map { session.items[$0] })
            rpc?.respond(id, result: ["answers": form.byId(answers ?? Dictionary(uniqueKeysWithValues: form.fields.map { ($0.id, [none]) }))])
        case .form(let form):
            if let answers { said = form.summary(answers) }
            // Nobody was there: closed without a choice, which isn't a no.
            let no = AskForm.declined(session.index(of: itemId).map { session.items[$0] }) == AskForm.unanswered ? "cancel" : "decline"
            rpc?.respond(id, result: ["action": answers == nil ? no : "accept", "content": answers.map { form.typed($0) as Any } ?? NSNull(), "_meta": NSNull()])
        default:
            rpc?.respond(id, result: ["action": answers == nil ? "decline" : "accept", "content": NSNull(), "_meta": NSNull()])
        }
        session.mutate(itemId) { $0.status = answers == nil ? "denied" : "answered"; $0.text = said }
        settleWaiting()
    }

    /// The last card was answered or closed: back to the chat's turn, or to rest when that was over and only a subagent
    /// had asked.
    private func settleWaiting() {
        guard session.state == .waiting, !session.items.contains(where: \.blocks) else { return }
        session.state = turnId != nil || sending > 0 ? .running : .idle
        if session.state == .idle { AppModel.shared.sessions.sendNextQueued(session) }
    }

    /// Goes on when a turn ends: what a subagent does or asks, and the commands that Codex keeps running.
    private func goesOn(_ it: TItem) -> Bool {
        if asks[it.id] != nil || commands[it.id] != nil { return true }
        return agentTurn.keys.contains { t in agentRow[t].map { $0 == it.id || $0 == it.parent } ?? false }
    }

    /// Shown with the chat as work in the background. It lives in this process: while there is any, the process isn't
    /// ended for lack of work, and the chat isn't moved to even out the accounts.
    private func countBackground() {
        let n = agentTurn.count + left.count
        if session.background != n { session.background = n }
    }

    /// A command began or ended.
    private func follow(_ item: JSON, _ thread: String?, final: Bool) {
        guard item.s("type") == "commandExecution", let id = item.s("id"), let thread else { return }
        commands[id] = final ? nil : thread
        if final, left.remove(id) != nil { countBackground() }
    }

    /// A turn of `thread` is over: its commands that still run are left to run. Codex is asked which do: one that was cut
    /// off with the turn may never be said to have ended.
    private func leave(_ thread: String?) {
        let ids = commands.filter { $0.value == thread && !left.contains($0.key) }.map(\.key)
        left.formUnion(ids)
        for id in ids { session.mutate(id) { $0.meta["background"] = "1" } }
        countBackground()
        guard !ids.isEmpty, let thread, let rpc else { return }
        Task {
            do {
                let list = try await rpc.request("thread/backgroundTerminals/list", ["threadId": thread, "limit": 200], timeout: 15) as? JSON
                gone(ids, except: ((list?.a("data") as? [JSON]) ?? []).compactMap { $0.s("itemId") })
            } catch {
                // It doesn't know the thread any more, or keeps nothing running. No answer in time says nothing.
                if !error.localizedDescription.hasSuffix("timed out.") { gone(ids) }
            }
        }
    }

    /// Commands that don't run any more, though nobody said that they ended.
    private func gone(_ ids: [String], except: [String] = []) {
        guard !retired else { return }
        for id in ids where !except.contains(id) && commands[id] != nil {
            commands[id] = nil
            left.remove(id)
            session.mutate(id) { if $0.status == "running" { $0.status = "stopped" }; $0.live = false }
        }
        countBackground()
    }

    // MARK: events

    /// Feeds one app-server notification as if Codex sent it (the self-test's replays).
    func replay(_ method: String, _ p: JSON) {
        guard !retired else { return }
        notification(method, p)
    }
    /// The same for its process ending.
    func replay(exit code: Int32) { exited(code, "") }
    /// The same for something Codex asks.
    func replay(ask method: String, _ p: JSON, id: Any) { serverRequest(id, method, p) }
    func attachForTests(_ r: CodexRPC, thread: String) { rpc = r; threadId = thread; session.engineId = thread }
    var rpcForTests: CodexRPC? { rpc }
    func ownForTests(_ model: String) { ownModel = model; ran = model }

    static func isLimit(_ msg: String, _ e: JSON = [:]) -> Bool {
        ClaudeEngine.looksLikeLimit(msg) || msg.lowercased().contains("usage limit")
            || "\(e["codexErrorInfo"] ?? "")".lowercased().contains("usagelimit")
    }

    /// A usage limit. Codex says it twice (an error, then the failed turn): Auto moves the session and resends the
    /// turn, showing neither; otherwise it shows once. True when the session moved (this engine has ended).
    private func limitReached(_ text: String) -> Bool {
        if AppModel.shared.sessions.limitHit(session, text: text) { return true }
        if !limitShown { limitShown = true; session.append(.error(text)) }
        return false
    }

    private func notification(_ method: String, _ p: JSON) {
        // A subagent's thread: its steps go under the call that started it, and nothing in it ends this chat's turn. (Its
        // cards are the chat's.)
        if let t = p.s("threadId"), let mine = threadId, t != mine, method != "serverRequest/resolved" { subagent(t, method, p); return }
        if method.hasPrefix("item/"), retryRow != nil { retryRow = nil }     // it got through
        switch method {
        case "turn/started":
            limitShown = false
            if let t = p.d("turn")?.s("id") { began(t) }
            if !session.state.busy { session.turnStart = Date() }       // one it started by itself
            if session.state != .waiting { session.state = .running }
        case "item/started":
            if let u = p.d("item")?.s("clientId") { unread.removeAll { $0 == u }; session.heard(u) }
            if let item = p.d("item") { follow(item, threadId, final: false); upsert(item, final: false) }
        case "item/completed":
            if let item = p.d("item") { follow(item, threadId, final: true); upsert(item, final: true) }
        case "item/agentMessage/delta":
            appendDelta(p, kind: .assistant)
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            appendDelta(p, kind: .thinking)
        case "item/commandExecution/outputDelta", "item/fileChange/outputDelta":
            if let id = p.s("itemId"), let d = p.s("delta") {
                session.stream(id) {
                    // Cut back only once it is well past the limit: a long build's output was copied whole for each
                    // piece of it.
                    $0.toolOutput = ($0.toolOutput ?? "") + d
                    if $0.toolOutput!.utf8.count > 45000 { $0.toolOutput = $0.toolOutput!.suffixClipped(30000) }
                }
            }
        case "turn/completed":
            let turn = p.d("turn") ?? [:], ended = turn.s("id") ?? turnId
            turnId = nil
            retryRow = nil
            // Codex closes this thread's questions with it. A subagent's stay open: it waits for the answer.
            asks = asks.filter { askedBy[$0.key] != nil }
            session.settleRows(except: goesOn)
            leave(threadId)
            // Written while a command ran, and stopped with it: Codex drops what it hadn't read.
            let lost = cutOff.filter(unread.contains)
            cutOff = []
            if turn.s("status") == "interrupted", !lost.isEmpty { unread.removeAll { lost.contains($0) }; AppModel.shared.sessions.handBack(session, lost, unbegun: opener.map(lost.contains) ?? false) }
            opener = nil
            if let e = turn.d("error"), let msg = e.s("message"), !(unsupportedRetry != nil && Self.isUnsupportedModel(msg)) {
                if Self.isLimit(msg, e) {
                    // Moved: the next account answers this turn, so it doesn't end here.
                    if limitReached(msg) { return }
                } else {
                    session.append(.error(msg))
                }
            }
            limitShown = false
            var r = TItem(kind: .result)
            r.meta["duration"] = String(format: "%.0f", (turn.n("durationMs") ?? 0) / 1000)
            if let ended { r.meta["turn"] = ended }   // a side chat can fork up to this turn
            session.append(r)
            if !session.state.isFailed { session.state = asks.isEmpty ? .idle : .waiting }
            AppModel.shared.sessions.save()
            if let again = unsupportedRetry, !again.isEmpty {
                unsupportedRetry = nil
                let s = session
                Task { await AppModel.shared.sessions.send(s, again, echo: false) }
            } else {
                unsupportedRetry = nil
                AppModel.shared.sessions.turnFinished(session)
            }
        case "thread/tokenUsage/updated":
            if let u = p.d("tokenUsage"), let total = u.d("total") {
                session.tokens = Int(total.n("totalTokens") ?? 0)
                if let last = u.d("last"), let input = last.n("inputTokens"), input > 0 { session.contextTokens = Int(input) }
            }
        case "account/rateLimits/updated":
            AppModel.shared.usage.ingestCodex(session.accountId, p)
        case "error":
            let e = p.d("error") ?? [:]
            let msg = e.s("message") ?? "Codex error"
            if p.b("willRetry") == true {
                // One line for a run of tries, counting up in place.
                let line = "Reconnecting to OpenAI: " + msg.replacingOccurrences(of: "Reconnecting... ", with: "try ").clipped(200)
                if let r = retryRow { session.mutate(r) { $0.text = line } } else { let n = TItem.note(line); retryRow = n.id; session.append(n) }
            } else if handleUnsupported(msg) {
                // Said once as a note; the turn's end sends the message again.
            } else if Self.isLimit(msg, e) {
                // Said again by turn/completed: shown once, or not at all when the session moves.
                if limitReached(msg) { return }
            } else {
                session.append(.error(msg))
            }
        case "model/rerouted", "warning", "deprecationNotice", "configWarning":
            if let m = p.s("message") ?? p.s("summary"), let text = warningText(m) { session.append(.note(text)) }
        case "thread/compacted":
            session.compacted()
        case "turn/plan/updated":
            // Its to-do list, kept in one row for the turn and shown as the chat's checklist.
            plan("plan-" + (p.s("turnId") ?? turnId ?? ""), Checklist.steps(p.a("plan")))
        case "serverRequest/resolved":
            // Answered elsewhere, or no longer needed: the card closes.
            let gone = "\(p["requestId"] ?? "")"
            for (row, a) in asks where "\(a.id)" == gone {
                asks[row] = nil
                session.mutate(row) { if $0.status == "pending" { $0.status = "stopped" } }
            }
            settleWaiting()
        case "mcpServer/startupStatus/updated":
            guard let name = p.s("name"), let st = p.s("status"), st == "ready" || st == "failed" else { break }
            session.info?.mcp[name] = st == "ready" ? "connected" : "failed"
        default:
            break
        }
    }

    /// The turn's plan in its one row: words for an export, and the steps the checklist is read from.
    private func plan(_ id: String, _ steps: [Checklist.Step]) {
        guard !steps.isEmpty else { return }
        let after = session.items.last { $0.parent == nil && $0.id != id }?.id
        if session.index(of: id) != nil { session.mutate(id) { Self.plan(&$0, steps, after: after) } } else {
            var row = TItem(id: id, kind: .note)
            Self.plan(&row, steps, after: after)
            session.append(row)
        }
    }

    private static func plan(_ row: inout TItem, _ steps: [Checklist.Step], after: String?) {
        row.text = "Plan: " + steps.map { ($0.mark == .done ? "✓ " : $0.mark == .doing ? "▸ " : "○ ") + $0.words }.joined(separator: " · ")
        Checklist.keep(steps, after: after, on: &row)
    }

    /// What a subagent does, under the call that started it.
    private func subagent(_ thread: String, _ method: String, _ p: JSON) {
        switch method {
        case "turn/started": agentTurn[thread] = p.d("turn")?.s("id") ?? ""; countBackground()
        case "turn/completed": agentTurn[thread] = nil; leave(thread); closeAsks(of: thread)
        case "thread/closed": agentTurn[thread] = nil; gone(commands.filter { $0.value == thread }.map(\.key)); closeAsks(of: thread)
        // Said with every end of a turn, and when the thread died without one.
        case "thread/status/changed": if p.d("status")?.s("type") != "active" { agentTurn[thread] = nil; countBackground() }
        case "item/started", "item/completed": if let item = p.d("item") { follow(item, thread, final: method == "item/completed") }
        default: break
        }
        // Its first events can come before the call says which thread it started: the newest call still without one.
        let row = agentRow[thread] ?? session.items.last { $0.kind == .tool && $0.toolName == "Agent" && $0.meta["thread"] == nil && $0.meta["verb"] == "spawn" }?.id
        guard let row else { return }
        if agentRow[thread] == nil { agentRow[thread] = row; session.mutate(row) { $0.meta["thread"] = thread } }
        switch method {
        case "turn/started": session.mutate(row) { $0.status = "running"; $0.meta["background"] = "1" }
        case "turn/completed":
            let end = p.d("turn")?.s("status"), failed = end == "failed"
            session.mutate(row) { $0.status = failed ? "failed" : end == "interrupted" ? "stopped" : "done"; $0.isError = failed; $0.meta["background"] = nil; AgentRun.over(&$0) }
            for it in session.items where it.parent == row && (it.live || it.status == "running") && !goesOn(it) { session.mutate(it.id) { $0.live = false; if $0.status == "running" { $0.status = "stopped" } } }
        case "item/started": if let item = p.d("item") { upsert(item, final: false, under: row) }
        case "item/completed":
            guard let item = p.d("item") else { return }
            upsert(item, final: true, under: row)
            // Its last words are what the call gives back.
            if item.s("type") == "agentMessage", let t = item.s("text"), !t.isEmpty { session.mutate(row) { $0.toolOutput = t.clipped(30000) } }
        case "item/commandExecution/outputDelta":
            if let id = p.s("itemId"), let d = p.s("delta") { session.stream(id) { $0.toolOutput = (($0.toolOutput ?? "") + d).suffixClipped(30000) } }
        default: break
        }
    }

    /// An MCP call's result: its words, and its pictures as files.
    private static func result(_ item: JSON, into row: inout TItem) {
        if let res = item.d("result") {
            let (text, images) = ToolImages.read(res["content"])
            let said = !text.isEmpty ? text : res["structuredContent"].flatMap { $0 is NSNull ? nil : JSONText.encode($0, pretty: true) } ?? ""
            row.toolOutput = said.clipped(30000)
            if !images.isEmpty { row.meta["images"] = images.joined(separator: "\n") }
            if res.b("isError") == true { row.isError = true }
        }
        if let err = item["error"], !(err is NSNull) {
            row.toolOutput = (err as? JSON)?.s("message") ?? JSONText.encode(err, pretty: true)
            row.isError = true
        }
    }

    private func appendDelta(_ p: JSON, kind: TItem.Kind) {
        guard let id = p.s("itemId"), let d = p.s("delta") else { return }
        if session.index(of: id) == nil {
            var item = TItem(id: id, kind: kind)
            item.live = true
            session.append(item)
        }
        session.stream(id) { $0.text += d }
    }

    private func upsert(_ item: JSON, final: Bool, under parent: String? = nil) {
        guard let id = item.s("id"), let type = item.s("type") else { return }
        var row = session.index(of: id).map { session.items[$0] } ?? TItem(id: id, kind: .note)
        row.live = !final
        row.parent = parent
        switch type {
        case "userMessage", "hookPrompt":
            return
        case "sleep":
            // The GPT-6.1 models can wait for hours: said, or the chat looks stuck.
            guard let ms = item.n("durationMs"), ms >= 10_000 else { return }
            row.kind = .note
            row.text = (final ? "Waited " : "Waits ") + Self.span(ms / 1000)
        case "agentMessage":
            if let q = item.a("questions") as? [JSON], !q.isEmpty, parent == nil, let form = AskForm.later(q) { askLater(id, form); return }
            row.kind = .assistant
            if let t = item.s("text"), !t.isEmpty { row.text = t }
        case "reasoning":
            row.kind = .thinking
            let summary = (item.a("summary") as? [String]) ?? []
            let content = (item.a("content") as? [String]) ?? []
            let t = (summary.isEmpty ? content : summary).joined(separator: "\n")
            if !t.isEmpty { row.text = t }
        case "plan":
            row.kind = .note
            row.text = "Plan: " + (item.s("text") ?? "")
        case "commandExecution":
            row.kind = .tool
            row.toolName = "Shell"
            row.toolInput = Self.plain(item.s("command") ?? "")
            // Where it is typed, for a server the app starts again after a restart (KeptServers).
            if let at = item.s("cwd"), !at.isEmpty, at != session.cwd { row.meta["cwd"] = at }
            if let out = item.s("aggregatedOutput") { row.toolOutput = out.suffixClipped(30000) }
            let exit = item.n("exitCode")
            row.isError = exit != nil && exit != 0
            row.status = Self.status(item.s("status"), final: final, error: row.isError)
        case "fileChange":
            row.kind = .tool
            row.toolName = "Edit files"
            let changes = (item.a("changes") as? [JSON]) ?? []
            row.toolInput = changes.map { "\($0.s("kind") ?? (($0.d("kind")?.s("type")) ?? "update")) \($0.s("path") ?? "")" }.joined(separator: "\n")
            let diffs = changes.compactMap { $0.s("diff") }.joined(separator: "\n")
            if !diffs.isEmpty { row.toolOutput = diffs.suffixClipped(30000) }
            row.status = Self.status(item.s("status"), final: final, error: false)
        case "mcpToolCall":
            row.kind = .tool
            row.toolName = "\(item.s("server") ?? "mcp").\(item.s("tool") ?? "tool")"
            row.toolInput = JSONText.encode(item["arguments"] ?? [:], pretty: true)
            Self.result(item, into: &row)
            row.status = Self.status(item.s("status"), final: final, error: row.isError)
        case "dynamicToolCall":
            row.kind = .tool
            row.toolName = item.s("tool") ?? "tool"
            row.toolInput = JSONText.encode(item["arguments"] ?? [:], pretty: true)
            row.status = Self.status(item.s("status"), final: final, error: item.b("success") == false)
        case "webSearch":
            row.kind = .tool
            row.toolName = "Web search"
            row.toolInput = item.s("query") ?? ""
            row.status = final ? "done" : "running"
        case "collabAgentToolCall":
            row.kind = .tool
            row.toolName = "Agent"
            let verb = item.s("tool") ?? ""
            row.meta["verb"] = verb == "spawnAgent" ? "spawn" : verb
            row.meta["agent"] = verb == "spawnAgent" ? item.s("model") ?? "agent" : ["wait": "waits for", "sendInput": "tells", "closeAgent": "closes"][verb] ?? "agent"
            row.text = (item.s("prompt") ?? (verb == "wait" ? "its agents" : "")).clipped(200)
            row.toolInput = item.s("prompt") ?? row.toolInput
            if verb == "spawnAgent", let t = (item.a("receiverThreadIds") as? [String])?.first { agentRow[t] = id; row.meta["thread"] = t }
            // Started is not finished: its own thread says when it is (subagent).
            if !(verb == "spawnAgent" && row.status == "done") { row.status = item.s("status") == "failed" ? "failed" : verb == "spawnAgent" ? "running" : final ? "done" : "running" }
        case "subAgentActivity":
            guard let t = item.s("agentThreadId") else { return }
            if let known = agentRow[t] {
                if item.s("kind") == "completed" || item.s("kind") == "interrupted" { session.mutate(known) { if $0.status != "stopped" { $0.status = item.s("kind") == "interrupted" ? "stopped" : "done" }; $0.meta["background"] = nil } }
                return
            }
            guard item.s("kind") == "started" else { return }
            agentRow[t] = id
            row.kind = .tool
            row.toolName = "Agent"
            row.meta["agent"] = item.s("model") ?? "agent"
            row.meta["thread"] = t
            // "/root/count_files": the name its parent gave it.
            row.text = ((item.s("agentPath") ?? "") as NSString).lastPathComponent.replacingOccurrences(of: "_", with: " ").clipped(200)
            row.status = "running"
        case "imageView", "imageGeneration":
            row.kind = .tool
            row.toolName = type == "imageView" ? "View image" : "Generate image"
            row.toolInput = item.s("path") ?? item.s("revisedPrompt") ?? ""
            if let p = item.s("path") ?? item.s("savedPath"), FileManager.default.fileExists(atPath: p) { row.meta["images"] = p }
            row.status = final ? "done" : "running"
        case "contextCompaction":
            row.kind = .note
            row.text = "Context compacted"
            session.forgot()
        case "enteredReviewMode", "exitedReviewMode":
            row.kind = .note
            row.text = type == "enteredReviewMode" ? "Review started" : "Review finished"
        default:
            row.kind = .note
            row.text = type
        }
        if session.index(of: id) != nil {
            session.mutate(id) { $0 = row }
        } else if !(row.kind == .assistant && row.text.isEmpty && final) {
            session.append(row)
        }
        if final, row.kind == .assistant { Goals.hear(session, id) }
    }

    private static func status(_ s: String?, final: Bool, error: Bool) -> String {
        switch s ?? "" {
        case "completed": return error ? "failed" : "done"
        case "failed": return "failed"
        case "declined": return "denied"
        default: return final ? (error ? "failed" : "done") : "running"
        }
    }

    /// Codex asks: may it run this, may it have more access, may a tool act, or what do you want.
    private func serverRequest(_ id: Any, _ method: String, _ p: JSON) {
        var item = TItem(id: "perm-" + UUID().uuidString, kind: .permission)
        item.status = "pending"
        if let t = p.s("threadId"), t != threadId { askedBy[item.id] = t }
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval", "execCommandApproval", "applyPatchApproval":
            let isCommand = method.contains("ommand") || method == "execCommandApproval"
            item.toolName = isCommand ? "Run command" : "Edit files"
            item.text = p.s("reason") ?? ""
            if isCommand {
                item.toolInput = p.s("command").map(Self.plain) ?? JSONText.encode(p["command"] ?? "", pretty: false)
                if let host = p.d("networkApprovalContext")?.s("host") { item.toolName = "Network access"; item.toolInput = host }
                if let cwd = p.s("cwd") { item.meta["path"] = cwd }
            } else {
                item.toolInput = p.s("grantRoot").map { "Write access to \($0)" } ?? "Apply the proposed file changes"
            }
            item.meta["canAlways"] = "1"
            ask(item, id, method.hasPrefix("item/") ? .command : .legacy)

        case "item/permissions/requestApproval":
            let wanted = (p.d("permissions") ?? [:]).filter { !($0.value is NSNull) }
            var lines: [String] = []
            if wanted.d("network")?.b("enabled") == true { lines.append("The network") }
            for (k, name) in [("read", "Read"), ("write", "Write to")] {
                for path in (wanted.d("fileSystem")?.a(k) as? [String]) ?? [] { lines.append("\(name) \(Paths.tilde(path))") }
            }
            item.toolName = "More access"
            item.text = p.s("reason") ?? ""
            item.toolInput = lines.isEmpty ? JSONText.encode(wanted, pretty: true) : lines.joined(separator: "\n")
            item.meta["canAlways"] = "1"
            ask(item, id, .access(wanted))

        case "mcpServer/elicitation/request":
            let meta = p.d("_meta") ?? [:], server = p.s("serverName") ?? "A tool"
            let message = p.s("message") ?? p.s("description") ?? ""
            let form = AskForm.schema(p.d("requestedSchema") ?? [:], message: message)
            if p.s("mode") == "url" {
                item.toolName = server
                item.meta["ask"] = AskForm(message: message, link: p.s("url")).text
                ask(item, id, .link)
            } else if meta.s("codex_approval_kind") == "mcp_tool_call" || form.fields.isEmpty {
                // May this tool act: computer use on an app, or any MCP call while you are asked before acting.
                let shown = (meta.a("tool_params_display") as? [JSON]) ?? []
                item.toolName = server
                item.text = message
                item.toolInput = shown.isEmpty ? (meta.d("tool_params").flatMap { $0.isEmpty ? nil : JSONText.encode($0, pretty: true) } ?? "")
                    : shown.map { "\($0.s("display_name") ?? $0.s("name") ?? ""): \(($0["value"] as? String) ?? JSONText.encode($0["value"] ?? "", pretty: false))" }.joined(separator: "\n")
                if (meta.a("persist") as? [String])?.contains("session") == true { item.meta["canAlways"] = "1" }
                ask(item, id, .tool)
            } else if p.s("mode") == "openai/userVerification" {
                rpc?.respond(id, result: ["action": "decline", "content": NSNull(), "_meta": NSNull()])
            } else {
                item.toolName = server
                item.meta["ask"] = form.text
                ask(item, id, .form(form))
            }

        case "item/tool/requestUserInput":
            guard let form = AskForm.codex(p) else { rpc?.respond(id, result: ["answers": [String: Any]()]); return }
            item.meta["ask"] = form.text
            ask(item, id, .question(form))

        case "currentTime/read":
            rpc?.respond(id, result: ["currentTimeAt": Int(Date().timeIntervalSince1970)])

        default:
            rpc?.respondError(id, "Coworker Code does not support \(method) yet.")
        }
    }

    /// A question it doesn't stop for: it works on, and your answer goes to it as a message.
    private func askLater(_ id: String, _ form: AskForm) {
        guard session.index(of: "later-" + id) == nil else { return }
        var item = TItem(id: "later-" + id, kind: .permission)
        item.meta["ask"] = form.text
        item.meta["later"] = "1"
        if session.unattended {
            item.status = "denied"
            item.text = "Asked “\(form.line.clipped(120))” with nobody there: it decides itself"
            session.append(item)
            Task { [session] in await AppModel.shared.sessions.send(session, AskForm.nobody, echo: false) }
            return
        }
        item.status = "pending"
        session.asksLater.insert(item.id)
        session.append(item)
        AppModel.shared.notifyWaiting(session)
    }

    /// The command without the shell it is run with: "/bin/zsh -lc 'npm test'" is npm test.
    nonisolated static func plain(_ command: String) -> String {
        guard let r = command.range(of: #"^(?:/[^ ]*/)?(?:ba|z|da)?sh -l?c "#, options: .regularExpression) else { return command }
        let rest = String(command[r.upperBound...]).trimmed
        // One with both kinds of quotes comes in pieces: "it's "'$HOME'.
        if let whole = oneWord(rest), !whole.isEmpty { return whole }
        guard rest.count > 1, let q = rest.first, q == rest.last, q == "'" || q == "\"" else { return rest.contains(where: { "'\"".contains($0) }) ? command : rest }
        let inside = String(rest.dropFirst().dropLast())
        if q == "'" {
            let open = inside.replacingOccurrences(of: "'\\''", with: "\u{1}").replacingOccurrences(of: "'\"'\"'", with: "\u{1}")
            return open.contains("'") ? command : open.replacingOccurrences(of: "\u{1}", with: "'")
        }
        return inside.replacingOccurrences(of: #"\\([\\"$`])"#, with: "$1", options: .regularExpression)
    }

    /// A shell word put together from quoted pieces, as the shell reads it; nil when it isn't one word, or has a piece without quotes.
    nonisolated static func oneWord(_ s: String) -> String? {
        var out = "", i = s.startIndex
        while i < s.endIndex {
            let q = s[i]
            guard q == "'" || q == "\"" || q == "\\" else { return nil }
            i = s.index(after: i)
            if q == "\\" { guard i < s.endIndex else { return nil }; out.append(s[i]); i = s.index(after: i); continue }
            while true {
                guard i < s.endIndex else { return nil }
                let c = s[i]
                i = s.index(after: i)
                if c == q { break }
                if q == "\"", c == "\\", i < s.endIndex, "\\\"$`".contains(s[i]) { out.append(s[i]); i = s.index(after: i) } else { out.append(c) }
            }
        }
        return out
    }

    /// "40 seconds", "5 minutes", "2 hours".
    nonisolated static func span(_ s: Double) -> String {
        func n(_ v: Double, _ unit: String) -> String { let i = Int(v.rounded()); return "\(i) \(unit)\(i == 1 ? "" : "s")" }
        return s < 90 ? n(s, "second") : s < 5400 ? n(s / 60, "minute") : n(s / 3600, "hour")
    }

    private func ask(_ item: TItem, _ id: Any, _ how: Ask) {
        var item = item
        asks[item.id] = (id, how)
        // Bypass was turned on while the turn ran, which Codex only hears with the next one: allowed here, and said so.
        if item.meta["ask"] == nil, session.config.approval == "never" {
            item.meta["auto"] = "1"
            session.append(item)
            respond(permission: item.id, allow: true, always: false)
            return
        }
        // Nobody is there to ask: it decides itself.
        if item.meta["ask"] != nil, session.unattended {
            session.append(item)
            if case .question(let form) = how {
                asks[item.id] = nil
                rpc?.respond(id, result: ["answers": form.byId(Dictionary(uniqueKeysWithValues: form.fields.map { ($0.id, [AskForm.nobody]) }))])
                session.mutate(item.id) { $0.status = "denied"; $0.text = "Asked “\(form.line.clipped(120))” with nobody there: it decides itself" }
            } else {
                session.mutate(item.id) { $0.meta["unanswered"] = "1" }
                answer(item.id, nil)
            }
            return
        }
        session.append(item)
        session.state = .waiting
        AppModel.shared.notifyWaiting(session)
    }

    /// A subagent stopped working: nobody waits for the answers to what it asked.
    private func closeAsks(of thread: String) {
        for (row, t) in askedBy where t == thread {
            askedBy[row] = nil
            guard asks.removeValue(forKey: row) != nil else { continue }
            session.mutate(row) { if $0.status == "pending" { $0.status = "stopped" } }
        }
        settleWaiting()
    }

    private func exited(_ code: Int32, _ tail: String) {
        rpc = nil
        turnId = nil
        asks = [:]
        (agentTurn, commands, left) = ([:], [:], [])
        countBackground()
        session.settleRows()
        if session.state.busy, !starting {
            let msg = tail.trimmed.isEmpty ? "Codex stopped (exit \(code))." : tail.trimmed.clipped(800)
            session.append(.error(msg))
            session.state = .failed(msg)
            AppModel.shared.sessions.turnDied(session)
            AppModel.shared.sessions.endedOutside(session, code)
        }
        session.touch()
    }
}

extension String {
    func suffixClipped(_ n: Int) -> String { utf8.count > n && count > n ? "…" + String(suffix(n)) : self }
}
