import SwiftUI

struct Composer: View {
    @ObservedObject var session: AgentSession
    /// In the middle of a new chat's page (NewChat.swift), a little narrower. The same box as at the foot.
    var middle = false
    private var sessions: SessionStore { AppModel.shared.sessions }
    @State private var text = ""
    @State private var quotes: [String] = []
    @State private var spinOff = false
    @State private var fan: [SessionStore.FanSlot] = []
    @StateObject private var tray = ImageTray()
    @ObservedObject private var bus = ComposerBus.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GoalNotice(session: session)
            MessageBox(text: $text, hint: placeholder, tall: middle, chat: session.id, tray: tray, focused: $focused, busy: session.state.busy, canSend: canSend,
                       sendHelp: Self.sendHelp(busy: session.state.busy, aside: canSpinOff, side: canAskOnSide),
                       aside: canSpinOff ? { submitAside() } : nil, onSide: canAskOnSide ? { submitOnSide() } : nil,
                       send: { submit(queue: $0) }, stop: { sessions.stop(session) }) {
                if spinOff || !fan.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: spinOff ? "arrow.turn.down.right" : "square.stack.3d.up").font(.caption)
                        Text(spinOff ? "Spin off: this prompt runs in a new sub-chat with this context, next to this one." : fanText)
                            .font(.caption)
                        Spacer()
                        Button("Cancel") { spinOff = false; fan = [] }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(Theme.text2).padding(.horizontal, 6).padding(.top, 2)
                }
                UpNextList(session: session)
                QuoteStrip(quotes: $quotes)
                TrayStrip(tray: tray).padding(.leading, 4)
            } beside: { ReadAloudPill(session: session) }
            UnderLine(session: session)
        }
        .padding(.horizontal, 20).padding(.bottom, 6).padding(.top, 4)
        .frame(maxWidth: middle ? NewChat.width + 40 : 880)
        .frame(maxWidth: .infinity)
        .onAppear {
            focused = true; tray.install(); tray.active = true
            // What was typed here before and not sent (DraftStore), then anything sent to this box meanwhile.
            if let d = DraftStore.shared.get(session.id) {
                if text.isEmpty { text = d.text }
                if quotes.isEmpty { quotes = d.quotes }
                if tray.paths.isEmpty { tray.paths = d.images.filter { FileManager.default.fileExists(atPath: $0) } }
            }
            if let q = bus.take(for: session.id) { text = ComposerBus.join(text, q) }
            tray.paths += bus.takeImages(for: session.id).filter { !tray.paths.contains($0) }
            quotes += bus.takeQuotes(for: session.id)
            takeMode()
            if bus.takeCursor(for: session.id) { BoxCursor.put(in: tray) }
        }
        .onChange(of: bus.cursorSerial) { _, _ in if bus.takeCursor(for: session.id) { focused = true; BoxCursor.put(in: tray) } }
        .onDisappear { tray.uninstall(); saveDraft(); DraftStore.shared.flush() }
        .onChange(of: focused) { _, f in tray.active = f }
        .onChange(of: bus.focusSerial) { _, _ in if bus.focusTarget == session.id { focused = true } }
        .onChange(of: text) { _, _ in saveDraft() }
        .onChange(of: quotes) { _, _ in saveDraft() }
        .onChange(of: tray.paths) { _, _ in saveDraft() }
        .onChange(of: bus.serial) { _, _ in
            if let q = bus.take(for: session.id) { text = ComposerBus.join(text, q); focused = true }
            let imgs = bus.takeImages(for: session.id).filter { !tray.paths.contains($0) }
            if !imgs.isEmpty { tray.paths += imgs; focused = true }
            let qs = bus.takeQuotes(for: session.id)
            if !qs.isEmpty { quotes += qs; focused = true }
            takeMode()
        }
    }

    func saveDraft() { DraftStore.shared.set(session.id, text: text, quotes: quotes, images: tray.paths) }

    /// Start Sub-session and Fan Out in the session's ⋯ menu set what the next message does.
    func takeMode() {
        guard let m = bus.takeMode(for: session.id) else { return }
        switch m {
        case .spinOff: spinOff = true; fan = []
        case .fan(let slots): fan = slots; spinOff = false
        }
        focused = true
    }

    static let queueHint = "Reply now, or ⌘⏎ for after this turn"

    var placeholder: String {
        if session.state == .waiting {
            guard let card = session.lastRow(where: \.blocks), card.meta["ask"] != nil else { return "Waiting for your approval above…" }
            return card.toolName == nil ? "Answer above, or in your own words here" : "Waiting for your answer above…"
        }
        if session.state.busy {
            if canAskOnSide { return "Reply now, ⌘⏎ queue, ⌥⏎ side chat, right ⇧⏎ sub-chat" }
            return canSpinOff ? "Reply now, ⌘⏎ after this turn, right ⇧⏎ in a sub-chat" : Self.queueHint
        }
        if HireDesk.shared.hires(session) { return "Say it in a sentence: every Monday, read our new reviews" }
        return session.rowCount == 0 ? "Ask anything, or describe a task" : "Reply…"
    }

    /// A sub-chat can start from here, and the next message isn't spoken for already.
    var canSpinOff: Bool { session.canSpinOff && !spinOff && fan.isEmpty }
    /// Like Ask on the Side in the menu, wait for the conversation to be ready to fork.
    var canAskOnSide: Bool { canSpinOff && session.engineId != nil }

    static func sendHelp(busy: Bool, aside: Bool, side: Bool = false) -> String {
        (busy ? "Send now (Return): it reads it at its next step. ⌘Return: after this turn." : "Send (Return).")
            + (aside ? " New line: left Shift-Return. Right Shift-Return: in a sub-chat of its own" : " New line: Shift-Return")
            + (side ? "\nOption-Return sends in a new side chat." : "")
    }

    var canSend: Bool { !text.trimmed.isEmpty || !tray.paths.isEmpty || !quotes.isEmpty }

    var fanText: String {
        let both = Set(fan.map(\.provider)).count > 1
        return "Fan out: this prompt runs " + (both ? "on Claude Code and Codex" : "on \(fan.count) accounts")
            + " at once, each run in its own copy of the repo, then you compare them."
    }

    private func takeDraft() -> (String, [String]) {
        let t = ComposerBus.withQuotes(quotes, text.trimmed)
        text = ""
        quotes = []
        return (t, tray.drain())
    }

    /// Always fork here. An unanswered tab can have a draft of its own or start at an earlier reply.
    func submitOnSide() {
        guard canSend, canAskOnSide else { return }
        let (t, images) = takeDraft()
        let side = sessions.sideChat(session)
        AppModel.shared.openSide(side)
        bus.markTyped(side.id)
        Task { await sessions.ask(side, t, images: images) }
    }

    /// Right Shift-Return: what is typed starts a sub-chat with this conversation. This chat works on, and you stay in it.
    func submitAside() {
        guard canSend, canSpinOff else { return }
        let (t, images) = takeDraft()
        Task { await sessions.spinOff(session, task: t, images: images, open: false) }
    }

    func submit(queue: Bool = false) {
        guard canSend else { return }
        let (t, images) = takeDraft()
        if queue, session.state.busy, !spinOff, fan.isEmpty {
            sessions.enqueue(session, t, images: images)
        } else if spinOff {
            spinOff = false
            Task { await sessions.spinOff(session, task: t, images: images) }
        } else if !fan.isEmpty {
            let slots = fan
            fan = []
            Task { await sessions.fanOut(session, prompt: t + Attachments.pathNote(images), slots: slots) }
        } else {
            ComposerBus.shared.markTyped(session.id)
            Task { await sessions.send(session, t, images: images) }
        }
    }
}

/// A text box as tall as what is in it, up to `most`. Its height used to be guessed from the number of letters (90 to a
/// line): a long line in a narrower box, with the side panel open or in a side chat, showed only the part of it you
/// were typing.
struct GrowingEditor: View {
    @Binding var text: String
    let most: CGFloat
    var least: CGFloat = 22
    @State private var height: CGFloat = 16

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: min(most, max(least, height)))
            .background(alignment: .topLeading) {
                // The same words in the same width, 5 points in at each side as the editor draws them. No more of a
                // long paste than fills the box several times over.
                Text(text.isEmpty ? " " : String(text.prefix(6000)) + (text.hasSuffix("\n") ? " " : ""))
                    .font(.body).padding(.horizontal, 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0.rounded(.up) }
            }
    }
}

/// The + in a message box: pick pictures to send (they can also be pasted or dropped).
struct AttachButton: View {
    @ObservedObject var tray: ImageTray
    @State private var hovering = false

    var body: some View {
        Button { tray.pick() } label: {
            Image(systemName: "plus").font(.system(size: 14, weight: .regular))
                .foregroundStyle(hovering ? Theme.text1 : Theme.text2)
                .frame(width: BoxLook.button, height: BoxLook.button)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Theme.hover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Add pictures. You can also paste them (⌘V) or drop them here.")
        .accessibilityLabel("Add pictures")
    }
}
