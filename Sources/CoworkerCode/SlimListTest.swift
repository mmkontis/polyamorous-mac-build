import AppKit
import SwiftUI

/// `--slim-test` on an empty data folder: the slim bar and a new chat used with real mouse and key events, sent to the
/// window directly (the pointer on the screen doesn't move). On the made-up project of the pictures: a row opens its
/// chat, the triangle folds, a name folds its project, right-clicks show the menus, your icon opens its own, and the
/// message box keeps its words, its pictures, its quote and the cursor when a new chat's first message goes out.
@MainActor
enum SlimListTest {
    private static var failed = 0

    private static func check(_ what: String, _ ok: Bool, _ detail: String = "") {
        print((ok ? "PASS  " : "FAIL  ") + what + (ok || detail.isEmpty ? "" : "  (" + detail + ")"))
        if !ok { failed += 1 }
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            LookShots.offline = true
            try? await Task.sleep(for: .seconds(2))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            w.setContentSize(NSSize(width: 1240, height: 800))
            LookDemo.make()
            _ = SidebarShots.pages()
            Look.shared.reset()
            // The parts below look for chats under their projects: Finished has its own turn.
            FinishedChats.shared.forget()
            if !FinishedChats.shared.folded { FinishedChats.shared.toggle() }
            await column(w)
            await finished(w)
            await full(w)
            await asides()
            await edge()
            Look.shared.bar = .slim
            await list(w)
            Look.shared.reset()
            RailWay.edge.set()
            await newChat(w)
            await pills()
            print(failed == 0 ? "ALL PASS" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }

    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// A click at a point of the window, counted from its top-left corner, and what it should have done. Up to three
    /// tries: the window shares the screen with whatever its owner is doing, which can come between.
    private static var pressed: String { "presses seen \(RailProjectDragTest.seen)" }
    private static func click(_ what: String, _ w: NSWindow, _ x: CGFloat, _ y: CGFloat, right: Bool = false, _ done: () -> Bool) async {
        let p = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y)
        for _ in 0..<3 where !done() {
            w.makeKeyAndOrderFront(nil)
            for (n, t) in (right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]).enumerated() {
                guard let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                 context: nil, eventNumber: n, clickCount: 1, pressure: n == 0 ? 1 : 0) else { continue }
                NSApp.postEvent(e, atStart: false)
                await wait(0.06)
            }
            for _ in 0..<30 where !done() { await wait(0.05) }
        }
        if !done(), let d = ProcessInfo.processInfo.environment["FAIL_SHOTS"] { Shots.capture(w, d + "/" + what.replacingOccurrences(of: ":", with: "") + ".png") }
        check(what, done(), done() ? "" : "at \(p): " + (w.contentView?.hitTest(p).map { "\(type(of: $0)) \($0.convert($0.bounds, to: nil))" } ?? "nothing") + ", " + pressed)
        await wait(0.3)
    }

    private static func tap(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
        for (n, t) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            guard let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: n, clickCount: 1, pressure: n == 0 ? 1 : 0) else { continue }
            NSApp.postEvent(e, atStart: false)
            await wait(0.06)
        }
    }

    /// The arrow under a message of yours (WorkAside.swift): there without the pointer on the one at work, under it on an earlier one.
    private static func asides() async {
        let m = AppModel.shared, store = m.sessions, was = m.selection
        let s = store.create(provider: .claude, cwd: LookDemo.root.path, title: "Asides"), agent = GoalTests.Paper()
        (s.engineId, s.engine, s.titleBy) = ("demo", agent, "user")
        s.items = [TItem(kind: .user, text: "First"), { var i = TItem(kind: .assistant, text: "Yes."); i.meta["uuid"] = "u1"; return i }(), TItem(kind: .result), TItem(kind: .user, text: "Second")]
        s.state = .running
        m.selection = .session(s.id)
        func shown(_ i: TItem, _ atWork: Bool) -> NSWindow {
            let v = NSHostingView(rootView: UserBubble(item: i, session: s, atWork: atWork).frame(width: 300).fixedSize())
            let p = NSWindow(contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.contentView = v
            p.orderFront(nil)
            return p
        }
        let first = shown(s.items[0], false), h = first.contentView?.bounds.height ?? 0
        await point(first, 280, h / 2)
        await wait(0.4)
        await press("message: the arrow under an earlier one, while the chat works, forks from there", first, 289, h - 9) { store.children(of: s).count == 1 }
        check("message: the chat works on and keeps all of it", s.state == .running && s.items.count == 4 && m.selection == .session(store.children(of: s).first?.id ?? s.id), "")
        first.close(); pointer = nil
        let second = shown(s.items[3], true)
        await wait(0.4)
        await press("message: the arrow on the one at work moves the work into a sub-chat", second, 289, h - 9) { s.parentId != nil }
        check("message: which works on, under the chat in its place", s.state == .running && s.engine as? GoalTests.Paper === agent && store.session(s.parentId)?.title == "Asides" && store.session(s.parentId)?.items.count == 4, "")
        second.close()
        // On one it hasn't read yet the arrow stands beside the ×, without the pointer too. No account: no agent starts.
        let saved = m.accounts.setForTests([]).0, cli = ClaudeEngine(session: s)
        cli.attachForTests { [weak cli] c in
            guard c.d("request")?.s("subtype") == "cancel_async_message" else { return }
            cli?.replay(JSONText.encode(["type": "control_response", "response": ["subtype": "success", "request_id": c.s("request_id") ?? "", "response": ["cancelled": true] as JSON] as JSON]))
        }
        s.engine = cli
        s.items.append({ var i = TItem(kind: .user, text: "Third"); i.meta = ["msg": "w1", "queued": "1"]; return i }())
        let third = shown(s.items.last!, false)
        await wait(0.4)
        await press("message: the arrow on one that waits starts a sub-chat with it", third, 265, h - 9) { store.children(of: s).first?.items.contains { $0.kind == .user && $0.text == "Third" } == true }
        check("message: and it waits in the chat no more, which works on", s.state == .running && !s.items.contains { $0.text == "Third" }, "\(s.state) \(s.items.map(\.text))")
        third.close()
        m.accounts.setForTests(saved)          // the made-up ones of the pictures
        s.engine = agent
        s.state = .idle
        m.selection = was
        if let p = store.session(s.parentId) { store.delete(p) } else { store.delete(s) }
    }

    /// A panel's edge: the resize cursor comes with the pointer, stays when something beside it sets its own, and goes with it.
    private static func edge() async {
        let v = NSHostingView(rootView: HStack(spacing: 0) {
            Color.clear.frame(width: 100)
            ResizeHandle(value: .constant(300), range: 200...400, grows: .leading, width: 9, onLine: true)
            Color.clear.frame(width: 100)
        }.frame(width: 209, height: 120))
        let p = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 209, height: 120), styleMask: .borderless, backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.contentView = v
        p.orderFront(nil)
        await wait(0.4)
        func grip(_ v: NSView) -> ResizeCursor.V? {
            if let g = v as? ResizeCursor.V { return g }
            for s in v.subviews { if let g = grip(s) { return g } }
            return nil
        }
        let g = grip(v), shows = { NSCursor.current == ResizeCursor.cursor }
        pointer = nil
        NSCursor.arrow.set()
        await point(p, 40, 60)
        await wait(0.2)
        check("edge: beside it the cursor is as it was", g?.on == false && !shows(), "\(g == nil ? "no grip" : "")")
        await point(p, 104, 60)
        await wait(0.2)
        check("edge: the resize cursor shows without a press", g?.on == true && shows(), "on \(g?.on == true), \(NSCursor.current)")
        if let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 105, y: 60), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 0, pressure: 0) {
            g?.mouseMoved(with: e)
            NSCursor.iBeam.set()        // the text beside it, hearing of the same move after it
        }
        await wait(0.2)
        check("edge: it stays when something beside it sets its own", shows(), "\(NSCursor.current)")
        await point(p, 40, 60)
        await wait(0.2)
        check("edge: it goes with the pointer", g?.on == false && !shows(), "on \(g?.on == true), \(NSCursor.current)")
        p.close(); pointer = nil
    }

    /// Where a row stands, from the rows above it: the list begins under its head.
    private static func rowY(_ entries: [SlimEntry], _ hit: (SlimEntry) -> Bool) -> CGFloat? {
        var y = WindowTopBar.height + 2 + 36
        for e in entries {
            let h: CGFloat
            if Look.column {
                switch e { case .top: h = 2; case .gap: h = Slim.over; case .name, .archived, .recent, .finished: h = 40; case .add: h = 41; default: h = Slim.row }
                if hit(e) { return y + h / 2 }
                y += h
                continue
            }
            switch e { case .top: h = 2; case .gap: h = Slim.over; case .name, .project, .archived, .recent, .finished: h = 34; case .add: h = 38; default: h = Slim.row }
            if hit(e) { return e.isName ? y + 23 : y + h / 2 }
            y += h
        }
        return nil
    }

    private static func entries() -> [SlimEntry] {
        let m = AppModel.shared, store = m.sessions, order = SidebarOrder.shared
        let l = SlimListing(sessions: store, workspaces: m.workspaces, order: order, focus: m.projectFocus.flatMap(m.workspaces.workspace), places: Look.column ? .now : SlimPlaces(), rail: !Look.column)
        return l.rows(roots: { w in order.arrange(store.roots.filter { m.workspaces.workspace(for: $0.cwd)?.id == w.id && !$0.pinned && !$0.side && !$0.isDraft && $0.archivedAt == nil && !m.jobs.owns($0) }, key: "w:" + w.id.uuidString) },
                      other: [], under: SidebarLines(store, order))
    }

    /// Where the pretend pointer is, for the window that asks: SwiftUI looks there again at every change of a view, saw the
    /// real pointer somewhere else, and took back at once what the pretend one had brought out.
    nonisolated(unsafe) private static var pointer: NSPoint?
    private static let pretends: Void = {
        let sel = #selector(getter: NSWindow.mouseLocationOutsideOfEventStream)
        guard let m = class_getInstanceMethod(NSWindow.self, sel) else { return }
        typealias Ask = @convention(c) (NSWindow, Selector) -> NSPoint
        let was = unsafeBitCast(method_getImplementation(m), to: Ask.self)
        let now: @convention(block) (NSWindow) -> NSPoint = { w in pointer ?? was(w, sel) }
        method_setImplementation(m, imp_implementationWithBlock(now))
    }()

    /// The pretend pointer comes into the window, or leaves it. SwiftUI takes no move before it came in, and macOS says so
    /// only of the real one: the checks passed while yours happened to lie over the hidden window, and failed when it didn't.
    private static func cross(_ w: NSWindow, _ way: NSEvent.EventType, at p: NSPoint) {
        guard let v = w.contentView else { return }
        for a in v.trackingAreas {
            guard let e = NSEvent.enterExitEvent(with: way, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                                 eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(a).toOpaque()), userData: nil) else { continue }
            if way == .mouseEntered { v.mouseEntered(with: e) } else { v.mouseExited(with: e) }
        }
    }

    /// The pointer moved to a point of the window, told to its views directly.
    private static func point(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
        _ = pretends
        let p = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y), came = pointer == nil
        pointer = p
        if came { cross(w, .mouseEntered, at: p) }
        for k in 0..<3 {
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: x + CGFloat(k) * 0.5, y: (w.contentView?.bounds.height ?? 0) - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { continue }
            w.contentView?.mouseMoved(with: e)
            await wait(0.05)
        }
    }

    /// The pointer over a row of the list, which is a view of its own with its own idea of where the pointer is: told as macOS tells it.
    private static func over(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
        await point(w, x, y)
        guard let c = w.contentView, let p = pointer else { return }
        var v = c.hitTest(c.superview?.convert(p, from: nil) ?? p)
        while let now = v, now !== c {
            for a in now.trackingAreas {
                guard let e = NSEvent.enterExitEvent(with: .mouseEntered, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                                     eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(a).toOpaque()), userData: nil) else { continue }
                (a.owner as? NSResponder)?.mouseEntered(with: e)
            }
            if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { now.mouseMoved(with: e) }
            v = now.superview
        }
        await wait(0.3)
    }

    /// A click told to the view under it: through the queue, macOS keeps the first click on a plain tap for bringing the
    /// window forward, and unseen the window never comes forward. Up to three tries: for 0.3 s after a page opens its sign
    /// and the others still slide to their places, and a busy Mac takes longer (25 Dec 2026).
    private static func press(_ what: String, _ w: NSWindow, _ x: CGFloat, _ y: CGFloat, _ done: () -> Bool) async {
        let p = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y)
        func e(_ t: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0)
        }
        for _ in 0..<3 where !done() {
            if let v = w.contentView?.hitTest(w.contentView?.superview?.convert(p, from: nil) ?? p), let d = e(.leftMouseDown), let u = e(.leftMouseUp) { v.mouseDown(with: d); v.mouseUp(with: u) }
            for _ in 0..<30 where !done() { await wait(0.05) }
        }
        if !done(), let d = ProcessInfo.processInfo.environment["FAIL_SHOTS"] { Shots.capture(w, d + "/" + what.replacingOccurrences(of: ":", with: "") + ".png") }
        check(what, done(), "at \(p)")
        await wait(0.3)
    }

    /// A project shown alone: a click on Recent hides its chats, another shows them again.
    private static func recent(_ bar: String, _ w: NSWindow, _ x: CGFloat, _ y: (String) -> CGFloat) async {
        let m = AppModel.shared, harbor = LookDemo.harbor.id, hidden = { ColumnFold.shared.recentHidden.contains(harbor) }
        func name() -> CGFloat { rowY(entries()) { $0.id == "recent" } ?? 0 }
        m.projectFocus = harbor
        m.selection = .session(LookDemo.calendar.id)
        await wait(1)
        check("\(bar), recent: its chats show at first, the ones at work before the others", name() > 0 && y("Fix time zones") > name() && y("Invoice export") > y("Fix time zones") && !hidden())
        await press("\(bar), recent: a click on its name hides them", w, x, name()) { hidden() }
        await wait(0.5)
        check("\(bar), recent: they are gone, the open one and those at work are not", y("Invoice export") == 0 && y("Email templates") == 0 && y("Booking calendar") > 0 && y("Fix time zones") > 0)
        if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + "/recent-\(bar).png") }
        await click("\(bar), recent: one at work opens, in its place under the pointer", w, x + 20, y("Fix time zones")) { m.selectedSession?.title == "Fix time zones" }
        check("\(bar), recent: the one that was open is hidden too now", y("Booking calendar") == 0)
        await press("\(bar), recent: another click shows them all", w, x, name()) { !hidden() }
        await wait(0.5)
        check("\(bar), recent: and they are back", y("Invoice export") > 0 && y("Booking calendar") > 0)
        m.projectFocus = nil
        m.selection = .session(LookDemo.calendar.id)
        await wait(0.8)
    }

    /// A chat's right-click menu, New Subsession in it, and its row: over all projects (its own folded meanwhile), and with one project shown.
    private static func subsession(_ w: NSWindow, _ y: (String) -> CGFloat) async {
        let m = AppModel.shared, store = m.sessions, harbor = LookDemo.harbor.id
        guard let parent = store.sessions.first(where: { $0.title == "Booking report" }) else { check("subsession: its chat is there", false); return }
        for one in [false, true] {
            let what = one ? "subsession, one project: " : "subsession, all chats: "
            m.projectFocus = one ? harbor : nil
            m.selection = .session(parent.id)
            await wait(0.8)
            let was = Set(store.children(of: parent).map(\.id))
            func made() -> AgentSession? { store.children(of: parent).first { !was.contains($0.id) } }
            await click(what + "a right-click on a chat opens its menu", w, 90, y("Booking report"), right: true) { FloatingMenu.shared.visible }
            if !one { m.workspaces.update(harbor) { $0.collapsed = true } }
            // Its third row (the menu's rows are 29 high).
            if let menu = FloatingMenu.shared.window { await click(what + "New Subsession in it makes a chat", menu, 80, 78) { made() != nil } }
            await wait(0.8)
            guard let new = made() else { FloatingMenu.shared.hide(); continue }
            check(what + "it is open, and its row is in the list, also of a folded project", m.selection == .session(new.id) && new.title == "New subsession" && y("New subsession") > 0 && m.workspaces.workspace(harbor)?.collapsed == false)
            if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + (one ? "/one.png" : "/all.png")) }
            await click(what + "another chat opens", w, 90, y("Booking calendar")) { m.selectedSession?.title == "Booking calendar" }
            check(what + "and the empty one is still there", y("New subsession") > 0)
            await click(what + "a click on its row opens it again", w, 110, y("New subsession")) { m.selection == .session(new.id) }
            m.selection = .session(LookDemo.calendar.id)
            if one, let other = store.sessions.first(where: { $0.title == "Offline tiles" }) {
                let card = SidebarShots.longQuestion(new, in: other.cwd)
                SidebarOrder.shared.setHovering(false)
                SidebarOrder.shared.noteActivity()
                await wait(0.8)
                await click(what + "Asks you opens the sub-chat", w, 110, y(new.title)) { m.selection == .session(new.id) }
                check(what + "its project and row stay in sight", m.projectFocus == harbor && y(new.title) > 0 && new.cwd == other.cwd)
                check(what + "the transcript opens at the question with later pages still below",
                      ScrollMemory.top[new.id] == card.id && ScrollFollow.current?.cut == true && !ScrollMemory.reading.contains(new.id))
                new.state = .idle
                m.selection = .session(LookDemo.calendar.id)
            }
            store.delete(new)
        }
        m.projectFocus = nil
        await wait(0.8)
    }

    /// Finished (Finished.swift): chats of another project in it, a click on one, × and its fold.
    private static func finished(_ w: NSWindow) async {
        let m = AppModel.shared, done = FinishedChats.shared, harbor = LookDemo.harbor.id
        guard let tiles = m.sessions.sessions.first(where: { $0.title == "Offline tiles" }), let bill = m.sessions.sessions.first(where: { $0.title == "Invoice export" }) else { return check("finished: the demo's chats are there", false) }
        let was = (tiles.lastWorked, bill.lastWorked)
        m.railPage = .chats; m.showSidebar = true; m.projectFocus = nil
        RailWay.edge.set()
        m.selection = .session(LookDemo.calendar.id)
        for (s, ago) in [(tiles, 2.0), (bill, 3.0)] { NeedsYouIndex.shared.markSeen(s.id, at: Date().addingTimeInterval(-600)); s.lastWorked = Date().addingTimeInterval(-ago) }
        SidebarOrder.shared.setHovering(false)
        SidebarOrder.shared.noteActivity()
        await wait(1)
        func name() -> CGFloat { rowY(entries()) { $0.id == "finished" } ?? 0 }
        func y(_ s: AgentSession, here: Bool = true) -> CGFloat { rowY(entries()) { if case .chat(let l) = $0 { return l.session === s && l.done == here }; return false } ?? 0 }
        check("finished: folded, the chats are under their projects", name() > 0 && y(tiles) == 0 && y(tiles, here: false) > 0)
        await press("finished: a click on its name shows them there", w, 60, name()) { !done.folded }
        await wait(0.6)
        check("finished: they stand over the projects, the last to finish first", y(tiles) > name() && y(bill) > y(tiles) && y(tiles, here: false) == 0, "\(name()) \(y(tiles)) \(y(bill))")
        m.projectFocus = harbor
        await wait(0.8)
        if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + "/finished.png") }
        check("finished: another project's chat is there with one shown", y(tiles) > 0)
        // All, right after the name and its arrow.
        await press("finished: a click on All keeps it to the project shown", w, 97, name() + 9) { done.here }
        await wait(0.5)
        check("finished: then only its own chats stand there, and nothing was folded", y(tiles) == 0 && y(bill) > 0 && !done.folded, "\(y(tiles)) \(y(bill))")
        if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + "/finished-here.png") }
        await press("finished: another click shows every project's again", w, 97, name() + 9) { !done.here }
        await wait(0.5)
        await click("finished: a click opens it", w, 110, y(tiles)) { m.selection == .session(tiles.id) }
        check("finished: opened, it is read and stays", y(tiles) > 0 && !Unread.isUnread(tiles))
        await over(w, 110, y(bill))
        await press("finished: × puts one away", w, 236 - Slim.side - Slim.end - 11, y(bill)) { !done.holds(bill) || done.away[bill.id] != nil }
        await wait(0.5)
        let gone = y(bill) == 0, stays = m.selection == .session(tiles.id)
        // The chat of another project brought its project with it.
        m.projectFocus = nil
        await wait(0.6)
        check("finished: it is under its project again, and the open chat is still open", gone && stays && y(bill, here: false) > 0, "\(gone) \(y(bill, here: false)) \(String(describing: m.selection))")
        await press("finished: Clear puts away what you have read", w, 236 - Slim.side - 18, name() + 9) { done.away[tiles.id] != nil }
        await wait(0.5)
        check("finished: it is under its project, and nothing was folded or closed", y(tiles) == 0 && y(tiles, here: false) > 0 && !done.folded && m.selection == .session(tiles.id), "\(y(tiles)) \(y(tiles, here: false)) \(done.folded)")
        done.forget()
        await point(w, 700, 400)
        SidebarOrder.shared.setHovering(false)
        SidebarOrder.shared.noteActivity()
        await wait(0.6)
        await press("finished: another click on its name folds it", w, 60, name()) { done.folded }
        done.forget()
        (tiles.lastWorked, bill.lastWorked) = was
        for s in [tiles, bill] { NeedsYouIndex.shared.markSeen(s.id) }
        m.projectFocus = nil
        m.selection = .session(LookDemo.calendar.id)
        SidebarOrder.shared.noteActivity()
        await wait(0.8)
    }

    /// The column (Column.swift): its rows, its foot, and the projects' three ways.
    private static func column(_ w: NSWindow) async {
        let m = AppModel.shared, harbor = LookDemo.harbor.id
        UserDefaults.standard.removeObject(forKey: SlimPlaces.key)
        m.railPage = .chats; m.projectFocus = nil; m.showSidebar = true
        RailWay.edge.set()
        m.selection = .session(LookDemo.calendar.id)
        await wait(1.2)
        if ProcessInfo.processInfo.environment["FAIL_SHOTS"] != nil { print(entries().map(\.id)) }
        func row(_ id: String) -> CGFloat { rowY(entries()) { $0.id == id } ?? 0 }
        func y(_ title: String) -> CGFloat { rowY(entries()) { if case .chat(let l) = $0 { return l.session?.title == title }; return false } ?? 0 }
        // The update button at the foot, before the gear: its version, the moment the pointer is on it.
        let up = AppUpdater.shared, before = up.status, h = w.contentView?.bounds.height ?? 0
        up.demo(.ready("0.1.0 (84)"))
        await wait(0.6)
        await over(w, 185, h - 26)
        let label = QuickLabel.shared, at = label.panel?.frame ?? .zero
        check("update: under the pointer the button says its version", label.words == "Update to 0.1.0 (84)" && label.panel?.isVisible == true && label.panel?.parent === w, "\(label.words ?? "nothing")")
        check("update: over the button, inside the window", at.minX >= w.frame.minX && at.minX < w.frame.minX + 185 && at.maxX > w.frame.minX + 185 && at.minY > w.frame.minY + 34 && at.minY < w.frame.minY + 60, "\(at) \(w.frame)")
        await over(w, 700, 400)
        check("update: and no more when it leaves", label.words == nil && label.panel?.isVisible != true, "\(label.words ?? "nothing")")
        up.demo(before)
        await wait(0.4)
        await click("column: a click on a chat opens it", w, 90, y("Booking report")) { m.selectedSession?.title == "Booking report" }
        await press("column: Show more shows the rest of the project's chats", w, 80, row("m:" + harbor.uuidString)) { ColumnFold.shared.open.contains(harbor) }
        await click("column: one of them opens", w, 90, y("Email templates")) { m.selectedSession?.title == "Email templates" }
        await press("column: Show less puts them away again", w, 80, row("m:" + harbor.uuidString)) { !ColumnFold.shared.open.contains(harbor) }
        check("column: but not the one that is open", y("Email templates") > 0)
        await click("column: a click on a folder closes it", w, 80, row("w:" + harbor.uuidString)) { m.workspaces.workspace(harbor)?.collapsed == true }
        await click("column: and opens it", w, 80, row("w:" + harbor.uuidString)) { m.workspaces.workspace(harbor)?.collapsed == false }
        await press("column: New chat is the first row", w, 80, row("new")) { m.selectedSession?.isDraft == true }
        await start("column", w, row("new"), words: 80, hire: 236 - Slim.side - 11)
        await subsession(w, y)
        await recent("column", w, 60, y)

        // The switch over the foot's pages (SleepSwitch.swift).
        await SleepSwitchTests.clicks(Slim.side + 13, 800 - 6 - 40 - 32 - SleepPill.row / 2, click: { what, x, y, done in await click(what, w, x, y, done) }, check: { check($0, $1, $2) })

        let wide = NSHostingController(rootView: SleepPill()).sizeThatFits(in: NSSize(width: 1, height: 60)).width
        await PhoneDevicesTests.clicks(Slim.side + wide + 4 + 13, 800 - 6 - 40 - 32 - SleepPill.row / 2, click: { what, x, y, done in await click(what, w, x, y, done) }, check: { check($0, $1, $2) })

        // The foot: the pages in one line over the CLI you use and the gear.
        func page(_ i: Int) -> CGFloat { Slim.side - 2 + 30 * (CGFloat(i) + 0.5) }
        let line: CGFloat = 800 - 6 - 40 - 16, you: CGFloat = 800 - 6 - 20
        await press("column: a page over the gear opens", w, page(1), line) { m.railPage == .library }
        await press("column: and the first sign leads back to the chats", w, page(0), line) { m.railPage == .chats }
        await click("column: a right-click on the gear shows its menu", w, 236 - Slim.side - 15, you, right: true) { FloatingMenu.shared.visible }
        FloatingMenu.shared.hide()
        await wait(0.3)
        await settings("column: the gear opens the settings", w, 236 - Slim.side - 15, you)
        SlimPlaces.now.unpin(.library).save()
        await wait(0.5)
        await press("column: with Library removed the next page stands in its place", w, page(1), line) { m.railPage == .activity }
        await press("column: back to the chats", w, page(0), line) { m.railPage == .chats }
        SlimPlaces.start.save()
        await strip(w, you)

        // The projects: out at the window's edge, kept with their button, let go with the pin over the pages.
        await point(w, 2, 400)
        for _ in 0..<20 where !m.railOut { await wait(0.05) }
        check("projects: the pointer at the window's left edge brings them out", m.railOut && !m.showRail)
        for k in 0..<8 { await point(w, 24, 300 + CGFloat(k)) }
        await wait(0.6)
        check("projects: they stay while the pointer is on them", m.railOut)
        await click("projects: one of them opens from there", w, 24, WindowTopBar.height - 1 + 36 + RailProjects.side / 2) { m.projectFocus == RailProjects.shownNow(m).first }
        m.projectFocus = nil
        await point(w, 700, 400)
        // Not 1.5 s: with the Mac at load 42 SwiftUI told of the pointer's way out later than that (25 Dec 2026).
        for _ in 0..<100 where m.railOut { await wait(0.05) }
        check("projects: and go when it leaves", !m.railOut && !m.showRail)
        // Out again, for the pin at their foot: there is no button for them on the window's top line any more.
        await point(w, 2, 400)
        for _ in 0..<60 where !m.railOut { await wait(0.05) }
        await press("projects: the pin at their foot keeps them", w, 24, 800 - 10 - 30 - RailButton.side * 5.5) { RailWay.now == .kept }
        await settings("projects: the gear is at their foot then", w, 24, 800 - 10 - 15)
        await press("projects: with the pages over it", w, 24, 800 - 10 - 30 - RailButton.side / 2) { m.railPage == .jobs }
        m.railPage = .chats
        await press("projects: the pin over the pages lets them hide again", w, 24, 800 - 10 - 30 - RailButton.side * 5.5) { RailWay.now == .edge }
        RailWay.away.set()
        await point(w, 700, 400); await point(w, 2, 400); await wait(0.6)
        check("projects: hidden for good, the edge brings nothing out", !m.railOut)
        await point(w, 700, 400)
        cross(w, .mouseExited, at: NSPoint(x: 700, y: 400))
        pointer = nil
        // Saved for every build that has no bundle: another test begins with the pages where they start.
        UserDefaults.standard.removeObject(forKey: SlimPlaces.key)
    }

    /// The full list: New chat stands in a row of macOS's own list there.
    private static func full(_ w: NSWindow) async {
        let m = AppModel.shared
        Look.shared.bar = .full
        RailWay.kept.set()
        m.selection = .session(LookDemo.calendar.id)
        await wait(1.2)
        let left = RailView.shownWidth, y: CGFloat = 117
        await press("full: New chat is the first row", w, left + 66, y) { m.selectedSession?.isDraft == true }
        await start("full", w, y, words: left + 66, hire: left + RailView.panelWidth - 31)
        // One project alone: Recents, the two that work first in it.
        let harbor = LookDemo.harbor.id, hidden = { ColumnFold.shared.recentHidden.contains(harbor) }
        m.projectFocus = harbor
        m.selection = .session(LookDemo.calendar.id)
        await wait(1)
        // Finished stands over it, folded (`run`): a name, and its chats under it once it is open.
        let done = FinishedChats.shared
        await press("full, finished: a click on its name shows them", w, left + 26, 196) { !done.folded }
        await wait(0.8)
        if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + "/finished-full.png") }
        if let at = done.list(m.sessions.roots).chats.firstIndex(where: { $0.id != LookDemo.calendar.id }) {
            let id = done.list(m.sessions.roots).chats[at].id
            await press("full, finished: a click on a chat opens it", w, left + 66, 225 + 38 * CGFloat(at)) { m.selection == .session(id) }
        } else { check("full, finished: there is a chat to open", false) }
        await press("full, finished: another click on its name folds it", w, left + 26, 196) { done.folded }
        m.projectFocus = harbor
        m.selection = .session(LookDemo.calendar.id)
        await wait(1)
        await press("full, recent: a click on its name hides them", w, left + 26, 280) { hidden() }
        await wait(0.5)
        if let d = ProcessInfo.processInfo.environment["SUB_SHOTS"] { Shots.capture(w, d + "/recent-full.png") }
        await press("full, recent: another click shows them", w, left + 26, 280) { !hidden() }
        m.projectFocus = nil
        await wait(0.5)
        Look.shared.reset()
        RailWay.edge.set()
        await wait(0.8)
    }

    /// What new chats start on, behind New chat's right-click; and at the row's right, where the model stood, a new employee.
    private static func start(_ bar: String, _ w: NSWindow, _ y: CGFloat, words: CGFloat, hire: CGFloat) async {
        let m = AppModel.shared, first = m.selectedSession?.id
        StartOn.shared.set(nil)
        func panel() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } }
        await click("\(bar): a right-click on New chat has its menu", w, words, y, right: true) { FloatingMenu.shared.visible }
        FloatingMenu.shared.hide()
        await wait(0.3)
        NotificationCenter.default.post(name: SidebarShots.open, object: "start")
        for _ in 0..<40 where panel() == nil { await wait(0.05) }
        await wait(0.5)
        if let p = panel(), let v = p.contentView {
            // The third of Claude's models. Counted from the panel's own top: the window begins with the room for its arrow.
            let at = v.convert(NSPoint(x: 100, y: v.isFlipped ? 117 : v.bounds.height - 117), to: nil)
            await press("\(bar): a click on a model in the panel behind it picks it", p, at.x, v.bounds.height - at.y) { StartOn.shared.now.model == ModelCatalog.sonnet }
        } else { check("\(bar): what new chats start on opens", false) }
        for _ in 0..<20 where panel() != nil { await wait(0.05) }
        check("\(bar): that closes the panel, and the open empty chat has it too", panel() == nil && m.selectedSession?.config.model == ModelCatalog.sonnet, "\(m.selectedSession?.config.model ?? "-")")
        await press("\(bar): New chat starts on it", w, words, y) { m.selectedSession.map { $0.id != first && $0.isDraft && $0.config.model == ModelCatalog.sonnet } == true }
        StartOn.shared.set(nil)
        let open = m.selectedSession?.id
        await over(w, words, y)
        let jobs = m.jobs.jobs.count
        await press("\(bar): the sign at its right opens an empty chat to hire in, and no form", w, hire, y) { m.selectedSession.map { $0.id != open && HireDesk.shared.hires($0) } == true && w.attachedSheet == nil }
        check("\(bar): nobody is hired by that", m.jobs.jobs.count == jobs)
        m.newSession()
        await wait(0.4)
    }
    /// A click that opens the settings, then the page before them again.
    private static func settings(_ what: String, _ w: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
        let m = AppModel.shared, was = m.selection
        await click(what, w, x, y) { SettingsTab(m.selection) != nil }
        check(what + ", in the main area", SidebarShots.settings == nil)
        m.selection = was
        await wait(0.4)
    }

    /// The row at the foot (AccountStrip.swift), with made-up accounts of the three CLIs.
    private static func strip(_ w: NSWindow, _ y: CGFloat) async {
        let m = AppModel.shared, d = UserDefaults.standard
        func cli() -> String { d.string(forKey: AccountStrip.cliKey) ?? "claude" }
        func limit() -> String { d.string(forKey: AccountStrip.limitKey) ?? "five" }
        LookDemo.accounts()
        for k in [AccountStrip.cliKey, AccountStrip.limitKey] { d.removeObject(forKey: k) }
        await wait(0.6)
        await click("strip: a click on the logos shows the next CLI", w, 24, y) { cli() == "codex" }
        await click("strip: and the one after it", w, 24, y) { cli() == "antigravity" }
        await click("strip: the small button shows the week", w, 168, y - 10) { limit() == "week" }
        check("strip: and opens nothing", m.selection != .accounts)
        await click("strip: and the five hours again", w, 168, y - 10) { limit() == "five" }
        // A chat of another CLI: the row goes with it, and keeps what you clicked while you stay in that one.
        let s = m.sessions.create(provider: .codex, cwd: LookDemo.harbor.path, accountId: "", title: "Codex chat")
        m.selection = .session(s.id)
        for _ in 0..<20 where cli() != "codex" { await wait(0.05) }
        check("strip: a chat of another CLI brings that one", cli() == "codex", cli())
        await click("strip: a click on the logos still changes it", w, 24, y) { cli() == "antigravity" }
        m.selection = .session(LookDemo.calendar.id)
        for _ in 0..<20 where cli() != "claude" { await wait(0.05) }
        check("strip: and back with the chat before", cli() == "claude", cli())
        m.sessions.delete(s)
        await click("strip: a click on the rest opens the accounts in the main area", w, 90, y + 8) { m.selection == .accounts }
        check("strip: and no window of its own", SidebarShots.settings == nil)
        m.selection = .session(LookDemo.calendar.id)
        for k in [AccountStrip.cliKey, AccountStrip.limitKey] { d.removeObject(forKey: k) }
    }

    private static func list(_ w: NSWindow) async {
        let m = AppModel.shared
        m.railPage = .chats; m.projectFocus = nil; m.showSidebar = true; m.showRail = true
        m.selection = .session(LookDemo.calendar.id)
        await wait(1.2)
        let x = RailView.width
        func y(_ title: String) -> CGFloat { rowY(entries()) { if case .chat(let l) = $0 { return l.session?.title == title }; return false } ?? 0 }
        func open() -> String { m.selectedSession?.title ?? "-" }

        await recent("slim", w, x + 40, y)
        await click("a click on a row opens its chat", w, x + 90, y("Invoice export")) { open() == "Invoice export" }
        await click("the whole row takes the click, up to its end", w, x + 226, y("Booking report")) { open() == "Booking report" }
        let login = m.sessions.sessions.first { $0.title == "Login on iPad" }!
        await click("the triangle folds the sub-sessions", w, x + 10, y("Login on iPad")) { m.isFolded(login.id) }
        check("and opens nothing", open() == "Booking report", open())
        await click("and shows them again", w, x + 10, y("Login on iPad")) { !m.isFolded(login.id) }
        await click("a sub-session's row opens it", w, x + 60, y("Test in landscape")) { open() == "Test in landscape" }
        let harbor = LookDemo.harbor.id
        func name() -> CGFloat { rowY(entries()) { $0.id == "w:" + harbor.uuidString } ?? 0 }
        await click("a project's name folds its chats", w, x + 40, name()) { m.workspaces.workspace(harbor)?.collapsed == true }
        await click("and unfolds them", w, x + 40, name()) { m.workspaces.workspace(harbor)?.collapsed == false }
        func menu(_ what: String, _ x: CGFloat, _ y: CGFloat, right: Bool = true) async {
            FloatingMenu.shared.hide()
            await click(what, w, x, y, right: right) { FloatingMenu.shared.visible }
            FloatingMenu.shared.hide()
        }
        await menu("a right-click on a row shows its menu", x + 90, y("Email templates"))
        // A double-click on a chat's title edits it in place, and Return keeps the new one (its menu has no Rename).
        if let s = m.sessions.sessions.first(where: { $0.title == "Email templates" }) {
            let at = NSPoint(x: x + 90, y: (w.contentView?.bounds.height ?? 0) - y("Email templates"))
            for k in 1...2 {
                for (n, t) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
                    if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                  context: nil, eventNumber: n, clickCount: k, pressure: n == 0 ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
                    await wait(0.05)
                }
            }
            for _ in 0..<20 where (w.firstResponder as? NSTextView)?.string != "Email templates" { await wait(0.05) }
            let editor = w.firstResponder as? NSTextView
            check("a double-click on a chat's title edits it in place", editor?.string == "Email templates", "\(w.firstResponder.map { "\(type(of: $0))" } ?? "nothing")")
            editor?.insertText("Email drafts", replacementRange: NSRange(location: 0, length: (editor?.string as NSString?)?.length ?? 0))
            editor?.insertNewline(nil)
            for _ in 0..<20 where s.title != "Email drafts" { await wait(0.05) }
            check("and Return keeps the new title", s.title == "Email drafts" && s.titleBy == "user", "\(s.title) by \(s.titleBy ?? "-")")
            s.title = "Email templates"
            await wait(0.3)
        }
        await menu("a right-click on a name shows the project's", x + 40, name())
        await menu("your icon opens its menu", x / 2, 800 - 30, right: false)
        // The rail: All, then the projects; the Assistant, Needs you, Jobs and Library in rows of 28 over your icon.
        let all = WindowTopBar.height - 1 + 18
        func foot(_ i: Int) -> CGFloat { 800 - 10 - 40 - 8 - CGFloat(4 - i) * RailButton.side + RailButton.side / 2 }
        await click("the rail's icons take a click across its whole width", w, 6, foot(1)) { m.railPage == .needsYou }
        await click("All shows the list again", w, x / 2, all) { m.railPage == .chats }
        await click("a project's icon shows it alone", w, x / 2, all + 18 + RailProjects.side / 2) { m.projectFocus == RailProjects.shownNow(m).first }
        await click("All shows every project", w, x / 2, all) { m.projectFocus == nil }
        // A right-click anywhere on a project's icon opens its menu, and it stays open when a trackpad's two fingers then
        // send a scroll that goes nowhere ("may begin"): that closed it as it opened (Minas, 25 Dec 2026).
        func twoFingers(_ px: CGFloat, _ py: CGFloat) {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
            let s = w.convertPoint(toScreen: NSPoint(x: px, y: (w.contentView?.bounds.height ?? 0) - py))
            cg.location = CGPoint(x: s.x, y: (NSScreen.screens.first?.frame.height ?? 0) - s.y)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 128)
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(w.windowNumber))
            if let e = NSEvent(cgEvent: cg) { NSApp.postEvent(e, atStart: false) }
        }
        let icon = all + 18 + RailProjects.side / 2
        for (dx, dy) in [(0, 0), (-17, -15), (17, -15), (-17, 15), (17, 15)] as [(CGFloat, CGFloat)] {
            FloatingMenu.shared.hide()
            await click("a right-click \(Int(dx)),\(Int(dy)) from a rail icon's middle opens its menu", w, x / 2 + dx, icon + dy, right: true) { FloatingMenu.shared.visible }
            twoFingers(x / 2 + dx, icon + dy)
            await wait(0.4)
            check("and two fingers resting on the trackpad leave it open", FloatingMenu.shared.visible)
        }
        FloatingMenu.shared.hide()
        await click("the Assistant opens its thread", w, x / 2, foot(0)) { m.isAssistantOpen }
        await click("the pencil starts a new chat", w, x + 236 - 21, WindowTopBar.height + 17) { m.selectedSession?.isDraft == true && !m.isAssistantOpen }
        func panel() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } }
        await click("the list's name opens the projects to switch to", w, x + 40, WindowTopBar.height + 17) { panel() != nil }
        panel()?.close()
        await wait(0.4)
        // Projects not used for two weeks fold into "+2", which a click unfolds. It stands under the ones in use.
        let old = ["One", "Two"].map { n -> Workspace in
            let a = m.workspaces.add(LookDemo.root.appendingPathComponent("old " + n).path, name: "Old " + n)
            m.workspaces.update(a.id) { $0.added = .distantPast }
            return a
        }
        await wait(0.6)
        let near = RailProjects.shownNow(m).count
        check("two old projects are folded", !RailProjects.shownNow(m).contains(old[0].id) && !RailProjects.shownNow(m).contains(old[1].id))
        // The folded ones are drawn, and so take a click, only once they are shown.
        for _ in 0..<3 where m.projectFocus != old[0].id {
            await tap(w, x / 2, all + 18 + CGFloat(near) * RailProjects.side + SlimMoreProjects.height / 2)
            await wait(0.6)
            await tap(w, x / 2, all + 18 + (CGFloat(near) + 0.5) * RailProjects.side)
            await wait(0.6)
        }
        check("+2 shows them, and the first opens", m.projectFocus == old[0].id)
        for a in old { m.workspaces.remove(a.id) }
        m.projectFocus = nil
        await click("the magnifier opens Search", w, x + 236 - 21 - 28, WindowTopBar.height + 17) { m.showSearch }
        m.showSearch = false
        await wait(0.5)
    }

    // MARK: next steps

    /// A next-step pill with the pretend pointer on it: the arrow at its end starts the step in a sub-chat, and only that.
    private static func pills() async {
        let m = AppModel.shared, store = m.sessions, s = LookDemo.calendar!, was = (s.engineId, s.items), step = "Add calendar tests"
        // With no account no agent starts.
        let saved = m.accounts.setForTests([])
        defer { m.accounts.restoreForTests(saved); (s.engineId, s.items) = was; pointer = nil }
        s.engineId = s.engineId ?? "demo"
        m.selection = .session(s.id)
        var sent = 0
        func shown(_ aside: Bool) -> (NSWindow, CGFloat) {
            let list = SuggestionList(steps: [step], sites: [:], yes: false, session: s)
            let v = NSHostingView(rootView: SuggestionButton(text: step, main: true, aside: aside ? list.aside(step) : nil) { sent += 1 }.fixedSize())
            let size = v.fittingSize, p = NSWindow(contentRect: NSRect(x: 200, y: 200, width: size.width, height: size.height), styleMask: .borderless, backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.contentView = v
            p.orderFront(nil)
            return (p, size.width)
        }
        func subs() -> [AgentSession] { store.children(of: s).filter { $0.kind == .sub && !$0.side && $0.items.last { $0.kind == .user }?.text == step } }
        pointer = nil
        let (w, width) = shown(true), y = (w.contentView?.bounds.height ?? 0) / 2
        await wait(0.4)
        await press("next step: with no arrow yet, a click at its end sends the step here", w, width - 14, y) { sent == 1 }
        check("next step: and starts no sub-chat", subs().isEmpty, "\(subs().count)")
        await point(w, width / 2, y)
        await wait(0.4)
        check("next step: the pill is as wide with the arrow as without", abs((w.contentView?.fittingSize.width ?? 0) - width) < 0.5, "\(w.contentView?.fittingSize.width ?? 0), \(width)")
        await press("next step: under the pointer the arrow at its end starts it in a sub-chat", w, width - 14, y) { subs().count == 1 }
        check("next step: which knows this conversation; you stay here, and its card is in this chat",
              sent == 1 && m.selection == .session(s.id) && subs().first?.forkFrom == s.engineId && s.items.last.flatMap(SubSessionLink.noted) == subs().first?.id, "\(sent)")
        if let v = w.contentView?.hitTest(NSPoint(x: width - 14, y: y)) {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: width - 14, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) { if t == .leftMouseDown { v.mouseDown(with: e) } else { v.mouseUp(with: e) } }
            }
        }
        await wait(0.4)
        check("next step: a second click right after starts no second one", subs().count == 1 && sent == 1, "\(subs().count) \(sent)")
        await press("next step: a click on its words sends it here", w, width / 2 - 10, y) { sent == 2 }
        w.close()
        pointer = nil
        let (side, _) = shown(false)
        await point(side, width / 2, y)
        await wait(0.4)
        await press("next step: where there can be no sub-chat its end sends it here", side, width - 14, y) { sent == 3 }
        side.close()
        for c in subs() { store.delete(c) }
    }

    // MARK: the message box

    private static func newChat(_ w: NSWindow) async {
        let m = AppModel.shared
        let s = LookDemo.fresh
        m.selection = .session(s.id)
        await wait(1)
        w.makeKeyAndOrderFront(nil)
        func box() -> NSTextView? {
            func find(_ v: NSView) -> NSTextView? {
                if let t = v as? NSTextView, t.isEditable, t.enclosingScrollView != nil { return t }
                for c in v.subviews { if let t = find(c) { return t } }
                return nil
            }
            return w.contentView.flatMap(find)
        }
        func top() -> CGFloat { box().map { v in (w.contentView?.bounds.height ?? 0) - v.convert(v.bounds, to: nil).maxY } ?? -1 }
        guard let first = box() else { check("a new chat has a message box", false); return }
        let middle = top()
        check("a new chat's message box stands in the middle", middle > 250 && middle < 420, "\(middle)")
        w.makeFirstResponder(first)
        for c in "Show the hours" {
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0) { w.sendEvent(e) }
            }
        }
        await wait(0.3)
        check("it takes what is typed", first.string == "Show the hours", first.string)
        check("and doesn't move while you type", abs(top() - middle) < 1, "\(top())")
        ComposerBus.shared.addQuote("A quoted line", into: s.id)
        let pic = LookDemo.root.appendingPathComponent("out/calendar.png").path
        ComposerBus.shared.insertImages([pic], into: s.id)
        await wait(0.5)
        // Something is sent from elsewhere while words still stand in the box (a sent message empties it first).
        s.append(TItem(kind: .user, text: "The first message"))
        await wait(0.2)
        let onTheWay = top()
        await wait(0.8)
        let foot = top()
        check("it glides to the foot with the first message", foot > 640 && onTheWay > middle, "\(middle), \(onTheWay), \(foot)")
        check("it is the same box, with the cursor in it", box() === first && w.firstResponder === first)
        let d = DraftStore.shared.get(s.id)
        check("its words, its quote and its picture are still there", first.string == "Show the hours" && d?.quotes == ["A quoted line"] && d?.images == [pic], "\(String(describing: d))")
        // Taken back, the chat is new again.
        s.items = []
        await wait(0.9)
        // Its quote and its picture stand over its words now.
        check("with that message taken back it stands in the middle again", top() < middle + 160, "\(top())")
        m.openAssistant()
        if m.assistantThread?.rowCount ?? 0 > 0 { m.newAssistantThread() }
        await wait(1)
        check("the Assistant's empty thread keeps it at the foot", top() > 640, "\(top())")
    }
}

private extension SlimEntry {
    var isName: Bool { switch self { case .name, .project, .archived, .recent, .finished: return true; default: return false } }
}
