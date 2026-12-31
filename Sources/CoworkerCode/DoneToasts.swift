import AppKit
import SwiftUI

// A chat is done, or needs you, while you are in another one: a small card at the top right of the window says which, with the first
// line of its answer (26 Dec 2026). A click opens the chat. With another app in front macOS tells you instead, as before.
//
// Whatever else the app has to say for a moment (a chat archived, a bug filed, a chat on its way to the cloud) is a card of the same
// kind in the same place. Those were small pills at the pointer or at the bottom of the window, gone after two seconds (31 Dec 2026).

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
              !Goals.reached(s) else { return nil }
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

/// When a chat says that it is done. Not at the end of every turn: of 937 turns that ended in two days 525 went on by themselves later
/// (a build, a sub-chat, an alarm), each with a card that said it still waits, and half were not the first for the same message
/// (31 Dec 2026).
@MainActor
enum DoneNews {
    /// It has to stand still this long first: a message that waited, or its goal, begins the next turn within a second. 0: at once.
    static var settle = 1.5
    /// So many tool calls after it said so, it has something new to say about the same message.
    static let work = 10

    private struct Told { var about: String; var at: Date; var line: String }
    private static var told: [UUID: Told] = [:]

    static func ended(_ s: AgentSession, _ tell: @escaping @MainActor () -> Void) {
        func now() { if isOver(s), isNew(s) { tell() } }
        guard settle > 0 else { now(); return }
        Task { try? await Task.sleep(for: .seconds(settle)); now() }
    }

    /// Nothing of it goes on without you: no next turn, no message on its way, nothing running that wakes it.
    static func isOver(_ s: AgentSession) -> Bool {
        !s.state.busy && s.archivedAt == nil && !(Goals.on(s) && s.goal?.runs == true) && (s.upNext.isEmpty || s.upNextPaused)
            && !Goals.busyElsewhere(s) && !s.netComesBack && !s.limitMoving && !s.resuming && !s.goesOnSoon
    }

    /// Once for each message of yours. After that only when it needs you or broke, with other words than last time, when its goal was
    /// reached since, or when it did real work. A job's runs each count.
    static func isNew(_ s: AgentSession) -> Bool {
        let c = DoneToasts.card(s), ask = s.lastRow(where: { $0.kind == .user && $0.parent == nil && $0.meta["inherited"] != "1" })?.id ?? ""
        let about = ask + (Goals.reached(s) ? "|" + (s.goal?.ended.map { "\($0.timeIntervalSince1970)" } ?? "") : "")
        defer { told[s.id] = Told(about: about, at: Date(), line: c.line) }
        guard let last = told[s.id], last.about == about, AppModel.shared.jobs.job(thread: s) == nil else { return true }
        if c.orange, c.line != last.line { return true }
        return s.latest(400).filter { $0.kind == .tool && $0.parent == nil && $0.at > last.at }.count >= work
    }

    static func forget() { told = [:] }
}

@MainActor
final class DoneToasts: ObservableObject {
    static let shared = DoneToasts()
    static let key = "doneToasts"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    /// How many stand at once, and how long one does, in seconds: a chat's; a few words about what you just did; and such words that
    /// went wrong or can be opened. Twice what it was until build 150.
    static let most = 3
    static var stay = 12.0, short = 4.4, long = 7.0

    struct Item: Identifiable, Equatable {
        let id = UUID()
        /// The chat it is about, which a click opens.
        var chat: UUID?
        /// Its project, whose icon the card shows; nil for a chat in no project.
        var project: Workspace?
        var title: String
        var line: String
        /// It ended in an error, or with a question to you: orange, as its dot.
        var stopped = false
        var asks = false
        /// It reached its goal, or it went well: green.
        var goal = false
        /// Not a chat that is done but something the app says: with this sign in the icon's place.
        var symbol: String?
        /// What a click opens, if not the chat.
        var url: URL?
        /// In the chat window it was said in; nil: in the main one.
        var window: UUID?
        var stay = 12.0
        /// When it goes; nil while the pointer is on the cards.
        var until: Date?
        /// It is on its way out: no longer one of `items`, and drawn until it is out of sight.
        var leaves = false
        var orange: Bool { stopped || asks }
        var word: String { stopped ? "Stopped" : asks ? "Asks" : goal ? Needs.done.rawValue : "Done" }
    }

    /// The newest first.
    private(set) var items: [Item] = [] { didSet { draw() } }
    /// What the window draws: those, and the ones on their way out. A card slides out by itself, and is taken from the window afterwards, in a
    /// step of its own. Taken from it at once, one whose chat was opened in the same moment stood there for good, over the side panel, with its
    /// time run out (31 Dec 2026).
    @Published private(set) var shown: [Item] = []
    private static let out = 0.35
    /// While the pointer is on them none goes.
    private(set) var held = false
    private var timers: [UUID: Task<Void, Never>] = [:]

    /// Whether a chat that is done says so here: not the one you look at, nor one whose answer goes to another chat's agent (until
    /// you write in it), nor one with work left running, which isn't done.
    /// `asks`: it waits for you, whatever else it has running.
    static func fits(_ s: AgentSession, open: UUID?, windows: Set<UUID>, asks: Bool = false) -> Bool {
        !s.quiet && !s.side && s.kind != .fan && (!s.startedByAgent || s.yours) && !s.isDraft && s.archivedAt == nil && (asks || s.background == 0) && s.id != open && !windows.contains(s.id)
    }

    /// The first line of an answer that says something, without its marks and the addresses of its links. A table's head says nothing.
    static func line(_ text: String) -> String {
        let lines = NextSteps.split(text).text.components(separatedBy: "\n").map(\.trimmed).filter { l in
            !l.isEmpty && !l.hasPrefix("<") && !l.hasPrefix("```") && !l.hasPrefix("|") && l.contains(where: \.isLetter)
        }
        // "The three ways:" is no news either, with something after it.
        let first = lines.first { !$0.hasSuffix(":") && !$0.hasSuffix(":**") } ?? lines.first ?? ""
        return ChatTags.plain(first).replacingOccurrences(of: #"!?\[([^\]\n]+)\]\((?:[^()\n]++|\([^()\n]*\))*+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"^(#+|[-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression).clipped(160)
    }

    /// What a chat that stands still has to say: its question, what broke, or the first line of its answer; with none, the goal it reached.
    static func card(_ s: AgentSession) -> Item {
        let error = s.endedInError, stopped = error != nil || s.state.isFailed, question = stopped ? nil : PlainQuestion.of(s)
        let reached = !stopped && question == nil && Goals.reached(s)
        var line = question?.clipped(160) ?? Self.line(error?.text ?? Goals.answer(s)?.text ?? "")
        if line.isEmpty, reached { line = (s.goal?.text ?? "").clipped(160) }
        return Item(chat: s.id, project: AppModel.shared.project(of: s), title: s.title, line: line, stopped: stopped, asks: question != nil, goal: reached, stay: Self.stay)
    }

    /// `card`: false where the list shows it already (Finished.swift); it is only said aloud then, for VoiceOver.
    func done(_ s: AgentSession, card: Bool = true) { tell(s, Self.card(s), card: card) }

    /// It can't go on without you: what it asks for, or why it stopped.
    func needs(_ s: AgentSession, _ words: String, stopped: Bool = false, card: Bool = true) {
        var i = Self.card(s)
        (i.line, i.stopped, i.asks, i.goal) = (words.replacingOccurrences(of: "\n", with: " ").clipped(160), stopped, !stopped, false)
        tell(s, i, card: card)
    }

    private func tell(_ s: AgentSession, _ item: Item, card: Bool) {
        guard Self.on, Self.fits(s, open: Unread.openId, windows: Set(ChatWindows.shared.open), asks: item.asks) else { return }
        // One card for a chat, its newest.
        for old in items where old.chat == s.id { drop(old.id) }
        if card { add(item) }
        aloud(item.word + ": " + s.title)
    }

    /// Something the app says for a moment, about what you just did. `went`: true well, false not, nil neither.
    func say(_ title: String, _ line: String, symbol: String, went: Bool? = nil, chat: UUID? = nil, url: URL? = nil) {
        if let chat { for old in items where old.chat == chat { drop(old.id) } }
        // Said again, it is said once.
        for old in items where old.symbol == symbol && old.title == title && old.line == line { drop(old.id) }
        add(Item(chat: chat, title: title, line: line, stopped: went == false, goal: went == true, symbol: symbol, url: url,
                 window: ChatWindows.shared.chat(of: NSApp.keyWindow), stay: went == false || url != nil ? Self.long : Self.short))
        aloud(title + ". " + line)
    }

    static let old = ProcessInfo.processInfo.environment["TOAST_OLD"] != nil, trace = ProcessInfo.processInfo.environment["TOAST_TRACE"] != nil
    static func note(_ s: @autoclosure () -> String) { if trace { print("~ \(String(format: "%.3f", CACurrentMediaTime())) \(s())") } }
    private func draw() {
        if Self.old { if shown != items { shown = items }; Self.note("list \(shown.map(\.title))"); return }
        defer { Self.note("list \(shown.map { $0.title + ($0.leaves ? " leaves" : "") })") }
        var next = items.filter { i in !shown.contains { $0.id == i.id } }
        for old in shown {
            if let i = items.first(where: { $0.id == old.id }) { next.append(i); continue }
            var o = old
            o.leaves = true
            next.append(o)
            if !old.leaves { away(old.id) }
        }
        if next != shown { shown = next }
    }

    private func away(_ id: UUID) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.out))
            self?.shown.removeAll { $0.id == id }
        }
    }

    private func add(_ item: Item) {
        withAnimation(.snappy(duration: 0.25)) { items = Array(([item] + items).prefix(Self.most)) }
        for id in timers.keys where !items.contains(where: { $0.id == id }) { timers[id]?.cancel(); timers[id] = nil }
        if !held { go(item.id) }
    }

    private func aloud(_ words: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func go(_ id: UUID) {
        guard let k = items.firstIndex(where: { $0.id == id }) else { return }
        let stay = items[k].stay
        timers[id]?.cancel()
        items[k].until = Date().addingTimeInterval(stay)
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(stay))
            if !Task.isCancelled { self?.drop(id) }
        }
    }

    func drop(_ id: UUID) {
        Self.note("drop \(items.first { $0.id == id }?.title ?? "none")")
        timers[id]?.cancel(); timers[id] = nil
        guard items.contains(where: { $0.id == id }) else { return }
        withAnimation(.snappy(duration: 0.2)) { items.removeAll { $0.id == id } }
        if items.isEmpty { held = false }
    }

    /// The pointer is on them: none goes, and each has its whole time again once it leaves.
    func hold(_ on: Bool) {
        guard on != held else { return }
        held = on
        if on {
            timers.values.forEach { $0.cancel() }; timers = [:]
            for k in items.indices { items[k].until = nil }
        } else { for i in items { go(i.id) } }
    }

    func open(_ item: Item) {
        drop(item.id)
        if let u = item.url { Browsers.open(u); return }
        guard let chat = item.chat, let s = AppModel.shared.sessions.session(chat) else { return }
        if item.window != nil || ChatWindows.shared.window(chat) != nil { ChatTags.open(s) } else { AppModel.shared.selection = .session(chat) }
    }

    /// The chat was opened some other way: its card has said what it had to.
    func seen(_ chat: UUID) { for i in items where i.chat == chat { drop(i.id) } }

    func clear() { for i in items { drop(i.id) } }
}

/// The cards, at the window's top right under the page's own buttons. `window`: the chat whose own window it is.
struct DoneToastStack: View {
    var window: UUID? = nil
    @ObservedObject private var toasts = DoneToasts.shared
    @ObservedObject private var windows = ChatWindows.shared

    var body: some View {
        let _ = DoneToasts.note("draws \(toasts.shown.map(\.title))")
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(toasts.shown.filter { $0.window.flatMap { windows.open.contains($0) ? $0 : nil } == window }) { i in
                DoneToastCard(item: i).padding(.bottom, 8)
                    // The ones under it move up while it goes.
                    .frame(height: i.leaves ? 0 : nil, alignment: .top)
                    .offset(x: i.leaves ? DoneToastCard.width + 40 : 0).opacity(i.leaves ? 0 : 1)
                    .allowsHitTesting(!i.leaves).accessibilityHidden(i.leaves)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: DoneToasts.old ? .move(edge: .trailing).combined(with: .opacity) : .identity))
            }
        }
        .onHover { toasts.hold($0) }
        .padding(.top, Theme.topLine + 8).padding(.trailing, 14)
    }
}

struct DoneToastCard: View {
    static let width: CGFloat = 300
    let item: DoneToasts.Item
    @State private var hovering = false

    private var color: Color { item.orange ? Theme.needsYou : item.goal ? Theme.done : item.symbol == nil ? Theme.accent : Theme.text2 }

    /// The project's icon with the dot in its corner, as in the column of projects (RailProjects). A chat in no project, and what the
    /// app says, has a sign on a tile of the same size.
    @ViewBuilder private var mark: some View {
        let side = RailProjects.tile
        if let symbol = item.symbol {
            sign(symbol, color)
        } else {
            Group { if let w = item.project { ProjectIconTile(workspace: w, side: side) } else { sign("bubble.left.fill", Theme.text2) } }
                .clipShape(TileBite(open: true), style: FillStyle(eoFill: true))
                .overlay { RailDot(color: color, size: 9).position(TileBite.dot) }
                .frame(width: side, height: side)
        }
    }

    private func sign(_ symbol: String, _ color: Color) -> some View {
        let side = RailProjects.tile
        return Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(color).frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.29, style: .continuous).fill(Color.primary.opacity(0.07)))
    }

    private var opens: String? {
        if let u = item.url { return "Open \(u.host ?? "the page")" }
        guard item.chat != nil else { return nil }
        return item.project.map { "Open this chat in \($0.name)" } ?? "Open this chat"
    }

    private var said: String {
        if item.symbol != nil { return item.title + ". " + item.line }
        let place: String = item.project.map { ", in " + $0.name } ?? ""
        return item.word + ": " + item.title + place
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text1).lineLimit(1)
            Text(item.line.isEmpty ? item.word : item.line).font(.system(size: 12)).foregroundStyle(Theme.text2)
                .lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous), edge: Double = hovering ? 0.2 : 0.1
        return HStack(alignment: .center, spacing: 11) { mark; words; Spacer(minLength: 14) }
            .padding(EdgeInsets(top: 11, leading: 11, bottom: 14, trailing: 10))
            .frame(width: Self.width, alignment: .leading)
            .overlay(alignment: .bottom) {
                RunDown(until: item.until, stay: item.stay, tint: color).frame(height: 2)
                    .padding(EdgeInsets(top: 0, leading: 12, bottom: 5, trailing: 12)).accessibilityHidden(true)
            }
            .background(VisualEffect(material: .popover))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(edge)))
            .contentShape(Rectangle())
    }

    private var cross: some View {
        Button { DoneToasts.shared.drop(item.id) } label: {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.text2).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Close").accessibilityLabel("Close").padding(3)
    }

    var body: some View {
        Button { DoneToasts.shared.open(item) } label: { face }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
            .overlay(alignment: .topTrailing) { if hovering { cross } }
            .onHover { hovering = $0 }
            .help(opens ?? "")
            .accessibilityLabel(said)
    }
}

/// The time a card has left: a line that runs down to nothing, from the right. Full while the pointer is on the cards.
/// In Core Animation, so it costs the app nothing.
struct RunDown: NSViewRepresentable {
    var until: Date?
    var stay: Double
    var tint: Color
    func makeNSView(context: Context) -> Line { Line() }
    func updateNSView(_ v: Line, context: Context) { v.set(until, stay, NSColor(tint)) }

    final class Line: NSView {
        private let bar = CALayer()
        private var until: Date?, stay = 1.0, tint = NSColor.clear, begun = false

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            bar.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer?.addSublayer(bar)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// How much of it is left at `now`, from 1 to 0.
        nonisolated static func left(_ until: Date?, _ stay: Double, _ now: Date = Date()) -> Double {
            until.map { min(1, max(0, $0.timeIntervalSince(now) / max(stay, 0.01))) } ?? 1
        }

        func set(_ until: Date?, _ stay: Double, _ tint: NSColor) {
            let runs = !begun || until != self.until || stay != self.stay, paints = tint != self.tint
            (self.until, self.stay, self.tint, begun) = (until, stay, tint, true)
            if paints { paint() }
            if runs { run() }
        }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer?.cornerRadius = bounds.height / 2
            bar.bounds = bounds
            bar.position = CGPoint(x: 0, y: bounds.midY)
            CATransaction.commit()
        }
        override func viewDidChangeEffectiveAppearance() { paint() }

        private func paint() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                bar.backgroundColor = tint.withAlphaComponent(0.85).cgColor
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
                CATransaction.commit()
            }
        }

        private func run() {
            let from = until == nil ? (bar.presentation()?.value(forKeyPath: "transform.scale.x") as? Double ?? 1) : Self.left(until, stay)
            let to = until == nil ? 1.0 : 0.0
            let a = CABasicAnimation(keyPath: "transform.scale.x")
            (a.fromValue, a.toValue) = (from, to)
            a.duration = until == nil ? 0.2 : max(0.01, from * stay)
            a.timingFunction = CAMediaTimingFunction(name: until == nil ? .easeOut : .linear)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            bar.setValue(to, forKeyPath: "transform.scale.x")
            CATransaction.commit()
            bar.add(a, forKey: "left")
        }
    }
}
