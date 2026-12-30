import AppKit
import SwiftUI

// Finished: the chats that are done, of every project, in one part at the top of the list, so you go from one to the next without
// looking for them (Minas, 27 Dec 2026, the third of four designs in ~/Projects/Polyamorous/research/finished-sessions). A chat stands
// here in place of under its project from the end of its turn until you write in it or put it away (×). One you have read goes back by
// itself a day after its turn ended, or sooner when there are more than seven. It is the same with one project shown: this part has
// them all, until a click on All beside its name keeps it to that project (FinishedScope, 28 Dec 2026). Clear, at its right, puts away
// every one you have read at once (28 Dec 2026).
//
// A chat that stopped for an answer or an OK of yours stands here too, over the others, with a pill that says so in place of the orange
// dot (Minas, 28 Dec 2026). It keeps the pill when you have looked, until you answer or put it away; Clear leaves it.
// One that reached its goal waits for nothing: a green pill says so, and it stands and goes like any chat that is done.
//
// Nothing is ever out of sight: what doesn't fit, and everything while the part is folded, stands under its project as before. Pinned
// chats and sub-chats keep their places. While a chat's row comes up here it needs no card at the window's top right (DoneToasts).

@MainActor
final class FinishedChats: ObservableObject {
    static let shared = FinishedChats()
    nonisolated static let foldKey = "finishedFolded", awayKey = "finishedAway", hereKey = "finishedHere"
    /// How many stand here before "Show more", and how long one stays that you have read.
    nonisolated static let most = 7
    nonisolated static let day: TimeInterval = 86_400

    /// Folded with a click on its name, kept for the next launch.
    @Published private(set) var folded: Bool
    /// With one project shown only its chats, kept for the next launch. The others stand under their projects.
    @Published private(set) var here: Bool
    /// The project the list kept to last.
    private var scope: UUID?
    /// "Show more" was clicked: all of them, until the app is closed.
    @Published private(set) var all = false
    /// When a chat was put away: it is here again after its next turn.
    private(set) var away: [UUID: Date]
    /// What the list showed last. Under the pointer it stays that: a row that moves takes the wrong click.
    private var last: [UUID]?
    /// Rows that came in while the list was there, and when: they are blue for a moment (FinishedWash).
    private var came: [UUID: Date] = [:]
    private let store: UserDefaults

    init(_ d: UserDefaults = .standard) {
        store = d
        folded = d.bool(forKey: Self.foldKey)
        here = d.bool(forKey: Self.hereKey)
        away = Dictionary(uniqueKeysWithValues: ((d.dictionary(forKey: Self.awayKey) as? [String: Double]) ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, Date(timeIntervalSince1970: v)) } })
    }

    // MARK: which

    struct Row: Equatable {
        var id: UUID
        var ended: Date
        var unread: Bool
        /// It is the open chat, and stood here when you opened it.
        var open = false
        /// It needs something from you.
        var waits = false
    }

    /// What waits for you first, then the last to finish. Read ones leave after a day, and make room for the others, the oldest first.
    nonisolated static func pick(_ rows: [Row], now: Date) -> [UUID] {
        var live = rows.filter { $0.unread || $0.open || now.timeIntervalSince($0.ended) < day }
            .sorted { $0.waits != $1.waits ? $0.waits : $0.ended != $1.ended ? $0.ended > $1.ended : $0.id.uuidString < $1.id.uuidString }
        while live.count > most, let i = live.lastIndex(where: { !$0.unread && !$0.open && !$0.waits }) { live.remove(at: i) }
        return live.map(\.id)
    }

    /// Whether a chat has its place here once it is done: one of yours, on its own in a project of the list.
    static func fits(_ s: AgentSession) -> Bool {
        guard s.parentId == nil, !s.pinned, stopped(s) ? !s.side && !s.isDraft && s.kind != .fan && s.archivedAt == nil : DoneToasts.fits(s, open: nil, windows: []) else { return false }
        let m = AppModel.shared, home = m.project(of: s)
        return home?.isAssistant != true && home?.isArchived != true && !m.jobs.owns(s)
    }

    /// Its turn is over, and nothing goes on by itself: no goal, no sub-chat at work, nothing that waits for a limit or the network.
    static func isDone(_ s: AgentSession) -> Bool {
        guard !s.state.busy, s.background == 0, s.held == nil, !s.netPaused, !s.goesOnSoon, !(Goals.on(s) && s.goal?.runs == true) else { return false }
        let o = s.outline
        return o.lastEndAt != nil && !o.looksCut && !CloudHandoff.shared.inCloud(s) && SidebarOrder.shared.workingBelow(s.id) == 0
    }

    /// It stands still in the middle of its work until you answer: itself, or a chat under it while it does nothing.
    static func stopped(_ s: AgentSession) -> Bool {
        !s.quiet && (s.state == .waiting || !Working.isWorking(s) && !s.goesOnSoon && shared.below[s.id] != nil)
    }

    /// The chats with one under them that stands still for you, and since when. As of the last `list`.
    private(set) var below: [UUID: Date] = [:]
    private func lookBelow() {
        let store = AppModel.shared.sessions
        var out: [UUID: Date] = [:]
        for s in store.sessions where s.parentId != nil && s.state == .waiting && !s.quiet && !s.side && s.archivedAt == nil {
            let at = s.waitingSince ?? s.lastWorked
            var up = store.session(s.parentId), hops = 0
            while let p = up, hops < 64 { out[p.id] = max(out[p.id] ?? at, at); up = store.session(p.parentId); hops += 1 }
        }
        below = out
    }

    /// What it needs from you, here: also when you have read the question.
    /// A chat under it says so in a row of its own, unless that is folded away.
    static func needs(_ s: AgentSession, folded: Bool = true) -> Needs? { Needs.of(s, unread: true) ?? (folded && stopped(s) ? .you : nil) }

    /// When it came to stand still.
    private func at(_ s: AgentSession) -> Date { max(s.lastWorked, s.waitingSince ?? .distantPast, below[s.id] ?? .distantPast) }

    private func putAway(_ s: AgentSession) -> Bool { away[s.id].map { $0 >= at(s) } ?? false }

    /// The ones that may stand here. What costs least first: of hundreds of chats most are old and read.
    private func done(_ roots: [AgentSession], _ now: Date) -> [AgentSession] {
        let open = Unread.openId
        lookBelow()
        return roots.filter {
            (Self.stopped($0) || !$0.state.busy && (now.timeIntervalSince($0.lastWorked) < Self.day || $0.id == open || Unread.isUnread($0)) && Self.isDone($0)) && !putAway($0) && Self.fits($0)
        }
    }

    /// You have something to look at in it.
    static func isNew(_ s: AgentSession) -> Bool { Unread.isUnread(s) || stopped(s) }

    /// Nothing in it is new to you, nor in a chat under it, and it needs nothing: Clear takes it.
    static func isRead(_ s: AgentSession) -> Bool { !isNew(s) && SidebarOrder.shared.unreadBelow(s.id) == 0 && needs(s) == nil }

    private static func isIn(_ s: AgentSession, _ project: UUID?) -> Bool { project == nil || AppModel.shared.workspaces.workspace(of: s)?.id == project }

    /// The chats to show, and how many more there are. `roots`: every chat that stands on its own; `project`: the one shown alone.
    /// `elsewhere`: it keeps to that project, which has none, and others do: its name stays, with the way back to all of them.
    func list(_ roots: [AgentSession], in project: Workspace? = nil, now: Date = Date()) -> (chats: [AgentSession], more: Int, elsewhere: Bool) {
        let only = here ? project?.id : nil
        // Another project's: nothing of the list before it holds still under the pointer.
        if only != scope { (scope, last) = (only, nil) }
        let open = Unread.openId, was = last ?? []
        let every = done(roots, now), mine = only == nil ? every : every.filter { Self.isIn($0, only) }
        func pick(_ list: [AgentSession]) -> [UUID] {
            Self.pick(list.map { Row(id: $0.id, ended: at($0), unread: Self.isNew($0), open: $0.id == open && was.contains($0.id), waits: Self.needs($0) != nil) }, now: now)
        }
        let ids = pick(mine)
        var show = all ? ids : Array(ids.prefix(Self.most))
        let byId = Dictionary(roots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if SidebarOrder.shared.hovering, last != nil {
            show = was.filter { byId[$0].map { !$0.pinned && $0.archivedAt == nil && !putAway($0) } ?? false }
        } else if last != nil {
            for id in show where !was.contains(id) { if let s = byId[id], Self.isNew(s) { came[id] = now } }
        }
        last = show
        let chats = show.compactMap { byId[$0] }
        return (chats, max(0, ids.count - show.count), chats.isEmpty && only != nil && !pick(every).isEmpty)
    }

    /// A row that is new here, for a moment.
    func isNew(_ id: UUID) -> Bool { came[id].map { Date().timeIntervalSince($0) < 1.5 } ?? false }

    // MARK: what you do

    /// Back under its project, and read.
    func putAway(_ s: AgentSession) { putAway([s]) }

    /// All you have read (of the project it keeps to), also those that seven left no room for: they would come up in place of the ones that go.
    func clear(_ roots: [AgentSession]? = nil) { putAway(done(roots ?? AppModel.shared.sessions.roots, Date()).filter { Self.isIn($0, scope) && Self.isRead($0) }) }

    private func putAway(_ list: [AgentSession]) {
        guard !list.isEmpty else { return }
        away = away.filter { Date().timeIntervalSince($0.value) < Self.day }
        for s in list {
            let at = max(Date(), s.lastWorked)
            away[s.id] = at
            NeedsYouIndex.shared.markSeen(s.id, at: at)
        }
        store.set(Dictionary(uniqueKeysWithValues: away.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }), forKey: Self.awayKey)
        withAnimation(.snappy(duration: 0.2)) { objectWillChange.send() }
        SidebarOrder.shared.noteActivity()
    }

    func toggle() {
        last = nil
        withAnimation(.snappy(duration: 0.2)) { folded.toggle() }
        if folded { store.set(true, forKey: Self.foldKey) } else { store.removeObject(forKey: Self.foldKey) }
    }

    func toggleAll() {
        last = nil
        withAnimation(.snappy(duration: 0.2)) { all.toggle() }
    }

    /// Of every project, or only of the one shown.
    func toggleHere() {
        last = nil
        withAnimation(.snappy(duration: 0.2)) { here.toggle() }
        if here { store.set(true, forKey: Self.hereKey) } else { store.removeObject(forKey: Self.hereKey) }
    }

    /// It stands here now (the row's menu and its ×).
    func holds(_ s: AgentSession) -> Bool { !folded && last?.contains(s.id) == true }

    /// The chat that just finished comes up here, in sight: no card has to say it too.
    func tells(_ s: AgentSession) -> Bool {
        let m = AppModel.shared
        return !folded && m.showSidebar && m.railPage == .chats && Self.fits(s) && (!here || Self.isIn(s, m.projectFocus))
    }

    /// For the checks: as after a launch.
    func forget() { last = nil; came = [:]; away = [:]; all = false; store.removeObject(forKey: Self.awayKey) }
    func forgetAway(_ s: AgentSession) { away[s.id] = nil }
}

// MARK: - What it needs

/// What a chat that stands still needs from you, in the words of its pill; or that it needs nothing: its goal is reached.
enum Needs: String {
    case answer = "Asks you", ok = "Needs OK", you = "Needs you", done = "Goal done"

    /// In green, where the blue dot was: it reached its goal. In Finished also when you have read it. Whatever else the row has to say
    /// (work under it, an error, an open pull request) goes before it.
    @MainActor static func reached(_ s: AgentSession, sign: RowSign?, unread: Bool, finished: Bool) -> Needs? {
        guard !s.quiet, unread ? sign == .unread : finished && sign == nil, Goals.reached(s) else { return nil }
        return .done
    }

    /// `unread`: a question in plain words at the end of its answer counts, as long as you haven't looked (in Finished, also after).
    @MainActor static func of(_ s: AgentSession, unread: Bool) -> Needs? {
        guard !s.quiet, s.archivedAt == nil else { return nil }
        if s.state == .waiting { return s.lastRow { $0.kind == .permission && $0.status == "pending" }.flatMap(AskForm.read) == nil ? .ok : .answer }
        if s.hasOpenQuestion { return .answer }
        guard s.state == .idle, s.background == 0, !s.goesOnSoon, !CloudHandoff.shared.inCloud(s) else { return nil }
        let blocked = Goals.on(s) && s.goal?.state == .blocked
        if blocked || unread, let q = PlainQuestion.of(s) { return q.hasSuffix("?") || q.hasSuffix(";") || q.hasSuffix("\u{37E}") ? .answer : .you }
        return blocked || AppModel.shared.jobs.waitsForYou(s) ? .you : nil
    }
}

extension Theme {
    /// The green of what is done, as small words.
    static let doneInk = adaptive(light: hex(0x186236), dark: hex(0x7FD8A2))
}

/// At the end of a chat's row, where the dot was: orange when it needs you, green when its goal is reached.
struct NeedsPill: View {
    let need: Needs
    /// The dot's orange can't be read as small words on a light list.
    private static let ink = Theme.adaptive(light: Theme.hex(0x9C4F0A), dark: Theme.hex(0xF4AE6C))
    var body: some View {
        Text(need.rawValue).font(.system(size: 10.5, weight: .medium)).foregroundStyle(need == .done ? Theme.doneInk : Self.ink).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).frame(height: 17).background(Capsule().fill((need == .done ? Theme.done : Theme.needsYou).opacity(0.2)))
    }
}

// MARK: - Its rows

extension SidebarLine {
    /// The room before a title: a sign's, or none where a chat has one of its own.
    @MainActor var inset: CGFloat { done && !own ? 26 : sign ? 0 : Slim.inset }
}

/// The part's name: a click folds it. Folded, it says how many you haven't read; open, Clear is at its right while there is one you have.
struct FinishedName: View {
    let open: Bool
    var unread = 0
    /// How many of the chats shown you have read.
    var read = 0
    /// With one project shown: whether it keeps to that one. nil: all are shown, and there is nothing to choose.
    var only: Bool? = nil
    /// In the full bar, which has margins of its own.
    var full = false
    @State private var hovering = false

    var body: some View {
        let line = HStack(spacing: 4) {
            if full { Text("Finished") } else { Text("Finished").font(Slim.name) }
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
            if open, let only { FinishedScope(only: only) }
            Spacer(minLength: 4)
            if !open, unread > 0 { Text("\(unread)").font(.system(size: 11).monospacedDigit()).frame(width: Slim.end) }
            if open, read > 0 { FinishedClear(read: read).padding(.trailing, full ? 8 : 0) }
        }
        .foregroundStyle(hovering ? Theme.text1 : full ? Theme.text3 : Theme.text2)

        Group {
            if full { line } else { line.padding(.leading, Slim.text).padding(.trailing, Slim.side).frame(height: 22).padding(.top, Slim.over) }
        }
        .contentShape(Rectangle())
        .modifier(SlimHover(on: $hovering))
        .onTapGesture { FinishedChats.shared.toggle() }
        .help(open ? "Leave finished chats under their projects" : only == true ? "Show this project's finished chats here" : "Show finished chats of every project here")
        .accessibilityElement(children: .combine).accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(open ? "Shown" : unread == 0 ? "Hidden" : "Hidden, \(unread) unread")
        .accessibilityAction { FinishedChats.shared.toggle() }
        .accessibilityActions {
            if open, let only { Button(only ? "Show every project's" : "Show only this project's") { FinishedChats.shared.toggleHere() } }
            if open, read > 0 { Button("Clear") { FinishedChats.shared.clear() } }
        }
    }
}

/// Puts away what you have read, with one click. Always in sight: × is only there under the pointer.
struct FinishedClear: View {
    let read: Int
    @State private var hovering = false
    var body: some View {
        Button { FinishedChats.shared.clear() } label: {
            Text("Clear").font(.system(size: 10.5, weight: .medium)).foregroundStyle(hovering ? Theme.text1 : Theme.text2)
                .padding(.horizontal, 7).frame(height: 17).background(Capsule().fill(Color.primary.opacity(hovering ? 0.14 : 0.07)))
                .frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help((read == 1 ? "Put away the one you have read" : "Put away the \(read) you have read") + ". Nothing is deleted: they stay under their projects")
    }
}

/// All, or only the project shown: one quiet word beside the name, where it stays when Clear comes and goes. A click changes it.
struct FinishedScope: View {
    let only: Bool
    @State private var hovering = false
    var body: some View {
        Button { FinishedChats.shared.toggleHere() } label: {
            Text(only ? "Project" : "All").font(.system(size: 10.5, weight: .medium)).foregroundStyle(hovering ? Theme.text1 : only ? Theme.text2 : Theme.text3)
                .padding(.horizontal, 7).frame(height: 17).background(Capsule().fill(Color.primary.opacity(hovering ? 0.14 : only ? 0.07 : 0)))
                .frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(only ? "Only this project's. A click shows every project's" : "Every project's. A click shows only this project's")
    }
}

struct FinishedMore: View {
    let hidden: Int
    /// Only one project's stand over it, with no signs before them.
    var own = false
    var body: some View {
        SlimRow(title: hidden > 0 ? "Show more" : "Show less", faint: true, inset: own ? 0 : 26, time: hidden > 0 ? "\(hidden)" : nil,
                tip: { hidden > 0 ? "\(hidden) more finished chats" : "Only the last ones to finish" }, action: { FinishedChats.shared.toggleAll() }) { EmptyView() }
    }
}

/// Its project before a finished chat's title: the only thing that says where it belongs.
struct FinishedSign: View {
    @ObservedObject var session: AgentSession
    var body: some View {
        Group {
            if let w = AppModel.shared.project(of: session) { ProjectGlyph(workspace: w, size: 15, tile: 17) }
            else { Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(Theme.text2) }
        }
        .frame(width: 18, height: 18).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Behind a row that just came in: blue, and gone in two and a half seconds.
struct FinishedWash: View {
    let id: UUID
    @State private var on = false
    var body: some View {
        RoundedRectangle(cornerRadius: Look.column ? 9 : 7, style: .continuous).fill(Theme.accent.opacity(on ? 0.2 : 0)).padding(.horizontal, Look.slim ? Slim.side : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear {
                guard FinishedChats.shared.isNew(id) else { return }
                on = true
                withAnimation(.easeOut(duration: 1.6).delay(0.9)) { on = false }
            }
    }
}
