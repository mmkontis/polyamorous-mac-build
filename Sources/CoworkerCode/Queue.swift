import SwiftUI

/// A message typed with ⌘Return while the agent works: the app holds it until the turn ends. All that waits then goes
/// out together, as one turn, so the agent sees the whole of it and can plan it, or do parts of it side by side.
/// (Return sends at once: the agent reads it at its next step.)
struct QueuedMessage: Codable, Hashable, Identifiable {
    var id = UUID()
    var text: String
    var images: [String] = []
    var at = Date()
    /// Another chat or a program sent it, not you. (Optional: messages saved before this don't say.)
    var byProgram: Bool?

    /// It in one line; a message can be nothing but pictures.
    var line: String { text.isEmpty ? (images.count == 1 ? "1 picture" : "\(images.count) pictures") : text.replacingOccurrences(of: "\n", with: " ") }

    /// "/compact": Claude Code takes it for a command only as a message of its own. (A path has a second slash.)
    var isCommand: Bool { text.trimmed.range(of: #"^/[A-Za-z][\w:-]*(\s|$)"#, options: .regularExpression) != nil }

    /// How many go out together: all of them, up to a command, which goes alone.
    static func together(_ m: [QueuedMessage]) -> Int {
        guard let first = m.first, !first.isCommand else { return min(1, m.count) }
        return m.firstIndex { $0.isCommand } ?? m.count
    }

    /// Several as the one message the agent gets, a paragraph each. It gets all pictures ahead of the text, so each
    /// paragraph names its own.
    static func joined(_ m: [QueuedMessage]) -> QueuedMessage {
        guard m.count > 1 else { return m.first ?? QueuedMessage(text: "") }
        var n = 0
        let text = m.map { q -> String in
            guard !q.images.isEmpty else { return q.text }
            let from = n + 1
            n += q.images.count
            return (q.text.isEmpty ? "" : q.text + " ") + (from == n ? "(picture \(n))" : "(pictures \(from) \(n == from + 1 ? "and" : "to") \(n))")
        }
        return QueuedMessage(text: text.joined(separator: "\n\n"), images: m.flatMap(\.images))
    }
}

extension SessionStore {
    /// `byProgram`: whose words they are, where a program only passes yours on.
    func enqueue(_ s: AgentSession, _ text: String, images: [String] = [], program: Bool = false, byProgram: Bool? = nil) {
        s.upNext.append(QueuedMessage(text: text, images: images, byProgram: byProgram ?? program ? true : nil))
        if !program { s.madeYours() }
        save()
    }

    /// After a turn: a failed one pauses the queue, a finished one sends what waits.
    func upNextAfterTurn(_ s: AgentSession) {
        guard !s.upNext.isEmpty else { return }
        if s.state.isFailed || s.endedInError != nil || s.netPaused { holdQueue(s); save(); return }
        // A turn went well again: what a failed one, sleep or a lost network held back goes out now, before the goal's
        // next turn. It stayed behind for good, while the goal went on for up to 60 turns. After Stop it waits for you.
        if s.upNextFailed { s.upNextPaused = false }
        // A moment for the CLI to settle before the next turn starts.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            sendNextQueued(s)
        }
    }

    /// The turn before it broke: the queue waits until one ends well, or you say Resume.
    func holdQueue(_ s: AgentSession) {
        guard !s.upNext.isEmpty, !s.upNextPaused else { return }
        s.upNextPaused = true
        s.upNextFailed = true
    }

    func sendNextQueued(_ s: AgentSession) {
        guard !s.state.busy, !s.upNextPaused, !s.upNext.isEmpty, !CloudHandoff.shared.inCloud(s) else { return }
        let m = takeQueued(s)
        save()
        Task { await send(s, together: m) }
    }

    /// What goes out next, out of the queue.
    func takeQueued(_ s: AgentSession) -> [QueuedMessage] {
        let n = QueuedMessage.together(s.upNext)
        defer { s.upNext.removeFirst(n) }
        return Array(s.upNext.prefix(n))
    }

    /// One turn with all of them; each is a message of its own in the chat.
    func send(_ s: AgentSession, together m: [QueuedMessage]) async {
        let all = QueuedMessage.joined(m)
        await send(s, all.text, images: all.images, program: true, parts: m)
    }

    func resumeQueue(_ s: AgentSession) {
        s.upNextPaused = false
        save()
        sendNextQueued(s)
    }

    /// Out of the queue and to the agent now (it reads it at its next step if it is working).
    func sendQueuedNow(_ s: AgentSession, _ id: UUID) {
        guard let i = s.upNext.firstIndex(where: { $0.id == id }) else { return }
        let m = s.upNext.remove(at: i)
        if s.upNext.isEmpty { s.upNextPaused = false }
        save()
        Task { await send(s, m.text, images: m.images) }
    }

    /// Out of the queue and into a sub-chat of its own, which starts now, with this conversation. The chat works on.
    func sendQueuedAside(_ s: AgentSession, _ id: UUID) {
        guard let i = s.upNext.firstIndex(where: { $0.id == id }), s.canSpinOff else { return }
        let m = s.upNext.remove(at: i)
        if s.upNext.isEmpty { s.upNextPaused = false }
        save()
        Task { await spinOff(s, task: m.text, images: m.images, open: false) }
    }

    func removeQueued(_ s: AgentSession, _ id: UUID) {
        s.upNext.removeAll { $0.id == id }
        if s.upNext.isEmpty { s.upNextPaused = false }
        save()
    }

    /// The edited text of a queued message; with no words and no picture left, it leaves the queue.
    func updateQueued(_ s: AgentSession, _ id: UUID, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = s.upNext.firstIndex(where: { $0.id == id }) else { return }
        if t.isEmpty, s.upNext[i].images.isEmpty { removeQueued(s, id); return }
        guard s.upNext[i].text != t else { return }
        s.upNext[i].text = t
        save()
    }

    /// One of its pictures, taken out; the last thing in it takes the message along.
    func removeQueuedPicture(_ s: AgentSession, _ id: UUID, _ path: String) {
        guard let i = s.upNext.firstIndex(where: { $0.id == id }) else { return }
        s.upNext[i].images.removeAll { $0 == path }
        if s.upNext[i].images.isEmpty, s.upNext[i].text.isEmpty { removeQueued(s, id) } else { save() }
    }

    func moveQueuedUp(_ s: AgentSession, _ id: UUID) {
        guard let i = s.upNext.firstIndex(where: { $0.id == id }), i > 0 else { return }
        s.upNext.swapAt(i, i - 1)
        save()
    }

    func moveQueuedDown(_ s: AgentSession, _ id: UUID) {
        guard let i = s.upNext.firstIndex(where: { $0.id == id }), i < s.upNext.count - 1 else { return }
        s.upNext.swapAt(i, i + 1)
        save()
    }
}

extension AgentSession {
    /// A sub-chat can take a message from here: there is a conversation to take along, and this is no side chat (those are
    /// under a chat already, and their panel has no place for more).
    var canSpinOff: Bool { !side && (engineId != nil || forkFrom != nil || state.busy) && !CloudHandoff.shared.isLeaving(self) }

    /// The error its last turn ended in. It has the turn's footer after it, so it is never the last row; and a question it left open.
    var endedInError: TItem? {
        lastRow { $0.parent == nil && $0.kind != .result && $0.kind != .note && !$0.asksLater }.flatMap { $0.kind == .error && $0.at >= turnStart ?? .distantPast ? $0 : nil }
    }
}

/// The queue, docked over the text box: one quiet line per message, no header. Hovering a line says when it goes;
/// drag a line to change the order. A paused queue shows one line with Resume.
struct UpNextList: View {
    @ObservedObject var session: AgentSession
    @EnvironmentObject var sessions: SessionStore
    @State private var dragging: UUID?

    var body: some View {
        if !session.upNext.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if session.upNextPaused {
                    HStack(spacing: 6) {
                        Text("Paused").font(.caption).foregroundStyle(.secondary)
                        Button("Resume") { sessions.resumeQueue(session) }
                            .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(Theme.text1)
                            .help(session.upNext.count == 1 ? "Send it now" : "Send them now, all together")
                        Spacer()
                    }
                    .padding(.horizontal, 6)
                }
                ForEach(Array(session.upNext.enumerated()), id: \.element.id) { i, m in
                    UpNextRow(index: i, message: m, session: session, dragging: dragging == m.id)
                        .onDrag {
                            dragging = m.id
                            return NSItemProvider(object: m.id.uuidString as NSString)
                        }
                        .onDrop(of: [.text], delegate: QueueDrop(target: m.id, session: session, sessions: sessions, dragging: $dragging))
                }
            }
            .padding(.bottom, 2)
            .animation(.snappy(duration: 0.2), value: session.upNext.map(\.id))
        }
    }

    /// When a line goes out: with all the others, unless there is a command between them.
    static func when(_ i: Int, of m: [QueuedMessage], busy: Bool, paused: Bool) -> String {
        let n = QueuedMessage.together(m)
        guard i < n else { return "Sends after the command above it." }
        return "Sends " + (paused ? "once you resume" : busy ? "after this turn" : "next") + (n > 1 ? ", together with the others." : ".")
    }
}

/// Moves the dragged line live as it passes over another, so the order is visible before letting go.
struct QueueDrop: DropDelegate {
    let target: UUID
    let session: AgentSession
    let sessions: SessionStore
    @Binding var dragging: UUID?

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d != target,
              let from = session.upNext.firstIndex(where: { $0.id == d }),
              let to = session.upNext.firstIndex(where: { $0.id == target }) else { return }
        session.upNext.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        sessions.save()
        return true
    }

    func dropExited(info: DropInfo) {}
}

struct UpNextRow: View {
    let index: Int
    let message: QueuedMessage
    @ObservedObject var session: AgentSession
    var dragging = false
    @EnvironmentObject var sessions: SessionStore
    @State private var hovering = UpNextRow.pointed
    static var pointed = false          // pictures: as with the pointer on it
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            // The grip, always there and inside the line: it says the line can be dragged.
            Image(systemName: "line.3.horizontal").font(.system(size: 9, weight: .medium))
                .foregroundStyle(Theme.text3).opacity(hovering ? 1 : 0.6)
                .frame(width: 12, height: 16).contentShape(Rectangle())
                .help("Drag to change the order")
            // Ahead of the words, as over the text box: behind them they stood somewhere else in every line.
            pictures(editing ? message.images.count : 4, remove: editing ? { sessions.removeQueuedPicture(session, message.id, $0) } : nil)
            if editing {
                // A click on the line edits it in place: Return keeps the change, Esc or clicking away drops it,
                // and an emptied line leaves the queue.
                TextField("", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.callout).lineLimit(1...6)
                    .focused($focused)
                    // Either Shift breaks the line, as Option does by itself: in a field of this kind Shift-Return ended the edit.
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift), let v = NSApp.currentEvent?.window?.firstResponder as? NSTextView else { return .ignored }
                        v.insertNewlineIgnoringFieldEditor(nil)
                        return .handled
                    }
                    .onSubmit(save)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, f in if !f && editing { save() } }
            } else {
                if !message.text.isEmpty { Text(message.line).font(.callout).lineLimit(1).truncationMode(.tail) }
                Spacer(minLength: 6)
                if hovering {
                    HStack(spacing: 4) {
                        icon("arrow.up", session.state.busy ? "Send now: the agent reads it at its next step" : "Send now") {
                            sessions.sendQueuedNow(session, message.id)
                        }
                        if session.canSpinOff {
                            icon("arrow.turn.down.right", "Send as a sub-chat: it starts now, beside this one") { sessions.sendQueuedAside(session, message.id) }
                        }
                        icon("xmark", "Remove from the queue") { sessions.removeQueued(session, message.id) }
                    }
                }
            }
        }
        // Plain until hovered (no tint), with the grip inside at the start.
        .padding(.leading, 4).padding(.trailing, 6).padding(.vertical, message.images.isEmpty ? 5 : 3)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(dragging ? 0.1 : (hovering || editing) ? 0.06 : 0)))
        .opacity(dragging ? 0.6 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !editing { startEditing() } }
        .onHover { hovering = $0 }
        .help(editing ? "Return keeps the change, Esc drops it" : "Click to edit, drag to reorder. " + UpNextList.when(index, of: session.upNext, busy: session.state.busy, paused: session.upNextPaused))
        .contextMenu {
            Button("Send Now") { sessions.sendQueuedNow(session, message.id) }
            Button("Send as a Sub-chat") { sessions.sendQueuedAside(session, message.id) }.disabled(!session.canSpinOff)
            Button("Edit") { startEditing() }
            Divider()
            Button("Move Up") { sessions.moveQueuedUp(session, message.id) }.disabled(index == 0)
            Button("Move Down") { sessions.moveQueuedDown(session, message.id) }.disabled(index == session.upNext.count - 1)
            Divider()
            Button("Remove", role: .destructive) { sessions.removeQueued(session, message.id) }
        }
    }

    /// Its pictures, small: a click opens one beside the chat; while you edit the line, a × takes one out.
    @ViewBuilder func pictures(_ most: Int, remove: ((String) -> Void)? = nil) -> some View {
        if !message.images.isEmpty {
            HStack(spacing: 4) {
                ForEach(message.images.prefix(most), id: \.self) { p in Thumb(path: p, size: 26, remove: remove.map { r in { r(p) } }) }
                if message.images.count > most { Text("+\(message.images.count - most)").font(.caption).foregroundStyle(.secondary) }
            }
            .fixedSize()
        }
    }

    func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                .frame(width: 22, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }

    func startEditing() {
        draft = message.text
        editing = true
        DispatchQueue.main.async { focused = true }
    }

    func save() {
        editing = false
        sessions.updateQueued(session, message.id, draft)
    }
}
