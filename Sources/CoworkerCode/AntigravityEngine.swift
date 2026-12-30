import Foundation
import AppKit

/// Drives Google's Antigravity CLI over ACP (`agy acp`, JSON-RPC 2.0 on stdio, the Agent Client Protocol): one ACP
/// session per Coworker session, a prompt per turn, streamed updates, and permission requests shown as cards.
@MainActor
final class AntigravityEngine: Engine {
    /// The chat it speaks for. A chat can be deleted while an answer is still on its way: what comes in after that goes to a
    /// chat that is in no list. (It was an unowned link, and the late answer ended the app.)
    private weak var chat: AgentSession?
    private var session: AgentSession { chat ?? .gone }
    private var rpc: CodexRPC?
    private var sid: String?
    private var turn = 0
    private var turnStart = Date()
    private var approvals: [String: (id: Any, options: [JSON])] = [:]   // permission item id -> request
    private var messageId: String?          // the assistant row being streamed
    private var thoughtId: String?          // the thinking row being streamed
    private var replaying = false           // session/load replays history: ignored, the transcript has it
    private var applied: [String: String] = [:]   // config values the agent has now (model, thought_level, mode)
    private var prompting = false
    private(set) var holdsGrants = false    // an "Always Allow", which it keeps for as long as it runs

    init(session: AgentSession) { self.chat = session }

    var isAlive: Bool { rpc?.alive ?? false }
    var pid: Int32? { rpc?.pid }

    // MARK: lifecycle

    func start(resume: String?, fork: Bool) async throws {
        guard let acct = AppModel.shared.accounts.account(session.accountId) else { throw EngineError("No account selected.") }
        guard let l = Launcher.agy(acct, ["acp"], cwd: session.cwd) else {
            throw EngineError("Antigravity CLI (agy) not found. Install it from antigravity.google, then try again.")
        }
        let r = CodexRPC(l, name: "Antigravity", jsonrpc: true)
        r.onNotification = { [weak self] method, params in
            guard let self, self.session.engine === self else { return }
            self.notification(method, params)
        }
        r.onServerRequest = { [weak self] id, method, params in self?.serverRequest(id, method, params) }
        r.onExit = { [weak self] code, tail in
            guard let self else { return }
            if self.session.engine === self { self.exited(code, tail) }
        }
        try r.start()
        rpc = r
        let ini = (try await r.request("initialize", [
            "protocolVersion": 1,
            // Files and commands run inside agy itself; Coworker Code only shows them.
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "coworker-code", "title": "Coworker Code", "version": AppInfo.version],
        ], timeout: 30) as? JSON) ?? [:]

        var p: JSON = ["cwd": session.cwd, "mcpServers": [Any]()]
        var sys = session.config.appendSystemPrompt.trimmed
        if let recap = session.recap, !recap.isEmpty {
            sys += (sys.isEmpty ? "" : "\n\n") + "You are continuing a conversation that started in another session. The recent conversation was:\n\n" + recap
        }
        sys += (sys.isEmpty ? "" : "\n\n") + AgentScreens.hint + "\n\n" + AgentPrompts.artifacts + "\n\n" + AgentPrompts.rules + "\n\n" + AgentPrompts.suggest
        // Antigravity appends this to its own system prompt (initialize advertises _meta.antigravity.systemPrompt.append).
        p["_meta"] = ["antigravity": ["systemPrompt": ["append": sys]]]

        var resp: JSON
        if let resume {
            p["sessionId"] = resume
            if fork {
                resp = (try await r.request("session/fork", p, timeout: 60) as? JSON) ?? [:]
            } else {
                do {
                    resp = (try await r.request("session/resume", p, timeout: 60) as? JSON) ?? [:]
                } catch {
                    // Older builds only load (and replay) a saved conversation.
                    replaying = true
                    defer { replaying = false }
                    resp = (try await r.request("session/load", p, timeout: 120) as? JSON) ?? [:]
                }
            }
        } else {
            resp = (try await r.request("session/new", p, timeout: 60) as? JSON) ?? [:]
        }
        session.recap = nil
        guard let id = resp.s("sessionId") ?? (fork ? nil : resume) else { throw EngineError("Antigravity did not start a session.") }
        sid = id
        session.engineId = id
        session.forkFrom = nil
        session.forkTurn = nil

        var info = session.info ?? InitInfo()
        info.version = ini.d("agentInfo")?.s("version")
        info.cwd = session.cwd
        session.info = info
        readConfig(resp)
        if let tier = resp.d("_meta")?.d("antigravity")?.d("tier")?.s("name") {
            AppModel.shared.accounts.applyMeta(acct.id, email: nil, plan: tier)
        }
        try? await sync()
        AppModel.shared.sessions.save()
    }

    func send(_ text: String, images: [String]) {
        wakeUp()
        guard let rpc, let sid else {
            let msg = "Antigravity has no session open for this chat. Send the message again."
            session.append(.error(msg))
            session.state = .failed(msg)
            return
        }
        var prompt: [JSON] = images.compactMap { p in Attachments.base64(p).map { ["type": "image", "mimeType": $0.media, "data": $0.data] } }
        if !text.isEmpty || prompt.isEmpty { prompt.append(["type": "text", "text": text]) }
        turn += 1
        turnStart = Date()
        messageId = nil
        thoughtId = nil
        session.state = .running
        prompting = true
        Task {
            do {
                try? await sync()
                let r = (try await rpc.request("session/prompt", ["sessionId": sid, "prompt": prompt],
                                               timeout: 12 * 3600) as? JSON) ?? [:]
                finishTurn(stop: r.s("stopReason"), usage: r.d("usage"), error: nil)
            } catch {
                finishTurn(stop: nil, usage: nil, error: error.localizedDescription)
            }
        }
    }

    func interrupt() {
        guard let rpc, let sid else { return }
        for (itemId, req) in approvals {
            rpc.respond(req.id, result: ["outcome": ["outcome": "cancelled"]])
            session.mutate(itemId) { $0.status = "stopped" }
        }
        approvals.removeAll()
        rpc.notify("session/cancel", ["sessionId": sid])
    }

    /// Permission modes (PermissionModes): bypass, auto, accept-edits, default, plan. Bypass runs in agy's Auto mode
    /// and answers every request it still asks with Allow.
    func setMode(_ mode: String) {
        session.config.permissionMode = mode
        Task { try? await sync() }
    }

    func setModel(_ model: String) {
        session.config.model = model
        Task { try? await sync() }
    }

    func stop() {
        wakeUp()
        rpc?.stop()
        rpc = nil
    }

    /// Brings the agent's model, thinking level and mode in line with the session's settings.
    private func sync() async throws {
        guard let rpc, let sid else { return }
        let c = session.config
        let model = Self.baseModel(c.model)
        if !model.isEmpty, applied["model"] != model {
            let r = try await rpc.request("session/set_config_option", ["sessionId": sid, "configId": "model", "value": model], timeout: 20) as? JSON
            if let r { readConfig(r) } else { applied["model"] = model }
        }
        let level = Self.thoughtLevel(c.effort)
        if !level.isEmpty, applied["thought_level"] != level {
            let r = try await rpc.request("session/set_config_option", ["sessionId": sid, "configId": "thought_level", "value": level], timeout: 20) as? JSON
            if let r { readConfig(r) } else { applied["thought_level"] = level }
        }
        let mode = Self.agyMode(c.permissionMode)
        if applied["mode"] != mode {
            _ = try await rpc.request("session/set_mode", ["sessionId": sid, "modeId": mode], timeout: 20)
            applied["mode"] = mode
            session.info?.permissionMode = Self.bypass(c.permissionMode) ? "bypass (auto, every request allowed)" : mode
        }
    }

    /// The configOptions agy reports (session/new, set_config_option): current model, thinking level and mode.
    private func readConfig(_ r: JSON) {
        for o in (r.a("configOptions") as? [JSON]) ?? [] {
            guard let id = o.s("id"), let v = o.s("currentValue") else { continue }
            applied[id] = v
            if id == "model" {
                session.info?.model = v
                session.info?.models = ((o.a("options") as? [JSON]) ?? []).compactMap { $0.s("value") }
            }
        }
        if let m = r.d("modes")?.s("currentModeId") { applied["mode"] = m }
    }

    // MARK: turns

    private func finishTurn(stop: String?, usage: JSON?, error: String?) {
        prompting = false
        closeStreams()
        for i in session.items.indices where session.items[i].status == "running" || session.items[i].status == "pending" {
            session.items[i].status = "stopped"
        }
        approvals.removeAll()
        if let u = usage {
            session.tokens += Int(u.n("totalTokens") ?? ((u.n("inputTokens") ?? 0) + (u.n("outputTokens") ?? 0)))
            if let input = u.n("inputTokens"), input > 0 { session.contextTokens = Int(input) }
        }
        switch stop ?? "" {
        case "max_tokens": session.append(.note("Antigravity stopped: the reply hit its length limit."))
        case "max_turn_requests": session.append(.note("Antigravity stopped: too many steps in one turn."))
        case "refusal": session.append(.note("Antigravity declined to continue."))
        case "cancelled": session.append(.note("Stopped."))
        default: break
        }
        if let msg = error {
            // Moved for a limit: the next account answers this turn, so it doesn't end here. (Antigravity has one
            // account per Mac, so this only moves when another one is set up.)
            if Self.looksLikeLimit(msg), AppModel.shared.sessions.limitHit(session, text: msg) { return }
            session.append(.error(msg))
        }
        var r = TItem(kind: .result)
        r.meta["duration"] = String(format: "%.0f", Date().timeIntervalSince(turnStart))
        session.append(r)
        if let msg = error { session.state = .failed(msg) } else if !session.state.isFailed { session.state = .idle }
        AppModel.shared.sessions.save()
        AppModel.shared.sessions.turnFinished(session)
    }

    static func looksLikeLimit(_ msg: String) -> Bool {
        let m = msg.lowercased()
        return ClaudeEngine.looksLikeLimit(msg) || m.contains("quota") || m.contains("resource_exhausted") || m.contains("limit remaining")
    }

    private func closeStreams() {
        closeReply()
        if let id = thoughtId { session.mutate(id) { $0.live = false } }
        thoughtId = nil
    }

    /// The reply being written is whole: what it says about the goal is heard (Goals.swift). Nobody listened, so a chat
    /// here stopped after every turn, with the tags left in its text.
    private func closeReply() {
        guard let id = messageId else { return }
        messageId = nil
        session.mutate(id) { $0.live = false }
        Goals.hear(session, id)
    }

    /// Feeds one update as if agy sent it, or (nil) the end of the turn (the checks).
    func replay(_ update: JSON?) {
        if let update { notification("session/update", ["update": update]) } else { finishTurn(stop: "end_turn", usage: nil, error: nil) }
    }

    // MARK: updates

    private func notification(_ method: String, _ p: JSON) {
        guard method == "session/update", !replaying, let u = p.d("update"), let kind = u.s("sessionUpdate") else { return }
        if prompting { session.heard() }        // it names no message, but answers only what it has read
        switch kind {
        case "agent_message_chunk":
            stream(u, kind: .assistant)
        case "agent_thought_chunk":
            stream(u, kind: .thinking)
        case "tool_call", "tool_call_update":
            closeStreams()
            tool(u)
        case "plan":
            let entries = (u.a("entries") as? [JSON]) ?? []
            let lines = entries.map { e -> String in
                let mark = e.s("status") == "completed" ? "✓ " : (e.s("status") == "in_progress" ? "▸ " : "○ ")
                return mark + (e.s("content") ?? "")
            }
            let id = "agy-plan-\(turn)"
            if session.index(of: id) != nil {
                session.mutate(id) { $0.text = "Plan: " + lines.joined(separator: " · ") }
            } else {
                session.append(TItem(id: id, kind: .note, text: "Plan: " + lines.joined(separator: " · ")))
            }
        case "usage_update":
            if let used = u.n("used"), used > 0 { session.contextTokens = Int(used) }
        case "available_commands_update":
            session.info?.commands = ((u.a("availableCommands") as? [JSON]) ?? []).compactMap { $0.s("name") }
        case "current_mode_update":
            if let m = u.s("currentModeId") { applied["mode"] = m }
        case "config_option_update", "config_options_update":
            readConfig(u)
        default:
            break
        }
    }

    private func stream(_ u: JSON, kind: TItem.Kind) {
        guard let c = u.d("content"), c.s("type") == "text", let t = c.s("text"), !t.isEmpty else { return }
        // Text and thoughts take turns: a new kind closes the other one's row.
        if kind == .assistant, let th = thoughtId { session.mutate(th) { $0.live = false }; thoughtId = nil }
        if kind == .thinking { closeReply() }
        let current = kind == .assistant ? messageId : thoughtId
        if let id = current {
            session.mutate(id) { $0.text += t }
            return
        }
        var item = TItem(kind: kind, text: t)
        item.live = true
        session.append(item)
        if kind == .assistant { messageId = item.id } else { thoughtId = item.id }
    }

    private func tool(_ u: JSON) {
        guard let callId = u.s("toolCallId") else { return }
        let id = "agy-" + callId
        var row = session.index(of: id).map { session.items[$0] } ?? TItem(id: id, kind: .tool)
        row.kind = .tool
        let name = u.s("name") ?? row.meta["tool"] ?? ""
        if !name.isEmpty { row.meta["tool"] = name }
        if let k = u.s("kind") { row.meta["kind"] = k }
        row.toolName = Self.toolLabel(name: name, kind: row.meta["kind"] ?? "")
        if let title = u.s("title"), !title.isEmpty { row.text = title.clipped(200) }
        if let raw = u.d("rawInput") ?? u.d("args") {
            var input = raw
            input.removeValue(forKey: "toolSummary")
            input.removeValue(forKey: "WaitMsBeforeAsync")
            if let cmd = input.s("CommandLine") { row.toolInput = cmd } else { row.toolInput = JSONText.encode(input, pretty: true).clipped(6000) }
        }
        let texts = ((u.a("content") as? [JSON]) ?? []).compactMap { $0.d("content")?.s("text") ?? $0.s("newText") }
        if !texts.isEmpty { row.toolOutput = texts.joined(separator: "\n").suffixClipped(30000) }
        if let out = u.d("rawOutput") {
            if let exit = out.n("exit_code") { row.isError = exit != 0 }
            if texts.isEmpty, let o = out.s("output") { row.toolOutput = o.suffixClipped(30000) }
        }
        switch u.s("status") ?? "" {
        case "completed": row.status = row.isError ? "failed" : "done"
        case "failed": row.status = "failed"; row.isError = true
        case "": if row.status == nil { row.status = "running" }
        default: row.status = "running"
        }
        if session.index(of: id) != nil { session.mutate(id) { $0 = row } } else { session.append(row) }
    }

    nonisolated static func toolLabel(name: String, kind: String) -> String {
        switch name {
        case "run_command", "send_command_input": return "Shell"
        case "view_file", "view_file_outline", "view_code_item", "read_url_content": return name == "read_url_content" ? "Fetch" : "Read"
        case "write_to_file": return "Write"
        case "replace_file_content", "multi_replace_file_content": return "Edit"
        case "grep_search", "find_by_name", "codebase_search": return "Search"
        case "list_dir": return "List folder"
        case "search_web": return "Web search"
        case "browser_subagent": return "Browser"
        default: break
        }
        switch kind {
        case "execute": return "Shell"
        case "read": return "Read"
        case "edit": return "Edit"
        case "delete": return "Delete"
        case "move": return "Move"
        case "search": return "Search"
        case "fetch": return "Fetch"
        case "think": return "Think"
        default: break
        }
        guard !name.isEmpty else { return "Tool" }
        return name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    // MARK: permission requests

    private func serverRequest(_ id: Any, _ method: String, _ p: JSON) {
        guard method == "session/request_permission" else {
            rpc?.respondError(id, "Coworker Code does not support \(method).")
            return
        }
        let options = (p.a("options") as? [JSON]) ?? []
        let call = p.d("toolCall") ?? [:]
        if Self.bypass(session.config.permissionMode),
           let pick = options.first(where: { $0.s("kind") == "allow_always" }) ?? options.first(where: { $0.s("kind") == "allow_once" }),
           let oid = pick.s("optionId") {
            rpc?.respond(id, result: ["outcome": ["outcome": "selected", "optionId": oid]])
            return
        }
        closeStreams()
        var item = TItem(id: "perm-" + UUID().uuidString, kind: .permission)
        item.toolName = Self.toolLabel(name: call.s("name") ?? "", kind: call.s("kind") ?? "")
        item.text = call.s("title") ?? ""
        if let raw = call.d("rawInput") {
            item.toolInput = raw.s("CommandLine") ?? JSONText.encode(raw, pretty: true).clipped(4000)
        }
        item.status = "pending"
        if options.contains(where: { $0.s("kind") == "allow_always" }) { item.meta["canAlways"] = "1" }
        approvals[item.id] = (id, options)
        session.append(item)
        session.state = .waiting
        AppModel.shared.notifyWaiting(session)
    }

    func respond(permission itemId: String, allow: Bool, always: Bool) {
        guard let req = approvals.removeValue(forKey: itemId) else { return }
        if allow, always { holdsGrants = true }
        let kinds = allow ? (always ? ["allow_always", "allow_once"] : ["allow_once", "allow_always"]) : ["reject_once", "reject_always"]
        let pick = kinds.lazy.compactMap { k in req.options.first { $0.s("kind") == k } }.first
        if let oid = pick?.s("optionId") {
            rpc?.respond(req.id, result: ["outcome": ["outcome": "selected", "optionId": oid]])
        } else {
            rpc?.respond(req.id, result: ["outcome": ["outcome": "cancelled"]])
        }
        session.mutate(itemId) { $0.status = allow ? (always ? "always" : "allowed") : "denied" }
        if !session.items.contains(where: { $0.kind == .permission && $0.status == "pending" }) { session.state = .running }
    }

    private func exited(_ code: Int32, _ tail: String) {
        rpc = nil
        for i in session.items.indices where session.items[i].status == "running" || session.items[i].status == "pending" {
            session.items[i].status = "stopped"
        }
        if session.state.busy || prompting {
            prompting = false
            let msg = tail.trimmed.isEmpty ? "Antigravity stopped (exit \(code))." : tail.trimmed.suffixClipped(800)
            session.append(.error(msg))
            session.state = .failed(msg)
        }
        session.touch()
    }

    // MARK: settings mapping

    /// The picker stores full ids (gemini-4-neon); agy's config option takes the same names.
    nonisolated static func baseModel(_ id: String) -> String { id }

    nonisolated static func thoughtLevel(_ effort: String) -> String {
        switch effort {
        case "low", "medium", "high", "xhigh": return effort
        case "max", "ultra": return "xhigh"
        case "minimal": return "low"
        default: return ""
        }
    }

    nonisolated static func bypass(_ mode: String) -> Bool { mode == "bypassPermissions" || mode == "never" }

    nonisolated static func agyMode(_ mode: String) -> String {
        switch mode {
        case "auto", "accept-edits", "default", "plan": return mode
        case "acceptEdits": return "accept-edits"
        default: return bypass(mode) ? "auto" : "default"
        }
    }

    // MARK: account helpers

    /// The Google account agy is signed in as (~/.gemini/google_accounts.json "active").
    nonisolated static func signedInEmail() -> String? {
        JSONText.read(Paths.home + "/.gemini/google_accounts.json")?.s("active")
    }

    /// agy signs in and out from its own screen: open it in Terminal.
    static func openInTerminal() {
        let file = Paths.support.appendingPathComponent("antigravity-sign-in.command")
        let exe = Shell.which("agy") ?? Paths.home + "/.local/bin/agy"
        let script = "#!/bin/bash\ncd \"$HOME\"\nexec \(Launcher.q(exe))\n"
        FileManager.default.createFile(atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        NSWorkspace.shared.open(file)
    }
}
