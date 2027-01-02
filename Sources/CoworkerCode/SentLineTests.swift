import SwiftUI

/// Checks of the line under a message to another chat (SentLine.swift), and its pictures (--look-shots DIR agents, LOOK_ONLY=sent).
@MainActor
enum SentLineTests {
    static func unitChecks(_ check: (String, Bool, String) -> Void) {
        let model = AppModel.shared, store = model.sessions, picked = model.selection
        var made: [AgentSession] = []
        defer { model.selection = picked; for s in made where store.session(s.id) != nil { store.delete(s) } }
        func chat(_ title: String, under: AgentSession? = nil, kind: SessionKind = .fork) -> AgentSession {
            let s = under == nil ? store.create(provider: .claude, cwd: "/tmp", title: title) : store.create(provider: .claude, cwd: "/tmp", parent: under, kind: kind, title: title)
            made.append(s)
            return s
        }
        let main = chat("unit: Harbor release"), side = chat("btw: Is it slow?", under: main), other = chat("unit: Harbor mail")
        side.side = true
        // Empty it would be a draft, and nothing is sent to one.
        other.items = [TItem(kind: .user, text: "Write the mail")]
        func send(_ to: String, _ text: String, _ out: String, status: String = "done", tool: String = "mcp__coworker-code__send_message") -> TItem {
            AgentShots.call(nil, tool, ["id": to, "message": text], out: out, status: status)
        }
        let sent = "Sent to “unit: Harbor release”, which was free: it works on it now. The answer comes in that chat, not here."
        let new = send("main", "Go straight to the release.", sent + " Its id: \(main.id.uuidString).")

        var n = SentNotes.of([AgentShots.call(nil, "Bash"), new], in: side)
        check("sent line: names the main chat and what it was told", n == [SentNote(chat: main.id, title: "unit: Harbor release", main: true, text: "Go straight to the release.")] && n[0].lead == "Sent to main chat", "\(n)")
        n = SentNotes.of([send("main", "Go.", sent)], in: side)
        check("sent line: one from before the answer had the id finds it too", n.first?.chat == main.id, "\(n)")
        n = SentNotes.of([send("mail", "The key is new.", "It waits over the message box of “unit: Harbor mail” and goes in when the turn that runs there ends; nothing was interrupted.", tool: "coworker-code.send_message")], in: side)
        check("sent line: another chat by its title, and Codex's call", n.first?.chat == other.id && n.first?.lead == "Sent to", "\(n)")
        n = SentNotes.of([send(other.id.uuidString, "One.", "Sent. Call wait_for_session with its id for the answer."), new, send(other.id.uuidString, "Two\nlines.", "Sent.")], in: main)
        check("sent line: one line for each chat, with how many went there", n.map(\.count) == [2, 1] && n.first?.words == "2 messages · Two lines.", "\(n)")
        let off = [send("main", "Go.", "This chat wasn't asked on another one, so it has no main chat.", status: "failed"), send("main", "Go.", "", status: "running"),
                   AgentShots.call(nil, "mcp__coworker-code__get_session", ["id": "main", "message": "x"]), AgentShots.call(nil, "mcp__other__send_message", ["id": "main", "message": "x"])]
        check("sent line: none for one that was turned down, is on its way or went elsewhere", SentNotes.of(off, in: side).isEmpty, "")
        n = SentNotes.of([send(UUID().uuidString, "Go.", "Sent.")], in: main)
        check("sent line: a chat that was deleted can't be clicked", n.count == 1 && n[0].chat == nil && n[0].title == "a deleted chat", "\(n)")

        // What waits there says so until it goes in.
        other.upNext = [QueuedMessage(text: SubSessionBridge.fromChat + "x” (its agent wrote this):\n\nThe key is new.")]
        let waits = SentNotes.place("The key is new.", in: other)
        other.upNextPaused = true
        let held = SentNotes.place("The key is new.", in: other)
        (other.upNext, other.upNextPaused) = ([], false)
        check("sent line: says while it waits there", waits == .waits && held == .held && SentNotes.place("The key is new.", in: other) == .there, "\(waits) \(held)")

        // A click: the chat opens at the message; one that is open already is told where to go.
        let row = TItem(kind: .user, text: SubSessionBridge.fromSide + "Is it slow?” (its agent wrote this, not the user):\n\nGo straight to the release.")
        main.items = [TItem(kind: .user, text: "Ship it"), row, TItem(kind: .assistant, text: "On it.")]
        var told: [String] = []
        let ear = ScrollMemory.go.sink { told.append($0.row) }
        defer { ear.cancel(); ScrollMemory.top[main.id] = nil; ScrollMemory.reading.remove(main.id) }
        model.selection = .session(other.id)
        ScrollMemory.open(main.id, at: row.id) { model.selection = .session(main.id) }
        let starts = ScrollMemory.reading.contains(main.id) && ScrollMemory.top[main.id] == row.id && told.isEmpty
        ScrollMemory.reading.remove(main.id)      // its page was made and took it
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let once = told.isEmpty
        ScrollMemory.open(main.id, at: row.id) {}
        check("sent line: a click goes to the message, in a chat that opens and in one that is open", SentNotes.row("Go straight to the release.", in: main) == row.id && starts && once && told == [row.id] && !ScrollMemory.reading.contains(main.id), "\(starts) \(once) \(told)")

        n = SentNotes.of((1...8).map { send(UUID().uuidString, "New rule \($0)", "Sent to “Chat \($0)”, which was free: it works on it now.") }, in: main)
        check("sent line: a message to many chats is one line with their names", n.count == 8 && n.count > SentLines.most && SentMany.lead(n) == "Sent to 8 chats" && SentMany.names(n).hasPrefix("Chat 1, Chat 2, "), SentMany.names(n))

        let line = ToolStyle.groupSummary([AgentShots.call(nil, "Bash"), AgentShots.call(nil, "Bash"), new])
        let twice = ToolStyle.groupSummary([new, new]), two = ToolStyle.groupSummary([new, send(other.id.uuidString, "Hello.", "Sent.")])
        check("sent line: the fold line says it too", line == "Ran 2 commands and wrote to a chat" && twice == "Wrote to a chat twice" && two == "Wrote to 2 chats", "\(line) | \(twice) | \(two)")
        check("sent line: a narrow panel keeps the name only", SentWords.tail(n[0], .there, width: 380) == nil && SentWords.tail(n[0], .waits, width: 380) == "Waits" && SentWords.tail(n[0], .there, width: 700) == "New rule 1", "")
    }

    /// The real call of a side chat, over the app's own MCP server and back (AgentsTest, "beside").
    static func real(_ side: AgentSession, _ main: AgentSession) -> Bool {
        guard let c = side.items.last(where: { SentNotes.isSend($0.toolName) }), let n = SentNotes.note(c, in: side) else { return false }
        return SentNotes.id(c.toolOutput ?? "") == main.id && n.chat == main.id && n.main && SentNotes.row(n.text, in: main) != nil
    }

    // MARK: pictures

    private static var demo: (main: AgentSession, side: AgentSession)?

    /// A side chat that told its main chat, one that waits in another, and a sub-chat of the first; alone and beside its main chat.
    static func pages() -> [LookShots.Page] {
        func page(_ name: String, _ size: NSSize, opened: Bool = false, _ then: @escaping @MainActor (AgentSession, AgentSession) -> Void) -> LookShots.Page {
            LookShots.Page(name: name, size: size, wait: 2.0) {
                let m = AppModel.shared, (main, side) = chats()
                SentLines.opened = opened
                m.selection = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { then(main, side) } }
            }
        }
        return [
            page("sent", NSSize(width: 1240, height: 700)) { main, _ in AppModel.shared.dockTabs = []; AppModel.shared.showDock = false; AppModel.shared.selection = .session(main.id) },
            page("sent-side", NSSize(width: 1400, height: 760)) { _, side in AppModel.shared.openSide(side) },
            page("sent-many", NSSize(width: 1240, height: 620)) { _, _ in many() },
            page("sent-many-open", NSSize(width: 1240, height: 760), opened: true) { _, _ in many() },
        ]
    }

    private static var eight: AgentSession?

    /// One rule passed on to eight chats, as a side chat did.
    private static func many() {
        let m = AppModel.shared, store = m.sessions
        if eight == nil {
            let s = store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: "New rule for releases"), names = ["Login on iPad", "Invoice export", "Fix time zones", "Release notes", "Booking report", "Booking calendar", "Email templates", "Offline tiles"]
            s.engineId = "demo-many"
            s.items = [TItem(kind: .user, text: "Tell every chat that releases: no trial build any more.")]
            s.items += names.compactMap { t in store.sessions.first { $0.title == t } }.map { c in
                AgentShots.call(nil, "mcp__coworker-code__send_message", ["id": c.id.uuidString, "message": "New rule for every release: no trial build before it."], out: "Sent to “\(c.title)”, which was free. Its id: \(c.id.uuidString).")
            }
            s.items.append(TItem(kind: .assistant, text: "All eight know it now."))
            eight = s
        }
        m.dockTabs = []; m.showDock = false
        if let eight { m.selection = .session(eight.id) }
    }

    private static func chats() -> (AgentSession, AgentSession) {
        if let demo { return demo }
        let store = AppModel.shared.sessions
        func new(_ title: String, _ under: AgentSession? = nil) -> AgentSession {
            let s = under == nil ? store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", title: title)
                : store.create(provider: .claude, cwd: LookDemo.harbor.path, accountId: "", parent: under, kind: .fork, title: title)
            s.engineId = "demo-" + s.id.uuidString
            return s
        }
        func end(_ secs: String) -> TItem { var r = TItem(kind: .result); r.meta["duration"] = secs; return r }
        func send(_ to: AgentSession, _ id: String, _ text: String) -> TItem { AgentShots.call(nil, "mcp__coworker-code__send_message", ["id": id, "message": text], out: "Sent to “\(to.title)”, which was free. Its id: \(to.id.uuidString).") }
        let main = new("Faster releases"), side = new("btw: Can it be quicker?", main), mail = new("Release mail")
        side.side = true
        let told = "Go straight to the release: a trial build does the same work twice. Run the extra checks beside it.", key = "The release goes out tonight, so the mail can go tomorrow at nine."
        side.items = [TItem(kind: .user, text: "Can some of it run at the same time?"), AgentShots.call(nil, "Bash", ["command": "ls"]), AgentShots.call(nil, "Bash", ["command": "ls"]), send(main, "main", told),
                      TItem(kind: .assistant, text: "Yes. The trial build repeats what the release does, so I suggested going straight to the release."), end("44")]
        main.items = [TItem(kind: .user, text: "Make the release quicker, and tell the mail chat when it goes out."), TItem(kind: .assistant, text: "I'll time each part first."),
                      AgentShots.call(nil, "Bash", ["command": "ls"]), send(mail, mail.id.uuidString, key), send(side, side.id.uuidString, "The trial build is gone. Is there more to save?"),
                      TItem(kind: .user, text: SubSessionBridge.fromSide + "Can it be quicker?” (its agent wrote this, not the user):\n\n" + told),
                      TItem(kind: .assistant, text: "The release starts at once now, and the checks run beside it. It took 24 minutes in place of 43."), end("188")]
        mail.items = [TItem(kind: .user, text: "Write the mail for the release."), TItem(kind: .assistant, text: "Writing it.")]
        mail.state = .running
        mail.upNext = [QueuedMessage(text: SubSessionBridge.fromChat + "Faster releases” (its agent wrote this):\n\n" + key)]
        demo = (main, side)
        return (main, side)
    }
}
