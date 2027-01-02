import AppKit

// The browser or the screen an agent is at work in, read from what it calls and from what its commands start: which program,
// which window and tab, which page. The chat shows it as a small live screen at its end, which a click makes large (ScreenCard.swift).
//
// Two ways lead there. A tool of a browser says in its own answer where it is ("Opened in w334:3: https://…"). A script that
// drives Safari says nothing, but the programs it starts carry window, tab and address with them: those are looked at while it runs.

struct ScreenSeen: Equatable {
    enum Place { case safari, chrome, panel, other }
    var place: Place
    /// As people know it: "Safari", "This Mac".
    var name: String
    /// Safari's window is one of the Mac's windows, by the same number. The tab's number is its place there, or the one its driver gave it.
    var window = 0, tab = 0
    /// Which tab of a Chrome, as its tool names it, or of the app's own browser. Of the Mac: which app.
    var spot = ""
    var url = "", title = ""
    /// What an app's window calls itself: "Today", of Notes.
    var caption = ""
    /// The part of the window the page is in, when a tool said so.
    var page: CGSize?
    /// The newest picture a tool gave of it.
    var picture: String?
    /// Where it pressed last, in the picture's own points; or on what, by the driver's name for it ("e20").
    var point: CGPoint?
    var ref = ""
    /// The call this was read from, and while it runs what it does: "Clicking “Next”".
    var call = "", doing = ""
    /// That call is still at work. What it did stands on the page only once it is over, so its end is something new to look at.
    var runs = false
    var step: String { runs ? call + "…" : call }
    /// The folder of a Chrome without a window, whose port gives its picture.
    var folder = ""
    /// The driver didn't say which browser it was at: an earlier step did.
    var guessed = false
    /// The page is only being opened: where it will stand isn't known yet.
    var opening = false

    /// Which page a picture is of: another one, and the old picture goes.
    var key: String { "\(name)|\(window)|\(tab)\(spot)|\(ToolStyle.site(url))" }

    /// What can be opened beside the chat: its address, or a file that is there.
    var link: URL? { Self.link(for: url) }

    static func link(for address: String) -> URL? {
        guard let u = URL(string: address), u.user == nil, u.password == nil else { return nil }
        return ["http", "https"].contains(u.scheme?.lowercased() ?? "") && u.host?.isEmpty == false || u.isFileURL && FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Which app of the Mac it is in, as soon as a call there has said so.
    var app: String { place == .other && name == "This Mac" ? title : "" }

    /// "Safari · example.com"
    var words: String {
        let site = !url.isEmpty && !url.hasPrefix("about:") ? ToolStyle.site(url) : place == .other ? title : ""
        return site.isEmpty ? name : name + " · " + site
    }

    /// A step of the driver that didn't name its browser was in this one.
    mutating func be(_ b: Place) {
        if b != place { (place, name) = (b, b == .chrome ? "Chrome" : b == .safari ? "Safari" : "This Mac") }
        guessed = false
    }

    /// What an earlier call there knew and this one doesn't say.
    mutating func fill(from old: ScreenSeen) {
        guard old.name == name, window == 0 || old.window == 0 || (window, tab) == (old.window, old.tab), spot.isEmpty || old.spot.isEmpty || spot == old.spot else { return }
        if window == 0 { (window, tab) = (old.window, old.tab) }
        if spot.isEmpty { spot = old.spot }
        if url.isEmpty { url = old.url }
        if title.isEmpty, old.url.isEmpty || old.url == url { title = old.title }
        if caption.isEmpty, window == old.window { caption = old.caption }
        if page == nil { page = old.page }
        if picture == nil, old.url.isEmpty || ToolStyle.site(old.url) == ToolStyle.site(url) { picture = old.picture }
    }
}

@MainActor
enum ScreenAtWork {
    /// So many calls elsewhere later it has left the page.
    static let most = 6
    /// A call elsewhere that takes this long is what it does now.
    static let patience: TimeInterval = 15
    /// A script starts a program for every step there: for this long after the last one it is still at it.
    static let rest: TimeInterval = 20

    /// The screen of this turn, nil when it isn't at one. (Those of its helpers too: `all`, ScreenLanes.swift.)
    static func of(_ s: AgentSession, now: Date = Date()) -> ScreenSeen? {
        guard s.state.busy || s.background > 0, let found = look(s, s.latest(80), by: nil, now: now) else { return nil }
        // The page stands right beside the chat already.
        return found.place == .panel && beside(s.id) ? nil : found
    }

    /// Where the chat's own agent is (`by` nil), or the helper it started with this call, from its newest rows.
    static func look(_ s: AgentSession, _ rows: ArraySlice<TItem>, by helper: String?, now: Date) -> ScreenSeen? {
        var seen: ScreenSeen?, at = Date.distantPast, others = 0, opened = false
        walk: for t in rows.reversed() where t.parent == helper {
            if helper == nil, t.kind == .user || t.kind == .result { break }
            guard t.kind == .tool, !ToolStyle.isPlumbing(t.toolName) else { continue }
            // Its browser is known before anything of an earlier page is taken over: a page of Chrome isn't Safari's.
            if seen?.guessed == true, let b = browser(t) { seen!.be(b) }
            if let c = read(t) {
                seen = named(seen)
                // What it opened in another tab says nothing of this one, nor does a page that has no tab yet, or never got one.
                let here = seen.map { spot($0) } ?? ""
                if opens(t), !here.isEmpty, spot(c) != here { continue }
                if seen == nil { (seen, at) = (c, t.at) } else { seen!.fill(from: c) }
                // Before it opened this page it was at another one.
                if opens(t) { opened = true; break walk }
            } else if seen == nil {
                if t.status == "running", !Activity.leftBehind(t, s), now.timeIntervalSince(t.at) >= patience { break walk }
                others += 1
                if others == most { break walk }
            }
        }
        if var one = seen {
            if one.guessed || one.window == 0 && !opened && one.place != .panel { settle(&one, s, by: helper, opened: opened) }
            one.opening = opened && one.window == 0 && one.place == .safari
            if one.place == .chrome { one.folder = ScreenScripts.folders[s.id] ?? "" }
            seen = one
        }
        if let script = ScreenScripts.last[s.id], script.by == helper, now.timeIntervalSince(script.at) < rest, script.at > at.addingTimeInterval(2) || seen == nil {
            var one = script.seen
            if let seen { one.fill(from: seen) }
            seen = one
        }
        return seen
    }

    /// So far back it looks for the tab it goes on with: the chat went on after a message of yours, and a tool says only at first where it is.
    static let back = 400
    private static var settled = RecentCache<String, ScreenSeen>(60)

    private static func settle(_ one: inout ScreenSeen, _ s: AgentSession, by helper: String?, opened: Bool) {
        let key = "\(one.call)|\(one.window)|\(one.url)|\(one.doing.isEmpty)"
        if let k = settled[key] { one = k; return }
        let rows = s.latest(back)
        if one.guessed {
            for t in rows.reversed() where t.kind == .tool && t.parent == helper {
                guard let b = browser(t) else { continue }
                one.be(b)
                break
            }
            one.guessed = false
        }
        // A page that is only being opened isn't in the tab it was in before.
        if one.window == 0, !opened {
            for t in rows.reversed() where t.kind == .tool && t.parent == helper && t.id != one.call {
                guard let old = read(t), old.name == one.name, old.place == .chrome ? !old.url.isEmpty : old.window > 0, one.spot.isEmpty || one.spot == old.spot || old.spot.isEmpty && !opens(t) else { continue }
                one.fill(from: old)
                break
            }
        }
        settled[key] = one
    }

    /// Which of its browsers the driver was at, when a call of it says so.
    static func browser(_ t: TItem) -> ScreenSeen.Place? {
        guard let (server, tool) = ToolStyle.serverTool(t.toolName), server.lowercased() == "driver", t.status == "done" else { return nil }
        let out = (t.toolOutput ?? "").prefix(3000)
        if tool == "connect", let m = match(#"Default backend: (\w+)"#, String(out)) { return m[0] == "chrome" ? .chrome : m[0] == "desktop" ? .other : .safari }
        return out.contains("\nChrome (") || out.hasPrefix("Opened in c") ? .chrome : out.contains("\nSafari ·") || out.contains("Opened in w") ? .safari : nil
    }

    /// The driver's name for a tab says it too: "c4f2a1" is one of Chrome, "w334:3" one of Safari.
    private static func browser(of tab: String) -> ScreenSeen.Place? { ScreenPort.names(tab) ? .chrome : match(#"^w\d+:\d+$"#, tab) != nil ? .safari : nil }

    /// The side panel shows this chat's page now.
    static func beside(_ chat: UUID) -> Bool {
        let m = AppModel.shared
        guard m.showDock, m.dockTab == .browser, m.browser === m.browsers.browser(for: chat), let t = m.browser.hands.tabs[chat] else { return false }
        return m.browser.pageRequest == nil && m.browser.active == t
    }

    static func opens(_ t: TItem) -> Bool {
        guard let tool = ToolStyle.serverTool(t.toolName)?.tool.lowercased() else { return false }
        return ["open", "new_tab", "new_page", "browser_open", "tabs_create", "tabs_create_mcp"].contains(tool)
    }

    /// The tab a call closed, by the name its driver has for it: "closed w334:3".
    static func closes(_ t: TItem) -> String? {
        guard t.status == "done", t.toolName?.hasSuffix("tabs") == true else { return nil }
        return match(#"(?m)^closed (?:tab )?(w\d+:\d+|c[0-9a-f]{5,})\b"#, String((t.toolOutput ?? "").prefix(300)))?.first
    }

    // MARK: one call

    private static var known = RecentCache<String, ScreenSeen?>(160)

    static func read(_ t: TItem) -> ScreenSeen? {
        guard !["denied", "pending"].contains(t.status ?? "") else { return nil }
        let key = "\(t.id)|\(t.status ?? "")|\(t.toolInput?.utf8.count ?? 0)|\(t.toolOutput?.utf8.count ?? 0)|\(BrowserHands.places[t.id] ?? "")"
        if let k = known[key] { return named(k) }
        let s = parse(t)
        known[key] = .some(s)
        return named(s)
    }

    /// The apps of the Mac by what a call named them, a part of the name or a window's number: known once one has answered to it.
    private static var apps = RecentCache<String, String>(80)
    private static func named(_ s: ScreenSeen?) -> ScreenSeen? {
        guard var s, s.place == .other, !s.spot.isEmpty, let app = apps[s.spot.lowercased()], app != s.spot else { return s }
        (s.spot, s.title) = (app, app)
        return s
    }

    /// Asked of a browser, but not at a page of it.
    private static let aside: Set<String> = ["fetch", "connect", "downloads", "tabs", "list_pages", "tabs_context", "tabs_context_mcp", "list_connected_browsers", "select_browser", "switch_browser", "browser_tabs"]

    private static func parse(_ t: TItem) -> ScreenSeen? {
        guard let (server, tool) = ToolStyle.serverTool(t.toolName), !aside.contains(tool.lowercased()) else { return nil }
        let j = t.toolInput.flatMap(JSONText.decode), low = server.lowercased(), out = String((t.toolOutput ?? "").prefix(3000))
        guard var s = place(low, tool.lowercased(), j) else { return nil }
        (s.call, s.runs) = (t.id, t.status == "running")
        if s.runs, let d = ToolStyle.words(t.toolName, j)?.deed.doing { s.doing = d.prefix(1).uppercased() + d.dropFirst() }
        s.picture = Attachments.paths(t).last
        if low == "driver", j?.s("browser") == nil {
            if let b = browser(t) ?? browser(of: j?.s("tab") ?? "") { s.be(b) } else { s.guessed = true }
        }
        // An app of the Mac, by the driver: "App: Notes (pid 87) · window "Today" id 3603", "Notes window 3603, 1280x800 points". Until it has
        // answered, and where the answer doesn't say, the call does: with the app's name, or its window's number.
        if s.place == .other {
            let named = low == "driver" ? (j?.s("tab") ?? j?.s("app") ?? "").trimmed : ""
            if let m = match(#"App: (.+?) \(pid \d+\)(?:[^\n]*?window "([^\n]*?)" id (\d+))?"#, out) { (s.title, s.caption, s.window) = (m[0], m[1], Int(m[2]) ?? 0) }
            else if let m = match(#"(?m)^(.+) window (\d+), \d+x\d+ points"#, out) { (s.title, s.window) = (m[0], Int(m[1]) ?? 0) }
            if s.title.isEmpty { (s.title, s.spot) = (Int(named) == nil ? named : "", named) }
            else { s.spot = s.title; for k in [named.lowercased(), s.window > 0 ? "\(s.window)" : ""] where !k.isEmpty { apps[k] = s.title } }
            if s.window == 0, let w = Int(named) { s.window = w }
        }
        for said in [j?.s("tab") ?? "", out] where s.window == 0 && s.place == .safari {
            if let m = match(#"\bw(\d+):(\d+)\b"#, said) { (s.window, s.tab) = (Int(m[0]) ?? 0, Int(m[1]) ?? 0) }
        }
        // The app's own browser: which tab it was in the app knows, and the page says what it is: “Web form” · https://…
        if s.place == .panel {
            s.spot = BrowserHands.places[t.id] ?? ""
            if let m = match(#"(?m)^“(.*)” · (\S+)$"#, out) { (s.title, s.url) = (m[0], m[1]) }
        }
        // Chrome's extension lists its tabs after every step, and says on which one it was.
        if let on = match(#"Executed on tabId: (\d+)"#, out)?.first ?? (s.place == .chrome ? j?.n("tabId").map { String(Int($0)) } : nil) {
            s.spot = on
            if let m = match("tabId \(on): \"(.*?)\" \\((\\S+?)\\)", out) { (s.title, s.url) = (m[0], m[1]) }
        }
        // The driver's Chrome: "Opened in c4f2a1: https://…", or the tab the call named.
        if s.place == .chrome, low == "driver", let id = match(#"^(c[0-9a-f]{5,})$"#, j?.s("tab") ?? "")?.first ?? match(#"(?:Opened in|Target:|· tab) (c[0-9a-f]{5,})\b"#, out)?.first { s.spot = id }
        if s.url.isEmpty, let m = match(#"(?m)^(?:- Page |)(?:URL|Now at): ?(\S+)"#, out) ?? match(#"(?:Opened in|Target:) (?:w\d+:\d+|c[0-9a-f]+):? +(\S+)"#, out) { s.url = m[0] }
        if s.url.isEmpty, let u = j?.s("url")?.trimmed, !u.contains(" "), u.contains(".") || ScreenSeen.link(for: u) != nil { s.url = u }
        if s.title.isEmpty, let m = match(#"(?m)^(?:- Page |)Title: ?(.+)$"#, out) { s.title = m[0].trimmed }
        if let m = match(#"[Vv]iewport (\d+)x(\d+)"#, out), let w = Double(m[0]), let h = Double(m[1]), w > 100, h > 100 { s.page = CGSize(width: w, height: h) }
        s.point = point(j)
        // Of several steps in one call the last that was at something.
        let steps: [JSON] = ((j?["steps"] ?? j?["actions"] ?? j?["fields"]) as? [JSON]) ?? []
        let refs: [String] = [j?.s("ref")].compactMap { $0 } + steps.reversed().compactMap { $0.s("ref") }
        if s.place == .safari, let r = refs.first(where: { $0.range(of: #"^e\d+$"#, options: .regularExpression) != nil }) { s.ref = r }
        return s
    }

    private static func place(_ server: String, _ tool: String, _ j: JSON?) -> ScreenSeen? {
        if server == CoworkerMCP.name { return tool.hasPrefix("browser_") ? ScreenSeen(place: .panel, name: "Browser") : nil }
        if server == "driver" {
            switch j?.s("browser") {
            case "chrome": return ScreenSeen(place: .chrome, name: "Chrome")
            case "desktop": return ScreenSeen(place: .other, name: "This Mac")
            default: return ScreenSeen(place: .safari, name: "Safari")
            }
        }
        if server.contains("safari") { return ScreenSeen(place: .safari, name: "Safari") }
        if server.contains("chrome") { return ScreenSeen(place: .chrome, name: "Chrome") }
        if server.contains("simulator") { return ScreenSeen(place: .other, name: "iPhone simulator") }
        if server.contains("android") { return ScreenSeen(place: .other, name: "Android phone") }
        if ["browser", "playwright", "puppeteer"].contains(where: server.contains) { return ScreenSeen(place: .other, name: "Browser") }
        if ["computer", "computer-use", "desktop"].contains(server) { return ScreenSeen(place: .other, name: "This Mac") }
        return nil
    }

    /// Where it pressed: x and y, "coordinate": [x, y], or the last of several steps that has them.
    private static func point(_ j: JSON?) -> CGPoint? {
        guard let j else { return nil }
        if let x = j.n("x"), let y = j.n("y") { return CGPoint(x: x, y: y) }
        if let c = j["coordinate"] as? [Any], c.count == 2, let x = (c[0] as? NSNumber)?.doubleValue, let y = (c[1] as? NSNumber)?.doubleValue { return CGPoint(x: x, y: y) }
        return ((j["steps"] ?? j["actions"]) as? [JSON])?.last { $0.n("x") != nil && $0.n("y") != nil }.flatMap { point($0) }
    }

    private static var patterns: [String: NSRegularExpression] = [:]
    /// The groups of the first match.
    nonisolated static func groups(_ r: NSRegularExpression, _ text: String) -> [String]? {
        guard let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard !text.isEmpty else { return nil }
        if patterns.count > 40 { patterns = [:] }
        guard let r = patterns[pattern] ?? (try? NSRegularExpression(pattern: pattern)) else { return nil }
        patterns[pattern] = r
        return groups(r, text)
    }
}

/// Scripts that drive a browser: known by the programs they start.
@MainActor
enum ScreenScripts {
    /// The last one of each chat, and when it was seen.
    static var last: [UUID: (seen: ScreenSeen, at: Date, by: String?)] = [:]
    /// The folder of the Chrome without a window that a chat's driver has running.
    static var folders: [UUID: String] = [:]
    private static var looking: Set<UUID> = []

    /// For as long as the chat is on the screen: a script that drives a browser is known only by what it starts. Also those of the chats under it.
    static func follow(_ s: AgentSession) async {
        while !Task.isCancelled {
            for k in [s] + ScreenAtWork.under(s) { await look(k) }
            try? await Task.sleep(for: .seconds(last[s.id] == nil ? 0.8 : 2))
        }
    }

    /// Looks once, while a command of the chat runs. Off the main thread: it reads the Mac's list of processes.
    static func look(_ s: AgentSession) async {
        guard s.state.busy || s.background > 0, let pid = ActivityMonitor.shared.pid(s), !looking.contains(s.id) else { return }
        let runs = s.latest(60).filter { $0.kind == .tool && $0.status == "running" && ToolStyle.kind($0) == .command }
        // The driver's own Chrome runs on from call to call, whoever of the chat is at it.
        let known = folders[s.id].map { FileManager.default.fileExists(atPath: $0 + "/DevToolsActivePort") } ?? false
        let chrome = !known && ScreenAtWork.inChrome(s), since: Date? = runs.map(\.at).min()
        guard chrome || since != nil else { return }
        looking.insert(s.id)
        defer { looking.remove(s.id) }
        let kept: String? = chrome ? await Task.detached(priority: .utility) { folder(pid) }.value : nil
        if let kept { folders[s.id] = kept }
        guard let since else { return }
        let seen = await Task.detached(priority: .utility) { scan(pid, since: since) }.value
        if let f = seen?.folder, !f.isEmpty { folders[s.id] = f }
        guard var found = seen else { return }
        // Of several that run commands now nobody can say whose it is: the chat's.
        let who = Set(runs.map(\.parent)), by: String? = who.count == 1 ? who.first! : nil
        if let old = last[s.id], old.by == by { found.fill(from: old.seen) }
        if last.count > 40 { last = last.filter { Date().timeIntervalSince($0.value.at) < ScreenAtWork.rest } }
        last[s.id] = (found, Date(), by)
    }

    nonisolated static func scan(_ root: Int32, since: Date) -> ScreenSeen? {
        let table = ProcStats.Table.read()
        var other: ScreenSeen?
        for p in table.tree(root) where p != root {
            guard let i = table.infos[p] else { continue }
            let n = i.name.lowercased()
            guard n == "osascript" || n.contains("chrom") || n.contains("headless") else { continue }
            // A browser left running by something earlier isn't what it does now.
            if n != "osascript", Double(i.started) < since.timeIntervalSince1970 - 3 { continue }
            guard let s = read(ProcStats.args(p)) else { continue }
            if s.window > 0 { return s }
            other = other ?? s
        }
        return other
    }

    /// The folder of a Chrome without a window among a chat's programs, however long it runs already.
    nonisolated static func folder(_ root: Int32) -> String? {
        let table = ProcStats.Table.read()
        for p in table.tree(root) where p != root {
            guard let n = table.infos[p]?.name.lowercased(), n.contains("chrom") || n.contains("headless") else { continue }
            if let f = read(ProcStats.args(p))?.folder, !f.isEmpty { return f }
        }
        return nil
    }

    private nonisolated static let windowID = try! NSRegularExpression(pattern: #"window id (\d+)"#)

    /// From a program's arguments to the page it is at: `osascript -e <script> 334 3 https://…`, `chrome --headless … https://…`.
    nonisolated static func read(_ argv: [String]) -> ScreenSeen? {
        guard let first = argv.first else { return nil }
        let exe = (first as NSString).lastPathComponent.lowercased()
        func address(_ a: ArraySlice<String>) -> String { a.last { $0.hasPrefix("http://") || $0.hasPrefix("https://") }.map { String($0.prefix(2000)) } ?? "" }
        if exe == "osascript" {
            guard let e = argv.firstIndex(of: "-e"), e + 1 < argv.count else { return nil }
            let script = argv[e + 1], chrome = script.contains("\"Google Chrome\"") || script.contains("'Google Chrome'")
            guard chrome || script.contains("\"Safari\"") || script.contains("'Safari'") else { return nil }
            // What only asks which windows and tabs there are is at no page.
            let rest = argv[(e + 2)...].prefix(4)
            var s = ScreenSeen(place: chrome ? .chrome : .safari, name: chrome ? "Chrome" : "Safari")
            s.url = address(rest)
            let numbers = rest.prefix(2).map { Int($0) ?? 0 }
            if numbers.count == 2, numbers[0] > 0 { (s.window, s.tab) = (numbers[0], numbers[1]) }
            else if numbers.count == 2, numbers[1] > 0, !s.url.isEmpty { s.window = numbers[1] }          // opens a page in that window
            else if let w = ScreenAtWork.groups(windowID, String(script.prefix(4000)))?.first.flatMap({ Int($0) }) { s.window = w }
            return s.window > 0 || !s.url.isEmpty ? s : nil
        }
        guard argv.contains(where: { $0.hasPrefix("--headless") }), !argv.contains(where: { $0.hasPrefix("--type=") }) else { return nil }
        var s = ScreenSeen(place: .other, name: "Browser")
        s.url = address(argv[...])
        s.folder = argv.first { $0.hasPrefix("--user-data-dir=") }.map { String($0.dropFirst(16)) } ?? ""
        return s
    }
}

// MARK: - Its picture

/// The live picture of one screen of a chat. It is made from the window itself where it is in sight on any display, else from the page's
/// words. It never takes the focus and never moves a tab, and nothing of it is written to disk.
@MainActor
final class ScreenWatch: ObservableObject {
    private static var all: [String: ScreenWatch] = [:]
    /// The chat's own.
    static func of(_ chat: UUID) -> ScreenWatch { of(chat, "own", tab: chat) }
    /// One of several (ScreenLanes.swift).
    static func of(_ chat: UUID, _ l: ScreenLane) -> ScreenWatch {
        let w = of(chat, l.id, tab: l.tab)
        // The one screen of a chat's own agent goes on as a card when a second one comes, and the other way round: its picture goes along.
        if l.since == nil, w.image == nil, w.shown == 0, !w.demo, let o = all.first(where: { $0.value !== w && $0.value.image != nil && $0.value.key == l.seen.key && $0.key.hasPrefix(chat.uuidString) })?.value {
            (w.key, w.image, w.drawn, w.points, w.open) = (o.key, o.image, o.drawn, o.points, o.open)
        }
        return w
    }
    private static func of(_ chat: UUID, _ lane: String, tab: UUID) -> ScreenWatch {
        let key = chat.uuidString + lane
        if let w = all[key] { return w }
        // Those of helpers that are long over, with nothing in them.
        if all.count > 80 { all = all.filter { $0.value.image != nil || $0.value.open || $0.key.hasSuffix("own") } }
        let w = ScreenWatch(tab)
        all[key] = w
        return w
    }

    /// Whose tab it shows in the app's own browser: the chat's, or that of a helper of it.
    let chat: UUID
    @Published private(set) var image: CGImage?
    /// Drawn from the page's words (ScreenWords.swift): Safari has no picture of it now.
    @Published private(set) var drawn = false
    /// Its page in points: where it pressed is measured in them.
    private(set) var points = CGSize.zero
    /// Where it pressed last, when the tool said only on what.
    @Published private(set) var press: CGPoint?
    /// Large, until it is clicked again; the chat keeps it while the app runs.
    @Published var open = false
    private var key = ""
    @Published private var capturedAddress: String?
    private var looking = false, demo = false
    /// It is looked at closely now.
    private var large = false
    init(_ chat: UUID) { self.chat = chat }

    /// macOS lets the app see other programs' windows (Screen Recording). Only looked at, never asked for: without it pages are drawn.
    private static var allowed: (yes: Bool, at: Date)?
    static var mayLook: Bool {
        if let a = allowed, Date().timeIntervalSince(a.at) < 20 { return a.yes }
        let yes = CGPreflightScreenCaptureAccess()
        allowed = (yes, Date())
        return yes
    }

    /// One look. Says how long it kept the Mac busy. `beside`: others are at work in the same window, which then says by its title alone
    /// not whose page it shows.
    func look(_ s: ScreenSeen, pixels: Int, beside: Bool = false) async -> TimeInterval {
        guard !demo else { return 0 }
        step = s.step
        large = pixels > 1000
        if key != s.key { key = s.key; (asked, press, pressed, capturedAddress) = (nil, nil, "", nil); if image != nil { (image, drawn) = (nil, false) } }
        // A test run has no window to be seen.
        guard !looking, NSApp.occlusionState.contains(.visible) || Lifecycle.developerRun else { return 0 }
        looking = true
        defer { looking = false }
        let began = Date()
        switch s.place {
        case _ where !s.folder.isEmpty || s.place == .chrome && ScreenPort.names(s.spot):
            // The driver's Chrome has no window: its port gives the picture. Another chat may have begun it, or a helper that is over.
            var i: CGImage?
            for f in ScreenPort.folders(s.folder) where i == nil && (f == s.folder || ScreenPort.names(s.spot)) { i = await ScreenPort.picture(f, page: s.url, tab: s.spot, sure: beside) }
            if let i { if key == s.key { put(i, CGSize(width: i.width, height: i.height), drawn: false) } }
            else if s.folder.isEmpty, !s.title.isEmpty, Self.mayLook, let w = await window(s), w.seen { _ = await shoot(w, s, pixels) }
        case .other where s.window > 0 && Self.mayLook:
            // Apps of the Mac draw their windows also when they are covered.
            if let w = await window(s) { _ = await shoot(w, s, pixels) }
        case .panel:
            if let i = await AppModel.shared.browsers.browser(for: chat, tab: s.spot).hands.glimpse(chat, tab: s.spot), key == s.key { put(i, CGSize(width: i.width, height: i.height), drawn: false) }
        case .chrome where !s.title.isEmpty && Self.mayLook:
            if let w = await window(s), w.seen { _ = await shoot(w, s, pixels) }
        case .safari where !s.opening && (s.window > 0 || !s.url.isEmpty): return await safari(s, pixels, beside)
        default: break
        }
        return Date().timeIntervalSince(began)
    }

    /// How long it rests before the next look: a slow Mac is looked at less often, Safari as soon as it may be asked again.
    func rest(_ s: ScreenSeen, after took: TimeInterval) -> TimeInterval {
        // The look of the step before isn't over yet.
        if looking { return 0.3 }
        let usual = max(large ? 1 : 2, took * 5), still = s.place == .safari ? wait(s) : 0
        return still > 0 ? min(usual, max(0.3, still)) : usual
    }

    private func window(_ s: ScreenSeen) async -> ScreenWindow? { await Task.detached(priority: .utility) { ScreenWindow.find(s) }.value }

    private func shoot(_ w: ScreenWindow, _ s: ScreenSeen, _ pixels: Int, address: String? = nil) async -> Bool {
        guard let shot = await Task.detached(priority: .utility, operation: { ScreenWindow.shoot(w, page: s.page, pixels: pixels) }).value, key == s.key else { return false }
        put(shot.image, shot.points, drawn: false, address: address)
        return true
    }

    private func put(_ i: CGImage, _ size: CGSize, drawn d: Bool, address: String? = nil) {
        if capturedAddress != address { capturedAddress = address }
        points = size
        image = i
        if drawn != d { drawn = d }
    }

    /// Off the page: nothing of it is kept.
    func forget() { if !demo { (image, drawn, press, key, asked, capturedAddress) = (nil, false, nil, "", nil, nil) } }

    /// In how many places it stands. One screen and a card change places in one moment, and the old one leaves last: so it is forgotten
    /// only when it is still nowhere a moment later.
    private(set) var shown = 0
    func came() { shown += 1 }
    func left() {
        shown -= 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.5))
            if let self, self.shown == 0 { self.forget() }
        }
    }

    // MARK: Safari

    /// Agents share one window, each with tabs of its own, so the page in it may be another chat's. Its title says so at once; when that
    /// doesn't settle it, or nobody sees the window, Safari itself is asked, seldom, for it answers slowly while scripts keep it busy.
    private var answer: (title: String, page: String, yes: Bool, at: Date)?
    private var asked: (step: String, at: Date, took: TimeInterval)?
    private var pressed = ""
    /// The step its agent is at now.
    private var step = ""
    /// Where Safari has a page that only its address was known of.
    private var found: (key: String, window: Int, tab: Int)?

    /// Says how long a picture of its window took. Asking for the words keeps a time of its own (wait).
    private func safari(_ said: ScreenSeen, _ pixels: Int, _ beside: Bool) async -> TimeInterval {
        var s = said
        if s.window == 0, let f = found, f.key == s.key { (s.window, s.tab) = (f.window, f.tab) }
        let began = Date(), w = Self.mayLook ? await window(s) : nil, page = "\(s.window)|\(s.tab)|\(s.url)"
        guard key == said.key else { return 0 }
        if let w, w.seen, !s.url.isEmpty || capturedAddress != nil,
           !beside && Self.same(w.title, s.title) || answer.map({ $0.yes && $0.title == w.title && $0.page == page && Date().timeIntervalSince($0.at) < 20 }) == true,
           await shoot(w, said, pixels, address: capturedAddress ?? s.url) {
            let took = Date().timeIntervalSince(began)
            // Look up redirects as well as the place of the last press while the arrow is visible.
            if (large || !s.ref.isEmpty && pressed != s.call), wait(s) == 0, let p = await read(s, whole: false, for: said.key) {
                if let address = p.url.nilIfEmpty, address != capturedAddress { capturedAddress = address }
            }
            return took
        }
        guard key == said.key, wait(s) == 0, let p = await read(s, whole: true, for: said.key) else { return 0 }
        answer = (w?.title ?? "", page, p.front, Date())
        if said.window == 0, p.window > 0 { found = (said.key, p.window, p.tab) }
        let address = p.url.nilIfEmpty ?? s.url
        if p.front, let w, w.seen, await shoot(w, said, pixels, address: address) { return 0 }
        // A page that has nothing on it yet says nothing.
        guard !p.boxes.isEmpty, let i = await Task.detached(priority: .utility, operation: { p.picture(pixels) }).value, key == said.key else { return 0 }
        put(i, p.size, drawn: true, address: address)
        return 0
    }

    /// How long Safari is left alone after it was asked: a moment when a step has ended since, or one began that the pointer goes to; some
    /// seconds while one works on, longer while nothing happens there, and always longer than it took to answer.
    nonisolated static func pause(new: Bool, busy: Bool, took: TimeInterval) -> TimeInterval { min(15, new ? max(0.8, took * 2) : max(busy ? 3 : 6, took * 5)) }

    /// What is left of it.
    private func wait(_ s: ScreenSeen) -> TimeInterval {
        guard let a = asked else { return 0 }
        let new = a.step != s.step && !(s.runs && s.ref.isEmpty)
        return max(0, Self.pause(new: new, busy: large || s.runs, took: a.took) - Date().timeIntervalSince(a.at))
    }

    /// Safari answers one after the other, and its agents wait for it as well: one screen asks at a time, and after each the others get as
    /// long again.
    private static var line: Task<Void, Never>?

    @discardableResult
    private func read(_ s: ScreenSeen, whole: Bool, for source: String) async -> ScreenWords? {
        let before = Self.line
        let mine = Task { () -> (page: ScreenWords?, step: String, took: TimeInterval) in
            _ = await before?.value
            guard self.key == source else { return (nil, "", 0) }
            // While it stood in line the step may have ended: then this is what it did.
            let began = Date(), at = self.step, p = await ScreenWords.read(s, whole: whole)
            return (p, at, Date().timeIntervalSince(began))
        }
        Self.line = Task { let took = await mine.value.took; try? await Task.sleep(for: .seconds(min(2, took))) }
        let (p, at, took) = await mine.value
        guard key == source else { return nil }
        asked = (at, Date(), took)
        if p != nil { pressed = s.call; if press != p?.press { press = p?.press } }
        return p
    }

    /// The same title, also when it counts something new: "(3) Inbox" is "Inbox".
    nonisolated static func same(_ a: String, _ b: String) -> Bool {
        func bare(_ s: String) -> String { s.replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }
        let (x, y) = (bare(a), bare(b))
        return !x.isEmpty && x == y
    }

    // MARK: its button

    /// Keep a Safari picture and its destination together across redirects and tab changes.
    func link(_ s: ScreenSeen) -> URL? {
        guard s.place == .safari, key == s.key, let address = capturedAddress?.nilIfEmpty else { return s.link }
        return ScreenSeen.link(for: address)
    }

    /// Opens the page in the side panel. Never in the browser it is open in: one without a window has nothing to bring to the front.
    func show(_ s: ScreenSeen) {
        if s.place == .panel { Task { await AppModel.shared.browsers.browser(for: chat, tab: s.spot).hands.bring(chat, tab: s.spot) } } else if let u = link(s) { Browsers.openBuiltIn(u, fromPreview: true) }
    }

    /// For the pictures and the checks: this one, and nothing is looked at.
    func pretend(_ i: CGImage?, open o: Bool, points p: CGSize? = nil, drawn d: Bool = false, press at: CGPoint? = nil, source: ScreenSeen? = nil, address: String? = nil) {
        demo = true
        key = source?.key ?? ""
        capturedAddress = address
        if let i { points = p ?? CGSize(width: i.width, height: i.height) }
        (image, open, drawn, press) = (i, o, d, at)
    }
}

/// A window of another program, as the window server has it.
struct ScreenWindow: Sendable {
    var id: CGWindowID, title: String, frame: CGRect
    /// Some of it can be seen. Browsers stop drawing a window that is covered or on another Space: its picture is old, or empty.
    var seen = false
    var size: CGSize { frame.size }

    private static func read(_ d: [String: Any]) -> (owner: String, window: ScreenWindow)? {
        guard let n = d[kCGWindowNumber as String] as? Int, let b = d[kCGWindowBounds as String] as? [String: CGFloat], let w = b["Width"], let h = b["Height"] else { return nil }
        return (d[kCGWindowOwnerName as String] as? String ?? "", ScreenWindow(id: CGWindowID(n), title: d[kCGWindowName as String] as? String ?? "", frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: w, height: h)))
    }

    static func find(_ s: ScreenSeen) -> ScreenWindow? {
        if s.place == .other {
            let l = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(s.window)) as? [[String: Any]] ?? []
            return l.lazy.compactMap(read).first?.window
        }
        // From the front to the back, only what is on a Space that shows.
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var over: [CGRect] = []
        for d in l {
            guard let (owner, w) = read(d) else { continue }
            if w.size.width > 200, w.size.height > 150, s.place == .safari ? Int(w.id) == s.window && owner == "Safari" : owner == "Google Chrome" && ScreenWatch.same(w.title, s.title) {
                var found = w
                found.seen = !covered(w.frame, by: over)
                return found
            }
            if (d[kCGWindowAlpha as String] as? Double ?? 1) > 0.95, (d[kCGWindowLayer as String] as? Int ?? 0) <= 8 { over.append(w.frame) }
        }
        return nil
    }

    /// Nothing of it is left to see, looked at in a grid of places.
    static func covered(_ f: CGRect, by over: [CGRect]) -> Bool {
        guard !over.isEmpty else { return false }
        for i in 0..<9 { for k in 0..<9 where !over.contains(where: { $0.contains(CGPoint(x: f.minX + f.width * (CGFloat(i) + 0.5) / 9, y: f.minY + f.height * (CGFloat(k) + 0.5) / 9)) }) { return false } }
        return true
    }

    /// One color all over: not drawn yet.
    static func empty(_ i: CGImage) -> Bool {
        let n = 24
        guard let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        c.interpolationQuality = .medium
        c.draw(i, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let d = c.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        // Without its edge: windows have round corners.
        var low = [255, 255, 255], high = [0, 0, 0]
        for y in 2..<(n - 2) { for x in 2..<(n - 2) { for k in 0..<3 { let v = Int(d[(y * n + x) * 4 + k]); low[k] = min(low[k], v); high[k] = max(high[k], v) } } }
        return (0..<3).allSatisfy { high[$0] - low[$0] < 4 }
    }

    /// Its picture without the browser's own bars when a tool said how large the page is in it. Nil when another page came meanwhile.
    static func shoot(_ w: ScreenWindow, page: CGSize?, pixels: Int) -> (image: CGImage, points: CGSize)? {
        guard let all = CGWindowListCreateImage(.null, .optionIncludingWindow, w.id, [.boundsIgnoreFraming, .nominalResolution]), all.width > 100, all.height > 100 else { return nil }
        let l = CGWindowListCopyWindowInfo(.optionIncludingWindow, w.id) as? [[String: Any]] ?? []
        guard l.lazy.compactMap(read).first?.window.title == w.title else { return nil }
        let r = part(CGSize(width: all.width, height: all.height), page: page)
        guard let cut = all.cropping(to: r), !empty(cut), let small = scaled(cut, to: pixels) else { return nil }
        return (small, r.size)
    }

    /// The page is at the bottom of its window, as wide as it, unless a sidebar stands beside it.
    static func part(_ window: CGSize, page: CGSize?) -> CGRect {
        guard let p = page, p.width <= window.width + 1, p.height < window.height, p.height > window.height * 0.5, p.width > window.width * 0.5 else { return CGRect(origin: .zero, size: window) }
        return CGRect(x: window.width - p.width, y: window.height - p.height, width: p.width, height: p.height)
    }

    static func scaled(_ i: CGImage, to pixels: Int) -> CGImage? {
        guard i.width > pixels else { return i }
        let h = max(1, i.height * pixels / i.width)
        guard let c = CGContext(data: nil, width: pixels, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(x: 0, y: 0, width: pixels, height: h))
        return c.makeImage()
    }
}

/// A Chrome without a window (the driver's own): its port gives the picture, beside whatever its agent does there.
@MainActor
enum ScreenPort {
    /// The driver's name for a tab: the beginning of Chrome's own id of it.
    nonisolated static func names(_ tab: String) -> Bool { tab.range(of: #"^c[0-9a-f]{5,}$"#, options: .regularExpression) != nil }

    /// Where such a Chrome may run: the chat's own, and the driver's folders with one in them.
    static func folders(_ known: String, in home: String = NSHomeDirectory() + "/.driver") -> [String] {
        let fm = FileManager.default, all = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted().map { home + "/" + $0 }
        return (known.isEmpty ? [] : [known]) + all.filter { $0 != known && fm.fileExists(atPath: $0 + "/DevToolsActivePort") }
    }

    /// `tab`: the driver's name for it; then it is that one or none. `sure`: several are at work there, so no page is better than another's.
    static func picture(_ folder: String, page: String, tab: String = "", sure: Bool = false) async -> CGImage? {
        guard let ws = await BrowserController.wsFromPortFile(folder + "/DevToolsActivePort"), let u = URL(string: ws) else { return nil }
        let line = CDPSocket(url: u)
        defer { line.close() }
        guard let all = try? await line.send("Target.getTargets", timeout: 4)["targetInfos"] as? [JSON] else { return nil }
        let pages = all.filter { $0.s("type") == "page" && $0.s("url")?.hasPrefix("devtools:") != true }
        var it: JSON?
        if names(tab) {
            let name = tab.dropFirst().lowercased()
            it = pages.first { $0.s("targetId")?.lowercased().hasPrefix(name) == true }
        } else {
            if !page.isEmpty { it = pages.first { $0.s("url") == page } }
            if it == nil, !sure { it = pages.first { $0.s("url")?.hasPrefix("http") == true || $0.s("url")?.hasPrefix("file") == true } }
        }
        guard let id = it?.s("targetId"), let own = try? await line.send("Target.attachToTarget", ["targetId": id, "flatten": true], timeout: 4).s("sessionId") else { return nil }
        let d = try? await line.send("Page.captureScreenshot", ["format": "jpeg", "quality": 65], session: own, timeout: 6).s("data").flatMap { Data(base64Encoded: $0) }
        _ = try? await line.send("Target.detachFromTarget", ["sessionId": own], timeout: 2)
        return d.flatMap { NSBitmapImageRep(data: $0)?.cgImage }
    }
}
