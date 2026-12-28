import AppKit
import SwiftUI

/// `--branch-test [DIR]`: the branch under the message box and its panel, with real clicks and keys on real throwaway
/// repositories: a project without Git, switching, a new branch, a new worktree, finding one by its name. Pictures go to DIR.
@MainActor
enum BranchClicks {
    private static var bad = 0
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { bad += 1 }
        print((ok ? "PASS  " : "FAIL  ") + name + (ok || detail.isEmpty ? "" : ": " + detail))
    }
    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func until(_ s: Double = 6, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while !ok(), Date() < end { await rest(0.05) }
        return ok()
    }

    @discardableResult private static func git(_ dir: String, _ args: String...) -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir, "-c", "user.email=t@t", "-c", "user.name=t"] + args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try? p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).trimmed
    }

    private static func toggle(_ v: NSView?) -> NSSegmentedControl? {
        guard let v else { return nil }
        if let s = v as? NSSegmentedControl { return s }
        for x in v.subviews { if let s = toggle(x) { return s } }
        return nil
    }
    private static func popover() -> NSWindow? { NSApp.windows.first { String(describing: Swift.type(of: $0)).contains("Popover") && $0.isVisible } }

    private static func click(_ w: NSWindow, _ p: NSPoint) async {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: p.x, y: (w.contentView?.bounds.height ?? 0) - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            await rest(0.06)
        }
        await rest(0.35)
    }

    private static let down = ("\u{F701}", UInt16(125)), up = ("\u{F700}", UInt16(126)), enter = ("\r", UInt16(36)), esc = ("\u{1B}", UInt16(53)), back = ("\u{7F}", UInt16(51))
    private static func press(_ k: (String, UInt16), _ times: Int = 1) async {
        for _ in 0..<times {
            guard let w = popover() else { return }
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: k.1 > 120 ? [.function, .numericPad] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: k.0, charactersIgnoringModifiers: k.0, isARepeat: false, keyCode: k.1) {
                    if t == .keyDown, w.performKeyEquivalent(with: e) { continue }
                    w.sendEvent(e)
                }
            }
            await rest(0.12)
        }
    }
    private static func type(_ s: String) async { for c in s { await press((String(c), 0)) } }

    static func run(dir: String?) {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            LookShots.offline = true
            // Never longer than this, whatever stands still.
            DispatchQueue.main.asyncAfter(deadline: .now() + 85) { print("FAIL  over 85 seconds"); exit(1) }
            await rest(1.2)
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { print("no window"); exit(1) }
            LookDemo.make()
            UnderLine.madeUp = true
            let m = AppModel.shared, fm = FileManager.default, look = Look.shared
            // Every test run shares these settings: they go back at the end.
            let kept = (look.divide, look.files, look.bar, look.behind, look.projectColor)
            look.reset()
            (m.showSidebar, m.showRail, m.showDock, m.railPage, m.projectFocus) = (true, true, true, .chats, nil)
            UserDefaults.standard.set(400.0, forKey: "dockWidth")
            w.setContentSize(NSSize(width: 1240, height: 800))
            let list = RailView.shownWidth + CGFloat(UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? RailView.panelWidth)

            @MainActor func chat(_ path: String, _ project: String) -> AgentSession {
                let w = m.workspaces.add(path, name: project), s = m.sessions.create(provider: .claude, cwd: w.path, accountId: "", title: "Kites")
                s.items = [TItem(kind: .user, text: "Draw the kites."), TItem(kind: .assistant, text: "They fly."), TItem(kind: .result)]
                s.engineId = "demo-" + s.id.uuidString
                m.selection = .session(s.id)
                return s
            }
            @MainActor func picture(_ name: String) { if let dir { LookShots.both(w, "\(dir)/clicks-\(name).png") } }
            /// The branch's word: after the folder's, on the line at the page's foot (the side panel is open, so the page is narrow
            /// and its column begins 20 after the list).
            @MainActor func branch(_ s: AgentSession) async {
                if popover() != nil { popover()?.close(); await rest(0.4) }
                m.showDock = true                       // each chat keeps its own
                await rest(0.6)
                // A new chat's box stands in the middle of the page, its line under it.
                let at = NewChat.inMiddle(s) ? NewChat.place(page: 800, question: 40, box: NewChat.empty, below: 0).box + NewChat.empty + 16 : 800 - 6 - UnderLine.height / 2
                let folder = UnderFit.wide(m.workspaces.workspace(for: s.cwd)?.name ?? (s.cwd as NSString).lastPathComponent)
                await click(w, NSPoint(x: list + 20 + UnderLine.edge + FootWord.pad * 2 + FootWord.sign + FootWord.gap + folder + FootWord.pad + 8, y: at))
                guard await until(2, { popover() != nil }) else { picture("missed"); print("FAIL  a click on the branch opens nothing (\(s.cwd))"); exit(1) }
                await rest(0.4)
            }
            @MainActor func on(_ dir: String) -> String { git(dir, "symbolic-ref", "--short", "-q", "HEAD") }
            if let dir { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            NSApp.appearance = NSAppearance(named: .darkAqua)

            // A project without Git.
            let recipes = LookDemo.root.appendingPathComponent("Recipes").path
            try? fm.createDirectory(atPath: recipes, withIntermediateDirectories: true)
            // The chat works in a folder inside it: Git is the whole project's.
            let cook = chat(recipes, "Recipes")
            try? fm.createDirectory(atPath: recipes + "/soups", withIntermediateDirectories: true)
            cook.cwd = recipes + "/soups"
            await branch(cook)
            check("no Git: its place under the message box says so, and a click tells what it means", popover() != nil)
            picture("no-git")
            if let p = popover() { await click(p, NSPoint(x: 14 + 40, y: (p.contentView?.bounds.height ?? 0) - 36)) }
            let made = await until { fm.fileExists(atPath: recipes + "/.git") }
            check("no Git: Set Up Git does it, for the project and not for the folder inside it", made && !fm.fileExists(atPath: recipes + "/soups/.git"))
            await rest(0.6)
            picture("first")

            // A small repository: main and one more branch. Read with the arrows and Return.
            let kites = LookDemo.root.appendingPathComponent("Kites").path
            try? fm.createDirectory(atPath: kites, withIntermediateDirectories: true)
            git(kites, "init", "-q", "-b", "main")
            try? ".claude/worktrees/\n".write(toFile: kites + "/.gitignore", atomically: true, encoding: .utf8)     // so its copies stay in here
            git(kites, "add", "."); git(kites, "commit", "-q", "-m", "one"); git(kites, "branch", "claude/longer-tails")
            let s = chat(kites, "Kites")
            await branch(s); picture("small")
            await press(down, 2); await press(enter)
            let switched = await until { on(kites) == "claude/longer-tails" }
            check("the arrows and Return switch the folder to a branch", switched, on(kites))
            let shut = await until(2) { popover() == nil }
            check("and the panel closes", shut)

            await branch(s)
            let (tall, low) = (popover()?.frame.height ?? 0, popover()?.frame.minY ?? 0)
            await press(up); await press(enter); await rest(0.3)
            await type("main"); await press(enter); await rest(0.4); picture("taken")
            check("a name that is taken: it says so and stays", popover() != nil && on(kites) == "claude/longer-tails", on(kites))
            await press(back, 4); await type("red kite"); picture("name")
            check("the panel is as high as what is in it, and stays at the branch's word", popover().map { $0.frame.height > tall + 20 && abs($0.frame.minY - low) < 1 } == true, "\(tall) \(low) \(String(describing: popover()?.frame))")
            // Create, with the mouse. The window's height has the popover's arrow in it (13).
            if let p = popover() { await click(p, NSPoint(x: 300 - 8 - 2 - 30, y: (p.contentView?.bounds.height ?? 0) - 13 - 8 - 2 - 12)) }
            let named = await until { on(kites) == "red-kite" }
            check("New… asks for its name, and a click on Create makes a branch", named, on(kites))

            // With changes here, a branch opens in a folder of its own, and the chat that has begun stays.
            try? "node_modules/\n.claude/worktrees/\n".write(toFile: kites + "/.gitignore", atomically: true, encoding: .utf8)
            await branch(s)
            await press(down, 2); await press(enter); await rest(0.4); picture("apart")
            check("changes that are not committed: it offers a folder of its own, and switches nothing", popover() != nil && on(kites) == "red-kite", on(kites))
            s.config.agents = true
            await press(enter)
            let tree = kites + "/.claude/worktrees/main"
            let apart = await until { on(tree) == "main" }
            check("and makes it", apart, git(kites, "worktree", "list"))
            let moved = await until { m.selectedSession.map { $0.id != s.id && $0.cwd.hasSuffix("/.claude/worktrees/main") } == true }
            check("a new chat is open there, the old one stays where it was", moved && s.cwd == (kites as NSString).standardizingPath, "\(moved) \(s.cwd) \(m.selectedSession?.cwd ?? "none")")
            check("and it works with Agents as this one does", m.selectedSession.map { $0.id != s.id && $0.config.agents == true } == true)
            s.config.agents = nil
            check("a worktree is listed under its project", m.selectedSession.flatMap { m.workspaces.workspace(for: $0.cwd)?.name } == "Kites")

            // Many: found by typing. A chat that has not begun goes there itself.
            for i in 1...9 { git(kites, "branch", "codex/kite-\(i)") }
            git(kites, "worktree", "add", "-q", "--detach", LookDemo.root.appendingPathComponent("wind-tests").path)
            guard let new = m.selectedSession else { print("no chat"); exit(1) }
            // Show all is under where it is, the two worktrees and the three newest branches.
            await branch(new)
            let short = popover()?.frame ?? .zero
            if let p = popover() { await click(p, NSPoint(x: 80, y: 8 + 30 + 6 + BranchPanel.row * 6 + 14)) }
            await rest(0.3); picture("all")
            check("a click on Show all shows the rest, and the panel stays at its word", popover().map { $0.frame.height > short.height + 60 && abs($0.frame.minY - short.minY) < 1 } == true, "\(short) \(String(describing: popover()?.frame))")
            await press(esc)
            let gone = await until(3) { popover() == nil }
            check("Esc closes the list", gone)
            await branch(new); picture("many")
            let foot = popover()?.frame.minY ?? 0, high = popover()?.frame.height ?? 0
            await type("tests wind"); await rest(0.4); picture("find")
            check("while you type it keeps its height and its place", popover().map { abs($0.frame.minY - foot) < 1 && abs($0.frame.height - high) < 1 } == true, "\(foot) \(high) \(String(describing: popover()?.frame))")
            await press(enter)
            let went = await until { new.cwd.hasSuffix("/wind-tests") }
            check("typing finds a worktree by its name in any order, the new chat goes there, and is still the project's", went && m.workspaces.workspace(for: new.cwd)?.name == "Kites", "\(new.cwd) \(m.workspaces.workspace(for: new.cwd)?.name ?? "none")")
            await branch(new); picture("off")
            let under = popover()?.frame.minY ?? 0
            await press(up, 1); await press(enter); await rest(0.6); picture("ask")
            check("a shorter panel stays at the branch's word", popover().map { abs($0.frame.minY - under) < 1 } == true, "\(under) \(String(describing: popover()?.frame))")
            await press(esc); await rest(0.6)
            check("Esc goes back to the list", popover().map { abs($0.frame.minY - under) < 1 && $0.frame.height > 300 } == true, "\(String(describing: popover()?.frame))")
            await type("calm day"); picture("new"); await press(enter); await rest(0.5); picture("new-branch")
            // Its two sides, with the mouse and with the arrows.
            guard let sides = toggle(popover()?.contentView), let p = popover() else { print("FAIL  New has no switch between branch and worktree"); exit(1) }
            let box = sides.convert(sides.bounds, to: nil), size = p.frame
            check("New… keeps what was typed and stands on Branch", sides.selectedSegment == 0 && !fm.fileExists(atPath: kites + "/.claude/worktrees/calm-day"), "\(sides.selectedSegment)")
            await click(p, NSPoint(x: box.minX + box.width * 0.75, y: (p.contentView?.bounds.height ?? 0) - box.midY))
            check("a click on Worktree switches it, and nothing moves", sides.selectedSegment == 1 && popover()?.frame == size, "\(sides.selectedSegment) \(size) \(String(describing: popover()?.frame))")
            picture("new-worktree")
            await press(up); let was = sides.selectedSegment; await press(down)
            check("so do the arrows", was == 0 && sides.selectedSegment == 1, "\(was) \(sides.selectedSegment)")
            await press(enter)
            let calm = await until { new.cwd.hasSuffix("/calm-day") && on(new.cwd) == "calm-day" }
            if !calm { picture("calm") }
            check("and Return makes the worktree", calm, "\(new.cwd) \(git(kites, "worktree", "list"))")

            // While a chat works in the folder nothing may switch it: New… stands on Worktree, and Branch says why not.
            m.selection = .session(s.id); await rest(0.4)
            s.state = .running; s.turnStart = Date()
            await branch(s); await press(up); await press(enter); await rest(0.4)
            let side = toggle(popover()?.contentView)
            check("while a chat works there New… stands on Worktree", side?.selectedSegment == 1, "\(side?.selectedSegment ?? -1)")
            await press(up); await type("no wind"); await press(enter); await rest(0.6); picture("busy")
            check("and Branch switches nothing", side?.selectedSegment == 0 && popover() != nil && on(kites) == "red-kite" && git(kites, "branch", "--list", "no-wind").isEmpty, on(kites))
            s.state = .idle

            (look.divide, look.files, look.bar, look.behind, look.projectColor) = kept
            print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
            exit(bad == 0 ? 0 : 1)
        }
    }
}
