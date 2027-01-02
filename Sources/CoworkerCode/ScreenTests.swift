import SwiftUI
import AppKit
import WebKit

/// The live screen in a chat (ScreenAtWork.swift, ScreenCard.swift): where an agent is at work, whose page is in front, and its pictures.
@MainActor
enum ScreenTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        calls(check)
        scripts(check)
        pages(check)
        sizes(check)
        LaneTests.unitChecks(check)
    }

    private static func call(_ name: String, _ input: JSON = [:], out: String? = "ok", status: String = "done", ago: Double = 5) -> TItem { AgentShots.call(nil, name, input, out: out, status: status, ago: ago) }

    private static let opened = "Opened in w334:3: https://www.harbor.example/book\n\nURL: https://www.harbor.example/book\nTitle: Book a table | Harbor\nSafari · scroll 0 of 950, viewport 1728x950"

    private static func calls(_ check: (String, Bool, String) -> Void) {
        let s = AgentSession(provider: .claude, title: "s", accountId: "", cwd: "/tmp"), go = TItem(kind: .user, text: "go")
        s.state = .running
        func seen(_ items: [TItem]) -> ScreenSeen? { s.items = [go] + items; return ScreenAtWork.of(s) }
        let open = call("mcp__safari-browser__open", ["url": "https://harbor.example/book"], out: opened)
        let a = seen([open])
        check("screen: a page opened in Safari: its window, tab, address, title and size", a?.window == 334 && a?.tab == 3 && a?.url == "https://www.harbor.example/book" && a?.title == "Book a table | Harbor" && a?.page == CGSize(width: 1728, height: 950), "\(String(describing: a))")
        check("screen: said in words", a?.words == "Safari · harbor.example", a?.words ?? "none")
        let click = call("mcp__safari-browser__click", ["ref": "e20", "tab": "w334:3"], out: "clicked [e20] button \"Next\"\nNow at: https://www.harbor.example/book?step=2")
        let b = seen([open, click])
        check("screen: a click there says on what", b?.ref == "e20" && a?.ref == "", b?.ref ?? "none")
        check("screen: a click there: the new address, the window's size from before, and no title of another page", b?.url.hasSuffix("step=2") == true && b?.page?.height == 950 && b?.title == "" && b?.tab == 3, "\(String(describing: b))")
        let again = call("mcp__safari-browser__open", ["url": "https://other.example/"], out: nil, status: "running")
        let c = seen([open, again])
        check("screen: another page being opened: its address, and nothing of the one before", c?.url == "https://other.example/" && c?.window == 0 && c?.title == "", "\(String(describing: c))")
        let local = "http://localhost:7123/login?next=%2Faccount#email"
        let server = seen([call("mcp__safari-browser__open", ["url": local], out: nil, status: "running")])
        check("screen: localhost without a dot keeps its port, query and fragment", server?.link?.absoluteString == local, server?.url ?? "")
        let press = call("mcp__safari-browser__click", ["text": "Next"], out: nil, status: "running", ago: 1)
        s.items = [go, open, press]
        check("screen: the line says what is done there", Activity.describe(s, elapsed: 1).at(ScreenAtWork.of(s)).words == "Clicking “Next”", Activity.describe(s, elapsed: 1).at(ScreenAtWork.of(s)).words)
        check("screen: and the agent's own words once that is over", seen([open, click])?.doing == "", "")
        let ran = (0..<ScreenAtWork.most - 1).map { _ in call("Bash", ["command": "ls"]) }
        check("screen: it stays for a few calls elsewhere, then it is gone", seen([open] + ran) != nil && seen([open] + ran + [call("Bash", ["command": "ls"])]) == nil, "")
        check("screen: a long call elsewhere takes it away, a short one doesn't", seen([open, call("Bash", ["command": "npm test"], status: "running", ago: 40)]) == nil && seen([open, call("Bash", ["command": "ls"], status: "running", ago: 3)]) != nil, "")
        check("screen: not of the turn before, not when nothing works", seen([open, TItem(kind: .result), go]) == nil, "")
        check("screen: only a list of tabs or a page read without a browser is none", seen([call("mcp__safari-browser__tabs")]) == nil && seen([call("mcp__driver__fetch", ["url": "https://harbor.example"])]) == nil && seen([call("mcp__humanlike__gmail_search")]) == nil && seen([call("Read", ["file_path": "/a"])]) == nil, "")
        let chrome = seen([call("mcp__claude-in-chrome__computer", ["action": "left_click", "coordinate": [640, 200], "tabId": 7], out: "Clicked\nTab Context:\n- Executed on tabId: 7\n- Available tabs:\n  • tabId 5: \"Mail\" (https://mail.example/)\n  • tabId 7: \"Harbor (new)\" (https://harbor.example/a)")])
        check("screen: Chrome's extension: the tab it was on, and where it pressed", chrome?.place == .chrome && chrome?.title == "Harbor (new)" && chrome?.url == "https://harbor.example/a" && chrome?.point == CGPoint(x: 640, y: 200), "\(String(describing: chrome))")
        check("screen: Codex names its tools another way", seen([call("safari-browser.open", ["url": "https://harbor.example"], out: opened)])?.window == 334, "")
        var shot = call("mcp__computer-use__screenshot"); shot.meta["images"] = "/tmp/a.png"
        check("screen: the Mac itself, with the picture the tool gave", seen([shot])?.name == "This Mac" && seen([shot])?.picture == "/tmp/a.png", "")
        check("screen: the browser of the side panel", seen([call("mcp__coworker-code__browser_open", ["url": "https://harbor.example"])])?.place == .panel && seen([call("mcp__coworker-code__list_sessions")]) == nil, "")
        // The driver: one tool for several browsers. It says once which one it is at.
        let joined = call("mcp__driver__connect", ["browser": "chrome"], out: "Default backend: chrome\nchrome: {\"mode\":\"temp\"}"), page = call("mcp__driver__open", ["url": "http://127.0.0.1:7412/el"], out: "URL: http://127.0.0.1:7412/el\nTitle: Harbor\nChrome (temp) · scroll 0% of 4944px · 31 refs")
        check("screen: the driver at Chrome is not called Safari", seen([joined, page])?.words == "Chrome · 127.0.0.1:7412" && seen([joined, page, call("mcp__driver__js", ["code": "1"], out: "39")])?.words == "Chrome · 127.0.0.1:7412", "\(seen([joined, page])?.words ?? "none")")
        let tabbed = seen([joined, call("mcp__driver__open", ["url": "https://harbor.example/el"], out: "Opened in c4f2a1: https://harbor.example/el"), call("mcp__driver__click", ["ref": "e1", "tab": "c4f2a1"], out: nil, status: "running", ago: 1)])
        check("screen: the name of its tab says it too", tabbed?.place == .chrome && tabbed?.spot == "c4f2a1" && tabbed?.url == "https://harbor.example/el", "\(String(describing: tabbed))")
        check("screen: also after a message of yours", seen([joined, TItem(kind: .result), go, call("mcp__driver__js", ["code": "1"], out: "39")])?.place == .chrome, "")
        let app = seen([call("mcp__driver__snapshot", ["browser": "desktop"], out: "App: Notes (pid 87) · window \"Today\" id 3603 at 0,-1000 1280x800 · 33 refs"), call("mcp__driver__click", ["browser": "desktop", "ref": "a10"], out: "pressed [a10]")])
        check("screen: an app of the Mac, with its window", app?.words == "This Mac · Notes" && app?.window == 3603, "\(String(describing: app))")
        check("screen: the same from its picture's words", seen([call("mcp__driver__screenshot", ["browser": "desktop"], out: "Notes window 3603, 1280x800 points. x,y from this image go straight into click.")])?.window == 3603, "")
        let on = seen([open, TItem(kind: .result), go, call("mcp__safari-browser__eval_js", ["code": "return 1"], out: "1")])
        check("screen: it goes on in its tab after a message of yours", on?.window == 334 && on?.tab == 3 && on?.url == "https://www.harbor.example/book", "\(String(describing: on))")
        check("screen: a page being opened waits for its own tab", seen([open, again])?.opening == true && seen([open])?.opening == false, "")
        // The same call at work and over: what it did stands on the page only then.
        func act(_ status: String) -> ScreenSeen? { ScreenAtWork.read(AgentShots.call("screen-step", "mcp__driver__act", ["tab": "w334:3", "actions": [["op": "fill", "ref": "e4", "value": "4"], ["op": "click", "ref": "e9"], ["op": "wait", "ms": 200]]], out: status == "done" ? "ok" : nil, status: status, ago: 2)) }
        let works = act("running"), over = act("done")
        check("screen: the end of a step is looked at anew, as its begin is", works?.call == over?.call && works?.step != over?.step && over?.step == over?.call, "\(works?.step ?? "none") \(over?.step ?? "none")")
        check("screen: of several steps in one the pointer goes to the last that was at something", over?.ref == "e9", over?.ref ?? "none")
        func rests(_ new: Bool, _ busy: Bool, _ took: Double) -> Double { ScreenWatch.pause(new: new, busy: busy, took: took) }
        check("screen: Safari is asked again right after a step, seldom while nothing happens, and less often when it is slow",
              rests(true, false, 0.2) == 0.8 && rests(false, true, 0.2) == 3 && rests(false, false, 0.2) == 6 && rests(true, true, 2) == 4 && rests(false, true, 2) == 10 && rests(false, false, 9) == 15, "")
        s.state = .idle
        check("screen: none when the turn is over", seen([open]) == nil, "")
    }

    private static func scripts(_ check: (String, Bool, String) -> Void) {
        let work = "on run argv\n tell application \"Safari\"\n do JavaScript (item 5 of argv) in t\n end tell\nend run"
        let a = ScreenScripts.read(["osascript", "-e", work, "334", "4", "https://x.example/i/history", "4", "document.title"])
        check("screen: a script's step in Safari carries window, tab and address", a?.window == 334 && a?.tab == 4 && a?.url == "https://x.example/i/history" && a?.name == "Safari", "\(String(describing: a))")
        let b = ScreenScripts.read(["/usr/bin/osascript", "-e", work, "https://x.example/search?q=a", "334"])
        check("screen: one that opens a page in that window", b?.window == 334 && b?.tab == 0 && b?.url == "https://x.example/search?q=a", "\(String(describing: b))")
        check("screen: one that names the window itself", ScreenScripts.read(["osascript", "-e", "tell application \"Safari\" to get URL of tab 2 of window id 51"])?.window == 51, "")
        check("screen: one that only lists tabs, or is about another app, is none", ScreenScripts.read(["osascript", "-e", "tell application \"Safari\" to get name of every window"]) == nil && ScreenScripts.read(["osascript", "-e", "tell application \"Finder\" to activate", "1", "2"]) == nil && ScreenScripts.read(["osascript", "-"]) == nil, "")
        let c = ScreenScripts.read(["/x/chrome-headless-shell", "--headless", "--window-size=1200,800", "https://harbor.example/"])
        check("screen: a browser without a window, with its page", c?.name == "Browser" && c?.url == "https://harbor.example/" && c?.window == 0, "\(String(describing: c))")
        check("screen: not its helpers, nor a browser you use yourself", ScreenScripts.read(["/x/Google Chrome Helper", "--headless", "--type=renderer"]) == nil && ScreenScripts.read(["/x/Google Chrome", "https://harbor.example/"]) == nil, "")
        let kept = ScreenScripts.read(["/x/Google Chrome", "--headless=new", "--remote-debugging-port=0", "--user-data-dir=/tmp/drv 1", "about:blank"])
        check("screen: a Chrome without a window, with the folder its port is in", kept?.folder == "/tmp/drv 1", "\(String(describing: kept))")
        // A real script under a chat's process, found as while it works. It only waits: Safari is named in a comment.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "/usr/bin/osascript -e 'on run a\ndelay 20 -- tell application \"Safari\"\nend run' 334 4 https://x.example/i/history & wait"]
        p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try? p.run()
        var real: ScreenSeen?
        for _ in 0..<60 { real = ScreenScripts.scan(p.processIdentifier, since: Date()); if real != nil { break }; usleep(50_000) }
        let table = ProcStats.Table.read()
        for k in table.tree(p.processIdentifier).reversed() { kill(k, SIGTERM) }
        check("screen: a real script that runs for the chat is found with its page", real?.window == 334 && real?.tab == 4 && real?.url == "https://x.example/i/history", "\(String(describing: real))")
        // What a script is at goes before an older page, and an older page's details stay with it.
        let s = AgentSession(provider: .claude, title: "s", accountId: "", cwd: "/tmp")
        s.state = .running
        s.items = [TItem(kind: .user, text: "go"), call("mcp__safari-browser__open", ["url": "https://www.harbor.example/book"], out: opened, ago: 60), call("Bash", ["command": "node find.mjs"], status: "running", ago: 40)]
        ScreenScripts.last[s.id] = (a!, Date(), nil)
        check("screen: while a script is at a page, that page", ScreenAtWork.of(s)?.url == "https://x.example/i/history" && ScreenAtWork.of(s)?.title == "", "\(String(describing: ScreenAtWork.of(s)))")
        ScreenScripts.last[s.id] = (a!, Date().addingTimeInterval(-ScreenAtWork.rest - 1), nil)
        check("screen: some time after its last step it is gone", ScreenAtWork.of(s) == nil, "")
        ScreenScripts.last[s.id] = nil
    }

    private static func pages(_ check: (String, Bool, String) -> Void) {
        let f = CGRect(x: 0, y: 0, width: 900, height: 900)
        check("screen: a window is in sight until all of it is covered", !ScreenWindow.covered(f, by: []) && !ScreenWindow.covered(f, by: [CGRect(x: 0, y: 0, width: 900, height: 700)]) && ScreenWindow.covered(f, by: [CGRect(x: -5, y: 0, width: 500, height: 900), CGRect(x: 490, y: 0, width: 500, height: 900)]), "")
        let said = words(), drawn = said?.picture(720)
        check("screen: a page nobody sees, read from its words: size, paper, boxes and what was pressed", said?.size == CGSize(width: 1440, height: 900) && said?.boxes.count == 21 && said?.press == CGPoint(x: 1051, y: 676) && said?.front == false, "\(String(describing: said?.boxes.count))")
        check("screen: and drawn", drawn?.width == 720 && drawn?.height == 450 && !ScreenWindow.empty(drawn!), "\(String(describing: drawn?.width))")
        check("screen: an answer that is none", ScreenWords.parse([:]) == nil && ScreenWords.parse(["page": ["w": 0, "h": 0]]) == nil, "")
        let target = "http://localhost:7123/login?next=%2Faccount#email"
        let source = ScreenSeen(place: .safari, name: "Safari", window: 12, tab: 4)
        let captured = ScreenWords.parse(["window": 12, "tab": 4, "url": target, "page": ["w": 600, "h": 400] as JSON])
        let watch = ScreenWatch(UUID())
        watch.pretend(drawn, open: true, source: source, address: captured?.url)
        var other = source
        other.tab += 1
        check("screen: the address belongs only to the tab that supplied the picture", watch.link(source)?.absoluteString == target && watch.link(other) == nil, "")
        var unavailable = BrowserPageRequest(url: URL(string: target)!)
        let clean = unavailable.localPage == nil
        unavailable.state = .unavailable
        let exact = unavailable.localPage?.options["url"] == target
        unavailable.state = .failed
        let excluded = ["https://example.com/login", "http://localhost:7123/api/session", "file:///tmp/page.html", "javascript:void(0)"]
        check("screen: only a local page can fall back before a navigation was sent",
              clean && exact && unavailable.localPage == nil && excluded.allSatisfy { BrowserPageRequest(url: URL(string: $0)!, state: .unavailable).localPage == nil }, "")
        check("screen: colors as a page says them", ScreenWords.color("rgb(255, 0, 0)")?.components == [1, 0, 0, 1] && ScreenWords.color("rgba(0, 0, 0, 0.5)")?.alpha == 0.5 && ScreenWords.color("rgba(0, 0, 0, 0)") == nil && ScreenWords.color("") == nil, "")
        let plain = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        plain?.setFillColor(gray: 0.07, alpha: 1); plain?.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        check("screen: a picture of one color is none", plain?.makeImage().map(ScreenWindow.empty) == true, "")
        check("screen: a title that counts something new is the same title, an empty one is none", ScreenWatch.same("(3) Home / X", "Home / X") && ScreenWatch.same("(12+) Inbox", "(2) Inbox") && !ScreenWatch.same("", "") && !ScreenWatch.same("Home", "Search"), "")
        check("screen: the page without the browser's bars", ScreenWindow.part(CGSize(width: 1728, height: 1040), page: CGSize(width: 1728, height: 950)) == CGRect(x: 0, y: 90, width: 1728, height: 950), "")
        check("screen: the whole window when its size isn't known or can't be right", ScreenWindow.part(CGSize(width: 800, height: 600), page: nil).height == 600 && ScreenWindow.part(CGSize(width: 800, height: 600), page: CGSize(width: 1728, height: 950)).height == 600, "")
    }

    private static func sizes(_ check: (String, Bool, String) -> Void) {
        typealias L = ScreenLine<EmptyView>
        let wide = L.large(760, shape: 0.55), tight = L.large(370, shape: 0.55), phone = L.large(760, shape: 2.1)
        check("screen: large it is as wide as the text", wide.width == 760 && tight.width == 370 && L.large(2000, shape: 0.5).width == 824, "\(wide) \(tight)")
        let square = L.large(760, shape: 0.75)
        check("screen: a page of any shape fills it to its edges", abs(square.width * 0.75 - (square.height - ScreenFrame.bar)) < 1.5 && square.width < 760, "\(square)")
        check("screen: a phone's is no taller than a wide one may be", phone.height <= L.most + ScreenFrame.bar && phone.width < 300, "\(phone)")
        var at = ScreenSeen(place: .chrome, name: "Chrome")
        func link(_ u: String) -> String? { at.url = u; return at.link?.absoluteString }
        check("screen: what can be opened beside the chat is a site or a file that is there", link("https://harbor.example/book?a=1") == "https://harbor.example/book?a=1" && link("http://localhost:3000/") != nil && link("file:///etc/hosts") != nil
              && link("file:///none/here.html") == nil && link("about:blank") == nil && link("chrome://newtab/") == nil && link("") == nil, "")
        let v = ScreenSketchView(true)
        v.frame = CGRect(x: 0, y: 0, width: 136, height: 74)
        v.layoutSubtreeIfNeeded()
        func moving(_ l: CALayer) -> Int { (l.sublayers ?? []).reduce(l.animationKeys()?.isEmpty == false ? 1 : 0) { $0 + moving($1) } }
        check("screen: until there is a picture, a drawn page on which the pointer moves", (v.layer?.sublayers?.count ?? 0) > 8 && (LayerAnimView.still || moving(v.layer!) == 5), "\(moving(v.layer!))")
        v.show(false)
        check("screen: it stands still while the chat waits for you", moving(v.layer!) == 0, "\(moving(v.layer!))")
    }

    /// --screen-look OUT.png WINDOW TAB ADDRESS [PAGE-HEIGHT] (window 0: by its address): one look at a tab of the real Safari, as a chat takes it, and how long it took.
    static func live(_ a: [String]) async {
        var s = ScreenSeen(place: .safari, name: "Safari")
        (s.window, s.tab, s.url) = (Int(a[1]) ?? 0, Int(a[2]) ?? 0, a[3])
        if a[1] == "folder" { s = ScreenSeen(place: .chrome, name: "Chrome"); (s.folder, s.url) = (a[2], a[3]) }          // OUT.png folder DIR ADDRESS
        if a[1] == "app" { s = ScreenSeen(place: .other, name: "This Mac"); s.window = Int(a[2]) ?? 0 }                      // OUT.png app WINDOW -
        if a.count > 4, let h = Double(a[4]), let w = ScreenWindow.find(s) { s.page = CGSize(width: w.size.width, height: h) }
        let w = ScreenWatch(UUID())
        for n in 1...3 {
            let began = Date()
            _ = await w.look(s, pixels: 1648)
            let took = Date().timeIntervalSince(began)
            print(String(format: "look %d: %.2f s, %@, %@", n, took, w.image.map { "\($0.width) by \($0.height)" } ?? "no picture", w.drawn ? "drawn from its words" : "from the window"))
            try? await Task.sleep(for: .seconds(1))
        }
        if let i = w.image { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[0])) }
        exit(0)
    }

    /// A real click on it in a window (--window-test): large, and small again.
    static func clicks(_ click: (NSWindow, NSPoint) async -> Void, _ rest: (Double) async -> Void, _ check: (String, Bool, String) -> Void) async {
        let watch = ScreenWatch(UUID())
        var seen = ScreenSeen(place: .safari, name: "Safari")
        (seen.window, seen.tab) = (1, 1)
        let destination = "http://localhost:7123/login?next=%2Faccount#email"
        watch.pretend(page(CGSize(width: 1440, height: 900)), open: false, drawn: true, source: seen, address: destination)
        let host = NSHostingView(rootView: AnyView(ScreenLine(seen: seen, watch: watch) { Text("Reading the page") }.environment(\.readingWidth, 700).padding(10).frame(width: 720, height: 560, alignment: .topLeading)))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = host; w.orderBack(nil)
        await rest(0.6)
        await click(w, NSPoint(x: 80, y: 60)); await rest(0.8)
        let large = watch.open
        await click(w, NSPoint(x: 300, y: 250)); await rest(0.8)
        let small = !watch.open
        await click(w, NSPoint(x: 60, y: 15)); await rest(0.8)
        let bar = watch.open
        check("screen: a click makes it large, another one small again, also on its bar", large && small && bar, "\(large) \(small) \(bar)")
        var beside: [URL] = []
        Browsers.insteadBuiltIn = { beside.append($0) }
        await click(w, NSPoint(x: 691, y: 28)); await rest(0.4)
        Browsers.insteadBuiltIn = nil
        check("screen: the arrow opens the captured Safari address even when the tool gave only a tab, and stays large", beside.map(\.absoluteString) == [destination] && watch.open, "\(beside) \(watch.open)")
        w.close()
    }

    /// What a page says of its fields and its boxes to tick, asked in the engine that Safari has too. (--window-test)
    static func asked(_ rest: (Double) async -> Void, _ check: (String, Bool, String) -> Void) async {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: config)
        web.loadHTMLString("""
        <!doctype html><title>Join</title><body style="margin:20px;font:16px sans-serif">
        <p><input value="Harbor" data-mcp-ref="e1"> <input type=password value="hidden"></p>
        <p><input type=checkbox checked> News <input type=checkbox> Letters</p>
        <p><input type=radio name=a checked> Large <input type=radio name=a> Small <input type=checkbox checked style="appearance:none;width:20px;height:20px;background:rgb(200, 30, 30)"></p>
        """, baseURL: nil)
        var said = ""
        for _ in 0..<60 where !said.contains("Small") { await rest(0.1); said = (try? await web.evaluateJavaScript("(" + ScreenWords.page + ")('e1', true)")) as? String ?? "" }
        let p = JSONText.decode(said).flatMap { ScreenWords.parse(["page": $0] as JSON) }, boxes = p?.boxes ?? [], texts = boxes.filter { $0.kind == .words }.map(\.text)
        let blue = ScreenWords.color("rgb(0, 122, 255)"), red = ScreenWords.color("rgb(200, 30, 30)")
        let ticked = boxes.filter { $0.kind == .box && $0.color == blue }, empty = boxes.filter { $0.kind == .box && $0.edge == ScreenWords.color("rgba(128, 128, 128, 0.8)") }
        check("screen: a page tells what is typed and ticked, and never a password", texts.contains("Harbor") && !said.contains("hidden") && ticked.count == 2 && empty.count == 2 && texts.filter { $0 == "\u{2713}" }.count == 1, said.clipped(900))
        check("screen: a box the page draws itself keeps its own color, and the pointer goes to its field", boxes.filter { $0.color == red }.count == 1 && (p?.press?.x ?? 0) > 20 && (p?.press?.y ?? 0) > 20, "\(String(describing: p?.press))")
    }

    // MARK: the pictures (--look-shots DIR agents, LOOK_ONLY=screen)

    static func fill(_ s: AgentSession, _ name: String) {
        s.state = .running
        s.turnStart = Date().addingTimeInterval(-74)
        let phone = name == "screen-phone", tool = phone || name == "screen-tool", drawn = name.hasPrefix("screen-drawn")
        var open = call(phone ? "mcp__android-phone__screenshot" : "mcp__safari-browser__open", ["url": "https://www.harbor.example/book/friday?guests=4"], out: opened.replacingOccurrences(of: "/book", with: "/book/friday?guests=4"), ago: 40)
        if tool {
            let dir = LookDemo.root.appendingPathComponent("screens")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent(name + ".png")
            if let i = page(phone ? CGSize(width: 390, height: 844) : CGSize(width: 1440, height: 900)) { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: u) }
            open.meta["images"] = u.path
        }
        var click = call(phone ? "mcp__android-phone__click" : "mcp__safari-browser__click_xy", phone ? ["x": 195, "y": 640, "description": "Tap the table by the window"] : ["x": 1060, "y": 560, "description": "Pick the table by the window"], out: nil, status: "running", ago: 6)
        if drawn { click = call("mcp__safari-browser__navigate", ["url": "https://www.harbor.example/book/friday", "description": "Open Friday's tables"], out: nil, status: "running", ago: 3) }
        if name.hasPrefix("screen-words"), let p = words() {
            click = call("mcp__safari-browser__click", ["ref": "e14", "description": "Pick the table by the window"], out: nil, status: "running", ago: 6)
            ScreenWatch.of(s.id).pretend(p.picture(1648), open: name.hasSuffix("large"), points: p.size, drawn: true, press: p.press)
        }
        s.items = [TItem(kind: .user, text: "Book the table by the window for four on Friday, if it is still free."),
                   TItem(kind: .assistant, text: "I'll look at Friday on the booking page and pick that table."), open, click]
        if name.hasPrefix("screen-words") { return }
        if !tool { ScreenWatch.of(s.id).pretend(drawn ? nil : page(CGSize(width: 1440, height: 900)), open: name.hasSuffix("large")) } else { ScreenWatch.of(s.id).pretend(nil, open: phone) }
    }

    /// The same page as Safari tells it.
    private static func words() -> ScreenWords? {
        var out: [[Any]] = [["b", 0, 0, 1440, 84, "rgb(247, 247, 248)", 0, ""], ["t", 64, 26, 90, 32, "rgb(29, 29, 31)", 26, 700, "Harbor"], ["t", 1190, 32, 50, 22, "rgb(29, 29, 31)", 17, 400, "Menu"], ["t", 1262, 32, 60, 22, "rgb(29, 29, 31)", 17, 400, "Rooms"], ["t", 1336, 32, 44, 22, "rgb(29, 29, 31)", 17, 400, "Book"],
                            ["t", 64, 130, 520, 58, "rgb(29, 29, 31)", 46, 700, "Friday, table for four"], ["t", 64, 206, 520, 54, "rgb(110, 110, 115)", 19, 400, "The kitchen is open until eleven. Tables are held for a quarter of an hour, so please call when you are late."]]
        for (i, n) in ["At the bar", "In the garden", "By the window"].enumerated() {
            let x = 64 + i * 448
            out += [["b", x, 300, 416, 420, "rgb(255, 255, 255)", 14, "rgb(220, 220, 224)"], ["i", x + 16, 316, 384, 230, "", 10, ""], ["t", x + 16, 566, 200, 28, "rgb(29, 29, 31)", 21, 600, n], ["t", x + 16, 602, 160, 24, "rgb(110, 110, 115)", 17, 400, "Free from 19:00"]]
        }
        out += [["b", 976, 654, 150, 44, "rgb(10, 124, 255)", 22, ""], ["t", 1018, 665, 66, 22, "rgb(255, 255, 255)", 17, 600, "Choose"]]
        return ScreenWords.parse(["front": false, "page": ["w": 1440, "h": 900, "paper": "rgb(255, 255, 255)", "press": [1051, 676], "out": out] as JSON])
    }

    /// The made-up booking page.
    private static func page(_ size: CGSize) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        let tall = size.height > size.width, w = size.width, h = size.height
        let view = VStack(alignment: .leading, spacing: 24) {
            HStack { Text("Harbor").font(.system(size: 26, weight: .bold)); Spacer(); if !tall { Text("Menu     Rooms     Book").font(.system(size: 17)) } }
            Text("Friday, table for four").font(.system(size: tall ? 30 : 46, weight: .bold)).padding(.top, 14)
            Text("The kitchen is open until eleven.").font(.system(size: 19)).foregroundColor(.gray)
            let cards = Group {
                ForEach(0..<3, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 14).fill([Color.orange, .green, .blue][i].opacity(0.28)).frame(height: tall ? 80 : 260)
                        Text(["At the bar", "In the garden", "By the window"][i]).font(.system(size: 21, weight: .semibold))
                        if !tall { Text("Free from 19:00").font(.system(size: 17)).foregroundColor(.gray) }
                    }
                }
            }
            if tall { VStack(alignment: .leading, spacing: 18) { cards } } else { HStack(spacing: 28) { cards } }
            Spacer()
        }
        .foregroundColor(.black).padding(tall ? 28 : 64).frame(width: w, height: h, alignment: .topLeading).background(Color.white).environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.cgImage
    }
}
