import Foundation

// The arrow under a message of yours (Minas, 28 Dec 2026).
//
// On the one the chat works on: that work moves into a sub-chat and goes on there without a break. Nothing is stopped and started
// again: the chat whose agent runs becomes the sub-chat itself, with its commands, agents, questions, queue and goal, and a new chat
// takes its place, with the conversation up to that message. So whoever knows the working chat by its id (its own MCP server, the
// agents it started, a save) goes on being right.
//
// On an earlier one: a sub-chat with the conversation up to that message's answer. The chat itself keeps all of it.

extension SessionStore {
    /// Where the work it does now began: your newest message, with those before it that the same turn took along.
    func workStart(_ s: AgentSession) -> Int? {
        let rows = s.items
        func mine(_ i: TItem) -> Bool { i.kind == .user && i.parent == nil && i.meta["inherited"] != "1" }
        guard var at = rows.lastIndex(where: { mine($0) && $0.meta["queued"] == nil }) else { return nil }
        while let before = rows[..<at].lastIndex(where: mine), !rows[before..<at].contains(where: { $0.parent == nil && ($0.kind == .result || $0.kind == .error) }) { at = before }
        return at
    }

    func atWork(_ s: AgentSession, on item: TItem) -> Bool {
        guard s.state.busy, let from = workStart(s), let i = s.index(of: item.id) else { return false }
        return i >= from
    }

    /// Not one that somebody else counts on by its place: a job's thread, the Assistant, a run to compare, one an agent waits for.
    func canMoveWork(_ s: AgentSession) -> Bool {
        s.state.busy && s.canSpinOff && !s.startedByAgent && !s.quiet && s.kind != .fan && s.config.outside == nil && !s.limitMoving
            && !AppModel.shared.jobs.owns(s) && s.id != AppModel.shared.assistantThread?.id && session(s.id) === s && workStart(s) != nil
    }

    /// The work `s` does now goes on in a sub-chat. Returns the chat that stands in its place.
    @discardableResult
    func moveWorkAside(_ s: AgentSession) -> AgentSession? {
        guard canMoveWork(s), let cut = workStart(s) else { return nil }
        let model = AppModel.shared, ask = s.items[cut], before = Array(s.items[..<cut]), began = ask.at
        let talked = s.hasEarlier || before.contains { $0.kind == .user || $0.kind == .assistant || $0.kind == .result }

        // The chat in its place.
        let main = create(provider: s.provider, cwd: s.cwd, accountId: s.accountId, parent: s, kind: s.kind, title: s.title)
        main.stand(under: s.parentId, as: s.kind)
        (main.autoAccount, main.persistent, main.listed, main.project, main.pinnedAt, main.openedBy, main.yours) = (s.autoAccount, s.persistent, true, s.project, s.pinnedAt, s.openedBy, s.yours)
        (main.lastAsked, main.lastWorked, main.titleBy, main.costSeen) = (s.lastAsked, s.lastWorked, s.titleBy, s.costSeen)
        main.items = before.map { var i = $0; i.live = false; return i }
        main.settleRows()
        main.takeOlder(from: s)
        main.lastAsked = s.lastAsked
        goOnBefore(main, s, before, talked: talked)
        // It hears of the moved work with its next message (Beside.news).
        main.asidesTold = began.addingTimeInterval(-1)
        if !talked, s.titleBy != "user" { (main.title, main.titleBy) = (AgentSession.unnamed, nil) }

        // What stood under the chat stays under the main one, but for the sub-sessions its agent works with now.
        // (The main one was made under it, and stands elsewhere by now.)
        for k in children(of: s) where k !== main && !(k.startedByAgent && (k.created >= began || working.contains(k.id))) { k.stand(under: main.id, as: k.kind) }
        for i in fans.indices where fans[i].parentId == s.id { fans[i].parentId = main.id }

        // The working one, from here on a sub-chat.
        var note = TItem.note("Its work moved here from “\(main.isUnnamed ? s.title : main.title)” and goes on")
        note.at = began
        s.becomeSub(of: main, from: cut, note: note)
        (s.pinnedAt, s.openedBy, s.listed) = (nil, nil, false)
        if talked { (s.title, s.titleBy) = (Self.titleFrom(ask.text.trimmed.isEmpty ? "Image" : ask.text), nil) }
        if s.movedNote == nil { s.movedNote = Self.asideNote }
        sessions = sessions          // who stands under whom is worked out again
        main.append(SubSessionLink.note(s))
        if talked { SessionNamer.shared.nameSoon(s) }

        // Its place on the screen.
        SidebarOrder.shared.swap(s.id, for: main.id)
        model.handLayout(from: s.id, to: main.id)
        NeedsYouIndex.shared.markSeen(main.id)
        let drafts = DraftStore.shared, typed = drafts.get(s.id)
        if let typed { drafts.set(main.id, text: typed.text, quotes: typed.quotes, images: typed.images) }
        if let w = ChatWindows.shared.window(s.id) { ChatWindows.shared.show(main.id, frame: w.frame); ChatWindows.shared.close(s.id) }
        if model.selection == .session(s.id) { model.selection = .session(main.id); ComposerBus.shared.putCursor(in: main.id) }
        // Its text box keeps what stands in it as it goes from the screen: that is the main chat's now.
        if typed != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { drafts.set(s.id, text: "", quotes: [], images: []) } }
        SidebarOrder.shared.noteActivity()
        save()
        return main
    }

    static let asideNote = "(From Coworker Code, not from the user.) The user moved this work into a sub-session: this conversation is that sub-session now, and the main session goes on from before the message that began the work, for other things. Finish the work here. What the main session has to know to go on right, tell it yourself with send_message of the coworker-code MCP server, id \"main\"."

    /// The conversation before the work, for the chat in its place: a fork of it at that point, or in words where it can't be cut there.
    private func goOnBefore(_ main: AgentSession, _ s: AgentSession, _ before: [TItem], talked: Bool) {
        (main.tablesTold, main.tablesSaid) = (s.tablesTold && !s.tablesSaid, s.tablesSaid)
        guard let sid = s.engineId else {
            // Its agent hasn't said yet which conversation it is: what it was to go on from is the main chat's too.
            (main.forkFrom, main.resumeAt, main.forkTurn, main.recap) = (s.forkFrom, s.resumeAt, s.forkTurn, s.recap)
            if s.forkFrom == nil, s.recap == nil, talked { main.recap = main.recapText() }
            return
        }
        guard talked else { return }
        switch s.provider {
        case .claude: main.resumeAt = Self.claudeForkPoint(before)
        case .codex: main.forkTurn = before.last { $0.kind == .result && $0.meta["turn"] != nil }?.meta["turn"]
        default: break
        }
        if main.resumeAt != nil || main.forkTurn != nil { main.forkFrom = sid } else { main.recap = main.recapText() }
    }

    /// A sub-chat with the conversation up to the answer to `item`, open. Nothing runs in it until you write.
    @discardableResult
    func forkAfter(_ s: AgentSession, _ item: TItem) -> AgentSession? {
        let rows = s.items
        guard s.canSpinOff, let at = rows.firstIndex(where: { $0.id == item.id }) else { return nil }
        // The turn's end; one that was cut off has none, and goes up to your next message.
        let next = rows[(at + 1)...].firstIndex { $0.parent == nil && $0.kind == .user && $0.meta["read"] != "1" } ?? rows.endIndex
        let end = rows[at..<next].firstIndex { $0.parent == nil && $0.kind == .result } ?? next - 1
        let child = forkAt(s, at: rows[end].id, kind: .sub, title: Self.titleFrom(item.text.trimmed.isEmpty ? "Image" : item.text), side: false)
        AppModel.shared.unfold(above: child)
        AppModel.shared.selection = .session(child.id)
        ComposerBus.shared.putCursor(in: child.id)
        return child
    }
}
