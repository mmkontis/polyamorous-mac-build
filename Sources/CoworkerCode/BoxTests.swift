import SwiftUI
import AppKit

/// Self-test checks (--units) for the message box, the line under it, and how far a chat goes by itself.
@MainActor
enum BoxTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        line(check)
        box(check)
        keys(check)
        steps(check)
        notices(check)
    }

    // MARK: the line under the box

    private static func line(_ check: (String, Bool, String) -> Void) {
        let w = UnderFit.wide
        func want(_ folder: String, _ branch: String?, mode: String = "", far: String = "Persistent · 12") -> UnderFit.Want {
            .init(folder: w(folder), branch: branch.map(w), model: w("Opus 5.6"), effort: w(" · High"), mode: mode.isEmpty ? 0 : w(mode), far: w(far))
        }
        /// How wide what stands there is, all of it.
        func used(_ f: UnderFit, _ x: UnderFit.Want) -> CGFloat {
            let pad = FootWord.pad * 2, sign = FootWord.sign, gap = FootWord.gap
            return pad + sign + (f.folder.map { $0 + gap } ?? 0) + (x.branch == nil ? 0 : pad + sign + (f.branch.map { $0 + gap } ?? 0))
                + pad + (f.logo ? sign + gap : 0) + x.model + (f.effort ? x.effort : 0) + (x.mode > 0 ? pad + x.mode + 4 : 0) + pad + sign + (f.far ? gap + x.far : 0)
        }
        let usual = want("Harbor", "new-calendar"), wide = UnderFit.fit(800, usual)
        check("under the box: with room every name stands in full", wide == UnderFit(folder: usual.folder, branch: usual.branch), "\(wide)")
        let long = want("Harbor", "claude/coworker-code-next-window-part", mode: "Ask")
        var bad: [String] = [], last = UnderFit(folder: 0, branch: 0), order: [String] = []
        for room in stride(from: CGFloat(900), through: 200, by: -1) {
            let f = UnderFit.fit(room, long)
            if used(f, long) > room { bad.append("\(Int(room)): \(used(f, long))") }
            for n in [f.folder, f.branch].compactMap({ $0 }) where n < UnderFit.least { bad.append("\(Int(room)): a name in \(n)") }
            for (name, was, now) in [("sign", last.logo, f.logo), ("folder", last.folder != nil, f.folder != nil), ("branch", last.branch != nil, f.branch != nil), ("effort", last.effort, f.effort), ("far", last.far, f.far)] where was != now { order.append(name) }
            last = f
        }
        check("under the box: at any width the words fit on their one line, none cut to nothing", bad.isEmpty, bad.prefix(4).joined(separator: ", "))
        check("under the box: a narrow column loses the sign, the folder's word, the branch's, the effort, then the step's", order == ["sign", "folder", "branch", "effort", "far"], "\(order)")
        // The same for a chat that runs in the cloud.
        var there = long, wrong: [String] = [], lost: [String] = [], at = UnderFit(folder: 0, branch: 0)
        there.cloud = w("Cloud from 02:00")
        for room in stride(from: CGFloat(1000), through: 230, by: -1) {
            let f = UnderFit.fit(room, there), wide = used(f, there) + FootWord.pad * 2 + FootWord.sign + (f.cloud ? FootWord.gap + there.cloud : 0)
            if wide > room { wrong.append("\(Int(room)): \(wide)") }
            for (name, was, now) in [("sign", at.logo, f.logo), ("cloud", at.cloud, f.cloud), ("folder", at.folder != nil, f.folder != nil)] where was != now { lost.append(name) }
            at = f
        }
        check("under the box: where it runs fits too, and gives up its word before the names do, never its sign", wrong.isEmpty && lost == ["sign", "cloud", "folder"], "\(wrong.prefix(3)) \(lost)")
        let narrow = UnderFit.fit(420 - 40 - UnderLine.edge * 2, want("Harbor", "new-calendar"))
        check("under the box: in a chat 420 wide the branch, the effort and the step still have their words", narrow.branch != nil && narrow.effort && narrow.far, "\(narrow)")
        let alone = UnderFit.fit(300, want("A very long name of a folder", nil))
        check("under the box: a folder without git shortens alone", alone.branch == nil && (alone.folder ?? 0) >= UnderFit.least, "\(alone)")
        check("under the box: the branch git names, the files' until then, plain words when there is none",
              { () -> Bool in
                  let place = GitPlace.Info(root: "/r", branch: "main", head: "", worktree: false, mainRoot: "/r", mainBranch: "main", defaultBranch: "main")
                  var off = place; (off.branch, off.head) = ("", "abc1234")
                  let info = GitInfo(root: "/r", branch: "next", head: "", changed: 0, isWorktree: false, worktrees: [], branches: [])
                  var none = info; none.branch = "HEAD"
                  return UnderLine.branch(info, place) == "next" && UnderLine.branch(nil, place) == "main" && UnderLine.branch(none, off) == "No branch" && UnderLine.branch(nil, nil) == nil
              }(), "")
    }

    // MARK: the box

    private struct Probe: View {
        @State var text: String
        let tall: Bool
        @StateObject private var tray = ImageTray()
        @FocusState private var focused: Bool
        var body: some View {
            MessageBox(text: $text, hint: "Reply", tall: tall, tray: tray, focused: $focused, busy: false, canSend: false, send: { _ in }, stop: {}) {} beside: {}.frame(width: 500)
        }
    }

    private static func box(_ check: (String, Bool, String) -> Void) {
        func high(_ text: String, tall: Bool = false) -> CGFloat {
            let h = NSHostingView(rootView: Probe(text: text, tall: tall))
            h.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
            h.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); h.layoutSubtreeIfNeeded()
            return h.fittingSize.height
        }
        let empty = high(""), two = high("one\ntwo"), many = high(Array(repeating: "line", count: 60).joined(separator: "\n")), new = high("", tall: true)
        check("box: one row of 44 when little is typed", empty == BoxLook.row && high("Hello") == BoxLook.row, "\(empty) \(high("Hello"))")
        check("box: it grows with what is typed, up to 200 points of it", two > empty + 10 && two < empty + 24 && many <= 200 + 28 && many > 200, "\(two) \(many)")
        check("box: two rows on a new chat's page, as high as its place is worked out from", new + 4 == NewChat.empty, "\(new)")
    }

    // MARK: Return, and with Shift, Option or Command

    private final class Hits: ObservableObject { @Published var text = "Write the docs"; var sent: [String] = [], queued: [String] = [], aside: [String] = [], side: [String] = [] }
    private struct KeyProbe: View {
        @ObservedObject var hits: Hits
        let asides: Bool
        @StateObject private var tray = ImageTray()
        @FocusState private var focused: Bool
        var body: some View {
            MessageBox(text: $hits.text, hint: "Reply", tray: tray, focused: $focused, busy: false, canSend: !hits.text.trimmed.isEmpty, aside: asides ? { hits.aside.append(hits.text); hits.text = "" } : nil,
                       onSide: asides ? { hits.side.append(hits.text); hits.text = "" } : nil,
                       send: { if $0 { hits.queued.append(hits.text) } else { hits.sent.append(hits.text) } }, stop: {}) {} beside: {}.frame(width: 500).onAppear { focused = true }
        }
    }

    /// Return as a keyboard sends it, through the app's own event queue: only there does macOS say which Shift is held.
    private static func pressReturn(_ w: NSWindow, _ mods: NSEvent.ModifierFlags, keypad: Bool = false) {
        let key = keypad ? "\u{3}" : "\r"
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: keypad ? 76 : 36) else { continue }
            NSApp.postEvent(e, atStart: true)
            if let now = NSApp.nextEvent(matching: t == .keyDown ? .keyDown : .keyUp, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true) { w.sendEvent(now) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }
    private static let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | ShiftSide.left)
    private static let rightShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | ShiftSide.right)

    /// Real key presses, given to a real text box.
    private static func keys(_ check: (String, Bool, String) -> Void) {
        func press(_ mods: NSEvent.ModifierFlags, asides: Bool = true, _ text: String = "Write the docs", keypad: Bool = false) -> Hits {
            let h = Hits(); h.text = text
            let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 520, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: KeyProbe(hits: h, asides: asides)); w.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            func box(_ v: NSView) -> NSTextView? { (v as? NSTextView) ?? v.subviews.lazy.compactMap(box).first }
            if let v = w.contentView.flatMap(box) {
                w.makeFirstResponder(v); v.setSelectedRange(NSRange(location: (v.string as NSString).length, length: 0))
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                pressReturn(w, mods, keypad: keypad)
            }
            w.orderOut(nil); w.contentView = nil
            return h
        }
        let plain = press([]), later = press(.command), left = press(leftShift), right = press(rightShift), both = press(leftShift.union(rightShift)), untold = press(.shift), option = press(.option)
        let none = press(rightShift, asides: false), empty = press(rightShift, "")
        func line(_ h: Hits) -> Bool { h.text == "Write the docs\n" && h.aside.isEmpty && h.side.isEmpty && h.sent.isEmpty && h.queued.isEmpty }
        check("box: Return sends, Command-Return queues", plain.sent == ["Write the docs"] && plain.aside.isEmpty && later.queued == ["Write the docs"], "\(plain.sent) \(plain.text.debugDescription) \(later.queued)")
        check("box: the left Shift with Return breaks the line", line(left), "\(left.text.debugDescription) \(left.aside)")
        check("box: the right Shift with Return starts a sub-chat with what is typed", right.aside == ["Write the docs"] && right.sent.isEmpty && right.text.isEmpty, "\(right.aside) \(right.sent) \(right.text.debugDescription)")
        check("box: with both Shifts, or when it isn't said which, the line breaks", line(both) && line(untold), "\(both.aside) \(untold.aside)")
        let pad = press([.option, .numericPad], keypad: true), blank = press(.option, ""), noSide = press(.option, asides: false)
        func onSide(_ h: Hits) -> Bool { h.side == ["Write the docs"] && h.aside.isEmpty && h.sent.isEmpty && h.queued.isEmpty && h.text.isEmpty }
        check("box: Option with Return or keypad Enter sends only to the side chat", onSide(option) && onSide(pad), "\(option.side) \(pad.side)")
        check("box: Option-Return with no message or no side chat still breaks the line", line(noSide) && blank.side.isEmpty && blank.text == "\n", "\(noSide.text.debugDescription) \(blank.text.debugDescription)")
        check("box: where no sub-chat can start, and in an empty box, the right Shift breaks the line too", line(none) && empty.aside.isEmpty && empty.text == "\n", "\(none.text.debugDescription) \(empty.text.debugDescription)")
        inChat(check)
        let new = chat(), on = chat { $0.engineId = "x" }, side = chat { $0.engineId = "x"; $0.side = true }, first = chat { $0.state = .running }
        check("box: a sub-chat needs a conversation, and never starts from a side chat", !new.canSpinOff && on.canSpinOff && !side.canSpinOff && first.canSpinOff, "\(new.canSpinOff) \(on.canSpinOff) \(side.canSpinOff) \(first.canSpinOff)")
        let help = Composer.sendHelp(busy: true, aside: true, side: true)
        check("box: the button says which keys do what", help.contains("New line: left Shift-Return. Right Shift-Return: in a sub-chat") && help.contains("Option-Return sends in a new side chat") && Composer.sendHelp(busy: false, aside: false).hasSuffix("New line: Shift-Return"), help)
    }

    /// The same in the chat's own box and in the line of a message that waits, in a chat that works and could start a sub-chat.
    private static func inChat(_ check: (String, Bool, String) -> Void) {
        let model = AppModel.shared, store = model.sessions
        let s = store.create(provider: .claude, cwd: "/tmp", accountId: "none", title: "Line breaks")
        (s.engineId, s.state, s.quiet) = ("x", .running, true)
        // No account: the sub-chat is made and gets its message, and no agent starts.
        let accounts = model.accounts.setForTests([])
        defer { for k in store.sessions where k.parentId == s.id { store.delete(k) }; store.delete(s); model.accounts.restoreForTests(accounts) }
        func box(_ v: NSView) -> NSTextView? { (v as? NSTextView) ?? v.subviews.lazy.compactMap(box).first }
        func wait(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func window(_ v: some View) -> NSWindow {
            let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 720, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: v.frame(width: 720, height: 220, alignment: .bottom).environmentObject(model).environmentObject(model.accounts)
                .environmentObject(model.usage).environmentObject(store))
            w.orderFront(nil); wait(0.4)
            return w
        }
        let before = store.sessions.count
        var w = window(Composer(session: s))
        var typed = "no box"
        if let v = w.contentView.flatMap(box) {
            w.makeFirstResponder(v)
            v.insertText("First line", replacementRange: v.selectedRange()); wait(0.2)
            pressReturn(w, leftShift)
            v.insertText("Second line", replacementRange: v.selectedRange()); wait(0.2)
            typed = v.string
            check("box: in a working chat the left Shift with Return breaks the line and starts no sub-chat",
                  s.canSpinOff && typed == "First line\nSecond line" && store.sessions.count == before && s.upNext.isEmpty && s.items.isEmpty, "\(typed.debugDescription) \(store.sessions.count - before) more \(s.canSpinOff)")
            pressReturn(w, .command)
        }
        check("box: both lines then go out as one message", s.upNext.map(\.text) == ["First line\nSecond line"] && store.sessions.count == before, "\(typed.debugDescription) \(s.upNext.map(\.text))")
        if let v = w.contentView.flatMap(box) {
            v.insertText("On the side", replacementRange: v.selectedRange()); wait(0.2)
            pressReturn(w, rightShift); wait(0.4)
            let kids = store.sessions.filter { $0.parentId == s.id }
            check("box: there the right Shift with Return starts a sub-chat with it, and the box is empty again",
                  kids.count == 1 && kids.first?.items.contains { $0.kind == .user && $0.text == "On the side" } == true && v.string.isEmpty && s.state == .running && s.upNext.count == 1, "\(kids.map { $0.items.map(\.text) }) \(v.string.debugDescription)")
        }
        let after = store.sessions.count
        w.orderOut(nil); w.contentView = nil

        // The line of a message that waits, edited in place.
        func openLine(_ m: QueuedMessage) -> NSTextView? {
            s.upNext = [m]
            w = window(UpNextList(session: s))
            guard let v = w.contentView else { return nil }
            for y in stride(from: CGFloat(6), to: 60, by: 6) where w.contentView.flatMap(box) == nil && !(w.firstResponder is NSTextView) {
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: t, location: v.convert(NSPoint(x: 200, y: v.isFlipped ? v.bounds.height - y : y), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) { w.sendEvent(e) }
                }
                wait(0.25)
            }
            return w.firstResponder as? NSTextView
        }
        func left(_ v: NSTextView?) -> CGFloat { v.map { $0.convert($0.bounds, to: nil).minX } ?? -1 }
        let shown = openLine(QueuedMessage(text: "Waits", images: ["/tmp/no-such-picture.png"])), beside = left(shown)
        w.orderOut(nil); w.contentView = nil
        let edit = openLine(QueuedMessage(text: "Waits")), alone = left(edit)
        check("queue: the picture of a waiting message stands ahead of its words", alone >= 0 && beside - alone > 26, "\(beside) with it, \(alone) without")
        edit?.setSelectedRange(NSRange(location: ((edit?.string ?? "") as NSString).length, length: 0))
        pressReturn(w, leftShift)
        let still = w.firstResponder === edit && edit != nil, now = edit?.string ?? "no field"
        edit?.insertText("longer", replacementRange: edit!.selectedRange()); wait(0.2)
        pressReturn(w, [])
        check("queue: in a waiting message too, Shift with Return breaks the line and Return keeps the change",
              still && now == "Waits\n" && s.upNext.map(\.text) == ["Waits\nlonger"] && store.sessions.count == after, "\(still) \(now.debugDescription) \(s.upNext.map(\.text))")
        w.orderOut(nil); w.contentView = nil

        // The parent is still working, with a different message waiting in its own box.
        let side = store.sideChat(s)
        side.title = "btw: Links"
        side.state = .running
        DraftStore.shared.set(side.id, text: "Check these", quotes: ["Old links"], images: [])
        w = window(SideComposer(session: side).frame(width: 350))
        func sendSide(_ text: String, _ mods: NSEvent.ModifierFlags) {
            guard let v = w.contentView.flatMap(box) else { return }
            w.makeFirstResponder(v)
            if !text.isEmpty { v.insertText(text, replacementRange: v.selectedRange()); wait(0.2) }
            pressReturn(w, mods)
        }
        func sideRows() -> [String] { side.items.filter { $0.kind == .user && $0.meta["inherited"] == nil }.map(\.text) }
        sendSide("", .command)
        sendSide("Then check the phone", .command)
        let waiting = ["> Old links\n\nCheck these", "Then check the phone"]
        check("side chat: Command-Return queues each message with its quotes and clears the draft",
              side.upNext.map(\.text) == waiting && sideRows().isEmpty && DraftStore.shared.get(side.id) == nil,
              "\(side.upNext.map(\.text)) \(sideRows())")
        side.state = .idle
        store.upNextAfterTurn(side)
        wait(1)
        check("side chat: its turn ending sends its own queue in order while the parent keeps working",
              side.upNext.isEmpty && sideRows() == waiting && s.upNext.map(\.text) == ["Waits\nlonger"] && s.state == .running,
              "\(sideRows()) \(s.upNext.map(\.text))")
        side.state = .idle
        sendSide("Idle", .command)
        side.state = .running
        sendSide("Now", [])
        check("side chat: Command-Return when idle and Return while busy both send immediately",
              side.upNext.isEmpty && sideRows() == waiting + ["Idle", "Now"], "\(sideRows())")
        w.orderOut(nil); w.contentView = nil
        s.upNext = []
    }

    // MARK: how far it goes

    private static func chat(_ p: Provider = .claude, _ set: (AgentSession) -> Void = { _ in }) -> AgentSession {
        let s = AgentSession(provider: p, title: "Steps", accountId: "", cwd: "/tmp")
        s.config.effort = "medium"
        set(s)
        return s
    }

    private static func steps(_ check: (String, Bool, String) -> Void) {
        let mobile = chat()
        var pick = SessionRequest(op: "phonePick", id: mobile.id, effort: "xhigh", phonePersistent: false, phoneAgents: true)
        let picked = SubSessionBridge.phonePick(mobile, pick)
        check("phone: changes effort, Agents and Persistent together", picked == nil && mobile.config.effort == "xhigh" && mobile.config.agents == true && !Goals.on(mobile), "")
        pick.effort = nil
        pick.phonePersistent = true
        _ = SubSessionBridge.phonePick(mobile, pick)
        check("phone: Persistent keeps the level", Goals.on(mobile) && mobile.config.effort == "xhigh", "")
        pick.effort = "bogus"
        check("phone: invalid effort leaves the original intact", SubSessionBridge.phonePick(mobile, pick) != nil && mobile.config.effort == "xhigh", "")
        let ids = (UUID(), UUID())
        check("phone: each login gets its own profile", AccountStore.phoneHome(.claude, ids.0) != AccountStore.phoneHome(.claude, ids.1) && AccountStore.phoneHome(.claude, ids.0).hasSuffix("claude-phone" + ids.0.uuidString.lowercased()), "")
        // Persistent is the slider's last stop: a chat of yours starts on it, and the effort stays what it was.
        let s = chat { $0.config.effort = "xhigh" }
        check("persistent: a chat of yours starts on it", Goals.on(s) && Persistent.word(s) == "Persistent", Persistent.word(s))
        Persistent.land(s, at: 2)
        check("persistent: sliding back to an effort answers once, at that effort", !Goals.on(s) && s.persistent == false && s.config.effort == "high" && Persistent.word(s) == "High",
              "\(s.config.effort) \(Persistent.word(s))")
        Persistent.land(s, at: 3)
        Persistent.land(s, at: Persistent.stops(.claude).count)
        check("persistent: dragged onto ∞ from XHigh it goes on and keeps XHigh", Goals.on(s) && s.persistent == true && s.config.effort == "xhigh", s.config.effort)
        check("persistent: it is saved with the chat, off too", AgentSession(record: s.record).persistent == true
              && AgentSession(record: chat { $0.persistent = false }.record).persistent == false, "")
        check("persistent: the slider has the efforts without Auto, then ∞", Persistent.stops(.claude).map(\.label) == ["Low", "Medium", "High", "XHigh", "Max"]
              && Persistent.stops(.antigravity).count == 4, "\(Persistent.stops(.claude).map(\.label))")
        let auto = chat { $0.config.effort = ""; $0.persistent = false }
        check("persistent: a chat on Auto says so until you choose", Persistent.word(auto) == "Auto", Persistent.word(auto))
        Persistent.land(auto, at: Persistent.stops(.claude).count)
        check("persistent: Auto onto ∞ stays Auto", Goals.on(auto) && auto.config.effort == "", auto.config.effort)
        let quiet = AgentSession(provider: .claude, title: "Judge", accountId: "", cwd: "/tmp", parentId: s.id, kind: .sub)
        quiet.persistent = false
        check("persistent: one the app keeps to one answer stays so when it is read back", AgentSession(record: quiet.record).persistent == false, "")
        check("persistent: its word says the turn while a goal runs", Goals.word(chat { $0.goal = Goal(text: "g", turns: 2) }) == "Persistent · 3", "")

        // Agents: ultracode on every message at any effort on Claude, Codex's Ultra level, nothing on Antigravity.
        let a = chat { $0.config.effort = "xhigh" }
        Persistent.setAgents(a, true)
        check("agents: on at XHigh, Claude Code still starts at XHigh", a.config.agents == true && ModelCatalog.cliEffort(a.config, .claude) == "xhigh", ModelCatalog.cliEffort(a.config, .claude))
        check("agents: every message carries ultracode once", ModelCatalog.withUltracode("Fix it", a.config, provider: .claude) == "Fix it\n\nultracode"
              && ModelCatalog.withUltracode("Fix it ultracode", a.config, provider: .claude) == "Fix it ultracode"
              && ModelCatalog.withUltracode("Fix it", chat().config, provider: .claude) == "Fix it", "")
        check("agents: beside the model, after its effort", ModelChip.effort(a) == " · XHigh · Agents" && ModelChip.effort(chat()) == " · Med", ModelChip.effort(a))
        check("agents: saved with the chat", AgentSession(record: a.record).config.agents == true, "")
        Persistent.setAgents(a, false)
        check("agents: off is gone from the chat", a.config.agents == nil && ModelChip.effort(a) == " · XHigh", ModelChip.effort(a))
        let codex = chat(.codex) { $0.config.effort = "high"; $0.config.agents = true }
        check("agents: on Codex it is Codex's Ultra level, and no keyword", ModelCatalog.cliEffort(codex.config, .codex) == "ultra"
              && Persistent.word(chat(.codex) { $0.config.agents = true; $0.persistent = false }) == "Ultra"
              && ModelCatalog.withUltracode("Fix it", codex.config, provider: .codex) == "Fix it", "")
        let ag = chat(.antigravity)
        Persistent.setAgents(ag, true)
        check("agents: Antigravity has none", ag.config.agents == nil && !ModelCatalog.hasAgents(.antigravity), "")

        // Ultra is gone: a chat saved on it is Max with Agents and goes on; an agent may still ask for it.
        let old = AgentSession(record: chat { $0.config.effort = "ultra"; $0.config.effortBefore = "medium" }.record)
        check("ultra: a chat saved on it reads back as Max with Agents, going on", old.config.effort == "max" && old.config.agents == true && old.config.effortBefore == nil && Goals.on(old),
              "\(old.config.effort) \(String(describing: old.config.agents))")
        var asked = SessionConfig()
        asked.take(effort: "ultra", .claude)
        check("ultra: asked for by an agent it is Max with Agents", asked.effort == "max" && asked.agents == true, asked.effort)
        check("effort: Ultra isn't on the slider, and an agent can still ask for it", Provider.allCases.allSatisfy { !ModelCatalog.efforts($0).contains { $0.value == "ultra" } }
              && ModelChooser.validEffort("ultra", .claude) == "ultra" && ModelChooser.validEffort("ultra", .antigravity) == nil, "")
    }

    // MARK: the goal

    private static func notices(_ check: (String, Bool, String) -> Void) {
        func with(_ g: Goal, on: Bool = true) -> AgentSession { chat { $0.persistent = on; $0.goal = g } }
        check("goal: its word has the turn while it runs, and no more", Goals.word(with(Goal(text: "A long goal", turns: 2))) == "Persistent · 3" && Goals.word(with(Goal(text: "g"))) == "Persistent"
              && Goals.word(with(Goal(text: "g", state: .paused, turns: 2))) == "Persistent", "")
        let blocked = Goals.notice(with(Goal(text: "g", state: .blocked, word: "Which day?"))), paused = Goals.notice(with(Goal(text: "g", state: .paused, word: "60 turns so far")))
        check("goal: over the box only when it needs you or paused by itself", blocked?.needsYou == true && blocked?.words == "Which day?" && paused?.needsYou == false && paused?.words == "60 turns so far", "")
        let quiet = [Goal(text: "g"), Goal(text: "g", state: .waiting), Goal(text: "g", state: .reached), Goal(text: "g", state: .paused), Goal(text: "g", state: .paused, word: "You stopped it")]
        check("goal: nothing over the box while it works, waits, is reached or was stopped by you", quiet.allSatisfy { Goals.notice(with($0)) == nil } && Goals.notice(with(Goal(text: "g", state: .blocked), on: false)) == nil, "")
        // The bar's buttons: what each kind of need gets.
        func names(_ word: String, _ reply: String = "", yes: String? = nil) -> [String] { GoalAsk.of(word: word, yes: yes, reply: reply).answers.map(\.name) }
        let kinds: [(String, String)] = [
            ("Which day?", "Answer"), ("the password for the host", "Answer"), ("Shall I take the blue ones or the red ones?", "Answer"), ("Can I have the key for the host?", "Answer"),
            ("Your yes to pay 12 euros for example.com, there are no refunds", "Yes"), ("Shall I pay 12 euros for example.com? There are no refunds.", "Yes"), ("Your approval to delete the old folder", "Yes"), ("Μπορώ να το αγοράσω;", "Yes"),
            ("Sign in to the host in Safari", "Done, go on"), ("A sign-in to the host", "Done, go on"), ("Plug in the phone", "Done, go on"), ("Your approval in the app on your phone", "Answer")]
        let wrong = kinds.filter { names($0.0) != [$0.1] }.map { "\($0.0): \(names($0.0))" }
        check("goal ask: Yes only where a yes is the whole answer", wrong.isEmpty, wrong.joined(separator: " | "))
        let line = "Shall I pay 12 euros for example.com? There are no refunds.", ways = "Ready.\n\n**Needs you:** Shall I pay for example.com?\n\n- **Buy it:** 12 euros\n- **Not yet:** it stays free"
        let whole = GoalAsk.of(word: line, yes: "Pay 12 euros", reply: ways), other = GoalAsk.of(word: line, yes: "Pay 12 euros", reply: "**Needs you:** Shall I take example.org?\n- **Take it:** 9 euros\n- **No:** nothing")
        check("goal ask: the ways of the reply go before its yes, with one line where that says it all", whole.words == line && whole.more == nil && whole.answers.map(\.name) == ["Buy it", "Not yet"], "\(whole)")
        check("goal ask: ways never stand beside another question than their own", other.words == "Shall I take example.org?" && other.more == line && other.answers.map(\.name) == ["Take it", "No"], "\(other)")
        let bare = GoalAsk.of(word: "", yes: "Yes, all", reply: "Done so far.")
        check("goal ask: a yes to nothing is no button", bare.words == "The agent can't go on alone" && bare.answers.map(\.name) == ["Answer"], "\(bare)")
        let out = GoalAsk.of(with(Goal(text: "g", state: .blocked, word: "The account has to be signed in again", failures: 1)))
        check("goal ask: Continue stays where the app stopped it, not its agent", out?.answers == [GoalAsk.goOn] && GoalAsk.of(with(Goal(text: "g", state: .paused, word: "60 turns so far"))) == nil, "\(String(describing: out))")
        check("goal ask: agents are told to ask so, and what they are shown is read", AgentPrompts.goal.contains(AgentPrompts.needs) && Goals.tail.contains(AgentPrompts.needs)
              && Goals.read("Hi.\n<goal-status state=\"blocked\" yes=\"I've signed in\">Sign in to the host</goal-status>").said == Goals.Said(state: "blocked", word: "Sign in to the host", minutes: nil, yes: "I've signed in"), "")
        check("a dot inside a word ends no sentence", NextSteps.asksToGoOn("Ready. Shall I pay for example.com?") && !NextSteps.asksToGoOn("Shall I? No. Which one is it?"), "")
        check("goal: where it is, in words", GoalLine.stand(Goal(text: "g", turns: 2)) == "turn 3" && GoalLine.stand(Goal(text: "g", state: .checking)) == "checking"
              && GoalLine.stand(Goal(text: "g", state: .waiting, nextAt: Date())).hasPrefix("goes on at "), "")
    }
}
