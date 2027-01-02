import Foundation

// A call in a person's words: which program first, then what it did there ("Safari · ran a script on the page"). A raw
// tool name shows only in an opened call.

/// Something done, in the three forms a line needs: "open a tab", "opening a tab", "opened a tab". With no verb it is a
/// thing that was looked at ("tasks due soon").
struct Deed: Equatable {
    let verb: String, rest: String

    init(_ words: String) {
        let p = words.split(separator: " ", maxSplits: 1).map(String.init)
        (verb, rest) = (p.first ?? "", p.count > 1 ? p[1] : "")
    }
    init(thing: String) { (verb, rest) = ("", thing) }

    var ask: String { join(verb) }
    var doing: String { join(verb.isEmpty ? "" : Self.odd[verb]?.0 ?? Self.stem(verb) + "ing") }
    var did: String { join(verb.isEmpty ? "" : Self.odd[verb]?.1 ?? (verb.hasSuffix("e") ? verb + "d" : verb + "ed")) }
    func said(_ running: Bool) -> String { running ? doing : did }

    private func join(_ v: String) -> String { v.isEmpty ? rest : rest.isEmpty ? v : v + " " + rest }
    private static func stem(_ v: String) -> String { v.hasSuffix("e") ? String(v.dropLast()) : v }

    private static let odd: [String: (String, String)] = [
        "run": ("running", "ran"), "read": ("reading", "read"), "take": ("taking", "took"), "send": ("sending", "sent"), "set": ("setting", "set"),
        "stop": ("stopping", "stopped"), "find": ("finding", "found"), "make": ("making", "made"), "write": ("writing", "wrote"), "show": ("showing", "showed"),
        "draw": ("drawing", "drew"), "choose": ("choosing", "chose"), "tell": ("telling", "told"), "drag": ("dragging", "dragged"), "leave": ("leaving", "left"),
        "go": ("going", "went"), "get": ("getting", "got"), "put": ("putting", "put"), "give": ("giving", "gave"), "drop": ("dropping", "dropped"),
        "do": ("doing", "did"), "hear": ("hearing", "heard"), "begin": ("beginning", "began"), "plan": ("planning", "planned"), "copy": ("copying", "copied"),
        "try": ("trying", "tried"), "apply": ("applying", "applied"), "verify": ("verifying", "verified"), "submit": ("submitting", "submitted"), "reply": ("replying", "replied"), "query": ("querying", "queried"), "buy": ("buying", "bought"),
    ]
    /// Verbs a tool's name begins or ends with.
    static let known: Set<String> = Set(odd.keys).union(["open", "close", "add", "remove", "delete", "create", "update", "search", "start", "rename", "move", "download", "upload", "edit",
        "publish", "archive", "restore", "check", "call", "pause", "resume", "cancel", "invite", "connect", "disconnect", "generate", "export", "import", "share", "reply", "forward", "mark",
        "save", "clear", "purge", "sync", "deploy", "merge", "list", "fetch", "query", "wait", "watch", "describe", "translate", "render", "enable", "disable", "schedule", "upsert", "replace", "sort"])
}

extension ToolStyle {
    /// An MCP call's server and tool, as Claude (mcp__server__tool) and Codex (server.tool) name them.
    static func serverTool(_ name: String?) -> (server: String, tool: String)? {
        guard let name else { return nil }
        if name.hasPrefix("mcp__") {
            let p = name.dropFirst(5).components(separatedBy: "__")
            return p.count >= 2 ? (p[0], p.dropFirst().joined(separator: "_")) : nil
        }
        guard !name.contains(" "), let dot = name.firstIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return nil }
        return (String(name[..<dot]), String(name[name.index(after: dot)...]))
    }

    /// What a password window asks for, in the words the agent put on it: "Waits for your password: Shop, ada@example.com".
    static func passwordAsk(_ t: TItem) -> String {
        let whose = t.toolInput.flatMap(JSONText.decode)?.s("label")?.trimmed ?? ""
        return "Waits for your password" + (whose.isEmpty ? "" : ": " + one(whose, 60))
    }

    private static let places: [String: String] = [
        "safari-browser": "Safari", "claude-in-chrome": "Chrome", "chrome-devtools": "Chrome", "driver": "Browser", "browser": "Browser", "claude-browser": "Browser", "playwright": "Browser",
        "heavy": CloudComputer.name, "browser-harness-dedicated": "Browser Harness", "browser-harness": "Browser Harness", "coworker-code": AppInfo.name, "computer-use": "This Mac", "computer": "This Mac", "desktop": "This Mac",
        "github": "GitHub", "linkedin": "LinkedIn", "heygen": "HeyGen", "hubspot": "HubSpot", "youtube": "YouTube", "gmail": "Gmail", "crm": "CRM", "openai": "OpenAI", "microsoft-learn": "Microsoft Learn",
    ]
    private static let screens: Set<String> = ["Safari", "Chrome", "Browser", "Browser Harness", "This Mac"]

    /// What of ours a humanlike tool belongs to: its first words, the longest that fit.
    private static let ours: [String: String] = [
        "gmail": "Gmail", "crm": "CRM", "google calendar": "Calendar", "calendar": "Calendar", "google ads": "Google Ads", "google analytics": "Google Analytics", "google workspace": "Google Workspace",
        "google search console": "Search Console", "google drive": "Drive", "google docs": "Google Docs", "google sheets": "Google Sheets", "mcp apps": "Apps", "mcp app": "Apps", "businessgemi": "Business registry",
        "elevategreece": "Elevate Greece", "gleif": "Company register", "vies": "VAT check", "twitter": "X", "linkedin": "LinkedIn", "youtube": "YouTube", "github": "GitHub", "whatsapp": "WhatsApp", "humanlike": "Humanlike",
    ]

    /// A server by a name people know it by.
    static func place(_ server: String) -> String {
        let key = server.lowercased().replacingOccurrences(of: "_", with: "-")
        if let p = places[key] { return p }
        // A connector of claude.ai is named by a number.
        if UUID(uuidString: server.replacingOccurrences(of: "_", with: "-")) != nil { return "A connector" }
        var words = key.split(separator: "-").map(String.init)
        if words.starts(with: ["claude", "ai"]), words.count > 2 { words.removeFirst(2) }
        let named = words.filter { !["mcp", "server"].contains($0) }
        if !named.isEmpty { words = named }
        return words.map { $0.count <= 3 ? $0.uppercased() : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// An MCP call in words: where, and what was done there.
    static func words(_ name: String?, _ input: JSON?) -> (place: String, deed: Deed)? {
        guard let (server, tool) = serverTool(name) else { return nil }
        if server == "heavy" { return (CloudComputer.name, CloudComputer.deed(tool)) }
        var words = split(tool), where_ = place(server)
        // The side panel's browser is a browser, though its tools are the app's own.
        if words.first == "browser", server == CoworkerMCP.name { where_ = "Browser" }
        if server.replacingOccurrences(of: "_", with: "-") == CoworkerMCP.name {
            switch tool {
            case "terminal_open": return ("Terminal", Deed("open the tab"))
            case "terminal_run": return ("Terminal", Deed("run a command"))
            case "terminal_send": return ("Terminal", Deed(input?.s("key") == "Ctrl+C" ? "send Ctrl+C" : "send input"))
            case "terminal_read": return ("Terminal", Deed("read the output"))
            default: break
            }
        }
        if server.lowercased().hasPrefix("humanlike") {
            let hit = [3, 2, 1].lazy.filter { $0 <= words.count }.compactMap { n in ours[words.prefix(n).joined(separator: " ")].map { ($0, n) } }.first
            if let hit { where_ = hit.0; if words.count > hit.1 { words.removeFirst(hit.1) } }
            else if let first = words.first, words.count > 1, !Deed.known.contains(first) { where_ = first.count <= 3 ? first.uppercased() : first.prefix(1).uppercased() + first.dropFirst(); words.removeFirst() }
        }
        if server == "driver", input?.s("browser") == "desktop" {
            // By its name where the call says it as people do: "Notes", not "note" or a window's number.
            let app = input?.s("tab")?.trimmed ?? ""
            return (app.first?.isUppercase == true ? one(app, 30) : "This Mac", inApp(words, input))
        }
        if screens.contains(where_), let d = onScreen(words, input) { return (where_, where_ == "This Mac" ? offPage(d, "on the screen", "the screen") : d) }
        return (where_, deed(words, input, in: where_))
    }

    /// "crm_getFields" as ["crm", "get", "fields"].
    private static func split(_ tool: String) -> [String] {
        var out = "", last: Character = "_"
        for c in tool {
            if c.isUppercase, last.isLowercase { out.append("_") }
            out.append(c)
            last = c
        }
        return out.lowercased().split(whereSeparator: { "_- /.".contains($0) }).map(String.init)
    }

    private static func short(_ j: JSON?, _ keys: [String], _ most: Int = 40) -> String? {
        for k in keys { if let v = j?.s(k)?.trimmed, !v.isEmpty { return one(v, most) } }
        return nil
    }
    private static func one(_ s: String, _ most: Int) -> String {
        let l = s.replacingOccurrences(of: "\n", with: " ").trimmed
        return l.count > most ? String(l.prefix(most)).trimmed + "…" : l
    }

    /// "https://www.example.com/a?b" as "example.com", a file by its name.
    static func site(_ url: String) -> String {
        if url.hasPrefix("/") || url.hasPrefix("~") { return (url as NSString).lastPathComponent }
        let full = url.contains("://") || url.hasPrefix("about:") ? url : "https://" + url
        guard let u = URL(string: full) else { return one(url, 40) }
        if u.isFileURL { return u.lastPathComponent }
        guard let h = u.host else { return "a page" }
        return (h.hasPrefix("www.") ? String(h.dropFirst(4)) : h) + (u.port.map { ":\($0)" } ?? "")
    }

    /// The driver in an app of the Mac: it is at that app's window.
    private static func inApp(_ words: [String], _ j: JSON?) -> Deed {
        switch words.joined(separator: " ") {
        case "open": if let app = short(j, ["app"], 24) { return Deed("open " + app) }
        case "tabs":
            if let app = short(j, ["select"], 24), Int(app) == nil { return Deed("go to " + app) }
            return Deed("look at the apps")
        case "js" where short(j, ["description"]) == nil: return Deed("run a script")
        default: break
        }
        return offPage(onScreen(words, j) ?? Deed("use the page"), "in the window", "the window")
    }
    /// Where there is no page, nobody says "page".
    private static func offPage(_ d: Deed, _ there: String, _ it: String) -> Deed {
        d.verb.isEmpty ? d : Deed(d.ask.replacingOccurrences(of: "on the page", with: there).replacingOccurrences(of: "the page", with: it))
    }

    /// A browser's or the screen's own calls.
    private static func onScreen(_ all: [String], _ j: JSON?) -> Deed? {
        // What it is for, when the agent said so.
        if let why = short(j, ["description", "action_summary", "intent", "title"], 70) { return Deed(thing: why.prefix(1).lowercased() + why.dropFirst()) }
        var w = all
        if w.first == "browser", w.count > 1 { w.removeFirst() }
        if w.last == "mcp", w.count > 1 { w.removeLast() }
        let t = w.joined(separator: " ")
        let url = short(j, ["url", "href"], 400), what = short(j, ["text", "element", "label", "name"], 24)
        switch t {
        case "eval js", "js", "javascript tool", "eval", "evaluate", "evaluate script", "run code", "script", "cdp": return Deed("run a script on the page")
        case "snapshot", "take snapshot", "read text", "get page text", "read page", "map", "get text", "read": return Deed("read the page")
        case "screenshot", "take screenshot", "zoom", "capture", "shot": return Deed("take a picture")
        case "click", "click xy", "left click", "double click", "tap", "right click": return Deed("click " + (what.map { "“\($0)”" } ?? "on the page"))
        case "fill", "form input", "fill form", "set value":
            if let n = (j?["fields"] as? [Any])?.count, n > 1 { return Deed("fill in \(n) fields") }
            return Deed("fill in " + (short(j, ["label", "element", "name"], 24).map { "“\($0)”" } ?? "a field"))
        case "fill password", "fill saved login": return Deed("ask you for the sign-in")
        case "type text", "type": return Deed("type on the page")
        case "press key", "key": return Deed("press " + (short(j, ["key", "keys", "text"], 20) ?? "a key"))
        case "scroll", "scroll to": return Deed("scroll the page")
        case "navigate", "open", "goto", "navigate page", "go to", "new tab", "tabs create", "new page":
            if url == "back" || url == "forward" { return Deed("go " + url!) }
            return Deed("open " + (url.map(site) ?? "a tab"))
        case "tabs", "list tabs", "tabs context", "tab list", "list pages":
            // The driver has one tool for all it does with them.
            return Deed(short(j, ["close"]) != nil ? "close the tab" : short(j, ["select"]) != nil ? "go to another tab" : "look at the tabs")
        case "select tab", "switch tab", "select page": return Deed("go to another tab")
        case "close tab", "tabs close", "close page", "close": return Deed("close a tab")
        case "act":
            // Several steps in one call: the first that does something names it.
            let all = ((j?["steps"] ?? j?["actions"]) as? [JSON]) ?? []
            func op(_ s: JSON?) -> String { s?.s("do") ?? s?.s("op") ?? "" }
            let s = all.first { !["wait", "wait_for", "scroll", "hover"].contains(op($0)) } ?? all.first
            let fields = ["fill", "select", "check", "uncheck"], many = all.filter { fields.contains(op($0)) }.count
            if many > 1, fields.contains(op(s)) { return Deed("fill in \(many) fields") }
            switch op(s) {
            case "click", "double_click", "dblclick": return Deed("click " + (short(s, ["text"], 24).map { "“\($0)”" } ?? "on the page"))
            case "type": return Deed("type on the page")
            case "fill", "select": return Deed("fill in a field")
            case "check": return Deed("tick a box")
            case "uncheck": return Deed("untick a box")
            case "press", "key": return Deed("press " + (short(s, ["key"], 20) ?? "a key"))
            case "scroll", "scroll_to_end": return Deed("scroll the page")
            case "wait", "wait_for": return Deed("wait for the page")
            case "navigate": return Deed("open " + (short(s, ["url"], 400).map(site) ?? "a page"))
            case "back", "forward": return Deed("go " + op(s))
            case "switch_tab": return Deed("go to another tab")
            case "upload": return Deed("add a file to the page")
            case "drag": return Deed("drag on the page")
            case "close": return Deed("close a tab")
            case "sign_in": return Deed("sign in on the page")
            default: return Deed("use the page")
            }
        case "wait for user": return Deed("wait for you")
        case "wait for", "wait for load", "wait": return Deed("wait for the page")
        case "find": return Deed("look for " + (short(j, ["query", "text"], 24).map { "“\($0)”" } ?? "something") + " on the page")
        case "console", "read console messages", "list console messages": return Deed("read the page's messages")
        case "network", "read network requests", "list network requests": return Deed("look at what the page loads")
        case "connect", "select browser", "switch browser", "list connected browsers": return Deed("connect to the browser")
        case "act", "batch": return Deed("do a few steps on the page")
        case "fetch": return Deed("read " + (url.map(site) ?? "a page"))
        case "downloads": return Deed("look at the downloads")
        case "file upload", "upload image", "upload file", "upload": return Deed("add a file to the page")
        case "gif creator": return Deed("record the page")
        case "resize window", "resize page", "resize": return Deed("resize the window")
        case "set tab status": return Deed("mark its tab")
        case "hover", "mouse move": return Deed("point at the page")
        case "computer":
            // Claude in Chrome's one tool for the pointer, the keys and the screen.
            guard let a = j?.s("action"), a != "computer" else { return Deed("use the page") }
            return onScreen(split(a), j)
        default: return nil
        }
    }

    private static let whole: Set<String> = ["mail", "data", "status", "access", "cache", "text", "info", "content", "feedback", "audio", "music", "speech", "usage", "help", "it"]
    private static let short3: Set<String> = ["id", "ids", "url", "api", "dns", "pdf", "csv", "crm", "html", "json", "sms", "ui"]

    /// Any other tool, from its name: "worker_create" is "create a worker", "list_tasks_due_soon" is "tasks due soon".
    private static func deed(_ all: [String], _ j: JSON?, in place: String) -> Deed {
        var w = place == AppInfo.name ? all.map { ["session": "chat", "sessions": "chats", "workspace": "project", "workspaces": "projects"][$0] ?? $0 } : all
        let q = short(j, ["query", "q", "search", "pattern"], 28).map { "for “\($0)”" }, title = short(j, ["title", "name"], 28).map { " “\($0)”" } ?? ""
        switch (place, w.joined(separator: " ")) {
        case ("Gmail", "read"): return Deed("read an email")
        case ("Gmail", "send"), ("Gmail", "send message"): return Deed("send an email")
        case (AppInfo.name, "get chat"): return Deed("read a chat")
        case (AppInfo.name, "send message"): return Deed("write to a chat")
        case (AppInfo.name, "list chats"): return Deed("look at the chats")
        case (AppInfo.name, "start chat"): return Deed("start the chat" + title).with(title.isEmpty ? "start a chat" : nil)
        case (AppInfo.name, "wait for chat"): return Deed("wait for a chat")
        case ("Humanlike", "check"): return Deed("check that it works")
        case ("Apps", "available"): return Deed("look at what can be added")
        case (_, "api request"), (_, "request"): return Deed("make a request")
        case (_, "report"): return Deed("make a report")
        case (_, "search"): return Deed("search " + (q ?? "it"))
        case (_, "list"), (_, "get"), (_, "fetch"), (_, "read"), (_, "query"): return Deed("read from it")
        default: break
        }
        guard let first = w.first else { return Deed("use it") }
        // "records_list", "worker_create": the verb goes first.
        if w.count > 1, !Deed.known.contains(first), let l = w.last, Deed.known.contains(l) { w.removeLast(); w.insert(l, at: 0) }
        let verb = w[0]
        let nice = { (l: ArraySlice<String>) in l.map { short3.contains($0) ? $0.uppercased() : $0 }.joined(separator: " ") }
        guard Deed.known.contains(verb) else { return Deed(thing: nice(w[...])) }
        let thing = nice(w.dropFirst())
        if thing.isEmpty { return Deed(verb) }
        // Reading verbs say nothing.
        if ["list", "get", "fetch"].contains(verb) { return Deed(thing: thing) }
        if verb == "search" { return Deed("search " + thing + (q.map { " " + $0 } ?? "")) }
        let last = w.last ?? "", alone = !last.hasSuffix("s") && !whole.contains(last) && w.count <= 3 && !["for", "to", "from", "by", "in", "the", "a"].contains(w[1])
        return Deed(verb + " " + (alone ? ("aeiou".contains(thing.lowercased().first ?? "x") ? "an " : "a ") : "") + thing)
    }

    /// The CLIs' own tools that aren't a file, a command or a search.
    static func own(_ name: String?, _ j: JSON?) -> Deed? {
        let l = (name ?? "").lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        switch l {
        case "sendmessage":
            // A name, not a number.
            let to = short(j, ["to", "recipient"], 30).flatMap { $0.range(of: #"^[0-9a-f-]{12,}$"#, options: .regularExpression) == nil ? $0 : nil }
            return Deed("write to " + (to ?? "an agent"))
        case "listagents": return Deed("look at its agents")
        case "taskstop", "killshell", "killbash": return Deed("stop a background task")
        case "taskoutput", "bashoutput", "agentoutputtool": return Deed("look at a background task")
        case "pushnotification": return Deed("send you a notification")
        case "skill": return Deed("use the " + (short(j, ["skill", "name"], 40).map { $0 + " skill" } ?? "skill"))
        case "askuserquestion", "requestuserinput": return Deed("ask you a question")
        case "exitplanmode": return Deed("show you the plan")
        case "enterplanmode": return Deed("begin a plan")
        case "todowrite", "updateplan", "taskupdate": return Deed("update the list")
        case "taskcreate": return Deed("add " + (short(j, ["subject"], 40).map { "“\($0)” to the list" } ?? "to the list"))
        case "tasklist", "taskget", "todoread": return Deed("look at the list")
        case "monitor": return Deed(short(j, ["description"], 50).map { "watch: " + $0 } ?? "watch a command")
        case "croncreate": return Deed("set a timer")
        case "crondelete": return Deed("remove a timer")
        case "cronlist": return Deed("look at the timers")
        case "schedulewakeup": return Deed("set a time to go on")
        case "remotetrigger": return Deed("start a run in the cloud")
        case "enterworktree": return Deed("make a copy to work in")
        case "exitworktree": return Deed("leave its copy")
        case "structuredoutput": return Deed("write its answer")
        case "reportfindings": return Deed("write what it found")
        case "senduserfile": return Deed("send you a file")
        case "listmcpresourcestool", "readmcpresourcetool", "readmcpresourcedirtool": return Deed("read from a connected app")
        case "slashcommand": return Deed("use a command")
        case "lsp": return Deed("look through the code")
        case "viewimage", "imageview": return Deed("look at a picture")
        case "generateimage", "imagegeneration": return Deed("make a picture")
        case "listfolder": return Deed("look in a folder")
        case "think": return Deed("think")
        case "browser": return Deed("use the browser")
        case "delete": return Deed("delete a file")
        case "move": return Deed("move a file")
        case "writestdin": return Deed("type into a command")
        case "wait": return Deed("wait")
        default: return nil
        }
    }

    /// What an agent's call to its agents says when it starts none (Codex: waits for them, tells one, closes one).
    static func toAgents(_ item: TItem) -> Deed? {
        switch item.meta["verb"] {
        case nil, "spawn", "started": return nil
        case "wait": return Deed("wait for its agents")
        case "sendInput": return Deed("write to an agent")
        case "closeAgent": return Deed("close an agent")
        case "resumeAgent": return Deed("wake an agent")
        default: return Deed("look at its agents")
        }
    }

    /// The word a file, a search or a page needs before its name: "Read ", "Wrote ", "Searched for ".
    static func before(_ item: TItem) -> String {
        let l = (item.toolName ?? "").lowercased(), now = item.status == "running"
        switch kind(item) {
        case .read: return now ? "Reading " : "Read "
        case .edit: return l == "write" ? (now ? "Writing " : "Wrote ") : now ? "Editing " : "Edited "
        case .search: return l == "glob" ? (now ? "Looking for " : "Looked for ") : now ? "Searching for " : "Searched for "
        case .web: return l.contains("search") ? (now ? "Searching the web for " : "Searched the web for ") : now ? "Reading " : "Read "
        default: return ""
        }
    }

    /// A call as one line of words.
    static func line(_ item: TItem) -> (lead: String, bold: String, tail: String) {
        var t = chipText(item)
        if t.lead.isEmpty { t.lead = before(item) }
        return t
    }
    static func sentence(_ item: TItem) -> String { let t = line(item); return (t.lead + t.bold).trimmed }

    /// The fold line of a run: what was done, in the order it began: "Read 2 files and ran 3 commands", "Used Safari 5 times".
    /// While one runs, that one's own words. What failed on the way is said at the end, quietly.
    static func groupSummary(_ items: [TItem]) -> String {
        let calls = items.filter { $0.kind == .tool && !isPlumbing($0.toolName) }
        if let now = calls.last(where: { $0.status == "running" }) {
            // The agent's own words for it say enough; a bare command needs "Running".
            let t = line(now)
            let j = now.toolInput.flatMap(JSONText.decode)
            return kind(now) == .command && j?.s("description")?.trimmed.isEmpty != false && CloudMarks.fetching(j?.s("command")) == nil ? "Running " + t.bold : (t.lead + t.bold).trimmed
        }
        func times(_ c: Int) -> String { c == 1 ? "" : c == 2 ? " twice" : " \(c) times" }
        func s(_ c: Int, _ w: String) -> String { "\(c) \(w)\(c == 1 ? "" : "s")" }
        /// Two edits of one file are one file.
        func files(_ l: [TItem]) -> Int {
            let paths = l.map { it -> String in it.toolInput.flatMap(JSONText.decode).flatMap { $0.s("file_path") ?? $0.s("path") ?? $0.s("notebook_path") } ?? it.id }
            return Set(paths).count
        }
        var order: [String] = [], groups: [String: [TItem]] = [:]
        for c in calls {
            let k = kind(c)
            let key: String
            switch k {
            case .command, .search, .read, .edit, .web: key = "\(k)"
            case .mcp: key = SentNotes.isSend(c.toolName) ? SentNotes.key : CloudComputer.stayed(c) ? "looked how busy this Mac is" : "mcp"
            case .agent: key = toAgents(c)?.did ?? "agent"
            case .skill: key = "skill"
            default: key = own(c.toolName, nil)?.did ?? "tool"
            }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(c)
        }
        var parts: [String] = order.map { key in
            let l = groups[key]!, c = l.count
            switch key {
            case "command": return "ran " + s(c, "command")
            case "search": return "searched " + (c == 1 ? "once" : times(c).trimmed)
            case "read": return "read " + s(files(l), "file")
            case "edit": return "edited " + s(files(l), "file")
            case "web": return "went online" + (c == 1 ? "" : times(c))
            case "agent": return "used " + s(c, "agent")
            case "skill": return c == 1 ? "used a skill" : "used \(c) skills"
            case "tool": return "used " + (c == 1 ? title(l[0]) : s(c, "tool"))
            case "mcp":
                var names: [String] = []
                // Of the driver only the call says whether it was a browser or an app of the Mac.
                for i in l { if let p = words(i.toolName, i.toolName?.contains("driver") == true ? i.toolInput.flatMap(JSONText.decode) : nil)?.place, !names.contains(p) { names.append(p) } }
                let said = names.map { $0 == "CRM" ? "the CRM" : $0 == "Calendar" ? "the calendar" : $0 == CloudComputer.name ? "a cloud computer" : $0 == "A connector" ? "a connector" : $0 }
                return "used " + (said.count == 1 ? said[0] + times(c) : said.count == 2 ? said.joined(separator: " and ") : said.dropLast().prefix(3).joined(separator: ", ") + " and " + (said.count > 4 ? "more" : said.last!))
            case SentNotes.key:
                let chats = SentNotes.chats(l)
                return chats > 1 ? "wrote to \(chats) chats" : key + times(c)
            default: return key + times(c)
            }
        }
        if parts.count > 4 { parts = Array(parts.prefix(3)) + ["more"] }
        var line = parts.isEmpty ? "looked up tools" : parts.count == 1 ? parts[0]
            : parts.dropLast().joined(separator: ", ") + (parts.contains { $0.contains(" and ") } ? ", " : " and ") + parts.last!
        line = line.prefix(1).uppercased() + line.dropFirst()
        let failed = calls.filter(didFail).count
        return line + (failed == 0 ? "" : calls.count == 1 ? " · didn't work" : " · \(failed) didn't work")
    }

    static func didFail(_ i: TItem) -> Bool { i.status == "failed" || i.isError && i.status != "running" }

    /// Why the work stands still, in one sentence.
    static func standstill(_ item: TItem) -> String {
        let why = friendlyError(item.toolOutput)
        guard !why.isEmpty else { return sentence(item) + " didn't work." }
        let end = ".!?…".contains(why.last ?? " ") ? "" : "."
        return why.prefix(1).uppercased() + why.dropFirst() + end
    }

    /// A failed call's error in plain words: no tags, no codes where a word will do, one short line.
    static func friendlyError(_ output: String?) -> String {
        var t = (output ?? "").replacingOccurrences(of: "<tool_use_error>", with: "").replacingOccurrences(of: "</tool_use_error>", with: "")
        t = t.replacingOccurrences(of: #"^\s*((\w*Error|error|MCP error -?\d+)\s*:\s*)+"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        let low = t.prefix(600).lowercased()
        func has(_ s: String...) -> Bool { s.contains { low.contains($0) } }
        func seconds() -> String? {
            guard let r = low.range(of: #"\d+(\.\d+)?\s?(ms|s|seconds|sec)\b"#, options: .regularExpression), let n = Double(low[r].prefix { $0.isNumber || $0 == "." }) else { return nil }
            let s = low[r].hasSuffix("ms") ? n / 1000 : n
            return s >= 1 ? "\(Int(s.rounded())) s" : nil
        }
        if low.hasPrefix("blocked:") { return "blocked by Claude Code" + (has("sleep") ? " (a long wait)" : "") }
        if has("permission to use") && has("denied") { return "not allowed here" }
        if has("doesn't want to proceed", "tool use was rejected", "user rejected", "rejected by user", "rejected by the user") { return "you declined it" }
        if has("no result after") { return "the page didn't answer" + (seconds().map { " for " + $0 } ?? "") }
        if let r = t.range(of: #"^Exit code (\d+)"#, options: .regularExpression) { return "it ended with code " + t[r].dropFirst(10) }
        if has("timed out", "timeout") { return "it took too long" + (seconds().map { ", over " + $0 } ?? "") }
        if has("no such file", "file does not exist", "file not found") { return "the file isn't there" }
        if has("connection refused", "econnrefused") { return "nothing answered there" }
        if has("enotfound", "network is unreachable", "offline", "err_internet_disconnected") { return "there was no connection" }
        if has("permission denied", "operation not permitted") { return "it isn't allowed to do that" }
        if has("no tab", "tab not found", "tab was closed") { return "the tab is gone" }
        if has("element not found", "no element", "unknown ref", "stale ref") { return "it didn't find that on the page" }
        if has("has not been read yet") { return "it has to read the file first" }
        if has("string to replace not found", "old_string") { return "the text to change wasn't there" }
        if low.hasPrefix("{") || low.hasPrefix("[") || low.hasPrefix("traceback") { return "it gave an error" }
        let first = t.components(separatedBy: "\n").first ?? t
        return first.count > 90 ? String(first.prefix(90)) + "…" : first
    }
}

private extension Deed {
    /// Other words when there are any (a name that wasn't there).
    func with(_ other: String?) -> Deed { other.map { Deed($0) } ?? self }
}
