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
        logins(check)
        late(check)
        check("browser: a file is said by its name", ToolStyle.site("/Users/someone/a/page.html") == "page.html" && BrowserTools.line("click", "Send") == "Clicks “Send”", "")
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
            let l = BrowserLogin(tab: "t", origin: site, site: "shop.example", logins: [ada], chat: "Shop")
            (b.loginAsks["t"], b.loginWants["t"]) = (l, LoginWant(chat: s.id, site: l.site, origin: "https://shop.example", calls: calls))
            return l
        }
        func over() { ChatFilesTests.settle(0.08); if s.state.busy { s.append(TItem(kind: .result)); s.state = .idle } }
        func notes() -> [String] { s.items.filter { $0.kind == .note }.map(\.text) }
        func look(_ at: Double, _ on: [String] = [], _ path: String = "/orders", _ scheme: String = "https", host: String = "shop.example") {
            let j = Dictionary(uniqueKeysWithValues: on.map { ($0, true as Any) }).merging(["url": scheme + "://" + host + path]) { $1 }
            if let f = BrowserLoginPage.Form(j) { b.watchLogin("t", f, now: t0.addingTimeInterval(at)) }
        }

        b.answerLogin(asks(true), ada); over()
        b.answerLogin(asks(true), nil); over()
        check("login: a chat whose call still waits is not written to", e.sent.isEmpty && notes().isEmpty && BrowserLogins.allowed(site) == ada.id && b.loginNo == ["t"], "\(e.sent)")
        b.loginNo = []
        b.answerLogin(asks(false), ada); over()
        check("login: an Allow after its call is over wakes the chat", e.sent.count == 1 && e.sent.last?.contains("has allowed you to sign in at shop.example") == true && notes() == ["You allowed the sign-in at shop.example"]
              && b.loginAsks.isEmpty && b.loginWants.isEmpty, "\(e.sent) \(notes())")
        b.answerLogin(asks(false), nil); over()
        check("login: and so does a No, which isn't kept for its next try", e.sent.count == 2 && e.sent.last?.contains("said no to signing in") == true && b.loginNo.isEmpty, "\(e.sent.last ?? "-") \(b.loginNo)")

        _ = asks(false)
        look(0, ["user", "password"]); look(1, ["user", "password", "typed"]); look(2); look(4); over()
        let soon = e.sent.count
        look(5.1); over()
        check("login: you sign in on the page yourself, and the chat goes on", soon == 2 && e.sent.count == 3 && e.sent.last?.contains("has signed in at shop.example") == true && notes().last == "Signed in at shop.example"
              && b.loginAsks.isEmpty && b.loginWants.isEmpty, "\(soon) \(e.sent.last ?? "-")")
        _ = asks(false)
        look(0, ["password"]); look(1); look(30); look(300); over()
        look(400, ["password", "typed"]); look(420, ["password"]); look(421); look(500); over()
        look(600, ["password", "typed"]); look(601, [], "/", "chrome-error"); look(700, [], "/", "chrome-error"); over()
        look(710, ["password", "typed"]); look(711, ["typed"]); look(760, ["typed"]); over()
        check("login: a page left without signing in says nothing, nor one that shows the password's letters", e.sent.count == 3 && b.loginAsks.count == 1, "\(e.sent.last ?? "-")")
        look(800, ["password", "typed"]); look(801, ["code"]); look(860, ["code"]); look(861); look(863); over()
        let code = e.sent.count
        look(865); over()
        check("login: while the page asks for a code it isn't over", code == 3 && e.sent.count == 4, "\(code) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password", "typed"]); look(1, ["place"]); look(44, ["place"]); over()
        let phone = e.sent.count
        look(47, ["place"]); over()
        let stays = e.sent.count
        _ = asks(false)
        look(0, ["password", "typed"]); look(1, ["place"]); look(20); over()
        check("login: at the address of a sign-in it is given longer, for a yes on your phone", phone == 4 && stays == 5 && e.sent.count == 6, "\(phone) \(stays) \(e.sent.count)")

        // “Continue with …”: to another site's sign-in and back, or in a window of its own.
        let other = "accounts.example.org"
        _ = asks(false)
        look(0, ["user", "password"], "/login"); look(1, ["place"], "/choose", host: other); look(100, ["place"], "/choose", host: other); look(101, ["place"], "/login/back"); look(102); look(104); over()
        let early = e.sent.count
        look(105.1); over()
        check("login: you come back from “Continue with …”, and the chat goes on", early == 6 && e.sent.count == 7 && e.sent.last?.contains("has signed in at shop.example") == true, "\(early) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password"]); look(1, ["place"], "/choose", host: other); look(2, ["password"]); look(60, ["password"]); look(61); look(70); over()
        b.loginWants["t"]?.window = "w"
        let led = b.loginWindowClosed("w", now: t0.addingTimeInterval(80)), none = b.loginWindowClosed("v")
        look(80.4, ["password"]); look(84, ["password"]); over()
        let still = e.sent.count
        look(85); look(88.1); over()
        check("login: also in a window of its own, and not where you turned back", led == "t" && none == nil && still == 7 && e.sent.count == 8, "\(still) \(e.sent.count)")
        _ = asks(false)
        look(0, ["password", "typed"]); look(1)
        b.loginWants["t"]?.own = t0.addingTimeInterval(1)
        look(4.1); over()
        check("login: what the chat pressed there itself it isn't told", e.sent.count == 8 && b.loginWants.isEmpty, "\(e.sent.count)")

        _ = asks(false)
        s.sends = max(1, s.sends); s.stopped = s.sends
        look(0, ["password", "typed"]); look(1); look(5); over()
        let stopped = e.sent.count
        b.answerLogin(asks(false), ada); over()
        check("login: a chat you stopped is only woken by your Allow", stopped == 8 && e.sent.count == 9, "\(stopped) \(e.sent.count)")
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
        check("login: “Continue with …”: you come back from the other site, and the chat hears of it", t.failed && t.text.contains("You are told, as a rule, when they have come in") && chooser && word.contains("has signed in at localhost"), "\(t.text) \(chooser) \(word)")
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
        vault.add(title: "localhost", username: "ada@example.com", kind: "password", secret: secret)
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
        b.hands.answer = BrowserTools.answer
        BrowserLogins.allow(origin, nil)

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
