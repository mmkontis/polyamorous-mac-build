import SwiftUI
import AppKit

// Sign-ins in the side panel's browser with what is saved in the Vault (Vault.swift).
//
// VaultSites         which saved login belongs to which page
// BrowserLoginPage   finds the sign-in form in the page and fills it in, in the world of its own the page can't see
// BrowserLogin       the line over the page: "Sign in as …" for you, or a chat that wants to
// LoginWant          a chat that went on without a sign-in, and hears of it when you have seen to it
//
// A login is only ever filled in on a page of its own site, over https or on this Mac. A chat never gets to see a password: it says
// "sign in", and the first time at each site you are asked. What it reads of the page afterwards leaves the field's words out.

enum VaultSites {
    /// Places where anybody can have an address under the same name: a login there is for that one address.
    private nonisolated static let shared: Set<String> = [
        "github.io", "gitlab.io", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "web.app", "firebaseapp.com", "herokuapp.com", "onrender.com", "fly.dev", "myshopify.com", "wordpress.com",
        "blogspot.com", "amazonaws.com", "azurewebsites.net", "cloudfront.net", "trycloudflare.com", "ngrok.io", "ngrok-free.app", "ngrok.app", "lovable.app", "replit.app", "webflow.io",
    ]

    /// The site in a saved login's title: "https://www.Example.com/login" and "example.com" are example.com. Nil for a name that is no site.
    nonisolated static func host(_ title: String) -> String? {
        var t = title.trimmed.lowercased()
        guard !t.isEmpty, !t.contains(where: \.isWhitespace), !t.contains("@") else { return nil }
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
        t = bare(String(t.prefix { !"/?#:".contains($0) }))
        guard t == "localhost" || t.contains(".") && !t.hasPrefix(".") && !t.hasSuffix(".") else { return nil }
        return t
    }

    private nonisolated static func bare(_ h: String) -> String { h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
    private nonisolated static func isNumber(_ h: String) -> Bool { h.allSatisfy { $0.isNumber || $0 == "." } }

    nonisolated static func near(_ host: String) -> Bool { host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1" || host == "[::1]" }

    /// A page a login may be filled in on at all: nobody on the way can read it.
    nonisolated static func safe(_ page: URL) -> Bool {
        guard let h = page.host?.lowercased(), !h.isEmpty else { return false }
        return page.scheme?.lowercased() == "https" || page.scheme?.lowercased() == "http" && near(h)
    }

    /// That site itself or a part of it: a login of example.com is good at accounts.example.com, not the other way round.
    nonisolated static func fits(_ title: String, _ page: URL) -> Bool {
        guard safe(page), let saved = host(title), let h = page.host.map({ bare($0.lowercased()) }) else { return false }
        if h == saved { return true }
        // "co.uk" and the like are no site of anybody's.
        let parts = saved.split(separator: ".")
        guard parts.count > 1, !isNumber(saved), !(parts.count == 2 && wide(saved)) else { return false }
        return h.hasSuffix("." + saved)
    }

    /// "co.uk" or "github.io": the site is the name before it.
    private nonisolated static func wide(_ two: String) -> Bool {
        let p = two.split(separator: ".")
        return shared.contains(two) || p.count == 2 && p[1].count == 2 && ["co", "com", "org", "net", "gov", "edu", "ac", "or", "ne", "go"].contains(p[0])
    }

    /// Two addresses of one site, such as accounts.example.com and shop.example.com.
    nonisolated static func same(_ a: URL, _ b: URL) -> Bool {
        func site(_ u: URL) -> String? {
            guard let h = u.host.map({ bare($0.lowercased()) }), !h.isEmpty else { return nil }
            let p = h.split(separator: ".")
            return p.count < 3 || isNumber(h) ? h : p.suffix(wide(p.suffix(2).joined(separator: ".")) ? 3 : 2).joined(separator: ".")
        }
        return site(a) != nil && site(a) == site(b)
    }
}

extension VaultStore {
    /// The logins saved for a page, the one used there last in front.
    func logins(for page: URL) -> [VaultItem] {
        let last = page.host.flatMap { BrowserLogins.last[$0.lowercased()] }, h = page.host.flatMap { VaultSites.host($0) }
        func rank(_ i: VaultItem) -> Int { i.id == last ? 0 : VaultSites.host(i.title) == h ? 1 : 2 }
        return items.filter { $0.matches(page) }.sorted { (rank($0), $0.username) < (rank($1), $1.username) }
    }
}

/// What you allowed and used, by site.
enum BrowserLogins {
    static let key = "browserLogins", lastKey = "browserLoginLast"

    /// What a chat hears about the one sign-in that can't be done here. Nothing gets round it: their own browser can.
    static let google = "Google lets nobody sign in in this browser. Where the way in is “Continue with Google”, go on in the user's own Safari or Chrome with your other "
        + "browser tools, where they may be signed in already; have you none, ask them to do it there."

    /// The login chats may sign in with at a site (https://example.com), by its id in the Vault.
    static func allowed(_ origin: String) -> String? { (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[origin] }
    static func allow(_ origin: String, _ item: String?) {
        var all = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[origin] = item
        UserDefaults.standard.set(all, forKey: key)
    }
    static var last: [String: String] { (UserDefaults.standard.dictionary(forKey: lastKey) as? [String: String]) ?? [:] }
    static func used(_ page: URL, _ item: VaultItem) {
        guard let h = page.host?.lowercased() else { return }
        var all = last
        all[h] = item.id
        UserDefaults.standard.set(all, forKey: lastKey)
    }
}

enum BrowserLoginPage {
    /// What is there to sign in with. A form for a new account or a new password is none.
    struct Form: Equatable {
        var url: URL
        var password = false, user = false
        /// Something stands in the password field; the page asks for a code; its address is one where people sign in.
        var typed = false, code = false, place = false
        var any: Bool { password || user }
        /// "This browser or app may not be secure": Google lets nobody sign in where a program can steer the browser (tried 1 Jan 2027).
        var google: Bool { url.host?.lowercased() == "accounts.google.com" }
        var refused: Bool { google && url.path.contains("/signin/rejected") }

        init?(_ j: JSON) {
            guard let u = j.s("url").flatMap({ URL(string: $0) }) else { return nil }
            (url, password, user) = (u, j.b("password") ?? false, j.b("user") ?? false)
            (typed, code, place) = (j.b("typed") ?? false, j.b("code") ?? false, j.b("place") ?? false)
        }
    }

    static let script = #"""
    (function () {
      if (window.ccLogin) return;
      var W = window, D = document;
      function all(sel) { var out = []; (function go(r) { out.push.apply(out, r.querySelectorAll(sel)); r.querySelectorAll('*').forEach(function (e) { if (e.shadowRoot) go(e.shadowRoot); }); })(D); return out; }
      function seen(e) { var r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 20 && r.height > 8 && s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0' && !e.disabled && !e.readOnly && e.tabIndex !== -1 && e.getAttribute('aria-hidden') !== 'true'; }
      function auto(e) { return (e.getAttribute('autocomplete') || '').toLowerCase(); }
      function called(e) { return /^(user.?name|user|user.?id|login|login.?id|login.?name|e.?mail|e.?mail.?address|identifier|account|account.?name)$/i.test(e.name || '') || /^(user.?name|user|login|e.?mail|identifier|identifierid)$/i.test(e.id || ''); }
      function place() { return /(log|sign)[-_.]?(in|on)\b|\bo?auth|\bsso\b|\baccounts?\b|\bidentity\b|\bsession/i.test(location.hostname + location.pathname); }
      function code(e) { return auto(e) === 'one-time-code' || /otp|mfa|2fa|passcode|(verification|security|auth\w*|one.?time|login).?code/i.test([e.name, e.id, e.placeholder, e.getAttribute('aria-label')].join(' ')); }
      function find() {
        var pass = all('input[type=password]').filter(seen), names = all('input:not([type]),input[type=text],input[type=email],input[type=tel]').filter(seen), p = pass[0] || null;
        if (pass.length > 1 || p && /new-password|one-time-code|cc-/.test(auto(p))) return {};
        if (p) {
          var near = names.filter(function (e) { return p.form ? e.form === p.form : !e.form; }).filter(function (e) { return e.compareDocumentPosition(p) & 4; });
          var u = near.filter(function (e) { return /username|email/.test(auto(e)) || e.type === 'email' || called(e); }).pop() || near.pop() || null;
          return { p: p, u: u };
        }
        var at = place(), only = names.filter(function (e) { return /\busername\b/.test(auto(e)) || at && (e.type === 'email' || /email/.test(auto(e)) || called(e)); });
        return { u: only[0] || null };
      }
      function set(e, v) {
        e.focus();
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(e, v);
        e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText' }));
        e.dispatchEvent(new Event('change', { bubbles: true }));
      }
      W.ccSecret = W.ccSecret || new WeakSet();
      W.ccLogin = {
        see: function () {
          var top = W === W.top, f = top ? find() : {}, on = top ? all('input').filter(seen) : [];
          // Once a password, always one: also while its letters are shown.
          on.forEach(function (e) { if (e.type === 'password') W.ccSecret.add(e); });
          return { url: location.href, password: !!f.p, user: !!f.u, typed: on.some(function (e) { return W.ccSecret.has(e) && e.value; }), code: on.some(code), place: place() };
        },
        // In one go with the look at whose page it is: nothing can come between.
        fill: function (origin, user, pass) {
          if (W !== W.top || location.origin !== origin) return { moved: true };
          var f = find(), out = {};
          if (f.u && user) { set(f.u, user); out.user = true; }
          if (f.p && pass !== null) { W.ccSecret.add(f.p); set(f.p, pass); out.password = true; }
          var e = out.password ? f.p : out.user ? f.u : null;
          if (e) { e.focus(); var r = e.getBoundingClientRect(); out.x = r.left + Math.min(r.width / 2, 60); out.y = r.top + r.height / 2; }
          return out;
        }
      };
    })()
    """#

    /// Something said to the page's own language, whatever is in it.
    nonisolated static func quoted(_ s: String) -> String { String(JSONText.encode([s]).dropFirst().dropLast()) }
}

/// The line over the page.
struct BrowserLogin: Equatable {
    var tab: String
    var origin: String
    var site: String
    var logins: [VaultItem]
    /// A chat that wants to sign in, by its name.
    var chat: String?

    nonisolated static func line(_ l: BrowserLogin, _ item: VaultItem?) -> String {
        guard let item else { return "No saved login for \(l.site)" }
        let who = item.username.isEmpty ? "with the saved login" : "as \(item.username)"
        return l.chat.map { "“\($0.clipped(30))” wants to sign in \(who)" } ?? "Sign in \(who)"
    }

    /// Where there is less room.
    nonisolated static func short(_ l: BrowserLogin, _ item: VaultItem?) -> String {
        guard item != nil else { return "No saved login" }
        var own = l
        own.chat = nil
        return line(own, item) + (l.chat == nil ? "" : "?")
    }
}

/// A sign-in a chat needs from you, by its tab. Once its call is over the chat goes on with other work, and hears of it when you have seen
/// to it: an Allow after that minute was only kept, and the chat waited for a word from you (1 Jan 2027).
struct LoginWant {
    let chat: UUID, site: String
    /// The page it was asked on: “Continue with …” leads to another site, and back.
    var page: BrowserLoginPage.Form?
    /// Its call still stands there, and finds out by itself; what you pressed meanwhile.
    var calls = true, answer: Bool?
    /// You sign in on the page yourself: when a password last stood in it, and since when it asks for nothing any more.
    var typed: Date?, gone: Date?
    /// Another site signs you in, here or in a window of its own: when it last did, and since when the page is back and asks for nothing.
    var sent: Date?, back: Date?, window: String?
    /// Neither of them, and yet the page went on, as after a passkey: since when, and whether the chat was told to look.
    var left: Date?, looked = false
    /// When the chat last pressed or typed something there itself.
    var own: Date?
    /// The page is looked at also while you look at something else (followLogin).
    var followed = false
}

extension BrowserController {
    /// What the page in view has to sign in with. Looked at while the panel shows it.
    func lookForLogin() async {
        guard !loginPinned else { return }
        guard backend == .own, ready, let id = active, let at = tabs.first(where: { $0.id == id })?.url, let u = URL(string: at), VaultSites.safe(u) else { return offer(nil) }
        // The form is being filled in now.
        guard !signing.contains(id) else { return offer(nil) }
        guard let f = await hands.form(id, tries: 1), id == active, !signing.contains(id) else { return offer(nil) }
        watchLogin(id, f)
        // A chat waits for your answer: as long as the page it asked about is there.
        if let a = loginAsks[id] {
            if BrowserMedia.origin(f.url.absoluteString) != a.origin { loginAsks[id] = nil }
            return offer(nil)
        }
        guard f.any, VaultSites.safe(f.url), let o = BrowserMedia.origin(f.url.absoluteString), !loginAway.contains(o) else { return offer(nil) }
        let saved = VaultStore.shared.logins(for: f.url)
        // A field for a name alone can be many things: with nothing saved it is left alone.
        guard f.password || !saved.isEmpty else { return offer(nil) }
        offer(BrowserLogin(tab: id, origin: o, site: ToolStyle.site(f.url.absoluteString), logins: saved))
    }

    private func offer(_ l: BrowserLogin?) { if login != l { login = l } }

    /// The line to show: a chat's question before the offer.
    var loginLine: BrowserLogin? { active.flatMap { loginAsks[$0] } ?? login.flatMap { $0.tab == active ? $0 : nil } }

    /// Your press on the line.
    func answerLogin(_ l: BrowserLogin, _ item: VaultItem?) {
        if l.chat != nil {
            loginAsks[l.tab] = nil
            if let item { BrowserLogins.allow(l.origin, item.id) }
            // While its call stands there it finds out by itself. One that is over is told.
            guard let w = loginWants[l.tab], !w.calls else { loginWants[l.tab]?.answer = item != nil; return }
            if item == nil { tellLogin(l.tab, "You said no to signing in at \(l.site)", "The user said no to signing in at \(l.site). Do what can be done without it, and don't ask for it again.") }
            else { tellLogin(l.tab, "You allowed the sign-in at \(l.site)", "The user has allowed you to sign in at \(l.site). Do it now with the step sign_in of browser_act, then go on with what needed it.", allowed: true) }
            return
        }
        login = nil
        guard let item else { loginAway.insert(l.origin); return }
        Task {
            let went = await hands.signIn(l.tab, item)
            // A chat that needs it is told when the page asks for nothing more.
            if went == .sent { loginWants[l.tab]?.typed = Date(); followLogin(l.tab) }
            doing = went.short
            try? await Task.sleep(for: .seconds(4))
            if doing == went.short { doing = "" }
        }
    }

    /// You see to it on the page itself: a password stood in it, or another site signed you in, and now it asks for nothing, nor for a code.
    func watchLogin(_ id: String, _ f: BrowserLoginPage.Form, now: Date = Date()) {
        // In a window the page opened only Google's no counts.
        let opener = f.refused && loginWants[id] == nil ? loginWants.first { $0.value.window == id }?.key : nil, tab = opener ?? id
        guard var w = loginWants[tab] else { return }
        if f.refused { return tellLogin(tab, "Google allows no sign-in in this browser", "Google has refused the user's sign-in for \(w.site). \(BrowserLogins.google)") }
        let asks = f.any || f.code || f.url.scheme?.hasPrefix("http") != true, stands = f.typed || f.code && w.typed != nil
        // “Continue with …”: this is that other site's sign-in, over once the page is back.
        let at = w.page?.url, away = f.place && at != nil && BrowserMedia.origin(f.url.absoluteString) != at.flatMap { BrowserMedia.origin($0.absoluteString) }
        if away { w.sent = now } else if stands { w.typed = now }
        // Asked anew, it may be left anew.
        if f.any { w.looked = false }
        w.gone = asks || stands || w.typed == nil ? nil : w.gone ?? now
        w.back = asks || stands || f.place || w.sent == nil ? nil : w.back ?? now
        w.left = !asks && !stands && at.map({ VaultSites.same($0, f.url) && (w.page?.any == true || $0.path != f.url.path) }) == true ? w.left ?? now : nil
        loginWants[tab] = w
        if stands || away { followLogin(tab) }
        // Between two steps of a sign-in there is no form either, nor on a page that waits for your phone. One left a while after the last
        // letter was left without signing in.
        func over(_ since: Date?, _ last: Date?, _ rest: Double) -> Bool {
            guard let since, let last else { return false }
            return since.timeIntervalSince(last) < 10 && now.timeIntervalSince(since) >= rest
        }
        func mine(_ at: Date) -> Bool { w.own.map { at.timeIntervalSince($0) < 10 } == true }
        guard over(w.gone, w.typed, f.place ? 45 : 3) || over(w.back, w.sent, 3) else {
            // A passkey, a link, a site that knew you already. It can also be that you only left the page, so the chat looks, once each time.
            guard let l = w.left, now.timeIntervalSince(l) >= (f.place ? 45 : 10), !w.looked, !w.calls, !hands.atWork(tab), !mine(l) else { return }
            return tellLogin(tab, "The sign-in page at \(w.site) is gone", "The page that asked the user to sign in at \(w.site) is gone: they may have come in another way, or only left it. "
                             + "Look at it with browser_read. Are they signed in, go on with what needed it; if not, leave it until you hear of it again.", last: false)
        }
        loginAsks[tab] = nil
        // Its call still stands there, or it was at work there until a moment ago: the chat sees it in its answer.
        if w.calls || hands.atWork(tab) || mine(now) { loginWants[tab] = nil; return }
        tellLogin(tab, "Signed in at \(w.site)", "The user has signed in at \(w.site): the page asks for nothing any more. Look at it with browser_read, then go on with what needed it.")
    }

    /// The window a page opened for “Continue with …” is closed: that page goes on now, or still asks. Its tab.
    func loginWindowClosed(_ id: String, now: Date = Date()) -> String? {
        guard let tab = loginWants.first(where: { $0.value.window == id })?.key else { return nil }
        loginWants[tab]?.window = nil
        loginWants[tab]?.sent = now
        followLogin(tab)
        return tab
    }

    /// Your press or key in the page in view: it may be the one that signs you in.
    func loginTouched() { if let id = active, loginWants[id] != nil { followLogin(id) } }

    /// You press Enter and turn to another chat, and only then the page is through: from your first press on it is looked at out of view too.
    private func followLogin(_ tab: String) {
        guard loginWants[tab]?.followed == false, tabs.contains(where: { $0.id == tab }) else { return }
        loginWants[tab]?.followed = true
        Task {
            // Long enough for a code. Whoever takes longer comes back to the page for it, and it is looked at again.
            let end = Date().addingTimeInterval(180)
            while Date() < end, loginWants[tab]?.followed == true {
                try? await Task.sleep(for: .seconds(0.4))
                if !signing.contains(tab), let f = await hands.form(tab, tries: 1) { watchLogin(tab, f) }
            }
            loginWants[tab]?.followed = false
        }
    }

    /// A chat that went on without its sign-in hears how it stands, also one at rest. One you stopped is only woken by your Allow.
    /// `last` false: it goes on waiting for it.
    private func tellLogin(_ tab: String, _ line: String, _ words: String, allowed: Bool = false, last: Bool = true) {
        guard let w = loginWants[tab], !w.calls else { return }
        if last { (loginWants[tab], loginAsks[tab]) = (nil, nil) } else { loginWants[tab]?.looked = true }
        let chat = Helper.chat(w.chat)
        guard let s = AppModel.shared.sessions.session(chat), s.archivedAt == nil, allowed || s.sends == 0 || s.stopped != s.sends else { return }
        let n = hands.tabs[chat] == tab ? nil : siblings(of: tab).firstIndex { $0.id == tab }.map { $0 + 1 }
        // A chat may have moved to the other profile while the user was answering.
        let there = n.map { " The page is in tab \($0). Use browser_read with mode \"\(mode.rawValue)\" and tab \($0)." }
            ?? " Resume that page with browser_read in mode \"\(mode.rawValue)\"."
        s.append(.note(line))
        Task { await AppModel.shared.sessions.send(s, "(From Coworker Code, not from the user.) " + words + there, echo: false) }
    }

    /// Chats sign in here by themselves, since you allowed it: the menu takes it back.
    var loginAllowedHere: String? {
        guard backend == .own, let o = BrowserMedia.origin(address), BrowserLogins.allowed(o) != nil else { return nil }
        return o
    }
}

extension BrowserHands {
    enum Went {
        case sent, still, noPassword, moved, noForm, gone
        /// In the bar under the page.
        var short: String {
            switch self {
            case .sent: return "Login sent"
            case .still: return "The page still asks for the password"
            case .noPassword: return "No password asked for"
            case .moved: return "Another page came"
            case .noForm: return "No sign-in here"
            case .gone: return "Not in the Keychain any more"
            }
        }
    }

    func form(_ id: String, tries: Int = 8) async -> BrowserLoginPage.Form? {
        (try? await js(id, BrowserLoginPage.script + ";\nccLogin.see()", tries: tries)).flatMap(BrowserLoginPage.Form.init)
    }

    /// Fills the login in and presses Enter. Where a page asks for the name first and for the password on the next one, it goes along.
    func signIn(_ id: String, _ item: VaultItem) async -> Went {
        guard !browser.signing.contains(id) else { return .noForm }
        browser.signing.insert(id)
        defer { browser.signing.remove(id) }
        guard var f = await form(id), f.any else { return .noForm }
        guard item.matches(f.url) else { return .moved }
        let key = item.secretKey
        guard let secret = await Task.detached(operation: { SecretStore.get(key) }).value, !secret.isEmpty else { return .gone }
        if browser.active == id { browser.doing = BrowserTools.line("sign_in", nil) }
        if !f.password {
            guard await fill(id, f, item.username, nil) else { return .moved }
            let end = Date().addingTimeInterval(12)
            while !f.password {
                guard Date() < end, !f.code, browser.tabs.contains(where: { $0.id == id }) else { return .noPassword }
                try? await Task.sleep(for: .seconds(0.3))
                if let now = await form(id, tries: 2) { f = now }
            }
            // The next page can be at another address, and has to be the same site's.
            guard item.matches(f.url) else { return .moved }
        }
        guard await fill(id, f, item.username, secret) else { return .moved }
        BrowserLogins.used(f.url, item)
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            try? await Task.sleep(for: .seconds(0.4))
            guard browser.tabs.contains(where: { $0.id == id }) else { return .sent }
            if let now = await form(id, tries: 2), !now.password { return .sent }
        }
        return .still
    }

    private func fill(_ id: String, _ f: BrowserLoginPage.Form, _ user: String, _ secret: String?) async -> Bool {
        guard let o = BrowserMedia.origin(f.url.absoluteString) else { return false }
        let q = BrowserLoginPage.quoted
        // What goes wrong in there is never said: the password was in it.
        guard let r = try? await js(id, BrowserLoginPage.script + ";\nccLogin.fill(\(q(o)), \(q(user)), \(secret.map(q) ?? "null"))", tries: 1),
              secret == nil ? r.b("user") == true : r.b("password") == true else { return false }
        if let x = r.n("x"), let y = r.n("y") { touch(id, x, y) }
        // The page takes note of what is in its fields, and may turn its button on only then.
        try? await Task.sleep(for: .seconds(0.25))
        try? await press(id, BrowserTools.key("Enter")!)
        return true
    }

    /// A chat's step: signs in where you allowed it, else you are asked on the line over the page.
    func signInStep(_ id: String, _ chat: UUID, as who: String?) async throws -> String {
        let seen = await form(id)
        guard seen?.google != true else { throw Stop(BrowserLogins.google) }
        guard let f = seen, f.any else {
            var why = "there is no sign-in form on the page now. Go to the page that asks for the password first. A form inside a frame of another site, a code, a passkey or “Continue with …” is the user's to do."
            if let f = seen, f.place || f.code, VaultSites.safe(f.url) {
                let want = LoginWant(chat: chat, site: ToolStyle.site(f.url.absoluteString), page: f, calls: false)
                if let c = code(id, f, want) { throw Stop("no password is asked for on the page." + c) }
                browser.loginWants[id] = want
                why += " Tell them in your reply. You are told when they have come in: \(Self.meanwhile). \(BrowserLogins.google)"
            }
            throw Stop(why)
        }
        let site = ToolStyle.site(f.url.absoluteString)
        guard VaultSites.safe(f.url), let origin = BrowserMedia.origin(f.url.absoluteString) else { throw Stop("\(site) has no safe connection (https), so no saved login is filled in there.") }
        let all = VaultStore.shared.logins(for: f.url), want = LoginWant(chat: chat, site: site, page: f, calls: false)
        guard !all.isEmpty else {
            browser.loginAway.remove(origin)
            browser.loginWants[id] = want
            throw Stop("the user's Vault has no login for \(site). Tell them they can choose Import above the page for a browser export, use Add to save one login, or sign in themselves. You are told when they are through: \(Self.meanwhile). \(BrowserLogins.google)")
        }
        var item = BrowserLogins.allowed(origin).flatMap { a in all.first { $0.id == a } }
        if let who = who?.trimmed.lowercased().nilIfEmpty, item?.username.lowercased() != who {
            guard let other = all.first(where: { $0.username.lowercased() == who }) else { throw Stop("the Vault has no login of “\(who.clipped(80))” for \(site). It has: \(all.map { $0.username.isEmpty ? "one without a name" : $0.username }.joined(separator: ", ")).") }
            item = nil
            try await ask(id, chat, f, BrowserLogin(tab: id, origin: origin, site: site, logins: [other]))
        } else if item == nil {
            try await ask(id, chat, f, BrowserLogin(tab: id, origin: origin, site: site, logins: all))
        }
        item = item ?? BrowserLogins.allowed(origin).flatMap { a in all.first { $0.id == a } }
        guard let item else { throw Stop("nobody allowed it: the page changed meanwhile. Look at it again.") }
        browser.loginWants[id] = nil
        switch await signIn(id, item) {
        case .sent:
            try? await settle(id)
            let now = await form(id, tries: 2)
            return "Filled in the saved login for \(site) and sent it." + (code(id, now, want) ?? "")
        case .still: throw Stop("the saved login was filled in and sent, but \(site) still asks for the password. Read what the page says. The saved one may be wrong: don't try it again and again.")
        case .noPassword:
            let now = await form(id, tries: 2)
            if let c = code(id, now, want) { return "Filled in the user name at \(site) and sent it. No password is asked for." + c }
            throw Stop("the user name was filled in and sent, but no password was asked for. See what the page wants now: a code, a passkey or a question is the user's to answer.")
        case .moved, .noForm: throw Stop("the page changed, so nothing more was filled in. Look at it and try again.")
        case .gone: throw Stop("that login isn't in the Keychain any more. Ask the user to save it again in the Vault.")
        }
    }

    /// It asks for a code: yours to type, and the chat is told when it is through.
    private func code(_ id: String, _ f: BrowserLoginPage.Form?, _ want: LoginWant) -> String? {
        guard f?.code == true else { return nil }
        var want = want
        want.typed = Date()
        browser.loginWants[id] = want
        return " It asks for a code now. Fetch it if you can, such as one that came by mail; else ask the user in your reply to type it in the side panel. You are told when they have: \(Self.meanwhile)."
    }

    /// What a chat does while you haven't signed in yet.
    private static let meanwhile = "go on meanwhile with what doesn't need it, other pages with \"new_tab\": true and \"show\": false, so that this one stays in sight"

    /// Waits for your answer. Later it still counts: the question stays, and the chat is told (tellLogin).
    private func ask(_ id: String, _ chat: UUID, _ f: BrowserLoginPage.Form, _ l: BrowserLogin) async throws {
        let s = AppModel.shared.sessions.session(Helper.chat(chat))
        var l = l
        l.chat = s?.title.nilIfEmpty ?? "A chat"
        browser.loginAsks[id] = l
        browser.loginWants[id] = LoginWant(chat: chat, site: l.site, page: f)
        if AppModel.shared.browser !== browser || browser.active != id || !AppModel.shared.showDock || AppModel.shared.dockTab != .browser {
            if inView(chat) { await bring(chat) } else { DoneToasts.shared.say(l.chat ?? "", "Wants to sign in at \(l.site)", symbol: "key", chat: Helper.chat(chat)) }
        }
        let began = Date(), end = began.addingTimeInterval(answer)
        while browser.loginAsks[id] != nil {
            guard browser.tabs.contains(where: { $0.id == id }) else { (browser.loginAsks[id], browser.loginWants[id]) = (nil, nil); throw Stop("the tab is closed.") }
            guard Date() < end else {
                browser.loginWants[id]?.calls = false
                throw Stop("the user hasn't answered yet whether you may sign in at \(l.site). The question stays over the page in the side panel, and you are told when they answer: \(Self.meanwhile), and say so in your reply.")
            }
            // Maybe that they have signed in themselves.
            if let s, s.latest(60).contains(where: { $0.kind == .user && $0.parent == nil && $0.at > began }) {
                browser.loginWants[id]?.calls = false
                throw Stop("the user wrote to you meanwhile: read that first. Whether you may sign in at \(l.site) is still asked over the page in the side panel, and you are told when they answer.")
            }
            try? await Task.sleep(for: .seconds(0.15))
        }
        let w = browser.loginWants[id]
        browser.loginWants[id] = nil
        guard let yes = w?.answer else {
            guard var w else { throw Stop("nobody answered, and the page asks for nothing any more: the user may have signed in there themselves. Look at it again.") }
            // “Continue with …” in place of an answer.
            w.calls = false
            browser.loginWants[id] = w
            throw Stop("the page went on before the user had answered: they may be signing in there themselves. Look at it again. You are told when they are through: \(Self.meanwhile).")
        }
        if !yes { throw Stop("the user said no to signing in at \(l.site).") }
    }
}

/// "Sign in as …" over the page, in one line.
struct BrowserLoginLine: View {
    @EnvironmentObject var browser: BrowserController
    let login: BrowserLogin
    var add: () -> Void
    var bring: () -> Void
    @State private var picked: String?

    private var item: VaultItem? { login.logins.first { $0.id == picked } ?? login.logins.first }

    var body: some View {
        let words = BrowserLogin.line(login, item)
        HStack(spacing: 6) {
            Image(systemName: "key.fill").font(.system(size: 11)).foregroundStyle(.secondary)
            if login.logins.count > 1 {
                Menu {
                    ForEach(login.logins) { i in Button((i.id == item?.id ? "✓ " : "") + (i.username.isEmpty ? i.title : i.username)) { picked = i.id } }
                } label: { Text(words).font(.system(size: 12)) }
                    .menuStyle(.borderlessButton).lineLimit(1).truncationMode(.middle).help("Another login for \(login.site)")
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(words).fixedSize()
                    Text(BrowserLogin.short(login, item)).truncationMode(.middle)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.text1).lineLimit(1).help(words + (item == nil ? "" : " at \(login.site)"))
            }
            Spacer(minLength: 6)
            if let item {
                WayPill(name: "No", about: "") { browser.answerLogin(login, nil) }
                if login.chat != nil { WayPill(name: "Allow", about: "Chats aren’t asked about \(login.site) again. They never see the password", main: true) { browser.answerLogin(login, item) } }
                else { WayPill(name: "Sign In", about: "Fills in the login from the Vault", main: true) { browser.answerLogin(login, item) } }
            } else {
                QuietIcon(symbol: "xmark", size: 10, help: "Not here") { browser.answerLogin(login, nil) }
                WayPill(name: "Import", about: "Choose saved passwords from a browser or password manager", action: bring)
                WayPill(name: "Add", about: "Saves one for \(login.site)", main: true, action: add)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }
}
