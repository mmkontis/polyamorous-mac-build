import AppKit
import SwiftUI

// A chat is done while you are in another one: a small card at the top right of the window says which, with the first line of its
// answer (Minas, 26 Dec 2026). A click opens the chat. With another app in front macOS tells you instead, as before.

/// The mark of a chat at work: a white dot (near black on a light sidebar) that slowly fades and comes back, as Claude Code's.
/// In Core Animation, so it costs the app nothing; it holds still when the Mac shows less motion. `faint`: only chats under it work.
struct WorkingDot: View {
    var faint = false
    /// Once down and up again, in seconds. All of them breathe together.
    static let round = 2.6
    var body: some View {
        Pulse(tint: faint ? Theme.text2 : Theme.text1).frame(width: 7, height: 7)
            .accessibilityElement().accessibilityLabel(faint ? "Sub-chats working" : "Working")
    }

    private struct Pulse: NSViewRepresentable {
        var tint: Color
        func makeNSView(context: Context) -> LayerAnimView { LayerAnimView(kind: .dot, tint: NSColor(tint)) }
        func updateNSView(_ v: LayerAnimView, context: Context) { v.tint = NSColor(tint) }
    }
}

/// A chat that stands still although it isn't done, and doesn't ask anything either: what stopped it, in words. Nil when nothing did.
@MainActor
enum Stopped {
    static func why(_ s: AgentSession, unread: Bool = false) -> String? {
        guard s.state == .idle, !s.quiet, s.archivedAt == nil else { return nil }
        // At a usage limit: it goes on by itself, or sends your message then.
        if s.held != nil { return s.banner ?? "Stopped at a usage limit. It goes on by itself" }
        if s.netPaused { return "Stopped: the network went away. It goes on by itself" }
        if s.upNextPaused, !s.upNext.isEmpty { return s.upNext.count == 1 ? "Stopped, with 1 message waiting" : "Stopped, with \(s.upNext.count) messages waiting" }
        if let g = s.goal, Goals.on(s), g.state == .paused, !g.word.isEmpty, !Goals.byYou.contains(g.word) { return "Stopped on the way to its goal: " + g.word }
        // Until you have looked: after that it is an old error in an old chat.
        if unread, let e = s.endedInError { return "Stopped: " + e.text.replacingOccurrences(of: "\n", with: " ").trimmed.clipped(160) }
        return nil
    }
}

/// What a chat asks you in plain words at the end of its answer ("Shall I ship it?", "Needs you: a key"): it waits for you as much as
/// with a card. The same rule as in Needs you (NeedsYouScan); an agent's own sub-chats ask that agent, until you write in one.
@MainActor
enum PlainQuestion {
    static func of(_ s: AgentSession) -> String? {
        guard s.state == .idle, !s.quiet, !s.side, !s.startedByAgent || s.yours, s.kind != .fan, s.archivedAt == nil, !(Goals.on(s) && s.goal?.runs == true),
              let last = s.lastRow(where: { $0.parent == nil && ![TItem.Kind.note, .result, .thinking].contains($0.kind) }), last.kind == .assistant,
              !Goals.reached(s, said: last.at) else { return nil }
        // The list asks for every chat that is done each time it is drawn: an answer is read once.
        let size = last.text.utf8.count
        if let r = read[s.id], r.row == last.id, r.size == size { return r.asks }
        if read.count > 400 { read = [:] }
        let asks = NeedsYouScan.asks(NextSteps.split(last.text).text)
        read[s.id] = (last.id, size, asks)
        return asks
    }
    private static var read: [UUID: (row: String, size: Int, asks: String?)] = [:]
}

@MainActor
final class DoneToasts: ObservableObject {
    static let shared = DoneToasts()
    static let key = "doneToasts"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// How many stand at once, and how long one does.
    static let most = 3
    static var stay = 6.0

    struct Item: Identifiable, Equatable {
        let id = UUID()
        var chat: UUID
        /// Its project, whose icon the card shows; nil for a chat in no project.
        var project: Workspace?
        var title: String
        var line: String
        /// It ended in an error, or with a question to you: orange, as its dot.
        var stopped = false
        var asks = false
        /// It reached its goal: green.
        var goal = false
        var orange: Bool { stopped || asks }
        var word: String { stopped ? "Stopped" : asks ? "Asks" : goal ? Needs.done.rawValue : "Done" }
    }

    /// The newest first.
    @Published private(set) var items: [Item] = []
    /// While the pointer is on them none goes.
    private(set) var held = false
    private var timers: [UUID: Task<Void, Never>] = [:]

    /// Whether a chat that is done says so here: not the one you look at, nor one whose answer goes to another chat's agent (until
    /// you write in it), nor one with work left running, which isn't done.
    static func fits(_ s: AgentSession, open: UUID?, windows: Set<UUID>) -> Bool {
        !s.quiet && !s.side && s.kind != .fan && (!s.startedByAgent || s.yours) && !s.isDraft && s.archivedAt == nil && s.background == 0 && s.id != open && !windows.contains(s.id)
    }

    /// The first line of an answer that says something, without its marks.
    static func line(_ text: String) -> String {
        let first = NextSteps.split(text).text.components(separatedBy: "\n").map(\.trimmed).first { l in
            !l.isEmpty && !l.hasPrefix("<") && !l.hasPrefix("```") && l.contains(where: \.isLetter)
        } ?? ""
        return ChatTags.plain(first).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"^(#+|[-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression).clipped(160)
    }

    /// `card`: false where the list shows it already (Finished.swift); it is only said aloud then, for VoiceOver.
    func done(_ s: AgentSession, card: Bool = true) {
        guard Self.on, Self.fits(s, open: Unread.openId, windows: Set(ChatWindows.shared.open)) else { return }
        let error = s.endedInError
        let said = error?.text ?? Goals.answer(s)?.text ?? ""
        let stopped = error != nil || s.state.isFailed, question = stopped ? nil : PlainQuestion.of(s)
        let item = Item(chat: s.id, project: AppModel.shared.project(of: s), title: s.title, line: question?.clipped(160) ?? Self.line(said), stopped: stopped, asks: question != nil, goal: !stopped && question == nil && Goals.reached(s))
        // One card for a chat, its newest.
        for old in items where old.chat == s.id { drop(old.id) }
        if card {
            withAnimation(.snappy(duration: 0.25)) { items = Array(([item] + items).prefix(Self.most)) }
            for id in timers.keys where !items.contains(where: { $0.id == id }) { timers[id]?.cancel(); timers[id] = nil }
            if !held { go(item.id) }
        }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: item.word + ": " + s.title, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func go(_ id: UUID) {
        timers[id]?.cancel()
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.stay))
            if !Task.isCancelled { self?.drop(id) }
        }
    }

    func drop(_ id: UUID) {
        timers[id]?.cancel(); timers[id] = nil
        guard items.contains(where: { $0.id == id }) else { return }
        withAnimation(.snappy(duration: 0.2)) { items.removeAll { $0.id == id } }
        if items.isEmpty { held = false }
    }

    func hold(_ on: Bool) {
        guard on != held else { return }
        held = on
        if on { timers.values.forEach { $0.cancel() }; timers = [:] } else { for i in items { go(i.id) } }
    }

    func open(_ item: Item) {
        drop(item.id)
        guard AppModel.shared.sessions.session(item.chat) != nil else { return }
        AppModel.shared.selection = .session(item.chat)
    }

    /// The chat was opened some other way: its card has said what it had to.
    func seen(_ chat: UUID) { for i in items where i.chat == chat { drop(i.id) } }

    func clear() { for i in items { drop(i.id) } }
}

/// The cards, at the window's top right under the page's own buttons.
struct DoneToastStack: View {
    @ObservedObject private var toasts = DoneToasts.shared
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(toasts.items) { DoneToastCard(item: $0).transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
        .onHover { toasts.hold($0) }
        .padding(.top, Theme.topLine + 8).padding(.trailing, 14)
    }
}

struct DoneToastCard: View {
    static let width: CGFloat = 300
    let item: DoneToasts.Item
    @State private var hovering = false

    /// The project's icon with the dot in its corner, as in the column of projects (RailProjects); without a project the dot alone.
    @ViewBuilder private var mark: some View {
        let color = item.orange ? Theme.needsYou : item.goal ? Theme.done : Theme.accent
        if let w = item.project {
            ProjectIconTile(workspace: w, side: RailProjects.tile)
                .clipShape(TileBite(open: true), style: FillStyle(eoFill: true))
                .overlay { RailDot(color: color, size: 9).position(TileBite.dot) }
                .frame(width: RailProjects.tile, height: RailProjects.tile)
        } else {
            Circle().fill(color).frame(width: 8, height: 8)
        }
    }

    var body: some View {
        Button { DoneToasts.shared.open(item) } label: {
            HStack(alignment: .center, spacing: 11) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
                    Text(item.line.isEmpty ? item.word : item.line).font(.system(size: 12)).foregroundStyle(Theme.text2).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 14)
            }
            .padding(.leading, item.project == nil ? 13 : 11).padding(.trailing, 10).padding(.vertical, 11)
            .frame(width: Self.width, alignment: .leading)
            .background(VisualEffect(material: .popover))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(hovering ? 0.2 : 0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button { DoneToasts.shared.drop(item.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text2).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Close").accessibilityLabel("Close").padding(3)
            }
        }
        .onHover { hovering = $0 }
        .help(item.project.map { "Open this chat in \($0.name)" } ?? "Open this chat")
        .accessibilityLabel(item.word + ": " + item.title + (item.project.map { ", in " + $0.name } ?? ""))
    }
}
