import AppKit
import SwiftUI

/// Checks for ⇧ twice (ShiftKey.swift): --units for the taps and the levels, `WINDOW_ONLY=shift` with --window-test for the keys pressed in
/// a real window. SHIFT_PICTURES=<folder> keeps pictures of the panel.
@MainActor
enum ShiftKeyTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        typealias Flags = NSEvent.ModifierFlags
        /// What each change of the keys held answers: 1, 2 or nothing.
        func run(_ steps: [(Flags, Double)], spoilAt: Int? = nil) -> String {
            var t = ShiftTaps(), out = ""
            for (n, s) in steps.enumerated() {
                if n == spoilAt { t.spoil() }
                if let tap = t.flags(s.0, at: 100 + s.1) { out += tap == .one ? "1" : "2" }
            }
            return out
        }
        let quick: [(Flags, Double)] = [(.shift, 0), ([], 0.08), (.shift, 0.2), ([], 0.28)]
        check("shift: two quick taps are a double one, a third begins again", run(quick) == "12" && run(quick + [(.shift, 0.4), ([], 0.45)]) == "121", run(quick))
        check("shift: two slow ones are two", run([(.shift, 0), ([], 0.08), (.shift, 0.6), ([], 0.7)]) == "11", "")
        check("shift: held for long is no tap", run([(.shift, 0), ([], 0.5), (.shift, 0.6), ([], 0.7)]) == "1", "")
        check("shift: a letter or a click with it, or between two, is no double tap", run(quick, spoilAt: 1) == "1" && run(quick, spoilAt: 2) == "11" && run(quick, spoilAt: 3) == "1", "\(run(quick, spoilAt: 1)) \(run(quick, spoilAt: 2)) \(run(quick, spoilAt: 3))")
        check("shift: with another key held it is none", run([(.command, 0), ([.command, .shift], 0.05), (.command, 0.1), ([], 0.15)]) == "" && run([(.shift, 0), ([.shift, .option], 0.05), (.shift, 0.1), ([], 0.15)]) == "", "")
        check("shift: both ⇧ at once are none", run([(.shift, 0), (.shift, 0.04), (.shift, 0.08), ([], 0.1)]) == "", "")
        check("shift: Caps Lock doesn't matter", run([([.shift, .capsLock], 0), (.capsLock, 0.08), ([.shift, .capsLock], 0.2), (.capsLock, 0.28)]) == "12", "")

        let store = AppModel.shared.sessions
        for (p, all) in [(Provider.claude, ["low", "medium", "high", "xhigh", "max", "low"]), (.codex, ["low", "medium", "high", "xhigh", "max", "low"]), (.antigravity, ["low", "medium", "high", "xhigh", "low"])] {
            for on in [true, false] {
                let s = store.create(provider: p, cwd: "/tmp", title: "Levels")
                (s.config.effort, s.persistent) = ("", on)
                let got = all.map { _ in Persistent.next(s); return s.config.effort }
                check("shift: \(p.short)'s levels go round, Persistent stays \(on ? "on" : "off")", got == all && s.persistent == on && s.goal == nil && s.items.isEmpty, "\(got) \(String(describing: s.persistent))")
                store.delete(s)
            }
        }
        let c = store.create(provider: .claude, cwd: "/tmp", title: "Arrows")
        (c.config.effort, c.persistent) = ("high", true)
        let went = [1, 1, 1, -1, -1, -1, -1, -1].map { by in Persistent.step(c, by: by); return c.config.effort }
        c.config.effort = ""; Persistent.step(c, by: 1)
        check("arrows: a level up or down as far as they go, from Auto to Low, Persistent stays", went == ["xhigh", "max", "max", "xhigh", "high", "medium", "low", "low"] && c.config.effort == "low" && c.persistent == true, "\(went) \(c.config.effort)")
        store.delete(c)
        let list = ModelRows.shown(account: "", clis: Provider.allCases), last = list[list.count - 1]
        check("arrows: ↑ and ↓ go through the rows of the panel, as far as they go", list.first?.id == ModelCatalog.opus && last.provider == .antigravity
              && ModelRows.step(list, from: .claude, ModelCatalog.opus, by: 1)?.id == list[1].id && ModelRows.step(list, from: .claude, ModelCatalog.opus, by: -1)?.id == ModelCatalog.opus
              && ModelRows.step(list, from: last.provider, last.id, by: 1) == last && ModelRows.step(list, from: .claude, ModelCatalog.fable, by: 1)?.provider == .codex
              && ModelRows.step(list, from: .antigravity, "gemini-4-hydrogen", by: 1)?.id == "gemini-4-neon"
              && ModelRows.shown(account: "", clis: [.claude]).allSatisfy { $0.provider == .claude }, list.map(\.id).joined(separator: " "))
        check("shift: the gap between a box and a word", ShiftKey.away(NSRect(x: 0, y: 0, width: 10, height: 10), NSRect(x: 13, y: 14, width: 5, height: 5)) == 5 && ShiftKey.away(NSRect(x: 0, y: 0, width: 10, height: 10), NSRect(x: 5, y: 5, width: 50, height: 5)) == 0, "")
    }

    // MARK: - in a window

    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func views<T: NSView>(_ v: NSView, _: T.Type) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap { views($0, T.self) } }
    private static func panel() -> NSWindow? { NSApp.windows.first { String(describing: Swift.type(of: $0)).contains("Popover") && $0.isVisible } }

    /// As the keyboard sends them, through the app: to the panel when that has the keyboard.
    private static func send(_ w: NSWindow, _ t: NSEvent.EventType, _ mods: NSEvent.ModifierFlags, _ code: UInt16, _ c: String = "", at: TimeInterval? = nil) {
        let to = panel().flatMap { $0.isKeyWindow ? $0 : nil } ?? w
        if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: mods, timestamp: at ?? ProcessInfo.processInfo.systemUptime, windowNumber: to.windowNumber, context: nil,
                                    characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
    }
    private static func tap(_ w: NSWindow, _ code: UInt16 = 56) async {
        send(w, .flagsChanged, .shift, code); await rest(0.03)
        send(w, .flagsChanged, [], code); await rest(0.05)
    }
    private static func twice(_ w: NSWindow, _ code: UInt16 = 56) async { await tap(w, code); await tap(w, code); await rest(0.7) }
    private static func key(_ w: NSWindow, _ c: String, _ code: UInt16 = 0, _ mods: NSEvent.ModifierFlags = []) async {
        send(w, .keyDown, mods, code, c); send(w, .keyUp, mods, code, c); await rest(0.1)
    }

    /// From the first Claude row to the first GPT row, leaving the panel up for a picture or a key.
    static func previewGPT(_ w: NSWindow) async {
        await twice(w)
        for _ in ModelCatalog.claudeMain {
            await key(w, "\u{F701}", 125, [.function, .numericPad])
        }
    }

    static func draftModel(_ w: NSWindow, _ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, start = StartOn.shared, kept = start.picked
        let snaps = m.usage.snapshots, history = m.usage.history, old = LookDemo.accounts()
        defer {
            m.selection = .session(LookDemo.calendar.id)
            start.set(kept)
            m.accounts.restoreForTests(old)
            m.usage.setForTests(snaps, history)
        }
        start.set(.usual(.claude))
        m.newSession(workspace: LookDemo.harbor)
        guard let draft = m.selectedSession else { return check("model: draft", false, "") }
        await rest(0.7)
        await previewGPT(w)
        let preview = panel() != nil && draft.provider == .claude && start.now == .usual(.claude)
        await key(w, "\u{1B}", 53); await rest(0.4)
        check("model: leaving a GPT preview with Escape keeps the draft on Opus", preview && panel() == nil && StartPick(of: draft) == .usual(.claude), "\(StartPick(of: draft))")
        await previewGPT(w)
        let first = ModelRows.shown(account: "", clis: [.codex]).first
        await key(w, "\r", 36)
        let pick = StartPick(of: draft)
        m.newSession(workspace: LookDemo.harbor)
        check("model: Return takes GPT and the very next chat uses it too", pick.provider == .codex && pick.model == first?.id
              && pick.effort == "xhigh" && start.now == pick && m.selectedSession.map { StartPick(of: $0) } == pick, "\(pick) \(start.now)")
    }

    static func window(_ w: NSWindow, _ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, s = LookDemo.calendar!, was = (s.config, s.persistent, s.state, s.engineId)
        let dir = ProcessInfo.processInfo.environment["SHIFT_PICTURES"]
        defer { (s.config, s.persistent, s.state, s.engineId) = was; DockHomeAsk.kept = [:]; DraftStore.shared.set(s.id, text: "", quotes: [], images: []) }
        (m.showDock, m.dockTabs, m.selection) = (false, [], .session(s.id))
        (s.config.model, s.config.effort, s.persistent) = (ModelCatalog.opus, "high", true)
        await rest(1)
        func boxes() -> [NSTextView] { views(w.contentView!, NSTextView.self).filter { $0.isEditable && !$0.isFieldEditor } }
        guard let v = boxes().first else { return check("shift: the message box is there", false, "") }
        func into(_ v: NSTextView) { w.makeKey(); w.makeFirstResponder(v); v.setSelectedRange(NSRange(location: (v.string as NSString).length, length: 0)) }
        into(v)
        let rows = s.items.count

        await tap(w); await rest(0.7)
        check("shift: one tap opens nothing", panel() == nil && s.config.effort == "high", "")
        send(w, .flagsChanged, .shift, 56); await key(w, "A", 0, .shift); send(w, .flagsChanged, [], 56)
        send(w, .flagsChanged, .shift, 56); await key(w, "B", 11, .shift); send(w, .flagsChanged, [], 56); await rest(0.5)
        check("shift: capitals open nothing and are typed", panel() == nil && v.string == "AB", v.string.debugDescription)

        await twice(w)
        check("shift: two taps open the panel with the level as it was", panel() != nil && s.config.effort == "high", "\(s.config.effort)")
        picture(w, dir, "shift-open")
        var got: [String] = []
        for n in 0..<5 {
            await tap(w, n % 2 == 0 ? 56 : 60); await rest(0.7)     // longer than between the two of a double one
            got.append(s.config.effort)
            if n == 1 { await rest(0.4); picture(w, dir, "shift-max") }
        }
        check("shift: each one more is the next level, from Max to Low, with either ⇧", got == ["xhigh", "max", "low", "medium", "high"], "\(got)")
        check("shift: the panel stays, and so does Persistent", panel() != nil && s.persistent == true && s.items.count == rows, "\(String(describing: s.persistent)) \(s.items.count - rows)")
        // ⇧ twice again shuts it, and the first of the two is no level.
        await twice(w)
        check("shift: two taps more shut it, with the level it had", panel() == nil && s.config.effort == "high" && s.persistent == true && s.items.count == rows && v.string == "AB", "\(panel() != nil) \(s.config.effort)")
        // All the levels there were from the first ⇧ on, looked at the whole time.
        func levels(_ gap: Double) async -> [String] {
            var seen = [s.config.effort]
            func look(_ t: Double) async { let end = Date().addingTimeInterval(t); while Date() < end { await rest(0.01); if seen.last != s.config.effort { seen.append(s.config.effort) } } }
            for n in 0..<2 { send(w, .flagsChanged, .shift, 56); await look(0.06); send(w, .flagsChanged, [], 56); if n == 0 { await look(gap) } }
            await look(0.8)
            return seen
        }
        for gap in [0.04, 0.1, 0.16] {
            await twice(w); let there = panel() != nil, seen = await levels(gap)
            check("shift: the level never moves while two taps \(gap) s apart shut it", there && panel() == nil && seen == ["high"], "\(there) \(panel() != nil) \(seen)")
        }
        // Further apart than the wait: the level has moved by then, and goes back. The keys say when they were pressed, whatever this Mac is busy with.
        await twice(w); let t = ProcessInfo.processInfo.systemUptime
        send(w, .flagsChanged, .shift, 56, at: t); send(w, .flagsChanged, [], 56, at: t + 0.05); await rest(0.7); let moved = s.config.effort
        send(w, .flagsChanged, .shift, 56, at: t + 0.4); send(w, .flagsChanged, [], 56, at: t + 0.45); await rest(0.7)
        check("shift: two slow ones shut it as well, with the level it had", moved == "xhigh" && panel() == nil && s.config.effort == "high", "\(moved) \(panel() != nil) \(s.config.effort)")
        await twice(w); await tap(w); await key(w, "\r", 36); await rest(0.6)
        check("shift: ⇧ and Return at once take the next level", panel() == nil && s.config.effort == "xhigh", s.config.effort)
        s.config.effort = "medium"; await twice(w); await tap(w); await key(w, "\u{F703}", 124, [.function, .numericPad]); await rest(0.7)
        check("shift: ⇧ and → at once are two levels", panel() != nil && s.config.effort == "xhigh", s.config.effort)
        await twice(w); s.config.effort = "high"
        await key(w, "x", 7); await rest(0.2)
        check("shift: and the next letter is in the box", v.string == "ABx" && w.firstResponder === v, v.string.debugDescription)
        v.deleteBackward(nil); await rest(0.2)
        await twice(w); let again = panel() != nil
        await twice(w, 60)
        check("shift: open and shut once more, with the other ⇧", again && panel() == nil && s.config.effort == "high", "\(again) \(panel() != nil) \(s.config.effort)")
        await twice(w); await tap(w); await rest(0.7); let on = s.config.effort
        await twice(w)
        check("shift: a level chosen in it stays when it shuts", on == "xhigh" && panel() == nil && s.config.effort == "xhigh", "\(on) \(s.config.effort)")
        s.config.effort = ""; await twice(w); await twice(w)
        check("shift: Auto stays Auto", panel() == nil && s.config.effort == "", s.config.effort)
        s.config.effort = "high"; await twice(w)
        await key(w, "\u{F701}", 125, [.function, .numericPad]); await twice(w)
        check("shift: a model marked with the arrows is taken, as with Return", panel() == nil && s.config.model == ModelCatalog.claudeMain[1].id && s.config.effort == "high", "\(s.config.model) \(s.config.effort)")
        s.config.model = ModelCatalog.opus; s.config.effort = "low"; await twice(w)

        // The arrows: a level left or right, a model up or down, taken when the panel shuts.
        func arrow(_ a: ShiftKey.Arrow, _ mods: NSEvent.ModifierFlags = []) async { await key(w, "\u{F700}", a.rawValue, mods.union([.function, .numericPad])) }
        await arrow(.left); let low = s.config.effort
        await arrow(.right); await arrow(.right); let high = s.config.effort
        check("shift: ← and → are a level down and up, and Low is the end", low == "low" && high == "high" && panel() != nil && s.persistent == true, "\(low) \(high)")
        for _ in 0..<4 { await arrow(.right) }
        check("shift: → stops at Max", s.config.effort == "max", s.config.effort)
        for _ in 0..<4 { await arrow(.left) }
        await arrow(.down); await rest(0.3)
        picture(w, dir, "shift-model")
        check("shift: ↓ marks the next model, and the chat keeps its own while the panel is open", panel() != nil && s.config.model == ModelCatalog.opus, s.config.model)
        await key(w, "\u{1B}", 53); await rest(0.6)
        check("shift: Esc leaves the model as it was", panel() == nil && s.config.model == ModelCatalog.opus, s.config.model)
        await twice(w); await arrow(.up); await arrow(.down); await arrow(.down); await arrow(.up)
        await key(w, "\r", 36); await rest(0.6)
        check("shift: ↑ and ↓ and Return take the model, at the same level", panel() == nil && s.config.model == ModelCatalog.claudeMain[1].id && s.provider == .claude && s.config.effort == "low" && s.items.count == rows, "\(s.config.model) \(s.config.effort) \(s.items.count - rows)")
        s.config.model = ModelCatalog.opus
        await twice(w)

        await key(w, "c", 8); await rest(0.6)
        check("shift: typing shuts it, and the letter is in the box", panel() == nil && v.string == "ABc" && w.firstResponder === v, "\(panel() != nil) \(v.string.debugDescription)")
        await key(w, "d", 2)
        check("shift: and so is the next one", v.string == "ABcd", v.string.debugDescription)

        s.state = .running; await rest(0.3)
        await twice(w); let open1 = panel() != nil
        await key(w, "\u{1B}", 53); await rest(0.6)
        check("shift: Esc shuts it and doesn't stop the turn", open1 && panel() == nil && s.state == .running, "\(open1) \(s.state)")
        s.state = was.2; await rest(0.3)
        await twice(w); let open2 = panel() != nil
        await key(w, "\r", 36); await rest(0.6)
        check("shift: Return shuts it and sends nothing", open2 && panel() == nil && v.string == "ABcd" && s.items.count == rows, "\(open2) \(v.string.debugDescription)")

        // Not Persistent: the knob moves.
        s.persistent = false; await rest(0.2)
        await twice(w); await tap(w); await rest(0.7)
        check("shift: a chat that answers once goes on doing so", s.config.effort == "medium" && s.persistent == false, "\(s.config.effort)")
        picture(w, dir, "shift-once")
        await key(w, "\u{1B}", 53); await rest(0.6)
        s.persistent = true

        // Opened with the keys of old: ⇧ goes on there too.
        // As the keyboard says it: with ⌘ held `characters` is the small letter.
        func old() async {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: "m", charactersIgnoringModifiers: "M", isARepeat: false, keyCode: 46) { _ = w.performKeyEquivalent(with: e) }
            await rest(0.7)
        }
        await old()
        let open3 = panel() != nil
        s.config.effort = "medium"
        await tap(w); await rest(0.7)
        check("shift: in the panel ⇧⌘M opens, ⇧ is the next level too", open3 && s.config.effort == "high", "\(open3) \(s.config.effort)")
        await old()
        check("shift: and ⇧⌘M shuts it again", panel() == nil, "")
        await old(); let open4 = panel() != nil
        await twice(w)
        check("shift: so does ⇧ twice", open4 && panel() == nil && s.config.effort == "high", "\(open4) \(s.config.effort)")

        // The panel has the keyboard, as it may after a click in it: what you type is for the box all the same.
        into(v); await twice(w)
        if let p = panel(), let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.windowNumber, context: nil,
                                                     characters: "ε", charactersIgnoringModifiers: "ε", isARepeat: false, keyCode: 14) {
            NSApp.sendEvent(e); await rest(0.6)
            check("shift: a letter typed with the keyboard in the panel lands in the box, a Greek one too", panel() == nil && v.string == "ABcdε", v.string.debugDescription)
        } else { check("shift: the panel opens once more", false, "") }
        s.config.effort = "high"

        // Beside the page: the box with the keyboard is the one it is for.
        s.engineId = s.engineId ?? "demo-shift"
        UserDefaults.standard.set(400.0, forKey: "dockWidth")
        func right(_ v: NSTextView) -> Bool { v.convert(v.bounds, to: nil).minX > w.contentView!.bounds.width - 420 }
        m.showDock = true; m.openDock(.empty); await rest(1)
        if let q = boxes().first(where: right) {
            into(q); await rest(0.2)
            await twice(w); let there = panel() != nil
            await tap(w); await rest(0.7)
            await key(w, "\u{F701}", 125, [.function, .numericPad]); await key(w, "\u{F702}", 123, [.function, .numericPad]); await rest(0.2)
            check("shift: there the arrows are the question's too", DockHomeAsk.kept[s.id]?.pick?.model == ModelCatalog.claudeMain[1].id && DockHomeAsk.kept[s.id]?.pick?.effort == "high" && s.config.model == ModelCatalog.opus, "\(DockHomeAsk.kept[s.id]?.pick?.model ?? "nil")")
            await key(w, "\u{F700}", 126, [.function, .numericPad]); await key(w, "\u{F703}", 124, [.function, .numericPad]); await rest(0.2)
            check("shift: in the side panel's New tab it is the question's level, the chat keeps its own", there && DockHomeAsk.kept[s.id]?.pick?.effort == "xhigh" && s.config.effort == "high", "\(there) \(DockHomeAsk.kept[s.id]?.pick?.effort ?? "nil") \(s.config.effort)")
            await twice(w)
            check("shift: and there too two more shut it, with the level it had", panel() == nil && DockHomeAsk.kept[s.id]?.pick?.effort == "xhigh", DockHomeAsk.kept[s.id]?.pick?.effort ?? "nil")
        } else { check("shift: the New tab has its box", false, "") }
        let aside = m.sessions.create(provider: .claude, cwd: s.cwd, parent: s, kind: .sub, title: "btw: Which hour")
        (aside.side, aside.engineId, aside.config.effort) = (true, "demo-shift-side", "low")
        m.openSide(aside); await rest(1)
        if let q = boxes().first(where: right) {
            into(q); await rest(0.2)
            await twice(w); await tap(w); await rest(0.7)
            check("shift: in a side chat it is the side chat's", panel() != nil && aside.config.effort == "medium" && s.config.effort == "high", "\(aside.config.effort) \(s.config.effort)")
            await key(w, "\u{1B}", 53); await rest(0.6)
            s.config.effort = "high"
            into(boxes().first { !right($0) } ?? v); await rest(0.2)
            await twice(w); await tap(w); await rest(0.7)
            check("shift: and back in the page's box the page's", aside.config.effort == "medium" && s.config.effort == "xhigh", "\(aside.config.effort) \(s.config.effort)")
            await key(w, "\u{1B}", 53); await rest(0.6)
        } else { check("shift: the side chat has its box", false, "") }
        (m.showDock, m.dockTabs) = (false, [])
        m.sessions.delete(aside)
        // A page without a box.
        m.selection = .accounts; await rest(0.6)
        await twice(w)
        check("shift: on a page without a message box nothing opens", panel() == nil, "")
        m.selection = .session(s.id); await rest(0.6)
    }

    private static func picture(_ w: NSWindow, _ dir: String?, _ name: String) {
        guard let dir else { return }
        for (n, c) in [(name, w.contentView), (name + "-panel", panel()?.contentView)] {
            guard let c, let r = c.bitmapImageRepForCachingDisplay(in: c.bounds) else { continue }
            c.cacheDisplay(in: c.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(n + ".png"))
        }
    }
}
