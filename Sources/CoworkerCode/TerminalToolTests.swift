import AppKit

/// WINDOW_ONLY=keys exercises the stdio server, inbox, real login shell and the tab you can type in.
@MainActor
enum TerminalToolTests {
    static func call(_ s: AgentSession, _ tool: String, _ args: JSON = [:]) async -> TerminalTools.Reply {
        guard let server = JSONText.decode(CoworkerMCP.claudeConfig(session: s))?.d("mcpServers")?.d(CoworkerMCP.name),
              let exe = server.s("command"), let env = server["env"] as? [String: String] else { return .error("No server.") }
        let request = JSONText.encode(["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                       "params": ["name": tool, "arguments": args] as JSON] as JSON)
        let reply = await Shell.run("/bin/sh", ["-c", #"printf '%s\n' "$1" | "$2" "$3""#, "terminal", request, exe, CoworkerMCP.flag],
                                    env: ProcessInfo.processInfo.environment.merging(env) { $1 }, timeout: 35)
        guard let result = JSONText.decode(reply.out)?.d("result"), let text = (result["content"] as? [JSON])?.first?.s("text") else {
            return .error("No MCP reply. " + reply.err.clipped(150))
        }
        return .init(text: text, failed: result.b("isError") != false)
    }

    static func window(_ w: NSWindow, _ check: (String, Bool, String) -> Void) async {
        let m = AppModel.shared, store = TerminalStore.shared, previous = m.selection
        let s = LookDemo.calendar!, other = LookDemo.files!, saved = (s.config, other.config)
        m.selection = .session(s.id)
        s.config = SessionConfig()
        other.config = SessionConfig()
        defer {
            m.closeDockTab(.terminal)
            store.close(other.id.uuidString)
            m.forgetTerminal(other.id.uuidString)
            (s.config, other.config) = saved
            m.selection = previous
        }
        let none = await call(s, "terminal_read")
        check("terminal: reading a closed tab starts nothing", none.failed && store.currentView == nil, none.text)
        let ran = await call(s, "terminal_run", ["command": "shared=$((6*7)); echo answer-$shared; pwd"])
        guard let v = store.currentView, m.showDock, m.dockTab == .terminal, v.window === w else {
            check("terminal: MCP opens the chat's Terminal", false, ran.text)
            return
        }
        check("terminal: a command reaches the visible shell in the chat's directory",
              !ran.failed && ran.text.contains("answer-42") && ran.text.contains("Harbor") && v.output(lines: 20).contains("answer-42"), ran.text)
        let opened = await call(s, "terminal_open")
        check("terminal: open reuses the live view", store.currentView === v && opened.text.contains("answer-42"), opened.text)
        let background = await call(other, "terminal_run", ["command": "echo other-$((2*4))"])
        check("terminal: a different chat in the same folder has its own shell and leaves this one alone",
              !background.failed && background.text.contains("other-8") && !background.text.contains("answer-42")
              && store.currentView === v && m.selectedSession === s && !v.output(lines: 20).contains("other-8"), background.text)
        _ = await call(other, "terminal_run", ["command": "exit"])
        check("terminal: a background shell can exit without closing the front one",
              store.running(other.id.uuidString) == nil && store.currentView === v && m.dockTab == .terminal, "")
        let command = #"printf 'Name? '; read -r reply; echo "hello-$reply-$shared""#
        let ask = await call(s, "terminal_run", ["command": command])
        let blocked = await call(s, "terminal_run", ["command": "echo unexpected"])
        let answer = await call(s, "terminal_send", ["text": "sky"])
        check("terminal: ordinary interactive input goes to the running program, a new command cannot",
              !ask.failed && blocked.failed && !answer.failed && answer.text.contains("hello-sky-42"), [ask, blocked, answer].map(\.text).joined())
        let secret = #"sh -c 'stty -echo; printf "Password: "; read -r pass; stty echo; echo finished-$((40+2))'"#
        let hidden = await call(s, "terminal_run", ["command": secret])
        let refused = await call(s, "terminal_send", ["text": "skip"])
        check("terminal: a hidden prompt leaves typing to the user", hidden.text.contains(TerminalTools.privateInput) && refused.failed, hidden.text)
        guard v.terminalState == .hidden else { return }
        TerminalStore.show()
        try? await Task.sleep(for: .milliseconds(200))
        for (c, code) in [("q", UInt16(12)), ("x", 7), ("z", 6), ("q", 12), ("\r", 36)] {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                                        isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
        }
        let read = await call(s, "terminal_read", ["wait_ms": 600])
        check("terminal: user input unblocks the command and stays out of the MCP reply",
              !read.failed && read.text.contains("finished-42") && !read.text.contains("qxzq") && !v.editingLine, read.text)
        _ = await call(s, "terminal_run", ["command": "sleep 20"])
        let stop = await call(s, "terminal_send", ["key": "Ctrl+C"])
        check("terminal: Ctrl+C stops the foreground job and keeps the shell", !stop.failed && v.terminalState == .prompt, stop.text)
        let invalid = await call(s, "terminal_run", ["command": "echo x\recho y"])
        check("terminal: rejects embedded Return", invalid.failed, invalid.text)
        m.closeDockTab(.terminal)
        let no = await call(s, "terminal_send", ["text": "x"])
        check("terminal: a late reply cannot reach a new shell", no.failed && no.text.contains("closed") && store.currentView == nil, no.text)
        let reopened = await call(s, "terminal_run", ["command": "echo fresh-$((7*8))"])
        check("terminal: reopening starts a fresh shell by request", !reopened.failed && store.currentView !== v
              && reopened.text.contains("fresh-56") && !reopened.text.contains("finished-42"), reopened.text)
        _ = await call(s, "terminal_run", ["command": "exit"])
        check("terminal: exit also leaves the tab and the shell closed", store.currentView == nil && !m.dockTabs.contains(.terminal), "")
    }
}
