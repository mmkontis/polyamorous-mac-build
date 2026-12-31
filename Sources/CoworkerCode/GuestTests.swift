import SwiftUI
import AppKit

/// Checks of the guests' parts that need no server (Guests.swift, GuestJoin.swift). The server has its own: server/guests/test.
@MainActor
enum GuestTests {
    static let id = "0a1b2c3d-1111-4222-8333-444455556666"

    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let home = Guests.home(id), a = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "Guest of Mia")
        check("guests: a guest's profile is known by its folder, the same one for the same invite", home.hasSuffix("/claude-guest-0a1b2c3d1111") && Guests.isGuest(a) && Guests.isGuest(id: a.id), home)
        check("guests: other profiles are none", !Guests.isGuest(Account(id: "claude:/Users/x/.claude", provider: .claude, home: "/Users/x/.claude", host: nil, name: "Main"))
              && !Guests.isGuest(id: "codex:/x/claude-guest-1"), "")

        // The profile: only the guest's way in, and the rest of the settings as it was.
        let main: JSON = ["model": "opus", "apiKeyHelper": "old", "forceLoginMethod": "claudeai", "env": ["ANTHROPIC_API_KEY": "x", "ANTHROPIC_AUTH_TOKEN": "x", "CLAUDE_CODE_USE_BEDROCK": "1", "CLAUDE_CODE_OAUTH_TOKEN": "x", "MY_FLAG": "1"]]
        let s = Guests.settings(main, id: id, site: URL(string: "https://guest.example.com")!), env = s.d("env") ?? [:]
        check("guests: no other way in comes along", Set(env.keys) == ["ANTHROPIC_BASE_URL", "MY_FLAG"] && s["forceLoginMethod"] == nil, "\(env.keys.sorted())")
        check("guests: the key is read from the Keychain, the rest stays", s.s("apiKeyHelper") == "/usr/bin/security find-generic-password -s polyamorous-guest -a \(id) -w" && env.s("ANTHROPIC_BASE_URL") == "https://guest.example.com" && s.s("model") == "opus", s.s("apiKeyHelper") ?? "")

        // What is left.
        let some = Guests.reading(["budget": 20, "spent": 7.6]), out = Guests.reading(["budget": 20.0, "spent": 19.99]), none = Guests.reading(["budget": 0])
        check("guests: what is left, in dollars and as a limit", some.plan == "$12.40 of $20 left" && abs((some.windows.first?.used ?? 0) - 38) < 0.001 && some.windows.first?.resetsAt == nil, some.plan ?? "")
        check("guests: the last cent counts as used up", out.windows.first?.used == 100 && none.error != nil, "\(out.windows)")
        func look(_ s: LimitSnapshot) -> Outlook { Router.outlook(a, signedIn: true, snap: s, usage: AppModel.shared.usage, p: Router.Params(), now: Date()) }
        check("guests: chats go there while there is credit, and leave when it is used up", look(some).usable && look(out).state == .limited, look(out).reason)
        check("guests: a guest who is out is signed out", look(.failure("Your time as a guest is over (401).")).state == .signedOut, "")
        check("guests: credit isn't counted as a subscription's week", some.windows.allSatisfy { UsageRecorder.window($0) == nil }, "")
        check("guests: money", [20, 3.2, 0.005, 1000].map(Guests.money) == ["$20", "$3.20", "$0.01", "$1000"], "\([20, 3.2, 0.005, 1000].map(Guests.money))")

        // The invite: a link wherever it stands, an address, and the app's own link.
        let site = URL(string: "https://guest.example.com")!, link = "Abcdefghijklmnop_-123456789012"
        check("guests: the link is found in the text around it", GuestJoin.read("Mia invites you: https://guest.example.com/#\(link)\nSee you", site: site) == .link(link) && GuestJoin.read("https://guest.example.com#\(link)", site: site) == .link(link), "")
        check("guests: an address, and nothing else", GuestJoin.read(" Sam@Example.com ", site: site) == .email("sam@example.com") && ["sam", "sam@example", "a b@example.com", "https://other.example.com/#\(link)", ""].allSatisfy { GuestJoin.read($0, site: site) == nil }, "")
        let t = "abcdefghijklmnopqrstuvwxyz012345"
        check("guests: the app's link", GuestJoin.ticket(in: URL(string: "polyamorous://join?ticket=\(t)")!) == t, "")
        check("guests: other links are left alone", ["polyamorous://join", "polyamorous://join?ticket=short", "polyamorous://other?ticket=\(t)", "https://join?ticket=\(t)", "polyamorous://join?ticket=\(t)%20-w"].allSatisfy { GuestJoin.ticket(in: URL(string: $0)!) == nil }, "")

        // The host's list.
        let now = Date(), day = 86_400_000.0, ms = now.timeIntervalSince1970 * 1000
        let g = Guest(["id": id, "email": "sam@example.com", "pays": "api", "budget": 20, "spent": 3.25, "state": "in", "joined": ms - day, "last": ms - 300_500])
        check("guests: one who works on your credit", g?.state == .came && g?.left == 16.75 && g?.out == false && g?.words(now: now) == "$3.25 spent, last answer 5m ago" && g?.title == "sam@example.com", g?.words(now: now) ?? "none")
        let open = Guest(["id": id, "email": NSNull(), "pays": "api", "budget": 5, "spent": 0, "state": "open", "ends": ms + 3 * day]), seat = Guest(["id": id, "email": "kim@example.com", "pays": "seat", "months": 2, "state": "in", "until": ms - day])
        check("guests: a link nobody took, and a seat whose time is over", open?.email == nil && open?.words(now: now).hasPrefix("Whoever opens the link first") == true && seat?.over == true && seat?.out == false, "")
        let named = Guest(["id": id, "name": "Sam Berg", "email": "sam@example.com", "pays": "api", "budget": 20, "spent": 0, "state": "open", "ends": ms + 3 * day])
        check("guests: one with a name is called that, and the address stands under it", named?.title == "Sam Berg" && named?.words(now: now).hasPrefix("sam@example.com · Invited, until ") == true, named?.words(now: now) ?? "")
        let typed = ["Sam sam@example.com", "Sam Berg <sam@example.com>", "sam@example.com, Sam", "sam@example.com", "  "].map(Guest.read)
        check("guests: a name and an address in one line", typed.map { $0.name ?? "-" } == ["Sam", "Sam Berg", "Sam", "-", "-"] && typed.map(\.email) == ["sam@example.com", "sam@example.com", "sam@example.com", "sam@example.com", ""], "\(typed)")
        check("guests: something unknown is no guest", Guest(["id": id, "state": "odd"]) == nil && Guest(["state": "in"]) == nil, "")
    }

    /// --guest-check host: makes a link on the live server as the Guests tab does, gives more and takes it back. Needs this Mac's key.
    static func host() async {
        guard ProcessInfo.processInfo.environment["COWORKER_CODE_SUPPORT"] != nil else { print("Set the data folder first."); exit(2) }
        var bad = 0
        func check(_ n: String, _ ok: Bool, _ d: String = "") { print("\(ok ? "PASS" : "FAIL")  \(n)\(d.isEmpty ? "" : ": " + d)"); if !ok { bad += 1 } }
        let l = GuestList.shared
        l.clipboard = NSPasteboard(name: .init("guest-check"))
        await l.refresh()
        let before = Set(l.guests.map(\.id))
        check("this Mac is known as a host", l.note?.bad != true, "\(before.count) there")
        let made = await l.invite(email: "", seat: false, amount: 2), link = l.clipboard.string(forType: .string) ?? ""
        guard made, let g = l.guests.first(where: { !before.contains($0.id) }) else { check("a link is made", false, l.note?.text ?? ""); exit(1) }
        check("a link is made and copied", g.state == .open && g.budget == 2 && GuestJoin.read(link) == .link(String(link.split(separator: "#").last ?? "")) && l.links[g.id] == link, l.note?.text ?? "")
        let seen = try? await Guests.call("join/look", ["link": link.split(separator: "#").last.map(String.init) ?? ""])
        check("whoever opens it sees what it gives", seen?.s("gift") == "$2 of Claude credit" && seen?.s("key") == nil, seen?.s("gift") ?? "nothing")
        func wait(_ f: () -> Bool) async { let end = Date().addingTimeInterval(20); while !f(), Date() < end { try? await Task.sleep(for: .seconds(0.2)) } }
        l.more(g, 5)
        await wait { l.guests.first { $0.id == g.id }?.budget == 7 }
        check("more is given", l.guests.first { $0.id == g.id }?.budget == 7, l.note?.text ?? "")
        l.end(g)
        await wait { !l.guests.contains { $0.id == g.id } }
        let after = try? await Guests.call("join/look", ["link": link.split(separator: "#").last.map(String.init) ?? ""])
        check("taken back, it is off the list and the link is dead", !l.guests.contains { $0.id == g.id } && l.links[g.id] == nil && after == nil, "")
        l.clipboard.releaseGlobally()
        exit(bad == 0 ? 0 : 1)
    }

    /// --guest-check TICKET: comes in for real, as the app does it, and goes again. With COWORKER_CODE_SUPPORT and COWORKER_CODE_PROFILES set
    /// to new folders, or your own app sees the guest.
    static func live(_ ticket: String) async {
        let env = ProcessInfo.processInfo.environment
        guard env["COWORKER_CODE_SUPPORT"] != nil, env["COWORKER_CODE_PROFILES"] != nil else { print("Set the two folders first."); exit(2) }
        var bad = 0
        func check(_ n: String, _ ok: Bool, _ d: String = "") { print("\(ok ? "PASS" : "FAIL")  \(n)\(d.isEmpty ? "" : ": " + d)"); if !ok { bad += 1 } }
        let j = GuestJoin.shared, m = AppModel.shared
        func wait(_ s: Double = 60, _ f: () -> Bool) async { let end = Date().addingTimeInterval(s); while !f(), Date() < end { try? await Task.sleep(for: .seconds(0.2)) } }
        j.open(URL(string: "polyamorous://join?ticket=\(ticket)")!)
        await wait { if case .offer = j.step { return true }; return j.problem != nil }
        guard case .offer(let o) = j.step else { check("the link shows the offer", false, j.problem ?? "nothing came"); exit(1) }
        check("the link shows the offer", !o.host.isEmpty && !m.accounts.accounts.contains(where: Guests.isGuest), "\(o.host), \(o.gift)")
        j.accept(o)
        await wait(90) { if case .done = j.step { return true }; return j.problem != nil }
        guard let a = m.accounts.accounts.first(where: Guests.isGuest) else { check("the guest's account is there", false, j.problem ?? ""); exit(1) }
        check("the guest's account is there and signed in", m.accounts.isSignedIn(a.id), a.label)
        let s = m.usage.snapshots[a.id]
        check("it says what is left", s?.windows.first?.key == "guest_credit" && s?.error == nil, s?.plan ?? s?.error ?? "nothing")
        if let l = Launcher.claude(a, ["-p", "Say only: ready", "--model", "haiku"], cwd: env["COWORKER_CODE_SUPPORT"]) {
            let r = await Shell.run(l, timeout: 120)
            check("Claude Code answers on it", r.ok && r.out.localizedCaseInsensitiveContains("ready"), (r.out + r.err).trimmed.clipped(200))
        }
        await m.usage.refresh(a)
        check("what the answer cost is taken off", (m.usage.snapshots[a.id]?.windows.first?.used ?? 0) > (s?.windows.first?.used ?? 100), "\(s?.windows.first?.used ?? -1) to \(m.usage.snapshots[a.id]?.windows.first?.used ?? -1) %")
        let id = Guests.number(a) ?? ""
        m.accounts.remove(a)
        try? await Task.sleep(for: .seconds(2))
        let key = await GuestKey.read(id)
        check("removed, the key and the folder are gone", key == nil && !FileManager.default.fileExists(atPath: a.home) && m.accounts.account(a.id) == nil)
        exit(bad == 0 ? 0 : 1)
    }
}

/// The pages of `--look-shots DIR guests`.
@MainActor
enum GuestShots {
    private static var window: NSWindow?

    private static func list() -> [Guest] {
        let now = Date(), day = 86_400.0
        func at(_ d: Double) -> Date { now.addingTimeInterval(d * day) }
        return [
            Guest(id: "1", name: "Sam Berg", email: "sam@example.com", budget: 20, spent: 3.2, state: .came, joined: at(-2), last: at(-0.004)),
            Guest(id: "2", email: "kim@example.com", budget: 50, spent: 50, state: .came, joined: at(-9), last: at(-1)),
            Guest(id: "3", name: "Alexandra", email: "alexandra.longname@harbor.example", budget: 100, spent: 0, state: .open, ends: at(12)),
            Guest(id: "4", email: nil, budget: 10, spent: 0, state: .open, ends: at(14)),
            Guest(id: "5", email: "noor@example.com", seat: true, months: 3, state: .came, joined: at(-20), until: at(70)),
            Guest(id: "6", email: "lee@example.com", budget: 5, spent: 4.11, state: .ended, joined: at(-30), last: at(-4)),
        ]
    }

    /// The guest's own accounts page: one subscription, and what Mia gave.
    private static func accounts() {
        let now = Date(), home = Guests.home(GuestTests.id)
        let own = Account(id: "demo-claude", provider: .claude, home: "/tmp/demo-claude", host: nil, name: "sam", email: "sam@example.com", plan: "max"), guest = Account(id: "claude:" + home, provider: .claude, home: home, host: nil, name: "Guest of Mia")
        AppModel.shared.accounts.setForTests([own, guest])
        AppModel.shared.usage.setForTests(["demo-claude": LimitSnapshot(at: now, windows: [LimitWindow(key: "five_hour", label: "5h", used: 40, resetsAt: now.addingTimeInterval(7000), minutes: 300), LimitWindow(key: "seven_day", label: "Week", used: 22, resetsAt: now.addingTimeInterval(300_000), minutes: 10080)], plan: nil, status: "allowed", error: nil, source: "demo"),
                                           guest.id: Guests.reading(["budget": 20, "spent": 7.6], now: now)])
    }

    static func pages() -> [LookShots.Page] {
        func page(_ name: String, _ size: NSSize = NSSize(width: 1240, height: 700), tab: AccountsTab = .guests, _ then: @escaping () -> Void) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 1.4) {
                window?.close(); window = nil
                AppModel.shared.railPage = .chats
                AppModel.shared.projectFocus = nil
                AccountStrip.openAccounts()
                UserDefaults.standard.set(tab.rawValue, forKey: "accountsTab")
                then()
            }
        }
        func small<V: View>(_ name: String, _ width: CGFloat, _ then: @escaping () -> Void = {}, _ v: @escaping () -> V) -> LookShots.Page {
            LookShots.Page(name: name, wait: 1, window: { window }) {
                then()
                window?.close()
                let m = AppModel.shared, host = NSHostingView(rootView: v().padding(24).frame(width: width).environmentObject(m).environmentObject(m.accounts).environmentObject(m.usage).environmentObject(m.sessions))
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = host
                w.orderFront(nil)
                window = w
            }
        }
        func join(_ name: String, _ s: GuestJoin.Step, needsClaude: Bool = false) -> LookShots.Page { small("join-" + name, 380, { GuestJoin.shared.setForTests(s, needsClaude: needsClaude) }) { GuestJoinView {} } }
        let links = ["3": "https://guest.example.com/#abc", "4": "https://guest.example.com/#def"]
        return [
            page("list") { GuestList.shared.setForTests(list(), links: links) },
            page("narrow", NSSize(width: 860, height: 700)) { GuestList.shared.setForTests(list(), links: links, note: ("Link copied. It works for one person, for 14 days.", false)) },
            page("none") { GuestList.shared.setForTests([]) },
            page("mine", tab: .subscriptions) { accounts() },
            small("seat", 700, { GuestList.shared.setForTests([]) }) { GuestsTab(email: "noor@example.com", seat: true) },
            small("add", 440, {}) { AddAccountSheet().padding(-24) },
            join("ask", .ask),
            join("address", .address(link: "x", host: "Mia", gift: "$20 of Claude credit", hint: "s•••@example.com")),
            join("code", .code(id: "x", email: "sam@example.com")),
            join("offer", .offer(.init(ticket: "x", host: "Mia", gift: "$20 of Claude credit", seat: false, email: "sam@example.com"))),
            join("done", .done(host: "Mia", gift: "$20 of Claude credit", seat: false)),
            join("install", .done(host: "Mia", gift: "$20 of Claude credit", seat: false), needsClaude: true),
            join("seat", .done(host: "Mia", gift: "a Claude seat for 3 months", seat: true)),
        ]
    }
}
