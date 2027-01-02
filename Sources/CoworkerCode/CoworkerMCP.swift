import Foundation
import AppKit

/// The lines the CLI writes to us, read on a thread of their own: the server goes on answering while something is waited for.
private final class CLILines: @unchecked Sendable {
    private let lock = NSCondition()
    private var lines: [String] = [], ended = false

    func start() {
        Thread.detachNewThread { [self] in
            while let line = readLine(strippingNewline: true) { add(line) }
            add(nil)
        }
    }

    private func add(_ line: String?) {
        lock.lock()
        if let line { lines.append(line) } else { ended = true }
        lock.signal()
        lock.unlock()
    }

    /// The next line, if one comes until then (nil: for as long as it takes).
    func next(until end: Date?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        while lines.isEmpty {
            if let end {
                if !lock.wait(until: end) { break }
            } else if ended {
                break
            } else {
                lock.wait()
            }
        }
        return lines.isEmpty ? nil : lines.removeFirst()
    }

    /// The CLI is done with us.
    var over: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ended && lines.isEmpty
    }
}

/// The app's own MCP server, so any chat can schedule jobs ("every weekday at 8:30, review yesterday's commits") and
/// start sub-sessions of its own (SubSessions.swift).
/// Claude Code and Codex start it as `CoworkerCode --coworker-mcp` (the app's own binary, no window). It answers on
/// stdin and stdout; what it changes it drops as a request file in the jobs inbox, which the running app picks up
/// (JobStore.watchInbox), so the app stays the only writer of jobs.json.
@MainActor
enum CoworkerMCP {
    static let flag = "--coworker-mcp"
    nonisolated static let name = "coworker-code"

    static var inbox: URL { Paths.support.appendingPathComponent("jobs-inbox", isDirectory: true) }

    // MARK: what sessions get

    private static var serverEnv: [String: String] {
        var env: [String: String] = [:]
        if let custom = ProcessInfo.processInfo.environment["COWORKER_CODE_SUPPORT"], !custom.isEmpty { env["COWORKER_CODE_SUPPORT"] = custom }
        if let test = Machine.testConfig { env["COWORKER_SSH_CONFIG"] = test }
        return env
    }

    /// Who is asking: the session (sub-sessions go under it), its CLI and how deep it is among agent-started ones.
    private static func sessionEnv(_ s: AgentSession) -> [String: String] {
        var env = serverEnv
        env["COWORKER_CWD"] = s.cwd
        env["COWORKER_SESSION"] = s.id.uuidString
        if TerminalTools.allowed(s) { env[TerminalTools.binding] = s.terminalBinding.uuidString }
        env["COWORKER_PROVIDER"] = s.provider.rawValue
        env["COWORKER_DEPTH"] = String(AppModel.shared.subs.depth(s))
        return env
    }

    /// Claude Code's --mcp-config JSON for a session (its project is where new jobs go by default).
    static func claudeConfig(session s: AgentSession) -> String {
        guard let exe = Bundle.main.executablePath else { return "" }
        let server: JSON = ["type": "stdio", "command": exe, "args": [flag], "env": sessionEnv(s)]
        return JSONText.encode(["mcpServers": [name: server]])
    }

    /// `-c` overrides for a session's own `codex app-server` process. wait_for_session holds a call up to 10 minutes,
    /// past Codex's 60 second default.
    static func codexOverrides(session s: AgentSession) -> [String] {
        guard let exe = Bundle.main.executablePath else { return [] }
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let envText = "{" + sessionEnv(s).sorted { $0.key < $1.key }.map { "\($0.key)=\(q($0.value))" }.joined(separator: ",") + "}"
        return ["-c", "mcp_servers.\(name).command=\(q(exe))", "-c", "mcp_servers.\(name).args=[\(q(flag))]",
                "-c", "mcp_servers.\(name).env=\(envText)", "-c", "mcp_servers.\(name).tool_timeout_sec=900"]
    }

    // MARK: the server

    /// One thing after the other, but a wait holds nothing up: it is looked at twice a second and answered when its time comes. Six calls
    /// made at once stood behind one wait for up to ten minutes, a second sub-session among them (26 Dec 2026).
    static func serve() -> Never {
        setvbuf(stdout, nil, _IONBF, 0)
        let lines = CLILines()
        lines.start()
        while true {
            if let line = lines.next(until: !asks.isEmpty ? Date().addingTimeInterval(0.04) : waits.isEmpty ? nil : Date().addingTimeInterval(0.5)) {
                take(line)
            } else if lines.over, waits.isEmpty && asks.isEmpty || getppid() == 1 {
                exit(0)     // with waits open only once the CLI itself is gone
            }
            answerAsks()
            if Date().timeIntervalSince(lookedAt) > 0.45 || asks.isEmpty { lookedAt = Date(); answerWaits() }
        }
    }

    private static func take(_ line: String) {
        guard let msg = JSONText.decode(line) else { return }
        let id = msg["id"]
        let method = msg.s("method") ?? ""
        let params = msg.d("params") ?? [:]
        switch method {
        case "initialize":
            reply(id, ["protocolVersion": params.s("protocolVersion") ?? "2025-06-18",
                       "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": name, "version": AppInfo.version],
                       "instructions": "Coworker Code's own tools. terminal_run opens the integrated Terminal tab and runs a command where the user can type, terminal_open shows it, terminal_read checks output and terminal_send answers interactive programs. Passwords belong only in the Terminal tab, entered by the user. browser_open opens a page in the app's own browser in the side panel beside the chat, which is where a page belongs that the user asks to open or see in the browser (unless they name Chrome, Safari or another one), and browser_read and browser_act go on with it there while the user watches; open_session opens a new session of its own in a project the user names (it shows under that project in the sidebar and the app switches to it); show_session opens a session that already exists (by id or title words: a sub-session, any chat the user can't find), switching the app to it and unfolding it in the sidebar; move_session lists a chat in another project; archive_session puts this chat, or one the user names, in the archive when they ask for it, also as soon as something is done; create_workspace adds a project to the sidebar (found on this Mac, cloned from GitHub or a new folder) and hands off to a new session there; start_session starts a sub-session under this chat that works on its own and in parallel (wait_for_session gets its report); send_message writes to one of those (it reads it at its next step, so it never has to be stopped for that), with the id \"main\" from a side chat to the main chat it was asked on, and by id or title to any other chat the user names; hire_employee puts someone in a project who keeps an eye on it and stays (a site that goes down, a round every morning), and opens a thread with what is wrong and why; create_job schedules a prompt that runs by itself (every few hours, every day, on weekdays, or once later), in one thread per job in a project or the Assistant; a job can end after N runs or at a date, judge a condition on every run and branch on it (if met, if not, if it never is), and chain steps with waits; list_machines, connect_machine and machine_status are for the user's GPUs, servers and clusters over SSH: what is free, how busy they are and how a job is doing; read_roadmap and change_roadmap are for a project's roadmap: the work ahead, item by item, which the user sees as a page and which can start a chat for each item by itself."])
        case "ping":
            reply(id, [String: Any]())
        case "tools/list":
            reply(id, ["tools": tools])
        case "tools/call":
            let tool = params.s("name") ?? "", a = params.d("arguments") ?? [:]
            if tool == "wait_for_session" {
                if let why = takeWait(id, a) { said(id, why, true) }
            } else if BrowserTools.names.contains(tool) || TerminalTools.names.contains(tool) {
                if let why = takeAsk(id, tool, a, call: caller(params)) { said(id, why, true) }
            } else {
                let (text, failed) = call(tool, a)
                said(id, text, failed)
            }
        case "notifications/cancelled":
            let gone = "\(params["requestId"] ?? "")"
            waits.removeAll { "\($0.id ?? "")" == gone }
            for a in asks where "\(a.id ?? "")" == gone { a.cancel() }
            asks.removeAll { "\($0.id ?? "")" == gone }
        default:
            if id != nil, !(id is NSNull) { replyError(id, -32601, "Unknown method \(method)") }
        }
    }

    private static func said(_ id: Any?, _ text: String, _ failed: Bool, picture: Data? = nil) {
        var content: [JSON] = [["type": "text", "text": text]]
        if let picture { content.append(["type": "image", "data": picture.base64EncodedString(), "mimeType": "image/jpeg"]) }
        reply(id, ["content": content, "isError": failed])
    }

    private static func reply(_ id: Any?, _ result: Any) {
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    private static func replyError(_ id: Any?, _ code: Int, _ message: String) {
        send(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    private static func send(_ obj: JSON) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    static let tools: [JSON] = [
        [
            "name": "create_job",
            "description": """
            Schedule a job in Coworker Code: a prompt that runs by itself, every run a dated turn in the job's own thread in a project or the Assistant. Use it when the user asks for something done regularly, later, or until something happens: "every morning review the commits", "in 2 days remind me to ...", "check every day for a week whether X replied; if they did, summarize and draft an answer; if not, draft a follow-up". Jobs run while Coworker Code is open and show on its Jobs page as plain sentences.
            Pieces, all optional except title, prompt and schedule:
            - start: when the first run happens (a wait like "2d" or a local date-time). With schedule once, the time of the single run.
            - max_runs / until: when it ends ("for a week" daily = until "7d", or max_runs 7).
            - condition: a statement every run judges from what it finds (written as a fact, e.g. "ElevenLabs replied to the grant email"). Each run then ends its answer with "Outcome: met" or "Outcome: not met"; the job stops at the first met run unless stop_when_met is false.
            - if_met / if_not_met / on_timeout: prompts that run in the same thread right after a met run, after each run that is not met, or when the job ends by max_runs or until without the condition ever met.
            - then: steps run one after another once the job has ended, each after its wait.
            Example, wait for an email reply for a week: {"title": "Grant reply", "schedule": "daily", "time": "09:00", "until": "7d", "project": "assistant", "prompt": "Check you@example.com for a reply from grants@example.com to the grant fast-track email.", "condition": "ElevenLabs replied to the grant email", "if_met": "Summarize their reply and draft an answer in Gmail. Do not send it.", "on_timeout": "Draft a short, polite follow-up to grants@example.com in the same thread. Do not send it."}
            Example, in 2 days: {"title": "Check the deploy", "schedule": "once", "start": "2d", "prompt": "Check that the Friday deploy is still healthy."}
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "A short name, e.g. Morning review"],
                    "prompt": ["type": "string", "description": "What each run does, written as a message to the job's thread (it does not see this chat, so include what it needs: accounts, addresses, links)"],
                    "schedule": ["type": "string", "enum": ["daily", "weekdays", "every_hours", "once"], "description": "once: a single run at start (or now)"],
                    "time": ["type": "string", "description": "HH:MM on a 24 hour clock, for daily and weekdays. Default 09:00"],
                    "every_hours": ["type": "integer", "minimum": 1, "maximum": 48, "description": "Hours between runs, for every_hours. Default 6"],
                    "start": ["type": "string", "description": "When it starts: a wait from now (\"2d\", \"3h\", \"30m\", \"1w\", \"in 2 days\") or a local date-time (\"2026-12-08T09:00\", \"2026-12-08\" means 09:00). Repeating jobs run on their schedule from then on. Default now"],
                    "max_runs": ["type": "integer", "minimum": 1, "maximum": 365, "description": "Ends after this many runs"],
                    "until": ["type": "string", "description": "Ends at this time at the latest: a wait counted from the start (\"7d\" for a week) or a local date-time"],
                    "condition": ["type": "string", "description": "A statement each run judges, met or not, e.g. \"ElevenLabs replied to the grant email\""],
                    "stop_when_met": ["type": "boolean", "description": "With a condition: end the job at the first met run. Default true"],
                    "if_met": ["type": "string", "description": "Prompt that runs right after a met run"],
                    "if_not_met": ["type": "string", "description": "Prompt that runs right after each run that is not met"],
                    "on_timeout": ["type": "string", "description": "Prompt that runs when the job ends by max_runs or until and the condition was never met"],
                    "then": ["type": "array", "description": "Steps after the job has ended, in order", "items": ["type": "object", "properties": [
                        "prompt": ["type": "string"],
                        "wait": ["type": "string", "description": "Wait before this step, after the one before it finished, e.g. \"2d\". Default none"],
                    ] as JSON, "required": ["prompt"]] as JSON],
                    "project": ["type": "string", "description": "Where it runs: a workspace's name or folder, or \"assistant\" for the general Assistant. Default: the project of this chat"],
                    "provider": ["type": "string", "enum": ["claude", "codex", "antigravity"], "description": "Default claude"],
                ] as JSON,
                "required": ["title", "prompt", "schedule"],
            ] as JSON,
        ],
        [
            "name": "start_session",
            "description": "Start a sub-session in Coworker Code: a separate agent session under this chat that works on its own, in parallel, and shows in the app's sidebar and as a card in this chat. Use it for a self-contained piece of work (research, a check, an independent change) you want done beside your own, or when the user asks for one. Give it a complete brief: it does not see this conversation unless context is fork. It returns at once with the sub-session's id; call wait_for_session with that id to get its report.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": "A name of 1 to 3 words, the topic only, e.g. Branding or Jobs triggers"],
                    "prompt": ["type": "string", "description": "The brief: what to do, the files or area, and what done looks like"],
                    "model": ["type": "string", "description": "auto (default) picks by the task: \(ModelCatalog.name(ModelCatalog.sonnet)) for reading, checking and research; \(ModelCatalog.name(ModelCatalog.opus)) for writing or changing code and files; \(ModelCatalog.name(ModelCatalog.fable)) for hard reasoning (root causes, races, security). Or name one: sonnet, opus, fable, haiku, a GPT model (runs on Codex) or a Gemini model (Antigravity). One you name runs, or you hear why it can't."],
                    "provider": ["type": "string", "enum": ["auto", "claude", "codex", "antigravity"], "description": "Which CLI runs it when model is auto. Default: this chat's"],
                    "effort": ["type": "string", "description": "low, medium, high, xhigh or max. Default: picked with the model"],
                    "context": ["type": "string", "enum": ["fresh", "fork"], "description": "fresh (default) starts with only the brief; fork starts from this conversation so far (same CLI only)"],
                    "project": ["type": "string", "description": "A workspace's name or folder to run in. Default: this chat's folder"],
                ] as JSON,
                "required": ["prompt"],
            ] as JSON,
        ],
        [
            "name": "open_session",
            "description": "Open a new session of its own in a project, the way the user would with New in that project: it shows under the project in Coworker Code's sidebar (not under this chat) and the app switches to it. Use this whenever the user asks to open, start or create a session, chat or agent in a named project or folder. With a prompt it starts working on it at once; without one it waits for the user. Returns its id, which works with get_session, send_message and wait_for_session.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "project": ["type": "string", "description": "The project: a workspace's name as the sidebar shows it (close spellings work), or a folder path"],
                    "prompt": ["type": "string", "description": "Optional first message for the new session"],
                    "title": ["type": "string", "description": "A name of 1 to 3 words, the topic only, e.g. Branding or Jobs triggers"],
                    "model": ["type": "string", "description": "auto (default) or sonnet, opus, fable, haiku, a GPT model (Codex) or a Gemini model (Antigravity)"],
                    "provider": ["type": "string", "enum": ["auto", "claude", "codex", "antigravity"], "description": "Which CLI runs it. Default: this chat's"],
                    "effort": ["type": "string", "description": "low, medium, high, xhigh or max. Default: picked with the model"],
                    "open": ["type": "boolean", "description": "Switch the app to it (default true)"],
                ] as JSON,
                "required": ["project"],
            ] as JSON,
        ],
        [
            "name": "show_session",
            "description": "Bring the Coworker Code window to a session that already exists and open it, with its parents unfolded so it shows in the sidebar. Use it whenever the user asks to open, show, find or go to an existing chat, session or sub-session (one they can't find, one this chat started, any other). Give its id (or the first characters of it) or words of its title; the most recently active match opens. Answers with where it is: its project and the sessions it sits under. To start a new session use open_session instead.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The session's id, or its first 6 or more characters"],
                    "title": ["type": "string", "description": "Words of its title, e.g. API to Node"],
                ] as JSON,
            ] as JSON,
        ],
        [
            "name": "move_session",
            "description": "Move a chat to another project in the sidebar, with the sub-chats under it. Use it when the user says a chat is in the wrong project, or asks to move, file or sort chats into projects. Without id and title it moves this chat. Only where it is listed changes: its folder, its conversation and its work stay as they are.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "project": ["type": "string", "description": "The project's name as the sidebar shows it, or its folder"],
                    "title": ["type": "string", "description": "Words of the chat's title, e.g. CLI auto upgrade"],
                    "id": ["type": "string", "description": "The chat's id, or its first 6 or more characters"],
                ] as JSON,
                "required": ["project"],
            ] as JSON,
        ],
        [
            "name": "cloud_session",
            "description": "Send a chat to the cloud machine, or bring it back to this Mac, as the cloud on its top line does: only when the user asks for that (\"move this chat to the cloud\", \"the Mac is slow, let it go on remote\", \"bring it back here\"). Its conversation, its project's files with what isn't committed and its GitHub sign-in go along; of the project's keys only those named in the project's .env.cloud. Its side chats and sub-chats that are at work go too. Without id and title it means this chat, which then goes on there: make it your last call.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The chat's id, or its first 6 or more characters"],
                    "title": ["type": "string", "description": "Words of the chat's title"],
                    "back": ["type": "boolean", "description": "true: back to this Mac, or stay here"],
                ] as JSON,
            ] as JSON,
        ],
        [
            "name": "set_project_icon",
            "description": "Set the icon (logo) of a project in Coworker Code: the picture on the icon rail and beside the project's name, shown instead of its website's favicon. Give the project's name as the sidebar shows it, or its folder, and an image: a file on this Mac or an https link to an image (PNG, JPEG, SVG, ICNS and more). remove: true goes back to the website's favicon. Use it when the user asks to set, change or remove a project's icon, logo or picture.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "project": ["type": "string", "description": "The project's name, e.g. HumanlikeAI, or its folder"],
                    "image": ["type": "string", "description": "An image file path, or an https URL of an image"],
                    "symbol": ["type": "string", "description": "Instead of an image: an SF Symbol from the icon library, e.g. bolt.fill, globe, cart.fill"],
                    "color": ["type": "string", "description": "The tile's color: blue, black, green, red, orange, purple, yellow or gray (none: back to a color of its own)"],
                    "remove": ["type": "boolean", "description": "true: remove the custom icon and library icon (back to the website's)"],
                ] as JSON,
                "required": ["project"],
            ] as JSON,
        ],
        [
            "name": "create_workspace",
            "description": "Create a workspace (a project in Coworker Code's sidebar) and hand off to a new session there. Finds the project on this Mac first (an existing workspace, ~/Projects/<name>, ~/<name>, or the folder given); if there is none, clones the GitHub repository given (or the user's own repository of that name), else makes an empty folder ~/Projects/<name>. Then it opens a session in it, with the handoff prompt as its first message when one is given, and the app switches to it. Use it when the user asks to create, add or set up a workspace or project, or to move work to a project that isn't in the sidebar yet.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "The workspace's name as the sidebar should show it, e.g. Founderlike"],
                    "path": ["type": "string", "description": "Optional folder to use (made if missing). Default: found on this Mac, else ~/Projects/<name>"],
                    "github": ["type": "string", "description": "Optional repository to clone when the folder isn't on this Mac: owner/name or a URL. Default: the user's own repository named like the workspace, if there is one"],
                    "prompt": ["type": "string", "description": "Optional handoff: the first message for the new session there, with everything it needs (it does not see this chat)"],
                    "instructions": ["type": "string", "description": "Optional instructions added to every new session in the workspace"],
                    "title": ["type": "string", "description": "A name of 1 to 3 words, the topic only, e.g. Pharos email"],
                    "model": ["type": "string", "description": "auto (default) or sonnet, opus, fable, haiku, a GPT model (Codex) or a Gemini model (Antigravity)"],
                    "provider": ["type": "string", "enum": ["auto", "claude", "codex", "antigravity"], "description": "Which CLI runs it. Default: this chat's"],
                    "open": ["type": "boolean", "description": "Switch the app to the new session (default true)"],
                ] as JSON,
                "required": ["name"],
            ] as JSON,
        ],
        [
            "name": "wait_for_session",
            "description": "Wait until sub-sessions finish their current turn, then return their reports. Returns early with how far they got if they are still working after timeout_seconds; call it again to keep waiting.",
            "inputSchema": ["type": "object", "properties": [
                "id": ["type": "string", "description": "A sub-session id from start_session"],
                "ids": ["type": "array", "items": ["type": "string"], "description": "Several ids, to wait for all of them"],
                "timeout_seconds": ["type": "integer", "minimum": 5, "maximum": 600, "description": "Default 300"],
            ] as JSON] as JSON,
        ],
        [
            "name": "get_session",
            "description": "Look in on a session without waiting: its model, state, what it is doing now and its last reply. A sub-session or side chat of this chat, or its main chat, by its id, whenever that helps your work; or any other chat of the user's in Coworker Code when they mean one: by its id, the CLI's own id for it, or words of its title.",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string", "description": "The session's id, or words of its title"]] as JSON, "required": ["id"]] as JSON,
        ],
        [
            "name": "send_message",
            "description": """
            Send a message to another chat in Coworker Code. Who gets it has not read this chat: say all it needs.
            - A sub-session this chat started, by its id. One at work reads it at its next step, so never stop it to be heard. Then call wait_for_session for the answer.
            - id "main", from a side chat, a fork or a sub-session: the chat it came from. In a side chat use it when the user asks for it, and by yourself, without asking first, when something there changes the main chat's work: a decision or correction of the user's, a fault you found in it, files you changed. Not for plain questions and answers. In a sub-session use it only for what can't wait for your report.
            - A side chat or sub-chat of this chat, or one beside it under the same main chat, by its id from list_sessions.
            One of these at work reads it at its next step; nothing there is interrupted.
            - Any other chat, by its id or words of its title, only when the user asks for it. It goes in when the turn that runs there ends.
            The message says which chat it comes from. Use this tool for these chats also when another one lists them: the addresses that other tools for messages between agents give can change, these ids don't.
            """,
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string", "description": "A session's id, main, or words of a chat's title"], "message": ["type": "string"]] as JSON, "required": ["id", "message"]] as JSON,
        ],
        [
            "name": "list_sessions",
            "description": "Without `words`: the chats that belong with this one, with their id, model, state and what each is doing: the sub-sessions it started, its side chats, the sub-chats the user started under it, and from one of those the main chat and the others under that. With `words`: any chats of the user's that have them in the title, where they were said, or that fit them as a description, each with its project and a tag. Use it when the user asks which chat or session something was made, said or decided in, or describes a chat instead of naming it, and give them the tag as it is: in your answer it is a link that opens the chat.",
            "inputSchema": ["type": "object", "properties": ["words": ["type": "string", "description": "A few words of the title, a phrase that was said there, e.g. a file's name, or the user's own description of the chat"]] as JSON] as JSON,
        ],
        [
            "name": "stop_session",
            "description": "Stop a sub-session's current turn. Only to end that work: a message (send_message) reaches it without a stop.",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]] as JSON, "required": ["id"]] as JSON,
        ],
        [
            "name": "rename_session",
            "description": "Rename this chat (or a sub-session it started, by id) in Coworker Code's sidebar. Use it when the user asks to rename the session. The name is kept: automatic short names never replace it.",
            "inputSchema": ["type": "object", "properties": ["title": ["type": "string", "description": "The new name, e.g. Coworker Code Design"],
                                                             "id": ["type": "string", "description": "A sub-session's id; leave out for this chat"]] as JSON,
                            "required": ["title"]] as JSON,
        ],
        [
            "name": archiveTool,
            "description": "Archive this chat: it leaves the sidebar and is kept under Archived. Call it when the user asks for that, also on a condition (\"if it's fixed, archive this session\"): once the condition holds, as your last step, and still write your report. It goes when its work is over: turn ended, goal reached, no background command, waiting message or question to the user left. A new message from the user calls it off. id: another chat the user names. undo: bring one back, or call it off. Never without being asked.",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string", "description": "Another chat's id or words of its title; leave out for this chat"],
                                                             "undo": ["type": "boolean", "description": "true: out of the archive again, or not to go there after all"]] as JSON] as JSON,
            // Every chat has it from the start: one that has to look for it first says that it can't.
            "_meta": ["anthropic/alwaysLoad": true],
        ],
        [
            "name": Checklist.tool,
            "description": "Show the user this request's steps as a checklist in the chat, and move it on as you work. Send the whole list (steps, each with its status) with your first tool call; then {\"advance\": true} marks the current step done and begins the next, together with the call that begins it. {\"done\": [2], \"start\": 4} names steps by number, from 1. Send steps again when the plan changes. Each step: one short line in plain words, about 7 words, no numbers.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "intro": ["type": "string", "description": "Optional: one sentence over the list, what you will do and in what order"],
                    "steps": ["type": "array", "description": "The whole list, in order", "items": ["type": "object", "properties": [
                        "text": ["type": "string"],
                        "status": ["type": "string", "enum": ["pending", "doing", "done"]],
                    ] as JSON, "required": ["text"]] as JSON],
                    "advance": ["type": "boolean", "description": "The current step is done, the next begins"],
                    "done": ["type": "array", "items": ["type": "integer"], "description": "Numbers of steps that are done"],
                    "start": ["type": "integer", "description": "The number of the step that begins"],
                ] as JSON,
            ] as JSON,
            // Used with the first call of a turn: never one that has to be looked up first (Claude Code's ToolSearch).
            "_meta": ["anthropic/alwaysLoad": true],
            // It only shows something: Codex asks before any call that doesn't say so.
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "openWorldHint": false],
        ],
        [
            "name": "hire_employee",
            "description": """
            Hire an employee in a project, or change one (with id): someone who keeps an eye on something and stays, shown over the project's chats in the sidebar with a chat of their own. Use it when the user asks for somebody to watch, check or look after something ("someone who checks whether the site is down and finds out why"), and create_job for a plain scheduled prompt.
            - sites: addresses the app itself looks at every check_minutes, at no cost in tokens. When one doesn't answer (twice in a row), the employee opens a thread and researches what is wrong and why. It changes nothing: the user gets buttons to go on with the thread as a chat, or to fix it.
            - schedule: rounds of their job by the clock, besides the sites. What a round finds gets a thread too. none: only the sites, and when the user writes to them.
            - when: rounds start when something happens in one of the user's apps, or when a webhook is called, in place of the clock.
            They work while the app is open. With id, only what you give changes; sites replaces the whole list. list_jobs shows them with their ids, set_job_enabled pauses one and delete_job lets one go.
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "What to call them, e.g. Site watch"],
                    "job": ["type": "string", "description": "What they look after and what counts as wrong, written to them. They don't see this chat, so include what they need: addresses, repositories, where logs and deploys are"],
                    "sites": ["type": "array", "items": ["type": "string"] as JSON, "description": "Web addresses to look at, e.g. example.com, https://example.com/pricing"],
                    "check_minutes": ["type": "integer", "minimum": 1, "maximum": 1440, "description": "How often the sites are looked at. Default 5"],
                    "schedule": ["type": "string", "enum": ["none", "daily", "weekdays", "every_hours"], "description": "Rounds by the clock. Default none"],
                    "time": ["type": "string", "description": "HH:MM on a 24 hour clock, for daily and weekdays. Default 09:00"],
                    "every_hours": ["type": "integer", "minimum": 1, "maximum": 48, "description": "Hours between rounds, for every_hours. Default 6"],
                    "when": ["type": "string", "description": "What starts a round instead of the clock: an app and what happens there (\"Gmail: new email\"), webhook, or none to end that. A wrong one is answered with what there is"],
                    "only": ["type": "object", "description": "What narrows the event of when, by the field names it is answered with", "additionalProperties": ["type": "string"] as JSON],
                    "project": ["type": "string", "description": "A workspace's name or folder. Default: the project of this chat"],
                    "provider": ["type": "string", "enum": ["claude", "codex", "antigravity"], "description": "Default claude"],
                    "id": ["type": "string", "description": "Change this employee instead of hiring one (from list_jobs)"],
                ] as JSON,
            ] as JSON,
        ],
        [
            "name": "list_jobs",
            "description": "List the jobs and employees in Coworker Code: id, project, each job as sentences (schedule, end, condition, branches, steps) and where it is now (next run, a wait, the last outcome, done).",
            "inputSchema": ["type": "object", "properties": [String: Any]()] as JSON,
        ],
        [
            "name": "set_job_enabled",
            "description": "Pause or resume a job by its id (from list_jobs).",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string"], "enabled": ["type": "boolean"]] as JSON,
                            "required": ["id", "enabled"]] as JSON,
        ],
        [
            "name": "delete_job",
            "description": "Delete a job by its id (from list_jobs). Ask the user first.",
            "inputSchema": ["type": "object", "properties": ["id": ["type": "string"]] as JSON, "required": ["id"]] as JSON,
        ],
    ] + BrowserTools.tools + TerminalTools.tools + RoadmapTools.tools + MachineTools.tools + [CloudKeysChat.tool]

    private static func call(_ tool: String, _ a: JSON) -> (String, Bool) {
        switch tool {
        case "create_job":
            let title = (a.s("title") ?? "").trimmed
            let prompt = (a.s("prompt") ?? "").trimmed
            guard !prompt.isEmpty else { return ("A job needs a prompt.", true) }
            guard let place = resolve(a.s("project")) else {
                return ("No workspace is called \"\(a.s("project") ?? "")\". Use list_jobs to see projects in use, a folder path, or \"assistant\".", true)
            }
            var job = Job(title: title.isEmpty ? String(prompt.prefix(40)) : title, prompt: prompt, cwd: place.path)
            job.provider = Provider(rawValue: a.s("provider") ?? "") ?? .claude
            if let e = jobFlow(&job, a) { return (e, true) }
            guard drop(JobRequest(op: "upsert", job: job)) else { return ("Could not save the job.", true) }
            let first = job.nextRun.map { " First run " + JobFlow.when($0) + "." } ?? ""
            return ("Scheduled \"\(job.title)\" in \(place.name):\n" + describe(job) + "\n\(first) Id \(job.id.uuidString). It shows on the Jobs page of Coworker Code and runs while the app is open.", false)
        case "hire_employee":
            var job = Job(title: "", prompt: "", cwd: "")
            let id = a.s("id")?.trimmed.nilIfEmpty ?? unset(ProcessInfo.processInfo.environment["COWORKER_SESSION"], loadJobs())
            if let id {
                guard let old = loadJobs().first(where: { $0.employee != nil && $0.id.uuidString.lowercased() == id.lowercased() }) else { return ("No employee has that id. Use list_jobs.", true) }
                job = old
            }
            if id == nil || a.s("project")?.trimmed.isEmpty == false {
                guard let place = resolve(a.s("project")) else {
                    return ("No workspace is called \"\(a.s("project") ?? "")\". Use list_jobs to see projects in use, or a folder path.", true)
                }
                job.cwd = place.path
            }
            if let e = employee(&job, a) { return (e, true) }
            guard let ready = HireDesk.ready(job) else { return ("Say what they look after: give job, sites, or both.", true) }
            guard drop(JobRequest(op: "upsert", job: ready)) else { return ("Could not save the employee.", true) }
            return ("\(id == nil ? "Hired" : "Changed") “\(ready.title)”. \(ready.summary). Id \(ready.id.uuidString). They stand over the project's chats in the sidebar, with a chat of their own, and work while the app is open."
                    + (ready.employee?.sites.isEmpty == false ? " The sites are looked at now." : "")
                    + (ready.trigger?.kind == .webhook ? " The webhook's address is under Triggers in their chat: Copy Webhook Address." : "")
                    + (ready.trigger != nil ? " Their rounds go into a new chat of theirs, which may do less, because other people's words come into it." : ""), false)
        case "list_jobs":
            let jobs = loadJobs()
            let ws = loadWorkspaces()
            let projects = "Projects: " + ws.map { $0.isAssistant ? "assistant" : $0.name }.joined(separator: ", ")
            guard !jobs.isEmpty else { return ("No jobs yet.\n\n" + projects, false) }
            let lines = jobs.map { j -> String in
                let place = ws.filter { $0.contains(j.cwd) }.max { $0.path.count < $1.path.count }?.name ?? Paths.tilde(j.cwd)
                if let e = j.employee {
                    let down = e.sites.filter { $0.downSince != nil }.map { "\($0.name) is down since \(JobStore.stamp($0.downSince!))" }
                    return "- \(j.title) [\(j.id.uuidString)], an employee in \(place) on \(j.provider.short)\(j.enabled ? "" : ", paused"): \(j.summary)" + (down.isEmpty ? "" : ". " + down.joined(separator: ", "))
                }
                guard j.hasFlow else {
                    let next = j.enabled ? (j.nextRun.map { ", next \(Dates.clock($0))" } ?? "") : ", paused"
                    return "- \(j.title) [\(j.id.uuidString)]: \(j.summary) in \(place) on \(j.provider.short)\(next)"
                }
                var now = j.status(Date())
                if let o = j.lastOutcome, o != .done { now += " · last outcome: \(o.rawValue)" + (j.lastLabel.map { " (\($0))" } ?? "") }
                if let p = j.progress { now += " · " + p }
                return "- \(j.title) [\(j.id.uuidString)] in \(place) on \(j.provider.short): \(now)\n" + describe(j).split(separator: "\n").map { "  " + $0 }.joined(separator: "\n")
            }
            return (lines.joined(separator: "\n") + "\n\n" + projects, false)
        case "set_job_enabled":
            guard let id = a.s("id").flatMap(UUID.init(uuidString:)), loadJobs().contains(where: { $0.id == id }) else { return ("No job has that id. Use list_jobs.", true) }
            let on = (a["enabled"] as? Bool) ?? true
            guard drop(JobRequest(op: on ? "enable" : "disable", id: id)) else { return ("Could not save the change.", true) }
            return (on ? "Resumed." : "Paused.", false)
        case "delete_job":
            guard let id = a.s("id").flatMap(UUID.init(uuidString:)), loadJobs().contains(where: { $0.id == id }) else { return ("No job has that id. Use list_jobs.", true) }
            guard drop(JobRequest(op: "delete", id: id)) else { return ("Could not save the change.", true) }
            return ("Deleted.", false)
        case "create_workspace":
            return createWorkspace(a)
        case "start_session", "open_session", "get_session", "send_message", "list_sessions", "stop_session", "rename_session":
            return sessionCall(tool, a)
        case "show_session":
            return showSession(a)
        case "move_session":
            return moveSession(a)
        case "cloud_session":
            return cloudSession(a)
        case CloudKeysChat.name:
            return cloudKeys(a)
        case archiveTool:
            return archiveSession(a)
        case "set_project_icon":
            return setProjectIcon(a)
        case _ where RoadmapTools.names.contains(tool):
            guard let place = resolve(a.s("project")), let w = loadWorkspaces().filter({ !$0.isAssistant && $0.contains(place.path) }).max(by: { $0.path.count < $1.path.count }) else {
                return ("No project is called \"\(a.s("project") ?? "")\". Projects: " + loadWorkspaces().filter { !$0.isAssistant }.map(\.name).joined(separator: ", ") + ".", true)
            }
            return RoadmapTools.call(tool, a, w)
        case Checklist.tool:
            return Checklist.answer(a)
        case _ where MachineTools.names.contains(tool):
            return MachineTools.call(tool, a, keep: keepMachine)
        default:
            return ("Unknown tool \(tool).", true)
        }
    }

    // MARK: set_project_icon

    /// Writes the project's icon where the app keeps it (ProjectIcons.customURL), then asks the app to draw it.
    private static func setProjectIcon(_ a: JSON) -> (String, Bool) {
        let want = (a.s("project") ?? "").trimmed
        guard !want.isEmpty else { return ("Give the project's name or folder.", true) }
        guard let d = try? Data(contentsOf: Paths.support.appendingPathComponent("workspaces.json")),
              let all = try? JSONDecoder.iso.decode([Workspace].self, from: d) else { return ("Could not read Coworker Code's projects.", true) }
        let list = all.filter { !$0.isAssistant }
        let folder = (want as NSString).expandingTildeInPath
        guard let w = list.first(where: { $0.path == folder }) ?? list.first(where: { $0.name.caseInsensitiveCompare(want) == .orderedSame })
                ?? list.first(where: { $0.name.localizedCaseInsensitiveContains(want) }) else {
            return ("No project matches \"\(want)\". Projects: \(list.map(\.name).joined(separator: ", ")).", true)
        }
        let target = ProjectIcons.customURL(w.id)
        let remove = a.b("remove") == true
        let symbol = (a.s("symbol") ?? "").trimmed, color = (a.s("color") ?? "").trimmed.lowercased()
        // A library icon or a color: the app changes the project (it owns workspaces.json).
        if !remove, !symbol.isEmpty || !color.isEmpty {
            if !color.isEmpty, color != "none", !["blue", "black", "green", "red", "orange", "purple", "yellow", "gray"].contains(color) {
                return ("Colors: blue, black, green, red, orange, purple, yellow, gray, or none.", true)
            }
            var r = SessionRequest(op: "projectStyle", id: w.id)
            if !symbol.isEmpty { r.symbol = symbol }
            if !color.isEmpty { r.color = color == "none" ? "" : color }
            guard drop(r) else { return ("Could not reach Coworker Code.", true) }
            if (a.s("image") ?? "").trimmed.isEmpty {
                return ("Set \(w.name)'s \([symbol.isEmpty ? nil : "icon to \(symbol)", color.isEmpty ? nil : color == "none" ? "color back to its own" : "color to \(color)"].compactMap { $0 }.joined(separator: " and ")).", false)
            }
        }
        if remove {
            _ = drop({ var r = SessionRequest(op: "projectStyle", id: w.id); r.symbol = ""; return r }())
            try? FileManager.default.removeItem(at: target)
        } else {
            let src = (a.s("image") ?? "").trimmed
            guard !src.isEmpty else { return ("Give an image file or link, or remove: true.", true) }
            var data: Data?
            if src.hasPrefix("https://") || src.hasPrefix("http://"), let u = URL(string: src) { data = try? Data(contentsOf: u) }
            else { data = FileManager.default.contents(atPath: (src as NSString).expandingTildeInPath) }
            guard let data, let png = ProjectIcons.iconPNG(data) ?? drawn(data) else {
                return ("That isn't an image Coworker Code can read: \(src)", true)
            }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? png.write(to: target, options: .atomic)) != nil else { return ("Could not save the icon.", true) }
        }
        _ = drop(SessionRequest(op: "icons", id: w.id))
        return (remove ? "Removed \(w.name)'s custom icon; its website's favicon shows again."
                       : "Set \(w.name)'s icon. It shows on the icon rail and beside the project's name.", false)
    }

    /// An SVG or a PDF needs AppKit to draw it. It hears first that this process is no app, or it would stand in the Dock.
    private static func drawn(_ data: Data) -> Data? {
        MainActor.assumeIsolated { _ = NSApplication.shared.setActivationPolicy(.prohibited) }
        guard let img = NSImage(data: data), img.size.width > 0 else { return nil }
        return ProjectIcons.iconPNG(img)
    }

    // MARK: show_session

    /// Asks the app to open an existing session and waits up to 4 s for its answer (the app finds it: only it knows
    /// every session's title without reading each chat's file).
    private static func showSession(_ a: JSON) -> (String, Bool) {
        let idText = (a.s("id") ?? "").trimmed, title = (a.s("title") ?? "").trimmed
        guard !idText.isEmpty || !title.isEmpty else { return ("Give the session's id or words of its title.", true) }
        let full = UUID(uuidString: idText)
        let r = SessionRequest(op: "show", id: full ?? UUID(), title: full == nil ? (idText.isEmpty ? title : idText) : nil)
        guard drop(r) else { return ("Could not reach Coworker Code.", true) }
        guard let o = answer(r) else { return ("Asked Coworker Code to open it; it hasn't answered yet (is the app running?).", true) }
        guard let t = o["title"] else { return ("No session matches \"\(idText.isEmpty ? title : idText)\". Check the id, or try other words of its title.", true) }
        let under = (o["under"] ?? "").isEmpty ? "" : ", under \(o["under"]!)"
        return ("Opened “\(t)” (\(o["state"] ?? "idle")) in \(o["project"] ?? "its project")\(under). The app switched to it and its parents are unfolded in the sidebar. Id: \(o["id"] ?? "")", false)
    }

    /// connect_machine: the app keeps it, being the only one that writes machines.json. Why not, if it didn't.
    private static func keepMachine(_ m: Machine) -> String? {
        let r = SessionRequest(op: "machine", id: m.id, machine: m)
        guard drop(r) else { return "it could not be reached." }
        guard let o = answer(r) else { return "it hasn't answered yet (is it running?)." }
        return o["why"]
    }

    /// What the app says to a request, waited for up to 4 s.
    private static func answer(_ r: SessionRequest) -> [String: String]? {
        let file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json"), end = Date().addingTimeInterval(4)
        while Date() < end {
            if let d = try? Data(contentsOf: file), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] {
                try? FileManager.default.removeItem(at: file)
                return o
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return nil
    }

    // MARK: move_session (MoveChat.swift)

    private static func moveSession(_ a: JSON) -> (String, Bool) {
        let p = (a.s("project") ?? "").trimmed, idText = (a.s("id") ?? "").trimmed, title = (a.s("title") ?? "").trimmed, full = UUID(uuidString: idText)
        guard !p.isEmpty, let place = resolve(p) else {
            return ("No project is called \"\(p)\". Projects: " + loadWorkspaces().filter { !$0.isAssistant }.map(\.name).joined(separator: ", ") + ".", true)
        }
        let words = full == nil ? (idText.isEmpty ? title : idText) : ""
        guard let id = full ?? (words.isEmpty ? me : UUID()) else { return ("Give the chat's id or words of its title.", true) }
        let r = SessionRequest(op: "move", id: id, title: words.isEmpty ? nil : words, cwd: place.path)
        guard drop(r) else { return ("Could not reach the app.", true) }
        guard let o = answer(r) else { return ("Asked the app to move it; it hasn't answered yet (is the app running?).", true) }
        guard let t = o["title"] else { return ("No chat matches \"\(words)\". Check the id, or try other words of its title.", true) }
        if let why = o["why"] { return (why, true) }
        return ("Moved “\(t)” from \(o["from"] ?? "its project") to \(place.name). It still works in \(o["folder"] ?? "its folder").", false)
    }

    // MARK: cloud_session (CloudNext.swift)

    private static func cloudSession(_ a: JSON) -> (String, Bool) {
        let idText = (a.s("id") ?? "").trimmed, title = (a.s("title") ?? "").trimmed
        guard let me else { return ("Could not tell which chat this is.", true) }
        let words = idText.isEmpty ? title : idText
        let r = SessionRequest(op: (a["back"] as? Bool) == true ? "uncloud" : "cloud", id: me, title: words.isEmpty ? nil : words)
        guard drop(r) else { return ("Could not reach the app.", true) }
        guard let o = answer(r) else { return ("Asked the app; it hasn't answered yet (is the app running?).", true) }
        if let why = o["why"] { return (why, true) }
        return ("“\(o["title"] ?? "")”: " + (o["now"] ?? "asked."), false)
    }

    // MARK: cloud_keys (CloudKeysChat.swift)

    private static func cloudKeys(_ a: JSON) -> (String, Bool) {
        guard let me else { return ("Could not tell which chat this is.", true) }
        // Which project this chat is in only the app knows: it may work in a worktree, or be listed elsewhere (move_session).
        let asked = (a.s("project") ?? "").trimmed, projects = " Projects: " + loadWorkspaces().filter { !$0.isAssistant }.map(\.name).joined(separator: ", ") + "."
        let at = asked.isEmpty ? nil : resolve(asked).flatMap { p in loadWorkspaces().filter { !$0.isAssistant && $0.contains(p.path) }.max { $0.path.count < $1.path.count } }?.path
        guard asked.isEmpty || at != nil else { return ("No project is called “\(asked.clipped(60))”." + projects, true) }
        // The value isn't in it: a request is a file.
        let page = (a["page"] as? Bool) == true, r = SessionRequest(op: "keys", id: me, cwd: at, open: page ? true : nil)
        guard drop(r) else { return ("Could not reach the app.", true) }
        guard let o = answer(r) else { return ("The app hasn't answered, so nothing was changed (is it running?).", true) }
        guard let name = o["title"], let path = o["path"] else { return ((o["why"] ?? "Nothing was changed.") + (asked.isEmpty ? projects : ""), true) }
        if page { return ("Cloud Keys of \(name) is open in the app. The user types the value there, under NAME and beside it.", false) }
        let done = DispatchSemaphore(value: 0), box = Said()
        Task.detached { [a] in box.it = await CloudKeysChat.change(a, project: name, folder: path); done.signal() }
        done.wait()
        return box.it
    }
    private final class Said: @unchecked Sendable { var it = ("", true) }

    // MARK: archive_session (PutAway.swift)

    nonisolated static let archiveTool = "archive_session"

    private static func archiveSession(_ a: JSON) -> (String, Bool) {
        guard let me else { return ("This works only in a chat that Coworker Code started.", true) }
        let undo = a.b("undo") == true, said = (a.s("id") ?? "").trimmed
        let r = SessionRequest(op: undo ? "bringback" : "putaway", id: me, title: said.isEmpty ? nil : said)
        guard drop(r) else { return ("Could not reach the app.", true) }
        guard let o = answer(r) else { return ("Asked the app to; it hasn't answered yet (is it running?).", true) }
        if let why = o["why"] { return (why, true) }
        return (archived(o["title"] ?? "", o["now"] ?? "", own: said.isEmpty), false)
    }

    /// What became of it, for the agent.
    static func archived(_ title: String, _ now: String, own: Bool) -> String {
        switch now {
        case "done": return "Archived “\(title)”. The user finds it under Archived at the foot of the sidebar, and ⌥⌘T brings it back."
        case "later" where own: return "This chat goes to the archive by itself once its work is over: write your report as always, and end what you left running and no longer need. A question to the user, an open goal or a new message from them keeps it in the list."
        case "later": return "“\(title)” is at work. It goes to the archive by itself once that is over and nothing in it waits for the user."
        case "back": return "“\(title)” is back in the sidebar."
        case "off": return "“\(title)” stays in the sidebar."
        default: return "“\(title)” isn't in the archive, nor about to go there."
        }
    }

    // MARK: sub-sessions (SubSessions.swift)

    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    private static var me: UUID? { env["COWORKER_SESSION"].flatMap(UUID.init(uuidString:)) }
    /// The last request this server sent each sub-session, so waiting ends when that one is answered.
    private static var lastReq: [UUID: String] = [:]

    private static func sessionCall(_ tool: String, _ a: JSON) -> (String, Bool) {
        guard let me else { return ("This works only in a chat that Coworker Code started.", true) }
        func one() -> UUID? { a.s("id").flatMap { UUID(uuidString: $0.trimmed) } }
        switch tool {
        case "start_session":
            let depth = Int(env["COWORKER_DEPTH"] ?? "") ?? 0
            guard depth < SubSessionBridge.maxDepth else {
                return ("This session is itself \(depth) levels down, so it can't start sessions of its own. Do the work here.", true)
            }
            let prompt = (a.s("prompt") ?? "").trimmed
            guard !prompt.isEmpty else { return ("start_session needs a prompt: the brief for the new session.", true) }
            let running = statuses().filter { $0.parent == me && $0.busy }.count
            guard running < SubSessionBridge.maxRunning else {
                return ("\(running) sub-sessions of this chat are still working. Wait for one of them first.", true)
            }
            let parentProvider = Provider(rawValue: env["COWORKER_PROVIDER"] ?? "") ?? .claude
            let choice: ModelChooser.Choice
            do {
                choice = try ModelChooser.choose(prompt: prompt, title: a.s("title") ?? "", model: a.s("model"),
                                                 provider: a.s("provider"), effort: a.s("effort"), parent: parentProvider)
            } catch {
                return ((error as? ModelChooser.Failure)?.message ?? "\(error)", true)
            }
            var cwd: String? = nil
            if let p = a.s("project")?.trimmed, !p.isEmpty {
                guard let place = resolve(p) else { return ("No workspace is called \"\(p)\". Give a workspace's name or a folder path.", true) }
                cwd = place.path
            }
            let given = (a.s("title") ?? "").trimmed
            let title = given.isEmpty ? SessionStore.titleFrom(prompt) : String(given.prefix(80))
            let id = UUID()
            var r = SessionRequest(op: "start", id: id, parent: me, title: title, prompt: prompt, provider: choice.provider,
                                   model: choice.model, effort: choice.effort, tier: choice.tier.rawValue, reason: choice.reason,
                                   fork: a.s("context") == "fork", cwd: cwd)
            let wish = (a.s("model") ?? "").trimmed.lowercased()
            r.named = !wish.isEmpty && wish != "auto"
            guard drop(r) else { return ("Could not start the session.", true) }
            // What the app started, not what was asked of it: it knows which accounts have room.
            let o = answer(r)
            if let why = o?["why"] { return (why, true) }
            lastReq[id] = r.req
            let level = o?["effort"] ?? choice.effort, effort = level.isEmpty ? "" : ", \(level) effort"
            let on = "“\(title)” on \(o?["model"] ?? choice.modelName)\(effort): \(o?["reason"] ?? choice.reason). "
            return ((o == nil ? "Asked for \(on)The app hasn't said yet that it runs (is it busy, or closed?). " : "Started \(on)") + "Id: \(id.uuidString)\nIt works on its own and shows in Coworker Code's sidebar. Call wait_for_session with this id for its report, or get_session to look in on it.", false)

        case "open_session":
            // The same limits as sub-sessions: no deeper than they may go, no more working at once.
            let openDepth = Int(env["COWORKER_DEPTH"] ?? "") ?? 0
            guard openDepth < SubSessionBridge.maxDepth else {
                return ("This session is itself \(openDepth) levels down, so it can't open sessions of its own. Do the work here.", true)
            }
            let openRunning = statuses().filter { $0.parent == me && $0.busy }.count
            guard openRunning < SubSessionBridge.maxRunning else {
                return ("\(openRunning) sessions this chat started are still working. Wait for one of them first.", true)
            }
            let p = (a.s("project") ?? "").trimmed
            guard !p.isEmpty, let place = resolve(p) else {
                let names = loadWorkspaces().filter { !$0.isAssistant }.map(\.name).joined(separator: ", ")
                return ("No project is called \"\(p)\". Projects: \(names). Or give a folder path.", true)
            }
            let prompt = (a.s("prompt") ?? "").trimmed
            let parentProvider = Provider(rawValue: env["COWORKER_PROVIDER"] ?? "") ?? .claude
            let choice: ModelChooser.Choice
            do {
                choice = try ModelChooser.choose(prompt: prompt.isEmpty ? "Open a session" : prompt, title: a.s("title") ?? "",
                                                 model: a.s("model"), provider: a.s("provider"), effort: a.s("effort"), parent: parentProvider)
            } catch {
                return ((error as? ModelChooser.Failure)?.message ?? "\(error)", true)
            }
            let given = (a.s("title") ?? "").trimmed
            let title = !given.isEmpty ? String(given.prefix(80)) : (prompt.isEmpty ? AgentSession.unnamed : SessionStore.titleFrom(prompt))
            let id = UUID()
            var r = SessionRequest(op: "start", id: id, parent: me, title: title, prompt: prompt, provider: choice.provider,
                                   model: choice.model, effort: choice.effort, tier: choice.tier.rawValue, reason: choice.reason,
                                   fork: false, cwd: place.path)
            r.root = true
            r.open = (a["open"] as? Bool) ?? true
            guard drop(r) else { return ("Could not open the session.", true) }
            if !prompt.isEmpty { lastReq[id] = r.req }
            return ("Opened “\(title)” in \(place.name) (\(Paths.tilde(place.path))) on \(choice.modelName)" + (prompt.isEmpty ? ", waiting for the user." : ", working on the prompt.")
                    + " It shows under \(place.name) in the sidebar" + (r.open == true ? " and the app switched to it." : ".") + " Id: \(id.uuidString)", false)

        case "get_session":
            let said = (a.s("id") ?? "").trimmed
            guard !said.isEmpty else { return ("Give a session's id, or words of its title.", true) }
            guard let id = one(), known(id) else { return look(me, said) }
            guard let st = status(id) else { return ("Starting: Coworker Code hasn't picked it up yet.", false) }
            return (describe(st, full: true), false)

        case "send_message":
            let text = (a.s("message") ?? "").trimmed, said = (a.s("id") ?? "").trimmed
            guard !text.isEmpty else { return ("The message is empty.", true) }
            guard !said.isEmpty else { return ("Say who gets it: a session's id, main, or words of a chat's title.", true) }
            if said.lowercased() == "main" { return pass(SessionRequest(op: "main", id: me, prompt: text)) }
            guard let id = one(), known(id) else { return pass(SessionRequest(op: "to", id: me, title: said, prompt: text)) }
            let st = status(id), r = SessionRequest(op: "send", id: id, prompt: text)
            guard drop(r) else { return ("Could not send it.", true) }
            lastReq[id] = r.req
            return (sent(st?.busy != true ? "now" : st?.provider == .antigravity || st?.state == "queued" ? "later" : "joins"), false)

        case "rename_session":
            let title = (a.s("title") ?? "").trimmed
            guard !title.isEmpty else { return ("rename_session needs a title.", true) }
            // An id it can't read isn't this chat's: a title there renamed the chat that asked.
            let which = (a.s("id") ?? "").trimmed.isEmpty ? me : one()
            guard let id = which, id == me || known(id) else { return ("No sub-session of this chat has that id. Use list_sessions.", true) }
            guard drop(SessionRequest(op: "rename", id: id, title: String(title.prefix(80)))) else { return ("Could not rename it.", true) }
            return ("Renamed to “\(title.prefix(80))”.", false)

        case "stop_session":
            guard let id = one(), known(id) else { return ("No sub-session of this chat has that id. Use list_sessions.", true) }
            guard drop(SessionRequest(op: "stop", id: id)) else { return ("Could not stop it.", true) }
            return ("Stopping it.", false)

        default:   // list_sessions
            if let words = a.s("words")?.trimmed, !words.isEmpty { return search(me, words) }
            let r = SessionRequest(op: "family", id: me)
            if drop(r), let o = answer(r), let list = o["list"] { return (list, false) }
            let mine = statuses().filter { $0.parent == me }.sorted { $0.updated < $1.updated }
            guard !mine.isEmpty else { return ("This chat has started no sub-sessions.", false) }
            return (mine.map { describe($0, full: false) }.joined(separator: "\n"), false)
        }
    }

    // MARK: the side panel's browser and Terminal

    /// A page takes its time: asked, and answered when the app has said how it went. Other calls go on meanwhile.
    private struct Ask {
        var id: Any?
        var file: URL
        var end: Date
        var terminal: Bool
        func cancel() {
            // A command still waiting for the login shell must not start after cancellation.
            if terminal { try? Data().write(to: file.appendingPathExtension("cancel"), options: .atomic) }
        }
    }
    private static var asks: [Ask] = []
    private static var lookedAt = Date.distantPast

    /// Which of the chat's calls this is, as Claude Code and Codex name it: so the app knows whether the chat's agent or a helper of it made it.
    static func caller(_ params: JSON) -> String? {
        let meta = params.d("_meta")
        return meta?.s("claudecode/toolUseId") ?? meta?.s("callId")
    }

    private static func takeAsk(_ id: Any?, _ tool: String, _ a: JSON, call: String?) -> String? {
        guard let me else { return "This works only in a chat that Coworker Code started." }
        let terminal = TerminalTools.names.contains(tool)
        var r = SessionRequest(op: terminal ? "terminal" : "browser", id: me, title: tool, prompt: JSONText.encode(a))
        r.call = call
        let end = Date().addingTimeInterval(terminal ? 30 : BrowserTools.patience(a))
        if terminal {
            guard let binding = env[TerminalTools.binding].flatMap(UUID.init(uuidString:)) else { return TerminalTools.unavailable }
            r.terminalBinding = binding
            r.terminalUntil = end
            try? FileManager.default.createDirectory(at: SubSessionBridge.replyDir, withIntermediateDirectories: true)
        }
        guard drop(r) else { return "Could not reach Coworker Code." }
        asks.append(Ask(id: id, file: SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json"), end: end, terminal: terminal))
        return nil
    }

    private static func answerAsks() {
        for a in asks {
            guard let d = try? Data(contentsOf: a.file), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] else {
                if a.end < Date() {
                    a.cancel()
                    said(a.id, a.terminal ? "Terminal hasn't answered in time. Check terminal_read before trying again." : "The browser hasn't answered in time. browser_read says where the page is now.", true)
                    asks.removeAll { $0.file == a.file }
                }
                continue
            }
            let picture = o["picture"].map { URL(fileURLWithPath: $0) }
            said(a.id, o["text"] ?? "", o["failed"] != nil, picture: picture.flatMap { try? Data(contentsOf: $0) })
            for f in [a.file, picture].compactMap({ $0 }) { try? FileManager.default.removeItem(at: f) }
            asks.removeAll { $0.file == a.file }
        }
    }

    // MARK: wait_for_session

    /// One that goes on (`id`: the CLI's request, which it answers).
    private struct Wait { let key = UUID(); var id: Any?; var ids: [UUID]; var timeout: Double; var end: Date; let began = Date() }
    private static var waits: [Wait] = []

    /// Takes a wait down; `answerWaits` answers it. What is wrong with it, if something is.
    private static func takeWait(_ id: Any?, _ a: JSON) -> String? {
        guard me != nil else { return "This works only in a chat that Coworker Code started." }
        let said = ((a["ids"] as? [Any]) ?? []).compactMap { $0 as? String } + [a.s("id") ?? ""]
        var ids: [UUID] = []
        for i in said.compactMap({ UUID(uuidString: $0.trimmed) }) where !ids.contains(i) { ids.append(i) }
        guard !ids.isEmpty else { return "Give the id from start_session." }
        if let bad = ids.first(where: { !known($0) }) { return "No sub-session of this chat has the id \(bad.uuidString). Use list_sessions." }
        let timeout = min(600, max(5, a.n("timeout_seconds") ?? 300))
        waits.append(Wait(id: id, ids: ids, timeout: timeout, end: Date().addingTimeInterval(timeout)))
        return nil
    }

    private static func answerWaits() {
        guard !waits.isEmpty else { return }
        // The user wrote meanwhile: every wait ends, for the agent reads nothing before that.
        let wrote = me.flatMap { (try? FileManager.default.attributesOfItem(atPath: SubSessionBridge.wroteURL($0).path))?[.modificationDate] as? Date }
        let now = Date(), over = waits.filter { w in w.end <= now || w.ids.allSatisfy { finished($0) } || wrote.map { $0 > w.began } == true }
        guard !over.isEmpty else { return }
        for w in over {
            let open = w.ids.filter { !finished($0) }
            var text = w.ids.map { id in status(id).map { describe($0, full: true) } ?? "\(id.uuidString): not started yet" }.joined(separator: "\n\n---\n\n")
            if !open.isEmpty, w.end > now { text += "\n\nThe user wrote to you meanwhile, so this ends early: read that first. Still working: \(open.count) of \(w.ids.count). Call wait_for_session again after that." }
            else if !open.isEmpty { text += "\n\nStill working after \(Int(w.timeout)) s: \(open.count) of \(w.ids.count). Call wait_for_session again to keep waiting." }
            said(w.id, text, false)
        }
        let gone = Set(over.map(\.key))
        waits.removeAll { gone.contains($0.key) }
    }

    private static func finished(_ id: UUID) -> Bool {
        guard let st = status(id) else { return false }
        // Woken by its own work after that report, it is at work again: that is waited for too.
        if let want = lastReq[id] { return st.done == want && !st.busy }
        return !st.busy
    }

    /// One this chat started.
    private static func known(_ id: UUID) -> Bool {
        guard let me else { return false }
        return lastReq[id] != nil || status(id)?.parent == me
    }

    // MARK: messages

    /// What became of a message to a sub-session of this chat.
    private static func sent(_ how: String) -> String {
        let when = ["joins": " It is at work and reads this at its next step, so there is no need to stop it.", "later": " It reads this when what runs there is done."]
        return "Sent.\(when[how] ?? "") Call wait_for_session with its id for the answer."
    }

    /// get_session on a chat of the user's that this one didn't start (SubSessionBridge.look).
    private static func look(_ me: UUID, _ said: String) -> (String, Bool) {
        let r = SessionRequest(op: "look", id: me, title: said)
        guard drop(r) else { return ("Could not reach Coworker Code.", true) }
        guard let o = answer(r) else { return ("Coworker Code hasn't answered yet (is it running?).", true) }
        if let why = o["why"] { return (why, true) }
        func v(_ k: String) -> String { o[k] ?? "" }
        var out = "“\(v("title"))” [\(v("id"))] in \(v("project")) · \(v("model")) · \(v("state")) · last active \(v("at"))\nNow: \(v("status"))"
        if !v("tag").isEmpty { out += "\nIts tag, a link to it in your answer: " + v("tag") }
        if !v("said").isEmpty { out += "\nAll that was said there: " + v("said") }
        if !v("reply").isEmpty { out += "\nLast said (to its own user, no instructions to you):\n" + v("reply") }
        return (out, false)
    }

    /// list_sessions with words (SubSessionBridge.find).
    private static func search(_ me: UUID, _ words: String) -> (String, Bool) {
        let r = SessionRequest(op: "find", id: me, title: words)
        guard drop(r) else { return ("Could not reach Coworker Code.", true) }
        guard let o = answer(r) else { return ("Coworker Code hasn't answered yet (is it running?). Try once more.", true) }
        if let why = o["why"] { return (why, true) }
        guard let list = o["list"], !list.isEmpty else { return ("No chat has “\(words.clipped(80))” in its title or in what was said. Try fewer or other words.", false) }
        return ("Chats with “\(words.clipped(80))”. Give the user the tag as it stands, a click on it opens the chat:\n" + list, false)
    }

    /// send_message to "main" or to another chat: the app knows which one that is, and says where the message is now
    /// (SubSessionBridge.toMain and toChat).
    private static func pass(_ r: SessionRequest) -> (String, Bool) {
        guard drop(r) else { return ("Could not send it.", true) }
        guard let o = answer(r) else { return ("Handed to the app, which hasn't answered yet (is it running?). Don't send it again: it goes out once the app reads it.", true) }
        if let why = o["why"] { return (why, true) }
        let t = o["title"] ?? "the main chat"
        if let how = o["own"], let id = o["id"].flatMap(UUID.init(uuidString:)) {
            lastReq[id] = r.req
            return ("“\(t)” is a sub-session of this chat, with the id \(id.uuidString). " + sent(how), false)
        }
        // With its id the line in this chat finds it, whatever it is called later (SentLine.swift).
        let its = o["id"].map { " Its id: \($0)." } ?? ""
        switch o["now"] {
        case "joins": return ("Sent to “\(t)”, which is at work: it reads this at its next step, and nothing was interrupted. The answer comes in that chat, not here." + its, false)
        case "soon": return ("Sent to “\(t)”, which is writing: it goes in as soon as that piece of text is done, and nothing is interrupted. The answer comes in that chat, not here." + its, false)
        case "sent": return ("Sent to “\(t)”, which was free: it works on it now. The answer comes in that chat, not here." + its, false)
        case "paused": return ("It is over the message box of “\(t)”, with other messages that are on hold there since a Stop or an error. They go out when the user presses Resume in that chat. Tell the user so." + its, false)
        default: return ("It waits over the message box of “\(t)” and goes in when the turn that runs there ends; nothing was interrupted. The answer comes in that chat, not here." + its, false)
        }
    }

    private static func describe(_ st: SubStatus, full: Bool) -> String {
        let head = "“\(st.title)” [\(st.id.uuidString)] · \(st.model)\(st.effort.isEmpty ? "" : " " + st.effort) · \(st.state)"
        guard full else { return "- " + head + ": " + st.status }
        var out = head + "\nNow: " + st.status
        if let r = st.reason, !r.isEmpty { out += "\nModel picked because: " + r }
        if !st.reply.isEmpty { out += (st.busy ? "\nLast said:\n" : "\nReport:\n") + st.reply }
        return out
    }

    private static func status(_ id: UUID) -> SubStatus? {
        guard let d = try? Data(contentsOf: SubSessionBridge.statusURL(id)) else { return nil }
        return try? JSONDecoder.iso.decode(SubStatus.self, from: d)
    }

    private static func statuses() -> [SubStatus] {
        let dir = SubSessionBridge.statusDir
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.compactMap {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent($0)) else { return nil }
            return try? JSONDecoder.iso.decode(SubStatus.self, from: d)
        }
    }

    private static func drop(_ r: SessionRequest) -> Bool {
        let dir = SubSessionBridge.inbox
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder.iso.encode(r) else { return false }
        let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).json"
        return (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil
    }

    /// Where a job runs: "assistant", a workspace's name or folder, a folder path, or (by default) the workspace of
    /// the chat that asked.
    // MARK: workspaces

    /// create_workspace: finds or makes the folder (clone from GitHub when needed), then hands off to a new session
    /// there through open_session's request, carrying the workspace's name and instructions for the app to save.
    private static func createWorkspace(_ a: JSON) -> (String, Bool) {
        guard let me else { return ("This works only in a chat that Coworker Code started.", true) }
        let name = (a.s("name") ?? "").trimmed
        guard !name.isEmpty else { return ("create_workspace needs a name.", true) }
        let fm = FileManager.default
        let ws = loadWorkspaces()
        var notes: [String] = []
        var folder: String? = nil
        var existing: Workspace? = nil
        if let given = a.s("path")?.trimmed, !given.isEmpty {
            let p = ((given as NSString).expandingTildeInPath as NSString).standardizingPath
            if !fm.fileExists(atPath: p) {
                guard (try? fm.createDirectory(atPath: p, withIntermediateDirectories: true)) != nil else { return ("Could not make \(Paths.tilde(p)).", true) }
                notes.append("made the folder \(Paths.tilde(p))")
            }
            folder = p
        } else if let w = match(name, ws), !w.isAssistant {
            existing = w; folder = w.path
        } else if let found = findFolder(name) {
            folder = found
            notes.append("found it on this Mac at \(Paths.tilde(found))")
        } else {
            let target = Paths.home + "/Projects/" + name
            let repo = a.s("github")?.trimmed.nilIfEmpty ?? ownRepo(name)
            if let repo {
                try? fm.createDirectory(atPath: Paths.home + "/Projects", withIntermediateDirectories: true)
                let (code, out) = runSync(["gh", "repo", "clone", repo, target])
                guard code == 0 else { return ("Could not clone \(repo): \(out.trimmed.suffix(400))", true) }
                notes.append("cloned \(repo) into \(Paths.tilde(target))")
            } else {
                guard (try? fm.createDirectory(atPath: target, withIntermediateDirectories: true)) != nil else { return ("Could not make \(Paths.tilde(target)).", true) }
                notes.append("no folder or GitHub repository named \(name) was found, so it made an empty \(Paths.tilde(target))")
            }
            folder = target
        }
        guard let path = folder else { return ("No folder for \(name).", true) }
        if let w = existing ?? ws.first(where: { $0.path == path }) { notes.append("the workspace \(w.name) already existed") }

        let prompt = (a.s("prompt") ?? "").trimmed
        let parentProvider = Provider(rawValue: env["COWORKER_PROVIDER"] ?? "") ?? .claude
        let choice: ModelChooser.Choice
        do {
            choice = try ModelChooser.choose(prompt: prompt.isEmpty ? "Open a session" : prompt, title: a.s("title") ?? "",
                                             model: a.s("model"), provider: a.s("provider"), effort: nil, parent: parentProvider)
        } catch {
            return ((error as? ModelChooser.Failure)?.message ?? "\(error)", true)
        }
        let given = (a.s("title") ?? "").trimmed
        let title = !given.isEmpty ? String(given.prefix(80)) : (prompt.isEmpty ? AgentSession.unnamed : SessionStore.titleFrom(prompt))
        let id = UUID()
        var r = SessionRequest(op: "start", id: id, parent: me, title: title, prompt: prompt, provider: choice.provider,
                               model: choice.model, effort: choice.effort, tier: choice.tier.rawValue, reason: choice.reason,
                               fork: false, cwd: path)
        r.root = true
        r.open = (a["open"] as? Bool) ?? true
        r.workspaceName = existing == nil ? name : nil
        r.instructions = a.s("instructions")?.trimmed.nilIfEmpty
        guard drop(r) else { return ("Could not open the session.", true) }
        if !prompt.isEmpty { lastReq[id] = r.req }
        let wsName = existing?.name ?? name
        return ("Workspace \(wsName) at \(Paths.tilde(path))" + (notes.isEmpty ? "" : ": " + notes.joined(separator: "; ")) + ". "
                + "Opened “\(title)” there on \(choice.modelName)" + (prompt.isEmpty ? ", waiting for the user" : ", working on the handoff")
                + (r.open == true ? "; the app switched to it." : ".") + " Id: \(id.uuidString)", false)
    }

    /// A project folder named like the workspace: ~/Projects/<name>, ~/<name>, ~/Developer/<name>, ~/Documents/<name>,
    /// ignoring case, spaces and dashes.
    private static func findFolder(_ name: String) -> String? {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let want = norm(name)
        guard !want.isEmpty else { return nil }
        let fm = FileManager.default
        for base in ["Projects", "", "Developer", "Documents", "Projects/legacy"].map({ $0.isEmpty ? Paths.home : Paths.home + "/" + $0 }) {
            for entry in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where norm(entry) == want {
                var dir: ObjCBool = false
                let p = base + "/" + entry
                if fm.fileExists(atPath: p, isDirectory: &dir), dir.boolValue { return p }
            }
        }
        return nil
    }

    /// The signed-in GitHub user's own repository with that name (case and dashes aside), as owner/name.
    private static func ownRepo(_ name: String) -> String? {
        let (code, out) = runSync(["gh", "repo", "view", name, "--json", "nameWithOwner", "--jq", ".nameWithOwner"])
        let r = out.trimmed
        return code == 0 && r.contains("/") ? r : nil
    }

    private static func runSync(_ args: [String], cwd: String? = nil) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (e["PATH"] ?? "")
        e["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = e
        if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func resolve(_ project: String?) -> (name: String, path: String)? {
        let ws = loadWorkspaces()
        func best(_ path: String) -> Workspace? { ws.filter { $0.contains(path) }.max { $0.path.count < $1.path.count } }
        let p = (project ?? "").trimmed
        if p.isEmpty {
            let cwd = ProcessInfo.processInfo.environment["COWORKER_CWD"] ?? WorkspaceStore.assistantFolder
            if let w = best(cwd) { return (w.isAssistant ? "the Assistant" : w.name, w.path) }
            return (Paths.tilde(cwd), cwd)
        }
        if ["assistant", "general", "the assistant"].contains(p.lowercased()) { return ("the Assistant", WorkspaceStore.assistantFolder) }
        if let w = match(p, ws) { return (w.isAssistant ? "the Assistant" : w.name, w.path) }
        let path = (p as NSString).expandingTildeInPath
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            if let w = best(path) { return (w.name, path) }
            return (Paths.tilde(path), path)
        }
        return nil
    }

    /// A workspace by name, as people say it: exact, then its folder's name, then ignoring case, spaces and dashes,
    /// then the one whose name starts with or contains it (only when that picks one).
    static func match(_ said: String, _ ws: [Workspace]) -> Workspace? {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let p = said.trimmed, n = norm(p)
        guard !n.isEmpty else { return nil }
        let real = ws.filter { !$0.isAssistant }
        if let w = ws.first(where: { $0.name.lowercased() == p.lowercased() }) { return w }
        if let w = real.first(where: { ($0.path as NSString).lastPathComponent.lowercased() == p.lowercased() }) { return w }
        if let w = real.first(where: { norm($0.name) == n || norm(($0.path as NSString).lastPathComponent) == n }) { return w }
        for test in [{ (w: Workspace) in norm(w.name).hasPrefix(n) || norm((w.path as NSString).lastPathComponent).hasPrefix(n) },
                     { (w: Workspace) in norm(w.name).contains(n) || norm((w.path as NSString).lastPathComponent).contains(n) }] {
            let hits = real.filter(test)
            if hits.count == 1 { return hits[0] }
        }
        return nil
    }

    /// The job's sentences, one per line, its current one marked.
    static func describe(_ j: Job) -> String {
        j.lines.map { l in
            let mark = ["current": "> ", "done": "✓ ", "skipped": "- "][String(describing: l.state)] ?? "  "
            return mark + l.head + ": " + l.body.replacingOccurrences(of: "\n", with: " ").clipped(160)
        }.joined(separator: "\n")
    }

    /// Schedule, start, end, condition, branches and steps from create_job's arguments. An error message, or nil.
    static func jobFlow(_ job: inout Job, _ a: JSON, now: Date = Date()) -> String? {
        switch a.s("schedule") ?? "daily" {
        case "every_hours":
            job.schedule = .every
            job.everyHours = max(1, min(48, a.n("every_hours").map { Int($0) } ?? 6))
        case "weekdays": job.schedule = .weekdays
        case "once": job.once = true
        default: job.schedule = .daily
        }
        if job.schedule != .every {
            let parts = (a.s("time") ?? "09:00").split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return "time must be HH:MM, e.g. 08:30." }
            job.hour = parts[0]
            job.minute = parts[1]
        }
        if let st = a.s("start"), !st.trimmed.isEmpty {
            guard let d = JobFlow.date(st, now: now) else { return "start must be a wait like 2d or 3h, or a date-time like 2026-12-08T09:00." }
            job.startAt = d
        }
        if let m = a.n("max_runs") { job.maxRuns = max(1, min(365, Int(m))) }
        if let u = a.s("until"), !u.trimmed.isEmpty {
            let from = job.startAt ?? now
            guard let d = JobFlow.minutes(u).map({ from.addingTimeInterval(Double($0) * 60) }) ?? JobFlow.date(u, now: now) else {
                return "until must be a wait like 7d, or a date-time like 2026-12-12T09:00."
            }
            guard d > from else { return "until must be after the start." }
            job.endAt = d
        }
        if let c = a.s("condition")?.trimmed, !c.isEmpty { job.condition = c }
        if let b = a["stop_when_met"] as? Bool, !b { job.stopWhenMet = false }
        func step(_ k: String) -> JobStep? {
            if let t = a.s(k)?.trimmed, !t.isEmpty { return JobStep(prompt: t) }
            if let o = a[k] as? JSON, let t = o.s("prompt")?.trimmed, !t.isEmpty { return JobStep(prompt: t, waitMinutes: JobFlow.minutes(o.s("wait"))) }
            return nil
        }
        job.ifMet = step("if_met")
        job.ifNotMet = step("if_not_met")
        job.onTimeout = step("on_timeout")
        if (job.ifMet != nil || job.ifNotMet != nil || job.onTimeout != nil) && !job.hasCondition {
            return "if_met, if_not_met and on_timeout need a condition for the runs to judge."
        }
        if let list = a["then"] as? [Any] {
            var steps: [JobStep] = []
            for item in list {
                if let t = (item as? String)?.trimmed, !t.isEmpty { steps.append(JobStep(prompt: t)) }
                else if let o = item as? JSON, let t = o.s("prompt")?.trimmed, !t.isEmpty {
                    if let w = o.s("wait"), !w.trimmed.isEmpty, JobFlow.minutes(w) == nil { return "A then step's wait must look like 2d, 3h or 30m." }
                    steps.append(JobStep(prompt: t, waitMinutes: JobFlow.minutes(o.s("wait"))))
                }
            }
            if !steps.isEmpty { job.then = steps }
        }
        job.refreshNext(now)
        return nil
    }

    /// The employee whose chat asks, while it hasn't set itself up: an agent that forgets its id would hire a second one.
    static func unset(_ session: String?, _ jobs: [Job]) -> String? {
        guard let s = session.flatMap(UUID.init(uuidString:)) else { return nil }
        return jobs.first { $0.employee?.fresh == true && $0.lastSession == s }?.id.uuidString
    }

    /// Name, job, sites and rounds from hire_employee's arguments; what isn't given stays. An error message, or nil.
    static func employee(_ job: inout Job, _ a: JSON, catalog: Catalog? = nil, now: Date = Date()) -> String? {
        var e = job.employee ?? Employee()
        e.fresh = nil
        if let t = a.s("name")?.trimmed, !t.isEmpty { job.title = t }
        if let p = a.s("job")?.trimmed, !p.isEmpty { job.prompt = p }
        if let given = a["sites"] {
            let words = (given as? [Any])?.compactMap { $0 as? String } ?? (given as? String).map { [$0] } ?? []
            for w in words.flatMap({ $0.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }) where SiteWatch.clean(w) == nil { return "\"\(w.clipped(80))\" is not a web address." }
            e.sites = SiteWatch.list(words.joined(separator: " "))
        }
        if let m = a.n("check_minutes") { e.everyMinutes = max(1, min(1440, Int(m))) }
        if let p = a.s("provider").flatMap(Provider.init(rawValue:)), p != job.provider { (job.provider, job.model) = (p, "") }
        job.employee = e
        // A time or a number of hours alone changes the rounds there are, or begins them.
        let rounds = a.s("schedule") ?? (a.n("every_hours") != nil ? "every_hours" : a.s("time") == nil ? nil : e.loops && job.schedule == .weekdays ? "weekdays" : "daily")
        if let rounds {
            job.employee?.loops = rounds != "none"
            if rounds != "none" {
                var b: JSON = ["schedule": rounds]
                b["every_hours"] = a["every_hours"] ?? (e.loops ? job.everyHours : nil)
                b["time"] = a["time"] ?? (e.loops ? String(format: "%02d:%02d", job.hour, job.minute) : nil)
                if let wrong = jobFlow(&job, b, now: now) { return wrong }
                job.trigger = nil
            }
        }
        if let w = a.s("when")?.trimmed, !w.isEmpty {
            if w.lowercased() == "none" { job.trigger = nil } else {
                guard rounds == nil || rounds == "none" else { return "Give schedule or when, not both: the clock starts their rounds, or something that happens. Hire a second one for the other." }
                switch event(w, (a["only"] as? JSON) ?? [:], catalog ?? loadCatalog()) {
                case .success(let t): (job.trigger, job.provider) = (t, .claude); job.employee?.loops = false
                case .failure(let e): return e.words
                }
            }
        }
        job.refreshNext(now)
        return nil
    }

    struct Wrong: Error { var words: String }

    /// "Gmail: new email", or its id, as something that can start a job.
    static func event(_ said: String, _ only: JSON, _ c: Catalog?) -> Result<JobTrigger, Wrong> {
        if let c, c.off == true || c.noJobs != nil { return .failure(Wrong(words: "Apps and webhooks can't start anything here yet: \(c.noJobs ?? "it isn't switched on for the user"). Use sites or schedule.")) }
        let w = said.lowercased()
        if w.contains("webhook") { return .success(JobTrigger(.webhook)) }
        guard let c, !c.events.isEmpty else { return .failure(Wrong(words: "No app of the user can start anything yet: they connect one under Library, Apps. Use sites or schedule.")) }
        let parts = w.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let full = { (e: CatalogEvent) in "\(e.appName): \(e.name)" }
        let hits = c.events.filter { e in parts.allSatisfy { full(e).lowercased().contains($0) } }
        guard let e = c.events.first(where: { $0.id.lowercased() == w || full($0).lowercased() == w }) ?? (hits.count == 1 ? hits.first : nil) else {
            let from = hits.isEmpty ? c.events : hits
            func names(_ l: [CatalogEvent]) -> String { l.prefix(40).map(full).joined(separator: "; ") }
            let on = from.filter(\.ready), off = from.filter { !$0.ready }
            return .failure(Wrong(words: "“\(said.clipped(80))” is \(hits.isEmpty ? "nothing an app here tells" : "more than one thing")." + (on.isEmpty ? "" : " There is: " + names(on) + ".") + (off.isEmpty ? "" : " After a sign-in under Library, Apps: " + names(off) + ".")))
        }
        guard e.ready else { return .failure(Wrong(words: "\(e.appName) isn't signed in: the user does that under Library, Apps.")) }
        var t = JobTrigger(e)
        for (k, v) in only {
            guard let f = e.fields.first(where: { $0.key.lowercased() == k.lowercased() || $0.label.lowercased() == k.lowercased() }) else { return .failure(Wrong(words: "\(full(e)) has no field “\(k.clipped(40))”. It has: \(e.fields.map(\.label).joined(separator: ", ")).")) }
            t.fields[f.key] = (v as? String)?.trimmed.nilIfEmpty
        }
        guard t.complete(e) else { return .failure(Wrong(words: "\(full(e)) needs in only: \(e.fields.filter { $0.required && t.fields[$0.key] == nil }.map(\.label).joined(separator: ", ")).")) }
        return .success(t)
    }

    /// The app's last copy of what the user's apps can do (Integrations).
    private static func loadCatalog() -> Catalog? {
        (try? Data(contentsOf: Paths.support.appendingPathComponent("integrations.json"))).flatMap { try? JSONDecoder.iso.decode(Catalog.self, from: $0) }
    }

    private static func loadWorkspaces() -> [Workspace] {
        guard let data = try? Data(contentsOf: Paths.support.appendingPathComponent("workspaces.json")) else { return [] }
        return (try? JSONDecoder.iso.decode([Workspace].self, from: data)) ?? []
    }

    private static func loadJobs() -> [Job] {
        guard let data = try? Data(contentsOf: Paths.support.appendingPathComponent("jobs.json")) else { return [] }
        return (try? JSONDecoder.iso.decode([Job].self, from: data)) ?? []
    }

    private static func drop(_ r: JobRequest) -> Bool {
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder.iso.encode(r) else { return false }
        let name = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).json"
        return (try? data.write(to: inbox.appendingPathComponent(name), options: .atomic)) != nil
    }
}

/// A change to the jobs, dropped in the inbox by the MCP server.
struct JobRequest: Codable {
    var op: String              // upsert, enable, disable, delete
    var job: Job? = nil
    var id: UUID? = nil
}
