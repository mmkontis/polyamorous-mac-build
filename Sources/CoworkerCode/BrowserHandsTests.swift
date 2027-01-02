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
        check("browser: a link in a hidden tab cannot open local files from the web or launch applications",
              B.canFollowHiddenLink("https", from: "https://example.com") && B.canFollowHiddenLink("file", from: "file:///test.html")
              && !B.canFollowHiddenLink("file", from: "https://example.com") && !B.canFollowHiddenLink("javascript", from: "file:///test.html"), "")
        let pane = CGSize(width: 667, height: 910)
        let sharp = BrowserViewport(pane: pane, backing: 2, preview: BrowserPreview())
        let plain = BrowserViewport(pane: pane, backing: 1, preview: BrowserPreview())
        check("browser: changing screens doubles both pixel dimensions without zooming the page",
              sharp.size == pane && plain.size == pane && plain.pixels == pane && sharp.pixels == CGSize(width: 1334, height: 1820)
              && sharp.metrics.n("scale") == 2 && sharp.metrics.n("deviceScaleFactor") == 2 && sharp.metrics["viewport"] == nil, "\(sharp)")
        var preview = BrowserPreview(enabled: true)
        let canvas = BrowserCanvas.CanvasView(frame: CGRect(origin: .zero, size: pane))
        for device in BrowserPreview.Device.allCases {
            preview.choose(device)
            let view = BrowserViewport(pane: pane, backing: 2, preview: preview)
            canvas.preview = preview
            canvas.pageSize = view.size
            let r = canvas.pageRect
            let hit = canvas.page(at: CGPoint(x: r.midX, y: r.midY))
            check("browser: \(device.rawValue) fits, with clicks inside the page only", view.mobile == device.handheld && view.size == device.size
                  && canvas.bounds.contains(r) && canvas.page(at: .zero) == nil && hit?.0 == view.size.width / 2 && hit?.1 == view.size.height / 2, "\(view) \(r)")
            for ratio in BrowserPreview.Ratio.allCases {
                preview.ratio = ratio
                let before = preview.size
                preview.rotate()
                let turned = preview.size
                preview.rotate()
                check("browser: \(device.rawValue) rotates at \(ratio.rawValue)", before == preview.size && turned.width == before.height && turned.height == before.width, "\(turned)")
            }
        }
        var index = BrowserTabIndex()
        let aTab = BrowserTab(id: "a", url: "about:blank", title: ""), bTab = BrowserTab(id: "b", url: "about:blank", title: "")
        index.add("a", to: "one")
        index.add("b", to: "two")
        index.remember("a", in: "one")
        index.remember("b", in: "two")
        index.add("b", to: "one")
        index.remember("b", in: "one")
        index.opened("link", from: "b")
        index.opened("old", from: "b")
        index.opened("unknown", from: "gone")
        check("browser: a popup follows its opener without taking over a different chat or a newer tab",
              index.current == ["one": "a", "two": "link"] && index.owner["old"] == "two" && index.owner["unknown"] == nil, "\(index)")
        index.closed("link", returningTo: "a", remaining: [bTab, aTab])
        check("browser: closing a tab considers only pages from its own chat", index.current["two"] == "b", "\(index)")
        index.closed("b", returningTo: nil, remaining: [aTab])
        check("browser: no fallback to another chat when the last tab closes", index.current == ["one": "a"], "\(index)")
        check("browser: a call with waits in it is waited for longer", BrowserTools.patience([:]) == 45 && BrowserTools.patience(["steps": [["do": "wait", "text": "x"], ["do": "wait", "seconds": 20], ["do": "wait", "seconds": 900]] as [JSON]]) == 105, "")
        let words = BrowserTools.hint + BrowserTools.tools.map { JSONText.encode($0) }.joined()
        check("browser: every chat is told of it, without long dashes", CoworkerMCP.tools.compactMap { $0.s("name") }.filter(BrowserTools.names.contains).count == 3 && !words.contains("\u{2014}") && !words.contains("\u{2013}"), "")
        let modes = BrowserTools.tools.map { $0.d("inputSchema")?.d("properties")?.d("mode")?["enum"] as? [String] }
        check("browser: all three tools can change modes", modes.count == 3 && modes.allSatisfy { $0 == ["headless", "standard"] }, "")
        let early = "Hidden target can be created only when remote debugging is enabled"
        check("browser: only retry an early hidden-tab refusal, with a bound and no replay after timeouts",
              BrowserMode.standard.retryCreation(early, attempt: 0) && !BrowserMode.standard.retryCreation(early, attempt: 40)
              && !BrowserMode.headless.retryCreation(early, attempt: 0) && !BrowserMode.standard.retryCreation("Target.createTarget timed out", attempt: 0), "")
        let hidden = BrowserMode.standard.target("about:blank", forChat: true)
        check("browser: standard has a separate profile and never requests a native window",
              BrowserMode.headless.folder != BrowserMode.standard.folder && hidden.b("hidden") == true && hidden.b("background") == true
              && hidden["newWindow"] == nil && BrowserMode.headless.target("about:blank", forChat: true).b("newWindow") == true, "")
        do {
            let listener = try BrowserListener(), id = UUID().uuidString
            let url = "ws://127.0.0.1:\(listener.port)/devtools/browser/\(id)"
            listener.take(Data("DevTools listening on ws://localhost:0/devtools/browser/\(id)\nDevTools listening on \(url)".utf8))
            let partial = listener.url
            listener.take(Data("\n".utf8))
            check("browser: only accept a complete loopback address from this launch", partial == nil && listener.url == url, "")
        } catch { check("browser: reserve local Chrome port", false, error.localizedDescription) }
        typealias M = BrowserMedia
        check("browser: a permission is for a site, whatever page of it", M.origin("https://example.com/a?b=1#c") == "https://example.com" && M.origin("http://localhost:3000/x") == "http://localhost:3000"
              && M.origin("http://[::1]:3000/") == "http://[::1]:3000" && M.origin("file:///tmp/a.html") == "file://" && M.origin("about:blank") == nil && M.origin("") == nil, "\(M.origin("http://[::1]:3000/") ?? "none")")
        let site = "https://" + UUID().uuidString.lowercased() + ".example"
        M.remember(site, ["microphone"]); M.remember("file://", ["microphone"])
        check("browser: a site allowed once isn't asked about again, for that and nothing more", M.allowed(site, ["microphone"]) && !M.allowed(site, ["microphone", "camera"]) && !M.allowed(site + ":81", ["microphone"])
              && !M.allowed("file://", ["microphone"]), "")
        M.forget(site)
        check("browser: and is again once you take it back", !M.allowed(site, ["microphone"]), "")
        importChecks(check)
        logins(check)
        late(check)
        check("browser: a file is said by its name", ToolStyle.site("/Users/someone/a/page.html") == "page.html" && BrowserTools.line("click", "Send") == "Clicks “Send”", "")
    }

    private static func importChecks(_ check: (String, Bool, String) -> Void) {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let csv = root.appendingPathComponent("Passwords.csv")
            let apple = "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\r\nShop,https://shop.example/login,Ada,\" a,b\"\"é \",\"two\nlines\",\r\n"
                + "Again,https://SHOP.example,bob,keep,,\r\nDuplicate,https://shop.example/login,ada,another,,\r\nBad,javascript:alert(1),Ada,x,,\r\n"
            try apple.write(to: csv, atomically: true, encoding: .utf8)
            let old = [VaultItem(title: "shop.example", username: "Bob", kind: "token")]
            let batch = try LoginImport.read(csv, existing: old)
            check("import: Apple CSV keeps quoted values, skips duplicate and invalid sites, leaves the file", batch.entries.count == 1 && batch.skipped == 1 && batch.duplicates == 2 && batch.entries.first?.secret == " a,b\"é " && fm.fileExists(atPath: csv.path), "")
            let all = try LoginImport.read(csv, existing: [])
            check("import: search selects only visible usernames and sites, never the secret", all.matches("  BOB ").count == 1 && all.matches("shop.example").count == 2 && all.matches("keep").isEmpty, "")
            check("import: a sign-in prompt selects just this site", all.forSite("SHOP.example").count == 2 && all.forSite("other.shop.example").isEmpty, "")
            let p = Process(), zip = root.appendingPathComponent("Safari.zip")
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.currentDirectoryURL = root; p.arguments = ["-q", zip.path, "Passwords.csv"]
            try p.run(); p.waitUntilExit()
            try fm.removeItem(at: csv)
            let packed = try LoginImport.read(zip, existing: old)
            check("import: Safari ZIP is read in memory", packed.entries.first?.secret == " a,b\"é " && !fm.fileExists(atPath: csv.path) && fm.fileExists(atPath: zip.path), "")
            let headers = ["name,url,username,password,note", "name,url,username,password,notes", "name,url,username,password,httpRealm", "name,login_uri,login_username,login_password,notes"]
            let formats = try headers.map { try LoginImport.parse($0 + "\r\nApp,https://shop.example:444/path,ada,abc,\r\n", existing: []) }
            check("import: Chromium, Firefox and Bitwarden columns", formats.allSatisfy { $0.entries.count == 1 && $0.entries[0].item.title == "shop.example:444" }, "")
            guard let item = formats.first?.entries.first?.item else { return }
            check("import: restrict autofill to the original host and port", item.matches(URL(string: "https://shop.example:444/path")!) && !item.matches(URL(string: "https://shop.example")!) && !item.matches(URL(string: "https://x.shop.example:444")!) && !item.matches(URL(string: "http://shop.example:444")!), "")
            let metadata = try JSONEncoder().encode(item)
            check("import: never serialize the password in the Vault row", !String(decoding: metadata, as: UTF8.self).contains("abc"), "")
            let invalid = ["title,password,username\nx,y,z", "url,username,password\nhttps://shop.example,abc,\"broken", "url,username,password,password"]
            check("import: incomplete or ambiguous files are rejected", invalid.allSatisfy { (try? LoginImport.parse($0, existing: [])) == nil }, "")
            check("import: site filter respects domain boundaries", LoginImport.ai("accounts.openai.com") && !LoginImport.ai("otheropenai.com"), "")

            let index = #"{"profile":{"info_cache":{"Default":{"name":"Personal"},"Profile 1":{"name":"Work"},"Profile 3":{"name":"Missing"},"Profile 4":{"name":"Hidden","is_omitted":true},"../other":{"name":"Outside"}}}}"#
            try index.write(to: root.appendingPathComponent("Local State"), atomically: true, encoding: .utf8)
            for dir in ["Default", "Profile 1", "Profile 4"] { try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true) }
            let profiles = BrowserProfiles.choices(root)
            check("profiles: list existing profile names only", profiles.map(\.name) == ["Personal", "Work"], "")
            let web = URL(string: "https://shop.example/path?a=1#items")!
            check("profiles: hand off just the selected profile and page", BrowserProfiles.arguments(web, profile: "Profile 1") == ["--profile-directory=Profile 1", web.absoluteString], "")
            check("profiles: reject paths, switches, private URLs and scripts", ["../other", "Profile -1", "--help", "Guest Profile"].allSatisfy { BrowserProfiles.arguments(web, profile: $0) == nil }
                && ["about:blank", "file:///test", "https://name@shop.example", "javascript:void(0)"].allSatisfy { BrowserProfiles.page($0) == nil }, "")
        } catch { check("import: load disposable browser exports", false, error.localizedDescription) }
    }

    private static func logins(_ check: (String, Bool, String) -> Void) {
        typealias V = VaultSites
        func fits(_ t: String, _ p: String) -> Bool { V.fits(t, URL(string: p)!) }
        let yes = [("example.com", "https://example.com/login"), ("https://www.Example.com/a?b", "https://example.com/"), ("example.com", "https://www.example.com/"), ("example.com", "https://accounts.example.com/x"),
                   ("x.ai", "https://accounts.x.ai/"), ("localhost", "http://localhost:3000/login"), ("me.github.io", "https://me.github.io/"), ("192.168.1.4", "https://192.168.1.4/")]
        let no = [("example.com", "http://example.com/login"), ("example.com", "https://example.com.evil.test/"), ("example.com", "https://notexample.com/"), ("accounts.example.com", "https://example.com/"), ("github.io", "https://me.github.io/"),
                  ("co.uk", "https://shop.co.uk/"), ("Example", "https://example.com/"), ("localhost", "http://127.0.0.1:3000/"), ("1.4", "https://192.168.1.4/"), ("ada@example.com", "https://example.com/"), ("", "https://example.com/")]
        let wrong = yes.filter { !fits($0.0, $0.1) } + no.filter { fits($0.0, $0.1) }
        check("login: a saved login is for its own site, over a safe line, and for nobody else's", wrong.isEmpty, "\(wrong)")
        let same = { (a: String, b: String) in VaultSites.same(URL(string: a)!, URL(string: b)!) }
        check("login: what is one site, and what isn't", same("https://accounts.shop.example/login", "https://shop.example/") && same("https://www.shop.co.uk/", "https://my.shop.co.uk/a") && same("http://localhost:3000/login", "http://localhost:3000/")
              && !same("https://shop.co.uk/", "https://other.co.uk/") && !same("https://me.github.io/", "https://you.github.io/") && !same("https://shop.example/", "https://accounts.google.com/") && !same("http://127.0.0.1/", "http://10.0.0.1/"), "")
        let site = "https://" + UUID().uuidString.lowercased() + ".example"
        BrowserLogins.allow(site, "one")
        let had = BrowserLogins.allowed(site), other = BrowserLogins.allowed(site + ":81")
        BrowserLogins.allow(site, nil)
        check("login: chats may sign in at a site you allowed, until you take it back", had == "one" && other == nil && BrowserLogins.allowed(site) == nil, "")
        let ada = VaultItem(title: "example.com", username: "ada@example.com"), l = BrowserLogin(tab: "", origin: "https://example.com", site: "example.com", logins: [ada]), none = VaultItem(title: "example.com")
        var asks = l
        asks.chat = "Shop"
        check("login: the line says who signs in as whom", BrowserLogin.line(l, ada) == "Sign in as ada@example.com" && BrowserLogin.line(asks, ada) == "“Shop” wants to sign in as ada@example.com"
              && BrowserLogin.short(asks, ada) == "Sign in as ada@example.com?" && BrowserLogin.short(l, ada) == "Sign in as ada@example.com" && BrowserLogin.short(l, nil) == "No saved login"
              && BrowserLogin.line(l, none) == "Sign in with the saved login" && BrowserLogin.line(l, nil) == "No saved login for example.com", "")
        check("login: a chat's call with a sign-in in it waits for your answer", BrowserTools.patience(["steps": [["do": "sign_in"]] as [JSON]]) == 85, "")
    }

    /// A chat that went on without a sign-in hears of it when you have seen to it. Made-up pages and times, an agent of paper.
    private static func late(_ check: (String, Bool, String) -> Void) {
        let m = AppModel.shared, b = BrowserController(), home = NSTemporaryDirectory() + "cc-login-units"
        let a = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "g", email: "g@test.example"), saved = m.accounts.setForTests([a])
        let s = m.sessions.create(provider: .claude, cwd: "/tmp", accountId: a.id, title: "Shop"), e = GoalTests.Paper()
        (s.engine, s.engineId, s.titleBy) = (e, "x", "user")
        let site = "https://" + UUID().uuidString.lowercased() + ".example", ada = VaultItem(title: "shop.example", username: "ada@example.com"), t0 = Date()
        defer { BrowserLogins.allow(site, nil); m.sessions.delete(s); m.accounts.restoreForTests(saved) }
        /// A question over the page; `calls`: the chat's call still waits for it.
        func asks(_ calls: Bool) -> BrowserLogin {
            let l = BrowserLogin(tab: "t", origin: site, site: "shop.example", logins: [ada], chat: "Shop"), page = BrowserLoginPage.Form(["url": "https://shop.example/login", "password": true])
            (b.loginAsks["t"], b.loginWants["t"]) = (l, LoginWant(chat: s.id, site: l.site, page: page, calls: calls))
            return l
        }
        func over() { ChatFilesTests.settle(0.08); if s.state.busy { s.append(TItem(kind: .result)); s.state = .idle } }
        func notes() -> [String] { s.items.filter { $0.kind == .note }.map(\.text) }
        func look(_ at: Double, _ on: [String] = [], _ path: String = "/orders", _ scheme: String = "https", host: String = "shop.example", tab: String = "t") {
            let j = Dictionary(uniqueKeysWithValues: on.map { ($0, true as Any) }).merging(["url": scheme + "://" + host + path]) { $1 }
            if let f = BrowserLoginPage.Form(j) { b.watchLogin(tab, f, now: t0.addingTimeInterval(at)) }
        }

        b.answerLogin(asks(true), ada); over()
        b.answerLogin(asks(true), nil); over()
        check("login: a chat whose call still waits is not written to", e.sent.isEmpty && notes().isEmpty && BrowserLogins.allowed(site) == ada.id && b.loginWants["t"]?.answer == false, "\(e.sent)")
        b.answerLogin(asks(false), ada); over()
        check("login: an Allow after its call is over wakes the chat", e.sent.count == 1 && e.sent.last?.contains("has allowed you to sign in at shop.example") == true && notes() == ["You allowed the sign-in at shop.example"]
              && b.loginAsks.isEmpty && b.loginWants.isEmpty, "\(e.sent) \(notes())")
        b.answerLogin(asks(false), nil); over()
        check("login: and so does a No, which isn't kept for its next try", e.sent.count == 2 && e.sent.last?.contains("said no to signing in") == true && b.loginWants.isEmpty, "\(e.sent.last ?? "-")")

        _ = asks(false)
        look(0, ["user", "password"]); look(1, ["user", "password", "typed"]); look(2); look(4); over()
        let soon = e.sent.count
        look(5.1); over()
        check("login: you sign in on the page yourself, and the chat goes on", soon == 2 && e.sent.count == 3 && e.sent.last?.contains("has signed in at shop.example") == true && notes().last == "Signed in at shop.example"
              && b.loginAsks.isEmpty && b.loginWants.isEmpty, "\(soon) \(e.sent.last ?? "-")")
        _ = asks(false)
        look(0, ["password"]); look(1); look(10); look(10.5, ["password"]); look(11); look(20); over()
        let moment = e.sent.count
        look(21.1); look(300); over()
        check("login: the page went on without a password, as after a passkey: the chat looks at it, once", moment == 3 && e.sent.count == 4 && e.sent.last?.contains("is gone: they may have come in another way") == true
              && notes().last == "The sign-in page at shop.example is gone" && b.loginAsks.count == 1, "\(moment) \(e.sent.last ?? "-")")
        look(400, ["password"]); look(401); look(412); over()
        let again = e.sent.count
        look(600, ["password", "typed"]); look(601, [], "/", "chrome-error"); look(700, [], "/", "chrome-error"); over()
        look(710, ["password", "typed"]); look(711, ["typed"]); look(760, ["typed"]); over()
        check("login: out of reach, or with the password's letters shown, it says nothing; left once more, the chat looks once more", again == 5 && e.sent.count == 5 && b.loginAsks.count == 1, "\(again) \(e.sent.count)")
        look(800, ["password", "typed"]); look(801, ["code"]); look(860, ["code"]); look(861); look(863); over()
        let code = e.sent.count
        look(865); over()
        check("login: while the page asks for a code it isn't over", code == 5 && e.sent.count == 6, "\(code) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password", "typed"]); look(1, ["place"]); look(44, ["place"]); over()
        let phone = e.sent.count
        look(47, ["place"]); over()
        let stays = e.sent.count
        _ = asks(false)
        look(0, ["password", "typed"]); look(1, ["place"]); look(20); over()
        check("login: at the address of a sign-in it is given longer, for a yes on your phone", phone == 6 && stays == 7 && e.sent.count == 8, "\(phone) \(stays) \(e.sent.count)")

        // “Continue with …”: to another site's sign-in and back, or in a window of its own.
        let other = "accounts.example.org"
        _ = asks(false)
        look(0, ["user", "password"], "/login"); look(1, ["place"], "/choose", host: other); look(100, ["place"], "/choose", host: other); look(101, ["place"], "/login/back"); look(102); look(104); over()
        let early = e.sent.count
        look(105.1); over()
        check("login: you come back from “Continue with …”, and the chat goes on", early == 8 && e.sent.count == 9 && e.sent.last?.contains("has signed in at shop.example") == true, "\(early) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password"]); look(1, ["place"], "/choose", host: other); look(2, ["password"]); look(60, ["password"]); look(61); look(70); over()
        b.loginWants["t"]?.window = "w"
        let led = b.loginWindowClosed("w", now: t0.addingTimeInterval(80)), none = b.loginWindowClosed("v")
        look(80.4, ["password"]); look(84, ["password"]); over()
        let still = e.sent.count
        look(85); look(88.1); over()
        check("login: also in a window of its own, and not where you turned back", led == "t" && none == nil && still == 9 && e.sent.count == 10, "\(still) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password", "typed"]); look(1)
        b.loginWants["t"]?.own = t0.addingTimeInterval(1)
        look(4.1); over()
        let quiet = e.sent.count == 10 && b.loginWants.isEmpty
        _ = asks(false)
        look(0, ["password"]); b.loginWants["t"]?.own = t0.addingTimeInterval(0.5); look(1); look(12); look(40); over()
        check("login: what the chat pressed there itself it isn't told", quiet && e.sent.count == 10, "\(quiet) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password"]); look(1, [], "/news", host: "news.example"); look(40, [], "/news", host: "news.example"); over()
        check("login: nor that you look at another site meanwhile", e.sent.count == 10 && b.loginWants.count == 1, "\(e.sent.count)")

        // Google refuses this browser.
        let google = "accounts.google.com", no = "/v3/signin/rejected"
        _ = asks(false)
        look(0, ["password"]); look(1, ["user", "place"], "/v3/signin/identifier", host: google); look(30, ["user", "place"], "/v3/signin/identifier", host: google); over()
        let before = e.sent.count
        look(31, ["place"], no, host: google); look(32, ["place"], no, host: google); over()
        let first = e.sent.count == 11 && e.sent.last?.contains("Google has refused the user's sign-in for shop.example") == true && e.sent.last?.contains("in the user's own Safari or Chrome") == true
        _ = asks(false)
        b.loginWants["t"]?.window = "w"
        look(0, ["user", "place"], "/v3/signin/identifier", host: google, tab: "w"); look(1, ["place"], no, host: google, tab: "w"); over()
        check("login: Google refuses it: the chat hears of that at once, and where to go on", before == 10 && first && e.sent.count == 12 && notes().last == "Google allows no sign-in in this browser"
              && b.loginWants.isEmpty && b.loginAsks.isEmpty && BrowserTools.hint.contains("Google lets nobody sign in here"), "\(before) \(first) \(e.sent.count) \(e.sent.last ?? "-")")

        _ = asks(false)
        s.sends = max(1, s.sends); s.stopped = s.sends
        look(0, ["password", "typed"]); look(1); look(5); over()
        let stopped = e.sent.count
        b.answerLogin(asks(false), ada); over()
        check("login: a chat you stopped is only woken by your Allow", stopped == 12 && e.sent.count == 13, "\(stopped) \(e.sent.count)")
    }

    /// Signs in with what is typed right; /two asks for the name first, /keep says it was wrong and stays, /new is for a new account, /slow takes two seconds,
    /// /code asks for a code after it, /with and /own let another site do it, in their place or in a window of its own.
    private static let signIn = """
    <!doctype html><title>Sign in</title><body><script>
    const at=location.pathname, name='<label>Email <input name=email type=email autocomplete=username></label>', pass=t=>'<label>Password <input name=password type=password autocomplete="'+t+'"></label>';
    const put=h=>{document.body.innerHTML='<form>'+h+'<button>Go</button></form>';const f=document.forms[0];let n='',p='';
      f.addEventListener('input',e=>{if(e.target.name=='email')n=e.target.value;else p=e.target.value});
      f.onsubmit=e=>{e.preventDefault();
        if(f.otp){document.body.innerHTML='<h1>Welcome Ada</h1>';return}
        if(at.startsWith('/two')&&!f.password){window.who=n;setTimeout(()=>put(pass('current-password')),500);return}
        if(at.startsWith('/keep')){f.insertAdjacentHTML('beforeend','<p>Wrong password</p>');return}
        const done=()=>{document.title='In';document.body.innerHTML='<h1>'+((n||window.who)=='ada@example.com'&&p=='s3cret-7"é'?'Welcome Ada':'Wrong')+'</h1>'};
        at.startsWith('/slow')?setTimeout(done,2000):at.startsWith('/code')?put('<label>Verification code <input name=otp autocomplete=one-time-code></label>'):done()}};
    const wide=(t,go)=>{document.body.innerHTML='<button style="position:fixed;inset:0;width:100%;height:60%">'+t+'</button>';document.querySelector('button').onclick=go}, on=h=>'http://'+h+':'+location.port;
    if(at=='/home')document.body.innerHTML='<h1>Welcome Ada</h1>';else if(at=='/auth/pal')wide('Ada',()=>{location.href=on('localhost')+'/home'});
    else if(at=='/auth/own')wide('Ada',()=>{opener.location.href='/home';close()});else if(at.startsWith('/with'))wide('Continue with Pal',()=>{location.href=on('127.0.0.1')+'/auth/pal'});
    else if(at.startsWith('/own'))wide('Continue with Pal',()=>{window.open('/auth/own','pal','width=500,height=500')});
    else if(at.startsWith('/new'))put(name+pass('new-password'));else if(at.startsWith('/two'))put(name);else put(name+pass('current-password'));
    </script>
    """

    /// The Vault's logins on a server of this Mac: a chat asks once and never sees the password, you press once.
    private static func signIns(_ check: (String, Bool, String) -> Void, _ b: BrowserController, chat: UUID) async {
        func until(_ s: Double = 8, _ yes: () -> Bool) async { let end = Date().addingTimeInterval(s); while !yes(), Date() < end { try? await Task.sleep(for: .seconds(0.05)) } }
        let port = (45_000...45_900).shuffled().first { !PageShots.answers($0) } ?? 45_901, secret = "s3cret-7\"é"
        guard let server = FilePageTests.Server(UInt16(port), signIn) else { check("login: a server to sign in at", false, ""); return }
        defer { server.stop() }
        await until { PageShots.answers(port) }
        let base = "http://localhost:\(port)", origin = base, vault = VaultStore.shared
        // What the app writes to the chat goes to an agent of paper.
        let m = AppModel.shared, home = NSTemporaryDirectory() + "cc-login-hands", paper = GoalTests.Paper()
        let accounts = m.accounts.setForTests([Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "g", email: "g@test.example")])
        if let s = m.sessions.session(chat) { (s.accountId, s.engine, s.engineId) = ("claude:" + home, paper, "x") }
        defer { BrowserLogins.allow(origin, nil); b.hands.answer = BrowserTools.answer; m.accounts.restoreForTests(accounts) }
        /// It was told something more, and its turn is over.
        func told(_ n: Int) async -> String {
            await until(15) { paper.sent.count >= n }
            try? await Task.sleep(for: .seconds(0.1))
            if let s = m.sessions.session(chat), s.state.busy { s.append(TItem(kind: .result)); s.state = .idle }
            return paper.sent.count == n ? paper.sent[n - 1] : "\(paper.sent.count) messages"
        }
        func go(_ path: String, _ host: String = "localhost") async { _ = await b.hands.run("browser_open", ["url": "http://\(host):\(port)\(path)"], chat: chat) }
        func signs(_ more: JSON = [:]) async -> BrowserHands.Said { await b.hands.run("browser_act", ["steps": [["do": "sign_in"].merging(more) { $1 }] as [JSON]], chat: chat) }

        await go("/login")
        var t = await signs()
        check("login: with nothing saved the chat is told who can help", t.failed && t.text.contains("no login for localhost") && t.text.contains("Import"), t.text)
        await until { b.loginLine != nil }
        check("login: and the line over the page offers to save one", b.loginLine.map { $0.logins.isEmpty && $0.chat == nil } == true, "\(String(describing: b.loginLine))")
        // You type it there yourself.
        await go("/shop")
        t = await signs()
        let typing = "(()=>{const f=document.forms[0],put=(e,v)=>{Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,v);e.dispatchEvent(new Event('input',{bubbles:true}))};"
        _ = await b.evaluate(typing + "put(f.email,'ada@example.com');put(f.password,\(BrowserLoginPage.quoted(secret)))})()")
        await until { b.active.flatMap { b.loginWants[$0]?.typed } != nil }
        _ = await b.evaluate("document.forms[0].requestSubmit()")
        var word = await told(1)
        check("login: you sign in there yourself, and the chat hears of it and goes on", t.failed && t.text.contains("You are told when they are through") && word.contains("has signed in at localhost") && b.loginWants.isEmpty, "\(t.text) \(word)")
        // The letters shown, Enter, and you turn to another page before this one is through.
        await go("/slow")
        _ = await signs()
        let slow = b.active ?? ""
        _ = await b.evaluate(typing + "put(f.email,'ada@example.com');put(f.password,\(BrowserLoginPage.quoted(secret)));f.password.type='text'})()")
        await until { b.loginWants[slow]?.typed != nil }
        let letters = b.loginWants[slow]?.typed != nil
        _ = await b.evaluate("document.forms[0].requestSubmit()")
        _ = await b.hands.run("browser_open", ["url": base + "/shop", "new_tab": true], chat: chat)
        let away = b.active != slow
        word = await told(2)
        check("login: you turn to another page right after Enter, and the chat hears of it all the same", letters && away && word.contains("has signed in at localhost") && word.contains("The page is in tab"), "\(letters) \(away) \(word) \(String(describing: b.loginWants[slow]))")
        // Another site signs you in: in the page's place, and in a window of its own.
        func press() async { try? await Task.sleep(for: .seconds(0.5)); for t in ["mousePressed", "mouseReleased"] { b.mouse(t, x: 60, y: 60) } }
        func shows(_ words: String) async -> Bool {
            for _ in 0..<160 { if (await b.evaluate("document.body.innerText") as? String)?.contains(words) == true { return true }; try? await Task.sleep(for: .seconds(0.05)) }
            return false
        }
        await go("/with/login")
        t = await signs()
        await press()
        let chooser = await shows("Ada")
        await until { b.active.flatMap { b.loginWants[$0]?.sent } != nil }
        await press()
        word = await told(3)
        check("login: “Continue with …”: you come back from the other site, and the chat hears of it", t.failed && t.text.contains("You are told when they have come in") && chooser && word.contains("has signed in at localhost"), "\(t.text) \(chooser) \(word)")
        await go("/own/login")
        _ = await signs()
        let opener = b.active
        await press()
        await until { b.active != nil && b.active != opener }
        let opened = b.active != opener, chooses = await shows("Ada")
        await press()
        word = await told(4)
        check("login: and in a window of its own, after which you see the page again", opened && chooses && word.contains("has signed in at localhost") && b.active == opener, "\(opened) \(chooses) \(word) \(b.active == opener)")
        await go("/login")
        let csv = "name,url,username,password\nTest,\(base),ada@example.com,\"s3cret-7\"\"é\"\nOther,https://unused.example,bob,unused"
        let parsed = try? LoginImport.parse(csv, existing: vault.items)
        let chosen = parsed?.entries.filter { $0.item.username == "ada@example.com" } ?? []
        let imported = await vault.bringIn(chosen), repeated = await vault.bringIn(chosen)
        check("login: import only the chosen login, once, then use it in the browser", imported == 1 && repeated == 0 && vault.items.count == 1 && chosen.first?.secret == secret, "")
        await until { b.loginLine?.logins.count == 1 }
        check("login: a saved one is offered at once", b.loginLine.map { BrowserLogin.line($0, $0.logins.first) } == "Sign in as ada@example.com", "\(String(describing: b.loginLine))")
        if let l = b.loginLine { b.answerLogin(l, l.logins.first) }
        for _ in 0..<160 { if await b.evaluate("document.title") as? String == "In" { break }; try? await Task.sleep(for: .seconds(0.05)) }
        let own = await b.evaluate("document.body.innerText") as? String
        check("login: one press signs you in", own?.contains("Welcome Ada") == true, own ?? "no page")
        await until { b.signing.isEmpty }

        // You answer when the chat has gone on.
        b.hands.answer = 0.5
        await go("/shop")
        t = await signs()
        let stands = b.loginLine?.chat
        if let l = b.loginLine { b.answerLogin(l, nil) }
        word = await told(5)
        check("login: nobody answers: the chat goes on, the question stays, and a No later on reaches it", t.failed && t.text.contains("you are told when they answer") && stands == "Mine" && word.contains("said no"), "\(t.text) \(word)")
        t = await signs()
        if let l = b.loginLine { b.answerLogin(l, l.logins.first) }
        word = await told(6)
        let late = t
        t = await signs()
        check("login: an Allow later on reaches it too, and then it signs in", late.failed && word.contains("has allowed you to sign in at localhost") && !t.failed && t.text.contains("Welcome Ada"), "\(word) \(t.text)")
        // The page asks for a code after that.
        await go("/code/shop")
        t = await signs()
        _ = await b.evaluate("(()=>{const f=document.forms[0];f.otp.value='123456';f.requestSubmit()})()")
        word = await told(7)
        check("login: a code is yours to type, and the chat hears when it is through", !t.failed && t.text.contains("It asks for a code now") && word.contains("has signed in at localhost"), "\(t.text) \(word)")
        // In place of an answer you press “Continue with …”.
        BrowserLogins.allow(origin, nil)
        b.hands.answer = 8
        await go("/shop")
        async let pressed = signs()
        await until { b.loginLine?.chat != nil }
        _ = await b.evaluate("location.href='http://127.0.0.1:\(port)/auth/pal'")
        t = await pressed
        _ = await shows("Ada")
        await until { b.active.flatMap { b.loginWants[$0]?.sent } != nil }
        await press()
        word = await told(8)
        check("login: you go another way in place of an answer: the chat goes on at once, and hears of it", t.failed && t.text.contains("they may be signing in there themselves") && word.contains("has signed in at localhost"), "\(t.text) \(word)")
        b.hands.answer = BrowserTools.answer

        await go("/login")
        async let asked = signs()
        await until { b.loginLine?.chat != nil }
        let line = b.loginLine.map { BrowserLogin.line($0, $0.logins.first) } ?? "no question"
        if let l = b.loginLine { b.answerLogin(l, nil) }
        t = await asked
        check("login: a chat that wants to sign in asks you first, and No is a no", line == "“Mine” wants to sign in as ada@example.com" && t.failed && t.text.contains("said no") && t.text.contains("(empty)"), "\(line) \(t.text)")
        async let again = signs()
        await until { b.loginLine?.chat != nil }
        if let l = b.loginLine { b.answerLogin(l, l.logins.first) }
        t = await again
        check("login: with your Allow it signs in, and never sees the password", !t.failed && t.text.contains("Welcome Ada") && !t.text.contains("s3cret"), t.text)
        await go("/two/login")
        t = await signs()
        check("login: the next time by itself, also where the password comes on a second page", !t.failed && t.text.contains("Welcome Ada") && b.loginAsks.isEmpty, t.text)
        await go("/keep/login")
        t = await signs()
        _ = await b.evaluate("document.forms[0].password.type = 'text'")
        let shown = await b.hands.run("browser_read", [:], chat: chat)
        check("login: a page that still asks is said, and a password shown in letters is left out", t.failed && t.text.contains("still asks") && !(t.text + shown.text).contains("s3cret") && shown.text.contains("(filled in)"), t.text + shown.text)
        await go("/new/login")
        t = await signs()
        check("login: a form for a new account gets none", t.failed && t.text.contains("no sign-in form"), t.text)
        await go("/login")
        t = await signs(["as": "bob@example.com"])
        check("login: a name that isn't saved is said", t.failed && t.text.contains("no login of “bob@example.com”") && t.text.contains("ada@example.com"), t.text)
        await go("/login", "127.0.0.1")
        t = await signs()
        check("login: another address gets nothing of it", t.failed && t.text.contains("no login for 127.0.0.1"), t.text)
    }

    private static let form = """
    <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1"><title>Order form</title><h1>Order</h1><label>Name <input id=name></label> <label>Secret <input type=password></label>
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

    /// Exercise the actual surface. Chromium can report the right DPR yet stream half-sized or clipped frames.
    private static func display(_ b: BrowserController, chat: UUID, _ check: (String, Bool, String) -> Void) async {
        func wait(_ ready: () -> Bool) async {
            for _ in 0..<300 {
                if ready() { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        func matches() -> Bool {
            guard let v = b.viewport, v == b.requestedViewport, let image = b.frame else { return false }
            return image.width == Int(v.pixels.width) && image.height == Int(v.pixels.height)
                && abs(b.pageSize.width - v.size.width) < 1 && abs(b.pageSize.height - v.size.height) < 1
        }
        await wait(matches)
        guard let normal = b.viewport else { check("browser: pane has a viewport", false, ""); return }
        let density = await b.evaluate("devicePixelRatio") as? NSNumber
        check("browser: live pixels match the display", matches() && density?.doubleValue == Double(normal.density), "\(normal)")
        print("      browser: \(normal.size) at \(normal.density)x, streamed \(b.frame?.width ?? 0) by \(b.frame?.height ?? 0)")
        for device in BrowserPreview.Device.allCases {
            b.preview = BrowserPreview(enabled: true, device: device)
            await wait(matches)
            let before = b.viewport
            // Mouse events are posted without waiting for the renderer. Await this
            // single press, never the previous device's result or a retry.
            let layout = await b.evaluate("""
                window.pressed = new Promise(resolve => {
                    const timer = setTimeout(() => resolve("no press"), 1500);
                    window.onmousedown = e => {
                        clearTimeout(timer);
                        resolve([e.clientX,e.clientY].join(','));
                    };
                });
                [innerWidth,innerHeight].join('x')
                """) as? String
            let x = Int(device.size.width * 0.7), y = Int(device.size.height * 0.6)
            for event in ["mousePressed", "mouseReleased"] { b.mouse(event, x: Double(x) + 0.25, y: Double(y) + 0.25) }
            let hit = await b.evaluate("window.pressed") as? String
            await wait(matches)
            check("browser: \(device.rawValue) reflows and receives the press",
                  matches() && b.viewport == before && layout == "\(Int(device.size.width))x\(Int(device.size.height))" && hit == "\(x),\(y)",
                  "\(layout ?? "?") at \(hit ?? "?"), \(b.pageSize), frame \(b.frame?.width ?? 0)x\(b.frame?.height ?? 0), expected \(b.requestedViewport?.pixels ?? .zero)")
            if device == .mobile {
                let shot = await b.hands.run("browser_read", ["picture": true], chat: chat)
                guard let data = shot.picture, let bitmap = NSBitmapImageRep(data: data) else {
                    check("browser: a mobile screenshot is available", false, shot.text.clipped(150))
                    continue
                }
                // Sample inside the centre pixel of the JPEG. A point on the edge
                // can round into its neighbour at a fractional preview scale.
                _ = await b.evaluate("window.onmousedown = e => window.photoHit = [e.clientX,e.clientY].join(','); true")
                let step: JSON = ["do": "click", "x": Double(bitmap.pixelsWide / 2) + 0.5, "y": Double(bitmap.pixelsHigh / 2) + 0.5]
                let click = await b.hands.run("browser_act", ["steps": [step]], chat: chat)
                let point = await b.evaluate("window.photoHit") as? String
                // The picture for the chat was made in another size: the one in view is sharp again a moment later.
                await wait(matches)
                check("browser: a tool click on the mobile screenshot reaches its centre",
                      !click.failed && point == "195,422" && matches() && b.viewport == before,
                      "\(bitmap.pixelsWide)x\(bitmap.pixelsHigh) at \(point ?? "?")\(click.failed ? ", " + click.text.clipped(200) : ""), page \(b.pageSize), frame \(b.frame?.width ?? 0)x\(b.frame?.height ?? 0), view \(b.viewport.map { "\($0)" } ?? "-")"
                        + (b.viewport == before ? "" : ", before \(before.map { "\($0)" } ?? "-")") + (b.viewport == b.requestedViewport ? "" : ", asked for \(b.requestedViewport.map { "\($0)" } ?? "-")"))
            }
        }
        // On a busy Mac the frame that shows a new size gets lost, or one comes that was made for the size before, and the page stands still.
        let small = CGRect(x: 0, y: 0, width: 200, height: 120)
        for (what, device, busy) in [("whose picture was lost on the way still comes into view", .tablet, { _ in nil }), ("shown in a picture made for the one before gets its own", .desktop, { $0.cropping(to: small) })] as [(String, BrowserPreview.Device, (CGImage) -> CGImage?)] {
            let end = Date().addingTimeInterval(0.3)
            b.onTheWay = { Date() < end ? busy($0) : $0 }
            b.preview = BrowserPreview(enabled: true, device: device)
            await wait { Date() > end && matches() }
            check("browser: a new size \(what)", matches(), "\(b.pageSize), frame \(b.frame?.width ?? 0)x\(b.frame?.height ?? 0), expected \(b.requestedViewport?.pixels ?? .zero)")
        }
        b.onTheWay = nil
        b.preview.ratio = .classic
        b.preview.rotate()
        b.preview.framed = false
        await wait(matches)
        check("browser: the rotated desktop has a 3:4 page with the frame off", matches() && b.pageSize == CGSize(width: 1440, height: 1920), "\(b.pageSize)")
        b.preview = BrowserPreview()
        await wait { matches() && b.viewport == normal }
        check("browser: closing the preview restores the pane", matches() && b.viewport == normal, "\(b.pageSize)")
        _ = await b.evaluate("window.onmousedown = null; document.querySelector('div').style.background = 'repeating-linear-gradient(#fff,#ddd 64px)'; window.scrollTo(0,0)")
        await wait { b.scrollY == 0 }
        let start = CACurrentMediaTime(), before = b.frameCount
        for _ in 0..<90 {
            b.mouse("mouseWheel", x: 120, y: 180, deltaY: 8)
            try? await Task.sleep(for: .milliseconds(8))
        }
        let end = CACurrentMediaTime()
        await wait { b.scrollY >= 719 }
        let tail = CACurrentMediaTime() - end
        print("      browser: 90 wheel ticks in \(Int((end - start) * 1000)) ms, last frame after \(Int(tail * 1000)) ms, \(b.frameCount - before) frames")
        check("browser: a trackpad burst reaches the final frame without losing distance", abs(b.scrollY - 720) < 2 && b.frameCount > before, "\(b.scrollY)")
        _ = await b.evaluate("window.scrollTo(0,0)")
        await wait { b.scrollY == 0 }
    }

    /// The whole way with a real browser: opened from one chat and seen, used there, and another chat at work out of sight.
    static func window(_ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, b = m.browser
        let stalled = BrowserController(mode: .standard)
        stalled.ready = true
        let address = URL(string: "http://localhost:7123/login?next=%2Faccount#email")!
        await stalled.openPreview(address).value
        check("hands: a browser with no connection shows the requested local page, never a previous tab",
              stalled.pageRequest?.localPage?.options["url"] == address.absoluteString && stalled.tabs.isEmpty, "")
        stalled.switchPanel(to: "another")
        check("hands: changing chats clears the local preview", stalled.pageRequest == nil, "")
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
        let open = await m.browsers.run("browser_open", ["url": folder + "/form.html", "mode": "headless"], chat: one.id)
        print("      hands: started and opened in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        check("hands: a page opens in the side panel, by itself", !open.failed && m.showDock && m.dockTab == .browser && b.address.hasSuffix("form.html"), "\(open.text.clipped(300)) \(b.address) \(b.status)")
        await until { b.frame != nil && b.title == "Order form" }
        check("hands: and is seen there", b.frame != nil && b.title == "Order form", b.title)
        await display(b, chat: one.id, check)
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
        let outside = await m.browsers.run("browser_read", ["tab": 2], chat: one.id)
        check("hands: the tab picker and tool numbers are local to the chat, even in one folder",
              b.panelTabs.count == 1 && b.panelTabs.first?.id == mine && outside.failed && b.hands.tabs[one.id] == mine
              && !f.text.contains("Order form") && !n.text.contains("other.html"), "\(b.panelTabs) \(outside.text.clipped(150))")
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

        // A link into a new tab, which is a second in coming: the chat and the panel go along.
        b.slowTab = 1
        t = await b.hands.run("browser_act", ["steps": [["do": "click", "ref": ref(open.text, "Open report")]] as [JSON]], chat: one.id)
        await until { b.address.hasSuffix("report.html") }
        check("hands: a link into a new tab is followed, by the chat and the panel", t.text.contains("TOTAL: 31") && b.address.hasSuffix("report.html"), "\(t.text) \(b.address)")

        // A hidden standard tab appears as "other" in Chrome. Both the chat and the pane must find it again.
        let regular = m.browsers.standard, prior = regular.profileDir
        regular.profileDir = folder + "/standard"
        let second = await m.browsers.run("browser_open", ["mode": "standard", "url": folder + "/form.html"], chat: one.id)
        check("hands: a chat switches to Standard Chrome", !second.failed && m.browser === regular && regular.address.hasSuffix("form.html"), second.text.clipped(200))
        if !second.failed {
            check("hands: Standard keeps an empty frame out of the chat and tab list",
                  regular.standbyFrame != nil && regular.tabs.count == 1 && regular.tabs.allSatisfy { $0.id != regular.standbyFrame }, "")
            await until { regular.frame != nil && regular.viewport != nil }
            let before = await regular.evaluate("innerWidth + 'x' + innerHeight") as? String
            let pictured = await m.browsers.run("browser_read", ["picture": true], chat: one.id)
            let after = await regular.evaluate("innerWidth + 'x' + innerHeight") as? String
            check("hands: a Standard Chrome screenshot leaves the displayed viewport intact",
                  pictured.picture != nil && before != nil && before == after, "\(before ?? "unknown") to \(after ?? "unknown")")
            await display(regular, chat: one.id) { name, ok, reason in check("Standard \(name)", ok, reason) }
            let press: [JSON] = [["do": "click", "ref": ref(second.text, "Open report")]]
            regular.slowTab = 1
            let link = await m.browsers.run("browser_act", ["steps": press], chat: one.id)
            await until { regular.address.hasSuffix("report.html") }
            check("hands: a new-tab link stays in the standard panel", link.text.contains("TOTAL: 31") && regular.address.hasSuffix("report.html"), link.text.clipped(250))
            m.selection = .session(two.id)
            await until { b.address.hasSuffix("other.html") }
            let switched = m.browser === b && regular.frame == nil && regular.address.isEmpty
            m.selection = .session(one.id)
            await until { regular.address.hasSuffix("report.html") }
            check("hands: changing chats restores the right Chrome mode and the page opened by the link",
                  switched && m.browser === regular && regular.active == regular.hands.tabs[one.id] && regular.address.hasSuffix("report.html"), regular.address)
        }
        let back = await m.browsers.run("browser_read", ["mode": "headless"], chat: one.id)
        check("hands: returning to headless resumes its earlier report", m.browser === b && back.text.contains("TOTAL: 31"), back.text.clipped(200))
        regular.stop()
        regular.profileDir = prior

        // Arrive with a browser panel but no page, before the previous chat's restore can finish.
        let own = m.sessions.create(provider: .claude, cwd: folder, title: "Mine")
        own.items = [TItem(kind: .user, text: "Open it")]
        m.selection = .session(two.id)
        m.selection = .session(own.id)
        m.openDock(.browser)
        let clear = b.frame == nil && b.address.isEmpty && b.title.isEmpty && b.active == nil && b.panelTabs.isEmpty
        let denied = await m.browsers.run("browser_read", [:], chat: own.id)
        await rest(0.3)
        check("hands: a new chat shows no earlier frame, address, title or delayed selection",
              clear && denied.failed && b.going == nil && b.frame == nil && b.address.isEmpty && b.panelTabs.isEmpty, b.address)
        let fileURL = URL(fileURLWithPath: folder + "/other.html")
        await b.navigate(fileURL.absoluteString)
        await until { b.address.hasSuffix("other.html") && b.frame != nil }
        let entered = b.active
        if let entered { await b.closeTab(entered) }
        await until { b.active == nil }
        check("hands: the address bar works from empty, and closing the only tab leaves the other chats untouched",
              entered != nil && b.panelTabs.isEmpty && b.address.isEmpty && b.frame == nil && b.hands.tabs[one.id] != nil, "\(b.panelTabs)")

        // What you open yourself, a chat can read.
        await b.openPreview(fileURL).value
        await until { b.address.hasSuffix("other.html") }
        let manual = b.active
        m.selection = .session(two.id)
        await b.openPreview(fileURL).value
        let secondPage = b.active, separate = b.active != nil && b.active != manual
        m.selection = .session(own.id)
        await until { b.active == manual && b.frame != nil }
        check("hands: opening the same link once in each chat keeps two independent pages",
              separate && manual != nil && b.active == manual && b.panelTabs.count == 1, "\(b.panelTabs)")
        // The user navigated the tab originally opened by the arrow to a different page.
        await b.navigate(URL(fileURLWithPath: folder + "/form.html").absoluteString)
        await until { b.address.hasSuffix("form.html") }
        let next = b.openPreview(fileURL)
        let covered = b.pageRequest?.url == fileURL
        await next.value
        await until { b.address == fileURL.absoluteString && b.frame != nil }
        let reopened = b.active, actual = await b.evaluate("document.querySelector('h1')?.textContent") as? String
        check("hands: the preview opens its page and leaves the old tab where it went",
              covered && b.pageRequest == nil && reopened != nil && reopened != manual && actual == "Other page"
              && b.panelTabs.contains { $0.id == manual && $0.url.hasSuffix("form.html") }, "\(b.panelTabs)")
        if let manual { try? await b.select(manual) }
        await b.openPreview(fileURL).value
        check("hands: another click selects the exact page without making a duplicate", b.panelTabs.count == 2 && b.active == reopened, "\(b.panelTabs)")
        let outdated = b.openPreview(URL(fileURLWithPath: folder + "/report.html"))
        m.selection = .session(two.id)
        await outdated.value
        await until { b.active == secondPage }
        check("hands: a late arrow cannot change the next chat", b.pageRequest == nil && b.active == secondPage && secondPage != nil, b.address)
        m.selection = .session(own.id)
        await until { b.active == reopened }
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
        await LaneTests.browser(own, folder: folder, check)
        await VaultStore.shared.tryOut { await signIns(check, b, chat: own.id) }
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
