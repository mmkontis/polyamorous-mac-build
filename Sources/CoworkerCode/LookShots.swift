import SwiftUI
import AppKit

/// --look-shots DIR [window|files|sidebar|first|box|apps]: the look (Look.swift, docs/quiet/SPEC.md) on a made-up project, in light and dark, as
/// PNGs. Run it with COWORKER_CODE_SUPPORT set to a new, empty folder: nothing of yours is read, and Linear is never asked.
@MainActor
enum LookShots {
    /// While it runs, the Tasks list is the demo's (LinearHub leaves the network alone).
    static var offline = false

    struct Page {
        let name: String
        var size = NSSize(width: 1240, height: 800)
        var wait = 0.9
        /// A window of its own to take instead of the main one (the first run's).
        var window: (() -> NSWindow?)? = nil
        let show: () -> Void
    }
    /// The parts, each with its own pages, so they can be worked on and looked at one by one.
    static var parts: [(String, () -> [Page])] {
        [("window", windowPages), ("files", filesPages), ("sidebar", sidebarPages), ("first", firstPages), ("box", BoxShots.pages), ("apps", AppsShots.pages)]
            + [("agents", AgentShots.pages), ("programs", ProgramTests.pages), ("dots", DotShots.pages), ("uploads", UploadShots.pages), ("machines", MachineShots.pages), ("limit", AutoContinueShots.pages), ("accounts", AccountShots.pages), ("usage", UsageShots.pages), ("roadmap", RoadmapTests.pages), ("settings", SettingsTests.pages)]
    }

    static func run(dir: String, part: String?) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        offline = true
        try? await Task.sleep(for: .seconds(1.5))
        // On a busy Mac the window takes a while.
        func main() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 } }
        for _ in 0..<40 where main() == nil { try? await Task.sleep(for: .seconds(0.25)) }
        guard let w = main() else { print("no window: " + NSApp.windows.map { "\(type(of: $0)) \($0.isVisible) \($0.frame)" }.joined(separator: ", ")); exit(1) }
        LookDemo.make()
        // LOOK_OWN_ACCOUNTS=1: the accounts and limits in the data folder it was given, for a look at real numbers.
        if ProcessInfo.processInfo.environment["LOOK_OWN_ACCOUNTS"] == nil { LookDemo.accounts() } else { try? await Task.sleep(for: .seconds(5)) }
        if part == nil || part == "apps" { await AppsShots.load() }
        let look = Look.shared, kept = (look.divide, look.files, look.bar, look.behind, look.projectColor), sort = UserDefaults.standard.string(forKey: SidebarSort.key), goOn = SessionStore.autoContinues
        for (name, pages) in parts + [("guests", GuestShots.pages), ("links", LinkPicker.shots), ("reading", readingPages)] where part == nil || part == name {
            for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                for p in pages() {
                    look.reset()
                    // Made-up projects only: the folder a first start opens with is one of yours.
                    let all = AppModel.shared.workspaces
                    let place = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
                    for w in all.workspaces where !w.isAssistant && !place(w.path).hasPrefix(place(LookDemo.root.path)) { all.remove(w.id) }
                    AppModel.shared.showDock = false
                    AppModel.shared.showSidebar = true
                    AppModel.shared.showRail = true
                    w.setContentSize(p.size)
                    p.show()
                    try? await Task.sleep(for: .seconds(p.wait))
                    if let own = p.window?() { both(own, "\(dir)/\(name)-\(p.name)-\(mode).png") } else { Shots.capture(w, "\(dir)/\(name)-\(p.name)-\(mode).png") }
                }
            }
        }
        (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
        // Every test run shares these settings: one left behind made the list's checks fail in the next (26 Dec 2026).
        UserDefaults.standard.set(sort, forKey: SidebarSort.key)
        if goOn { UserDefaults.standard.removeObject(forKey: Prefs.goOnAfterLimit) } else { UserDefaults.standard.set(false, forKey: Prefs.goOnAfterLimit) }
        // This developer run exits directly, without the app delegate's normal browser teardown.
        AppModel.shared.browsers.stopAll()
        print("done")
        exit(0)
    }

    /// A window with its shadow and the panels that hang on it, on plain gray.
    static func both(_ w: NSWindow, _ path: String) {
        typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        let all = [w] + (w.childWindows ?? []), frame = w.frame.insetBy(dx: -44, dy: -44), tall = NSScreen.screens.first?.frame.maxY ?? 0
        var ids = all.reversed().map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray"), let list = CFArrayCreate(nil, &ids, ids.count, nil),
              let img = unsafeBitCast(sym, to: Fn.self)(CGRect(x: frame.minX, y: tall - frame.maxY, width: frame.width, height: frame.height), list, 8)?.takeRetainedValue(),
              let c = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Shots.capture(w, path) }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        c.setFillColor(gray: w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.26 : 0.84, alpha: 1)
        c.fill(r)
        c.draw(img, in: r)
        guard let out = c.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    // MARK: the window, the side panel, its empty tab, the tasks

    /// The states are in WindowShots.swift.
    static func windowPages() -> [Page] { WindowShots.pages() + ChecklistShots.pages() }

    static func readingPages() -> [Page] {
        let m = AppModel.shared
        func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 600 } }
        return [
            Page(name: "report", wait: 1.8) { m.selection = .session(LookDemo.longReport().id) },
            Page(name: "model", size: NSSize(width: 1280, height: 1000), wait: 3, window: window) {
                let draft = LookDemo.fresh
                draft.persistent = true
                m.selection = .session(draft.id)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    if let w = window() { await ShiftKeyTests.previewGPT(w) }
                }
            },
        ]
    }

    // MARK: files and cards in replies

    static func filesPages() -> [Page] {
        let m = AppModel.shared
        // A chat of LookFiles.swift, scrolled `from` its top (nil: at its end), with the buttons shown as under a pointer.
        func page(_ name: String, _ chat: String, _ size: NSSize = NSSize(width: 1240, height: 940), from: CGFloat? = 0, over: Bool = false, dock: Bool = false, _ then: @escaping () -> Void = {}) -> Page {
            Page(name: name, size: size, wait: 2.6) {
                FloatingFiles.shared.open.keys.forEach { FloatingFiles.shared.back($0) }
                FileOnPage.allShown = over
                FloatingFiles.shared.objectWillChange.send()         // so the files look at it
                m.selection = nil
                m.selection = .session(LookFiles.chat(chat).id)
                if dock { m.openDock(.tasks) }
                LookFiles.scroll(from)
                then()
            }
        }
        // LOOK_ONLY=media,pdf: only these.
        let only = ProcessInfo.processInfo.environment["LOOK_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        return [
            Page(name: "page", wait: 2.2) { FileOnPage.allShown = false; m.selection = .session(LookDemo.files.id) },
            Page(name: "card", wait: 2.2) { Look.shared.files = .card; m.selection = .session(LookDemo.files.id) },
            page("pages", "pages"),
            page("pages-over", "pages", over: true),
            page("stopped", "stopped", over: true),
            page("stopped-panel", "stopped", over: true) { if let r = Artifacts.split(LookFiles.chat("stopped").items[1].text).refs.first { ArtifactWidgets.showInPanel(r) } },
            page("stopped-window", "stopped", over: true) { LookFiles.lift("stopped", [0], after: 1.2); LookFiles.floats("stopped", after: 2.4) },
            page("given", "given", over: true),
            page("twice", "twice"),
            page("long", "long", from: 820),
            page("media", "media", NSSize(width: 1240, height: 1100), over: true),
            page("pdf", "pdf", NSSize(width: 1240, height: 1100), from: 500, over: true),
            page("text", "text", NSSize(width: 1240, height: 1200)),
            page("text-end", "text", NSSize(width: 1240, height: 1200), from: nil),
            page("words", "words"),
            page("mails", "mails", NSSize(width: 1240, height: 1100), over: true),
            page("inbox", "inbox", NSSize(width: 1240, height: 1100), over: true),
            page("sizes", "sizes", NSSize(width: 1240, height: 1200), over: true),
            // Typed in and about to go; and an answer begun.
            page("mail-goes", "words", over: true) { LookFiles.typed("words") { _, d in d.edit.body = d.text.replacingOccurrences(of: "ten", with: "half past nine"); MailDraft.pause = 60; d.leave {} } },
            page("mail-typed", "words", over: true) { LookFiles.typed("words") { _, d in d.back(); d.edit.to = "Sam Reed <sam@harbor.example>, team@harbor.example"; d.edit.subject = "New hours from Monday" } },
            page("mail-answer", "mails", NSSize(width: 1240, height: 1100), over: true) { LookFiles.typed("mails") { i, d in if i == 2 { d.edit.answer = "Hi Sam,\nthe thicker paper, please. The map comes today." } } },
            page("checked", "checked"),
            page("silent", "silent"),
            page("deploys", "deploys", over: true),
            page("choose", "choose", over: true),
            page("compare", "compare", NSSize(width: 1240, height: 1200), over: true),
            page("sides", "sides", NSSize(width: 1240, height: 1100), over: true),
            page("phones", "phones", over: true),
            page("simulators", "simulators"),
            page("simulators-beside", "simulators") { if let r = Artifacts.split(LookFiles.chat("simulators").items[1].text).refs.first { ArtifactWidgets.showInPanel(r) } },
            page("lines", "lines"),
            page("question", "question", NSSize(width: 1240, height: 640)),
            page("ways", "ways", NSSize(width: 1240, height: 700)),
            page("form", "form", NSSize(width: 1240, height: 800)),
            page("approval", "approval", NSSize(width: 1240, height: 700)),
            page("plan", "plan", NSSize(width: 1240, height: 700)),
            page("floating", "pages", from: 0, over: true) { LookFiles.lift("pages", [0], after: 1.5); LookFiles.floats("floating", after: 2.4) },
            page("floating-media", "media", NSSize(width: 1240, height: 1100), over: true) { LookFiles.lift("media", [0, 1, 2], after: 1.5); LookFiles.floats("floating-media", after: 2.4) },
            page("floating-text", "text", NSSize(width: 1240, height: 1100), over: true) { LookFiles.lift("text", [0, 1], after: 1.5); LookFiles.floats("floating-text", after: 2.4) },
            page("narrow", "words", NSSize(width: 960, height: 800), dock: true),
            page("narrow-mails", "mails", NSSize(width: 960, height: 1100), over: true, dock: true),
            page("narrow-inbox", "inbox", NSSize(width: 960, height: 1100), over: true, dock: true),
            page("narrow-ways", "ways", NSSize(width: 960, height: 800), dock: true),
            page("narrow-compare", "compare", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-sides", "sides", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-phones", "phones", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-simulators", "simulators", NSSize(width: 960, height: 800), dock: true),
            page("narrow-choose", "choose", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-deploys", "deploys", NSSize(width: 800, height: 800), dock: true),
            page("narrow-form", "form", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-text", "text", NSSize(width: 960, height: 800), over: true, dock: true),
            page("narrow-media", "media", NSSize(width: 960, height: 800), over: true, dock: true),
        ].filter { only?.contains($0.name) ?? true }
    }

    // MARK: the rail, the list, a new chat

    static func sidebarPages() -> [Page] { SidebarShots.pages() }

    // MARK: the first run

    static func firstPages() -> [Page] {
        let s = OnboardingState.shared
        FirstRunSceneView.alwaysSeen = true
        func own(_ name: String, _ m: OnboardingState.Moment, _ p: OnboardingState.Preview = .init(), who: String = "Alex", face: Int = 0, menu: Bool = false) -> Page {
            Page(name: name, wait: 2.2, window: { s.window }) { s.show(p, m, name: who, face: YouFace.all[face].id, fromMenu: menu) }
        }
        return [
            Page(name: "0-hello", wait: 1.9, window: { s.window }) { s.show(.init(hello: true), .name, name: "Alex", face: YouFace.all[0].id) },
            Page(name: "0-start", wait: 0.4, window: { s.window }) { s.begin(calm: false) },
            own("1-empty", .name, who: ""),
            own("1-name", .name),
            own("1-long", .name, who: "Konstantina-Maria Papadopoulou"),
            own("2-face", .face),
            own("2-other", .face, face: 6),
            own("3-agents", .agents, .init(under: .codex)),
            own("3-signing", .agents, .init(links: [.claude: .waiting])),
            own("3-failed", .agents, .init(links: [.claude: .connected, .codex: .failed, .antigravity: .missing])),
            own("4-ready", .ready),
            own("4-menu", .ready, .init(agreed: true), who: "", face: 6, menu: true),
            own("agree", .agree),
            Page(name: "jobs") { s.close(); JobStarters.under = "Repo check"; AppModel.shared.jobs.jobs = []; AppModel.shared.selection = .jobs },
            Page(name: "jobs-one-added") { AppModel.shared.jobs.upsert(JobStarter.all[0].job(cwd: AppModel.shared.workspaces.assistant?.path ?? Paths.home, provider: .claude)) },
        ]
    }
}

/// The made-up project of the pictures: Harbor, a booking app, its chats, files and tasks.
@MainActor
enum LookDemo {
    private(set) static var harbor = Workspace(name: "Harbor", path: "")
    private(set) static var calendar: AgentSession!
    private(set) static var files: AgentSession!
    /// A chat with nothing in it yet.
    static var fresh: AgentSession {
        let s = store.create(provider: .claude, cwd: harbor.path)
        return s
    }
    /// A new chat in a project that doesn't use Git.
    static var plain: AgentSession {
        let dir = root.appendingPathComponent("Recipes")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return store.create(provider: .claude, cwd: AppModel.shared.workspaces.add(dir.path, name: "Recipes").path)
    }
    static let root = Paths.support.appendingPathComponent("demo", isDirectory: true)
    private static var store: SessionStore { AppModel.shared.sessions }

    static func make() {
        let m = AppModel.shared
        UserDefaults.standard.set("Alex", forKey: Prefs.userName)
        You.shared.style = You.start
        func project(_ name: String, _ icon: String, _ color: String) -> Workspace {
            let dir = root.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["init", "-q", "-b", name == "Harbor" ? "new-calendar" : "main", dir.path]
            try? p.run(); p.waitUntilExit()
            let w = m.workspaces.add(dir.path, name: name)
            m.workspaces.update(w.id) { $0.icon = "sym:" + icon; $0.color = color; $0.linearProject = name == "Harbor" ? "P-HAR-1" : nil }
            return m.workspaces.workspaces.first { $0.id == w.id } ?? w
        }
        harbor = project("Harbor", "sailboat.fill", "blue")
        let atlas = project("Atlas", "map.fill", "green"), notes = project("Field Notes", "leaf.fill", "orange")

        func chat(_ title: String, _ w: Workspace, ago: Double, _ ask: String, _ answer: String, under: AgentSession? = nil) -> AgentSession {
            let s = under == nil ? store.create(provider: .claude, cwd: w.path, accountId: "", title: title)
                : store.create(provider: .claude, cwd: w.path, accountId: "", parent: under, kind: .sub, title: title)
            var u = TItem(kind: .user, text: ask), a = TItem(kind: .assistant, text: answer), r = TItem(kind: .result)
            u.at = Date().addingTimeInterval(-ago - 300); a.at = Date().addingTimeInterval(-ago - 20); r.at = Date().addingTimeInterval(-ago)
            r.meta["duration"] = "74"
            s.items = [u, a, r]
            s.engineId = "demo-" + s.id.uuidString
            return s
        }
        _ = chat("Offline tiles", atlas, ago: 90_000, "Keep the last map for use without a connection.", "Done: the last 200 tiles stay on the phone.")
        _ = chat("New post template", notes, ago: 200_000, "Make the post page calmer.", "The page has one column and larger text now.")
        _ = chat("Email templates", harbor, ago: 160_000, "Make the emails match the app.", "All five emails use the app's own type and colors.")
        let login = chat("Login on iPad", harbor, ago: 80_000, "The login sheet is cut off on iPad.", "Fixed: the sheet is as wide as its content.")
        for t in ["Test on iPad mini", "Test in landscape"] {
            _ = chat(t, harbor, ago: 70_000, "Try the sheet there.", "It fits.", under: login)
        }
        _ = chat("Invoice export", harbor, ago: 7_000, "Export invoices as PDF.", "The export works for one invoice and for a month at once.")
        let zones = chat("Fix time zones", harbor, ago: 600, "Bookings from abroad show the wrong hour.", "Two of the three places are fixed.")
        zones.state = .running
        zones.turnStart = Date().addingTimeInterval(-41)
        let release = chat("Release notes", harbor, ago: 400, "Write the notes for the new calendar.", "The notes are ready but for the date.")
        var q = TItem(id: UUID().uuidString, kind: .permission)
        q.status = "pending"
        q.meta["ask"] = AskForm(fields: [AskForm.Field(id: "a", title: "Date", question: "When does it go out?", kind: .one,
                                                       options: [.init(label: "Monday"), .init(label: "After the weekend's test")], other: true)]).text
        release.append(q)
        release.state = .waiting
        files = chat("Booking report", harbor, ago: 120, "Show me when people book, and draft the note to the team.", reply())
        calendar = chat("Booking calendar", harbor, ago: 30, "Move the booking page to the new calendar, and keep the old links working.",
                        "The booking page uses the new calendar. Old links open the right week.\n\n1. **Weeks load at once.** The next two weeks are read ahead, so moving on is instant.\n2. **Old links work.** `/book?date=` opens that day in the new grid.\n3. **Phones keep the list.** Under 600 points the day is a list, as before.\n\n**Tests:** 48 of 48 pass, and I booked one table on each size.")
        calendar.goal = Goal(text: "Everyone can book from the new calendar", word: "phones next", turns: 3)
        // Never by itself: idle for 15 seconds, a goal starts a real turn on one of your accounts (Goals.tick).
        calendar.goal?.nextAt = .distantFuture
        LinearHub.shared.demo(projects: [LinearProject(id: "P-HAR-1", name: "Harbor", url: nil, team: "HAR", status: "started")], issues: ["P-HAR-1": tasks()])
        store.save()
    }

    /// One scrolling attachment with many tables. A web link in each row lets the window test count real cell views.
    static func longReport() -> AgentSession {
        let file = root.appendingPathComponent("bookings.md")
        var lines: [String] = []
        for (i, section) in ["Morning", "Afternoon", "Evening", "Weekend"].enumerated() {
            lines += ["## " + section, "", "| Room | Visits | Notes |", "| --- | ---: | --- |"]
            for j in 1...60 {
                let n = 60 * i + j
                let note = j.isMultiple(of: 3) ? "Rescheduled for Friday. The new booking includes a second night and breakfast for two guests." : "Confirmed"
                lines.append("| [Room \(n)](https://hotel.example/rooms/\(n)) | \(61 - j) | \(note) |")
            }
            lines.append("")
        }
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let s = store.create(provider: .codex, cwd: harbor.path, title: "Room bookings")
        s.config.model = ModelCatalog.codexGuess[0].id
        s.engineId = "demo-report"
        s.items = [TItem(kind: .user, text: "Show me the bookings."), TItem(kind: .assistant, text: "<artifact path=\"\(file.path)\" title=\"Bookings by room\" height=\"420\"/>"), TItem(kind: .result)]
        return s
    }

    /// Made-up accounts, so that no picture shows an address of yours. What was there comes back with `restoreForTests`.
    @discardableResult static func accounts() -> ([Account], [String: AuthInfo]) {
        func a(_ id: String, _ p: Provider, _ mail: String, _ org: String?, _ plan: String) -> Account {
            Account(id: id, provider: p, home: root.appendingPathComponent("accounts/" + id).path, host: nil, name: id, email: mail, org: org, plan: plan)
        }
        let was = AppModel.shared.accounts.setForTests([a("demo-claude", .claude, "alex@harbor.example", "Harbor", "max"), a("demo-claude-2", .claude, "team@harbor.example", "Harbor", "team"),
                                              a("demo-codex", .codex, "alex@harbor.example", nil, "pro"), a("demo-antigravity", .antigravity, "alex@harbor.example", nil, "pro")])
        limits()
        return was
    }

    /// Their limits: two Claude accounts with room, Codex with its week spent, Antigravity hardly used. `low`: the Claude ones nearly at theirs.
    static func limits(low: Bool = false) {
        let now = Date(), hour = 3600.0, day = 86_400.0
        func five(_ used: Double, _ resets: Double, _ key: String = "five_hour") -> LimitWindow { LimitWindow(key: key, label: "5h", used: used, resetsAt: now.addingTimeInterval(resets), minutes: 300) }
        func week(_ used: Double, _ resets: Double, _ key: String = "seven_day") -> LimitWindow { LimitWindow(key: key, label: "Week", used: used, resetsAt: now.addingTimeInterval(resets), minutes: 10080) }
        func read(_ w: [LimitWindow]) -> LimitSnapshot { LimitSnapshot(at: now, windows: w, plan: nil, status: "allowed", error: nil, source: "demo") }
        let up = [UsageMonitor.Sample(t: now.addingTimeInterval(-3000), u: 50), .init(t: now.addingTimeInterval(-1500), u: 55), .init(t: now, u: 59)]
        var codex = read([week(100, 2.15 * day, "codex.primary")])
        (codex.freeResets, codex.freeResetsExpire) = (1, now.addingTimeInterval(17 * day))
        AppModel.shared.usage.setForTests([
            "demo-claude": read([five(low ? 82 : 38, 2.18 * hour), week(low ? 74 : 59, 3.2 * day)]),
            "demo-claude-2": read([five(low ? 90 : 12, 4.4 * hour), week(low ? 60 : 29, 5.6 * day)]),
            "demo-codex": codex,
            "demo-antigravity": read([five(6, 3.6 * hour, "gemini-5h"), week(11, 6.1 * day, "gemini-weekly")]),
        ], ["demo-claude": ["seven_day": up]])
    }

    static func tasks() -> [LinearIssue] {
        func i(_ n: Int, _ t: String, _ type: String, _ p: Int = 0, parent: Int? = nil) -> LinearIssue {
            let names = ["started": "In Progress", "unstarted": "Todo", "backlog": "Backlog"]
            return LinearIssue(id: "HAR-\(n)", title: t, status: names[type] ?? type, statusType: type, priority: p, url: "https://linear.app/harbor/issue/HAR-\(n)", project: "Harbor", parentId: parent.map { "HAR-\($0)" })
        }
        var out = [i(41, "Move the calendar to the new grid", "started"), i(52, "Login on iPad", "unstarted", 2), i(44, "Show prices with tax", "unstarted"),
                   i(39, "Reminder emails", "unstarted"), i(40, "A day before", "unstarted", parent: 39), i(42, "An hour before", "unstarted", parent: 39), i(43, "After the visit", "unstarted", parent: 39),
                   i(61, "Refunds take two clicks", "backlog", 1)]
        for (k, t) in ["Waiting list for full days", "Gift cards", "Print the day's bookings", "Import from a spreadsheet", "Greek and German", "Table notes for the staff", "Closed days", "Deposits for large groups",
                       "Ask for a review after a visit", "Dark mode for the public page", "Faster search by phone number", "Two locations, one login"].enumerated() { out.append(i(70 + k, t, "backlog")) }
        for k in out.indices { out[k].order = k }
        return out
    }

    /// A reply with a page, a picture, a table and an email in it, written to the demo's folder.
    private static func reply() -> String {
        let out = root.appendingPathComponent("out")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let bars = [1, 0, 0, 0, 0, 1, 3, 9, 16, 21, 18, 24, 31, 22, 15, 14, 19, 33, 48, 56, 41, 22, 9, 4]
        let html = """
        <!doctype html><meta charset="utf-8"><title>Bookings by hour</title>
        <style>:root{color-scheme:light dark;--ink:#1d1d1f;--faint:#6e6e73;--bar:#c9c9ce}@media(prefers-color-scheme:dark){:root{--ink:#f2f2f2;--faint:#a3a3a3;--bar:#48484c}}
        body{margin:0;font:13px -apple-system,sans-serif;color:var(--ink)}h1{font-size:15px;font-weight:600;margin:0 0 2px}p{margin:0 0 18px;color:var(--faint)}
        .b{display:flex;align-items:flex-end;gap:5px;height:190px}.b div{flex:1;background:var(--bar);border-radius:3px 3px 0 0}.b div:hover,.b div.t{background:var(--ink)}
        .x{display:flex;justify-content:space-between;color:var(--faint);font-size:11px;margin-top:8px}</style>
        <h1>Bookings by hour</h1><p>Most people book between six and nine in the evening.</p>
        <div class="b">\(bars.enumerated().map { "<div class=\"\($0.offset == 19 ? "t" : "")\" style=\"height:\(max(2, $0.element * 3))px\" title=\"\($0.offset):00, \($0.element)\"></div>" }.joined())</div>
        <div class="x"><span>0:00</span><span>6:00</span><span>12:00</span><span>18:00</span><span>24:00</span></div>
        """
        let page = out.appendingPathComponent("bookings.html"), pic = out.appendingPathComponent("calendar.png"), csv = out.appendingPathComponent("days.csv")
        try? html.write(to: page, atomically: true, encoding: .utf8)
        try? "Day,Bookings,Guests\nMonday,38,96\nTuesday,41,101\nWednesday,44,118\nThursday,63,170\nFriday,97,284\n".write(to: csv, atomically: true, encoding: .utf8)
        picture(pic)
        return """
        Most bookings come between six and nine in the evening, and Friday has twice as many as Monday.

        <artifact path="\(page.path)" title="Bookings by hour"/>

        The new calendar with that in mind, busy hours first:

        <artifact path="\(pic.path)" title="New calendar"/>

        <artifact path="\(csv.path)" title="Bookings by day"/>

        And the note to the team:

        <artifact kind="email" from="alex@harbor.example" to="team@harbor.example" subject="When people book" body="Hi all,\\nmost bookings come between six and nine in the evening.\\nFrom Monday the calendar opens on those hours.\\nAlex" status="draft"/>
        """
    }

    /// A small drawn screenshot of the made-up app: a week with bookings in it.
    private static func picture(_ u: URL) {
        let size = NSSize(width: 1360, height: 820)
        let img = NSImage(size: size, flipped: true) { r in
            NSColor(white: 0.985, alpha: 1).setFill(); r.fill()
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ w: NSFont.Weight, _ c: NSColor) {
                (s as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: c])
            }
            let ink = NSColor(white: 0.12, alpha: 1), faint = NSColor(white: 0.45, alpha: 1)
            text("December", 56, 44, 40, .semibold, ink)
            for (d, n) in ["Mon 21", "Tue 22", "Wed 23", "Thu 24", "Fri 25"].enumerated() {
                let x = 56 + CGFloat(d) * 250
                text(n, x, 124, 22, .medium, faint)
                NSColor(white: 0.9, alpha: 1).setFill(); NSRect(x: x - 14, y: 166, width: 1.5, height: 610).fill()
                for k in 0..<(d == 4 ? 6 : 3 + d % 2) {
                    let y = 180 + CGFloat(k) * 98 + CGFloat((d * 37) % 30)
                    guard y < 720 else { continue }
                    NSColor(srgbRed: 0.33, green: 0.45, blue: 0.62, alpha: k % 3 == 0 ? 0.22 : 0.12).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 216, height: 78), xRadius: 10, yRadius: 10).fill()
                    text(["Table for 2", "Table for 4", "Table for 6"][(k + d) % 3], x + 16, y + 14, 20, .medium, ink)
                    text(["18:00", "18:30", "19:00", "19:30", "20:00", "20:30"][k], x + 16, y + 42, 18, .regular, faint)
                }
            }
            return true
        }
        if let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t) { try? rep.representation(using: .png, properties: [:])?.write(to: u) }
    }
}
