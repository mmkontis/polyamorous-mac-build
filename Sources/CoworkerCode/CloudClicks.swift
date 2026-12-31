import AppKit
import SwiftUI

/// `--cloud-click`: the button of Send to Cloud pressed in a real window, on a throwaway machine. One click on a chat that was cut off, it
/// goes on there from its conversation and is done; one more keeps it here; a right-click has the whole project.
@MainActor
enum CloudClicks {
    private static var bad = 0
    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { bad += 1 }
        print((ok ? "PASS  click: " : "FAIL  click: ") + name + (detail.isEmpty ? "" : ": " + detail.replacingOccurrences(of: "\n", with: " | ")))
    }
    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    @discardableResult private static func until(_ s: Double, _ ok: () -> Bool) async -> Int {
        let t = Date()
        while !ok(), Date().timeIntervalSince(t) < s { await rest(0.05) }
        return Int(Date().timeIntervalSince(t))
    }
    /// A press at a point counted from the window's top-left corner, up to three times: whoever uses the Mac can come between.
    private static func press(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat, right: Bool = false, _ done: () -> Bool) async -> Bool {
        let p = NSPoint(x: x, y: (w.contentView?.bounds.height ?? 0) - y)
        for _ in 0..<3 where !done() {
            for (n, t) in (right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]).enumerated() {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                              context: nil, eventNumber: n, clickCount: 1, pressure: n == 0 ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
                await rest(0.06)
            }
            await until(1.5, done)
        }
        return done()
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            await go()
            print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
            await rest(0.5)
            exit(bad == 0 ? 0 : 1)
        }
    }

    private static func go() async {
        await rest(1.2)
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.width > 600 }) else { check("a window", false); return }
        guard let (url, key) = CloudTests.agentsKey() else { check("the key", false); return }
        let remote = CloudRemote(base: url, key: key, machine: "cc-click-test-" + String(UUID().uuidString.prefix(6)).lowercased(), owner: "coworker-code-" + NSUserName())
        let cloud = CloudHandoff.shared, m = AppModel.shared, fm = FileManager.default
        cloud.remoteOverride = remote
        let dir = fm.temporaryDirectory.appendingPathComponent("cc-click-" + String(UUID().uuidString.prefix(6))).path
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let repo = Git.realPath(dir)
        defer { try? fm.removeItem(atPath: repo) }
        _ = await CloudTests.sh("git init -q -b main && git config user.email t@t && git config user.name t && echo open > draft.txt && git add . && git commit -qm init", in: repo)
        await m.accounts.refresh()
        await m.usage.refreshAll()
        let project = m.workspaces.add(repo), s = m.sessions.create(provider: .claude, cwd: repo, title: "Clicked")
        s.config.model = "haiku"
        s.persistent = false
        (m.showSidebar, m.showRail, m.showDock, m.railPage, m.projectFocus) = (true, true, false, .chats, nil)
        m.selection = .session(s.id)
        w.setContentSize(NSSize(width: 1240, height: 800))
        // Cut off in the middle of its first command, as when the app closes.
        await m.sessions.send(s, "Do these steps in order. 1) Run this shell command with your Bash tool, in the foreground: python3 -c \"import time; time.sleep(15); print('slept')\" 2) Run this shell command: uname -s > clicked.txt 3) Reply with exactly CLICKED.")
        await until(90) { s.items.contains { $0.kind == .tool && ($0.toolInput ?? "").contains("time.sleep(") && $0.status == "running" } }
        await rest(1)
        m.sessions.retireEngine(s, hard: true)
        s.state = .idle
        s.wasInterrupted = true
        m.showDock = false
        await rest(1)
        let x: CGFloat = 1240 - 81, y: CGFloat = 14
        check("the chat stands still, and its button is there", !s.state.busy && cloud.place(s) == .mac, "\(s.items.filter { $0.kind == .tool }.count) commands so far")
        let t0 = Date()
        let took = await press(w, x, y) { cloud.place(s) != .mac }
        check("one click on the button is taken, and nothing is asked", took && !s.items.contains(where: \.blocks) && w.attachedSheet == nil && NSApp.modalWindow == nil, "\(cloud.place(s).map { "\($0)" } ?? "-")")
        await until(3600) { cloud.records[s.id] != nil || !cloud.goesNext(s) }
        check("it is at work there", cloud.records[s.id] != nil && cloud.place(s) == .cloud, "\(Int(Date().timeIntervalSince(t0))) s after the click")
        await until(240) { !cloud.inCloud(s) && !s.state.busy }
        let made = await CloudTests.sh("cat clicked.txt", in: repo).out.trimmed
        check("it did from its conversation what was cut off, and the file is here", made == "Linux", "\(Int(Date().timeIntervalSince(t0))) s; \(made)")
        check("nothing was written into the chat as yours", s.items.filter { $0.kind == .user }.count == 1, "\(s.items.filter { $0.kind == .user }.count)")
        // Its next message would go there too, until one more click.
        await rest(0.5)
        check("it stays there for its next message", cloud.place(s) == .next, "\(cloud.place(s).map { "\($0)" } ?? "-")")
        func menu() -> NSWindow? { NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible } }
        check("a second click only opens its menu", await press(w, x, y) { menu() != nil } && cloud.place(s) == .next)
        menu()?.close()
        cloud.recall(s)
        await rest(0.4)
        // The whole project, from the right-click menu's second row.
        let open = await press(w, x, y, right: true) { FloatingMenu.shared.visible }
        await rest(0.4)
        // A menu never takes the keyboard, and in an app that isn't in front SwiftUI leaves a press in it alone: what its row does, then.
        var rows: [String] = []
        for case .item(let title, _, _, _, let act) in CloudButton.menu(s) {
            rows.append(title)
            if title == "Send All Chats to Cloud" { act() }
        }
        await until(1.5) { cloud.nexts.contains(project.id) }
        check("a right-click opens the menu with Send All Chats to Cloud, which takes the project", open && rows == ["Send to Cloud", "Send All Chats to Cloud"] && cloud.goesNext(s), "menu \(open), rows \(rows)")
        FloatingMenu.shared.hide()
        cloud.keepHere(project)
        s.engine?.stop()
        m.sessions.delete(s)
        m.workspaces.remove(project.id)
        check("the throwaway machine is deleted", await remote.delete())
    }
}
