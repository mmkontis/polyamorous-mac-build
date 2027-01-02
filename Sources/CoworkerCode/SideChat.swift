import SwiftUI

// Side chats, like the Claude desktop app's "btw" side chats: ask a question on the side while a session keeps
// working. The desktop app copies the session's transcript up to the chosen message into a new session and resumes it
// there (its rewind uses the CLI's --resume-session-at with --fork-session). Coworker Code does the same through the
// CLIs: Claude forks with --fork-session, at a given message with --resume-session-at <uuid>; Codex forks the thread
// with thread/fork, up to a given turn with lastTurnId. The side chat shares the folder; the parent keeps running.

extension SessionStore {
    /// Opens a side chat on `s`: a fork of the conversation so far, or up to the reply `itemId`, docked beside it.
    @discardableResult
    func sideChat(_ s: AgentSession, at itemId: String? = nil, id: UUID = UUID()) -> AgentSession {
        forkAt(s, at: itemId, kind: .fork, title: "Side chat", side: true, id: id)
    }

    /// The conversation so far, or up to the reply `itemId`, continued in a new session under `s`: a side chat
    /// (docked beside it) or a sub-session (in the sidebar under it, from an answer's Fork button).
    @discardableResult
    func forkAt(_ s: AgentSession, at itemId: String?, kind: SessionKind, title: String, side: Bool, id: UUID = UUID()) -> AgentSession {
        var cut = s.items.count
        if let itemId, let i = s.items.firstIndex(where: { $0.id == itemId }) { cut = i + 1 }
        // What the chat's agent hasn't read yet is no part of the conversation: it stays that chat's alone, as in subChat.
        let upTo = s.items[..<cut].filter { $0.meta["queued"] == nil }
        let child = create(provider: s.provider, cwd: s.cwd, accountId: s.accountId, parent: s, kind: kind, title: title, id: id)
        child.side = side
        // A side chat stops after each turn: a question on the side goes without Agents splitting it into a workflow.
        if side { child.config.agents = nil }
        // Said with a message, the rule about tables may stand after the point this copy begins at: it is said again. A side chat
        // has it in its note.
        (child.tablesTold, child.tablesSaid) = (s.tablesTold && !s.tablesSaid || side, s.tablesSaid || side && !s.tablesTold)
        child.costSeen = s.costSeen
        child.autoAccount = s.autoAccount
        child.items = upTo.map(\.handedDown)
        child.inheritOlder(from: s)
        if let sid = s.engineId {
            child.forkFrom = sid
            if s.provider == .claude {
                // A cut in the middle, or a parent still working: fork at the last complete message, never at a
                // tool call whose result hasn't come back.
                if itemId != nil || s.state.busy { child.resumeAt = Self.claudeForkPoint(upTo) }
            } else if itemId != nil {
                // Codex forks whole turns: the turn that reply belongs to ends at the next result row.
                child.forkTurn = s.items[(cut - 1)...].first { $0.kind == .result && $0.meta["turn"] != nil }?.meta["turn"]
            } else if s.state.busy {
                child.forkTurn = upTo.last { $0.kind == .result && $0.meta["turn"] != nil }?.meta["turn"]
            }
        }
        let what = itemId == nil ? (s.state.busy ? "the conversation so far (it keeps working)" : "the conversation so far")
            : "the conversation up to that reply"
        child.append(.note((side ? "Side chat on " : "Forked from ") + what))
        save()
        return child
    }

    /// Sends a question in a side chat; the first one titles it "btw: …", like the desktop app. The side-chat note
    /// goes with that first question: a resumed Claude fork keeps its parent's system prompt and ignores a new
    /// --append-system-prompt (Claude Code 2.1.325), so a note there would never arrive. The chat shows the question
    /// alone.
    func ask(_ side: AgentSession, _ text: String, images: [String] = []) async {
        let t = text.trimmed
        guard !t.isEmpty || !images.isEmpty else { return }
        guard side.title == "Side chat" else { await send(side, t, images: images); return }
        side.title = "btw: " + Self.titleFrom(t.isEmpty ? "Image" : t)
        let it = Self.userItem(t, images: images)
        side.append(it)
        await send(side, t + "\n\n---\n" + Self.sideNote, images: images, echo: false, row: it.id)
    }

    static let sideNote = "You are a side chat: the user forked this conversation to ask something on the side, while the main session may still be working in the same folder. Answer the question first, in about three short plain lines; go longer only when they ask for more. If it compares things or asks for several numbers, begin with a markdown table (three columns at most: this panel is narrow), then two lines at most. The user reads this themselves: you report to no other agent here, whatever your instructions say. Don't edit files unless the user asks, since the main session may be changing them. You can reach the main session yourself: send_message of the coworker-code MCP server with the id \"main\". It reads that at its next step, without being interrupted. Do it when the user asks, and by yourself, without asking first, when something here changes its work: the user decided or corrected something, you found a fault in what it does, or you changed files it uses. Say it once, in a few lines with all it needs, and tell the user in one line that you did. Keep plain questions and answers here: it hears of those with its next message anyway. Never ask the user to copy or paste something there, and never offer that as a next step. list_sessions shows the main session, its sub-sessions and other side chats; get_session looks in on one, and send_message reaches it by its id, when the user wants something from it. For any other chat they name, give its id or words of its title. (Other tools for messages between agents don't reach it: their \"main\" is you.)"

    /// The newest point a Claude transcript can be cut at: a finished reply, or a tool result that came back.
    static func claudeForkPoint(_ items: [TItem]) -> String? {
        // Top-level rows only: a subagent's messages live in its own transcript file.
        for it in items.reversed() where it.parent == nil {
            if it.kind == .assistant, !it.live, let u = it.meta["uuid"] { return u }
            if it.kind == .tool, it.status == "done" || it.status == "failed", let u = it.meta["resultUuid"] { return u }
        }
        return nil
    }

    /// Side chats of a session, newest first.
    func sideChats(of s: AgentSession) -> [AgentSession] {
        children(of: s).filter(\.side).sorted { $0.created > $1.created }
    }
}

extension TItem {
    /// This row in a copy of its chat (a side chat, a sub-chat, a fork). What runs in that chat, or waits there for your yes, does so there
    /// and not in the copy: a side chat said "Try different piece sizes, 30s" while it wrote its answer, and that was its chat's command
    /// (31 Dec 2026).
    var handedDown: TItem {
        var i = AgentSession.settled([self])[0]
        if i.asksLater { i.status = "stopped" }
        i.meta["inherited"] = "1"
        return i
    }
}

extension AgentSession {
    /// A side chat's name without the "btw: " it is kept under: what you asked.
    var asked: String { side && title.hasPrefix("btw: ") ? String(title.dropFirst(5)) : title }
}

extension AppModel {
    /// A side chat where it lives: in the side panel, beside its chat. By itself once that one is gone.
    func openSide(_ s: AgentSession) {
        guard s.side, let p = s.parentId, sessions.session(p) != nil else { pickChat(s.id); return }
        selection = .session(p)
        openDock(.chat(s.id))
        ComposerBus.shared.putCursor(in: s.id)
    }

    /// "Open as a chat": from here on it is one, in the sidebar under the chat it was asked on. It used to open on the page and stay a
    /// side chat, which the sidebar doesn't list: once you went to another chat it was gone from sight.
    func makeChat(_ s: AgentSession) {
        closeDockTab(.chat(s.id))
        if s.side {
            // Opened with nothing asked in it yet, it gets a name with its first message.
            (s.title, s.side) = (s.title == "Side chat" ? AgentSession.unnamedSub : s.asked, false)
            s.forgot()          // its note was about a narrow panel: as a chat it hears the whole rule
            // A short name like any other chat's: it kept your whole question as its title.
            SessionNamer.shared.nameSoon(s)
            s.touch(); sessions.save(); SidebarOrder.shared.noteActivity()
        }
        selection = .session(s.id)
    }
}

/// The side chat's own rows (the forked history is not repeated; it is in the session beside it).
/// The side chat's message box (MessageBox); its first question becomes the title ("btw: …").
struct SideComposer: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @State private var text = ""
    @State private var quotes: [String] = []
    @StateObject private var tray = ImageTray()
    @ObservedObject private var bus = ComposerBus.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GoalNotice(session: session)
            MessageBox(text: $text, hint: session.state.busy ? Composer.queueHint : "Ask on the side", most: 140, chat: session.id, tray: tray, focused: $focused,
                       busy: session.state.busy, canSend: canSend, sendHelp: Composer.sendHelp(busy: session.state.busy, aside: false),
                       send: { submit(queue: $0) }, stop: { sessions.stop(session) }) {
                UpNextList(session: session)
                QuoteStrip(quotes: $quotes)
                TrayStrip(tray: tray, size: 44).padding(.leading, 4)
            } beside: {}
            UnderLine(session: session, keys: false)
        }
        .padding(.horizontal, PanelInset.edge).padding(.top, 8).padding(.bottom, 6)
        .onAppear {
            focused = true; tray.install(); tray.active = true; FocusOnClick.side = tray
            // What was typed here and not sent, as in the chat's own text box (it was lost with every change of tab).
            if let d = DraftStore.shared.get(session.id) {
                if text.isEmpty { text = d.text }
                if quotes.isEmpty { quotes = d.quotes }
                if tray.paths.isEmpty { tray.paths = d.images.filter { FileManager.default.fileExists(atPath: $0) } }
            }
            if let q = bus.take(for: session.id) { text = ComposerBus.join(text, q) }
            tray.paths += bus.takeImages(for: session.id).filter { !tray.paths.contains($0) }
            quotes += bus.takeQuotes(for: session.id)
            if bus.takeCursor(for: session.id) { BoxCursor.put(in: tray) }
        }
        .onChange(of: bus.cursorSerial) { _, _ in if bus.takeCursor(for: session.id) { focused = true; BoxCursor.put(in: tray) } }
        // A click in this chat (FocusOnClick): SwiftUI can believe that the box has the cursor when it hasn't.
        .onChange(of: bus.focusSerial) { _, _ in if bus.focusTarget == session.id { focused = true; BoxCursor.give(tray) } }
        .onDisappear { tray.uninstall(); saveDraft(); DraftStore.shared.flush() }
        .onChange(of: focused) { _, f in tray.active = f }
        .onChange(of: text) { _, _ in saveDraft() }
        .onChange(of: quotes) { _, _ in saveDraft() }
        .onChange(of: tray.paths) { _, _ in saveDraft() }
        .onChange(of: bus.serial) { _, _ in
            if let q = bus.take(for: session.id) { text = ComposerBus.join(text, q); focused = true }
            let imgs = bus.takeImages(for: session.id).filter { !tray.paths.contains($0) }
            if !imgs.isEmpty { tray.paths += imgs; focused = true }
            let qs = bus.takeQuotes(for: session.id)
            if !qs.isEmpty { quotes += qs; focused = true }
        }
    }

    private func saveDraft() { DraftStore.shared.set(session.id, text: text, quotes: quotes, images: tray.paths) }

    var canSend: Bool { !text.trimmed.isEmpty || !tray.paths.isEmpty || !quotes.isEmpty }

    func submit(queue: Bool) {
        guard canSend else { return }
        let t = ComposerBus.withQuotes(quotes, text.trimmed)
        text = ""
        quotes = []
        let images = tray.drain()
        if queue, session.state.busy {
            sessions.enqueue(session, t, images: images)
        } else {
            ComposerBus.shared.markTyped(session.id)
            Task { await sessions.ask(session, t, images: images) }
        }
    }
}

/// The side panel's tabs, in the session header's ⋯ menu: the header keeps one panel toggle instead of a button each.
/// Their shortcuts (⇧⌘K, ⇧⌘B, ⇧⌘E, ⇧⌘T) stay in the View menu.
struct PanelMenu: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button("Ask on the Side  ⇧⌘K") { model.askOnSide(session) }.disabled(session.engineId == nil)
        Button("Browser  ⇧⌘B") { withAnimation(.snappy) { model.openDock(.browser) } }
        Button("Files  ⇧⌘E") { withAnimation(.snappy) { model.openDock(.files) } }
        Button("Tasks  ⇧⌘T") { withAnimation(.snappy) { model.openDock(.tasks) } }
        Button("Chat Details") { withAnimation(.snappy) { model.openDock(.info) } }
    }
}

/// "Ask on the side from here", on a reply.
struct SideChatMenu: View {
    @ObservedObject var session: AgentSession
    let item: TItem
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var sessions: SessionStore

    var body: some View {
        if item.meta["inherited"] != "1", session.engineId != nil, item.meta["uuid"] != nil || session.provider == .codex {
            Button("Ask on the Side from Here") {
                model.askOnSide(session, at: item.id)
            }
        }
        Button("Report a Bug…") { BugReporter.shared.open(session: session, clicked: item.text) }
    }
}
