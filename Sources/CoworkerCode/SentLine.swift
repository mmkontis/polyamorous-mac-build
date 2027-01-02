import SwiftUI
import Combine

// A message an agent sent to another chat (send_message): a line under its calls says where it went, "Sent to main chat Faster
// releases", with its first words behind it. A click opens that chat at the message. Before, it was folded away as "used" the app,
// and only the agent's own words said that it had been sent, if it said so at all.

/// One message to another chat, as its call and what came back tell it.
struct SentNote: Equatable {
    /// Nil once that chat is deleted, or when an old call doesn't say which one it was.
    var chat: UUID?
    var title: String
    /// To the chat this one was asked on.
    var main = false
    var text: String
    /// So many went to that chat in one go; the text is the last one's.
    var count = 1

    var lead: String { main ? "Sent to main chat" : "Sent to" }
    /// Its beginning, on one line.
    var words: String { (count > 1 ? "\(count) messages · " : "") + String(text.prefix(400)).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

enum SentNotes {
    /// Claude: mcp__coworker-code__send_message, Codex: coworker-code.send_message, with either dash.
    static func isSend(_ name: String?) -> Bool {
        guard let name, name.hasSuffix("send_message"), let (server, tool) = ToolStyle.serverTool(name) else { return false }
        return tool == "send_message" && server.replacingOccurrences(of: "_", with: "-") == CoworkerMCP.name
    }

    /// In the fold line, for a chat; several are counted.
    static let key = "wrote to a chat"
    static func chats(_ calls: [TItem]) -> Int { Set(calls.map { $0.toolInput.flatMap(JSONText.decode)?.s("id")?.trimmed.lowercased() ?? "" }).count }

    /// The messages that went out among these calls, one for each chat that got any.
    @MainActor static func of(_ calls: [TItem], in s: AgentSession) -> [SentNote] {
        var out: [SentNote] = []
        for c in calls where isSend(c.toolName) {
            guard var n = note(c, in: s) else { continue }
            if let i = out.firstIndex(where: { $0.chat == n.chat && $0.title == n.title }) { n.count += out[i].count; out[i] = n } else { out.append(n) }
        }
        return out
    }

    /// Nil while it is on its way, and for one that was turned down.
    @MainActor static func note(_ c: TItem, in s: AgentSession) -> SentNote? {
        guard isSend(c.toolName), !["running", "failed", "stopped", "denied"].contains(c.status ?? ""), !c.isError, let out = c.toolOutput,
              let j = c.toolInput.flatMap(JSONText.decode), let text = j.s("message")?.trimmed, !text.isEmpty else { return nil }
        let to = (j.s("id") ?? "").trimmed, main = to.lowercased() == "main", title = named(out), all = AppModel.shared.sessions
        var chat = (id(out) ?? UUID(uuidString: to)).flatMap { ChatTags.chat(ChatTags.url($0)) }
        // Calls from before the answer had the id. In a copied conversation "main" was the chat over the one it was copied from.
        if chat == nil, id(out) == nil, UUID(uuidString: to) == nil {
            if main, c.meta["inherited"] != "1" { chat = all.session(s.parentId) }
            else if let title {
                let hits = all.sessions.filter { $0.title == title && !$0.isDraft && $0.id != s.id }
                if hits.count == 1 { chat = hits[0] }
            }
        }
        return SentNote(chat: chat?.id, title: chat.map { ChatTags.name($0.asked) } ?? title.map(ChatTags.name) ?? "a deleted chat",
                        main: main || chat != nil && chat?.id == s.parentId, text: text)
    }

    /// The id in what the tool answered (CoworkerMCP.pass).
    static func id(_ out: String) -> UUID? {
        out.range(of: #"[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"#, options: .regularExpression).flatMap { UUID(uuidString: String(out[$0])) }
    }

    /// The title in it: “…”, up to the words that follow one there.
    static func named(_ out: String) -> String? {
        guard let from = out.range(of: "“"),
              let to = out.range(of: #"”(, which| and goes|, with other| is a sub)"#, options: .regularExpression, range: from.upperBound..<out.endIndex) else { return nil }
        return String(out[from.upperBound..<to.lowerBound])
    }

    /// Where it is now: read there, over that chat's text box until its turn ends, or on hold there.
    enum Place: Equatable { case there, waits, held }

    @MainActor static func place(_ text: String, in chat: AgentSession) -> Place {
        guard chat.upNext.contains(where: { $0.text.hasSuffix(text) }) else { return .there }
        return chat.upNextPaused ? .held : .waits
    }

    /// The row it became in that chat, among those in memory.
    @MainActor static func row(_ text: String, in chat: AgentSession) -> String? {
        chat.items.last { $0.kind == .user && $0.parent == nil && $0.text.contains(text) }?.id
    }

    /// That chat, at the message. A side chat is short and opens at its end.
    @MainActor static func open(_ chat: AgentSession, at text: String) {
        guard !chat.side, let row = row(text, in: chat) else { return ChatTags.open(chat) }
        ScrollMemory.open(chat.id, at: row) { ChatTags.open(chat) }
    }
}

extension ScrollMemory {
    /// A chat that is on the screen goes to this row.
    static let go = PassthroughSubject<(chat: UUID, row: String), Never>()

    /// Opens a chat at a row. One whose page is made for it starts there (TranscriptView reads `reading`); one that was there already,
    /// beside the side chat you clicked in or in a window of its own, is told.
    static func open(_ id: UUID, at row: String, _ show: () -> Void) {
        let there = AppModel.shared.selection == .session(id) && ChatWindows.shared.window(id) == nil
        if there { show(); go.send((chat: id, row: row)); return }
        top[id] = row
        reading.insert(id)
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated {
                if reading.remove(id) != nil { go.send((chat: id, row: row)) }
            }
        }
    }
}

/// The lines under a run of calls, one for each chat that got a message. More than three are one line, which a click opens: a rule
/// passed on to eight chats took eight lines.
struct SentLines: View {
    let calls: [TItem]
    let session: AgentSession
    @State private var open = SentLines.opened
    static let most = 3
    static var opened = false       // pictures

    var body: some View {
        let all = SentNotes.of(calls, in: session), many = all.count > Self.most
        if many { SentMany(notes: all, open: $open) }
        if !many || open {
            ForEach(Array(all.enumerated()), id: \.offset) { _, n in
                if let id = n.chat, let chat = AppModel.shared.sessions.session(id) { SentLine(note: n, chat: chat) } else { SentWords(note: n) }
            }
        }
    }
}

/// "Sent to 8 chats", with their names.
struct SentMany: View {
    let notes: [SentNote]
    @Binding var open: Bool
    @State private var hovering = false
    @Environment(\.readingWidth) private var width

    static func lead(_ notes: [SentNote]) -> String { "Sent to \(notes.count) chats" }
    static func names(_ notes: [SentNote]) -> String { notes.map { $0.title.clipped(48) }.joined(separator: ", ") }

    var body: some View {
        Button { withAnimation(.snappy(duration: 0.18)) { open.toggle() } } label: {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "paperplane").font(.system(size: 10.5)).foregroundStyle(Theme.text3)
                    Text(Self.lead(notes)).fontWeight(.medium).foregroundStyle(Theme.text1).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.text3).rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(hovering ? Theme.hover : Theme.soft))
                .layoutPriority(1)
                if width >= 460, !open { Text(Self.names(notes)).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail) }
            }
            .contentShape(Rectangle())
            .background(CopyMarker(text: Self.lead(notes) + ": " + Self.names(notes)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Fold them" : Self.names(notes))
        .accessibilityLabel(Self.lead(notes)).accessibilityValue(open ? "Open" : "Folded")
    }
}

struct SentLine: View {
    let note: SentNote
    /// Observed: a message can wait there first, and the chat can get another title.
    @ObservedObject var chat: AgentSession
    @State private var hovering = false

    var body: some View {
        let place = SentNotes.place(note.text, in: chat)
        Button { SentNotes.open(chat, at: note.text) } label: { SentWords(note: note, chat: chat, place: place, hovering: hovering) }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(note.text.clipped(600))
            .accessibilityLabel(note.lead + " " + note.title)
            .accessibilityHint("Opens that chat at the message")
            .contextMenu {
                Button("Open") { SentNotes.open(chat, at: note.text) }
                Button("Open in Side Panel") { AppModel.shared.openDock(.chat(chat.id)) }
            }
    }
}

/// "Sent to main chat Faster releases" as a pill, and beside it what was sent, or that it still waits.
struct SentWords: View {
    let note: SentNote
    var chat: AgentSession? = nil
    var place = SentNotes.Place.there
    var hovering = false
    @Environment(\.readingWidth) private var width

    /// What stands behind the pill. In a narrow side panel there is room only for what matters more than the words.
    static func tail(_ note: SentNote, _ place: SentNotes.Place, width: CGFloat) -> String? {
        switch place {
        case .waits: return width < 460 ? "Waits" : "Goes in when its turn ends"
        case .held: return width < 460 ? "On hold" : "On hold there until you resume it"
        case .there: return width < 460 ? nil : note.words
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: place == .there ? "paperplane" : "clock").font(.system(size: 10.5)).foregroundStyle(Theme.text3)
                Text(note.lead).foregroundStyle(Theme.text2).fixedSize()
                if let chat { Image(nsImage: ChatTags.mark(chat, size: 13)) }
                Text(note.title.clipped(48)).fontWeight(.medium).foregroundStyle(chat == nil ? Theme.text2 : Theme.text1).truncationMode(.tail)
            }
            .font(.system(size: 12.5)).lineLimit(1)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(hovering ? Theme.hover : Theme.soft))
            .layoutPriority(1)
            if let tail = Self.tail(note, place, width: width) {
                Text(tail).font(.system(size: 12)).foregroundStyle(Theme.text3).lineLimit(1).truncationMode(.tail)
            }
        }
        .contentShape(Rectangle())
        .background(CopyMarker(text: note.lead + " “" + note.title + "”"))
    }
}
