import SwiftUI
import AppKit

/// The pages of `--look-shots DIR sidebar`: the slim rail and the lists beside it, your icon and its menu, a new chat
/// and the message box, each in the states a person meets. SIDEBAR_ONLY=slim,new-chat takes only those.
@MainActor
enum SidebarShots {
    /// The chat whose row is drawn as if the pointer were on it.
    static var pointer: UUID?

    /// A sub-chat working in a different folder, with enough work after its question to fill several pages.
    @discardableResult
    static func longQuestion(_ s: AgentSession, in folder: String) -> TItem {
        s.cwd = folder
        var q = TItem(kind: .permission)
        q.status = "pending"
        let choices = ["Local time", "UTC"].map { AskForm.Option(label: $0) }
        let field = AskForm.Field(id: "zone", question: "Which time zone should the report use?", kind: .one, options: choices, other: true)
        q.meta = ["ask": AskForm(fields: [field]).text, "later": "1"]
        s.items = [TItem(kind: .user, text: "Check the booking dates."), q]
        s.asksLater.insert(q.id)
        s.append(TItem(kind: .assistant, text: "I’ll check the weekends and public holidays while you decide."))
        for day in 1...420 {
            var call = TItem(kind: .tool)
            call.toolName = "Read"; call.status = "done"; call.toolInput = "day-\(day).csv"
            s.append(call)
            if day.isMultiple(of: 7) { s.append(TItem(kind: .assistant, text: "Checked week \(day / 7).")) }
        }
        s.state = .running
        return q
    }

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        prepare()
        let m = AppModel.shared, d = UserDefaults.standard, store = m.sessions
        func named(_ t: String) -> AgentSession? { store.sessions.first { $0.title == t } }

        /// Every page begins here: the bar as it comes, the Chats list, nothing open over it.
        func chats(_ s: AgentSession? = nil, focus: UUID? = nil) {
            FloatingMenu.shared.hide()
            NotificationCenter.default.post(name: open, object: "nothing")
            ActivityMonitorTests.endDemo()
            AppUpdater.shared.demo(nil)
            NeedsYouIndex.shared.outside = []
            let was = pointer.flatMap { store.session($0) }
            pointer = nil
            for s in store.sessions where CloudHandoff.shared.inCloud(s) { CloudHandoff.shared.putForTests(s.id, nil) }
            if FinishedChats.shared.here { FinishedChats.shared.toggleHere() }
            NavDragState.shared.dragging = nil
            ChatWindows.shared.open.forEach(ChatWindows.shared.close)
            m.railOut = false
            was?.objectWillChange.send()
            for k in [SlimPlaces.key, NavOrder.key, NavPlaces.listKey, RailUnpinned.key, Prefs.userIcon, RailProjects.hiddenKey, "sidebarWidth", AccountStrip.cliKey, AccountStrip.limitKey, Prefs.lidGrace] { d.removeObject(forKey: k) }
            StartOn.shared.set(nil)
            SleepSwitch.shared.demo(.allow)
            PhoneDevices.shared.demo(nil)
            SafeCam.shared.demo(on: false)
            You.shared.style = You.start
            Look.shared.projectIcons = .color
            m.railPage = .chats
            m.projectFocus = focus
            m.selection = .session((s ?? LookDemo.calendar).id)
        }
        func list(_ p: NavItem) { chats(); m.railPage = p }
        /// `lid`: its switch for the closed lid is on.
        func sleep(_ stage: SleepStage, lid: Bool = false) {
            d.set(lid, forKey: Prefs.lidGrace)
            SleepSwitch.shared.demo(stage)
            after(0.4) { NotificationCenter.default.post(name: open, object: "sleep") }
            after(1.4) { shot("sleep-\(stage.rawValue)\(lid ? "-lid" : "")-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
        }
        /// The panel behind New chat's right-click, opened and taken by itself too.
        func start(_ name: String) {
            after(0.6) { NotificationCenter.default.post(name: open, object: "start") }
            after(1.7) { shot(name + "-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
        }
        func devices(_ name: String, line: Bool = true, invite: Bool = false, unfold: String? = nil, cam: Bool = false) {
            SafeCam.shared.demo(on: cam, watched: cam)
            var l = PhoneDevices.demoList
            if !line { for i in l.indices { l[i].online = false } }
            PhoneDevices.shared.demo(l, line: line)
            after(0.4) { NotificationCenter.default.post(name: open, object: "devices") }
            if invite { after(0.7) { Task { await PhoneDevices.shared.letIn() } } }
            if let unfold { after(0.7) { PhoneDevices.shared.unfolded = unfold } }
            after(1.4) { shot(name + "-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
        }
        /// Harbor's employee, made once, with its site down since a quarter of an hour.
        @discardableResult func staff() -> (AgentSession, AgentSession) {
            let jobs = m.jobs, url = "https://harbor.example"
            if !jobs.jobs.contains(where: { $0.title == "Site watch" }) {
                jobs.hands = { _, _ in }
                var j = Job(title: "Site watch", prompt: "The booking site.", cwd: LookDemo.harbor.path)
                j.employee = Employee(sites: [SiteWatch(url: url)])
                jobs.upsert(j)
                jobs.siteDown(j.id, url, "HTTP 502", Date().addingTimeInterval(-900))
                let t = named("harbor.example is down")
                t?.append(TItem(kind: .assistant, text: "**What is wrong.** Every page answers 502. The server is up; the app behind it isn't.\n\n**Why.** The last deploy (`a41c9e2`, new calendar) reads `CALENDAR_KEY`, which isn't set in production. The app stops at its start, and the host restarts it every 10 seconds.\n\n**The fix**\n\n1. Set `CALENDAR_KEY` in production, as in staging.\n2. Deploy `a41c9e2` again.\n3. Until then, going back to `7be02d1` brings the site up at once."))
                t?.append(TItem(kind: .result))
            }
            let j = jobs.jobs.first { $0.title == "Site watch" }!, desk = jobs.thread(j)!, t = named("harbor.example is down")!
            t.state = .idle
            chats(desk)
            return (desk, t)
        }
        /// Until its picture is taken.
        func hideRecent() { after(0.3) { ColumnFold.shared.hideRecent(LookDemo.harbor.id, true) }; after(3) { ColumnFold.shared.hideRecent(LookDemo.harbor.id, false) } }
        /// Chats of three projects that just finished, one of them read, one with a question.
        func ended() {
            FinishedChats.shared.forget()
            for s in store.sessions where ["Offline tiles", "New post template", "Invoice export", "Booking report", "Email templates"].contains(s.title) { NeedsYouIndex.shared.markSeen(s.id, at: Date().addingTimeInterval(-7_200)) }
            for (t, ago) in [("Offline tiles", -30.0), ("New post template", -20), ("Invoice export", -10), ("Booking report", 4_000)] { named(t)?.lastWorked = Date().addingTimeInterval(-ago) }
            for t in ["Login on iPad", "Email templates", "Booking report"] { named(t).map { NeedsYouIndex.shared.markSeen($0.id) } }
            if let s = named("New post template"), !s.items.contains(where: { $0.text.hasSuffix("go out?") }) { s.items.insert(TItem(kind: .assistant, text: "The template is in. Shall it go out?"), at: s.items.count - 1) }
            // Two reached their goal, one of them read; the report of the other ends with an offer.
            for t in ["Invoice export", "Booking report"] { named(t)?.goal = Goal(text: "It is in the menu and the numbers match", state: .reached, ended: Date().addingTimeInterval(60)) }
            if let s = named("Invoice export"), !s.items.contains(where: { $0.text.hasSuffix("by mail?") }) { s.items.insert(TItem(kind: .assistant, text: "The export works. Want me to send it by mail?"), at: s.items.count - 1) }
            SidebarOrder.shared.forgetUnread(); SidebarOrder.shared.noteActivity()
        }
        func update() {
            AppUpdater.shared.demo(.ready("0.1.0 (84)"))
            after(0.9) { AppUpdater.shared.demo(.ready("0.1.0 (84)"), pointed: true) }
        }
        func rowPointed(_ t: String) { pointer = named(t)?.id; named(t)?.objectWillChange.send() }
        /// A chat and a sub-chat at work in the cloud, once the list is there: their rows draw by themselves.
        func cloud() {
            after(0.4) {
                for t in ["Email templates", "Test in landscape"] {
                    guard let s = named(t) else { continue }
                    CloudHandoff.shared.putForTests(s.id, CloudHandoff.Record(session: s.id, sid: "demo", machine: "demo", epoch: 1, cwd: s.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date()))
                }
            }
        }
        /// The project's menu with Cloud Machine open beside it.
        func machine(_ name: String) {
            after(0.4) {
                guard let w = main, let p = m.workspaces.workspaces.first(where: { $0.id == LookDemo.harbor.id }) else { return }
                let entries = WorkspaceHeader.entries(for: p, store: m.workspaces, model: m) {}
                FloatingMenu.shared.show(entries, at: w.convertPoint(toScreen: NSPoint(x: 230, y: w.frame.height - 100)), in: w)
                for (i, e) in entries.enumerated() { if case .submenu("Cloud Machine", _, let inner) = e { FloatingMenu.shared.showSub(inner, title: "Cloud Machine", row: CGRect(x: 5, y: 5 + CGFloat(i) * 29, width: 220, height: 29)) } }
            }
            func menus() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> }.sorted { $0.frame.minX < $1.frame.minX } }
            after(1.4) { shot(name + "-menu") { menus().first }; shot(name + "-panel") { menus().count > 1 ? menus().last : nil } }
        }
        /// A chat sent to the cloud and back for one turn, a sub-chat of it there, two more on this Mac. Until its picture is taken.
        func split(all: Bool = false) {
            guard let s = named("Email templates") else { return }
            let more = ["Login on iPad", "Booking report"].compactMap(named), cloud = CloudHandoff.shared, was = ([s] + more).map(\.state)
            if all { chats() } else { chats(s, focus: LookDemo.harbor.id) }
            after(0.4) {
                for x in [s] + more { x.state = .running }
                cloud.mark(s.id, true); cloud.here = [s.id]
                if let c = named("Test in landscape") { cloud.putForTests(c.id, CloudHandoff.Record(session: c.id, sid: "demo", machine: "demo", epoch: 1, cwd: c.cwd, transcript: "/tmp/none.jsonl", git: nil, started: Date())) }
                SidebarOrder.shared.noteActivity()
            }
            after(3.4) { cloud.here = []; cloud.mark(s.id, false); for (x, st) in zip([s] + more, was) { x.state = st } }
        }
        func opened(_ text: String = "") -> AgentSession {
            let s = LookDemo.fresh
            chats(s)
            if !text.isEmpty { ComposerBus.shared.insert(text, into: s.id) }
            return s
        }

        let all: [Page] = [
            Page(name: "pending-question", wait: 1.8) {
                guard let other = named("Offline tiles") else { return }
                chats(focus: LookDemo.harbor.id)
                let c = store.create(provider: .claude, parent: LookDemo.files, kind: .sub, title: "Check booking dates")
                longQuestion(c, in: other.cwd)
                m.unfold(above: c)
                m.pickChat(c.id)
                after(2.0) { c.state = .idle; store.delete(c) }
            },
            Page(name: "column") { few(); chats(); RailWay.edge.set() },
            // The row at the foot: the list as wide as it comes, wide and at its least; each CLI.
            Page(name: "column-week") { chats(); RailWay.edge.set(); d.set("week", forKey: AccountStrip.limitKey) },
            Page(name: "column-codex") { chats(); RailWay.edge.set(); after(0.3) { d.set("codex", forKey: AccountStrip.cliKey) } },
            Page(name: "column-antigravity") { chats(); RailWay.edge.set(); after(0.3) { d.set("antigravity", forKey: AccountStrip.cliKey) } },
            Page(name: "column-wide") { chats(); RailWay.edge.set(); d.set(313.0, forKey: "sidebarWidth") },
            Page(name: "column-wide-week") { chats(); RailWay.edge.set(); d.set(313.0, forKey: "sidebarWidth"); d.set("week", forKey: AccountStrip.limitKey) },
            Page(name: "column-wide-codex") { chats(); RailWay.edge.set(); d.set(313.0, forKey: "sidebarWidth"); after(0.3) { d.set("codex", forKey: AccountStrip.cliKey) } },
            Page(name: "column-wide-low") { chats(); RailWay.edge.set(); d.set(313.0, forKey: "sidebarWidth"); LookDemo.limits(low: true); after(1.6) { LookDemo.limits() } },
            Page(name: "column-least") { chats(); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth") },
            // What new chats start on (StartOn.swift).
            Page(name: "column-start", wait: 2.2) { chats(); RailWay.edge.set(); start("column-start") },
            Page(name: "column-start-codex", wait: 2.2) { chats(); RailWay.edge.set(); StartOn.shared.set(StartPick(provider: .codex, model: "gpt-6.1-terra", effort: "xhigh")); start("column-start-codex") },
            Page(name: "full-start", wait: 2.2) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); start("full-start") },
            // The switch for the Mac's sleep, in each of its stages and in each bar.
            Page(name: "sleep-allow", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.allow) },
            Page(name: "sleep-working", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.working) },
            Page(name: "sleep-allow-lid", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.allow, lid: true) },
            Page(name: "sleep-working-lid", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.working, lid: true) },
            Page(name: "sleep-awake", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.awake) },
            Page(name: "sleep-forbid", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); sleep(.forbid) },
            Page(name: "sleep-column") { chats(); RailWay.edge.set(); SleepSwitch.shared.demo(.awake) },
            Page(name: "sleep-column-least") { chats(); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth"); SleepSwitch.shared.demo(.forbid) },
            Page(name: "sleep-slim") { chats(); Look.shared.bar = .slim; SleepSwitch.shared.demo(.awake) },
            // The phone beside it, and what a click on it shows.
            Page(name: "devices", wait: 1.8) { chats(); Look.shared.bar = .full; Look.shared.behind = .gray; RailWay.kept.set(); d.set(322.0, forKey: "sidebarWidth"); devices("devices") },
            Page(name: "devices-open", wait: 1.8) { chats(); RailWay.edge.set(); devices("devices-open", unfold: "this") },
            Page(name: "devices-cam", wait: 1.8) { chats(); RailWay.edge.set(); devices("devices-cam", cam: true) },
            Page(name: "devices-code", wait: 1.8) { chats(); RailWay.edge.set(); devices("devices-code", invite: true) },
            Page(name: "devices-cut", wait: 1.8) { chats(); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth"); devices("devices-cut", line: false) },
            Page(name: "slim-start", wait: 2.2) { chats(); Look.shared.bar = .slim; start("slim-start") },
            // An employee over its project's chats: its own chat, what it found, and one that is still looked into.
            Page(name: "crew") { few(); staff(); RailWay.edge.set() },
            Page(name: "crew-thread") { chats(staff().1); RailWay.edge.set(); rowPointed("harbor.example is down") },
            Page(name: "crew-working") { let t = staff().1; t.state = .running; t.turnStart = Date().addingTimeInterval(-41); chats(t); RailWay.edge.set() },
            Page(name: "crew-slim") { staff(); Look.shared.bar = .slim },
            // Hiring: the empty chat with its ready lines, one click on the first of them, and what starts somebody.
            Page(name: "crew-hire", wait: 1.8) { chats(); RailWay.edge.set(); HireDesk.shared.open(LookDemo.harbor) },
            Page(name: "crew-hired", wait: 1.8) {
                m.jobs.hands = { _, _ in }
                chats(); RailWay.edge.set(); HireDesk.shared.open(LookDemo.harbor)
                after(0.5) { if let s = m.selectedSession, let l = HireDesk.lines(s.cwd).first(where: { $0.job != nil }) { HireDesk.shared.take(l, s) } }
            },
            Page(name: "crew-triggers", wait: 2.0) {
                let (desk, _) = staff()
                RailWay.edge.set()
                after(0.8) {
                    guard let w = main else { return }
                    FloatingMenu.shared.show(m.jobs.triggers(desk), at: w.convertPoint(toScreen: NSPoint(x: w.frame.width - 330, y: 420)), in: w)
                }
                after(1.6) { shot("crew-triggers-menu") { FloatingMenu.shared.window }; FloatingMenu.shared.hide() }
            },
            // A chat in a window of its own, and what stands in its place.
            Page(name: "chat-window", wait: 2.0, window: { ChatWindows.shared.window(LookDemo.calendar.id) }) { chats(); ChatWindows.shared.show(LookDemo.calendar.id, frame: NSRect(x: 60, y: 60, width: 760, height: 720)) },
            Page(name: "chat-elsewhere") { chats(); ChatWindows.shared.show(LookDemo.calendar.id) },
            // What the row and the gear open, and the gear's right-click.
            Page(name: "column-settings", wait: 2.0) { chats(); RailWay.edge.set(); after(0.3) { NotificationCenter.default.post(name: open, object: "settings") } },
            Page(name: "column-gear", wait: 1.6, window: { main }) { chats(); RailWay.edge.set(); after(0.6) { NotificationCenter.default.post(name: open, object: "you") } },
            Page(name: "column-many") { many(); chats(); RailWay.edge.set() },
            // What is done, of every project: over them all, with one shown, under the pointer, folded, and in the other two bars.
            Page(name: "column-finished", wait: 1.6) { few(); ended(); chats(); RailWay.kept.set() },
            Page(name: "column-finished-project", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); RailWay.edge.set() },
            Page(name: "column-finished-least", wait: 1.6) { few(); ended(); chats(); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth") },
            // A new version: what its button says under the pointer, at the list's foot and on the rail.
            Page(name: "column-update", wait: 1.8, window: { main }) { chats(); RailWay.edge.set(); update() },
            Page(name: "rail-update", wait: 1.8, window: { main }) { chats(); Look.shared.bar = .full; RailWay.kept.set(); update() },
            Page(name: "column-finished-pointer", wait: 1.6) { few(); ended(); chats(); RailWay.edge.set(); rowPointed("Offline tiles") },
            Page(name: "column-finished-folded", wait: 1.6) { few(); ended(); chats(); RailWay.edge.set(); FinishedChats.shared.toggle(); after(3) { FinishedChats.shared.toggle() } },
            Page(name: "slim-finished-project", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); Look.shared.bar = .slim },
            Page(name: "full-finished-project", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); Look.shared.bar = .full; RailWay.kept.set() },
            // Kept to the project shown, and chats that work in the cloud.
            Page(name: "column-finished-here", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); RailWay.kept.set(); cloud(); FinishedChats.shared.toggleHere() },
            Page(name: "column-finished-here-least", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth"); FinishedChats.shared.toggleHere() },
            Page(name: "column-cloud", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); RailWay.kept.set(); cloud() },
            // Four at work, one of them there; the chat open came back for one turn. Then what a click on the pill has.
            Page(name: "column-cloud-split", wait: 2.2) { few(); ended(); split(); RailWay.kept.set() },
            Page(name: "column-cloud-split-least", wait: 2.2) { few(); ended(); split(); RailWay.edge.set(); d.set(210.0, forKey: "sidebarWidth") },
            Page(name: "slim-cloud-split", wait: 2.2) { few(); ended(); split(); Look.shared.bar = .slim },
            Page(name: "full-cloud-split", wait: 2.2) { few(); ended(); split(); Look.shared.bar = .full; RailWay.kept.set() },
            Page(name: "column-cloud-split-all", wait: 2.2) { few(); ended(); split(all: true); RailWay.kept.set() },
            Page(name: "column-cloud-split-menu", wait: 2.6) {
                few(); ended(); split(); RailWay.kept.set()
                after(1.0) { if let w = main { FloatingMenu.shared.show(CloudHandoff.shared.whereMenu(LookDemo.harbor), at: w.convertPoint(toScreen: NSPoint(x: 190, y: w.frame.height - 60)), in: w) } }
                after(1.8) { shot("column-cloud-split-menu-panel") { FloatingMenu.shared.window }; FloatingMenu.shared.hide() }
            },
            Page(name: "column-cloud-all", wait: 1.6) { few(); ended(); chats(); RailWay.kept.set(); cloud() },
            Page(name: "slim-finished-here", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); Look.shared.bar = .slim; cloud(); FinishedChats.shared.toggleHere() },
            Page(name: "full-finished-here", wait: 1.6) { few(); ended(); chats(focus: LookDemo.harbor.id); Look.shared.bar = .full; RailWay.kept.set(); cloud(); FinishedChats.shared.toggleHere() },
            Page(name: "slim-finished", wait: 1.6) { few(); ended(); chats(); Look.shared.bar = .slim },
            Page(name: "full-finished", wait: 1.6) { few(); ended(); chats(); Look.shared.bar = .full; RailWay.kept.set() },
            Page(name: "media") {
                chats()
                MediaPeek.shared.pretend([MediaItem(pid: 0, key: "demo", chat: LookDemo.calendar.id, kind: .video, path: ProcessInfo.processInfo.environment["MEDIA_DEMO"] ?? "/nowhere.mp4", name: "booking walkthrough.mp4", started: Date())])
                after(1.6) { shot("media-card") { MediaPeek.shared.window }; MediaPeek.shared.pretend([]) }
            },
            Page(name: "column-edge") { chats(); RailWay.edge.set(); m.railOut = true },
            Page(name: "column-kept") { chats(); RailWay.kept.set() },
            Page(name: "column-kept-alone") { chats(); RailWay.kept.set(); m.showSidebar = false },
            Page(name: "column-away-out") { chats(); RailWay.edge.set(); m.showSidebar = false; after(0.4) { m.railOut = true } },
            Page(name: "column-project") { chats(focus: LookDemo.harbor.id); RailWay.edge.set() },
            Page(name: "column-recent-hidden") { chats(focus: LookDemo.harbor.id); RailWay.edge.set(); hideRecent() },
            Page(name: "slim-recent-hidden") { chats(focus: LookDemo.harbor.id); Look.shared.bar = .slim; hideRecent() },
            Page(name: "full-recent-hidden") { chats(focus: LookDemo.harbor.id); Look.shared.bar = .full; RailWay.kept.set(); hideRecent() },
            Page(name: "full-recent") { chats(focus: LookDemo.harbor.id); Look.shared.bar = .full; RailWay.kept.set() },
            Page(name: "column-pointer") { chats(); RailWay.edge.set(); rowPointed("Email templates") },
            // One project's chats (Recent, the ones at work first) with no sign before them, one under the pointer: Pin, Archive and ⋮.
            Page(name: "column-project-pointer") { chats(focus: LookDemo.harbor.id); RailWay.edge.set(); rowPointed("Booking report") },
            // A chat's ⋮ menu, and its Advanced submenu opened beside it.
            Page(name: "column-chat-menu", wait: 2.0) {
                chats(); RailWay.edge.set()
                after(0.4) {
                    guard let w = main, let s = named("Email templates") else { return }
                    let entries = SessionMenu.entries(s, rename: nil)
                    FloatingMenu.shared.show(entries, at: w.convertPoint(toScreen: NSPoint(x: 230, y: w.frame.height - 120)), in: w)
                    for (i, e) in entries.enumerated() { if case .submenu(let t, _, let inner) = e { FloatingMenu.shared.showSub(inner, title: t, row: CGRect(x: 5, y: 5 + CGFloat(i) * 30, width: 220, height: 30)) } }
                }
                func menus() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> }.sorted { $0.frame.minX < $1.frame.minX } }
                after(1.2) { shot("column-chat-menu-panel") { menus().first }; shot("column-chat-menu-advanced") { menus().count > 1 ? menus().last : nil } }
            },
            // A quiet chat with a sub-chat at work: Send to Cloud can be picked on both.
            Page(name: "column-cloud-menu", wait: 2.0) {
                chats(); RailWay.edge.set()
                let sub = named("Test in landscape")
                sub?.state = .running
                after(0.4) {
                    guard let w = main, let s = named("Login on iPad") else { return }
                    FloatingMenu.shared.show(SessionMenu.entries(s, rename: nil), at: w.convertPoint(toScreen: NSPoint(x: 230, y: w.frame.height - 160)), in: w)
                }
                after(1.2) { shot("column-cloud-menu-panel") { NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> } } }
                after(1.6) { sub?.state = .idle }
            },
            // Cloud Machine in a project's menu: at work with a full disk, and asleep.
            Page(name: "column-machine", wait: 2.0) {
                chats(); RailWay.edge.set()
                let gb = 1_000_000_000
                CloudMachine.shared.demo(CloudReading(size: .before, awake: true, busy: 0.57, memory: 12_650 * 1_000_000, memoryFree: 9_300 * 1_000_000, disk: 20 * gb, diskFree: 560_000_000))
                machine("column-machine")
            },
            Page(name: "column-machine-asleep", wait: 2.0) {
                chats(); RailWay.edge.set()
                CloudMachine.shared.demo(CloudReading(size: .large), choice: .large)
                machine("column-machine-asleep")
            },
            // A project's menu while three chats work in it: the spinner with their number, Stop All and their names beside it.
            Page(name: "column-project-menu", wait: 2.0) {
                chats(); RailWay.edge.set()
                let busy = ["Login on iPad", "Email templates", "Booking report"].compactMap(named)
                let was = busy.map(\.state)
                for s in busy { s.state = .running }
                after(0.4) {
                    guard let w = main, let p = busy.first.flatMap({ m.project(of: $0) }) else { return }
                    let entries = WorkspaceHeader.entries(for: p, store: m.workspaces, model: m) {}
                    FloatingMenu.shared.show(entries, at: w.convertPoint(toScreen: NSPoint(x: 230, y: w.frame.height - 100)), in: w)
                    if case .submenu(let t, _, let inner)? = entries.first { FloatingMenu.shared.showSub(inner, title: t, row: CGRect(x: 5, y: 5, width: 220, height: 30)) }
                }
                func menus() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> }.sorted { $0.frame.minX < $1.frame.minX } }
                after(1.2) { shot("column-project-menu-panel") { menus().first }; shot("column-project-menu-running") { menus().count > 1 ? menus().last : nil } }
                // Then Advanced, in place of the first one.
                after(1.4) {
                    guard let p = busy.first.flatMap({ m.project(of: $0) }) else { return }
                    for case .submenu("Advanced", _, let inner) in WorkspaceHeader.entries(for: p, store: m.workspaces, model: m, edit: {}) { FloatingMenu.shared.showSub(inner, title: "Advanced", row: CGRect(x: 5, y: 168, width: 220, height: 28)) }
                }
                after(1.8) { shot("column-project-menu-advanced") { menus().count > 1 ? menus().last : nil }; for (s, x) in zip(busy, was) { s.state = x } }
            },
            // Send to Cloud on a chat's top line: before the click, while the machine is made ready, with its turns there (the pill over the
            // text box), at work there, and what a right-click on it has.
            Page(name: "cloud-button", wait: 1.6) { chats(named("Email templates")); RailWay.edge.set() },
            Page(name: "cloud-button-readying", wait: 1.6) {
                guard let s = named("Email templates") else { return }
                chats(s); RailWay.edge.set(); CloudHandoff.shared.asking.insert(s.id)
                s.banner = "Copying “map-lab” to the cloud: 124 of 432 MB"
                after(2.2) { CloudHandoff.shared.asking.remove(s.id); s.banner = nil }
            },
            Page(name: "column-cloud-next", wait: 2.0) {
                guard let s = named("Email templates") else { return }
                chats(s); RailWay.edge.set()
                CloudHandoff.shared.mark(s.id, true)
                after(2.6) { CloudHandoff.shared.mark(s.id, false) }
            },
            // Sent there when its hours for the day were used up.
            Page(name: "column-cloud-dawn", wait: 2.0) {
                guard let s = named("Email templates") else { return }
                chats(s); RailWay.edge.set()
                CloudHandoff.shared.mark(s.id, true); CloudHandoff.shared.dawn = [s.id]
                after(9) { CloudHandoff.shared.dawn = []; CloudHandoff.shared.mark(s.id, false) }
            },
            Page(name: "cloud-button-there", wait: 1.8) {
                chats(named("Email templates")); RailWay.edge.set(); cloud()
                after(2.4) { for t in ["Email templates", "Test in landscape"] { named(t).map { CloudHandoff.shared.putForTests($0.id, nil) } } }
            },
            Page(name: "cloud-button-menu", wait: 1.8) {
                guard let s = named("Email templates") else { return }
                chats(s); RailWay.edge.set()
                after(0.6) { if let w = main { FloatingMenu.shared.show(CloudButton.menu(s), at: w.convertPoint(toScreen: NSPoint(x: w.frame.width - 260, y: w.frame.height - 44)), in: w) } }
                after(1.2) { shot("cloud-button-menu-panel") { FloatingMenu.shared.window }; FloatingMenu.shared.hide() }
            },
            // New Subsession taken from a chat's menu: its row under the chat, before its first message.
            Page(name: "column-subsession", wait: 1.8) {
                chats(); RailWay.edge.set()
                guard let s = named("Email templates") else { return }
                after(0.4) { for case .item("New Subsession", _, _, _, let run) in SessionMenu.entries(s, rename: nil) { run() } }
                after(2.4) { store.children(of: s).filter(\.listed).forEach(store.delete) }
            },
            // A rail icon's right-click menu with Icon and Color open; Orchard's logo has see-through parts, its yellow behind them.
            Page(name: "rail-project-menu", wait: 2.0) {
                let bar = Look.shared.bar
                many(); chats(); Look.shared.bar = .slim
                guard let orchard = m.workspaces.workspaces.first(where: { $0.name == "Orchard" }) else { return }
                m.workspaces.update(orchard.id) { $0.color = ProjectColor.yellow.rawValue }
                after(0.4) {
                    guard let w = main, let o = m.workspaces.workspace(orchard.id) else { return }
                    let entries = RailProjectButton.entries(o, m)
                    FloatingMenu.shared.show(entries, at: w.convertPoint(toScreen: NSPoint(x: 60, y: w.frame.height - 200)), in: w)
                    for (i, e) in entries.enumerated() { if case .submenu(let t, _, let inner) = e { FloatingMenu.shared.showSub(inner, title: t, row: CGRect(x: 5, y: 5 + CGFloat(i) * 30, width: 220, height: 30)) } }
                }
                func menus() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> }.sorted { $0.frame.minX < $1.frame.minX } }
                after(1.2) { shot("rail-project-menu-panel") { menus().first }; shot("rail-project-menu-icon") { menus().count > 1 ? menus().last : nil }; shot("rail-project-menu-rail") { main } }
                after(1.8) { m.workspaces.update(orchard.id) { $0.color = nil }; few(); Look.shared.bar = bar }
            },
            // A picture in the side panel: its tab names it, its buttons stand over its top right corner (no second line).
            Page(name: "panel-image", wait: 2.2) {
                chats(); RailWay.edge.set()
                let path = NSTemporaryDirectory() + "coworker-panel-shot.png"
                if !FileManager.default.fileExists(atPath: path) {
                    let img = NSImage(size: NSSize(width: 1200, height: 800), flipped: false) { r in
                        NSGradient(colors: [.systemTeal, .systemIndigo])?.draw(in: r, angle: 35)
                        ("Booking page" as NSString).draw(at: NSPoint(x: 80, y: 360), withAttributes: [.font: NSFont.systemFont(ofSize: 90, weight: .bold), .foregroundColor: NSColor.white])
                        return true
                    }
                    if let t = img.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
                }
                // Once the chat chats() opened has settled: opening one closes the panel of the one before.
                after(0.5) { ArtifactWidgets.showInPanel(ArtifactRef(path: path)) }
                // Closed again once its picture is taken, for the pages after it.
                after(2.4) { m.showDock = false }
            },
            Page(name: "column-pinned") {
                chats(); RailWay.edge.set()
                for t in ["Invoice export", "Login on iPad"] { named(t)?.pinnedAt = Date() }
                store.objectWillChange.send()
                after(0.75) { for t in ["Invoice export", "Login on iPad"] { named(t)?.pinnedAt = nil } }
            },
            Page(name: "column-moved") { chats(); RailWay.edge.set(); d.set(SlimPlaces.start.toList(.jobs).unpin(.library).unpin(.activity).raw, forKey: SlimPlaces.key) },
            Page(name: "column-none") { chats(); RailWay.edge.set(); d.set(NavItem.allCases.reduce(SlimPlaces.start) { $0.unpin($1) }.raw, forKey: SlimPlaces.key) },
            Page(name: "column-drag") { chats(); RailWay.edge.set(); NavDragState.shared.dragging = .needsYou; d.set(SlimPlaces.start.toList(.needsYou).raw, forKey: SlimPlaces.key) },
            Page(name: "column-library") { list(.library); RailWay.edge.set(); m.selection = .skills },
            Page(name: "column-switcher", wait: 1.8) {
                chats(); RailWay.edge.set()
                after(0.5) { NotificationCenter.default.post(name: open, object: "switcher") }
                after(1.4) { shot("column-switcher-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
            },
            Page(name: "slim") { few(); chats(); Look.shared.bar = .slim; Look.shared.behind = .brand },
            Page(name: "many") { many(); chats() },
            Page(name: "many-open") { chats(); m.projectFocus = m.workspaces.workspaces.first { $0.name == "Lantern" }?.id; after(0.3) { NotificationCenter.default.post(name: open, object: "more") } },
            Page(name: "many-low", size: NSSize(width: 960, height: 520)) { chats(); after(0.3) { NotificationCenter.default.post(name: open, object: "more") } },
            Page(name: "many-wide", size: NSSize(width: 1500, height: 940)) { chats(focus: LookDemo.harbor.id) },
            Page(name: "many-gray") { chats(); Look.shared.projectIcons = .gray },
            Page(name: "many-switcher", wait: 1.8) {
                chats(focus: LookDemo.harbor.id)
                after(0.5) { NotificationCenter.default.post(name: open, object: "switcher") }
                after(1.4) { shot("many-switcher-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
            },
            Page(name: "full") { Look.shared.bar = .full; chats() },
            Page(name: "project") { chats(focus: LookDemo.harbor.id) },
            Page(name: "empty-project") {
                chats()
                m.selection = .accounts
                m.projectFocus = m.workspaces.workspaces.first { w in !w.isAssistant && !store.roots.contains { w.contains($0.cwd) } }?.id
            },
            Page(name: "pointer") { chats(); rowPointed("Email templates") },
            Page(name: "pointer-pull") { chats(); rowPointed("Table notes") },
            Page(name: "moved") {
                chats()
                d.set(SlimPlaces().toList(.jobs).unpin(.library).toRail(.activity).raw, forKey: SlimPlaces.key)
            },
            Page(name: "rail-hidden") { chats(); m.showRail = false },
            Page(name: "rail-hidden-project") { chats(focus: LookDemo.harbor.id); m.showRail = false },
            Page(name: "rail-hidden-jobs") { if m.jobs.jobs.isEmpty { Shots.demoJobs() }; list(.jobs); m.showRail = false },
            Page(name: "rail-hidden-full") { Look.shared.bar = .full; chats(focus: LookDemo.harbor.id); m.showRail = false },
            Page(name: "rail-hidden-many") { many(); chats(); m.showRail = false },
            Page(name: "rail-hidden-narrow", size: NSSize(width: 960, height: 520)) { many(); chats(); m.showRail = false },
            Page(name: "rail-hidden-away") { few(); chats(); m.showRail = false; m.showSidebar = false },
            Page(name: "rail-hidden-switcher", wait: 1.8) {
                chats(focus: LookDemo.harbor.id)
                m.showRail = false
                after(0.5) { NotificationCenter.default.post(name: open, object: "switcher") }
                after(1.4) { shot("rail-hidden-switcher-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
            },
            Page(name: "behind-project-ink", wait: 1.8) {
                chats(focus: LookDemo.harbor.id)
                Look.shared.behind = .ink
                after(0.5) { NotificationCenter.default.post(name: open, object: "switcher") }
                after(1.4) { shot("behind-project-ink-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
            },
            Page(name: "behind-ink-jobs") { if m.jobs.jobs.isEmpty { Shots.demoJobs() }; list(.jobs); Look.shared.behind = .ink; m.showRail = false },
            Page(name: "behind-ink-away") { chats(); Look.shared.behind = .ink; m.showSidebar = false },
            Page(name: "behind-apart") { chats(); Look.shared.divide = .apart },
            Page(name: "behind-strong") { chats(); Look.shared.color = 1 },
            Page(name: "behind-strong-project") { chats(focus: LookDemo.harbor.id); Look.shared.color = 1 },
            Page(name: "needs-you") { list(.needsYou); OutsideQuestionTests.show(chat: LookDemo.calendar.id) },
            Page(name: "jobs") { if m.jobs.jobs.isEmpty { Shots.demoJobs() }; list(.jobs) },
            Page(name: "library") { list(.library); m.selection = .skills },
            Page(name: "activity") { ActivityMonitorTests.demo(); list(.activity) },
            Page(name: "narrow", size: NSSize(width: 960, height: 640)) { chats() },
            Page(name: "new-chat", wait: 1.2) { _ = opened() },
            Page(name: "new-chat-typed", wait: 1.2) {
                _ = opened("Show the opening hours on the booking page, and gray out the days we are closed.\n\nThe hours are in settings, one line per day. Ask me about public holidays.")
            },
            Page(name: "new-chat-narrow", size: NSSize(width: 960, height: 620), wait: 1.2) { _ = opened() },
            Page(name: "new-chat-tall", size: NSSize(width: 1600, height: 1100), wait: 1.2) { _ = opened() },
            Page(name: "assistant", wait: 1.2) {
                chats()
                if let a = m.assistantThread, a.rowCount > 0 { m.newAssistantThread() } else { m.openAssistant() }
            },
            Page(name: "sent", wait: 3.6) {
                let s = opened("Kept while it moves")
                // The first message goes out: the same box glides to the foot with what is still in it.
                after(1.2) {
                    s.append(TItem(kind: .user, text: "Show the opening hours on the booking page."))
                    for (i, t) in [0.02, 0.1, 0.18, 0.28, 0.42].enumerated() { after(t) { shot("sent-\(i + 1)") { main } } }
                }
            },
            Page(name: "switcher", wait: 1.8) {
                chats(focus: LookDemo.harbor.id)
                after(0.5) { NotificationCenter.default.post(name: open, object: "switcher") }
                after(1.4) { shot("switcher-panel") { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } } }
            },
            Page(name: "you-menu", wait: 1.6) {
                chats()
                after(0.4) { NotificationCenter.default.post(name: open, object: "you") }
                after(1.0) { shot("you-menu-panel") { NSApp.windows.first { $0.isVisible && $0.contentView is NSHostingView<FloatingMenuView> } } }
            },
            Page(name: "you-faces", wait: 1.0) { chats(); You.shared.style = YouFace.all[0].id },
            Page(name: "you-sheet", wait: 2.2) {
                chats()
                after(0.4) { NotificationCenter.default.post(name: open, object: "you-sheet") }
                after(1.5) { shot("you-sheet-panel") { main?.attachedSheet } }
            },
        ]
        // Everything that can be behind the sidebar, over all chats and over one project's.
        let behind = Look.Behind.allCases.flatMap { b in
            [Page(name: "behind-\(b.rawValue)") { few(); chats(); Look.shared.behind = b }, Page(name: "behind-\(b.rawValue)-project") { few(); chats(focus: LookDemo.harbor.id); Look.shared.behind = b }]
        } + [Page(name: "behind-projects-many") { many(); chats() }]
        // SIDEBAR_ONLY=slim,behind*: only these, and those that begin so.
        let only = (ProcessInfo.processInfo.environment["SIDEBAR_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all + behind : (all + behind).filter { p in only.contains { $0.hasSuffix("*") ? p.name.hasPrefix($0.dropLast()) : p.name == $0 } }
    }

    /// Opens a panel for its picture: the views that own one listen while pictures are taken.
    static let open = Notification.Name("sidebarShots.open")

    // MARK: helpers

    private static func after(_ s: Double, _ run: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated(run) }
    }
    static var settings: NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
    private static var main: NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 && !($0 is NSPanel) } }
    /// Another picture beside the page's own: a menu, a sheet, a moment of a movement.
    private static func shot(_ name: String, _ window: @MainActor () -> NSWindow?) {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--look-shots"), i + 1 < args.count, let w = window() else { return }
        Shots.capture(w, "\(args[i + 1])/sidebar-\(name)-\(NSApp.appearance?.name == .darkAqua ? "dark" : "light").png")
    }

    /// The projects of `many` put away, for the dark pictures come after all the light ones.
    private static var more: [UUID] = []
    private static func few() { more.forEach { AppModel.shared.workspaces.setArchived($0, true) } }

    /// Eleven more made-up projects, as someone has them after a year: symbols, pictures of every kind, letters, and a few
    /// not used for weeks.
    private static func many() {
        let m = AppModel.shared
        guard more.isEmpty else { return more.forEach { m.workspaces.setArchived($0, false) } }
        func icon(_ w: Workspace, _ draw: (CGRect) -> Void) {
            let c = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            draw(CGRect(x: 0, y: 0, width: 128, height: 128))
            NSGraphicsContext.restoreGraphicsState()
            try? NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])?.write(to: ProjectIcons.customURL(w.id))
        }
        func word(_ s: String, _ size: CGFloat, _ color: NSColor) {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .heavy), .foregroundColor: color], z = s.size(withAttributes: a)
            s.draw(at: NSPoint(x: 64 - z.width / 2, y: 64 - z.height / 2), withAttributes: a)
        }
        let list: [(String, Double, ((CGRect) -> Void)?)] = [
            ("Lantern", 1, { r in NSColor.systemOrange.setFill(); NSBezierPath(roundedRect: r, xRadius: 28, yRadius: 28).fill(); word("L", 84, .white) }),
            ("Night Bus", 2, { r in NSColor.systemIndigo.setFill(); NSBezierPath(ovalIn: r).fill(); word("☾", 90, .white) }),
            ("Orchard", 3, { _ in word("✿", 130, .systemGreen) }),
            ("Paper Trail", 5, nil),
            ("Tide", 6, { r in NSGradient(colors: [.systemTeal, .systemBlue])?.draw(in: NSBezierPath(roundedRect: r, xRadius: 28, yRadius: 28), angle: 90); word("≈", 110, .white) }),
            ("Wordmark", 8, { r in NSColor.black.setFill(); r.fill(); word("words", 34, .white) }),
            ("Old Shop", 40, nil), ("Quarry", 50, nil), ("Radio Hour", 60, { r in NSColor.white.setFill(); r.fill(); word("✦", 120, .systemPink) }), ("Spare Parts", 90, nil), ("Velvet", 120, nil),
        ]
        for (name, days, draw) in list {
            let dir = LookDemo.root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let w = m.workspaces.add(dir.path, name: name), at = Date().addingTimeInterval(-days * 86_400)
            more.append(w.id)
            if let draw { icon(w, draw) }
            m.workspaces.update(w.id) { $0.added = at.addingTimeInterval(-86_400) }
            let s = m.sessions.create(provider: .claude, cwd: w.path, accountId: "", title: "First steps in " + name)
            s.items = [TItem(kind: .user, text: "Go"), TItem(kind: .result)]
            s.engineId = "demo-" + s.id.uuidString
            s.lastWorked = at
            if name != "Orchard" { NeedsYouIndex.shared.markSeen(s.id) }
            if name == "Tide" { s.lastWorked = Date(); s.state = .waiting; s.lastWorked = at }
        }
        ProjectIcons.shared.reloadCustom()
        SidebarOrder.shared.noteActivity()
    }

    /// The demo in more states: most chats read, one failed, one that goes on later, one with a pull request.
    private static var ready = false
    private static func prepare() {
        guard !ready else { return }
        ready = true
        let m = AppModel.shared, harbor = LookDemo.harbor
        // The demo's goal would start a real turn a few seconds in.
        LookDemo.calendar.persistent = false
        UserDefaults.standard.set(Double(RailView.panelWidth), forKey: "sidebarWidth")
        SuggestionStore.shared.demo([
            ProactiveSuggestion(title: "Test the phone calendar on a small screen", detail: "The list shows under 600 points", prompt: "Open the booking page at 320 and 390 points and fix what doesn't fit."),
            ProactiveSuggestion(title: "Finish the release notes", detail: "Only the date is missing", prompt: "Finish the release notes for the new calendar."),
            ProactiveSuggestion(title: "Fix the last time zone bug", detail: "One of three places is left", prompt: "Fix the time zone bug on the confirmation page."),
        ], for: harbor.path)
        func chat(_ title: String, _ folder: String, _ p: Provider = .claude, ago: Double) -> AgentSession {
            let dir = harbor.path + "/" + folder
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let s = m.sessions.create(provider: p, cwd: dir, accountId: "", title: title)
            var u = TItem(kind: .user, text: "Go"), r = TItem(kind: .result)
            u.at = Date().addingTimeInterval(-ago - 60); r.at = Date().addingTimeInterval(-ago)
            s.items = [u, r]
            s.engineId = "demo-" + s.id.uuidString
            s.lastWorked = Date().addingTimeInterval(-ago)
            return s
        }
        let notes = chat("Table notes", "notes", .codex, ago: 9_000)
        PRStore.shared.show(PRInfo(number: 27, state: "OPEN", isDraft: false, url: "https://github.com", title: "Notes for the staff on a table"), for: notes.cwd)
        let printing = chat("Print view", "print", ago: 20_000)
        printing.state = .failed("The API answered with an error")
        printing.lastWorked = Date().addingTimeInterval(-20_000)
        let ago = ["Booking report": 120.0, "Invoice export": 7_000, "Login on iPad": 80_000, "Test on iPad mini": 71_000, "Test in landscape": 70_000, "Email templates": 160_000, "Offline tiles": 90_000, "New post template": 200_000]
        for s in m.sessions.sessions {
            if let a = ago[s.title] { s.lastWorked = Date().addingTimeInterval(-a) }
            if s.title != "Invoice export", s.title != "Offline tiles" { NeedsYouIndex.shared.markSeen(s.id) }
        }
        SidebarOrder.shared.noteActivity()
        // The real app's first check of the accounts takes a while; nothing here waits for it.
        m.sessions.save()
    }
}
