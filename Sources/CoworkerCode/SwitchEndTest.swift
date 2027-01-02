import AppKit
import SwiftUI
import Combine

/// `CoworkerCode --switch-end` on a copy of the data folder: a first visit opens at the end, a return where you
/// left it. It opens the longest chats one by one,
/// flicks through several quickly, opens one while the main thread is held up, hides and shows the sidebar during a
/// switch, goes Back, and comes back to a chat left while reading further up. Check after 1.5 s
/// (time the main thread was busy laying out not counted).
/// Screenshots of failures go to SWITCH_SHOTS (default ~/Projects/HumanlikeAI-worktrees/cc-switch-shots).
/// Going to a row (find, Search, Home), reading further up, and dragging the window and the side panel are checked on
/// chats made up for it (PageCheck below): SWITCH_ONLY with F, O, H, U, K, P, L, E or V.
@MainActor
enum SwitchEnd {
    static var failures: [String] = []
    static var checks = 0

    static func run() {
        // Line by line into a file: a run cut short still leaves what it found.
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            w.setContentSize(NSSize(width: 1320, height: 860))
            let model = AppModel.shared
            model.showDock = false
            model.showSidebar = true
            // Another test may have been ended halfway, with these as it had them.
            UserDefaults.standard.set(false, forKey: CompactChat.key)
            UserDefaults.standard.set(400.0, forKey: "dockWidth")
            let dir = ProcessInfo.processInfo.environment["SWITCH_SHOTS"]
                ?? (Paths.home + "/Projects/HumanlikeAI-worktrees/cc-switch-shots")
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let long = model.sessions.sessions.filter { !$0.side && !$0.isDraft && $0.items.count > 40 }
                .sorted { $0.items.count > $1.items.count }
            let pick = Array(long.prefix(Int(ProcessInfo.processInfo.environment["SWITCH_COUNT"] ?? "") ?? 12))
            guard pick.count >= 4 else { print("fewer than 4 long chats"); exit(1) }
            print("\(pick.count) chats, \(pick.first!.items.count) to \(pick.last!.items.count) items")
            // SWITCH_ONLY=45 runs only parts 4 and 5.
            let only = ProcessInfo.processInfo.environment["SWITCH_ONLY"] ?? "1234567"

            // 1. One after another, as people click down the sidebar.
            if only.contains("1") {
                for s in pick { await open(s, w, dir: dir, step: "one by one") }
            }

            // 2. Flicking: three chats 0.12 s apart, then one stays.
            if only.contains("2") {
                for round in 0..<3 {
                    for s in pick.shuffled().prefix(3) { model.selection = .session(s.id); try? await Task.sleep(for: .seconds(0.12)) }
                    await open(pick[(round * 3 + 1) % pick.count], w, dir: dir, step: "after flicking")
                }
            }

            // 3. The main thread held up right after the switch (a heavy chat, a save, a big redraw elsewhere).
            if only.contains("3") {
                for s in pick.prefix(5) {
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(0.03))
                    usleep(700_000)
                    await settle(s, w, dir: dir, step: "main thread held up")
                }
            }

            // R. The window's edge dragged with the mouse, there and back: the chat stays at its end the whole way.
            if only.contains("R") {
                for s in pick.prefix(4) {
                    await open(s, w, dir: dir, step: "before the drag")
                    ScrollFollow.pretendPressed = true
                    for k in Array(1...24) + (0..<24).reversed() {
                        w.setContentSize(NSSize(width: 1320 - CGFloat(k) * 18, height: 860 - CGFloat(k) * 6))
                        try? await Task.sleep(for: .milliseconds(14))
                    }
                    ScrollFollow.pretendPressed = false
                    await settle(s, w, dir: dir, step: "window's edge dragged")
                }
            }

            // 4. The sidebar hidden and shown while the chat opens (the page's width changes twice).
            if only.contains("4") {
                for s in pick.suffix(4) {
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(0.08))
                    model.showSidebar = false
                    try? await Task.sleep(for: .seconds(0.3))
                    model.showSidebar = true
                    await settle(s, w, dir: dir, step: "sidebar toggled while opening")
                }
            }

            // 5. The side panel opened while the chat opens.
            if only.contains("5") {
                for s in pick.prefix(3) {
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(0.1))
                    model.showDock = true
                    await settle(s, w, dir: dir, step: "side panel opened while opening")
                    model.showDock = false
                    try? await Task.sleep(for: .seconds(0.4))
                }
            }

            // 6. Back and Forward between two chats.
            if only.contains("6") {
                await open(pick[0], w, dir: dir, step: "before back")
                await open(pick[1], w, dir: dir, step: "before back")
                model.goBack()
                await settle(pick[0], w, dir: dir, step: "Back")
                model.goForward()
                await settle(pick[1], w, dir: dir, step: "Forward")
            }

            // 7. A return from another chat should put the same row back in the same place.
            if only.contains("7") {
                for s in pick.prefix(4) {
                    await open(s, w, dir: dir, step: "before reading up")
                    if let sv = Stress.transcriptScroll(w) {
                        ScrollFollow.current?.userScrolledUp()
                        sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, sv.contentView.bounds.origin.y - 3000)))
                        sv.reflectScrolledClipView(sv.contentView)
                    }
                    try? await Task.sleep(for: .seconds(0.8))
                    let wasUp = ScrollFollow.current?.bottomVisible == false
                    await open(pick.last!, w, dir: dir, step: "the chat in between")
                    let left = s.readingPlace
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(1.5))
                    ScrollFollow.leaving(s.id)
                    let back = s.readingPlace
                    checks += 1
                    if wasUp ? (left == nil || left?.row != back?.row || abs((left?.offset ?? 0) - (back?.offset ?? 0)) > 2)
                             : ScrollFollow.current?.bottomVisible != true {
                        failures.append("a return after scrolling up: \(String(describing: left)) to \(String(describing: back))")
                    }
                    ScrollFollow.current?.toEnd?()
                    await settle(s, w, dir: dir, step: "Latest after returning")
                }
            }

            // 9. A chat already open at its end, then the side panel or the sidebar opened or closed: still the end.
            if only.contains("9") || only == "1234567" {
                for s in pick.prefix(6) {
                    await open(s, w, dir: dir, step: "before the width changes")
                    model.showDock.toggle()
                    await settle(s, w, dir: dir, step: "side panel toggled on an open chat")
                    model.showSidebar.toggle()
                    await settle(s, w, dir: dir, step: "sidebar toggled on an open chat")
                    model.showSidebar.toggle()
                    model.showDock.toggle()
                    await settle(s, w, dir: dir, step: "both back on an open chat")
                }
            }

            // W. A chat that is still working (its reply streaming), left for another chat and opened again, as when
            // you look at a sub-session and come back: it must open at its end. Only with SWITCH_ONLY containing W.
            if only.contains("W") {
                for (n, s) in pick.prefix(4).enumerated() {
                    guard let reply = s.items.last(where: { $0.kind == .assistant }) else { continue }
                    let was = s.state
                    s.state = .running
                    var streaming = true
                    Task { @MainActor in
                        while streaming {
                            s.mutate(reply.id) { $0.text += " more words streaming in" + ((n % 3 == 0) ? "\n\n- a new point" : "") }
                            try? await Task.sleep(for: .seconds(0.12))
                        }
                    }
                    await open(s, w, dir: dir, step: "working chat opened")
                    await open(pick[(n + 5) % pick.count], w, dir: dir, step: "another chat while it works")
                    await open(s, w, dir: dir, step: "working chat opened again")
                    streaming = false
                    s.state = was
                    try? await Task.sleep(for: .seconds(0.3))
                }
            }

            // C. Compact chat turned on and off over a chat at its end: still at the end each time. Only with SWITCH_ONLY
            // containing C.
            if only.contains("C") {
                for s in pick.prefix(5) {
                    await open(s, w, dir: dir, step: "before compact")
                    if UserDefaults.standard.bool(forKey: CompactChat.key) { CompactChat.toggle() }
                    CompactChat.toggle()
                    await settle(s, w, dir: dir, step: "compact chat on")
                    CompactChat.toggle()
                    await settle(s, w, dir: dir, step: "compact chat off")
                }
            }

            // S. Stalls: the longest chats opened, the side panel opened and closed over them, big jumps through them;
            // the longest the main thread went without answering in each, and whether the safety valve tripped.
            // Only with SWITCH_ONLY containing S. CC_TABLE=nosel takes the tables' text selection out, to compare.
            if only.contains("S") {
                let meter = StallMeter()
                meter.start()
                let n = Int(ProcessInfo.processInfo.environment["STALL_COUNT"] ?? "") ?? 12
                var worstAll = 0.0
                for s in long.prefix(n) {
                    meter.reset()
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(2))
                    model.showDock.toggle()
                    try? await Task.sleep(for: .seconds(1.5))
                    for k in 0..<4 {
                        guard let sv = Stress.transcriptScroll(w), let doc = sv.documentView else { break }
                        let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
                        sv.contentView.scroll(to: NSPoint(x: 0, y: maxY * Double((k * 41 + 17) % 100) / 100))
                        sv.reflectScrolledClipView(sv.contentView)
                        try? await Task.sleep(for: .seconds(0.5))
                    }
                    model.showDock.toggle()
                    try? await Task.sleep(for: .seconds(1.5))
                    let worst = meter.worst
                    worstAll = max(worstAll, worst)
                    checks += 1
                    let tripped = LoopBreaker.shared.tripped.contains(s.id)
                    let work = meter.worstWork
                    let line = String(format: "stall · %@ (%d items): longest freeze %.2f s, %.2f s of it work%@", String(s.title.prefix(40)), s.items.count, worst, work, tripped ? ", safety valve tripped" : "")
                    print(line)
                    // Time spent waiting for a turn on a busy Mac isn't the app's; work is, and so is a wait this long.
                    if work > 1 || worst > 2.5 { failures.append(line) }
                }
                print(String(format: "stalls: worst %.2f s over %d chats (CC_TABLE=%@)", worstAll, min(n, long.count), ProcessInfo.processInfo.environment["CC_TABLE"] ?? "normal"))
            }

            // J. Big jumps, as when the scroll bar's knob is dragged far or clicked in its track: the page must show
            // text right after, not a blank flash. Only with SWITCH_ONLY containing J.
            if only.contains("J") {
                var blanks = 0, late = 0, waited = 0, unseen = 0, jumps = 0
                let meter = StallMeter(every: 0.05)
                meter.start()
                for s in pick.prefix(6) {
                    await open(s, w, dir: dir, step: "before jumping")
                    for k in 0..<10 {
                        guard let sv = Stress.transcriptScroll(w), let doc = sv.documentView else { break }
                        meter.reset()
                        let t0 = CACurrentMediaTime()
                        ScrollFollow.current?.userScrolledUp()
                        let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
                        let y = maxY * Double((k * 37 + 11) % 100) / 100
                        sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                        sv.reflectScrolledClipView(sv.contentView)
                        jumps += 1
                        try? await Task.sleep(for: .seconds(0.15))
                        let soon = LiveScroll.inkShown(w, in: sv)
                        try? await Task.sleep(for: .seconds(0.45))
                        var after = LiveScroll.inkShown(w, in: sv), tries = 0
                        // You changed desktops just then: another picture, once the window stands still.
                        while LiveScroll.away, tries < 40 { try? await Task.sleep(for: .seconds(0.1)); after = LiveScroll.inkShown(w, in: sv); tries += 1 }
                        if LiveScroll.away { unseen += 1; continue }
                        if after < 0.003 {
                            Shots.capture(w, dir + "/blank-\(blanks + waited + 1).png")
                            // For how long: a page that stays blank is a fault, and so is one that takes the main thread this much
                            // work. One that was late because other programs had the processors isn't the app's.
                            var ink = after
                            while ink < 0.003, CACurrentMediaTime() - t0 < 6 { try? await Task.sleep(for: .seconds(0.1)); ink = LiveScroll.inkShown(w, in: sv) }
                            let line = String(format: "jump %d in %@ to %.0f of %.0f: blank after 0.6 s, %@; longest freeze %.2f s, %.2f s of it work", k, String(s.title.prefix(30)), y, maxY,
                                              ink < 0.003 ? "and after 6 s" : String(format: "filled after %.1f s", CACurrentMediaTime() - t0), meter.worst, meter.worstWork)
                            if ink < 0.003 || meter.worst < 0.4 || meter.worstWork > meter.worst * 0.6 { blanks += 1; failures.append(line) } else { waited += 1; print(line) }
                        } else if soon < 0.003 { late += 1; print(String(format: "jump %d in %@: blank for a moment, filled by 0.6 s", k, String(s.title.prefix(30)))) }
                    }
                }
                checks += jumps
                print("jumps: \(jumps), blank after 0.6 s: \(blanks), late because the Mac was busy: \(waited), not on the screen: \(unseen), blank only at 0.15 s: \(late)")
                if unseen > 6 { failures.append("jumps: \(unseen) of \(jumps) could not be looked at") }
            }

            // F, O, H, U, K, P, L, E: on made-up chats, below.
            await PageCheck.run(only, w, dir: dir)

            // 8. At rest: an open long chat costs nothing once it is at its end (no hold ticking on, no layout loop).
            if only.contains("8") || only == "1234567" {
                for s in [pick[0], pick[2]] {
                    model.selection = .session(s.id)
                    try? await Task.sleep(for: .seconds(4))
                    let t0 = ScrollFollow.ticks, c0 = CPUProbe.cpuSeconds(), w0 = CACurrentMediaTime()
                    try? await Task.sleep(for: .seconds(5))
                    let cpu = (CPUProbe.cpuSeconds() - c0) / (CACurrentMediaTime() - w0) * 100
                    let ticks = ScrollFollow.ticks - t0
                    checks += 1
                    let line = String(format: "at rest · %@: %.0f%% of a core, %d hold ticks in 5 s", String(s.title.prefix(40)), cpu, ticks)
                    print(line)
                    if ticks > 0 || cpu > 15 { failures.append(line) }
                }
            }

            print("\(checks) checks, \(failures.count) failed")
            for f in failures { print("FAIL " + f) }
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    static func open(_ s: AgentSession, _ w: NSWindow, dir: String, step: String) async {
        AppModel.shared.selection = .session(s.id)
        await settle(s, w, dir: dir, step: step)
    }

    /// 1.5 s after the switch: the chat's end must be in view.
    static func settle(_ s: AgentSession, _ w: NSWindow, dir: String, step: String) async {
        // 1.5 s the app could respond in: time the main thread was busy laying out doesn't count.
        var waited = 0.0
        while waited < 1.5 {
            let t0 = CACurrentMediaTime()
            try? await Task.sleep(for: .seconds(0.05))
            waited += min(0.05, CACurrentMediaTime() - t0)
        }
        w.contentView?.layoutSubtreeIfNeeded()
        checks += 1
        let end = ScrollFollow.current?.bottomVisible ?? false
        let p = place(w)
        let line = String(format: "%@ · %@ (%d items): %@, %.0f pt from the top, %.0f pt from the end",
                          step, String(s.title.prefix(40)), s.items.count, end ? "at the end" : "NOT at the end", p.top, p.gap)
        print(line)
        guard !end else { return }
        let f = ScrollFollow.current
        print("   why: \(f == nil ? "no transcript is current" : f!.transcriptScrollView() == nil ? "the current one has no scroll view" : "its scroll view is at \(f!.transcriptScrollView()!.contentView.bounds)"), following \(f?.follow ?? false)")
        failures.append(line)
        Shots.capture(w, dir + "/fail-\(failures.count).png")
    }

    /// The transcript's place: how far its top is from the start and its bottom from the end.
    static func place(_ w: NSWindow) -> (top: CGFloat, gap: CGFloat) {
        guard let sv = Stress.transcriptScroll(w), let doc = sv.documentView else { return (-1, -1) }
        let b = sv.contentView.bounds
        let h = doc.frame.height
        let top = doc.isFlipped ? b.minY : h - b.maxY
        return (top, h - top - b.height)
    }
}

/// The parts of --switch-end that need to know what is in the chat: made-up ones, of turns like "Question 12", three
/// tool calls and "Reply 12". Some replies hold a word to find. What the mouse and the keys do goes through the same
/// events as yours, and through AppKit's own loops for the window's edge and the scroll bar; your pointer stays put.
@MainActor
struct PageCheck {
    let w: NSWindow
    let dir: String

    static func run(_ only: String, _ w: NSWindow, dir: String) async {
        let p = PageCheck(w: w, dir: dir)
        let model = AppModel.shared
        model.showDock = false
        if only.contains("F") { await p.find() }
        if only.contains("O") { await p.openAt() }
        if only.contains("H") { await p.homeAndEnd() }
        if only.contains("U") { await p.upAndDown() }
        if only.contains("K") { await p.windowEdge() }
        if only.contains("P") { await p.panelPulled() }
        if only.contains("L") { await p.longReply() }
        if only.contains("E") { await p.earlier() }
        if only.contains("V") { await p.putAway() }
    }

    // MARK: the parts

    /// F. ⌘F: every hit comes into view and stays there, the ones on disk and the ones far above the drawn rows too,
    /// also right after a nudge of the wheel at the end; closed over a word that was in view all along, it follows again.
    private func find() async {
        let s = chat(turns: 520, needles: [40, 110, 250, 380, 470], onDisk: true)
        await open(s)
        FindBus.shared.open("needle")
        await sleep(1)
        check("find: the newest hit", inView("Reply 470."))
        await sleep(1)
        for t in [380, 250, 110, 40] {
            FindBus.shared.previous()
            await sleep(0.6)
            check("find: ↑ goes to the hit before it", inView("Reply \(t)."), "turn \(t), \(place("Reply \(t)."))")
        }
        check("find: only the rows around a hit are drawn", drawn() <= 110, "\(drawn()) rows")
        let at = y("Reply 40.")
        await stream(s, 8)
        s.append(TItem(kind: .assistant, text: "One more. " + words(60)))
        await sleep(0.5)
        check("find: the hit stays while the chat goes on", at != nil && at.map { abs($0 - (y("Reply 40.") ?? -9999)) < 2 } == true, place("Reply 40."))
        AppModel.shared.showDock = true
        await sleep(1)
        check("find: the hit stays when the side panel opens", inView("Reply 40."), place("Reply 40."))
        AppModel.shared.showDock = false
        await sleep(1)
        key(53)
        await sleep(0.8)
        check("find: closed far up, the page stays there", inView("Reply 40.") && !follow.follow, place("Reply 40."))
        key(119)
        await sleep(1)
        check("find: End goes back to the chat's end", atEnd, "\(drawn()) rows")

        // Every hit is in the part still on disk: to the newest of them all the same, also while another read is on.
        let old = chat(turns: 520, needles: [40, 110, 250], onDisk: true)
        await open(old)
        FindBus.shared.open("needle")
        await sleep(2.5)
        check("find: a word that is only in older rows, the newest hit", old.items.count > 2500 && inView("Reply 250."), "\(old.items.count) rows, \(place("Reply 250."))")
        FindBus.shared.previous()
        await sleep(0.8)
        check("find: and ↑ to the one before it", inView("Reply 110."), place("Reply 110."))
        key(53)
        let two = chat(turns: 520, needles: [40, 110], onDisk: true)
        await open(two)
        Task { await two.loadEarlier() }
        await Task.yield()
        FindBus.shared.open("needle")
        await sleep(2.5)
        check("find: older rows on their way already, the rest is read too", two.items.count > 2500 && inView("Reply 110."), "\(two.items.count) rows, \(place("Reply 110."))")
        key(53)

        // A nudge upward at the end, then a hit that isn't drawn: the page went back to its end each time.
        await open(chat(turns: 60, needles: []))
        let n = chat(turns: 160, needles: [20, 60])
        await open(n)
        wheel(3, 1)
        await sleep(1)
        FindBus.shared.open("needle")
        await sleep(0.8)
        check("find after a nudge of the wheel: the newest hit", inView("Reply 60."), place("Reply 60."))
        FindBus.shared.previous()
        await sleep(0.6)
        check("find after a nudge of the wheel: the one before", inView("Reply 20."), place("Reply 20."))
        key(53)

        let e = chat(turns: 60, needles: [59])
        await open(e)
        let before = clip.bounds.minY
        FindBus.shared.open("needle")
        await sleep(0.8)
        let same = abs(clip.bounds.minY - before) < 1
        await stream(e, 6)
        let stood = abs(clip.bounds.minY - before) < 1
        key(53)
        await sleep(0.8)
        check("find: a word in view all along leaves the page alone, and it follows again once the bar is closed", same && stood && atEnd, "\(same) \(stood) \(atEnd)")
        await stream(e, 6)
        check("find: and goes on following", atEnd, gap)
    }

    /// O. Opened at a message, as from Search: that message is on top, whether its rows are in memory or on disk, and
    /// it stays there.
    private func openAt() async {
        let s = chat(turns: 520, needles: [], onDisk: true)
        for t in [300, 40, 500] {
            await open(chat(turns: 20, needles: []))
            let row = "a\(t)-" + s.id.uuidString
            ScrollMemory.top[s.id] = row
            ScrollMemory.reading.insert(s.id)
            AppModel.shared.selection = .session(s.id)
            await sleep(1.4)
            let top = y("Reply \(t).")
            check("opened at a message: it is on top", top.map { $0 > 20 && $0 < 90 } == true, "turn \(t), \(place("Reply \(t)."))")
            check("opened at a message: only the rows around it are drawn", drawn() <= 110, "\(drawn()) rows")
            await stream(s, 6)
            AppModel.shared.showDock = true
            await sleep(1)
            AppModel.shared.showDock = false
            await sleep(1)
            check("opened at a message: it stays there", top != nil && abs((y("Reply \(t).") ?? -9999) - top!) < 2, place("Reply \(t)."))
        }
        // One of the newest: the page is full, and at its end.
        await open(chat(turns: 20, needles: []))
        ScrollMemory.top[s.id] = "a519-" + s.id.uuidString
        ScrollMemory.reading.insert(s.id)
        AppModel.shared.selection = .session(s.id)
        await sleep(1.4)
        check("opened at the newest reply: at the end, with the rows before it", atEnd && !follow.fits, "\(gap), \(drawn()) rows")
        // The chat is on the page already: a click on "Sent to main chat" in the side chat beside it (SentLine.swift).
        ScrollMemory.open(s.id, at: "a300-" + s.id.uuidString) {}
        await sleep(1.4)
        check("open already, and sent to a message: it is on top", y("Reply 300.").map { $0 > 20 && $0 < 90 } == true, place("Reply 300."))
    }

    /// H. Home and End, and the scroll bar pulled all the way with the mouse: the chat's own first and last message.
    private func homeAndEnd() async {
        let s = chat(turns: 520, needles: [], onDisk: true)
        await open(s)
        w.makeFirstResponder(nil)
        key(115)
        await sleep(2)
        check("Home: the chat's first message", inView("Question 0:") && clip.bounds.minY < 1, place("Question 0:"))
        check("Home: only the first rows are drawn", drawn() <= 110, "\(drawn()) rows")
        await stream(s, 6)
        check("Home: the page stays there", inView("Question 0:") && !follow.follow, place("Question 0:"))
        key(119)
        await sleep(1)
        check("End: the chat's end, and following", atEnd && inView("Reply 519."), gap)
        await pullBar(up: true)
        check("the scroll bar at its top: the first message", inView("Question 0:"), place("Question 0:"))
        await pullBar(up: false)
        check("the scroll bar at its foot: the end, and following", atEnd && inView("Reply 519."), gap)
    }

    /// U. Up through a long chat and down again at a fast reader's pace: no more than a hundred rows or so at a time, no
    /// step that moves the text by anything but the step, and at the bottom it follows again.
    private func upAndDown() async {
        let s = chat(turns: 220, needles: [])
        await open(s)
        for down in [false, true] {
            var most = 0, off = 0, blank = 0, owed: CGFloat = 0, steps = 0
            let t0 = CACurrentMediaTime()
            while CACurrentMediaTime() - t0 < 40, down ? !follow.follow : clip.bounds.minY > 1 {
                guard let m = middle() else { blank += 1; wheel(down ? -48 : 48, 1); await sleep(0.012); continue }
                let was = rect(m).minY - clip.bounds.minY
                wheel(down ? -48 : 48, 1)
                await sleep(0.012)
                steps += 1
                // Two turns of the wheel can arrive together; what is owed comes back with the next.
                if m.window != nil { owed += (down ? -48 : 48) - (rect(m).minY - clip.bounds.minY - was); if abs(owed) > 100 { off += 1; owed = 0 } }
                most = max(most, drawn())
            }
            await sleep(0.6)
            let there = down ? atEnd && inView("Reply 219.") : inView("Question 0:")
            check(down ? "down again: every step moves the text by the step" : "up: every step moves the text by the step", off <= 1 && blank == 0, "\(steps) steps, \(off) off, \(blank) without text")
            check(down ? "down again: the end is reached, and followed" : "up: the first message is reached", there, down ? gap : place("Question 0:"))
            check(down ? "down again: rows far above are let go" : "up: rows far below are let go", most <= 135, "at most \(most) rows")
        }
        // Latest, after reading far up: as few rows as when the chat was opened.
        wheel(48, 120)
        await sleep(1)
        key(119)
        await sleep(1.2)
        check("back at the end: the rows read on the way are let go", atEnd && drawn() <= TranscriptWindow.most, "\(drawn()) rows")
        // Read further up while the chat goes on: what comes in isn't drawn for ever.
        wheel(48, 30)
        await sleep(0.6)
        let line = middle(), at = line.map { rect($0).minY - clip.bounds.minY }
        for i in 0..<160 { s.append(TItem(kind: i % 2 == 0 ? .user : .assistant, text: "New \(i). " + words(12))); if i % 8 == 0 { await sleep(0.05) } }
        await sleep(0.8)
        check("reading further up while the chat goes on: the page stays", line?.window != nil && at != nil && abs(rect(line!).minY - clip.bounds.minY - at!) < 2)
        check("reading further up while the chat goes on: what comes in far below isn't drawn", drawn() <= 135, "\(drawn()) rows")
        key(119)
        await sleep(1)
        check("and End shows it", atEnd && inView("New 159."), gap)
    }

    /// K. The window dragged by its corner and by its bottom edge, through AppKit's own loop: the end stays in view all
    /// the way, and after the mouse is let go.
    private func windowEdge() async {
        let was = w.frame
        for (name, x, dx, dy) in [("corner", -1.0, -260.0, 190.0), ("bottom edge", 600, 0, 240)] {
            for scrolled in [false, true] {
                let s = chat(turns: 60, needles: [])
                await open(s)
                if scrolled { wheel(60, 12); await sleep(0.6); wheel(-60, 40); await sleep(1) }
                let from = w.convertPoint(toScreen: NSPoint(x: x < 0 ? w.frame.width - 1 : x, y: 1))
                var away: CGFloat = 0
                ScrollFollow.pretendPressed = true
                for i in 1...30 {
                    after(0.02 * Double(i)) {
                        away = max(away, room.under)
                        post(.leftMouseDragged, w.convertPoint(fromScreen: NSPoint(x: from.x + dx * CGFloat(i) / 30, y: from.y + dy * CGFloat(i) / 30)))
                    }
                }
                after(0.9) { away = max(away, room.under); post(.leftMouseUp, w.convertPoint(fromScreen: NSPoint(x: from.x + dx, y: from.y + dy))) }
                await press(w.convertPoint(fromScreen: from))
                ScrollFollow.pretendPressed = false
                let dragged = w.frame.height < was.height - 100
                await sleep(1)
                check("the window's \(name) dragged\(scrolled ? ", scrolled before" : ""): the end stays", dragged && atEnd && away < 60, "\(dragged ? "" : "the window did not move, ")\(gap), up to \(Int(away)) pt away on the way")
                w.setFrame(was, display: true)
                await sleep(0.3)
            }
        }
    }

    /// P. The side panel pulled wider by the gap beside the page: the chat goes on following, however fast it is pulled.
    /// The page hears each event first and the panel gives way after it, set here: a window in the background gives its
    /// controls no press.
    private func panelPulled() async {
        let model = AppModel.shared, width = UserDefaults.standard.object(forKey: "dockWidth")
        for step in [3.0, 9, 17] {
            UserDefaults.standard.set(380.0, forKey: "dockWidth")
            model.showDock = true
            let s = chat(turns: 60, needles: [])
            await open(s)
            model.showDock = true
            await sleep(0.6)
            let from = follow.frame.maxX + 4, y = (w.contentView?.bounds.height ?? 800) / 2, page = follow.frame.width
            var x = from
            ScrollFollow.pretendPressed = true
            send(.leftMouseDown, NSPoint(x: x, y: y))
            while from - x < 200 {
                x -= step
                send(.leftMouseDragged, NSPoint(x: x, y: y))
                UserDefaults.standard.set(380 + Double(from - x), forKey: "dockWidth")
                await sleep(0.014)
            }
            send(.leftMouseUp, NSPoint(x: x, y: y))
            ScrollFollow.pretendPressed = false
            await sleep(0.8)
            let pulled = follow.frame.width < page - 120
            check("the side panel pulled wider, \(Int(step)) pt at a time: the chat follows on", pulled && atEnd, "\(pulled ? "" : "the panel did not move, ")\(gap)")
            await stream(s, 6)
            check("and shows the words that come in", atEnd, gap)
        }
        UserDefaults.standard.set(width, forKey: "dockWidth")
        model.showDock = false
    }

    /// L. In the middle of a reply several screens long, another width: the line you read stays, not the reply's top.
    private func longReply() async {
        let s = chat(turns: 20, needles: [])
        s.append(TItem(id: "long-" + s.id.uuidString, kind: .assistant, text: "Long. " + words(2600)))
        s.append(TItem(kind: .user, text: "And then? " + words(20)))
        s.append(TItem(kind: .assistant, text: "Last. " + words(420)))
        await open(s)
        var n = 0
        while n < 300, let t = text("Long."), rect(t).minY - clip.bounds.minY < -rect(t).height / 2 { wheel(48, 1); await sleep(0.006); n += 1 }
        await sleep(0.8)
        guard let t = text("Long."), let i = letter(t, at: 90) else { check("a long reply: a line to read", false); return }
        let was = line(t, i)
        for (what, change) in [("the side panel open", { AppModel.shared.showDock = true }), ("the side panel closed", { AppModel.shared.showDock = false }),
                               ("the sidebar hidden", { AppModel.shared.showSidebar = false }), ("the sidebar back", { AppModel.shared.showSidebar = true })] {
            change()
            await sleep(1)
            check("in the middle of a long reply, \(what): the line you read stays", abs(line(t, i) - was) < 3, String(format: "%.0f to %.0f pt", was, line(t, i)))
        }
    }

    /// V. The window put away (another desktop, minimized, hidden) while the agent goes on, or while another chat is opened
    /// in it: shown again, it has its text, at the end or at the line you were reading.
    private func putAway() async {
        let s = chat(turns: 120, needles: [])
        await open(s)
        w.orderOut(nil)
        await stream(s, 10)
        s.append(TItem(kind: .user, text: "While away. " + words(12)))
        s.append(TItem(kind: .assistant, text: "Answer to it. " + words(300)))
        await sleep(0.6)
        w.orderFront(nil)
        await sleep(0.8)
        check("put away while the agent goes on: at its end when it is back", atEnd && inView("Answer to it."), gap)
        wheel(48, 30)
        await sleep(0.6)
        let line = middle(), at = line.map { rect($0).minY - clip.bounds.minY }
        w.orderOut(nil)
        for i in 0..<40 { s.append(TItem(kind: i % 2 == 0 ? .user : .assistant, text: "Later \(i). " + words(30))) }
        await sleep(0.6)
        w.orderFront(nil)
        await sleep(0.8)
        check("put away while reading further up: the line is where it was", line?.window != nil && at != nil && abs(rect(line!).minY - clip.bounds.minY - at!) < 2)
        let other = chat(turns: 60, needles: [])
        w.orderOut(nil)
        await sleep(0.3)
        AppModel.shared.selection = .session(other.id)
        await sleep(0.6)
        w.orderFront(nil)
        await sleep(1.2)
        check("another chat opened while it was away: at its end, with its text", atEnd && inView("Reply 59."), gap)
        w.orderOut(nil)
        await sleep(0.3)
        w.setContentSize(NSSize(width: 1100, height: 700))
        await stream(other, 6)
        w.orderFront(nil)
        await sleep(0.8)
        check("another size while it was away: at its end", atEnd && inView("Reply 59."), gap)
        w.setContentSize(NSSize(width: 1320, height: 860))
        await sleep(0.6)
    }

    /// E. A chat whose newest 1,500 rows are the steps of a few agents draws less than a window: the rows before them
    /// come in by themselves. And one in its simple view, opened again, can go to its end and be searched.
    private func earlier() async {
        let s = chat(turns: 100, needles: [], onDisk: false)
        var steps: [TItem] = [TItem(id: "q-" + s.id.uuidString, kind: .user, text: "Review everything")]
        for a in 0..<5 {
            var t = TItem(id: "agent\(a)-" + s.id.uuidString, kind: .tool)
            t.toolName = "Task"; t.status = "done"
            steps.append(t)
            for k in 0..<310 { var x = TItem(kind: .tool); x.toolName = "Bash"; x.parent = t.id; x.status = "done"; x.toolInput = #"{"command":"ls \#(k)"}"#; steps.append(x) }
        }
        s.items += steps + [TItem(kind: .assistant, text: "Done. " + words(40))]
        toDisk(s)
        await open(s)
        await sleep(1)
        check("newest rows that don't fill the window: the ones before them come in", !follow.fits && atEnd && s.rowCount > 1600, "\(Int(sv.documentView?.frame.height ?? 0)) of \(Int(clip.bounds.height)) pt, \(drawn()) rows")

        // Opened while its file can't be read: a few rows at first, then the page fills by itself.
        let away = chat(turns: 100, needles: [], onDisk: true), file = SessionStore.files.rows(away.id).path
        try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        await open(away)
        let few = away.unread && drawn() < 12
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
        await sleep(3.5)
        check("opened while its file was away: the page fills once it can be read", few && !away.unread && !follow.fits && atEnd && drawn() > 12, "\(few) \(away.unread) \(drawn()) rows, \(gap)")

        let t = chat(turns: 60, needles: [3])
        LoopBreaker.shared.simplify(t.id)
        await open(t)
        wheel(60, 10)
        await sleep(1)
        let up = !follow.follow
        key(119)
        await sleep(1)
        check("a simplified chat: End, or Latest, goes to its end", up && atEnd, "\(up) \(gap)")
        let tick = drawn()
        LoopBreaker.shared.reset(t.id)
        await sleep(0.8)
        check("a simplified chat shown whole again: at its end", atEnd && tick <= 45, "\(tick) rows, \(gap)")
    }

    // MARK: made-up chats

    private static let vocabulary = "the parser keeps last line now and every session reads its rows from disk when something asks for them so a chat opens at once while page follows new words as they come".split(separator: " ").map(String.init)
    private static var seed: UInt64 = 88_172_645_463_325_252
    private func random() -> Int { Self.seed ^= Self.seed << 13; Self.seed ^= Self.seed >> 7; Self.seed ^= Self.seed << 17; return Int(Self.seed % 1_000_003) }
    private func words(_ n: Int) -> String { (0..<n).map { _ in Self.vocabulary[random() % Self.vocabulary.count] }.joined(separator: " ") }

    private func chat(turns: Int, needles: Set<Int>, onDisk: Bool = false) -> AgentSession {
        let s = AppModel.shared.sessions.create(provider: .claude, cwd: NSTemporaryDirectory(), title: "Page check")
        let id = s.id.uuidString
        var all: [TItem] = []
        for t in 0..<turns {
            all.append(TItem(id: "q\(t)-" + id, kind: .user, text: "Question \(t): " + words(16)))
            for k in 0..<3 { var x = TItem(id: "t\(t).\(k)-" + id, kind: .tool); x.toolName = "Bash"; x.status = "done"; x.toolInput = #"{"command":"ls"}"#; all.append(x) }
            all.append(TItem(id: "a\(t)-" + id, kind: .assistant, text: "Reply \(t). " + words(110 + random() % 70) + (needles.contains(t) ? " needle " : " ") + words(12)))
        }
        s.items = all
        s.engineId = "page-check"
        if onDisk { toDisk(s) }
        return s
    }

    /// Saved and read back: the newest 1,500 rows or so in memory, the others in files of their own.
    private func toDisk(_ s: AgentSession) {
        let store = AppModel.shared.sessions
        store.saveNow(all: true)
        store.flushSaves()
        s.unloadRows()
    }

    private func stream(_ s: AgentSession, _ n: Int) async {
        guard let id = s.items.last(where: { $0.kind == .assistant })?.id else { return }
        let was = s.state
        s.state = .running
        for _ in 0..<n { s.stream(id) { $0.text += " and more words of the reply that is being written now" }; await sleep(0.08) }
        s.state = was
        await sleep(0.5)
    }

    // MARK: the page

    private var follow: ScrollFollow { ScrollFollow.current ?? ScrollFollow() }
    private var sv: NSScrollView { follow.transcriptScrollView() ?? NSScrollView() }
    private var clip: NSClipView { sv.contentView }
    private var room: (over: CGFloat, under: CGFloat, view: CGFloat) { follow.room }
    private var atEnd: Bool { follow.follow && follow.bottomVisible && room.under < 40 }
    private var gap: String { String(format: "%.0f pt from the end, following %@", room.under, follow.follow ? "yes" : "no") }

    private func open(_ s: AgentSession) async {
        AppModel.shared.selection = .session(s.id)
        await sleep(1.4)
        if !atEnd { check("a chat opens at its end", false, gap) }
    }

    private func pieces() -> [NSView] {
        guard let doc = sv.documentView else { return [] }
        var out: [NSView] = [], stack: [NSView] = [doc]
        while let v = stack.popLast() { if v is FittingTextView || v is CopyMarkerView { out.append(v) } else { stack += v.subviews } }
        return out
    }
    /// Each of these chats' rows is one text, or one line of tool calls.
    private func drawn() -> Int { pieces().count }
    private func rect(_ v: NSView) -> NSRect { v.convert(v.bounds, to: sv.documentView) }
    private func text(_ start: String) -> FittingTextView? { pieces().lazy.compactMap { $0 as? FittingTextView }.first { $0.string.hasPrefix(start) } }
    /// How far a text's top is from the window's part of the page.
    private func y(_ start: String) -> CGFloat? { text(start).map { rect($0).minY - clip.bounds.minY } }
    private func inView(_ start: String) -> Bool {
        guard let t = text(start) else { return false }
        let r = rect(t)
        return r.maxY > clip.bounds.minY + 40 && r.minY < clip.bounds.maxY - 10
    }
    private func place(_ start: String) -> String { y(start).map { String(format: "%.0f pt from the top of %.0f", $0, clip.bounds.height) } ?? "not drawn" }
    private func middle() -> NSView? {
        let mid = clip.bounds.midY
        return pieces().filter { $0 is FittingTextView && rect($0).maxY > clip.bounds.minY && rect($0).minY < clip.bounds.maxY }.min { abs(rect($0).midY - mid) < abs(rect($1).midY - mid) }
    }
    /// The letter at a height of the window's part of the page, and how far its line is from the top now.
    private func letter(_ t: FittingTextView, at y: CGFloat) -> Int? {
        guard let lm = t.layoutManager, let tc = t.textContainer else { return nil }
        return lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: 4, y: clip.bounds.minY + y - rect(t).minY), in: tc))
    }
    private func line(_ t: FittingTextView, _ i: Int) -> CGFloat {
        guard let lm = t.layoutManager else { return -9999 }
        return t.convert(lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil), to: sv.documentView).minY - clip.bounds.minY
    }

    // MARK: hand and keys

    private func sleep(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private func after(_ s: Double, _ then: @escaping @MainActor () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated(then) } }
    private func mouse(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)
    }
    private func send(_ t: NSEvent.EventType, _ p: NSPoint) { if let e = mouse(t, p) { NSApp.sendEvent(e) } }
    private func post(_ t: NSEvent.EventType, _ p: NSPoint) { if let e = mouse(t, p) { NSApp.postEvent(e, atStart: false) } }

    /// A press that AppKit follows in a loop of its own until the button is let go. Not from a task: the main queue would
    /// stand still for as long as the loop runs, as it doesn't when the press is yours.
    private func press(_ p: NSPoint) async {
        await withCheckedContinuation { c in
            RunLoop.main.perform { MainActor.assumeIsolated { send(.leftMouseDown, p); c.resume() } }
        }
    }

    private func key(_ code: UInt16) {
        let ch = [115: "\u{F729}", 119: "\u{F72B}", 53: "\u{1B}"][Int(code)] ?? ""
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 53 ? [] : .function, timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) {
            // Nobody's text field has the keys, except the find bar's for its own Esc.
            if code != 53 { w.makeFirstResponder(nil) }
            NSApp.sendEvent(e)
        }
    }

    /// Turns of the wheel, upward when positive: through the scroll view as AppKit does it, and what the app's own
    /// watch on the wheel does (events made here don't reach it).
    private func wheel(_ by: Int32, _ n: Int) {
        for _ in 0..<n {
            guard let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0), let e = NSEvent(cgEvent: c) else { return }
            if by > 0 { follow.userScrolledUp() }
            sv.scrollWheel(with: e)
        }
    }

    /// The scroll bar's knob taken and pulled to one end, through the bar's own loop.
    private func pullBar(up: Bool) async {
        sv.flashScrollers()
        await sleep(0.15)
        guard let bar = sv.verticalScroller else { check("the scroll bar: there is one", false); return }
        let knob = bar.convert(bar.rect(for: .knob), to: nil), track = bar.convert(bar.bounds, to: nil)
        let from = NSPoint(x: knob.midX, y: knob.midY), to = up ? track.maxY + 20 : track.minY - 20
        ScrollFollow.pretendPressed = true
        for i in 1...20 { after(0.03 * Double(i)) { post(.leftMouseDragged, NSPoint(x: from.x, y: from.y + (to - from.y) * CGFloat(i) / 20)) } }
        after(2) { post(.leftMouseUp, NSPoint(x: from.x, y: to)) }
        await press(from)
        ScrollFollow.pretendPressed = false
        await sleep(0.8)
    }

    private func check(_ what: String, _ ok: Bool, _ how: String = "") {
        SwitchEnd.checks += 1
        let line = what + (how.isEmpty ? "" : ": " + how)
        print((ok ? "ok   " : "NOT  ") + line)
        guard !ok else { return }
        SwitchEnd.failures.append(line)
        Shots.capture(w, dir + "/fail-\(SwitchEnd.failures.count).png")
    }
}

/// `--rail-drag-test` on a copy of the data folder: a press on a rail icon and a move of the mouse must start a drag
/// (a Button around the icon kept the mouse, so icons couldn't be reordered). The events go to the window directly,
/// the real pointer doesn't move. A watchdog reports even if AppKit's drag loop holds the main thread.
@MainActor
enum RailDragTest {
    nonisolated(unsafe) static var began = false
    nonisolated(unsafe) static var folded = false

    static func run() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            let model = AppModel.shared
            model.showRail = true
            try? await Task.sleep(for: .seconds(0.5))
            let watch = NavDragState.shared.$dragging.sink { if $0 != nil { RailDragTest.began = true } }
            // A rail icon's drag must not fold the projects (8 Dec 2026: every project folded while one was dragged).
            let fold = model.workspaces.$dragging.sink { if $0 != nil { RailDragTest.folded = true } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                print(RailDragTest.began ? "PASS  a press and a move on a rail icon starts a drag" : "FAIL  no drag started from a rail icon")
                print(!RailDragTest.folded ? "PASS  dragging a rail icon leaves the projects open" : "FAIL  dragging a rail icon folded the projects")
                exit(RailDragTest.began && !RailDragTest.folded ? 0 : 1)
            }
            let h = w.contentView?.bounds.height ?? 0
            // The third icon (Jobs, in the default order): the rail starts under the top line.
            // On the slim rail it is the second from the foot, over your icon.
            let y = Look.slim ? (Look.column ? 40 : 58) + RailButton.side * 1.5 : h - (WindowTopBar.height + 2 + 2 * (RailButton.side + 5) + RailButton.side / 2)
            func ev(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let d = ev(.leftMouseDown, NSPoint(x: RailView.width / 2, y: y)) { w.sendEvent(d) }
            for k in 1...8 {
                try? await Task.sleep(for: .seconds(0.05))
                if let m = ev(.leftMouseDragged, NSPoint(x: RailView.width / 2, y: y - CGFloat(k) * 8)) { w.sendEvent(m) }
            }
            _ = watch; _ = fold
        }
    }
}


/// --rail-project-drag-test: the live drag on the rail (11 Dec 2026). The first project's icon pressed, moved down
/// two slots and let go lands third, the two it passed move up; then a plain click on the top icon still opens that
/// project. Real mouse events through the window, no system drag session.
enum RailProjectDragTest {
    /// Bumped by the rail icon's press view (RailPress): the test sees whether its events reached it.
    nonisolated(unsafe) static var seen = 0
    static func run() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            let model = AppModel.shared
            model.showRail = true
            model.railPage = .chats
            model.projectFocus = nil
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(1))
            @MainActor func railOrder() -> [UUID] { RailProjects.shownNow(model) }
            let before = railOrder()
            guard before.count >= 3, let f = RailProjects.frames[before[0]] else { print("FAIL  fewer than 3 project icons on the rail"); exit(1) }
            let h = w.contentView?.bounds.height ?? 0
            let start = NSPoint(x: f.midX, y: h - f.midY)
            // Mouse events into this app's own queue, as the window server delivers them: the user's cursor doesn't move.
            var n = 0
            func send(_ type: NSEvent.EventType, _ p: NSPoint) {
                n += 1
                guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: w.windowNumber, context: nil, eventNumber: n, clickCount: 1,
                                                 pressure: type == .leftMouseUp ? 0 : 1) else { return }
                NSApp.postEvent(e, atStart: false)
            }
            let end = NSPoint(x: start.x, y: start.y - 2 * RailProjects.slot - 2)
            send(.leftMouseDown, start)
            for k in 1...14 {
                try? await Task.sleep(for: .seconds(0.03))
                send(.leftMouseDragged, NSPoint(x: start.x, y: start.y + (end.y - start.y) * CGFloat(k) / 14))
                // RAIL_DRAG_SHOT=<folder>: a picture of the window halfway through the drag.
                if k == 9, let dir = ProcessInfo.processInfo.environment["RAIL_DRAG_SHOT"] {
                    try? await Task.sleep(for: .seconds(0.3))
                    Shots.capture(w, dir + "/rail-drag-mid.png")
                }
            }
            send(.leftMouseUp, end)
            try? await Task.sleep(for: .seconds(1))
            if RailProjectDragTest.seen == 0 { print("debug: no mouse event reached the icon (press at \(start), frame \(f))") }
            let after = railOrder()
            let moved = after.firstIndex(of: before[0]) == 2 && after.first == before[1] && after.dropFirst().first == before[2]
            print(moved ? "PASS  dragged down two slots, the project lands third and the two it passed move up"
                        : "FAIL  the order after the drag: \(after.prefix(4).map { $0.uuidString.prefix(4) }), before: \(before.prefix(4).map { $0.uuidString.prefix(4) })")
            // A click, then a right-click, on the first place. Three tries each: the test's window shares the screen with
            // whatever the user is doing at the time, which can come between a posted event and the window.
            var clicked = false, menu = false
            for _ in 0..<3 where !clicked {
                w.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .seconds(0.4))
                model.projectFocus = nil
                send(.leftMouseDown, start)
                try? await Task.sleep(for: .seconds(0.05))
                send(.leftMouseUp, start)
                try? await Task.sleep(for: .seconds(0.8))
                clicked = model.projectFocus == after.first
            }
            print(clicked ? "PASS  a click without moving still opens the project" : "FAIL  the click didn't open the project")
            for _ in 0..<3 where !menu {
                w.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                try? await Task.sleep(for: .seconds(0.4))
                send(.rightMouseDown, start)
                send(.rightMouseUp, start)
                try? await Task.sleep(for: .seconds(0.6))
                menu = FloatingMenu.shared.visible
                FloatingMenu.shared.hide()
            }
            print(menu ? "PASS  a right-click on the icon still shows its menu" : "FAIL  the right-click showed no menu")
            exit(moved && clicked && menu ? 0 : 1)
        }
    }
}

/// The longest time the main thread went without answering: a background thread asks it every 100 ms.
final class StallMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var answered = ProcessInfo.processInfo.systemUptime
    private var longest = 0.0
    /// How often it asks: the precision of what it reports.
    let every: Double
    init(every: Double = 0.1) { self.every = every; main = pthread_mach_thread_np(pthread_self()) }
    /// The main thread (the meter is made on it), and how much of the longest stretch it was really working: the rest it
    /// was waiting for something, or for its turn on a busy Mac.
    private let main: mach_port_t
    private var work = 0.0
    /// STALL_SAMPLES=DIR: a sample of the app for each stretch over 0.6 s, taken while it lasts.
    private let samples = ProcessInfo.processInfo.environment["STALL_SAMPLES"]
    private var sampledFor = 0.0, taken = 0

    var worst: Double { lock.lock(); defer { lock.unlock() }; return longest }
    var worstWork: Double { lock.lock(); defer { lock.unlock() }; return work }
    func reset() { lock.lock(); longest = 0; work = 0; lock.unlock() }

    private func cpu() -> Double {
        var i = thread_basic_info(), n = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { thread_info(main, thread_flavor_t(THREAD_BASIC_INFO), $0, &n) } }
        guard ok == KERN_SUCCESS else { return 0 }
        return Double(i.user_time.seconds + i.system_time.seconds) + Double(i.user_time.microseconds + i.system_time.microseconds) / 1e6
    }

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                let asked = ProcessInfo.processInfo.systemUptime, had = cpu()
                DispatchQueue.main.async { [self] in
                    let now = ProcessInfo.processInfo.systemUptime
                    lock.lock()
                    answered = now
                    if now - asked > longest { longest = now - asked; work = cpu() - had }
                    lock.unlock()
                }
                Thread.sleep(forTimeInterval: every)
                // Still waiting: what it has waited so far counts too (a freeze that never ends).
                lock.lock()
                let since = answered, waiting = ProcessInfo.processInfo.systemUptime - answered
                if waiting > longest + every { longest = max(longest, waiting); work = cpu() - had }
                lock.unlock()
                if let samples, waiting > 0.6, sampledFor != since, taken < 8 {
                    sampledFor = since
                    taken += 1
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "1", "2", "-mayDie", "-file", samples + "/stall-\(taken).txt"]
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    try? p.run()
                }
            }
        }
    }
}
