import SwiftUI
import AppKit

/// `--look-shots DIR box`: the message box and the line under it in every state, and its panels, on the made-up project.
/// LOOK_ONLY=idle,working takes only the pages whose names begin so.
@MainActor
enum BoxShots {
    private static var panel: NSWindow?

    static func pages() -> [LookShots.Page] {
        typealias Page = LookShots.Page
        let m = AppModel.shared, store = m.sessions, chat = LookDemo.calendar!
        func start(_ s: AgentSession? = nil, _ typed: String = "", quotes: [String] = [], images: [String] = []) -> AgentSession {
            let s = s ?? chat
            panel?.close(); panel = nil
            WindowShots.under = []
            m.dockTabs = []
            s.state = .idle; s.upNext = []; s.persistent = true; s.nextGoals = false; s.servers = []
            if s.items.contains(where: { $0.meta["shot"] == "1" }) { s.items.removeAll { $0.meta["shot"] == "1" } }
            s.config = SessionConfig(); s.config.model = "claude-opus-5-6"; s.config.effort = "high"
            s.goal = Goal(text: "Everyone can book from the new calendar, on a phone and on a desk, and every old link still opens the day it named", word: "The desk is done, the phone's list comes next", turns: 2)
            s.goal?.nextAt = .distantFuture          // never a real turn (LookDemo)
            // Made anew, so nothing typed for the picture before stays in it (it is kept as the box goes).
            m.selection = .accounts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { DraftStore.shared.set(s.id, text: typed, quotes: quotes, images: images); m.selection = .session(s.id) } }
            return s
        }
        func later(_ f: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated(f) } }
        func page(_ name: String, size: NSSize = NSSize(width: 1240, height: 640), wait: Double = 1.8, _ f: @escaping () -> Void) -> Page { Page(name: name, size: size, wait: wait, show: f) }
        /// A panel on its own, as its popover holds it.
        func own(_ name: String, _ make: @escaping () -> AnyView) -> Page {
            Page(name: name, wait: 1, window: { panel }) {
                panel?.close()
                let host = NSHostingView(rootView: make().environmentObject(m).environmentObject(m.accounts).environmentObject(m.usage).environmentObject(store).background(Theme.canvas))
                host.frame.size = host.fittingSize
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: host.frame.size), styleMask: [.borderless], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false; w.appearance = NSApp.appearance; w.contentView = host; w.orderFront(nil)
                panel = w
            }
        }
        func branch(_ i: GitInfo, typed: String = "", step: BranchPanel.Step = .list) -> AnyView {
            AnyView(BranchPanel(session: start(), info: i, reload: {}, done: {}, typed: typed, step: step))
        }
        let narrow = NSSize(width: 960, height: 640)
        /// It asks with ways to choose from, and its goal's line tells more than the question.
        func flyers(_ s: AgentSession) {
            var t = TItem(kind: .assistant, text: "The flyers are in the cart.\n\n**Needs you:** Shall I order the flyers?\n\n- **Order them:** 90 euros, no way back\n- **I'll order myself:** the cart stays open\n- **Not yet:** costs nothing")
            t.meta["shot"] = "1"
            s.append(t)
            s.goal?.state = .blocked; s.goal?.word = "Your yes to pay 90 euros for 50 flyers, they can't be returned"
        }
        func lay(_ files: [String: String], in dir: String) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for (f, t) in files {
                let u = URL(fileURLWithPath: dir + "/" + f)
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? t.write(to: u, atomically: true, encoding: .utf8)
            }
        }
        /// Cloud Keys of a made-up project with these files.
        func keys(_ files: [String: String]) -> CloudKeysPage {
            var w = LookDemo.harbor
            w.path = FileManager.default.temporaryDirectory.path + "/harbor-keys-" + UUID().uuidString.prefix(6)
            lay(files, in: w.path)
            let desk = CloudKeysDesk(), at = w.path
            ChatFilesTests.wait { await desk.load(at) }
            return CloudKeysPage(workspace: w, desk: desk) {}
        }
        let all: [Page] = [
            page("idle") { _ = start() },
            // Its page is on without the agent since a restart, and one that didn't come back.
            page("servers") {
                start().servers = [KeptServer(id: "a", name: "Start the calendar's preview", command: "pnpm dev", folder: "/tmp", port: 5173),
                                   KeptServer(id: "b", name: "Start the old page", command: "pnpm dev", folder: "/tmp", port: 4210, off: true)]
            },
            Page(name: "open", size: NSSize(width: 1240, height: 640), wait: 2.4, window: { NSApp.windows.first { $0.isVisible && $0.frame.width > 600 } }) { _ = start(); WindowShots.under = ["far"] },
            // Where it runs, with its menu open: Cloud, or bring it to this Mac.
            Page(name: "place", size: NSSize(width: 1240, height: 640), wait: 2.4, window: { NSApp.windows.first { $0.isVisible && $0.frame.width > 600 } }) {
                let s = start()
                WindowShots.under = ["place"]
                CloudHandoff.shared.mark(s.id, true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) { MainActor.assumeIsolated { CloudHandoff.shared.mark(s.id, false) } }
            },
            // Which of a project's keys go there: a long list, a short one, and a project without any.
            // The first one in the window itself, where the page grows with its list.
            Page(name: "keys", size: NSSize(width: 1240, height: 860), wait: 3.2, window: { NSApp.windows.lazy.compactMap(\.attachedSheet).first }) {
                _ = start()
                let w = LookDemo.harbor
                lay(["harbor-web/.env.local": "SITE_URL=x\nMAPS_KEY=x\n", ".env.local": "BOOKING_DB_URL=x\nMAIL_API_KEY=x\nMAIL_FROM=x\nPAYMENTS_PUBLIC_KEY=x\nPAYMENTS_SECRET_KEY=x\nANTHROPIC_API_KEY=x\nSEARCH_INDEX=x\nWEATHER_TOKEN=x\nPHONE_LINE_ID=x\n",
                     ".env.cloud": "BOOKING_DB_URL=y\nMAIL_API_KEY\nWEATHER_TOKEN\nTIDE_TOKEN=y\nOLD_NAME\n"], in: w.path)
                later { CloudKeysDesk.open(w) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) { MainActor.assumeIsolated {
                    m.cloudKeys = nil
                    for f in ["harbor-web", ".env.local", ".env.cloud"] { try? FileManager.default.removeItem(atPath: w.path + "/" + f) }
                } }
            },
            own("keys-few") { AnyView(keys([".env": "BOOKING_DB_URL=x\nMAIL_API_KEY=x\nMAIL_FROM=x\n", ".env.cloud": "MAIL_API_KEY\n"])) },
            own("keys-none") { AnyView(keys([:])) },
            page("agents") { let s = start(); s.config.effort = "xhigh"; s.config.agents = true; s.goal = nil },
            page("typed") { _ = start(nil, "Try it on a phone too, and tell me which weeks it reads ahead.") },
            page("long") { _ = start(nil, "Two things before you go on:\n\n1. The list under 600 points should open on today, not on Monday, and it should keep its place when I come back from a booking.\n2. The email still says the old hour. Read it from the same place as the page.\n\nThen book one table on each size.") },
            page("working") { let s = start(); s.state = .running; s.turnStart = Date().addingTimeInterval(-41) },
            page("working-typed") { let s = start(nil, "And the email"); s.state = .running; s.turnStart = Date().addingTimeInterval(-41); },
            page("full") {
                let s = start(nil, "This one, but quieter", quotes: ["Under 600 points the day is a list, as before."], images: [LookDemo.root.appendingPathComponent("out/calendar.png").path])
                s.state = .running; s.turnStart = Date().addingTimeInterval(-41)
                s.upNext = [QueuedMessage(text: "Then write the note for the team")]
            },
            page("queue") {
                let s = start(), out = LookDemo.root.appendingPathComponent("out")
                let made = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).sorted().map { out.appendingPathComponent($0) }.filter(Attachments.isImage).map(\.path)
                s.state = .running; s.turnStart = Date().addingTimeInterval(-26)
                s.upNext = [QueuedMessage(text: "Check why this one is stuck", images: Array(made.prefix(1))), QueuedMessage(text: "Then write the note for the team"),
                            QueuedMessage(text: "The list on the phone should open on today and keep its place when you come back from a booking, on both sizes and in the dark too", images: Array((made + made.reversed()).prefix(2))),
                            QueuedMessage(text: "", images: made)]
            },
            // One of them has gone out as a sub-chat: its card, and the buttons of the two that wait.
            page("aside", size: NSSize(width: 1240, height: 720)) {
                let s = start(nil, "Look up what the old links were")
                s.state = .running; s.turnStart = Date().addingTimeInterval(-26)
                UpNextRow.pointed = true
                s.upNext = [QueuedMessage(text: "Check why this one is stuck"), QueuedMessage(text: "Then write the note for the team")]
                if let k = store.sessions.first(where: { $0.title == "Test in landscape" }), !s.items.contains(where: { SubSessionLink.noted($0) != nil }) { s.append(SubSessionLink.note(k)) }
                later { UpNextRow.pointed = false }
            },
            page("needs-you") { let s = start(); s.goal?.state = .blocked; s.goal?.word = "Which day does the new calendar go live? The old links are switched over that night." },
            page("needs-you-yes") { let s = start(); s.goal?.state = .blocked; s.goal?.word = "Shall I order 50 flyers for 90 euros? They can't be returned."; s.goal?.yes = "Order the flyers" },
            page("needs-you-ways") { flyers(start()) },
            page("narrow-needs-you-ways", size: narrow, wait: 2.2) { flyers(start()); later { m.openDock(.tasks) } },
            page("needs-you-done") { let s = start(); s.goal?.state = .blocked; s.goal?.word = "Sign in to the calendar's host in Safari" },
            page("paused") { let s = start(); s.goal?.state = .paused; s.goal?.word = "3 turns in a row changed nothing" },
            page("ask") { let s = start(); s.config.permissionMode = "default" },
            page("new") { let s = LookDemo.fresh; _ = start(s); s.goal = nil; s.persistent = nil },
            page("new-typed") { let s = LookDemo.fresh; _ = start(s, "Make the day list open on today\nand keep its place"); s.goal = nil; s.persistent = nil },
            page("under", size: narrow) { _ = start(store.sessions.first { $0.title == "Test in landscape" }) },
            page("narrow", size: narrow, wait: 2.2) { _ = start(); later { m.openDock(.tasks) } },
            page("narrow-working", size: narrow, wait: 2.2) { let s = start(nil, "And the email"); s.state = .running; s.config.permissionMode = "default"; later { m.openDock(.tasks) } },
            page("narrow-needs-you", size: narrow, wait: 2.2) { let s = start(); s.goal?.state = .blocked; s.goal?.word = "Which day does the new calendar go live?"; later { m.openDock(.tasks) } },
            page("side-chat", wait: 2.4) { let s = start(); later { if let id = m.askOnSide(s) { store.session(id)?.persistent = nil } } },
            page("side-quote", size: NSSize(width: 1240, height: 760), wait: 2.4) {
                _ = start(nil, "Check the booking form too")
                later { SelectionPopup.shared.add("Old links open the right week.", side: true) }
            },
            page("side-queue", wait: 2.4) {
                let s = start()
                later {
                    guard let id = m.askOnSide(s), let side = store.session(id) else { return }
                    side.persistent = nil
                    side.title = "btw: Calendar links"
                    side.append(SessionStore.userItem("Which links still work?", images: []))
                    side.state = .running
                    side.turnStart = Date().addingTimeInterval(-12)
                    side.upNext = [QueuedMessage(text: "Check the phone too"), QueuedMessage(text: "List any bookings with a link to the old calendar")]
                }
            },
            page("home", wait: 2.4) { let s = start(); DockHomeAsk.kept = [:]; later { _ = s; m.openDock(.empty) } },
            page("home-full", wait: 2.4) {
                let s = start(), out = LookDemo.root.appendingPathComponent("out/calendar.png").path
                DockHomeAsk.kept[s.id] = .init(text: "Why is this one empty?", images: [out], pick: StartPick(provider: .codex, model: "gpt-6.1-terra", effort: "high"))
                later { m.openDock(.empty) }
            },
            own("panel") { let s = start(); return AnyView(HowFarPanel(session: s)) },
            own("panel-next") { let s = start(); s.nextGoals = true; return AnyView(HowFarPanel(session: s).onDisappear { s.nextGoals = false }) },
            own("panel-next-second") { let s = start(); s.nextGoals = true; s.goal?.nth = 2; return AnyView(HowFarPanel(session: s).onDisappear { s.nextGoals = false }) },
            page("next-goal") {
                let s = start(); s.nextGoals = true; s.goal?.nth = 1
                for (t, what) in [("Goal reached: Everyone can book from the new calendar", "reached"), ("Chooses its next goal, 1 of 3", "next")] where !s.items.contains(where: { $0.text == t }) { var n = TItem.note(t); n.meta["goal"] = what; s.append(n) }
            },
            own("panel-none") { let s = start(); s.goal = nil; s.persistent = nil; return AnyView(HowFarPanel(session: s)) },
            own("panel-paused") { let s = start(); s.goal?.state = .paused; s.goal?.word = "3 turns in a row changed nothing"; return AnyView(HowFarPanel(session: s)) },
            own("branch-many") { branch(.many) },
            own("branch-find") { branch(.many, typed: "coworker") },
            own("branch-new") { branch(.many, typed: "invoice export") },
            own("branch-name") { branch(.many, typed: "invoice-export", step: .name(.branch)) },
            own("branch-tree") { branch(.many, typed: "invoice-export", step: .name(.worktree)) },
            own("branch-name-first") { branch(.first, step: .name(.branch)) },
            own("branch-apart") { branch(.many, step: .apart("main", why: "This folder has 170 changes that are not committed, so it can't switch now.")) },
            own("branch-off") { branch(.off) },
            own("branch-one") { branch(.one) },
            own("branch-first") { branch(.first) },
            own("branch-none") { AnyView(NoGitPanel(folder: "/tmp", reload: {})) },
            page("no-git") { UnderLine.madeUp = true; let s = LookDemo.plain; _ = start(s); s.goal = nil; s.persistent = nil },
            own("panel-model") { let s = start(); s.config.effort = "xhigh"; s.persistent = false; return AnyView(ModelPanel(session: s).frame(width: 300)) },
            own("panel-side") { let s = start(); return AnyView(SideModelPanel(session: s, pick: .constant(nil))) },
            own("panel-model-max") { let s = start(); s.config.effort = "max"; s.config.agents = true; s.persistent = false; return AnyView(ModelPanel(session: s).frame(width: 300)) },
            own("panel-model-persistent") { let s = start(); s.config.effort = "xhigh"; s.config.agents = true; return AnyView(ModelPanel(session: s).frame(width: 300)) },
            own("panel-astra") {
                let s = AgentSession(provider: .claude, title: "New chat", accountId: "", cwd: "/tmp")
                s.config.effort = "xhigh"
                store.chooseModel(ModelCatalog.codexGuess[0], for: s)
                return AnyView(ModelPanel(session: s).frame(width: 300))
            },
            own("vault-start") { AnyView(ImportPasswordsSheet()) },
            own("vault-review") { AnyView(ImportPasswordsSheet(sample: true)) },
            own("vault-profile") { AnyView(BrowserProfileSheet(url: URL(string: "https://harbor.example/inbox")!, sample: true)) },
            own("panel-astra-auto") {
                let s = AgentSession(provider: .codex, title: "New chat", accountId: "", cwd: "/tmp")
                s.config.model = ModelCatalog.codexGuess[0].id
                return AnyView(ModelPanel(session: s).frame(width: 300))
            },
        ]
        let only = (ProcessInfo.processInfo.environment["LOOK_ONLY"] ?? "").split(separator: ",").map(String.init)
        return only.isEmpty ? all : all.filter { p in only.contains { p.name.hasPrefix($0) } }
    }
}
