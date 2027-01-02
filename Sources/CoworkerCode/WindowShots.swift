import SwiftUI
import AppKit
import WebKit

/// The pictures of the window, the side panel, its home and the tasks (--look-shots DIR window), and the states only
/// pictures ask for: what the pointer is on, what was typed. Outside a picture run every one of them is off.
/// LOOK_ONLY=tasks,home takes only the pages whose names begin so.
@MainActor
enum WindowShots {
    /// Under the pointer: "header", "more", "tab", a task's id; "pull": the second tab halfway to another place.
    static var under: Set<String> = []
    static var typed = "", unfolded: Set<String> = []

    static func on(_ what: String) -> Bool { LookShots.offline && under.contains(what) }

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared, hub = LinearHub.shared
        hub.stand = { _, a in ["issue": ["id": a.s("id") ?? "HAR-90", "title": a.s("title") ?? "", "status": "Todo", "statusType": "unstarted",
                                         "description": "Guests see net prices on the page and gross ones in the email. Show **one** price, with tax, everywhere.\n\n- The page, the email and the invoice\n- Rounded per table, not per guest"]] }
        func tasks(connected: Bool = true) {
            hub.demo(projects: [LinearProject(id: "P-HAR-1", name: "Harbor", url: "https://linear.app/harbor", team: "HAR", status: "started"),
                                LinearProject(id: "P-ATL-1", name: "Maps", url: nil, team: "HAR", status: "started")], issues: ["P-HAR-1": LookDemo.tasks()], connected: connected)
        }
        /// A state from rest: the panel closed first, so what it holds is made anew.
        func page(_ name: String, size: NSSize = NSSize(width: 1240, height: 800), wait: Double = 1.1, _ show: @escaping () -> Void) -> Page {
            Page(name: name, size: size, wait: wait + 0.15) {
                (under, typed, unfolded) = ([], "", [])
                UserDefaults.standard.set(false, forKey: "tasksLaterOpen")
                hub.undoFinish()
                tasks()
                (m.fullArtifact, m.fullScreen) = (nil, false)
                show()
            }
        }
        func after(_ s: Double, _ then: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated(then) } }
        func open(_ t: DockTab?, on s: AgentSession? = nil, with others: [DockTab] = []) {
            m.selection = .session((s ?? LookDemo.calendar).id)
            m.showDock = false
            after(0.45) {
                m.dockTabs = others
                if let t { m.openDock(t) } else { m.dockTab = nil; m.showDock = true }
            }
        }
        func chat(_ title: String) -> AgentSession { m.sessions.sessions.first { $0.title == title } ?? LookDemo.calendar }
        /// A window of its own beside the main one, into the same folder.
        func shoot(_ name: String, _ w: @escaping @MainActor () -> NSWindow?) {
            guard let i = CommandLine.arguments.firstIndex(of: "--look-shots") else { return }
            let dir = CommandLine.arguments[i + 1], mode = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
            after(0.8) { if let w = w() { Shots.capture(w, "\(dir)/window-\(name)-\(mode).png") } }
        }
        let all: [Page] = [
            page("tasks") { open(.tasks) },
            page("tasks-hover") { under = ["HAR-39"]; open(.tasks) },
            page("tasks-open") { hub.toOpen = "HAR-44"; open(.tasks) },
            page("tasks-subs") { unfolded = ["HAR-39"]; UserDefaults.standard.set(true, forKey: "tasksLaterOpen"); open(.tasks) },
            page("tasks-find") { typed = "re"; open(.tasks) },
            page("tasks-new") { typed = "Gift wrapping"; open(.tasks) },
            page("tasks-done", wait: 1.5) { open(.tasks); after(0.9) { hub.finish(LookDemo.tasks()[2], scope: "P-HAR-1") } },
            page("tasks-gone", wait: 2.6) { open(.tasks); after(0.7) { hub.finish(LookDemo.tasks()[2], scope: "P-HAR-1") } },
            page("tasks-unlinked") { open(.tasks, on: chat("Offline tiles")) },
            page("tasks-offline") { open(.tasks); tasks(connected: false) },
            page("home") { open(nil) },
            page("home-more") { under = ["more"]; open(.empty) },
            page("home-plain") { open(nil, on: chat("Offline tiles")) },
            page("home-new-chat") { open(nil, on: LookDemo.fresh) },
            page("closed") { m.selection = .session(LookDemo.calendar.id) },
            page("closed-hover") { under = ["header"]; m.selection = .session(chat("Login on iPad").id) },
            page("work-moves", wait: 1.6) {
                let s = m.sessions.create(provider: .claude, cwd: LookDemo.calendar.cwd, title: "Move the bookings")
                (s.engineId, s.titleBy) = ("demo-moves", "user")
                var said = TItem(kind: .assistant, text: "All 214 bookings are in the new calendar, each on its old day.")
                said.meta["uuid"] = "u1"
                var end = TItem(kind: .result); end.meta["duration"] = "165"
                var run = TItem(kind: .tool); (run.toolName, run.toolInput, run.status) = ("Bash", #"{"command":"pnpm test booking","description":"Run the booking tests"}"#, "running")
                s.items = [TItem(kind: .user, text: "Move the old bookings to the new calendar"), said, end, TItem(kind: .user, text: "Now test every old link, in all three languages"), run]
                // Sent since, and not read yet.
                var waits = TItem(kind: .user, text: "And write the note for the team"); waits.meta = ["msg": "w1", "queued": "1"]
                s.items.append(waits)
                s.state = .running
                m.selection = .session(s.id)
            },
            page("work-moved", wait: 1.8) {
                if let s = m.sessions.sessions.last(where: { $0.title == "Move the bookings" && $0.state.busy }) { m.selection = .session(s.id); m.sessions.moveWorkAside(s); m.foldedSessions = []; m.hideSubSessions = false }
            },
            page("sub-chat") { under = ["header"]; m.selection = .session(chat("Test in landscape").id) },
            page("line") { Look.shared.divide = .line; open(.tasks) },
            page("apart") { Look.shared.divide = .apart; open(.tasks) },
            page("apart-hidden") { Look.shared.divide = .apart; m.showSidebar = false; open(.tasks) },
            page("list-hidden") { m.showSidebar = false; open(.tasks) },
            page("list-hidden-closed") { m.showSidebar = false; m.selection = .session(LookDemo.calendar.id) },
            page("list-peek") { under = ["peek"]; m.showSidebar = false; m.selection = .session(LookDemo.calendar.id) },
            page("list-hidden-jobs") { m.showSidebar = false; m.selection = .jobs },
            page("all-hidden") { m.showSidebar = false; m.showRail = false; open(.tasks) },
            page("rail-hidden") { m.showRail = false; open(.tasks) },
            page("full-screen") { m.fullScreen = true; open(.tasks) },
            page("full-screen-hidden") { m.fullScreen = true; m.showSidebar = false; open(.tasks) },
            page("narrow", size: NSSize(width: 960, height: 640)) { open(.tasks) },
            page("narrow-hidden", size: NSSize(width: 960, height: 640)) { m.showSidebar = false; open(nil) },
            page("tabs") { under = ["tab"]; open(.tasks, with: [.files, .browser, .terminal]) },
            page("tabs-pull") { under = ["pull"]; open(.chat(sideChat().id), with: [.chat(sideChat().id), .files, .browser, .tasks]) },
            page("tabs-usual") { open(.browser, with: [.chat(sideChat(titled: "Side chat").id), .files, .browser, .tasks]) },
            page("tabs-long") { open(.files, with: [.chat(sideChat().id), .chat(sideChat(titled: "btw: Does the export keep the time zones of the guests?").id), .files, .tasks]) },
            page("tabs-many") { open(.info, with: [.files, .browser, .terminal, .tasks, .skills, .activity]) },
            page("try", wait: 1.6) { trying { _ in open(nil, on: tryChat()); after(0.5) { m.showDock = false } } },
            page("try-side", wait: 1.8) { trying { p in open(nil, on: tryChat()); after(0.5) { tryOpen(p) } } },
            page("four", wait: 1.6) { m.selection = .session(phones().id); after(0.5) { m.showDock = false } },
            page("four-side", wait: 1.8) { let s = phones(); m.selection = .session(s.id); after(0.5) { fourOpen(s) } },
            page("tabs-kinds") { trying { p in open(.chat(sideChat().id), with: [.chat(sideChat().id), .artifact, .files]); after(0.6) { m.dockArtifact = ArtifactRef(path: p, title: "Book a table") } } },
            page("side-chat") { open(.chat(sideChat().id), with: [.tasks]) },
            // The cloud's marks (CloudMarks.swift): on its way there, back, and getting a file from this Mac.
            page("mark-going", wait: 1.6) { marked { $0.leaving.insert($1.id) } },
            page("mark-back", wait: 1.6) { marked { $0.putForTests($1.id, away($1, back: true)) } },
            page("mark-mac", wait: 1.6) {
                marked { cloud, p in
                    var get = TItem(kind: .tool); (get.toolName, get.toolInput, get.status) = ("Bash", #"{"command":"bash /home/user/.coworker-cloud/bin/bring.sh demo /Users/me/harbor/seasons.sqlite"}"#, "running")
                    p.items = [TItem(kind: .user, text: "Check the old seasons too"), TItem(kind: .assistant, text: "The old seasons are in a file that stayed on your Mac. I need it for this."), get]
                    p.banner = "Sending “seasons.sqlite” to the cloud: 41 of 128 MB"
                    cloud.bringing.insert(p.id); cloud.putForTests(p.id, away(p))
                }
            },
            page("mark-none") { marked { _, _ in } },
            // It works in the cloud beside its chat: at work there, and between two questions.
            page("side-chat-cloud", wait: 1.8) {
                let c = sideChat(titled: "btw: Still running?"), cloud = CloudHandoff.shared
                guard let p: AgentSession = LookDemo.calendar else { return }
                let both: [AgentSession] = [c, p]
                c.items = [TItem(kind: .user, text: "Is the import still running?")]
                open(.chat(c.id), with: [.tasks])
                for s in both { cloud.putForTests(s.id, CloudHandoff.Record(session: s.id, sid: "demo", machine: "demo", epoch: 1, cwd: s.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date(), closed: s === p ? true : nil, mail: true)) }
                after(9) { for s in both { cloud.putForTests(s.id, nil) } }
            },
            page("browser", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path) },
            page("browser-preview", wait: 2.5) {
                open(.browser)
                // A disconnected browser. An optional local fixture exercises the live preview.
                let fixture = ProcessInfo.processInfo.environment["LOOK_LOCAL_PAGE"].flatMap(URL.init(string:))
                let b = m.browser
                b.stop()
                b.ready = true
                let request = b.openPreview(fixture.flatMap { PageTrouble.port($0) == nil ? nil : $0 } ?? URL(string: "https://harbor.example/book")!)
                Task { await request.value; b.ready = false }
            },
            page("browser-empty", wait: 4) {
                trying { _ in }
                browsing(LookDemo.root.appendingPathComponent("out/book.html").path)
                after(2.5) { open(.browser, on: LookDemo.calendar) }
            },
            page("browser-standard", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path, mode: .standard) },
            page("device-mobile", wait: 5) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path, .mobile) },
            page("device-tablet", wait: 5) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path, .tablet) },
            page("device-laptop", wait: 5) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path, .laptop) },
            page("device-desktop", wait: 5) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path, .desktop) },
            page("browser-asks", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path)
                after(5) { m.browser.ask = BrowserAsk(origin: "https://example.com", site: "example.com", microphone: true, camera: false, calls: []) } },
            page("browser-asks-long", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path)
                after(5) { m.browser.ask = BrowserAsk(origin: "https://example.com", site: "a-long-name.bookings.example.com", microphone: true, camera: true, calls: []) } },
            page("browser-asks-blocked", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path)
                after(5) { m.browser.ask = BrowserAsk(origin: "https://example.com", site: "example.com", microphone: true, camera: false, calls: [], blocked: true) } },
            page("browser-login", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path); after(5) { signing() } },
            page("browser-login-chat", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path); after(5) { signing(chat: "Book a table") } },
            page("browser-login-several", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path); after(5) { signing(2) } },
            page("browser-login-none", wait: 7) { trying { _ in }; browsing(LookDemo.root.appendingPathComponent("out/book.html").path); after(5) { signing(0) } },
            page("files") { open(.files) },
            page("skills") { open(.skills) },
            page("settings-tab") { open(.info) },
            page("accounts") { m.selection = .accounts },
            page("jobs") { m.selection = .jobs },
            page("needs-you") { m.selection = .needsYou },
            page("library") { m.selection = .skills },
            page("workspaces") { m.selection = .workspaces },
            page("accounts-panel") { m.selection = .accounts; after(0.3) { m.dockTabs = []; m.dockTab = nil; m.showDock = true } },
            page("compare") { m.selection = .fan(fan()) },
            page("compare-hidden") { m.showSidebar = false; m.selection = .fan(fan()) },
            page("file") { m.selection = .session(LookDemo.calendar.id); m.fullArtifact = picture() },
            page("file-hidden") { m.showSidebar = false; m.selection = .session(LookDemo.calendar.id); m.fullArtifact = picture() },
            page("look") { m.selection = .session(LookDemo.calendar.id); LookPanel.show(); shoot("look-panel") { LookPanel.open } },
            page("look-off") { LookPanel.show(); Look.shared.behind = .plain; shoot("look-off-panel") { LookPanel.open } },
            page("look-awake") { LookPanel.open?.close(); awake(); shoot("awake-section") { awakeWindow } },
            page("look-settings") { LookPanel.open?.close(); SettingsTab.open(.look) },
            page("quit") { m.selection = .session(LookDemo.calendar.id); m.quitConfirm = true },
            page("nap") {
                m.quitConfirm = false
                guard let s = LookDemo.calendar else { return }
                if !s.items.contains(where: { $0.meta[NapRow.key] != nil }) {
                    var n = TItem.note("Main hit its limit. Studio has it from here.")
                    n.meta[NapRow.key] = "Main"
                    s.append(n)
                }
                m.selection = .session(s.id)
            },
            // Last: this chat stays in the list.
            page("tasks-working") { working(); under = ["HAR-41"]; open(.tasks) },
        ]
        let only = (ProcessInfo.processInfo.environment["LOOK_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all : all.filter { p in only.contains { $0.hasSuffix(".") ? p.name == $0.dropLast() : p.name.hasPrefix($0) } }
    }

    // MARK: what some of them need, made once

    private static func away(_ s: AgentSession, back: Bool = false) -> CloudHandoff.Record {
        CloudHandoff.Record(session: s.id, sid: "demo", machine: "demo", epoch: 1, cwd: s.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date(), recalled: back ? true : nil, mail: true)
    }
    private static var before: [TItem]?
    /// The calendar chat in one state of the cloud, and in none of the others.
    private static func marked(_ made: (CloudHandoff, AgentSession) -> Void) {
        guard let p: AgentSession = LookDemo.calendar else { return }
        let cloud = CloudHandoff.shared
        if before == nil { before = p.items }
        cloud.leaving.remove(p.id); cloud.bringing.remove(p.id); cloud.putForTests(p.id, nil)
        (p.items, p.banner) = (before ?? [], nil)
        AppModel.shared.selection = .session(p.id)
        made(cloud, p)
    }

    private static func sideChat(titled title: String = "btw: Which weeks are read ahead?") -> AgentSession {
        let store = AppModel.shared.sessions
        if let s = store.sideChats(of: LookDemo.calendar).first(where: { $0.title == title }) { return s }
        let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, parent: LookDemo.calendar, kind: .fork, title: title)
        s.side = true
        s.items = [TItem(kind: .user, text: "Which weeks are read ahead?"), TItem(kind: .assistant, text: "The next two. The one before is kept from when you were on it.")]
        s.engineId = "demo-side"
        return s
    }

    /// A chat at work in the side panel’s browser: a real page, opened and pressed on as a chat does it (with Chrome installed).
    /// The line over the page that signs in.
    private static func signing(_ count: Int = 1, chat: String? = nil) {
        let b = AppModel.shared.browser
        guard let tab = b.active else { return }
        b.ask = nil
        b.loginAsks = [:]
        b.loginPinned = true
        b.login = BrowserLogin(tab: tab, origin: "https://harbor.example", site: "harbor.example", logins: ["ada@example.com", "bookings@example.com"].prefix(count).map { VaultItem(title: "harbor.example", username: $0) }, chat: chat)
    }

    private static func browsing(_ page: String, _ device: BrowserPreview.Device? = nil, mode: BrowserMode = .headless) {
        let m = AppModel.shared, b = m.browsers.controller(mode), s = tryChat()
        if !b.ready { (b.profileDir, b.backend) = (LookDemo.root.appendingPathComponent(mode.folder).path, .own) }
        m.selection = .session(s.id)
        Task { @MainActor in
            let said = await m.browsers.run("browser_open", ["url": page, "mode": mode.rawValue], chat: s.id)
            b.preview = BrowserPreview(enabled: device != nil, device: device ?? .mobile)
            let line = said.text.components(separatedBy: "\n").first { $0.contains("19:30") } ?? ""
            let n = Int(line.drop { $0 != "[" }.dropFirst().prefix { $0.isNumber }) ?? 1
            for _ in 0..<12 { _ = await b.hands.run("browser_act", ["steps": [["do": "click", "ref": n]] as [JSON]], chat: s.id); try? await Task.sleep(for: .seconds(0.3)) }
        }
    }

    /// An agent that built a page and is testing it: the page's file, its picture, and the calls that made and read them.
    private static func trying(_ then: @escaping @MainActor (String) -> Void) {
        let out = LookDemo.root.appendingPathComponent("out"), page = out.appendingPathComponent("book.html"), pic = out.appendingPathComponent("20261225-131116-ED67EA.png")
        let html = """
        <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Book a table</title>
        <style>body{margin:0;padding:28px;font:14px -apple-system,sans-serif;color:#1d1d1f;background:#fff}h1{font-size:19px;margin:0 0 16px}.d{display:flex;gap:8px;margin-bottom:14px}
        .d button{flex:1;border:1px solid #d9d9de;background:#fff;border-radius:9px;padding:11px 0;font:inherit;color:inherit}.d button.on{background:#1d1d1f;color:#fff;border-color:#1d1d1f}p{color:#6e6e73}</style>
        <h1>Book a table</h1><div class="d"><button>Mon 28</button><button class="on">Tue 29</button><button>Wed 30</button><button>Thu 31</button></div>
        <div class="d"><button>18:00</button><button>18:30</button><button class="on">19:00</button><button>19:30</button><button>20:00</button></div><p id="p">Tuesday at 19:00, for two.</p>
        <script>document.querySelectorAll('.d').forEach(d=>d.onclick=e=>{if(e.target.tagName!='BUTTON')return;d.querySelectorAll('button').forEach(b=>b.classList.toggle('on',b==e.target));p.textContent=[...document.querySelectorAll('.on')].map(b=>b.textContent).join(' at ')+', for two.'})</script>
        """
        try? html.write(to: page, atomically: true, encoding: .utf8)
        if FileManager.default.fileExists(atPath: pic.path) { then(page.path); return }
        let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 620, height: 260))
        v.loadFileURL(page, allowingReadAccessTo: out)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            v.takeSnapshot(with: nil) { img, _ in
                if let t = img?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: pic) }
                then(page.path)
            }
        }
    }

    /// What a click on the picture opens.
    private static func tryOpen(_ p: String) { SeenPage(file: p).open(picture: LookDemo.root.appendingPathComponent("out/20261225-131116-ED67EA.png").path) }

    private static func tryChat() -> AgentSession {
        let store = AppModel.shared.sessions
        if let s = store.sessions.first(where: { $0.title == "Booking page" }) { return s }
        let out = LookDemo.root.appendingPathComponent("out").path
        func tool(_ name: String, _ input: [String: String], _ output: String = "") -> TItem {
            var i = TItem(kind: .tool)
            (i.toolName, i.toolInput, i.toolOutput, i.status) = (name, JSONText.encode(input), output, "done")
            return i
        }
        var read = tool("Read", ["file_path": "/tmp/shots/book.png"])
        read.meta["images"] = out + "/20261225-131116-ED67EA.png"
        let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "Booking page")
        s.items = [TItem(kind: .user, text: "Build the page where guests book a table, and test it."), TItem(kind: .assistant, text: "The days and times work. I'm testing it on small screens now."),
                   tool("Write", ["file_path": out + "/book.html", "content": "<!doctype html>"]), tool("Bash", ["command": "mkdir -p /tmp/shots && bin/pageshot \(out)/book.html /tmp/shots/book.png 620 light", "description": "Take a picture of the page"]), read]
        s.state = .running
        s.turnStart = Date().addingTimeInterval(-95)
        s.engineId = "demo-try"
        return s
    }

    /// Four pictures of a phone an agent looked at, in one run of calls.
    private static func fourOpen(_ s: AgentSession) {
        let all = s.items.filter { $0.kind == .tool }.compactMap { $0.meta["images"] }
        ArtifactWidgets.showInPanel(ArtifactRef(path: all.last ?? "", title: "4 pictures", widget: .carousel, paths: all, options: ["titles": "home.png|quiz.png|answer.png|done.png", "at": "3"]))
    }
    private static func phones() -> AgentSession {
        let store = AppModel.shared.sessions
        if let s = store.sessions.first(where: { $0.title == "Quiz on phones" }) { return s }
        let out = LookDemo.root.appendingPathComponent("out")
        var calls: [TItem] = []
        for (k, name) in ["home", "quiz", "answer", "done"].enumerated() {
            let file = out.appendingPathComponent("20261225-13111\(k)-ED67E\(k).png"), size = NSSize(width: 390, height: 844)
            let img = NSImage(size: size, flipped: true) { r in
                NSColor(white: 0.98, alpha: 1).setFill(); r.fill()
                (name.capitalized as NSString).draw(at: NSPoint(x: 24, y: 70), withAttributes: [.font: NSFont.systemFont(ofSize: 34, weight: .bold), .foregroundColor: NSColor(white: 0.1, alpha: 1)])
                for i in 0..<5 {
                    (i == k ? NSColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 0.25) : NSColor(white: 0.9, alpha: 1)).setFill()
                    NSBezierPath(roundedRect: NSRect(x: 24, y: 150 + Double(i) * 92, width: 342, height: 74), xRadius: 14, yRadius: 14).fill()
                }
                return true
            }
            if let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: file) }
            var i = TItem(kind: .tool)
            (i.toolName, i.toolInput, i.status) = ("Read", JSONText.encode(["file_path": "/tmp/shots/\(name).png"]), "done")
            i.meta["images"] = file.path
            calls.append(i)
        }
        let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "Quiz on phones")
        s.items = [TItem(kind: .user, text: "Photograph the quiz on a phone."), TItem(kind: .assistant, text: "All four screens are here.")] + calls + [TItem(kind: .assistant, text: "Each one fits."), TItem(kind: .result)]
        s.engineId = "demo-phones"
        return s
    }

    private static func fan() -> UUID {
        let store = AppModel.shared.sessions
        if let f = store.fans.first { return f.id }
        let runs = ["Run A", "Run B"].map { t -> AgentSession in
            let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, parent: LookDemo.calendar, kind: .fan, title: t)
            s.items = [TItem(kind: .user, text: "Draw the empty state."), TItem(kind: .assistant, text: "Drawn, with one line and one button."), TItem(kind: .result)]
            return s
        }
        let g = FanGroup(parentId: LookDemo.calendar.id, prompt: "Draw the empty state of the calendar.", runIds: runs.map(\.id))
        store.fans.append(g)
        return g.id
    }

    /// The two rows about sleep alone: they stand far down in Settings.
    private static func awake() {
        UserDefaults.standard.set(true, forKey: Prefs.lidGrace)
        let form = Form { Section("Chats") { LidGraceSetting(); CloudSleepSettings() } }.formStyle(.grouped).frame(width: 520, height: 330)
        let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 520, height: 330), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: form)
        w.orderFront(nil)
        awakeWindow = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { UserDefaults.standard.removeObject(forKey: Prefs.lidGrace) }
    }
    private static var awakeWindow: NSWindow?

    private static func picture() -> ArtifactRef { ArtifactRef(path: LookDemo.root.appendingPathComponent("out/calendar.png").path, title: "New calendar") }

    private static func working() {
        let store = AppModel.shared.sessions
        guard !store.sessions.contains(where: { $0.title == "Move the calendar to the new grid" }) else { return }
        let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, title: "Move the calendar to the new grid")
        s.items = [TItem(kind: .user, text: TaskChats.ask + "HAR-41: Move the calendar to the new grid")]
        s.state = .running
        s.turnStart = Date().addingTimeInterval(-80)
    }
}
