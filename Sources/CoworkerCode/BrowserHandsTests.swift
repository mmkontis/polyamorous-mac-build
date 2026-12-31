import AppKit

/// What a chat does in the side panel's browser (BrowserHands.swift): its words, and a real Chrome without a window on pages of our own.
@MainActor
enum BrowserHandsTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let a = { (s: String) in BrowserTools.address(s)?.absoluteString ?? "none" }
        let given = ["example.com", "https://example.com/a?b=1#c", "localhost:3000/shop", "127.0.0.1:8080", "http://localhost:5173", "192.168.1.20:80", "example.com:8443/x", "shop.localhost:1355"]
        let want = ["https://example.com", "https://example.com/a?b=1#c", "http://localhost:3000/shop", "http://127.0.0.1:8080", "http://localhost:5173", "http://192.168.1.20:80", "https://example.com:8443/x", "http://shop.localhost:1355"]
        check("browser: a site, a server on this Mac and a whole address are read as meant", given.map(a) == want, "\(given.map(a))")
        let f = NSTemporaryDirectory() + "cc hands.html"
        try? "<p>x</p>".write(toFile: f, atomically: true, encoding: .utf8)
        check("browser: a file by its path, with what follows its name", BrowserTools.address(f)?.isFileURL == true && BrowserTools.address(f)?.path == f
              && BrowserTools.address(f + "?mode=2#end")?.query == "mode=2" && BrowserTools.address(f + "?mode=2#end")?.path == f, a(f + "?mode=2#end"))
        check("browser: scripts, the browser's own pages and plain words are no address", ["javascript:alert(1)", "chrome://settings", "data:text/html,x", "mailto:a@example.com", "the shop", ""].allSatisfy { BrowserTools.address($0) == nil }, "")

        check("browser: keys by their names", BrowserTools.key("Enter")?.text == "\r" && BrowserTools.key("esc")?.vk == 27 && BrowserTools.key("ArrowDown")?.code == "ArrowDown"
              && BrowserTools.key("Shift+Tab") == .init(key: "Tab", code: "Tab", vk: 9, text: nil, held: 8) && BrowserTools.key("a") == .init(key: "a", code: "KeyA", vk: 65, text: "a", held: 0), "")
        check("browser: held keys type nothing, and no key is no key", BrowserTools.key("Meta+a")?.text == nil && BrowserTools.key("Meta+a")?.held == 4 && BrowserTools.key("Shift+a")?.text == "A"
              && BrowserTools.key("Fly") == nil && BrowserTools.key("") == nil && BrowserTools.key("Hyper+a") == nil, "")

        typealias B = BrowserController
        check("browser: the panel goes along with the page in view, not with one a chat opens out of sight", B.follows(opener: "a", active: "a", making: false, ready: true) && !B.follows(opener: "b", active: "a", making: false, ready: true)
              && !B.follows(opener: nil, active: "a", making: true, ready: true) && B.follows(opener: nil, active: "a", making: false, ready: true) && !B.follows(opener: nil, active: nil, making: false, ready: false), "")
        check("browser: a call with waits in it is waited for longer", BrowserTools.patience([:]) == 45 && BrowserTools.patience(["steps": [["do": "wait", "text": "x"], ["do": "wait", "seconds": 20], ["do": "wait", "seconds": 900]] as [JSON]]) == 105, "")
        let words = BrowserTools.hint + BrowserTools.tools.map { JSONText.encode($0) }.joined()
        check("browser: every chat is told of it, without long dashes", CoworkerMCP.tools.compactMap { $0.s("name") }.filter(BrowserTools.names.contains).count == 3 && !words.contains("\u{2014}") && !words.contains("\u{2013}"), "")
        typealias M = BrowserMedia
        check("browser: a permission is for a site, whatever page of it", M.origin("https://example.com/a?b=1#c") == "https://example.com" && M.origin("http://localhost:3000/x") == "http://localhost:3000"
              && M.origin("http://[::1]:3000/") == "http://[::1]:3000" && M.origin("file:///tmp/a.html") == "file://" && M.origin("about:blank") == nil && M.origin("") == nil, "\(M.origin("http://[::1]:3000/") ?? "none")")
        let site = "https://" + UUID().uuidString.lowercased() + ".example"
        M.remember(site, ["microphone"]); M.remember("file://", ["microphone"])
        check("browser: a site allowed once isn't asked about again, for that and nothing more", M.allowed(site, ["microphone"]) && !M.allowed(site, ["microphone", "camera"]) && !M.allowed(site + ":81", ["microphone"])
              && !M.allowed("file://", ["microphone"]), "")
        M.forget(site)
        check("browser: and is again once you take it back", !M.allowed(site, ["microphone"]), "")
        check("browser: a file is said by its name", ToolStyle.site("/Users/someone/a/page.html") == "page.html" && BrowserTools.line("click", "Send") == "Clicks “Send”", "")
    }

    private static let form = """
    <!doctype html><title>Order form</title><h1>Order</h1><label>Name <input id=name></label> <label>Secret <input type=password></label>
    <label>Plan <select id=plan><option>Basic</option><option>Team</option><option>Pro</option></select></label> <label><input type=checkbox id=ok> Agree</label>
    <div style="height:1800px"></div><button id=go>Submit</button> <p id=out></p> <a href="report.html" target="_blank">Open report</a> <button id=ask>Remove</button>
    <script>go.onclick=()=>{setTimeout(()=>{out.textContent='Confirmation: '+document.getElementById('name').value+' '+plan.value+' '+ok.checked},400)};
    ask.onclick=()=>{ask.textContent=confirm('Remove it?')?'Removed':'Kept'}</script>
    """

    private static let caller = """
    <!doctype html><title>Call</title><button id=call style="position:fixed;inset:0;width:100%;height:60%">Call</button><script>
    call.onclick=async()=>{document.title='asked';try{const s=await navigator.mediaDevices.getUserMedia({audio:true});document.title='hears '+s.getAudioTracks()[0].readyState}catch(e){document.title=e.name}}</script>
    """

    /// A page that wants the microphone, with Chrome's made-up one: asked about when a chat presses its button, given at once when you do.
    private static func media(_ check: (String, Bool, String) -> Void, _ b: BrowserController, folder: String) async {
        func until(_ s: Double = 8, _ yes: () -> Bool) async { let end = Date().addingTimeInterval(s); while !yes(), Date() < end { try? await Task.sleep(for: .seconds(0.05)) } }
        func title() async -> String { await b.evaluate("document.title") as? String ?? "no page" }
        func ends() async -> String { for _ in 0..<120 { let t = await title(); if t != "asked", t != "Call" { return t }; try? await Task.sleep(for: .seconds(0.05)) }; return await title() }
        await b.open(URL(fileURLWithPath: folder + "/call.html"))
        await until { b.address.hasSuffix("call.html") && b.title == "Call" }
        _ = await b.evaluate("call.click()")
        await until { b.ask != nil }
        let held = await title()
        check("microphone: a page that wants it by itself is asked about, and waits", b.ask?.line == "call.html wants the microphone" && held == "asked", "\(b.ask?.line ?? "no question") \(held)")
        b.answerMedia(false)
        let no = await ends()
        check("microphone: No is a no for the page", no == "NotAllowedError" && b.ask == nil, no)
        _ = await b.evaluate("call.click()")
        await until { b.ask != nil }
        b.answerMedia(true)
        let yes = await ends()
        check("microphone: Allow turns it on, also after a no", yes == "hears live" && b.ask == nil, yes)
        await b.reload()
        await until { b.title == "Call" && !b.loading }
        try? await Task.sleep(for: .seconds(0.4))
        for t in ["mousePressed", "mouseReleased"] { b.mouse(t, x: 60, y: 60) }
        let own = await ends()
        check("microphone: your own press in a page of this Mac is the answer", own == "hears live" && b.ask == nil, "\(own) \(b.ask?.line ?? "")")
    }

    /// The whole way with a real browser: opened from one chat and seen, used there, and another chat at work out of sight.
    static func window(_ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, b = m.browser
        guard BrowserController.chromeBinary != nil else { print("      browser: no Chrome here, so nothing was opened"); return }
        func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func until(_ s: Double = 6, _ yes: () -> Bool) async { let end = Date().addingTimeInterval(s); while !yes(), Date() < end { await rest(0.05) } }
        let kept = (m.selection, m.dockTabs, m.dockTab, m.showDock, b.profileDir, b.backend)
        let folder = NSTemporaryDirectory() + "cc-hands-" + String(UUID().uuidString.prefix(6))
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        (b.profileDir, b.backend) = (folder + "/profile", .own)
        try? form.write(toFile: folder + "/form.html", atomically: true, encoding: .utf8)
        try? "<!doctype html><title>Report</title><h1>Report</h1><p>TOTAL: 31</p>".write(toFile: folder + "/report.html", atomically: true, encoding: .utf8)
        try? "<!doctype html><title>Other</title><h1>Other page</h1>".write(toFile: folder + "/other.html", atomically: true, encoding: .utf8)
        try? caller.write(toFile: folder + "/call.html", atomically: true, encoding: .utf8)
        PageCamera.madeUp = true
        defer { PageCamera.madeUp = false }
        let one = m.sessions.create(provider: .claude, cwd: folder, title: "Shop"), two = m.sessions.create(provider: .claude, cwd: folder, title: "Elsewhere")
        // One that nothing was said in is gone once you leave it.
        for s in [one, two] { s.items = [TItem(kind: .user, text: "Open it")] }
        m.selection = .session(one.id)
        (m.dockTabs, m.dockTab, m.showDock) = ([], nil, false)
        await rest(0.5)
        /// The number of a thing on the page, as the chat reads it.
        func ref(_ text: String, _ name: String) -> Int {
            guard let r = text.range(of: #"\[\d+\] [a-z ]+ ""# + name + "\"", options: .regularExpression) else { return 0 }
            return Int(text[r].dropFirst().prefix { $0.isNumber }) ?? 0
        }

        let none = await b.hands.run("browser_read", [:], chat: one.id)
        check("hands: with nothing open it says so", none.failed && none.text.contains("browser_open"), none.text)
        let began = Date()
        let open = await b.hands.run("browser_open", ["url": folder + "/form.html"], chat: one.id)
        print("      hands: started and opened in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        check("hands: a page opens in the side panel, by itself", !open.failed && m.showDock && m.dockTab == .browser && b.address.hasSuffix("form.html"), "\(open.text.clipped(300)) \(b.address) \(b.status)")
        await until { b.frame != nil && b.title == "Order form" }
        check("hands: and is seen there", b.frame != nil && b.title == "Order form", b.title)
        check("hands: the chat reads its words and what can be pressed", ["Name", "Secret", "Plan", "Agree", "Submit", "Open report"].allSatisfy { ref(open.text, $0) > 0 } && open.text.contains("Basic / Team / Pro"), open.text)

        var t = await b.hands.run("browser_act", ["steps": [["do": "type", "ref": ref(open.text, "Name"), "text": "Ada Γειά"], ["do": "type", "ref": ref(open.text, "Plan"), "text": "pro"], ["do": "click", "ref": ref(open.text, "Agree")],
                                                            ["do": "click", "ref": ref(open.text, "Submit")], ["do": "wait", "text": "Confirmation"]] as [JSON], "picture": true], chat: one.id)
        check("hands: it types, chooses, clicks and waits", !t.failed && t.text.contains("Confirmation: Ada Γειά Pro true"), t.text)
        check("hands: with a picture when asked", (t.picture?.count ?? 0) > 2000, "\(t.picture?.count ?? 0)")
        t = await b.hands.run("browser_act", ["steps": [["do": "type", "ref": ref(open.text, "Secret"), "text": "x"], ["do": "click", "ref": ref(open.text, "Submit")]] as [JSON]], chat: one.id)
        check("hands: a password stays yours to type, and it stops there", t.failed && t.text.contains("Ask the user to type it") && t.text.contains("left out"), t.text)
        t = await b.hands.run("browser_act", ["steps": [["do": "click", "ref": ref(open.text, "Remove")]] as [JSON]], chat: one.id)
        check("hands: a page's question gets no, and doesn't hold it up", !t.failed && t.text.contains("Remove it?") && t.text.contains("\"Kept\""), t.text)
        t = await b.hands.run("browser_act", ["steps": [["do": "click", "ref": ref(t.text, "Kept"), "yes": true]] as [JSON]], chat: one.id)
        check("hands: or yes, when the step says so", t.text.contains("\"Removed\""), t.text)

        // Another chat, out of sight, at the same time.
        let mine = b.active
        async let far = b.hands.run("browser_open", ["url": folder + "/other.html"], chat: two.id)
        async let near = b.hands.run("browser_read", [:], chat: one.id)
        let (f, n) = await (far, near)
        await rest(0.7)
        check("hands: two chats at once, each in its own tab", !f.failed && f.text.contains("Other page") && n.text.contains("Order form") && b.hands.tabs[one.id] != b.hands.tabs[two.id], "\(f.text) \(n.text.clipped(200))")
        check("hands: what you look at stays", b.active == mine && b.address.hasSuffix("form.html"), b.address)
        m.selection = .session(two.id)
        await until { b.active == b.hands.tabs[two.id] }
        check("hands: the other chat has its page beside it when you come to it", m.showDock && m.dockTab == .browser && b.active == b.hands.tabs[two.id] && b.address.hasSuffix("other.html"), "\(m.showDock) \(b.address)")
        m.selection = .session(one.id)
        await until { b.active == mine && b.address.hasSuffix("form.html") }
        check("hands: and the first one its own again", b.active == mine && b.address.hasSuffix("form.html"), b.address)
        for s in [two, one, two, one] { m.selection = .session(s.id); await rest(0.01) }
        await rest(1)
        let seen = await b.evaluate("document.title") as? String
        check("hands: clicked through quickly, the last chat's page is there", b.active == mine && b.going == mine && b.title == "Order form" && seen == "Order form", "\(b.title), \(seen ?? "no page")")

        // A link into a new tab: the chat and the panel go along.
        t = await b.hands.run("browser_act", ["steps": [["do": "click", "ref": ref(open.text, "Open report")]] as [JSON]], chat: one.id)
        await until { b.address.hasSuffix("report.html") }
        check("hands: a link into a new tab is followed, by the chat and the panel", t.text.contains("TOTAL: 31") && b.address.hasSuffix("report.html"), "\(t.text) \(b.address)")

        // What you open yourself, a chat can read.
        let own = m.sessions.create(provider: .claude, cwd: folder, title: "Mine")
        m.selection = .session(own.id)
        await b.open(URL(fileURLWithPath: folder + "/other.html"))
        await until { b.address.hasSuffix("other.html") }
        await rest(0.4)
        t = await b.hands.run("browser_read", [:], chat: own.id)
        check("hands: a chat reads the page you have open", t.text.contains("Other page"), t.text)
        let count = b.tabs.count
        t = await b.hands.run("browser_open", ["url": folder + "/report.html"], chat: own.id)
        check("hands: and puts its own beside it, not in its place", t.text.contains("TOTAL: 31") && b.tabs.count == count + 1, "\(count) \(b.tabs.map(\.url))")

        // The way a chat's call comes in: a request in a file, and its answer in another.
        let r = SessionRequest(op: "browser", id: own.id, title: "browser_read", prompt: "{}"), file = SubSessionBridge.replyDir.appendingPathComponent(r.req + ".json")
        m.subs.apply(r)
        await until { FileManager.default.fileExists(atPath: file.path) }
        let said = (try? Data(contentsOf: file)).flatMap { JSONText.decode($0) }
        check("hands: a chat's call is answered", said?.s("text")?.contains("TOTAL: 31") == true && said?["failed"] == nil, "\(said ?? [:])")
        try? FileManager.default.removeItem(at: file)
        t = await b.hands.run("browser_open", ["url": "http://127.0.0.1:9/"], chat: own.id)
        check("hands: a server that isn't there is said, not shown as opened", t.failed && t.text.contains("could not be opened"), t.text)
        await media(check, b, folder: folder)

        b.stop()
        m.selection = kept.0
        (m.dockTabs, m.dockTab, m.showDock) = (kept.1, kept.2, kept.3)
        (b.profileDir, b.backend) = (kept.4, kept.5)
        for s in [one, two, own] { m.sessions.delete(s) }
        await rest(0.8)
        try? FileManager.default.removeItem(atPath: folder)
    }
}
