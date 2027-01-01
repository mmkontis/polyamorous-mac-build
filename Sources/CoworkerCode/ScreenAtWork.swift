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
    /// Safari's own numbers: its window is one of the Mac's windows, by the same number.
    var window = 0, tab = 0
    var url = "", title = ""
    /// The part of the window the page is in, when a tool said so.
    var page: CGSize?
    /// The newest picture a tool gave of it.
    var picture: String?
    /// Where it pressed last, in the picture's own points; or on what, by the driver's name for it ("e20").
    var point: CGPoint?
    var ref = ""
    /// The call this was read from, and while it runs what it does: "Clicking “Next”".
    var call = "", doing = ""
    /// The folder of a Chrome without a window, whose port gives its picture.
    var folder = ""
    /// The driver didn't say which browser it was at: an earlier step did.
    var guessed = false
    /// The page is only being opened: where it will stand isn't known yet.
    var opening = false

    /// Which page a picture is of: another one, and the old picture goes.
    var key: String { "\(name)|\(window)|\(tab)|\(ToolStyle.site(url))" }

    /// "Safari · example.com"
    var words: String {
        let site = !url.isEmpty && !url.hasPrefix("about:") ? ToolStyle.site(url) : place == .other ? title : ""
        return site.isEmpty ? name : name + " · " + site
    }

    /// What an earlier call there knew and this one doesn't say.
    mutating func fill(from old: ScreenSeen) {
        guard old.name == name, window == 0 || old.window == 0 || (window, tab) == (old.window, old.tab) else { return }
        if window == 0 { (window, tab) = (old.window, old.tab) }
        if url.isEmpty { url = old.url }
        if title.isEmpty, old.url.isEmpty || old.url == url { title = old.title }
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

    /// The screen of this turn, nil when it isn't at one.
    static func of(_ s: AgentSession, now: Date = Date()) -> ScreenSeen? {
        guard s.state.busy || s.background > 0 else { return nil }
        var seen: ScreenSeen?, at = Date.distantPast, others = 0, opened = false
        walk: for t in s.latest(80).reversed() where t.parent == nil {
            if t.kind == .user || t.kind == .result { break }
            guard t.kind == .tool, !ToolStyle.isPlumbing(t.toolName) else { continue }
            if let c = read(t) {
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
            if one.guessed || one.window == 0 && !opened && one.place != .panel { settle(&one, s) }
            one.opening = opened && one.window == 0 && one.place == .safari
            if one.place == .chrome { one.folder = ScreenScripts.folders[s.id] ?? "" }
            seen = one
        }
        if let script = ScreenScripts.last[s.id], now.timeIntervalSince(script.at) < rest, script.at > at.addingTimeInterval(2) || seen == nil {
            var one = script.seen
            if let seen { one.fill(from: seen) }
            seen = one
        }
        // The page stands right beside the chat already.
        if let found = seen, found.place == .panel, beside(s.id) { return nil }
        return seen
    }

    /// So far back it looks for the tab it goes on with: the chat went on after a message of yours, and a tool says only at first where it is.
    static let back = 400
    private static var settled = RecentCache<String, ScreenSeen>(60)

    private static func settle(_ one: inout ScreenSeen, _ s: AgentSession) {
        let key = "\(one.call)|\(one.window)|\(one.url)|\(one.doing.isEmpty)"
        if let k = settled[key] { one = k; return }
        let rows = s.latest(back)
        if one.guessed {
            for t in rows.reversed() where t.kind == .tool && t.parent == nil {
                guard let b = browser(t) else { continue }
                if b != one.place { (one.place, one.name) = (b, b == .chrome ? "Chrome" : b == .safari ? "Safari" : "This Mac") }
                break
            }
            one.guessed = false
        }
        if one.window == 0 {
            for t in rows.reversed() where t.kind == .tool && t.parent == nil && t.id != one.call {
                guard let old = read(t), old.name == one.name, old.place == .chrome ? !old.url.isEmpty : old.window > 0 else { continue }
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
        return out.contains("\nChrome (") ? .chrome : out.contains("\nSafari ·") || out.contains("Opened in w") ? .safari : nil
    }

    /// The side panel shows this chat's page now.
    static func beside(_ chat: UUID) -> Bool {
        let m = AppModel.shared
        guard m.showDock, m.dockTab == .browser, let t = m.browser.hands.tabs[chat] else { return false }
        return m.browser.active == t
    }

    private static func opens(_ t: TItem) -> Bool {
        guard let tool = ToolStyle.serverTool(t.toolName)?.tool.lowercased() else { return false }
        return ["open", "new_tab", "new_page", "browser_open", "tabs_create", "tabs_create_mcp"].contains(tool)
    }

    // MARK: one call

    private static var known = RecentCache<String, ScreenSeen?>(160)

    static func read(_ t: TItem) -> ScreenSeen? {
        guard !["denied", "pending"].contains(t.status ?? "") else { return nil }
        let key = "\(t.id)|\(t.status ?? "")|\(t.toolInput?.utf8.count ?? 0)|\(t.toolOutput?.utf8.count ?? 0)"
        if let k = known[key] { return k }
        let s = parse(t)
        known[key] = .some(s)
        return s
    }

    /// Asked of a browser, but not at a page of it.
    private static let aside: Set<String> = ["fetch", "connect", "downloads", "tabs", "list_pages", "tabs_context", "tabs_context_mcp", "list_connected_browsers", "select_browser", "switch_browser", "browser_tabs"]

    private static func parse(_ t: TItem) -> ScreenSeen? {
        guard let (server, tool) = ToolStyle.serverTool(t.toolName), !aside.contains(tool.lowercased()) else { return nil }
        let j = t.toolInput.flatMap(JSONText.decode), low = server.lowercased(), out = String((t.toolOutput ?? "").prefix(3000))
        guard var s = place(low, tool.lowercased(), j) else { return nil }
        s.call = t.id
        if t.status == "running", let d = ToolStyle.words(t.toolName, j)?.deed.doing { s.doing = d.prefix(1).uppercased() + d.dropFirst() }
        s.picture = Attachments.paths(t).last
        if server.lowercased() == "driver", j?.s("browser") == nil {
            if let b = browser(t) { if b == .chrome { (s.place, s.name) = (.chrome, "Chrome") } } else { s.guessed = true }
        }
        // An app of the Mac, by the driver: "App: Notes (pid 87) · window "Today" id 3603", "Notes window 3603, 1280x800 points".
        if s.place == .other, let m = match(#"App: (.+?) \(pid \d+\)[^\n]*?window "[^\n]*?" id (\d+)"#, out) ?? match(#"(?m)^(.+) window (\d+), \d+x\d+ points"#, out) { (s.title, s.window) = (m[0], Int(m[1]) ?? 0) }
        for said in [j?.s("tab") ?? "", out] where s.window == 0 && s.place == .safari {
            if let m = match(#"\bw(\d+):(\d+)\b"#, said) { (s.window, s.tab) = (Int(m[0]) ?? 0, Int(m[1]) ?? 0) }
        }
        // Chrome's extension lists its tabs after every step, and says on which one it was.
        if let on = match(#"Executed on tabId: (\d+)"#, out)?.first, let m = match("tabId \(on): \"(.*?)\" \\((\\S+?)\\)", out) { (s.title, s.url) = (m[0], m[1]) }
        if s.url.isEmpty, let m = match(#"(?m)^(?:- Page |)(?:URL|Now at): ?(\S+)"#, out) ?? match(#"(?:Opened in|Target:) w\d+:\d+:? +(\S+)"#, out) { s.url = m[0] }
        if s.url.isEmpty, let u = j?.s("url")?.trimmed, u.contains("."), !u.contains(" ") { s.url = u }
        if s.title.isEmpty, let m = match(#"(?m)^(?:- Page |)Title: ?(.+)$"#, out) { s.title = m[0].trimmed }
        if let m = match(#"[Vv]iewport (\d+)x(\d+)"#, out), let w = Double(m[0]), let h = Double(m[1]), w > 100, h > 100 { s.page = CGSize(width: w, height: h) }
        s.point = point(j)
        if s.place == .safari, let r = j?.s("ref"), r.range(of: #"^e\d+$"#, options: .regularExpression) != nil { s.ref = r }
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
        return (j["steps"] as? [JSON])?.last { $0.n("x") != nil && $0.n("y") != nil }.flatMap { point($0) }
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
    static var last: [UUID: (seen: ScreenSeen, at: Date)] = [:]
    /// The folder of the Chrome without a window that a chat's driver has running.
    static var folders: [UUID: String] = [:]
    private static var looking: Set<UUID> = []

    /// Looks once, while a command of the chat runs. Off the main thread: it reads the Mac's list of processes.
    static func look(_ s: AgentSession) async {
        guard s.state.busy || s.background > 0, let pid = ActivityMonitor.shared.pid(s), !looking.contains(s.id) else { return }
        let runs = s.latest(60).filter { $0.kind == .tool && $0.status == "running" && ToolStyle.kind($0) == .command }
        // The driver's own Chrome runs on from call to call.
        let chrome = runs.isEmpty && ScreenAtWork.of(s)?.place == .chrome
        if chrome, let f = folders[s.id], FileManager.default.fileExists(atPath: f + "/DevToolsActivePort") { return }
        guard let since = chrome ? .distantPast : runs.map(\.at).min() else { return }
        looking.insert(s.id)
        defer { looking.remove(s.id) }
        let found = await Task.detached(priority: .utility) { scan(pid, since: since) }.value
        if let f = found?.folder, !f.isEmpty { folders[s.id] = f }
        guard var found, !chrome else { return }
        if let old = last[s.id]?.seen { found.fill(from: old) }
        if last.count > 40 { last = last.filter { Date().timeIntervalSince($0.value.at) < ScreenAtWork.rest } }
        last[s.id] = (found, Date())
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

/// The live picture of one chat's screen. It is made from the window itself where it is in sight on any display, else from the page's
/// words. It never takes the focus and never moves a tab, and nothing of it is written to disk.
@MainActor
final class ScreenWatch: ObservableObject {
    private static var all: [UUID: ScreenWatch] = [:]
    static func of(_ chat: UUID) -> ScreenWatch {
        if let w = all[chat] { return w }
        let w = ScreenWatch(chat)
        all[chat] = w
        return w
    }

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
    /// The chat's line with it is on a page now.
    var inLine = false
    private var key = ""
    private var looking = false, demo = false
    init(_ chat: UUID) { self.chat = chat }

    /// macOS lets the app see other programs' windows (Screen Recording). Only looked at, never asked for: without it pages are drawn.
    private static var allowed: (yes: Bool, at: Date)?
    static var mayLook: Bool {
        if let a = allowed, Date().timeIntervalSince(a.at) < 20 { return a.yes }
        let yes = CGPreflightScreenCaptureAccess()
        allowed = (yes, Date())
        return yes
    }

    /// One look. Says how long it took: a slow Mac is looked at less often.
    func look(_ s: ScreenSeen, pixels: Int) async -> TimeInterval {
        guard !demo else { return 0 }
        if key != s.key { key = s.key; (asked, press, pressed) = (nil, nil, ""); if image != nil { (image, drawn) = (nil, false) } }
        // A test run has no window to be seen.
        guard !looking, NSApp.occlusionState.contains(.visible) || Lifecycle.developerRun else { return 0 }
        looking = true
        defer { looking = false }
        let began = Date()
        switch s.place {
        case _ where !s.folder.isEmpty:
            if let i = await ScreenPort.picture(s.folder, page: s.url), key == s.key { put(i, CGSize(width: i.width, height: i.height), drawn: false) }
        case .other where s.window > 0 && Self.mayLook:
            // Apps of the Mac draw their windows also when they are covered.
            if let w = await window(s) { _ = await shoot(w, s, pixels) }
        case .panel:
            if let i = await AppModel.shared.browser.hands.glimpse(chat), key == s.key { put(i, CGSize(width: i.width, height: i.height), drawn: false) }
        case .chrome where !s.title.isEmpty && Self.mayLook:
            if let w = await window(s), w.seen { _ = await shoot(w, s, pixels) }
        case .safari where !s.opening && (s.window > 0 || !s.url.isEmpty): await safari(s, pixels)
        default: break
        }
        return Date().timeIntervalSince(began)
    }

    private func window(_ s: ScreenSeen) async -> ScreenWindow? { await Task.detached(priority: .utility) { ScreenWindow.find(s) }.value }

    private func shoot(_ w: ScreenWindow, _ s: ScreenSeen, _ pixels: Int) async -> Bool {
        guard let shot = await Task.detached(priority: .utility, operation: { ScreenWindow.shoot(w, page: s.page, pixels: pixels) }).value, key == s.key else { return false }
        put(shot.image, shot.points, drawn: false)
        return true
    }

    private func put(_ i: CGImage, _ size: CGSize, drawn d: Bool) {
        points = size
        image = i
        if drawn != d { drawn = d }
    }

    /// Gone from one of its two places, the chat's line and the middle of the window: in neither, and it is let go of.
    func left() { if !inLine, !ScreenMiddle.shared.isOf(chat) { forget() } }

    /// Off the page: nothing of it is kept.
    func forget() { if !demo { (image, drawn, press, key, asked) = (nil, false, nil, "", nil) } }

    // MARK: Safari

    /// Agents share one window, each with tabs of its own, so the page in it may be another chat's. Its title says so at once; when that
    /// doesn't settle it, or nobody sees the window, Safari itself is asked, seldom, for it answers slowly while scripts keep it busy.
    private var answer: (title: String, page: String, yes: Bool, at: Date)?
    private var asked: (call: String, at: Date, took: TimeInterval)?
    private var pressed = ""
    /// Where Safari has a page that only its address was known of.
    private var found: (key: String, window: Int, tab: Int)?

    private func safari(_ said: ScreenSeen, _ pixels: Int) async {
        var s = said
        if s.window == 0, let f = found, f.key == s.key { (s.window, s.tab) = (f.window, f.tab) }
        let w = Self.mayLook ? await window(s) : nil, page = "\(s.window)|\(s.tab)|\(s.url)"
        guard key == s.key else { return }
        if let w, w.seen, Self.same(w.title, s.title) || answer.map({ $0.yes && $0.title == w.title && $0.page == page && Date().timeIntervalSince($0.at) < 20 }) == true, await shoot(w, s, pixels) {
            // The picture has it all but the place of what was pressed.
            if !s.ref.isEmpty, pressed != s.call, due(s) { await read(s, whole: false) }
            return
        }
        guard key == s.key, due(s), let p = await read(s, whole: true) else { return }
        answer = (w?.title ?? "", page, p.front, Date())
        if said.window == 0, p.window > 0 { found = (said.key, p.window, p.tab) }
        if p.front, let w, w.seen, await shoot(w, s, pixels) { return }
        // A page that has nothing on it yet says nothing.
        guard !p.boxes.isEmpty, let i = await Task.detached(priority: .utility, operation: { p.picture(pixels) }).value, key == s.key else { return }
        put(i, p.size, drawn: true)
    }

    /// After each of its steps, else every few seconds, and never more than a fifth of the time.
    private func due(_ s: ScreenSeen) -> Bool {
        guard let a = asked else { return true }
        let since = Date().timeIntervalSince(a.at)
        return since > max(a.call != s.call ? 1.5 : open || ScreenMiddle.shared.isOf(chat) ? 4 : 8, a.took * 5)
    }

    @discardableResult
    private func read(_ s: ScreenSeen, whole: Bool) async -> ScreenWords? {
        let began = Date(), p = await ScreenWords.read(s, whole: whole)
        guard key == s.key else { return nil }
        asked = (s.call, Date(), Date().timeIntervalSince(began))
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

    /// The Chrome with windows, not a copy a program started without one: brought to the front, that one shows nothing.
    private static var chrome: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first { !$0.isTerminated && !Browsers.hidden(ProcStats.args($0.processIdentifier)) }
    }

    /// There is a window of it to bring to the front.
    func canShow(_ s: ScreenSeen) -> Bool {
        switch s.place {
        case .safari: return !s.opening && (s.window > 0 || found?.key == s.key)
        case .chrome: return s.folder.isEmpty && Self.chrome != nil
        case .panel, .other: return false
        }
    }

    /// Brings the page itself in front, because you asked for it.
    func show(_ s: ScreenSeen) {
        switch s.place {
        case .panel: Task { await AppModel.shared.browser.hands.bring(chat) }
        case .safari where s.window > 0 || found?.key == s.key:
            let s = s.window > 0 ? (s.window, s.tab) : (found?.window ?? 0, found?.tab ?? 0)
            let script = "on run a\ntell application \"Safari\"\nset w to window id ((item 1 of a) as integer)\nset n to (item 2 of a) as integer\nif n > 0 and n is not greater than (count of tabs of w) then set current tab of w to tab n of w\nif miniaturized of w then set miniaturized of w to false\nset index of w to 1\nactivate\nend tell\nend run"
            Task { _ = await Shell.run("/usr/bin/osascript", ["-e", script, String(s.0), String(s.1)], timeout: 20) }
        case .chrome: Self.chrome?.activate()
        default: break
        }
    }

    /// For the pictures and the checks: this one, and nothing is looked at.
    func pretend(_ i: CGImage?, open o: Bool, points p: CGSize? = nil, drawn d: Bool = false, press at: CGPoint? = nil) {
        demo = true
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
        // In the middle of the window it is larger than the page's own points: then with all the pixels the display has.
        let sharp = pixels > 1700
        guard let all = CGWindowListCreateImage(.null, .optionIncludingWindow, w.id, [.boundsIgnoreFraming, sharp ? .bestResolution : .nominalResolution]), all.width > 100, all.height > 100 else { return nil }
        let k = sharp ? max(1, (CGFloat(all.width) / max(1, w.size.width)).rounded()) : 1
        let l = CGWindowListCopyWindowInfo(.optionIncludingWindow, w.id) as? [[String: Any]] ?? []
        guard l.lazy.compactMap(read).first?.window.title == w.title else { return nil }
        let r = part(CGSize(width: CGFloat(all.width) / k, height: CGFloat(all.height) / k), page: page)
        guard let cut = all.cropping(to: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k)), !empty(cut), let small = scaled(cut, to: pixels) else { return nil }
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
    static func picture(_ folder: String, page: String) async -> CGImage? {
        guard let ws = await BrowserController.wsFromPortFile(folder + "/DevToolsActivePort"), let u = URL(string: ws) else { return nil }
        let line = CDPSocket(url: u)
        defer { line.close() }
        guard let all = try? await line.send("Target.getTargets", timeout: 4)["targetInfos"] as? [JSON] else { return nil }
        let pages = all.filter { $0.s("type") == "page" && $0.s("url")?.hasPrefix("devtools:") != true }
        let one = pages.first { !page.isEmpty && $0.s("url") == page } ?? pages.first { $0.s("url")?.hasPrefix("http") == true || $0.s("url")?.hasPrefix("file") == true }
        guard let id = one?.s("targetId"), let own = try? await line.send("Target.attachToTarget", ["targetId": id, "flatten": true], timeout: 4).s("sessionId") else { return nil }
        let d = try? await line.send("Page.captureScreenshot", ["format": "jpeg", "quality": 65], session: own, timeout: 6).s("data").flatMap { Data(base64Encoded: $0) }
        _ = try? await line.send("Target.detachFromTarget", ["sessionId": own], timeout: 2)
        return d.flatMap { NSBitmapImageRep(data: $0)?.cgImage }
    }
}
